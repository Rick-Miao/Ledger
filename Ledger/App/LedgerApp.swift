import SwiftUI
import LedgerCore

/// 应用入口。当前仅渲染脚手架占位内容，真实导航与业务 UI 由后续里程碑替换。
@main
struct LedgerApp: App {
    var body: some Scene {
        WindowGroup {
            PlaceholderRootView()
        }
    }
}

/// 临时占位根视图：证明 SwiftUI、中文文案与 LedgerCore 本地 package 均已接入。
struct PlaceholderRootView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wallet.pass")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("Ledger 账本")
                .font(.title.bold())

            Text("工程脚手架已就绪，业务界面即将接入。")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text("\(LedgerCore.moduleName) \(LedgerCore.scaffoldVersion)")
                .font(.footnote.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

#Preview {
    PlaceholderRootView()
}
