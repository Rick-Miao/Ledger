# iOS 26 原生 API 与工程配置调研笔记（M0 / task-3）

> 调研日期：2026-12-21。只读 SDK 调研；未改工程文件、未安装依赖、未下载 runtime、未 commit/push。
>
> **后续状态（2026-12-21 19:03 追加）**：API 调研已大量落地（App 锁/LAContext、通知、BGTask、Widget、AppIntents、Spotlight、Swift Charts 等）；iPhone 17 / iOS 27.3 模拟器上 261 单测 + 7 XCUITest 通过，generic 构建含 Widget 扩展成功。Face ID、CloudKit 同步、通知实际投递、BGTask 调度、Widget 真实刷新、Spotlight/Siri 仍未验证；详见 `Docs/TEST_REPORT.md`。
>
> 环境：macOS 27.3 arm64；Xcode 27.3 (27C47)；iPhoneOS 27.3 SDK；部署目标 iOS 26.0；工程使用 Swift 6 语言模式。
>
> **验证等级**（全文使用）：
> - **[编译✓]**：用本机 `swiftc -typecheck -parse-as-library -swift-version 6 -target arm64-apple-ios26.0 -sdk $SDK -disable-sandbox -module-cache-path /tmp/...` 对 SDK 27.3 的类型检查通过。证明 API 在 26.0 target 下可用、签名正确，**不证明运行时行为**。
> - **[文档]**：Apple 官方文档/开发者论坛（用于 SDK 查不到的行为或约束，附链接）。
> - **[待实测]**：本机无 simulator runtime、无可用 provisioning profile，未运行 Simulator/真机；必须在可用 runtime 或真机上验证。
>
> 编译检查用到的完整临时样例在 `/tmp/ledger_api_check/`（不在仓库内；本文件已摘录关键片段）。

## 0. 结论速览（给 lead）

1. **4 tabs + 全局“记一笔”**：在 iOS 26.0 上，`TabView(selection:)` + 4 个 `Tab("标题", systemImage: "...", value: ...)`，再在整个 `TabView` 上挂
   `.tabViewBottomAccessory { Button { showAdd = true } label: { Label("记一笔", systemImage: "plus") } }`
   并在根视图用 `@State var showAdd` + `.sheet` 弹记账页，**编译通过（Swift 6 / iOS 26.0）**。`tabViewBottomAccessory(isEnabled:content:)` 是 **iOS 26.1+**，`TabRole.prominent` 是 **iOS 27.0+**，均不能在 26.0 无条件使用。SwiftUI SDK 中**没有找到 tab action/action button 角色**；`TabRole` 只有 `.search`（iOS 18+）与 `.prominent`（iOS 27+）。推荐就用 bottom accessory，不要用第 5 个普通 Tab 冒充“记一笔”。实际外观、是否跨 4 个 tab 持续可见、在 `NavigationStack` push 页/键盘/sheet 中的行为 **[待实测]**。
2. **SwiftData + CloudKit**：`ModelConfiguration(..., cloudKitDatabase: .private("iCloud.com.rickmiao.Ledger"))` 或 `.automatic`；`try ModelContainer(for: schema, configurations: [config])` **[编译✓]**。CloudKit 模型约束：所有属性 optional 或有默认值；关系全部 optional 且定义 inverse；不用 `@Attribute(.unique)` / `#Unique`；不用 `.deny` 删除规则；跨 configuration 不能有 relationship **[文档]**。`#Index` / `#Unique` 宏是 iOS 18+，`#Index` 语法编译通过；Apple 的 CloudKit 兼容性表未列索引为限制，但**能否通过真实 CloudKit schema 初始化/store 加载，本机无法验证 [待实测]**（失败就去掉 `#Index` 兜底）。
3. **同步状态与 schema 初始化**：SwiftData 没有公开的 CloudKit 事件/schema 初始化 API（`SwiftData.swiftinterface` 中 `initializeCloudKitSchema` 命中 0 次）。按 Apple 文档：SwiftData 内部用 `NSPersistentCloudKitContainer`，监听 `NSPersistentCloudKitContainer.eventChangedNotification` + `eventNotificationUserInfoKey`（classic NotificationCenter，iOS 14+）**[编译✓]**；开发期 schema 用 `NSPersistentStoreDescription(url: config.url)` + `NSManagedObjectModel.makeManagedObjectModel(for: [...])` + `NSPersistentCloudKitContainer.initializeCloudKitSchema()` 的 Core Data recipe（**完整 recipe 已 [编译✓]**，见 §3.5）。iOS 27 才有类型化 `EventChangedMessage`，26.0 不可用。**无 iCloud 账号时本地 store 应能继续读写**（同步在后台，未登录/断网属暂时性 mirroring 错误）**[文档]**；但**退出 iCloud/关闭本 App 的 iCloud 时系统可能清空 CloudKit 关联的本地 store**（Apple 论坛答复，需真机确认，见 §3.6）——这是本地优先需求的最大风险点。
4. **系统集成**：Charts、LocalAuthentication、UserNotifications、BackgroundTasks、AppIntents、WidgetKit（含 Lock Screen accessory families 和 ControlWidget）、CoreSpotlight、UIGraphicsPDFRenderer 的关键用法均已在 26.0 target + Swift 6 下 **[编译✓]**；细节与坑见 §4。特别注意：AppIntent 的 `openAppWhenRun` 在 26.0 已标 deprecated，应改用 `supportedModes: IntentModes`；BGAppRefreshTask 需要 Info.plist 的 `UIBackgroundModes` 含 `fetch` 且 `BGTaskSchedulerPermittedIdentifiers` 含任务 ID；Widget 必须用 `.containerBackground(for: .widget)`；AppEntity 的 `defaultQuery` 在 Swift 6 下用 `static let`。
5. **Entitlements / Widget**：CloudKit 键 `com.apple.developer.icloud-services = [CloudKit]`、`com.apple.developer.icloud-container-identifiers = [iCloud...]`；App Group 键 `com.apple.security.application-groups = [group...]`；`aps-environment`（iOS Push；模板同时写 `com.apple.developer.aps-environment`，多平台用）由 Push Notifications 能力/描述文件处理，当前工程故意未加。Widget 的 `Info.plist` 里 `NSExtension.NSExtensionPointIdentifier = com.apple.widgetkit-extension`，无需 `NSExtensionPrincipalClass`；`.appex` 以 `com.apple.product-type.app-extension` 生成，主 App copy files phase 名 `Embed Foundation Extensions`、`dstSubfolderSpec = 13`（PlugIns）。
6. **Destination**：本机 `xcrun simctl list runtimes` 为空；`xcodebuild -showdestinations` 只列出 `Any iOS Simulator Device` 占位与已连接真机，**没有具体模拟器**；`-destination 'platform=iOS Simulator,name=iPhone 18 Pro'` 直接报找不到设备；`generic/platform=iOS Simulator` 与 `generic/platform=iOS`（`CODE_SIGNING_ALLOWED=NO`）都可编译通过。**只能编译，不能跑测试/启动 App。** 详见 §6。

---

## 1. 环境与验证方法

| 命令 | 实际输出（2026-12-21） |
|---|---|
| `xcodebuild -version` | Xcode 27.3 / Build version 27C47 |
| `xcrun --sdk iphoneos --show-sdk-path` | `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.3.sdk` |
| `xcrun --sdk iphonesimulator --show-sdk-path` | `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator27.3.sdk` |
| `swiftc --version` | Apple Swift version 6.4.4（swiftlang-6.4.4.3.6） |
| `xcrun simctl list runtimes` | 空（没有安装任何 runtime） |

**类型检查模板**（`$SDK` 为上面的 iPhoneOS SDK 路径）：

```bash
swiftc -typecheck -parse-as-library -swift-version 6 \
  -target arm64-apple-ios26.0 -sdk "$SDK" \
  -disable-sandbox -module-cache-path /tmp/ledger_api_check/mc Check.swift
```

- `-target arm64-apple-ios26.0` 让编译器按部署目标 26.0 做 availability 检查；下面列出的“仅 26.1/27 可用”就是由此实测报出的。
- `-disable-sandbox` 仅是本会话嵌套沙箱内 macro plugin server 无法再 sandbox 的绕过；普通终端不需要。
- 所有结论都基于 **iPhoneOS 27.3 SDK** 的 `.swiftinterface` / `.h`；没有用记忆替代签名。

**本机可用性摘要**（与 `Docs/SCAFFOLD_NOTES.md` 一致）：无 simulator runtime；`~/Library/MobileDevice/Provisioning Profiles` 与 `~/Library/Developer/Xcode/UserData/Provisioning Profiles` 均为空；`security find-identity -v -p codesigning` 有 1 个有效 Apple Development 身份（邮件地址不抄录）；`xcodebuild -showdestinations` 能看到已连接的 iOS 真机。**没有执行 `-allowProvisioningUpdates`，没有安装 runtime。**

---

## 2. SwiftUI：TabView / Tab / iOS 26 bottom accessory

来源缩写（下文同）：

- `$SWIFTUI_IF` = `$SDK/System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule/arm64e-apple-ios.swiftinterface`
- `$SWIFTDATA_IF` = `$SDK/System/Library/Frameworks/SwiftData.framework/Modules/SwiftData.swiftmodule/arm64e-apple-ios.swiftinterface`
- `$CHARTS_IF` = `$SDK/System/Library/Frameworks/Charts.framework/Modules/Charts.swiftmodule/arm64e-apple-ios.swiftinterface`
- `$APPINTENTS_IF` = `$SDK/System/Library/Frameworks/AppIntents.framework/Modules/AppIntents.swiftmodule/arm64e-apple-ios.swiftinterface`
- `$WIDGETKIT_IF` = `$SDK/System/Library/Frameworks/WidgetKit.framework/Modules/WidgetKit.swiftmodule/arm64e-apple-ios.swiftinterface`

