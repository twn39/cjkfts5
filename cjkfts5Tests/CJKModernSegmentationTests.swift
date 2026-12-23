// CJKModernSegmentationTests.swift
// cjkfts5Tests
//
// 覆盖：NFD→NFC 流式合成、CJK 脚本边界切分、词内撇号、1-to-1 繁简折叠、零分配回归与微型 IR 基准

import XCTest
import GRDB
@testable import cjkfts5

private enum ModernZeroAllocTracker {
    nonisolated(unsafe) static var enabled = false
    nonisolated(unsafe) static var count = 0
    nonisolated(unsafe) static var targetThread: pthread_t? = nil
}

final class CJKModernSegmentationTests: CJKTestBase, @unchecked Sendable {

    private func tokenize(
        _ text: String,
        options: CJKTokenizerOptions = CJKTokenizerOptions(),
        query: Bool = false
    ) throws -> [(token: String, colocated: Bool)] {
        try dbQueue.read { db in
            let tokenizer = try db.makeTokenizer(.cjk(options: options))
            let raw = query
                ? try tokenizer.tokenize(query: text)
                : try tokenizer.tokenize(document: text)
            return raw.map { ($0.token, $0.flags.contains(.colocated)) }
        }
    }

    // MARK: - P0.1 Apple 平台 NFD → NFC 流式合成

    func testJapaneseNFDDakutenAndHandakutenInterop() async throws {
        let nfdDoc = "か\u{3099}っこう は\u{309A}ん ガ\u{3099} ウ\u{3099} ワ\u{3099} カ\u{3099}ラス ハ\u{309A}ソコン ゝ\u{3099} ヽ\u{3099}"
        let db = try makeDB(options: CJKTokenizerOptions(splitCJKScripts: true))
        try await insert(nfdDoc, into: db)

        let r1 = try await search("がっこう", in: db)
        let r2 = try await search("ぱん", in: db)
        let r3 = try await search("カラス", in: db)
        let r4 = try await search("ガラス", in: db)
        let r5 = try await search("パソコン", in: db)
        let r6 = try await searchAny("ヴ", in: db)
        let r7 = try await searchAny("ヷ", in: db)
        let r8 = try await searchAny("ゞ", in: db)
        let r9 = try await searchAny("ヾ", in: db)
        XCTAssertEqual(r1, [nfdDoc])
        XCTAssertEqual(r2, [nfdDoc])
        XCTAssertEqual(r3, [])
        XCTAssertEqual(r4, [nfdDoc])
        XCTAssertEqual(r5, [nfdDoc])
        XCTAssertEqual(r6, [nfdDoc])
        XCTAssertEqual(r7, [nfdDoc])
        XCTAssertEqual(r8, [nfdDoc])
        XCTAssertEqual(r9, [nfdDoc])

        // strictMatch（widthFolding=false）同样遵守 Unicode 规范等价 NFC
        let strictDB = try makeDB(options: .strictMatch)
        try await insert("か\u{3099}っこう", into: strictDB)
        let rStrict = try await search("がっこう", in: strictDB)
        XCTAssertEqual(rStrict, ["か\u{3099}っこう"])
    }

    func testKoreanNFDHangulJamoInterop() async throws {
        let nfdBlog = "블로그".decomposedStringWithCanonicalMapping
        let nfdMinutes = "회의록".decomposedStringWithCanonicalMapping
        XCTAssertGreaterThan(nfdBlog.unicodeScalars.count, 3)

        let db = try makeDB(options: CJKTokenizerOptions(splitCJKScripts: true))
        try await insert("\(nfdBlog) \(nfdMinutes)", into: db)

        // NFC 键盘查询命中 macOS APFS NFD 文档
        let rBlog = try await search("블로그", in: db)
        let rMinutes = try await search("회의록", in: db)
        let rSingle = try await searchAny("블", in: db)
        XCTAssertEqual(rBlog, ["\(nfdBlog) \(nfdMinutes)"])
        XCTAssertEqual(rMinutes, ["\(nfdBlog) \(nfdMinutes)"])
        XCTAssertEqual(rSingle, ["\(nfdBlog) \(nfdMinutes)"])

        // 反向：NFD 查询命中 NFC 文档
        try await insert("서울대학교", into: db)
        let nfdQuery = "서울대학".decomposedStringWithCanonicalMapping
        let rRev = try await search(nfdQuery, in: db)
        XCTAssertEqual(rRev, ["서울대학교"])

        // LV 预组合音节 + 独立尾音 Jamo T → LVT
        let lvPlusT = String(Unicode.Scalar(0xAC00)!) + String(Unicode.Scalar(0x11AB)!) // 가 + ᆫ = 간
        let tokens = try tokenize(lvPlusT)
        XCTAssertEqual(tokens.map(\.token), ["간"])
    }

