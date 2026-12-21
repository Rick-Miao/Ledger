import Foundation
import Observation
import SwiftUI
import LocalAuthentication
import LedgerCore

/// App 级横切状态：金额隐私遮罩、应用锁、授权提示与后台遮盖。
///
/// - 密码校验记录仅保存在 Keychain（PBKDF2-HMAC-SHA256 + 32 字节随机盐），不存明文、不上云。
/// - 生物识别可选；取消/失败/不可用时始终回退到独立 App 密码。
/// - 退出/失活立即进入遮盖；冷启动时 `isLocked` 为 true，根视图在解锁前不构建账目内容。
@MainActor
@Observable
final class AppServices {
    // MARK: Observable state

    private(set) var isAmountHidden = false
    private(set) var isAppLockEnabled = false
    private(set) var isLocked = false
    private(set) var isPrivacyShieldVisible = false
    private(set) var canUseBiometrics = false
    private(set) var biometricName = "面容 ID"
    private(set) var isBiometricsEnabled = false
    private(set) var lockoutUntil: Date?
    private(set) var lockoutRemainingSeconds = 0

    /// 最近一次解锁/验证失败原因（锁屏与授权表单展示）。
    var lastAuthMessage: String?

    /// 系统授权弹窗：根视图监听这些属性并呈现统一密码表单。
    private(set) var isPasswordPromptPresented = false
    private(set) var passwordPromptReason = ""
    var passwordPromptError: String?
    private(set) var isPasswordPromptSubmitting = false

    // MARK: Non-observed infrastructure

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored let isUITesting: Bool
    @ObservationIgnored private let uiTestSuiteName: String?
    @ObservationIgnored private let amountHiddenKey = "ledger.amountsHidden"
    @ObservationIgnored private let biometricsEnabledKey = "ledger.lock.biometricsEnabled"
    @ObservationIgnored private let failedAttemptsKey = "ledger.lock.failedAttempts"
    @ObservationIgnored private let lockoutUntilKey = "ledger.lock.lockoutUntil"
    @ObservationIgnored private let appGroupID = "group.com.rickmiao.Ledger"
    @ObservationIgnored private let passwordAccount = "app-lock.password.v1"
    @ObservationIgnored private var failedAttempts = 0
    @ObservationIgnored private var authContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var lockoutTask: Task<Void, Never>?

    static let minimumPasswordLength = 6
    static let maximumPasswordLength = 64
    static let maxAttemptsBeforeLockout = 5

    // MARK: Init

    /// 默认参数供 App 正常使用；测试可注入独立 UserDefaults/Keychain service 与生物识别可用性，
    /// 避免触碰真实用户凭据或依赖系统弹窗。
    init(
        uiTesting overrideUITesting: Bool? = nil,
        defaultsOverride: UserDefaults? = nil,
        keychainServiceOverride: String? = nil,
        biometricsAvailableOverride: Bool? = nil
    ) {
        let args = ProcessInfo.processInfo.arguments
        let uiTesting = overrideUITesting ?? args.contains("--ui-testing")
        self.isUITesting = uiTesting
        let suiteName: String? = uiTesting ? "ledger.ui.tests.defaults" : nil
        self.uiTestSuiteName = suiteName
        if let defaultsOverride {
            self.defaults = defaultsOverride
        } else if let suiteName, let suiteDefaults = UserDefaults(suiteName: suiteName) {
            self.defaults = suiteDefaults
        } else {
            self.defaults = .standard
        }
        self.keychain = KeychainStore(service: keychainServiceOverride ?? (uiTesting ? "com.rickmiao.Ledger.tests.security" : "com.rickmiao.Ledger.security"))

        if uiTesting, overrideUITesting == nil, args.contains("--ui-testing-reset") {
            try? keychain.deleteAll()
            if let suiteName { defaults.removePersistentDomain(forName: suiteName) }
        }

        self.isAmountHidden = defaults.bool(forKey: amountHiddenKey)

        if let biometricsAvailableOverride {
            self.canUseBiometrics = biometricsAvailableOverride
            self.biometricName = "面容 ID"
            self.isBiometricsEnabled = defaults.bool(forKey: biometricsEnabledKey) && biometricsAvailableOverride
        } else if uiTesting {
            // UI 测试中禁用真实生物识别系统弹窗，确保密码回退路径可稳定自动化。
            self.canUseBiometrics = false
            self.biometricName = "面容 ID"
            self.isBiometricsEnabled = false
        } else {
            let context = LAContext()
            var error: NSError?
            let canUse = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            self.canUseBiometrics = canUse
            switch context.biometryType {
            case .faceID: self.biometricName = "面容 ID"
            case .touchID: self.biometricName = "触控 ID"
            case .opticID: self.biometricName = "视控 ID"
            default: self.biometricName = "生物识别"
            }
            self.isBiometricsEnabled = defaults.bool(forKey: biometricsEnabledKey) && canUse
        }

        self.failedAttempts = defaults.integer(forKey: failedAttemptsKey)
        if let interval = defaults.object(forKey: lockoutUntilKey) as? TimeInterval {
            let date = Date(timeIntervalSince1970: interval)
            if date > Date() {
                self.lockoutUntil = date
                self.lockoutRemainingSeconds = Self.remainingSeconds(until: date)
                startLockoutCountdown()
            } else {
                defaults.removeObject(forKey: lockoutUntilKey)
            }
        }

        if loadPasswordRecord() != nil {
            self.isAppLockEnabled = true
            self.isLocked = true
            self.isPrivacyShieldVisible = true
        }
        syncSharedPrivacyState()
    }

