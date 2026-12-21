# Ledger

本地优先、多币种独立统计的个人记账 iOS 应用。SwiftUI + SwiftData（CloudKit 可选）+ 本地 Swift Package `LedgerCore`；**无第三方运行时依赖**。

- 需求基线：[Ledger_PRD.md](Ledger_PRD.md)
- 架构与口径：[Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)
- 需求追踪清单（223 条 + T01–T36 + 质量门）：[Docs/REQUIREMENTS_CHECKLIST.md](Docs/REQUIREMENTS_CHECKLIST.md)
- 实测与未验证项：[Docs/TEST_REPORT.md](Docs/TEST_REPORT.md)
- 数据格式 / 备份恢复 / 导入导出：[Docs/DATA_AND_BACKUP.md](Docs/DATA_AND_BACKUP.md)

> 当前验证快照：2026-12-21，iPhone 17 模拟器（iOS 27.3 / 24C64），Xcode 27.3 / Swift 6.4.4，部署目标 iOS 26.0。**个人版已实际安装并启动在已配对的物理 iPhone 17 上（免费个人团队签名，仅本机存储，App + Widget 进程运行中）**；CloudKit 跨设备同步、Face ID、通知投递、后台任务、Widget 运行时刷新仍未验证；详见 [TEST_REPORT](Docs/TEST_REPORT.md)。

## 已实现功能

| 领域 | 内容 |
|---|---|
| 首次启动 / 总览 | 无需登录；默认币种（28 种，含 3 位小数币种）、报表时区、每周起始日；可选首个账户；可选应用密码与生物识别回退；总览分币种净资产、本月收支、预算、近期交易、模板与储蓄入口 |
| 账户 | 账户类型/分组管理、排序、隐藏、归档、删除影响与迁移；信用卡额度/账单日/还款日；余额趋势（Swift Charts）；系统分账账户只读 |
| 交易 | 支出/收入/转账/余额校准/个人分账/退款冲回/分账结算；多分类拆分、手续费、跨币种双方金额、标签、商家、备注、日期；不可变 revision DAG、冲突/待解析与修复 |
| 账单 | 搜索、多条件筛选、金额区间（先选币种）、日历视图、分页、批量分类/标签/商家/删除、删除撤销、CSV/XLSX/PDF 导出入口 |
| 模板 / 周期 | 模板金额可留空、使用模板仅预填草稿；周期规则固定时区锚点、月末夹取、幂等 occurrence key、自动/仅提醒、待确认、跳过、失败重试、补算范围 |
| 报表 | 收支 7 项、分类（父含子）、仅 net 口径；现金流趋势、资产趋势、账户统计、标签、商家、日历摘要、同期对比（完整/相同进度）；预算/储蓄与统计钻取 |
| 预算 / 储蓄 | 月度总/分类/自定义周期预算、结转、阈值、显式调整本期基准；储蓄目标与账户 earmark、分配/释放/关闭处置、资金不足提示 |
| 数据 | Ledger CSV 无损往返（31 列，含 payload）；通用 CSV 显式映射；JSON 完整备份与校验和；恢复前备份 + 新 generation；自动/手工/恢复前备份；XLSX 四表；CoreGraphics/CoreText 中文分页 PDF |
| 隐私与安全 | 应用锁（PBKDF2-HMAC-SHA256 + 随机盐，仅 Keychain）、错误限速、密码/生物识别回退；后台不透明遮盖；全局金额遮罩；敏感操作二次认证；全量删除新 generation + 清理备份/Keychain/通知/Spotlight/Widget |
| 系统集成 | Local Notifications（最小披露、dedupKey 幂等）、BGAppRefreshTask（后台补算/备份机会）、WidgetKit（总览 + 锁屏“记一笔”，默认隐藏金额、带时间戳快照）、App Intents/App Shortcuts（只打开草稿/页面，不直接写账）、CoreSpotlight（仅非敏感功能入口）、深链 `ledger://`、触觉/分享（通过系统 UI） |
| iCloud | SwiftData + CloudKit 私有库（真机签名构建）；状态页只显示真实 `CKAccountStatus` 与 `NSPersistentCloudKitContainer` 事件；失败/未登录仍可仅本机记账 |

## 环境与运行

要求：macOS + Xcode 27.3（含 iOS 26+ SDK）、iOS 27.3 模拟器运行时；部署目标 iOS 26.0。未使用任何第三方包。

```bash
# 1) 打开工程（推荐在 Xcode 中选择已安装的 iPhone 模拟器，⌘R）
open Ledger.xcodeproj

# 2) 或命令行构建（generic iOS Simulator；含 LedgerWidgets 扩展嵌入）
Scripts/build-agent.sh lead build
# 产物：.build/agents/lead/xcode/DerivedData/Build/Products/Debug-iphonesimulator/Ledger.app
#       其中 PlugIns/LedgerWidgets.appex 已嵌入
```

