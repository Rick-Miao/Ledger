import SwiftUI
import LedgerCore

/// 拖动调整普通账户的显示顺序（sheet 自带 NavigationStack）。
/// 保存时把当前顺序写为全局 sortOrder；系统分账账户不参与排序，始终排在其后。
struct AccountReorderView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var items: [Account] = []
    @State private var didLoad = false
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var editMode: EditMode = .active

    var body: some View {
        NavigationStack {
            Group {
                if !didLoad {
                    LedgerLoadingView(text: "正在加载账户排序…")
                } else if items.isEmpty {
                    LedgerEmptyState(
                        systemImage: "building.columns",
                        title: "没有可排序的账户",
                        message: "创建普通账户后，可在此拖动调整显示顺序。",
                        actionTitle: "关闭",
                        actionSystemImage: "xmark",
                        actionIdentifier: "accountReorder.close"
                    ) { dismiss() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    reorderList
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("调整账户排序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountReorder.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                                .accessibilityLabel("正在保存")
                        } else {
                            Text("保存")
                        }
                    }
                    .disabled(isSaving || !didLoad || items.isEmpty)
                    .accessibilityIdentifier("accountReorder.save")
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task { loadIfNeeded() }
        }
    }

    private var reorderList: some View {
        List {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }

            Section {
                ForEach(items) { account in
                    HStack(spacing: 10) {
                        LedgerIconBadge(systemName: account.icon, colorHex: account.colorHex, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name)
                                .font(.subheadline.weight(.semibold))
                            Text(AccountUISupport.rowSubtitle(for: account, store: store))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        AmountText(
                            minor: store.currentBalance(for: account.id),
                            currencyCode: account.currencyCode,
                            font: .subheadline,
                            weight: .semibold,
                            accessibilityPrefix: "当前余额"
                        )
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("accountReorder.row")
                }
                .onMove { source, destination in
                    items.move(fromOffsets: source, toOffset: destination)
                }
            } header: {
                Text("账户显示顺序")
            } footer: {
                Text("拖动右侧手柄调整顺序；保存后立即生效。分组内顺序按此处的全局顺序展示，系统管理账户不参与排序。")
            }
        }
        .environment(\.editMode, $editMode)
        .listStyle(.insetGrouped)
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        items = AccountUISupport.regularAccountsInDisplayOrder(store: store)
        didLoad = true
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let orderedIDs = items.map(\.id) + store.systemAccounts.map(\.id)
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.reorderAccounts(orderedIDs)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