    func testComposeFullwidthKanaEdgeCases() {
        XCTAssertEqual(CJKUnicode.composeFullwidthKana(base: 0x3046, mark: 0x3099), 0x3094) // う -> ゔ
        XCTAssertNil(CJKUnicode.composeFullwidthKana(base: 0x3046, mark: 0x309A))
        XCTAssertNil(CJKUnicode.composeFullwidthKana(base: 0x304B, mark: 0x309A)) // か 不支持半浊点
        XCTAssertNil(CJKUnicode.composeFullwidthKana(base: 0x3042, mark: 0x3099)) // あ 无浊音
        XCTAssertNil(CJKUnicode.composeFullwidthKana(base: 0x304B, mark: 0x0020)) // 非组合标记
    }

    // MARK: - P0.2 脚本边界切分（splitCJKScripts）

    func testScriptBoundaryTokensAndPhraseAlignment() async throws {
        let splitOpts = CJKTokenizerOptions(splitCJKScripts: true)

        // 東京(han) | の(hiragana) | 天気(han) — 无跨脚本垃圾 bigram 「京の」「の天」
        let docTokens = try tokenize("東京の天気", options: splitOpts)
        XCTAssertEqual(docTokens.map(\.token), ["東京", "東", "京", "の", "天気", "天", "気"])
        XCTAssertFalse(docTokens.map(\.token).contains("京の"))
        XCTAssertFalse(docTokens.map(\.token).contains("の天"))

        // Query 模式位置对齐：東京@0, 京@1, の@2, 天気@3
        let queryTokens = try tokenize("東京の天気", options: splitOpts, query: true)
        XCTAssertEqual(queryTokens.map(\.token), ["東京", "京", "の", "天気"])

        // 端到端短语查询精确命中，且跨脚本噪音不命中
        let db = try makeDB(options: splitOpts)
        try await insert("東京の天気予報", into: db)
        try await insert("アプリを開く", into: db)

        let p1 = try await search("東京の天気", in: db)
        let p2 = try await search("の天気", in: db)
        let p3 = try await search("東京", in: db)
        let p4 = try await search("アプリを開く", in: db)
        let p5 = try await search("アプリ", in: db)
        let p6 = try await search("を開く", in: db)
        XCTAssertEqual(p1, ["東京の天気予報"])
        XCTAssertEqual(p2, ["東京の天気予報"])
        XCTAssertEqual(p3, ["東京の天気予報"])
        XCTAssertEqual(p4, ["アプリを開く"])
        XCTAssertEqual(p5, ["アプリを開く"])
        XCTAssertEqual(p6, ["アプリを開く"])

        // 验证索引内不存在跨脚本垃圾 bigram 「京の」，但短语查询仍能通过相邻位置对齐命中
        let allDocTokens = try tokenize("東京の天気予報", options: splitOpts)
        XCTAssertFalse(allDocTokens.map(\.token).contains("京の"))
        let crossPhrase = try await search("京の", in: db)
        XCTAssertEqual(crossPhrase, ["東京の天気予報"])
    }

