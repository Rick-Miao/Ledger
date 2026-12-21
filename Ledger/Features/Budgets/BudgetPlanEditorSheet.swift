import SwiftUI
import Foundation
import LedgerCore

/// 新建 / 编辑预算计划（自带 NavigationStack 的 sheet）。
/// - 支持月度总预算、月度分类预算、自定义周期预算；币种、支出分类（一级/二级）、基准金额、
///   起止日期、结转开关、提醒阈值（百分比 → integer basis points）与名称。
/// - 保存调用 `store.createBudgetPlan` / `store.updateBudgetPlan`；成功后调用
///   `store.materializeBudgetPeriods(through:)`（create 已自动物化，重复调用幂等）。
/// - 校验/重叠/保存错误完整展示，且不清空任何已填输入。
struct BudgetPlanEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let existing: BudgetPlan?
    let onSaved: () -> Void

    @State private var name: String
    @State private var currencyCode: String
    @State private var draftKind: BudgetDraftKind
    @State private var categoryID: UUID?
    @State private var baseText: String
    @State private var startDate: Date
    @State private var hasEndDate: Bool
    @State private var endDate: Date
    @State private var rolloverEnabled: Bool
    @State private var thresholdText: String
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var hasHistory = false
    @State private var didInitialize = false
    @State private var draftID: UUID
    @State private var persistedNewPlan: BudgetPlan?

    init(existing: BudgetPlan? = nil, onSaved: @escaping () -> Void = {}) {
        self.existing = existing
        self.onSaved = onSaved
        let calendar = ReportingCalendar.deviceDefault()
        let now = Date()
        let initialKind: BudgetDraftKind
        if let existing {
            switch existing.periodKind {
            case .custom:
                initialKind = .custom
            case .monthly:
                initialKind = existing.categoryID == nil ? .monthlyTotal : .monthlyCategory
            }
        } else {
            initialKind = .monthlyTotal
        }
        _name = State(initialValue: existing?.name ?? "")
        _currencyCode = State(initialValue: existing?.currencyCode ?? "")
        _draftKind = State(initialValue: initialKind)
        _categoryID = State(initialValue: existing?.categoryID)
        _baseText = State(initialValue: existing.map { CurrencyCatalog.decimalString(minor: $0.baseMinor, currencyCode: $0.currencyCode) } ?? "")
        _startDate = State(initialValue: existing?.startAt ?? calendar.startOfMonth(containing: now))
        _hasEndDate = State(initialValue: existing?.endAt != nil)
        _endDate = State(initialValue: existing?.endAt.map { calendar.startOfDay($0.addingTimeInterval(-1)) } ?? calendar.addingDays(-1, to: calendar.addingMonths(1, to: calendar.startOfMonth(containing: now))))
        _rolloverEnabled = State(initialValue: existing?.rolloverEnabled ?? false)
        _thresholdText = State(initialValue: existing.map { InsightsFormat.thresholdInputText($0.thresholdBasisPoints) } ?? "100")
        _draftID = State(initialValue: existing?.id ?? UUID())
    }

    // MARK: - 派生数据

    private var effectiveCurrencyCode: String {
        currencyCode.isEmpty ? store.settings.defaultCurrencyCode : currencyCode
    }

    private var currencyBinding: Binding<String> {
        Binding(
            get: { effectiveCurrencyCode },
            set: { currencyCode = $0 }
        )
    }

    private var expenseCategories: [LedgerCore.Category] {
        let all = store.categories.filter { $0.direction == .expense }
        let sorted = all.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.name < rhs.name
        }
        let roots = sorted.filter { $0.parentID == nil }
        let knownIDs = Set(all.map(\.id))
        var result: [LedgerCore.Category] = []
        for root in roots {
            result.append(root)
            result.append(contentsOf: sorted.filter { $0.parentID == root.id })
        }
        // 容错：父级缺失/归档导致没挂到任何根下的分类也列出，避免无法选择。
        let listed = Set(result.map(\.id))
        for category in sorted where !listed.contains(category.id) {
            let parentExists = category.parentID.map { knownIDs.contains($0) } ?? false
            if !parentExists { result.append(category) }
        }
        return result
    }

    private var thresholdPreview: [Int]? {
        if case .success(let values) = InsightsFormat.parseThresholdBasisPoints(thresholdText) {
            return values
        }
        return nil
    }

    private var periodTypeIsCustom: Bool { draftKind == .custom }

    private var selectionLocked: Bool { existing != nil && hasHistory }

    private var rangeDescription: String {
        let calendar = store.calendar
        let start = calendar.startOfDay(startDate)
        let end: Date?
        if periodTypeIsCustom {
            end = calendar.calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(endDate))
        } else if hasEndDate {
            end = calendar.calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(endDate))
        } else {
            end = nil
        }
        if let end {
            return InsightsFormat.dateRange(DateRange(start: start, end: end), calendar: calendar)
        }
        return "自 \(calendar.shortDateTitle(start)) 起长期有效"
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        InsightsBanner(style: .error, message: errorMessage, identifier: "budgetEditor.error")
                    }
                }

                if existing != nil {
                    Section {
                        InsightsBanner(
                            style: .info,
                            message: "编辑规则仅影响未生成的未来周期，已有周期快照不变。修改本期或某期基准，请在预算详情中显式使用“调整本期基准”，由系统重算后续结转链。"
                        )
                    }
                }

                Section {
                    TextField("预算名称", text: $name)
                        .accessibilityIdentifier("budgetEditor.name")
                    Picker("预算类型", selection: $draftKind) {
                        ForEach(BudgetDraftKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .disabled(selectionLocked)
                    .accessibilityIdentifier("budgetEditor.kind")
                } header: {
                    Text("名称与类型")
                } footer: {
                    if selectionLocked {
                        Text("该预算已有历史周期：预算类型不可变更；如需变更请停用后新建预算。")
                    } else {
                        Text("月度总预算覆盖该币种全部支出；月度分类预算只覆盖所选支出分类（一级分类包含其全部二级子类）；自定义周期可另选是否限定分类。")
                    }
                }

                Section {
                    Picker("币种", selection: currencyBinding) {
                        ForEach(CurrencyCatalog.allCodes, id: \.self) { code in
                            Text("\(CurrencyCatalog.displayCurrency(for: code).name)（\(code)）").tag(code)
                        }
                    }
                    .disabled(selectionLocked)
                    .accessibilityIdentifier("budgetEditor.currency")

                    if draftKind != .monthlyTotal {
                        Picker("分类范围", selection: $categoryID) {
                            if draftKind == .custom {
                                Text("总预算（不限分类）").tag(UUID?.none)
                            }
                            ForEach(expenseCategories, id: \.id) { category in
                                Text(categoryLabel(category)).tag(UUID?.some(category.id))
                            }
                        }
                        .disabled(selectionLocked)
                        .accessibilityIdentifier("budgetEditor.category")
                        if draftKind == .monthlyCategory && categoryID == nil {
                            Text("请选择支出分类（只能选择支出方向；一级分类覆盖其全部子分类）。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("本预算只统计 \(effectiveCurrencyCode) 的支出分配；不同币种与不同范围预算独立展示，绝不相加冒充总预算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("币种与分类范围")
                } footer: {
                    if selectionLocked {
                        Text("该预算已有历史周期：币种、分类范围不可变更（可停用后新建预算）。")
                    }
                }

                Section {
                    HStack {
                        TextField("基准金额", text: $baseText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("budgetEditor.amount")
                        Text(effectiveCurrencyCode)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let preview = thresholdPreview {
                        HStack(spacing: 6) {
                            Text("提醒阈值")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(preview, id: \.self) { bps in
                                InsightsBadge(text: InsightsFormat.basisPointsText(bps, isHidden: false), tint: .secondary)
                            }
                        }
                    }
                    TextField("提醒阈值（百分比，如 80, 100）", text: $thresholdText)
                        .keyboardType(.numbersAndPunctuation)
                        .accessibilityIdentifier("budgetEditor.thresholds")
                    HStack(spacing: 8) {
                        Button("+80%") { appendThreshold(80) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("+100%") { appendThreshold(100) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Spacer(minLength: 0)
                    }
                } header: {
                    Text("基准金额与提醒阈值")
                } footer: {
                    Text("基准金额必须大于 0，按币种最小单位精确解析。阈值用百分比填写（可逗号分隔，如 80, 100），内部转换为整数 basis points（80% → 8000）；留空或非法会提示并保留输入；默认 100%。阈值以“可用额度”为基准判断触达。")
                }

                Section {
                    DatePicker(periodTypeIsCustom ? "开始日期" : "开始月份（首期）", selection: $startDate, displayedComponents: .date)
                        .disabled(selectionLocked)
                        .accessibilityIdentifier("budgetEditor.start")

                    if periodTypeIsCustom {
                        DatePicker("结束日期（含当天）", selection: $endDate, in: startDate..., displayedComponents: .date)
                            .accessibilityIdentifier("budgetEditor.end")
                    } else {
                        Toggle("设置结束日期", isOn: $hasEndDate)
                            .accessibilityIdentifier("budgetEditor.hasEnd")
                        if hasEndDate {
                            DatePicker("结束日期（含当天）", selection: $endDate, in: startDate..., displayedComponents: .date)
                                .accessibilityIdentifier("budgetEditor.end")
                        }
                    }

                    Text("实际范围：\(rangeDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("budgetEditor.rangePreview")
                } header: {
                    Text("起止日期")
                } footer: {
                    Text(periodTypeIsCustom
                         ? "自定义周期为单一区间，结束日期当天仍计入（左闭右开）；日期按报表时区 \(store.calendar.timeZoneID) 取零点。"
                         : "月度预算的起始日会按报表时区 \(store.calendar.timeZoneID) 对齐到当月 1 日，并自首期起逐月生成周期；只生成完整落在结束日期内的月份。结束日期当天仍计入，留空表示长期有效。不生成尚未到来的未来周期，超期不外推。")
                }

                Section {
                    Toggle("启用正向结转", isOn: $rolloverEnabled)
                        .accessibilityIdentifier("budgetEditor.rollover")
                } header: {
                    Text("结转")
                } footer: {
                    Text("启用后，期末未用额度可带入下一相邻同币种、同范围、同周期类型预算：结转额 = max(0, 可用额度 − max(0, 净支出))，仅在前一周期启用结转且存在相邻周期时可用；无下一相邻周期则不结转，不产生负债式结转。修改历史支出后，结转链会按事实重算，不重复累加。")
                }
            }
            .navigationTitle(existing == nil ? "新建预算" : "编辑预算")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("budgetEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("保存")
                        }
                    }
                    .disabled(isSaving)
                    .accessibilityIdentifier("budgetEditor.save")
                }
            }
        }
        .task { initializeIfNeeded() }
        .onChange(of: draftKind) { _, newValue in
            if newValue == .monthlyTotal {
                categoryID = nil
            }
        }
        .onChange(of: startDate) { _, newValue in
            if endDate < newValue { endDate = newValue }
        }
    }

    // MARK: - 初始化与辅助

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        let calendar = store.calendar
        let now = store.now()
        if currencyCode.isEmpty {
            currencyCode = store.settings.defaultCurrencyCode
        }
        if let existing {
            hasHistory = store.projection.budgetPeriods.contains { $0.planID == existing.id }
            if let endAt = existing.endAt {
                endDate = calendar.startOfDay(endAt.addingTimeInterval(-1))
            }
        } else {
            let monthStart = calendar.startOfMonth(containing: now)
            startDate = monthStart
            endDate = calendar.addingDays(-1, to: calendar.addingMonths(1, to: monthStart))
        }
    }

    private func categoryLabel(_ category: LedgerCore.Category) -> String {
        var label = category.name
        if category.parentID != nil { label = "↳ " + label }
        if category.archived { label += "（已归档）" }
        return label
    }

    private func appendThreshold(_ percent: Int) {
        let existingValues: [Int]
        if case .success(let values) = InsightsFormat.parseThresholdBasisPoints(thresholdText) {
            existingValues = values
        } else {
            existingValues = []
        }
        let bps = percent * 100
        if existingValues.contains(bps) { return }
        let merged = (existingValues + [bps]).sorted()
        thresholdText = InsightsFormat.thresholdInputText(merged)
    }

    // MARK: - 保存

    @MainActor
    private func save() async {
        guard !isSaving else { return }
        errorMessage = nil

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "请输入预算名称（不能为空，最多 50 个字符）。"
            return
        }

        let currency = effectiveCurrencyCode
        guard CurrencyCatalog.currency(for: currency) != nil else {
            errorMessage = "预算币种不受支持，请重新选择币种。"
            return
        }

        let baseMinor: Int64
        do {
            baseMinor = try MoneyParser.parse(baseText, currencyCode: currency, allowNegative: false, allowZero: false)
        } catch {
            errorMessage = "基准金额无效：\(error.localizedDescription)。输入已保留，请修正后重试。"
            return
        }
        guard baseMinor > 0 else {
            errorMessage = "基准金额必须大于 0。"
            return
        }

        let thresholds: [Int]
        switch InsightsFormat.parseThresholdBasisPoints(thresholdText) {
        case .success(let values):
            thresholds = values
        case .failure(let error):
            errorMessage = error.message
            return
        }

        if draftKind == .monthlyCategory && categoryID == nil {
            errorMessage = "月度分类预算必须选择一个支出分类（一级或二级）。"
            return
        }

        let calendar = store.calendar
        let start = calendar.startOfDay(startDate)
        let endInclusive = calendar.startOfDay(endDate)
        if draftKind == .custom || hasEndDate {
            guard endInclusive >= start else {
                errorMessage = "结束日期不能早于开始日期，请调整后重试。"
                return
            }
        }
        let endExclusive: Date?
        if draftKind == .custom || hasEndDate {
            endExclusive = calendar.calendar.date(byAdding: .day, value: 1, to: endInclusive)
            if endExclusive == nil {
                errorMessage = "无法计算结束日期，请调整日期后重试。"
                return
            }
        } else {
            endExclusive = nil
        }

        let periodKind: BudgetPeriodKind = draftKind == .custom ? .custom : .monthly
        let resolvedCategoryID: UUID? = draftKind == .monthlyTotal ? nil : categoryID
        let now = store.now()

        var plan: BudgetPlan
        if let existing {
            plan = existing
            plan.name = trimmedName
            plan.currencyCode = currency
            plan.categoryID = resolvedCategoryID
            plan.baseMinor = baseMinor
            plan.periodKind = periodKind
            plan.startAt = start
            plan.endAt = endExclusive
            plan.rolloverEnabled = rolloverEnabled
            plan.thresholdBasisPoints = thresholds
            plan.updatedAt = now
        } else {
            plan = BudgetPlan(
                id: draftID,
                name: trimmedName,
                currencyCode: currency,
                categoryID: resolvedCategoryID,
                baseMinor: baseMinor,
                periodKind: periodKind,
                startAt: start,
                endAt: endExclusive,
                rolloverEnabled: rolloverEnabled,
                thresholdBasisPoints: thresholds,
                active: true,
                createdAt: now,
                updatedAt: now
            )
        }

        isSaving = true
        do {
            if existing != nil {
                _ = try await store.updateBudgetPlan(plan)
            } else if persistedNewPlan == nil {
                let created = try await store.createBudgetPlan(plan)
                persistedNewPlan = created
            }
            // 创建/保存后显式补齐截至当前时刻的周期（create 已自动物化；重复调用幂等）。
            do {
                _ = try await store.materializeBudgetPeriods(through: store.now())
            } catch {
                isSaving = false
                errorMessage = existing == nil
                    ? "预算已创建，但补齐当前周期失败：\(error.localizedDescription)。请重试保存以补齐周期（不会重复创建预算）。"
                    : "预算规则已保存，但补齐当前周期失败：\(error.localizedDescription)。请重试保存。"
                return
            }
            isSaving = false
            onSaved()
            dismiss()
        } catch {
            isSaving = false
            errorMessage = "保存失败：\(error.localizedDescription)。已填写的输入保持不变，请修正后重试。"
        }
    }
}