**模拟器的 CloudKit 说明**：`Scripts/build-agent.sh` 构建不带开发者签名；临时模拟器构建默认使用独立本机库（`LedgerLocal`），避免无 iCloud 权限时 CloudKit 容器在后台初始化崩溃。带付费团队 iCloud 权限的真机构建默认启用 CloudKit；在已配置 iCloud 签名权限与账号的模拟器中可用 `--enable-cloudkit` 启动参数显式尝试。状态页会如实显示“仅本机存储/回退原因”。

### 只装自己的 iPhone（免费个人团队，无需付费签名）

如果只是自己用、装在自己的手机上，可以完全不使用付费开发者账号，也不需要 App Store 分发：

```bash
# 需要：iPhone 已解锁、已连接/配对、已开启开发者模式；Xcode 已登录 Apple ID（Settings → Accounts）
Scripts/install-personal-device.sh
# 也可指定设备：DEVICE_ID=<UDID> Scripts/install-personal-device.sh
```

脚本会：

1. 用 `-allowProvisioningUpdates` 为当前自动签名团队（本项目为 `HV4LLB63NL`，免费个人团队）创建/更新开发描述文件；
2. 以 `LEDGER_LOCAL_ONLY` 编译条件 + `Ledger/Resources/LedgerPersonal.entitlements` 构建个人版：**不启用 iCloud/CloudKit**，只保存本机；保留 App Group（Widget 可分享只读快照）、本地通知、Widget、本地备份与全部记账功能；
3. 通过 `devicectl` 安装到已配对的 iPhone 并启动。

**已验证**：2026-12-21 19:15 已用该脚本安装并启动到物理 iPhone 17；主 App 与 `LedgerWidgets` 扩展进程均在运行，真机截图见 [Docs/evidence/13-physical-iphone-ledger.png](Docs/evidence/13-physical-iphone-ledger.png)。

注意事项：

- **免费个人团队的签名通常 7 天后失效**（App 会无法打开）。到时重新运行同一脚本即可重新签名安装；**不要删除 App**，正常覆盖安装会保留本机数据。建议定期在 App 内创建完整 JSON 备份并保存到 Files。
- 首次安装若系统提示“未受信任的开发者”，到 iPhone `设置 → 通用 → VPN 与设备管理` 信任你的开发者证书。
- 个人团队**不支持 iCloud/CloudKit**：个人版是仅本机存储，不会跨设备同步；这不是崩溃/缺陷，状态页会说明。若以后使用付费团队并启用 iCloud，请改用完整 entitlements/构建配置（见下节），并先导出备份。
- 直接打开 Xcode 对当前工程点 Run 仍会使用完整 iCloud entitlements，免费个人团队会报 “Personal development teams … do not support the iCloud capability”。请用上面的脚本；或把 Xcode 的签名团队换成支持 iCloud 的付费团队。

### 签名、CloudKit 与 App Group

工程已按现有开发配置设置（可在 Xcode Signing & Capabilities 改成你自己的团队）：

- Team：`HV4LLB63NL`；Bundle ID：`com.rickmiao.Ledger`
- CloudKit 容器：`iCloud.com.rickmiao.Ledger`（私有库）
- App Group：`group.com.rickmiao.Ledger`（Widget 只读快照 + 隐私/锁定标志）
- Widget Bundle ID：`com.rickmiao.Ledger.LedgerWidgets`
- Entitlements：`Ledger/Resources/Ledger.entitlements`、`LedgerWidgets/LedgerWidgets.entitlements`

真机首次运行需为 CloudKit 容器部署开发 schema（在 Xcode 的 CloudKit 数据库或首次运行镜像初始化）；完整版仍未在真机/真实 iCloud 账号上验证云端建库、双设备同步、账号切换、云端删除传播（免费个人团队也不支持 iCloud）。没登录 iCloud 时本地记账不受影响。切换 Apple ID / iCloud 账号前请先导出完整备份；不同账号的云端数据不会自动合并。

## 测试与验证

无运行时依赖的领域/存储测试（macOS，Swift Testing）：

```bash
Scripts/test-agent.sh lead
# 2026-12-21 最终：254 tests / 37 suites passed
```

iOS 模拟器（真机行为验证；需已安装 iOS 27.3 runtime 并启动一个模拟器）：

```bash
# 单元/集成测试（含仅在 iOS 编译的 SecurityTests：PBKDF2/Keychain/应用锁状态机）
xcodebuild test -project Ledger.xcodeproj -scheme Ledger \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UDID>' \
  -derivedDataPath .build/ios/DerivedData \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  -only-testing:LedgerTests

# 端到端 XCUITest（7 tests；每次以 --ui-testing --ui-testing-reset 启动内存库与隔离测试凭据）
xcodebuild test -project Ledger.xcodeproj -scheme Ledger \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UDID>' \
  -derivedDataPath .build/ios/DerivedData \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  -only-testing:LedgerUITests -parallel-testing-enabled NO
```

