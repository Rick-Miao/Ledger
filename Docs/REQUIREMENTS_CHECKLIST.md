# Ledger 需求追踪与验收清单

- 基线：`Ledger_PRD.md` v1.0（2026-12-21，522 行，唯一需求基线）
- 清单版本：v0.1（M0 初始版，2026-12-21）
- 维护：需求追踪负责人（matrix）；唯一写作用域：`Docs/REQUIREMENTS_CHECKLIST.md`
- 当前快照：**全部需求条目与 T01–T36 状态均为“未开始”**。本清单只建立追踪基线，不代表任何功能已实现或通过。

> 使用方式：实现/测试前先查对应 ID；每个阶段结束或每次合并前更新“状态”“证据/备注”，并在变更日志追加一行。禁止在没有可复现证据时把状态改为“通过”。

## 0. 维护规则

### 0.1 状态图例

| 状态 | 含义 | 允许置位条件 |
|---|---|---|
| 未开始 | 尚未实现，或尚未开始验证 | 初始默认；任何无证据项 |
| 进行中 | 正在实现/补测试 | 已有对应工作项或提交在途 |
| 已实现待验证 | 代码已写但无通过的测试/人工证据 | 仅表示代码存在，不等于通过 |
| 通过 | 验收标准已满足 | 证据列必须有：命令或手工步骤、环境、结果、日期、提交 SHA/截图路径 |
| 失败 | 已验证但不满足 | 写失败现象与关联测试输出；修复后重验再改状态 |
| 阻塞 | 因外部条件无法继续验证 | 写明阻塞因素（如无模拟器 runtime、无真机、CloudKit 未配置）；不得写成通过 |
| 不适用 | 确认不在本期范围 | 仅用于 §15.3 范围外清单，不用于任何在册需求条目 |

### 0.2 验证方式图例

- **单元**：Swift Testing / XCTest，纯领域规则（Money、日期分桶、校验、投影、预算、幂等、编解码）。
- **集成**：SwiftData 内存/隔离库、重启/迁移、导入导出、备份恢复、同步投影。
- **XCUITest**：模拟器上的用户流程（依赖已安装的 iOS Simulator runtime）。
- **性能**：20k 合成数据集基准；需记录设备/模拟器与环境。
- **人工/真机**：Face ID/Touch ID、通知、Widget、App Intents/Siri、CloudKit 多设备、真实 Files/Excel/Numbers/PDF 打开。
- **审查**：代码/文档静态检查；只作辅助证据，不单独把功能条目标为“通过”。

### 0.3 更新流程（每阶段/每次合并）

1. 先改对应需求行的 `状态` 与 `证据/备注`（可附 `Tests/…` 路径、`xcresult`、截图、命令摘要）。
2. 再更新 §1 仪表盘计数（脚本或人工核对，合计须等于明细行数）。
3. 在 §18 变更日志追加：日期、提交 SHA、阶段、变更条目、测试命令/环境、未通过项。
4. 需求变更只允许“追加新 ID / 废弃旧 ID（写明替代）”，不得复用或重排已发布 ID。
5. 一条需求只有当其全部验收要点均通过才可标“通过”；部分通过保持“进行中/已实现待验证”，并在备注列出缺口。
6. 环境阻塞项（无 runtime/真机/CloudKit）保持“未开始”或“阻塞”，在 §15 同步更新。

### 0.4 编号规则

- 需求 ID：`<模块>-<PRD 小节>-<两位序号>`（如 `TXN-04-03`），稳定不变。`CORE` 为跨模块金额/日期/一致性不变量；`NFR` 汇总导航、工程、性能、无障碍、本地化与 DoD。
- `PRD 依据` 列：章节 + `Ledger_PRD.md` 行号；行号随 PRD 更新需复核。
- 验收测试矩阵沿用 PRD 的 `T01`–`T36` 编号；新增测试用 `TX-xx` 追加在矩阵末尾。

### 0.5 计划测试套件别名（实现时可微调，但建好后请回填本表）

| 套件 | 层 | 主要覆盖 |
|---|---|---|
| `MoneyTests` | 单元 | 金额解析/精度/舍入拒绝/溢出/币种精度/格式化 |
| `DateBucketTests` | 单元 | 时区、DST、闰年、月末、半开区间、周期锚点 |
| `AccountRulesTests` | 单元 | 账户创建/类型/分组/初始余额/校准/隐藏/归档/删除保护/净资产 |
| `TransactionRulesTests` | 单元 | 交易类型定义、posting 平衡、币种一致、手续费、幂等、字段校验 |
| `SplitRefundTests` | 单元 | 拆分、部分/全额退款、收入冲回、累计上限、关联保护 |
| `BatchEditTests` | 单元 | 批量编辑/删除、原子性、适用性校验、失败原因 |
| `CategoryTagTests` | 单元 | 分类两级/同名/循环、标签、商家、合并与迁移、统计快照 |
| `BillQueryTests` | 单元/集成 | 排序、筛选、搜索、币种汇总、日历、分页 |
| `TemplateRecurringTests` | 单元 | 模板、周期规则、occurrence key、补算、skip、去重 |
| `SharedExpenseTests` | 单元 | 我先付/别人先付、分摊、部分结算、应收应付内部账户 |
| `StatsTests` | 单元 | 收支概览、趋势、资产趋势、分类/标签/商家/账户、同期对比 |
| `BudgetRolloverTests` | 单元 | 预算使用、结转链、历史重算、通知阈值幂等 |
| `SavingsTests` | 单元 | 目标、earmark 分配/释放、可分配余额、状态 |
| `ImportCSVTests` | 单元 | CSV 解析、映射、校验、重复候选、ImportBatch |
| `ExportCSVTests` | 单元 | CSV 导出转义、BOM、防公式注入、往返导入 |
| `XLSXWriterTests` | 单元 | 真实 OOXML+ZIP、数字/文本列、多 sheet、兼容性 |
| `PDFReportTests` | 单元 | 分页、中文、表头、范围与币种 |
| `BackupCodecTests` | 单元 | 封套、摘要、schemaVersion、前向版本拒绝 |
| `BackupRestoreTests` | 集成 | 自动备份/保留策略/恢复替换/恢复前备份/失败回滚/generation |
| `SyncProjectionTests` | 单元/集成 | revision、冲突、tombstone、重放、待解析、generation 仲裁 |
| `PersistenceTests` | 集成 | SwiftData schema、重启、迁移、索引重建 |
| `AuthGateTests` | 单元 | 锁策略、密码派生/限速、遮罩状态机、删除全部数据前置认证 |
| `DataDeletionTests` | 集成 | 全量删除范围、清理、空 generation、外部副本提示 |
| `WidgetSnapshotTests` | 单元 | 只读快照结构、时间戳、过期/空态、敏感开关 |
| `NotificationTests` | 单元 | 权限、调度、重排、防重、幂等键 |
| `AppIntentTests` | 单元 | 草稿/模板 intent、授权门禁、领域校验复用 |
| `SpotlightTests` | 单元 | 非敏感入口索引、锁策略、清理 |
| `PerformanceTests` | 性能/集成 | 20k 数据、50 账户、多币种、筛选/汇总/导出基准 |
| `LedgerUITests` | XCUITest | 首次启动、账户、记账、编辑、删除、筛选、多币种、锁、设置 |
| `AccessibilityAudit` | XCUITest/人工 | VoiceOver、动态字体、对比度、减少动态效果、图表文字摘要 |

---

## 1. 状态总览（初始）

> 由明细表统计；每次更新明细后必须刷新。初始全部为“未开始”。

<!-- DASHBOARD:START -->
| 分组 | 条目数 | 未开始 | 进行中 | 已实现待验证 | 通过 | 失败 | 阻塞 | 不适用 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| CORE — 跨模块金额/日期/持久化不变量（§5） | 13 | 13 | 0 | 0 | 0 | 0 | 0 | 0 |
| ACC — 账户管理（§4） | 24 | 24 | 0 | 0 | 0 | 0 | 0 | 0 |
| TXN — 交易及业务规则（§6） | 33 | 33 | 0 | 0 | 0 | 0 | 0 | 0 |
| CAT — 分类、标签与商家（§7） | 7 | 7 | 0 | 0 | 0 | 0 | 0 | 0 |
| BILL — 账单列表/搜索/筛选/日历（§7） | 8 | 8 | 0 | 0 | 0 | 0 | 0 | 0 |
| ADV — 模板、周期、个人分账（§8） | 19 | 19 | 0 | 0 | 0 | 0 | 0 | 0 |
| STAT — 统计分析（§9） | 14 | 14 | 0 | 0 | 0 | 0 | 0 | 0 |
| BUD — 预算与储蓄目标（§10） | 13 | 13 | 0 | 0 | 0 | 0 | 0 | 0 |
| DATA — 导入导出、备份恢复与同步（§11–§12） | 32 | 32 | 0 | 0 | 0 | 0 | 0 | 0 |
| SEC — 隐私、安全与数据删除（§14） | 8 | 8 | 0 | 0 | 0 | 0 | 0 | 0 |
| SYS — iOS 系统集成（§15） | 8 | 8 | 0 | 0 | 0 | 0 | 0 | 0 |
| NFR — 导航体验、工程、非功能与交付（§1–§3、§16–§17、§20） | 44 | 44 | 0 | 0 | 0 | 0 | 0 | 0 |
| **需求条目合计** | **223** | **223** | **0** | **0** | **0** | **0** | **0** | **0** |
| 验收场景矩阵 T01–T36（不重复计入条目数） | 36 | 36 | 0 | 0 | 0 | 0 | 0 | 0 |

> 初始快照：**223 条需求条目 + 36 条验收场景，全部“未开始”；通过 0 条**。覆盖 P0/P1/P2 与 NFR；未实现、未测试、未验证项均未标通过。
> 更新明细后请重新统计并替换本表；`需求条目合计` 必须等于全部明细行数，`T01–T36` 必须保持 36 行。
<!-- DASHBOARD:END -->

---

## 2. CORE — 跨模块金额、日期与持久化不变量（§5）

> 这些规则适用于所有模块，任何 UI/服务绕过即视为对应模块验收失败；行号来自 PRD §5。

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| CORE-MON-01 | §5.1 · L108 | 所有持久化金额用 Int64 最小货币单位（CNY 12.34→1234；JPY 100→100；三位小数 10.123→10123），按币种实际精度格式化 | 单元 + 审查 | `MoneyTests`；T01–T03 | 未开始 | — |
| CORE-MON-02 | §5.1 · L109 | 输入解析/汇率推导用 Decimal 或精确字符串；Float/Double 不参与账务、预算、汇总、持久化；图表仅在渲染时转 Double 且不回写 | 单元 + 审查 | `MoneyTests`；T02、T30 | 未开始 | — |
| CORE-MON-03 | §5.1 · L110 | 显式校验空值、非法字符、过多小数位、零金额（初始余额/目标额可为零）、符号规则与溢出；加减乘累加溢出检查，失败原子拒绝；不吞精度、不无提示四舍五入 | 单元 | `MoneyTests`；T02、T03 | 未开始 | — |
| CORE-MON-04 | §5.1 · L111 | 交易金额为正，方向由类型与账户变动决定；仅负初始余额、负实际余额、带符号校准差额例外 | 单元 | `MoneyTests`；`TransactionRulesTests` | 未开始 | — |
| CORE-MON-05 | §5.1 · L112 | 每个汇总携带币种并先按币种分组；比例显示的舍入只在显示层，底层保持精确；任何总数不得混合币种 | 单元 + 审查 | `MoneyTests`、`StatsTests`；T18 | 未开始 | — |
| CORE-MON-06 | §5.1 · L113 | 跨币种转账输入两端实际正金额并推导参考汇率（目标币种单位/源币种单位）；草稿可手工输入汇率辅助；最终以用户确认的两端金额为准；保存两端币种与金额，不依赖实时汇率 | 单元 + XCUITest | `TransactionRulesTests`；T05 | 未开始 | 汇率优先级/显示精度见 §17 Q-10 |
| CORE-DATE-01 | §5.2 · L117 | 交易保存发生时刻、创建时刻、修改时刻及相关时区标识；周期规则保留固定时区与日历锚点 | 单元 + 集成 | `DateBucketTests`、`TemplateRecurringTests`；T32 | 未开始 | — |
| CORE-DATE-02 | §5.2 · L117 | 用户在设置选择报表时区（首次默认设备时区）；账单分日、月度预算、报表统一使用 Gregorian 日历与报表时区；修改时区时提示历史分组可能改变 | 单元 + XCUITest | `DateBucketTests`；T32 | 未开始 | — |
| CORE-DATE-03 | §5.2 · L119 | 所有时间区间左闭右开；正确处理夏令时、闰年与不同月长，无重复/漏计 | 单元 | `DateBucketTests`；T32 | 未开始 | — |
| CORE-DATE-04 | §5.2 · L119 | 普通记账支持今天及过去；未来交易通过周期规则，未确认待办不进余额；禁止在初始余额生效前记账，或提供明确提示的开户日期修正后再保存 | 单元 + XCUITest | `DateBucketTests`、`TransactionRulesTests`；T14、T32 | 未开始 | 手动未来日期是否允许见 §17 Q-09 |
| CORE-PERS-01 | §5.3 · L123 | 一笔交易是完整业务聚合（全部账户变动、分类分配、关联 ID、类型专有数据）；转账不是两条可独立删除的账单；聚合是更新/验证/恢复/同步/删除的最小逻辑单元 | 单元 + 集成 | `PersistenceTests`、`SyncProjectionTests`；T27、T31 | 未开始 | — |
| CORE-PERS-02 | §5.3 · L125 | 余额与图表派生自交易事实，不依赖增减缓存；可重建缓存；改历史账单后相关余额、趋势、预算、导出失效重算 | 单元 + 集成 | `PersistenceTests`、`StatsTests`、`BudgetRolloverTests`；T10、T20 | 未开始 | — |
| CORE-PERS-03 | §5.3 · L125 | 所有领域写操作先过统一校验再持久化；异常回滚并提供重试；任何失败不留下部分入账 | 单元 + 集成 | `TransactionRulesTests`、`PersistenceTests`；T31 | 未开始 | — |

---

