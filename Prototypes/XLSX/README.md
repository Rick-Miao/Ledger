# Ledger XLSX 导出原型（M0）

纯 Swift、无第三方依赖的真实 `.xlsx` writer + Ledger 四表导出映射层。  
状态：**M0 研究原型，已在本机实测验证；尚未移入 LedgerCore / Xcode target，未改工程或 `Package.swift`，未 commit/push。**

- 完整设计、可集成 API、实测证据、限制与未验证项：[Docs/research/XLSX_NOTES.md](../../Docs/research/XLSX_NOTES.md)
- 需求对应：PRD §11 DATA-02（Excel 行）、§5.1/§5.2（金额/时区）、§16.1（无第三方依赖的真实 OOXML+ZIP）、§18 T23、§19 M0、§20.4。

## 文件地图

| 路径 | 用途 | 是否移入 LedgerCore |
|---|---|---|
| `Sources/XLSXWriter.swift` | 自包含通用 XLSX writer：OOXML + STORE ZIP + CRC32 + 6 个固定样式 | ✅ 原样复制到 `Packages/LedgerCore/Sources/LedgerCore/Export/` |
| `Sources/LedgerXLSXExporter.swift` | Ledger 四表 DTO 映射、安全整数判断、精确十进制文本、超限降级、溢出检查 | ✅ 原样复制到同一 `Export/` 目录 |
| `Sources/SampleFixture.swift` | 合成样例数据（9 笔 CNY/AUD；边界/文本安全；空结果） | ❌ 测试夹具，仅原型保留 |
| `Sources/SelfTests.swift` | 148 条内置断言（`--self-test`） | ❌ 可改写为 `LedgerTests/XLSXWriterTests.swift` |
| `Sources/main.swift` | 原型驱动：运行 self-test 并生成 3 个 xlsx | ❌ 原型工具 |
| `Scripts/verify_xlsx.py` | 独立验证：ZIP/XML/openpyxl/pandas/跨表对账/边界/空导出 | ❌ 外部验证脚本 |
| `Scripts/run_all.sh` | 一键复现：编译 → self-test → 生成 → unzip → xmllint → openpyxl → hash | ❌ |
| `out/ledger-export-sample.xlsx` | **主样例**：账单明细/账户资金变动/分币种收支汇总/分类汇总 | — |
| `out/edge-cases.xlsx` | 边界与文本安全样例（2^53-1、Int64.min/max、JPY/KWD、公式前缀、引号、换行、控制字符、`_x000A_`） | — |
| `out/empty-export.xlsx` | 空结果：四个仅有表头的 sheet | — |
| `out/verification/` | 环境、编译、unzip、xmllint、openpyxl JSON/log、zipinfo、SHA-256 | — |

## 一键复现

```bash
cd Prototypes/XLSX
bash Scripts/run_all.sh
```

脚本不安装任何依赖：Swift 用本机 `swiftc`（实测 6.4.4），Python 用 `load_workspace_dependencies` 给出的 bundled Python（openpyxl 3.1.5、pandas 3.0.1）。`src` 不依赖其他包。

只重编译并生成：

```bash
swiftc -O -swift-version 6 -warnings-as-errors \
  -module-cache-path out/.swift-module-cache -o out/bin/xlsx-tool \
  Sources/XLSXWriter.swift Sources/LedgerXLSXExporter.swift \
  Sources/SampleFixture.swift Sources/SelfTests.swift Sources/main.swift
./out/bin/xlsx-tool --self-test          # 148 assertions
./out/bin/xlsx-tool --out out            # 写出 3 个 xlsx + 再跑一次 self-test
```

> 说明：本机沙箱不允许写系统 Swift ModuleCache，所以编译命令显式把 `-module-cache-path` 指到 `out/.swift-module-cache`；这是沙箱环境要求，不是代码要求。

## 实测结果（2026-12-21，本机）

