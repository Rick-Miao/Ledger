# Leader iOS 工程脚手架说明（M0）

> 状态：可编译基线已建立（2026-12-21，task-1 / scout）
> 需求基线：`Ledger_PRD.md` 第 16、18、19、20 章；架构约定见 `Docs/ARCHITECTURE.md`。
> 未 commit / push；未读取或修改旧目录 `/Users/xiaobei/Documents/projects/Ledger/Ledger`。
>
> **后续状态（2026-12-21 19:03 追加）**：本文是 M0 历史快照。后续已完成真实 App 根视图、完整 UI、应用锁、平台集成、`LedgerWidgets` WidgetKit extension（按 §7 配方手工加入 `project.pbxproj`，已编译并嵌入 `PlugIns/LedgerWidgets.appex`）以及 XCUITest。iPhone 17 / iOS 27.3 模拟器已安装并实测：SwiftPM 254 tests / 37 suites，Xcode 模拟器 261 tests / 38 suites，XCUITest 7/7，普通启动成功。当前有效文档以 `README.md`、`Docs/TEST_REPORT.md`、`Docs/ARCHITECTURE.md` 为准；下文“无 runtime/未验证”等描述仅代表 M0 当时状态。

## 1. 环境与结论摘要

| 项目 | 实测值 |
|---|---|
| 系统 | macOS 27.3 (26C62), arm64 |
| Xcode | Xcode 27.3 (27C47)，iOS SDK 27.3 / iOS Simulator SDK 27.3 |
| Swift | Apple Swift 6.4.4 |
| Deployment target | iOS 26.0（`IPHONEOS_DEPLOYMENT_TARGET = 26.0`，仅 iPhone） |
| Swift 语言模式 | Swift 6（App 与 LedgerCore 都是；`SWIFT_APPROACHABLE_CONCURRENCY = YES`） |
| Bundle ID / Team | `com.rickmiao.Ledger` / `HV4LLB63NL`，`CODE_SIGN_STYLE = Automatic` |
| 模拟器 runtime | **无**（`xcrun simctl list runtimes` 为空）→ 不能启动 App、不能执行 Xcode 测试，只能 generic 编译 |
| 真机签名 | **未通过**：本机找不到 `com.rickmiao.Ledger` 的开发描述文件（详见 §5）；不阻塞 M0 |

**已验证通过（真实执行，非推断）**

- `Scripts/test-core.sh` → Swift Package `swift test` 等价命令：**1 个 Swift Testing 测试 / 1 个 suite 通过**，exit 0。
- `Scripts/build-simulator.sh build`（先 `clean` 后从零构建）→ **`** BUILD SUCCEEDED **`**，exit 0，无源码编译 warning。
- `Scripts/build-simulator.sh build-for-testing` → **`** TEST BUILD SUCCEEDED **`**，exit 0；`LedgerTests.xctest`、`LedgerUITests.xctest` 均编译并链接成功（含 `@testable import LedgerCore`）。
- App target 经 Xcode local package 引用链接了 `LedgerCore`；`LedgerTests` 直接同步 `LedgerTests/` 目录，与 `swift test` 使用同一份测试源码。

**未验证（不得当作已通过）**

- 模拟器/真机运行 App、SwiftUI Preview 画布、`xcodebuild test` 执行、XCUITest 执行：没有 simulator runtime。
- 带签名的 iPhoneOS 构建、安装到真机：缺 provisioning profile；iPhoneOS 编译产物未生成。
- CloudKit 容器 / App Group 在开发者账号中是否真实存在、CloudKit schema、iCloud 同步、远程推送、App Group 数据共享：没有签名/真机环境，未验证。
- Widget extension：尚未创建（M5）；§7 是手写 pbxproj 的添加清单，本次未实际执行。
- 在普通 Mac 终端或 Xcode GUI 中直接运行 `swift test` / 给定 xcodebuild 命令：未验证（本会话所有进程都在 DSH 受限沙箱中；见 §3）。

## 2. 交付的文件与结构

```text
Ledger.xcodeproj/
  project.pbxproj                       # 手写对象版本 77（Xcode 16+ 格式）；3 个 native target + 1 个 local package 引用
  xcshareddata/xcschemes/Ledger.xcscheme # shared scheme：Build / Test / Launch / Profile / Analyze / Archive
Package.swift                           # 根目录 manifest（swift-tools-version 6.2）；LedgerCore 与 LedgerCoreTests
Packages/
  LedgerCore/
    Sources/LedgerCore/LedgerCore.swift # 仅占位：LedgerCore.scaffoldVersion / moduleName；业务由 M1 起新增
Ledger/
  App/LedgerApp.swift                   # @main SwiftUI 占位页（中文），import LedgerCore 并显示版本
  Resources/Info.plist                  # 显式 Info.plist（GENERATE_INFOPLIST_FILE = NO）
  Resources/Ledger.entitlements         # CloudKit 容器 + App Group（最小集合）
  Resources/PrivacyInfo.xcprivacy       # 初始隐私清单（无追踪、无收集、暂未申报 API）
  Resources/Localizable.xcstrings       # 空 String Catalog 占位（sourceLanguage = zh-Hans）
  Resources/Assets.xcassets/            # AppIcon（脚本生成的 1024 占位图，RGB 无 alpha）、AccentColor
LedgerTests/
  LedgerCorePlaceholderTests.swift      # Swift Testing；同时属于 SwiftPM testTarget 与 Xcode LedgerTests target
LedgerUITests/
  LedgerUITests.swift                   # XCTest 启动冒烟占位（只能编译，暂不能执行）
Scripts/
  build-simulator.sh                    # 沙箱可用的 xcodebuild 包装（build/build-for-testing/clean/analyze）
  test-core.sh                          # 沙箱可用的 `swift test` 包装
Docs/SCAFFOLD_NOTES.md                  # 本文件
```

