import SwiftUI
import LedgerCore

// MARK: - 分类管理列表

/// 分类管理：收入 / 支出分组、最多两级、图标颜色、归档/恢复、上移下移排序、删除或迁移合并。
///
/// - 无自身 `NavigationStack`（由设置页 `NavigationLink` push）。
/// - 所有写入经 `LedgerStore` 校验；错误展示在列表顶部横幅中且不丢失正在编辑的表单输入。
/// - 系统“未分类”仅可改名/图标/颜色，不能归档、删除或合并。
struct CategoryManagementView: View {
    @Environment(LedgerStore.self) private var store

    @State private var direction: CategoryDirection = .expense
    @State private var activeSheet: CategoryManagementSheet?
    @State private var archivePrompt: CategoryArchivePrompt?
    @State private var errorMessage: String?
    @State private var isWorking = false

    private var directionCategories: [LedgerCore.Category] {
        store.categories.filter { $0.direction == direction }
    }

    private var activeParents: [LedgerCore.Category] {
        directionCategories.filter { $0.parentID == nil && !$0.archived }
    }

    private var archivedRows: [(category: LedgerCore.Category, isChild: Bool)] {
        let archived = directionCategories.filter { $0.archived }
        var rows: [(category: LedgerCore.Category, isChild: Bool)] = []
        for parent in archived where parent.parentID == nil {
            rows.append((parent, false))
            for child in archived where child.parentID == parent.id {
                rows.append((child, true))
            }
        }
        let listed = Set(rows.map { $0.category.id })
        for orphan in archived where !listed.contains(orphan.id) && orphan.parentID != nil {
            rows.append((orphan, true))
        }
        return rows
    }

    private var activeCount: Int {
        store.categories.filter { $0.direction == direction && !$0.archived }.count
    }

