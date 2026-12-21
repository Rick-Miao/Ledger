import XCTest

/// 启动占位界面的最小冒烟测试。真实业务流程测试由后续里程碑补充。
/// 目前环境没有安装任何 iOS Simulator runtime，本测试只能编译，不能在本机运行。
@MainActor
final class LedgerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testLaunchShowsPlaceholder() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(
            app.staticTexts["Ledger 账本"].waitForExistence(timeout: 10),
            "占位首页应显示 Ledger 账本标题"
        )
    }
}