    // MARK: Amount privacy

    func hideAmounts() {
        setAmountsHidden(true)
    }

    /// 请求解除金额遮罩。启用应用锁时必须通过生物识别或应用密码授权；
    /// 授权表单由根视图统一呈现，调用方只需 await 结果。
    @discardableResult
    func revealAmounts() async -> Bool {
        guard isAmountHidden else { return true }
        if isAppLockEnabled {
            guard await authorize(reason: "显示被隐藏的金额") else { return false }
        }
        setAmountsHidden(false)
        return true
    }

    func toggleAmountVisibility() async {
        if isAmountHidden {
            _ = await revealAmounts()
        } else {
            hideAmounts()
        }
    }

    private func setAmountsHidden(_ hidden: Bool) {
        isAmountHidden = hidden
        defaults.set(hidden, forKey: amountHiddenKey)
        syncSharedPrivacyState()
    }

    /// 将 Widget 必须遵守的即时隐私状态写入 App Group（不含账务数据）。
    private func syncSharedPrivacyState() {
        guard let group = UserDefaults(suiteName: appGroupID) else { return }
        group.set(isAmountHidden, forKey: amountHiddenKey)
        group.set(isLocked, forKey: "ledger.lock.isLocked")
        group.set(isAppLockEnabled, forKey: "ledger.lock.enabled")
        group.set(Date().timeIntervalSince1970, forKey: "ledger.privacy.updatedAt")
    }

    // MARK: Scene lifecycle

    /// 失活（应用切换器抓取/系统弹窗/控制中心）：立即显示不透明隐私遮盖，防止切换器快照泄露。
    /// 暂不锁定，避免 Face ID/通知授权等系统弹窗导致误锁；真正进入后台时再锁定。
    func handleWillResignActive() {
        isPrivacyShieldVisible = true
        syncSharedPrivacyState()
    }

    /// 进入后台：遮盖并锁定（启用应用锁时）；回到前台必须先解锁才重建账目内容。
    func handleEnteredBackground() {
        isPrivacyShieldVisible = true
        if isAppLockEnabled { isLocked = true }
        syncSharedPrivacyState()
    }

    func handleDidBecomeActive() {
        if isLocked {
            isPrivacyShieldVisible = true
        } else {
            isPrivacyShieldVisible = false
        }
    }

    func setPrivacyShieldVisible(_ visible: Bool) {
        isPrivacyShieldVisible = visible
    }

    /// 设置中的“立即锁定”。
    func lockNow() {
        guard isAppLockEnabled else { return }
        isLocked = true
        isPrivacyShieldVisible = true
        syncSharedPrivacyState()
    }