`.gitignore` 已覆盖 `.build/`、`DerivedData/`、`build/`、`xcuserdata/`、`*.xcresult`、`.swiftpm/`，因此派生产物、日志与 fake home 不会进入 git。本次未改 `.gitignore`。仓库没有 `Package.resolved`（无远端依赖）。

## 3. 构建/测试命令与实际结果

### 3.1 为什么不能直接跑“裸”命令

本会话的 bash 位于 DSH 的受限沙箱（只能写 workspace 及部分临时目录）。直接执行任务指定的裸命令会**在 SwiftPM 阶段**失败，与工程内容无关：

1. `swift test` / `swift build`：SwiftPM 默认把 manifest 缓存写到 `~/Library/org.swift.swiftpm`、模块缓存写到 `/var/folders/.../C/clang/ModuleCache`，均被拒绝；同时 SwiftPM 对 `Package.swift` 再套一层 `sandbox-exec`，外层沙箱不允许嵌套（`sandbox-exec: sandbox_apply: Operation not permitted`）。
2. `xcodebuild ... -derivedDataPath .build/DerivedData ... build`：包解析仍要写 `~/Library/Caches/org.swift.swiftpm` 并嵌套 `sandbox-exec`，同样在 “Resolve Package Graph” 失败。
3. 包解析通过后，Swift 编译器为 `#Preview` 等宏启动 `swift-plugin-server` 时同样会嵌套 `sandbox-exec`，报 `external macro implementation type 'PreviewsMacros.SwiftUIView' could not be found ... produced malformed response`。

**这些是当前 DSH 沙箱的限制，不是工程/配置缺陷。** 为此提供两个包装脚本；所有 workaround 都只作用于本次进程或本工程，不改账号、不改系统设置、不安装任何东西：

- `Scripts/test-core.sh`：把 SwiftPM/Clang 缓存指到 `.build/`，并加 `--disable-sandbox`、`--cache-path/--config-path/--security-path`。
- `Scripts/build-simulator.sh`：设置 `CFFIXED_USER_HOME=.build/xcode-home`（拦截所有 `~/Library` 缓存写入）、`SWIFTPM_MODULECACHE_OVERRIDE`/`CLANG_MODULE_CACHE_PATH=.build/ModuleCache`，并传 Xcode 的 per-invocation 参数 `-IDEPackageSupportDisableManifestSandbox=YES -IDEPackageSupportDisablePluginExecutionSandbox=YES`。
- 工程 Debug/Release 的 project 级 build settings 已加 `OTHER_SWIFT_FLAGS = "-disable-sandbox"`，使 `#Preview` 等宏在沙箱里的 xcodebuild 中可用。**这是环境 workaround；在普通 Mac / Xcode GUI 中如不需要可移除。**

> 在普通 macOS 终端（不受本沙箱限制）里，直接运行 `swift test` 和任务给出的 xcodebuild 命令**预期**可用，但本会话无法验证；至少 `OTHER_SWIFT_FLAGS` 的 `-disable-sandbox` 对普通构建无害。

### 3.2 实测记录

**A. 裸命令（预期失败，仅作环境证据，日志 `.build/logs/swift-test-plain.log`）**

```bash
swift test    # exit 1
# error: ... error opening '/var/folders/.../C/clang/ModuleCache/Swift-....swiftmodule' for output: Operation not permitted
# error: unable to load standard library for target 'arm64-apple-macosx14.0'
```

**B. 包测试（推荐；等价于 `swift test`，exit 0）**

```bash
Scripts/test-core.sh
# 实际等价于：
# SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
#   swift test --disable-sandbox --cache-path "$PWD/.build/swiftpm-cache" \
#   --config-path "$PWD/.build/swiftpm-config" --security-path "$PWD/.build/swiftpm-security"
```

结果（`.build/logs/swift-test.log`）：

```text
Build complete! (0.18秒)
◇ Test run started.
↳ Testing Library Version: 2503
↳ Target Platform: arm64e-apple-macos14.0
◇ Suite "LedgerCore 脚手架基线" started.
◇ Test "模块可加载并暴露脚手架版本" started.
✔ Test "模块可加载并暴露脚手架版本" passed after 0.001 seconds.
✔ Suite "LedgerCore 脚手架基线" passed after 0.001 seconds.
✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
swift test exit=0; log=.../.build/logs/swift-test.log
```

