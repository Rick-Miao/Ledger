import SwiftUI
import LedgerCore

/// 安全与锁设置：启用/修改/关闭应用锁、生物识别开关、立即锁定、金额遮罩与安全边界说明。
///
/// - 所有状态直接读 `AppServices`（@Observable），操作后自动刷新；错误保留字段并展示中文原因。
/// - 密码至少 6 位、最多 64 位；启用/改密需二次确认输入；关闭锁需当前密码并二次确认。
/// - 明确说明：应用密码以 PBKDF2 派生后仅存本机 Keychain，**不是端到端加密**；忘记密码不能绕过。
struct SecuritySettingsView: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    @State private var didLoad = false
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var isWorking = false

    // 启用锁
    @State private var enablePassword = ""
    @State private var enableConfirm = ""
    @State private var enableBiometrics = false

    // 修改密码
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmNewPassword = ""

    // 关闭锁
    @State private var disablePassword = ""
    @State private var showDisableConfirm = false

    private var minimumLength: Int { AppServices.minimumPasswordLength }
    private var maximumLength: Int { AppServices.maximumPasswordLength }

    var body: some View {
        Form {
            if errorMessage != nil || successMessage != nil {
                Section {
                    if let errorMessage {
                        LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                            .accessibilityIdentifier("security.error")
                    }
                    if let successMessage {
                        SettingsNoticeBanner(message: successMessage, style: .success, onDismiss: { self.successMessage = nil })
                            .accessibilityIdentifier("security.success")
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if services.lockoutRemainingSeconds > 0 {
                Section {
                    SettingsNoticeBanner(
                        message: "密码尝试次数过多，请在 \(services.lockoutRemainingSeconds) 秒后重试。解锁与设置内验证共用同一限速。",
                        style: .warning
                    )
                    .accessibilityIdentifier("security.lockout")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            statusSection

            if services.isAppLockEnabled {
                biometricsSection
                lockNowSection
                changePasswordSection
                disableSection
            } else {
                enableSection
            }

            amountPrivacySection
            explanationSection
            eraseSection
        }
        .disabled(isWorking)
        .navigationTitle("安全与锁")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !didLoad else { return }
            enableBiometrics = services.canUseBiometrics
            didLoad = true
        }
        .confirmationDialog(
            "关闭应用锁？",
            isPresented: $showDisableConfirm,
            titleVisibility: .visible
        ) {
            Button("关闭应用锁", role: .destructive) {
                disableLock()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关闭后，打开 App 与敏感操作不再要求应用密码或生物识别；账本数据仍保存在本机/iCloud，不会被删除。当前密码验证通过后生效。")
        }
    }

    // MARK: - 状态

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: services.isAppLockEnabled ? "lock.fill" : "lock.open.fill")
                    .font(.title3)
                    .foregroundStyle(services.isAppLockEnabled ? Color.green : Color.secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(services.isAppLockEnabled ? "应用锁已启用" : "应用锁未启用")
                        .font(.body.weight(.semibold))
                    Text(services.isAppLockEnabled
                         ? "冷启动、回前台与敏感操作需要验证；验证失败时回退应用密码。"
                         : "启用后可为账本增加本地访问保护；金额遮罩可单独使用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("security.lockStatus")

            HStack {
                Label("应用锁", systemImage: "lock.shield")
                Spacer(minLength: 8)
                Text(services.isAppLockEnabled ? "已启用" : "未启用")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(services.isAppLockEnabled ? Color.green : Color.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("security.enabledValue")

            HStack {
                Label("生物识别", systemImage: "faceid")
                Spacer(minLength: 8)
                Text(biometricsStatusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("security.biometricsValue")

            HStack {
                Label("当前锁状态", systemImage: services.isLocked ? "lock.fill" : "lock.open")
                Spacer(minLength: 8)
                Text(services.isLocked ? "已锁定" : "已解锁")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("security.currentLockState")
        } header: {
            Text("当前状态")
        } footer: {
            Text("应用锁默认不启用，由你主动选择。生物识别不可用、取消或验证失败时始终保留应用密码回退；所选生物识别资料由系统管理，App 不读取、不存储、不上传。")
        }
    }

    private var biometricsStatusText: String {
        if services.isAppLockEnabled {
            if services.canUseBiometrics {
                return services.isBiometricsEnabled ? "\(services.biometricName) 已启用" : "\(services.biometricName) 未启用"
            }
            return "此设备不可用"
        }
        return services.canUseBiometrics ? "\(services.biometricName) 可用（启用锁后可开启）" : "此设备不可用"
    }

    // MARK: - 启用应用锁

    private var enableSection: some View {
        Section {
            SecureField("设置应用密码（至少 \(minimumLength) 位）", text: $enablePassword)
                .textContentType(.newPassword)
                .accessibilityIdentifier("security.enable.newPassword")

            SecureField("再次输入应用密码", text: $enableConfirm)
                .textContentType(.newPassword)
                .accessibilityIdentifier("security.enable.confirmPassword")

            if services.canUseBiometrics {
                Toggle(isOn: $enableBiometrics) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同时启用\(services.biometricName)")
                        Text("取消或失败时仍可使用应用密码")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("security.enable.biometrics")
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "faceid")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("此设备未检测到可用的面容/触控 ID；启用后将使用应用密码解锁。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                enableLock()
            } label: {
                HStack(spacing: 8) {
                    Label("启用应用锁", systemImage: "lock.fill")
                        .font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    if isWorking { ProgressView() }
                }
            }
            .disabled(isWorking || !didLoad)
            .accessibilityIdentifier("security.enable.submit")
        } header: {
            Text("启用应用锁")
        } footer: {
            Text("密码至少 \(minimumLength) 位、最多 \(maximumLength) 位；两次输入必须一致。启用后立即生效：下次冷启动、回前台或未解锁时，根视图在验证前不会构建账目内容。保存失败时输入会保留，可修改后重试。")
        }
    }

    private func enableLock() {
        guard !isWorking else { return }
        errorMessage = nil
        successMessage = nil
        let password = enablePassword
        let confirmation = enableConfirm
        if password.isEmpty {
            errorMessage = "请输入应用密码"
            return
        }
        guard password.count >= minimumLength else {
            errorMessage = "应用密码至少需要 \(minimumLength) 位"
            return
        }
        guard password.count <= maximumLength else {
            errorMessage = "应用密码不能超过 \(maximumLength) 位"
            return
        }
        guard password == confirmation else {
            errorMessage = "两次输入的应用密码不一致，请重新确认"
            return
        }
        isWorking = true
        let useBiometrics = enableBiometrics && services.canUseBiometrics
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await services.enableAppLock(password: password, useBiometrics: useBiometrics)
                enablePassword = ""
                enableConfirm = ""
                errorMessage = nil
                successMessage = useBiometrics
                    ? "应用锁已启用，并已开启\(services.biometricName)解锁；验证失败时可使用应用密码。"
                    : "应用锁已启用；下次冷启动或回前台需要输入应用密码解锁。"
            } catch {
                // 保留两次输入，不清空字段。
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 生物识别（已启用锁）

    private var biometricsSection: some View {
        Section {
            if services.canUseBiometrics {
                Toggle(isOn: biometricsBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("使用\(services.biometricName)解锁")
                        Text(services.isBiometricsEnabled ? "解锁与敏感授权时优先尝试\(services.biometricName)，失败回退应用密码" : "当前仅使用应用密码解锁")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(isWorking)
                .accessibilityIdentifier("security.biometricsToggle")
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "faceid")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("此设备当前不可用面容/触控 ID（未设置或设备不支持）。将继续使用应用密码解锁；系统可用后可回到此页开启。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("security.biometricsUnavailable")
            }
        } header: {
            Text("生物识别")
        } footer: {
            Text("切换会调用 AppServices.setBiometricsEnabled，并持久化到本机偏好。生物识别仅作为应用密码之上的便捷验证；取消、失败或锁定后始终回退应用密码，不会绕过应用锁。")
        }
    }

    private var biometricsBinding: Binding<Bool> {
        Binding(
            get: { services.isBiometricsEnabled },
            set: { newValue in
                guard !isWorking, newValue != services.isBiometricsEnabled else { return }
                errorMessage = nil
                successMessage = nil
                isWorking = true
                Task { @MainActor in
                    defer { isWorking = false }
                    do {
                        try await services.setBiometricsEnabled(newValue)
                        successMessage = newValue
                            ? "已启用\(services.biometricName)解锁；验证失败或取消时仍可使用应用密码。"
                            : "已关闭\(services.biometricName)解锁；将继续使用应用密码。"
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        )
    }

    // MARK: - 立即锁定

    private var lockNowSection: some View {
        Section {
            Button {
                lockNow()
            } label: {
                Label("立即锁定", systemImage: "lock.fill")
                    .font(.body.weight(.semibold))
            }
            .disabled(isWorking)
            .accessibilityIdentifier("security.lockNow")
        } footer: {
            Text("立即锁定后会进入锁屏并关闭设置；需要\(services.canUseBiometrics && services.isBiometricsEnabled ? services.biometricName + "或" : "")应用密码解锁后才能继续查看账目内容。")
        }
    }

    private func lockNow() {
        guard services.isAppLockEnabled else { return }
        errorMessage = nil
        successMessage = nil
        // 先收起设置 sheet（若 root 使用 router.isSettingsPresented 绑定），再进入锁定；
        // 即使 root 用自有 sheet 状态，isLocked 变化也会让 root 切换到锁屏。
        router.isSettingsPresented = false
        services.lockNow()
    }

    // MARK: - 修改密码

    private var changePasswordSection: some View {
        Section {
            SecureField("当前应用密码", text: $currentPassword)
                .textContentType(.password)
                .accessibilityIdentifier("security.change.currentPassword")

            SecureField("新应用密码（至少 \(minimumLength) 位）", text: $newPassword)
                .textContentType(.newPassword)
                .accessibilityIdentifier("security.change.newPassword")

            SecureField("再次输入新应用密码", text: $confirmNewPassword)
                .textContentType(.newPassword)
                .accessibilityIdentifier("security.change.confirmPassword")

            Button {
                changePassword()
            } label: {
                HStack(spacing: 8) {
                    Label("修改应用密码", systemImage: "key.fill")
                    Spacer(minLength: 8)
                    if isWorking { ProgressView() }
                }
            }
            .disabled(isWorking)
            .accessibilityIdentifier("security.change.submit")
        } header: {
            Text("修改应用密码")
        } footer: {
            Text("修改密码需要先验证当前密码（错误会受同一限速约束），再写入新的 PBKDF2 校验记录。成功后当前密码失效；失败时三个输入框均会保留。修改密码不会改变生物识别开关，也不会重新加密账本数据。")
        }
    }

    private func changePassword() {
        guard !isWorking else { return }
        errorMessage = nil
        successMessage = nil
        guard !currentPassword.isEmpty else {
            errorMessage = "请输入当前应用密码"
            return
        }
        guard newPassword.count >= minimumLength else {
            errorMessage = "新应用密码至少需要 \(minimumLength) 位"
            return
        }
        guard newPassword.count <= maximumLength else {
            errorMessage = "新应用密码不能超过 \(maximumLength) 位"
            return
        }
        guard newPassword == confirmNewPassword else {
            errorMessage = "两次输入的新应用密码不一致，请重新确认"
            return
        }
        isWorking = true
        let current = currentPassword
        let updated = newPassword
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await services.changeAppPassword(currentPassword: current, newPassword: updated)
                currentPassword = ""
                newPassword = ""
                confirmNewPassword = ""
                errorMessage = nil
                successMessage = "应用密码已修改；下次解锁请使用新密码。"
            } catch {
                // 保留全部字段，用户可修正当前密码或新密码后重试。
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 关闭应用锁

    private var disableSection: some View {
        Section {
            SecureField("输入当前应用密码以确认", text: $disablePassword)
                .textContentType(.password)
                .accessibilityIdentifier("security.disable.password")

            Button(role: .destructive) {
                requestDisable()
            } label: {
                Label("关闭应用锁…", systemImage: "lock.open.fill")
            }
            .disabled(isWorking)
            .accessibilityIdentifier("security.disable.submit")
        } header: {
            Text("关闭应用锁")
        } footer: {
            Text("关闭应用锁需要验证当前密码并二次确认。关闭后不再要求密码/生物识别，但账本数据、iCloud 同步与备份都不会被删除；可随时重新启用（重新启用后需设置新密码）。")
        }
    }

    private func requestDisable() {
        errorMessage = nil
        successMessage = nil
        guard !disablePassword.isEmpty else {
            errorMessage = "请输入当前应用密码后再关闭应用锁"
            return
        }
        showDisableConfirm = true
    }

    private func disableLock() {
        guard !isWorking else { return }
        errorMessage = nil
        successMessage = nil
        let current = disablePassword
        if current.isEmpty {
            errorMessage = "请输入当前应用密码后再关闭应用锁"
            return
        }
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await services.disableAppLock(currentPassword: current)
                disablePassword = ""
                errorMessage = nil
                successMessage = "应用锁已关闭；再次打开 App 不再要求密码或生物识别。"
            } catch {
                // 保留密码输入与确认结果，便于修正后重试。
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 金额遮罩

    private var amountPrivacySection: some View {
        Section {
            HStack {
                Label("金额遮罩", systemImage: services.isAmountHidden ? "eye.slash.fill" : "eye.fill")
                Spacer(minLength: 8)
                Text(services.isAmountHidden ? "已隐藏" : "显示中")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(services.isAmountHidden ? Color.orange : Color.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("security.amountMaskStatus")

            Button {
                toggleAmountMask()
            } label: {
                HStack(spacing: 8) {
                    Label(services.isAmountHidden ? "解除金额遮罩" : "隐藏全部金额", systemImage: services.isAmountHidden ? "eye.fill" : "eye.slash.fill")
                    Spacer(minLength: 8)
                    if isWorking { ProgressView() }
                }
            }
            .disabled(isWorking)
            .accessibilityIdentifier("security.amountMaskToggle")
        } header: {
            Text("金额隐私遮罩")
        } footer: {
            Text(services.isAmountHidden
                 ? "当前所有金额（含总览、账单、统计、图表、Widget 与导出入口）均被遮盖。解除遮罩在启用应用锁时需要验证；未启用锁时也必须由你主动确认。"
                 : "隐藏后，总览、账户、账单、统计、图表与小组件金额一并遮盖；解除时在启用应用锁的情况下需要验证。导出仍须单独主动授权确认，锁屏状态禁止导出。")
        }
    }

    private func toggleAmountMask() {
        guard !isWorking else { return }
        errorMessage = nil
        successMessage = nil
        if services.isAmountHidden {
            isWorking = true
            Task { @MainActor in
                defer { isWorking = false }
                let revealed = await services.revealAmounts()
                if revealed {
                    successMessage = "金额遮罩已解除；现在显示金额。"
                } else {
                    errorMessage = "未能解除金额遮罩（验证取消或失败）；金额仍保持隐藏。"
                }
            }
        } else {
            services.hideAmounts()
            successMessage = "金额遮罩已开启；所有页面与小组件金额将隐藏。"
        }
    }

    // MARK: - 说明

    private var explanationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                securityNote(
                    icon: "key.horizontal.fill",
                    title: "密码如何保存",
                    text: "应用密码使用随机 32 字节盐 + PBKDF2-HMAC-SHA256（迭代次数版本化）派生校验值，仅保存在本机 Keychain（解锁后可访问，不参与 iCloud Keychain 同步）；不保存明文、不写入日志、不上传云端、不包含在 JSON 备份中。"
                )
                securityNote(
                    icon: "exclamationmark.shield.fill",
                    title: "不是端到端加密",
                    text: "应用锁与金额遮罩是本地访问保护，不等同于端到端加密。拥有设备解锁权限、备份文件或 iCloud 账户访问权的人仍可能读到账本数据；高敏感数据请自行保管设备与导出的文件。"
                )
                securityNote(
                    icon: "questionmark.key.filled",
                    title: "忘记密码怎么办",
                    text: "忘记应用密码无法绕过保护直接读取账本。若系统提供设备所有者验证（设备密码 / 系统生物识别），可在锁屏通过系统验证重置应用密码；否则只能保留数据等待解锁，或在明确确认后清除全部数据。App 不提供找回密码的后门。"
                )
                securityNote(
                    icon: "timer",
                    title: "错误次数限速",
                    text: "连续输错密码会逐步延长等待时间（最长 5 分钟）；解锁、设置内验证与敏感操作授权共用同一限速。等待期间请勿反复尝试。"
                )
            }
            .padding(.vertical, 4)
        } header: {
            Text("安全边界")
        }
    }

    private func securityNote(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 全量删除入口

    private var eraseSection: some View {
        Section {
            NavigationLink {
                DeleteAllDataView()
            } label: {
                SettingsRowLabel(
                    title: "删除全部数据…",
                    systemImage: "trash.fill",
                    tint: .red,
                    subtitle: "忘记密码无法解锁时的最后选择；不可撤销",
                    destructive: true
                )
            }
            .accessibilityIdentifier("security.deleteAllLink")
        } footer: {
            Text("全量删除需再次验证身份并输入确认短语；会清空本地账本、应用管理的备份与缓存，并以新空 generation 隔离旧数据。云端删除由 CloudKit 异步传播，未确认前不会宣称所有设备已清除；外部导出副本需你自行删除。")
        }
    }
}