    // MARK: Lock setup / change

    func enableAppLockForOnboarding(password: String) async throws {
        try await enableAppLock(password: password, useBiometrics: canUseBiometrics)
    }

    /// 启用应用锁并保存 PBKDF2 记录到 Keychain。未启用状态下不需要再次验证现有授权。
    func enableAppLock(password: String, useBiometrics: Bool) async throws {
        guard !isAppLockEnabled else {
            throw NSError(domain: "Ledger.Security", code: 2, userInfo: [NSLocalizedDescriptionKey: "应用锁已经启用"])
        }
        let record = try await makePasswordRecord(password: password)
        try savePasswordRecord(record)
        isAppLockEnabled = true
        isLocked = false
        isPrivacyShieldVisible = false
        isBiometricsEnabled = useBiometrics && canUseBiometrics
        defaults.set(isBiometricsEnabled, forKey: biometricsEnabledKey)
        resetFailedAttempts()
        lastAuthMessage = nil
        syncSharedPrivacyState()
    }

    /// 关闭应用锁必须验证当前应用密码。
    func disableAppLock(currentPassword: String) async throws {
        guard isAppLockEnabled else { return }
        let result = await verifyPassword(currentPassword)
        guard result.success else {
            throw NSError(domain: "Ledger.Security", code: 3, userInfo: [NSLocalizedDescriptionKey: result.message ?? "当前密码不正确"])
        }
        try keychain.delete(account: passwordAccount)
        isAppLockEnabled = false
        isLocked = false
        isPrivacyShieldVisible = false
        isBiometricsEnabled = false
        defaults.set(false, forKey: biometricsEnabledKey)
        resetFailedAttempts()
        lastAuthMessage = nil
        syncSharedPrivacyState()
    }

    /// 修改应用密码必须验证当前密码。
    func changeAppPassword(currentPassword: String, newPassword: String) async throws {
        guard isAppLockEnabled else {
            throw NSError(domain: "Ledger.Security", code: 4, userInfo: [NSLocalizedDescriptionKey: "应用锁尚未启用"])
        }
        let result = await verifyPassword(currentPassword)
        guard result.success else {
            throw NSError(domain: "Ledger.Security", code: 5, userInfo: [NSLocalizedDescriptionKey: result.message ?? "当前密码不正确"])
        }
        let record = try await makePasswordRecord(password: newPassword)
        try savePasswordRecord(record)
        resetFailedAttempts()
        lastAuthMessage = nil
    }

    func setBiometricsEnabled(_ enabled: Bool) async throws {
        guard isAppLockEnabled else {
            throw NSError(domain: "Ledger.Security", code: 6, userInfo: [NSLocalizedDescriptionKey: "请先启用应用锁"])
        }
        if enabled && !canUseBiometrics {
            throw NSError(domain: "Ledger.Security", code: 7, userInfo: [NSLocalizedDescriptionKey: "此设备未启用可用的生物识别，请使用应用密码"])
        }
        isBiometricsEnabled = enabled
        defaults.set(enabled, forKey: biometricsEnabledKey)
    }

    /// 全量删除后的安全清理：移除 Keychain 应用密码记录、关闭锁与生物识别、清零限速并同步共享隐私状态。
    /// 供 DeleteAllDataView 的 platformCleanup 调用；不触碰账本数据本身。
    func clearAppLockAfterErase() {
        try? keychain.delete(account: passwordAccount)
        isAppLockEnabled = false
        isLocked = false
        isPrivacyShieldVisible = false
        isBiometricsEnabled = false
        defaults.set(false, forKey: biometricsEnabledKey)
        resetFailedAttempts()
        lastAuthMessage = nil
        if isPasswordPromptPresented {
            isPasswordPromptPresented = false
            isPasswordPromptSubmitting = false
            passwordPromptError = nil
            passwordPromptReason = ""
            resumeAuthorization(false)
        }
        syncSharedPrivacyState()
    }