    func testIterationMarkAndProlongedSoundMarkScripts() async throws {
        let splitOpts = CJKTokenizerOptions(splitCJKScripts: true)

        // 叠字符 々 (U+3005) 归属 .han
        XCTAssertEqual(CJKUnicode.cjkScript(of: 0x3005), .han)
        let hanIterTokens = try tokenize("日々様々", options: splitOpts)
        XCTAssertEqual(hanIterTokens.map(\.token), ["日々", "日", "々様", "々", "様々", "様", "々"])

        // 长音符 ー (U+30FC) 在片假名中归 .katakana，在平假名后继承 .hiragana
        let kataTokens = try tokenize("コンピューター", options: splitOpts)
        XCTAssertTrue(kataTokens.map(\.token).contains("ター"))

        let hiraTokens = try tokenize("らーめん", options: splitOpts)
        XCTAssertEqual(hiraTokens.map(\.token), ["らー", "ら", "ーめ", "ー", "めん", "め", "ん"])

        // 默认 splitCJKScripts == false 保持向后兼容
        let defaultTokens = try tokenize("東京の天気")
        XCTAssertTrue(defaultTokens.map(\.token).contains("京の"))
    }

    func testOptionsRoundTripForNewFlagsAndDescriptorConvenience() {
        let opts = CJKTokenizerOptions(
            emitUnigrams: true,
            caseFolding: true,
            widthFolding: true,
            diacriticFolding: true,
            splitCJKScripts: true,
            variantFolding: true,
            stopwords: nil
        )
        XCTAssertTrue(opts.arguments.contains("split_cjk_scripts"))
        XCTAssertTrue(opts.arguments.contains("variant_fold"))

        let restored = CJKTokenizerOptions(arguments: opts.arguments)
        XCTAssertEqual(restored, opts)

        let descriptor = FTS5TokenizerDescriptor.cjk(
            splitCJKScripts: true,
            variantFolding: true
        )
        XCTAssertEqual(descriptor.components.first, "cjk")
        XCTAssertTrue(descriptor.components.contains("split_cjk_scripts"))
        XCTAssertTrue(descriptor.components.contains("variant_fold"))
    }

    // MARK: - P1.1 词内撇号与英文缩略停用词对齐

    func testInWordApostropheAndContractionStopwords() async throws {
        // 基本词内撇号保留，但首尾孤立单引号仍作为分隔符
        let tokens = try tokenize("don't 'hello' users' l'école book'北京")
        XCTAssertEqual(tokens.map(\.token), ["don't", "hello", "users", "l'ecole", "book", "北京", "北", "京"])

        // 弯引号 U+2019 归一为 ASCII 撇号
        let curlyTokens = try tokenize("don\u{2019}t it\u{2019}s")
        XCTAssertEqual(curlyTokens.map(\.token), ["don't", "it's"])

        // 在 .recommended 下，StopwordPresets.english 中的 "don't" / "it's" 现在真正生效
        let db = try makeDB(options: .recommended)
        try await insert("Don't panic, it\u{2019}s Swift", into: db)

        let sDont = try await search("don't", in: db)
        let sIts = try await search("it's", in: db)
        let sPanic = try await search("panic", in: db)
        let sSwift = try await search("swift", in: db)
        XCTAssertTrue(sDont.isEmpty)
        XCTAssertTrue(sIts.isEmpty)
        XCTAssertEqual(sPanic, ["Don't panic, it\u{2019}s Swift"])
        XCTAssertEqual(sSwift, ["Don't panic, it\u{2019}s Swift"])
    }

    // MARK: - P1.2 1-to-1 单码点繁简折叠（variantFolding）

