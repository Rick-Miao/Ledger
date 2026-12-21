import SwiftUI
import UIKit
import LedgerCore

// MARK: - 导出筛选模型

/// 导出币种选择：未选择 / 全部币种（仅 CSV、Excel）/ 单一币种（PDF 必须）。
private enum ExportCurrencyChoice: Hashable {
    case all
    case specific(String)
}

private enum ExportUIFilterError: Error, LocalizedError {
    case invalidCustomRange
    case pdfNeedsSpecificCurrency

    var errorDescription: String? {
        switch self {
        case .invalidCustomRange: return "自定义结束日期不能早于开始日期。"
        case .pdfNeedsSpecificCurrency: return "PDF 为单币种报表，必须选择一个具体币种。"
        }
    }
}

private enum ExportPreviewState: Equatable {
    case idle
    case needsCurrency
    case ready(rowCount: Int, rangeLabel: String, currencySummary: String)
    case failed(String)
}

// MARK: - 导出页

/// 导出数据页（CSV / 真实 XLSX / 原生中文 PDF）。
///
/// - 无自身 `NavigationStack`：root 以 `NavigationStack { ExportView(initialFilter:) }` sheet 呈现；设置中 push 进入。
/// - 必须先显式选择币种：PDF 只允许单一币种；CSV/XLSX 可选“全部币种”，各币种独立汇总、不混币合计。
/// - 生成前展示行数/范围/敏感提示；`await services.authorize(reason:)` 通过后才调用 `store.exportCSV/exportXLSX/exportPDF`。
/// - 结果 Data 写入临时受保护文件，通过 `ShareLink` 交给系统分享/存储到 Files；临时文件会被清理。
struct ExportView: View {
    private let initialFilter: TransactionFilter?

    init(initialFilter: TransactionFilter? = nil) {
        self.initialFilter = initialFilter
    }

    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var didLoad = false

    // 可编辑筛选
    @State private var selectedKinds: Set<TransactionKind> = []
    @State private var selectedAccountIDs: Set<UUID> = []
    @State private var selectedCategoryIDs: Set<UUID> = []
    @State private var currencyChoice: ExportCurrencyChoice?
    @State private var datePreset: DateRangePreset = .all
    @State private var customStart = Date()
    @State private var customEnd = Date()

    /// 来自账单/统计、导出页不可编辑但会保留的筛选（搜索词、标签、交易对象、金额区间）。
    @State private var baseFilter: TransactionFilter = .all

    // 格式与选项
    @State private var format: LedgerExportFormat = .csv
    @State private var includeDetails = true
    @State private var includeCharts = true

    // 预览与生成
    @State private var previewState: ExportPreviewState = .idle
    @State private var isExporting = false
    @State private var errorMessage: String?
    @State private var exportResult: LedgerExportResult?
    @State private var exportFileURL: URL?
    @State private var resultSignature: String?
    @State private var showSensitiveConfirm = false

    // MARK: - Derived

    private var lockedCurrencyCode: String? {
        baseFilter.amountRange?.currencyCode
    }

    private var availableCurrencies: [String] {
        var codes = store.projection.knownCurrencyCodes
        if let selected = currencyCodeForFilter, !codes.contains(selected) {
            codes.append(selected)
        }
        if let locked = lockedCurrencyCode, !codes.contains(locked) {
            codes.append(locked)
        }
        return codes
    }

    private var currencyCodeForFilter: String? {
        if let locked = lockedCurrencyCode { return locked }
        switch currencyChoice {
        case .specific(let code): return code
        case .all, .none: return nil
        }
    }

    private var isPDF: Bool { format == .pdf }

    private var validationMessage: String? {
        if currencyChoice == nil {
            return "请先选择导出币种：PDF 必须为单一币种；CSV / Excel 可选择具体币种或“全部币种”（各币种独立汇总，不混币合计）。"
        }
        if format == .pdf, currencyChoice == .all {
            return "PDF 为单币种报表，请选择一个具体币种（不能选择“全部币种”）。"
        }
        if datePreset == .custom, customStart > customEnd {
            return "自定义结束日期不能早于开始日期。"
        }
        return nil
    }

    private var previewTaskID: String {
        didLoad ? "\(currentSignature)" : "unloaded"
    }

