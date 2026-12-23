// CJKUnicodeHelper.swift
// cjkfts5
//
// CJK Unicode 范围判断与 UTF-8 零拷贝工具

import Foundation

// MARK: - CJK 脚本分类

/// CJK 书写系统分类（用于脚本边界感知切分）
enum CJKScript: UInt8 {
    case none = 0
    case han = 1
    case hiragana = 2
    case katakana = 3
    case hangul = 4
}

// MARK: - CJK Unicode 范围判断

/// CJK 字符判断工具命名空间
enum CJKUnicode {

    // MARK: 是否是 CJK 字符

    /// 判断一个 Unicode scalar 是否属于 CJK 表意文字、假名或韩文范围。
    @inline(__always)
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        cjkScript(of: scalar.value) != .none
    }

    // MARK: 是否是词字符（用于非 CJK 段的 word splitting）

    /// 判断是否是"词字符"（字母或数字），用于非 CJK 段的 token 切分。
    ///
    /// 注意：使用 `Unicode.Scalar.Properties.isAlphabetic` 而非 ASCII 检查，
    /// 支持 Latin、Cyrillic、Arabic 等多种拉丁扩展字符（ü, é, Ñ 等）。
    @inline(__always)
    static func isWordChar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isAlphabetic { return true }
        let v = scalar.value
        // ASCII 数字 0–9
        if v >= 0x0030 && v <= 0x0039 { return true }
        // 全角数字０–９
        if v >= 0xFF10 && v <= 0xFF19 { return true }
        return false
    }

    // MARK: UTF-8 零拷贝工具

    /// 从 UTF-8 leading byte 直接读出该 scalar 的字节长度，O(1)，零分配。
    ///
    /// 对于无效的 continuation byte（0x80–0xBF）或超范围字节，返回 1 以便逐字节跳过。
    @inline(__always)
    static func utf8ScalarLength(leadingByte b: UInt8) -> Int {
        switch b {
        case 0x00...0x7F: return 1   // ASCII（1 字节）
        case 0xC2...0xDF: return 2   // 2 字节序列
        case 0xE0...0xEF: return 3   // 3 字节序列（含全部常用 CJK BMP 字符）
        case 0xF0...0xF4: return 4   // 4 字节序列（SMP，CJK 扩展 B-G）
        default:          return 1   // 无效字节/continuation byte：跳过
        }
    }

    /// 从 `bytes` 的 `offset` 位置解码一个 Unicode scalar，返回 `(scalar, 字节长度)`。
    ///
    /// 严格符合 **RFC 3629 §4** 的合规 UTF-8 解码器。
    /// 对以下所有非法序列均返回 `nil`，调用方应将 `offset` 前进 1 字节后继续：
    ///
    /// - **Overlong 编码**：用多字节表示本可用更短序列表达的码点
    ///   - 2 字节序列：leading byte 0xC0/0xC1 已被 switch 排除（default 分支）
    ///   - 3 字节序列：b0==0xE0 时 b1 必须 ≥ 0xA0（否则 codepoint < U+0800）
    ///   - 4 字节序列：b0==0xF0 时 b1 必须 ≥ 0x90（否则 codepoint < U+10000）
    /// - **UTF-16 代理对**：b0==0xED 时 b1 必须 < 0xA0（否则落入 U+D800–U+DFFF）
    /// - **超 Unicode 上限**：b0==0xF4 时 b1 必须 ≤ 0x8F（否则 codepoint > U+10FFFF）
    /// - **截断序列**：字节数不足时
    /// - **无效 continuation byte**：非 0x80–0xBF
    ///
    /// **验证策略**：对四个特殊 leading byte（0xE0 / 0xED / 0xF0 / 0xF4）在
    /// *读取* continuation byte 时直接应用区间约束，而非解码后再做 value 范围检查。
    /// 这样可以在字节层面彻底拒绝非法序列，避免任何中间值被误处理。
    ///
    /// RFC 3629 §4 合规约束速查表：
    ///
    /// ```
    /// Leading Byte │ b1 合法区间   │ 原因
    /// ─────────────┼──────────────┼──────────────────────────────────────────
    /// 0xE0         │ 0xA0–0xBF    │ 防止 Overlong（< U+0800 应用 2 字节表达）
    /// 0xED         │ 0x80–0x9F    │ 防止代理对 U+D800–U+DFFF
    /// 0xF0         │ 0x90–0xBF    │ 防止 Overlong（< U+10000 应用 3 字节表达）
    /// 0xF4         │ 0x80–0x8F    │ 防止超 U+10FFFF（Unicode 上限）
    /// 其余          │ 0x80–0xBF    │ 标准 continuation byte 范围
    /// ```
    @inline(__always)
    static func decodeScalar(
        _ bytes: UnsafeRawBufferPointer,
        at offset: Int
    ) -> (Unicode.Scalar, Int)? {
        guard offset < bytes.count else { return nil }
        let b0 = bytes[offset]

        switch b0 {

        // ── 1 字节：ASCII U+0000–U+007F ──────────────────────────────────────
        case 0x00...0x7F:
            return (Unicode.Scalar(b0), 1)

        // ── 2 字节：U+0080–U+07FF ─────────────────────────────────────────────
        // leading byte 0xC0/0xC1 被 default 分支捕获，此处从 0xC2 开始，
        // 因此 2 字节路径天然排除了所有 Overlong（< U+0080 的码点）。
        case 0xC2...0xDF:
            guard offset + 1 < bytes.count else { return nil }
            let b1 = bytes[offset + 1]
            // b1 必须是合法 continuation byte：10xxxxxx
            guard b1 & 0xC0 == 0x80 else { return nil }
            let v = UInt32(b0 & 0x1F) << 6 | UInt32(b1 & 0x3F)
            // Unicode.Scalar(_:) 对代理对和超范围返回 nil，双重保险
            guard let s = Unicode.Scalar(v) else { return nil }
            return (s, 2)

        // ── 3 字节：U+0800–U+FFFF（BMP，不含代理对）────────────────────────────
        case 0xE0...0xEF:
            guard offset + 2 < bytes.count else { return nil }
            let b1 = bytes[offset + 1]
            let b2 = bytes[offset + 2]

            // ① b2 必须先验证（避免越界读）
            guard b2 & 0xC0 == 0x80 else { return nil }

            // ② b1 的合法区间取决于 b0：
            switch b0 {
            case 0xE0:
                // b0==E0：b1 必须 ≥ 0xA0，防止 Overlong（U+0000–U+07FF 应使用 ≤2 字节）
                // 合法区间：0xA0–0xBF（RFC 3629 §4 Row 3）
                guard b1 >= 0xA0 && b1 <= 0xBF else { return nil }
            case 0xED:
                // b0==ED：b1 必须 ≤ 0x9F，防止代理对 U+D800–U+DFFF
                // U+D800 → ED A0 80；b1==0xA0 开始即为代理对（RFC 3629 §4 Row 4）
                // 合法区间：0x80–0x9F
                guard b1 >= 0x80 && b1 <= 0x9F else { return nil }
            default:
                // 其余 leading byte（0xE1–0xEC, 0xEE–0xEF）：b1 只需是合法 continuation byte
                guard b1 & 0xC0 == 0x80 else { return nil }
            }

            let v = UInt32(b0 & 0x0F) << 12 | UInt32(b1 & 0x3F) << 6 | UInt32(b2 & 0x3F)
            // 经过上方约束，v 必然在 U+0800–U+FFFF 且不含代理对，
            // Unicode.Scalar(_:) 此时不应失败，但保留作最终防线
            guard let s = Unicode.Scalar(v) else { return nil }
            return (s, 3)

        // ── 4 字节：U+10000–U+10FFFF（SMP）──────────────────────────────────────
        case 0xF0...0xF4:
            guard offset + 3 < bytes.count else { return nil }
            let b1 = bytes[offset + 1]
            let b2 = bytes[offset + 2]
            let b3 = bytes[offset + 3]

            // ① b2、b3 先验证
            guard b2 & 0xC0 == 0x80, b3 & 0xC0 == 0x80 else { return nil }

            // ② b1 的合法区间取决于 b0：
            switch b0 {
            case 0xF0:
                // b0==F0：b1 必须 ≥ 0x90，防止 Overlong（U+0000–U+FFFF 应使用 ≤3 字节）
                // U+10000 → F0 90 80 80；b1==0x90 是最低合法值（RFC 3629 §4 Row 5）
                // 合法区间：0x90–0xBF
                guard b1 >= 0x90 && b1 <= 0xBF else { return nil }
            case 0xF4:
                // b0==F4：b1 必须 ≤ 0x8F，防止超出 Unicode 上限 U+10FFFF
                // U+10FFFF → F4 8F BF BF；b1==0x90 起即超出范围（RFC 3629 §4 Row 8）
                // 合法区间：0x80–0x8F
                guard b1 >= 0x80 && b1 <= 0x8F else { return nil }
            default:
                // 0xF1–0xF3：b1 只需是合法 continuation byte
                guard b1 & 0xC0 == 0x80 else { return nil }
            }

            let v = UInt32(b0 & 0x07) << 18 | UInt32(b1 & 0x3F) << 12
                  | UInt32(b2 & 0x3F) << 6  | UInt32(b3 & 0x3F)
            // 经过上方约束，v 必然在 U+10000–U+10FFFF
            guard let s = Unicode.Scalar(v) else { return nil }
            return (s, 4)

        // ── 无效字节 ──────────────────────────────────────────────────────────
        // 0x80–0xBF：孤立的 continuation byte
        // 0xC0–0xC1：Overlong 2 字节序列的 leading byte（< U+0080 应用 1 字节）
        // 0xF5–0xFF：超出 RFC 3629 定义范围
        default:
            return nil
        }
    }

    // MARK: - UInt32 快速重载（热路径优化，避免 Unicode.Scalar 实例化开销）

    /// 基于 UInt32 原始码点直接解码 UTF-8 字节，避免 Unicode.Scalar 实例化校验
    @inline(__always)
    static func decodeCodepoint(
        _ bytes: UnsafeRawBufferPointer,
        at offset: Int
    ) -> (UInt32, Int)? {
        guard offset < bytes.count else { return nil }
        let b0 = bytes[offset]

        switch b0 {

        // ── 1 字节：ASCII U+0000–U+007F ──────────────────────────────────────
        case 0x00...0x7F:
            return (UInt32(b0), 1)

        // ── 2 字节：U+0080–U+07FF ─────────────────────────────────────────────
        case 0xC2...0xDF:
            guard offset + 1 < bytes.count else { return nil }
            let b1 = bytes[offset + 1]
            guard b1 & 0xC0 == 0x80 else { return nil }
            let v = UInt32(b0 & 0x1F) << 6 | UInt32(b1 & 0x3F)
            return (v, 2)

        // ── 3 字节：U+0800–U+FFFF ────────────────────────────────────────────
        case 0xE0...0xEF:
            guard offset + 2 < bytes.count else { return nil }
            let b1 = bytes[offset + 1]
            let b2 = bytes[offset + 2]
            guard b2 & 0xC0 == 0x80 else { return nil }

            switch b0 {
            case 0xE0:
                guard b1 >= 0xA0 && b1 <= 0xBF else { return nil }
            case 0xED:
                guard b1 >= 0x80 && b1 <= 0x9F else { return nil }
            default:
                guard b1 & 0xC0 == 0x80 else { return nil }
            }

            let v = UInt32(b0 & 0x0F) << 12 | UInt32(b1 & 0x3F) << 6 | UInt32(b2 & 0x3F)
            return (v, 3)

        // ── 4 字节：U+10000–U+10FFFF ──────────────────────────────────────────
        case 0xF0...0xF4:
            guard offset + 3 < bytes.count else { return nil }
            let b1 = bytes[offset + 1]
            let b2 = bytes[offset + 2]
            let b3 = bytes[offset + 3]
            guard b2 & 0xC0 == 0x80, b3 & 0xC0 == 0x80 else { return nil }

            switch b0 {
            case 0xF0:
                guard b1 >= 0x90 && b1 <= 0xBF else { return nil }
            case 0xF4:
                guard b1 >= 0x80 && b1 <= 0x8F else { return nil }
            default:
                guard b1 & 0xC0 == 0x80 else { return nil }
            }

            let v = UInt32(b0 & 0x07) << 18 | UInt32(b1 & 0x3F) << 12
                  | UInt32(b2 & 0x3F) << 6  | UInt32(b3 & 0x3F)
            return (v, 4)

        default:
            return nil
        }
    }

    /// 基于 UInt32 码点的 CJK 脚本分类（热路径高频范围优先）
    @inline(__always)
    static func cjkScript(of v: UInt32) -> CJKScript {
        if v >= 0x4E00 && v <= 0x9FFF { return .han }
        if v >= 0xAC00 && v <= 0xD7AF { return .hangul }
        if v >= 0x3040 && v <= 0x309F { return .hiragana }
        if v >= 0x30A0 && v <= 0x30FF { return .katakana }

        if v >= 0x3400 && v <= 0x4DBF { return .han }
        if v >= 0xF900 && v <= 0xFAFF { return .han }
        if v == 0x3005 { return .han } // 々 汉字叠字符
        if v >= 0x1100 && v <= 0x11FF { return .hangul }
        if v >= 0x3130 && v <= 0x318F { return .hangul }
        if v >= 0x31F0 && v <= 0x31FF { return .katakana }
        if v >= 0xA960 && v <= 0xA97F { return .hangul } // Hangul Jamo Extended-A
        if v >= 0xD7B0 && v <= 0xD7FF { return .hangul } // Hangul Jamo Extended-B

        if v >= 0x1AFF0 && v <= 0x1AFFF { return .hiragana }
        if v == 0x1B000 { return .katakana }
        if v >= 0x1B001 && v <= 0x1B12F { return .hiragana }
        if v >= 0x1B130 && v <= 0x1B16F { return .katakana }

        if v >= 0x20000 && v <= 0x2A6DF { return .han }
        if v >= 0x2A700 && v <= 0x2B73F { return .han }
        if v >= 0x2B740 && v <= 0x2B81F { return .han }
        if v >= 0x2B820 && v <= 0x2CEAF { return .han }
        if v >= 0x2CEB0 && v <= 0x2EBEF { return .han }
        if v >= 0x2EBF0 && v <= 0x2EE5F { return .han }
        if v >= 0x30000 && v <= 0x3134F { return .han }
        if v >= 0x31350 && v <= 0x323AF { return .han }

        return .none
    }

    /// 基于 UInt32 码点的 CJK 范围快速判断
    @inline(__always)
    static func isCJKCodepoint(_ v: UInt32) -> Bool {
        cjkScript(of: v) != .none
    }

    /// 基于 UInt32 码点的词字符判断（热路径 ASCII 快速通过）
    @inline(__always)
    static func isWordCodepoint(_ v: UInt32) -> Bool {
        if v <= 127 {
            // ASCII 字母: a-z, A-Z
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A) { return true }
            // ASCII 数字: 0-9
            if v >= 0x30 && v <= 0x39 { return true }
            return false
        }
        // 全角数字０–９
        if v >= 0xFF10 && v <= 0xFF19 { return true }
        // 高频 CJK / 全角 / 通用标点快速排除，避免无谓的 Unicode.Scalar 属性查表
        if (v >= 0x3000 && v <= 0x3004)
            || (v >= 0x3008 && v <= 0x3020)
            || (v >= 0x2000 && v <= 0x206F)
            || (v >= 0xFF01 && v <= 0xFF0F)
            || (v >= 0xFF1A && v <= 0xFF20) {
            return false
        }
        // 非 ASCII 且非常用 CJK 字符时，安全转换为 Scalar 检查 properties.isAlphabetic
        guard let s = Unicode.Scalar(v) else { return false }
        return s.properties.isAlphabetic
    }

    // MARK: - 片假名全半角折叠静态表与折叠方法

    private static let katakanaFoldTable: [UInt32] = [
        0x3002, 0x300C, 0x300D, 0x3001, 0x30FB, 0x30F2, 0x30A1, 0x30A3, // FF61 - FF68
        0x30A5, 0x30A7, 0x30A9, 0x30E3, 0x30E5, 0x30E7, 0x30C3, 0x30FC, // FF69 - FF70
        0x30A2, 0x30A4, 0x30A6, 0x30A8, 0x30AA, 0x30AB, 0x30AD, 0x30AF, // FF71 - FF78
        0x30B1, 0x30B3, 0x30B5, 0x30B7, 0x30B9, 0x30BB, 0x30BD, 0x30BF, // FF79 - FF80
        0x30C1, 0x30C4, 0x30C6, 0x30C8, 0x30CA, 0x30CB, 0x30CC, 0x30CD, // FF81 - FF88
        0x30CE, 0x30CF, 0x30D2, 0x30D5, 0x30D8, 0x30DB, 0x30DE, 0x30DF, // FF89 - FF96
        0x30E0, 0x30E1, 0x30E2, 0x30E4, 0x30E6, 0x30E8, 0x30E9, 0x30EA, // FF97 - FF9E
        0x30EB, 0x30EC, 0x30ED, 0x30EF, 0x30F3, 0x309B, 0x309C          // FF99 - FF9F
    ]

    /// 基于 UInt32 码点进行全半角折叠（全角 ASCII -> 半角，半角片假名 -> 全角）
    @inline(__always)
    static func foldWidth(_ v: UInt32) -> UInt32 {
        // 1. 全角 ASCII (U+FF01-U+FF5E) -> 半角 ASCII (U+0021-U+007E)
        if v >= 0xFF01 && v <= 0xFF5E {
            return v - 0xFF01 + 0x0021
        }
        // 全角空格 (U+3000) -> 半角空格 (U+0020)
        if v == 0x3000 {
            return 0x0020
        }
        // 2. 半角片假名 (U+FF61-U+FF9F) -> 全角片假名
        if v >= 0xFF61 && v <= 0xFF9F {
            let idx = Int(v - 0xFF61)
            return katakanaFoldTable[idx]
        }
        return v
    }

    /// 判断字符是否是半角片假名或需要折叠的片假名符号
    @inline(__always)
    static func isHalfWidthKatakana(_ v: UInt32) -> Bool {
        return v >= 0xFF61 && v <= 0xFF9F
    }

    /// 可与半角浊点/半浊点组合的半角片假名基字（ｶｷｸｹｺ 等，不含浊点符号本身）。
    @inline(__always)
    static func isHalfWidthKatakanaBase(_ v: UInt32) -> Bool {
        // 半角片假名字母区大致 U+FF66–U+FF9D（不含 FF9E/FF9F 浊点）
        return v >= 0xFF66 && v <= 0xFF9D
    }

    /// 将半角片假名基字 + 半角浊点(FF9E)/半浊点(FF9F) 合成为单个全角浊音/半浊音码点。
    ///
    /// 例如：`ｶ`(FF76) + `ﾞ`(FF9E) → `ガ`(30AC)。
    @inline(__always)
    static func composeHalfwidthKatakana(base: UInt32, mark: UInt32) -> UInt32? {
        guard mark == 0xFF9E || mark == 0xFF9F else { return nil }
        let folded = foldWidth(base)

        // ハ行：浊点 +1 → バ行，半浊点 +2 → パ行
        switch folded {
        case 0x30CF, 0x30D2, 0x30D5, 0x30D8, 0x30DB: // ハヒフヘホ
            if mark == 0xFF9E { return folded + 1 }
            return folded + 2
        case 0x30A6: // ウ + 濁点 → ヴ
            return mark == 0xFF9E ? 0x30F4 : nil
        // カ行・サ行・タ行：仅浊点
        case 0x30AB, 0x30AD, 0x30AF, 0x30B1, 0x30B3, // カキクケコ
             0x30B5, 0x30B7, 0x30B9, 0x30BB, 0x30BD, // サシスセソ
             0x30BF, 0x30C1, 0x30C4, 0x30C6, 0x30C8: // タチツテト
            return mark == 0xFF9E ? folded + 1 : nil
        default:
            return nil
        }
    }

    // MARK: - NFD → NFC 流式合成（日文浊音 + 韩文 Jamo）

    /// 将全角平/片假名基字 + 组合浊点(U+3099)/半浊点(U+309A) 合成为单一 NFC 码点。
    @inline(__always)
    static func composeFullwidthKana(base: UInt32, mark: UInt32) -> UInt32? {
        guard mark == 0x3099 || mark == 0x309A else { return nil }

        switch base {
        case 0x306F, 0x3072, 0x3075, 0x3078, 0x307B, // はひふへほ
             0x30CF, 0x30D2, 0x30D5, 0x30D8, 0x30DB: // ハヒフヘホ
            return mark == 0x3099 ? base + 1 : base + 2
        case 0x304B, 0x304D, 0x304F, 0x3051, 0x3053, // かきくけこ
             0x3055, 0x3057, 0x3059, 0x305B, 0x305D, // さしすせそ
             0x305F, 0x3061, 0x3064, 0x3066, 0x3068, // たちつてと
             0x309D,                                 // ゝ
             0x30AB, 0x30AD, 0x30AF, 0x30B1, 0x30B3, // カキクケコ
             0x30B5, 0x30B7, 0x30B9, 0x30BB, 0x30BD, // サシスセソ
             0x30BF, 0x30C1, 0x30C4, 0x30C6, 0x30C8, // タチツテト
             0x30FD:                                 // ヽ
            return mark == 0x3099 ? base + 1 : nil
        case 0x3046: // う → ゔ
            return mark == 0x3099 ? 0x3094 : nil
        case 0x30A6: // ウ → ヴ
            return mark == 0x3099 ? 0x30F4 : nil
        case 0x30EF, 0x30F0, 0x30F1, 0x30F2: // ワヰヱヲ → ヷヸヹヺ
            return mark == 0x3099 ? base + 8 : nil
        default:
            return nil
        }
    }

    @inline(__always)
    static func isHangulLeadingJamo(_ v: UInt32) -> Bool {
        v >= 0x1100 && v <= 0x1112
    }

    @inline(__always)
    static func isHangulVowelJamo(_ v: UInt32) -> Bool {
        v >= 0x1161 && v <= 0x1175
    }

    @inline(__always)
    static func isHangulTrailingJamo(_ v: UInt32) -> Bool {
        v >= 0x11A8 && v <= 0x11C2
    }

    @inline(__always)
    static func isHangulLVSyllable(_ v: UInt32) -> Bool {
        v >= 0xAC00 && v <= 0xD7A3 && (v - 0xAC00) % 28 == 0
    }

    /// 按 Unicode §3.12 算法将韩文 NFD Jamo（L + V [+ T]）合成为预组合音节。
    @inline(__always)
    static func composeHangulJamo(leading: UInt32, vowel: UInt32, trailing: UInt32? = nil) -> UInt32 {
        let lIndex = leading - 0x1100
        let vIndex = vowel - 0x1161
        let tIndex = trailing.map { $0 - 0x11A7 } ?? 0
        return 0xAC00 + (lIndex * 21 + vIndex) * 28 + tIndex
    }
}
