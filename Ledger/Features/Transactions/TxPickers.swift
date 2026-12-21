import SwiftUI
import LedgerCore

// MARK: - Shared selection row

struct TxSelectionRow: View {
    let title: String
    var subtitle: String? = nil
    var trailingText: String? = nil
    let selected: Bool
    var tint: Color = .accentColor
    var disabled: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(disabled ? .secondary : .primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let trailingText, !trailingText.isEmpty {
                Text(trailingText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
    }
}

// MARK: - Account picker

/// 可选账户：排除系统分账账户与归档账户，保留隐藏账户（标注“隐藏”）。可限定币种。
struct TxAccountPickerView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @Binding var selection: UUID?
    let title: String
    var currencyFilter: String? = nil
    var onSelect: ((Account) -> Void)? = nil

    private var accounts: [Account] {
        store.selectableAccounts(currencyCode: currencyFilter, includeHidden: true)
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        List {
            if let currencyFilter {
                Section {
                    TxInfoBanner(message: "仅显示 \(currencyFilter) 币种且未归档的账户；隐藏账户仍可用于记账。")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if accounts.isEmpty {
                Section {
                    TxEmptyStateView(
                        systemImage: "building.columns",
                        title: "没有可用账户",
                        message: currencyFilter == nil
                            ? "请先到账户页创建一个未归档账户。"
                            : "没有 \(currencyFilter ?? "") 币种的可用户账户，请先创建或恢复账户。"
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(accounts) { account in
                        Button {
                            selection = account.id
                            onSelect?(account)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: account.icon.isEmpty ? "wallet.pass.fill" : account.icon)
                                    .foregroundStyle(TxColor.from(hex: account.colorHex))
                                    .frame(width: 24)
                                    .accessibilityHidden(true)
                                TxSelectionRow(
                                    title: account.name,
                                    subtitle: accountSubtitle(account),
                                    selected: selection == account.id
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("accountPicker.row.\(account.id.uuidString)")
                    }
                } header: {
                    Text(title)
                } footer: {
                    Text("排除系统分账账户与已归档账户；隐藏账户仍可记账。")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func accountSubtitle(_ account: Account) -> String {
        var parts: [String] = [account.currencyCode]
        if let type = store.projection.accountTypesByID[account.typeID] {
            parts.append(type.name)
        }
        if account.isHidden { parts.append("隐藏") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Currency picker

struct TxCurrencyPickerView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @Binding var currencyCode: String
    var title: String = "选择币种"

    var body: some View {
        List {
            ForEach(CurrencyCatalog.choices(defaultCode: store.settings.defaultCurrencyCode)) { currency in
                Button {
                    currencyCode = currency.code
                    dismiss()
                } label: {
                    TxSelectionRow(
                        title: "\(currency.code) · \(currency.name)",
                        subtitle: "符号 \(currency.symbol)，小数位 \(currency.minorUnit)",
                        trailingText: currency.code == store.settings.defaultCurrencyCode ? "默认" : nil,
                        selected: currencyCode == currency.code
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("currencyPicker.row.\(currency.code)")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Category picker (two levels)

struct TxCategoryPickerView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @Binding var selection: UUID?
    let direction: CategoryDirection
    let title: String

    private var categories: [LedgerCore.Category] {
        store.projection.categories
            .filter { $0.direction == direction && !$0.archived }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    private var parents: [LedgerCore.Category] {
        categories.filter { $0.parentID == nil }
    }

    private func children(of parent: LedgerCore.Category) -> [LedgerCore.Category] {
        categories.filter { $0.parentID == parent.id }
    }

    private var archivedSelection: LedgerCore.Category? {
        guard let selection, let category = store.projection.categoriesByID[selection] else { return nil }
        if category.archived { return category }
        if let parentID = category.parentID, let parent = store.projection.categoriesByID[parentID], parent.archived {
            return parent
        }
        return nil
    }

    var body: some View {
        List {
            if let archived = archivedSelection {
                Section {
                    TxErrorBanner(message: "当前所选分类“\(archived.name)”已归档，不能用于新交易；请重新选择\(direction.title)分类。")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if parents.isEmpty {
                Section {
                    TxEmptyStateView(
                        systemImage: "square.grid.2x2",
                        title: "暂无\(direction.title)分类",
                        message: "请先到设置中的分类管理创建\(direction.title)分类。"
                    )
                    .listRowBackground(Color.clear)
                }
            }
            ForEach(parents) { parent in
                Section {
                    Button {
                        selection = parent.id
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: parent.icon.isEmpty ? "tag.fill" : parent.icon)
                                .foregroundStyle(TxColor.from(hex: parent.colorHex))
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            TxSelectionRow(title: parent.name, selected: selection == parent.id)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("categoryPicker.row.\(parent.id.uuidString)")

                    ForEach(children(of: parent)) { child in
                        Button {
                            selection = child.id
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: child.icon.isEmpty ? "tag.fill" : child.icon)
                                    .foregroundStyle(TxColor.from(hex: child.colorHex))
                                    .frame(width: 22)
                                    .accessibilityHidden(true)
                                TxSelectionRow(title: child.name, subtitle: "\(parent.name) 下的二级分类", selected: selection == child.id)
                            }
                            .padding(.leading, 18)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("categoryPicker.row.\(child.id.uuidString)")
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Tag picker (multi-select + quick create)

struct TxTagPickerView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @Binding var selection: [UUID]
    @State private var newTagName = ""
    @State private var errorMessage: String?
    @State private var isCreating = false

    private var tags: [LedgerCore.Tag] {
        store.projection.tags
            .filter { !$0.archived || selection.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("新建标签名称", text: $newTagName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("tagPicker.newName")
                    Button {
                        createTag()
                    } label: {
                        if isCreating {
                            ProgressView()
                        } else {
                            Text("新建")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isCreating || TxFormat.trimmed(newTagName).isEmpty)
                    .accessibilityIdentifier("tagPicker.create")
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("快速新建标签")
            } footer: {
                Text("点击标签可多选；已归档标签仅保留当前已选项用于取消。")
            }

            Section("选择标签（可多选）") {
                if tags.isEmpty {
                    Text("还没有标签，可在上方快速新建。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tags) { tag in
                        Button {
                            toggle(tag.id)
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(TxColor.from(hex: tag.colorHex))
                                    .frame(width: 10, height: 10)
                                    .accessibilityHidden(true)
                                TxSelectionRow(
                                    title: tag.name,
                                    subtitle: tag.archived ? "已归档（仅可取消选择）" : nil,
                                    selected: selection.contains(tag.id),
                                    disabled: tag.archived
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("tagPicker.row.\(tag.id.uuidString)")
                    }
                }
            }
        }
        .navigationTitle("选择标签")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .accessibilityIdentifier("tagPicker.done")
            }
        }
    }

    private func toggle(_ id: UUID) {
        if let index = selection.firstIndex(of: id) {
            selection.remove(at: index)
        } else {
            selection.append(id)
        }
    }

    private func createTag() {
        let name = TxFormat.trimmed(newTagName)
        guard !name.isEmpty else { return }
        if let existing = store.projection.tags.first(where: { !$0.archived && $0.name.lowercased() == name.lowercased() }) {
            if !selection.contains(existing.id) { selection.append(existing.id) }
            newTagName = ""
            errorMessage = nil
            return
        }
        isCreating = true
        errorMessage = nil
        Task {
            do {
                let palette = ["#5856D6", "#FF9500", "#34C759", "#007AFF", "#FF2D55", "#AF52DE"]
                let tag = try await store.addTag(LedgerCore.Tag(name: name, colorHex: palette[store.projection.tags.count % palette.count]))
                if !selection.contains(tag.id) { selection.append(tag.id) }
                newTagName = ""
            } catch {
                errorMessage = error.localizedDescription
            }
            isCreating = false
        }
    }
}

// MARK: - Counterparty chooser (search + filter + quick create)

/// 不自行 dismiss 的选择器内容，供“选择页”与“批量设置商家”sheet 复用。
struct TxCounterpartyChooserView: View {
    @Environment(LedgerStore.self) private var store

    let preferredKind: CounterpartyKind?
    let selectedID: UUID?
    let onChoose: (UUID?) -> Void

    @State private var searchText = ""
    @State private var filterKind: CounterpartyKind? = nil
    @State private var newName = ""
    @State private var newKind: CounterpartyKind = .merchant
    @State private var errorMessage: String?
    @State private var isCreating = false

    init(
        preferredKind: CounterpartyKind? = nil,
        selectedID: UUID? = nil,
        onChoose: @escaping (UUID?) -> Void
    ) {
        self.preferredKind = preferredKind
        self.selectedID = selectedID
        self.onChoose = onChoose
        _newKind = State(initialValue: preferredKind ?? .merchant)
        _filterKind = State(initialValue: preferredKind)
    }

    private var items: [Counterparty] {
        let query = TxFormat.trimmed(searchText)
        return store.projection.counterparties
            .filter { !$0.archived || $0.id == selectedID }
            .filter { item in
                guard let filterKind else { return true }
                return item.kind == filterKind || item.id == selectedID
            }
            .filter { item in
                query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
            }
            .sorted { lhs, rhs in
                if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("搜索商家 / 联系人", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("counterpartyPicker.search")
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                Picker("类型", selection: $filterKind) {
                    Text("全部").tag(CounterpartyKind?.none)
                    ForEach(CounterpartyKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(Optional(kind))
                    }
                }
                .pickerStyle(.segmented)
            }

            if selectedID != nil {
                Section {
                    Button {
                        onChoose(nil)
                    } label: {
                        Label("清除已选对象", systemImage: "xmark.circle")
                    }
                    .accessibilityIdentifier("counterpartyPicker.clear")
                }
            }

            Section("选择已有") {
                if items.isEmpty {
                    Text(queryEmptyText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        Button {
                            onChoose(item.id)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: icon(for: item.kind))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                    .accessibilityHidden(true)
                                TxSelectionRow(
                                    title: item.name,
                                    subtitle: item.kind.title + (item.archived ? " · 已归档" : ""),
                                    selected: selectedID == item.id
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("counterpartyPicker.row.\(item.id.uuidString)")
                    }
                }
            }

            Section {
                TextField(preferredKind == .person ? "新联系人姓名" : "新商家 / 交易对象名称", text: $newName)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("counterpartyPicker.newName")
                Picker("类型", selection: $newKind) {
                    ForEach(CounterpartyKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                Button {
                    createCounterparty()
                } label: {
                    HStack {
                        if isCreating { ProgressView() }
                        Text(isCreating ? "正在新建…" : "新建并选择")
                    }
                }
                .disabled(isCreating || TxFormat.trimmed(newName).isEmpty)
                .accessibilityIdentifier("counterpartyPicker.create")
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("快速新建")
            } footer: {
                Text("名称会保存为交易对象，可在设置中重命名或合并。")
            }
        }
    }

    private var queryEmptyText: String {
        let query = TxFormat.trimmed(searchText)
        if !query.isEmpty { return "没有匹配“\(query)”的商家或联系人" }
        if let filterKind { return "还没有\(filterKind.title)类型的交易对象" }
        return "还没有商家或联系人"
    }

    private func icon(for kind: CounterpartyKind) -> String {
        switch kind {
        case .merchant: return "storefront"
        case .person: return "person"
        case .other: return "square.dashed"
        }
    }

    private func createCounterparty() {
        let name = TxFormat.trimmed(newName)
        guard !name.isEmpty else { return }
        if let existing = store.projection.counterparties.first(where: { !$0.archived && $0.name.lowercased() == name.lowercased() }) {
            onChoose(existing.id)
            newName = ""
            errorMessage = nil
            return
        }
        isCreating = true
        errorMessage = nil
        Task {
            do {
                let item = try await store.addCounterparty(Counterparty(name: name, kind: newKind))
                newName = ""
                onChoose(item.id)
            } catch {
                errorMessage = error.localizedDescription
            }
            isCreating = false
        }
    }
}

/// 选择页包装：选中后回写绑定并返回上一页。
struct TxCounterpartyPickerView: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var selection: UUID?
    var preferredKind: CounterpartyKind? = nil

    var body: some View {
        TxCounterpartyChooserView(preferredKind: preferredKind, selectedID: selection) { id in
            selection = id
            dismiss()
        }
        .navigationTitle(preferredKind == .person ? "选择联系人" : "选择商家 / 交易对象")
        .navigationBarTitleDisplayMode(.inline)
    }
}
