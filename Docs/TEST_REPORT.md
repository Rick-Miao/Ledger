# Ledger 测试与验收报告

> 快照时间：2026-12-21 19:15（Asia/Shanghai）。环境：macOS 27.3 arm64、Xcode 27.3 (27C47)、Swift 6.4.4、iOS 27.3 Simulator Runtime (24C64)、部署目标 iOS 26.0、测试模拟器 iPhone 17（UDID `F4C6E8E4-062E-4ED6-8B75-EDAF9934DD3F`）、物理 iPhone 17（UDID `00008150-0004256C0185401C`）。
>
> **诚实声明**：本报告只把实际执行并通过的项目标为通过。真实设备签名安装、CloudKit 同步、Face ID/触控 ID、通知实际投递、BGAppRefreshTask 调度、Widget 桌面/锁屏真实刷新、Spotlight/Siri 搜索与运行、Files/分享面板、Excel/Numbers GUI 实开、真实打印等未在本会话验证，见 §5。

## 1. 结果总览

| 验证 | 结果 | 证据 |
|---|---|---|
| SwiftPM 全量测试（macOS 领域/存储） | **254 tests / 37 suites passed**，exit 0 | `.build/agents/lead/logs/swift-test.log`（19:00） |
| Xcode 单元/集成测试（iOS 模拟器） | **261 tests / 38 suites passed**，exit 0 | `.build/ios/logs/unittest-1.log`（18:50） |
| XCUITest 端到端（iOS 模拟器，真实 App） | **7 tests / 0 failures passed**（225.2s） | `.build/ios/logs/uitest-full-final.log`（19:02）；xcresult `Test-Ledger-2026.12.21_18-58-46-+0800.xcresult` |
| Generic iOS Simulator 构建（App + Widget + 测试 targets） | **BUILD SUCCEEDED**，0 error / 0 warning（增量最终轮） | `.build/agents/lead/xcode/logs/xcodebuild.log`（18:59） |
| Widget 嵌入 | `Ledger.app/PlugIns/LedgerWidgets.appex` 存在，签名/独立 Bundle ID 正确 | `.build/agents/lead/xcode/DerivedData/.../Ledger.app/PlugIns/` |
| 普通 App 启动（非 UI 测试模式，模拟器） | 成功进入首次启动向导；进程保持存活；无崩溃 | `Docs/evidence/00-normal-launch-local-fallback.png` |
| **真机个人版**（免费个人团队签名，仅本机存储） | **已构建、安装并启动到物理 iPhone 17**；主 App 与 `LedgerWidgets` 进程均在运行 | `Scripts/install-personal-device.sh`；日志 `.build/ios/logs/personal-device-build.log`；真机截图 `Docs/evidence/13-physical-iphone-ledger.png` |
| 小程序/E2E 截图 | 12 张真实模拟器截图 | `Docs/evidence/01…12*.png` |

说明：SwiftPM 在 macOS 上跳过 `SecurityTests`（`#if canImport(UIKit)`，7 条）；所以 254 + 7 = 261 条 Xcode 测试。`@Test` 声明的总数为 261（含 SecurityTests 7 条）。Xcode 日志里的 XCTest 执行 0 tests 属正常：本工程全部用 Swift Testing 框架，`** TEST SUCCEEDED **` 与 Swift Testing 的 `Test run with 261 tests in 38 suites passed` 共同构成结果。

## 2. 命令与重现

```bash
# SwiftPM 全量（macOS）
Scripts/test-agent.sh lead

# Xcode 单元/集成（先启动一个 iOS 27.3 模拟器）
xcodebuild test -project Ledger.xcodeproj -scheme Ledger \
  -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,id=F4C6E8E4-062E-4ED6-8B75-EDAF9934DD3F' \
  -derivedDataPath "$PWD/.build/ios/DerivedData" \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  OTHER_SWIFT_FLAGS=-disable-sandbox \
  -only-testing:LedgerTests -parallel-testing-enabled NO

# XCUITest（真实 App；每次 launch 带 --ui-testing --ui-testing-reset）
xcodebuild test -project Ledger.xcodeproj -scheme Ledger \
  -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,id=F4C6E8E4-062E-4ED6-8B75-EDAF9934DD3F' \
  -derivedDataPath "$PWD/.build/ios/DerivedData" \
  -IDEPackageSupportDisableManifestSandbox=YES \
  -IDEPackageSupportDisablePluginExecutionSandbox=YES \
  OTHER_SWIFT_FLAGS=-disable-sandbox \
  -only-testing:LedgerUITests -parallel-testing-enabled NO

# 通用模拟器构建（含 Widget 扩展；不签名，用于编译级验证）
Scripts/build-agent.sh lead build

# 手动安装并运行（最新签名 simulator 构建）
xcrun simctl install booted .build/ios/DerivedData/Build/Products/Debug-iphonesimulator/Ledger.app
xcrun simctl launch booted com.rickmiao.Ledger
# 模拟器 UI 测试模式：
xcrun simctl launch booted com.rickmiao.Ledger --ui-testing --ui-testing-reset
```