## 3. ACC — 账户管理（§4）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| ACC-01-01 | §4 ACC-01 · L75 | 创建账户可填：名称、账户类型、币种、初始余额、开户/初始余额生效日期、分组（可选）、图标、颜色、排序 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T01 | 未开始 | — |
| ACC-01-02 | §4 ACC-01 · L76 | 预置 7 种账户类型：现金、银行卡、储蓄、电子钱包、信用卡、其他负债、其他资产；用户可自定义类型并指定资产/负债性质 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests` | 未开始 | — |
| ACC-01-03 | §4 ACC-01 · L77 | 支持改名、颜色/图标、分组、拖动排序、隐藏、归档及恢复 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T19 | 未开始 | — |
| ACC-01-04 | §4 ACC-01 · L77 | 默认币种 CNY；可创建 AUD/USD/JPY/KRW 等受支持的 ISO 4217 币种账户 | 单元 + XCUITest | `MoneyTests`、`AccountRulesTests`；T03、T18 | 未开始 | 支持币种清单/精度表需在实现文档列明 |
| ACC-01-05 | §4 ACC-01 · L78 | 自定义账户类型/分组被引用时不得物理删除，必须迁移引用或归档 | 单元 + 集成 | `AccountRulesTests`、`PersistenceTests` | 未开始 | — |
| ACC-01-06 | §4 ACC-01 · L79 | 账户一旦记账不得变更币种或资产/负债性质；应新建账户并通过转账/校准迁移 | 单元 + XCUITest | `AccountRulesTests` | 未开始 | — |
| ACC-01-07 | §4 ACC-01 · L79 | 初始余额登记后更正优先通过校准；无交易时可直接修改初始余额（改后重算余额） | 单元 + 集成 | `AccountRulesTests`、`PersistenceTests`；T07 | 未开始 | — |
| ACC-01-08 | §4 ACC-01 · L80 | 隐藏只影响展示，不改变净资产、账单或统计中的计入 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T19 | 未开始 | — |
| ACC-01-09 | §4 ACC-01 · L80 | 归档阻止创建普通新交易，保留历史与账面余额；归档前非零余额提示；恢复后可继续交易 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T19 | 未开始 | — |
| ACC-01-10 | §4 ACC-01 · L81 | 仅当无任何历史及规则引用时可删除账户，否则引导归档；删除确认须显示被影响记录 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T33 | 未开始 | — |
| ACC-02-01 | §4 ACC-02 · L85 | 普通资产账户余额可正可负；允许透支，不因余额不足阻止保存，但提示可能负余额 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T35 | 未开始 | — |
| ACC-02-02 | §4 ACC-02 · L86 | 负债账户采用带符号净头寸：欠 1,000 CNY 存 -100000；UI 显示“欠款 ¥1,000.00”；贷方余额可为正 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T06、T35 | 未开始 | — |
| ACC-02-03 | §4 ACC-02 · L87 | 信用卡可配置额度、账单日、还款日（可选）；配置额度后展示使用额度/可用额度；未设置时不伪造额度 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests` | 未开始 | — |
| ACC-02-04 | §4 ACC-02 · L88 | 信用卡刷卡记为支出，偿还信用卡记为转账；利息、手续费单列为支出 | 单元 + 集成 | `TransactionRulesTests`；T06 | 未开始 | — |
| ACC-02-05 | §4 ACC-02 · L89 | 非信用卡负债支持借入/偿还：借入现金 +A、负债 -A；归还反向；均不算收支，利息单独计支出 | 单元 | `TransactionRulesTests`；T13 | 未开始 | — |
| ACC-02-06 | §4 ACC-02 · L90 | 不实现机构对账单自动计算、免息期或还款计划预测；账单日/还款日仅用于提示展示，不假定银行规则 | 审查 + XCUITest | `LedgerUITests`；范围守卫 S-04 | 未开始 | — |
| ACC-03-01 | §4 ACC-03 · L94–L95 | 当前余额 = 初始余额 + 所有有效、已生效交易带符号变动之和；草稿、未来预约、已删除、同步不完整、非法记录不进余额 | 单元 + 集成 | `AccountRulesTests`、`SyncProjectionTests`；T01、T27 | 未开始 | — |
| ACC-03-02 | §4 ACC-03 · L96 | 各币种净资产 = 同币种所有有效账户带符号余额之和（含负债及分账应收/应付内部账户）；分别列示资产、负债；不跨币种合计 | 单元 + XCUITest | `AccountRulesTests`、`SharedExpenseTests`；T11、T18 | 未开始 | 内部账户是否在资产/负债明细展示见 §17 Q-03 |
| ACC-03-03 | §4 ACC-03 · L97 | 资产账户负余额计入负债合计；负债账户正余额计入资产合计；已归档账户仍参与统计 | 单元 | `AccountRulesTests`；T19、T35 | 未开始 | — |
| ACC-03-04 | §4 ACC-03 · L98 | 多币种转账改变各币种净资产但不属于收支；资产净额与收支结余明确区分 | 单元 | `AccountRulesTests`、`StatsTests`；T04、T05 | 未开始 | — |
| ACC-04-01 | §4 ACC-04 · L102 | 校准表单选择账户、输入实际余额和日期，展示账面余额、差额、原因/备注 | 单元 + XCUITest | `AccountRulesTests`、`LedgerUITests`；T07 | 未开始 | — |
| ACC-04-02 | §4 ACC-04 · L102 | 保存 Adjustment；差额 = 实际余额 - 指定时刻账面余额；不改既往交易，不计收支/预算 | 单元 + 集成 | `AccountRulesTests`、`StatsTests`；T07 | 未开始 | — |
| ACC-04-03 | §4 ACC-04 · L102 | 重复点击保存不产生两条校准（幂等/防双击） | 单元 + XCUITest | `AccountRulesTests`；T07、T31 | 未开始 | — |
| ACC-04-04 | §4 ACC-04 · L102 | 回填早期交易后如需再次对账，新建校准，不自动篡改旧校准 | 单元 + 集成 | `AccountRulesTests`；T07、T20 | 未开始 | — |

---

## 4. TXN — 交易及业务规则（§6）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| TXN-01-01 | §6 TXN-01 · L131 | 必需字段：逻辑 UUID、交易类型、发生时间、账户及币种、金额；收入/支出必须有有效收入/支出分类（可选系统“未分类”） | 单元 + 集成 | `TransactionRulesTests` | 未开始 | — |
| TXN-01-02 | §6 TXN-01 · L131 | 可选字段：备注、多标签、商家/交易对象；转账需源/目标账户及各自金额；校准需差额与校准目标余额 | 单元 + 集成 | `TransactionRulesTests` | 未开始 | — |
| TXN-01-03 | §6 TXN-01 · L131 | 系统保存创建/更新时间、同步/删除状态及相关联 ID | 单元 + 集成 | `PersistenceTests`、`SyncProjectionTests` | 未开始 | — |
| TXN-01-04 | §6 TXN-01 · L133 | 交易类型枚举：expense/income/transfer/adjustment/refund/sharedExpense/sharedSettlement；split 是分配明细不产生第二次资金变动；周期/导入仅是来源 | 单元 + 审查 | `TransactionRulesTests`、`SplitRefundTests`；T08 | 未开始 | 退款方向派生见 §17 Q-08 |
| TXN-01-05 | §6 TXN-01 · L133 | 金额显示按当前账单页币种/账户展示；跨币种交易两端金额都展示 | 单元 + XCUITest | `LedgerUITests`；T05 | 未开始 | — |
| TXN-02-01 | §6 TXN-02 · L139 | 收入：银行卡 +5,000；收入合计 +5,000（不计支出/预算消耗） | 单元 | `TransactionRulesTests`；T01 | 未开始 | — |
| TXN-02-02 | §6 TXN-02 · L140 | 支出：银行卡或信用卡 -100；支出 +100；对应分类消耗预算 | 单元 | `TransactionRulesTests`、`BudgetRolloverTests`；T01、T08 | 未开始 | — |
| TXN-02-03 | §6 TXN-02 · L141 | 同币种转账：银行卡 -500、储蓄 +500；收支为 0；源/目标不得同一账户，两边金额必须相等 | 单元 | `TransactionRulesTests`；T04 | 未开始 | — |
| TXN-02-04 | §6 TXN-02 · L142 | 跨币种转账：CNY -500、AUD +105；收支为 0；分别改变两个币种余额；保存两端币种与金额 | 单元 | `TransactionRulesTests`；T05 | 未开始 | — |
| TXN-02-05 | §6 TXN-02 · L143 | 信用卡还款：还款账户 -300、信用卡 +300；收支为 0 | 单元 | `TransactionRulesTests`；T06 | 未开始 | — |
| TXN-02-06 | §6 TXN-02 · L144 | 余额调整：现金 +20 或 -20；收支为 0；不计预算 | 单元 | `AccountRulesTests`；T07 | 未开始 | — |
| TXN-02-07 | §6 TXN-02 · L145 | 支出退款：原交易账户或用户指定同币种账户 +30；支出 -30；减少退款发生期间的分类预算消耗 | 单元 | `SplitRefundTests`、`BudgetRolloverTests`；T09 | 未开始 | — |
| TXN-02-08 | §6 TXN-02 · L146 | 收入冲回：原交易账户或指定同币种账户 -30；收入 -30；不计为支出 | 单元 | `SplitRefundTests`；T09 扩展 | 未开始 | — |
| TXN-02-09 | §6 TXN-02 · L147 | 我先付/AA：付款账户 -300、内部应收 +200；本人支出 +100；仅本人份额进个人支出 | 单元 | `SharedExpenseTests`；T11 | 未开始 | — |
| TXN-02-10 | §6 TXN-02 · L148 | 分账收款：本人账户 +200、应收 -200；收支为 0；不计预算 | 单元 | `SharedExpenseTests`；T12 | 未开始 | — |
| TXN-02-11 | §6 TXN-02 · L150 | 转账源/目标不能相同；同币种两边金额必须相等 | 单元 | `TransactionRulesTests`；T04 | 未开始 | — |
| TXN-02-12 | §6 TXN-02 · L150 | 手续费通过同一聚合中的独立支出分配及付款账户/金额，或关联独立费用交易；不得重复计算（转 500 + 手续费 5：付款 -505，仅手续费 5 计支出） | 单元 | `TransactionRulesTests`；T05 | 未开始 | — |
| TXN-02-13 | §6 TXN-02 · L150 | 退款必须链接原交易，或导入后人工确认链接；不得把退款误作正常收入 | 单元 + XCUITest | `SplitRefundTests`、`ImportCSVTests`；T09 | 未开始 | — |
| TXN-02-14 | §6 TXN-02 · L150 | 所有交易账户币种与记账金额币种一致；本期不做跨币种退款/分账结算，发生时提示分别录入结算与转账 | 单元 + XCUITest | `TransactionRulesTests`、`SharedExpenseTests` | 未开始 | — |
| TXN-03-01 | §6 TXN-03 · L154 | 收入/支出可含多条分类明细（分类、金额、可选备注）；明细币种一致、每项 >0、精确合计等于原金额、分类类型一致 | 单元 | `SplitRefundTests`；T08 | 未开始 | — |
| TXN-03-02 | §6 TXN-03 · L154 | 拆分后账户资金只变一次；分类统计按各明细金额；标签/商家统计不因拆分重复 | 单元 | `SplitRefundTests`、`StatsTests`；T08 | 未开始 | — |
| TXN-03-03 | §6 TXN-03 · L154 | 编辑拆分时展示剩余待分配金额，不平衡时阻止保存 | 单元 + XCUITest | `SplitRefundTests`、`LedgerUITests`；T08 | 未开始 | — |
| TXN-04-01 | §6 TXN-04 · L158 | 退款保存原交易 ID、退款发生日期、目标账户、对应原分类及金额；支持多次部分退款；累计退款不超过原交易与相应分类可退款额 | 单元 | `SplitRefundTests`；T09 | 未开始 | — |
| TXN-04-02 | §6 TXN-04 · L158 | 同币种退款可选另一实际到账账户 | 单元 + XCUITest | `SplitRefundTests`；T09 | 未开始 | — |
| TXN-04-03 | §6 TXN-04 · L158 | 列表展示已部分/全部退款；原交易与退款独立保留，不覆盖原发生时间 | 单元 + XCUITest | `BillQueryTests`、`LedgerUITests`；T09 | 未开始 | — |
| TXN-04-04 | §6 TXN-04 · L158 | 报表按各自发生日期计入；跨月退款可出现当月净支出为负，须如实显示并单列退款额 | 单元 | `StatsTests`；T09 | 未开始 | — |
| TXN-04-05 | §6 TXN-04 · L160 | 删除/修改原交易若破坏已有退款或分账关联，须阻止并引导先处理关联项；不得留孤立记录或静默篡改金额 | 单元 + XCUITest | `SplitRefundTests`、`SharedExpenseTests`、`LedgerUITests`；T33 | 未开始 | — |
| TXN-05-01 | §6 TXN-05 · L164 | 修改可变更金额、时间、分类、标签、账户等合法字段；撤销原账户影响并应用新影响；余额/统计从事实重算 | 单元 + 集成 | `TransactionRulesTests`、`PersistenceTests`；T10 | 未开始 | — |
| TXN-05-02 | §6 TXN-05 · L165 | 删除需确认且提供可选撤销；交易及全部账户变动同时失效；有关联退款/结算时阻止不合法删除并提示先处理 | 单元 + XCUITest | `TransactionRulesTests`、`LedgerUITests`；T33 | 未开始 | — |
| TXN-05-03 | §6 TXN-05 · L166 | 批量编辑至少支持分类、标签、商家（同类型/币种校验）；显示选择数量、适用与失败原因；提交前逐项校验；整批原子，或明确分批预览/报告，不得悄悄部分成功 | 单元 + XCUITest | `BatchEditTests`、`LedgerUITests` | 未开始 | — |
| TXN-05-04 | §6 TXN-05 · L167 | 批量删除须明确确认，确认后校验所有依赖；有依赖时不得部分删除 | 单元 + XCUITest | `BatchEditTests`、`LedgerUITests` | 未开始 | — |
| TXN-05-05 | §6 TXN-05 · L168 | 来源支持 manual/template/recurring/import/shortcut；稳定 UUID/幂等键防止双击或重试生成重复记录 | 单元 + 集成 | `TransactionRulesTests`、`TemplateRecurringTests`；T14、T31 | 未开始 | — |
| TXN-05-06 | §6 TXN-05 · L169 | 非法交易不进入余额/统计，显示问题及修复入口；编辑失败不丢失原数据与未保存输入 | 单元 + 集成 + XCUITest | `TransactionRulesTests`、`LedgerUITests`；T31 | 未开始 | — |

