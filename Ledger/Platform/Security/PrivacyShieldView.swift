import SwiftUI

/// 应用切换器/失活时的不透明遮盖：不渲染任何资产、账单、备注或商家信息。
struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 48, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Ledger")
                    .font(.title.bold())
                Text("账目已遮盖")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ledger 账目已遮盖")
    }
}
