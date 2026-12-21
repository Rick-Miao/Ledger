import SwiftUI
import LedgerCore

// MARK: - 标签管理列表

/// 标签管理：新增、改名、颜色、归档/恢复、上移下移排序、删除或迁移合并。
///
/// - 无自身 `NavigationStack`（由设置页 push）。
/// - 标签是多选、非互斥的：同一交易可同时带多个标签，标签统计合计可能超过总消费。
struct TagManagementView: View {
    @Environment(LedgerStore.self) private var store

    @State private var activeSheet: TagManagementSheet?
    @State private var archivePrompt: TagArchivePrompt?
    @State private var errorMessage: String?
    @State private var isWorking = false

    private var activeTags: [LedgerCore.Tag] {
        store.tags.filter { !$0.archived }
    }

    private var archivedTags: [LedgerCore.Tag] {
        store.tags.filter { $0.archived }
    }

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("tagManage.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                if activeTags.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("还没有标签")
                            .font(.subheadline.weight(.semibold))
                        Text("点击右上角 + 新建标签，之后可在交易中多选使用。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(activeTags) { tag in
                        tagRow(tag, isArchivedSection: false)
                    }
                }
            } header: {
                Text("标签 · 启用（\(activeTags.count)）")
            } footer: {
                Text("点按标签可改名与颜色；右侧菜单可上移/下移、归档/恢复、删除或合并。标签可多选、非互斥：同一交易会分别出现在每个标签的统计下，各标签合计可能超过总消费。")
            }

            if !archivedTags.isEmpty {
                Section {
                    ForEach(archivedTags) { tag in
                        tagRow(tag, isArchivedSection: true)
                    }
                } header: {
                    Text("标签 · 已归档（\(archivedTags.count)）")
                } footer: {
                    Text("已归档标签不会出现在新交易选择中；历史交易仍保留该标签并参与标签统计。可随时恢复。")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("标签不是互斥分类", systemImage: "info.circle")
                        .font(.subheadline.weight(.semibold))
                    Text("一笔交易可以同时设置多个标签。标签统计会分别计入每个标签，因此各标签合计可能大于总支出，不能把标签合计当作总消费或用于可求和饼图。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("删除前先迁移", systemImage: "arrow.triangle.branch")
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 4)
                    Text("被交易、模板或周期规则引用的标签，删除时必须迁移到其他未归档标签，或改为归档；迁移后原标签从引用处移除，若一笔交易同时带原标签与目标标签则自动去重，金额与笔数不变。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.clear)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("标签管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    activeSheet = .editor(nil)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isWorking)
                .accessibilityLabel("新建标签")
                .accessibilityIdentifier("tagManage.add")
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .editor(let tagID):
                TagEditorSheet(tagID: tagID)
            case .deletion(let tagID):
                TagDeletionSheet(tagID: tagID)
            }
        }
        .confirmationDialog(
            archivePrompt?.archived == true ? "归档标签？" : "恢复标签？",
            isPresented: Binding(
                get: { archivePrompt != nil },
                set: { if !$0 { archivePrompt = nil } }
            ),
            titleVisibility: .visible,
            presenting: archivePrompt
        ) { prompt in
            if prompt.archived {
                Button("归档标签", role: .destructive) {
                    toggleArchive(prompt.tag, to: true)
                }
            } else {
                Button("恢复标签") {
                    toggleArchive(prompt.tag, to: false)
                }
            }
            Button("取消", role: .cancel) { archivePrompt = nil }
        } message: { prompt in
            if prompt.archived {
                Text("归档“\(prompt.tag.name)”后，新交易不能再选择该标签；历史交易仍保留该标签并参与标签统计。可在此页恢复。")
            } else {
                Text("恢复“\(prompt.tag.name)”后，新交易可再次选择该标签；历史数据不受影响。")
            }
        }
    }

    // MARK: - Row

    @ViewBuilder
    private func tagRow(_ tag: LedgerCore.Tag, isArchivedSection: Bool) -> some View {
        let allSiblings = siblings(of: tag)
        let siblingIndex = allSiblings.firstIndex(where: { $0.id == tag.id })
        let canMoveUp = (siblingIndex ?? 0) > 0
        let canMoveDown = (siblingIndex ?? 0) < allSiblings.count - 1
        let impact = store.tagDeletionImpact(id: tag.id)

        HStack(alignment: .center, spacing: 4) {
            Button {
                guard !isWorking else { return }
                activeSheet = .editor(tag.id)
            } label: {
                HStack(spacing: 12) {
                    LedgerIconBadge(systemName: "tag.fill", colorHex: tag.colorHex, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(tag.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(tag.archived ? Color.secondary : Color.primary)
                                .lineLimit(2)
                            if tag.archived {
                                LedgerBadge("已归档", tint: .orange)
                            }
                        }
                        Text(tagSubtitle(tag: tag, siblingIndex: siblingIndex, impact: impact))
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
            .accessibilityLabel(tagAccessibilityLabel(tag: tag, siblingIndex: siblingIndex, impact: impact))
            .accessibilityHint("编辑标签")
            .accessibilityIdentifier("tagManage.row.\(tag.name)")

            Menu {
                Button {
                    activeSheet = .editor(tag.id)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }

                Button {
                    move(tag, offset: -1)
                } label: {
                    Label("上移", systemImage: "arrow.up")
                }
                .disabled(!canMoveUp || isWorking)

                Button {
                    move(tag, offset: 1)
                } label: {
                    Label("下移", systemImage: "arrow.down")
                }
                .disabled(!canMoveDown || isWorking)

                Divider()

                Button {
                    archivePrompt = TagArchivePrompt(tag: tag, archived: !tag.archived)
                } label: {
                    Label(
                        tag.archived ? "恢复标签" : "归档标签",
                        systemImage: tag.archived ? "arrow.uturn.backward.circle.fill" : "archivebox.fill"
                    )
                }
                .disabled(isWorking)

                Button(role: .destructive) {
                    activeSheet = .deletion(tag.id)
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
            .accessibilityLabel("\(tag.name) 的操作")
            .accessibilityIdentifier("tagManage.menu.\(tag.name)")
        }
    }

    private func tagSubtitle(tag: LedgerCore.Tag, siblingIndex: Int?, impact: TagDeletionImpact) -> String {
        var parts: [String] = []
        parts.append(impact.transactions > 0 ? "\(impact.transactions) 笔交易" : "暂无交易使用")
        if impact.templates > 0 { parts.append("\(impact.templates) 个模板") }
        if impact.recurringRules > 0 { parts.append("\(impact.recurringRules) 条周期规则") }
        if let siblingIndex { parts.append("同级第 \(siblingIndex + 1) 位") }
        return parts.joined(separator: " · ")
    }

    private func tagAccessibilityLabel(tag: LedgerCore.Tag, siblingIndex: Int?, impact: TagDeletionImpact) -> String {
        var parts: [String] = [tag.name]
        if tag.archived { parts.append("已归档") }
        if impact.transactions > 0 { parts.append("\(impact.transactions) 笔交易使用") } else { parts.append("暂无交易使用") }
        if let siblingIndex { parts.append("同级第 \(siblingIndex + 1) 位") }
        return parts.joined(separator: "，")
    }

    // MARK: - Actions

    private func siblings(of tag: LedgerCore.Tag) -> [LedgerCore.Tag] {
        // 启用与已归档分区各自排序；排序只影响当前分区内的展示顺序。
        store.tags.filter { $0.archived == tag.archived }
    }

    private func toggleArchive(_ tag: LedgerCore.Tag, to archived: Bool) {
        guard !isWorking else { return }
        archivePrompt = nil
        errorMessage = nil
        isWorking = true
        let id = tag.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setTagArchived(id: id, archived: archived)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func move(_ tag: LedgerCore.Tag, offset: Int) {
        guard !isWorking else { return }
        let all = siblings(of: tag)
        guard let reordered = SettingsSorting.moving(tag, in: all, offset: offset, where: { _ in true }) else { return }
        errorMessage = nil
        isWorking = true
        let ids = reordered.map(\.id)
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.reorderTags(ids)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Sheet / Prompt 模型

private enum TagManagementSheet: Identifiable {
    case editor(UUID?)
    case deletion(UUID)

    var id: String {
        switch self {
        case .editor(let id): return "editor-\(id?.uuidString ?? "new")"
        case .deletion(let id): return "deletion-\(id.uuidString)"
        }
    }
}

private struct TagArchivePrompt: Identifiable {
    let tag: LedgerCore.Tag
    let archived: Bool
    var id: String { "\(tag.id.uuidString)-\(archived)" }
}

// MARK: - 标签编辑

/// 新增/编辑标签（sheet 自带 NavigationStack）：名称、颜色、同级排序；错误保留输入。
struct TagEditorSheet: View {
    let tagID: UUID?

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var didLoad = false
    @State private var name = ""
    @State private var colorHex = "#5856D6"
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isReordering = false

    private var existing: LedgerCore.Tag? {
        guard let tagID else { return nil }
        return store.tags.first { $0.id == tagID }
    }

    private var isMissing: Bool { tagID != nil && existing == nil }

    private var siblings: [LedgerCore.Tag] {
        let archived = existing?.archived ?? false
        return store.tags.filter { $0.archived == archived }
    }

    private var siblingIndex: Int? {
        guard let tagID else { return nil }
        return siblings.firstIndex(where: { $0.id == tagID })
    }

    var body: some View {
        NavigationStack {
            Group {
                if !didLoad {
                    LedgerLoadingView(text: "正在准备标签表单…")
                } else if isMissing {
                    LedgerEmptyState(
                        systemImage: "questionmark.tag",
                        title: "标签不存在",
                        message: "该标签可能已被删除，请关闭后重试。"
                    )
                } else {
                    formContent
                }
            }
            .navigationTitle(tagID == nil ? "新建标签" : "编辑标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("tagManage.editor.cancel")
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
                    .accessibilityIdentifier("tagManage.editor.save")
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
                        .accessibilityIdentifier("tagManage.editor.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("标签名称", text: $name)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("tagManage.editor.name")
            } header: {
                Text("名称")
            } footer: {
                Text("最多 30 个字符；标签名称不能重复（忽略首尾空格与大小写）。改名只影响展示，历史引用通过稳定 ID 保持不变。")
            }

            Section {
                SettingsColorSwatchPicker(colorHex: $colorHex, identifierPrefix: "tagManage.editor")
            } header: {
                Text("颜色")
            } footer: {
                Text("颜色用于标签列表与统计中的标识；不单独承担含义。")
            }

            sortSection

            Section {
                Button {
                    save()
                } label: {
                    HStack(spacing: 8) {
                        Text(tagID == nil ? "保存新标签" : "保存修改")
                        Spacer(minLength: 8)
                        if isSaving { ProgressView() }
                    }
                }
                .disabled(isSaving || isReordering || !didLoad)
                .accessibilityIdentifier("tagManage.editor.saveInline")
            } footer: {
                Text("保存失败时不会关闭本页，已填写的名称与颜色会保留，可修改后重试。")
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
                    .accessibilityIdentifier("tagManage.editor.moveUp")

                    Button {
                        moveSibling(existing, offset: 1)
                    } label: {
                        Label("下移一位", systemImage: "arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .disabled(index >= siblings.count - 1 || isSaving || isReordering)
                    .accessibilityIdentifier("tagManage.editor.moveDown")
                }
            } header: {
                Text("排序")
            } footer: {
                Text("排序调用 store.reorderTags，仅调整标签展示顺序（启用与已归档各自排序），不影响交易关联或统计。新标签默认排在末尾。")
            }
        } else {
            Section {
                Text(tagID == nil ? "新标签保存后会排在启用标签末尾，可在标签列表中用“上移/下移”调整顺序。" : "当前标签暂无排序信息。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("排序")
            }
        }
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        if let existing {
            name = existing.name
            colorHex = existing.colorHex
        } else {
            name = ""
            colorHex = "#5856D6"
        }
        didLoad = true
    }

    private func save() {
        guard !isSaving, !isReordering else { return }
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateColor = colorHex
        isSaving = true
        let editingID = tagID
        Task { @MainActor in
            defer { isSaving = false }
            do {
                if let editingID {
                    guard var candidate = store.tags.first(where: { $0.id == editingID }) else {
                        errorMessage = "标签不存在，可能已被删除。"
                        return
                    }
                    candidate.name = trimmed
                    candidate.colorHex = candidateColor
                    _ = try await store.updateTag(candidate)
                } else {
                    _ = try await store.addTag(LedgerCore.Tag(name: trimmed, colorHex: candidateColor))
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func moveSibling(_ tag: LedgerCore.Tag, offset: Int) {
        guard !isReordering, !isSaving else { return }
        let all = siblings
        guard let reordered = SettingsSorting.moving(tag, in: all, offset: offset, where: { _ in true }) else { return }
        errorMessage = nil
        isReordering = true
        let ids = reordered.map(\.id)
        Task { @MainActor in
            defer { isReordering = false }
            do {
                try await store.reorderTags(ids)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 删除 / 合并标签

/// 删除或迁移合并标签（sheet 自带 NavigationStack）；展示 `tagDeletionImpact` 影响范围。
struct TagDeletionSheet: View {
    let tagID: UUID

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTargetID: UUID?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var showConfirm = false

    private var tag: LedgerCore.Tag? {
        store.tags.first { $0.id == tagID }
    }

    private var impact: TagDeletionImpact? {
        tag.map { store.tagDeletionImpact(id: $0.id) }
    }

    private var targets: [LedgerCore.Tag] {
        guard let tag else { return [] }
        return store.tags.filter { $0.id != tag.id && !$0.archived }
    }

    private var selectedTarget: LedgerCore.Tag? {
        guard let selectedTargetID else { return nil }
        return targets.first { $0.id == selectedTargetID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let tag, let impact {
                    formContent(tag: tag, impact: impact)
                } else {
                    LedgerEmptyState(
                        systemImage: "questionmark.tag",
                        title: "标签不存在",
                        message: "该标签可能已被删除，请关闭后重试。"
                    )
                }
            }
            .navigationTitle("删除或合并标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isWorking)
                        .accessibilityIdentifier("tagManage.delete.cancel")
                }
            }
            .interactiveDismissDisabled(isWorking)
            .confirmationDialog(
                "确认删除标签？",
                isPresented: $showConfirm,
                titleVisibility: .visible,
                presenting: tag
            ) { item in
                Button(impact?.hasReferences == true ? "迁移并删除" : "删除标签", role: .destructive) {
                    performDelete(item)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(confirmMessage)
            }
        }
    }

    @ViewBuilder
    private func formContent(tag: LedgerCore.Tag, impact: TagDeletionImpact) -> some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("tagManage.delete.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                HStack(spacing: 12) {
                    LedgerIconBadge(systemName: "tag.fill", colorHex: tag.colorHex, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(tag.name)
                                .font(.headline)
                            if tag.archived { LedgerBadge("已归档", tint: .orange) }
                        }
                        Text(impact.hasReferences ? "该标签仍被引用，删除前必须迁移或归档。" : "该标签当前没有被引用，可直接删除。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                impactRow(label: "交易", value: impact.transactions, detail: "含该标签的有效交易")
                impactRow(label: "模板", value: impact.templates, detail: "默认草稿含该标签的模板")
                impactRow(label: "周期规则", value: impact.recurringRules, detail: "模板快照含该标签的周期规则")
            } header: {
                Text("影响范围（store.tagDeletionImpact）")
            } footer: {
                Text(impact.hasReferences
                     ? "删除前必须选择一个未归档的其他标签作为迁移目标；迁移只改标签归属，不改交易金额、笔数或日期。若一笔交易同时含原标签与目标标签，迁移后只保留一个（去重）。"
                     : "该标签当前没有被交易、模板或周期规则引用，可以直接删除；删除后不可恢复。也可以改为归档以保留历史。")
            }

            if impact.hasReferences {
                Section {
                    if targets.isEmpty {
                        Text("没有可用的目标标签（不能迁移到已归档标签）。请先新建或恢复一个标签，或改为归档。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Picker("迁移到", selection: $selectedTargetID) {
                            Text("请选择目标标签").tag(UUID?.none)
                            ForEach(targets) { target in
                                Text(target.name).tag(Optional(target.id))
                            }
                        }
                        .accessibilityIdentifier("tagManage.delete.target")
                    }
                } header: {
                    Text("迁移目标")
                } footer: {
                    Text("只能选择未归档且不是当前标签的目标。迁移后 \(impact.transactions) 笔交易、\(impact.templates) 个模板与 \(impact.recurringRules) 条周期规则将改为目标标签。")
                }
            }

            Section {
                Button(role: .destructive) {
                    showConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Text(impact.hasReferences
                             ? (selectedTarget == nil ? "迁移并删除标签（请先选择目标）" : "迁移到“\(selectedTarget?.name ?? "")”并删除")
                             : "删除标签")
                        Spacer(minLength: 8)
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || (impact.hasReferences && selectedTarget == nil))
                .accessibilityIdentifier("tagManage.delete.confirm")

                if !tag.archived {
                    Button {
                        archiveTag(tag)
                    } label: {
                        Label("改为归档（保留历史引用）", systemImage: "archivebox.fill")
                    }
                    .disabled(isWorking)
                    .accessibilityIdentifier("tagManage.delete.archive")
                }
            } footer: {
                Text("此操作不可撤销；归档可保留历史交易中的标签展示与统计。")
            }
        }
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
        guard let tag, let impact else { return "" }
        if impact.hasReferences {
            let targetName = selectedTarget?.name ?? "目标标签"
            return "将把“\(tag.name)”的 \(impact.transactions) 笔交易、\(impact.templates) 个模板与 \(impact.recurringRules) 条周期规则迁移到“\(targetName)”，然后删除原标签。历史金额与笔数不变，此操作不可撤销。"
        }
        return "标签“\(tag.name)”没有引用，删除后不可恢复。"
    }

    private func performDelete(_ tag: LedgerCore.Tag) {
        guard !isWorking, let impact else { return }
        if impact.hasReferences, selectedTargetID == nil {
            errorMessage = "请先选择未归档的目标标签。"
            return
        }
        isWorking = true
        errorMessage = nil
        let targetID = impact.hasReferences ? selectedTargetID : nil
        let id = tag.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteTag(id: id, migrateTo: targetID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func archiveTag(_ tag: LedgerCore.Tag) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = tag.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setTagArchived(id: id, archived: true)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
