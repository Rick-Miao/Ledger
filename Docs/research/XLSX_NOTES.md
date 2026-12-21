# Ledger XLSX 导出方案研究笔记（M0）

- 日期：2026-12-21（Asia/Shanghai）
- 角色：XLSX 导出研究（子任务 `task-2`，owner `xlsx`）
- 状态：**M0 原型已完成并通过本机自动化验证；尚未移入 LedgerCore / Xcode target；未 commit/push。**
- **后续状态（2026-12-21 19:03 追加）**：XLSX 已移入 `Packages/LedgerCore/Sources/LedgerCore/Export/` 并接入 `store.exportXLSX`/ExportView；实际列 schema 已扩展（分币种汇总与分类汇总均 17 列，含收入/冲回/退款/净额等，详见 Export 源码与 `Docs/TEST_REPORT.md`）。14 条 Export 测试、openpyxl 990 checks 等自动化验证通过；**Excel/Numbers GUI 实开与真实打印未验证**。本文旧原型列描述仅作 M0 调研历史。
- 写作范围：`Prototypes/XLSX/**`、`Docs/research/XLSX_NOTES.md`。未改 `Ledger/`、`Packages/`、`Package.swift`、其他文档。
- 对应 PRD：§11 DATA-02（Excel 行）、§5.1（金额）、§5.2（日期/时区）、§16.1（真实 OOXML+ZIP、无第三方依赖）、§18 T23、§19 M0、§20.4（导出共享业务定义）。
- 相关已有架构结论：[`Docs/ARCHITECTURE.md`](../ARCHITECTURE.md) §8（XLSX 行）、§11（STORE 与 Excel/Numbers 待 M4/M6 实测）。

---

## 0. 结论（给 lead 的 TL;DR）

1. **方案可行，建议采用纯 Swift 自研的最小 OOXML + ZIP(STORE) writer，不引入第三方库。**
   - `Prototypes/XLSX/Sources/XLSXWriter.swift`（887 行，Foundation only，无第三方代码）生成真实 `.xlsx`：ZIP32 + CRC-32 + UTF-8 标志 + 中央目录 + EOCD；SpreadsheetML 2006 包（workbook / worksheet / styles / `[Content_Types].xml` / rels / docProps）。
   - `Prototypes/XLSX/Sources/LedgerXLSXExporter.swift`（661 行）把 Ledger 四表 DTO 映射为工作簿；含安全整数判断、精确十进制文本、超限降级、net 溢出检查。**两文件可直接原样复制到 `Packages/LedgerCore/Sources/LedgerCore/Export/`，不需要改 `Package.swift`。**
2. **本机自动化验证全部通过：** Swift 6 + warnings-as-errors 编译 0 warning（Swift 5 模式也过）；内置 self-test 148 断言；`unzip -t` 3/3；`xmllint` 33/33 XML parts；openpyxl 3.1.5 + pandas 3.0.1 独立验证 **2215 checks / 0 failed**；macOS Apple Spotlight `Office.mdimporter` 3/3 解析并读回 docProps（**仅元数据，非 GUI 渲染**）；三个产物重复生成 SHA-256 完全一致；与当前 LedgerCore 现有 6 个源文件一起 `swiftc -typecheck` exit 0。
3. **四个 sheet、数值策略、文本安全、列宽/表头样式实测成立：**
   - 账单明细 19 列 / 9 行；账户资金变动 12 列 / 11 行；分币种收支汇总 11 列 / 2 行（CNY、AUD）；分类汇总 13 列 / 5 行。
   - 金额 = 币种最小单位整数（numeric）+ 精确文本列；超出 ±(2^53−1) 时 numeric 格留空、精确文本保留、`数值状态` 变为“超限，仅精确文本”并带琥珀色警告样式（`edge-cases.xlsx` 中 4 行）。
   - 所有文本 `t="inlineStr"`；`=1+1`、`=HYPERLINK(...)`、`+SUM(A1:A2)`、`-2+3`、`@SUM(A1:A2)`、前导 Tab 均被读回为字符串（`data_type == 's'`）；整个工作簿 `data_type == 'f'` 的单元格为 **0**。中文、引号、换行、XML 特殊字符、emoji、前后空格均逐字符 round-trip。
4. **两项尚未闭环（不要误报为通过）：**
   - **Excel / Numbers GUI 实开未验证。** 本机检测：Numbers 未安装；Microsoft Excel 16.118 **已安装**；LibreOffice 未安装。委派会话里 CUA `getApp("com.microsoft.Excel")` 返回 `APP_APPROVAL_UNAVAILABLE`（需根会话批准该应用），故没有实际点开；`qlmanage` 因环境沙箱 `sandbox initialization failed` 也无法生成预览。**T23 的 “Excel/Numbers 可正常打开” 仍需在获准的根会话或真机 Mac 上人工补验。**（详见 §7）
   - **20,000 笔 / T30 性能未测。** 原型只生成了 9 / 8 行样例；STORE 不压缩，20k 行体积可能达数十 MB，需在 M4/M6 前实测（详见 §8）。

---

## 1. 需求映射

| 来源 | 要求 | 本原型如何满足 / 证据 |
|---|---|---|
| DATA-02 | 真正的 `.xlsx`，至少含 4 个 sheet：账单明细、账户资金变动、分币种收支汇总、分类汇总 | 固定顺序/名称四表；OOXML + ZIP；openpyxl/pandas 可读；`unzip -t`/`xmllint` 通过（§6） |
| DATA-02 | 金额为数字单元格，币种列独立，无混币种总计 | numeric 列每行带币种列；`分币种收支汇总` 每币种一行，无“合计”行；金额最小单位整数 + 精确文本（§4.4） |
| DATA-02 | 超出电子表格安全数字精度的金额额外保留精确文本列，不可默默截断 | `±(2^53−1)` 内 numeric；超限 numeric 格留空、精确文本仍在、`数值状态` 显著警告（`edge-cases.xlsx`；§4.4/§6.5） |
| DATA-02 | 备注等作为纯文本、防公式注入；数值保持数值 | 全部文本 `t="inlineStr"`；无 `<f>`、无 sharedStrings；`= + - @ Tab` 前缀全为 `data_type 's'`；未改动原文（§4.6） |
| §5.1 | 持久化金额 Int64 minor units；禁止 Float/Double 参与账务/汇总 | DTO 金额全为 `Int64`；精确文本由 `UInt64` 整数除法/取余生成；openpyxl 验证无任何 float 单元格（§4.4/§4.5） |
| §5.2 | 报表统一时区、Gregorian、ISO 8601 | `occurredAt: Date` 由 exporter 按 `reportingTimeZoneIdentifier`（IANA）格式化 ISO 8601 带偏移；样例 `+08:00`；未自带日期序列数字（限制见 §8） |
| §16.1 | 纯 Swift、无第三方依赖、真实 OOXML+ZIP、受测试的最小 writer | 仅 `import Foundation`；STORE ZIP 自实现；2215 项自动检查 + 148 self-test；无包依赖 |
| §18 T23 | Excel/Numbers 可打开真实 XLSX | **部分证据**：ZIP/OOXML 合规 + openpyxl/pandas 实际加载；**Excel/Numbers GUI 实开未完成**（§7），不宣称 T23 全通过 |
| §19 M0 | 原型验证 XLSX 方案 | 本文 + 可运行原型 + 样例 + 验证日志 |
| §20.4 | 所有导出使用共享业务定义 | exporter 不重算交易/余额/汇总，只接收 LedgerCore 共享投影已算好的四组 DTO；样例 fixture 仅演示如何得到一致数字（§5.4） |
| §17 | 大导出不得阻塞 UI | API 为同步纯计算，建议 `Task.detached`/后台 actor 调用；未测 20k（§8） |

---

## 2. 交付物

| 路径 | 说明 |
|---|---|
| `Prototypes/XLSX/Sources/XLSXWriter.swift` | **可搬入 LedgerCore** 的通用 writer：ZIP32(STORE)+CRC32+OOXML+6 样式。`XLSXWorkbook`/`XLSXSheet`/`XLSXCell`/`XLSXColumn`/`XLSXCellStyle`/`XLSXError`/`XLSXWriter`。 |
| `Prototypes/XLSX/Sources/LedgerXLSXExporter.swift` | **可搬入 LedgerCore** 的四表映射：`LedgerXLSXExport` + 4 种 row DTO + `LedgerXLSXExporter` + `LedgerAmountText`。 |
| `Prototypes/XLSX/Sources/SampleFixture.swift` | 仅原型：合成样例（9 笔 CNY/AUD）、边界/文本安全、空结果；演示四表如何对账。**不要搬进 LedgerCore。** |
| `Prototypes/XLSX/Sources/SelfTests.swift` | 148 条断言（边界、错误、对账、样式、降级）。可改写为 `LedgerTests`。 |
| `Prototypes/XLSX/Sources/main.swift` | 原型工具：`--self-test` / `--out <dir>`。 |
| `Prototypes/XLSX/Scripts/verify_xlsx.py` | 独立验证（ZIP/XML/openpyxl/pandas/对账/边界/空导出）。 |
| `Prototypes/XLSX/Scripts/run_all.sh` | 一键复现（编译→self-test→生成→unzip→xmllint→openpyxl→hash）。 |
| `Prototypes/XLSX/out/ledger-export-sample.xlsx` | **主样例**（46,144 B；CNY+AUD；9 笔交易 / 11 postings / 2 币种行 / 5 分类行）。 |
| `Prototypes/XLSX/out/edge-cases.xlsx` | **边界与文本安全样例**（47,992 B；2^53−1、±2^53、Int64.min/max、JPY 0 位、KWD/BHD 3 位、公式前缀、引号、换行、控制字符、`_x000A_`）。 |
| `Prototypes/XLSX/out/empty-export.xlsx` | **空结果样例**（19,251 B；四个仅表头 sheet；无 AutoFilter、无零占位数值）。 |
| `Prototypes/XLSX/out/verification/` | 环境、编译、unzip、xmllint、openpyxl JSON/log、zipinfo、SHA-256、self-test 日志。 |
| `Prototypes/XLSX/README.md` | 原型快速说明与复现方式。 |
| `Docs/research/XLSX_NOTES.md` | 本文。 |