### 2.1 关键签名与可用性

| API | 签名/可用性（SDK 原文摘要） | 来源行 |
|---|---|---|
| `TabView(selection:)`（TabContentBuilder） | `init<C>(selection: Binding<SelectionValue>, @TabContentBuilder<SelectionValue> content: () -> C) where C: TabContent`，iOS 18+；旧的 `@ViewBuilder` init 已标 deprecated（消息：Use TabContentBuilder-based TabView initializers instead） | `$SWIFTUI_IF:24889-24903` |
| `Tab(...)` | `init(_ titleKey: LocalizedStringKey, systemImage: String, value: Value, @ViewBuilder content: () -> Content)`；另有 `role: TabRole?` 重载、`value: T`（optional）重载 | `$SWIFTUI_IF:24117-24160`（无 role 的 systemImage init 在 24147，带 role 在 24150） |
| `TabRole` | `.search`（iOS 18+）、`.prominent`（iOS 27+） | `$SWIFTUI_IF:24747-24756` |
| bottom accessory | `func tabViewBottomAccessory(@ViewBuilder content: () -> Content) -> some View`，**iOS 26.0+，仅 iOS**（macOS/tvOS/watchOS/visionOS unavailable） | `$SWIFTUI_IF:24934-24937` |
| bottom accessory（可开关） | `func tabViewBottomAccessory(isEnabled: Bool, @ViewBuilder content: () -> Content)`，**iOS 26.1+** | `$SWIFTUI_IF:24941-24944` |
| accessory placement | `@Environment(\.tabViewBottomAccessoryPlacement)`，值为 `TabViewBottomAccessoryPlacement?`（`.inline` / `.expanded`），iOS 26.0+ | `$SWIFTUI_IF:24820-24825`、`24863-24869` |
| tab bar 收起 | `.tabBarMinimizeBehavior(.onScrollDown)`（`.automatic/.onScrollDown/.onScrollUp/.never`），iOS 26.0+ | `$SWIFTUI_IF:24203-24228` |
| 工具栏 | `.toolbar { ToolbarItem(placement: .topBarTrailing) { ... } }` 在 26.0 编译通过（设置入口用） | `ToolbarItemPlacement` `$SWIFTUI_IF:28108+` |

### 2.2 推荐写法（**以下结构在 Swift 6 / iOS 26.0 编译通过**）

```swift
import SwiftUI

enum AppTab: Hashable { case dashboard, transactions, accounts, stats }

struct RootTabView: View {
    @State private var selection: AppTab = .dashboard
    @State private var showQuickAdd = false

    var body: some View {
        TabView(selection: $selection) {
            Tab("总览", systemImage: "chart.pie", value: AppTab.dashboard) {
                // DashboardView()：内部 NavigationStack + 右上角设置 ToolbarItem
                Text("总览")
            }
            Tab("账单", systemImage: "list.bullet", value: AppTab.transactions) { Text("账单") }
            Tab("账户", systemImage: "creditcard", value: AppTab.accounts) { Text("账户") }
            Tab("统计", systemImage: "chart.bar", value: AppTab.stats) { Text("统计") }
        }
        .tabViewBottomAccessory {
            Button {
                showQuickAdd = true
            } label: {
                Label("记一笔", systemImage: "plus")
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: $showQuickAdd) {
            // QuickAddSheet()
            Text("新增交易")
        }
    }
}
```

- `Tab` 的 value 与 `TabView(selection:)` 的 `SelectionValue` 必须同一 `Hashable` 类型；`showQuickAdd` 在根视图持有，`.sheet` 挂 `TabView` 根上，才能被 accessory 按钮触发。
- 想让 accessory 在 `.inline` / `.expanded` 下用不同布局，可加 `@Environment(\.tabViewBottomAccessoryPlacement) private var placement`，判断 `placement == .inline`；可选值也可能是 `nil`（无 accessory 时）。
- 设置入口：在“总览”的 `NavigationStack` 内容上加 `.toolbar { ToolbarItem(placement: .topBarTrailing) { Button("设置", systemImage: "gearshape") {} } }`（该组合已编译通过）。

### 2.3 版本边界（**真实编译报错，不是猜测**）

| 写法 | 在 `-target arm64-apple-ios26.0` 下的结果 |
|---|---|
| `.tabViewBottomAccessory(isEnabled: true) { ... }` | `error: 'tabViewBottomAccessory(isEnabled:content:)' is only available in iOS 26.1 or newer` |
| `Tab("...", systemImage: "...", role: .prominent) { ... }` | `error: 'prominent' is only available in iOS 27.0 or newer` |
| `.tabViewBottomAccessory { ... }`、`.tabBarMinimizeBehavior(.onScrollDown)`、`.toolbar { ToolbarItem(placement: .topBarTrailing) ... }`、仅含 `Tab(role: .search)` 的 `TabView` | 编译通过（`Tab(role:.search)` 只验证了存在/初始化；本 PRD 不需要搜索 tab） |

> 附注：把 `Tab(role: .search)` 与带 `value:` 的 `Tab` 混在同一个 `TabView(selection:)` 中（selection 用 `AppTab` 或 `AppTab?` 都试过）时，在 26.0 target 下编译报 `generic struct 'TabView' requires that 'Tab<...>' conform to 'View'`；未深入排查，Ledger 不需要 search tab。若后续要加搜索 tab，请单独验证写法。

**关于“系统 tab action”**：在 `$SWIFTUI_IF` 搜 `TabAction` / `tabAction` 无命中；`TabRole` 只有 `.search` 与 `.prominent`；没有“新建/加号”角色。因此**不要把“记一笔”建模为 tab role**。可行选项：

1. **推荐**：`.tabViewBottomAccessory` 放“记一笔”（系统提供的底部 accessory，不是自定义导航）。
2. 每个一级页 `.toolbar { ToolbarItem(placement: .primaryAction/.topBarTrailing) ... }`（可用，但不“全局”）。
3. 第 5 个普通 `Tab`（会占 tab 位，且不是 action 语义；不推荐）。

### 2.4 待实测 / 不能从 SDK 得出的点

- **[待实测]** bottom accessory 的视觉（Liquid Glass / 与 tab bar 融合）、是否在 4 个 tab 切换和 `NavigationStack` push 后都可见、键盘弹出/sheet/旋转/动态字体时的布局与点击命中。
- **[待实测]** 它是否与 `.tabBarMinimizeBehavior(.onScrollDown)` 正确协同、是否遮挡列表最后一行；以及横屏/大字号/Reduce Motion 下表现。
- 本笔记只证明“4 个 Tab + 全局系统 accessory 按钮 + sheet”在类型层面成立，**没有截图/运行证据**；若 M2 要宣称验收通过，需先有 simulator runtime 或真机。

---

## 3. SwiftData + CloudKit

### 3.1 `ModelConfiguration` / `ModelContainer` 签名（`$SWIFTDATA_IF`）

```swift
// $SWIFTDATA_IF:13-48
public struct ModelConfiguration : Identifiable, Hashable {
    public let url: URL
    public let name: String
    public let groupAppContainerIdentifier: String?
    public let cloudKitContainerIdentifier: String?
    public let groupContainer: GroupContainer
    public let cloudKitDatabase: CloudKitDatabase
    public var schema: Schema?
    public let allowsSave: Bool
    public let isStoredInMemoryOnly: Bool

    public struct CloudKitDatabase {
        public static var automatic: CloudKitDatabase { get }
        public static var none: CloudKitDatabase { get }
        public static func `private`(_ privateDBName: String) -> CloudKitDatabase
    }
    public struct GroupContainer {
        public static var automatic: GroupContainer { get }
        public static var none: GroupContainer { get }
        public static func identifier(_ groupName: String) -> GroupContainer
    }

    public init(isStoredInMemoryOnly: Bool = false)
    public init(for forTypes: any PersistentModel.Type..., isStoredInMemoryOnly: Bool = false)
    public init(_ name: String? = nil, schema: Schema? = nil,
                isStoredInMemoryOnly: Bool = false, allowsSave: Bool = true,
                groupContainer: GroupContainer = .automatic,
                cloudKitDatabase: CloudKitDatabase = .automatic)
    public init(_ name: String? = nil, schema: Schema? = nil, url: URL,
                allowsSave: Bool = true,
                cloudKitDatabase: CloudKitDatabase = .automatic)
}
```

```swift
// $SWIFTDATA_IF:173-188（节选）
public class ModelContainer : Equatable, @unchecked Sendable {
    public let schema: Schema
    public let migrationPlan: (any SchemaMigrationPlan.Type)?
    public var configurations: Set<ModelConfiguration> { get set }
    @MainActor public var mainContext: ModelContext { get }

    convenience init(for forTypes: any PersistentModel.Type...,
                     migrationPlan: (any SchemaMigrationPlan.Type)? = nil,
                     configurations: ModelConfiguration...) throws
    convenience init(for givenSchema: Schema,
                     migrationPlan: (any SchemaMigrationPlan.Type)? = nil,
                     configurations: ModelConfiguration...) throws
    public init(for givenSchema: Schema,
                migrationPlan: (any SchemaMigrationPlan.Type)? = nil,
                configurations: [ModelConfiguration]) throws
    // iOS 18+ 还有 configurations: [any DataStoreConfiguration] 重载
    @available(iOS 18.0, *) public func erase() throws   // 本地 store 擦除；不等于 CloudKit 云端删除
}
```

**编译通过的配置方式**（`schema` 来自 `Schema([Account.self, ...])`）：