环境备注：本会话最初在受限终端沙箱里执行 `xcodebuild test` 时，测试 Runner 启动报 `Pseudo Terminal Setup Error`（`IDEPseudoTerminalDomain Code 7`, `Operation not permitted`）。确认这是环境无法分配 pty，不是工程/测试错误；在放开 pty 的会话（本会话随后使用 `danger-full-access`）中同一命令正常启动并全部通过。普通终端/Xcode 不受此限。

## 3. 测试套件覆盖

### 3.1 SwiftPM 测试（254 条 / 37 suites；`LedgerTests/*.swift`）

| 文件 | @Test 数 | 覆盖 |
|---|---:|---|
| `MoneyTests.swift` | 8 | 28 币种解析/格式化、3 位小数、溢出/非法字符/符号/零值、Int64 运算 |
| `CalendarTests.swift` | 7 | 报表日历、左闭右开、周首、DST、粒度 |
| `TransactionRulesTests.swift` | 15 | 支出/收入/转账/跨币种/手续费/校准/拆分、归档、日期、账户校验、金额平衡、完整性审计 |
| `AccountAndTaxonomyTests.swift` | 11 | 账户/类型/分组/分类/标签/商家 CRUD、归档、删除影响、迁移、系统账户保护、排序 |
| `ProjectionTests.swift` | 6 | revision DAG、确定性 winner/tie-break、待解析、解决冲突、dataset generation 隔离、审计排除 |
| `PersistenceTests.swift` | 5 | SwiftData 内存/文件持久化、重启、repository upsert/delete、replaceAll、失败回滚 |
| `TemplateAndRecurringStoreTests.swift` | 6 | 模板 CRUD/停用/归档/引用；周期月末、仅提醒、待确认/跳过、失败重试、编辑历史、删除保留 |
| `BudgetSavingsStoreTests.swift` | 8 | 预算回填/重算、总/分类/自定义周期、结转、调整本期、重叠校验、阈值；储蓄 earmark、关闭处置、shortfall、跨币种/超目标 |
| `BillQueryTests.swift` | 5 | 搜索、筛选叠加、转账两端只命中一次、分类父含子、标签/商家、金额区间需币种、半开日期、分组、汇总 |
| `StatisticsTests.swift` | 46 | 收支 7 项、分类/标签/商家、现金流/资产趋势（DST/粒度）、账户统计、日历汇总、同期对比、边界与舍入 |
| `BudgetSavingsTests.swift` | 27 | BudgetEngine/SavingsEngine 纯规则：结转、阈值 dedup、重叠、进度、资格、分配/释放/关闭、shortfall |
| `RecurringTests.swift` | 28 | occurrence key/锚点/固定时区/月末夹取、计划、事件合并、幂等/通知 dedup、错误重试 |
| `CSVTests.swift` | 26 | 31 列 Ledger CSV 往返、BOM/CRLF、防公式前缀、通用 CSV 解析/显式映射/相似候选、错误报告 |
| `BackupCodecTests.swift` | 21 | 备份封套/校验和/canonical JSON、快照/预览、恢复计划、前向版本、空代 |
| `BackupRestoreStoreTests.swift` | 8 | 备份→恢复往返、新 generation、恢复前备份、失败保留旧数据、requestID 幂等、全量删除（含 bootstrap/备份清理） |
| `ImportExportStoreTests.swift` | 9 | CSV 预览/冲突决策/提交幂等/整批回滚、错误清单；CSV/XLSX/PDF 导出编排与参数 |
| `ExportTests.swift` | 14 | XLSX 四表结构/对账/公式安全/文本转义；PDF 中文分页/页眉页脚/币种隔离/空数据；真实 store 集成；20k 性能 |
| `WidgetSnapshotTests.swift` | 2 | 只读快照编码/时间戳、敏感展示门禁（允许 + 未隐藏 + 未锁定）、空快照/清理 |
| `BootstrapConsistencyTests.swift` | 1 | 未分类系统分类常量与默认 seed 的确定性 ID 一致（修复回归） |
| `LedgerCorePlaceholderTests.swift` | 1 | 模块信息占位断言 |
| `SecurityTests.swift`（仅 iOS） | 7 | PBKDF2、密码策略、Keychain 往返、应用锁生命周期、错误限速、授权显示金额、后台/冷启动锁定 |
| **合计** | **261** | SwiftPM 254（去掉 Security 7）；Xcode 261 |