---

## 3. 数据契约：四个 sheet

导出顺序、名称固定（exporter 常量）：
`账单明细` → `账户资金变动` → `分币种收支汇总` → `分类汇总`。  
每表第 1 行为表头（冻结 + AutoFilter + 深青色表头）；第 2 行起为数据。列顺序见常量与 openpyxl 验证。

### 3.1 账单明细（19 列，一笔逻辑交易一行）

`交易ID`、`发生时间(ISO 8601)`、`类型`、`账户ID`、`账户名称`、`币种`、`金额(数值,最小单位)`、`金额(精确,原币)`、`目标账户ID`、`目标账户名称`、`目标币种`、`目标金额(数值,最小单位)`、`目标金额(精确,原币)`、`分类明细`、`标签`、`商家/交易对象`、`备注`、`关联ID`、`数值状态`。

- `金额` 是**主账户视角的带符号最小单位**：流入/收入/退款为正，支出/转账转出为负（与 `账户资金变动` 的 posting 符号一致）。样例：支出 `-1234` / 精确 `-12.34`；收入 `1800000` / `18000.00`；退款 `3000` / `30.00`。
- 转账：`目标账户*` / `目标金额*` 填收款端（其币种/最小单位）；同币种转账目标金额为正；跨币种转账两端各自币种（例：CNY −500.00 → AUD +105.00）。其他类型目标列为空。
- `分类明细` 为人类可读文本（如 `餐饮 36.00；日用 24.00`、`购物 30.00（退款冲减）`）；**不是**无损结构化字段，机器消费请使用 `分类汇总` 或 JSON 备份。
- `标签` = `tags.joined(separator: ", ")`；空数组 → 空单元格。
- `关联ID` 当前为**单个可选字符串**（如手续费→`txn-0005`、退款→`txn-0002`）。若未来一笔交易需多个关联，需扩展 DTO（§8）。
- `类型` 是调用方传入的本地化标签；exporter 不解析它，只透传。

### 3.2 账户资金变动（12 列，一条 posting 一行）

`交易ID`、`发生时间(ISO 8601)`、`交易类型`、`账户ID`、`账户名称`、`币种`、`资金变动(数值,最小单位)`、`资金变动(精确,原币)`、`方向`、`业务角色`、`备注`、`数值状态`。

- 每笔转账有**两行**（转出 + 转入）；跨币种转账两行币种/金额不同。拆分支出只有一条账户变动（与 PRD“账户资金仅改变一次”一致；分类拆在 `分类明细`/`分类汇总`）。
- `方向`：正数 `流入`、负数 `流出`、0 `无变动`。
- `业务角色` 是调用方传入的展示文本（样例：`支出 · 餐饮`、`转出 → 微信零钱（CNY）`、`转入 ← 招商银行储蓄卡（CNY）`、`支出（拆分） · 餐饮、日用`、`退款 · 购物`、`余额调整`）。
- 样例 11 行（9 笔交易：两笔转账各 2 行）。逐币种 posting 合计 CNY 1,658,466、AUD 10,500（`verify_xlsx.py` 校验）。

### 3.3 分币种收支汇总（11 列，每币种一行，绝不混币总计）

`币种`、`收入(数值,最小单位)`、`收入(精确)`、`支出(数值,最小单位)`、`支出(精确)`、`退款冲减(数值,最小单位)`、`退款冲减(精确)`、`净收支(数值,最小单位)`、`净收支(精确)`、`收支笔数`、`数值状态`。

- 口径：`收入`/`支出` 为毛额（正数）；`退款冲减` 为正数；`净收支 = 收入 − 支出 + 退款冲减`（负 = 净支出）。**转账、余额调整不计入收支**；`收支笔数` 只数 收入/支出/退款 事件。
- 样例 CNY：收入 1,800,000；支出 96,534（12.34+888.00+5.00+60.00）；退款冲减 3,000；净 1,706,466（17,064.66）；笔数 6。
- 样例 AUD：全 0、笔数 0（跨币种转入 105.00 不是收入）。**没有总计行**。
- 若某币种在本期只有转账/调整（如 AUD），仍保留该币种一行全 0，便于读者确认“有账户/有资金流但无收支”。

### 3.4 分类汇总（13 列，每币种每分类一行）

`币种`、`分类`、`分类方向`、`收入(数值,最小单位)`、`收入(精确)`、`支出(数值,最小单位)`、`支出(精确)`、`退款冲减(数值,最小单位)`、`退款冲减(精确)`、`净收支(数值,最小单位)`、`净收支(精确)`、`明细笔数`、`数值状态`。

- `分类方向` 为 `收入` 或 `支出`（分类固定方向）。
- `净收支 = 收入 − 支出 + 退款冲减`。样例：餐饮 支出 4,834 → 净 −4,834；购物 支出 88,800 − 退款 3,000 → 净 −85,800；工资 收入 1,800,000 → 净 +1,800,000。
- `明细笔数` 按**分配明细条数**计数（拆分支出贡献 2 条：餐饮 + 日用）。退款按原分类冲减并计入 `明细笔数`。
- 样例 5 行：餐饮、购物、日用、手续费、工资；净额合计 = 1,706,466 = CNY 净收支；收入/支出/退款合计也分别等于币种汇总（§6.6 自动对账）。
- 退款/收入冲回跨期可能使支出类分类的 `净收支` 为正（PRD T09 允许“净支出为负”）；此时 `分类方向` 仍为 `支出`，应结合 `净收支` 读。

### 3.5 `数值状态` 与安全范围

- 精确字符串（供脚本/UI 断言使用）：`LedgerXLSXExporter.numericStatusOK == "正常"`；`LedgerXLSXExporter.numericStatusOverflow == "超限，仅精确文本"`。
- 行级判定：该行**任一金额列**超出 ±(2^53−1) → 该行 `数值状态` = `超限，仅精确文本`（`XLSXCellStyle.warning`：琥珀底 `FFFFF2CC`、深红字 `FF9C0006`），此时**仅超出那一列**的 numeric 格留空；该行其他安全金额（常见为 0）照常 numeric。精确文本列始终完整。
- 计数（`收支笔数`、`明细笔数`）必须为 0...2^53−1，否则 exporter 抛错（合法数据不可能接近）。
- 顶部 `样本` 全为 `正常`；`edge-cases.xlsx` 的 `账单明细` 超限行为 `edge-0002 / edge-0003 / edge-0005 / edge-0006`。

---

## 4. 设计细节

### 4.1 为什么是 STORE ZIP

- 无第三方依赖前提下，deflate 自实现（或 `Compression` 框架与 ZIP 的 raw-deflate 对齐）复杂且易错；STORE 只需 CRC-32 + 长度 + 偏移，正确性可逐字节核对。
- 体积换兼容性：3 个样例 19–48 KB。20k 行未测，STORE 可能是几十 MB；若 M6 压测不可接受，再评估 deflate 或降列（§8/§9）。
- ZIP 实现：local file header（PK\x03\x04）+ payload + central directory（PK\x01\x02）+ EOCD（PK\x05\x06）；每条 entry 写 CRC-32（IEEE，0xEDB88320 反射表）、压缩/未压缩大小相等、UTF-8 通用标志位 11（0x0800）、固定 DOS 时间（取自 `properties.createdAt` UTC，2 秒粒度）。不使用 data descriptor、extra field、ZIP64。
- 上限主动失败：条目 > 65,535、单条/偏移/总长 > ZIP32 4 GiB 时抛 `XLSXError.archiveTooLarge`，不静默截断。这些极限未做大文件实测（§8）。
- 文件名全部 ASCII；仍设置 UTF-8 标志位（`zipfile` 断言 `flag_bits & 0x800`）。中文在 XML 内容中，实测正常。

### 4.2 OOXML 包结构（每个工作簿 11 个 part）