（XCTest 汇总显示 `Executed 0 tests`，因为测试用的是 Swift Testing，实际 1 个测试已通过。）

**`swift build`**：同 env + `--disable-sandbox` + cache/config/security 参数，exit 0，`Build complete! (0.40秒)`（`.build/logs/swift-build.log`）。

**C. 模拟器通用构建（任务指定命令的沙箱等价版；exit 0）**

```bash
Scripts/build-simulator.sh clean
Scripts/build-simulator.sh build
# 等价于（在工程根部，clean 后执行）：
# CFFIXED_USER_HOME="$PWD/.build/xcode-home" \
# SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" \
# CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
# xcodebuild -project Ledger.xcodeproj -scheme Ledger -sdk iphonesimulator \
#   -destination 'generic/platform=iOS Simulator' \
#   -derivedDataPath "$PWD/.build/DerivedData" \
#   -IDEPackageSupportDisableManifestSandbox=YES \
#   -IDEPackageSupportDisablePluginExecutionSandbox=YES \
#   CODE_SIGNING_ALLOWED=NO build
```

结果（`.build/logs/xcodebuild-simulator-build.log`，clean 后从零构建）：`** CLEAN SUCCEEDED **`、`** BUILD SUCCEEDED **`，exit 0；`SwiftCompile ... LedgerApp.swift` 实际执行；除 `appintentsmetadataprocessor ... Metadata extraction skipped, no AppIntents.framework dependency found`（尚未接入 AppIntents，属预期提示）外无 warning。

产物：`.build/DerivedData/Build/Products/Debug-iphonesimulator/Ledger.app`
- 可执行文件为 fat binary：`x86_64 arm64`。
- 构建后 `Info.plist`：`CFBundleIdentifier = com.rickmiao.Ledger`、`CFBundleDisplayName = Ledger`、`CFBundleShortVersionString = 1.0`、`CFBundleVersion = 1`、`MinimumOSVersion = 26.0`、`DTSDKName = iphonesimulator27.3`、`DTPlatformVersion = 27.3`、`UIDeviceFamily = [1]`、`UIBackgroundModes = [remote-notification]`、`UILaunchScreen = {}`、`UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes = NO`。
- bundle 内含 `Assets.car`、`AppIcon60x60@2x.png`、`PrivacyInfo.xcprivacy`、`Info.plist`、`Ledger`、`Ledger.debug.dylib`、`__preview.dylib`。Info.plist / entitlements 未进入 Copy Bundle Resources（同步组 exception 生效，无 “Copy Bundle Resources contains Info.plist” 警告）。
- `Localizable.xcstrings` 为空占位；空 catalog 编译成功，产物中暂无 `.lproj`，属预期。
- **LedgerCore 链接证据**：Xcode 27 的 Debug 构建默认带 `Ledger.debug.dylib`；本地 package product 以 `Ledger.app/Frameworks/LedgerCore_<hash>_PackageProduct.framework` 嵌入（`PackageFrameworks/` 中也有对应产物）。`otool -L Ledger.app/Ledger.debug.dylib` 显示 `@rpath/LedgerCore_…_PackageProduct.framework/LedgerCore_…_PackageProduct`，`otool -L Ledger.app/Ledger` 指向 `@rpath/Ledger.debug.dylib`；`LedgerTests.xctest/Frameworks` 同样内嵌该 package product。即 App 与测试确实链接并嵌入了本地包，而不是只在源码层 import。生成的 `<hash>` 每次解析可能不同；Release/Archive 的实际形态待有签名环境时再核对。

**D. 测试 target 编译（`build-for-testing`；exit 0）**

```bash
Scripts/build-simulator.sh build-for-testing
```

结果（`.build/logs/xcodebuild-simulator-build-for-testing.log`）：`** TEST BUILD SUCCEEDED **`，exit 0。
- `LedgerCorePlaceholderTests.swift` 同时被编译进 `LedgerTests` target（日志中 `Compiling LedgerCorePlaceholderTests.swift ... (in target 'LedgerTests' from project 'Ledger')`）；`@testable import LedgerCore` 在 Xcode 测试 target 中编译通过。
- 产物：`Ledger.app/PlugIns/LedgerTests.xctest`（app-hosted 单测，`TEST_HOST` 指向 Ledger.app）、`LedgerUITests-Runner.app/PlugIns/LedgerUITests.xctest`、`.build/DerivedData/Build/Products/Ledger_iphonesimulator27.3-arm64-x86_64.xctestrun`。
- 注意：本机**没有 simulator runtime**，所以只能 `build-for-testing`，不能 `xcodebuild test` / 执行 XCUITest。

**E. 有效 build settings 抽样（`-showBuildSettings`，iPhoneOS destination；`.build/logs/showBuildSettings-device.txt`）**

