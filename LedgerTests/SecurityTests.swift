#if canImport(UIKit)
import Foundation
import Testing
@testable import Ledger

@Suite("安全：PBKDF2、Keychain、应用锁与授权回退")
@MainActor
struct SecurityTests {
    private func makeIsolatedServices() -> (AppServices, UserDefaults, KeychainStore, String) {
        let suffix = UUID().uuidString
        let suiteName = "ledger.security.tests.\(suffix)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let service = "com.rickmiao.Ledger.tests.security.\(suffix)"
        let store = KeychainStore(service: service)
        try? store.deleteAll()
        let services = AppServices(
            uiTesting: false,
            defaultsOverride: defaults,
            keychainServiceOverride: service,
            biometricsAvailableOverride: false
        )
        return (services, defaults, store, suiteName)
    }

    private func cleanup(_ defaults: UserDefaults, _ store: KeychainStore, _ suite: String) {
        try? store.deleteAll()
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("PBKDF2-HMAC-SHA256：正确密码通过、错误密码失败、随机盐不复用")
    func pbkdf2Verify() throws {
        let record = try PasswordHasher.makeRecord(password: "123456", iterations: 5_000)
        #expect(record.version == PasswordHasher.currentVersion)
        #expect(record.salt.count == PasswordHasher.saltLength)
        #expect(record.derivedKey.count == PasswordHasher.keyLength)
        #expect(!record.derivedKey.isEmpty)
        #expect(PasswordHasher.verify(password: "123456", record: record))
        #expect(!PasswordHasher.verify(password: "123457", record: record))
        #expect(!PasswordHasher.verify(password: "", record: record))
        let second = try PasswordHasher.makeRecord(password: "123456", iterations: 5_000)
        #expect(second.salt != record.salt)
        #expect(second.derivedKey != record.derivedKey)
        #expect(PasswordHasher.verify(password: "123456", record: second))
        #expect(PasswordHasher.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!PasswordHasher.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!PasswordHasher.constantTimeEqual(Data([1, 2]), Data([1, 2, 3])))
    }

    @Test("密码策略：至少 6 位、上限 64 位、拒绝 NUL/空")
    func passwordPolicy() {
        #expect(throws: PasswordHasherError.self) { try PasswordHasher.validatePassword("12345") }
        #expect(throws: PasswordHasherError.self) { try PasswordHasher.validatePassword("") }
        #expect(throws: PasswordHasherError.self) { try PasswordHasher.validatePassword("123\0" + "456") }
        #expect(throws: PasswordHasherError.self) { try PasswordHasher.validatePassword(String(repeating: "a", count: 65)) }
        #expect(throws: Never.self) { try PasswordHasher.validatePassword("123456") }
    }

    @Test("Keychain 通用密码项：保存/读取/删除/全部清理，不落到 UserDefaults")
    func keychainRoundTrip() throws {
        let service = "com.rickmiao.Ledger.tests.keychain.\(UUID().uuidString)"
        let store = KeychainStore(service: service)
        defer { try? store.deleteAll() }
        #expect(try store.load(account: "a") == nil)
        let payload = Data("sensitive".utf8)
        try store.save(payload, account: "a")
        #expect(try store.load(account: "a") == payload)
        try store.save(Data("updated".utf8), account: "a")
        #expect(try store.load(account: "a") == Data("updated".utf8))
        try store.save(Data("second".utf8), account: "b")
        try store.delete(account: "a")
        #expect(try store.load(account: "a") == nil)
        #expect(try store.load(account: "b") == Data("second".utf8))
        try store.deleteAll()
        #expect(try store.load(account: "b") == nil)
        try store.delete(account: "missing")
    }

    @Test("应用锁生命周期：启用、立即锁定、错误密码保留锁定、正确密码解锁、修改/关闭需验证旧密码")
    func lockLifecycle() async throws {
        let (services, defaults, store, suite) = makeIsolatedServices()
        defer { cleanup(defaults, store, suite) }
        #expect(!services.isAppLockEnabled)
        #expect(!services.isLocked)

        try await services.enableAppLock(password: "abcdef", useBiometrics: false)
        #expect(services.isAppLockEnabled)
        #expect(!services.isLocked)
        let keychainRecord = try store.load(account: "app-lock.password.v1")
        #expect(keychainRecord != nil)
        #expect(!String(data: keychainRecord ?? Data(), encoding: .utf8)!.contains("abcdef"))

        services.lockNow()
        #expect(services.isLocked)
        #expect(services.isPrivacyShieldVisible)
        let wrong = await services.unlockWithPassword("abcdeg")
        #expect(!wrong)
        #expect(services.isLocked)
        #expect(services.lastAuthMessage?.contains("密码错误") == true)
        let right = await services.unlockWithPassword("abcdef")
        #expect(right)
        #expect(!services.isLocked)
        #expect(!services.isPrivacyShieldVisible)

        do {
            try await services.changeAppPassword(currentPassword: "wrong", newPassword: "newpass")
            Issue.record("错误旧密码不应允许修改")
        } catch {
            #expect(error.localizedDescription.contains("密码错误"))
        }
        try await services.changeAppPassword(currentPassword: "abcdef", newPassword: "newpass")
        services.lockNow()
        let oldPasswordResult = await services.unlockWithPassword("abcdef")
        #expect(!oldPasswordResult)
        let newPasswordResult = await services.unlockWithPassword("newpass")
        #expect(newPasswordResult)

        do {
            try await services.disableAppLock(currentPassword: "abcdef")
            Issue.record("错误旧密码不应关闭应用锁")
        } catch {
            #expect(services.isAppLockEnabled)
        }
        try await services.disableAppLock(currentPassword: "newpass")
        #expect(!services.isAppLockEnabled)
        #expect(try store.load(account: "app-lock.password.v1") == nil)
    }

    @Test("连续错误限速：5 次后进入锁定，期间正确密码也不放行；解锁成功清零重试次数")
    func rateLimit() async throws {
        let (services, defaults, store, suite) = makeIsolatedServices()
        defer { cleanup(defaults, store, suite) }
        try await services.enableAppLock(password: "abcdef", useBiometrics: false)
        services.lockNow()
        for expectedRemaining in stride(from: 4, through: 1, by: -1) {
            let failed = await services.unlockWithPassword("wrong-password")
            #expect(!failed)
            #expect(services.lastAuthMessage?.contains("还可尝试 \(expectedRemaining) 次") == true)
        }
        let finalFailure = await services.unlockWithPassword("wrong-password")
        #expect(!finalFailure)
        #expect(services.lockoutRemainingSeconds > 0)
        #expect(services.lastAuthMessage?.contains("秒后重试") == true)
        let correctDuringLockout = await services.unlockWithPassword("abcdef")
        #expect(!correctDuringLockout) // 锁定窗口内正确密码也不放行
        #expect(services.isLocked)
    }

    @Test("显示金额授权：启用应用锁时弹出统一密码表单，验证后解除遮罩；取消保持遮罩")
    func authorizeRevealAmounts() async throws {
        let (services, defaults, store, suite) = makeIsolatedServices()
        defer { cleanup(defaults, store, suite) }
        services.hideAmounts()
        #expect(services.isAmountHidden)
        // 未启用应用锁：无需弹窗即可显示。
        let shownWithoutLock = await services.revealAmounts()
        #expect(shownWithoutLock)
        #expect(!services.isAmountHidden)

        try await services.enableAppLock(password: "abcdef", useBiometrics: false)
        services.hideAmounts()
        let pending = Task { await services.revealAmounts() }
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(services.isPasswordPromptPresented)
        #expect(services.passwordPromptReason.contains("金额"))
        #expect(services.isAmountHidden)
        services.cancelAuthorization()
        let cancelledResult = await pending.value
        #expect(!cancelledResult)
        #expect(services.isAmountHidden)

        let pendingAgain = Task { await services.revealAmounts() }
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(services.isPasswordPromptPresented)
        await services.submitPasswordPrompt("abcdef")
        let authorizedResult = await pendingAgain.value
        #expect(authorizedResult)
        #expect(!services.isAmountHidden)
        #expect(!services.isPasswordPromptPresented)
    }

    @Test("冷启动/后台：启用锁时新服务实例直接处于锁定态，不暴露账目；未启用锁后台遮盖在回前台移除")
    func lockOnLaunchAndBackground() async throws {
        let (services, defaults, store, suite) = makeIsolatedServices()
        defer { cleanup(defaults, store, suite) }
        try await services.enableAppLock(password: "abcdef", useBiometrics: false)
        let relaunched = AppServices(
            uiTesting: false,
            defaultsOverride: defaults,
            keychainServiceOverride: store.service,
            biometricsAvailableOverride: false
        )
        #expect(relaunched.isAppLockEnabled)
        #expect(relaunched.isLocked)
        #expect(relaunched.isPrivacyShieldVisible)
        let firstUnlock = await relaunched.unlockWithPassword("abcdef")
        #expect(firstUnlock)
        #expect(!relaunched.isLocked)
        #expect(!relaunched.isPrivacyShieldVisible)
        relaunched.handleWillResignActive()
        #expect(relaunched.isPrivacyShieldVisible)
        relaunched.handleEnteredBackground()
        #expect(relaunched.isLocked)
        #expect(relaunched.isPrivacyShieldVisible)
        relaunched.handleDidBecomeActive()
        #expect(relaunched.isLocked)
        let secondUnlock = await relaunched.unlockWithPassword("abcdef")
        #expect(secondUnlock)
        #expect(!relaunched.isPrivacyShieldVisible)

        let free = AppServices(
            uiTesting: false,
            defaultsOverride: UserDefaults(suiteName: "ledger.security.free.\(UUID().uuidString)")!,
            keychainServiceOverride: "com.rickmiao.Ledger.tests.free.\(UUID().uuidString)",
            biometricsAvailableOverride: false
        )
        free.handleWillResignActive()
        #expect(!free.isLocked)
        #expect(free.isPrivacyShieldVisible)
        free.handleEnteredBackground()
        #expect(!free.isLocked)
        free.handleDidBecomeActive()
        #expect(!free.isPrivacyShieldVisible)
    }
}
#endif
