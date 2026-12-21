# Ledger 架构与数据一致性设计

> 状态：M0 架构基线（2026-12-21）
> 需求唯一基线：根目录 `Ledger_PRD.md`。本文解释实现决策，不替代 PRD。

## 1. 环境与边界

- 开发机：macOS 27.3 (arm64)、Xcode 27.3、Swift 6.4.4、iOS 27.3 SDK。
- 部署目标：iOS 26.0；App 仅 iPhone，简体中文。
- 当前没有可用的 iOS Simulator runtime；用户将手动安装。运行时缺失期间，纯领域逻辑与 SwiftData 内存集成测试通过本地 Swift Package 在 macOS 上真实执行；iOS 编译使用 `generic/platform=iOS Simulator` 验证，UI 测试与设备/CloudKit 验证等待运行时就绪。
- 签名：Bundle ID `com.rickmiao.Ledger`，Team `HV4LLB63NL`，自动签名；entitlements 预留 CloudKit 容器 `iCloud.com.rickmiao.Ledger` 和 App Group `group.com.rickmiao.Ledger`。CloudKit 的真实可用性、同步与后台投递必须以运行证据确认，不能用固定文案宣称已同步。
- 无第三方运行时依赖。XLSX 使用自研的最小 OOXML + ZIP（STORE）writer；其余使用 Apple 系统框架。

## 2. 技术栈与目录

- Swift 6 / SwiftUI / Observation / SwiftData / CloudKit / Swift Charts。
- LocalAuthentication、Security/Keychain、UserNotifications、BackgroundTasks、WidgetKit、AppIntents、CoreSpotlight、OSLog、UIKit/CoreGraphics PDF 绘制。
- `Packages/LedgerCore`：纯 Swift 领域与数据层（金额、日历、实体、规则、投影、查询、导入导出、备份、记录持久化、`LedgerStore`）。仅依赖 Foundation/CryptoKit/SwiftData 等系统框架；可在 macOS 运行 `swift test`。
- `Ledger/`：App 入口、原生 SwiftUI 页面、平台适配与资源。
- `LedgerWidgets/`：WidgetKit 扩展（M5）。
- `LedgerTests/`：App 级/Xcode 集成与 UI 支撑测试；`LedgerUITests/`：XCUITest。
- `Docs/`：需求清单、数据模型、测试报告、CloudKit/恢复策略、格式与发布说明。

`LedgerCore` 是业务事实的唯一实现。View/ViewModel 不直接写 SwiftData，也不自行做资金计算；写入只经 `LedgerStore` 的统一校验，读取复用投影与查询服务。交易修改、删除、退款、分账、预算与导出都读取同一组有效聚合。

## 3. 金额、日期与多币种

- 所有持久化金额为 `Int64` 最小货币单位；币种为 ISO 4217 字符串。`Money`/`Currency` 提供精度、解析、格式化、溢出检查；账务、预算、聚合、持久化不使用 `Double`。图表渲染在精确结果完成后才转换为 `Double`，不回写。
- 解析器手工按币种精度解析十进制字符串，拒绝空值、非法字符、超过精度的小数、零金额（允许零的地方显式传入）、非法符号与 `Int64` 溢出。不静默舍入。
- `ReportingCalendar` 固定 Gregorian 日历、报表时区和 `firstWeekday`。所有区间是左闭右开 `[start, end)`；日/周/月/年桶由该日历真实端点生成，不使用固定 86400 秒推算。周期规则另存固定时区并保留本地锚点日（如 31 日），月末夹取、下月恢复锚点。
- 任何汇总都携带币种；跨币种永不合计。净资产按同币种账户净额分别列示资产/负债，符号决定列示：正余额计资产，负余额计负债（含普通资产透支与信用卡正余额）。

## 4. 持久化记录与 CloudKit 兼容

SwiftData 只有一个云同步业务实体 `LedgerRecordEntity`（一个版本化记录封套），不使用 SwiftData 关系、唯一约束或非可选无默认属性，避免 CloudKit 对关系、唯一性与非默认值的限制。业务类型由 `entityTypeRaw` + 版本化 `Codable` payload 表达；`recordID/logicalID/datasetID/generation/revisionID/parentRevisionID/createdAt/updatedAt/deletedAt` 为云可兼容的标量字段。这样一笔交易的全部 Posting、Allocation、关联详情在一个 payload 中原子提交，不会同步出“半个交易”。

记录分两类：