```
[Content_Types].xml
_rels/.rels
docProps/core.xml          # 标题、范围/筛选 subject、敏感提示 description、creator、时间
docProps/app.xml           # Application = Ledger XLSXWriter (pure Swift); 标题/工作表列表
xl/workbook.xml            # 4 sheets; 中文表名; activeTab=0; calcPr
xl/_rels/workbook.xml.rels # rId1..4 -> worksheets/sheetN.xml; rId5 -> styles.xml
xl/styles.xml              # 6 cellXfs、3 fonts、4 fills、2 borders、1 custom numFmt
xl/worksheets/sheet1.xml   # 账单明细
xl/worksheets/sheet2.xml   # 账户资金变动
xl/worksheets/sheet3.xml   # 分币种收支汇总
xl/worksheets/sheet4.xml   # 分类汇总
```

- **无 `xl/sharedStrings.xml`**：所有文本为 inline string：`<c r="Q2" t="inlineStr" s="0"><is><t xml:space="preserve">…</t></is></c>`。无 `<f>`、无 `t="s"` 单元格（verify 逐 part 检查）。
- **无 theme、无 calcChain、无 table 部件**：最小包。Excel GUI 未实开，theme 缺省是否触发修复提示尚未直接观察；openpyxl/pandas 正常。若 Excel 实开发现问题，优先补 `xl/theme/theme1.xml` 与对应 rel/content-type（不影响 API）。
- XML 声明统一 `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>`；全文件 `\n` 换行；UTF-8 无 BOM。
- 关系：workbook rels 的 sheet rId 与 workbook `<sheet r:id>` 一一对应；根 rels 指向 workbook、core、app；`[Content_Types].xml` 覆盖 workbook/styles/4 sheets/core/app，`Default` rels/xml。
- `xl/workbook.xml`：`<workbookPr date1904="false"/>`、`<bookViews>`、`<sheets>`、`<calcPr calcId="191029"/>`。不写任何公式，无 calcChain。

### 4.3 样式、列宽、冻结、AutoFilter

- 6 个 `cellXfs`（索引即 `XLSXCellStyle.rawValue`）：
  | # | 用途 | numFmt | 关键样式 |
  |---|---|---|---|
  | 0 | body | 0 General | Calibri 11 / 深灰字 `FF1F2933` / 细边框 `FFD5DEE3` / 顶端对齐 / 自动换行 |
  | 1 | header | 0 | 加粗白字 `FFFFFFFF` / 实心深青 `FF1F4E5F` / 居中 / 换行 / 细边框 |
  | 2 | integer（非负金额） | 3（`#,##0`） | 右对齐 / 顶端 / 细边框 |
  | 3 | signedInteger（带符号金额、净额） | 164（`#,##0;[Red]-#,##0`） | 负数红色 / 右对齐 / 细边框 |
  | 4 | count（笔数） | 1（`0`） | 右对齐 / 细边框 |
  | 5 | warning（超限状态） | 0 | 琥珀底 `FFFFF2CC` / 深红字 `FF9C0006` / 换行 / 细边框 |
- 细边框在**每个数据格**（含留空 styled cell）上，所以超限 numeric 留空后表格边框仍连续。
- 表头行高 36pt、`customHeight=1`；数据行未显式设高（自动适配；超长换行在部分查看器可能需手动调行高，§8）。
- 列宽按内容逐列 `customWidth=1`（见 `verify_xlsx.py` 中 `TX_WIDTHS/MV_WIDTHS/CUR_WIDTHS/CAT_WIDTHS` 与 `check_header_and_layout`，全部宽度被断言）。例：账单明细 A=13、B=25、G=21、H=17、Q=46、S=24；汇总表金额列 21–25、状态列 24。
- `sheetViews`：`showGridLines="0"`、`pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"` → openpyxl `freeze_panes == "A2"`；仅第 1 个 sheet `tabSelected="1"`。
- `autoFilter ref="A1:<last><lastRow>"`：仅在有数据行时输出（空结果没有过滤器）；openpyxl 断言分别为 `A1:S10` / `A1:L12` / `A1:K3` / `A1:M6`；`edge` 为 `A1:S9` 等；空结果为 `None`。
- `pageMargins` 0.5/0.5/0.6/0.6/0.3/0.3（仅打印边距；无 print titles/缩放设置）。
- 样式固定，不暴露自定义样式 API；需要新增样式时在 `XLSXCellStyle` 加 case 并同步 `stylesXML` 与 `cellXfs count`，属小改动。

### 4.4 数值安全策略（核心）

**两列成对：numeric（最小单位、整数）+ exact text（主单位规范十进制）。**

- `numeric` 仅当 `|n| <= 9,007,199,254,740,991`（2^53−1）才写 `<c><v>n</v></c>`；写的是 **Int64 minor units 整数字面量**（无小数点、无千分位、无指数）。如 12.34 CNY → `1234`，JPY 100 → `100`，10.123 KWD → `10123`。
- **`XLSXWriter` 自身也强制该约束**：`XLSXCell.integer(9_007_199_254_740_992)`、`Int64.max/min` 等会被 `XLSXError.integerOutOfSafeRange` 拒绝（self-test 覆盖 4 个方向），绝不写出不安全 numeric。exporter 在调用前用 `LedgerAmountText.isSafeNumeric` 分流，所以不会触发该错误。
- 超限时 exporter **只把该值的 numeric 格留为带数值样式的 blank**（不是填 0，不是四舍五入成邻值，不是写成文本到 numeric 列）；exact text 完整保留。`数值状态` 行级警告。
- 精确文本永不丢失：**所有金额行都有**精确文本列，不只超限行。数字来源是 `Int64`（或 `UInt64` 幅值），经 10 的幂整数除/取余格式化；**全程不使用 Float/Double/Decimal**（`LedgerAmountText`）。测试覆盖 `Int64.min` 用 `magnitude` 避免取反溢出：`-9223372036854775808 / 10^2 → "-92233720368547758.08"`。
- 展示语义：`数值列` 利于 Excel 汇总/筛选（币种已分列，不混币种求和）；`精确列` 供人读与严格校验；若要得到主单位，按币种指数除以 10^e（或直接读精确列）。**不写主单位浮点 numeric**（0.1 等不可精确表示，且会引入舍入/求和噪声）。
- 汇总 net 用 `subtractingReportingOverflow` / `addingReportingOverflow` 检查，溢出抛 `LedgerXLSXExportError.amountOverflow`；`收入/支出/退款冲减` 要求非负，否则抛 `negativeAggregate`；笔数非法抛 `invalidCount`；币种指数仅接受 0...6（当前 `CurrencyCatalog` 为 0...3），否则 `invalidCurrencyExponent`。
- openpyxl 验证：三个工作簿**没有任何 float 值**；所有数值单元格为 int；最大绝对值：sample 1,800,000；edge 9,007,199,254,740,991；empty 0 个数值。

### 4.5 精确十进制文本算法（`LedgerAmountText.string(fromMinor:exponent:)`）

```text
sign = minor < 0 ? "-" : ""
magnitude = minor.magnitude            // UInt64，Int64.min 安全
divisor = 10^exponent
whole = magnitude / divisor; fraction = magnitude % divisor
fraction 左侧补 0 到 exponent 位；exponent == 0 时无小数点
```

实例（self-test 148 条中覆盖）：

| minor | exp | 输出 |
|---:|---:|---|
| 1234 | 2 | `12.34` |
| -1234 | 2 | `-12.34` |
| 0 | 2 | `0.00` |
| 5 | 3 | `0.005` |
| 10 | 2 | `0.10` |
| 100 | 0 | `100` |
| 10123 | 3 | `10.123` |
| 9007199254740991 | 2 | `90071992547409.91` |
| 9007199254740992 | 2 | `90071992547409.92` |
| Int64.max | 0 | `9223372036854775807` |
| Int64.max | 3 | `9223372036854775.807` |
| Int64.min | 2 | `-92233720368547758.08` |

`string()` 的 precondition 是 exponent 0...18；exporter 在调用前限制 0...6。`exporterSupportedExponents` 公开常量。

### 4.6 文本安全 / 公式注入

**结论：XLSX 里不需要对文本加 `'` 或零宽字符；正确做法是让单元格类型为 inline string。** 这与 CSV 导出（`Docs/ARCHITECTURE.md` 规定危险前导加 `'`）不同：CSV 由 Excel 导入时把 `=...` 解析为公式，必须在文本层中和；XLSX 有显式 cell type，`t="inlineStr"` 不是公式，强行加 `'` 会改坏数据并破坏导出/导入保真。**CSV 与 XLSX 的文本安全策略应在文档中分别说明。**

`XLSXXML.cellText(raw)` 三层处理：

1. **XML 1.0 清洗**：`\r\n`、裸 `\r` → `\n`；XML 1.0 禁止的标量（`U+0000...U+0008`、`U+000B`、`U+000C`、`U+000E...U+001F`、`U+FFFE/U+FFFF`）→ `U+FFFD`（可见替换，不静默丢弃）。`\t`、`\n` 保留。
2. **OOXML ST_Xstring 控制字转义**：文本里若**字面**出现 `_xHHHH_`（`x`/`X` + 4 hex + `_`），把开头 `_` 改为 `_x005F_` → `_x005F_xHHHH_`。否则 Excel 会把用户的字面量解码成控制字符（数据被改）。样例 `edge-0006` 的标签 `_x000A_` 在磁盘上即写作 `_x005F_x000A_`。
3. **XML 实体转义**：`& < > " '` → `&amp; &lt; &gt; &quot; &apos;`（元素内容与属性共用，属性也安全）。每个 `<t>` 都带 `xml:space="preserve"`，前后空格不丢。