- 在受限终端/自动审查沙箱里 `xcodebuild test` 可能报 `Pseudo Terminal Setup Error`（无法分配 pty）。在正常终端或允许 pty 的会话中运行即可；本会话用 `danger-full-access` 完成了运行。
- 模拟器测试证据：**261 tests / 38 suites passed**（`LedgerTests`，含 7 条 SecurityTests）；**7 XCUITests / 0 failures**；日志路径与截图见 [TEST_REPORT](Docs/TEST_REPORT.md)。
- 测试覆盖：金额/币种、日历/DST、交易规则与完整性、账户/分类/标签/迁移、revision DAG/冲突/待解析、SwiftData 持久化、模板/周期/预算/储蓄/账单查询、统计引擎、CSV/备份/恢复/删除/导出（17+14 条专项集成测试）、Widget 快照隐私、安全层等。
- **未自动化/未验证**：完整版/付费团队的真机 CloudKit 签名、Face ID/触控 ID 系统弹窗、CloudKit 同步、iCloud 账号切换、通知实际投递/权限弹窗、BGTask 调度、Widget 在桌面/锁屏的实际刷新、Spotlight 搜索/点击、Siri/App Intents 运行、分享面板/Files 选择器、Excel/Numbers GUI 实开、真实打印、VoiceOver/动态字体全量走查、20k 数据在真机上的性能。个人版真机安装与启动已验证；仅本机存储。详见 [TEST_REPORT](Docs/TEST_REPORT.md)。

模拟器 UI 测试启动参数：`--ui-testing` 使用内存 SwiftData、隔离 UserDefaults/Keychain 命名空间并禁用真实生物识别弹窗；`--ui-testing-reset` 额外清空测试命名空间。不要用普通启动参数把它当生产隔离手段。

## 工程结构

```
Ledger/                     App target（SwiftUI 界面 + AppRuntime/AppServices/平台集成）
  App/                      LedgerApp、RootView、AppRuntime、AppRouter、AppServices
  Features/                 Onboarding、Dashboard、Accounts、Transactions、Templates、Recurring、
                            SharedExpenses、Analytics、Budgets、Savings、Settings
  SharedUI/                 金额遮罩文本、主题、卡片/徽标/选择器
  Platform/                 Security、Sync、Notifications、Widget、AppIntents、Spotlight、Background
LedgerWidgets/              WidgetKit extension（总览 + 锁屏快捷入口）
Packages/LedgerCore/        无 UI 的领域层：Money、Time、Models、Rules、Data、Queries、Analytics、
                            Budgets、Savings、Recurring、ImportExport、Backup、Export、Platform
LedgerTests/                Swift Testing 测试（同时供 SwiftPM 与 Xcode 测试 target 使用）
LedgerUITests/              XCUITest 端到端测试
Ledger.xcodeproj            工程、scheme、App/单元/UI/Widget targets
Scripts/                    构建/测试辅助脚本
Docs/                       架构、需求清单、研究笔记、验收报告、截图证据
Prototypes/                 XLSX 原型与验证（非运行依赖）
```

## 关键设计口径（摘要）

- **账务金额**：一律 `Int64` 最小货币单位；`Double` 不参与记账/统计/导出数值计算；多币种不折算、不相加，各币种独立展示。
- **交易不可变 revision DAG**：同 `logicalID` 以 `parentRevisionID` 串联；缺失父节点 → 待解析，不参与余额；多分支 → 冲突，按确定性 winner 应用一个候选并保留其他候选；解决冲突也记录为 revision。
- **统一写入校验**：`TransactionValidator` 在写入/编辑/导入/周期生成时复用；`TransactionIntegrityAuditor` 对持久化/同步/导入结果审计，非法交易不进入余额/统计并给出修复入口。
- **本地优先**：本地 SwiftData 保存成功即反馈；CloudKit 异步同步不阻塞；导出/恢复/删除都有显式确认与失败保留。
- **隐私**：应用锁独立于系统密码（PBKDF2 + Keychain，仅本机）；金额遮罩全页生效（含图表整块不渲染、Widget 默认遮挡）；通知不包含金额/商家/备注；Spotlight 仅索引功能入口；删除全部时清 Keychain 锁记录并新 generation。
- **数据安全边界**：不是端到端加密；CloudKit 私有库由 Apple 托管加密，完整 JSON 备份/导出文件不加密，用户分享时需自行保管。

## 文档

- [架构与数据口径](Docs/ARCHITECTURE.md)
- [需求追踪清单](Docs/REQUIREMENTS_CHECKLIST.md)
- [测试报告](Docs/TEST_REPORT.md)
- [数据格式、备份恢复与导入导出](Docs/DATA_AND_BACKUP.md)
- [脚手架与 Widget target 接入记录](Docs/SCAFFOLD_NOTES.md)
- [iOS 26/27 API 调研](Docs/research/IOS26_API_NOTES.md)、[XLSX 调研](Docs/research/XLSX_NOTES.md)
- UI 截图证据：[Docs/evidence/](Docs/evidence/)
