<div align="center">

# cjkfts5

**面向 GRDB 与 Swift 6 的零拷贝、零堆分配通用 CJK SQLite FTS5 分词库**

支持中文（简/繁）、日文（汉字/假名）、韩文（谚文）及多语言混合检索，原生适配 Apple 平台 NFD/NFC 规范等价。

[![Swift](https://img.shields.io/badge/Swift-6.1+-F05138?style=flat-square)](https://swift.org)
[![GRDB](https://img.shields.io/badge/GRDB-7.10+-2563EB?style=flat-square)](https://github.com/groue/GRDB.swift)
[![Platform](https://img.shields.io/badge/Platform-iOS%2016%2B%20%7C%20macOS%2013%2B-0F172A?style=flat-square)](https://developer.apple.com)
[![Coverage](https://img.shields.io/badge/Coverage-97%25+-16A34A?style=flat-square)](scripts/coverage.sh)
[![License](https://img.shields.io/badge/License-MIT-475569?style=flat-square)](LICENSE)
[![CI](https://github.com/twn39/cjkfts5/actions/workflows/ci.yml/badge.svg)](https://github.com/twn39/cjkfts5/actions/workflows/ci.yml)

<p>
  <a href="https://bitsbyteslab.com">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://bitsbyteslab.com/badges/by-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://bitsbyteslab.com/badges/by-light.svg" />
      <img alt="Built by bitsbyteslab" src="https://bitsbyteslab.com/badges/by-dark.svg" height="28" />
    </picture>
  </a>
  &nbsp;
  <a href="https://apps.apple.com/app/id6802915035">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://bitsbyteslab.com/badges/espresso-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://bitsbyteslab.com/badges/espresso-light.svg" />
      <img alt="Download Espresso for iOS on the App Store" src="https://bitsbyteslab.com/badges/espresso-dark.svg" height="28" />
    </picture>
  </a>
  &nbsp;
  <a href="https://apps.apple.com/app/id6849510458">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://bitsbyteslab.com/badges/photocleaner-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://bitsbyteslab.com/badges/photocleaner-light.svg" />
      <img alt="Download PhotoCleaner for iOS on the App Store" src="https://bitsbyteslab.com/badges/photocleaner-dark.svg" height="28" />
    </picture>
  </a>
</p>

[核心能力](#核心能力) · [快速开始](#快速开始) · [配置与 Profile](#配置与-profile) · [分词策略](#分词策略) · [性能与覆盖率](#性能与覆盖率) · [技术文档](#技术文档)

</div>

---

## 核心能力

| 维度 | 说明 |
| :--- | :--- |
| **零依赖与零堆分配** | 纯 Swift 实现，无 C++ 与外部词典；热路径直接流式扫描 UTF-8 原始缓冲区，0 ms 初始化延迟、0 次堆分配。 |
| **全量 CJK Unicode 覆盖** | 覆盖中文（简/繁、扩展 A–I、叠字符 `々`）、日文（汉字/平假名/片假名/SMP 补充块）及韩文（音节与 Jamo 扩展 A/B）。 |
| **Apple 平台 NFD → NFC 合成** | 零分配前瞻合成日文组合浊音（`U+3099`/`U+309A`）与韩文 NFD Jamo，彻底消除 macOS APFS / Finder 文本的静默漏召回。 |
| **脚本边界感知切分** | 可选开启 `splitCJKScripts`（`.recommended` 默认启用），在汉字 / 平假名 / 片假名 / 韩文切换处断开 bigram，消除跨脚本噪音并减小索引体积。 |
| **静态 1-to-1 繁简折叠** | 可选开启 `variantFolding`，内置 2,833 对编译期严格幂等 BMP 繁→简查表（约 11 KB），不依赖系统 ICU，跨 OS 版本 100% 确定性。 |
| **精确短语与停用词对齐** | Bigram + 同位 Unigram 混合发射；单码点 O(1) + 多字节二分停用词过滤，支持停用词晋升、延迟尾字对齐及英文词内撇号（如 `don't`、`it's`）。 |
| **并发安全** | 无共享可变状态，天然满足 Swift 6 严格并发，可被 SQLite / GRDB `DatabasePool` 多线程并发调用而无需加锁。 |

---

## 快速开始

### 安装（Swift Package Manager）

在 `Package.swift` 中添加依赖：

```swift
dependencies: [
    .package(url: "https://github.com/twn39/cjkfts5.git", from: "1.0.0"),
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "cjkfts5", package: "cjkfts5"),
        ]
    ),
]
```

或在 Xcode 中选择 **File → Add Package Dependencies** 并输入 `https://github.com/twn39/cjkfts5.git`。

### 三步接入 GRDB

```swift
import GRDB
import cjkfts5

// 1. 注册分词器
var config = Configuration()
config.addCJKTokenizer()
let dbQueue = try DatabaseQueue(path: dbPath, configuration: config)

// 2. 创建 FTS5 虚拟表（推荐开箱配置：全折叠 + 脚本边界切分 + 中英文停用词）
try dbQueue.write { db in
    try db.create(virtualTable: "documents", using: FTS5()) { t in
        t.tokenizer = .cjk(options: .recommended)
        t.column("title")
        t.column("body")
    }
}

// 3. 写入与查询（无需手工预处理）
try dbQueue.write { db in
    try db.execute(
        sql: "INSERT INTO documents(title, body) VALUES (?, ?)",
        arguments: ["清华大学", "中国顶尖学府之一"]
    )
}

try dbQueue.read { db in
    // 精确短语匹配
    let phrase = FTS5Pattern(matchingPhrase: "清华大学")
    let exactMatches = try Document.matching(phrase).fetchAll(db)

    // 任意词匹配
    let any = FTS5Pattern(matchingAnyTokenIn: "清华 北京")
    let relatedMatches = try Document.matching(any).fetchAll(db)
}
```

---

## 配置与 Profile

> **向后兼容约定：** 裸 `.cjk()` / `CJKTokenizerOptions()` 开启全折叠（大小写 / 宽度 / 变音符），默认**不开启**停用词、脚本切分与繁简折叠，保证存量 FTS5 索引平滑升级。新项目建议直接使用 `.recommended`。

### 命名 Profile 速览

| Profile | 适用场景 | `emitUnigrams` | 基础折叠 | `splitCJKScripts` | `variantFolding` | 停用词 |
| :--- | :--- | :---: | :---: | :---: | :---: | :--- |
| **Default** (`.cjk()`) | 最大召回 / 存量索引兼容 | `true` | 全开 | `false` | `false` | 无 |
| **Recommended** (`.recommended`) | 中日韩英混合全文检索 | `true` | 全开 | `true` | `false` | `cjkCommon` |
| **Minimal Index** (`.minimalIndex`) | 压缩索引体积（无单字搜） | `false` | 全开 | `false` | `false` | 无 |
| **Strict Match** (`.strictMatch`) | 精确字形匹配（保留 NFC） | `true` | 全关 | `false` | `false` | 无 |

### 常用配置示例

```swift
// 开箱推荐配置
t.tokenizer = .cjk(options: .recommended)

// 脚本边界切分 + 1-to-1 繁简互通（如 "臺灣" ↔ "台湾"）
t.tokenizer = .cjk(splitCJKScripts: true, variantFolding: true)

// 基于预设按需微调
var opts = CJKTokenizerOptions.recommended
opts.variantFolding = true
opts.emitUnigrams = false
t.tokenizer = .cjk(options: opts)

// 自定义停用词（支持预设 StopwordPresets.english / .chinese / .cjkCommon）
t.tokenizer = .cjk(stopwords: ["的", "关于", "the"])

// 调试分词输出
let tokenizer = try db.makeTokenizer(.cjk())
let tokens = try tokenizer.tokenize(document: "清华大学 Hello")
// → [("清华", []), ("清", [.colocated]), ("华大", []), ("华", [.colocated]), ("大学", []), ("大", [.colocated]), ("学", []), ("hello", [])]
```

---

## 分词策略

对连续 CJK 字符段采用 **Overlapping Bigram（主 token）+ Colocated Unigram（同位词）** 策略，与 Apache Lucene `CJKBigramFilter`、Elasticsearch / Solr `CJKAnalyzer` 的工业界标准对齐：

```text
文档："清华大学"
  pos 0 → "清华" (主)  +  "清" (colocated)
  pos 1 → "华大" (主)  +  "华" (colocated)
  pos 2 → "大学" (主)  +  "大" (colocated)
  pos 3 → "学"   (主)

查询 "清"       → 命中（unigram @ pos 0）
查询 "清华"     → 命中（bigram  @ pos 0）
查询 "清华大学" → 命中（phrase："清华"@0 "华大"@1 "大学"@2 严格连续）
查询 "北京大学" → 不命中（索引中不存在 "京大"）
```

开启 `splitCJKScripts: true` 后，日文 `"東京の天気"` 将在脚本边界切分，避免生成 `"京の"`、`"の天"` 等跨脚本垃圾 bigram，同时通过延迟尾字位置对齐完整保留 `"東京の天気"` 短语命中能力。

<details>
<summary>查看覆盖的完整 Unicode 范围</summary>

<br />

| Unicode 范围 | 脚本分类 | 描述 |
| :--- | :--- | :--- |
| `U+4E00–U+9FFF` | Han | CJK 统一汉字（中/日常用汉字） |
| `U+3400–U+4DBF` | Han | CJK 统一汉字扩展 A |
| `U+20000–U+2EE5F` | Han | CJK 统一汉字扩展 B–I（Unicode 15.1） |
| `U+30000–U+323AF` | Han | CJK 统一汉字扩展 G–H（Unicode 15.0） |
| `U+F900–U+FAFF` / `U+3005` | Han | CJK 兼容汉字与汉字叠字符 `々` |
| `U+3040–U+309F` | Hiragana | 平假名 |
| `U+30A0–U+30FF` / `U+31F0–U+31FF` | Katakana | 片假名与爱努语片假名扩展（长音符 `ー` 自适应前导假名） |
| `U+1AFF0–U+1B16F` | Kana (SMP) | Kana Extended-B / Katakana Supplement / Kana Ext-A / Small Kana |
| `U+AC00–U+D7AF` | Hangul | 韩文音节（含流式 NFD Jamo 合成） |
| `U+1100–U+11FF` / `U+3130–U+318F` / `U+A960–U+A97F` / `U+D7B0–U+D7FF` | Hangul | 韩文 Jamo、兼容 Jamo 及扩展 A/B |

</details>

---

## 性能与覆盖率

### 架构特性对比

| 指标 | `cjkfts5` | 词典分词器（如 jieba） | SQLite 内置 `trigram` |
| :--- | :--- | :--- | :--- |
| 初始化延迟 | **0 ms** | 100–300 ms | 0 ms |
| 额外包体积 | **~11 KB**（静态繁简表） | 5–15 MB | 0 KB |
| 时间复杂度 | **O(n)** | O(n · dict) | O(n) |
| 最小可命中查询长度 | **1 字** | 依赖词典边界 | **3 字**（短词退化为全表扫描） |
| 热路径堆分配 | **0 次**（malloc_logger 验证） | 频繁分配 | 0 次 |
| 跨 OS 版本确定性 | **100% 确定** | 依赖词典版本 | 100% 确定 |

### 复现基准与代码覆盖率

权威吞吐数据记录于 [benchmark_results.md](benchmark_results.md)（约 5,000 条中英混合文档 / 3.2 MB 语料），可在 Release 模式下本地复现：

```bash
# Release 吞吐基准测试（输出至 ./benchmark_results.md）
swift test -c release --filter TokenizerBenchmarkTests

# 运行全套测试并校验代码覆盖率（当前行覆盖率 97.15% / 函数覆盖率 98.84%）
./scripts/coverage.sh --check-threshold 90
./scripts/coverage.sh --html   # 生成 HTML 报告至 coverage/html/index.html
```

---

## 技术文档

| 文档 | 内容 |
| :--- | :--- |
| [FTS5 分词器设计分析](docs/FTS5_TOKENIZER_DESIGN.md) | 零拷贝架构、Document/Query 对称语义、假阳性根因与停用词晋升 |
| [Tokenization Profile 契约](docs/TOKENIZATION_PROFILE.md) | 命名 Profile、FTS5 argument wire format 与重索引规则 |
| [GRDB 7.x 兼容性说明](docs/GRDB_COMPATIBILITY.md) | GRDB 集成 API、常见陷阱与版本升级检查清单 |
| [性能基准报告](benchmark_results.md) | Release 吞吐测试基线与多配置对照 |

<details>
<summary>查看仓库目录结构（9 个生产源文件严格单向 DAG）</summary>

```text
cjkfts5/
├── cjkfts5/
│   ├── CJKTokenizer.swift               # 核心流式分词状态机（FTS5CustomTokenizer）
│   ├── CJKTokenizer+Emission.swift      # 零拷贝指针与栈上 UTF-8 编码发射扩展
│   ├── CJKTokenizerOptions.swift        # 配置模型、命名 Profile 与 FTS5 参数编解码
│   ├── TokenNormalizer.swift            # NFD→NFC / 宽度 / 繁简规范化单一事实来源
│   ├── CJKUnicodeHelper.swift           # CJKScript 分类、RFC 3629 UTF-8 解码与 NFD 合成
│   ├── CJKVariantTable.swift            # 静态 2,833 对严格幂等 BMP 繁→简查表
│   ├── StopwordSet.swift                # 单码点 O(1) + 扁平字节二分查找容器
│   ├── StopwordPresets.swift            # en / zh / cjkCommon 内置停用词表
│   └── CJKIntegration.swift             # .cjk() 与 Configuration.addCJKTokenizer()
├── cjkfts5Tests/
│   ├── CJKTokenizerTests.swift          # CJKTestBase 夹具与核心检索验证
│   ├── CJKTokenGoldenTests.swift        # Token 序列、Options 往返与停用词晋升金标
│   ├── CJKModernSegmentationTests.swift # NFD / 脚本切分 / 繁简 / 撇号 / 微型 BM25 IR 基准
│   ├── CJKPerformanceTests.swift        # 并发安全、零堆分配与吞吐基准
│   └── …                                # 折叠 / 停用词 / Unicode 边界测试
├── docs/                                # 架构设计、Profile 契约与 GRDB 兼容文档
├── scripts/coverage.sh                  # 本地与 CI 覆盖率门禁脚本
└── benchmark_results.md                 # Release 吞吐基准报告
```

</details>

---

## More by bitsbyteslab

`cjkfts5` 由独立工程实验室 [bitsbyteslab](https://bitsbyteslab.com) 维护。如果你关注 Swift 6 与 Apple 平台原生端侧工程，也欢迎了解我们的 iOS 应用：

- **[Espresso](https://apps.apple.com/app/id6802915035)** — 基于 Swift 6、Metal 3D LUT、Bayer RAW 与 CoreML Neural Engine 构建的真实色彩胶片相机
- **[PhotoCleaner](https://apps.apple.com/app/id6849510458)** — 基于 Swift 6、SwiftUI、SwiftData、PhotoKit 与端侧 Vision 框架构建的隐私优先 iOS 相册清理工具

<p>
  <a href="https://apps.apple.com/app/id6802915035">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://bitsbyteslab.com/badges/espresso-card-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://bitsbyteslab.com/badges/espresso-card-light.svg" />
      <img alt="Download Espresso for iOS on the App Store — by bitsbyteslab" src="https://bitsbyteslab.com/badges/espresso-card-dark.svg" width="420" />
    </picture>
  </a>
  &nbsp;
  <a href="https://apps.apple.com/app/id6849510458">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://bitsbyteslab.com/badges/photocleaner-card-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://bitsbyteslab.com/badges/photocleaner-card-light.svg" />
      <img alt="Download PhotoCleaner for iOS on the App Store — by bitsbyteslab" src="https://bitsbyteslab.com/badges/photocleaner-card-dark.svg" width="420" />
    </picture>
  </a>
</p>

<p>
  <a href="https://bitsbyteslab.com">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://bitsbyteslab.com/badges/card-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://bitsbyteslab.com/badges/card-light.svg" />
      <img alt="bitsbyteslab — bitsbyteslab.com · Indie Dev & Open Source" src="https://bitsbyteslab.com/badges/card-dark.svg" width="420" />
    </picture>
  </a>
</p>

---

## 许可证

[MIT](LICENSE) © 2026 [twn39](https://github.com/twn39) · [bitsbyteslab](https://bitsbyteslab.com)