```swift
let schema = Schema([Account.self, TransactionRecord.self])
let config = ModelConfiguration(
    "Ledger",
    schema: schema,
    isStoredInMemoryOnly: false,
    allowsSave: true,
    groupContainer: .automatic,                         // 主库保持默认容器；小组件快照另走 App Group 文件/UserDefaults
    cloudKitDatabase: .private("iCloud.com.rickmiao.Ledger")
)
let container = try ModelContainer(for: schema, configurations: [config])
```

- `.automatic`（默认）会读取 `Entitlements.plist` 里**第一个** CloudKit container identifier；多容器或要显式时用 `.private("iCloud...")`；`.none` 关闭同步（让本地 store 完全不受 CloudKit 影响）**[文档：Syncing model data… / §"Disable automatic sync…"]**。`.private(_:)` 的参数名是 `privateDBName`，Apple 示例传的是容器 ID。
- `ModelConfiguration` 带 `url:` 的 init 没有 `groupContainer:` 参数；若要自定义 store 路径，只能 `url` + `cloudKitDatabase`。schema 初始化 recipe 用的正是 `config.url`，必须与之后给 `ModelContainer` 的 config **是同一个**。
- 容器 identifier 必须与 entitlements 中 `com.apple.developer.icloud-container-identifiers` 一致；当前工程是 `iCloud.com.rickmiao.Ledger`。**该容器是否已在开发者账号创建、签名是否带 iCloud capability：本机未验证。**

### 3.2 `@Model` 与 CloudKit 模型约束

来源：Apple `Syncing model data across a person’s devices` 的 “Define a CloudKit compatible schema” 表；Apple `Creating a Core Data Model for CloudKit`；Apple 开发者论坛（运行时报错原文）。**SDK 不负责这些校验，编译通过不代表能用。**

| 约束 | 结论 | 依据 / 备注 |
|---|---|---|
| 属性 optional 或带默认值 | **必须**（运行时约束，编译器不校验）；非 optional 且无默认值的属性会让 CloudKit store 加载失败（错误原文：`CloudKit integration requires that all attributes be optional, or have a default value set`） | [文档/论坛 thread 743926]；本笔记的 dummy `@Model` 都带默认值，仅说明“带默认值的模型可编译”，不构成该约束的运行时验证 |
| `@Attribute(.unique)` | **不要用**；CloudKit 无法保证并发同步下的唯一性 | [文档：SwiftData 兼容性表]。**注意：加了也能编译通过**（我们的 dummy 就编译过了），必须靠 code review/运行时验证排除 |
| `#Unique<Model>([\.x])`（iOS 18+） | **不要用**；同 unique 限制 | `$SWIFTDATA_IF:604` 可用；CloudKit 不兼容 |
| 关系 | 全部必须 optional；显式写 `inverse:`（SwiftData 能可靠推断时会自动设置，但 Apple 建议不确定就显式写）；不支持 `.deny` 删除规则 | [文档：SwiftData 兼容性表 & Core Data 文档] |
| 跨 configuration 的关系 | 有关系的实体必须在同一 configuration；不能跨 configuration 建关系 | [文档：Core Data 模型限制] |
| 属性类型 | 用 CloudKit 兼容类型（String / Int64 / Date / Data / UUID 等）；`Undefined` 类型不支持；自定义 `transformable`/Codable 类型风险高，需实测 | [文档]；PRD 的单交易聚合 `Data` payload 是一个可行方向，但是否能承受真实字段大小/查询方式需测 |
| `@Attribute(.allowsCloudEncryption)` | 存在（iOS 17+），文档：`Stores the property's value in an encrypted form.`；可考虑用于敏感聚合 payload，但**是否可查询/可索引**未验证（CloudKit 加密字段通常不可查询），不要给要筛选的列加 | `$SWIFTDATA_IF:1078`；[编译✓]；[待实测] |
| `@Attribute(.externalStorage)` | 存在，用于大体积 `Data` 外置存储；CloudKit 映射（CKAsset）需实测 | `$SWIFTDATA_IF:1075`；[编译✓] |
| schema 演进 | 生产 schema 只可新增，不能删除 record type / 修改既有字段；开发环境可重置 | [文档：Creating a Core Data Model for CloudKit / Syncing…] |

补充：`Schema` 版本化（`VersionedSchema` / `SchemaMigrationPlan`）接口存在，`ModelContainer(for:migrationPlan:configurations:)` 已 [编译✓]；但 CloudKit store 的迁移失败会非常麻烦（论坛有多起迁移时因 CloudKit 校验直接加载失败的案例），建议 M1 就固定 schema 结构、写迁移测试；**不要在 starter 里自动删库重建**（PRD 16.2 已要求）。

### 3.3 `#Index` / `#Unique` 宏与 CloudKit

- 宏签名（`$SWIFTDATA_IF:601-610`）：

```swift
@available(iOS 18.0, *) @freestanding(declaration)
public macro Unique<T>(_ constraints: [PartialKeyPath<T>]...) where T : PersistentModel
@available(iOS 18.0, *) @freestanding(declaration)
public macro Index<T>(_ indices: [PartialKeyPath<T>]...) where T : PersistentModel
// 另有 Schema.Index<T>.Types<T> 的 binary/rtree 重载
```

- **编译通过的写法**（写在 `@Model` 类体内）：

```swift
@Model
final class Account {
    var id: UUID = UUID()
    var currencyCode: String = "CNY"
    var name: String = ""
    var updatedAt: Date = Date.distantPast
    init() {}
    #Index<Account>([\.updatedAt], [\.currencyCode, \.name])   // 单列 + 复合
}
```

- **CloudKit 是否接受带 `#Index` 的模型？** Apple 的 SwiftData+CloudKit 兼容性表只列了 unique / 非 optional 关系 / `.deny`，**没有把 index 列为不支持**；`Schema.Index` 文档也没有 CloudKit 警告（`$SWIFTDATA_IF:1216-1245`）。但本机无 runtime，**未验证** `initializeCloudKitSchema`/真实 store 是否通过；第三方资料有“索引在 CloudKit 支持（视 OS 版本）”的说法，不能当官方保证。
- 建议：把 `#Index` 当作**用实际 CloudKit 容器验证后才保留的优化**。M0/首次真机运行：先建带 `#Index` 的 schema → 跑 `initializeCloudKitSchema` / 加载 `ModelContainer`；若报错或 schema 不出现，去掉 `#Index` 用普通谓词查询兜底，并记录性能（PRD 20k 性能另有验收）。
- `#Unique`、`@Attribute(.unique)` 直接禁止（即使编译通过）；PRD 的 logicalID/revision 应用层唯一性校验是正确方向。

### 3.4 监听 `NSPersistentCloudKitContainer` 事件（iOS 26.0 用 classic NotificationCenter）

来源：`$SDK/System/Library/Frameworks/CoreData.framework/Headers/NSPersistentCloudKitContainerEvent.h:24-48`；`CoreData.swiftinterface:99-110`。

```swift
import Foundation
import CoreData

let token = NotificationCenter.default.addObserver(
    forName: NSPersistentCloudKitContainer.eventChangedNotification,
    object: nil,
    queue: .main
) { note in
    guard let event = note.userInfo?[
        NSPersistentCloudKitContainer.eventNotificationUserInfoKey
    ] as? NSPersistentCloudKitContainer.Event else { return }

    // event.type: .setup / .import / .export（另有 @unknown default）
    // event.startDate: Date；event.endDate: Date?（进行中可能为 nil）
    // event.succeeded: Bool；event.error: NSError?；event.identifier: UUID；event.storeIdentifier: String
    switch event.type {
    case .setup:   break   // 初始化 CloudKit 镜像
    case .import:  break   // 从云端导入
    case .export:  break   // 向云端导出
    @unknown default: break
    }
}
// 记得在合适生命周期 removeObserver(token)
```

- 该通知名/枚举/`Event` 字段在 26.0 target 下 **[编译✓]**（Swift 6）。header 没有注释 `endDate`/`succeeded` 在“进行中”时的取值；按字段含义推断 `endDate == nil` 可能表示尚未完成（**推断，需实测**）。**具体触发时机、一次操作是否多次回调、SwiftData 是否稳定转发，均 [待实测]**。
- Apple 文档明确：“SwiftData uses the `NSPersistentCloudKitContainer` class from Core Data to handle CloudKit synchronization.” 因此 SwiftData 内部会走该容器；但 SwiftData **没有公开** `eventChangedNotification` 的代理 API，`ModelContainer` 也不暴露内部 persistent container（`SwiftData.swiftinterface` 无相关公开成员，`initializeCloudKitSchema` 命中 0）。监听全局通知是当前唯一公开钩子；若未来 SwiftData 改内部实现，需回归验证。
- **iOS 27 新类型化 API 不可用**：`CoreData.swiftinterface:99-110` 的 `NSPersistentCloudKitContainer.EventChangedMessage` / `NotificationCenter.default.messages(of: .eventChanged)` 标注 `iOS 27.0+`；部署目标 26.0 不能用（否则要 `if #available(iOS 27.0, *)`）。
- 账号状态可另外用 CloudKit：

```swift
import CloudKit
let status = try await CKContainer.default().accountStatus()   // .couldNotDetermine/.available/.restricted/.noAccount/.temporarilyUnavailable
NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in }
```
  `$SDK/System/Library/Frameworks/CloudKit.framework/Headers/CKContainer.h:139-178`；`accountStatus` 与 `.CKAccountChanged` 在 26.0 **[编译✓]**。`temporarilyUnavailable` 的头部注释：不要删缓存、不要继续入队 CloudKit 操作，等 `.CKAccountChanged` 后再查。
- 对 PRD 的 UI 建议：**只有收到近期成功的 `.export`（或 confirmed setup）才显示“已同步”**；`noAccount` 显示“未登录 iCloud（仅本机）”；有 error 显示可重试状态；不要把“容器创建成功”当“已同步”。