```text
CODE_SIGN_ENTITLEMENTS = Ledger/Resources/Ledger.entitlements
CODE_SIGN_IDENTITY = Apple Development
CODE_SIGN_STYLE = Automatic
DEVELOPMENT_TEAM = HV4LLB63NL
INFOPLIST_FILE = Ledger/Resources/Info.plist
IPHONEOS_DEPLOYMENT_TARGET = 26.0
OTHER_SWIFT_FLAGS = -disable-sandbox
PRODUCT_BUNDLE_IDENTIFIER = com.rickmiao.Ledger
SDKROOT = iphoneos27.3
SWIFT_APPROACHABLE_CONCURRENCY = YES
SWIFT_VERSION = 6.0
TARGETED_DEVICE_FAMILY = 1
```

单元测试 target：`PRODUCT_BUNDLE_IDENTIFIER = com.rickmiao.LedgerTests`、`TEST_HOST = $(BUILT_PRODUCTS_DIR)/Ledger.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Ledger`、`BUNDLE_LOADER = $(TEST_HOST)`、链接 LedgerCore。
UI 测试 target：`PRODUCT_BUNDLE_IDENTIFIER = com.rickmiao.LedgerUITests`、`TEST_TARGET_NAME = Ledger`、`GENERATE_INFOPLIST_FILE = YES`。

## 4. 工程结构：pbxproj、Package 与同步组

### 4.1 为什么用“根目录 Package.swift + 本地包引用 `.`”

- `swift test` / `swift build` 在 **workspace 根目录直接执行**，无需 `cd Packages/...`；Package 名 `LedgerCore`，product 也是 `LedgerCore`。
- `Ledger.xcodeproj` 通过 `XCLocalSwiftPackageReference` 的 `relativePath = "."` 引用同一 manifest；App target 与 LedgerTests target 各有一个 `XCSwiftPackageProductDependency(productName: LedgerCore)`，并在各自 Frameworks phase 里链接 `LedgerCore`。这是**同一份源码**，没有复制。
- 只有一份 manifest，不会出现 root/nested 两份 Package.swift 漂移。实测 `xcodebuild` 能正常解析并编译它（日志里的 `-package-name dsh` 只是因为本地包根目录是 workspace 文件夹名，product/module 仍为 `LedgerCore`，对外无影响）。
- `Package.swift` 的 target path：`LedgerCore` → `Packages/LedgerCore/Sources/LedgerCore`；`LedgerCoreTests` → **`LedgerTests`**（不是 `Packages/LedgerCore/Tests/LedgerCoreTests`）。这是为满足“Xcode LedgerTests target 与 package tests 是同一份文件”而做的刻意选择：Xcode 的 `LedgerTests` 同步根组直接指向 `LedgerTests/` 目录，SwiftPM 的 testTarget 也指向它，两边都自动收录该目录下所有 `.swift`，无需复制源码。
- SwiftPM platforms：`.iOS(.v26)`、`.macOS(.v15)`；`swiftLanguageModes: [.v6]`。**LedgerCore 必须保持 macOS 可编译**（供 `swift test`）：只放 Foundation/CryptoKit/SwiftData 等跨平台系统框架；UIKit/SwiftUI/WidgetKit 的代码放 `Ledger/`（或 App 级 target）；确需 iOS-only 的 Core 文件用 `#if os(iOS)`/`#if canImport(UIKit)` 隔离。

### 4.2 pbxproj 要点（objectVersion 77）

- 3 个 `PBXNativeTarget`：
  - `Ledger` — `com.apple.product-type.application`，bundle `Ledger.app`；Sources/Frameworks/Resources phases 为空列表，源码与资源由**文件系统同步组**自动注入；Frameworks 链接 LedgerCore。
  - `LedgerTests` — `com.apple.product-type.bundle.unit-test`；app-hosted（`TEST_HOST`/`BUNDLE_LOADER`），依赖 Ledger target；同步组 `LedgerTests`；链接 LedgerCore。
  - `LedgerUITests` — `com.apple.product-type.bundle.ui-testing`；`TEST_TARGET_NAME = Ledger`，依赖 Ledger target；同步组 `LedgerUITests`。
- 3 个 `PBXFileSystemSynchronizedRootGroup`：`Ledger`、`LedgerTests`、`LedgerUITests`。Xcode 16+ 的 “folder synchronized group”：目录里新增/删除 `.swift`、`.xcassets`、`.xcstrings`、`.xcprivacy`、storyboard 等，自动进入对应 target 的 Sources / Resources，**无需改 pbxproj**。
- 一个 `PBXFileSystemSynchronizedBuildFileExceptionSet` 挂在 `Ledger` 同步组上：`membershipExceptions = (Resources/Info.plist, Resources/Ledger.entitlements)`。这两个文件由 `INFOPLIST_FILE` / `CODE_SIGN_ENTITLEMENTS` build setting 使用，不能同时当资源复制；已验证不会被复制。
- 本地包：`XCLocalSwiftPackageReference "."` + 两个 `XCSwiftPackageProductDependency` + 两个 `PBXBuildFile`（app/test 各一）。
- shared scheme：`Ledger.xcodeproj/xcshareddata/xcschemes/Ledger.xcscheme`，TestAction 里有两个 TestableReference（LedgerTests、LedgerUITests），MacroExpansion 指向 Ledger.app；`xcodebuild -scheme Ledger` 已被验证可识别并构建。
- 目标/工程 ID 均为手写的固定 24 位十六进制（`A1…` 同步组、`A2…` 产物、`A3…` target、`A4…` project、`A5…` group、`A6…` phases、`A7…` config list、`A8…` configs、`A9…` package 相关、`AA…` proxy、`AB…` dependency）。引用对象时在 Xcode GUI 里看 “Identity and Type” 或直接搜上述前缀。

