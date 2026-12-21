import SwiftUI

/// 将 AppServices 的统一授权密码表单挂到当前呈现上下文上。
/// 根内容与每个根级 sheet 内容各应用一次，使弹窗始终能出现在实际发起敏感操作的最上层页面之上。
private struct AuthorizationPromptHostModifier: ViewModifier {
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(
                get: { services.isPasswordPromptPresented },
                set: { newValue in
                    if !newValue { services.cancelAuthorization() }
                }
            )
        ) {
            PasswordPromptView()
        }
    }
}

extension View {
    func ledgerPasswordPromptHost() -> some View {
        modifier(AuthorizationPromptHostModifier())
    }
}