## 5. CAT — 分类、标签与商家（§7）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| CAT-01-01 | §7 CAT · L175 | 分类最多两级：一级可直接选或含二级；区分收入/支出；预置可编辑的常用分类（餐饮含早/午/晚、交通、日用品、房租、学习、娱乐、工资等） | 单元 + XCUITest | `CategoryTagTests`、`LedgerUITests` | 未开始 | — |
| CAT-01-02 | §7 CAT · L176 | 可自定义名称、SF Symbol 图标、颜色、同层顺序；同一父级同类分类禁止同名（去空格后比较） | 单元 + XCUITest | `CategoryTagTests` | 未开始 | — |
| CAT-01-03 | §7 CAT · L176 | 禁止分类循环与第三层；父级必须同方向 | 单元 | `CategoryTagTests` | 未开始 | — |
| CAT-01-04 | §7 CAT · L176 | 分类合并/改名影响历史展示；删除前提供迁移至新分类或归档选项，不留下悬空引用 | 单元 + 集成 | `CategoryTagTests`、`PersistenceTests` | 未开始 | — |
| CAT-01-05 | §7 CAT · L177 | 标签多选、自定义、重命名、归档、合并；标签统计非互斥，多标签交易分别出现在每个标签下；图表注明各标签合计可能超过总消费 | 单元 + XCUITest | `CategoryTagTests`、`StatsTests`；T21 | 未开始 | — |
| CAT-01-06 | §7 CAT · L178 | 商家/交易对象可手动输入、新建、选择已有、搜索、合并，可留空；历史保留稳定 ID，名称可改；分账对象为类型明确的联系人，不强制读取通讯录 | 单元 + XCUITest | `CategoryTagTests`、`SharedExpenseTests` | 未开始 | — |
| CAT-01-07 | §7 CAT · L179 | 退款按原分类、原标签、原商家抵扣；保存退款统计快照，防止原分类分配被非法更改后统计漂移 | 单元 + 集成 | `SplitRefundTests`、`StatsTests`；T09 | 未开始 | — |

---

## 6. BILL — 账单列表、搜索、筛选与日历（§7）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| BILL-01-01 | §7 BILL · L183 | 列表按报表时区的交易日倒序；同一时刻使用稳定 ID 排序，顺序确定可复现 | 单元 + 集成 | `BillQueryTests`；T20、T32 | 未开始 | — |
| BILL-01-02 | §7 BILL · L183 | 可切换日期范围：今日、本周、本月、本年、自定义、全部；支持切换到日历视图 | 单元 + XCUITest | `BillQueryTests`、`LedgerUITests` | 未开始 | — |
| BILL-01-03 | §7 BILL · L184 | 过滤覆盖：类型、账户、币种、一级/二级分类、标签（多选）、商家、金额区间、日期范围；条件可组合叠加 | 单元 + XCUITest | `BillQueryTests`、`LedgerUITests` | 未开始 | — |
| BILL-01-04 | §7 BILL · L184 | 搜索覆盖备注、商家、账户名称、分类、标签；搜索与筛选同时生效（交集） | 单元 + XCUITest | `BillQueryTests`、`LedgerUITests` | 未开始 | — |
| BILL-01-05 | §7 BILL · L185 | 金额区间必须先明确币种；转账筛选命中任一指定账户即可且不重复出现；账户详情展示对应账户一端的金额 | 单元 | `BillQueryTests`；T04、T05 | 未开始 | — |
| BILL-01-06 | §7 BILL · L186 | 日历按天展示该币种的净收入、净支出；点击某天打开当日流水；转账、校准单独标识，不计入收支 | 单元 + XCUITest | `BillQueryTests`、`StatsTests`；T32 | 未开始 | — |
| BILL-01-07 | §7 BILL · L187 | 空状态提供新增记录入口；显示过滤后的交易数与各币种汇总；可一键清空全部过滤条件 | 单元 + XCUITest | `LedgerUITests` | 未开始 | — |
| BILL-01-08 | §7 BILL · L187 | 大量数据分段加载/分页，避免每次滚动全库扫描；滚动流畅 | 集成 + 性能 | `BillQueryTests`、`PerformanceTests`；T30 | 未开始 | — |

---

## 7. ADV — 进阶记账：模板、周期、个人分账（§8）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| ADV-01-01 | §8 ADV-01 · L193 | 快速记账模板可保存：交易类型、账户、币种、金额（可选）、分类、备注、标签、商家及转账字段 | 单元 + 集成 | `TemplateRecurringTests` | 未开始 | — |
| ADV-01-02 | §8 ADV-01 · L193 | 模板可编辑、排序、停用；使用时打开预填草稿，用户可修改并确认；不得未经确认重复入账 | 单元 + XCUITest | `TemplateRecurringTests`、`LedgerUITests` | 未开始 | — |
| ADV-01-03 | §8 ADV-01 · L193 | 模板引用归档账户或无效分类时提示修复，不得静默替换为其他账户/分类 | 单元 + XCUITest | `TemplateRecurringTests` | 未开始 | — |
| ADV-02-01 | §8 ADV-02 · L197 | 周期支持每日、每周、每月、每年及自定义 N 天/周/月间隔 | 单元 | `TemplateRecurringTests`；T14 | 未开始 | — |
| ADV-02-02 | §8 ADV-02 · L197 | 周期规则可配置固定时区、起始日、可选结束日、下次日期、开关、自动生成或仅提醒确认 | 单元 + XCUITest | `TemplateRecurringTests` | 未开始 | — |
| ADV-02-03 | §8 ADV-02 · L197 | 月末不足日默认取该月最后一天，后续月份恢复原锚点日（如 31 日→2 月末→3 月 31 日） | 单元 | `DateBucketTests`、`TemplateRecurringTests`；T14、T32 | 未开始 | — |
| ADV-02-04 | §8 ADV-02 · L198 | 规则引用交易模板（收入/支出/转账）；每次发生有确定性 occurrence key = rule UUID + 计划发生日期/时刻 + 固定时区 | 单元 | `TemplateRecurringTests`；T14 | 未开始 | — |
| ADV-02-05 | §8 ADV-02 · L199 | 到期后启动/回前台/系统后台机会补算；不宣称后台准时；通知不是记账成功证明；展示补算范围，避免遗漏或过量；不生成未来已入账交易 | 单元 + 集成 + 人工 | `TemplateRecurringTests`；T14、T29 | 未开始 | 后台机会需真机验证 |
| ADV-02-06 | §8 ADV-02 · L200 | 自动生成记录可独立编辑；修改规则仅影响未来实例，不改既往实例 | 单元 + 集成 | `TemplateRecurringTests` | 未开始 | — |
| ADV-02-07 | §8 ADV-02 · L200 | 跳过某次实例要持久化 skip 状态，后续设备/重算不得重新创建 | 单元 + 集成 | `TemplateRecurringTests`；T14 | 未开始 | — |
| ADV-02-08 | §8 ADV-02 · L201 | 同一 occurrence key 跨设备不累计两笔；自动识别重复只应用一个有效实例；保存冲突审计 | 单元 + 集成 | `TemplateRecurringTests`、`SyncProjectionTests`；T14、T26 | 未开始 | — |
| ADV-02-09 | §8 ADV-02 · L202 | 停用/删除规则保留历史；账户归档时提醒修复规则，不自动换用其他账户 | 单元 + XCUITest | `TemplateRecurringTests` | 未开始 | — |
| ADV-03-01 | §8 ADV-03 · L206 | 支持“我先付/别人先付”、多人、按金额明确分摊（可等额辅助、余数分配可预览、最终精确相等）；保存每人金额、币种、联系人及状态（待结算/部分/已结清） | 单元 + XCUITest | `SharedExpenseTests`、`LedgerUITests`；T11、T13 | 未开始 | — |
| ADV-03-02 | §8 ADV-03 · L207 | 我先付：实际付款账户减少总付款，内部应收增加他人份额；仅本人份额计入个人支出 | 单元 | `SharedExpenseTests`；T11 | 未开始 | — |
| ADV-03-03 | §8 ADV-03 · L208 | 别人先付：仅本人应承担金额记个人支出，内部应付账户余额为负；其他人的份额不计入本人资产/负债 | 单元 | `SharedExpenseTests`；T13 | 未开始 | — |
| ADV-03-04 | §8 ADV-03 · L209 | 内部每币种应收/应付账户由系统管理、不手工创建、不在普通转账选择暴露，但纳入同币种净资产并提供分账明细；按联系人及原始分账记录计算未结金额 | 单元 + XCUITest | `SharedExpenseTests`、`AccountRulesTests`；T11、T18 | 未开始 | 明细展现方式见 §17 Q-03 |
| ADV-03-05 | §8 ADV-03 · L210 | 结算：应收到账使现金增加、应收减少；偿还应付使现金减少、应付向零；两种均不算新收支、不计预算 | 单元 | `SharedExpenseTests`、`BudgetRolloverTests`；T12、T13 | 未开始 | — |
| ADV-03-06 | §8 ADV-03 · L211 | 允许多次部分结算但不超过剩余未结额；关联原始分账及参与人；结算账户币种相同 | 单元 | `SharedExpenseTests`；T12 | 未开始 | — |
| ADV-03-07 | §8 ADV-03 · L212 | 有结算的分账不得直接改原金额或删除，需先撤销相关结算；相关退款须用户重新确认各人权益及实际收付款（首版可限制先撤销）；不得自动把他人退款算作本人收入 | 单元 + XCUITest | `SharedExpenseTests`、`SplitRefundTests`；T33 | 未开始 | — |

---

## 8. STAT — 统计分析（§9）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| STAT-01-01 | §9 · L217 | 统计只来自有效账务事实；默认本月，可切换日/周/月/年/自定义/全部；币种必须明确并可切换，单个图表不混合币种金额 | 单元 + XCUITest | `StatsTests`、`LedgerUITests`；T18 | 未开始 | — |
| STAT-01-02 | §9 · L217 | 所有图表可点选明细或跳转到筛选后的账单；带清楚空态、文字数值与区间说明 | 单元 + XCUITest | `StatsTests`、`LedgerUITests` | 未开始 | — |
| STAT-01-03 | §9 · L221 | 收支概览含：总收入、收入冲回、净收入、总支出、退款、净支出、结余（净收入 - 净支出） | 单元 | `StatsTests`；T01、T09 | 未开始 | — |
| STAT-01-04 | §9 · L222 | 分类统计：一级汇总可展开二级，按净收入/净支出及占比；分类拆分按行计金额 | 单元 | `StatsTests`；T08 | 未开始 | — |
| STAT-01-05 | §9 · L223 | 收支趋势按日/周/月/年分桶，显示净收入、净支出、结余 | 单元 | `StatsTests`、`DateBucketTests`；T20 | 未开始 | — |
| STAT-01-06 | §9 · L224 | 资产趋势：区间起点期初余额 + 截至各桶终点的历史有效资金变动；展示资产、负债、净资产；含转账和校准 | 单元 | `StatsTests`；T20、T35 | 未开始 | — |
| STAT-01-07 | §9 · L225 | 账户统计：流入、流出、净变动、期初期末、交易数；标明转账、调整，不当作收入支出 | 单元 | `StatsTests`；T04、T07 | 未开始 | 账户流入/流出是否含转账腿见 §17 Q-13 |
| STAT-01-08 | §9 · L226 | 标签统计：各标签净收支与交易数；非互斥；不用可直接求和的饼图表现 | 单元 | `StatsTests`；T21 | 未开始 | — |
| STAT-01-09 | §9 · L227 | 商家统计：按商家净支出/净收入、交易数量，含“未指定”项；退款不算一次新消费 | 单元 | `StatsTests`；T09 | 未开始 | — |
| STAT-01-10 | §9 · L228 | 预算执行与第 10 章预算计算一致；余额及超额可钻取到明细 | 单元 + XCUITest | `StatsTests`、`BudgetRolloverTests`；T15、T16 | 未开始 | — |
| STAT-01-11 | §9 · L229 | 同期对比：当前月 vs 上月、当前年 vs 上一年；可选完整周期或截至相同进度；显示实际区间；前期为 0 时百分比显示“不适用” | 单元 + XCUITest | `StatsTests`；T20 | 未开始 | “截至相同进度”定义见 §17 Q-05 |
| STAT-01-12 | §9 · L230 | 日历账单：每日净收入/净支出，点击看明细；转账与校准不进收支 | 单元 + XCUITest | `StatsTests`、`BillQueryTests`；T32 | 未开始 | — |
| STAT-01-13 | §9 · L232 | 净支出/分类净额为负时不用饼图表现负占比，改带符号条形图或列表并单独展示退款；分母为 0 不除零 | 单元 + XCUITest | `StatsTests`、`LedgerUITests`；T09 | 未开始 | — |
| STAT-01-14 | §9 · L232 | 手续费计支出；转账本金、调整、分账他人份额、结算全部排除出收支与预算；资产趋势与账户流向派生自资金变动，不依赖收支公式 | 单元 | `StatsTests`、`BudgetRolloverTests`；T05、T11、T13 | 未开始 | — |

## 9. BUD — 预算与储蓄目标（§10）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| BUD-01-01 | §10 BUD-01 · L238 | 支持月度总预算、一级/二级分类预算、自定义起止日期周期预算；每条预算绑定唯一币种、范围、起止/递归周期、基准金额、可选分类；不同币种独立 | 单元 + 集成 | `BudgetRolloverTests`；T15、T16 | 未开始 | — |
| BUD-01-02 | §10 BUD-01 · L238–L239 | 总预算与分类预算可同周期并存，不得相加后称总预算；一级分类预算覆盖子分类；同范围同币种不得创建重叠重复预算；父子重叠预算只分别展示、不求和 | 单元 + XCUITest | `BudgetRolloverTests`；T16 | 未开始 | 父子重叠是否允许见 §17 Q-04 |
| BUD-01-03 | §10 BUD-01 · L240 | 已使用 = 该期间原始支出 + 本人分账支出 + 手续费 - 对应分类/范围退款；负值如实显示；进度条仅视觉裁剪并标注负净支出/超额值 | 单元 | `BudgetRolloverTests`；T09、T11、T15 | 未开始 | — |
| BUD-01-04 | §10 BUD-01 · L241 | 可用额度 = 基础预算 + 上一相连周期正结转；剩余 = 可用额度 - 净支出；超额展示绝对金额；转账、校准、收入、结算不计预算 | 单元 | `BudgetRolloverTests`；T15、T16 | 未开始 | — |
| BUD-01-05 | §10 BUD-01 · L242 | 启用结转后未用额度带入下一相邻同币种、同范围、同周期类型预算；结转额 = max(0, 可用额度 - max(0, 净支出))；无下一相邻周期不结转、不产生负债式结转；历史修改重算后续链并说明变化、防重复结转 | 单元 + 集成 | `BudgetRolloverTests`；T15、T20 | 未开始 | — |
| BUD-01-06 | §10 BUD-01 · L243 | 预算提醒默认超额通知一次，阈值（如 80%、100%）可配置；同预算+周期+阈值使用幂等键；未授权通知时仍展示应用内状态 | 单元 + 人工 | `BudgetRolloverTests`、`NotificationTests`；T29 | 未开始 | 100% 阈值与超额通知去重见 §17 Q-12 |
| BUD-01-07 | §10 BUD-01 · L244 | 可查看历史周期预算；编辑未来预算规则不修改历史基础金额；修改某期需明确选择并重新计算结转 | 单元 + XCUITest | `BudgetRolloverTests`、`LedgerUITests`；T20 | 未开始 | — |
| BUD-02-01 | §10 BUD-02 · L248 | 储蓄目标含：名称、币种、目标金额、可选截止日、进度、状态、图标、备注 | 单元 + XCUITest | `SavingsTests`、`LedgerUITests`；T17 | 未开始 | — |
| BUD-02-02 | §10 BUD-02 · L249 | 采用预算式资金 earmark：从选定同币种资产账户可分配金额中标记保留金并记录时间/增减额；不改变实际余额、不追加收支、不自动从银行扣款 | 单元 | `SavingsTests`；T17 | 未开始 | — |
| BUD-02-03 | §10 BUD-02 · L250 | 同一账户多个目标分配合计不得超过该账户当前可用于分配的正余额（保存时检查）；后续实际支出导致余额不足时展示资金不足提示，不自动改历史目标 | 单元 + XCUITest | `SavingsTests`；T17 | 未开始 | “可分配正余额”口径见 §17 Q-06 |
| BUD-02-04 | §10 BUD-02 · L251 | 进度 = 已分配净额 / 目标额，允许达到或超过并如实展示；释放分配减少进度 | 单元 | `SavingsTests`；T17 | 未开始 | — |
| BUD-02-05 | §10 BUD-02 · L251 | 完成/归档/取消时明确选择保留分配或释放；目标删除不得造成账目变动 | 单元 + XCUITest | `SavingsTests`；T17 | 未开始 | — |
| BUD-02-06 | §10 BUD-02 · L252 | 真实资金转移须另建转账；可提供从目标页跳转转账；避免同一金额既作转账支出又作储蓄支出 | 单元 + XCUITest | `SavingsTests`、`LedgerUITests`；T17 | 未开始 | — |