**安全效果（openpyxl 3.1.5 实测）：**
- 主样例 4 个不同前缀备注：`+86 138-0000-0000 预订早餐；老板说“马上好”`（Q2）、`= 36.00 + 24.00\n超市采购…`（Q8）、`-30.00 已退回信用卡；"7 天无理由"售后`（Q9）、`@现金盘点：实际 20.00，校准差额 +20.00`（Q10）→ 全 `data_type == 's'`，值逐字符一致。
- 边界样例 `=1+1`、`=HYPERLINK("http://example.invalid","点我")`、`+SUM(A1:A2)`、`-2+3`、`@SUM(A1:A2)`、`\t=1+1 前导制表符`、以及以 `=SUM(...)` 开头的标签 → 全 `data_type == 's'`。
- 主样例共 24 个“以 `= + - @ Tab` 开头”的文本格（8 个备注 × 2 张表 + 负号金额精确文本）；边界样例 30 个；**全部 `data_type == 's'`**；三个工作簿 `data_type == 'f'` 的单元格数 = **0**；所有 XML part 无 `<f>` 元素、无 `t="s"` shared-string 单元格。
- 其他：中文、中文引号 `“”‘’`、ASCII `" '`、`& < >`、emoji 🍜、前后空格、前导 Tab、LF 换行均 round-trip；`U+0001 → U+FFFD`；`\r\n → \n`；长文本 236 字保留。
- **openpyxl 不反转义 ST_Xstring**：`edge-0006` 标签用 openpyxl 读回是 `_x005F_x000A_`，不是 `_x000A_`。这是 openpyxl 3.1.5 的读取限制（`openpyxl.utils.escape.unescape` 只用于 table/header/footer/filter，不用于 string cell），不是文件错误。按 OOXML 规范 Excel 打开应显示字面 `_x000A_`，但**尚无 Excel GUI 实开证据**（§7）。若 lead 更看重 openpyxl 往返一致而愿意接受 Excel 对字面 `_xHHHH_` 的解码风险，可去掉第 2 层转义（一行开关），但当前选择是规范优先。
- 长度：单格文本超过 32,767 UTF-16 code units（Excel 限制）时 `XLSXWriter` 抛 `XLSXError.textTooLong`，绝不静默截断；32,767 整通过（self-test 有 32,767 CJK 接受、32,768 拒绝）。**未实现自动拆分/截断策略**：调用方（导出层）若遇超长备注需决定拆分续行或显式截断并提示（§8）。
- 超链接：不生成 `<hyperlink>` / 关系；URL 文本保持纯文本（也避免外部链接安全面）。
- 未发现通过 XML 属性注入的路径：表名/标题等属性文本走 `XLSXXML.attribute` 转义；表名另做 Excel 命名限制校验。

### 4.7 日期与时区

- DTO `occurredAt: Date`；exporter 用 `ISO8601DateFormatter`（`timeZone = TimeZone(identifier: meta.reportingTimeZoneIdentifier)`，`formatOptions = [.withInternetDateTime]`）生成 `yyyy-MM-ddTHH:mm:ss±HH:mm` 文本。例 `2026-11-01T09:05:00+08:00`。时区标识非法 → `LedgerXLSXExportError.invalidReportingTimeZone`。**所有行用同一个报表时区**（PRD §5.2）。
- 日期是**文本**不是 Excel 日期序列数字：避免 1900 闰年 bug、时区/序列换算与浮点；可读、可复制、无区域设置歧义。
- 代价：Excel 按文本排序时，同一偏移下字典序≈时间序；跨 DST 偏移变化（如 `+10:00` / `+11:00`）时字典序可能不等于时间序。需要排序/透视可在后续版本加数值日期列；本版未加（§8）。
- 秒精度输出；亚秒被截断（账务时间通常无需显示亚秒，UUID/顺序由 `交易ID` 保留）。`交易ID` 为主键。
- `generatedAt` 写 `docProps` created/modified（UTC `...Z`）与 ZIP DOS 时间（UTC 分量）；样例固定为 2026-12-21，便于可重复验证。

### 4.8 确定性与体积

- 相同 `XLSXExport`（含固定 `generatedAt`）重复生成字节完全相同：实测两次 `--out out` 后 SHA-256 一致（`d4336a76…` / `b02b9940…` / `4af7d5e4…`）。无当前时间、无随机、无字典遍历顺序泄漏（所有数组按调用方顺序/固定顺序）。
- 体积（STORE，近似未压缩）：主样例 46,144 B（其中 sheet1 13,923 B、sheet2 13,167 B、sheet3 3,393 B、sheet4 6,286 B、styles 2,537 B）；边界 47,992 B；空 19,251 B。空文件的大头是 styles/docProps/4 个表头。
- 未做 20k 压测/优化；导出是**整包在内存**构建（XML strings → Data → ZIP Data；`write(to:)` 再原子落盘）。20k × 19 列的 XML 可能 20–40 MB 量级、峰值内存更高；若 T30 指标严格，考虑流式写临时文件、deflate、裁剪列/共享字符串，或分 sheet 导出（§8/§9）。

### 4.9 校验与错误（写前失败，不产半成品）

- `XLSXWriter.write` 在构建字节前校验全部 sheet/rows/cells；任何错误在返回 Data 前抛出，不会写出部分 ZIP。
- `XLSXError` 覆盖：无 sheets、无列、sheet 名非法（空 / >31 UTF-16 / `[]:*?/\` / 首尾 `'` / 控制字符 / 纯空白）、重名（大小写不敏感）、行数 > 1,048,575 数据行（Excel 上限 1,048,576 含表头）、列数 > 16,384、行宽 > 列数、文本 > 32,767 UTF-16、integer 超 ±(2^53−1)、列宽非有限或不在 1...255、ZIP32 限制。超宽列/超长文本等都有 self-test。
- 短行允许：少于列数的行以 styled blank 补齐（不会错位）。
- 空 sheet 允许：仅表头；`autoFilter` 自动不输出；openpyxl `max_row == 1`、`max_column == 列数`、`auto_filter.ref is None`。PRD “空结果仍可导出含表头/空汇总的文件”满足（汇总 sheet 0 行 → 仅表头）。
- `XLSXSheet.autoFilter`、`freezeHeader` 可关；本 Ledger exporter 固定开启。
- 没有做：XLSX 加密/签名/密码、宏（`xlsm`）、条件格式、数据验证、合并单元格、图形/图表、表格对象（ListObject）、批注、打印标题、筛选视图、外部链接。

---

## 5. 可集成 API

### 5.1 放置位置与命名

建议原样复制（不改一行）到 `Packages/LedgerCore/Sources/LedgerCore/Export/`：

```
Packages/LedgerCore/Sources/LedgerCore/Export/XLSXWriter.swift
Packages/LedgerCore/Sources/LedgerCore/Export/LedgerXLSXExporter.swift
```

- 当前 `Package.swift` 的 `LedgerCore` target `path = "Packages/LedgerCore/Sources/LedgerCore"`，会自动收录该目录下 `.swift`；**无需修改 Package.swift**。
- 已检查现有 `Packages/LedgerCore/Sources/LedgerCore` 中没有 `XLSX*` / `LedgerAmountText` / `LedgerXLSX*` 命名冲突。
- **集成预检已做**：把这两个文件与当时 LedgerCore 的 6 个现有源文件（`LedgerCore.swift`、`Money/Currency.swift`、`Money/Money.swift`、`Time/ReportingCalendar.swift`、`Models/Entities.swift`、`Models/DeterministicID.swift`）一起 `swiftc -typecheck -swift-version 6` → **exit 0**。仓库在多人并行修改中，正式合入后需重跑 `swift test` 与 Xcode build。
- 建议集成测试放到 `LedgerTests/XLSXWriterTests.swift`（移植 `SelfTests.swift` 中不依赖 fixture 的断言 + 四表映射断言）；不要依赖外部 Python（openpyxl 验证留在本原型/CI 脚本）。

### 5.2 公开 API 摘要

**通用 writer（`XLSXWriter.swift`）**

```swift
public struct XLSXDocumentProperties { title, subject, description, creator, keywords, createdAt }
public enum XLSXCellStyle: Int { body=0, header=1, integer=2, signedInteger=3, count=4, warning=5 }
public struct XLSXCell { enum Value { blank, text(String), integer(Int64) }; style: XLSXCellStyle? }
    static func text(_:style:) / integer(_:style:) / blank(style:)
public struct XLSXColumn { title, width }          // width 1...255
public struct XLSXSheet { name, columns, rows, freezeHeader=true, autoFilter=true }
public struct XLSXWorkbook { properties, sheets }
public enum XLSXError: Error, Equatable, CustomStringConvertible { ... }
public enum XLSXWriter {
    static let safeIntegerLimit: Int64 = 9_007_199_254_740_991
    static let maxRowsPerSheet = 1_048_576; maxColumnsPerSheet = 16_384; maxCellTextLength = 32_767; maxSheetNameLength = 31
    static func write(_ workbook: XLSXWorkbook) throws -> Data
    static func write(_ workbook: XLSXWorkbook, to url: URL) throws
}
```