### 3.2 XCUITest（7 条，全部通过）

所有测试以 `--ui-testing --ui-testing-reset` 启动：内存 SwiftData、隔离测试 UserDefaults/Keychain，禁用真实生物识别系统弹窗；从首次启动向导开始。

| 测试 | 耗时 | 验证内容 |
|---|---:|---|
| `testOnboardingCreatesAccountAndQuickAddExpenseAppears` | 23.7s | 4 步引导、创建 CNY 现金账户、完成后进入总览、底部全局“记一笔”、保存 25.50 支出、交易出现在总览 |
| `testOnboardingSkipAccountThenCreateExpenseShowsValidationErrorInsteadOfFakeData` | 25.6s | 跳过首个账户 → 空账本（不伪造余额/交易）；无账户时保存被拒绝并保留表单；取消放弃 |
| `testSettingsCenterShowsRealManagementAndSecurityEntries` | 28.2s | 总览→设置 sheet→设置项存在→分类管理进入/返回→安全与锁页面 |
| `testAppLockLocksAfterBackgroundAndWrongThenCorrectPasswordUnlocks` | 34.2s | 引导启用应用锁 → 后台→回前台出现锁屏；错误密码保持锁定并显示错误；正确密码解锁回总览 |
| `testPrivacyMaskHidesAndRevealsAmountsWithAuthorization` | 21.4s | 总览隐藏金额→`¥••••`/无障碍“金额已隐藏”/按钮变为“显示金额”；再次点击恢复 |
| `testTransactionDetailEditDeleteAndUndo` | 46.8s | 账单 Tab 进入详情→编辑备注保存（留在详情，无返回栈丢失）→删除→已删除态→撤销恢复 |
| `testDeleteAllDataFromSettingsReturnsToFreshOnboarding` | 45.3s | 设置→删除全部数据→影响说明→中文确认短语→二次永久删除→完成页（本机清空、备份清理、云端说明）→返回首次启动向导 |

关键 UI 截图（均由最终 XCUITest 自动抓取并导出；位于 `Docs/evidence/`）：

- `00-normal-launch-local-fallback.png`：**普通（非 UI 测试）**启动的欢迎页（模拟器本机存储回退）。
- `01-dashboard-after-onboarding.png`、`02-dashboard-with-expense.png`、`03-dashboard-amounts-hidden.png`
- `04-settings-root.png`、`05-category-management.png`、`06-security-settings.png`、`07-lock-screen.png`
- `08-transaction-detail-edited.png`、`09-transaction-detail-deleted.png`
- `10-delete-all-impact.png`、`11-delete-all-completed.png`、`12-onboarding-after-delete-all.png`

## 4. 构建与入口验证

- 最终 `Scripts/build-agent.sh lead build`：`** BUILD SUCCEEDED **`，log 19:00；增量 0 warning。全量 clean 构建在本会话较早轮次由 matrix/ui-insights 记录为 0 error（4 条其它作用域 warning，已随后清理）；当前最终日志无 warning。
- 依赖图：`Ledger` → `LedgerWidgets`（嵌入 `PlugIns/`）→ `LedgerCore`（本地 package）；`LedgerTests` 同样宿主 App 并链接 `LedgerCore`。
- Widget：`LedgerWidgets.appex` 的 `CFBundleIdentifier = com.rickmiao.Ledger.LedgerWidgets`，Info.plist `NSExtensionPointIdentifier = com.apple.widgetkit-extension`，entitlements 含 App Group。
- 普通启动初次曾暴露真实问题：临时模拟器构建无有效 CloudKit 签名权限，SwiftData CloudKit 容器在后台初始化 `SIGTRAP`（崩溃报告 `Ledger-2026-12-21-183555.ips`）。修复：`AppRuntime` 在模拟器/无签名场景默认使用独立本机库并明确记录回退原因；真机签名构建启用 CloudKit；`--enable-cloudkit` 可显式尝试。复测普通启动成功（pid 存活、欢迎页可见、无新崩溃报告）。
- 引导 UI 与常规流程截图已核验视觉；未做像素级设计验收/动态字体全量审阅。