---

## 10. DATA — 导入、导出、备份恢复与同步（§11–§12）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| DATA-01-01 | §11 DATA-01 · L259 | 经系统 Files 选择文件；UTF-8（含 BOM），正确解析引号、逗号、换行；其他编码给出转换提示 | 单元 + XCUITest | `ImportCSVTests`；T22 | 未开始 | — |
| DATA-01-02 | §11 DATA-01 · L260 | 预览并映射日期、账户、币种、类型、金额、分类、标签、备注、商家；区分金额正负与交易方向；不猜测无法判断的账户、币种或方向 | 单元 + XCUITest | `ImportCSVTests`；T22 | 未开始 | — |
| DATA-01-03 | §11 DATA-01 · L261 | 转账两端、退款关联、分账等复杂记录需 Ledger 原格式或明确关联键；普通第三方 CSV 不匹配时进入预览待修复，不得擅自当支出复制 | 单元 | `ImportCSVTests` | 未开始 | — |
| DATA-01-04 | §11 DATA-01 · L262 | 检查非法行、账户存在、日期、精度、分类、重复 ID/外部交易 ID；无外部 ID 的相似记录给出候选匹配（日期+账户+金额+类型+商家等），由用户明确跳过/保留，不直接误删真实重复消费 | 单元 | `ImportCSVTests`；T22 | 未开始 | — |
| DATA-01-05 | §11 DATA-01 · L263 | 提交前显示有效、冲突、错误及新增数量，可下载错误清单；确认后事务性写入或明确按批报告；默认拒绝非法行混入 | 单元 + 集成 | `ImportCSVTests`；T31 | 未开始 | — |
| DATA-01-06 | §11 DATA-01 · L264 | 保存 ImportBatch 及业务 ID 用于防重复与回顾；重复导入同一 Ledger 导出默认跳过相同 ID；内容不同需明确处理（不静默覆盖） | 单元 + 集成 | `ImportCSVTests`；T22 | 未开始 | — |
| DATA-02-01 | §11 DATA-02 · L268 | 账单/统计页选择时间范围、账户、币种、分类、类型（支持全部）；过滤与查询逻辑一致；生成前显示范围、行数、敏感提示；经 Files/系统分享保存；空结果仍可导出含表头/空汇总 | 单元 + XCUITest | `ExportCSVTests`、`LedgerUITests` | 未开始 | — |
| DATA-02-02 | §11 DATA-02 · L272 | CSV：UTF-8 BOM、规范引号/换行、稳定字段与版本；含交易 ID、ISO 8601 发生时间、类型、账户 ID/名称、币种、金额、目标账户/币种/金额、分类明细、标签、商家、备注、关联 ID 等；复杂嵌套为正确转义 JSON；逻辑一笔交易一行 | 单元 | `ExportCSVTests`；T22 | 未开始 | — |
| DATA-02-03 | §11 DATA-02 · L273 | 真实 .xlsx 工作簿，至少含账单明细、账户资金变动、分币种收支汇总、分类汇总（可加预算页）；金额为数字单元格、币种列独立、无混币种总计；Excel/Numbers 可打开 | 单元 + 人工 | `XLSXWriterTests`；T23 | 未开始 | 需在 Excel/Numbers 实际打开验证 |
| DATA-02-04 | §11 DATA-02 · L274 | PDF 分页报表：标题、生成日期、范围与币种、净资产/收支、分类、趋势（可选图表）、所选明细；中文可读、分页有表头；非整屏截图 | 单元 + 人工 | `PDFReportTests`；T23 | 未开始 | — |
| DATA-02-05 | §11 DATA-02 · L275 | JSON 完整备份/恢复文件：全部财务业务数据、稳定 ID、关系、规则、历史、删除标记及版本；与筛选账单导出区分，完整备份不受账单过滤影响 | 单元 + 集成 | `BackupCodecTests`；T23 | 未开始 | — |
| DATA-02-06 | §11 DATA-02 · L277 | 金额导出为规范十进制字符串或精确最小单位；Excel 超出安全数字精度时保留精确文本列，不默默截断；文本字段防公式注入（导出转义且自家导入能还原）；数值字段保持数值 | 单元 | `ExportCSVTests`、`XLSXWriterTests`；T22、T23 | 未开始 | 安全整数阈值与前后缀规则见 §17 Q-11 |
| DATA-02-07 | §11 DATA-02 · L277 | 导出临时文件位于受保护目录，分享完成后合理清理；不导出密码、生物识别资料或 Keychain 数据 | 单元 + 审查 | `ExportCSVTests`、`BackupCodecTests`；T23 | 未开始 | — |
| DATA-03-01 | §11 DATA-03 · L281 | 备份封套含：format、schemaVersion、appVersion、createdAt、datasetID、货币精度/报表时区等业务设置、记录数组、完整性摘要（如 SHA-256，注明非身份鉴权） | 单元 | `BackupCodecTests`；T23、T24 | 未开始 | — |
| DATA-03-02 | §11 DATA-03 · L282 | 完整备份独立于 iCloud 实时同步；自动备份默认开启，首次有数据及变化后在前台/系统机会按日生成完整本地快照，默认保留最近 7 份日备份；可选复制到 Files/iCloud Drive；不强求后台精确时间 | 单元 + 集成 | `BackupRestoreTests`；T34 | 未开始 | 同日多次变化如何成快照见 §17 Q-07 |
| DATA-03-03 | §11 DATA-03 · L283 | 备份页显示最近成功时间、大小、手工创建、分享、恢复及失败状态；不得把未完成标为已备份 | 单元 + XCUITest | `BackupRestoreTests`、`LedgerUITests`；T34 | 未开始 | — |
| DATA-03-04 | §11 DATA-03 · L284 | 本地快照使用系统文件保护，不在 Widget/App Group 暴露完整账本；分享前提示 JSON 含敏感财务信息；说明外部文件不保证加密；用户可自行持有导出副本 | 集成 + 审查 + 人工 | `BackupRestoreTests`、`WidgetSnapshotTests`；T23 | 未开始 | — |
| DATA-03-05 | §11 DATA-03 · L285 | 恢复先解析版本、字段、金额、ID、关系、币种与完整性并预览；不认识的前向版本拒绝并保留原数据；默认完整替换、不静默合并；覆盖前生成恢复前备份、预览双方记录数、二次确认；事务性切换或失败回滚 | 单元 + 集成 | `BackupRestoreTests`、`BackupCodecTests`；T23、T24 | 未开始 | — |
| DATA-03-06 | §11 DATA-03 · L286 | iCloud 开启时恢复须明确警告同步影响，采用新 dataset generation/明确全量替换语义；旧 generation 迟到记录不得复活；恢复前阻止写入并校验，恢复后重建缓存、提醒、小组件 | 单元 + 集成 + 真机 | `BackupRestoreTests`、`SyncProjectionTests`；T34 | 未开始 | 真实云端切换需真机/CloudKit |
| DATA-03-07 | §11 DATA-03 · L287 | CloudKit 暂不可用时显示“云端切换尚未确认”，不宣传即时一致；恢复损坏文件、取消恢复或空间不足不清空原账本 | 单元 + 集成 | `BackupRestoreTests`；T24、T34 | 未开始 | — |
| DATA-04-01 | §12.1 · L293 | SwiftData 持久化 + CloudKit 私有数据库；App Group 仅承载必要小组件数据快照，不作为第二独立账本或余额事实 | 集成 + 审查 | `PersistenceTests`、`WidgetSnapshotTests` | 未开始 | — |
| DATA-04-02 | §12.1 · L294 | 本地 SwiftData 保存成功后立即可访问；云同步异步不阻塞记账；无 iCloud 账号、关闭/拒绝权限、无网络、配额不足时仍可本地记账，并展示可观察的服务状态与错误；不得用固定“已同步”伪装成功 | 单元 + 集成 + 真机 | `SyncProjectionTests`、`LedgerUITests`；T26、T29 | 未开始 | 真实 CloudKit 状态需真机/容器 |
| DATA-04-03 | §12.1 · L295 | CloudKit schema 兼容：唯一性约束不作实际唯一保证；不使用强制非可选持久关系；定义合理 inverse；必要业务关联由领域层校验；持久属性有默认值或可选；实际 Xcode target 验证全部模型可连 CloudKit | 集成 + 审查 | `PersistenceTests`；T26 | 未开始 | 模型可连 CloudKit 需实际 target 验证 |
| DATA-04-04 | §12.1 · L296 | 配置 iCloud/CloudKit、Background Modes - Remote notifications、合法签名与容器；验证开发 schema 初始化与生产部署；生产 schema 变更采取向前兼容演进 | 审查 + 真机 | 环境验证；T26 | 未开始 | 签名/容器/账号待实测 |
| DATA-04-05 | §12.1 · L297 | 无开发者签名、CloudKit 容器或真机时，必须报告无法验证项，不得伪造同步测试通过 | 审查 + 清单 | 本文件 §15；T26 | 未开始 | 已记录限制，待真机后更新 |
| DATA-04-06 | §12.2 · L301 | 逻辑 UUID 与 dataset generation 为应用级身份，不依赖数据库自增或唯一约束 | 单元 + 集成 | `SyncProjectionTests` | 未开始 | — |
| DATA-04-07 | §12.2 · L302 | 以单条已版本化交易聚合记录保存完整账户变动/分类明细（如 Codable 版本化 Data payload），保留少量可重建索引字段；不假设多 record 原子同步 | 集成 + 审查 | `PersistenceTests`、`SyncProjectionTests`；T27 | 未开始 | — |
| DATA-04-08 | §12.2 · L303 | 不可变 revision（logicalID、revisionID、parentRevisionID、时间戳、deviceID、deletion 标记）；按确定性规则选唯一有效版本；完整聚合验证后才参与计算；检测同父多分支、保留冲突版本并可查看/保留一方/生成修订；未解决冲突只应用一个确定性版本、不重复计入；其他记录用稳定 ID + revision/tombstone | 单元 + 集成 | `SyncProjectionTests`；T26、T27 | 未开始 | 确定性胜出规则见 §17 Q-02 |
| DATA-04-09 | §12.2 · L304 | 同一逻辑记录重放、重复 occurrence key、重复导入只计一个有效版本；依赖未到标记“待解析”，缺失账户/不完整分类不得当完整交易；到齐后重算 | 单元 + 集成 | `SyncProjectionTests`、`TemplateRecurringTests`；T14、T27 | 未开始 | — |
| DATA-04-10 | §12.2 · L305 | 删除标记保留并传播，旧版本迟到不复活；并发恢复/全量删除由 generation 仲裁，旧数据集不进入当前投影并提供明确冲突处理；无法自动安全仲裁的完整恢复冲突提示选择数据集并保留可导出的冲突副本 | 单元 + 集成 | `SyncProjectionTests`、`BackupRestoreTests`；T28、T34 | 未开始 | — |
| DATA-04-11 | §12.2 · L306 | 云端非即时一致；余额来自当前本地验证后投影；同步冲突、待解析记录有可见警告及诊断入口 | 单元 + XCUITest | `SyncProjectionTests`、`LedgerUITests`；T26、T27 | 未开始 | — |
| DATA-04-12 | §12.2 · L307 | 切换 iCloud 账号须防前一账号私有财务数据自动并入另一账号；提示用户确认备份、隔离或迁移 | 单元 + 人工 | `SyncProjectionTests`、`BackupRestoreTests`；T26 | 未开始 | 需真实 iCloud 账号切换验证 |

---

## 11. SEC — 隐私、安全与数据删除（§14）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| SEC-01-01 | §14 · L350 | Face ID/Touch ID 解锁（LocalAuthentication，可配置启用）；同时支持独立 App 密码锁；生物识别取消/不可用时提供密码回退；用户可选是否启用锁 | 单元 + 人工 | `AuthGateTests`、`LedgerUITests`；T25 | 未开始 | 生物识别需真机/模拟器 Enrolled 环境 |
| SEC-01-02 | §14 · L351 | 密码设置、修改、关闭需通过现有授权；验证信息存 Keychain，使用安全随机盐与受审查派生方案；不存明文、不写日志、不上传云端、不自研加密；错误次数限速 | 单元 + 审查 | `AuthGateTests`；T25 | 未开始 | — |
| SEC-01-03 | §14 · L351 | 忘记密码不可绕过保护读账本；可提供明确告知后的系统身份验证授权恢复；无可验证凭据不承诺找回；只能保留数据等待解锁或明确确认清除 | 单元 + XCUITest + 人工 | `AuthGateTests`、`LedgerUITests`；T25 | 未开始 | 恢复流程范围按 PRD 可选实现但不得绕过 |
| SEC-01-04 | §14 · L352 | 切后台立即覆盖含资产/账单内容的界面；回前台按设置重新认证；冷启动先锁再显示内容；不因应用切换器快照闪过泄露数据 | 单元 + XCUITest + 人工 | `AuthGateTests`、`LedgerUITests`；T25 | 未开始 | 真实切换动画/快照需真机/模拟器人工确认 |
| SEC-01-05 | §14 · L353 | 全局手动隐藏金额覆盖总览、账户、账单、统计及 Widget；用户可主动进入解锁表单（输入密码）查看，不泄露既有敏感数值；导出须用户主动确认，锁屏状态禁止导出 | 单元 + XCUITest | `AuthGateTests`、`LedgerUITests`；T25 | 未开始 | PRD L353 “解锁表单输入金额”措辞疑为“输入密码”，见 §17 Q-01 |
| SEC-01-06 | §14 · L354 | Widget、Spotlight、App Intents、通知不暴露财务内容：默认通知写“有待处理账单”；锁屏小组件只展示安全入口或遮盖状态；Spotlight 默认只索引页面/动作；小组件内容可选并尊重系统隐私、金额隐藏与锁定 | 单元 + 人工 | `WidgetSnapshotTests`、`NotificationTests`、`AppIntentTests`、`SpotlightTests`；T29、T36 | 未开始 | 需真机/Widget 环境验证 |
| SEC-01-07 | §14 · L355 | 使用系统沙盒/文件保护、私有 CloudKit 容器、Keychain；不声称 App 密码等同端到端加密；生产日志去除敏感金额、商家、备注、备份内容、认证数据；未经用户同意不加第三方遥测或广告 SDK | 审查 + 单元 | `AuthGateTests`、日志扫描；T25 | 未开始 | — |
| SEC-01-08 | §14 · L356 | 删除全部数据：展示影响范围（本地、App 管理备份、云端及其他设备）；先认证、二次确认（输入确认文字或等价）；停止周期规则/通知/后台任务，清理 Widget 快照、Spotlight 索引、缓存、相关 Keychain/设置；同步开启时用新空 generation/墓碑清除云端并显示等待同步/失败状态；提示外部副本自行删除；离线或云端未验证前不声称已全设备清除 | 单元 + 集成 + 人工 | `DataDeletionTests`、`SyncProjectionTests`；T28 | 未开始 | 云端清除状态需真机验证 |