    private var archivedCount: Int {
        store.categories.filter { $0.direction == direction && $0.archived }.count
    }

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("categoryManage.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            directionSection
            activeSection
            if !archivedRows.isEmpty {
                archivedSection
            }
            guidanceSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("分类管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    activeSheet = .editor(nil, direction)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isWorking)
                .accessibilityLabel("新增\(direction.title)分类")
                .accessibilityIdentifier("categoryManage.add")
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .editor(let categoryID, let initialDirection):
                CategoryEditorSheet(categoryID: categoryID, initialDirection: initialDirection)
            case .deletion(let categoryID):
                CategoryDeletionSheet(categoryID: categoryID)
            }
        }
        .confirmationDialog(
            archivePrompt?.archived == true ? "归档分类？" : "恢复分类？",
            isPresented: Binding(
                get: { archivePrompt != nil },
                set: { if !$0 { archivePrompt = nil } }
            ),
            titleVisibility: .visible,
            presenting: archivePrompt
        ) { prompt in
            if prompt.archived {
                Button("归档分类", role: .destructive) {
                    toggleArchive(prompt.category, to: true)
                }
            } else {
                Button("恢复分类") {
                    toggleArchive(prompt.category, to: false)
                }
            }
            Button("取消", role: .cancel) { archivePrompt = nil }
        } message: { prompt in
            Text(archivePromptMessage(for: prompt))
        }
    }

    // MARK: - Sections

    private var directionSection: some View {
        Section {
            Picker("分类方向", selection: $direction) {
                ForEach(CategoryDirection.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("categoryManage.directionPicker")
        } header: {
            Text("分类方向")
        } footer: {
            Text("当前显示\(direction.title)分类：启用 \(activeCount) 个，已归档 \(archivedCount) 个。收入与支出分类互相独立，不能混用；子分类必须与父分类同方向。")
        }
    }

    private var activeSection: some View {
        Section {
            if activeParents.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("还没有启用的\(direction.title)分类")
                        .font(.subheadline.weight(.semibold))
                    Text("点击右上角 + 新建分类；同一个父分类下不可重名，最多两级。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(activeParents) { parent in
                    categoryRow(parent, isChild: false)
                    let children = directionCategories.filter { $0.parentID == parent.id && !$0.archived }
                    ForEach(children) { child in
                        categoryRow(child, isChild: true)
                    }
                }
            }
        } header: {
            Text("\(direction.title)分类 · 启用")
        } footer: {
            Text("点按分类可编辑名称、方向、父级、图标与颜色；右侧菜单可上移/下移、归档/恢复、删除或合并。排序按同级顺序生效（store.reorderCategories），同步后跨设备保持同一顺序。")
        }
    }

    private var archivedSection: some View {
        Section {
            ForEach(archivedRows, id: \.category.id) { item in
                categoryRow(item.category, isChild: item.isChild)
            }
        } header: {
            Text("\(direction.title)分类 · 已归档")
        } footer: {
            Text("已归档分类不会出现在新交易选择中，历史交易仍展示原分类并参与统计。归档一级分类会同时归档其子分类；恢复子分类前须先恢复其一级分类。")
        }
    }

    private var guidanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("同名与层级", systemImage: "info.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("同一父级下、同方向的分类名称（去首尾空格、不区分大小写）不能重复；分类最多两级，不能把自己设为父分类，也不能把分类移到二级分类之下。违反时保存会被拒绝并保留你的输入。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label("删除前先迁移", systemImage: "arrow.triangle.branch")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.top, 4)
                Text("被交易、预算、模板或周期规则引用的分类，删除时必须先迁移到同方向、未归档的其他分类（合并），或改为归档；有子分类时须先处理子分类。迁移只改归属，不改历史金额与笔数。")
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
    private func categoryRow(_ category: LedgerCore.Category, isChild: Bool) -> some View {
        let allSiblings = siblings(of: category)
        let siblingIndex = allSiblings.firstIndex(where: { $0.id == category.id })
        let canMoveUp = (siblingIndex ?? 0) > 0
        let canMoveDown = (siblingIndex ?? 0) < allSiblings.count - 1
        let children = store.categories.filter { $0.parentID == category.id && !$0.archived }
        let impact = store.categoryDeletionImpact(id: category.id)
        let parentName = category.parentID.flatMap { id in store.categories.first(where: { $0.id == id })?.name }

        HStack(alignment: .center, spacing: 4) {
            if isChild {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 2, height: 28)
                    .padding(.leading, 8)
                    .accessibilityHidden(true)
            }

            Button {
                guard !isWorking else { return }
                activeSheet = .editor(category.id, category.direction)
            } label: {
                HStack(spacing: 12) {
                    LedgerIconBadge(systemName: category.icon, colorHex: category.colorHex, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(category.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(category.archived ? Color.secondary : Color.primary)
                                .lineLimit(2)
                            if category.isSystem {
                                LedgerBadge("系统", tint: .secondary)
                            }
                            if category.archived {
                                LedgerBadge("已归档", tint: .orange)
                            }
                        }
                        Text(rowSubtitle(
                            category: category,
                            isChild: isChild,
                            siblingIndex: siblingIndex,
                            activeChildCount: children.count,
                            parentName: parentName,
                            impact: impact
                        ))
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
            .accessibilityLabel(rowAccessibilityLabel(
                category: category,
                isChild: isChild,
                siblingIndex: siblingIndex,
                impact: impact
            ))
            .accessibilityHint("编辑分类")
            .accessibilityIdentifier("categoryManage.row.\(category.name)")

            Menu {
                Button {
                    activeSheet = .editor(category.id, category.direction)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }

                if category.isSystem {
                    Divider()
                    Button {
                    } label: {
                        Label("系统“未分类”不可归档或删除", systemImage: "lock.fill")
                    }
                    .disabled(true)
                } else {
                    Button {
                        move(category, offset: -1)
                    } label: {
                        Label("上移", systemImage: "arrow.up")
                    }
                    .disabled(!canMoveUp || isWorking)

                    Button {
                        move(category, offset: 1)
                    } label: {
                        Label("下移", systemImage: "arrow.down")
                    }
                    .disabled(!canMoveDown || isWorking)

                    Divider()

                    Button {
                        archivePrompt = CategoryArchivePrompt(category: category, archived: !category.archived)
                    } label: {
                        Label(
                            category.archived ? "恢复分类" : "归档分类",
                            systemImage: category.archived ? "arrow.uturn.backward.circle.fill" : "archivebox.fill"
                        )
                    }
                    .disabled(isWorking)

                    Button(role: .destructive) {
                        activeSheet = .deletion(category.id)
                    } label: {
                        Label("删除或合并…", systemImage: "trash")
                    }
                    .disabled(isWorking)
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
            .accessibilityLabel("\(category.name) 的操作")
            .accessibilityIdentifier("categoryManage.menu.\(category.name)")
        }
    }

    private func rowSubtitle(
        category: LedgerCore.Category,
        isChild: Bool,
        siblingIndex: Int?,
        activeChildCount: Int,
        parentName: String?,
        impact: CategoryDeletionImpact
    ) -> String {
        var parts: [String] = []
        if isChild {
            if let parentName {
                parts.append("二级 · 父级：\(parentName)")
            } else {
                parts.append("二级")
            }
        } else {
            parts.append(activeChildCount > 0 ? "一级 · \(activeChildCount) 个子分类" : "一级")
        }
        if let siblingIndex {
            parts.append("同级第 \(siblingIndex + 1) 位")
        }
        if impact.hasReferences {
            parts.append(impact.summary)
        }
        return parts.joined(separator: " · ")
    }

    private func rowAccessibilityLabel(
        category: LedgerCore.Category,
        isChild: Bool,
        siblingIndex: Int?,
        impact: CategoryDeletionImpact
    ) -> String {
        var parts: [String] = [category.name]
        parts.append(isChild ? "二级分类" : "一级分类")
        if category.isSystem { parts.append("系统分类") }
        if category.archived { parts.append("已归档") }
        if let siblingIndex { parts.append("同级第 \(siblingIndex + 1) 位") }
        parts.append(impact.summary)
        return parts.joined(separator: "，")
    }

    // MARK: - Actions

    private func siblings(of category: LedgerCore.Category) -> [LedgerCore.Category] {
        // 启用与已归档分区各自排序；避免“上移/下移”与不可见的另一个分区元素互换而看起来没有变化。
        store.categories.filter {
            $0.parentID == category.parentID
                && $0.direction == category.direction
                && $0.archived == category.archived
        }
    }

    private func archivePromptMessage(for prompt: CategoryArchivePrompt) -> String {
        let category = prompt.category
        if prompt.archived {
            let activeChildren = store.categories.filter { $0.parentID == category.id && !$0.archived }.count
            if activeChildren > 0 {
                return "归档“\(category.name)”会同时归档其 \(activeChildren) 个子分类。归档后新交易不能再选择这些分类；历史交易保留原分类并继续参与统计。"
            }
            return "归档“\(category.name)”后，新交易不能再选择该分类；历史交易保留原分类并继续参与统计。可在此页恢复。"
        }
        return "恢复“\(category.name)”后，新交易可再次选择该分类；历史数据不受影响。"
    }

    private func toggleArchive(_ category: LedgerCore.Category, to archived: Bool) {
        guard !isWorking else { return }
        archivePrompt = nil
        errorMessage = nil
        if !archived, let parentID = category.parentID,
           let parent = store.categories.first(where: { $0.id == parentID }), parent.archived {
            errorMessage = "请先恢复一级分类“\(parent.name)”，再恢复该子分类。"
            return
        }
        isWorking = true
        let id = category.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setCategoryArchived(id: id, archived: archived)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func move(_ category: LedgerCore.Category, offset: Int) {
        guard !isWorking else { return }
        let all = siblings(of: category)
        guard let reordered = SettingsSorting.moving(category, in: all, offset: offset, where: { _ in true }) else { return }
        errorMessage = nil
        isWorking = true
        let ids = reordered.map(\.id)
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.reorderCategories(ids)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Sheet / Prompt 模型

private enum CategoryManagementSheet: Identifiable {
    case editor(UUID?, CategoryDirection)
    case deletion(UUID)

    var id: String {
        switch self {
        case .editor(let id, let direction): return "editor-\(id?.uuidString ?? "new")-\(direction.rawValue)"
        case .deletion(let id): return "deletion-\(id.uuidString)"
        }
    }
}

private struct CategoryArchivePrompt: Identifiable {
    let category: LedgerCore.Category
    let archived: Bool
    var id: String { "\(category.id.uuidString)-\(archived)" }
}

// MARK: - 分类编辑

/// 新增/编辑分类（sheet 自带 NavigationStack）。
/// 名称/方向/父级/图标颜色/同级排序；系统分类的方向与父级固定；错误保留输入。
struct CategoryEditorSheet: View {
    let categoryID: UUID?
    let initialDirection: CategoryDirection

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var didLoad = false
    @State private var name = ""
    @State private var direction: CategoryDirection = .expense
    @State private var parentID: UUID?
    @State private var icon = "tag.fill"
    @State private var colorHex = "#FF9500"
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isReordering = false

    private var existing: LedgerCore.Category? {
        guard let categoryID else { return nil }
        return store.categories.first { $0.id == categoryID }
    }

    private var isMissing: Bool {
        categoryID != nil && existing == nil
    }

    private var isSystem: Bool { existing?.isSystem ?? false }

    private var children: [LedgerCore.Category] {
        guard let categoryID else { return [] }
        return store.categories.filter { $0.parentID == categoryID }
    }

    private var siblings: [LedgerCore.Category] {
        let parent = existing?.parentID
        let dir = existing?.direction ?? direction
        let archived = existing?.archived ?? false
        return store.categories.filter { $0.parentID == parent && $0.direction == dir && $0.archived == archived }
    }

    private var siblingIndex: Int? {
        guard let categoryID else { return nil }
        return siblings.firstIndex(where: { $0.id == categoryID })
    }

    private var parentCandidates: [LedgerCore.Category] {
        let editingID = categoryID
        let currentParentID = existing?.parentID
        return store.categories.filter { candidate in
            guard candidate.parentID == nil,
                  candidate.id != editingID,
                  candidate.direction == direction else { return false }
            if candidate.archived {
                // 仅保留“当前父级”，其余已归档父级不可选。
                return candidate.id == currentParentID
            }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !didLoad {
                    LedgerLoadingView(text: "正在准备分类表单…")
                } else if isMissing {
                    LedgerEmptyState(
                        systemImage: "questionmark.folder",
                        title: "分类不存在",
                        message: "该分类可能已被删除，请关闭后重试。"
                    )
                } else {
                    formContent
                }
            }
            .navigationTitle(categoryID == nil ? "新建分类" : "编辑分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("categoryManage.editor.cancel")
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
                    .disabled(isSaving || isReordering || !didLoad || isMissing)
                    .accessibilityIdentifier("categoryManage.editor.save")
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task { loadIfNeeded() }
            .onChange(of: direction) { _, newValue in
                guard didLoad else { return }
                if let currentParent = parentID,
                   let parent = store.categories.first(where: { $0.id == currentParent }),
                   parent.direction != newValue {
                    parentID = nil
                }
            }
        }
    }

    // MARK: - Form

    private var formContent: some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("categoryManage.editor.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if isSystem {
                Section {
                    SettingsNoticeBanner(
                        message: "这是系统“未分类”分类，保证每笔收支始终有合法归属；只能修改名称、图标与颜色，不能归档、删除、合并或变更方向/父级。",
                        style: .info
                    )
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }

            Section {
                TextField("分类名称", text: $name)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("categoryManage.editor.name")
            } header: {
                Text("名称")
            } footer: {
                Text("最多 40 个字符；同一父级、同方向的分类名称不能重复（忽略首尾空格与大小写）。")
            }

            Section {
                Picker("收支方向", selection: $direction) {
                    ForEach(CategoryDirection.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isSystem)
                .accessibilityIdentifier("categoryManage.editor.direction")

                Picker("父分类", selection: $parentID) {
                    Text("无（作为一级分类）").tag(UUID?.none)
                    ForEach(parentCandidates) { candidate in
                        Text(parentLabel(candidate)).tag(Optional(candidate.id))
                    }
                }
                .disabled(isSystem)
                .accessibilityIdentifier("categoryManage.editor.parent")
            } header: {
                Text("层级与方向")
            } footer: {
                Text(parentFooterText)
            }

            Section {
                SettingsIconColorPicker(
                    icon: $icon,
                    colorHex: $colorHex,
                    identifierPrefix: "categoryManage.editor"
                )
            } header: {
                Text("图标与颜色")
            } footer: {
                Text("图标来自 SF Symbols，颜色用于分类列表与统计图表中的标识；不仅靠颜色区分收支方向。")
            }

            sortSection

            Section {
                Button {
                    save()
                } label: {
                    HStack(spacing: 8) {
                        Text(categoryID == nil ? "保存新分类" : "保存修改")
                        Spacer(minLength: 8)
                        if isSaving { ProgressView() }
                    }
                }
                .disabled(isSaving || isReordering || !didLoad)
                .accessibilityIdentifier("categoryManage.editor.saveInline")
            } footer: {
                Text("保存失败时不会关闭本页，已填写的名称、选择与排序均会保留，可修改后重试。")
            }
        }
    }

    @ViewBuilder
    private var sortSection: some View {
        if let existing, let index = siblingIndex {
            Section {
                HStack {
                    Text("同级排序")
                    Spacer(minLength: 8)
                    Text("第 \(index + 1) / \(siblings.count) 位")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Button {
                        moveSibling(existing, offset: -1)
                    } label: {
                        Label("上移一位", systemImage: "arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .disabled(index <= 0 || isSaving || isReordering)
                    .accessibilityIdentifier("categoryManage.editor.moveUp")

                    Button {
                        moveSibling(existing, offset: 1)
                    } label: {
                        Label("下移一位", systemImage: "arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .disabled(index >= siblings.count - 1 || isSaving || isReordering)
                    .accessibilityIdentifier("categoryManage.editor.moveDown")
                }
            } header: {
                Text("排序")
            } footer: {
                Text("排序调用 store.reorderCategories，只调整同级分类的展示顺序；不会影响交易归属、金额或统计口径。新建分类默认排在同类末尾，可在列表中上移/下移。")
            }
        } else {
            Section {
                Text(categoryID == nil ? "新分类保存后会排在同类末尾，可在分类列表中用“上移/下移”调整顺序。" : "当前分类暂无同级排序信息。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("排序")
            }
        }
    }

    private var parentFooterText: String {
        if isSystem {
            return "系统“未分类”固定为其收支方向的一级分类，用于兜底归类，不能变更父级。"
        }
        if !children.isEmpty {
            return "该一级分类仍有 \(children.count) 个子分类，不能改为二级分类；请先迁移或归档子分类。"
        }
        return "留为“无”即一级分类；选择父分类后成为二级分类。最多两级，子分类必须与父分类同方向；已归档父级不能接收新子分类。"
    }

    private func parentLabel(_ candidate: LedgerCore.Category) -> String {
        if candidate.archived {
            return "\(candidate.name)（已归档）"
        }
        if candidate.isSystem {
            return "\(candidate.name)（系统）"
        }
        return candidate.name
    }

    // MARK: - Load / Save / Reorder

    private func loadIfNeeded() {
        guard !didLoad else { return }
        if let existing {
            name = existing.name
            direction = existing.direction
            parentID = existing.parentID
            icon = existing.icon
            colorHex = existing.colorHex
        } else {
            direction = initialDirection
            parentID = nil
            icon = "tag.fill"
            colorHex = initialDirection == .expense ? "#FF9500" : "#34C759"
        }
        didLoad = true
    }

    private func save() {
        guard !isSaving, !isReordering else { return }
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        let editingID = categoryID
        let candidateDirection = direction
        let candidateParentID = parentID
        let candidateIcon = icon
        let candidateColorHex = colorHex
        Task { @MainActor in
            defer { isSaving = false }
            do {
                if let editingID {
                    guard var candidate = store.categories.first(where: { $0.id == editingID }) else {
                        errorMessage = "分类不存在，可能已被删除。"
                        return
                    }
                    candidate.name = trimmed
                    candidate.direction = candidateDirection
                    candidate.parentID = candidateParentID
                    candidate.icon = candidateIcon
                    candidate.colorHex = candidateColorHex
                    _ = try await store.updateCategory(candidate)
                } else {
                    let newCategory = LedgerCore.Category(
                        name: trimmed,
                        direction: candidateDirection,
                        parentID: candidateParentID,
                        icon: candidateIcon,
                        colorHex: candidateColorHex
                    )
                    _ = try await store.addCategory(newCategory)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func moveSibling(_ category: LedgerCore.Category, offset: Int) {
        guard !isReordering, !isSaving else { return }
        let all = siblings
        guard let reordered = SettingsSorting.moving(category, in: all, offset: offset, where: { _ in true }) else { return }
        errorMessage = nil
        isReordering = true
        let ids = reordered.map(\.id)
        Task { @MainActor in
            defer { isReordering = false }
            do {
                try await store.reorderCategories(ids)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 删除 / 合并分类

/// 删除或迁移合并分类（sheet 自带 NavigationStack）。
///
/// - 展示 `store.categoryDeletionImpact` 影响范围；
/// - 被引用时必须选择同方向、未归档的迁移目标；有子分类时必须先处理子分类，或归档；
/// - 系统“未分类”不可进入本页（入口已隐藏，store 仍会拒绝）。
struct CategoryDeletionSheet: View {
    let categoryID: UUID

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTargetID: UUID?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var showConfirm = false

    private var category: LedgerCore.Category? {
        store.categories.first { $0.id == categoryID }
    }

    private var impact: CategoryDeletionImpact? {
        category.map { store.categoryDeletionImpact(id: $0.id) }
    }

    private var targets: [LedgerCore.Category] {
        guard let category else { return [] }
        return store.categories.filter {
            $0.id != category.id && $0.direction == category.direction && !$0.archived
        }
    }

    private var selectedTarget: LedgerCore.Category? {
        guard let selectedTargetID else { return nil }
        return targets.first { $0.id == selectedTargetID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let category, let impact {
                    formContent(category: category, impact: impact)
                } else {
                    LedgerEmptyState(
                        systemImage: "questionmark.folder",
                        title: "分类不存在",
                        message: "该分类可能已被删除，请关闭后重试。"
                    )
                }
            }
            .navigationTitle("删除或合并分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isWorking)
                        .accessibilityIdentifier("categoryManage.delete.cancel")
                }
            }
            .interactiveDismissDisabled(isWorking)
            .confirmationDialog(
                "确认删除分类？",
                isPresented: $showConfirm,
                titleVisibility: .visible,
                presenting: category
            ) { item in
                Button(confirmButtonTitle(impact: impact), role: .destructive) {
                    performDelete(item)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(confirmMessage)
            }
        }
    }

    @ViewBuilder
    private func formContent(category: LedgerCore.Category, impact: CategoryDeletionImpact) -> some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("categoryManage.delete.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                HStack(spacing: 12) {
                    LedgerIconBadge(systemName: category.icon, colorHex: category.colorHex, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(category.name)
                                .font(.headline)
                            LedgerBadge(category.direction.title, tint: category.direction == .expense ? .orange : .green)
                            if category.isSystem { LedgerBadge("系统", tint: .secondary) }
                            if category.archived { LedgerBadge("已归档", tint: .orange) }
                        }
                        Text(category.isSystem ? "系统“未分类”由系统维护，不能删除或合并。" : "删除/合并会将该分类从有效分类中移除。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                impactRow(label: "子分类", value: impact.children, detail: "一级分类下的二级分类")
                impactRow(label: "交易", value: impact.transactions, detail: "引用该分类的有效交易")
                impactRow(label: "预算", value: impact.budgets, detail: "绑定该分类的预算计划")
                impactRow(label: "模板", value: impact.templates, detail: "默认分类引用该分类的模板")
                impactRow(label: "周期规则", value: impact.recurringRules, detail: "模板快照引用该分类的周期规则")
            } header: {
                Text("影响范围（store.categoryDeletionImpact）")
            } footer: {
                Text(impact.hasReferences
                     ? "该分类仍被引用。删除前必须选择一个同方向且未归档的目标分类进行迁移；迁移只改归属，不改历史金额、笔数、退款快照或关联关系。也可以改为归档。"
                     : "该分类当前没有被交易、预算、模板或周期规则引用，可以直接删除；删除后不可恢复。")
            }

            if category.isSystem {
                Section {
                    SettingsNoticeBanner(message: "系统“未分类”是每笔收支的兜底分类，store 会拒绝删除、合并或归档。请关闭本页。", style: .warning)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            } else if impact.children > 0 {
                Section {
                    Text("该分类还有 \(impact.children) 个子分类。请先在分类列表中迁移或归档这些子分类；也可以直接归档当前分类（会连同子分类一起归档，历史保留）。")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    if !category.archived {
                        Button {
                            archiveCategory(category)
                        } label: {
                            Label("归档该分类及其子分类", systemImage: "archivebox.fill")
                        }
                        .disabled(isWorking)
                        .accessibilityIdentifier("categoryManage.delete.archive")
                    }
                } header: {
                    Text("仍有子分类，暂不能删除")
                } footer: {
                    Text("归档后新交易不能再选择该分类；历史交易保留原分类并继续参与统计，可随时恢复。")
                }
            } else {
                if impact.hasReferences {
                    targetSection(category: category, impact: impact)
                }
                Section {
                    if impact.hasReferences {
                        Button(role: .destructive) {
                            showConfirm = true
                        } label: {
                            HStack(spacing: 8) {
                                Text(selectedTarget == nil ? "迁移并删除分类（请先选择目标）" : "迁移到“\(selectedTarget?.name ?? "")”并删除")
                                Spacer(minLength: 8)
                                if isWorking { ProgressView() }
                            }
                        }
                        .disabled(isWorking || selectedTarget == nil)
                        .accessibilityIdentifier("categoryManage.delete.confirm")
                    } else {
                        Button(role: .destructive) {
                            showConfirm = true
                        } label: {
                            HStack(spacing: 8) {
                                Text("删除分类")
                                Spacer(minLength: 8)
                                if isWorking { ProgressView() }
                            }
                        }
                        .disabled(isWorking)
                        .accessibilityIdentifier("categoryManage.delete.confirm")
                    }

                    if !category.archived {
                        Button {
                            archiveCategory(category)
                        } label: {
                            Label("改为归档（保留历史引用）", systemImage: "archivebox.fill")
                        }
                        .disabled(isWorking)
                        .accessibilityIdentifier("categoryManage.delete.archive")
                    }
                } footer: {
                    if impact.hasReferences {
                        Text("迁移并删除后，受影响的交易会生成新的修订并指向目标分类；模板与周期快照同步迁移。此操作不可撤销，历史修订仍保留在记录历史中。")
                    } else {
                        Text("直接删除后，该分类从分类列表与选择器中消失，不可恢复。")
                    }
                }
            }
        }
    }

    private func targetSection(category: LedgerCore.Category, impact: CategoryDeletionImpact) -> some View {
        Section {
            if targets.isEmpty {
                Text("没有可用的同方向目标分类（不能迁移到已归档分类）。请先新建或恢复一个\(category.direction.title)分类，或改为归档。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("迁移到", selection: $selectedTargetID) {
                    Text("请选择同方向目标分类").tag(UUID?.none)
                    ForEach(targets) { target in
                        Text(targetLabel(target)).tag(Optional(target.id))
                    }
                }
                .accessibilityIdentifier("categoryManage.delete.target")
            }
        } header: {
            Text("迁移目标")
        } footer: {
            Text("只能选择同一方向（\(category.direction.title)）、未归档且不是当前分类的目标。目标可以是系统“未分类”。迁移后 \(impact.transactions) 笔交易、\(impact.budgets) 个预算、\(impact.templates) 个模板与 \(impact.recurringRules) 条周期规则将改为目标分类。")
        }
    }

    private func targetLabel(_ target: LedgerCore.Category) -> String {
        var parts: [String] = []
        if let parentID = target.parentID, let parent = store.categories.first(where: { $0.id == parentID }) {
            parts.append("\(parent.name) / \(target.name)")
        } else {
            parts.append(target.name)
        }
        if target.isSystem { parts.append("系统未分类") }
        return parts.joined(separator: " · ")
    }

    private func impactRow(label: String, value: Int, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.subheadline)
                .frame(width: 64, alignment: .leading)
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
        guard let category, let impact else { return "" }
        if impact.children > 0 {
            return "分类“\(category.name)”仍有子分类，删除会被 store 拒绝。请先处理子分类或归档。"
        }
        if impact.hasReferences {
            let targetName = selectedTarget?.name ?? "目标分类"
            return "将把“\(category.name)”的 \(impact.transactions) 笔交易、\(impact.budgets) 个预算、\(impact.templates) 个模板与 \(impact.recurringRules) 条周期规则迁移到“\(targetName)”，然后删除原分类。历史金额与笔数不变，此操作不可撤销。"
        }
        return "分类“\(category.name)”没有引用，删除后不可恢复。"
    }

    private func confirmButtonTitle(impact: CategoryDeletionImpact?) -> String {
        if let impact, impact.hasReferences {
            return "迁移并删除"
        }
        return "删除分类"
    }

    private func performDelete(_ category: LedgerCore.Category) {
        guard !isWorking, let impact else { return }
        if impact.children > 0 {
            errorMessage = "该分类仍有子分类，不能删除；请先处理子分类或归档。"
            return
        }
        if impact.hasReferences, selectedTargetID == nil {
            errorMessage = "请先选择同方向、未归档的目标分类。"
            return
        }
        isWorking = true
        errorMessage = nil
        let targetID = impact.hasReferences ? selectedTargetID : nil
        let id = category.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteCategory(id: id, migrateTo: targetID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func archiveCategory(_ category: LedgerCore.Category) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = category.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setCategoryArchived(id: id, archived: true)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