### 4.3 约定：后续如何新增源码/测试/资源（大多数情况不用动 pbxproj）

| 你要加的东西 | 做法 | 是否改 pbxproj |
|---|---|---|
| 领域/数据层 Swift 源码 | 在 `Packages/LedgerCore/Sources/LedgerCore/` 下按模块建子目录放 `.swift`（如 `Domain/Money/…`、`Data/…`）；SwiftPM target 按目录自动收录 | 否 |
| 新的 Core 测试 | 在 `LedgerTests/` 下新增 `*Tests.swift` | 否；**同时进入 `swift test` 与 Xcode LedgerTests** |
| App 页面、ViewModel、Platform 适配 | 在 `Ledger/` 下新建子目录/文件（如 `Ledger/Features/Dashboard/…`、`Ledger/Platform/…`）；同步组自动加入 Sources | 否 |
| App 资源（Colors、图片、String Catalog、xcprivacy） | 放在 `Ledger/Resources/`（或 `Ledger/` 下任意子目录），保持合法资源类型；自动进 Resources | 否 |
| App 级 Xcode 集成测试 / `@testable import Ledger` | 仍在 `LedgerTests/`；但注意它也会被 `swift test` 以 macOS 编译，必须用 `#if os(iOS)` / `#if canImport(UIKit)` 包住 iOS-only 部分（或与 lead 商量新增 Xcode-only test target） | 视方案 |
| 新 Widget / 其他 extension | 见 §7 | 是 |

**注意**

- 不要**复制** `LedgerTests/` 的测试到别处；它是单一来源。别在 `LedgerTests/` 放非测试的 app-only 源码（SwiftPM 的 testTarget 以 macOS 编译该目录所有 `.swift`）。
- `Packages/LedgerCore/Sources/LedgerCore/` 里的代码同时被 iOS App 与 macOS `swift test` 编译：避免无条件 `import UIKit` / SwiftUI-only API；`UserNotifications`、`WidgetKit`、`BackgroundTasks` 等 iOS-only 代码留在 `Ledger/Platform/`。SwiftData（macOS 14+）、CryptoKit、Foundation、OSLog、Charts（macOS 13+）在 macOS 15 平台下可用于 Core。
- 当前 `Ledger/App/LedgerApp.swift` 的 `@main struct LedgerApp` 与 `PlaceholderRootView` 是占位，lead 替换真实 UI 时直接改/删该文件内容，保持 `@main` 唯一；`PlaceholderRootView` 不被其它文件依赖。
- 新增**编译设置/文件类型例外**（例如 `Ledger/Resources/` 下再放不进 bundle 的配置文件）：加入 `PBXFileSystemSynchronizedBuildFileExceptionSet.membershipExceptions`（相对 `Ledger/` 的路径），或把该文件放到同步组之外（如 `Config/`）并用 build setting 指向。
- 不要并发手改 `project.pbxproj`；普通源码/测试/资源不需要改它。若通过 Xcode GUI 调整工程设置，提交前 `git diff` 复核；若必须手改，按对象 ID 精确改并用 `plutil -lint Ledger.xcodeproj/project.pbxproj` 验证。
- Scheme 是 shared 的，不要改成 user scheme；需要新增 testable/launch 配置时改 `xcshareddata/xcschemes/Ledger.xcscheme`。
- 两个包装脚本使用 `.build/` 下缓存（`.build/xcode-home`、`.build/ModuleCache`、`.build/swiftpm-*`、`.build/DerivedData`）；它们由 `.gitignore` 的 `.build/` 覆盖，可随时删除重建。若 DerivedData 状态怪异，先 `Scripts/build-simulator.sh clean`，或删除 `.build/DerivedData` 后重跑。

## 5. 签名 / Provisioning / Entitlements 现状

**已配置**

- `CODE_SIGN_STYLE = Automatic`、`DEVELOPMENT_TEAM = HV4LLB63NL`、`CODE_SIGN_IDENTITY = Apple Development`（默认解析）、`PRODUCT_BUNDLE_IDENTIFIER = com.rickmiao.Ledger`，三个 target 都已设置 team / automatic（测试 bundle 用对应 `com.rickmiao.LedgerTests` / `com.rickmiao.LedgerUITests`）。
- `Ledger/Resources/Ledger.entitlements`（已 `plutil -lint`）：
  - `com.apple.developer.icloud-services = [CloudKit]`
  - `com.apple.developer.icloud-container-identifiers = [iCloud.com.rickmiao.Ledger]`
  - `com.apple.security.application-groups = [group.com.rickmiao.Ledger]`