## 12. SYS — iOS 原生系统集成（§15，P2 仍属正式范围）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| SYS-01-01 | §15 · L362 | 桌面小组件：WidgetKit 小/中尺寸，至少支持本月支出或预算、所选币种和账户余额（用户可选开启敏感展示）；点击打开相应页/快速记账；使用带时间戳只读快照，显示缓存过期提示或安全空态 | 单元 + 人工 | `WidgetSnapshotTests`；T29 | 未开始 | 需真机/Widget 环境 |
| SYS-01-02 | §15 · L363 | 锁屏小组件：提供快速记账入口，默认不显示敏感金额，遵循系统锁屏隐私 | 单元 + 人工 | `WidgetSnapshotTests`；T29、T36 | 未开始 | 需真机/Widget 环境 |
| SYS-01-03 | §15 · L364 | App Intents 提供添加收入/支出草稿、快速记账模板、打开账单/统计；须授权解锁及用户确认后才可写账，不绕过领域校验；Siri 不朗读未授权账目 | 单元 + 人工 | `AppIntentTests`；T29、T36 | 未开始 | 需 Siri/快捷指令真机环境 |
| SYS-01-04 | §15 · L365 | 本地通知：周期账单到期、预算阈值、每日记账提醒；按需申请权限、可单独关闭、时区变化时重排、防重；无权限时主功能仍正常 | 单元 + 人工 | `NotificationTests`；T29 | 未开始 | 需真机/通知权限验证 |
| SYS-01-05 | §15 · L366 | 使用 ShareLink 或其他原生分享接口分享导出文件；Files 导入/导出 | 单元 + XCUITest + 人工 | `LedgerUITests`；T23 | 未开始 | 真实 Files/分享面板需模拟器或真机 |
| SYS-01-06 | §15 · L367 | 成功/错误/确认采用适度系统触觉与原生动画；遵守“减少动态效果”；失败不得使用成功触觉反馈 | 单元 + 人工 | `LedgerUITests`、`AccessibilityAudit`；T29 | 未开始 | 触觉需真机 |
| SYS-01-07 | §15 · L368 | Core Spotlight 与可用 App Intents 入口；默认仅索引非敏感功能入口（如“记一笔”“账单”“账户”）；点击遵守锁策略；删除数据或关闭入口时清理索引 | 单元 + 人工 | `SpotlightTests`；T29、T36 | 未开始 | 需真机 Spotlight 验证 |
| SYS-01-08 | §15 · L370 | 不为精确调度扩大后台能力权限；Widget 更新频率、后台任务、快捷指令授权受系统控制；真实集成需在支持 iOS 26 的 SDK/真机验证，不仅模拟器界面 | 审查 + 人工 | 环境验证；T26、T29 | 未开始 | 当前无真机/runtime，见 §15 |

---

## 13. NFR — 导航体验、工程约束、非功能与交付（§1–§3、§16–§17、§20）

| ID | PRD 依据 | 验收摘要 | 验证方式 | 测试映射 | 状态 | 证据/备注 |
|---|---|---|---|---|---|---|
| NFR-UX-01 | §3 · L51 | 原生 TabView 四常驻页（总览、账单、账户、统计）+ 显眼“记一笔”全局入口（系统 tab action/toolbar/sheet 任一）；设置从总览右上角进入；用 NavigationStack/sheet/confirmationDialog/原生选择器/系统分享与文件界面，不自定义系统导航模仿第三方 | XCUITest + 审查 | `LedgerUITests` | 未开始 | — |
| NFR-UX-02 | §3 · L55 | 首次启动：说明离线与 iCloud、创建首个账户（可跳过）、设置币种/报表时区、选择是否启用锁；无强制登录 | XCUITest | `LedgerUITests`；T25 | 未开始 | — |
| NFR-UX-03 | §3 · L56 | 总览含：各币种净资产、收入/支出/结余、本月预算、近期交易、常用快速记账模板、币种选择、金额隐私开关 | XCUITest + 单元 | `LedgerUITests`、`StatsTests` | 未开始 | — |
| NFR-UX-04 | §3 · L57 | 账单页含：按交易日分组流水、日期/搜索/过滤器、币种汇总、批量选择、日历切换、点击详情 | XCUITest | `LedgerUITests`、`BillQueryTests` | 未开始 | — |
| NFR-UX-05 | §3 · L58 | 新增/编辑交易页含：类型、账户、金额、日期时间、分类、标签、备注、商家/交易对象、类型相关额外字段、保存 | XCUITest | `LedgerUITests` | 未开始 | — |
| NFR-UX-06 | §3 · L59 | 交易详情含：原始金额、各账户变化、拆分、关联退款/分账/周期来源、编辑与删除入口 | XCUITest | `LedgerUITests`；T09、T33 | 未开始 | — |
| NFR-UX-07 | §3 · L60 | 账户页按自定义组展示各账户与币种金额、资产负债区分、展开归档/隐藏项、新增排序及管理 | XCUITest | `LedgerUITests`；T18、T19 | 未开始 | — |
| NFR-UX-08 | §3 · L61 | 账户详情含：当前余额、初始余额、流水、余额趋势、信用额度/欠款（适用时）、转账、校准、隐藏、归档 | XCUITest + 单元 | `LedgerUITests`、`AccountRulesTests` | 未开始 | — |
| NFR-UX-09 | §3 · L62 | 统计页含：时间范围、币种、收支概览、趋势、分类/标签/商家/账户钻取、同期对比、导出 | XCUITest | `LedgerUITests`、`StatsTests` | 未开始 | — |
| NFR-UX-10 | §3 · L63 | 预算页含：周期、币种、分类预算、使用/剩余/超额、结转、历史预算 | XCUITest | `LedgerUITests`、`BudgetRolloverTests` | 未开始 | — |
| NFR-UX-11 | §3 · L64 | 储蓄目标页含：目标币种、金额、可选截止日、进度、存入/释放记录 | XCUITest | `LedgerUITests`、`SavingsTests` | 未开始 | — |
| NFR-UX-12 | §3 · L65 | 分账页按交易对象和币种查看应收、应付余额与结算状态 | XCUITest | `LedgerUITests`、`SharedExpenseTests` | 未开始 | — |
| NFR-UX-13 | §3 · L66 | 周期规则/模板页含：新增、停用、编辑、删除、查看已创建账单与待处理事项 | XCUITest | `LedgerUITests`、`TemplateRecurringTests` | 未开始 | — |
| NFR-UX-14 | §3 · L67 | 设置页含：账户类型/分类/标签/交易对象管理、报表时区、iCloud 状态、隐私/锁、提醒、备份恢复、导入导出、删除数据、关于 | XCUITest | `LedgerUITests` | 未开始 | — |
| NFR-UX-15 | §3 · L69 | 所有数据页具备：首次空态、无搜索结果态、错误提示、加载态（确有异步操作时）、访问受限态、安全遮罩 | XCUITest + 审查 | `LedgerUITests`、`AccessibilityAudit` | 未开始 | 逐页检查表见 §16.3 |
| NFR-UX-16 | §3 · L69 | 错误必须保留用户尚未保存的表单输入；所有按钮、筛选、导航真实可用，不得用无操作占位符交付 | XCUITest + 审查 | `LedgerUITests`；T31 | 未开始 | 逐页按钮清单见 §16.2 |
| NFR-UX-17 | §3 · L69 | 支持中文动态字体、VoiceOver 标签、不仅靠红绿表示收支、系统深浅色；图表同时有可访问数值/文字摘要 | XCUITest + 人工 | `AccessibilityAudit` | 未开始 | 真机 VoiceOver 需人工 |
| NFR-UX-18 | §1.2 · L23 | 原生体验：SwiftUI、Apple 系统导航、SF Symbols、原生表单、系统深浅色、无障碍、iOS 26 系统视觉规范 | 审查 + XCUITest | `LedgerUITests`、`AccessibilityAudit` | 未开始 | 系统视觉以实际 SDK 为准 |
| NFR-ENG-01 | §16.1 · L376–L378 | 固定技术栈：Swift、SwiftUI、SwiftData、CloudKit；Foundation、Swift Charts、LocalAuthentication、Security/Keychain、WidgetKit、AppIntents、UserNotifications、CoreSpotlight、OSLog、原生 PDF；iOS deployment target 26.0；Xcode 用支持 iOS 26 SDK 的稳定工具链 | 审查 + 构建 | 工程配置检查 | 未开始 | 当前仅 iOS 27.3 SDK，见 §15 |
| NFR-ENG-02 | §16.1 · L379 | 业务层与 UI 不绑定；Swift concurrency 控制 ModelContext 隔离、UI 主 actor；耗时导入/聚合/导出/文件读取不阻塞交互；不跨 actor 传不安全的模型实例，传 DTO/ID | 审查 + 集成 + 性能 | `PersistenceTests`、`PerformanceTests`；T30 | 未开始 | — |
| NFR-ENG-03 | §16.1 · L380 | 纯 Swift 原生实现，禁止 Flutter、React Native、网页套壳、Python 后端或运行时网络服务；优先无第三方依赖；如引入第三方须先列明必要性、许可证、维护状态、安全风险，获用户同意并锁定版本 | 审查 | 依赖清单/许可证记录 | 未开始 | 当前无第三方依赖清单 |
| NFR-ENG-04 | §16.1 · L380 | XLSX 必须真实 OOXML+ZIP 实现，不得 CSV 改后缀伪装；若引入依赖先获同意，否则使用受测的最小 OOXML/ZIP writer 并验证 Excel/Numbers 兼容 | 单元 + 人工 + 审查 | `XLSXWriterTests`；T23 | 未开始 | 对应 DATA-02-03 |
| NFR-ENG-05 | §16.2 · L384–L420 | 工程遵循推荐分层（App/Domain/Data/Features/Platform/SharedUI/Resources/LedgerWidgets/LedgerTests/LedgerUITests/Docs）；允许合理偏差但须在架构文档记录 | 审查 | 架构文档 | 未开始 | — |
| NFR-ENG-06 | §16.2 · L422 | 资金计算不得散落 View/ViewModel；所有写入经统一领域服务校验；统计复用同一投影/规则；MVVM 或 feature state + domain service，不为架构造无价值层 | 审查 + 单元 | `TransactionRulesTests`、`StatsTests` | 未开始 | — |
| NFR-ENG-07 | §16.2 · L422 | SwiftData schema 变更全部版本化迁移；升级失败不得自动删库重建；迁移前备份 | 集成 | `PersistenceTests` | 未开始 | — |
| NFR-REL-01 | §1.2 · L22 | 账目正确优先于界面数量；任何操作不得静默丢账、重复记账或产生孤立记录 | 单元 + 集成 + XCUITest | `TransactionRulesTests`、`PersistenceTests`；T31 | 未开始 | — |
| NFR-REL-02 | §17 · L426 | 可靠：崩溃、杀进程、离线、云同步延迟、导入失败与重复执行不导致部分入账；破坏性操作可理解、可确认 | 集成 + 人工 | `PersistenceTests`、`ImportCSVTests`；T31 | 未开始 | — |
| NFR-REL-03 | §0 · L11 | PRD 为唯一需求基线；无明确授权不得删除已确认功能，不得将核心财务逻辑替换为演示数据 | 审查 | 需求对照/验收表 | 未开始 | — |
| NFR-PRIV-01 | §1.2 · L25 | 隐私优先：无广告、无第三方追踪、无联网银行授权、不收集个人财务数据；未经用户同意不增加第三方遥测或广告 SDK | 审查 | 隐私清单/依赖审查 | 未开始 | 与 SEC-01-07 呼应 |
| NFR-SCOPE-01 | §1.2 · L26 | P0、P1、P2 均为已确认正式交付范围，按顺序完成但不得省略；范围外项见 §15.3 | 审查 | 本清单全量条目 | 未开始 | — |
| NFR-PERF-01 | §17 · L427 | 至少用 20,000 笔不同类型、多币种、50 个账户合成数据验证；常见账单筛选、月度汇总（已加载且适当索引）目标 1 秒内；记录设备/模拟器环境与测量值 | 性能 | `PerformanceTests`；T30 | 未开始 | 需可运行 runtime/真机；当前无法执行 |
| NFR-PERF-02 | §17 · L427 | 大型导出提供进度与取消、不阻塞 UI；未达标应记录测量与优化，不得伪造数据 | 单元 + 性能 + XCUITest | `PerformanceTests`；T30 | 未开始 | — |
| NFR-A11Y-01 | §17 · L428 | 支持动态字体、VoiceOver 可理解的账户余额/图表、按钮点按区域、颜色对比、减少动态效果 | XCUITest + 人工 | `AccessibilityAudit` | 未开始 | 真机 VoiceOver 需人工 |
| NFR-PERM-01 | §17 · L429 | 最小权限：首次使用相应功能时才申请通知、生物识别等；正常记账不因拒绝可选权限失效；不读取通讯录/位置/照片 | 单元 + 人工 + 审查 | `NotificationTests`、`AuthGateTests`；T29 | 未开始 | — |
| NFR-DATA-01 | §17 · L430 | 测试 fixtures/预览数据适当使用并与生产隔离；生产首次启动不得混入虚假交易或示例账户余额 | 单元 + 集成 + XCUITest | `PersistenceTests`、`LedgerUITests` | 未开始 | — |
| NFR-LOC-01 | §17 · L431 | 所有用户可见文案与报表格式遵循简体中文 iOS 本地化；币种代码/数字保留国际标准；String Catalog 便于扩展；货币符号歧义时明确币种（AUD A$ / USD US$） | 审查 + XCUITest | `LedgerUITests`、`AccessibilityAudit` | 未开始 | — |
| NFR-BUILD-01 | §17 · L432 | Swift 工程无编译错误、处理警告、无死链/临时核心实现；使用源代码管理、清晰提交；不提交开发者私钥、CloudKit 密钥或个人账单 | 构建 + 审查 | CI/本地构建日志、仓库扫描 | 未开始 | 当前无法在无 runtime 下完成运行验证 |
| NFR-DOD-01 | §20 · L495 | 先读 PRD、检查仓库（无工程则新建）、生成实施清单并按需求 ID 追踪；不要求继承旧 Ledger 学习项目 | 审查 | 本清单；README | 未开始 | — |
| NFR-DOD-02 | §20 · L496 | 首先确认 Xcode/iOS SDK 与签名限制；不能构建时仍交付源码、文档、可执行领域测试，并明确需用户在 Mac 验证项；禁止声称编译成功或真机通过 | 审查 | §15；测试报告 | 未开始 | 环境探测见 §15 |
| NFR-DOD-03 | §20 · L497 | 每阶段完成执行对应测试，记录命令、环境、结果、已知问题与未完成需求 ID；不得用 mock 展示替代真正数据库/同步/导出 | 审查 + 集成 | 测试报告；§16 gate | 未开始 | — |
| NFR-DOD-04 | §20 · L498 | 所有写入、预算、报表、导出、Widget 使用共享业务定义；先写或同步编写单元测试覆盖精确金额、边界、幂等、约束及资金影响 | 审查 + 单元 | `MoneyTests`、`BudgetRolloverTests` 等 | 未开始 | — |
| NFR-DOD-05 | §20 · L499 | 需求冲突或平台限制先保持账目稳定与数据不丢失；范围变更、额外服务/权限、付费依赖、不可逆数据行为须向用户确认；可逆 UI 细节可按系统规范决定并记录 | 审查 | §17 待确认项 | 未开始 | — |
| NFR-DOD-06 | §20 · L500 | 最终交付：完整 Xcode 工程/Swift 源码、测试 target、资源、README（安装/编译/签名/CloudKit 配置/运行测试）、架构与数据模型文档、iCloud 与恢复策略、CSV 样例与格式说明、测试与已知限制报告、需求验收表 | 审查 | 交付物清单 | 未开始 | — |
| NFR-DOD-07 | §20 · L501 | 所有 App 页面可导航、按钮真实工作、简体中文与深浅模式可用、范围无遗漏；未验证项、签名/容器配置、系统后台限制、第三方依赖写入报告；严禁虚假“全部完成” | 审查 + XCUITest | 最终验收表；§15 | 未开始 | — |