### 3.5 开发期 CloudKit schema 初始化（Core Data recipe，**已按 Apple 文档编译通过**）

Apple 文档：<https://developer.apple.com/documentation/swiftdata/syncing-model-data-across-a-persons-devices>（“Initialize the CloudKit development schema”）；`NSPersistentCloudKitContainer.h:50-66`；选项见 `NSPersistentCloudKitContainer.h:16-33`。

```swift
import Foundation
import SwiftData
import CoreData

// 仅在 DEBUG 调用；并且要在创建 SwiftData ModelContainer 之前完成。
#if DEBUG
try autoreleasepool {
    let desc = NSPersistentStoreDescription(url: config.url)
    desc.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(
        containerIdentifier: "iCloud.com.rickmiao.Ledger")
    desc.shouldAddStoreAsynchronously = false      // 同步加载，确保 schema 初始化前 store 已就绪

    if let mom = NSManagedObjectModel.makeManagedObjectModel(
        for: [Account.self, TransactionRecord.self]) {
        let ckContainer = NSPersistentCloudKitContainer(name: "Ledger", managedObjectModel: mom)
        ckContainer.persistentStoreDescriptions = [desc]
        ckContainer.loadPersistentStores { _, error in
            if let error { fatalError(error.localizedDescription) }
        }
        try ckContainer.initializeCloudKitSchema()   // 或 options: [.dryRun, .printSchema]
        // 卸载 Core Data store，之后才创建 SwiftData ModelContainer，避免两个栈同时同步
        if let store = ckContainer.persistentStoreCoordinator.persistentStores.first {
            try ckContainer.persistentStoreCoordinator.remove(store)
        }
    }
}
#endif

let modelContainer = try ModelContainer(for: Account.self, TransactionRecord.self,
                                        configurations: config)
```

- 该 recipe 已用 26.0 target + Swift 6 **整体 [编译✓]**（`SchemaInitCheck.swift`）。导入 `SwiftData` + `CoreData` 就够，无需显式 `import _SwiftData_CoreData`。
- `initializeCloudKitSchema(options:)` 的 Swift 签名可用 `[]` / `[.dryRun]` / `[.printSchema]`；**`.none` 不可用**（编译器：use [] to construct an empty option set）。`.dryRun` 文档：校验模型并生成 representative records，但不上传；`.printSchema` 打印生成的 schema。两者都 [编译✓]。
- `NSManagedObjectModel.makeManagedObjectModel(for: [Model.Type])` 在 26.0 target 下可用：iOS 26 新增了 variadic / `Schema` 重载；旧的实例方法 `makeManagedObjectModel(for schema:)` 在 26.0 标 deprecated、27.0 obsoleted（`$SDK/System/Library/Frameworks/_SwiftData_CoreData.framework/Modules/_SwiftData_CoreData.swiftmodule/arm64e-apple-ios.swiftinterface:12-26`）。
- **前提与限制**：需要已签名且带 iCloud/CloudKit capability 的 App、真实存在的 CloudKit 容器、开发环境可用的 iCloud 账号；会在 CloudKit Console 的 **development** 环境生成 record types（首次需要权限/容器就绪）。**本机无签名/无 runtime，未执行。** `#if DEBUG` 必须保留，避免生产包每次启动初始化/污染 schema。
- **生产发布前**：必须去 CloudKit Console 把 development schema 部署到 production；部署后 record 类型/字段不可删除或改类型，只能新增（[文档]）。初始化开发 schema 前若改了模型，可能要在 Console reset development environment 再重跑；App Store 发布流程需验证。
- 也可用 `.dryRun` 做“模型 CloudKit 兼容性检查”（Core Data header 注释：useful for unit testing to ensure model valid for CloudKit）；**无 iCloud 账号时 dryRun 是否可独立执行未验证 [待实测]**。作为替代，可以先将 schema 初始化失败的真实错误接入调试日志。

### 3.6 无 iCloud 账号 / 登出时的本地行为

**能确定的部分 [文档]**：

- SwiftData 使用 `NSPersistentCloudKitContainer`；本地 store 是 CloudKit 私有数据库的本地副本（Core Data 文档：“mirrors select persistent stores to a CloudKit private database”）。**CloudKit 同步是异步的后台工作，不是本地读写的前置条件**：Apple “Syncing a Core Data Store with CloudKit” 明确：“The tasks that send changes to the cloud and receive remote changes in the local store happen on the system in the background.” 以及 “Most errors, like those that result from a network failure or a user not being signed in, are transient and don’t require action.”
- 结论/预期：**没有 iCloud 账号 / 未授权 / 无网时，SwiftData 本地插入、查询、保存应继续工作**；CloudKit mirror 会以 `CKError.notAuthenticated` 等暂时性错误失败，账号恢复后重试。UI 应显示“未登录 iCloud / 仅本机”并继续允许记账，而不是阻塞或崩溃。
- 账号状态用 `CKContainer.accountStatus()` 读 `.noAccount` / `.restricted` / `.temporarilyUnavailable`；监听 `.CKAccountChanged` 重新评估（见 §3.4）。
- **这不是“端到端/跨设备已同步”的保证**：若用户关闭本 App 的 iCloud 或退出账号，系统有清理行为（见下）——必须设计清楚可见的同步状态与提示，不能只写“已同步”。

**重要风险，必须真机验证 [待实测]**：

- Apple 开发者论坛（非正式文档；原帖为 JS 页面，本机只核对了搜索摘要，未验证答复者身份）：“When a Core Data store is tied to a CloudKit database, NSPersistentCloudKitContainer enforces the access control. For example, it wipes off the Core Data store on the device when it gets notified that the user logs out iCloud. (This doesn’t lead to data loss, because NSPersistentCloudKitContainer downloads the data from CloudKit when the user logs back in with the same iCloud account.)” —— <https://developer.apple.com/forums/thread/764080>
- 另有开发者报告 iOS 18+ 实际测试（Core Data 与 SwiftData + CloudKit 均如此）：关闭本 App 的 iCloud 后本地 store 被清空；若当时尚未完成同步（限流等）可能丢数据 —— <https://developer.apple.com/forums/thread/811294>、<https://developer.apple.com/forums/thread/764080>。
- 对 Ledger 的含义：
  1. PRD 12.1 “无 iCloud 账号仍可本地记账”指的是**从一开始就没有账号/未开 iCloud** 时本地可用；不要把它与“已连 iCloud 后用户登出/关闭 iCloud”混为一谈。
  2. 若系统在登出时清空本地 store：重新登录同一账号可从 CloudKit 重新下载；**换账号**则不能把旧账号的私有数据并入新账号（这反而是隔离）。但**离线/未同步完毕时的登出可能丢本地数据**，是必须向用户说明/处理的边界。
  3. 先不要在同 store URL 上静默切换 `.none` 与 `.automatic/.private` 造成“两份账本”；若要做“无账号本地降级”，先真机验证同一 URL 的 store metadata 兼容性，或采用明确隔离的本地 store + 迁移提示。PRD 12.2 的 generation/tombstone 防复活仍要靠领域层实现。
- 以上均为文档/论坛结论，**未在本机运行**；请 M0 真机或安装 runtime 后按 §3.7 验证。

### 3.7 SwiftData/CloudKit 真机验证清单（M0 必须）

1. 签名后，在真机上用 `ModelContainer(for: ..., configurations: [config])` 加载同一 schema，成功；无 iCloud 账号（或关闭本 App iCloud）时增删改查仍成功；记录实际错误日志（应仅 mirroring 的暂时错误）。
2. 执行 §3.5 的 `initializeCloudKitSchema`：成功、CloudKit Console development 能看到所有 record types/fields；`.dryRun`（若可用）验证模型；然后用同一 config 建 `ModelContainer` 并读写。
3. 用带 `#Index`（以及不带）的模型各验证一次；记录是否被 CloudKit 接受。若失败，记录错误并确定兜底。
4. 两台（或两台模拟器/一真机一模拟器）登录同一 iCloud 账号：新增/修改/删除是否正确同步；监听事件通知，记录 `.setup/.import/.export` 的实际到达、`endDate/succeeded/error`；确认“已同步”只在成功 export 后显示。
5. 登出 iCloud / 关闭本 App 的 iCloud：确认本地 store 是否被清空、重新登录是否恢复；记录成用户可见的帮助文案/风险提示。
6. 首启无账号 → 记账 → 登录 iCloud：首次合并行为与冲突；离线→在线；切换账号（PRD 12.2）。
7. `NSPersistentCloudKitContainer.eventChangedNotification` 在 SwiftData 下是否稳定触发（不同 iOS 26.x）；后台/前台都观察。
8. 真实设备上的远程推送（需 Push Notifications capability + `aps-environment` + `UIBackgroundModes: remote-notification`）与后台刷新。

---

## 4. 其他原生框架：签名与注意点

以下全部在 `-target arm64-apple-ios26.0 -swift-version 6` 下编译通过（除非另标）。

### 4.1 Swift Charts（`import Charts`）

**编译验证的用法**：

```swift
Chart(points) { p in
    BarMark(x: .value("日期", p.day, unit: .day), y: .value("支出", p.amount))
        .foregroundStyle(by: .value("类别", p.categoryName))   // 示例：类别是 String
    RuleMark(y: .value("预算", budgetDouble))
}
.chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisGridLine(); AxisValueLabel() } }
.chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
.chartLegend(position: .bottom)
.chartForegroundStyleScale(["餐饮": Color.orange])
.chartXSelection(value: $selectedDay)          // Binding<Date?>
.chartScrollableAxes(.horizontal)
```