1. **可修订交易**（`transaction`）：每次新建/编辑/删除产生不可变 revision 记录（`recordID = revisionID`，`logicalID` 稳定，`parentRevisionID` 指向父 revision）。业务 payload 完整保存交易聚合、账户变动、分类分摊、退款/分账/周期来源及删除标记。
2. **其他业务实体**（账户、分类、预算、模板等）：稳定 `logicalID` 的当前版本记录；更新写新 revision，删除写 tombstone（`deletedAt`）。`BudgetPeriod`、`OccurrenceEvent` 等使用确定性 ID，保证跨设备重放幂等。

`Dataset` 以 generation 仲裁全量替换：每个业务记录带 `datasetID` 与 `generation`；投影只接受活动数据集。恢复/全量删除创建新数据集与递增 generation，旧 generation 记录即使迟到也不进入当前投影；本地替换成功后旧记录从本地存储删除/被新数据替换，以 CloudKit 删除传播并诚实显示待同步/失败。首次安装使用确定性 dataset ID/generation 1，降低多设备首次同时创建时的身份冲突。

云端合并后的重复记录/关系由应用层投影处理：

- 交易 revision 先按 `revisionID` 去重，再按 `logicalID` 建父链。缺少父节点的分支为“待解析”，不参与投影；父节点到齐后自动恢复。
- 同一逻辑记录存在多个叶子分支时，选择确定性版本并标记 `SyncConflict`，**只计一次**。优先级：`createdAt` 较新者；相同则 `revisionID` 字符串升序。冲突可查看双方并选择保留一方；被弃分支记录保留，未来旧分支若有新 revision 到达会重新报冲突。
- 其他实体以 `updatedAt` 较新者为当前版本，再以 `revisionID` 排序；tombstone 同样参与选择。数据集按 generation 最大者，再以 datasetID 确定性排序；同代冲突在诊断中提示。
- 交易投影额外进行结构/引用审计（账户、分类、标签、往来对象、退款关联、分账结算上限等）。不完整或非法的交易不进入余额、统计、预算、Widget 或导出，并给出修复入口。
- occurrence key、确定性 UUID（由 key 的 SHA-256 派生）、导入外部 ID 与 `idempotencyKey` 共同防止重复记录/重复入账。业务主键是应用级 UUID，不依赖 SwiftData 自增或唯一约束。

交易相关本地写入在一个 actor 的 `ModelContext` 中 `save()`；失败则 `rollback()` 且内存状态不更新，表单输入保留。恢复/全量删除先写本地恢复前备份，再整批替换并校验；失败保留旧数据。

## 5. 记录投影与资金事实

`LedgerProjectionEngine` 从记录集合派生不可变 `LedgerProjection`：

- 有效数据集、设置、各类实体字典；
- 有效交易 `[TransactionAggregate]`（含不同 revision 的确定性胜者；tombstone 不作为有效交易）；
- `ConflictView`、`PendingRevisionView`、`IntegrityIssue`、待解析数据集提示。

所有余额/趋势均由事实重算，不维护可独立漂移的余额缓存：

- `balance(asOf:)` = 期初余额（账户 `openingDate <= asOf`）+ `occurredAt <= asOf` 的全部有效 postings（含调整、转账、分账内部账户）。
- 交易创建时校验：类型/币种/方向/正金额/精度/溢出、账户存在且未归档、账户币种匹配、发生时间不晚于当前、不得早于相关账户开户日、同类/跨币种转账规则、拆分精确合计、调整差额、退款累计上限、分账份额合计、结算未结上限、分类方向、引用完整性。
- 初始余额只能在账户无任何交易时修改；有交易后只能校准。账户有交易后禁止改币种与资产负债性质；有引用时禁止删除类型/分组/分类/标签/往来对象/账户，须迁移或归档。

### 各类型资金与收支定义