- `Info.plist`：`UIBackgroundModes = [remote-notification]`、`CFBundleDevelopmentRegion = zh-Hans`；未加 `aps-environment`（推送能力需在开发者账号启用 Push Notifications 后由 provisioning 注入；当前无 Push 能力）。

**带签名 generic iOS device 构建检查（只读检查，未改任何账号/签名设置）**

```bash
CFFIXED_USER_HOME="$PWD/.build/xcode-home" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" \
CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
xcodebuild -project Ledger.xcodeproj -scheme Ledger -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath "$PWD/.build/DerivedDataDevice" \
  -IDEPackageSupportDisableManifestSandbox=YES -IDEPackageSupportDisablePluginExecutionSandbox=YES build
# exit 65；日志 .build/logs/xcodebuild-device-signed.log
```

实际错误（原文）：

```text
Ledger.xcodeproj: error: No profiles for 'com.rickmiao.Ledger' were found: Xcode couldn't find any iOS App Development provisioning profiles matching 'com.rickmiao.Ledger'. Automatic signing is disabled and unable to generate a profile. To enable automatic signing, pass -allowProvisioningUpdates to xcodebuild. (in target 'Ledger' from project 'Ledger')
** BUILD FAILED **
```

环境事实：`security find-identity -v -p codesigning` 有 1 个有效身份 `Apple Development: 1963239048@qq.com (RRV7MCD3PF)`；`~/Library/MobileDevice/Provisioning Profiles` 与 `~/Library/Developer/Xcode/UserData/Provisioning Profiles` 都不存在。**没有执行 `-allowProvisioningUpdates`**（那会与开发者账号通信创建/更新 App ID/描述文件，属于改账号设置，超出“只检查”）。该检查使用 `CFFIXED_USER_HOME` 指向 workspace；它不是标准签名环境，结论只是“当前本机没有可用 profile”；真实签名需在正常 Mac/Xcode 账号环境验证。

**真机/签名前需要用户或后续在正常环境完成的事项**

1. 确认 Team `HV4LLB63NL` 下有 App ID `com.rickmiao.Ledger`；然后在 Xcode Signing & Capabilities 或开发者账号中启用 iCloud (CloudKit) 与 App Groups：
   - iCloud 容器 `iCloud.com.rickmiao.Ledger` 需真实存在并关联 App ID；
   - App Group `group.com.rickmiao.Ledger` 需真实存在并关联 App ID；
   - 若需 CloudKit 静默推送，再启用 Push Notifications（随后在 entitlements 加 `aps-environment`，当前故意未加）。
2. 在 Xcode 选择 Team 自动签名（或正常终端执行 `xcodebuild ... -allowProvisioningUpdates`），确认构建成功并检查 `.app` 内嵌 entitlements（`codesign -d --entitlements :-`）。
3. 在签名成功后再验证 CloudKit schema 初始化、真实同步、App Group 共享、远程推送。

**未做/未验证**：没有改 Xcode 账号、证书、描述文件、iCloud 容器、App Group 或系统设置；没有安装模拟器 runtime；没有触碰旧 Ledger 目录；没有 commit/push。

## 6. 占位内容与后续替换提示

- `Ledger/App/LedgerApp.swift`：`@main struct LedgerApp: App` → `WindowGroup { PlaceholderRootView() }`；页面为 VStack（SF Symbol `wallet.pass`、`Text("Ledger 账本")`、`Text("工程脚手架已就绪，业务界面即将接入。")`、`Text("LedgerCore 0.1.0")`）+ `#Preview`。替换真实 UI 时保留/替换 `@main` 入口即可；LedgerCore 的链接已通过此文件的 `import LedgerCore` 实测。
- `LedgerTests/LedgerCorePlaceholderTests.swift`：Swift Testing（`import Testing`、`@testable import LedgerCore`）；`Suite "LedgerCore 脚手架基线"` 1 个 `@Test`。M1 新增真实测试后请删除或保留此基线（不要与业务断言混为“已验收”）。
- `LedgerUITests/LedgerUITests.swift`：`@MainActor final class LedgerUITests: XCTestCase`，`testLaunchShowsPlaceholder` 等待 `app.staticTexts["Ledger 账本"]`；只能编译，未执行。
- `Packages/LedgerCore/Sources/LedgerCore/LedgerCore.swift`：只有 `public enum LedgerCore { scaffoldVersion, moduleName }`；无业务逻辑。
- `Ledger/Resources/PrivacyInfo.xcprivacy`：`NSPrivacyTracking=false`、空收集/追踪域/访问 API；后续用到 `UserDefaults`、文件时间戳、磁盘空间、系统启动时间等 API 时，必须按 Apple 要求补充 `NSPrivacyAccessedAPITypes` 及 reason 后再提交。
- 占位 icon 为 1024×1024 RGB PNG（脚本生成，无 alpha）；正式视觉稿到位后替换。
- `Localizable.xcstrings` 当前为空；PRD 要求后续所有用户可见中文文案进入 String Catalog，并保持 `zh-Hans` 为 source language。

