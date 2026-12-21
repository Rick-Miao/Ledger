import SwiftUI
import LedgerCore

// MARK: - 分组管理列表

/// 自定义账户分组管理（sheet 自带 NavigationStack）：
/// 新增 / 编辑名称 / 归档与恢复 / 删除（有账户时先迁移，或归档）/ 拖动排序。
struct AccountGroupManagementView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var activeSheet: AccountGroupSheet?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var deleteTarget: AccountGroup?
    @State private var editMode: EditMode = .inactive

    private var groups: [AccountGroup] {
        store.accountGroups.sorted(by: AccountUISupport.groupSort)
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                            .accessibilityIdentifier("accountGroups.error")
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }

                if groups.isEmpty {
                    Section {
                        LedgerEmptyState(
                            systemImage: "folder.badge.plus",
                            title: "还没有账户分组",
                            message: "创建分组后，可在账户页按分组归类展示账户。",
                            actionTitle: "新建分组",
                            actionIdentifier: "accountGroups.empty.add"
                        ) {
                            activeSheet = .editor(nil)
                        }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(groups) { group in
                            groupRow(group)
                        }
                        .onMove { source, destination in
                            moveGroups(from: source, to: destination)
                        }
                    } header: {
                        Text("账户分组")
                    } footer: {
                        Text("分组按排序值展示；拖动调整顺序后立即保存。删除有账户的分组前必须迁移账户或改为归档，不破坏历史归属。")
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .listStyle(.insetGrouped)
            .navigationTitle("管理分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !groups.isEmpty {
                        Button(editMode == .active ? "完成排序" : "排序") {
                            withAnimation {
                                editMode = editMode == .active ? .inactive : .active
                            }
                        }
                        .disabled(isWorking)
                        .accessibilityIdentifier("accountGroups.reorderToggle")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        activeSheet = .editor(nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(isWorking)
                    .accessibilityLabel("新建分组")
                    .accessibilityIdentifier("accountGroups.add")

                    Button("完成") { dismiss() }
                        .disabled(isWorking)
                        .accessibilityIdentifier("accountGroups.done")
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .editor(let groupID):
                    AccountGroupEditorSheet(groupID: groupID)
                case .migration(let group):
                    AccountGroupMigrationSheet(group: group)
                }
            }
            .confirmationDialog(
                "删除分组？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { group in
                Button("删除分组", role: .destructive) {
                    deleteGroup(group)
                }
                Button("取消", role: .cancel) {}
            } message: { group in
                Text("分组“\(group.name)”没有账户引用，删除后不可恢复。")
            }
            .interactiveDismissDisabled(isWorking)
        }
    }

    // MARK: - Row

    private func groupRow(_ group: AccountGroup) -> some View {
        let accountCount = store.accounts.filter { $0.groupID == group.id }.count
        return HStack(spacing: 8) {
            Button {
                activeSheet = .editor(group.id)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .font(.body)
                        .foregroundStyle(group.archived ? Color.secondary : Color.accentColor)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(group.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            if group.archived {
                                LedgerBadge("已归档", tint: .orange)
                            }
                        }
                        Text("\(accountCount) 个账户 · 排序 \(group.sortOrder + 1)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("accountGroups.row")

            if editMode == .inactive {
                Menu {
                    Button {
                        activeSheet = .editor(group.id)
                    } label: {
                        Label("编辑名称", systemImage: "pencil")
                    }
                    Button {
                        toggleArchived(group)
                    } label: {
                        Label(group.archived ? "恢复分组" : "归档分组", systemImage: group.archived ? "arrow.uturn.backward.circle.fill" : "archivebox.fill")
                    }
                    Button(role: .destructive) {
                        requestDelete(group)
                    } label: {
                        Label("删除…", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
                .accessibilityLabel("\(group.name) 的操作")
                .accessibilityIdentifier("accountGroups.row.menu")
            }
        }
    }

    // MARK: - Actions

    private func moveGroups(from source: IndexSet, to destination: Int) {
        var reordered = groups
        reordered.move(fromOffsets: source, toOffset: destination)
        let orderedIDs = reordered.map(\.id)
        errorMessage = nil
        Task { @MainActor in
            do {
                try await store.reorderAccountGroups(orderedIDs)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func toggleArchived(_ group: AccountGroup) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = group.id
        let target = !group.archived
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setAccountGroupArchived(id: id, archived: target)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func requestDelete(_ group: AccountGroup) {
        let impact = store.accountGroupDeletionImpact(id: group.id)
        if impact.accounts == 0 {
            deleteTarget = group
        } else {
            activeSheet = .migration(group)
        }
    }

    private func deleteGroup(_ group: AccountGroup) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = group.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteAccountGroup(id: id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private enum AccountGroupSheet: Identifiable {
    case editor(UUID?)
    case migration(AccountGroup)

    var id: String {
        switch self {
        case .editor(let groupID): return "editor-\(groupID?.uuidString ?? "new")"
        case .migration(let group): return "migration-\(group.id.uuidString)"
        }
    }
}

// MARK: - 分组编辑

struct AccountGroupEditorSheet: View {
    let groupID: UUID?

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var didLoad = false
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var existing: AccountGroup? {
        guard let groupID else { return nil }
        return store.accountGroups.first { $0.id == groupID }
    }

    private var isMissing: Bool {
        groupID != nil && existing == nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if !didLoad {
                    LedgerLoadingView(text: "正在准备分组表单…")
                } else if isMissing {
                    LedgerEmptyState(
                        systemImage: "questionmark.folder",
                        title: "分组不存在",
                        message: "该分组可能已被删除，请关闭后重试。"
                    )
                } else {
                    formContent
                }
            }
            .navigationTitle(groupID == nil ? "新建分组" : "编辑分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountGroupEditor.cancel")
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
                    .disabled(isSaving || !didLoad || isMissing)
                    .accessibilityIdentifier("accountGroupEditor.save")
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task { loadIfNeeded() }
        }
    }

    private var formContent: some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("accountGroupEditor.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }
            Section {
                TextField("分组名称", text: $name)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("accountGroupEditor.name")
            } header: {
                Text("分组名称")
            } footer: {
                Text("名称不能与现有分组重复，最多 80 个字符。分组用于账户列表归类与展示顺序。")
            }
        }
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        name = existing?.name ?? ""
        didLoad = true
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "分组名称不能为空"
            return
        }
        isSaving = true
        let editingID = groupID
        Task { @MainActor in
            defer { isSaving = false }
            do {
                if let editingID {
                    guard var candidate = store.accountGroups.first(where: { $0.id == editingID }) else {
                        errorMessage = "分组不存在，可能已被删除。"
                        return
                    }
                    candidate.name = trimmed
                    _ = try await store.updateAccountGroup(candidate)
                } else {
                    _ = try await store.addAccountGroup(AccountGroup(name: trimmed))
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 分组迁移/删除

/// 有账户引用的分组：必须先迁移到其他有效分组，或改为归档，绝不静默丢引用。
struct AccountGroupMigrationSheet: View {
    let group: AccountGroup

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTargetID: UUID?
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var currentGroup: AccountGroup {
        store.accountGroups.first { $0.id == group.id } ?? group
    }

    private var targets: [AccountGroup] {
        store.accountGroups
            .filter { $0.id != group.id && !$0.archived }
            .sorted(by: AccountUISupport.groupSort)
    }

    private var accountCount: Int {
        store.accounts.filter { $0.groupID == group.id }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                            .accessibilityIdentifier("accountGroupMigration.error")
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                }

                Section {
                    Text("分组“\(group.name)”目前有 \(accountCount) 个账户。删除分组前必须把这些账户迁移到其他有效分组；也可以归档该分组，账户保留原分组。")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !targets.isEmpty {
                    Section {
                        Picker("迁移到", selection: $selectedTargetID) {
                            Text("请选择目标分组").tag(UUID?.none)
                            ForEach(targets) { target in
                                Text(target.name).tag(Optional(target.id))
                            }
                        }
                        .accessibilityIdentifier("accountGroupMigration.target")
                    } header: {
                        Text("迁移目标")
                    } footer: {
                        Text("迁移后账户归入目标分组，账户本身与全部历史不变。")
                    }
                } else {
                    Section {
                        Text("没有可用的目标分组（不能迁移到已归档分组）。请先新建分组，或归档该分组。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        migrateAndDelete()
                    } label: {
                        HStack(spacing: 8) {
                            Text("迁移并删除分组")
                            Spacer(minLength: 8)
                            if isSaving { ProgressView() }
                        }
                    }
                    .disabled(isSaving || selectedTargetID == nil)
                    .accessibilityIdentifier("accountGroupMigration.migrateDelete")

                    if !currentGroup.archived {
                        Button {
                            archiveGroup()
                        } label: {
                            Label("归档分组", systemImage: "archivebox.fill")
                        }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountGroupMigration.archive")
                    }
                } footer: {
                    Text("归档后该分组不再用于新账户选择，仍可在分组管理中恢复；已存在的账户不受影响。")
                }
            }
            .navigationTitle("删除分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountGroupMigration.cancel")
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func migrateAndDelete() {
        guard !isSaving, let targetID = selectedTargetID else { return }
        isSaving = true
        errorMessage = nil
        let groupID = group.id
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.deleteAccountGroup(id: groupID, migrateTo: targetID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func archiveGroup() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let groupID = group.id
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.setAccountGroupArchived(id: groupID, archived: true)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