### 4.1 真机个人版安装验证（2026-12-21 19:14–19:15）

- 背景：本机只有 **免费个人开发团队**（Team `HV4LLB63NL` / “Pengzhe Miao”）；Xcode 自动签名尝试完整 entitlements 时明确报错：`Personal development teams ... do not support the iCloud capability`。这是 Apple 的团队能力限制，不是“不用签名”可以绕开。
- 处理：新增 `Ledger/Resources/LedgerPersonal.entitlements`（仅 App Group，不含 iCloud）和编译条件 `LEDGER_LOCAL_ONLY`（`AppRuntime` 强制 `LedgerLocal` 仅本机存储并显示原因）；新增 `Scripts/install-personal-device.sh`，用 `-allowProvisioningUpdates -allowProvisioningDeviceRegistration` + 命令行覆盖个人 entitlements 构建、安装、启动。项目默认的完整 CloudKit 配置保持不变。
- **实测结果**：
  - `xcodebuild ... -destination 'platform=iOS,id=00008150-0004256C0185401C' ... build` → **BUILD SUCCEEDED**；已生成 `iOS Team Provisioning Profile: com.rickmiao.Ledger` 与 `...LedgerWidgets`，App 与 Widget 均签名成功；**App Group 在个人团队下可用**（Widget 仍保留）。
  - `devicectl device install app` → **App installed**（bundle `com.rickmiao.Ledger`）；`devicectl device info apps` 列出 Ledger 1.0。
  - `devicectl device process launch` → **Launched application**；`devicectl device info processes` 同时看到主 App 与 `LedgerWidgets.appex` 进程；`devicectl device info lockState` 显示已解锁运行。
  - `devicectl device capture screenshot` 获取到真机总览界面（已有本机数据）：`Docs/evidence/13-physical-iphone-ledger.png`。
- 限制：个人版**不含 iCloud**（不验证 CloudKit），也没有在真机上重新走全部 XCUITest/通知/生物识别；免费签名预计约 7 天过期，届时重跑脚本重新签名安装即可（不要删 App）。完整版/付费团队真机 CloudKit 仍未验证。

## 5. 未验证 / 未自动化（必须知悉）

| 项目 | 状态 / 原因 |
|---|---|
| 真机安装（个人版） | **已验证**：免费个人团队自动签名、App + Widget 安装并启动（仅本机存储，无 iCloud）。见 §4.1。 |
| 完整版/付费团队真机 Device build、CloudKit entitlements | **未验证**。个人团队不支持 iCloud；本机无付费团队账号。 |
| CloudKit schema 初始化、跨设备同步、账号切换、云端删除 | **未验证**。无 iCloud 账号登录/真机；模拟器默认本机回退；`SyncMonitor` 只显示真实 CK 状态/事件，未伪造“已同步”。 |
| Face ID / 触控 ID 系统交互 | **未验证**。模拟器测试禁用生物识别；`SecurityTests` 覆盖密码/状态机与回退逻辑，但真实 `LAContext` 弹窗/取消路径未运行。 |
| 应用密码忘记 → 系统设备所有者验证重置 | **未验证** UI 系统弹窗；逻辑/降级说明已实现，单元测试未覆盖（需真实 LAContext）。 |
| 通知权限弹窗、实际投递、前台展示 | **未验证**。`NotificationCoordinator` 在 `--ui-testing` 下跳过系统通知；核心 dedup/记录逻辑已实现，未真机运行。 |
| BGAppRefreshTask 实际调度 | **未验证**。已注册标识/Info.plist 权限/处理器；后台机会由系统控制，模拟器 UI 测试不等待。 |
| Widget 桌面/锁屏实际显示与刷新 | **未验证**。已构建/嵌入并核对 Bundle ID 与 entitlements；无 Widget 交互/添加运行的证据。快照隐私门禁有单元测试。 |
| App Intents / Siri / App Shortcuts 运行 | **未验证**。代码编译；短语与系统发现依赖真机/系统。Intent 仅打开草稿/页面，不直接写账。 |
| Spotlight 搜索/点击、`NSUserActivity` 路由 | **未验证**（代码/编译；UI 测试模式跳过索引）。 |
| Files/分享面板、`.fileImporter`、ShareLink 实际保存 | **未验证**（Import/Export/Backup 深层 UI 未纳入 XCUITest；Core 导入导出/备份恢复测试通过）。 |
| Excel 16.118 / Numbers GUI 打开 XLSX、真实打印 PDF | **未验证**。openpyxl 990 checks、ZIP/XML、PDFKit 实测通过（见 export 报告与 `Docs/research/XLSX_NOTES.md`）。 |
| 统计/预算/储蓄/模板/周期/退款/结算/导入/导出/备份恢复的完整 UI 交互 | **未纳入 XCUITest**。Core 引擎/服务测试覆盖；仅设置入口/分类/安全页、编辑/删除/撤销、删除全部等已走 UI。 |
| 20k 数据真机性能 / 账单查询与月汇总 ≤1s | **未测**。macOS SwiftPM 下 XLSX 20k 约 2.0–2.2s（空载）/ 41MB；PDF 摘要约 0.7–1.2s；全明细 11.6s/803 页（debug，非 Release/真机保证）。 |
| VoiceOver 全量、动态字体最大字号、深浅色对比度 | **未系统审计**；代码使用语义字体/系统色/减少动态效果；仅少量截图看过。 |
| 多语言 | 仅简体中文（`zh-Hans`）UI；无英文产品化。 |
| Widget/平台在真机的签名能力 | Widget/App Group/CloudKit 能力需要正确 App ID/Provisioning；本会话未配置/验证。 |