    /// 当前所有导出条件签名；条件变化时预览重算、旧临时结果清理。
    private var currentSignature: String {
        let kinds = selectedKinds.map(\.rawValue).sorted().joined(separator: ",")
        let accounts = selectedAccountIDs.map(\.uuidString).sorted().joined(separator: ",")
        let categories = selectedCategoryIDs.map(\.uuidString).sorted().joined(separator: ",")
        let currency: String
        switch currencyChoice {
        case .none: currency = "none"
        case .all: currency = "all"
        case .specific(let code): currency = "code:\(code)"
        }
        let start = Int(customStart.timeIntervalSince1970)
        let end = Int(customEnd.timeIntervalSince1970)
        return "\(kinds)#\(accounts)#\(categories)#\(currency)#\(datePreset.rawValue)#\(start)#\(end)#\(baseFilter.hashValue)#\(format.rawValue)#\(includeDetails)#\(includeCharts)"
    }

    private var hasInheritedFilters: Bool {
        let search = baseFilter.searchText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !search.isEmpty
            || !(baseFilter.tagIDs ?? []).isEmpty
            || !(baseFilter.counterpartyIDs ?? []).isEmpty
            || baseFilter.amountRange != nil
    }

    private var inheritedSummary: String {
        var parts: [String] = []
        if let search = baseFilter.searchText?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            parts.append("搜索词：“\(search)”")
        }
        if let ids = baseFilter.tagIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.tagsByID[$0]?.name }.sorted()
            parts.append("标签：" + (names.isEmpty ? "其他 \(ids.count) 项" : names.joined(separator: "、")))
        }
        if let ids = baseFilter.counterpartyIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.counterpartiesByID[$0]?.name }.sorted()
            parts.append("交易对象：" + (names.isEmpty ? "其他 \(ids.count) 项" : names.joined(separator: "、")))
        }
        if let range = baseFilter.amountRange {
            var bounds: [String] = []
            if let min = range.minMinor {
                bounds.append("≥ " + CurrencyCatalog.decimalString(minor: min, currencyCode: range.currencyCode) + " " + range.currencyCode)
            }
            if let max = range.maxMinor {
                bounds.append("≤ " + CurrencyCatalog.decimalString(minor: max, currencyCode: range.currencyCode) + " " + range.currencyCode)
            }
            parts.append("金额区间：" + (bounds.isEmpty ? range.currencyCode : bounds.joined(separator: " 且 ")))
        }
        return parts.joined(separator: "；")
    }

    private var baseSourceSummary: String? {
        guard let initial = initialFilter, !initial.isEmpty else { return nil }
        var parts: [String] = []
        if let kinds = initial.kinds, !kinds.isEmpty {
            parts.append("类型：" + kinds.map(\.title).sorted().joined(separator: "/"))
        }
        if let ids = initial.accountIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.accountsByID[$0]?.name }.sorted()
            parts.append("账户：" + (names.isEmpty ? "\(ids.count) 个" : names.joined(separator: "、")))
        }
        if let code = initial.currencyCode, !code.isEmpty {
            parts.append("币种：\(code.uppercased())")
        }
        if let ids = initial.categoryIDs, !ids.isEmpty {
            let names = ids.compactMap { store.projection.categoriesByID[$0]?.name }.sorted()
            parts.append("分类：" + (names.isEmpty ? "\(ids.count) 个" : names.joined(separator: "、")))
        }
        if let range = initial.occurredAt {
            parts.append("日期：" + LedgerDateText.rangeTitle(range.start, range.end, timeZoneID: store.calendar.timeZoneID))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "；")
    }

    private var accountsSummary: String {
        if selectedAccountIDs.isEmpty { return "全部账户" }
        return "已选 \(selectedAccountIDs.count) 个账户"
    }

    private var categoriesSummary: String {
        if selectedCategoryIDs.isEmpty { return "全部分类" }
        return "已选 \(selectedCategoryIDs.count) 个分类"
    }

    private var kindsSummary: String {
        if selectedKinds.isEmpty { return "全部类型" }
        return selectedKinds.map(\.title).sorted().joined(separator: "、")
    }

    private var shortFormatTitle: (LedgerExportFormat) -> String {
        { value in
            switch value {
            case .csv: return "CSV"
            case .xlsx: return "Excel"
            case .pdf: return "PDF"
            }
        }
    }

    private var formatDescription: String {
        switch format {
        case .csv:
            return "UTF-8 BOM + RFC 4180，逻辑一笔交易一行；日期、类型、账户、币种、金额、分类明细、标签、商家、备注、关联 ID 等稳定列，复杂嵌套用转义 JSON。可包含多币种（逐笔列明币种，不混合合计）。"
        case .xlsx:
            return "真实 .xlsx 工作簿，至少四表：账单明细、账户资金变动、分币种收支汇总、分类汇总。金额单元格为数字并保留精确文本列；各币种独立汇总，没有混币种总计。"
        case .pdf:
            return "原生分页中文 PDF 报表：标题、生成日期、范围与单一币种、净资产/收支概览、分类汇总、趋势图（可选）与交易明细（可选）。必须选择一个具体币种，绝不混币种合计。"
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if didLoad {
                formContent
            } else {
                LedgerLoadingView(text: "正在准备导出选项…")
            }
        }
        .navigationTitle("导出数据")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
                    .disabled(isExporting)
                    .accessibilityIdentifier("export.close")
            }
        }
        .task {
            loadIfNeeded()
        }
        .task(id: previewTaskID) {
            await refreshPreview()
        }
        .onChange(of: currentSignature) { _, _ in
            // 任何条件变化：旧的临时导出结果不再与当前筛选一致，立即清理避免误分享。
            clearTemporaryResult()
        }
        .onDisappear {
            cleanStaleTemporaryExports()
        }
        .confirmationDialog(
            "导出敏感财务数据？",
            isPresented: $showSensitiveConfirm,
            titleVisibility: .visible
        ) {
            Button("继续并验证身份") {
                generateExport()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(sensitiveConfirmMessage)
        }
    }

    private var sensitiveConfirmMessage: String {
        let countText: String
        if case .ready(let rowCount, _, _) = previewState {
            countText = "\(rowCount) 笔交易"
        } else {
            countText = "当前筛选范围内的交易"
        }
        let authText = services.isAppLockEnabled
            ? "继续后需要验证身份（生物识别或应用密码）。"
            : "继续后将直接生成文件，请确认已了解上述风险。"
        return "将导出 \(countText)（\(format.title)）。文件包含敏感财务信息，CSV / Excel / PDF 文件不加密，请妥善保管并仅分享给可信对象。\(authText)"
    }

    private var formContent: some View {
        Form {
            sourceSection
            currencySection
            dateRangeSection
            kindsSection
            accountCategorySection
            if hasInheritedFilters {
                inheritedSection
            }
            formatSection
            previewSection
            sensitiveSection
            actionSection
            resultSection
        }
        .disabled(isExporting)
    }

    // MARK: - Source

    @ViewBuilder
    private var sourceSection: some View {
        if let initial = initialFilter, !initial.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("已载入来自账单 / 统计的筛选", systemImage: "line.3.horizontal.decrease.circle.fill")
                        .font(.subheadline.weight(.semibold))
                    if let summary = baseSourceSummary {
                        Text(summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("以下币种、时间范围、类型、账户与分类均可继续修改；导出不受原页面状态影响。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("export.initialFilterBanner")
            } header: {
                Text("导出范围来源")
            } footer: {
                Text("从设置进入时为无初始筛选（全部数据）；初始筛选只作为起点，不会改动账单或统计页的筛选条件。")
            }
        }
    }

    // MARK: - Currency

    private var currencySection: some View {
        Section {
            if let locked = lockedCurrencyCode {
                HStack(spacing: 12) {
                    Image(systemName: "banknote.fill")
                        .foregroundStyle(.green)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导出币种：\(locked)")
                            .font(.body.weight(.medium))
                        Text("来自账单/统计的金额区间筛选已限定币种；如需更换，请先清除“继承的其他筛选”。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("export.currencyLocked")
            } else {
                Picker("导出币种", selection: currencyBinding) {
                    Text("请选择导出币种…").tag(ExportCurrencyChoice?.none)
                    Text("全部币种（分币种独立汇总，不合计）").tag(ExportCurrencyChoice?.some(.all))
                    ForEach(availableCurrencies, id: \.self) { code in
                        Text(currencyLabel(code)).tag(ExportCurrencyChoice?.some(.specific(code)))
                    }
                }
                .accessibilityIdentifier("export.currency")
            }

            if format == .pdf {
                if currencyChoice == .all {
                    Label("PDF 为单币种报表：请在上方选择一个具体币种，不能选择“全部币种”。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("export.pdfCurrencyHint")
                } else {
                    Text("PDF 为单币种报表；将按所选币种输出净资产、收支、分类与趋势（其他币种不会混入）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("导出币种（必选）")
        } footer: {
            Text("币种必须由你显式选择，不猜测。PDF 只能选择一个具体币种；CSV / Excel 可选择“全部币种”——每个币种分别列示与汇总，绝不折算或混币种合计。选择具体币种时只导出含该币种的交易。")
        }
    }

    private func currencyLabel(_ code: String) -> String {
        if let currency = CurrencyCatalog.currency(for: code) {
            return "\(currency.code) · \(currency.name)"
        }
        return code
    }

    private var currencyBinding: Binding<ExportCurrencyChoice?> {
        Binding(
            get: { currencyChoice },
            set: { newValue in
                if let locked = lockedCurrencyCode {
                    currencyChoice = .specific(locked)
                } else {
                    currencyChoice = newValue
                }
            }
        )
    }

    // MARK: - Date range

    private var dateRangeSection: some View {
        Section {
            Picker("时间范围", selection: $datePreset) {
                ForEach(DateRangePreset.allCases, id: \.self) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .accessibilityIdentifier("export.datePreset")

            if datePreset == .custom {
                DatePicker("开始日期", selection: $customStart, displayedComponents: .date)
                    .accessibilityIdentifier("export.customStart")
                DatePicker("结束日期（含当日）", selection: $customEnd, displayedComponents: .date)
                    .accessibilityIdentifier("export.customEnd")
                if customStart > customEnd {
                    Label("结束日期不能早于开始日期。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if let rangeText = resolvedRangeText {
                HStack {
                    Text("实际范围")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(rangeText)
                        .font(.subheadline)
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("export.rangeSummary")
            }
        } header: {
            Text("时间范围")
        } footer: {
            Text("按报表时区（\(LedgerDateText.timeZoneSummary(store.calendar.timeZoneID))）的 Gregorian 日历分日；自定义区间包含起止两日。时间范围与账单/统计查询使用同一套半开区间口径。")
        }
    }

    private var resolvedRangeText: String? {
        switch datePreset {
        case .custom:
            guard customStart <= customEnd, let range = store.calendar.dayRange(from: customStart, through: customEnd) else {
                return "自定义范围无效"
            }
            return LedgerDateText.rangeTitle(range.start, range.end, timeZoneID: store.calendar.timeZoneID)
        case .all:
            return "全部时间（按筛选结果）"
        default:
            guard let range = try? store.calendar.dateRange(preset: datePreset, now: store.now()) else { return nil }
            return LedgerDateText.rangeTitle(range.start, range.end, timeZoneID: store.calendar.timeZoneID)
        }
    }

    // MARK: - Kinds

    private var kindsSection: some View {
        Section {
            ForEach(TransactionKind.allCases, id: \.self) { kind in
                let selected = selectedKinds.contains(kind)
                Button {
                    if selected {
                        selectedKinds.remove(kind)
                    } else {
                        selectedKinds.insert(kind)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: LedgerTransactionStyle.icon(for: kind))
                            .foregroundStyle(LedgerTransactionStyle.tint(for: kind))
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text(kind.title)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .frame(minHeight: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(kind.title)，\(selected ? "已选择" : "未选择")")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("export.kind.\(kind.rawValue)")
            }

            HStack {
                Text("已选类型")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(kindsSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                if !selectedKinds.isEmpty {
                    Button("清空") { selectedKinds.removeAll() }
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("export.clearKinds")
                }
            }
        } header: {
            Text("交易类型（可多选）")
        } footer: {
            Text("不选择任何类型表示全部类型。类型过滤与账单筛选一致：退款、分账、结算等也按各自类型单独筛选，不会把转账或校准计入收支。")
        }
    }

    // MARK: - Accounts & categories

    private var accountCategorySection: some View {
        Section {
            NavigationLink {
                ExportAccountPickerView(selection: $selectedAccountIDs)
            } label: {
                HStack {
                    Label("账户", systemImage: "building.columns")
                    Spacer(minLength: 8)
                    Text(accountsSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 36)
            }
            .accessibilityIdentifier("export.accountsLink")

            NavigationLink {
                ExportCategoryPickerView(selection: $selectedCategoryIDs)
            } label: {
                HStack {
                    Label("分类", systemImage: "square.grid.2x2")
                    Spacer(minLength: 8)
                    Text(categoriesSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 36)
            }
            .accessibilityIdentifier("export.categoriesLink")
        } header: {
            Text("账户与分类（可多选，任一命中）")
        } footer: {
            Text("不选表示不限。账户过滤命中任一端（转账不会重复）；分类按 allocation 匹配，选择一级分类会包含其下全部二级分类。")
        }
    }

    // MARK: - Inherited filters

    private var inheritedSection: some View {
        Section {
            Text(inheritedSummary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("export.inheritedSummary")
            Button(role: .destructive) {
                clearInheritedFilters()
            } label: {
                Label("清除继承的其他筛选", systemImage: "xmark.circle")
            }
            .accessibilityIdentifier("export.clearInherited")
        } header: {
            Text("继承的其他筛选")
        } footer: {
            Text("这些筛选来自账单/统计页，导出页不提供逐项编辑；如不需要可一键清除（不会影响上面的币种、时间、类型、账户与分类选择）。")
        }
    }

    private func clearInheritedFilters() {
        let keepCurrency = currencyCodeForFilter
        baseFilter = .all
        if let keepCurrency {
            currencyChoice = .specific(keepCurrency)
        }
    }

    // MARK: - Format

    private var formatSection: some View {
        Section {
            Picker("导出格式", selection: $format) {
                ForEach(LedgerExportFormat.allCases, id: \.self) { item in
                    Text(shortFormatTitle(item)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("export.format")

            Text(formatDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("export.formatDescription")

            if isPDF {
                Toggle("包含交易明细表", isOn: $includeDetails)
                    .accessibilityIdentifier("export.includeDetails")
                Toggle("包含趋势图表", isOn: $includeCharts)
                    .accessibilityIdentifier("export.includeCharts")
            }
        } header: {
            Text("导出格式")
        } footer: {
            if isPDF {
                Text("PDF 明细与图表可在生成时选择；即使不选明细，也会输出概览、分类与范围说明。空结果仍生成有效报表。")
            } else {
                Text("CSV / Excel 始终包含当前筛选命中的全部交易；空结果仍导出表头 / 有效工作簿与空汇总。")
            }
        }
    }

    // MARK: - Preview

    private var previewSection: some View {
        Section {
            switch previewState {
            case .idle:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在计算预计导出行数…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .needsCurrency:
                VStack(alignment: .leading, spacing: 6) {
                    Label("请先选择导出币种", systemImage: "banknote")
                        .font(.subheadline.weight(.semibold))
                    Text("选择后将通过 store.queryTransactions 预览命中的交易笔数与时间范围。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("export.preview.needsCurrency")
            case .ready(let rowCount, let rangeLabel, let currencySummary):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("预计导出")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("\(rowCount) 笔交易")
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(rowCount == 0 ? Color.secondary : Color.primary)
                        Spacer(minLength: 0)
                    }
                    previewRow(title: "时间范围", value: rangeLabel)
                    previewRow(title: "币种", value: currencySummary)
                    if rowCount == 0 {
                        Text("当前条件没有命中交易；仍可导出：CSV / Excel 会生成表头与空汇总，PDF 会生成含范围说明的有效空报表。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("预计导出 \(rowCount) 笔交易，时间范围 \(rangeLabel)，币种 \(currencySummary)")
                .accessibilityIdentifier("export.preview.ready")
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("export.preview.failed")
            }
        } header: {
            Text("导出预览")
        } footer: {
            Text("预览由 store.queryTransactions 按与账单/导出相同的过滤逻辑计算；实际导出再次由 store.exportCSV / exportXLSX / exportPDF 按同一条件查询并生成，不在 UI 中重复实现筛选或汇总。")
        }
    }

    private func previewRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Sensitive notice

    private var sensitiveSection: some View {
        Section {
            SettingsNoticeBanner(
                message: "导出文件包含敏感财务信息（金额、账户、分类、交易对象、备注等）。CSV / Excel / PDF 文件不加密，请妥善保管并仅分享给可信对象。导出不包含应用密码、生物识别资料或 Keychain 内容。",
                style: .warning
            )
            .accessibilityIdentifier("export.sensitiveNotice")
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
    }

    // MARK: - Action

    private var actionSection: some View {
        Section {
            if let errorMessage {
                LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                    .accessibilityIdentifier("export.error")
            }

            Button {
                requestExport()
            } label: {
                HStack(spacing: 8) {
                    if isExporting {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up.on.square.fill")
                    }
                    Text(isExporting ? "正在生成导出文件…" : "生成导出文件")
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isExporting || !didLoad || validationMessage != nil)
            .accessibilityIdentifier("export.generate")

            if let validationMessage {
                Label(validationMessage, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("export.validationMessage")
            }

            if isExporting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查询交易并生成文件；完成前请保持本页打开。生成后会先验证身份（如已启用应用锁）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            Text("点击生成后先弹出敏感数据确认；确认后再验证身份（启用应用锁时）。未通过验证、已锁定或取消时不会生成任何文件。生成使用 store 的导出编排：CSV / XLSX / PDF 全部调用 dataops 的真实 API。")
        }
    }

    // MARK: - Result

    @ViewBuilder
    private var resultSection: some View {
        if let result = exportResult, let url = exportFileURL, resultSignature == currentSignature {
            Section {
                SettingsNoticeBanner(message: "导出文件已生成：\(result.fileName)", style: .success)
                    .accessibilityIdentifier("export.success")

                resultRow(title: "格式", value: result.format.title)
                resultRow(title: "交易行数", value: "\(result.rowCount) 笔")
                resultRow(title: "文件大小", value: SettingsFormatters.byteCount(result.data.count))
                resultRow(title: "时间范围", value: result.rangeLabel)
                if let pages = result.pageCount {
                    resultRow(title: "PDF 页数", value: "\(pages) 页")
                }
                if let currency = result.currencyCode {
                    resultRow(title: "报表币种", value: currency)
                }
                if let description = result.filterDescription, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("export.resultFilterDescription")
                }

                ShareLink(item: url) {
                    Label("保存或分享导出文件", systemImage: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("export.share")

                Button(role: .destructive) {
                    clearTemporaryResult()
                } label: {
                    Label("清理临时文件", systemImage: "trash")
                }
                .accessibilityIdentifier("export.clearTemp")
            } header: {
                Text("导出结果")
            } footer: {
                Text("文件已写入临时受保护目录（\(result.fileName)）。通过系统分享面板可存储到“文件”、iCloud Drive 或发送给可信对象。修改任何筛选/格式、重新生成或离开本页时，旧临时文件会被清理；系统也可能回收临时目录，请及时保存到你需要的位置。\(result.sensitiveWarning)")
            }
        }
    }

    private func resultRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(value)")
    }

    // MARK: - Load

    private func loadIfNeeded() {
        guard !didLoad else { return }
        let base = initialFilter ?? .all
        baseFilter = TransactionFilter(
            searchText: base.searchText,
            tagIDs: base.tagIDs,
            counterpartyIDs: base.counterpartyIDs,
            amountRange: base.amountRange
        )
        selectedKinds = base.kinds ?? []
        selectedAccountIDs = base.accountIDs ?? []
        selectedCategoryIDs = base.categoryIDs ?? []
        if let code = base.effectiveCurrencyCode {
            currencyChoice = .specific(code)
        } else {
            currencyChoice = nil
        }
        if let range = base.occurredAt, range.isValid {
            datePreset = .custom
            customStart = range.start
            let candidateEnd = range.end.addingTimeInterval(-1)
            customEnd = candidateEnd >= range.start ? candidateEnd : range.start
        } else {
            datePreset = .all
            customStart = store.calendar.startOfMonth(containing: store.now())
            customEnd = store.now()
        }
        didLoad = true
    }

    // MARK: - Filter building

    private func resolvedDateRange() throws -> DateRange? {
        switch datePreset {
        case .custom:
            guard customStart <= customEnd else { throw ExportUIFilterError.invalidCustomRange }
            guard let range = store.calendar.dayRange(from: customStart, through: customEnd) else {
                throw ExportUIFilterError.invalidCustomRange
            }
            return range
        default:
            return try store.calendar.dateRange(preset: datePreset, now: store.now())
        }
    }

    private func makeFilter() throws -> TransactionFilter {
        var filter = TransactionFilter(
            searchText: baseFilter.searchText,
            kinds: selectedKinds.isEmpty ? nil : selectedKinds,
            accountIDs: selectedAccountIDs.isEmpty ? nil : selectedAccountIDs,
            currencyCode: currencyCodeForFilter,
            categoryIDs: selectedCategoryIDs.isEmpty ? nil : selectedCategoryIDs,
            tagIDs: baseFilter.tagIDs,
            counterpartyIDs: baseFilter.counterpartyIDs,
            amountRange: baseFilter.amountRange,
            occurredAt: try resolvedDateRange()
        )
        if let locked = lockedCurrencyCode {
            // baseFilter.amountRange 会限定币种；这里保持显式币种与之一致。
            filter.currencyCode = locked
        }
        return filter
    }

    // MARK: - Preview

    private func refreshPreview() async {
        guard didLoad else { return }
        // 轻量防抖：连续切换选项时只对最后一次计算预览。
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard !Task.isCancelled else { return }

        if currencyChoice == nil {
            previewState = .needsCurrency
            return
        }
        if datePreset == .custom, customStart > customEnd {
            previewState = .failed("自定义结束日期不能早于开始日期。")
            return
        }
        do {
            let filter = try makeFilter()
            let result = try store.queryTransactions(filter)
            let range = try resolvedDateRange()
            let rangeLabel: String
            if let range {
                rangeLabel = LedgerDateText.rangeTitle(range.start, range.end, timeZoneID: store.calendar.timeZoneID)
            } else if let newest = result.transactions.first?.occurredAt, let oldest = result.transactions.last?.occurredAt {
                let tz = store.calendar.timeZoneID
                rangeLabel = "全部时间（\(SettingsFormatters.day(oldest, timeZoneID: tz)) – \(SettingsFormatters.day(newest, timeZoneID: tz))）"
            } else {
                rangeLabel = "全部时间（当前筛选无交易）"
            }
            let currencySummary: String
            if let code = currencyCodeForFilter {
                currencySummary = code
            } else {
                let codes = result.currencySummaries.map(\.currencyCode).sorted()
                currencySummary = codes.isEmpty ? "全部币种（当前无交易）" : "全部币种（\(codes.joined(separator: "、"))，分别汇总不合计）"
            }
            previewState = .ready(rowCount: result.totalCount, rangeLabel: rangeLabel, currencySummary: currencySummary)
        } catch {
            previewState = .failed(error.localizedDescription)
        }
    }

    // MARK: - Generate

    private func requestExport() {
        errorMessage = nil
        if services.isLocked {
            errorMessage = "当前已锁定，无法导出；请先解锁后再试。"
            return
        }
        if let issue = validationMessage {
            errorMessage = issue
            return
        }
        showSensitiveConfirm = true
    }

    private func generateExport() {
        guard !isExporting else { return }
        errorMessage = nil
        if services.isLocked {
            errorMessage = "当前已锁定，无法导出；请先解锁后再试。"
            return
        }
        if let issue = validationMessage {
            errorMessage = issue
            return
        }
        let signature = currentSignature
        let chosenFormat = format
        let chosenChoice = currencyChoice
        let details = includeDetails
        let charts = includeCharts
        isExporting = true
        Task { @MainActor in
            defer { isExporting = false }
            // 先让进度状态渲染，再进入身份验证与文件生成。
            await Task.yield()
            let authorized = await services.authorize(reason: "导出账本数据（\(chosenFormat.title)）")
            guard authorized else {
                errorMessage = "未通过身份验证，已取消导出；未生成任何文件。"
                return
            }
            do {
                let filter = try makeFilter()
                let now = store.now()
                let result: LedgerExportResult
                switch chosenFormat {
                case .csv:
                    result = try store.exportCSV(filter: filter, now: now)
                case .xlsx:
                    result = try store.exportXLSX(filter: filter, now: now, appVersion: SettingsInfo.appVersionForExport)
                case .pdf:
                    guard case .specific(let code)? = chosenChoice else {
                        throw ExportUIFilterError.pdfNeedsSpecificCurrency
                    }
                    result = try store.exportPDF(
                        filter: filter,
                        currencyCode: code,
                        includeDetails: details,
                        includeCharts: charts,
                        now: now,
                        appVersion: SettingsInfo.appVersionForExport
                    )
                }
                guard let url = writeTemporaryFile(result: result) else { return }
                clearTemporaryResult()
                exportResult = result
                exportFileURL = url
                resultSignature = signature
                errorMessage = nil
            } catch {
                errorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Temp files

    private func exportDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LedgerExports", isDirectory: true)
    }

    private func writeTemporaryFile(result: LedgerExportResult) -> URL? {
        let fm = FileManager.default
        let dir = exportDirectory()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let safeName = result.fileName
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            let url = dir.appendingPathComponent(safeName)
            try result.data.write(to: url, options: [.atomic, .completeFileProtection])
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            return url
        } catch {
            errorMessage = "写入临时导出文件失败：\(error.localizedDescription)。未生成可分享文件。"
            return nil
        }
    }

    private func clearTemporaryResult() {
        if let exportFileURL {
            try? FileManager.default.removeItem(at: exportFileURL)
        }
        exportFileURL = nil
        exportResult = nil
        resultSignature = nil
    }

    /// 清理临时导出目录中超过 24 小时的旧文件（不影响刚刚生成、正在分享的文件）。
    private func cleanStaleTemporaryExports() {
        let fm = FileManager.default
        let dir = exportDirectory()
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for item in items {
            guard item != exportFileURL else { continue }
            let values = try? item.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }
}

// MARK: - 账户多选

private struct ExportAccountPickerView: View {
    @Binding var selection: Set<UUID>

    @Environment(LedgerStore.self) private var store

    private var accounts: [Account] {
        store.projection.accounts
            .filter { !$0.isSystem }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        List {
            Section {
                if accounts.isEmpty {
                    Text("还没有账户，导出时账户条件将视为不限。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(accounts) { account in
                        let selected = selection.contains(account.id)
                        Button {
                            if selected {
                                selection.remove(account.id)
                            } else {
                                selection.insert(account.id)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: account.icon.isEmpty ? "wallet.pass.fill" : account.icon)
                                    .font(.body)
                                    .foregroundStyle(Color(ledgerHex: account.colorHex))
                                    .frame(width: 26)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.name)
                                        .foregroundStyle(account.isArchived ? Color.secondary : Color.primary)
                                        .lineLimit(2)
                                    Text(accountSubtitle(account))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(account.name)，\(accountSubtitle(account))，\(selected ? "已选择" : "未选择")")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("export.accountPicker.row.\(account.id.uuidString)")
                    }
                }
            } header: {
                Text("账户（可多选，选中任一即命中）")
            } footer: {
                Text("不选任何账户表示不限账户。转账交易只要命中转出或转入任一端即包含，且逻辑上只导出一行、不会重复。归档账户仍可筛选历史交易；隐藏只影响展示，不影响导出范围。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("导出账户")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空") { selection.removeAll() }
                    .disabled(selection.isEmpty)
                    .accessibilityIdentifier("export.accountPicker.clear")
            }
        }
    }

    private func accountSubtitle(_ account: Account) -> String {
        var parts: [String] = [account.currencyCode]
        if account.isArchived { parts.append("已归档") }
        if account.isHidden { parts.append("隐藏") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 分类多选

private struct ExportCategoryPickerView: View {
    @Binding var selection: Set<UUID>

    @Environment(LedgerStore.self) private var store

    private var expenseCategories: [LedgerCore.Category] {
        ordered(store.projection.categories.filter { $0.direction == .expense })
    }

    private var incomeCategories: [LedgerCore.Category] {
        ordered(store.projection.categories.filter { $0.direction == .income })
    }

    private func ordered(_ items: [LedgerCore.Category]) -> [LedgerCore.Category] {
        // 一级在前；每个一级分类后紧跟其子分类，保持层级可读。
        let parents = items.filter { $0.parentID == nil }.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
        var result: [LedgerCore.Category] = []
        for parent in parents {
            result.append(parent)
            let children = items.filter { $0.parentID == parent.id }.sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
            result.append(contentsOf: children)
        }
        let listed = Set(result.map(\.id))
        let orphans = items.filter { !listed.contains($0.id) }
        result.append(contentsOf: orphans)
        return result
    }

    var body: some View {
        List {
            categorySection(title: "支出分类", categories: expenseCategories)
            categorySection(title: "收入分类", categories: incomeCategories)
            if !selection.isEmpty {
                Section {
                    Button(role: .destructive) {
                        selection.removeAll()
                    } label: {
                        Label("清空已选分类", systemImage: "xmark.circle")
                    }
                    .accessibilityIdentifier("export.categoryPicker.clear")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("导出分类")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func categorySection(title: String, categories: [LedgerCore.Category]) -> some View {
        Section {
            if categories.isEmpty {
                Text("还没有\(title)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(categories) { category in
                    let selected = selection.contains(category.id)
                    Button {
                        if selected {
                            selection.remove(category.id)
                        } else {
                            selection.insert(category.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            if category.parentID != nil {
                                Spacer().frame(width: 16)
                            }
                            Circle()
                                .fill(Color(ledgerHex: category.colorHex))
                                .frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                            Image(systemName: category.icon.isEmpty ? "tag.fill" : category.icon)
                                .font(.caption)
                                .foregroundStyle(Color(ledgerHex: category.colorHex))
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.name)
                                    .foregroundStyle(category.archived ? Color.secondary : Color.primary)
                                    .lineLimit(2)
                                Text(categorySubtitle(category))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(category.name)，\(categorySubtitle(category))，\(selected ? "已选择" : "未选择")")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("export.categoryPicker.row.\(category.id.uuidString)")
                }
            }
        } header: {
            Text("\(title)（可多选，任一命中）")
        } footer: {
            if title == "支出分类" {
                Text("不选任何分类表示不限。选择一级分类会包含其下全部二级分类；分类按 allocation 匹配。已归档分类仍可筛选历史交易。")
            }
        }
    }

    private func categorySubtitle(_ category: LedgerCore.Category) -> String {
        var parts: [String] = []
        if let parentID = category.parentID, let parent = store.projection.categoriesByID[parentID] {
            parts.append("二级 · 父级：\(parent.name)")
        } else {
            parts.append("一级（含子分类）")
        }
        if category.archived { parts.append("已归档") }
        if category.isSystem { parts.append("系统未分类") }
        return parts.joined(separator: " · ")
    }
}