- 支出：账户 `-A`；expense allocation `+A`（可按分类拆分，合计必须等于 A）。
- 收入：账户 `+A`；income allocation `+A`。
- 同币种转账：转出 `-A`、转入 `+A`，无 allocation；跨币种：两端实际金额分别过账，无 allocation；手续费是同一聚合中独立 expense allocation + 付款账户 postings，仅手续费计入支出。
- 余额校准：差额 = 实填实际余额 − 指定时刻账面余额（排除当前校准），posting 为差额；不计收支/预算；不改写既往交易。重复请求通过 `idempotencyKey` 幂等。
- 退款/收入冲回：独立交易，链接原交易与原 allocation，金额不超过原 allocation 剩余可退额；expense refund 的 allocation 为 expense 方向负数，income reversal 为 income 方向负数；账户增加（原支出）或减少（原收入）。退款复制原交易商家/标签/分类快照，原交易在有退款时禁止修改/删除。
- 个人分账（我先付）：付款账户 `-总额`，系统应收账户 `+他人份额`，own expense allocation `+本人份额`；仅本人份额计支出。总资产净影响为 `-本人份额`。
- 个人分账（别人先付）：系统应付账户 `-本人份额`，own expense allocation `+本人份额`；不记录他人份额为本人资产/负债。总资产净影响为 `-本人份额`。
- 分账结算：应收到账 `现金 +`、`应收 -`；偿还应付 `现金 -`、`应付 +`；均无 allocation，不计收支/预算；累计结算不超过未结额。内部分账账户按币种由系统唯一管理，不出现在普通转账/普通记账的账户选择中，但纳入净资产。

## 6. 查询、预算与统计口径

- 账单：统一 filter 对象用于列表、搜索、筛选、日历、统计钻取、导出。转账账户过滤命中任一端且不重复；金额区间必须显式币种；排序按报表时区交易日倒序 + 同一时刻稳定逻辑 ID。大列表先内存过滤并分页展示（每页 50），避免滚动期间反复全库扫描。
- 收支概览：总收入 = 正 income allocation；收入冲回 = 负 income allocation 绝对值；净收入 = 两者之差；总支出 = 正 expense allocation；退款 = 负 expense allocation 绝对值；净支出 = 两者之差；结余 = 净收入 − 净支出。负净支出如实显示，不用饼图表示负占比；使用带符号条形图/列表并单列退款。
- 资产趋势：区间起点期初余额 + 截至各桶终点的 postings 累计；每个桶终点按账户符号拆资产/负债/净资产，包含转账与校准，且不依赖收支公式。
- 账户统计：期初、流入、流出、净变动、期末、交易数；标明转账/调整，不把这些当收入支出。
- 标签非互斥：同一交易在每个标签下分别统计，图表注明合计可能超过总消费；不用于可直接求和的饼图。
- 商家包含未指定项；退款抵扣原商家金额但不计一次新消费。分类按 allocation 行计，支持一级汇总与二级展开。
- 同期对比：本月对上月、本年对上一年；完整周期或截至相同进度（按本地日期/时间对齐，遇到不存在的日期夹取），显示实际区间；前期为 0 时变化率写“不适用”。
- 预算：`BudgetPlan` 保存未来规则；`BudgetPeriod` 是 materialize 后的基础金额/起止快照。计划编辑不回溯已生成周期的基础金额；修改某期必须显式操作该期并重算后续链。使用 = 期间内本人份额/费用 allocation 净额（含手续费，按分类范围与币种）；结转 = 前一相邻同范围/币种/周期类型周期的 `max(0, 可用额度 − max(0, 净支出))`，仅在前一周期启用结转且存在相邻周期时可用；链路由事实动态派生，删除/回填历史自动重算，不重复累加。不同范围预算不求和冒充总预算。
- 储蓄：`SavingsAllocation` 只是对同币种资产账户可分配正余额的 earmark，不生成 posting/allocation，不影响余额与收支；账户当前正余额不足时只提示，不改历史分配。分配/释放保存时检查净额与账户可用额；完成/归档/取消时显式保留或释放。

## 7. 周期、模板与分账的幂等

- 模板仅保存预填字段，使用时生成草稿并经用户确认；引用归档/失效对象时阻止使用并提示修复，不替换。
- 周期 occurrence key = `ruleUUID|scheduledAtUTC(毫秒)`，固定 rule 时区与本地锚点；自动生成的交易逻辑 ID 与 occurrence 事件 ID 由 key 确定性派生。事件日志（pending/skip/result/error）按 `key + event` 确定性记录，投影合并为待处理/跳过/已生成/错误状态；skip 防止再生成，result 防止跨设备重复生成。未到期的 occurrence 永不入账。修改规则只影响未来新 key；既往交易独立存在；停用/删除规则保留历史；归档账户导致规则错误并提示修复。
- 后台机会（启动、回前台、BGAppRefreshTask）做补算；一次运行有上限并报告实际补算范围/剩余，不把通知当作记账证明；仅提醒模式到期只创建 pending + 本地通知。

## 8. 数据能力