## 14. 验收测试矩阵 T01–T36（§18）

> PRD 最低要求 36 条，逐条保留。金额/账本均为隔离测试数据，不接触真实 iCloud。状态初始全部“未开始”；执行后在“状态”列更新，并在证据列记录测试名、环境、结果、日期/提交。测试层允许多层组合，主层在前。

| ID | 场景 | 前置 | 操作 | 预期（可断言） | 需求映射 | 测试层 | 状态 |
|---|---|---|---|---|---|---|---|
| T01 | 基础收支与余额 | 空账本；CNY 资产账户 A 初始 1000.00（生效日为过去）；餐饮/工资分类 | 记支出 12.34（A、餐饮）；记收入 100.00（A、工资）；查看总览与统计 | A 余额 1087.66；净收入 100.00、净支出 12.34（均为 CNY）；无跨币种汇总 | CORE-MON-01、ACC-03-01、TXN-02-01/02、STAT-01-03 | 单元 + 集成 | 未开始 |
| T02 | 金额精度、非法值与溢出 | CNY 账本 | 计算 0.10 + 0.20；分别输入 12.345、空值、非法字符、超 Int64 金额并保存 | 0.10 + 0.20 = 0.30 精确；非法值与溢出被原子拒绝，无部分保存、余额不变；不静默四舍五入 | CORE-MON-01/02/03 | 单元 | 未开始 |
| T03 | 币种精度 | JPY 账户与三位小数币种账户（如 KWD/BHD，以支持清单为准） | 解析/显示 JPY 100、三位小数 1.234；对 JPY 输入 100.5 | JPY 整数显示、1.234 保留三位；JPY 拒绝非整数小数；各自按币种精度格式化 | CORE-MON-01、ACC-01-04 | 单元 | 未开始 |
| T04 | 同币种转账 | CNY 账户 A=1000、B=0 | A→B 转账 200 | A=800、B=200；CNY 净资产不变、无收支；仅一笔转账聚合，不是两笔独立账单 | TXN-02-03/11、ACC-03-04、CORE-PERS-01 | 单元 + 集成 | 未开始 |
| T05 | 跨币种转账 + 手续费 | CNY A=1000；AUD B=0；手续费分类与 CNY 付款账户 | A 转出 CNY 500 到 AUD 账户（到账 AUD 105）；同聚合手续费 CNY 5 | CNY A 实际 -505（1000→495）、AUD +105；仅手续费 5 计 CNY 支出；转账本金不计收支；AUD 无支出 | TXN-02-04/12、CORE-MON-06、STAT-01-14 | 单元 | 未开始 |
| T06 | 信用卡刷卡与还款 | 信用卡 C=0；银行卡 B=1000 | C 刷卡 300（餐饮）；B 向 C 还款 300 | C：0→-300→0；B：1000→700；支出仅 300；还款为转账不计支出 | ACC-02-02/04、TXN-02-02/05 | 单元 + 集成 | 未开始 |
| T07 | 余额校准与删除 | 现金账户初始 100 | 校准至 95 并保存；再删除该校准；重复点击保存验证 | 先余额 95、后 100；均无支出/预算消耗；重复点击只生成一条校准 | ACC-04-01/02/03、TXN-02-06 | 单元 + 集成 | 未开始 |
| T08 | 拆分记账 | CNY 账户 1000；食品、日用品分类 | 支出 100 拆分为食品 60 / 日用品 40；尝试改为 60/30 并保存 | 账户仅 -100；分类 60/40；总支出 100；标签/商家不重复；不平衡保存被阻止 | TXN-03-01/02/03、STAT-01-04 | 单元 | 未开始 |
| T09 | 跨月部分/全额退款 | 上月支出 100（食品）；本月 | 本月录退款 30、20 并关联原交易；再尝试退款 51（累计 101） | 上月支出 100；本月净支出 -50 且单列退款 50；累计 101 被拒；退款不计收入；负净额不以饼图呈现 | TXN-04-01/04、TXN-02-07、STAT-01-13 | 单元 | 未开始 |
| T10 | 修改交易账户与金额 | CNY A=500、B=300；A 已支出 100 | 把该支出改为 B 账户、金额 80；查看历史与统计 | A 恢复 500；B=220；当月支出 80；原账户影响撤销、新影响生效 | TXN-05-01、CORE-PERS-02 | 单元 + 集成 | 未开始 |
| T11 | 我先付（AA） | 本人账户 1000；联系人甲、乙 | 本人先付 300，份额：本人 100、甲 120、乙 80 | 付款账户 -300；内部应收 +200；本人支出仅 100；未结甲 120、乙 80；净资产 -100 | ADV-03-01/02/04、TXN-02-09、ACC-03-02 | 单元 | 未开始 |
| T12 | 分账部分结算与防多收 | 接 T11：甲未结 120 | 甲还款 50；再还 70；再尝试还 1 | 甲未结 120→70→0；收入始终 0；收款累计 +120、应收归零；不允许超过未结额；不计预算 | ADV-03-05/06、TXN-02-10 | 单元 | 未开始 |
| T13 | 别人先付与偿还 | 现金 1000；本人应付份额 60 | 别人先付 60 并记录本人份额；随后本人偿还 60 | 支出 60 仅一次；内部应付 -60→0；现金 1000→940；结算不计收支/预算；他人份额不计本人资产负债 | ADV-03-03/05、ACC-02-05 | 单元 | 未开始 |
| T14 | 月末周期与跨设备重放 | 每月 31 日规则（1 月 31 日锚点、固定时区）；两设备同数据集 | 触发 2、3 月补算；跳过某次实例；另一设备重放同一 occurrence | 2 月取月末、3 月 31 日各一次；同一 occurrence key 只入账一笔；跳过实例不复生；不生成未来已入账交易 | ADV-02-01..08、CORE-DATE-01/03 | 单元 + 集成（后台机会另需人工） | 未开始 |
| T15 | 预算结转 | 月预算基准 1000、启用结转、净支出 600；下一期同范围预算 1000 | 计算本期剩余与下一期可用额度；修改历史支出后重算链 | 本期剩余 400；下一期基准 1000、可用 1400；历史修改后结转链重算且不重复结转 | BUD-01-03/04/05 | 单元 | 未开始 |
| T16 | 总预算与分类预算并存 | 月度总预算 500、餐饮分类预算 200 | 记录餐饮支出 150；查看两者使用 | 总预算消费 150、餐饮消费 150；不重复相加称总预算；各自展示 | BUD-01-01/02/04、STAT-01-10 | 单元 + 集成 | 未开始 |
| T17 | 储蓄 earmark | CNY 资产账户 1000；储蓄目标 1000 | 分配 200；释放 50；尝试超额分配 | 进度 150/1000；账户真实余额仍 1000、收支不变；超额分配被拒；可分配额不超过正余额减已分配 | BUD-02-01..04、BUD-02-06 | 单元 + 集成 | 未开始 |
| T18 | 多币种不混算 | CNY 账户 100；AUD 账户 100 | 查看总览、统计、账单汇总、导出汇总并切换币种 | 两币种独立显示；不出现“总资产 200”等混币种合计；各视图只含所选币种并明示币种 | CORE-MON-05、ACC-03-02、STAT-01-01、TXN-01-05 | 单元 + XCUITest | 未开始 |
| T19 | 隐藏/归档仍有余额 | 账户有余额 100；另有已归档账户含余额 | 隐藏账户；归档另一账户；尝试在归档账户新增普通交易；恢复归档 | 隐藏只影响展示，历史与总资产保留；归档阻止普通新交易、保留历史/余额；恢复后可继续交易 | ACC-01-08/09、ACC-03-03 | 单元 + 集成 + XCUITest | 未开始 |
| T20 | 跨月历史写入/删除 | 跨 2 个月交易；启用结转的预算；统计与标签数据 | 写入后修改/删除上月一笔支出；查看趋势、同期对比、预算 | 各日期余额趋势、同期对比、预算结转全部重算；结果可追溯；无重复结转或漏算 | CORE-PERS-02、STAT-01-05/06/11、BUD-01-05 | 单元 + 集成 | 未开始 |
| T21 | 非互斥标签 | 标签 A、B；支出 100 同时标 A、B | 查看标签统计与总支出 | 标签 A=100、B=100；总支出仍 100；界面注明合计可能超过总消费；不用可求和饼图 | CAT-01-05、STAT-01-08 | 单元 + XCUITest | 未开始 |
| T22 | CSV 往返与注入防护 | 含逗号、中文、引号、换行、公式前缀的备注/商家；部分 ID 已存在 | 导出 CSV → 再导入同一文件；导入含 =、+、-、@ 前缀文本 | 字段完整可还原；公式前缀被安全转义且自家导入能识别；已存在 ID 跳过不重复；非法行不混入 | DATA-01-01/04/06、DATA-02-02/06、TXN-05-05 | 单元 + 集成 | 未开始 |
| T23 | Excel/PDF/JSON 导出 | 多币种、拆分、退款、分账、预算数据 | 导出 xlsx、PDF、JSON；用 Excel/Numbers/PDF 阅读器打开；JSON 恢复后核对 | XLSX 真工作簿可打开，sheet/数字单元格/独立币种列正确；PDF 中文可读且有分页表头；JSON 恢复后余额与关系一致 | DATA-02-03/04/05、DATA-03-01/05 | 集成 + 人工（外部应用） | 未开始 |
| T24 | 损坏/未知版本/取消恢复 | 已有账本与最近备份 | 导入损坏 JSON、未知前向 schemaVersion、取消恢复 | 拒绝恢复且原数据完好；未知版本不尝试迁移；取消后无数据变化 | DATA-03-05/07、`BackupCodecTests` | 单元 + 集成 | 未开始 |
| T25 | 锁、后台遮罩与 Face ID 失败 | 已启用锁（生物识别或密码）；有敏感数据 | 切后台；冷启动；触发 Face ID 失败/取消；输入密码；查看应用切换器快照 | 切后台立即遮罩；认证前不显示账目；失败可密码回退；应用切换器无敏感快照；手动遮罩生效 | SEC-01-01/02/04/05、SEC-01-03 | 单元 + XCUITest + 人工/真机 | 未开始 |
| T26 | 离线记账与双设备冲突 | 两设备同 iCloud 账号；断网 | 离线记账；恢复网络；双设备并发编辑同一交易并重放 | 本地功能正常；同步后同一逻辑交易只计一次；冲突可见并可解决；不出现虚假“已同步” | DATA-04-02/08/11、CORE-PERS-03 | 单元 + 真机（CloudKit） | 未开始 |
| T27 | 转账乱序/关联暂缺 | 转账聚合；模拟同步记录乱序或缺失账户/分类 | 仅投递一端 postings 或缺失依赖；随后补齐 | 依赖未到标记待解析，不半笔入账；完整合法后两端一起生效；补齐后重算正确 | DATA-04-07/09、CORE-PERS-01 | 单元 + 集成 | 未开始 |
| T28 | 全量删除后旧版本迟到 | 设备 A 执行删除全部数据生成新空 generation；设备 B 离线保留旧记录 | B 上线同步旧记录；检查云端删除状态 | 当前数据集不复活旧记录；云端删除待确认/失败有明确状态；不宣称全设备已清除 | DATA-04-10、SEC-01-08、DATA-03-06 | 单元 + 集成 + 真机 | 未开始 |
| T29 | 权限拒绝与系统集成时效 | 拒绝通知；Widget 数据过期；Spotlight/快捷指令存在 | 拒绝通知后记账；打开过期小组件；锁定状态用 Spotlight/快捷指令打开入口 | 核心功能仍可用；Widget 显示过期提示/安全空态；无敏感内容；未授权不写账 | SYS-01-04/07、SEC-01-06、NFR-PERM-01、BUD-01-06 | 单元 + 人工/真机 | 未开始 |
| T30 | 20,000 笔查询/图表/导出 | 20,000 笔不同类型、多币种、50 账户合成数据（隔离库） | 账单筛选、月度汇总、图表、导出；记录设备/模拟器与耗时 | 合计正确；筛选与月度汇总 ≤1s（已加载/适当索引）；导出有进度可取消、不阻塞 UI；有测量记录 | NFR-PERF-01/02、BILL-01-08、CORE-MON-02 | 性能 + 集成（需运行环境） | 未开始 |
| T31 | 保存失败/进程中断/重复保存 | 已有账本；可注入失败 | 模拟保存失败、杀进程、快速双击保存；重启后检查 | 原数据保持；无半笔资金变动、无重复逻辑记录；可重试；未保存输入保留 | CORE-PERS-03、TXN-05-05/06、NFR-REL-01/02 | 单元 + 集成 + XCUITest | 未开始 |
| T32 | 跨时区、DST、闰日、月末 | 多时区交易；报表时区可切换；覆盖 DST 切换日、2 月 29 日、月末 | 按日/周/月/年分桶；切换报表时区；执行周期补算 | 半开区间正确；分日/月边界一致、无重复漏计；切换时区有历史分组变化提示；闰日与月末正确 | CORE-DATE-01..04、ADV-02-03、BILL-01-01/06 | 单元 | 未开始 |
| T33 | 编辑/删除已退款或已结算原交易 | 已退款原交易；有部分结算的分账 | 尝试直接改原金额/删除原交易；尝试删除已有结算的分账 | 非法操作被阻止并明确说明关联；需先撤销退款/结算；不得留孤立记录或静默篡改 | TXN-04-05、ADV-03-07、TXN-05-02/04 | 单元 + 集成 + XCUITest | 未开始 |
| T34 | 自动备份恢复、覆盖与旧云数据 | 自动备份已生成；iCloud 开启；存在旧 generation 记录 | 用自动备份恢复；手工覆盖恢复；同步旧 generation 数据 | 恢复前备份存在；新 generation 有效；旧记录不复活；失败保留旧账；云端切换状态可见 | DATA-03-02/05/06、DATA-04-10 | 单元 + 集成 + 真机 | 未开始 |
| T35 | 信用卡正余额、资产透支 | 信用卡余额为正；普通资产账户透支为负 | 查看各币种净资产与资产负债列示 | 负债正余额计入资产合计；资产负余额计入负债合计；分币种列示、不混算 | ACC-02-01/02、ACC-03-03 | 单元 | 未开始 |
| T36 | 未授权快捷指令/锁屏 Widget | 设备锁定或未授权；锁屏 Widget 与 App Intents 可用 | 触发“添加支出”Intent；点击锁屏 Widget 快速记账；向 Siri 询问账目 | 不直接写账、不泄露金额；进入授权/草稿/确认流程；遵守锁策略；Siri 不朗读敏感账目 | SYS-01-02/03/07、SEC-01-06、DATA-04 | 单元 + 人工/真机 | 未开始 |