    /// 忘记密码：明确告知后，通过系统设备所有者验证（设备密码/系统生物识别）授权重设应用密码。
    /// 若系统未配置任何验证凭据，则抛出错误；不会绕过保护直接显示账本。
    func recoverAppLockUsingSystemAuthentication(newPassword: String) async throws {
        guard isAppLockEnabled else { return }
        guard canUseSystemAuthentication() else {
            throw NSError(domain: "Ledger.Security", code: 8, userInfo: [NSLocalizedDescriptionKey: "此设备未设置系统验证凭据，无法通过系统验证重置。你只能保留数据等待解锁，或明确确认后清除全部数据。"])
        }
        let record = try await makePasswordRecord(password: newPassword)
        let context = LAContext()
        let reason = "系统验证通过后，将重设 Ledger 的应用密码并解锁"
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else {
                throw NSError(domain: "Ledger.Security", code: 9, userInfo: [NSLocalizedDescriptionKey: "系统验证未通过"])
            }
        } catch let error as NSError {
            if error.domain == LAError.errorDomain, error.code == LAError.userCancel.rawValue || error.code == LAError.systemCancel.rawValue || error.code == LAError.appCancel.rawValue {
                throw NSError(domain: "Ledger.Security", code: 9, userInfo: [NSLocalizedDescriptionKey: "已取消系统验证，应用密码未更改"])
            }
            throw NSError(domain: "Ledger.Security", code: 9, userInfo: [NSLocalizedDescriptionKey: "系统验证不可用或未通过：\(error.localizedDescription)"])
        }
        try savePasswordRecord(record)
        resetFailedAttempts()
        completeUnlock()
    }

    func canUseSystemAuthentication() -> Bool {
        if isUITesting { return false }
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    // MARK: Unlock / authorization

    /// 冷启动锁屏/回前台解锁。失败会设置 `lastAuthMessage`，表单输入由调用方保留。
    @discardableResult
    func unlockWithPassword(_ password: String) async -> Bool {
        guard isAppLockEnabled else {
            completeUnlock()
            return true
        }
        let result = await verifyPassword(password)
        if result.success {
            completeUnlock()
            return true
        }
        lastAuthMessage = result.message
        return false
    }

    /// 生物识别解锁；失败/不可用时返回 false 并保留密码回退。
    @discardableResult
    func unlockWithBiometrics() async -> Bool {
        guard isAppLockEnabled else {
            completeUnlock()
            return true
        }
        guard isBiometricsEnabled && canUseBiometrics else {
            lastAuthMessage = "请使用应用密码解锁"
            return false
        }
        let ok = await evaluateBiometrics(reason: "解锁 Ledger")
        if ok {
            completeUnlock()
            return true
        }
        lastAuthMessage = "\(biometricName)验证未完成，请使用应用密码解锁"
        return false
    }

    /// 敏感操作的统一授权：未启用锁时直接允许；否则先尝试已启用生物识别，再回退到应用密码表单。
    func authorize(reason: String) async -> Bool {
        guard isAppLockEnabled else { return true }
        guard !isLocked else { return false }
        if isBiometricsEnabled && canUseBiometrics {
            if await evaluateBiometrics(reason: reason) { return true }
        }
        return await presentPasswordPrompt(reason: reason)
    }

    /// 仅验证当前密码（不改变锁状态）；用于设置内操作。失败的限速与提示与解锁一致。
    func verifyCurrentPassword(_ password: String) async -> Bool {
        let result = await verifyPassword(password)
        if !result.success { lastAuthMessage = result.message }
        return result.success
    }

    func submitPasswordPrompt(_ password: String) async {
        guard isPasswordPromptPresented, !isPasswordPromptSubmitting else { return }
        isPasswordPromptSubmitting = true
        let result = await verifyPassword(password)
        isPasswordPromptSubmitting = false
        if result.success {
            passwordPromptError = nil
            lastAuthMessage = nil
            isPasswordPromptPresented = false
            resumeAuthorization(true)
        } else {
            passwordPromptError = result.message ?? "密码不正确"
            lastAuthMessage = result.message
        }
    }

    func cancelAuthorization() {
        guard isPasswordPromptPresented else { return }
        isPasswordPromptPresented = false
        isPasswordPromptSubmitting = false
        passwordPromptError = nil
        passwordPromptReason = ""
        resumeAuthorization(false)
    }

    private func presentPasswordPrompt(reason: String) async -> Bool {
        if authContinuation != nil {
            resumeAuthorization(false)
        }
        passwordPromptReason = reason
        passwordPromptError = nil
        isPasswordPromptPresented = true
        return await withCheckedContinuation { continuation in
            authContinuation = continuation
        }
    }

    private func resumeAuthorization(_ value: Bool) {
        let continuation = authContinuation
        authContinuation = nil
        continuation?.resume(returning: value)
    }

    private func completeUnlock() {
        isLocked = false
        isPrivacyShieldVisible = false
        lastAuthMessage = nil
        resetFailedAttempts()
        syncSharedPrivacyState()
    }

    // MARK: Password verification & rate limiting

    private func makePasswordRecord(password: String) async throws -> StoredPasswordRecord {
        try PasswordHasher.validatePassword(password)
        return try await Task.detached(priority: .userInitiated) {
            try PasswordHasher.makeRecord(password: password)
        }.value
    }

    private func loadPasswordRecord() -> StoredPasswordRecord? {
        guard let data = try? keychain.load(account: passwordAccount) else { return nil }
        return try? JSONDecoder().decode(StoredPasswordRecord.self, from: data)
    }

    private func savePasswordRecord(_ record: StoredPasswordRecord) throws {
        let data = try JSONEncoder().encode(record)
        try keychain.save(data, account: passwordAccount)
    }

    private func verifyPassword(_ password: String) async -> (success: Bool, message: String?) {
        refreshLockoutState()
        if let until = lockoutUntil, until > Date() {
            let remaining = Self.remainingSeconds(until: until)
            lockoutRemainingSeconds = remaining
            return (false, "尝试次数过多，请在 \(remaining) 秒后重试")
        }
        guard let record = loadPasswordRecord() else {
            return (false, "应用密码校验信息不可用；请重试或确认是否已启用应用锁")
        }
        let verified = await Task.detached(priority: .userInitiated) {
            PasswordHasher.verify(password: password, record: record)
        }.value
        if verified {
            resetFailedAttempts()
            return (true, nil)
        }
        let message = registerFailedAttempt()
        return (false, message)
    }

    private func registerFailedAttempt() -> String {
        failedAttempts += 1
        defaults.set(failedAttempts, forKey: failedAttemptsKey)
        if failedAttempts >= Self.maxAttemptsBeforeLockout {
            let exponent = min(failedAttempts - Self.maxAttemptsBeforeLockout, 4)
            let delay = min(300, 30 * (1 << exponent))
            let until = Date().addingTimeInterval(TimeInterval(delay))
            lockoutUntil = until
            lockoutRemainingSeconds = delay
            defaults.set(until.timeIntervalSince1970, forKey: lockoutUntilKey)
            startLockoutCountdown()
            return "连续错误次数过多，请在 \(delay) 秒后重试"
        }
        return "密码错误，还可尝试 \(Self.maxAttemptsBeforeLockout - failedAttempts) 次"
    }

    private func resetFailedAttempts() {
        failedAttempts = 0
        lockoutUntil = nil
        lockoutRemainingSeconds = 0
        defaults.removeObject(forKey: failedAttemptsKey)
        defaults.removeObject(forKey: lockoutUntilKey)
        lockoutTask?.cancel()
        lockoutTask = nil
    }

    private func refreshLockoutState() {
        guard let until = lockoutUntil else {
            lockoutRemainingSeconds = 0
            return
        }
        if until > Date() {
            lockoutRemainingSeconds = Self.remainingSeconds(until: until)
        } else {
            lockoutUntil = nil
            lockoutRemainingSeconds = 0
            defaults.removeObject(forKey: lockoutUntilKey)
        }
    }

    private static func remainingSeconds(until date: Date) -> Int {
        max(0, Int(ceil(date.timeIntervalSinceNow)))
    }

    private func startLockoutCountdown() {
        lockoutTask?.cancel()
        lockoutTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.refreshLockoutState()
                if self.lockoutUntil == nil { break }
            }
        }
    }

    private func evaluateBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        } catch {
            return false
        }
    }
}
