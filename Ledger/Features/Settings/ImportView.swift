import SwiftUI
import UIKit
import UniformTypeIdentifiers
import LedgerCore

// MARK: - 导入 UI 模型

private enum ImportRowFilter: String, CaseIterable, Hashable {
    case all
    case attention
    case importing
    case skipped
    case errors

    var title: String {
        switch self {
        case .all: return "全部"
        case .attention: return "需处理"
        case .importing: return "将导入"
        case .skipped: return "将跳过"
        case .errors: return "错误"
        }
    }
}

/// 通用 CSV 映射草稿；全部留空/未选，必须由用户显式配置，Ledger 不猜测。
private struct CSVMappingDraft: Equatable {
    var dateColumn = ""
    var accountColumn = ""
    var currencyColumn = ""
    var amountColumn = ""
    var typeColumn = ""
    var categoryColumn = ""
    var tagsColumn = ""
    var noteColumn = ""
    var merchantColumn = ""
    var externalIDColumn = ""
    var positiveDirection: GenericCSVDirection?
    var negativeDirection: GenericCSVDirection?
    var dateFormat = ""
    var decimalSeparator = "."
    var tagSeparator = ";"
    var timeZoneID = ""

    init(timeZoneID: String) {
        self.timeZoneID = timeZoneID
    }
}

/// 行决策面板展示的候选/现有交易（仅展示层 DTO，不用于账务计算）。
private struct ImportCandidateInfo: Identifiable, Equatable {
    let id: UUID
    let title: String
    let subtitle: String
    let kindTitle: String
    let amountMinor: Int64
    let currencyCode: String
    let showSign: Bool
}

// MARK: - 导入页