- 来源：`$CHARTS_IF:1092`（`Chart`）、`2012-2013`（`BarMark(x:y:width:height:stacking:)`）、`2070-2071`（`LineMark(x:y:)`）、`1942-1944`（`AreaMark`，iOS 18+）、`2395-2396`（`RuleMark(y:)`）、`846-855`（`.chartXAxis/.chartYAxis`）、`1213`（`.chartScrollableAxes`）、`1934-1938`（`.chartLegend`）、`2963-2965`（`.chartXSelection(value:)`）、`2902-2910`（`.chartForegroundStyleScale`）。
- 数据点必须 `Plottable`；`Date` 用 `unit: .day`，按报表时区做分桶后再给 Chart（PRD 5.2）。金额保持 Int64 minor units 精确计算，**仅渲染时**转 `Double`（PRD 5.1）；不要把 Double 结果写回持久化/汇总。
- 可访问性：Chart 默认不会把每个数值读给 VoiceOver；需提供 `.accessibilityLabel`/`.accessibilityValue` 或旁边放文字摘要（PRD 第 3、17 章）。趋势/分类图可配合选择态显示详情，但要有文字兜底。
- 仅用系统 Charts，无需第三方库。`AreaMark` 要 iOS 18+（本项目 26.0 无碍）。

### 4.2 LocalAuthentication（`import LocalAuthentication`）

- 来源：`$SDK/System/Library/Frameworks/LocalAuthentication.framework/Headers/LAContext.h:43,58,137,194,338,384`、`LAError.h:18-60`、`LABiometryType.h`。
- 已验证 API：
  - `LAContext()`；`func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool`（用 `&error` 调用）。
  - `func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws -> Bool`（Swift async 包装，编译通过）。
  - `context.biometryType: LABiometryType`（`.none/.touchID/.faceID/.opticID`）。
  - `localizedFallbackTitle`、`localizedCancelTitle`（可本地化按钮文案）；`localizedReason` 必填，为空/非法会抛异常（header warning）。
  - `LAError`：`.authenticationFailed`、`.userCancel`、`.userFallback`、`.systemCancel`、`.passcodeNotSet`、`.appCancel`、`.biometryNotAvailable`、`.biometryNotEnrolled`、`.biometryLockout` 等；用 `error as? LAError` + `code` 分支。
- 建议：需要“生物识别失败后回退系统密码”时用 `.deviceOwnerAuthentication`；只允许生物识别时用 `.deviceOwnerAuthenticationWithBiometrics`。**App 自设密码是另一回事**：LocalAuthentication 只验证系统生物识别/设备密码，不能校验应用内密码；PRD 的 App 密码需用 Keychain + 受审查 KDF 自行实现（不在本 task SDK 范围）。
- `NSFaceIDUsageDescription` 必须在 Info.plist 提供（Xcode plist 定义里有该键）；否则 Face ID 不可用/崩溃（[待实测]，常规要求）。
- 模拟器需在 Features > Face ID 中 Enrolled 才能测；本机无 runtime，未测。`canEvaluatePolicy` 返回 false 时要把 `error` 映射成“无生物识别 → 用 App 密码回退”的 UI，而不是锁死。

### 4.3 UserNotifications（`import UserNotifications`）

- 来源：`$SDK/System/Library/Frameworks/UserNotifications.framework/Headers/UNUserNotificationCenter.h:48,53,60,63`、`UNNotificationContent.h:81,143`、`UNNotificationTrigger.h:43-50`、`UNNotificationRequest.h:28`。
- 已验证 API：
  - `UNUserNotificationCenter.current()`；`try await requestAuthorization(options: [.alert, .sound, .badge]) -> Bool`；`await notificationSettings()`；`try await add(_ request: UNNotificationRequest)`。
  - `UNMutableNotificationContent`：`title`、`body`、`sound = .default`、`userInfo`、`interruptionLevel = .active`。
  - `UNCalendarNotificationTrigger(dateMatching: DateComponents, repeats: Bool)`；`UNNotificationRequest(identifier:content:trigger:)`。
  - `UNUserNotificationCenterDelegate` 的 async `userNotificationCenter(_:willPresent:) async -> UNNotificationPresentationOptions` 与 `userNotificationCenter(_:didReceive:) async`（编译通过）。
- 注意：
  - **同 identifier 的 pending request 会被替换**；可用稳定 dedupKey 做幂等（header 注释：`addNotificationRequest` will replace an existing request with the same identifier）；系统对 pending 数量有上限，按需只排未来有限窗口，时区变化时重排（PRD SYS）。
  - 调度 `DateComponents` 时显式设置 `components.timeZone = TimeZone(identifier: reportTimeZoneID)`（报表时区规则，PRD 5.2），否则按设备时区。`UNCalendarNotificationTrigger` 的 dateComponents 匹配行为由系统计算；跨夏令时/月末要真机验证。
  - `interruptionLevel = .timeSensitive` 需要额外 entitlement（`com.apple.developer.usernotifications.time-sensitive`），除非产品确需，本 PRD 用 `.active` 即可；不要擅自加权限。
  - 无权限时核心功能必须照常；用 `notificationSettings().authorizationStatus` 判断，不反复弹授权；通知默认文案“有待处理账单”，不写金额/商家/备注（PRD SEC/SYS）。
  - 前台展示需要设置 `UNUserNotificationCenter.current().delegate`；用 async delegate 方法即可（实际收到效果 [待实测]）。

### 4.4 BackgroundTasks（`import BackgroundTasks`）

- 来源：`$SDK/System/Library/Frameworks/BackgroundTasks.framework/Headers/BGTask.h:42,63,104-114`、`BGTaskScheduler.h:28-52`、`BGTaskRequest.h:28,48,67`。
- 编译验证的骨架：

```swift
enum LedgerBackground {
    static let refreshID = "com.rickmiao.Ledger.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false); return
            }
            refresh.expirationHandler = { /* 取消工作、清理 */ }
            Task {
                // await 机会性备份/清理；注意不要越过锁屏隐私
                refresh.setTaskCompleted(success: true)
            }
        }
    }

    static func schedule() throws {
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try BGTaskScheduler.shared.submit(request)
    }
}
```

- **Info.plist 必需两项**（header 明确）：
  - `UIBackgroundModes` 数组含 `fetch`（`BGTask.h:110-114`：Executing app refresh tasks requires setting the `fetch` capability）；CloudKit 还需要 `remote-notification`（当前工程已有）。
  - `BGTaskSchedulerPermittedIdentifiers` 数组含上面 `refreshID`（`BGTaskScheduler.h:46-51`）；否则 `submit` 抛 `notPermitted`。
- `register` 必须在应用启动完成前调用（header：registration complete before end of `applicationDidFinishLaunching`）；SwiftUI 在 `App.init` 里做，并且在 `scenePhase` 变 `.background` 时调用 `schedule()`（常用模式，[待实测]）。
- `earliestBeginDate` 只是“最早不早于”，系统按电量/网络/使用习惯调度，不保证准时；不用于精确提醒（PRD 明确）。`expirationHandler` 必须实现并在超时前调用 `setTaskCompleted(success:)`（否则系统可能终止 App）。
- **Simulator 不支持 background processing**（`BGTaskScheduler.h:30` 注释）；本机无 runtime 也未测真机；机会性自动备份只能真机验证。
- 该 API 仅用于机会性备份/元数据维护；本地通知和周期账单生成不依赖后台任务。

### 4.5 AppIntents（`import AppIntents`）

- 来源：`$APPINTENTS_IF:119-124`（`AppShortcut` init）、`214-217`（`AppShortcutsProvider`）、`7453-7466`（`AppIntent` 要求）、`7606-7618`（`IntentModes`）。
- 编译验证要点：

```swift
import AppIntents
import Foundation

struct AccountEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "账户" }
    static let defaultQuery = AccountQuery()            // Swift 6：必须 static let，不能 static var（并发安全报错）
    var id: UUID
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "账户") }
}
struct AccountQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [AccountEntity] { [] }
    func suggestedEntities() async throws -> [AccountEntity] { [] }
}

struct AddExpenseDraftIntent: AppIntent {
    static let title: LocalizedStringResource = "添加支出草稿"
    static let description = IntentDescription("打开 Ledger 的新增支出草稿，不直接保存账目。")
    static var supportedModes: IntentModes { .foreground }   // iOS 26；取代 openAppWhenRun
    @Parameter(title: "金额（分）") var amountMinor: Int?
    @Parameter(title: "账户") var account: AccountEntity?
    func perform() async throws -> some IntentResult & ProvidesDialog {
        return .result(dialog: "已打开记账草稿")
    }
}

struct LedgerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddExpenseDraftIntent(),
            phrases: ["用 \(.applicationName) 记一笔"],
            shortTitle: "记一笔",
            systemImageName: "plus.circle"
        )
    }
}
```

- **iOS 26 重要变化**：`AppIntent.openAppWhenRun` 自 26.0 标 deprecated（消息：Please provide 'supportedModes' instead）；改用 `static var supportedModes: IntentModes`（`.foreground` / `.background` / `.foreground(.immediate)` / `.foreground(.deferred)`）。`@available(anyAppleOS 26.0, *)` 的 `IntentModes` 在 26.0 target 下编译通过。`openAppWhenRun` 仍可用但会有弃用告警/未来移除风险。
- `AppIntent` 要求 `title`、`perform() async throws -> PerformResult`、`init()`；`@Parameter`、`AppEntity`/`EntityQuery`、`AppShortcutsProvider`、`AppShortcut` 均 [编译✓]（完整样例 `IntentCheck.swift`）。`WidgetConfigurationIntent` 也存在（`$APPINTENTS_IF:17080`），若 Widget 需要用户配置币种/预算可选它；Ledger 用 App Group 快照 + 设置页也可免配置。
- Swift 6：`AppEntity.defaultQuery` 用 `static let`；`static var supportedModes` 写成计算属性没问题。我们的 `IntentCheck.swift` 最初 `static var defaultQuery = ...` 报 `not concurrency-safe`，改 `let` 后通过。
- 设计约束（PRD SYS/SEC）：AppIntent 不应绕过解锁和领域校验写入。建议 intent 仅 `supportedModes = .foreground` 打开 App 并进入“待确认草稿/快速记账”；真正的保存走现有领域服务与锁屏门禁。**Siri/Spotlight 不朗读未授权账目**；返回的 dialog 只用中性文案（如“已打开记账草稿”），不包含金额/商家。
- App Shortcuts 的发现/短语可用性、Spotlight 显示、Shortcuts App 行为需真机；`AppShortcutsProvider` / `AppShortcut` 及含 `\(.applicationName)` 的短语写法已 **[编译✓]**，但短语规则与展示未在本机验证。