- CSV 导出：UTF-8 BOM、RFC 4180 引号/换行、稳定版本字段、逻辑交易一行；复杂嵌套用转义 JSON；文本字段防公式注入（危险前导字符加 `'`，自家导入识别并还原），数值保持数值/规范十进制。CSV 导入支持自家格式无损往返与通用 CSV 显式映射；不猜测账户/币种/方向；冲突需用户选择，错误行不混入；`ImportBatch` 记录指纹、映射、计数与外部 ID 映射，事务性提交。
- XLSX：真实 OOXML + ZIP，至少 4 个工作表；安全范围内金额 numeric，同时提供精确文本列；超安全整数范围仅精确文本并显著标注；文本不作为公式；币种列独立，无混币种总计。
- PDF：原生分页报表（CoreGraphics/UIGraphicsPDFRenderer），中文字体、页眉/重复表头/页码、范围/币种/净资产/收支/分类/趋势与明细；不是截图。
- JSON 备份：完整封套（format/schemaVersion/appVersion/createdAt/dataset/settings/records/checksum）。SHA-256 覆盖规范化正文；恢复前校验版本、checksum、字段/关系/金额/引用，未知前向版本拒绝；预览记录数，二次确认，自动写恢复前备份，整批替换；iCloud 开启时使用新 generation 与旧代隔离并警告同步影响；失败保留旧数据。
- 自动备份：默认开启；首次有数据与变化后在前台/可用机会按日写本地受保护快照，默认保留 7 份；显示最近成功时间/大小/失败；分享前提示敏感信息。iCloud Drive/Files 外部副本由用户保存。
- 加密/备份边界：备份不包含 App 密码、生物识别资料或 Keychain 内容；JSON 外部分享不保证加密。

## 9. 安全与系统集成

- App 锁：本地授权（生物识别可选，始终保留 App 密码回退）；密码用随机盐 + PBKDF2-HMAC-SHA256（迭代次数版本化）派生，仅存 Keychain；错误限速；不存明文/日志/云端。系统未提供可用生物识别或验证失败时回退密码；忘记密码经明确告知后可尝试系统设备所有者认证授权重设，否则只能保留数据等待解锁或明确确认清除。
- 后台/冷启动：冷启动先锁后构建内容；切换器/失活显示不透明遮盖；回前台重新认证。全局手动遮罩同时作用于总览、账户、账单、统计、图表、Widget 与导出入口；解除遮罩需要授权（锁启用时验证生物识别/密码，未启用时仅显式确认）；锁屏/未解锁禁止导出。
- 全量删除：先认证、列明影响范围、输入确认短语；停周期、通知、后台任务，清 Widget 快照、Spotlight、缓存、App 管理备份、Keychain/设置，新空 generation + 旧记录删除/隔离；云端删除异步，显示待同步/失败，不宣称其他设备已即时清除；提示用户自行处理外部副本。
- Widget：只读 App Group 带时间戳快照与过期提示；默认不显示金额；锁屏/隐藏时遮盖或不显示。
- App Intents：只创建草稿/打开入口或经授权确认后写账，最终调用同一个 `LedgerStore` 校验；不朗读财务信息。
- 通知/Spotlight：默认最小披露；未授权不阻塞核心；通知 dedupKey 幂等；Spotlight 默认只索引非敏感入口并遵守锁。
- 隐私日志：OSLog 只记录无金额/商家/备注/凭证的非敏感诊断；不引入第三方遥测。

## 10. 测试与验证层

- `swift test`（macOS）：Money/日历/各交易/退款/分账/预算/统计/备份编码/导入导出/幂等/冲突/投影/性能（20k）等真实断言。
- Xcode 单元/集成测试（模拟器就绪后）：SwiftData `LedgerRecordEntity` schema、持久化重启、替换回滚、内存数据库集成、PDF 中文分页、XLSX/CSV/JSON 往返等。
- XCUITest（模拟器就绪后）：首次启动、建账户、收入/支出/转账、编辑、删除撤销、筛选、多币种、锁、设置、导入导出入口等；使用 `--ui-testing` 隔离存储，不触碰真实账本。
- 真机/人工：Face ID 真实生物识别、CloudKit 多设备、后台补算、通知投递、Widget 刷新、Spotlight、App Intents/Siri。无法记录真实证据的项目在需求清单中标“未验证/环境限制”，不宣称通过。

## 11. 已知取舍与待验证点

