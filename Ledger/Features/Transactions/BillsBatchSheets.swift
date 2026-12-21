import SwiftUI
import LedgerCore

// MARK: - Batch category

/// 批量改分类：只允许同类型（同为收入或同为支出）、同币种、无退款关联的普通收支。
/// 任一笔不满足时 store 整批拒绝并返回原因；本 sheet 保留 requestID 供失败重试复用。
struct BillsBatchCategorySheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let ids: [UUID]
    let onSuccess: () -> Void

    @State private var requestID = UUID()
    @State private var selectedCategoryID: UUID?
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var selectedTransactions: [TransactionAggregate] {
        ids.compactMap { store.projection.transactionWinners[$0] }
    }

    private var uniformDirection: CategoryDirection? {
        let kinds = Set(selectedTransactions.map(\.kind))
        if kinds == [.expense] { return .expense }
        if kinds == [.income] { return .income }
        return nil
    }

    private var selectedCurrencies: [String] {
        var codes: [String] = []
        for tx in selectedTransactions {
            for code in tx.currencyCodes where !codes.contains(code) { codes.append(code) }
        }
        return codes.sorted()
    }

    private var selectionSummary: String {
        let kinds = Set(selectedTransactions.map(\.kind))
        let kindText = kinds.count == 1 ? (kinds.first?.title ?? "未知类型") : "混合类型（\(kinds.map(\.title).sorted().joined(separator: "、"))）"
        var parts = ["已选 \(ids.count) 笔", "类型：\(kindText)"]
        if !selectedCurrencies.isEmpty { parts.append("币种：\(selectedCurrencies.joined(separator: "、"))") }
        return parts.joined(separator: " · ")
    }

    private var categories: [LedgerCore.Category] {
        store.projection.categories
            .filter { category in
                guard !category.archived else { return false }
                if let uniformDirection { return category.direction == uniformDirection }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.direction != rhs.direction { return lhs.direction == .expense }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    private func title(_ category: LedgerCore.Category) -> String {
        if let parentID = category.parentID, let parent = store.projection.categoriesByID[parentID] {
            return "\(parent.name) / \(category.name)"
        }
        return category.name
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(selectionSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if uniformDirection == nil {
                        TxInfoBanner(
                            message: "所选交易不是同一收支类型或包含转账/校准/分账/退款/结算。批量改分类仅适用于同为收入或同为支出的普通交易；提交后若校验不通过将整批不执行并显示原因。",
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    } else if selectedCurrencies.count > 1 {
                        TxInfoBanner(
                            message: "所选交易包含多个币种；批量改分类要求同币种，提交后将被整批拒绝并显示原因。",
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    } else {
                        Text("仅同类型、同币种、无退款关联的普通收支可批量改分类。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let errorMessage {
                        TxErrorBanner(message: errorMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("bills.batch.category.error")
                    }
                }

                Section("选择目标\(uniformDirection?.title ?? "")分类") {
                    if categories.isEmpty {
                        Text("没有可用分类")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(categories) { category in
                            Button {
                                selectedCategoryID = category.id
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: category.icon.isEmpty ? "tag.fill" : category.icon)
                                        .foregroundStyle(TxColor.from(hex: category.colorHex))
                                        .frame(width: 22)
                                        .accessibilityHidden(true)
                                    TxSelectionRow(
                                        title: title(category),
                                        subtitle: category.direction.title + (category.parentID == nil ? " · 一级分类" : " · 二级分类"),
                                        selected: selectedCategoryID == category.id
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("bills.batch.category.row.\(category.id.uuidString)")
                        }
                    }
                }
            }
            .navigationTitle("批量改分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("bills.batch.category.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("应用") { apply() }
                            .fontWeight(.semibold)
                            .disabled(selectedCategoryID == nil)
                            .accessibilityIdentifier("bills.batch.category.apply")
                    }
                }
            }
        }
    }

    private func apply() {
        guard let categoryID = selectedCategoryID, !isSaving else {
            if selectedCategoryID == nil { errorMessage = "请先选择目标分类" }
            return
        }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                _ = try await store.batchChangeCategory(ids: ids, categoryID: categoryID, requestID: requestID)
                isSaving = false
                onSuccess()
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Batch tags

struct BillsBatchTagsSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable, Identifiable {
        case add
        case remove
        case replace

        var id: String { rawValue }

        var title: String {
            switch self {
            case .add: return "添加"
            case .remove: return "移除"
            case .replace: return "替换"
            }
        }

        var hint: String {
            switch self {
            case .add: return "在每笔交易原有标签基础上追加所选标签。"
            case .remove: return "从每笔交易中移除所选标签，其它标签保留。"
            case .replace: return "把每笔交易的标签整体替换为所选标签。"
            }
        }
    }

    let ids: [UUID]
    let onSuccess: () -> Void

    @State private var requestID = UUID()
    @State private var mode: Mode = .add
    @State private var selectedTagIDs: Set<UUID> = []
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var tags: [LedgerCore.Tag] {
        store.projection.tags
            .filter { !$0.archived || selectedTagIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("已选 \(ids.count) 笔交易")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Picker("操作方式", selection: $mode) {
                        ForEach(Mode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: mode) { _, _ in
                        selectedTagIDs = []
                        errorMessage = nil
                    }
                    .accessibilityIdentifier("bills.batch.tags.mode")
                    Text(mode.hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let errorMessage {
                        TxErrorBanner(message: errorMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("bills.batch.tags.error")
                    }
                }

                Section(mode == .replace ? "替换为以下标签（可多选）" : "选择标签（可多选）") {
                    if tags.isEmpty {
                        Text("还没有可用的标签，请先到设置中的标签管理创建。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(tags) { tag in
                            let selected = selectedTagIDs.contains(tag.id)
                            Button {
                                if selected { selectedTagIDs.remove(tag.id) } else { selectedTagIDs.insert(tag.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(TxColor.from(hex: tag.colorHex))
                                        .frame(width: 10, height: 10)
                                        .accessibilityHidden(true)
                                    TxSelectionRow(
                                        title: tag.name,
                                        subtitle: tag.archived ? "已归档（仅保留展示）" : nil,
                                        selected: selected,
                                        disabled: tag.archived
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("bills.batch.tags.row.\(tag.id.uuidString)")
                        }
                    }
                }
            }
            .navigationTitle("批量设置标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("bills.batch.tags.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("应用") { apply() }
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("bills.batch.tags.apply")
                    }
                }
            }
        }
    }

    private func apply() {
        guard !isSaving else { return }
        guard !selectedTagIDs.isEmpty else {
            errorMessage = mode == .remove ? "请选择要移除的标签" : "请选择至少一个标签"
            return
        }
        isSaving = true
        errorMessage = nil
        let chosen = tags.map(\.id).filter { selectedTagIDs.contains($0) }
        Task {
            do {
                switch mode {
                case .add:
                    _ = try await store.batchUpdateTags(ids: ids, addTagIDs: chosen, requestID: requestID)
                case .remove:
                    _ = try await store.batchUpdateTags(ids: ids, removeTagIDs: chosen, requestID: requestID)
                case .replace:
                    _ = try await store.batchUpdateTags(ids: ids, setTagIDs: chosen, requestID: requestID)
                }
                isSaving = false
                onSuccess()
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Batch counterparty

struct BillsBatchCounterpartySheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let ids: [UUID]
    let onSuccess: () -> Void

    @State private var requestID = UUID()
    @State private var chosenID: UUID?
    @State private var errorMessage: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已选 \(ids.count) 笔交易 · 选择商家后点“应用”。批量修改商家仅适用于收入、支出和未结算的个人分账；转账/校准请逐笔编辑。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let errorMessage {
                        TxErrorBanner(message: errorMessage)
                            .accessibilityIdentifier("bills.batch.counterparty.error")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)

                TxCounterpartyChooserView(preferredKind: nil, selectedID: chosenID) { id in
                    chosenID = id
                    errorMessage = nil
                }
            }
            .navigationTitle("批量设置商家")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("bills.batch.counterparty.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("应用") { apply(counterpartyID: chosenID) }
                            .fontWeight(.semibold)
                            .disabled(chosenID == nil)
                            .accessibilityIdentifier("bills.batch.counterparty.apply")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button(role: .destructive) {
                        chosenID = nil
                        apply(counterpartyID: nil)
                    } label: {
                        Text("清除所选交易的商家")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSaving)
                    .accessibilityIdentifier("bills.batch.counterparty.clear")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
    }

    private func apply(counterpartyID: UUID?) {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                _ = try await store.batchUpdateCounterparty(ids: ids, counterpartyID: counterpartyID, requestID: requestID)
                isSaving = false
                onSuccess()
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