**Ledger 映射（`LedgerXLSXExporter.swift`）**

```swift
public enum LedgerAmountText {
    static let exporterSupportedExponents = 0...6
    static func string(fromMinor: Int64, exponent: Int) -> String   // 精确十进制，无浮点
    static func isSafeNumeric(_ minor: Int64) -> Bool
}
public struct LedgerXLSXExportMeta { reportTitle, scopeDescription, reportingTimeZoneIdentifier, generatedAt, creator }
public struct LedgerXLSXTransactionRow { id, occurredAt, kind, accountID, accountName, currencyCode, currencyExponent, amountMinor,
    targetAccountID?, targetAccountName?, targetCurrencyCode?, targetAmountMinor?, targetCurrencyExponent?,
    categoryDetail?, tags:[String], counterparty?, note?, linkedTransactionID? }
public struct LedgerXLSXAccountMovementRow { transactionID, occurredAt, transactionKind, accountID, accountName, currencyCode,
    currencyExponent, amountMinor, role, note? }
public struct LedgerXLSXCurrencySummaryRow { currencyCode, currencyExponent, incomeMinor, expenseMinor, refundMinor, transactionCount }
public struct LedgerXLSXCategorySummaryRow { currencyCode, currencyExponent, categoryName, direction, incomeMinor, expenseMinor,
    refundMinor, entryCount }
public struct LedgerXLSXExport { meta, transactions, movements, currencySummaries, categorySummaries }
public enum LedgerXLSXExportError: Error, Equatable, CustomStringConvertible { invalidReportingTimeZone, invalidCurrencyExponent,
    negativeAggregate, amountOverflow, invalidCount, missingTargetCurrencyExponent }
public enum LedgerXLSXExporter {
    static let transactionSheetName = "账单明细"; movementSheetName = "账户资金变动"
    static let currencySummarySheetName = "分币种收支汇总"; categorySummarySheetName = "分类汇总"
    static let numericStatusOK = "正常"; numericStatusOverflow = "超限，仅精确文本"
    static func data(for export: LedgerXLSXExport) throws -> Data
    static func write(_ export: LedgerXLSXExport, to url: URL) throws
    static func workbook(for export: LedgerXLSXExport) throws -> XLSXWorkbook
}
```

- 所有 DTO 为 `Sendable` 值类型；`XLSXWriter`/exporter 为纯 enum static 函数，无共享可变状态，可从后台任务调用。`ISO8601DateFormatter` 每次调用新建（非全局共享）。
- 公开常量的字符串（表名、状态）可被测试/UI 复用，避免硬编码漂移。

### 5.3 最小使用示例

```swift
import Foundation
// 同一 LedgerCore module 内直接调用，无需 import LedgerCore

let meta = LedgerXLSXExportMeta(
    reportTitle: "Ledger 账单导出｜2026年11月",
    scopeDescription: "账期 2026-11-01 00:00 至 2026-12-01 00:00（Asia/Shanghai）；筛选：全部账户、全部币种、全部分类、全部类型",
    reportingTimeZoneIdentifier: settings.reportingTimeZoneID,   // 例 "Asia/Shanghai"
    generatedAt: Date(),
    creator: "Ledger"
)
let export = LedgerXLSXExport(
    meta: meta,
    transactions: rowsFromSharedProjection.transactions,        // [LedgerXLSXTransactionRow]
    movements: rowsFromSharedProjection.movements,
    currencySummaries: rowsFromSharedProjection.currencySummaries,
    categorySummaries: rowsFromSharedProjection.categorySummaries
)

// 纯计算，放后台；不要在主 actor 上跑大导出
let data = try LedgerXLSXExporter.data(for: export)             // 或 try ...write(export, to: tempURL)
// 调用方：写入受保护临时目录 → 系统分享 → 清理；锁屏/未解锁禁止导出；生成前提示范围/行数/敏感信息
```

`SampleFixture.swift` 只是 fixture 推导：从 9 笔合成交易推导出四组 DTO，并让四表数字互相对账；**生产不要复制它**。

### 5.4 映射清单（LedgerCore 共享投影 → DTO）

接入时建议按以下顺序确认；以下命名的已有类型来自当前 LedgerCore 源文件，实际字段以合入时为准：

1. **报表范围/筛选**：由 `ReportingCalendar` 与账单统一 filter 得到区间和筛选，写入 `meta.scopeDescription`（+ 行数）。exporter 不自行过滤；调用方必须只喂入筛选后的交易。时间区间左闭右开由领域层保证。
2. **时区**：`meta.reportingTimeZoneIdentifier` = 设置中的报表时区；所有 `occurredAt` 用同一时区格式化（exporter 负责）。非法 IANA id 抛错。
3. **币种指数**：`currencyExponent = CurrencyCatalog.currency(for: code)?.minorUnit`（当前 `Currency.minorUnit` 取 0...3；exporter 接受 0...6）。未知币种不可静默按 2 位处理——应由领域层先拒绝/修复；不要用 `CurrencyCatalog.displayCurrency` 的回退 2 位来做导出。
4. **金额换算**：领域层金额已是 `Int64` minor units；**不要**经 `Double`/`Decimal` 再转。`amountMinor` 为带符号（主账户视角）：
   - 支出 = 负的支出额；收入 = 正的收入额；退款 = 正的回款额；余额调整 = 带符号差额；转账 = 转出方为负、`targetAmountMinor` 为转入方正数、各用各自币种/指数。
   - 分拆支出：`amountMinor` 是账户总额（负），`categoryDetail` 由分配明细拼出。
   - `categoryDetail` 建议由领域层按展示规则生成（如 `分类名 金额`，退款加“（退款冲减）”，多项以 `；` 分隔）。exporter 只透传。
   - `tags` 传原始标签数组，由 exporter `", "` 连接；`counterparty`、`note`、`linkedTransactionID` 透传；空 → 空单元格（前后空格保留）。
5. **账户资金变动**：从有效 `Posting` 逐条映射，**不要**从 `账单明细` 二次推导；转账有两条 posting 就写两行。`role` 是展示文案（可复用账单类型 + 分类名 + 转入/转出对象）。
6. **分币种收支汇总**：喂入共享统计结果（与屏幕/PDF/CSV 同一投影）。口径必须与 §3.3 一致：收入/支出毛额、退款冲减、净额、`收支笔数` 只算收入/支出/退款。exporter 只做 net 算术与溢出检查，不重算。
7. **分类汇总**：喂入共享分类统计结果（与统计页一致）。同币种 + 分类一行；`entryCount` 为分配明细条数。退款/冲回按原分类冲减（PRD T09）。
8. **排序**：exporter 保留输入顺序。建议：账单明细按发生时间（+稳定 ID）；资金变动按发生时间 + posting 序；币种按本位币优先/目录顺序；分类按主数据 sortOrder。样例：CNY→AUD；餐饮→购物→日用→手续费→工资。
9. **空结果**：四个数组都传 `[]`（不要传 nil 省略）；仍生成四个表头 sheet。`scopeDescription` 建议写明“0 笔”。
10. **关联 ID**：当前单 `linkedTransactionID` 只够单关联（手续费/单笔退款）。多关联（如多笔退款/结算）需扩展 DTO 为数组/拼接串，或放 JSON 字段；列为已知限制。

### 5.5 调用位置、线程、文件生命周期（PRD 约束）

- **调用位置**：导出功能服务（`ExportService`/`XLSXReportProjection` 层）→ 生成 `LedgerXLSXExport`；SwiftUI/ViewModel 不拼行。生成前显示范围、行数、敏感提示（PRD DATA-02）；这些是 UI/服务层职责，原型不包含。
- **线程**：`data(for:)` 是同步 CPU 计算（无 I/O）；建议 `Task.detached(priority: .userInitiated)` 或专用后台 actor；完成后回 MainActor 更新 UI。不要在主 actor 上跑大导出（PRD §16.1）。
- **文件**：`XLSXWriter.write(_:to:)` 用 `Data.write(options: .atomic)`。App 层应写入受保护临时目录（如 `FileManager.default.temporaryDirectory` 下专用子目录，`isExcludedFromBackup`/文件保护按项目规范），分享完成后清理（PRD DATA-02/§14）。原型不自动清理、不自动起分享面板。
- **锁屏/隐私**：PRD 要求锁屏/未解锁禁止导出、导出前用户主动确认；这些门禁在服务/UI 层实现，writer 无状态可复用；不要绕过。
- **敏感信息**：docProps 含范围、筛选与“含敏感财务信息”提示（metadata 会随文件走）；不写密码/Keychain/生物识别数据。文件本身未加密——若需外部加密分享，按 PRD 另行提示。

