import SwiftUI
import LedgerCore

/// 快速记账模板管理：启用/停用、排序（上移/下移）、新建/编辑、删除、使用模板。
/// 无自身 NavigationStack（从 BillsView 或其它已包 NavigationStack 的入口 push）。
struct TemplatesView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    /// 在模板管理 sheet 中（如交易编辑器内修复模板）不允许直接“使用”，避免与当前 sheet 冲突。
    var allowsUse: Bool = true

    @State private var editingTemplate: TransactionTemplate?
    @State private var isCreating = false
    @State private var deleteCandidate: TransactionTemplate?
    @State private var errorMessage: String?
    @State private var workingTemplateID: UUID?

    private var templates: [TransactionTemplate] {
        store.projection.templates.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }

    var body: some View {
        List {
            if store.isLoading && !store.isReady {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载模板…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                }
            } else if let loadError = store.loadError, !store.isReady {
                Section {
                    TxErrorBanner(message: "加载账本失败：\(loadError)", retryTitle: "重试") {
                        Task { await store.refresh() }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            } else if templates.isEmpty {
                Section {
                    TxEmptyStateView(
                        systemImage: "square.on.square",
                        title: "还没有快速记账模板",
                        message: "把常用的午餐、房租、工资、转账等存为模板，记账时一键预填字段，仍须你确认后保存才会入账。",
                        actionTitle: "新建模板",
                        action: { isCreating = true }
                    )
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("templates.empty")
                }
                .listRowInsets(EdgeInsets())
            } else {
                Section {
                    ForEach(Array(templates.enumerated()), id: \.element.id) { index, template in
                        templateRow(template, index: index)
                            .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 12))
                    }
                } header: {
                    Text("共 \(templates.count) 个模板 · 已启用 \(store.activeTemplates.count) 个")
                } footer: {
                    Text("停用的模板不会出现在 Dashboard 快捷入口；排序用于 Dashboard 与模板列表。模板只保存预填字段，使用时打开预填草稿并由你确认保存；引用失效时必须修复，系统不会自动替换账户或分类。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("快速记账模板")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isCreating = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建模板")
                .accessibilityIdentifier("templates.add")
            }
        }
        .sheet(isPresented: $isCreating) {
            TemplateEditorSheet()
        }
        .sheet(item: $editingTemplate) { template in
            TemplateEditorSheet(templateID: template.id)
        }
        .confirmationDialog(
            "删除模板？",
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteCandidate
        ) { template in
            Button("删除“\(template.name)”", role: .destructive) {
                deleteTemplate(template)
            }
            .accessibilityIdentifier("templates.confirmDelete")
            Button("取消", role: .cancel) { deleteCandidate = nil }
        } message: { template in
            Text("删除模板不会影响已生成的交易与周期规则快照；删除后不可恢复（可重新创建）。如果只想从快捷入口隐藏，可关闭“启用”。")
        }
        .alert(
            "操作未完成",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(TxFormat.privacySafe(errorMessage ?? "", hidden: services.isAmountHidden))
        }
    }

    // MARK: - Row

    private func templateRow(_ template: TransactionTemplate, index: Int) -> some View {
        let issues = templateIssues(template)
        let hidden = services.isAmountHidden
        let isWorking = workingTemplateID == template.id
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                editingTemplate = template
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(TxPresentation.kindTint(template.defaultDraft.kind).opacity(0.16))
                            .frame(width: 38, height: 38)
                        Image(systemName: TxPresentation.kindSymbol(template.defaultDraft.kind))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(TxPresentation.kindTint(template.defaultDraft.kind))
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(template.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(template.defaultDraft.kind.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                            if template.archived {
                                Text("已停用")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(.tertiarySystemFill), in: Capsule())
                            }
                        }
                        Text(templateSummary(template, hidden: hidden))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(rowAccessibilityLabel(template, issues: issues, hidden: hidden))
            .accessibilityIdentifier("templates.row.\(template.id.uuidString)")

            if !issues.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("引用失效，需修复")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(issues.prefix(3).joined(separator: "；"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("修复") {
                        editingTemplate = template
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("templates.fix.\(template.id.uuidString)")
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Toggle("启用", isOn: Binding(
                    get: { !template.archived },
                    set: { newValue in
                        setArchived(template, archived: !newValue)
                    }
                ))
                .labelsHidden()
                .disabled(isWorking)
                .accessibilityLabel(template.archived ? "启用模板“\(template.name)”" : "停用模板“\(template.name)”")
                .accessibilityIdentifier("templates.toggle.\(template.id.uuidString)")
                Text(template.archived ? "已停用" : "已启用")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                Button {
                    move(template, offset: -1)
                } label: {
                    Image(systemName: "arrow.up")
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(index == 0 || isWorking)
                .accessibilityLabel("上移“\(template.name)”")
                .accessibilityIdentifier("templates.moveUp.\(template.id.uuidString)")

                Button {
                    move(template, offset: 1)
                } label: {
                    Image(systemName: "arrow.down")
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(index >= templates.count - 1 || isWorking)
                .accessibilityLabel("下移“\(template.name)”")
                .accessibilityIdentifier("templates.moveDown.\(template.id.uuidString)")

                Button(role: .destructive) {
                    deleteCandidate = template
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isWorking)
                .accessibilityLabel("删除模板“\(template.name)”")
                .accessibilityIdentifier("templates.delete.\(template.id.uuidString)")
            }

            if allowsUse {
                HStack(spacing: 8) {
                    if issues.isEmpty {
                        Button {
                            useTemplate(template)
                        } label: {
                            Label("使用模板", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isWorking)
                        .accessibilityIdentifier("templates.use.\(template.id.uuidString)")
                        Text("打开预填草稿，确认保存后才入账")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("修复引用失效后才能使用该模板")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Helpers

    private func templateIssues(_ template: TransactionTemplate) -> [String] {
        TxReferenceDiagnostics.draftIssues(template.defaultDraft, store: store, allowEmptyAmount: true)
    }

    private func templateSummary(_ template: TransactionTemplate, hidden: Bool) -> String {
        let draft = template.defaultDraft
        var parts: [String] = []
        switch draft.kind {
        case .expense, .income:
            if let amount = draft.amountMinor {
                let currency = draft.accountID.flatMap { store.projection.accountsByID[$0]?.currencyCode } ?? store.settings.defaultCurrencyCode
                parts.append("金额 \(TxFormat.money(amount, currency, hidden: hidden))")
            } else {
                parts.append("金额使用时填写")
            }
            if let account = draft.accountID.flatMap({ store.projection.accountsByID[$0]?.name }) {
                parts.append(account)
            }
            let names = draft.allocations.compactMap { item in
                item.categoryID.flatMap { store.projection.categoriesByID[$0]?.name }
            }
            if !names.isEmpty { parts.append(names.joined(separator: "、")) }
        case .transfer:
            let source = draft.accountID.flatMap { store.projection.accountsByID[$0] }
            let target = draft.targetAccountID.flatMap { store.projection.accountsByID[$0] }
            if let source, let target {
                parts.append("\(source.name) → \(target.name)")
            }
            if let amount = draft.amountMinor, let source {
                var amountText = TxFormat.money(amount, source.currencyCode, hidden: hidden)
                if let targetAmount = draft.targetAmountMinor, let target, target.currencyCode != source.currencyCode {
                    amountText += " → \(TxFormat.money(targetAmount, target.currencyCode, hidden: hidden))"
                }
                parts.append("转出 \(amountText)")
            } else {
                parts.append("金额使用时填写")
            }
            if draft.fee != nil { parts.append("含手续费") }
        default:
            parts.append(draft.kind.title)
        }
        if draft.counterpartyID != nil, let name = draft.counterpartyID.flatMap({ store.projection.counterpartiesByID[$0]?.name }) {
            parts.append(name)
        }
        if !draft.tagIDs.isEmpty {
            let names = draft.tagIDs.compactMap { store.projection.tagsByID[$0]?.name }
            if !names.isEmpty { parts.append("#" + names.joined(separator: " #")) }
        }
        return parts.joined(separator: " · ")
    }

    private func rowAccessibilityLabel(_ template: TransactionTemplate, issues: [String], hidden: Bool) -> String {
        var parts = [template.name, template.defaultDraft.kind.title]
        if template.archived { parts.append("已停用") } else { parts.append("已启用") }
        parts.append(templateSummary(template, hidden: hidden))
        if !issues.isEmpty { parts.append("引用失效，需修复：" + issues.joined(separator: "；")) }
        parts.append("轻点编辑模板")
        return parts.joined(separator: "，")
    }

    // MARK: - Actions

    private func useTemplate(_ template: TransactionTemplate) {
        do {
            _ = try store.draftForUsingTemplate(id: template.id)
            // 若本页由根视图以 sheet 呈现（router.isTemplatesPresented），先关闭该 sheet 再打开全局记账表单，
            // 避免两个根级 sheet 相互阻塞；从账单/Settings 以 push 方式进入时该状态本就是 false。
            router.isTemplatesPresented = false
            router.openQuickAdd(templateID: template.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setArchived(_ template: TransactionTemplate, archived: Bool) {
        guard workingTemplateID == nil else { return }
        workingTemplateID = template.id
        Task {
            do {
                try await store.setTemplateArchived(id: template.id, archived: archived)
            } catch {
                errorMessage = error.localizedDescription
            }
            workingTemplateID = nil
        }
    }

    private func move(_ template: TransactionTemplate, offset: Int) {
        guard workingTemplateID == nil else { return }
        var ordered = templates
        guard let index = ordered.firstIndex(where: { $0.id == template.id }) else { return }
        let target = index + offset
        guard target >= 0, target < ordered.count else { return }
        ordered.swapAt(index, target)
        let ids = ordered.map(\.id)
        workingTemplateID = template.id
        Task {
            do {
                try await store.reorderTemplates(ids)
            } catch {
                errorMessage = error.localizedDescription
            }
            workingTemplateID = nil
        }
    }

    private func deleteTemplate(_ template: TransactionTemplate) {
        deleteCandidate = nil
        guard workingTemplateID == nil else { return }
        workingTemplateID = template.id
        Task {
            do {
                try await store.deleteTemplate(id: template.id)
            } catch {
                errorMessage = error.localizedDescription
            }
            workingTemplateID = nil
        }
    }
}