## 7. 如何添加 Widget target（M5 用；本次未创建、未验证）

优先方式：在**有 GUI 的正常 Mac** 上打开 `Ledger.xcodeproj` → File → New → Target → Widget Extension（名称如 `LedgerWidgets`，Team `HV4LLB63NL`，勾选 Embed in Application: Ledger；是否需要 Live Activity/Configuration Intent 按 M5 需求），然后检查/提交生成的改动——Xcode 会自动完成下面大部分对象。若必须在无 GUI 环境下手写 pbxproj，按以下清单（对象 ID 用新的唯一 24 位十六进制，加到对应 `/* Begin … section */`）：

1. **目录/源码**：建 `LedgerWidgets/`（`LedgerWidgetsBundle.swift` 带 `@main WidgetBundle`、`LedgerWidgets.swift`、`Assets.xcassets`、`Info.plist`、`LedgerWidgets.entitlements`）。`Info.plist` 至少包含：
   ```xml
   <key>NSExtension</key>
   <dict>
     <key>NSExtensionPointIdentifier</key>
     <string>com.apple.widgetkit-extension</string>
   </dict>
   ```
   另需 `CFBundle*` 标准键（`$(PRODUCT_BUNDLE_IDENTIFIER)` 等）。若 `Info.plist`/entitlements 放在同步组目录内，需像主 App 一样给同步组配 `PBXFileSystemSynchronizedBuildFileExceptionSet` 的 `membershipExceptions`；或把这两个文件放到不同步的 `Config/` 目录。
2. **同步组**：新增 `PBXFileSystemSynchronizedRootGroup`（`path = LedgerWidgets; sourceTree = "<group>";`，按需加 `exceptions`），加入 mainGroup children。
3. **target**：新增 `PBXNativeTarget`（名称 `LedgerWidgets`、`productType = "com.apple.product-type.app-extension"`）；`productReference` 指向新增 `PBXFileReference`（`explicitFileType = wrapper.app-extension; path = LedgerWidgets.appex; sourceTree = BUILT_PRODUCTS_DIR; includeInIndex = 0`）；`buildPhases` 配 Sources/Frameworks/Resources 三个 phase；`fileSystemSynchronizedGroups = (上面同步组)`；`buildConfigurationList` 配 Debug/Release 两个 `XCBuildConfiguration`；`buildRules = ();`。把 target ID 加进 `PBXProject.targets` 与 `TargetAttributes`（`CreatedOnToolsVersion = 27.3`）。建议新建独立 `XCConfigurationList` 与配置对象，不要复用 App 的配置对象。
4. **widget build settings（Debug/Release 都设）**：
   - `PRODUCT_BUNDLE_IDENTIFIER = com.rickmiao.Ledger.LedgerWidgets`（**必须**是主 App bundle id 前缀 + `.`，否则嵌入校验失败；若用 `com.rickmiao.Ledger.widgets` 等其它后缀亦可但需与 App ID 注册一致）
   - `CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = HV4LLB63NL;`
   - `CODE_SIGN_ENTITLEMENTS = LedgerWidgets/LedgerWidgets.entitlements;`（至少 App Group `group.com.rickmiao.Ledger`；若 Widget 直接用 CloudKit 再加 iCloud 键，否则建议只读 App Group 快照）
   - `GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = LedgerWidgets/Info.plist;`
   - `SKIP_INSTALL = YES; APPLICATION_EXTENSION_API_ONLY = YES;`
   - `TARGETED_DEVICE_FAMILY = 1; MARKETING_VERSION = 1.0; CURRENT_PROJECT_VERSION = 1;`
   - `LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks");`
   - `ASSETCATALOG_COMPILER_WIDGET_BACKGROUND_COLOR_NAME`（若模板需要）及其它模板默认值。
   - 继承 project 级 `SWIFT_VERSION = 6.0`、`IPHONEOS_DEPLOYMENT_TARGET = 26.0`、`OTHER_SWIFT_FLAGS`。