**矩阵执行约定**：单元测试用内存/隔离数据库，不污染真实 iCloud；每条测试记录用例名、命令、环境（Xcode/SDK/模拟器或真机型号）、结果、日期与提交 SHA。当前受环境限制无法执行的层已在 §15 单列，不得以“未执行”标为“通过”。

---

## 15. 环境限制、待实测项与范围外清单

### 15.1 环境探测结果与限制（2026-12-21）

| 项目 | 当前事实（本机探测/已知） | 对验证的影响 | 解除条件/动作 |
|---|---|---|---|
| Xcode / Swift | Xcode 27.3（27C47）；Swift 6.4.4；仅安装 iOS 27.3 SDK 与 iphonesimulator 27.3 SDK | 可用 27.3 SDK 编译 deployment target 26.0；无法直接复现“仅 iOS 26 SDK”的构建/运行行为 | 记录实际构建环境；以部署目标 26.0 为准并在真机/对应 runtime 验证 |
| iOS Simulator runtime | `xcrun simctl list runtimes` 为空；无可用模拟器设备（存在 unavailable 的旧 runtime 记录）；**用户将手动安装 runtime** | 无法运行 XCUITest、模拟器单元/集成/性能测试，无法验证 UI 流程、Files/分享、Widget 扩展在模拟器的表现 | 安装可用 Simulator runtime 后重跑并回填；本清单不把任何未运行项标为通过 |
| 真机 | 当前无可用真机/未连接；Agent 无法操作真实设备 | 无法验证 Face ID/Touch ID、通知、Widget、锁屏 Widget、App Intents/Siri、Spotlight、触觉、真实 CloudKit 同步与后台机会 | 用户提供真机与签名后按 §15.2 逐项人工验证 |
| 签名 / Apple Developer / CloudKit 容器 | 清单初始化时仓库尚无工程与证书配置；开发者账号、CloudKit 容器、生产 schema 部署未验证/未知 | 无法验证 CloudKit 同步、iCloud 账号切换、开发/生产 schema、Remote notifications、云端清除与恢复 generation 的真实行为 | 配置合法签名与容器后执行 T26/T28/T34 等，并记录开发/生产部署结果 |
| 工程与构建状态 | 清单初始化时（约 17:50）仓库仅含 PRD 基线；随后并行 M0 任务开始创建工程（约 17:53 可见 `Ledger.xcodeproj/`、`Ledger/`、`LedgerTests/`、`LedgerUITests/`、`Docs/ARCHITECTURE.md` 等） | 本清单未获得任何可复现的编译/测试证据；工程文件存在不等于编译或测试通过，全部条目仍为“未开始” | M0 完成后由负责人补构建/测试命令、环境与结果；未通过前不改状态 |
| GitHub | 远端 `origin` 已有（`git@github.com:Rick-Miao/Ledger.git`，分支 `main`）；本次清单按要求未 commit/push | 阶段 gate 的“提交 GitHub”尚无证据 | 阶段负责人按 §16 提交并推送；记录提交 SHA |
| 外部应用（Excel/Numbers/PDF 阅读器/Files） | 尚未生成真实文件 | DATA-02-03/04、T23 的兼容性只能待生成后实测 | 生成导出物后在 macOS 外部应用人工打开验证并附截图/结果 |

> 结论：当前可交付的是“需求追踪基线与源码/领域测试（待 runtime 后可执行）”；**不得**在当前环境声称已完成 iOS 编译、XCUITest、真机、CloudKit、Widget、通知或 Face ID 验证。

### 15.2 需真实设备 / 签名 / CloudKit 验证的条目（单列）

| 验证项 | 关联需求 / 测试 | 所需条件 | 当前状态 | 计划验证方式 |
|---|---|---|---|---|
| CloudKit 私有同步、服务状态与错误展示 | DATA-04-02/04、T26 | 合法签名 + CloudKit 容器 + 两设备同账号 | 未开始 | 真机双设备：离线记账→联网→核对只计一次与冲突提示 |
| CloudKit schema 与模型兼容、开发/生产部署 | DATA-04-03/04、T26 | Xcode CloudKit 能力、开发者账号 | 未开始 | 在真实 target 初始化开发 schema，检查生产部署与向前兼容 |
| revision 冲突、乱序、待解析（真实投递） | DATA-04-08/09/11、T26/T27 | 真机/CloudKit + 可注入测试数据 | 未开始 | 领域/投影测试 + 真机并发编辑；保留冲突副本 |
| 全量删除后旧数据不复活、云端删除状态 | DATA-04-10、SEC-01-08、T28 | CloudKit 账号 + 第二设备 | 未开始 | 真机双设备离线旧数据迟到；核对 generation 与状态 |
| 恢复时云端 generation 切换与提醒/小组件重建 | DATA-03-06、T34 | iCloud 开启 + 备份文件 | 未开始 | 真机恢复，观察云端切换确认/失败状态 |
| iCloud 账号切换隔离 | DATA-04-12、T26 | 两个 iCloud 账号 | 未开始 | 人工切换账号，确认不自动并入并提示 |
| Face ID / Touch ID、密码回退、限速 | SEC-01-01/02、T25 | 生物识别真机（或已 Enroll 模拟器） | 未开始 | 人工：失败/取消/回退/连续错误限速；核对应用切换器快照 |
| 桌面/锁屏 Widget、时效、锁屏隐私 | SYS-01-01/02、SEC-01-06、T29/T36 | 真机安装 Widget 扩展 | 未开始 | 添加小/中/锁屏 Widget；核对过期/空态/遮盖与深链 |
| App Intents / Siri / 快捷指令授权 | SYS-01-03、T29/T36 | 真机 + 快捷指令 | 未开始 | 未解锁/未确认时调用，确认只进草稿/授权，不写账不朗读 |
| 本地通知（周期/预算/每日）与权限拒绝、时区重排 | SYS-01-04、BUD-01-06、T29 | 真机通知权限 | 未开始 | 授权/拒绝/关闭单类/改时区，核对防重与主功能可用 |
| Spotlight 索引、锁策略、清理 | SYS-01-07、T29/T36 | 真机 Core Spotlight | 未开始 | 搜索入口、锁屏打开、删除数据后索引清理 |
| 触觉反馈与减少动态效果 | SYS-01-06、NFR-A11Y-01 | 真机 | 未开始 | 成功/失败/确认触觉；开启“减少动态效果”检查动画 |
| 真机 VoiceOver、动态字体、对比度 | NFR-A11Y-01、NFR-UX-17 | 真机 + 辅助功能 | 未开始 | 逐页 VoiceOver 走查；记录读数与点按区域问题 |
| 后台补算机会（周期到期） | ADV-02-05、T14 | 真机后台机会 | 未开始 | 回前台/后台刷新机会补算；核对不依赖通知成功 |
| 真机 20k 性能与大型导出 UX | NFR-PERF-01/02、T30 | 真机（并记录型号/iOS） | 未开始 | 合成 20k/50 账户数据，记录耗时与交互响应 |
| 真实 Files / 分享 / 外部 Excel、Numbers、PDF 打开 | DATA-02-03/04、SYS-01-05、T23 | 模拟器或真机 + macOS 外部应用 | 未开始 | 用 Files 导出/导入，macOS 打开 xlsx/pdf 并截图 |

### 15.3 范围外清单（§1.3 / 各节明确不做，仅作范围守卫，不计入需求条目总数）

| 守卫 ID | 范围外事项 | PRD 依据 |
|---|---|---|
| S-01 | 银行 API 自动拉取交易、联网银行授权 | §1.3 L30、§1.2 L25 |
| S-02 | 投资管理、实时行情、股票/基金交易 | §1.3 L30 |
| S-03 | 独立报销审批流程（个人分账仍在范围） | §1.3 L30、L32 |
| S-04 | 信用卡机构对账单自动计算、免息期、还款计划预测 | §4 ACC-02 L90 |
| S-05 | 多人共享账本/多人同时编辑协作、自动催款、支付链接 | §1.3 L30、§8 ADV-03 L213 |
| S-06 | 票据拍照/OCR、定位记录、自动获取实时汇率 | §1.3 L30、§5.1 L113 |
| S-07 | 自建后端、应用自有账号登录 | §1.3 L30、§1.1 L17 |
| S-08 | Android/macOS/iPad/Apple Watch 专用界面及多语言界面 | §1.3 L30 |
| S-09 | 订阅收费系统 | §1.3 L32 |
| S-10 | 广告、第三方追踪、收集个人财务数据 | §1.2 L25、§14 L355 |

## 16. 阶段 Gate 清单 M0–M6（§19）

> 每个阶段必须“可运行增量 + 测试证据 + 文档/清单更新 + GitHub 提交”四者齐备才可关门。状态初始均为“未开始/未达成”。上一阶段未过的核心规则不得被下一阶段绕过。提交要求：阶段结束提交并推送到 `origin/main`（或明确的阶段分支），提交信息带阶段号（如 `M1: core domain ...`），在本表记录 SHA；禁止提交私钥、CloudKit 密钥、个人账单、DerivedData。

| 阶段 | 交付物（必须可用） | Gate 条件（全部满足） | 必须的测试/证据 | 提交 GitHub | 状态 |
|---|---|---|---|---|---|
| M0 技术可行性 | Xcode 原生工程、App + 测试 target、deployment target 26.0；SwiftData + CloudKit 容器配置/签名结论；无 iCloud 本地运行；单聚合转账原型；XLSX 方案原型；本清单确认；环境报告 | 工程可构建（记录实际 SDK）；测试 target 可运行并至少含 Money 冒烟；无 iCloud 可本地启动读写；签名/容器限制有书面结论；单聚合转账与 XLSX 路线已验证或明确阻塞；本清单纳入仓库并建立追踪 | 构建/测试命令+环境+结果；T04 单聚合原型结果；XLSX 最小 writer 冒烟；§15 环境事实复测 | 阶段提交+推送，记录 SHA | 未开始 |
| M1 核心领域 | Money/Currency、版本化模型、账户/分类/标签/商家、交易 posting/allocation、转账/信用卡/校准/退款/拆分、统一校验、幂等与回滚；SwiftData 持久化/迁移基线；单元+集成测试 | T01–T11、T20、T32、T33、T35 的核心断言通过（不含 UI 层）；精度/溢出/时区边界/幂等测试通过；无 Float/Double 账务；失败无半笔；测试覆盖资金影响 | `MoneyTests`、`DateBucketTests`、`AccountRulesTests`、`TransactionRulesTests`、`SplitRefundTests`、`PersistenceTests` 结果；覆盖清单 | 阶段提交+推送，记录 SHA | 未开始 |
| M2 基础 UI | 原生四 Tab + 记一笔入口；首次启动、总览、账户列表/详情、新增/编辑/详情、账单搜索筛选批量、空态/错误态；隐私锁与金额遮罩；设置骨架 | XCUITest 覆盖首次启动、创建账户、记账、编辑、删除、筛选、多币种、锁；错误保留未保存输入；无占位按钮；T18/T19/T25/T31/T35 的 UI 层通过；编译 0 错；空态/遮罩逐页检查 | `LedgerUITests`（需模拟器 runtime）、`AuthGateTests`、UI 截图/记录、`AccessibilityAudit` 首轮 | 阶段提交+推送，记录 SHA | 未开始 |
| M3 扩展业务 | 模板、周期记账、分账/结算、全部统计、预算/结转/储蓄、日历、分类/标签/商家管理、设置完善 | T12–T17、T20、T21、T32、T33 通过；预算/统计/余额共用同一投影；无混币种；历史修改重算与结转链正确；ADV/STAT/BUD 的 UI 与按钮有效 | `TemplateRecurringTests`、`SharedExpenseTests`、`StatsTests`、`BudgetRolloverTests`、`SavingsTests`、`BillQueryTests`、`CategoryTagTests`、`LedgerUITests` | 阶段提交+推送，记录 SHA | 未开始 |
| M4 数据能力 | iCloud 版本/冲突/恢复删除方案落地；CSV 导入导出、Excel、PDF、JSON 备份恢复、自动备份、失败分支、迁移测试；同步设计/JSON 基线自 M0/M1 延续 | T22–T24、T27、T28（模拟层）、T31、T34（本地层）通过；xlsx 经 Excel/Numbers 实测、PDF 中文分页实测；注入防护与错误清单；CloudKit 云层明确标注“真机待验证/阻塞”，不伪造通过 | `ImportCSVTests`、`ExportCSVTests`、`XLSXWriterTests`、`PDFReportTests`、`BackupCodecTests`、`BackupRestoreTests`、`SyncProjectionTests`；外部应用打开记录；沙箱文件检查 | 阶段提交+推送，记录 SHA | 未开始 |
| M5 系统集成 | 桌面/锁屏 Widget、App Intents、本地通知、系统分享、触觉、Spotlight；设置中对应开关；只读快照与安全入口 | 可自动验证层通过（快照、通知幂等、Intent 授权门禁、Spotlight 清理）；T29/T36 已执行部分有结果；真机依赖项写入 §15.2；Widget 过期/空态/遮罩实现；无权限不阻塞核心；不夸大系统调度 | `WidgetSnapshotTests`、`NotificationTests`、`AppIntentTests`、`SpotlightTests`；真机/模拟器人工记录（如有） | 阶段提交+推送，记录 SHA | 未开始 |
| M6 完整验证 | 全量需求验收、20k 性能、无障碍、真机同步与权限、导出兼容、源码文档、README、架构与数据模型、iCloud/恢复策略、CSV 样例与格式、测试与已知限制报告、需求验收表、发布配置 | T01–T36 全部有结果（通过或明确未验证/阻塞及原因）；§1 仪表盘=明细；无未解释的 P0/P1/P2 缺口；性能/无障碍记录；所有页面可导航/按钮真实工作/简体中文与深浅色；DoD 7 项完成；README 可复现构建/测试；未验证项不称“全部完成” | 全量测试报告（命令、环境、结果、日期、SHA）；20k 测量；`AccessibilityAudit`；真机项证据；最终验收签字 | 阶段提交+推送，记录 SHA；必要时 tag/Release | 未开始 |

