import SwiftUI

/// 冷启动/回前台锁定页。解锁前根视图不构建任何账目页面；此处也不显示余额、交易或账户信息。
struct LockScreenView: View {
    @Environment(AppServices.self) private var services
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var didTryBiometrics = false
    @State private var showRecovery = false
    @FocusState private var passwordFocused: Bool
    var onRequestEraseAll: (() -> Void)? = nil

    private var isLockedOut: Bool { services.lockoutRemainingSeconds > 0 }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 48)
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 92, height: 92)
                        Image(systemName: "lock.fill")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(.tint)
                    }
                    .accessibilityHidden(true)
                    VStack(spacing: 6) {
                        Text("Ledger 已锁定")
                            .font(.title2.bold())
                        Text("验证身份后即可查看你的本地账本")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    VStack(spacing: 12) {
                        SecureField("应用密码", text: $password)
                            .textContentType(.password)
                            .privacySensitive()
                            .textFieldStyle(.roundedBorder)
                            .focused($passwordFocused)
                            .submitLabel(.go)
                            .onSubmit { submitPassword() }
                            .disabled(isLockedOut || isSubmitting)
                            .accessibilityIdentifier("lock.password")

                        Button {
                            submitPassword()
                        } label: {
                            HStack {
                                if isSubmitting { ProgressView().tint(.white) }
                                Text("解锁")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(password.isEmpty || isLockedOut || isSubmitting)
                        .accessibilityIdentifier("lock.unlock")

                        if services.isBiometricsEnabled && services.canUseBiometrics {
                            Button {
                                Task { await tryBiometrics() }
                            } label: {
                                Label("使用\(services.biometricName)解锁", systemImage: services.biometricName == "触控 ID" ? "touchid" : "faceid")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSubmitting)
                            .accessibilityIdentifier("lock.biometrics")
                        }

                        if isLockedOut {
                            Text("尝试次数过多，请在 \(services.lockoutRemainingSeconds) 秒后重试")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("lock.lockout")
                        } else if let message = services.lastAuthMessage, !message.isEmpty {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .accessibilityIdentifier("lock.error")
                        }

                        Button("忘记密码？") { showRecovery = true }
                            .font(.footnote)
                            .padding(.top, 4)
                            .accessibilityIdentifier("lock.forgot")
                    }
                    .frame(maxWidth: 360)
                    .padding(.horizontal, 24)
                    Spacer(minLength: 32)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .task {
            guard !didTryBiometrics else { return }
            didTryBiometrics = true
            if services.isBiometricsEnabled && services.canUseBiometrics {
                await tryBiometrics()
            } else {
                passwordFocused = true
            }
        }
        .sheet(isPresented: $showRecovery) {
            RecoverySheet(onRequestEraseAll: onRequestEraseAll)
                .environment(services)
        }
    }

    private func submitPassword() {
        guard !password.isEmpty, !isLockedOut, !isSubmitting else { return }
        isSubmitting = true
        let candidate = password
        Task {
            _ = await services.unlockWithPassword(candidate)
            isSubmitting = false
            if services.isLocked { passwordFocused = true }
        }
    }

    private func tryBiometrics() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        _ = await services.unlockWithBiometrics()
        isSubmitting = false
        if services.isLocked { passwordFocused = true }
    }
}

private struct RecoverySheet: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    var onRequestEraseAll: (() -> Void)? = nil
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var canSystemRecover: Bool { services.canUseSystemAuthentication() }

    var body: some View {
        NavigationStack {
            Form {
                Section("关于应用密码") {
                    Text("应用密码只保存在本机 Keychain，无法通过客服或 iCloud 找回。忘记密码不会自动解除保护，也不会泄露账目。")
                        .font(.subheadline)
                    Text("你仍可保留数据等待想起密码；若设备已设置系统验证凭据，可先通过系统验证，再重设应用密码并解锁。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if canSystemRecover {
                    Section("通过系统验证重设") {
                        SecureField("新应用密码（至少 6 位）", text: $newPassword)
                            .textContentType(.newPassword)
                            .privacySensitive()
                            .accessibilityIdentifier("recovery.newPassword")
                        SecureField("再次输入新密码", text: $confirmPassword)
                            .textContentType(.newPassword)
                            .privacySensitive()
                            .accessibilityIdentifier("recovery.confirmPassword")
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        Button {
                            resetWithSystemAuth()
                        } label: {
                            HStack {
                                if isWorking { ProgressView() }
                                Text("验证系统身份并重设密码")
                            }
                        }
                        .disabled(isWorking || newPassword.count < AppServices.minimumPasswordLength || newPassword != confirmPassword)
                        .accessibilityIdentifier("recovery.reset")
                        Text("需要设备密码或系统生物识别。验证失败不会修改应用密码。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("系统验证不可用") {
                        Text("此设备未设置可用的系统验证凭据，无法通过系统验证重设应用密码。你可以保留数据等待解锁；若确实无法找回，只能明确确认后清除全部数据。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let onRequestEraseAll {
                    Section("无法找回时") {
                        Button(role: .destructive) {
                            dismiss()
                            onRequestEraseAll()
                        } label: {
                            Label("清除全部数据…", systemImage: "trash")
                        }
                        .accessibilityIdentifier("recovery.eraseAll")
                        Text("清除不可恢复，将删除本地账本、应用管理的备份、设置与安全凭据；云端删除需同步确认。外部已导出的副本需你自行处理。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("保留数据，稍后解锁") { dismiss() }
                        .accessibilityIdentifier("recovery.wait")
                }
            }
            .navigationTitle("忘记应用密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func resetWithSystemAuth() {
        guard newPassword == confirmPassword else {
            errorMessage = "两次输入的新密码不一致"
            return
        }
        isWorking = true
        errorMessage = nil
        let candidate = newPassword
        Task {
            do {
                try await services.recoverAppLockUsingSystemAuthentication(newPassword: candidate)
                isWorking = false
                dismiss()
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