/// CSV 导入页：选择 Files 文件 → dataops `prepareImport` 预览 → 通用 CSV 显式映射 →
/// 逐项处理冲突/相似候选 → `commitImport`（稳定 requestID 幂等）→ 展示 ImportBatch 结果。
///
/// - 无自身 `NavigationStack`（由设置页 push）。
/// - 不自行实现 CSV 解析、去重、校验或写入核心逻辑；全部经 `LedgerStore` 的 dataops API。
/// - 空/非法/编码/前向版本错误均保留已选文件与映射输入，不清空。
struct ImportView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var isPreparing = false
    @State private var isCommitting = false

    @State private var fileData: Data?
    @State private var fileName: String?

    @State private var preview: LedgerImportPreview?
    @State private var decisions: [Int: LedgerImportDecision] = [:]
    @State private var resolvedDecisionRows: Set<Int> = []
    @State private var commitRequestID: UUID?

    @State private var mappingDraft = CSVMappingDraft(timeZoneID: "")
    @State private var mappingHeaders: [String] = []
    @State private var showAdvancedMapping = false

    @State private var rowFilter: ImportRowFilter = .all
    @State private var inspectedRow: LedgerImportPreviewRow?

    @State private var outcome: LedgerImportOutcome?

    @State private var fileErrorMessage: String?
    @State private var actionErrorMessage: String?

    @State private var issueFileURL: URL?
    @State private var rejectedFileURL: URL?

    // MARK: - Derived

    private var mappingHeaderChoices: [String] {
        var seen = Set<String>()
        return mappingHeaders.filter { seen.insert($0).inserted }
    }

    private var pendingDecisionRowNumbers: [Int] {
        guard let preview else { return [] }
        return preview.requiresDecisionRowNumbers.filter { !resolvedDecisionRows.contains($0) }
    }

    private var pendingDecisionCount: Int { pendingDecisionRowNumbers.count }

    private var selectedToImportCount: Int {
        guard let preview else { return 0 }
        return preview.rows.filter { row in
            row.canImportAsNew && decisions[row.rowNumber]?.action == .importNew
        }.count
    }

    private var skippedRowCount: Int {
        guard let preview else { return 0 }
        return preview.totalRows - selectedToImportCount
    }

    private var isGenericPreview: Bool {
        preview?.format == .genericCSV
    }

    private var commitDisabledReason: String? {
        guard let preview else { return "请先选择 CSV 文件并预览。" }
        if isPreparing { return "正在准备导入预览…" }
        if preview.requiresConfiguration { return "请先完成通用 CSV 列映射并重新预览；配置不完整不会产生导入行。" }
        if preview.hasBlockingFileIssues { return "文件存在阻断问题，不能导入；请修正后重新选择文件。" }
        if preview.format == .empty || preview.rows.isEmpty { return "没有可导入的数据行。" }
        if pendingDecisionCount > 0 { return "还有 \(pendingDecisionCount) 行冲突/相似候选待你明确选择，处理后才能提交。" }
        if selectedToImportCount == 0 { return "当前没有选中的新交易（全部被跳过 / 重复 / 错误）。" }
        return nil
    }

    private var canCommit: Bool {
        commitDisabledReason == nil && !isCommitting && !isPreparing
    }

    private var commitButtonTitle: String {
        if isCommitting { return "正在写入导入结果…" }
        return "确认导入选中的 \(selectedToImportCount) 笔交易"
    }

    private var filteredRows: [LedgerImportPreviewRow] {
        guard let preview else { return [] }
        let rows = preview.rows.filter { row in
            switch rowFilter {
            case .all:
                return true
            case .attention:
                return row.requiresDecision || row.status == .error || row.status == .conflict
            case .importing:
                return row.canImportAsNew && decisions[row.rowNumber]?.action == .importNew
            case .skipped:
                return !(row.canImportAsNew && decisions[row.rowNumber]?.action == .importNew)
            case .errors:
                return row.status == .error
            }
        }
        if rowFilter == .all, rows.count > 300 {
            return Array(rows.prefix(300))
        }
        return rows
    }

    private var isRowListTruncated: Bool {
        guard let preview, rowFilter == .all else { return false }
        return preview.rows.count > 300
    }

    // MARK: - Body

    var body: some View {
        Form {
            if let fileErrorMessage {
                Section {
                    LedgerErrorBanner(message: fileErrorMessage, onDismiss: { self.fileErrorMessage = nil })
                        .accessibilityIdentifier("import.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if let outcome {
                outcomeSection(outcome)
                anotherImportSection
            } else {
                fileSection
                introSection
                mappingSection
                previewIssuesSection
                previewSummarySection
                rowListSection
                issueListSection
                commitSection
            }
        }
        .navigationTitle("导入 CSV")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
                    .disabled(isCommitting)
                    .accessibilityIdentifier("import.close")
            }
        }
        .disabled(isCommitting)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.commaSeparatedText, .delimitedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleFileResult(result)
        }
        .sheet(item: $inspectedRow) { row in
            ImportRowDecisionSheet(
                row: row,
                candidates: candidates(for: row),
                current: decisions[row.rowNumber]
            ) { decision in
                decisions[row.rowNumber] = decision
                if row.requiresDecision {
                    resolvedDecisionRows.insert(row.rowNumber)
                }
            }
        }
        .onDisappear {
            cleanStaleImportTemps()
        }
        .task {
            if mappingDraft.timeZoneID.isEmpty {
                mappingDraft = CSVMappingDraft(timeZoneID: store.settings.reportingTimeZoneID)
            }
        }
    }

    // MARK: - Intro guidance

    @ViewBuilder
    private var introSection: some View {
        if fileName == nil {
            Section {
                introRow(
                    icon: "doc.text.fill",
                    title: "Ledger CSV（自家格式，无损往返）",
                    text: "从本 App 导出的 CSV 带稳定版本字段与完整 payload_json，可还原转账两端、退款关联、分账、拆分、周期来源等复杂交易；重复导入已存在的相同交易会自动跳过，内容不同的冲突行需要你明确处理。"
                )
                introRow(
                    icon: "tablecells",
                    title: "通用 CSV（必须显式映射）",
                    text: "第三方 CSV 只支持收入 / 支出单账户映射。你需要显式选择日期、账户、币种、金额列以及正负金额方向规则；Ledger 不猜测列、账户、币种或方向。转账、退款、分账等复杂交易请使用 Ledger CSV 或 JSON 完整备份恢复。"
                )
                introRow(
                    icon: "checkmark.shield.fill",
                    title: "先预览，后确认；整批写入",
                    text: "选择文件后只读取并预览，不写入账本；冲突行与存在相似候选的行需逐项决定跳过、保留现有或作为新交易导入。提交时全部选中交易与一条 ImportBatch 在同一次原子写入中提交，任何校验失败整批拒绝；同一请求重试是幂等的。"
                )
                introRow(
                    icon: "exclamationmark.triangle.fill",
                    title: "导入文件也含敏感财务数据",
                    text: "导入的 CSV 与导出的错误清单/待修正行都包含财务信息，临时文件写入受保护目录并及时清理；通过系统分享保存到外部位置后请自行妥善保管。"
                )
            } header: {
                Text("导入须知")
            }
        }
    }

    private func introRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - File

    private var fileSection: some View {
        Section {
            if let fileName, fileData != nil {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "doc.text.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                        .frame(width: 30)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fileName)
                            .font(.body.weight(.medium))
                            .lineLimit(2)
                        Text(fileSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("import.fileInfo")

                Button {
                    fileErrorMessage = nil
                    showFileImporter = true
                } label: {
                    Label("更换 CSV 文件…", systemImage: "folder")
                }
                .disabled(isPreparing || isCommitting)
                .accessibilityIdentifier("import.changeFile")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("选择要导入的 CSV 文件", systemImage: "square.and.arrow.down.on.square")
                        .font(.subheadline.weight(.semibold))
                    Text("支持 Ledger 自家 CSV（无损往返）与通用 CSV（需显式列映射）。文件须为 UTF-8（可含 BOM）；其他编码请先转换为 UTF-8。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)

                Button {
                    fileErrorMessage = nil
                    showFileImporter = true
                } label: {
                    HStack(spacing: 8) {
                        if isPreparing {
                            ProgressView()
                        } else {
                            Image(systemName: "folder.badge.plus")
                        }
                        Text(isPreparing ? "正在读取并预览…" : "选择 CSV 文件…")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPreparing)
                .accessibilityIdentifier("import.pickFile")
            }

            if isPreparing, fileName != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在解析文件、校验行并生成预览…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("导入文件")
        } footer: {
            Text("选择文件后只会读取并预览，不会写入账本。取消、关闭页面或直接离开都不会产生任何账务变化。文件通过系统 Files 选择器读取，App 不申请照片或通讯录权限。")
        }
    }

    private var fileSubtitle: String {
        guard let preview else { return "正在读取并准备预览…" }
        var parts: [String] = [preview.format.title]
        parts.append(SettingsFormatters.byteCount(preview.byteCount))
        parts.append("\(preview.totalRows) 行")
        return parts.joined(separator: " · ")
    }

    private func handleFileResult(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }
            fileErrorMessage = "选择文件失败：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            loadFile(at: url)
        }
    }

    private func loadFile(at url: URL) {
        fileErrorMessage = nil
        actionErrorMessage = nil
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = name.isEmpty ? "导入.csv" : name
            // 读取成功后才替换状态；读取失败时保留之前已选文件与映射。
            mappingDraft = CSVMappingDraft(timeZoneID: store.settings.reportingTimeZoneID)
            mappingHeaders = []
            showAdvancedMapping = false
            prepare(data: data, fileName: resolvedName, mapping: nil, eventTimeZoneID: nil)
        } catch {
            fileErrorMessage = "无法读取文件“\(url.lastPathComponent)”：\(error.localizedDescription)。请确认文件存在且为 UTF-8 编码的 CSV；其他编码请先转换。"
        }
    }

    // MARK: - Prepare / apply preview

    private func prepare(
        data: Data,
        fileName name: String,
        mapping: GenericCSVMapping?,
        eventTimeZoneID: String?
    ) {
        guard !isPreparing, !isCommitting else { return }
        isPreparing = true
        fileErrorMessage = nil
        actionErrorMessage = nil
        Task { @MainActor in
            defer { isPreparing = false }
            await Task.yield()
            let prepared = store.prepareImport(
                data: data,
                fileName: name,
                mapping: mapping,
                eventTimeZoneID: eventTimeZoneID,
                now: store.now()
            )
            fileData = data
            self.fileName = name
            applyPreview(prepared)
        }
    }

    private func applyPreview(_ prepared: LedgerImportPreview) {
        preview = prepared
        decisions = prepared.recommendedDecisions
        resolvedDecisionRows = []
        commitRequestID = nil
        inspectedRow = nil
        rowFilter = defaultRowFilter(for: prepared)
        if prepared.format == .genericCSV, !prepared.headers.isEmpty {
            mappingHeaders = prepared.headers
        }
        if prepared.format != .genericCSV {
            mappingHeaders = []
        }
        prepareIssueFiles(for: prepared)
    }

    private func defaultRowFilter(for prepared: LedgerImportPreview) -> ImportRowFilter {
        if prepared.rows.count > 300, prepared.pendingDecisionCount + prepared.errorCount > 0 {
            return .attention
        }
        return .all
    }

    private func applyMapping() {
        guard !isPreparing, !isCommitting, let data = fileData, let name = fileName else { return }
        let mapping = builtMapping()
        prepare(data: data, fileName: name, mapping: mapping, eventTimeZoneID: mappingDraft.timeZoneID)
    }

    private func reprepareCurrentFile() {
        guard !isPreparing, !isCommitting, let data = fileData, let name = fileName else { return }
        let generic = isGenericPreview
        let mapping = generic ? builtMapping() : nil
        let timeZone = generic ? mappingDraft.timeZoneID : nil
        prepare(data: data, fileName: name, mapping: mapping, eventTimeZoneID: timeZone)
    }

    private func builtMapping() -> GenericCSVMapping {
        func optionalColumn(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let format = mappingDraft.dateFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        return GenericCSVMapping(
            dateColumn: mappingDraft.dateColumn,
            accountColumn: mappingDraft.accountColumn,
            currencyColumn: mappingDraft.currencyColumn,
            amountColumn: mappingDraft.amountColumn,
            typeColumn: optionalColumn(mappingDraft.typeColumn),
            categoryColumn: optionalColumn(mappingDraft.categoryColumn),
            tagsColumn: optionalColumn(mappingDraft.tagsColumn),
            noteColumn: optionalColumn(mappingDraft.noteColumn),
            merchantColumn: optionalColumn(mappingDraft.merchantColumn),
            externalIDColumn: optionalColumn(mappingDraft.externalIDColumn),
            positiveDirection: mappingDraft.positiveDirection,
            negativeDirection: mappingDraft.negativeDirection,
            dateFormat: format.isEmpty ? nil : format,
            amountDecimalSeparator: mappingDraft.decimalSeparator.first,
            tagSeparator: mappingDraft.tagSeparator
        )
    }

    // MARK: - Mapping section

    @ViewBuilder
    private var mappingSection: some View {
        if let preview, preview.format == .genericCSV {
            Section {
                if mappingHeaders.isEmpty {
                    Text("没有解析到表头，无法配置通用 CSV 列映射。请检查文件是否为有效的逗号分隔 CSV。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else {
                    columnPicker("日期列", selection: $mappingDraft.dateColumn, identifier: "import.mapping.dateColumn")
                    columnPicker("账户列", selection: $mappingDraft.accountColumn, identifier: "import.mapping.accountColumn")
                    columnPicker("币种列", selection: $mappingDraft.currencyColumn, identifier: "import.mapping.currencyColumn")
                    columnPicker("金额列", selection: $mappingDraft.amountColumn, identifier: "import.mapping.amountColumn")

                    Picker("正数金额方向", selection: $mappingDraft.positiveDirection) {
                        Text("请选择…").tag(GenericCSVDirection?.none)
                        ForEach(GenericCSVDirection.allCases, id: \.self) { direction in
                            Text("\(direction.title)（正数金额记为\(direction.title)）").tag(Optional(direction))
                        }
                    }
                    .accessibilityIdentifier("import.mapping.positiveDirection")

                    Picker("负数金额方向", selection: $mappingDraft.negativeDirection) {
                        Text("请选择…").tag(GenericCSVDirection?.none)
                        ForEach(GenericCSVDirection.allCases, id: \.self) { direction in
                            Text("\(direction.title)（负数金额记为\(direction.title)）").tag(Optional(direction))
                        }
                    }
                    .accessibilityIdentifier("import.mapping.negativeDirection")
                }
            } header: {
                Text("通用 CSV 列映射（必填，不猜测）")
            } footer: {
                Text("文件表头：\(mappingHeaders.isEmpty ? "（无）" : mappingHeaders.joined(separator: "、"))。\nLedger 不猜测列、账户、币种或方向：日期/账户/币种/金额列与正负金额方向必须由你显式选择；配置不完整时不会产生任何导入行。")
            }

            Section {
                DisclosureGroup("可选列与解析选项", isExpanded: $showAdvancedMapping) {
                    columnPicker("类型列（可选）", selection: $mappingDraft.typeColumn, identifier: "import.mapping.typeColumn", optional: true)
                    columnPicker("分类列（可选）", selection: $mappingDraft.categoryColumn, identifier: "import.mapping.categoryColumn", optional: true)
                    columnPicker("标签列（可选）", selection: $mappingDraft.tagsColumn, identifier: "import.mapping.tagsColumn", optional: true)
                    columnPicker("备注列（可选）", selection: $mappingDraft.noteColumn, identifier: "import.mapping.noteColumn", optional: true)
                    columnPicker("商家列（可选）", selection: $mappingDraft.merchantColumn, identifier: "import.mapping.merchantColumn", optional: true)
                    columnPicker("外部交易 ID 列（可选）", selection: $mappingDraft.externalIDColumn, identifier: "import.mapping.externalIDColumn", optional: true)

                    TextField("日期格式（可选，留空仅接受严格 ISO 8601）", text: $mappingDraft.dateFormat)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("import.mapping.dateFormat")

                    Picker("金额小数分隔符", selection: $mappingDraft.decimalSeparator) {
                        Text("点号（.）").tag(".")
                        Text("逗号（,）").tag(",")
                    }
                    .accessibilityIdentifier("import.mapping.decimalSeparator")

                    TextField("标签分隔符（默认分号 ;）", text: $mappingDraft.tagSeparator)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("import.mapping.tagSeparator")

                    NavigationLink {
                        LedgerTimeZonePicker(selection: $mappingDraft.timeZoneID)
                    } label: {
                        HStack {
                            Text("导入时区")
                            Spacer(minLength: 8)
                            Text(LedgerDateText.timeZoneSummary(mappingDraft.timeZoneID))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("import.mapping.timeZone")
                }
                .accessibilityIdentifier("import.mapping.advanced")

                Button {
                    applyMapping()
                } label: {
                    HStack(spacing: 8) {
                        if isPreparing {
                            ProgressView()
                        } else {
                            Image(systemName: "checkmark.circle")
                        }
                        Text(isPreparing ? "正在重新预览…" : "应用映射并重新预览")
                            .font(.body.weight(.semibold))
                    }
                }
                .disabled(isPreparing || isCommitting || mappingHeaders.isEmpty)
                .accessibilityIdentifier("import.applyMapping")

                if let summary = preview.mappingSummary, preview.genericMapping != nil {
                    Text("当前映射：\(summary)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("import.mapping.summary")
                }
            } header: {
                Text("解析选项")
            } footer: {
                Text("日期格式留空时只接受 yyyy-MM-dd 或严格 ISO 8601；其他格式（如 yyyy/MM/dd）请显式填写。金额不支持千分位/货币符号/科学计数法，不做猜测或清洗。标签分隔符必须显式（默认分号）。通用 CSV 只支持收入/支出单账户映射；转账、退款、分账请使用 Ledger CSV 或 JSON 完整备份恢复。")
            }
        }
    }

    private func columnPicker(
        _ title: String,
        selection: Binding<String>,
        identifier: String,
        optional: Bool = false
    ) -> some View {
        Picker(title, selection: selection) {
            Text(optional ? "未选择（可选）" : "未选择（必填）").tag("")
            ForEach(mappingHeaderChoices, id: \.self) { header in
                Text(header.isEmpty ? "（空表头列）" : header).tag(header)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Preview issues

    @ViewBuilder
    private var previewIssuesSection: some View {
        if let preview {
            if preview.format == .empty || preview.hasBlockingFileIssues || preview.requiresConfiguration {
                Section {
                    if preview.format == .empty {
                        SettingsNoticeBanner(
                            message: "文件为空或只有 BOM / 空行，没有可导入的数据行。已保留文件选择与映射输入，请确认文件内容后重新选择。",
                            style: .warning
                        )
                        .accessibilityIdentifier("import.emptyFile")
                    }
                    if preview.hasBlockingFileIssues {
                        ForEach(Array(preview.fileIssues.enumerated()), id: \.offset) { pair in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                                    .accessibilityHidden(true)
                                Text(pair.element.message)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityIdentifier("import.fileIssues")
                    }
                    if preview.requiresConfiguration {
                        ForEach(Array(preview.configurationIssues.enumerated()), id: \.offset) { pair in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(.orange)
                                    .accessibilityHidden(true)
                                Text(pair.element.message)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityIdentifier("import.configurationIssues")
                    }
                } header: {
                    Text("文件与配置问题")
                } footer: {
                    Text("存在问题期间不会产生任何导入行，也不会写入账本。已选文件、映射草稿与筛选设置均会保留，可修正文件后重试。")
                }
            }
        }
    }

    // MARK: - Preview summary

    @ViewBuilder
    private var previewSummarySection: some View {
        if let preview, !preview.requiresConfiguration, !preview.hasBlockingFileIssues, !preview.rows.isEmpty {
            Section {
                HStack(spacing: 8) {
                    summaryTile(title: "有效", value: preview.validCount, tint: .green)
                    summaryTile(title: "冲突", value: preview.conflictCount, tint: .orange)
                    summaryTile(title: "错误", value: preview.errorCount, tint: .red)
                }
                HStack(spacing: 8) {
                    summaryTile(title: "新增", value: preview.actionableNewCount, tint: .green)
                    summaryTile(title: "已存在", value: preview.duplicateCount, tint: .secondary)
                    summaryTile(title: "待确认", value: pendingDecisionCount, tint: pendingDecisionCount > 0 ? .orange : .secondary)
                }
                HStack {
                    Text("将导入")
                        .font(.subheadline)
                    Text("\(selectedToImportCount) 笔")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(selectedToImportCount > 0 ? Color.primary : Color.secondary)
                    Spacer(minLength: 8)
                    Text("不导入 \(skippedRowCount) 行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("import.selectionSummary")

                if pendingDecisionCount > 0 {
                    SettingsNoticeBanner(
                        message: "有 \(pendingDecisionCount) 行冲突或相似候选需要你明确选择（跳过 / 保留现有 / 作为新交易导入）。在你逐项确认前，提交按钮会保持禁用。",
                        style: .warning
                    )
                    .accessibilityIdentifier("import.pendingBanner")
                    Button {
                        resolveAllWithSafeDefaults()
                    } label: {
                        Label("全部按安全默认处理（冲突保留现有、相似跳过）", systemImage: "checkmark.shield")
                    }
                    .accessibilityIdentifier("import.resolveAllSafe")
                }
            } header: {
                Text("导入预览统计")
            } footer: {
                Text("“新增”为有效且无需额外确认的行；“已存在”为相同 ID/外部 ID 且内容一致的重复行（默认跳过）；错误行永不导入。实际写入数量以提交结果为准（提交时会再次整体校验；任何校验失败整批拒绝）。")
            }
        }
    }

    private func summaryTile(title: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(value > 0 ? tint : Color.secondary)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(value > 0 ? 0.09 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(value) 行")
        .accessibilityIdentifier("import.stat.\(title)")
    }

    private func resolveAllWithSafeDefaults() {
        guard let preview else { return }
        decisions = preview.recommendedDecisions
        resolvedDecisionRows = Set(preview.requiresDecisionRowNumbers)
        actionErrorMessage = nil
    }

    // MARK: - Row list

    @ViewBuilder
    private var rowListSection: some View {
        if let preview, !preview.rows.isEmpty, !preview.requiresConfiguration, !preview.hasBlockingFileIssues {
            Section {
                Picker("显示行", selection: $rowFilter) {
                    ForEach(ImportRowFilter.allCases, id: \.self) { filter in
                        Text("\(filter.title)（\(count(for: filter, in: preview))）").tag(filter)
                    }
                }
                .accessibilityIdentifier("import.rowFilter")

                if filteredRows.isEmpty {
                    Text("当前筛选下没有行；可切换“显示行”查看其他行。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(filteredRows) { row in
                        importRow(row)
                    }
                }

                if isRowListTruncated {
                    Text("为保证流畅，仅显示前 300 行（共 \(preview.rows.count) 行）；提交仍按全部行与当前决策计算。可按“需处理 / 错误”筛选定位需要关注的行。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("逐行预览与处理")
            } footer: {
                Text("点按任意行可查看完整问题、候选交易并更改处理方式：跳过、保留现有，或作为新交易导入。冲突行（同 ID 内容不同）与存在相似候选的有效行必须逐项明确选择；重复行（内容一致）不可强行再导入。")
            }
        }
    }

    private func count(for filter: ImportRowFilter, in preview: LedgerImportPreview) -> Int {
        switch filter {
        case .all:
            return preview.rows.count
        case .attention:
            return preview.rows.filter { $0.requiresDecision || $0.status == .error || $0.status == .conflict }.count
        case .importing:
            return preview.rows.filter { $0.canImportAsNew && decisions[$0.rowNumber]?.action == .importNew }.count
        case .skipped:
            return preview.rows.filter { !($0.canImportAsNew && decisions[$0.rowNumber]?.action == .importNew) }.count
        case .errors:
            return preview.rows.filter { $0.status == .error }.count
        }
    }

    private func importRow(_ row: LedgerImportPreviewRow) -> some View {
        let status = rowStatus(row)
        return Button {
            inspectedRow = row
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.summary?.title ?? "第 \(row.rowNumber) 行")
                        .font(.body.weight(.medium))
                        .foregroundStyle(row.status == .error ? Color.secondary : Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Text(status.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(status.tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(status.tint.opacity(0.14), in: Capsule(style: .continuous))
                        .fixedSize(horizontal: true, vertical: false)
                }

                Text(rowSummaryLine(row))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let summary = row.summary {
                        AmountText(
                            minor: summary.amountMinor,
                            currencyCode: summary.currencyCode,
                            includeCode: true,
                            font: .subheadline,
                            weight: .semibold
                        )
                    }
                    Spacer(minLength: 4)
                    if row.canImportAsNew {
                        Text("点按处理")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    } else {
                        Text(row.status == .duplicate ? "已存在，默认跳过" : "不可导入")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if let merchant = row.unresolvedMerchantName, row.canImportAsNew {
                    Label("未匹配交易对象：\(merchant)（导入时可选择自动创建，或留空待处理）", systemImage: "person.crop.circle.badge.questionmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let issue = row.issues.first(where: { $0.severity == .error }) ?? row.issues.first {
                    Text("第 \(row.rowNumber) 行：\(issue.message)")
                        .font(.caption)
                        .foregroundStyle(issue.severity == .error ? Color.red : Color.orange)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .frame(minHeight: 56)
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rowAccessibilityLabel(row, status: status.text))
        .accessibilityHint(row.canImportAsNew ? "查看详情并选择跳过、保留现有或导入为新交易" : "查看问题详情")
        .accessibilityIdentifier("import.row.\(row.rowNumber)")
    }

    private func rowSummaryLine(_ row: LedgerImportPreviewRow) -> String {
        guard let summary = row.summary else {
            if let first = row.issues.first { return "第 \(row.rowNumber) 行：\(first.message)" }
            return "第 \(row.rowNumber) 行"
        }
        var parts: [String] = ["第 \(row.rowNumber) 行", summary.kind.title]
        parts.append(SettingsFormatters.day(summary.occurredAt, timeZoneID: store.calendar.timeZoneID))
        if let accountID = summary.accountID, let account = store.projection.accountsByID[accountID] {
            parts.append(account.name)
        }
        if !summary.categoryIDs.isEmpty {
            let names = summary.categoryIDs.compactMap { store.projection.categoriesByID[$0]?.name }
            if !names.isEmpty { parts.append(names.joined(separator: " / ")) }
        }
        if !summary.tagIDs.isEmpty {
            let names = summary.tagIDs.compactMap { store.projection.tagsByID[$0]?.name }
            if !names.isEmpty { parts.append("标签：" + names.joined(separator: "、")) }
        }
        if let note = summary.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            parts.append("备注：\(note)")
        }
        return parts.joined(separator: " · ")
    }

    private func rowAccessibilityLabel(_ row: LedgerImportPreviewRow, status: String) -> String {
        var parts: [String] = ["第 \(row.rowNumber) 行"]
        if let summary = row.summary {
            parts.append(summary.title)
            parts.append(summary.kind.title)
            parts.append(SettingsFormatters.day(summary.occurredAt, timeZoneID: store.calendar.timeZoneID))
        }
        parts.append(status)
        if let issue = row.issues.first { parts.append(issue.message) }
        return parts.joined(separator: "，")
    }

    private func rowStatus(_ row: LedgerImportPreviewRow) -> (text: String, tint: Color) {
        if row.status == .error {
            return ("错误", .red)
        }
        if row.status == .duplicate {
            return ("已存在 · 跳过", .secondary)
        }
        let action = decisions[row.rowNumber]?.action
        let unresolved = row.requiresDecision && !resolvedDecisionRows.contains(row.rowNumber)
        if row.status == .conflict {
            if unresolved { return ("冲突 · 待处理", .orange) }
            switch action {
            case .importNew: return ("冲突 · 导入为新", .orange)
            case .keepExisting: return ("冲突 · 保留现有", .orange)
            case .skip, .none: return ("冲突 · 跳过", .orange)
            }
        }
        // valid
        if row.requiresDecision {
            if unresolved { return ("相似 · 待处理", .orange) }
            switch action {
            case .importNew: return ("相似 · 导入为新", .orange)
            case .keepExisting: return ("相似 · 保留现有", .orange)
            case .skip, .none: return ("相似 · 跳过", .orange)
            }
        }
        if action == .importNew {
            return ("新增 · 将导入", .green)
        }
        return ("已跳过", .secondary)
    }

    // MARK: - Issue list

    @ViewBuilder
    private var issueListSection: some View {
        if let preview, !preview.allIssues.isEmpty {
            Section {
                ForEach(Array(preview.allIssues.prefix(30).enumerated()), id: \.offset) { pair in
                    issueRow(pair.element)
                }
                if preview.allIssues.count > 30 {
                    Text("仅显示前 30 条问题；共 \(preview.allIssues.count) 条，完整清单请分享错误清单 CSV。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let issueFileURL {
                    ShareLink(item: issueFileURL) {
                        Label("分享错误清单 CSV（行号 / 字段 / 原因）", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("import.shareIssues")
                }
                if let rejectedFileURL {
                    ShareLink(item: rejectedFileURL) {
                        Label("分享待修正行 CSV（修正后可再次导入）", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("import.shareRejected")
                }
            } header: {
                Text("错误与待处理清单（\(preview.allIssues.count) 条）")
            } footer: {
                Text("错误清单与待修正行写入临时受保护 CSV 后通过系统分享保存/发送；可存储到“文件”修正后再次导入。错误行与重复行永不导入；冲突/相似行需你明确决策。临时文件在重新预览或生成新文件时替换，离开页面后超时自动清理。")
            }
        }
    }

    private func issueRow(_ issue: CSVImportIssue) -> some View {
        let tint: Color
        let label: String
        switch issue.severity {
        case .error:
            tint = .red
            label = "错误"
        case .conflict:
            tint = .orange
            label = "冲突"
        case .warning:
            tint = .yellow
            label = "提示"
        }
        return HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(tint.opacity(0.14), in: Capsule(style: .continuous))
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                if issue.rowNumber > 0 {
                    Text("第 \(issue.rowNumber) 行" + (issue.column.map { " · \($0)" } ?? ""))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                Text(issue.message)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label)，第 \(issue.rowNumber) 行，\(issue.message)")
    }

    // MARK: - Commit section

    @ViewBuilder
    private var commitSection: some View {
        if let preview, !preview.rows.isEmpty || preview.requiresConfiguration || preview.hasBlockingFileIssues || preview.format == .empty {
            Section {
                if let actionErrorMessage {
                    LedgerErrorBanner(
                        message: actionErrorMessage,
                        onRetry: canCommit ? { commitImport() } : nil,
                        onDismiss: { self.actionErrorMessage = nil }
                    )
                    .accessibilityIdentifier("import.commitError")
                }

                if pendingDecisionCount > 0 {
                    Label(
                        "还有 \(pendingDecisionCount) 行冲突/相似候选未处理；请先在“逐行预览与处理”中逐项选择，或使用“全部按安全默认处理”。",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    commitImport()
                } label: {
                    HStack(spacing: 8) {
                        if isCommitting {
                            ProgressView()
                        } else {
                            Image(systemName: "tray.and.arrow.down.fill")
                        }
                        Text(commitButtonTitle)
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCommit)
                .accessibilityIdentifier("import.commit")

                if let disabledReason = commitDisabledReason {
                    Text(disabledReason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("import.commitDisabledReason")
                }

                Button {
                    reprepareCurrentFile()
                } label: {
                    Label("重新预览当前文件（不写入）", systemImage: "arrow.clockwise")
                }
                .disabled(isPreparing || isCommitting)
                .accessibilityIdentifier("import.repreview")
            } header: {
                Text("提交导入")
            } footer: {
                Text("提交前会由 store 再次逐行业务校验，并把全部选中交易与一条 ImportBatch 在同一次原子写入中提交；任何校验失败整批拒绝，不混入非法行。同一 requestID 的重试是幂等的：失败后可直接重试，不会重复导入。启用应用锁时提交前还会验证身份。")
            }
        }
    }

    private func commitImport() {
        guard canCommit, let preview else { return }
        if services.isLocked {
            actionErrorMessage = "当前已锁定，无法导入；请先解锁后再试。"
            return
        }
        let snapshotDecisions = decisions
        let requestID: UUID
        if let existing = commitRequestID {
            requestID = existing
        } else {
            requestID = UUID()
            commitRequestID = requestID
        }
        actionErrorMessage = nil
        isCommitting = true
        Task { @MainActor in
            defer { isCommitting = false }
            await Task.yield()
            if services.isAppLockEnabled {
                let authorized = await services.authorize(reason: "导入 CSV 并写入账本")
                guard authorized else {
                    actionErrorMessage = "未通过身份验证，已取消导入；未写入任何数据。已保留预览与处理选择，可重新验证后重试。"
                    return
                }
            }
            do {
                let result = try await store.commitImport(
                    preview: preview,
                    decisions: snapshotDecisions,
                    requestID: requestID
                )
                outcome = result
                actionErrorMessage = nil
                fileErrorMessage = nil
                removeIssueFiles()
            } catch {
                // 保留预览、决策与同一 requestID；修正后可幂等重试。
                actionErrorMessage = "导入失败，尚未写入任何数据：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Outcome

    @ViewBuilder
    private func outcomeSection(_ outcome: LedgerImportOutcome) -> some View {
        Section {
            SettingsNoticeBanner(
                message: outcome.isReplay
                    ? "已返回同一请求的既有导入结果（幂等重放，未重复写入）。"
                    : "导入完成：已写入 \(outcome.importedLogicalIDs.count) 笔交易并刷新账本。",
                style: .success
            )
            .accessibilityIdentifier("import.success")

            outcomeRow("来源文件", outcome.fileName)
            outcomeRow("识别格式", outcome.format.title)
            outcomeRow("导入批次 ID", outcome.batchID?.uuidString ?? "未创建（没有写入交易）")
            outcomeRow("写入交易", "\(outcome.counts.imported) 笔")
            outcomeRow("提交总行数", "\(outcome.counts.totalRows) 行")
            outcomeRow("跳过 / 不导入", "\(outcome.counts.skipped) 行")
            outcomeRow("冲突行", "\(outcome.conflictRowNumbers.count) 行")
            outcomeRow("错误行", "\(outcome.errorRowNumbers.count) 行")
            outcomeRow("提交时间", SettingsFormatters.dateTime(outcome.committedAt, timeZoneID: store.calendar.timeZoneID))

            if !outcome.importedRowNumbers.isEmpty {
                let numbers = outcome.importedRowNumbers.map(String.init).joined(separator: "、")
                Text("已导入行号：\(numbers)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("import.outcome.importedRows")
            }
            if !outcome.skippedRowNumbers.isEmpty {
                let numbers = outcome.skippedRowNumbers.prefix(40).map(String.init).joined(separator: "、")
                Text("跳过行号：\(numbers)\(outcome.skippedRowNumbers.count > 40 ? " 等" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !outcome.unresolvedMerchantNames.isEmpty {
                Text("未匹配交易对象（已留空待处理）：\(outcome.unresolvedMerchantNames.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("import.outcome.unresolvedMerchants")
            }
            if !outcome.createdCounterpartyIDs.isEmpty {
                Text("已自动创建交易对象 \(outcome.createdCounterpartyIDs.count) 个，并关联到本次导入的交易。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let mappingSummary = outcome.mappingSummary, !mappingSummary.isEmpty {
                Text("映射摘要：\(mappingSummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !outcome.fileFingerprint.isEmpty {
                Text("文件指纹：\(outcome.fileFingerprint)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        } header: {
            Text("导入结果（ImportBatch）")
        } footer: {
            Text("导入批次已随交易写入账本；当前余额、统计与账单已通过 store 投影刷新。可在账单页查看新导入的交易，并在“备份与恢复”中创建新的完整备份。")
        }
    }

    private func outcomeRow(_ title: String, _ value: String) -> some View {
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

    private var anotherImportSection: some View {
        Section {
            Button {
                resetForAnotherImport()
            } label: {
                Label("继续导入另一个文件", systemImage: "plus.circle")
                    .font(.body.weight(.semibold))
            }
            .accessibilityIdentifier("import.another")

            Button {
                dismiss()
            } label: {
                Label("完成并返回", systemImage: "checkmark")
            }
            .accessibilityIdentifier("import.done")
        } footer: {
            Text("“继续导入”会清空当前预览与临时错误清单，不会撤销刚才已写入的交易；如需撤销请到账单中处理。")
        }
    }

    private func resetForAnotherImport() {
        fileData = nil
        fileName = nil
        preview = nil
        decisions = [:]
        resolvedDecisionRows = []
        commitRequestID = nil
        mappingDraft = CSVMappingDraft(timeZoneID: store.settings.reportingTimeZoneID)
        mappingHeaders = []
        showAdvancedMapping = false
        rowFilter = .all
        inspectedRow = nil
        outcome = nil
        fileErrorMessage = nil
        actionErrorMessage = nil
        removeIssueFiles()
    }

    // MARK: - Candidates

    private func candidates(for row: LedgerImportPreviewRow) -> [ImportCandidateInfo] {
        var transactions: [TransactionAggregate] = []
        var seen = Set<UUID>()

        func append(_ tx: TransactionAggregate) {
            guard seen.insert(tx.logicalID).inserted else { return }
            transactions.append(tx)
        }

        for id in row.similarCandidateIDs {
            if let tx = store.projection.transactionWinners[id] {
                append(tx)
            }
        }
        // 冲突行：similarCandidateIDs 为空（仅对 valid 行计算）；按 ID / 外部 ID 找到冲突的现有交易。
        if row.status == .conflict {
            if let logicalID = row.logicalID, let tx = store.projection.transactionWinners[logicalID] {
                append(tx)
            }
            if let externalID = row.externalID, !externalID.isEmpty {
                for tx in store.projection.transactions where tx.importExternalID == externalID {
                    append(tx)
                }
            }
        }
        return transactions.map { tx in
            let amount = LedgerTransactionStyle.displayAmount(for: tx)
            return ImportCandidateInfo(
                id: tx.logicalID,
                title: LedgerTransactionStyle.title(for: tx),
                subtitle: LedgerTransactionStyle.subtitle(for: tx, store: store),
                kindTitle: tx.kind.title,
                amountMinor: amount.minor,
                currencyCode: amount.currencyCode,
                showSign: amount.showSign
            )
        }
    }

    // MARK: - Temp files (issues)

    private func importTempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LedgerImports", isDirectory: true)
    }

    private func prepareIssueFiles(for preview: LedgerImportPreview) {
        removeIssueFiles()
        guard !preview.allIssues.isEmpty else { return }
        let fm = FileManager.default
        let dir = importTempDirectory()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970)
            let issuesData = preview.issuesCSVData()
            let issuesURL = dir.appendingPathComponent("Ledger-导入错误清单-\(stamp).csv")
            try issuesData.write(to: issuesURL, options: [.atomic, .completeFileProtection])
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: issuesURL.path)
            issueFileURL = issuesURL
            if let rejected = preview.rejectedRowsCSVData(), !rejected.isEmpty {
                let rejectedURL = dir.appendingPathComponent("Ledger-导入待修正行-\(stamp).csv")
                try rejected.write(to: rejectedURL, options: [.atomic, .completeFileProtection])
                try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: rejectedURL.path)
                rejectedFileURL = rejectedURL
            }
        } catch {
            issueFileURL = nil
            rejectedFileURL = nil
            actionErrorMessage = "写入错误清单临时文件失败：\(error.localizedDescription)。可稍后重试；不影响预览与提交。"
        }
    }

    private func removeIssueFiles() {
        if let issueFileURL { try? FileManager.default.removeItem(at: issueFileURL) }
        if let rejectedFileURL { try? FileManager.default.removeItem(at: rejectedFileURL) }
        issueFileURL = nil
        rejectedFileURL = nil
    }

    /// 清理临时导入目录中超过 24 小时的旧文件（不影响本次预览正在使用的清单）。
    private func cleanStaleImportTemps() {
        let fm = FileManager.default
        let dir = importTempDirectory()
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for item in items {
            guard item != issueFileURL, item != rejectedFileURL else { continue }
            let values = try? item.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }
}

// MARK: - 行处理面板

/// 单行处理面板：查看问题与候选/现有交易，显式选择跳过、保留现有或导入为新交易。
private struct ImportRowDecisionSheet: View {
    let row: LedgerImportPreviewRow
    let candidates: [ImportCandidateInfo]
    let onConfirm: (LedgerImportDecision) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var action: LedgerImportRowAction
    @State private var createCounterparty: Bool

    init(
        row: LedgerImportPreviewRow,
        candidates: [ImportCandidateInfo],
        current: LedgerImportDecision?,
        onConfirm: @escaping (LedgerImportDecision) -> Void
    ) {
        self.row = row
        self.candidates = candidates
        self.onConfirm = onConfirm
        let defaultAction: LedgerImportRowAction
        if let current {
            defaultAction = current.action
        } else if row.status == .conflict {
            defaultAction = .keepExisting
        } else if row.requiresDecision {
            defaultAction = .skip
        } else {
            defaultAction = .importNew
        }
        _action = State(initialValue: defaultAction)
        _createCounterparty = State(initialValue: current?.createCounterpartyIfMissing ?? false)
    }

    private var options: [LedgerImportRowAction] {
        if row.status == .conflict {
            return [.keepExisting, .skip, .importNew]
        }
        if row.status == .valid {
            if row.requiresDecision {
                return [.keepExisting, .skip, .importNew]
            }
            return [.importNew, .skip]
        }
        return []
    }

    private var unavailableReason: String? {
        switch row.status {
        case .duplicate:
            return "该行与现有交易（相同 ID / 外部 ID）内容一致，属于重复记录，默认跳过且不能强行再导入。"
        case .error:
            return "该行未通过解析或业务校验，错误行永不导入。请根据下方问题修正文件后重新选择。"
        case .valid, .conflict:
            return nil
        }
    }

    private var attentionMessage: String? {
        if row.status == .conflict {
            return "该行的交易 ID 或外部交易 ID 与现有记录相同，但内容不同。请先对照下方现有交易，再明确选择：跳过、保留现有，或作为新交易导入。"
        }
        if row.status == .valid && row.requiresDecision {
            return "发现日期、账户、金额、类型与商家相近的已有交易。它既可能是重复消费，也可能是两笔相似消费；Ledger 不会自动删除或自动跳过，请对照候选后明确选择。"
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let attentionMessage {
                    Section {
                        SettingsNoticeBanner(message: attentionMessage, style: .warning)
                            .accessibilityIdentifier("import.rowDecision.attention")
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }

                if let unavailableReason {
                    Section {
                        SettingsNoticeBanner(message: unavailableReason, style: .warning)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }

                rowSummarySection

                if !row.issues.isEmpty {
                    Section {
                        ForEach(Array(row.issues.enumerated()), id: \.offset) { pair in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: pair.element.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(pair.element.severity == .error ? Color.red : Color.orange)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    if let column = pair.element.column, !column.isEmpty {
                                        Text("字段：\(column)")
                                            .font(.caption.weight(.semibold))
                                    }
                                    Text(pair.element.message)
                                        .font(.footnote)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    } header: {
                        Text("该行的问题（\(row.issues.count) 条）")
                    }
                }

                if !candidates.isEmpty {
                    Section {
                        ForEach(candidates) { candidate in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(candidate.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(2)
                                    Spacer(minLength: 6)
                                    Text(candidate.kindTitle)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.12), in: Capsule(style: .continuous))
                                }
                                Text(candidate.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                AmountText(
                                    minor: candidate.amountMinor,
                                    currencyCode: candidate.currencyCode,
                                    showSign: candidate.showSign,
                                    includeCode: true,
                                    font: .subheadline,
                                    weight: .semibold
                                )
                            }
                            .padding(.vertical, 2)
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text(row.status == .conflict ? "现有交易（冲突对象）" : "相似候选交易（\(candidates.count) 笔）")
                    } footer: {
                        Text(row.status == .conflict
                             ? "这些是已存在于账本中的交易。选择“保留现有”会保留它们且不导入本行；选择“作为新交易导入”会用新的交易 ID 另存一笔，不会修改它们。"
                             : "仅作为判断参考，Ledger 不会自动删除或覆盖这些候选。若确认是同一笔消费，请选择“保留现有”或“跳过”；若确认是两笔不同消费，可选择“作为新交易导入”。")
                    }
                } else if row.requiresDecision {
                    Section {
                        Text("预览未提供候选交易的详细信息（可能已被修改或删除）；请谨慎选择跳过或保留现有，避免重复入账。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if !options.isEmpty {
                    Section {
                        ForEach(options, id: \.self) { option in
                            let selected = action == option
                            Button {
                                action = option
                                if option != .importNew { createCounterparty = false }
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                        .font(.body)
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(optionTitle(option))
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                        Text(optionDetail(option))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                                .frame(minHeight: 48)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(optionTitle(option))，\(selected ? "已选择" : "未选择")。\(optionDetail(option))")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("import.rowDecision.option.\(option.rawValue)")
                        }

                        if action == .importNew, let merchant = row.unresolvedMerchantName, !merchant.isEmpty {
                            Toggle(isOn: $createCounterparty) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("同时创建交易对象“\(merchant)”")
                                    Text("开启：提交时原子创建商家并关联；关闭：该交易商家留空，名称记为待处理，不会丢失交易。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("import.rowDecision.createCounterparty")
                        }
                    } header: {
                        Text("处理方式")
                    } footer: {
                        Text("“作为新交易导入”会经过预览与提交两次校验：冲突行使用新的交易 ID，不会覆盖现有记录；若外部 ID 冲突，新交易的外部 ID 会追加去重后缀。提交前如账本发生变化，store 会要求重新预览。")
                    }
                }
            }
            .navigationTitle("处理第 \(row.rowNumber) 行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(options.isEmpty ? "关闭" : "取消") { dismiss() }
                        .accessibilityIdentifier("import.rowDecision.cancel")
                }
                if !options.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("确定") {
                            let decision = LedgerImportDecision(
                                action: action,
                                createCounterpartyIfMissing: action == .importNew && createCounterparty
                            )
                            onConfirm(decision)
                            dismiss()
                        }
                        .accessibilityIdentifier("import.rowDecision.confirm")
                    }
                }
            }
        }
    }

    private var rowSummarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.summary?.title ?? "第 \(row.rowNumber) 行")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = row.summary {
                    HStack(spacing: 8) {
                        Text("第 \(row.rowNumber) 行 · \(summary.kind.title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        AmountText(
                            minor: summary.amountMinor,
                            currencyCode: summary.currencyCode,
                            includeCode: true,
                            font: .subheadline,
                            weight: .semibold
                        )
                    }
                    if let note = summary.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                        Text("备注：\(note)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("第 \(row.rowNumber) 行 · 无可用摘要")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let externalID = row.externalID, !externalID.isEmpty {
                    Text("外部交易 ID：\(externalID)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("行摘要")
        }
    }

    private func optionTitle(_ action: LedgerImportRowAction) -> String {
        switch action {
        case .importNew: return "作为新交易导入"
        case .keepExisting: return "保留现有交易（不导入此行）"
        case .skip: return "跳过此行（不导入）"
        }
    }

    private func optionDetail(_ action: LedgerImportRowAction) -> String {
        switch action {
        case .importNew:
            if row.status == .conflict {
                return "使用新的交易 ID 写入一笔新交易，不覆盖或修改现有交易；外部 ID 冲突时会追加去重后缀。"
            }
            if row.requiresDecision {
                return "确认这是一笔独立的新交易；按预览中的金额、账户、分类、日期等写入账本。"
            }
            return "按预览中的金额、账户、分类、日期等写入账本；提交时还会再次整体校验。"
        case .keepExisting:
            return "不导入此行，保留现有交易不变；适合确认本行与已有记录是同一笔的情况。"
        case .skip:
            return "不导入此行，不修改任何账本数据。"
        }
    }
}