### 5.6 建议补的测试（合入时）

- 把 `SelfTests.swift` 中通用 writer 断言（安全整数边界、sheet 名、32,767 文本、列宽、错误、ZIP 签名）与 exporter 断言（对账、超限降级、溢出）移植到 `LedgerTests/XLSXWriterTests.swift`。
- 增加真实 LedgerCore 投影 → 四表映射的集成测试：构造一组 T01–T12 类场景（转账/跨币种/退款/拆分/调整/分币种），断言四表数字与 §6.6 相同口径对账；验证 `Int64` 金额不经过浮点。
- 回归：全表遍历 `data_type` 不可用（测试侧无 openpyxl），可改为断言生成的 XML 不含 `<f`/`t="s"`、含 `t="inlineStr"`、安全整数；或在 macOS CI 保留 `verify_xlsx.py` 外部验证。
- 若修改样式/DTO/表名，记得同步 `verify_xlsx.py` 的 headers/widths/expected maps（当前强断言表头字符串与列宽）。

---

## 6. 实测证据

### 6.1 环境（`out/verification/environment.txt`）

| 项 | 值 |
|---|---|
| 时间 | 2026-12-21 17:57–17:59 +08:00 |
| macOS | 27.3（26C62），arm64 |
| Xcode | 27.3（27C47） |
| Swift | Apple Swift 6.4.4（swiftlang-6.4.4.3.6） |
| unzip | UnZip 6.00（20 Apr 2009，Apple 修改版） |
| xmllint | libxml 21504（`/Users/xiaobei/miniforge3/bin/xmllint`） |
| Python | 3.12.14（`load_workspace_dependencies` bundled） |
| openpyxl / pandas | 3.1.5 / 3.0.1 |
| 应用 | Numbers **未安装**；Microsoft Excel **16.118 已安装**；LibreOffice 未安装 |
| 网络/安装 | 未安装任何依赖；未改系统 |

### 6.2 产物与哈希（`out/verification/sha256.txt`）

| 文件 | 字节 | SHA-256 |
|---|---:|---|
| `out/ledger-export-sample.xlsx` | 46,144 | `d4336a76cc40ea824f7a562ad7d9e4a27cb49d1b906f6ea2adcca54f1b43d3c1` |
| `out/edge-cases.xlsx` | 47,992 | `b02b9940e5fb36361627918af45597080a2d26c1f1efc7d54ad91ce6e64e95d6` |
| `out/empty-export.xlsx` | 19,251 | `4af7d5e40094b596891e41c0b7a8983f3a4b23fc3f8499559d88165b2cb39798` |

重复运行 `--out out` 两次，三个哈希完全一致（确定性）。样例维度：
- 主样例：`账单明细` 10×19（含表头）、`账户资金变动` 12×12、`分币种收支汇总` 3×11、`分类汇总` 6×13。
- 边界：9×19、9×12、8×11、8×13。
- 空：1×19、1×12、1×11、1×13。

### 6.3 命令与结果

```bash
cd Prototypes/XLSX
bash Scripts/run_all.sh
```

| 步骤 | 结果 | 日志 |
|---|---|---|
| Swift 6 编译（`-O -swift-version 6 -warnings-as-errors -module-cache-path out/.swift-module-cache`） | exit 0，0 warning | `out/verification/compile.log` |
| Swift 5 模式复编（同一命令改 `-swift-version 5`） | exit 0，0 warning | `out/verification/compile-swift5.log` |
| `./out/bin/xlsx-tool --self-test` | `SELF-TEST OK — 148 assertions passed` | `out/verification/selftest.log` |
| `./out/bin/xlsx-tool --out out` | 写出 3 个 xlsx；再次 148 断言通过 | `out/verification/generate.log` |
| `unzip -t` ×3 | 3/3 `No errors detected in compressed data` | `out/verification/unzip-test.log` |
| `xmllint --noout` 每个 XML/rels（`unzip -p` 管道） | **33/33** well-formed（3 档 × 11 part） | `out/verification/xmllint.log` |
| `zipinfo` / `zipinfo -v` | 11 entries/档；全部 `stor`；CRC、偏移、EOCD 正常 | `out/verification/zipinfo*.txt` |
| `python3 Scripts/verify_xlsx.py` | **RESULT: PASS — 2215 checks passed, 0 failed** | `out/verification/openpyxl.log` + `openpyxl-report.json` |
| `mdimport -t -d1` ×3 + `mdls`（Apple Spotlight Office.mdimporter） | **3/3** imported，各 34 attributes；读回 title/subject/description/author 正确（仅元数据解析，不是渲染器） | `out/verification/spotlight.txt` |
| `shasum -a 256` | 见 §6.2 | `out/verification/sha256.txt` |

补充说明：`unzip -p` 会把 `[Content_Types].xml` 的方括号当 wildcard，脚本里做了转义（`\[Content_Types\].xml`）后才能送进 xmllint。这是 shell 工具行为，不是文件问题。

### 6.4 openpyxl / pandas 断言证据（节选，完整在 `openpyxl-report.json`）

- `load_workbook(..., data_only=False)` 成功；主样例 `sheetnames == ['账单明细','账户资金变动','分币种收支汇总','分类汇总']`；pandas `read_excel(sheet_name=None)` 形状 = `[(9,19),(11,12),(2,11),(5,13)]`；空导出 = `[(0,19),(0,12),(0,11),(0,13)]`；边界 = `[(8,19),(8,12),(7,11),(7,13)]`。
- 表头：
  - `A1` 值 `交易ID`；`font.bold == True`；`font.color.rgb == 'FFFFFFFF'`；`fill.fill_type == 'solid'`、`fill.fgColor.rgb == 'FF1F4E5F'`；`alignment.horizontal == 'center'`、`vertical == 'center'`、`wrap_text == True`；行高 `36`；细边框。
  - 四个表的全部 55 个表头单元格都按此断言；列宽逐列断言（见 `check_header_and_layout`）。
  - `ws.freeze_panes == 'A2'`；`ws.auto_filter.ref == 'A1:S10'`（主样例）；`ws.sheet_view.showGridLines is False`；`ws.dimensions == 'A1:S10'`。
- 数值/文本类型：
  - `G2` = `-1234`（`int`，`data_type 'n'`，`number_format '#,##0;[Red]-#,##0'`）；`H2` = `'-12.34'`（`str`，`data_type 's'`）；`Q2` 备注 `'...'`（`'s'`）；`S2` = `'正常'`（`'s'`）。
  - `分币种收支汇总!B2` number_format `#,##0`；`J2` = `0` 格式、`J2 == 6`；`分类汇总!A2` 无表头 fill（body 不带填充）。
  - 整个工作簿：**0 个 float、0 个 `data_type 'f'`、所有数值 int 且 |v| ≤ 9007199254740991**；主样例 57 个数值格，最大 1,800,000；边界 66 个数值格，最大 9,007,199,254,740,991；空 0 个数值格。所有非空文本 `data_type == 's'`。
- **Apple 独立解析器（补充，不是 GUI 证据）**：`mdimport -t -d1` 对三档文件均报告 “Imported … of type `org.openxmlformats.spreadsheetml.sheet` with plugIn `/System/Library/Spotlight/Office.mdimporter`”，每档 34 attributes；`mdls` 读回 `kMDItemTitle = Ledger 账单导出｜2026年11月`、`kMDItemSubject` = 导出范围与筛选、`kMDItemDescription` = 敏感提示+安全整数说明、`kMDItemAuthors = (Ledger)`。这证明 macOS 自带 Office 元数据导入器能识别包结构/docProps；**不能**证明 Excel/Numbers 的布局渲染或无修复弹窗。
- 主样例文本：Q2/Q8/Q9/Q10 前缀备注、`“双引号”`、`A&B 早餐店`、LF 换行、`购物 30.00（退款冲减）`、`餐饮 36.00；日用 24.00`、`target` 105.00/AUD 等全部等于 fixture 期望（`verify_xlsx.py` 的 `SAMPLE_TX`/`SAMPLE_NOTES`/`SAMPLE_CATEGORY_DETAIL`/`SAMPLE_MOVEMENTS`）。
- 警告样式：`edge-cases.xlsx` `账单明细!S3` = `超限，仅精确文本`，`fill.fgColor.rgb == 'FFFFF2CC'`、`font.color.rgb == 'FF9C0006'`；`S2` 无警告 fill；`G3` 为空但仍有细边框（`border.left.style == 'thin'`）。
- 空导出：4 个表 `max_row == 1`、`max_column == 19/12/11/13`、`freeze_panes == 'A2'`、`auto_filter.ref is None`、仅 55 个表头文本 cell、无零占位 numeric。
- 包/关系/样式由脚本解析 raw XML 再断言：11 个 part、所有 XML 可解析、无 `<f>`、无 sharedStrings / `t="s"` cell、content-types overrides 完整、workbook rels 映射正确、6 个 `cellXfs`、numFmt 164、header/warning 颜色、docProps 标题/范围/敏感提示/安全整数说明、app.xml 表名列表。

### 6.5 边界样例证据（`edge-cases.xlsx`）