| 检查 | 结果 |
|---|---|
| Swift 6 语言模式 + warnings-as-errors 编译 | ✅ 0 warning（另用 Swift 5 模式复编也通过） |
| 内置 self-test | ✅ 148 assertions |
| `unzip -t` | ✅ 3/3 archives "No errors detected" |
| `xmllint --noout` | ✅ 33/33 XML/rels parts well-formed（每档 11 个 part） |
| openpyxl 3.1.5 + pandas 3.0.1 独立验证 | ✅ **2215 checks passed, 0 failed** |
| macOS Spotlight `Office.mdimporter` 读取（仅元数据，非渲染） | ✅ 3/3 导入，34 attributes；title/subject/description/author 正确 |
| ZIP：STORE / CRC32 / UTF-8 flag / 中央目录 / EOCD | ✅ 由 `zipfile.testzip()`、`unzip -t`、人工校验脚本确认 |
| 样例四表数字/文本/公式前缀/列宽/表头样式 | ✅ 详见 `out/verification/openpyxl-report.json` 与 notes |
| 与当前 LedgerCore 源码一起 `swiftc -typecheck`（6 个现有源文件） | ✅ exit 0（整合时仍需重跑） |
| Numbers / Excel 检测 | Numbers **未安装**；Microsoft Excel **16.118 已安装**；LibreOffice 未安装 |
| Excel 实开 | ⚠️ **未验证**：委派会话 CUA 返回 `APP_APPROVAL_UNAVAILABLE`；见 notes “GUI 兼容性” 一节 |

## 移入 LedgerCore（最短路径）

1. 只复制两个文件到 `Packages/LedgerCore/Sources/LedgerCore/Export/`：
   - `Sources/XLSXWriter.swift`
   - `Sources/LedgerXLSXExporter.swift`
2. 不需要改 `Package.swift`：当前 target 以 `Packages/LedgerCore/Sources/LedgerCore` 为递归源码目录，新增文件会被自动纳入；重新运行 `swift test` / Xcode build。
3. 在 LedgerCore 的共享导出投影里把领域事实映射成 `LedgerXLSXExport`（四个 `[LedgerXLSX...Row]`），在后台任务调用：

```swift
let data = try LedgerXLSXExporter.data(for: export)   // 纯计算，不触碰文件系统
try data.write(to: protectedTempURL, options: .atomic) // 调用方负责临时目录、分享、清理、锁屏禁止导出
```

字段语义、映射检查清单、示例与注意点见 [notes 第 6 节](../../Docs/research/XLSX_NOTES.md)。  
`SampleFixture.swift` 演示了如何从合成事实推导一致的四表数据；生产环境必须使用 LedgerCore 共享报表投影（PRD §20.4），不要把样例推导代码复制进 App。

## 不要误解的点

- 样例里的 `金额(数值,最小单位)` 是**币种最小单位整数**（12.34 CNY → `1234`），不是主单位小数；`金额(精确,原币)` 才是 `"12.34"` 规范十进制文本。每笔金额两列都写；超出 ±(2^53−1) 时只写精确文本并把 `数值状态` 标成“超限，仅精确文本”，数值格留空。
- 文本安全不是靠加 `'` 前缀：所有文本是 `t="inlineStr"`，`=1+1`、`+SUM(...)`、`@SUM(...)`、`-2+3`、前导 Tab 都是字面文本（openpyxl `data_type == 's'`，全文件 `data_type == 'f'` 的单元格数为 0）。这与 CSV 导出的 `'` 前缀约定不同，详见 notes。
- STORE（不压缩）是有意选择：实现简单、可逐字节核对；体积换兼容性。限制（ZIP32、32,767 字符、未做 20k 压测、日期为 ISO 文本等）以 notes 为准。
- **T23 的 “Excel/Numbers 实际打开” 尚未在本会话完成**：本机有 Excel 但受 CUA 应用审批限制，无法实际点开；不要把 openpyxl 通过等同于 Excel/Numbers GUI 通过。

## 边界

本原型只写入以下范围：`Prototypes/XLSX/**`、`Docs/research/XLSX_NOTES.md`。未修改 `Ledger/`、`Packages/`、`Package.swift`、其他文档；未 commit/push。
