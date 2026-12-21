import XCTest

/// 真实 App 的端到端冒烟测试。启动参数 `--ui-testing --ui-testing-reset`
/// 使用内存 SwiftData、隔离的测试 UserDefaults/Keychain，并禁用真实生物识别系统弹窗。
/// 每次 launch 均从首次启动向导开始。
@MainActor
final class LedgerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Helpers

    private func launchFresh() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-reset"]
        app.launch()
        return app
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 等待主界面（总览/底部记一笔）出现；若 Onboarding 的完成页短暂停留，则点“进入账本”。
    private func waitForMain(_ app: XCUIApplication, timeout: TimeInterval = 25) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.buttons["dashboard.settings"].exists { return }
            if app.buttons["onboarding.finish"].exists {
                app.buttons["onboarding.finish"].tap()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        attachScreenshot(app, name: "waitForMain-timeout")
        XCTFail("主界面未出现；当前层级：\n\(app.debugDescription)")
    }

    private func waitForEditorToClose(_ app: XCUIApplication, timeout: TimeInterval = 15) {
        let editor = app.textFields["transactionEditor.amount"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !editor.exists { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        attachScreenshot(app, name: "editor-does-not-close")
        XCTFail("记账表单未关闭；当前层级：\n\(app.debugDescription)")
    }

    private func scrollToElement(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        var swipes = 0
        while !element.exists || !element.isHittable {
            guard swipes < maxSwipes else { break }
            let form = app.collectionViews.firstMatch
            if form.exists {
                form.swipeUp(velocity: .slow)
            } else {
                app.swipeUp(velocity: .slow)
            }
            swipes += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }

    /// SwiftUI Form 的 Toggle 外层可访问元素覆盖整行，直接 tap 中心可能落在文字/空白上；
    /// 点右侧开关区域可稳定切换。
    private func tapSwitch(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    /// 完成首次启动向导；默认创建 CNY 现金账户并跳过应用锁。
    private func completeOnboarding(
        _ app: XCUIApplication,
        accountName: String = "Cash",
        initialBalance: String = "1000",
        createAccount: Bool = true,
        lockPassword: String? = nil
    ) {
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 20), "首次启动应显示 Onboarding；当前：\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["欢迎使用 Ledger"].exists)
        next.tap()

        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 8))
        app.buttons["onboarding.next"].tap()

        XCTAssertTrue(app.textFields["onboarding.account.name"].waitForExistence(timeout: 8), "应进入首个账户页；当前：\n\(app.debugDescription)")
        if createAccount {
            let nameField = app.textFields["onboarding.account.name"]
            nameField.tap()
            nameField.typeText(accountName + "\n")
            let balanceField = app.textFields["onboarding.account.initialBalance"]
            scrollToElement(balanceField, in: app)
            XCTAssertTrue(balanceField.waitForExistence(timeout: 5), "应能滚动到初始余额输入框；当前：\n\(app.debugDescription)")
            balanceField.tap()
            balanceField.typeText(initialBalance)
        } else {
            let skip = app.switches["onboarding.account.skip"]
            XCTAssertTrue(skip.waitForExistence(timeout: 5))
            tapSwitch(skip)
        }
        app.buttons["onboarding.next"].tap()

        XCTAssertTrue(app.buttons["onboarding.complete"].waitForExistence(timeout: 10), "应进入应用锁步骤；当前：\n\(app.debugDescription)")
        if let lockPassword {
            let toggle = app.switches["onboarding.appLock.toggle"]
            scrollToElement(toggle, in: app)
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            tapSwitch(toggle)
            let passwordField = app.secureTextFields["onboarding.appLock.password"]
            let confirmField = app.secureTextFields["onboarding.appLock.confirm"]
            scrollToElement(passwordField, in: app)
            XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
            passwordField.tap()
            passwordField.typeText(lockPassword)
            scrollToElement(confirmField, in: app)
            confirmField.tap()
            confirmField.typeText(lockPassword)
        }
        let complete = app.buttons["onboarding.complete"]
        scrollToElement(complete, in: app)
        complete.tap()
        waitForMain(app)
    }

    private func openSettings(_ app: XCUIApplication) {
        let button = app.buttons["dashboard.settings"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "总览应显示设置入口")
        button.tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 10), "设置 sheet 应出现；当前：\n\(app.debugDescription)")
    }

    // MARK: - Tests

    func testOnboardingCreatesAccountAndQuickAddExpenseAppears() {
        let app = launchFresh()
        completeOnboarding(app)
        attachScreenshot(app, name: "dashboard-after-onboarding")

        XCTAssertTrue(app.buttons["dashboard.settings"].exists)
        XCTAssertTrue(app.buttons["dashboard.quickAdd"].exists || app.buttons["tab.quickAdd"].exists, "应有新增记账入口")

        // 用底部全局“记一笔”打开表单；默认支出、默认账户、默认未分类。
        let quickAdd = app.buttons["tab.quickAdd"].exists ? app.buttons["tab.quickAdd"] : app.buttons["dashboard.quickAdd"]
        XCTAssertTrue(quickAdd.waitForExistence(timeout: 8))
        quickAdd.tap()
        let amount = app.textFields["transactionEditor.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 15), "新增支出表单应出现；当前：\n\(app.debugDescription)")
        amount.tap()
        amount.typeText("25.50")
        let save = app.buttons["transactionEditor.save"].exists ? app.buttons["transactionEditor.save"] : app.buttons["transactionEditor.saveBottom"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        waitForEditorToClose(app)

        attachScreenshot(app, name: "dashboard-with-expense")
        XCTAssertTrue(app.buttons["dashboard.settings"].waitForExistence(timeout: 10), "保存后应回到总览")
        XCTAssertTrue(app.buttons["dashboard.transactionRow"].waitForExistence(timeout: 10) || app.staticTexts["Cash"].exists, "总览应出现交易或账户信息")
    }

    func testOnboardingSkipAccountThenCreateExpenseShowsValidationErrorInsteadOfFakeData() {
        let app = launchFresh()
        completeOnboarding(app, createAccount: false)
        attachScreenshot(app, name: "empty-dashboard")

        // 空账本：不应伪造余额或交易；快速记账入口仍可达。
        let quickAdd = app.buttons["tab.quickAdd"].exists ? app.buttons["tab.quickAdd"] : app.buttons["dashboard.quickAdd"]
        XCTAssertTrue(quickAdd.waitForExistence(timeout: 10))
        quickAdd.tap()
        let amount = app.textFields["transactionEditor.amount"]
        if amount.waitForExistence(timeout: 10) {
            amount.tap()
            amount.typeText("9.99")
            let save = app.buttons["transactionEditor.save"].exists ? app.buttons["transactionEditor.save"] : app.buttons["transactionEditor.saveBottom"]
            if save.waitForExistence(timeout: 5) { save.tap() }
            // 没有账户时不能保存；表单应保留输入并显示错误（不创建伪造交易）。
            XCTAssertTrue(app.staticTexts["未能保存"].waitForExistence(timeout: 8) || amount.exists, "无账户时应拒绝保存并保留表单")
            attachScreenshot(app, name: "no-account-save-blocked")
            if app.buttons["好"].exists { app.buttons["好"].tap() }
            let cancel = app.buttons["transactionEditor.cancel"]
            if cancel.exists {
                cancel.tap()
                let discard = app.buttons["放弃修改"].firstMatch
                if discard.waitForExistence(timeout: 3) { discard.tap() }
            }
        } else {
            // 若表单在无账户时直接给出无账户提示，也属于合法拒绝路径。
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "账户")).firstMatch.waitForExistence(timeout: 5))
            attachScreenshot(app, name: "no-account-editor-blocked")
        }
    }

    func testSettingsCenterShowsRealManagementAndSecurityEntries() {
        let app = launchFresh()
        completeOnboarding(app)

        openSettings(app)
        XCTAssertTrue(app.buttons["settings.categories"].waitForExistence(timeout: 8))
        attachScreenshot(app, name: "settings-root")

        // 分类管理：应可进入并看到预置分类/新增入口。
        let categories = app.buttons["settings.categories"]
        scrollToElement(categories, in: app)
        categories.tap()
        XCTAssertTrue(app.buttons["categoryManage.add"].waitForExistence(timeout: 8) || app.navigationBars["分类管理"].waitForExistence(timeout: 8), "应进入分类管理；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "category-management")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 返回设置根后进入安全与锁页面（仅验证真实页面可达，不做破坏性操作）。
        let done = app.buttons["settings.done"]
        if !done.exists { app.navigationBars.buttons.element(boundBy: 0).tap() }
        let security = app.buttons["settings.security"]
        scrollToElement(security, in: app)
        XCTAssertTrue(security.waitForExistence(timeout: 8), "设置中应有安全与锁入口；当前：\n\(app.debugDescription)")
        security.tap()
        XCTAssertTrue(app.navigationBars["安全与锁"].waitForExistence(timeout: 8) || app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "应用锁")).firstMatch.waitForExistence(timeout: 8), "应进入安全与锁页面；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "security-settings")
    }

    func testAppLockLocksAfterBackgroundAndWrongThenCorrectPasswordUnlocks() {
        let app = launchFresh()
        let password = "246810"
        completeOnboarding(app, lockPassword: password)
        attachScreenshot(app, name: "dashboard-with-lock-enabled")

        // 进入后台再回前台：必须出现应用锁。
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        app.activate()
        let lockPassword = app.secureTextFields["lock.password"]
        XCTAssertTrue(lockPassword.waitForExistence(timeout: 15), "后台返回后应要求解锁；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "lock-screen")

        lockPassword.tap()
        lockPassword.typeText("000000")
        let unlock = app.buttons["lock.unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 5))
        unlock.tap()
        XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8) || app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "密码错误")).firstMatch.waitForExistence(timeout: 8), "错误密码应显示错误并保持锁定")
        XCTAssertTrue(app.buttons["lock.unlock"].exists)
        attachScreenshot(app, name: "lock-wrong-password")

        // 清空密码框后输入正确密码。
        let field = app.secureTextFields["lock.password"]
        field.tap()
        if let value = field.value as? String, !value.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count)
            field.typeText(deleteString)
        }
        field.typeText(password)
        app.buttons["lock.unlock"].tap()
        XCTAssertTrue(app.buttons["dashboard.settings"].waitForExistence(timeout: 20), "正确密码应解锁并回到总览；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "dashboard-after-unlock")
    }

    func testPrivacyMaskHidesAndRevealsAmountsWithAuthorization() {
        let app = launchFresh()
        completeOnboarding(app)

        // 总览的金额隐私开关：隐藏后应显示遮罩提示；未启用应用锁时可直接显示。
        let toggle = app.buttons["dashboard.privacyToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "总览应有金额隐私开关；当前：\n\(app.debugDescription)")
        toggle.tap()
        let hiddenWorth = app.otherElements["dashboard.netWorth"]
        XCTAssertTrue(hiddenWorth.waitForExistence(timeout: 8), "隐藏后净资产应仍存在且被遮罩；当前：\n\(app.debugDescription)")
        XCTAssertTrue(hiddenWorth.label.contains("金额已隐藏"), "隐藏后净资产无障碍标签应说明金额已隐藏，实际：\(hiddenWorth.label)")
        XCTAssertTrue(app.staticTexts["¥••••"].waitForExistence(timeout: 8), "隐藏后金额应显示为币种符号 + ••••")
        XCTAssertEqual(toggle.label, "显示金额")
        attachScreenshot(app, name: "dashboard-amounts-hidden")
        toggle.tap()
        XCTAssertTrue(app.buttons["dashboard.settings"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.otherElements["dashboard.netWorth"].label.contains("净资产"), "再次点击应恢复显示金额")
    }

    func testTransactionDetailEditDeleteAndUndo() {
        let app = launchFresh()
        completeOnboarding(app)

        // 先记一笔 25.50 的支出。
        let quickAdd = app.buttons["tab.quickAdd"].exists ? app.buttons["tab.quickAdd"] : app.buttons["dashboard.quickAdd"]
        XCTAssertTrue(quickAdd.waitForExistence(timeout: 10))
        quickAdd.tap()
        let amount = app.textFields["transactionEditor.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 15))
        amount.tap()
        amount.typeText("25.50")
        let save = app.buttons["transactionEditor.save"].exists ? app.buttons["transactionEditor.save"] : app.buttons["transactionEditor.saveBottom"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        waitForEditorToClose(app)

        XCTAssertTrue(app.buttons["dashboard.transactionRow"].waitForExistence(timeout: 12), "保存后总览应出现交易行")
        // 从账单 Tab 进入详情（NavigationStack push），编辑关闭后仍应停留在详情。
        let billsTab = app.tabBars.buttons["账单"]
        XCTAssertTrue(billsTab.waitForExistence(timeout: 8), "应显示账单 Tab；当前：\n\(app.debugDescription)")
        billsTab.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "bills.row.")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), "账单列表应显示交易行；当前：\n\(app.debugDescription)")
        row.tap()
        XCTAssertTrue(app.buttons["transactionDetail.edit"].waitForExistence(timeout: 12), "应进入交易详情；当前：\n\(app.debugDescription)")

        // 编辑：给备注加上标记，保存后详情应保留并显示新备注。
        app.buttons["transactionDetail.edit"].tap()
        XCTAssertTrue(app.textFields["transactionEditor.amount"].waitForExistence(timeout: 12), "编辑表单应出现；当前：\n\(app.debugDescription)")
        let noteField = app.textFields["transactionEditor.note"]
        scrollToElement(noteField, in: app)
        XCTAssertTrue(noteField.waitForExistence(timeout: 8), "应能滚动到备注输入框；当前：\n\(app.debugDescription)")
        noteField.tap()
        noteField.typeText("Edited")
        let editSave = app.buttons["transactionEditor.save"].exists ? app.buttons["transactionEditor.save"] : app.buttons["transactionEditor.saveBottom"]
        XCTAssertTrue(editSave.waitForExistence(timeout: 5))
        editSave.tap()
        waitForEditorToClose(app)
        XCTAssertTrue(app.staticTexts["Edited"].waitForExistence(timeout: 12), "编辑保存后应回到详情并显示新备注；当前：\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["transactionDetail.edit"].exists, "编辑保存后应仍停留在交易详情，而不是丢失返回栈")
        attachScreenshot(app, name: "transaction-detail-edited")

        // 删除 → 已删除态 → 撤销恢复。
        let deleteButton = app.buttons["transactionDetail.delete"]
        scrollToElement(deleteButton, in: app)
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 8), "详情应有删除入口；当前：\n\(app.debugDescription)")
        deleteButton.tap()
        let confirmDelete = app.buttons["transactionDetail.confirmDelete"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 8), "删除应有二次确认；当前：\n\(app.debugDescription)")
        confirmDelete.tap()
        let undo = app.buttons["transactionDetail.undoDelete"]
        XCTAssertTrue(undo.waitForExistence(timeout: 12), "删除后应可撤销；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "transaction-detail-deleted")

        scrollToElement(undo, in: app)
        undo.tap()
        XCTAssertTrue(app.buttons["transactionDetail.edit"].waitForExistence(timeout: 12), "撤销删除后应恢复可编辑状态；当前：\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["transactionDetail.undoDelete"].exists, "撤销后不应继续显示已删除撤销条")
        attachScreenshot(app, name: "transaction-detail-restored")
    }

    func testDeleteAllDataFromSettingsReturnsToFreshOnboarding() {
        let app = launchFresh()
        completeOnboarding(app)
        openSettings(app)

        let entry = app.buttons["settings.deleteAll"]
        scrollToElement(entry, in: app)
        XCTAssertTrue(entry.waitForExistence(timeout: 8), "设置应有删除全部数据入口；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "before-deleteAll-tap")
        XCTAssertTrue(entry.isHittable, "删除全部数据入口应可点击")
        entry.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        attachScreenshot(app, name: "after-deleteAll-tap")

        let phrase = app.textFields["deleteAll.phrase"]
        // 影响范围较长，确认短语输入框在 Form 下方；先滚动到它所在区域。
        scrollToElement(phrase, in: app, maxSwipes: 12)
        XCTAssertTrue(phrase.waitForExistence(timeout: 10), "删除页应显示确认短语输入框；当前：\n\(app.debugDescription)")
        scrollToElement(phrase, in: app)
        phrase.tap()
        // 精确输入页面规定的确认短语（第一重确认）。
        phrase.typeText("删除全部数据\n")

        let request = app.buttons["deleteAll.request"]
        scrollToElement(request, in: app)
        XCTAssertTrue(request.waitForExistence(timeout: 8), "匹配短语后应显示删除按钮；当前：\n\(app.debugDescription)")
        XCTAssertTrue(request.isEnabled, "确认短语匹配后删除按钮应可用")
        request.tap()

        let finalButton = app.buttons["永久删除全部数据"].firstMatch
        XCTAssertTrue(finalButton.waitForExistence(timeout: 8), "应出现第二重永久删除确认；当前：\n\(app.debugDescription)")
        finalButton.tap()

        let success = app.descendants(matching: .any)["deleteAll.success"]
        XCTAssertTrue(success.waitForExistence(timeout: 25), "删除完成后应显示本机清空成功状态；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "delete-all-completed")

        let done = app.buttons["deleteAll.done"]
        scrollToElement(done, in: app)
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        done.tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 20), "清空并关闭后应回到首次启动向导；当前：\n\(app.debugDescription)")
        attachScreenshot(app, name: "onboarding-after-delete-all")
    }
}
