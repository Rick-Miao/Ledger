import SwiftUI
import LedgerCore

// MARK: - 交易对象管理列表

/// 商家 / 联系人 / 其他交易对象管理：搜索、按类型筛选、新增/编辑、归档/恢复、删除或迁移合并。
///
/// - 无自身 `NavigationStack`（由设置页 push）。
/// - 影响范围来自 `store.counterpartyDeletionImpact`；被引用时删除必须迁移到其他未归档对象，或归档。
/// - 不读取系统通讯录；联系人仅作为分账对象。
struct CounterpartyManagementView: View {
    @Environment(LedgerStore.self) private var store

    @State private var query = ""
    @State private var kindFilter: CounterpartyKind?
    @State private var activeSheet: CounterpartyManagementSheet?
    @State private var archivePrompt: CounterpartyArchivePrompt?
    @State private var errorMessage: String?
    @State private var isWorking = false

    private var searchKeyword: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matches(_ item: Counterparty) -> Bool {
        if let kindFilter, item.kind != kindFilter { return false }
        guard !searchKeyword.isEmpty else { return true }
        return item.name.localizedCaseInsensitiveContains(searchKeyword)
    }

    private var filteredActive: [Counterparty] {
        store.counterparties.filter { !$0.archived && matches($0) }
    }

    private var filteredArchived: [Counterparty] {
        store.counterparties.filter { $0.archived && matches($0) }
    }