### 4.6 WidgetKit（`import WidgetKit` + `import SwiftUI`）

- 来源：`$WIDGETKIT_IF:137`（`StaticConfiguration`）、`543-552`（`TimelineProvider`）、`887-930`（`WidgetFamily`）、`1292`（`Timeline`）、`1080-1100`（`StaticControlConfiguration`）、`1230-1255`（`ControlWidgetButton`）、`560-580`（`WidgetCenter`）；`$SWIFTUI_IF:31415`（`Widget`）、`31422`（`WidgetBundle`）、`5509`（`ControlWidget`）、`5116-5119`（`.containerBackground`）。
- 编译验证的最小结构（完整 `MiscCheck.swift` / `BundleCheck.swift`）：

```swift
struct LedgerEntry: TimelineEntry { let date: Date; let monthSpentMinor: Int64?; let currencyCode: String }

struct LedgerTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> LedgerEntry { .init(date: .now, monthSpentMinor: nil, currencyCode: "CNY") }
    func getSnapshot(in context: Context, completion: @escaping (LedgerEntry) -> Void) {
        completion(placeholder(in: context))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LedgerEntry>) -> Void) {
        let entry = LedgerEntry(date: .now, monthSpentMinor: nil, currencyCode: "CNY")
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(3600))))
    }
}

struct LedgerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LedgerWidget", provider: LedgerTimelineProvider()) { entry in
            Text("本月支出").containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Ledger 概览")
        .description("查看本月支出与预算")
        .supportedFamilies([.systemSmall, .systemMedium,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

@main struct LedgerWidgetBundle: WidgetBundle {        // @main 放 WidgetBundle，不放单个 Widget
    var body: some Widget { LedgerWidget() }
}
```

- 关键点：
  - **iOS 17+ 必须**为 widget 内容加 `.containerBackground(for: .widget) { ... }`（我们编译通过；缺了运行时会报错/显示异常，[待实测]）。锁屏 accessory 系列同样适用。
  - 桌面小/中尺寸用 `.systemSmall` / `.systemMedium`；锁屏用 `.accessoryCircular` / `.accessoryRectangular` / `.accessoryInline`。`.systemExtraLargePortrait` 是 iOS 27 新族，不用于 26.0 目标。
  - 数据：按 PRD 由 App 写带 `updatedAt` 的只读快照到 App Group（如 JSON 文件/`UserDefaults(suiteName:)`），Widget 只读快照并显示“缓存过期/安全空态”；不要让 Widget 直接读主 SwiftData 库（避免“第二账本”与锁屏泄露）。金额默认遮盖，是否显示金额由设置决定（PRD SYS）。快照过期逻辑与隐私需真机锁屏验证。
  - 刷新：App 写快照后调用 `WidgetCenter.shared.reloadTimelines(ofKind: "LedgerWidget")`；系统仍会限流，不能保证精确刷新时间（[文档/待实测]）。`Timeline` policy 用 `.after` / `.atEnd` 按需。
  - 锁屏“快速记账入口”：除 accessory widget 外，可用 iOS 18+ **ControlWidget**。编译通过：在同一个 `WidgetBundle` 的 `body` 里放 `ControlWidget`（`WidgetBundleBuilder` 有 `some ControlWidget` 的 `buildExpression` 适配），例如：

```swift
struct QuickAddControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.rickmiao.Ledger.quickadd") {
            ControlWidgetButton(action: OpenAddTransactionIntent()) {
                Label("记一笔", systemImage: "plus")
            }
        }
    }
}
// struct LedgerWidgetBundle: WidgetBundle { var body: some Widget { LedgerWidget(); QuickAddControl() } }  // 已 [编译✓]
```
  ControlWidget 的 `action` 是 `AppIntent`；要打开 App 草稿就给它 `.foreground`。控制中心/锁屏控制的实际呈现、授权与解锁门禁 [待实测]。
- `Widget`/`ControlWidget` 协议定义在 SwiftUI interface，`StaticConfiguration` 等配置类型在 WidgetKit；同时 `import SwiftUI` + `import WidgetKit` 即可（上面的代码已编译）。
- `WidgetFamily` 的 `.systemSmall/.systemMedium/...` 与 accessory 均 iOS 16+；ControlWidget iOS 18+；系统是否让 Widget 显示敏感内容由用户设置与系统隐私决定，仍应默认遮盖（PRD SEC）。

### 4.7 CoreSpotlight（`import CoreSpotlight`、`import UniformTypeIdentifiers`）

- 来源：`$SDK/System/Library/Frameworks/CoreSpotlight.framework/Headers/CSSearchableIndex.h:40,51,56,64`、`CSSearchableItem.h:49-51`。
- 编译验证：

```swift
let attr = CSSearchableItemAttributeSet(contentType: UTType.text)
attr.title = "记一笔"
attr.contentDescription = "打开 Ledger 记账入口"
let item = CSSearchableItem(uniqueIdentifier: "ledger.action.add",
                            domainIdentifier: "com.rickmiao.Ledger.actions",
                            attributeSet: attr)
try await CSSearchableIndex.default().indexSearchableItems([item])
try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ["ledger.action.add"])
try await CSSearchableIndex.default().deleteAllSearchableItems()
```

- 以上 async 方法由 ObjC completion handler 自动导入，Swift 6 / iOS 26.0 [编译✓]。
- PRD 约束：**默认只索引非敏感功能入口**（如“记一笔”“账单”“账户”），不要索引交易备注、账户余额、商家等；开启/关闭入口或“删除全部数据”时调用 delete 接口清理索引；用户点击后的路由必须先过锁屏门禁（通过 `CSSearchableItemActionType` 的 `NSUserActivity` 回到 App，转成内部路由；**需实测**）。
- App Intents/App Shortcuts 也会被系统用于 Spotlight/Shortcuts 入口（无需手写索引）；CoreSpotlight 索引适合“动作入口”而非账目内容。

### 4.8 UIGraphicsPDFRenderer（`import UIKit`）

- 来源：`$SDK/System/Library/Frameworks/UIKit.framework/Headers/UIGraphicsPDFRenderer.h:15-41`。
- 编译验证（`PDFCheck.swift`）：

```swift
let format = UIGraphicsPDFRendererFormat()
format.documentInfo = [kCGPDFContextTitle as String: "Ledger 报表"]
let renderer = UIGraphicsPDFRenderer(
    bounds: CGRect(x: 0, y: 0, width: 595, height: 842), format: format)

let data: Data = renderer.pdfData { ctx in
    ctx.beginPage()                                    // 每页调用一次
    let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12)]
    ("Ledger 报表" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: attrs)
    _ = ctx.pdfContextBounds                           // 当前页 bounds
    ctx.beginPage(withBounds: CGRect(x: 0, y: 0, width: 595, height: 842), pageInfo: [:])
}
try renderer.writePDF(to: url) { ctx in ctx.beginPage() }  // 也可直接写文件
```

- Swift 导入名分别是 `pdfData(actions:)` 与 `writePDF(to:withActions:)`（**不是** `write(to:)`；实测 `write(to:)` 编译不存在）。`UIGraphicsPDFRendererFormat.documentInfo` 可放 `kCGPDFContextTitle`、`kCGPDFContextAuthor` 等（CoreGraphics 键）。
- **分页/中文**：`beginPage()` 由我们手动分页，SDK 不会自动排版；用 `NSAttributedString`（`UIFont` 中文字体、`NSAttributedString.boundingRect`/CoreText `CTFramesetter`）测量并分页，避免中文截断/乱码。A4 点尺寸 595×842 可按需缩放。长报表要提供进度/取消（PRD DATA-02）。
- 线程：上面的样例用 `@MainActor` 包装；若要后台导出（PRD 要求不阻塞 UI），请用 `await MainActor.run` 或后台队列并真机/模拟器验证 `UIGraphicsPDFRenderer` 的线程安全（Apple 文档/实测为准；本机未测）。[待实测]
- 导出文件分享用 `ShareLink`/系统分享（PRD SYS），与 PDF 数据生成分开。

---

## 5. Entitlements、Info.plist 与 Widget Extension

### 5.1 Entitlements 键名（本机 Xcode 模板 + capability 元数据）

来源：

- `App-CloudKit.entitlements`：`/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/MultiPlatform/Base/Multiplatform SwiftUI App.xctemplate/App-CloudKit.entitlements`
- Xcode capability 元数据：`/Applications/Xcode.app/Contents/SharedFrameworks/DVTPortal.framework/Versions/A/Resources/DVTPortalCachedPortalCapabilities.json`（App Groups：`com.apple.security.application-groups`，ARRAY，`isRequiredInPlist: true`；iCloud：`com.apple.developer.icloud-services` / `com.apple.developer.icloud-container-identifiers`；Push：`aps-environment`）
- 当前工程：`Ledger/Resources/Ledger.entitlements`（只读查看）已有前三个键，**无 `aps-environment`**（有意；Push 能力需账号/provisioning）。

