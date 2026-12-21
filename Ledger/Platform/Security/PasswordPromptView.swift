import SwiftUI

/// 敏感操作（显示金额、导出、删除等）的独立应用密码回退表单。由根视图统一以 sheet 呈现。
struct PasswordPromptView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @FocusState private var isFocused: Bool

    private var isLockedOut: Bool { services.lockoutRemainingSeconds > 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("需要验证身份", systemImage: "lock.fill")
                            .font(.headline)
                        Text(services.passwordPromptReason.isEmpty ? "请输入应用密码以继续" : services.passwordPromptReason)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    SecureField("应用密码", text: $password)
                        .textContentType(.password)
                        .privacySensitive()
                        .focused($isFocused)
                        .submitLabel(.go)
                        .onSubmit { submit() }
                        .accessibilityIdentifier("authPrompt.password")
                    if let error = services.passwordPromptError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("authPrompt.error")
                    }
                    if isLockedOut {
                        Text("尝试次数过多，请在 \(services.lockoutRemainingSeconds) 秒后重试")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("验证应用密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        services.cancelAuthorization()
                        dismiss()
                    }
                    .disabled(services.isPasswordPromptSubmitting)
                    .accessibilityIdentifier("authPrompt.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        submit()
                    } label: {
                        if services.isPasswordPromptSubmitting {
                            ProgressView()
                        } else {
                            Text("验证")
                        }
                    }
                    .disabled(password.isEmpty || isLockedOut || services.isPasswordPromptSubmitting)
                    .accessibilityIdentifier("authPrompt.submit")
                }
            }
            .onAppear { isFocused = true }
            .interactiveDismissDisabled(services.isPasswordPromptSubmitting)
        }
    }

    private func submit() {
        guard !password.isEmpty, !isLockedOut, !services.isPasswordPromptSubmitting else { return }
        let candidate = password
        Task { await services.submitPasswordPrompt(candidate) }
    }
}