    private var hasAnyCounterparty: Bool {
        !store.counterparties.isEmpty
    }

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("counterpartyManage.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            filterSection
            activeSection
            if !filteredArchived.isEmpty {
                archivedSection
            }
            guidanceSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("商家与交易对象")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索商家或交易对象名称")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    activeSheet = .editor(nil)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isWorking)
                .accessibilityLabel("新建交易对象")
                .accessibilityIdentifier("counterpartyManage.add")
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .editor(let id):
                CounterpartyEditorSheet(counterpartyID: id)
            case .deletion(let id):
                CounterpartyDeletionSheet(counterpartyID: id)
            }
        }
        .confirmationDialog(
            archivePrompt?.archived == true ? "归档交易对象？" : "恢复交易对象？",
            isPresented: Binding(
                get: { archivePrompt != nil },
                set: { if !$0 { archivePrompt = nil } }
            ),
            titleVisibility: .visible,
            presenting: archivePrompt
        ) { prompt in
            if prompt.archived {
                Button("归档交易对象", role: .destructive) {
                    toggleArchive(prompt.counterparty, to: true)
                }
            } else {
                Button("恢复交易对象") {
                    toggleArchive(prompt.counterparty, to: false)
                }
            }
            Button("取消", role: .cancel) { archivePrompt = nil }
        } message: { prompt in
            if prompt.archived {
                Text("归档“\(prompt.counterparty.name)”后，新交易与分账不能再选择该对象；历史交易、分账与结算保留原对象并继续参与统计，可在此页恢复。")
            } else {
                Text("恢复“\(prompt.counterparty.name)”后，新交易与分账可再次选择该对象；历史数据不受影响。")
            }
        }
    }

    // MARK: - Sections

    private var filterSection: some View {
        Section {
            Picker("对象类型", selection: $kindFilter) {
                Text("全部").tag(CounterpartyKind?.none)
                ForEach(CounterpartyKind.allCases, id: \.self) { kind in
                    Text(kind.title).tag(Optional(kind))
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("counterpartyManage.kindFilter")

            HStack {
                Text("当前显示")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("启用 \(filteredActive.count) 个 · 已归档 \(filteredArchived.count) 个")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("筛选")
        } footer: {
            Text("按名称搜索可与类型筛选叠加。商家用于消费/收入；联系人用于个人分账参与人与垫付人；其他用于其他交易对象。交易允许不指定对象。")
        }
    }

    private var activeSection: some View {
        Section {
            if filteredActive.isEmpty {
                if hasAnyCounterparty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("没有匹配的交易对象")
                            .font(.subheadline.weight(.semibold))
                        Text("可清空搜索词、切换类型筛选，或新建一个交易对象。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            query = ""
                            kindFilter = nil
                        } label: {
                            Label("清空筛选", systemImage: "xmark.circle")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("counterpartyManage.clearFilters")
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("还没有商家或交易对象")
                            .font(.subheadline.weight(.semibold))
                        Text("点击右上角 + 新建；也可以在记账时直接新建。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            } else {
                ForEach(filteredActive) { item in
                    counterpartyRow(item)
                }
            }
        } header: {
            Text("启用")
        } footer: {
            Text("点按对象可编辑名称与类型；右侧菜单可归档/恢复、删除或合并。名称不能重复（忽略大小写），最多 60 个字符；改名保留稳定 ID，历史交易不受影响。")
        }
    }

    private var archivedSection: some View {
        Section {
            ForEach(filteredArchived) { item in
                counterpartyRow(item)
            }
        } header: {
            Text("已归档")
        } footer: {
            Text("已归档对象不会出现在新交易与新分账选择中；历史交易、分账与结算仍保留原对象。可随时恢复。")
        }
    }

    private var guidanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("删除前先迁移", systemImage: "arrow.triangle.branch")
                    .font(.subheadline.weight(.semibold))
                Text("被交易、分账参与人/垫付人、结算对象、模板或周期规则引用的交易对象，删除时必须迁移到其他未归档对象（合并），或改为归档；迁移只改归属，不改金额、笔数、结算状态或日期。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label("不读取通讯录", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 4)
                Text("联系人由你手动创建与选择，App 不申请通讯录权限、不上传联系人，也不读取系统联系人。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.clear)
    }

    // MARK: - Row

    @ViewBuilder
    private func counterpartyRow(_ item: Counterparty) -> some View {
        let impact = store.counterpartyDeletionImpact(id: item.id)

        HStack(alignment: .center, spacing: 4) {
            Button {
                guard !isWorking else { return }
                activeSheet = .editor(item.id)
            } label: {
                HStack(spacing: 12) {
                    LedgerIconBadge(systemName: iconName(for: item.kind), colorHex: iconColorHex(for: item.kind), size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(item.archived ? Color.secondary : Color.primary)
                                .lineLimit(2)
                            LedgerBadge(item.kind.title, tint: badgeTint(for: item.kind))
                            if item.archived {
                                LedgerBadge("已归档", tint: .orange)
                            }
                        }
                        Text(subtitle(for: item, impact: impact))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .frame(minHeight: 48)
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .accessibilityLabel(accessibilityLabel(for: item, impact: impact))
            .accessibilityHint("编辑交易对象")
            .accessibilityIdentifier("counterpartyManage.row.\(item.name)")

            Menu {
                Button {
                    activeSheet = .editor(item.id)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }

                Divider()

                Button {
                    archivePrompt = CounterpartyArchivePrompt(counterparty: item, archived: !item.archived)
                } label: {
                    Label(
                        item.archived ? "恢复" : "归档",
                        systemImage: item.archived ? "arrow.uturn.backward.circle.fill" : "archivebox.fill"
                    )
                }
                .disabled(isWorking)

                Button(role: .destructive) {
                    activeSheet = .deletion(item.id)
                } label: {
                    Label("删除或合并…", systemImage: "trash")
                }
                .disabled(isWorking)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .accessibilityLabel("\(item.name) 的操作")
            .accessibilityIdentifier("counterpartyManage.menu.\(item.name)")
        }
    }

    private func subtitle(for item: Counterparty, impact: CounterpartyDeletionImpact) -> String {
        var parts: [String] = []
        if impact.transactions > 0 {
            parts.append("\(impact.transactions) 笔交易/分账")
        } else {
            parts.append("暂无交易使用")
        }
        if impact.templates > 0 { parts.append("\(impact.templates) 个模板") }
        if impact.recurringRules > 0 { parts.append("\(impact.recurringRules) 条周期规则") }
        return parts.joined(separator: " · ")
    }

    private func accessibilityLabel(for item: Counterparty, impact: CounterpartyDeletionImpact) -> String {
        var parts: [String] = [item.name, item.kind.title]
        if item.archived { parts.append("已归档") }
        if impact.transactions > 0 { parts.append("\(impact.transactions) 笔交易或分账使用") } else { parts.append("暂无交易使用") }
        return parts.joined(separator: "，")
    }

    private func iconName(for kind: CounterpartyKind) -> String {
        switch kind {
        case .merchant: return "storefront.fill"
        case .person: return "person.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }

    private func iconColorHex(for kind: CounterpartyKind) -> String {
        switch kind {
        case .merchant: return "#30B0C7"
        case .person: return "#007AFF"
        case .other: return "#8E8E93"
        }
    }

    private func badgeTint(for kind: CounterpartyKind) -> Color {
        switch kind {
        case .merchant: return .teal
        case .person: return .blue
        case .other: return .secondary
        }
    }

    // MARK: - Actions

    private func toggleArchive(_ item: Counterparty, to archived: Bool) {
        guard !isWorking else { return }
        archivePrompt = nil
        errorMessage = nil
        isWorking = true
        let id = item.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setCounterpartyArchived(id: id, archived: archived)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Sheet / Prompt 模型

private enum CounterpartyManagementSheet: Identifiable {
    case editor(UUID?)
    case deletion(UUID)

    var id: String {
        switch self {
        case .editor(let id): return "editor-\(id?.uuidString ?? "new")"
        case .deletion(let id): return "deletion-\(id.uuidString)"
        }
    }
}

private struct CounterpartyArchivePrompt: Identifiable {
    let counterparty: Counterparty
    let archived: Bool
    var id: String { "\(counterparty.id.uuidString)-\(archived)" }
}

// MARK: - 交易对象编辑

/// 新增/编辑商家、联系人或其他交易对象（sheet 自带 NavigationStack）；错误保留输入。
struct CounterpartyEditorSheet: View {
    let counterpartyID: UUID?

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var didLoad = false
    @State private var name = ""
    @State private var kind: CounterpartyKind = .merchant
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var existing: Counterparty? {
        guard let counterpartyID else { return nil }
        return store.counterparties.first { $0.id == counterpartyID }
    }

    private var isMissing: Bool { counterpartyID != nil && existing == nil }

    private var impact: CounterpartyDeletionImpact? {
        guard let existing else { return nil }
        return store.counterpartyDeletionImpact(id: existing.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if !didLoad {
                    LedgerLoadingView(text: "正在准备交易对象表单…")
                } else if isMissing {
                    LedgerEmptyState(
                        systemImage: "questionmark.circle",
                        title: "交易对象不存在",
                        message: "该交易对象可能已被删除，请关闭后重试。"
                    )
                } else {
                    formContent
                }
            }
            .navigationTitle(counterpartyID == nil ? "新建交易对象" : "编辑交易对象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("counterpartyManage.editor.cancel")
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
                    .accessibilityIdentifier("counterpartyManage.editor.save")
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
                        .accessibilityIdentifier("counterpartyManage.editor.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("名称", text: $name)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("counterpartyManage.editor.name")
            } header: {
                Text("名称")
            } footer: {
                Text("最多 60 个字符；名称不能与已有交易对象重复（忽略首尾空格与大小写）。改名保留稳定 ID，历史交易、分账与统计会自动显示新名称。")
            }

            Section {
                Picker("类型", selection: $kind) {
                    ForEach(CounterpartyKind.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("counterpartyManage.editor.kind")
            } header: {
                Text("交易对象类型")
            } footer: {
                Text("商家：消费与收入对象；联系人：个人分账的参与人、垫付人或结算对象；其他：其他交易对象。类型可修改，历史引用保持不变；分账对象需为明确的联系人（不强制读取通讯录）。")
            }

            if let impact {
                Section {
                    HStack {
                        Text("当前引用")
                        Spacer(minLength: 8)
                        Text(impact.hasReferences ? impact.summary : "没有引用")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                    Text("改名或改类型只影响展示与后续选择，不会改写历史交易金额、分账已结算状态或关联关系。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("已存在对象的影响")
                } footer: {
                    Text("如该对象被交易、分账参与人/垫付人、结算对象、模板或周期规则引用，删除时需先迁移到其他未归档对象。归档不影响历史。")
                }
            }

            Section {
                Button {
                    save()
                } label: {
                    HStack(spacing: 8) {
                        Text(counterpartyID == nil ? "保存新交易对象" : "保存修改")
                        Spacer(minLength: 8)
                        if isSaving { ProgressView() }
                    }
                }
                .disabled(isSaving || !didLoad)
                .accessibilityIdentifier("counterpartyManage.editor.saveInline")
            } footer: {
                Text("保存失败时不会关闭本页，已填写的名称与类型会保留，可修改后重试。")
            }
        }
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        if let existing {
            name = existing.name
            kind = existing.kind
        } else {
            name = ""
            kind = .merchant
        }
        didLoad = true
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateKind = kind
        isSaving = true
        let editingID = counterpartyID
        Task { @MainActor in
            defer { isSaving = false }
            do {
                if let editingID {
                    guard var candidate = store.counterparties.first(where: { $0.id == editingID }) else {
                        errorMessage = "交易对象不存在，可能已被删除。"
                        return
                    }
                    candidate.name = trimmed
                    candidate.kind = candidateKind
                    _ = try await store.updateCounterparty(candidate)
                } else {
                    _ = try await store.addCounterparty(Counterparty(name: trimmed, kind: candidateKind))
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 删除 / 合并交易对象

/// 删除或迁移合并交易对象（sheet 自带 NavigationStack）；展示 `counterpartyDeletionImpact` 影响范围。
struct CounterpartyDeletionSheet: View {
    let counterpartyID: UUID

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTargetID: UUID?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var showConfirm = false

    private var item: Counterparty? {
        store.counterparties.first { $0.id == counterpartyID }
    }

    private var impact: CounterpartyDeletionImpact? {
        item.map { store.counterpartyDeletionImpact(id: $0.id) }
    }

    private var targets: [Counterparty] {
        guard let item else { return [] }
        return store.counterparties.filter { $0.id != item.id && !$0.archived }
    }

    private var selectedTarget: Counterparty? {
        guard let selectedTargetID else { return nil }
        return targets.first { $0.id == selectedTargetID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item, let impact {
                    formContent(item: item, impact: impact)
                } else {
                    LedgerEmptyState(
                        systemImage: "questionmark.circle",
                        title: "交易对象不存在",
                        message: "该交易对象可能已被删除，请关闭后重试。"
                    )
                }
            }
            .navigationTitle("删除或合并交易对象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isWorking)
                        .accessibilityIdentifier("counterpartyManage.delete.cancel")
                }
            }
            .interactiveDismissDisabled(isWorking)
            .confirmationDialog(
                "确认删除交易对象？",
                isPresented: $showConfirm,
                titleVisibility: .visible,
                presenting: item
            ) { target in
                Button(impact?.hasReferences == true ? "迁移并删除" : "删除交易对象", role: .destructive) {
                    performDelete(target)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(confirmMessage)
            }
        }
    }

    @ViewBuilder
    private func formContent(item: Counterparty, impact: CounterpartyDeletionImpact) -> some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("counterpartyManage.delete.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                HStack(spacing: 12) {
                    LedgerIconBadge(
                        systemName: item.kind == .merchant ? "storefront.fill" : (item.kind == .person ? "person.fill" : "ellipsis.circle.fill"),
                        colorHex: item.kind == .merchant ? "#30B0C7" : (item.kind == .person ? "#007AFF" : "#8E8E93"),
                        size: 40
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.name)
                                .font(.headline)
                            LedgerBadge(item.kind.title, tint: item.kind == .merchant ? .teal : (item.kind == .person ? .blue : .secondary))
                            if item.archived { LedgerBadge("已归档", tint: .orange) }
                        }
                        Text(impact.hasReferences ? "该对象仍被引用，删除前必须迁移或归档。" : "该对象当前没有被引用，可直接删除。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                impactRow(label: "交易/分账", value: impact.transactions, detail: "含该对象为商家、分账参与人/垫付人或结算对象")
                impactRow(label: "模板", value: impact.templates, detail: "默认草稿引用该对象的模板")
                impactRow(label: "周期规则", value: impact.recurringRules, detail: "模板快照引用该对象的周期规则")
            } header: {
                Text("影响范围（store.counterpartyDeletionImpact）")
            } footer: {
                Text(impact.hasReferences
                     ? "删除前必须选择一个未归档的其他交易对象作为迁移目标；迁移会把交易商家、分账参与人/垫付人、结算对象、模板与周期快照中的引用改为目标对象，历史金额、笔数与结算状态不变。"
                     : "该对象当前没有被交易、分账、模板或周期规则引用，可以直接删除；删除后不可恢复。也可以改为归档以保留历史。")
            }

            if impact.hasReferences {
                Section {
                    if targets.isEmpty {
                        Text("没有可用的目标交易对象（不能迁移到已归档对象）。请先新建或恢复一个对象，或改为归档。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Picker("迁移到", selection: $selectedTargetID) {
                            Text("请选择目标交易对象").tag(UUID?.none)
                            ForEach(targets) { target in
                                Text(targetLabel(target)).tag(Optional(target.id))
                            }
                        }
                        .accessibilityIdentifier("counterpartyManage.delete.target")
                    }
                } header: {
                    Text("迁移目标")
                } footer: {
                    Text("只能选择未归档且不是当前对象的其他对象（商家、联系人、其他类型均可作为迁移目标）。迁移后 \(impact.transactions) 笔交易/分账、\(impact.templates) 个模板与 \(impact.recurringRules) 条周期规则将改为目标对象。")
                }
            }

            Section {
                Button(role: .destructive) {
                    showConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Text(impact.hasReferences
                             ? (selectedTarget == nil ? "迁移并删除（请先选择目标）" : "迁移到“\(selectedTarget?.name ?? "")”并删除")
                             : "删除交易对象")
                        Spacer(minLength: 8)
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || (impact.hasReferences && selectedTarget == nil))
                .accessibilityIdentifier("counterpartyManage.delete.confirm")

                if !item.archived {
                    Button {
                        archiveItem(item)
                    } label: {
                        Label("改为归档（保留历史引用）", systemImage: "archivebox.fill")
                    }
                    .disabled(isWorking)
                    .accessibilityIdentifier("counterpartyManage.delete.archive")
                }
            } footer: {
                Text("此操作不可撤销；归档可保留历史交易、分账与结算中的对象展示。")
            }
        }
    }

    private func targetLabel(_ target: Counterparty) -> String {
        "\(target.name)（\(target.kind.title)）"
    }

    private func impactRow(label: String, value: Int, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.subheadline)
                .frame(width: 78, alignment: .leading)
            Text("\(value)")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(value > 0 ? Color.primary : Color.secondary)
            Spacer(minLength: 8)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(value)，\(detail)")
    }

    private var confirmMessage: String {
        guard let item, let impact else { return "" }
        if impact.hasReferences {
            let targetName = selectedTarget?.name ?? "目标交易对象"
            return "将把“\(item.name)”的 \(impact.transactions) 笔交易/分账、\(impact.templates) 个模板与 \(impact.recurringRules) 条周期规则迁移到“\(targetName)”，然后删除原对象。历史金额、笔数与结算状态不变，此操作不可撤销。"
        }
        return "交易对象“\(item.name)”没有引用，删除后不可恢复。"
    }

    private func performDelete(_ item: Counterparty) {
        guard !isWorking, let impact else { return }
        if impact.hasReferences, selectedTargetID == nil {
            errorMessage = "请先选择未归档的目标交易对象。"
            return
        }
        isWorking = true
        errorMessage = nil
        let targetID = impact.hasReferences ? selectedTargetID : nil
        let id = item.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteCounterparty(id: id, migrateTo: targetID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func archiveItem(_ item: Counterparty) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = item.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setCounterpartyArchived(id: id, archived: true)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