**数值边界（`账单明细`；`G`=numeric / `H`=exact text / `S`=数值状态）：**

| 交易 | 币种/指数 | minor | G numeric | H exact text | S |
|---|---|---:|---|---|---|
| edge-0001 | USD/2 | 9,007,199,254,740,991（2^53−1） | `9007199254740991` | `90071992547409.91` | 正常 |
| edge-0002 | EUR/2 | 9,007,199,254,740,992（2^53） | **空** | `90071992547409.92` | 超限，仅精确文本 |
| edge-0003 | JPY/0 | 9,223,372,036,854,775,807（Int64.max） | **空** | `9223372036854775807` | 超限，仅精确文本 |
| edge-0004 | KWD/3 | −10,123 | `-10123` | `-10.123` | 正常 |
| edge-0005 | BHD/3 | −9,223,372,036,854,775,807 | **空** | `-9223372036854775.807` | 超限，仅精确文本 |
| edge-0006 | CHF/2 | Int64.min（余额调整） | **空** | `-92233720368547758.08` | 超限，仅精确文本 |
| edge-0007 | CAD/2 | −9,007,199,254,740,991 | `-9007199254740991` | `-90071992547409.91` | 正常 |
| edge-0008 | USD/2 | −1 | `-1` | `-0.01` | 正常 |

- 汇总表同规则：USD 汇总（收入 9007199254740991 − 支出 1 = 净 9007199254740990）全 numeric 且状态正常；EUR/JPY 收入与净收支 numeric 空、exact 保留，状态超限；KWD 3 位；BHD 超限；CHF 全 0 状态正常（余额调整不计收支）；CAD 负安全边界 numeric 保留。
- `账户资金变动` 同规则（edge-0002/0003/0005/0006 numeric 空、exact 保留、警告）；`分类汇总` 7 行同规则。
- 所有 numeric 中最大绝对值 = 9,007,199,254,740,991（即没有任何超过安全上限的值以 numeric 出现）。

**文本安全（`账单明细`，openpyxl 读回值）：**

| 交易 | 字段 | 输入/期望 | openpyxl 结果 |
|---|---|---|---|
| edge-0001 | 备注 / 商家 / 标签 | `=1+1` / `A&B <商家> "引号" 'apos'` / `公式前缀` | 原样，`'s'` |
| edge-0002 | 备注 | `=HYPERLINK("http://example.invalid","点我")` | `'s'` |
| edge-0003 | 备注 / 标签 | `+SUM(A1:A2)` / `=SUM(A1:A2), +SUM(A1:A2), -2+3, @SUM(A1:A2)` | `'s'` |
| edge-0004 | 备注 | `-2+3` | `'s'` |
| edge-0005 | 备注 / 商家 | `@SUM(A1:A2)` / `  前后留白  ` | 原样（空格保留） |
| edge-0006 | 备注 / 标签 | `\t=1+1 前导制表符` / `_x000A_` | Tab 保留；标签读回 `_x005F_x000A_`（见 §4.6 说明） |
| edge-0007 | 备注 / 商家 | `“双引号”与‘单引号’ & <tag> "dq" 'sq'\n第二行 🍜` / `引号 & 换行` | 原样，LF、emoji、XML 特殊字符均在 |
| edge-0008 | 备注 / 商家 | `控制字符[U+0001]应替换为 U+FFFD；CRLF 换行\r\n第二行；长文本：` + 200×`账` + `。` / `  前导与尾随空格  ` | `U+FFFD`、LF（无 CR）、236 字、前后空格保留 |

- `verify_xlsx.py` 断言 8 条备注的 `data_type == 's'`；`edge` 共 30 个前缀类文本格全部 `'s'`；`edge` 无 `<f>`/公式；标签/商家/备注逐项精确比对。
- raw sheet1 XML 断言：含 `_x005F_x000A_`，无未转义 `_x000A_`（排除转义后），无 `\x01` 字节。

### 6.6 跨表对账（由 `verify_xlsx.py` 从单元格数据重算，不是读 fixture 期望）

- 从 `账单明细` 按 `类型` 聚合（收入 += amount；支出 += −amount；退款 += amount；转账/调整忽略；笔数只算前三类）→ 与 `分币种收支汇总` 的 CNY/AUD 行逐项相等。
- 从 `账户资金变动` 按 `交易类型` 聚合（同上口径）→ 与 `分币种收支汇总` 逐项相等。
- `分类汇总` 的 收入/支出/退款/净额 合计 → 等于 `分币种收支汇总`；分类净额合计 1,706,466 = CNY 净收支。
- 主样例具体值：CNY 收入 `1800000` / 支出 `96534` / 退款 `3000` / 净 `1706466` / 笔数 `6`；AUD 全 0 / 笔数 0；分类：餐饮 `4834 → -4834`、购物 `88800 − 3000 → -85800`、日用 `2400 → -2400`、手续费 `500 → -500`、工资 `1800000 → 1800000`。
- `账户资金变动` 逐币种合计：CNY `1658466`、AUD `10500`（含转账/调整；测试断言，不在 sheet 里出现混币合计）。

### 6.7 与现有 LedgerCore 的共存 typecheck

```bash
cd /Users/xiaobei/Documents/projects/Ledger/dsh
swiftc -typecheck -swift-version 6 -module-cache-path Prototypes/XLSX/out/.swift-module-cache \
  $(find Packages/LedgerCore/Sources/LedgerCore -name '*.swift') \
  Prototypes/XLSX/Sources/XLSXWriter.swift Prototypes/XLSX/Sources/LedgerXLSXExporter.swift
# exit 0（当时 LedgerCore 共 6 个源文件；2026-12-21 18:00 左右快照）
```

没有命名冲突、没有额外 import。LedgerCore 在并行演进；**合入后必须重跑**。

---

## 7. Excel / Numbers / QuickLook 检测与 GUI 兼容性

### 7.1 检测结果

| 应用 | 结果 | 证据 |
|---|---|---|
| Numbers | **未安装**（`/Applications/Numbers.app` 不存在；`cua.findApps("Numbers")` 空；`mdfind` 无） | `out/verification/environment.txt` |
| Microsoft Excel | **已安装** 16.118（`/Applications/Microsoft Excel.app`；`mdfind` 命中） | 同上 |
| LibreOffice | 未安装 | 同上 |
| QuickLook 缩略图 | 失败：`qlmanage -t ...` → `sandbox initialization failed: Operation not permitted` | 本次会话环境限制，不是文件问题 |

### 7.2 实开尝试与结果（如实报告）

- 通过 CUA `cua.getApp("com.microsoft.Excel")` 尝试启动 Excel 实开验证；返回  
  **`APP_APPROVAL_UNAVAILABLE: Application approval is unavailable in delegated tasks; use send_message to ask the root agent to approve Microsoft Excel for this session, then retry`**。
- 按规则未用 `open -a` 等 shell 方式绕过应用审批；未实际点开 Excel。
- 已通过 `send_message` 告知 lead：若需要补 Excel 实开，请在根会话批准 Microsoft Excel 的 CUA 访问（或由根会话/人工在已授权的桌面打开）。
- **因此本会话没有 Excel/Numbers 的 GUI 渲染/“无修复提示”证据。** openpyxl/pandas 能读、Apple Spotlight importer 能解析 docProps，都不等于 Excel/Numbers 的 GUI 渲染或“无修复提示”；不能把本次自动验证写成 T23 全通过。

### 7.3 建议的 GUI 验收步骤（获准后，5 分钟）

1. 在装有 Excel（本机）或 Numbers（需另装/另机）的 Mac 上分别打开：
   - `Prototypes/XLSX/out/ledger-export-sample.xlsx`
   - `Prototypes/XLSX/out/edge-cases.xlsx`
   - `Prototypes/XLSX/out/empty-export.xlsx`
2. 确认：无“发现内容有问题/修复”对话框；四个中文 sheet 标签齐全；第 1 行表头深青底白字、加粗、居中、换行；冻结首行与筛选下拉存在；列宽合理；金额列右对齐、负数红色；`数值状态` 超限行为琥珀色。
3. 抽查：`账单明细!Q8` 以 `=` 开头但显示为普通文本、不在编辑栏变成公式；Q9/Q10 同理；`edge-0006` 备注以 Tab 开头、标签显示字面 `_x000A_`（验证 §4.6 的 ST_Xstring 推断）；`edge-0007` 中文引号/换行/🍜 正常；警告行 numeric 空、精确文本有值。
4. 修改一个数值单元格看是否可正常重算/保存（证明不是只读伪装）；用 Excel 另存后重新看文件仍正常。
5. 将结果（Excel 版本、是否弹修复、截图/备注）补进本文或验收表；若 Excel 报修复，先保留文件与错误截图，再补 theme / 调整 OOXML（见 §8 风险）。
6. 若要在根会话重试并已有 CUA 权限：`cua.getApp("com.microsoft.Excel")` → 打开文件；或使用人工 `open -a "Microsoft Excel" <file>`。

