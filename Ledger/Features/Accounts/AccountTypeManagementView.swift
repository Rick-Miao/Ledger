import SwiftUI
import LedgerCore

// MARK: - 账户类型管理列表

/// 账户类型管理（sheet 自带 NavigationStack）：
/// 展示默认 7 类与自定义类型；支持新增、编辑名称/性质/信用卡属性/图标颜色、归档与恢复、
/// 拖动排序、删除（有账户引用时必须迁移或归档；性质变更受 store 拦截并展示错误）。
struct AccountTypeManagementView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var activeSheet: AccountTypeSheet?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var deleteTarget: AccountType?
    @State private var editMode: EditMode = .inactive

    private var types: [AccountType] {
        store.accountTypes.sorted(by: AccountUISupport.typeSort)
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                            .accessibilityIdentifier("accountTypes.error")
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }

                if types.isEmpty {
                    Section {
                        LedgerEmptyState(
                            systemImage: "square.grid.2x2",
                            title: "还没有账户类型",
                            message: "系统应已预置现金、银行卡等默认类型；可以新建自定义类型。",
                            actionTitle: "新建类型",
                            actionIdentifier: "accountTypes.empty.add"
                        ) {
                            activeSheet = .editor(nil)
                        }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(types) { type in
                            typeRow(type)
                        }
                        .onMove { source, destination in
                            moveTypes(from: source, to: destination)
                        }
                    } header: {
                        Text("账户类型")
                    } footer: {
                        Text("默认 7 类由系统预置，可自定义。拖动调整顺序后立即保存；有账户引用时不能变更资产/负债性质或切换信用卡属性，删除前必须迁移账户或归档类型。")
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .listStyle(.insetGrouped)
            .navigationTitle("管理账户类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !types.isEmpty {
                        Button(editMode == .active ? "完成排序" : "排序") {
                            withAnimation {
                                editMode = editMode == .active ? .inactive : .active
                            }
                        }
                        .disabled(isWorking)
                        .accessibilityIdentifier("accountTypes.reorderToggle")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        activeSheet = .editor(nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(isWorking)
                    .accessibilityLabel("新建账户类型")
                    .accessibilityIdentifier("accountTypes.add")

                    Button("完成") { dismiss() }
                        .disabled(isWorking)
                        .accessibilityIdentifier("accountTypes.done")
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .editor(let typeID):
                    AccountTypeEditorSheet(typeID: typeID)
                case .migration(let type):
                    AccountTypeMigrationSheet(type: type)
                }
            }
            .confirmationDialog(
                "删除账户类型？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { type in
                Button("删除类型", role: .destructive) {
                    deleteType(type)
                }
                Button("取消", role: .cancel) {}
            } message: { type in
                Text("类型“\(type.name)”没有账户引用，删除后不可恢复。")
            }
            .interactiveDismissDisabled(isWorking)
        }
    }

    // MARK: - Row

    private func typeRow(_ type: AccountType) -> some View {
        let count = store.accounts.filter { $0.typeID == type.id }.count
        return HStack(spacing: 8) {
            Button {
                activeSheet = .editor(type.id)
            } label: {
                HStack(spacing: 10) {
                    LedgerIconBadge(systemName: type.icon, colorHex: type.colorHex, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(type.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            LedgerBadge(type.nature.title, tint: type.nature == .liability ? .orange : .green)
                            if type.isCreditCard {
                                LedgerBadge("信用卡", tint: .purple)
                            }
                            if type.archived {
                                LedgerBadge("已归档", tint: .secondary)
                            }
                        }
                        Text("\(count) 个账户 · 排序 \(type.sortOrder + 1)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("accountTypes.row")

            if editMode == .inactive {
                Menu {
                    Button {
                        activeSheet = .editor(type.id)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    Button {
                        toggleArchived(type)
                    } label: {
                        Label(type.archived ? "恢复类型" : "归档类型", systemImage: type.archived ? "arrow.uturn.backward.circle.fill" : "archivebox.fill")
                    }
                    Button(role: .destructive) {
                        requestDelete(type)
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
                .accessibilityLabel("\(type.name) 的操作")
                .accessibilityIdentifier("accountTypes.row.menu")
            }
        }
    }

    // MARK: - Actions

    private func moveTypes(from source: IndexSet, to destination: Int) {
        var reordered = types
        reordered.move(fromOffsets: source, toOffset: destination)
        let orderedIDs = reordered.map(\.id)
        errorMessage = nil
        Task { @MainActor in
            do {
                try await store.reorderAccountTypes(orderedIDs)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func toggleArchived(_ type: AccountType) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = type.id
        let target = !type.archived
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setAccountTypeArchived(id: id, archived: target)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func requestDelete(_ type: AccountType) {
        let impact = store.accountTypeDeletionImpact(id: type.id)
        if impact.accounts == 0 {
            deleteTarget = type
        } else {
            activeSheet = .migration(type)
        }
    }

    private func deleteType(_ type: AccountType) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = type.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteAccountType(id: id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private enum AccountTypeSheet: Identifiable {
    case editor(UUID?)
    case migration(AccountType)

    var id: String {
        switch self {
        case .editor(let typeID): return "editor-\(typeID?.uuidString ?? "new")"
        case .migration(let type): return "migration-\(type.id.uuidString)"
        }
    }
}

// MARK: - 类型编辑

struct AccountTypeEditorSheet: View {
    let typeID: UUID?

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var nature: AccountNature = .asset
    @State private var isCreditCard = false
    @State private var icon = LedgerPalette.defaultAccountIcon
    @State private var colorHex = LedgerPalette.defaultAccountColorHex
    @State private var didLoad = false
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var existing: AccountType? {
        guard let typeID else { return nil }
        return store.accountTypes.first { $0.id == typeID }
    }

    private var isMissing: Bool {
        typeID != nil && existing == nil
    }

    private var referencingAccountCount: Int {
        guard let typeID else { return 0 }
        return store.accounts.filter { $0.typeID == typeID }.count
    }

    var body: some View {
        NavigationStack {
            Group {
                if !didLoad {
                    LedgerLoadingView(text: "正在准备类型表单…")
                } else if isMissing {
                    LedgerEmptyState(
                        systemImage: "questionmark.square.dashed",
                        title: "账户类型不存在",
                        message: "该类型可能已被删除，请关闭后重试。"
                    )
                } else {
                    formContent
                }
            }
            .navigationTitle(typeID == nil ? "新建账户类型" : "编辑账户类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountTypeEditor.cancel")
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
                    .accessibilityIdentifier("accountTypeEditor.save")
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
                        .accessibilityIdentifier("accountTypeEditor.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("类型名称", text: $name)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("accountTypeEditor.name")

                Picker("资产/负债性质", selection: $nature) {
                    Text("资产").tag(AccountNature.asset)
                    Text("负债").tag(AccountNature.liability)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("accountTypeEditor.nature")

                Toggle("信用卡类型", isOn: Binding(
                    get: { isCreditCard },
                    set: { newValue in
                        isCreditCard = newValue
                        if newValue { nature = .liability }
                    }
                ))
                .disabled(nature != .liability)
                .accessibilityIdentifier("accountTypeEditor.isCreditCard")
            } header: {
                Text("名称与性质")
            } footer: {
                Text("信用卡类型必须为负债性质；选择负债后才可开启。已有账户引用该类型时，变更资产/负债性质或切换信用卡属性会被 LedgerStore 拒绝，错误会在此显示且保留输入。")
                    .fixedSize(horizontal: false, vertical: true)
                if referencingAccountCount > 0 {
                    Text("当前有 \(referencingAccountCount) 个账户引用该类型。")
                }
            }

            Section {
                LedgerIconColorPicker(icon: $icon, colorHex: $colorHex)
            } header: {
                Text("图标与颜色")
            }

            if let existing, existing.archived {
                Section {
                    Label("该类型已归档：现有账户仍保留，但新建账户不能选择此类型；可在类型管理列表中恢复。", systemImage: "archivebox")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: nature) { _, newValue in
            if newValue == .asset { isCreditCard = false }
        }
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        if let existing {
            name = existing.name
            nature = existing.nature
            isCreditCard = existing.isCreditCard
            icon = existing.icon
            colorHex = existing.colorHex
        }
        didLoad = true
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "类型名称不能为空"
            return
        }
        if isCreditCard && nature != .liability {
            errorMessage = "信用卡类型必须是负债性质"
            return
        }
        isSaving = true
        let editingID = typeID
        let chosenNature = nature
        let chosenCreditCard = isCreditCard
        let chosenIcon = icon
        let chosenColor = colorHex
        Task { @MainActor in
            defer { isSaving = false }
            do {
                if let editingID {
                    guard var candidate = store.accountTypes.first(where: { $0.id == editingID }) else {
                        errorMessage = "账户类型不存在，可能已被删除。"
                        return
                    }
                    candidate.name = trimmed
                    candidate.nature = chosenNature
                    candidate.isCreditCard = chosenCreditCard
                    candidate.icon = chosenIcon
                    candidate.colorHex = chosenColor
                    _ = try await store.updateAccountType(candidate)
                } else {
                    let newType = AccountType(
                        name: trimmed,
                        nature: chosenNature,
                        icon: chosenIcon,
                        colorHex: chosenColor,
                        isCreditCard: chosenCreditCard
                    )
                    _ = try await store.addAccountType(newType)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 类型迁移/删除

/// 有账户引用的类型：必须先迁移到同性质的有效类型，或归档；绝不静默丢引用。
struct AccountTypeMigrationSheet: View {
    let type: AccountType

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTargetID: UUID?
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var currentType: AccountType {
        store.accountTypes.first { $0.id == type.id } ?? type
    }

    private var impact: AccountTypeDeletionImpact {
        store.accountTypeDeletionImpact(id: type.id)
    }

    private var targets: [AccountType] {
        store.accountTypes
            .filter { $0.id != type.id && !$0.archived && $0.nature == currentType.nature }
            .sorted(by: AccountUISupport.typeSort)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                            .accessibilityIdentifier("accountTypeMigration.error")
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                }

                Section {
                    Text("类型“\(type.name)”目前被 \(impact.accounts) 个账户引用（其中 \(impact.inUseAccounts) 个已有交易）。删除前必须把这些账户迁移到同性质（\(currentType.nature.title)）的有效类型；也可以归档该类型，保留现有账户。")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !targets.isEmpty {
                    Section {
                        Picker("迁移到", selection: $selectedTargetID) {
                            Text("请选择目标类型").tag(UUID?.none)
                            ForEach(targets) { target in
                                Text("\(target.name)（\(target.nature.title)\(target.isCreditCard ? " · 信用卡" : "")）")
                                    .tag(Optional(target.id))
                            }
                        }
                        .accessibilityIdentifier("accountTypeMigration.target")
                    } header: {
                        Text("迁移目标")
                    } footer: {
                        Text("目标类型必须与原类型同为\(currentType.nature.title)性质。迁移后账户保留原 ID 与全部历史；若账户含信用卡额度/日期设置而目标不是信用卡，store 会拒绝并在此显示错误。")
                    }
                } else {
                    Section {
                        Text("没有可迁移的同性质有效类型（不能迁移到已归档类型）。请先新建同性质类型，或归档该类型。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        migrateAndDelete()
                    } label: {
                        HStack(spacing: 8) {
                            Text("迁移并删除类型")
                            Spacer(minLength: 8)
                            if isSaving { ProgressView() }
                        }
                    }
                    .disabled(isSaving || selectedTargetID == nil)
                    .accessibilityIdentifier("accountTypeMigration.migrateDelete")

                    if !currentType.archived {
                        Button {
                            archiveType()
                        } label: {
                            Label("归档类型", systemImage: "archivebox.fill")
                        }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountTypeMigration.archive")
                    }
                } footer: {
                    Text("归档后该类型不再用于新建账户，但现有账户及其历史完全保留；可在类型管理列表中恢复。")
                }
            }
            .navigationTitle("删除账户类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountTypeMigration.cancel")
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func migrateAndDelete() {
        guard !isSaving, let targetID = selectedTargetID else { return }
        isSaving = true
        errorMessage = nil
        let typeID = type.id
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.deleteAccountType(id: typeID, migrateTo: targetID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func archiveType() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let typeID = type.id
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await store.setAccountTypeArchived(id: typeID, archived: true)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