- 分账相关退款首版采用 PRD 允许的限制：存在结算时先撤销；无结算时通过删除分账并按实际收付款重新录入，不自动计算他人权益。UI 与文档明确说明。
- 通用第三方 CSV 只支持收入/支出单账户映射；转账/退款/分账需 Ledger 导出格式或 JSON 完整备份。
- 不对账单日/还款日做银行规则推算，仅保存与展示。
- XLSX STORE 压缩率较低但格式合规；Excel/Numbers 实际打开需在 M4/M6 记录环境验证。
- CloudKit 生产 schema、跨设备同步、提醒后台投递、Widget 实际刷新、Face ID 与真机行为取决于签名/账号/真机，当前尚不能验证，后续以实测证据更新。

## 12. 2026-12-21 实现落点与实测状态（补充）

- **App 入口与运行时**：`Ledger/App/LedgerApp.swift` → `RootView`；`AppRuntime` 统一创建 SwiftData 容器/`LedgerStore`、`AppServices`、`AppRouter`、`SyncMonitor`、`NotificationCoordinator`。根注入 store/services/router/syncMonitor/notifications；`RootView` 以单一 `.sheet(item:)` 路由快速记账、设置、预算、储蓄、模板、周期、分账、导出与交易详情；预算/储蓄/模板/周期/分账/详情均有“完成”关闭按钮。根内容与各根级 sheet 均挂 `.ledgerPasswordPromptHost()`，授权密码表单可覆盖在深层页面之上。
- **持久化启动策略**：真机签名构建默认 CloudKit；模拟器临时构建默认 `LedgerLocal` 并显示回退原因（避免无签名 CloudKit 权限时后台 SIGTRAP）；`--enable-cloudkit` 可显式尝试。`makeAppHandle` 对真机 CloudKit 初始化失败仍保留独立本地库回退。
- **运行时派生工作**：`store.changeTick` 驱动串行合并的派生循环：周期补算 → 通知同步 → Widget 快照 → 自动备份 → 消费待处理入口（Shortcut/URL）；后台由 `BackgroundTaskBridge`（BGAppRefreshTask）调用同一组工作；场景切换处理遮盖/锁定、Widget 隐私门禁刷新与后台排程。
- **UI 落点**：`Ledger/Features/` 下 11 个功能域共约 9 万行 Swift（含测试）；`SharedUI` 的 `AmountText` 与各报表/账务自建金额组件共同保证遮罩；图表在遮罩时整块替换为隐私占位、不渲染 Chart/轴/数值。Settings 14 个文件含管理/通知/iCloud/安全/导入/导出/备份恢复/删除全部数据。截图证据见 `Docs/evidence/`。
- **Core 扩展**：`Data/LedgerStore+ImportExport.swift`（约 1.7k 行）与 `+Backup.swift`（约 1.1k 行）、`Backup/BackupFileStore.swift`、`Export/`（XLSX/PDF）、`Platform/WidgetSnapshot.swift`、`Data/LedgerStore+Notifications.swift`；`LedgerBootstrap.*UnclassifiedCategoryID` 与默认 seed 键已统一为 `uncategorized` 并加回归测试。
- **平台**：`Platform/Security`（PasswordHasher/KeychainStore/AppServices/LockScreen/PasswordPrompt/PrivacyShield/AuthorizationPromptHost）、`Sync/SyncMonitor`、`Notifications/NotificationCoordinator`、`Widget/WidgetSnapshotCoordinator`、`AppIntents/{ShortcutBridge,LedgerAppIntents}`、`Spotlight/SpotlightCoordinator`、`Background/BackgroundTaskBridge`；`LedgerWidgets/` 真实 WidgetKit 扩展（总览 small/medium + 锁屏 accessory 快捷入口）。`Ledger.xcodeproj` 已手工加入 Widget target、LedgerCore 依赖与嵌入 Copy Files phase。
- **实测**：2026-12-21，iPhone 17 / iOS 27.3 模拟器：SwiftPM 254 tests / 37 suites 通过；Xcode `LedgerTests` 261 tests / 38 suites 通过（含 7 条 SecurityTests）；XCUITest 7 tests 全通过；generic simulator 构建 `BUILD SUCCEEDED` 且嵌入 `LedgerWidgets.appex`；普通启动（模拟器本机回退）成功。详细证据/未验证项见 `Docs/TEST_REPORT.md`。
- **仍未验证**：真实设备与 CloudKit 同步、Face ID/LAContext 系统弹窗、通知投递、BGTask 调度、Widget 实际刷新、Spotlight/Siri、Files/ShareLink、Excel/Numbers GUI、真机 20k 性能、全量 VoiceOver/动态字体。未以模拟器编译/单测替代这些结论。
