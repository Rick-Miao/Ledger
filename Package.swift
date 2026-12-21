// swift-tools-version: 6.2
// LedgerCore 的构建入口位于仓库根目录，源码与测试仍放在 PRD 约定的目录中：
//   - 源码：Packages/LedgerCore/Sources/LedgerCore
//   - 测试：LedgerTests（Xcode 的 LedgerTests target 直接同步同一目录，不复制源码）
// LedgerCore 需同时可在 macOS 上 `swift test`，因此只能依赖跨平台系统框架
// （Foundation、CryptoKit、SwiftData 等）；UIKit/SwiftUI 相关代码放在 App/Platform 层。
import PackageDescription

let package = Package(
    name: "LedgerCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "LedgerCore",
            targets: ["LedgerCore"]
        )
    ],
    targets: [
        .target(
            name: "LedgerCore",
            path: "Packages/LedgerCore/Sources/LedgerCore"
        ),
        .testTarget(
            name: "LedgerCoreTests",
            dependencies: ["LedgerCore"],
            path: "LedgerTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