### 16.1 每阶段统一关门流程

1. 运行该阶段全部相关测试并归档结果（命令、环境、通过/失败、日期、SHA）；失败项建问题单，不上调状态。
2. 更新本清单对应行、§1 仪表盘、§15 环境与真机项、§18 变更日志。
3. 核对无“无操作占位按钮”、无跨币种合计、无 Float 账务、无重复逻辑记录、无未验证却标通过。
4. 代码提交并推送 GitHub，提交信息前缀阶段号；在本表 `提交 GitHub` 列记录 SHA。
5. 向用户/lead 汇报：已完成 ID、未完成/阻塞 ID、测试结果、已知问题；M6 前不得宣布全部完成。

### 16.2 逐页“所有按钮真实可用”抽查表（NFR-UX-16 / PRD L69）

| 页面 | 必须真实可用的操作（逐项点击验证） | 验证 | 状态 |
|---|---|---|---|
| 首次启动 | 创建首个账户、跳过建账户、选择币种、设置报表时区、启用/不启用锁、进入主界面 | XCUITest + 人工 | 未开始 |
| 总览 | 记一笔、进入设置、币种切换、金额隐私开关、近期交易进详情、模板快速记账、预算/统计入口 | XCUITest | 未开始 |
| 账单 | 新增、搜索、筛选、清空筛选、日期范围、日历切换、批量选择、批量编辑、批量删除、导出、点击详情 | XCUITest | 未开始 |
| 新增/编辑交易 | 保存、取消、类型、账户、分类、标签、商家新建/选择、拆分增删、退款关联、转账两端/汇率、删除、错误后保留输入 | XCUITest + 单元 | 未开始 |
| 交易详情 | 编辑、删除、撤销、查看退款/分账/周期来源、跳转关联交易、撤销结算 | XCUITest | 未开始 |
| 账户列表/详情 | 新增、编辑、拖动排序、隐藏、归档、恢复、分组/类型管理、转账、校准、改初始余额、余额趋势、查看流水 | XCUITest + 集成 | 未开始 |
| 统计 | 时间范围、币种切换、图表点选、钻取到筛选账单、同期对比切换、导出、空态新增入口 | XCUITest | 未开始 |
| 预算 | 新建、编辑、停用/删除、周期/币种/分类、结转开关、阈值、历史周期、超额钻取 | XCUITest | 未开始 |
| 储蓄目标 | 新建、编辑、分配、释放、完成/归档/取消时的保留或释放选择、跳转转账 | XCUITest | 未开始 |
| 分账 | 我先付/别人先付、多人分摊、等额辅助/余数预览、部分结算、撤销结算、按联系人查看未结 | XCUITest + 单元 | 未开始 |
| 模板/周期规则 | 新增、编辑、排序、停用、删除、跳过实例、补算范围/待处理展示、修复无效引用 | XCUITest + 单元 | 未开始 |
| 设置 | 各管理入口、报表时区、iCloud 状态/诊断、隐私锁、通知开关、备份创建/分享/恢复、导入、导出、删除全部数据、关于 | XCUITest + 人工 | 未开始 |
| 导入/导出/备份预览 | 选文件、映射、候选匹配、跳过/保留、错误清单下载、确认导入、取消、恢复预览/二次确认/取消 | XCUITest + 单元 | 未开始 |
| 系统入口 | Widget 深链、锁屏 Widget 快速记账、App Intents/Siri、通知点击、Spotlight、ShareLink | 人工/真机 | 未开始 |

### 16.3 逐页状态与遮罩抽查表（NFR-UX-15 / PRD L69）

> 每格需填“通过/不适用/缺口说明”并附证据；当前全部待检查。“遮罩”列要求锁定或手动隐藏时这些页面不显示敏感金额/备注/商家，且后台切换快照被遮盖。

| 页面/场景 | 首次空态 | 无搜索结果 | 错误提示且保留输入 | 加载态（有异步时） | 访问受限/安全遮罩 | 状态 |
|---|---|---|---|---|---|---|
| 总览 | 待检查 | 不适用 | 待检查 | 待检查 | 待检查 | 未开始 |
| 账单列表 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| 账户列表/详情 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| 交易表单/详情 | 待检查 | 不适用 | 待检查 | 待检查 | 待检查 | 未开始 |
| 统计/图表 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| 预算/储蓄 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| 分账/结算 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| 模板/周期 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| 设置/备份/导入 | 待检查 | 待检查 | 待检查 | 待检查 | 待检查 | 未开始 |
| Widget/锁屏/通知/Spotlight | 待检查（安全空态） | 不适用 | 待检查 | 待检查 | 待检查 | 未开始 |

---

## 17. 需求冲突、含糊点与待确认决定

> 原则：不阻塞合法实现。先按下表“建议默认口径”实现并在架构/实现文档记录；涉及业务范围或不可逆行为须向用户确认（PRD L499）。状态均为“待确认/建议默认”，不计入“通过”。

| 编号 | PRD 位置 | 含糊/冲突点 | 建议默认口径（或需用户确认） | 关联条目 |
|---|---|---|---|---|
| Q-01 | §14 L353 | “主动进入解锁表单输入金额”措辞不通，疑为“输入密码/认证后查看金额” | 按“认证后显示既有金额”实现；不要求用户输入金额；保持不泄露既有敏感值 | SEC-01-05、T25 |
| Q-02 | §12.2 L303–L305 | “确定性规则选择唯一有效版本”未指定胜出规则；与“删除标记保留、旧版本不复活”的优先关系需明确 | 同步设计文档定义确定性比较键（同一逻辑记录：有效 tombstone 优先于旧 revision；同父多分支按稳定比较键选一，其余保留冲突）。测试固定并写入审计；未解决冲突仅投影一个版本 | DATA-04-08/10、T26/T27/T28 |
| Q-03 | §4 L96、§8 L209 | 分账内部应收/应付账户既纳入净资产与资产负债合计，又“不在普通转账选择暴露”；是否在账户列表/资产明细展示未明 | 纳入同币种净资产及资产/负债合计；账户页以系统管理区/折叠方式展示，普通转账选择器不暴露；分账页提供明细 | ACC-03-02、ADV-03-04、T11、T18 |
| Q-04 | §10 L239 | “如允许不同类别父子预算重叠，只分别展示”使父子预算是否允许重叠成为待定 | 允许父子预算并存但分别展示、不相加；同币种同范围同周期不重复；UI 明示两者独立 | BUD-01-02、T16 |
| Q-05 | §9 L229 | “截至相同进度”未定义口径（按天/当前时刻；上月无对应日怎么办；年度如何截取） | 月度：本月 1 日至当前日 vs 上月 1 日至同序号日（不存在取月末）；年度：1/1 至当前日 vs 上年同期；以报表时区/首周日为准并在 UI 显示实际区间 | STAT-01-11、T20 |
| Q-06 | §10 L250 | 储蓄“当前可用于分配的正余额”是否扣除其他目标已分配额未明确；哪些账户可选未明确 | 可分配 = max(0, 账户当前余额) − 该账户全部有效目标已分配净额；仅同币种资产账户可选（不含信用卡/负债）；隐藏/归档账户可选性需确认，默认排除归档 | BUD-02-03、T17 |
| Q-07 | §11 L282 | “按日生成”遇到同日多次变化是覆盖当日还是多份；按哪个时区算“日” | 每自然日最多一份；同日后续变化更新/替换当日快照；保留最近 7 份日备份；日界线按报表时区（实现文档记录）；首次有数据即生成 | DATA-03-02、T34 |
| Q-08 | §6 L133、L145–L146 | 枚举只有 `refund`，但业务表同时列“支出退款”“收入冲回”；类型/方向如何建模未明 | 以原分配方向派生退款方向：原支出→退款减支出，原收入→收入冲回；同一 `refund` 聚合携带原 allocation 引用；不新增第 8 类型（如需可加子类型，需文档记录） | TXN-01-04、TXN-02-07/08、T09 |
| Q-09 | §5.2 L119、L95 | 普通交易“支持今天及过去”，未来交易通过周期；但 L95 又提“未来预约”不进余额；手动未来日期是否允许未明 | 普通交易表单禁止未来日期并提示用周期规则；周期“仅提醒确认”的待办以 OccurrenceRecord 表示、不进余额；若产品要允许预约，需明确其状态机 | CORE-DATE-04、T14 |
| Q-10 | §5.1 L113、§6 L150 | 跨币种转账“手输汇率辅助”与“以两端确认金额为准”的优先级；改一端是否自动改另一端、汇率显示精度未定 | 两端金额始终是唯一事实；汇率仅辅助计算；改一端可提示按汇率重算另一端但需用户确认（取整不静默）；保存用户确认值；汇率保留足够精度仅显示；不用于后续重算 | CORE-MON-06、TXN-02-04、T05 |
| Q-11 | §11 L273、L277 | “超出电子表格安全数字精度”的阈值与文本列规则未量化 | 定义安全整数阈值（如超过 15 位有效数字或绝对值 > 9,007,199,254,740,991 最小单位）；对超限金额在 xlsx 同时写精确文本列（如 `amountExactText`），数值列不截断；测试覆盖 | DATA-02-03/06、T23 |
| Q-12 | §10 L243 | 默认“超额通知一次”与可配置 80%/100% 阈值可能重复触发；默认阈值集合未明 | 默认阈值最少含 100% 超额提示；阈值按 预算+周期+阈值 幂等；100% 阈值与超额提示视为同一 dedup 维度，避免同周期重复；80% 为可选预警；未授权时仅应用内状态 | BUD-01-06、SYS-01-04、T29 |
| Q-13 | §9 L225 | 账户统计“流入、流出、净变动”是否包含转账/校准腿未明；仅写“标明转账、调整，避免当收入支出” | 账户维度包含所有资金变动（含转账、校准）并单独分类标注；总流入/流出可切换“仅收支”或分别列示，绝不与个人收支混淆；测试固定口径 | STAT-01-07、T04/T07 |
| Q-14 | §15 L362 | 桌面 Widget “至少支持本月支出或预算、所选币种和账户余额”中“或”含义不明 | 同时提供“本月支出/预算”“所选币种账户余额”两类可选数据；敏感展示默认关闭；未配置时显示安全空态 | SYS-01-01、T29 |
| Q-15 | §3 L55、L69 | 首次启动跳过建账户后，总览/记一笔等的引导与空态未明 | 主界面显示引导创建账户的空态；“记一笔”在无账户时进入创建账户引导；不阻塞浏览设置/导入等非记账功能 | NFR-UX-02、T25 |
| Q-16 | §14 L356 | 删除全部数据后的落点状态、锁设置/Keychain 是否全部清除、是否回到首次启动未明 | 完成后回到首次启动/全新空账本；清除业务数据、备份、缓存、Widget 快照、Spotlight、周期/通知、相关设置与业务 Keychain 项；提示需重新建账/设锁；云端删除状态可见 | SEC-01-08、T28 |
| Q-17 | §12.2 L307 | 切换 iCloud 账号的 UX（阻止同步/仅本地/迁移）与数据集隔离范围未定 | 检测账号变化即暂停同步并提示：备份并切换为新本地 dataset / 导出后隔离 / 取消；绝不自动合并两个账号数据；切换前保留原数据可导出 | DATA-04-12、T26 |
| Q-18 | §11 L259–L264 | “其他编码需转换提示”支持的编码清单；错误清单下载格式/位置未明 | 最低保证 UTF-8（含 BOM）；其他编码在预览前提示转换为 UTF-8，不猜解码；错误清单导出为 CSV 经系统分享/Files 保存 | DATA-01-01/05、T22 |
| Q-19 | §4 L77、§5.1 L108 | “受支持的 ISO 4217 币种”集合与三位小数币种清单未枚举 | 实现文档列出支持币种及 minor unit 精度表（至少 CNY/AUD/USD/JPY/KRW 与三位小数示例）；未知币种不可创建；金额解析按币种精度 | ACC-01-04、CORE-MON-01、T03 |
| Q-20 | §11 L285–L287、§12.2 L305 | 恢复/全量删除与云端旧 generation 的保留与清理策略（何时清旧记录、冲突副本保存位置/期限）未明 | 旧 generation 永不进入当前投影；保留可导出的冲突副本并提示用户处理；云端旧记录不参与投影，清理策略在同步设计文档定义；未确认前显示待同步状态 | DATA-03-06、DATA-04-10、T28/T34 |

> 另外记录两处**已确认不冲突**的易误读点：① T15 结转公式 `max(0, 可用额度 − max(0, 净支出))` 与“本期剩余 400 → 下一期可用 1400”一致；② 预算“已使用”含本人分账支出与手续费、不含他人份额与结算，与 T11/T13/T16 一致。

---

## 18. 变更日志

| 日期 | 版本 | 阶段/提交 | 变更 | 测试/环境 | 未完成/阻塞 |
|---|---|---|---|---|---|
| 2026-12-21 | v0.1 | M0 初始 · 未 commit/push（按任务要求） | 完整阅读 PRD（L1–L270、L271–L522）；建立全部需求条目、T01–T36 矩阵、环境限制、M0–M6 gate、逐页抽查表与待确认项；状态全部“未开始” | 环境探测：Xcode 27.3 (27C47)、Swift 6.4.4、仅 iOS 27.3 SDK；`simctl` runtimes 为空；清单初始化时仓库仅 PRD 基线（随后并行任务创建工程骨架，本清单未据其判定通过） | 无 runtime、无真机、CloudKit/签名未配置；所有功能与测试待实现 |

---

*本清单由 M0 需求追踪负责人创建；后续按 §0.3 更新。最后更新：2026-12-21。*