    func testVariantFoldingInteropAndIdempotency() async throws {
        XCTAssertGreaterThan(CJKVariantTable.count, 2000)

        // 全表幂等性验证：fold(fold(x)) == fold(x)
        for cp: UInt32 in 0x4E00...0x9FFF {
            let folded = CJKVariantTable.fold(cp)
            XCTAssertEqual(CJKVariantTable.fold(folded), folded, "U+\(String(cp, radix: 16)) 折叠不幂等")
        }

        let variantOpts = CJKTokenizerOptions(
            splitCJKScripts: true,
            variantFolding: true,
            stopwords: ["關於"]
        )
        let db = try makeDB(options: variantOpts)
        try await insert("關於臺灣軟件開發與搜尋引擎學習筆記", into: db)

        // 简体查询命中繁体文档（1-to-1 单字繁简互通）
        let v1 = try await search("台湾", in: db)
        let v2 = try await search("软件开发", in: db)
        let v3 = try await search("搜寻引擎", in: db)
        let v4 = try await search("学习", in: db)
        XCTAssertEqual(v1.count, 1)
        XCTAssertEqual(v2.count, 1)
        XCTAssertEqual(v3.count, 1)
        XCTAssertEqual(v4.count, 1)

        // 繁体停用词「關於」折为「关于」后，简体查询「关于」同样被过滤
        let vStop = try await searchAny("关于", in: db)
        XCTAssertTrue(vStop.isEmpty)

        // 未开启 variantFolding 时保持严格繁简区分
        let strictVariantDB = try makeDB(options: CJKTokenizerOptions(variantFolding: false))
        try await insert("軟件開發", into: strictVariantDB)
        let vMiss = try await search("软件开发", in: strictVariantDB)
        let vHit = try await search("軟件開發", in: strictVariantDB)
        XCTAssertTrue(vMiss.isEmpty)
        XCTAssertEqual(vHit, ["軟件開發"])

        // 4 字节 SMP 扩展汉字与繁体字相邻折叠，覆盖 encodeUTF8 四字节发射路径
        let smpChar = String(Unicode.Scalar(0x20000)!)
        let smpTokens = try tokenize("臺\(smpChar)", options: CJKTokenizerOptions(variantFolding: true))
        XCTAssertEqual(smpTokens.map(\.token), ["台\(smpChar)", "台", smpChar])

        // 覆盖 encodeUTF8 1/2/3/4 字节全路径
        try await dbQueue.read { db in
            let tok = try CJKTokenizer(db: db, arguments: [])
            var buf = [UInt8](repeating: 0, count: 4)
            XCTAssertEqual(tok.encodeUTF8(0x41, into: &buf), 1)
            XCTAssertEqual(buf[0], 0x41)
            XCTAssertEqual(tok.encodeUTF8(0x00E9, into: &buf), 2)
            XCTAssertEqual(Array(buf[0..<2]), [0xC3, 0xA9])
            XCTAssertEqual(tok.encodeUTF8(0x6E05, into: &buf), 3)
            XCTAssertEqual(Array(buf[0..<3]), [0xE6, 0xB8, 0x85])
            XCTAssertEqual(tok.encodeUTF8(0x20000, into: &buf), 4)
            XCTAssertEqual(Array(buf[0..<4]), [0xF0, 0xA0, 0x80, 0x80])
        }
    }

    // MARK: - P2.1 全新热路径零堆分配验证

    func testModernFeaturesZeroAllocationHotPath() throws {
        let opts = CJKTokenizerOptions(
            splitCJKScripts: true,
            variantFolding: true,
            stopwords: StopwordPresets.cjkCommon
        )
        let db = try makeDB(options: opts)

        try db.read { db in
            let tokenizer = try CJKTokenizer(db: db, arguments: opts.arguments)
            let callback: FTS5TokenCallback = { _, _, _, _, _, _ in 0 }

            let handle = dlopen(nil, RTLD_NOW)
            guard let sym = dlsym(handle, "malloc_logger") else {
                XCTFail("无法获取 malloc_logger 符号")
                return
            }

            typealias MallocLogger = @convention(c) (UInt32, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UInt32, UInt32) -> Void
            let loggerPtr = sym.assumingMemoryBound(to: MallocLogger?.self)
            let oldLogger = loggerPtr.pointee

            let samples: [(String, String)] = [
                ("scriptSplit", "東京の天気"),
                ("nfdKana", "か\u{3099}っこう"),
                ("nfdHangul", "블로그".decomposedStringWithCanonicalMapping),
                ("variant", "臺灣軟件開發"),
                ("apostrophe", "don't Swift")
            ]

            let docMode: FTS5Tokenization = .document
            for (label, text) in samples {
                let cString = text.utf8CString
                ModernZeroAllocTracker.count = 0
                ModernZeroAllocTracker.enabled = false
                ModernZeroAllocTracker.targetThread = pthread_self()

                loggerPtr.pointee = { (type, _, _, _, _, _) in
                    if ModernZeroAllocTracker.enabled,
                       let target = ModernZeroAllocTracker.targetThread,
                       pthread_equal(pthread_self(), target) != 0 {
                        if type == 1 || type == 2 || type == 4 || type == 8 || type == 12 {
                            ModernZeroAllocTracker.count += 1
                        }
                    }
                }

                var measuredAllocs = -1
                cString.withUnsafeBufferPointer { buf in
                    let base = buf.baseAddress!
                    let count = CInt(buf.count - 1)

                    _ = tokenizer.tokenize(context: nil, tokenization: docMode, pText: base, nText: count, tokenCallback: callback)

                    ModernZeroAllocTracker.count = 0
                    ModernZeroAllocTracker.enabled = true
                    _ = tokenizer.tokenize(context: nil, tokenization: docMode, pText: base, nText: count, tokenCallback: callback)
                    ModernZeroAllocTracker.enabled = false
                    measuredAllocs = ModernZeroAllocTracker.count
                }

                loggerPtr.pointee = oldLogger
                XCTAssertEqual(measuredAllocs, 0, "[\(label)] 热路径必须保持 0 次堆分配")
            }
        }
    }

