// TokenNormalizer.swift
// cjkfts5
//
// 分词发射与停用词建表共用的规范化入口（单一事实来源）

import Foundation

/// 将折叠/规范化策略集中在一处，保证：
/// - 非 CJK token 发射
/// - 停用词集合构建
/// - CJK 码点宽度折叠（含半角浊点合成）
/// 三者语义一致。
enum TokenNormalizer {

    // MARK: - Latin / 通用词规范化

    /// 规范化完整词字符串（用于非 CJK emit 与停用词建表）。
    ///
    /// 顺序：
    /// 1. 可选：按码点 `foldWidth`（与 CJK 热路径同一张表）
    /// 2. 可选：NFKC 兼容分解（处理连字等 foldWidth 未覆盖的兼容形态）
    /// 3. 可选：变音符 / 大小写折叠（`String.folding`）
    @inline(__always)
    static func normalizeWord(_ word: String, options: CJKTokenizerOptions) -> String {
        var token = word

        if options.widthFolding {
            token = foldWidthString(token)
            // 词内右单引号 U+2019 归一为 ASCII 撇号，与英文缩略词停用词表对齐
            if token.contains("\u{2019}") {
                token = token.replacingOccurrences(of: "\u{2019}", with: "'")
            }
            // foldWidth 已处理全角 ASCII / 半角片假名；NFKC 覆盖其余兼容字符与 NFC
            let nfkc = token.precomposedStringWithCompatibilityMapping
            if nfkc != token {
                token = nfkc
            }
        } else {
            // 与 CJK 热路径的 NFD → NFC 合成对齐
            let nfc = token.precomposedStringWithCanonicalMapping
            if nfc != token {
                token = nfc
            }
        }

        if options.variantFolding {
            token = foldVariantsString(token)
        }

        var compareOptions: String.CompareOptions = []
        if options.diacriticFolding {
            compareOptions.insert(.diacriticInsensitive)
        }
        if options.caseFolding {
            compareOptions.insert(.caseInsensitive)
        }
        if !compareOptions.isEmpty {
            token = token.folding(options: compareOptions, locale: nil)
        }
        return token
    }

    /// 对字符串逐码点应用 `CJKUnicode.foldWidth`。
    @inline(__always)
    static func foldWidthString(_ string: String) -> String {
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(string.unicodeScalars.count)
        for s in string.unicodeScalars {
            let folded = CJKUnicode.foldWidth(s.value)
            if let us = Unicode.Scalar(folded) {
                scalars.append(us)
            }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// 对字符串逐码点应用 1-to-1 繁→简静态表折叠。
    @inline(__always)
    static func foldVariantsString(_ string: String) -> String {
        var changed = false
        for s in string.unicodeScalars where CJKVariantTable.fold(s.value) != s.value {
            changed = true
            break
        }
        guard changed else { return string }

        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(string.unicodeScalars.count)
        for s in string.unicodeScalars {
            let folded = CJKVariantTable.fold(s.value)
            if let us = Unicode.Scalar(folded) {
                scalars.append(us)
            }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    // MARK: - CJK 码点折叠（含 NFD→NFC 合成、半角浊点与繁简折叠）

    /// 在 `bytes[offset]` 处解码一个 scalar，执行流式 NFD→NFC 合成（日文浊音 / 韩文 Jamo）、
    /// 可选宽度折叠（全角 ASCII / 半角片假名含浊点）与可选 1-to-1 繁简折叠。
    ///
    /// - Returns: `(foldedCp, originalFirstCp, consumedBytes)`；解码失败返回 `nil`。
    @inline(__always)
    static func decodeFoldedCodepoint(
        _ bytes: UnsafeRawBufferPointer,
        at offset: Int,
        widthFolding: Bool,
        variantFolding: Bool = false
    ) -> (folded: UInt32, original: UInt32, consumed: Int)? {
        guard let (codepoint, len) = CJKUnicode.decodeCodepoint(bytes, at: offset) else {
            return nil
        }

        // 1. 韩文 NFD Jamo 合成：L + V [+ T] → Hangul NFC 音节
        if CJKUnicode.isHangulLeadingJamo(codepoint),
           offset + len < bytes.count,
           let (vowel, vLen) = CJKUnicode.decodeCodepoint(bytes, at: offset + len),
           CJKUnicode.isHangulVowelJamo(vowel) {
            let lvEnd = offset + len + vLen
            if lvEnd < bytes.count,
               let (trailing, tLen) = CJKUnicode.decodeCodepoint(bytes, at: lvEnd),
               CJKUnicode.isHangulTrailingJamo(trailing) {
                let composed = CJKUnicode.composeHangulJamo(leading: codepoint, vowel: vowel, trailing: trailing)
                return (composed, codepoint, len + vLen + tLen)
            }
            let composed = CJKUnicode.composeHangulJamo(leading: codepoint, vowel: vowel)
            return (composed, codepoint, len + vLen)
        }

        // 2. 韩文 LV 音节 + 尾音 Jamo T → LVT
        if CJKUnicode.isHangulLVSyllable(codepoint),
           offset + len < bytes.count,
           let (trailing, tLen) = CJKUnicode.decodeCodepoint(bytes, at: offset + len),
           CJKUnicode.isHangulTrailingJamo(trailing) {
            return (codepoint + (trailing - 0x11A7), codepoint, len + tLen)
        }

        // 3. 全角平/片假名 + 组合浊点(U+3099) / 半浊点(U+309A) → NFC 浊音/半浊音
        if codepoint >= 0x3046 && codepoint <= 0x30FD,
           offset + len < bytes.count,
           let (mark, markLen) = CJKUnicode.decodeCodepoint(bytes, at: offset + len),
           (mark == 0x3099 || mark == 0x309A),
           let composed = CJKUnicode.composeFullwidthKana(base: codepoint, mark: mark) {
            return (composed, codepoint, len + markLen)
        }

        var folded = codepoint
        var totalConsumed = len

        if widthFolding {
            // 4. 半角片假名基字 + 后随半角浊点 (FF9E) / 半浊点 (FF9F)
            if CJKUnicode.isHalfWidthKatakanaBase(codepoint),
               offset + len < bytes.count,
               let (mark, markLen) = CJKUnicode.decodeCodepoint(bytes, at: offset + len),
               (mark == 0xFF9E || mark == 0xFF9F),
               let composed = CJKUnicode.composeHalfwidthKatakana(base: codepoint, mark: mark) {
                folded = composed
                totalConsumed = len + markLen
            } else {
                folded = CJKUnicode.foldWidth(codepoint)
            }
        }

        if variantFolding {
            folded = CJKVariantTable.fold(folded)
        }

        return (folded, codepoint, totalConsumed)
    }
}
