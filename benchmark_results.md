# CJKTokenizer Complete Performance Benchmark Report

> **How to reproduce** (from package root):
> ```bash
> swift test -c release --filter TokenizerBenchmarkTests
> ```
> This file is overwritten by the test. Compare configurations **within the same run**.

- **Corpus Details**: Mixed Chinese/English text, 5000 documents.
- **Corpus Size**: 3.24 MB (3393890 bytes).
- **Platform**: 版本26.6.2（版号25G83） (10 Cores).
- **Build**: Release

---

## 维度 A：直接分词吞吐率 (Raw Tokenizer Throughput)
> 测量直接调用分词器进行分词的纯粹 CPU 吞吐性能（不含 SQLite 数据库写入开销）。

| 分词器配置 | 耗时 (ms) | 吞吐率 (MB/s) |
| :--- | :---: | :---: |
| CJK (Default) | 22.39 | 144.53 |
| CJK (No Unigrams) | 21.04 | 153.86 |
| CJK (With Stopwords) | 29.59 | 109.39 |
| CJK (No Folding) | 19.97 | 162.11 |

## 维度 B：FTS5 数据库表写入与索引吞吐率 (FTS5 Indexing Throughput)
> 测量在真实 SQLite 事务中，批量插入并建立 FTS5 索引的端到端吞吐性能（含数据库 I/O 与 FTS5 树更新）。

| 虚拟表分词器配置 | 耗时 (ms) | 吞吐率 (MB/s) |
| :--- | :---: | :---: |
| CJK (Default) | 102.83 | 31.48 |
| CJK (No Unigrams) | 74.61 | 43.38 |
| CJK (With Stopwords) | 102.63 | 31.54 |
| SQLite unicode61 | 68.73 | 47.09 |
| SQLite trigram | 120.16 | 26.94 |

*(测试结果在运行时自动计算生成)*
