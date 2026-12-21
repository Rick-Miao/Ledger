import Testing
@testable import LedgerCore

/// 同一份测试源码同时被：
///   1. Swift Package 的 LedgerCoreTests testTarget（`swift test`）
///   2. Xcode 工程的 LedgerTests target（同步 LedgerTests 目录）
/// 编译。请勿复制到其它目录。
@Suite("LedgerCore 脚手架基线")
struct LedgerCorePlaceholderTests {
    @Test("模块可加载并暴露脚手架版本")
    func moduleLoads() {
        #expect(LedgerCoreInfo.moduleName == "LedgerCore")
        #expect(LedgerCoreInfo.scaffoldVersion == "0.1.0")
    }
}