| 键 | 类型/值 | 说明 |
|---|---|---|
| `com.apple.developer.icloud-services` | Array; `["CloudKit"]` | 开启 CloudKit（必须） |
| `com.apple.developer.icloud-container-identifiers` | Array; `["iCloud.com.rickmiao.Ledger"]` | 与 `ModelConfiguration` / `NSPersistentCloudKitContainerOptions(containerIdentifier:)` 一致；容器需在开发者账号创建并关联 App ID |
| `com.apple.security.application-groups` | Array; `["group.com.rickmiao.Ledger"]` | 主 App 与 Widget Extension **都**要加这个 App Group（同一 ID；本机无 GUI/签名，未实际验证加在 extension 上的效果）；用于只读快照共享，不把 Widget 变成第二账本 |
| `aps-environment` | String; `development` / `production`（由签名/描述文件决定） | **iOS Push Notifications** 用；Xcode 多平台模板还同时写 `com.apple.developer.aps-environment`（capability 元数据里这是 macOS 用的键；iOS 用 `aps-environment`）。通常由 Push Notifications capability + provisioning profile 注入，不要手写死 production；CloudKit 静默推送需 Push capability + `UIBackgroundModes: remote-notification`。当前工程未加，后续需在开发者账号启用后重新签名 |
| `com.apple.developer.icloud-container-environment` | 通常**不写** | Xcode 27.3 的 iOS CloudKit 模板不生成此键；capability 元数据里它只出现在 macOS direct distribution（`Production`）选项。iOS 的 development/production 由签名/CloudKit 环境决定；除非明确分发需求，不要手写。 |

来源证据：`App-CloudKit.entitlements` 内容为：

```xml
<key>aps-environment</key><string>development</string>
<key>com.apple.developer.aps-environment</key><string>development</string>
<key>com.apple.developer.icloud-container-identifiers</key><array/>
<key>com.apple.developer.icloud-services</key><array><string>CloudKit</string></array>
```

（模板里 iCloud container 数组为空，由 Xcode 能力编辑器填入；当前工程已填 `iCloud.com.rickmiao.Ledger`。）

**当前工程的 UIBackgroundModes** = `[remote-notification]`（来自 `Ledger/Resources/Info.plist`，脚手架已记录）；M5 加 BGAppRefreshTask 时还要加 `fetch` 和 `BGTaskSchedulerPermittedIdentifiers`。

### 5.2 Widget Extension `Info.plist` / NSExtension

来源：`/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/MultiPlatform/Application Extension/Widget Extension.xctemplate/TemplateInfo.plist`（`Definitions["Info.plist:NSExtension"]`）；`WidgetBundle.swift`。

```xml
<key>NSExtension</key>
<dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.widgetkit-extension</string>
</dict>
```

- Xcode 27.3 模板的 `NSExtension` **只有** `NSExtensionPointIdentifier`；现代 SwiftUI WidgetKit 扩展**不需要** `NSExtensionPrincipalClass`。入口是 `@main struct ...: WidgetBundle`（模板 `WidgetBundle.swift` 使用 `@main` + `WidgetBundle`）。
- Xcode 模板是通过显式 `Info.plist` 写入 `NSExtension` 的（`TemplateInfo` 的 `Info.plist:NSExtension`）；脚手架按此采用 `GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = LedgerWidgets/Info.plist;`。不要假设 `GENERATE_INFOPLIST_FILE = YES` 能生成这个嵌套字典（未验证）；其余标准 `CFBundle*` 键由 plist 或 build settings 提供。
- Widget 的 entitlements 至少 App Group（`group.com.rickmiao.Ledger`）；不建议给 Widget 加 iCloud/CloudKit 权限（它只读 App Group 快照）。若将来 Widget 直接读 SwiftData，才需要重新评估 CloudKit 权限与共享 store；当前 PRD 不这么做。
- 目录/文件如放入同步组，需像主 App 一样用 `PBXFileSystemSynchronizedBuildFileExceptionSet.membershipExceptions` 排除 `Info.plist`/entitlements（脚手架 §4.2、§7 已写明）。

### 5.3 主 App 内嵌扩展的 build settings / 产物

来源：

- `/Applications/Xcode.app/Contents/SharedFrameworks/XCBuild.framework/Versions/A/PlugIns/XCBBuildService.bundle/Contents/PlugIns/XCBSpecifications.ideplugin/Contents/Resources/DarwinProductTypes.xcspec`（`com.apple.product-type.app-extension`：`APPLICATION_EXTENSION_API_ONLY = YES`、`WRAPPER_EXTENSION = appex`、`LD_ENTRY_POINT = _NSExtensionMain`、`ENABLE_DEBUG_DYLIB = YES` 默认；行 238 起）
- `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/Base/App Extension Base.xctemplate/TemplateInfo.plist`（`ProductType = com.apple.product-type.app-extension`）
- `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/Base/XPC Service Base.xctemplate/TemplateInfo.plist`（`SKIP_INSTALL = YES`、`INFOPLIST_FILE` 等被 app extension 继承）
- `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/MultiPlatform/Base/Multiplatform App Extension Base.xctemplate/TemplateInfo.plist`（`LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"`）
- `/Applications/Xcode.app/Contents/SharedFrameworks/XCBuild.framework/Versions/A/PlugIns/XCBBuildService.bundle/Contents/PlugIns/XCBSpecifications.ideplugin/Contents/Resources/StandardFileTypes.xcspec`（行 1254-1273：`wrapper.app-extension` → `BuildPhaseInjectionsWhenEmbedding`: CopyFiles, `Name = "Embed Foundation Extensions"`, `DstSubFolderSpec = 13`；`CodeSignOnCopy = NO`, `ValidateOnCopy = YES`）

要点：

- 扩展 target `productType = com.apple.product-type.app-extension`；产物 `.appex`；`APPLICATION_EXTENSION_API_ONLY = YES` 与 `SKIP_INSTALL = YES` 由产物类型/模板默认提供（显式写出无妨）；`LD_RUNPATH_SEARCH_PATHS` 必须包含 `@executable_path/Frameworks` 与 `@executable_path/../../Frameworks`（模板值）。
- `PRODUCT_BUNDLE_IDENTIFIER` 必须是主 App bundle ID 的 **前缀 + `.` + 后缀**（如 `com.rickmiao.Ledger.LedgerWidgets`），否则嵌入校验失败；`DEVELOPMENT_TEAM`、`CODE_SIGN_STYLE=Automatic`、`IPHONEOS_DEPLOYMENT_TARGET=26.0`、`SWIFT_VERSION=6.0`、`TARGETED_DEVICE_FAMILY=1` 与主 App 一致；`CODE_SIGN_ENTITLEMENTS` 指向 Widget 自己的 entitlements（App Group）。
- 嵌入：主 App target 加 `PBXCopyFilesBuildPhase`，`dstSubfolderSpec = 13`（PlugIns）、`dstPath = ""`、名称 `Embed Foundation Extensions`；把 `.appex` 的 `PBXBuildFile`（fileref 为 `wrapper.app-extension` 产物，`ATTRIBUTES = (RemoveHeadersOnCopy, )`）放进去，并给主 App 加对 Widget target 的 `PBXTargetDependency`。CI 的 `xcodebuild`/Archive 会隐式构建并嵌入；scheme 无需为嵌入单独加（详见脚手架 §7 的完整 pbxproj 步骤）。
- `xcodebuild` 的 `PBXProject` 等对象不负责签名；真机安装还需有效 provisioning profile、iCloud 容器与 App Group 已注册（本机未验证）。
- 可参考脚手架 §7 的完整手写 pbxproj 清单；本笔记仅确认这些 **关键名字/类型/目录** 与 Xcode 27.3 的 spec/template 一致（`Embed Foundation Extensions`、`dstSubfolderSpec 13`、`com.apple.product-type.app-extension`、`NSExtensionPointIdentifier`、`SKIP_INSTALL`、`APPLICATION_EXTENSION_API_ONLY`）。

---

## 6. 从命令行/源码确认测试 destination；runtime 不足时的表现

### 6.1 实际命令与结果（2026-12-21，本机）

```bash
xcrun simctl list runtimes
# == Runtimes ==        （空；一个 runtime 都没有）

xcrun simctl list -j devices
# com.apple.CoreSimulator.SimRuntime.iOS-27-0 : 11 个设备，0 available
# com.apple.CoreSimulator.SimRuntime.iOS-27-1 : 1 个设备，0 available
# com.apple.CoreSimulator.SimRuntime.iOS-27-2 : 11 个设备，0 available
# com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4 : 1 个设备，0 available
# availabilityError = "runtime profile not found using “System” match policy"
# 共 24 个设备都 isAvailable=false（设备记录还在，但 runtime 不可用）

xcodebuild -showsdks
# iOS 27.3: -sdk iphoneos27.3
# Simulator - iOS 27.3: -sdk iphonesimulator27.3

xcodebuild -showdestinations -project <工程>.xcodeproj -scheme <scheme>
```

用临时纯 Xcode 工程（`/tmp/ledger_api_check/DestProj`，部署 26.0，无 SwiftPM 包）得到的实际关键输出：

```text
Destinations compatible with the "DestApp" scheme:
    { platform:macOS, arch:arm64, variant:Designed for [iPad,iPhone], ..., name:My Mac }
    { platform:iOS, arch:arm64, ..., name:<已连接真机> }
    { platform:iOS, ..., id:dvtdevice-DVTiPhonePlaceholder-iphoneos:placeholder, name:Any iOS Device }
    { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }

Destinations incompatible with the "DestApp" scheme:
    { platform:macOS, arch:arm64e, ..., error:My Mac’s macOS platform doesn’t match ... }
```

- **没有任何具体 iPhone Simulator destination**；只有通用占位 `Any iOS Simulator Device`。已连接真机（当时至少 1 台 iPhone，另出现 1 台 iPad）与 `My Mac (Designed for iPad)` 出现在 compatible 列表。
- 用具体模拟器 destination 构建：