    // MARK: - P2.2 微型 CJK IR 评测基准（索引精简 + BM25 精准召回）

    func testMiniCJKIRBenchmark() async throws {
        let corpus = [
            "東京の天気予報と渋谷のカフェ情報",
            "アプリを開く前に最新バージョンを確認する",
            "SQLite FTS5 で日本語と中文の全文検索を実装する",
            "會議記錄：" + "회의록".decomposedStringWithCanonicalMapping + " 與臺灣軟件開發架構",
            "Swift doesn't allocate on the CJK tokenizer hot path"
        ]

        let legacyOpts = CJKTokenizerOptions()
        let modernOpts = CJKTokenizerOptions(
            splitCJKScripts: true,
            variantFolding: true,
            stopwords: StopwordPresets.cjkCommon
        )

        // 1. 统计总 token 数：脚本切分 + 停用词应显著削减跨脚本冗余 token
        var legacyTokenCount = 0
        var modernTokenCount = 0
        for doc in corpus {
            legacyTokenCount += try tokenize(doc, options: legacyOpts).count
            modernTokenCount += try tokenize(doc, options: modernOpts).count
        }
        XCTAssertLessThan(
            modernTokenCount,
            legacyTokenCount,
            "现代配置 token 数 (\(modernTokenCount)) 应严格少于旧默认配置 (\(legacyTokenCount))"
        )

        // 2. 验证真实 FTS5 BM25 Top-1 召回覆盖全语料（中文/繁简/日文混排/韩文NFD/英文）
        let db = try makeDB(options: modernOpts)
        for doc in corpus {
            try await insert(doc, into: db)
        }

        let queries: [(query: String, expectedSubstring: String)] = [
            ("東京の天気", "東京の天気予報"),
            ("アプリを開く", "アプリを開く前に"),
            ("全文検索", "全文検索を実装する"),
            ("台湾", "臺灣軟件開發"),
            ("软件开发", "臺灣軟件開發"),
            ("회의록", "會議記錄"),
            ("Swift allocate", "Swift doesn't allocate")
        ]

        for (q, expected) in queries {
            let ranked: [String] = try await db.read { db in
                let pattern = FTS5Pattern(matchingPhrase: q)
                return try String.fetchAll(
                    db,
                    sql: "SELECT content FROM docs WHERE docs MATCH ? ORDER BY bm25(docs)",
                    arguments: [pattern]
                )
            }
            XCTAssertFalse(ranked.isEmpty, "查询 [\(q)] 必须命中")
            XCTAssertTrue(
                ranked.first?.contains(expected) == true,
                "查询 [\(q)] 的 BM25 Top-1 应包含 [\(expected)]，实际为: \(ranked.first ?? "nil")"
            )
        }
    }
}