5. **链接 LedgerCore（共享领域代码/快照编解码）**：Widget 不能 import 主 App 的 `Ledger` 模块；共享 DTO/快照格式/纯逻辑必须放在 `LedgerCore`（或新 package product）。在 `XCSwiftPackageProductDependency` 新增一个 widget 专用对象（`productName = LedgerCore; package = A90000010000000000000001;`，注意对象 ID），给 widget target 的 `packageProductDependencies` 加上它，并在 widget 的 `PBXFrameworksBuildPhase.files` 里加对应 `PBXBuildFile`（`productRef = 新对象`）。不要复用 App 的 `XCSwiftPackageProductDependency` 对象；不要给 widget 链 App target。
6. **嵌入主 App**：在 App target 的 `PBXCopyFilesBuildPhase`（`dstSubfolderSpec = 13` = PlugIns、`dstPath = ""`、名称如 `Embed Foundation Extensions`）里加 `PBXBuildFile`（引用 widget 的 `.appex` 产物，`settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }`）；创建 `PBXContainerItemProxy`（`containerPortal = project id; proxyType = 1; remoteGlobalIDString = widget target id; remoteInfo = LedgerWidgets;`）与 `PBXTargetDependency`（`target = widget target id; targetProxy = 新 proxy`），加到 **App target 的 `dependencies`**。把该 Copy Files phase 加入 App target 的 `buildPhases`。
7. **scheme**：App 的 BuildAction 里已含 Ledger；只要 App target 依赖 widget 并嵌入，`xcodebuild`/Archive 会隐式构建 widget，不必改 scheme。若希望显式列出，可在 `Ledger.xcscheme` 的 BuildActionEntries 加一条 `BuildableEntry`（BlueprintIdentifier = widget target id、BuildableName = `LedgerWidgets.appex`、BlueprintName = `LedgerWidgets`，建议 `buildForTesting=NO`）。TestAction 无需加 widget。
8. **验证**：`Scripts/build-simulator.sh build` → 检查 `.build/DerivedData/Build/Products/Debug-iphonesimulator/Ledger.app/PlugIns/LedgerWidgets.appex` 存在；改 scheme/配置后同步更新 `Docs/SCAFFOLD_NOTES.md` 与 `Docs/ARCHITECTURE.md` 的记录。真机安装仍需 widget App ID 与 App Group 的 provisioning。

> 另：App Group 共享数据建议由主 App 写带时间戳的快照、Widget 只读；锁屏/隐藏时的遮盖、过期时间戳展示、默认不显示金额等产品/安全要求见 PRD §9 与 `Docs/ARCHITECTURE.md` §9。Widget 的 CloudKit 直连不是必需。

## 8. 未验证项与遗留风险（汇总）

| 项 | 现状 / 需要的动作 |
|---|---|
| 模拟器运行与 `xcodebuild test` / XCUITest | 无 runtime；等用户安装后再跑。当前只有 generic 编译与 `build-for-testing` 证据。 |
| App 实际启动、占位 UI 展示、`#Preview` 画布 | 未运行；只证明编译链接。`#Preview` 编译依赖 `-disable-sandbox` workaround。 |
| 带签名 device build | 失败于无 `com.rickmiao.Ledger` 描述文件（缺 profile；未加 `-allowProvisioningUpdates`）；iPhoneOS 未编译。需正常 Mac + 账号能力配置。 |
| CloudKit 容器 / App Group | 仅配置于 entitlements；开发者账号中是否存在、能力是否关联、能否签名使用未验证。CloudKit schema、双设备同步、冲突、推送均未验证。 |
| 远程通知 | Info.plist 已声明 remote-notification，但无 `aps-environment` / Push capability；未验证投递。 |
| 真机/签名环境的 Swift 6 编译 | simulator 全量编译通过；device SDK 编译未到达。 |
| 普通终端直接跑裸命令 | 未验证（受当前 DSH 沙箱限制）；用包装脚本。`OTHER_SWIFT_FLAGS=-disable-sandbox` 是否保留由后续正常环境决定。 |
| Widget / AppIntents / Spotlight / 后台任务 / 签名扩展 | 尚未实现（M5 等）；§7 为未执行的配方。 |
| 隐私清单更新 | 当前为空清单；使用对应 API 时必须更新。 |
| 本地包在 Xcode GUI 的显示 | 只用 xcodebuild 验证；GUI 未打开。 |

## 9. 快速复现（给下一位 Agent / lead）

```bash
cd /Users/xiaobei/Documents/projects/Ledger/dsh

Scripts/test-core.sh                     # 领域层单测（macOS，Swift Testing）
Scripts/build-simulator.sh build         # generic iOS Simulator 编译（无签名）
Scripts/build-simulator.sh build-for-testing   # 连 LedgerTests / LedgerUITests 一起编译链接
Scripts/build-simulator.sh clean         # 清理 workspace 内 DerivedData

tail -20 .build/logs/swift-test.log
tail -5  .build/logs/xcodebuild-simulator-build.log
tail -5  .build/logs/xcodebuild-simulator-build-for-testing.log
```

- 当前通过基线：`Scripts/test-core.sh` → 1 Swift Testing 测试通过；`Scripts/build-simulator.sh build` → `** BUILD SUCCEEDED **`；`build-for-testing` → `** TEST BUILD SUCCEEDED **`。
- 若裸 `swift test` / 裸 xcodebuild 在受限沙箱里失败，直接换包装脚本；不要为此改工程或签名设置。
- 交接后续任务时：新源码/测试/资源放入 §4.3 的目录即可自动入 target；不用复制测试；无业务实现被写入本脚手架。