## 6. 运行中发现并修复的真实问题

1. **系统“未分类”分类 ID 不一致**（dataops 发现）：`LedgerBootstrap.expenseUnclassifiedCategoryID/incomeUnclassifiedCategoryID` 原先用 `unclassified` key，而 `defaultCategories()` seed 使用 `uncategorized`；导致默认分类、手续费默认分类与多个 UI 编辑器引用找不到系统分类。已统一常量并新增 `BootstrapConsistencyTests` 回归（XCTest 261 条含通过）。
2. **未签名模拟器构建 CloudKit 崩溃**：见 §4；改为模拟器默认本机回退、`--enable-cloudkit` 显式尝试；普通启动复测通过。
3. **`categoryDeletionImpact` 访问级别**：UI 需要读影响范围，已改为 public。
4. **AppIntents**：`appShortcuts` 使用 `@AppShortcutsBuilder`，需直接列 `AppShortcut` 而非数组字面量（已修正）。
5. **Widget/默认分类/`ProgressView.controlSize(.25)` 等编译问题**：在集成过程中发现并修复；最终全 target 构建成功。
6. **XCUITest 发现的测试交互问题**（非产品缺陷）：SwiftUI Form 的 Toggle 需点击右侧开关区域；较长 Form 的 lazy 元素需滚动；确认对话框按钮可能重复出现需 `.firstMatch`；已据实调整测试并在真实 UI 上通过。
7. **从 Bills 推入的交易详情编辑后可正常返回详情并显示新备注**（最终 `testTransactionDetailEditDeleteAndUndo` 通过）。从总览以 root sheet 打开详情的嵌套 sheet 行为未被专项端到端覆盖，建议真机/后续回归检查编辑/退款等内层 sheet 关闭后是否仍停留详情。
8. **免费个人团队不支持 iCloud**：完整 entitlements 的自动签名失败（明确错误如上）；已新增个人 entitlements + `LEDGER_LOCAL_ONLY` + `Scripts/install-personal-device.sh`，并在物理 iPhone 上成功安装/启动个人版（仅本机存储、保留 Widget/App Group）。完整 CloudKit 配置仍保留给付费团队构建。

## 7. 测试资产位置

- 日志：`.build/agents/lead/logs/swift-test.log`；`.build/ios/logs/unittest-1.log`；`.build/ios/logs/uitest-full-final.log`；`.build/agents/lead/xcode/logs/xcodebuild.log`。
- XCUITest 最终 xcresult：`.build/ios/DerivedData/Logs/Test/Test-Ledger-2026.12.21_18-58-46-+0800.xcresult`（`.build` 不入 git）。
- 截图：`Docs/evidence/`（12 张 + 其余早期探索截图已清理）。
- XLSX/PDF 样例与独立验证：`.build/agents/export/artifacts/`（不入 git；可重跑 ExportTests 生成）；openpyxl 990 checks 记录见 export 报告。
- 需求状态与矩阵：[REQUIREMENTS_CHECKLIST.md](REQUIREMENTS_CHECKLIST.md)（以证据驱动状态；通过 0 的保守计数属于运行 UI 测试前的快照，最新验收以此报告与最终提交为准）。
- 数据格式与安全说明：[DATA_AND_BACKUP.md](DATA_AND_BACKUP.md)。