> 说明：PRD T23 的“Excel/Numbers 可打开真实 XLSX”在 M0 未完成 GUI 验证，**状态 = 待验证**；此项属于环境/审批限制，不是自动化检查失败。`Docs/ARCHITECTURE.md` §11 也把 Excel/Numbers 实开列为 M4/M6 待验证项。

---

## 8. 限制、风险与未验证项

### 8.1 未验证 / 待补

1. **Excel 16.118 / Numbers GUI 实开未做**（§7）。风险点：最小包缺 theme 是否触发 Excel 修复提示未知；`_xHHHH_` ST_Xstring 转义在 Excel 的真实显示未确认；行高/自动换行在 Excel 的视觉效果未确认。openpyxl/pandas + Apple Spotlight Office.mdimporter 通过 + 结构自检只覆盖解析的一部分，不能替代 GUI 渲染/修复弹窗/另存往返验证。
2. **20k / T30 未测**：没有生成 20,000 笔导出，也没有测量生成耗时、峰值内存、文件大小、openpyxl/Excel 打开时间。STORE 不压缩，按样例线性粗估 20k 可能几十 MB；整包在内存构建，需实测；导出进度/取消 UI 未做（属 M4/M6）。
3. **XSD 严格模式验证未做**：`xmllint` 只验证 well-formed；没有 ECMA-376 XSD/Open XML SDK 校验（无现成 schema/SDK）。openpyxl 仅宽松解析。
4. **Excel 修复弹窗/另存往返**未测（见 §7）。
5. **Text 大于 32,767 的自动处理**未做（抛错，需调用方策略）。
6. **多关联 ID** DTO 不支持（单 `linkedTransactionID`）。
7. **跨平台**：在 macOS 27.3 / arm64 / Swift 6.4.4 编译；iOS 26 SDK 的正式编译随工程由 lead 验证；代码仅 Foundation，理论无平台差异，但未在 iOS 模拟器编译。
8. **本地化**：表头/状态文案硬编码简体中文（符合 PRD 当前要求）；未接 String Catalog；若未来多语言需改为可传入标题/资源。
9. **`_x` 转义策略**在 openpyxl 读回时表现为 `_x005F_x000A_`（§4.6）；若集成测试用 openpyxl 做往返对比，需要知道这一行为（当前边界测试已显式断言）。
10. **主题/默认字体**：显式指定 Calibri（CJK 由系统回退）。在 Windows Excel 上中文字体回退与列宽显示可能略有差异；未测。
11. **超长数据行高**：数据行未设置 `ht`，依赖查看器自动适配；部分查看器打开时可能显示为单行高度，需用户手动 auto-fit。表头固定 36，足够两行中文表头。
12. **AutoFilter 范围包含表头/全表**，无 `_FilterDatabase` definedName；Excel 通常自动识别；未 GUI 验证。openpyxl 能读 `auto_filter.ref`。
13. **数字格式显示**：`#,##0;[Red]-#,##0` 的千分位与红色在 openpyxl 仅验证格式字符串；Excel 实际呈现未 GUI 验证。locale 下千分位符号由 Excel 决定；数值本身不变。

### 8.2 已接受的设计取舍

- **STORE 而非 deflate**：实现小、可审计、无压缩 bug；体积大；如需压缩可后续加 deflate（必须保留 CRC 与中央目录一致性）或把导出改走系统 `Compression` 框架（需验证 frame 格式）。
- **inlineStr 而非 sharedStrings**：无共享表部件、无索引映射；重复字符串使体积略大；但公式注入攻击面最小、每格独立可读。openpyxl/pandas/规范读取器均支持。
- **numeric 为最小单位整数**：Excel 里直接看是 `1234` 而非 `12.34`，但旁边有 `金额(精确)` 可读；换来无浮点误差、可用安全整数校验。**若产品要求“金额列本身就是 yuan 数字”**，需要另设主单位 numeric（必有 0.1 等二进制舍入）或只把精确文本给用户；本原型按任务“安全整数范围 ≤2^53−1”选择 minor units，并在列名显式标注 `(数值,最小单位)`。这一点应在 UI/说明中讲清，避免用户误读。
- **日期文本化**：可读、无 1900/时区坑；不能直接用 Excel 日期函数/时间轴；需要时加 numeric serial 列。
- **分类汇总不重算**：保证与 App 共享口径；代价是调用方必须正确映射。exporter 做非负/溢出/count 校验，但不校验“是否等于明细汇总”——该一致性由领域投影 + 集成测试保证；样例 fixture 与 `verify_xlsx.py` 做了演示性对账。
- **行级“数值状态”**：简洁、醒目；不是逐金额列的状态。若某行一个金额超限，其他安全金额 numeric 仍写；读者看到行级警告即知“该行有值以精确文本为准”。若需逐列标记可扩展 DTO。
- **无总计行**：PRD 要求无混币种总计；单币种内的合计已在 `分币种收支汇总`；Excel 用户可自行对 numeric 列做 SUM（按币种筛选）。没有写 Excel 公式，避免计算链/区域设置/缓存问题。
- **sheet 顺序与名称固定**：`分类汇总` 在最后；若 UI 需要“汇总在前”可在 exporter 调整顺序（openpyxl 断言会随之改）。

### 8.3 明确未做（Out of scope）

- 预算页（PRD 可选，未要求）；账户余额/净资产页（不在四表要求内；“账户资金变动”是 posting 流水，不是余额）。
- PDF/CSV/JSON 导出（其他任务）；共享的报表投影本身（其他任务/后续 M1+）；UI 导出入口、范围选择、锁屏门禁、临时文件清理、分享（M2/M4）。
- 图表、透视表、条件格式、数据验证、表格 ListObject、批注、加密、签名、宏、XLSM、ZIP64、流式写入、deflate。
- 导出加密：PRD 未要求加密 `.xlsx`（外部文件由用户保存）；如需加密分享应按 PRD 提示风险。

---

## 9. 后续建议（按优先级）

1. **根会话/人工补 Excel 实开验证（P0，5 分钟）**：批准 CUA 后打开三档样例，确认无修复、表头/冻结/筛选/警告/公式文本；记录 Excel 版本与结果。若 Excel 报修复：优先保留文件证据，再按 OOXML 常见缺项补 `xl/theme/theme1.xml` + workbook rel + content-type（或换用 openpyxl 生成默认 styles 模板对照）。
2. **合入时**：复制两文件到 `Export/`；重跑 `swift test`/Xcode build；移植 `SelfTests` 到 `LedgerTests`；加真实投影→四表集成对账测试；核对已有类型（`Currency.minorUnit`、`settings.reportingTimeZoneID` 的实际字段名）。
3. **T30 前压测 20k**：测 `LedgerXLSXExporter.data(for:)` 时间/峰值内存/文件大小；评估 STORE 体积、是否需要 deflate、是否裁列/流式；补导出进度/取消。
4. **可选增强**：数值日期列（用于排序/透视）、多关联 ID DTO、预算页、共享字符串（若体积）、动态行高策略、Excel 超链接/表格样式、XSD/Open XML SDK 校验。
5. **与 CSV 导出一致性**：CSV 文本中性化沿用 `'` 前缀（按架构文档）；XLSX 保持 inlineStr 原文；两者导入导出测试需分别覆盖；安全说明中明确差异。
6. **更新验收表**：把本次自动化证据（§6）与 GUI 待验证项（§7）写入 requirements checklist；不要把 Excel 实开标为通过，直到有真实 GUI 证据。

---

## 10. 复现命令与日志索引

```bash
cd /Users/xiaobei/Documents/projects/Ledger/dsh/Prototypes/XLSX
bash Scripts/run_all.sh                       # 一条命令重跑全部（约 10–20 秒）
```

关键路径（相对仓库根）：

- 样例：`Prototypes/XLSX/out/ledger-export-sample.xlsx`、`edge-cases.xlsx`、`empty-export.xlsx`
- 验证报告：`Prototypes/XLSX/out/verification/openpyxl-report.json`（2215 项通过）；`openpyxl.log`
- self-test：`out/verification/selftest.log`（148 assertions）
- unzip / xmllint / zipinfo：`out/verification/unzip-test.log`、`xmllint.log`、`zipinfo.txt`、`zipinfo-verbose-sample.txt`
- 环境/依赖：`out/verification/environment.txt`
- 编译：`out/verification/compile.log`、`compile-swift5.log`
- 哈希：`out/verification/sha256.txt`
- 验证脚本：`Prototypes/XLSX/Scripts/verify_xlsx.py`（read-only 于 xlsx；写 `openpyxl-report.json`）
- 一键脚本：`Prototypes/XLSX/Scripts/run_all.sh`
- 源码：`Prototypes/XLSX/Sources/{XLSXWriter,LedgerXLSXExporter,SampleFixture,SelfTests,main}.swift`
- 说明：`Prototypes/XLSX/README.md`

> 交付声明：本子任务只在 `Prototypes/XLSX/**` 与 `Docs/research/XLSX_NOTES.md` 写入；未修改 `Packages/`、`Ledger/`、`Package.swift`；未 commit/push。Excel/Numbers GUI 实开与 20k 压测为明确未验证项，已如实列在 §7/§8。
