import SwiftUI
import LedgerCore

enum BillsRoute: Hashable {
    case transaction(UUID)
    case templates
    case recurring
    case sharedExpenses
}

enum BillsDisplayMode: Equatable {
    case list
    case calendar
}

enum BillsBatchSheetKind: Identifiable {
    case category([UUID])
    case tags([UUID])
    case counterparty([UUID])

    var id: String {
        switch self {
        case .category(let ids): return "category-" + ids.map(\.uuidString).joined(separator: ",")
        case .tags(let ids): return "tags-" + ids.map(\.uuidString).joined(separator: ",")
        case .counterparty(let ids): return "counterparty-" + ids.map(\.uuidString).joined(separator: ",")
        }
    }

    var ids: [UUID] {
        switch self {
        case .category(let ids), .tags(let ids), .counterparty(let ids): return ids
        }
    }
}

struct BillsUndoBatch: Identifiable, Equatable {
    var id: UUID { requestID }
    let transactionIDs: [UUID]
    let requestID: UUID
}

/// 账单 Tab 根视图：自带 NavigationStack，列表/日历切换、搜索与筛选、分页、批量操作、撤销删除。
struct BillsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    @State private var path = NavigationPath()
    @State private var mode: BillsDisplayMode = .list
    @State private var searchText = ""
    @State private var filter: TransactionFilter = .all
    @State private var datePreset: DateRangePreset = .all
    @State private var customStart = Date()
    @State private var customEnd = Date()
    @State private var isFilterPresented = false
    @State private var isEditorPresented = false
    @State private var visibleCount = BillsView.pageSize
    @State private var isBatchMode = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var batchSheet: BillsBatchSheetKind?
    @State private var batchDeleteRequestID: UUID?
    @State private var showBatchDeleteConfirm = false
    @State private var undoBatch: BillsUndoBatch?
    @State private var errorMessage: String?
    @State private var didInitialize = false

    static let pageSize = 50

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if mode == .list {
                    searchBar
                }
                content
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(mode == .list ? "账单" : "账单日历")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: BillsRoute.self) { route in
                switch route {
                case .transaction(let id):
                    TransactionDetailView(transactionID: id)
                case .templates:
                    TemplatesView()
                case .recurring:
                    RecurringRulesView()
                case .sharedExpenses:
                    SharedExpensesView()
                }
            }
            .toolbar { toolbarContent }
            .sheet(isPresented: $isFilterPresented) {
                BillsFilterSheet(
                    filter: $filter,
                    datePreset: $datePreset,
                    customStart: $customStart,
                    customEnd: $customEnd
                )
            }
            .sheet(isPresented: $isEditorPresented) {
                TransactionEditorSheet()
            }
            .sheet(item: $batchSheet) { kind in
                batchSheetContent(kind)
            }
            .confirmationDialog(
                "删除所选 \(selectedIDs.count) 笔交易？",
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除 \(selectedIDs.count) 笔", role: .destructive) {
                    performBatchDelete()
                }
                .accessibilityIdentifier("bills.batch.confirmDelete")
                Button("取消", role: .cancel) {
                    batchDeleteRequestID = nil
                }
            } message: {
                Text("整批校验：只要所选交易中有一笔存在关联退款或分账结算，整批都不会删除并显示原因。删除成功后可撤销。")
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
            .task {
                initializeIfNeeded()
                applyPendingFilterIfNeeded()
            }
            .onChange(of: router.pendingBillFilter) { _, _ in
                applyPendingFilterIfNeeded()
            }
            .onChange(of: router.selectedTab) { _, newTab in
                // 从统计/账户/预算钻取或重新点选“账单”Tab 时回到列表根；pendingBillFilter 会另行应用。
                if newTab == .bills {
                    path = NavigationPath()
                    mode = .list
                }
            }
            .onChange(of: effectiveFilter) { _, _ in
                visibleCount = BillsView.pageSize
                if !selectedIDs.isEmpty { selectedIDs = [] }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if isBatchMode {
                Button("取消") { exitBatch() }
                    .accessibilityIdentifier("bills.batch.cancel")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !isBatchMode {
                Button {
                    isEditorPresented = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增交易")
                .accessibilityIdentifier("bills.add")

                Button {
                    router.openExport(filter: effectiveFilter)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("导出当前筛选")
                .accessibilityIdentifier("bills.export")

                Button {
                    mode = mode == .list ? .calendar : .list
                    path = NavigationPath()
                } label: {
                    Image(systemName: mode == .list ? "calendar" : "list.bullet")
                }
                .accessibilityLabel(mode == .list ? "切换到日历视图" : "切换到列表视图")
                .accessibilityIdentifier(mode == .list ? "bills.calendar" : "bills.list")

                Menu {
                    moreMenuContent
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多")
                .accessibilityIdentifier("bills.more")
            } else {
                Text("已选 \(selectedIDs.count) 笔")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("bills.batch.count")
            }
        }
    }

    @ViewBuilder
    private var moreMenuContent: some View {
        Button {
            path.append(BillsRoute.templates)
        } label: {
            Label("快速记账模板", systemImage: "square.on.square")
        }
        .accessibilityIdentifier("bills.more.templates")

        Button {
            path.append(BillsRoute.recurring)
        } label: {
            Label("周期规则", systemImage: "repeat")
        }
        .accessibilityIdentifier("bills.more.recurring")

        Button {
            path.append(BillsRoute.sharedExpenses)
        } label: {
            Label("分账结算", systemImage: "person.2")
        }
        .accessibilityIdentifier("bills.more.shared")

        Button {
            mode = .calendar
            path = NavigationPath()
        } label: {
            Label("日历视图", systemImage: "calendar")
        }
        .accessibilityIdentifier("bills.more.calendar")

        Divider()

        Button {
            beginBatch()
        } label: {
            Label("批量选择", systemImage: "checkmark.circle")
        }
        .accessibilityIdentifier("bills.more.batch")

        Button {
            router.openExport(filter: effectiveFilter)
        } label: {
            Label("导出当前筛选", systemImage: "square.and.arrow.up")
        }

        Button {
            Task { await store.refresh() }
        } label: {
            Label("刷新账本", systemImage: "arrow.clockwise")
        }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("搜索备注、商家、账户、分类、标签", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("bills.search")
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                    .accessibilityIdentifier("bills.search.clear")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                isFilterPresented = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text("筛选")
                    if activeConditionCount > 0 {
                        Text("\(activeConditionCount)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(activeConditionCount > 0 ? "筛选，已启用 \(activeConditionCount) 项条件" : "筛选")
            .accessibilityIdentifier("bills.filter")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if store.isLoading && !store.isReady {
            loadingState
        } else if let loadError = store.loadError, !store.isReady {
            ScrollView {
                TxErrorBanner(message: "加载账本失败：\(loadError)", retryTitle: "重试") {
                    Task { await store.refresh() }
                }
                .padding(16)
            }
        } else if !store.isReady {
            loadingState
        } else if mode == .calendar {
            CalendarBillsView(
                baseFilter: calendarBaseFilter,
                onSelectDay: { day in
                    customStart = store.calendar.startOfDay(day)
                    customEnd = store.calendar.startOfDay(day)
                    datePreset = .custom
                    mode = .list
                }
            )
        } else {
            listContent
        }
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在加载账单…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("bills.loading")
    }

    @ViewBuilder
    private var listContent: some View {
        let outcome = queryOutcome
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                datePresetStrip
                if activeConditionCount > 0 {
                    activeFilterRow
                }
                switch outcome {
                case .failure(let error):
                    TxErrorBanner(message: "查询账单失败：\(error.localizedDescription)", retryTitle: "重试") {
                        Task { await store.refresh() }
                    }
                    .accessibilityIdentifier("bills.queryError")
                case .success(let result):
                    if !result.currencySummaries.isEmpty {
                        summarySection(result.currencySummaries)
                    } else if result.totalCount > 0 {
                        Text("当前结果没有收支分类明细（转账、余额校准、分账结算不计入收支汇总，因此不显示币种汇总卡片）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 2)
                            .accessibilityIdentifier("bills.summary.emptyNote")
                    }
                    if result.totalCount == 0 {
                        emptyState(result: result)
                    } else {
                        resultCountRow(result)
                        transactionGroups(result)
                        loadMoreFooter(result)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
    }

    // MARK: - Date presets

    private var datePresetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DateRangePreset.allCases) { preset in
                    let selected = datePreset == preset
                    Button {
                        selectPreset(preset)
                    } label: {
                        Text(preset.title)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("bills.date.\(preset.rawValue)")
                }
                if datePreset == .custom {
                    Text("\(TxFormat.shortDate(customStart, calendar: store.calendar)) – \(TxFormat.shortDate(customEnd, calendar: store.calendar))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("bills.date.customRange")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var activeFilterRow: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("已启用 \(activeConditionCount) 项筛选条件")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if !activeFilterDescription.isEmpty {
                    Text(activeFilterDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            Button("清空筛选") { clearFilters() }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
                .accessibilityIdentifier("bills.clearFilters")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Summaries

    private func summarySection(_ summaries: [CurrencyFlowSummary]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(summaries) { summary in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(summary.currencyCode)
                                    .font(.subheadline.weight(.semibold))
                                Text(CurrencyCatalog.displayCurrency(for: summary.currencyCode).name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                            }
                            HStack(alignment: .top, spacing: 14) {
                                summaryColumn("净收入", summary.netIncomeMinor, summary.currencyCode, positiveGreen: true)
                                summaryColumn("净支出", summary.netExpenseMinor, summary.currencyCode, positiveGreen: false)
                                summaryColumn("结余", summary.balanceMinor, summary.currencyCode, positiveGreen: true)
                            }
                            if summary.refundMinor > 0 || summary.incomeReversalMinor > 0 {
                                let hidden = services.isAmountHidden
                                Text(
                                    "含退款 \(TxFormat.money(summary.refundMinor, summary.currencyCode, hidden: hidden)) · 含收入冲回 \(TxFormat.money(summary.incomeReversalMinor, summary.currencyCode, hidden: hidden))"
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("bills.summary.refund.\(summary.currencyCode)")
                            }
                        }
                        .padding(12)
                        .frame(width: 286, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("bills.summary.\(summary.currencyCode)")
                    }
                }
                .padding(.vertical, 2)
            }
            Text("汇总仅来自收支分类明细（allocation）；转账、校准、分账结算本金不计入收支，各币种分别列示、绝不混算。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }

    private func summaryColumn(_ label: String, _ minor: Int64, _ currencyCode: String, positiveGreen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TxAmountText(
                minor: minor,
                currencyCode: currencyCode,
                showSign: true,
                font: .subheadline,
                weight: .semibold,
                color: minor > 0 && positiveGreen ? .green : .primary
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultCountRow(_ result: BillQueryResult) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(result.totalCount == 1 ? "共 1 笔交易" : "共 \(result.totalCount) 笔交易")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("bills.resultCount")
            Spacer()
            if !isBatchMode {
                Button {
                    beginBatch()
                } label: {
                    Label("批量", systemImage: "checkmark.circle")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("bills.batch")
            }
        }
    }

    private func transactionGroups(_ result: BillQueryResult) -> some View {
        let visible = Array(result.transactions.prefix(visibleCount))
        let groups = store.makeBillQueryEngine().groupByDay(visible)
        return LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(TxFormat.dayHeading(group.dayStart, calendar: store.calendar, now: store.now()))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(group.transactions.count) 笔")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 2)
                    VStack(spacing: 0) {
                        ForEach(Array(group.transactions.enumerated()), id: \.element.logicalID) { index, transaction in
                            transactionRow(transaction)
                            if index < group.transactions.count - 1 {
                                Divider()
                                    .padding(.leading, 56)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func transactionRow(_ transaction: TransactionAggregate) -> some View {
        if isBatchMode {
            Button {
                toggleSelection(transaction.logicalID)
            } label: {
                BillsRowView(
                    transaction: transaction,
                    isSelecting: true,
                    isSelected: selectedIDs.contains(transaction.logicalID)
                )
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: BillsRoute.transaction(transaction.logicalID)) {
                BillsRowView(transaction: transaction)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func loadMoreFooter(_ result: BillQueryResult) -> some View {
        if visibleCount < result.totalCount {
            VStack(spacing: 6) {
                ProgressView()
                    .accessibilityHidden(true)
                Button("加载更多（已显示 \(min(visibleCount, result.totalCount)) / \(result.totalCount) 笔）") {
                    visibleCount = min(result.totalCount, visibleCount + BillsView.pageSize)
                }
                .font(.footnote)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("bills.loadMore")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .onAppear {
                if visibleCount < result.totalCount {
                    visibleCount = min(result.totalCount, visibleCount + BillsView.pageSize)
                }
            }
        } else if result.totalCount > BillsView.pageSize {
            Text("已加载全部 \(result.totalCount) 笔")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func emptyState(result: BillQueryResult) -> some View {
        let hasSearch = !TxFormat.trimmed(searchText).isEmpty
        let hasFilter = !filter.isEmpty
        if hasSearch {
            TxEmptyStateView(
                systemImage: "magnifyingglass",
                title: "没有搜索结果",
                message: "没有找到匹配“\(TxFormat.trimmed(searchText))”的交易；可尝试更短的关键词或清空筛选。",
                actionTitle: "清空搜索与筛选",
                action: { clearFilters() }
            )
            .accessibilityIdentifier("bills.empty.search")
        } else if hasFilter || datePreset != .all {
            TxEmptyStateView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "没有符合条件的交易",
                message: "当前筛选条件下没有交易；可以放宽条件或清空筛选查看全部账单。",
                actionTitle: "清空筛选",
                action: { clearFilters() }
            )
            .accessibilityIdentifier("bills.empty.filtered")
        } else {
            TxEmptyStateView(
                systemImage: "list.bullet.rectangle.portrait",
                title: "还没有账单",
                message: "记下第一笔收入或支出，之后可以在这里按日期、分类、标签和商家筛选。",
                actionTitle: "记一笔",
                action: { isEditorPresented = true }
            )
            .accessibilityIdentifier("bills.empty")
        }
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if isBatchMode {
            batchBar
        } else if let undoBatch {
            HStack(spacing: 10) {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("已删除 \(undoBatch.transactionIDs.count) 笔交易")
                    .font(.subheadline)
                    .accessibilityIdentifier("bills.undo.message")
                Spacer(minLength: 6)
                Button("撤销") { undoBatchDelete(undoBatch) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("bills.undoDelete")
                Button {
                    self.undoBatch = nil
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭撤销提示")
                .accessibilityIdentifier("bills.undo.dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private var batchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(selectedIDs.isEmpty ? "请选择交易" : "已选 \(selectedIDs.count) 笔")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(selectedAllVisible ? "取消全选" : "全选当前结果") {
                    if selectedAllVisible {
                        selectedIDs = []
                    } else if case .success(let result) = queryOutcome {
                        selectedIDs = Set(result.transactions.map(\.logicalID))
                    }
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.borderless)
                .accessibilityIdentifier("bills.batch.selectAll")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    batchActionButton("改分类", systemImage: "tag.fill", identifier: "bills.batch.category") {
                        guard !selectedIDs.isEmpty else { errorMessage = "请先选择至少一笔交易"; return }
                        batchSheet = .category(orderedSelectedIDs)
                    }
                    batchActionButton("标签", systemImage: "tag", identifier: "bills.batch.tags") {
                        guard !selectedIDs.isEmpty else { errorMessage = "请先选择至少一笔交易"; return }
                        batchSheet = .tags(orderedSelectedIDs)
                    }
                    batchActionButton("商家", systemImage: "storefront", identifier: "bills.batch.counterparty") {
                        guard !selectedIDs.isEmpty else { errorMessage = "请先选择至少一笔交易"; return }
                        batchSheet = .counterparty(orderedSelectedIDs)
                    }
                    batchActionButton("删除", systemImage: "trash", identifier: "bills.batch.delete", destructive: true) {
                        guard !selectedIDs.isEmpty else { errorMessage = "请先选择至少一笔交易"; return }
                        if batchDeleteRequestID == nil { batchDeleteRequestID = UUID() }
                        showBatchDeleteConfirm = true
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func batchActionButton(
        _ title: String,
        systemImage: String,
        identifier: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    destructive ? Color.red.opacity(0.12) : Color(.tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(destructive ? Color.red : Color.primary)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func batchSheetContent(_ kind: BillsBatchSheetKind) -> some View {
        switch kind {
        case .category(let ids):
            BillsBatchCategorySheet(ids: ids) {
                batchSheet = nil
                exitBatch()
            }
        case .tags(let ids):
            BillsBatchTagsSheet(ids: ids) {
                batchSheet = nil
                exitBatch()
            }
        case .counterparty(let ids):
            BillsBatchCounterpartySheet(ids: ids) {
                batchSheet = nil
                exitBatch()
            }
        }
    }

    // MARK: - Derived state

    private var resolvedDateRange: DateRange? {
        switch datePreset {
        case .all:
            return nil
        case .custom:
            return store.calendar.dayRange(from: customStart, through: customEnd)
        default:
            return try? store.calendar.dateRange(preset: datePreset, now: store.now())
        }
    }

    private var calendarBaseFilter: TransactionFilter {
        var value = filter
        value.searchText = nil
        value.occurredAt = nil
        return value
    }

    private var effectiveFilter: TransactionFilter {
        var value = calendarBaseFilter
        let trimmed = TxFormat.trimmed(searchText)
        value.searchText = trimmed.isEmpty ? nil : trimmed
        value.occurredAt = resolvedDateRange
        return value
    }

    private var queryOutcome: Result<BillQueryResult, Error> {
        do {
            return .success(try store.queryTransactions(effectiveFilter))
        } catch {
            return .failure(error)
        }
    }

    private var activeConditionCount: Int {
        var count = 0
        if let kinds = filter.kinds, !kinds.isEmpty { count += 1 }
        if let ids = filter.accountIDs, !ids.isEmpty { count += 1 }
        if filter.currencyCode != nil { count += 1 }
        if let ids = filter.categoryIDs, !ids.isEmpty { count += 1 }
        if let ids = filter.tagIDs, !ids.isEmpty { count += 1 }
        if let ids = filter.counterpartyIDs, !ids.isEmpty { count += 1 }
        if filter.amountRange != nil { count += 1 }
        if datePreset != .all { count += 1 }
        return count
    }

    private var activeFilterDescription: String {
        var parts: [String] = []
        if let kinds = filter.kinds, !kinds.isEmpty {
            parts.append("类型：" + TransactionKind.allCases.filter { kinds.contains($0) }.map(\.title).joined(separator: "、"))
        }
        if let ids = filter.accountIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.accountsByID[$0]?.name }
            parts.append("账户：" + (names.isEmpty ? "\(ids.count) 个" : names.sorted().joined(separator: "、")))
        }
        if let currency = filter.currencyCode { parts.append("币种：\(currency)") }
        if let ids = filter.categoryIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.categoriesByID[$0]?.name }
            parts.append("分类：" + (names.isEmpty ? "\(ids.count) 个" : names.sorted().joined(separator: "、")))
        }
        if let ids = filter.tagIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.tagsByID[$0]?.name }
            parts.append("标签：" + (names.isEmpty ? "\(ids.count) 个" : names.sorted().joined(separator: "、")))
        }
        if let ids = filter.counterpartyIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.counterpartiesByID[$0]?.name }
            parts.append("商家：" + (names.isEmpty ? "\(ids.count) 个" : names.sorted().joined(separator: "、")))
        }
        if let range = filter.amountRange {
            let hidden = services.isAmountHidden
            let minText = range.minMinor.map { TxFormat.money($0, range.currencyCode, hidden: hidden) } ?? "不限"
            let maxText = range.maxMinor.map { TxFormat.money($0, range.currencyCode, hidden: hidden) } ?? "不限"
            parts.append("金额（\(range.currencyCode)）：\(minText) – \(maxText)")
        }
        return parts.joined(separator: "；")
    }

    private var orderedSelectedIDs: [UUID] {
        if case .success(let result) = queryOutcome {
            return result.transactions.map(\.logicalID).filter { selectedIDs.contains($0) }
        }
        return Array(selectedIDs)
    }

    private var selectedAllVisible: Bool {
        if case .success(let result) = queryOutcome, !result.transactions.isEmpty {
            return selectedIDs.count == result.transactions.count && result.transactions.allSatisfy { selectedIDs.contains($0.logicalID) }
        }
        return false
    }

    // MARK: - Actions

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        let now = store.now()
        if customStart == customEnd && datePreset == .all {
            customStart = store.calendar.startOfMonth(containing: now)
            customEnd = store.calendar.startOfDay(now)
        }
    }

    private func applyPendingFilterIfNeeded() {
        guard let pending = router.pendingBillFilter else { return }
        var next = pending
        searchText = next.searchText ?? ""
        next.searchText = nil
        if let range = next.occurredAt {
            next.occurredAt = nil
            datePreset = .custom
            customStart = store.calendar.startOfDay(range.start)
            let lastMoment = max(range.start, range.end.addingTimeInterval(-0.001))
            customEnd = store.calendar.startOfDay(lastMoment)
        } else {
            datePreset = .all
        }
        if let range = next.amountRange, let chosen = next.currencyCode?.uppercased(), chosen != range.currencyCode {
            next.currencyCode = range.currencyCode
        }
        filter = next
        mode = .list
        path = NavigationPath()
        visibleCount = BillsView.pageSize
        exitBatch()
        router.pendingBillFilter = nil
    }

    private func selectPreset(_ preset: DateRangePreset) {
        if preset == .custom {
            if datePreset != .custom {
                let now = store.now()
                customStart = store.calendar.startOfMonth(containing: now)
                customEnd = store.calendar.startOfDay(now)
            }
            datePreset = .custom
            isFilterPresented = true
            return
        }
        datePreset = preset
        visibleCount = BillsView.pageSize
    }

    private func clearFilters() {
        searchText = ""
        filter = .all
        datePreset = .all
        visibleCount = BillsView.pageSize
        selectedIDs = []
    }

    private func beginBatch() {
        if store.transactions.isEmpty {
            errorMessage = "当前没有可批量选择的交易。"
            return
        }
        isBatchMode = true
        selectedIDs = []
    }

    private func exitBatch() {
        isBatchMode = false
        selectedIDs = []
        batchDeleteRequestID = nil
        showBatchDeleteConfirm = false
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func performBatchDelete() {
        guard let requestID = batchDeleteRequestID else { return }
        let ids = orderedSelectedIDs
        guard !ids.isEmpty else {
            errorMessage = "请先选择至少一笔交易"
            return
        }
        Task {
            do {
                try await store.batchDeleteTransactions(ids: ids, requestID: requestID)
                batchDeleteRequestID = nil
                undoBatch = BillsUndoBatch(transactionIDs: ids, requestID: UUID())
                exitBatch()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func undoBatchDelete(_ batch: BillsUndoBatch) {
        Task {
            do {
                try await store.restoreDeletedTransactions(ids: batch.transactionIDs, requestID: batch.requestID)
                undoBatch = nil
            } catch {
                errorMessage = "撤销删除失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Transaction row

struct BillsRowView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services

    let transaction: TransactionAggregate
    var isSelecting: Bool = false
    var isSelected: Bool = false

    var body: some View {
        let hidden = services.isAmountHidden
        let lines = TxPresentation.amountLines(transaction, store: store)
        HStack(alignment: .top, spacing: 10) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            ZStack {
                Circle()
                    .fill(TxPresentation.kindTint(transaction.kind).opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: TxPresentation.kindSymbol(transaction.kind))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TxPresentation.kindTint(transaction.kind))
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(TxPresentation.title(transaction, store: store))
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if transaction.kind != .expense && transaction.kind != .income {
                        Text(transaction.kind.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                }
                let sub = TxPresentation.subtitle(transaction, store: store)
                if !sub.isEmpty {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let shared = transaction.sharedExpenseDetails, shared.payerKind == .iPaid {
                    Text("本人份额 \(TxFormat.money(shared.ownMinor, shared.currencyCode, hidden: hidden)) · 已收/未结见详情")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(TxFormat.time(transaction.occurredAt, calendar: store.calendar))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                ForEach(lines) { line in
                    HStack(spacing: 4) {
                        if let label = line.label {
                            Text(label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        TxAmountText(
                            minor: line.minor,
                            currencyCode: line.currencyCode,
                            showSign: true,
                            font: .subheadline,
                            weight: .semibold,
                            color: line.minor > 0 ? .green : .primary
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TxPresentation.accessibilitySummary(transaction, store: store, hidden: hidden, calendar: store.calendar))
        .accessibilityAddTraits(isSelecting && isSelected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityIdentifier("bills.row.\(transaction.logicalID.uuidString)")
    }
}