```bash
xcodebuild build -project DestProj.xcodeproj -scheme DestApp \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath ...
# xcodebuild: error: Unable to find a device matching the provided destination specifier:
#     { platform:iOS Simulator, OS:latest, name:iPhone 18 Pro }
# The requested device could not be found because no available devices matched the request.
```
（`iPhone 18 Pro` 是 `simctl` 里存在但 unavailable 的设备名；runtime 缺失因此匹配不到。）
- **通用 destination 仍可编译**（实测）：

```bash
xcodebuild build -project DestProj.xcodeproj -scheme DestApp \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/... -quiet
# 同上构建 exit 0；产物 /tmp/.../Build/Products/Debug-iphonesimulator/DestApp.app

xcodebuild build ... -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
# exit 0（仅编译，不签名/不安装）
```
- `-showdestinations` 不支持 `-json`（我们传 `-json` 仍输出文本）；脚本解析需按文本或通过 `simctl`/`-showBuildSettings`。`-showdestinations` 需要 `-scheme`（或工程识别到的 scheme）；当前真实 Ledger 工程的 `xcodebuild -list` 在本会话沙箱中因本地 SwiftPM 包解析的 module cache/sandbox-exec 限制未能跑通（见下），但脚手架已用自己的脚本参数绕开并验证了 Ledger 构建。

### 6.2 如何从“源码/设置”确认

- `xcodebuild -showsdks`：确认安装的 iOS / Simulator SDK 版本（当前都是 27.3）。
- `xcrun simctl list runtimes -j` / `xcrun simctl list devices available -j`：确认 runtime 与可用设备；`devices` 里 `isAvailable:false` + `availabilityError` 是“SDK 在但 runtime 不在”的直接表现。
- `xcodebuild -showdestinations -project ... -scheme ...`：Xcode 真正用于选 destination 的列表；看是否有具体 `platform:iOS Simulator` 条目。
- `xcodebuild -showBuildSettings -project ... -scheme ... -destination 'generic/platform=iOS Simulator'`：确认 `SDKROOT` / `IPHONEOS_DEPLOYMENT_TARGET` / `SUPPORTED_PLATFORMS` / `TARGETED_DEVICE_FAMILY`（脚手架已记录实际值）。
- 源码侧只能确认 target 的部署目标、支持的平台、bundle id、Test target 配置；**不能确认机器上是否装了 runtime**——必须用 `simctl`/`-showdestinations` 查。

### 6.3 本会话沙箱注意

- 带本地 SwiftPM 包（根目录 `Package.swift`）的 `xcodebuild` 在本会话受限沙箱内解析 manifest 时曾报 `sandbox-exec: sandbox_apply: Operation not permitted` / module cache 路径不可写；脚手架 §3 已给出 `CFFIXED_USER_HOME`、`CLANG_MODULE_CACHE_PATH`、`-IDEPackageSupportDisableManifestSandbox=YES`、`-IDEPackageSupportDisablePluginExecutionSandbox=YES` 的可用写法，并通过 `Scripts/build-simulator.sh` 验证了构建；`-showdestinations`/destination 的行为结论用临时纯 xcodeproj 复现，不受该包解析问题影响。
- 沙箱不影响本报告的 API 结论（`swiftc -typecheck` 直读 SDK，无项目依赖）。

---

## 7. 未验证项（不得当作通过）与建议顺序

**本机无法验证，必须在可运行环境补测：**

1. 4 tabs + `.tabViewBottomAccessory` 的真实 UI/交互/可访问性，以及 `NavigationStack`、sheet、键盘组合（§2.4）。
2. 带签名真机上的 CloudKit：`initializeCloudKitSchema`、development → production 部署、`#Index` 兼容性、SwiftData 事件通知、无账号本地读写、登出/切换账号的 store 行为（§3.7）。
3. 所有系统权限/后台/Widget 的真实体验：Face ID/密码回退、通知授权与重排、BGAppRefreshTask 调度、AppIntents/Siri/Spotlight、Widget 刷新与锁屏隐私、ControlWidget、CoreSpotlight 点击路由、PDF 中文分页（§4）。
4. 健壮性：20k 数据性能、导入导出、并发/中断（PRD 第 18、20 章）；本笔记不涉及业务实现。

**建议 M0 先做**：真机自动签名 + iCloud 容器/App Group 注册 → 无账号本地记账 smoke → `initializeCloudKitSchema`（DEBUG）→ 双设备同步 → 事件通知与状态 UI；同时把 `IOS26_API_NOTES.md` 的代码片段作为 M1/M2 起点（均已在 26.0/Swift 6 类型检查通过）。

---

## 8. 来源索引（绝对路径）

- SDK 根：`/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.3.sdk`
- SwiftUI：`$SDK/System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule/arm64e-apple-ios.swiftinterface`
- SwiftData：`$SDK/System/Library/Frameworks/SwiftData.framework/Modules/SwiftData.swiftmodule/arm64e-apple-ios.swiftinterface`
- SwiftData–CoreData 桥：`$SDK/System/Library/Frameworks/_SwiftData_CoreData.framework/Modules/_SwiftData_CoreData.swiftmodule/arm64e-apple-ios.swiftinterface`
- CoreData：`$SDK/System/Library/Frameworks/CoreData.framework/Modules/CoreData.swiftmodule/arm64e-apple-ios.swiftinterface`；`$SDK/System/Library/Frameworks/CoreData.framework/Headers/NSPersistentCloudKitContainer.h`、`NSPersistentCloudKitContainerEvent.h`
- CloudKit：`$SDK/System/Library/Frameworks/CloudKit.framework/Headers/CKContainer.h`
- Charts：`$SDK/System/Library/Frameworks/Charts.framework/Modules/Charts.swiftmodule/arm64e-apple-ios.swiftinterface`
- LocalAuthentication：`$SDK/System/Library/Frameworks/LocalAuthentication.framework/Headers/LAContext.h`、`LAError.h`、`LABiometryType.h`
- UserNotifications：`$SDK/System/Library/Frameworks/UserNotifications.framework/Headers/UNUserNotificationCenter.h`、`UNNotificationContent.h`、`UNNotificationTrigger.h`、`UNNotificationRequest.h`
- BackgroundTasks：`$SDK/System/Library/Frameworks/BackgroundTasks.framework/Headers/BGTask.h`、`BGTaskScheduler.h`、`BGTaskRequest.h`
- AppIntents：`$SDK/System/Library/Frameworks/AppIntents.framework/Modules/AppIntents.swiftmodule/arm64e-apple-ios.swiftinterface`
- WidgetKit：`$SDK/System/Library/Frameworks/WidgetKit.framework/Modules/WidgetKit.swiftmodule/arm64e-apple-ios.swiftinterface`
- CoreSpotlight：`$SDK/System/Library/Frameworks/CoreSpotlight.framework/Headers/CSSearchableIndex.h`、`CSSearchableItem.h`、`CSSearchableItemAttributeSet.h`
- UIKit：`$SDK/System/Library/Frameworks/UIKit.framework/Headers/UIGraphicsPDFRenderer.h`
- Xcode 模板/规范：
  - `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/MultiPlatform/Application Extension/Widget Extension.xctemplate/TemplateInfo.plist`
  - `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/MultiPlatform/Base/Multiplatform SwiftUI App.xctemplate/App-CloudKit.entitlements`
  - `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/Base/App Extension Base.xctemplate/TemplateInfo.plist`
  - `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/Base/XPC Service Base.xctemplate/TemplateInfo.plist`
  - `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/MultiPlatform/Base/Multiplatform App Extension Base.xctemplate/TemplateInfo.plist`
  - `/Applications/Xcode.app/Contents/SharedFrameworks/DVTPortal.framework/Versions/A/Resources/DVTPortalCachedPortalCapabilities.json`
  - `/Applications/Xcode.app/Contents/SharedFrameworks/XCBuild.framework/Versions/A/PlugIns/XCBBuildService.bundle/Contents/PlugIns/XCBSpecifications.ideplugin/Contents/Resources/DarwinProductTypes.xcspec`
  - `/Applications/Xcode.app/Contents/SharedFrameworks/XCBuild.framework/Versions/A/PlugIns/XCBBuildService.bundle/Contents/PlugIns/XCBSpecifications.ideplugin/Contents/Resources/StandardFileTypes.xcspec`
- Apple 文档（网页）：
  - [Syncing model data across a person’s devices](https://developer.apple.com/documentation/swiftdata/syncing-model-data-across-a-persons-devices)
  - [Creating a Core Data Model for CloudKit](https://developer.apple.com/documentation/coredata/creating-a-core-data-model-for-cloudkit)
  - [Setting Up Core Data with CloudKit](https://developer.apple.com/documentation/coredata/setting-up-core-data-with-cloudkit)
  - [Syncing a Core Data Store with CloudKit](https://developer.apple.com/documentation/coredata/syncing-a-core-data-store-with-cloudkit)
  - [Schema.Attribute.Option.allowsCloudEncryption](https://developer.apple.com/documentation/swiftdata/schema/attribute/option/allowscloudencryption)
  - Apple 开发者论坛（非正式文档；仅用于运行时风险线索）：[NSPersistentCloudKitContainer losing data](https://developer.apple.com/forums/thread/764080)、[NSPersistentCloudKitContainer data loss edge case](https://developer.apple.com/forums/thread/811294)、[CloudKit Data Startup Issue（属性必须 optional/default）](https://developer.apple.com/forums/thread/743926)
- 本工程参考：`Docs/SCAFFOLD_NOTES.md`（环境/构建/签名/pbxproj 步骤）、`Ledger/Resources/Ledger.entitlements`、`Ledger/Resources/Info.plist`
