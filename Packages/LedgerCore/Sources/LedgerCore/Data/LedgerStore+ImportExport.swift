import Foundation
import CryptoKit

// MARK: - CSV 导入：公共模型

/// 导入预览识别出的文件格式。
public enum LedgerImportFormat: Equatable, Sendable, Codable {
    /// Ledger 自家 CSV（无损往返，payload 为权威）。
    case ledgerCSV(schemaVersion: Int)
    /// 通用第三方 CSV（必须显式配置 `GenericCSVMapping`）。
    case genericCSV
    /// 空文件 / 仅 BOM / 仅空行。
    case empty
    /// 无法识别或无法解析（详见 `fileIssues`）。
    case unrecognized

    public var rawValue: String {
        switch self {
        case .ledgerCSV: return "ledger-csv"
        case .genericCSV: return "generic-csv"
        case .empty: return "empty"
        case .unrecognized: return "unrecognized"
        }
    }

    public var title: String {
        switch self {
        case .ledgerCSV(let version): return "Ledger CSV（schema v\(version)）"
        case .genericCSV: return "通用 CSV"
        case .empty: return "空文件"
        case .unrecognized: return "无法识别的文件"
        }
    }

    public var isLedgerCSV: Bool {
        if case .ledgerCSV = self { return true }
        return false
    }
}

/// 通用 CSV 映射/参数配置问题（不产生任何行导入）。
public struct LedgerImportConfigurationIssue: Equatable, Sendable, Codable {
    public var code: String
    public var field: String?
    public var message: String

    public init(code: String, field: String? = nil, message: String) {
        self.code = code
        self.field = field
        self.message = message
    }

    public init(_ issue: GenericCSVConfigurationIssue) {
        self.code = issue.code
        self.field = issue.field
        self.message = issue.message
    }
}

/// 预览行摘要（用于列表展示；`payload` 仍是导入的权威数据）。
public struct LedgerImportRowSummary: Equatable, Sendable, Codable {
    public var kind: TransactionKind
    public var occurredAt: Date
    public var accountID: UUID?
    public var currencyCode: String
    /// 主金额绝对值（最小货币单位）。
    public var amountMinor: Int64
    public var categoryIDs: [UUID]
    public var tagIDs: [UUID]
    public var counterpartyID: UUID?
    public var note: String?
    public var title: String

    public init(
        kind: TransactionKind,
        occurredAt: Date,
        accountID: UUID?,
        currencyCode: String,
        amountMinor: Int64,
        categoryIDs: [UUID],
        tagIDs: [UUID],
        counterpartyID: UUID?,
        note: String?,
        title: String
    ) {
        self.kind = kind
        self.occurredAt = occurredAt
        self.accountID = accountID
        self.currencyCode = currencyCode
        self.amountMinor = amountMinor
        self.categoryIDs = categoryIDs
        self.tagIDs = tagIDs
        self.counterpartyID = counterpartyID
        self.note = note
        self.title = title
    }
}

/// 提交一个导入行时可做的显式决策。
public enum LedgerImportRowAction: String, Codable, CaseIterable, Sendable {
    /// 跳过该行（不导入，不改动账本）。
    case skip
    /// 作为新交易导入。冲突行会使用新的 logicalID（外部 ID 冲突时为外部 ID 追加去重后缀）。
    case importNew
    /// 保留现有交易，本行不导入（仅对冲突/相似行有明确语义；对普通行等同 skip）。
    case keepExisting

    public var title: String {
        switch self {
        case .skip: return "跳过"
        case .importNew: return "作为新交易导入"
        case .keepExisting: return "保留现有交易"
        }
    }
}

/// 单行决策：动作 + 可选“允许为该行自动创建缺失的商家（Counterparty）”。
public struct LedgerImportDecision: Equatable, Sendable, Codable {
    public var action: LedgerImportRowAction
    /// 仅对通用 CSV 的未知商家有效；true 时提交阶段会原子创建商家并关联。
    public var createCounterpartyIfMissing: Bool

    public init(action: LedgerImportRowAction = .skip, createCounterpartyIfMissing: Bool = false) {
        self.action = action
        self.createCounterpartyIfMissing = createCounterpartyIfMissing
    }

    public static let skip = LedgerImportDecision(action: .skip)
    public static let keepExisting = LedgerImportDecision(action: .keepExisting)
    public static func importNew(createCounterpartyIfMissing: Bool = false) -> LedgerImportDecision {
        LedgerImportDecision(action: .importNew, createCounterpartyIfMissing: createCounterpartyIfMissing)
    }
}

/// 导入预览中的一行。
///
/// - `transaction` 是解析出的候选交易：只要该行能解析出候选就非 nil（包括业务校验失败的 error 行），
///   便于 UI 展示、错误定位与提交时重新分类；是否可导入由 `status` / `canImportAsNew` 决定。
/// - `duplicate` 是相对“当前账本 + 本文件更早行”的精确重复判定。
/// - `similarCandidateIDs` 仅对 `status == .valid` 的行计算（日期 + 账户 + 金额 + 类型 + 商家），
///   非空时 `requiresDecision == true`：默认不会静默导入，需要用户明确“跳过/保留”或“作为新交易导入”。
public struct LedgerImportPreviewRow: Identifiable, Equatable, Sendable {
    public var id: Int { rowNumber }
    public var rowNumber: Int
    public var lineNumber: Int
    public var status: CSVImportRowStatus
    public var duplicate: CSVImportDuplicateStatus?
    public var logicalID: UUID?
    public var externalID: String?
    public var summary: LedgerImportRowSummary?
    public var transaction: TransactionAggregate?
    public var issues: [CSVImportIssue]
    public var rawRow: [String]
    public var similarCandidateIDs: [UUID]
    /// 通用 CSV 解析出的商家名称原文（如未匹配到现有交易对象，`unresolvedMerchantName` 非 nil）。
    public var merchantName: String?
    public var unresolvedMerchantName: String?
    /// true 表示提交时必须为该行提供显式决策（冲突行、或存在相似候选交易的行）。
    public var requiresDecision: Bool

    public init(
        rowNumber: Int,
        lineNumber: Int,
        status: CSVImportRowStatus,
        duplicate: CSVImportDuplicateStatus? = nil,
        logicalID: UUID? = nil,
        externalID: String? = nil,
        summary: LedgerImportRowSummary? = nil,
        transaction: TransactionAggregate? = nil,
        issues: [CSVImportIssue] = [],
        rawRow: [String] = [],
        similarCandidateIDs: [UUID] = [],
        merchantName: String? = nil,
        unresolvedMerchantName: String? = nil,
        requiresDecision: Bool = false
    ) {
        self.rowNumber = rowNumber
        self.lineNumber = lineNumber
        self.status = status
        self.duplicate = duplicate
        self.logicalID = logicalID
        self.externalID = externalID
        self.summary = summary
        self.transaction = transaction
        self.issues = issues
        self.rawRow = rawRow
        self.similarCandidateIDs = similarCandidateIDs
        self.merchantName = merchantName
        self.unresolvedMerchantName = unresolvedMerchantName
        self.requiresDecision = requiresDecision
    }

    public var rawRowCSV: String { CSVWriter.serializeRow(rawRow) }
    public var isValid: Bool { status == .valid }
    public var isDuplicate: Bool { status == .duplicate }
    public var isConflict: Bool { status == .conflict }
    public var isError: Bool { status == .error }
    /// 该行是否可以（在用户决策后）作为新交易导入。
    public var canImportAsNew: Bool { status == .valid || status == .conflict }
    public var hasError: Bool { issues.contains { $0.severity == .error } }
}

/// 一次 CSV 导入的完整预览（只读，不写账本）。
public struct LedgerImportPreview: Equatable, Sendable {
    public var fileName: String
    public var format: LedgerImportFormat
    public var schemaVersion: Int?
    public var headers: [String]
    public var rows: [LedgerImportPreviewRow]
    /// 文件级阻断问题（解析失败/不支持的前向版本/导入会破坏既有交易等，rowNumber == 0）。
    public var fileIssues: [CSVImportIssue]
    /// 通用 CSV 映射/参数不完整；非空时 `rows` 为空，不能提交。
    public var configurationIssues: [LedgerImportConfigurationIssue]
    /// 通用 CSV 当前使用的映射（便于 UI 回显列选择）。
    public var genericMapping: GenericCSVMapping?
    public var mappingSummary: String?
    public var eventTimeZoneID: String
    public var fileFingerprint: String
    public var byteCount: Int
    public var preparedAt: Date
    /// 预览时账本的活动数据集；提交时若不一致则视为预览过期。
    public var datasetID: UUID?
    public var generation: Int64?

    public init(
        fileName: String,
        format: LedgerImportFormat,
        schemaVersion: Int? = nil,
        headers: [String] = [],
        rows: [LedgerImportPreviewRow] = [],
        fileIssues: [CSVImportIssue] = [],
        configurationIssues: [LedgerImportConfigurationIssue] = [],
        genericMapping: GenericCSVMapping? = nil,
        mappingSummary: String? = nil,
        eventTimeZoneID: String,
        fileFingerprint: String,
        byteCount: Int,
        preparedAt: Date,
        datasetID: UUID? = nil,
        generation: Int64? = nil
    ) {
        self.fileName = fileName
        self.format = format
        self.schemaVersion = schemaVersion
        self.headers = headers
        self.rows = rows
        self.fileIssues = fileIssues
        self.configurationIssues = configurationIssues
        self.genericMapping = genericMapping
        self.mappingSummary = mappingSummary
        self.eventTimeZoneID = eventTimeZoneID
        self.fileFingerprint = fileFingerprint
        self.byteCount = byteCount
        self.preparedAt = preparedAt
        self.datasetID = datasetID
        self.generation = generation
    }

    // MARK: Convenience

    public var requiresConfiguration: Bool { !configurationIssues.isEmpty }
    public var hasBlockingFileIssues: Bool { fileIssues.contains { $0.severity == .error } }
    public var isEmpty: Bool { rows.isEmpty }
    public var totalRows: Int { rows.count }

    /// 预览阶段所有问题（文件级 + 行级）。
    public var allIssues: [CSVImportIssue] { fileIssues + rows.flatMap(\.issues) }
    public var issues: [CSVImportIssue] { allIssues }
    public var errors: [CSVImportIssue] { allIssues.filter { $0.severity == .error } }
    public var conflicts: [CSVImportIssue] { allIssues.filter { $0.severity == .conflict } }
    public var warnings: [CSVImportIssue] { allIssues.filter { $0.severity == .warning } }

    public var validCount: Int { rows.filter { $0.status == .valid }.count }
    public var duplicateCount: Int { rows.filter { $0.status == .duplicate }.count }
    public var conflictCount: Int { rows.filter { $0.status == .conflict }.count }
    public var errorCount: Int { rows.filter { $0.status == .error }.count }
    /// 默认无需额外交互即可导入的新增行数（有效且无相似候选）。
    public var actionableNewCount: Int { rows.filter { $0.status == .valid && !$0.requiresDecision }.count }
    /// 需要用户显式决策的行号（冲突 / 有相似候选）。
    public var requiresDecisionRowNumbers: [Int] { rows.filter(\.requiresDecision).map(\.rowNumber) }
    public var pendingDecisionCount: Int { requiresDecisionRowNumbers.count }
    public var pendingMerchantNames: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for row in rows where row.canImportAsNew {
            if let name = row.unresolvedMerchantName, seen.insert(name).inserted { result.append(name) }
        }
        return result.sorted()
    }

    /// 预览统计（`imported == 0`；`skipped` 为默认会跳过的重复行数）。
    public var counts: ImportCounts {
        ImportCounts(
            totalRows: rows.count,
            valid: validCount,
            conflicts: conflictCount,
            errors: errorCount,
            imported: 0,
            skipped: duplicateCount,
            duplicates: duplicateCount
        )
    }

    /// 安全默认决策：普通有效行“导入”，重复/错误行“跳过”，冲突行“保留现有”，
    /// 有相似候选的行“跳过”。UI 若直接采用它作为用户确认后的显式决策，不会静默误导入相似/冲突行。
    public var recommendedDecisions: [Int: LedgerImportDecision] {
        var result: [Int: LedgerImportDecision] = [:]
        for row in rows {
            switch row.status {
            case .valid:
                result[row.rowNumber] = row.requiresDecision ? .skip : .importNew()
            case .conflict:
                result[row.rowNumber] = .keepExisting
            case .duplicate, .error:
                result[row.rowNumber] = .skip
            }
        }
        return result
    }

    /// 预览是否可以直接进入提交（还需满足各行的决策要求）。
    public var isReadyForCommit: Bool {
        !requiresConfiguration && !hasBlockingFileIssues && !rows.isEmpty && errorCount < rows.count
    }

    public var summaryText: String {
        if requiresConfiguration { return "通用 CSV 映射尚未配置完整，未生成任何导入行。" }
        if hasBlockingFileIssues { return fileIssues.first(where: { $0.severity == .error })?.message ?? "文件无法导入。" }
        if rows.isEmpty { return "没有可导入的数据行。" }
        var parts: [String] = ["共 \(totalRows) 行", "有效 \(validCount)", "冲突 \(conflictCount)", "重复 \(duplicateCount)", "错误 \(errorCount)"]
        if pendingDecisionCount > 0 { parts.append("待确认 \(pendingDecisionCount)") }
        return parts.joined(separator: "，")
    }

    /// 错误清单（含行号、字段、原因、原始行），可直接导出为 CSV 供用户修正或排查。
    public func issueReport() -> CSVImportIssueReport {
        let reportIssues = allIssues.filter { $0.rowNumber > 0 || !$0.rawRow.isEmpty }
        return CSVImportIssueReport(issues: reportIssues, originalHeaders: headers)
    }

    /// 错误清单 CSV（UTF-8 BOM + CRLF）。没有任何问题也返回仅含表头的合法 CSV。
    public func issuesCSVData() -> Data { issueReport().csvData() }
    /// 被拒绝/冲突的原始行 + 原表头，修正后可再次导入；没有原始表头时为 nil。
    public func rejectedRowsCSVData() -> Data? { issueReport().rejectedRowsCSV() }
    /// 预览阶段 `errors` 清单的便捷别名。
    public var issueCSVData: Data { issuesCSVData() }
}

/// 提交阶段的行级业务校验失败（整批拒绝，不写入任何记录）。
public struct LedgerImportValidationIssue: Equatable, Sendable, Codable {
    public var rowNumber: Int?
    public var logicalID: UUID?
    public var message: String

    public init(rowNumber: Int? = nil, logicalID: UUID? = nil, message: String) {
        self.rowNumber = rowNumber
        self.logicalID = logicalID
        self.message = message
    }
}

/// CSV 导入流程错误（全部中文说明）。
public enum LedgerImportError: Error, LocalizedError, Equatable, Sendable {
    case emptyFile
    case requiresConfiguration([String])
    case fileIssue([String])
    case decisionRequired(rowNumbers: [Int], details: [String])
    case invalidDecision(rowNumber: Int, reason: String)
    case stalePreview(rowNumbers: [Int], reason: String)
    case validationFailed([LedgerImportValidationIssue])
    case requestConflict(String)
    case dataIncomplete(String)

    public var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "CSV 文件为空或没有可导入的数据行。"
        case .requiresConfiguration(let messages):
            return "通用 CSV 映射尚未配置完整，未导入任何数据：" + messages.joined(separator: "；")
        case .fileIssue(let messages):
            return messages.joined(separator: "；")
        case .decisionRequired(let rowNumbers, let details):
            let rows = rowNumbers.map(String.init).joined(separator: "、")
            let detail = details.isEmpty ? "" : "：" + details.joined(separator: "；")
            return "以下行需要你明确选择“跳过/保留现有”或“作为新交易导入”后才能提交（第 \(rows) 行）\(detail)"
        case .invalidDecision(let rowNumber, let reason):
            return "第 \(rowNumber) 行的导入决策无效：\(reason)"
        case .stalePreview(let rowNumbers, let reason):
            let rows = rowNumbers.isEmpty ? "" : "（第 \(rowNumbers.map(String.init).joined(separator: "、")) 行）"
            return "导入预览已过期\(rows)：\(reason) 请重新选择文件预览后再提交，尚未写入任何数据。"
        case .validationFailed(let issues):
            let detail = issues.map { issue -> String in
                let prefix = issue.rowNumber.map { "第 \($0) 行：" } ?? ""
                return prefix + issue.message
            }.joined(separator: "；")
            return "导入前业务校验未通过，整批未写入：\(detail)"
        case .requestConflict(let message):
            return message
        case .dataIncomplete(let message):
            return message
        }
    }
}

/// 一次导入提交的最终结果。
public struct LedgerImportOutcome: Equatable, Sendable {
    public var requestID: UUID
    /// 实际写入的 `ImportBatch` 记录 ID；没有导入任何交易时为 nil。
    public var batchID: UUID?
    public var fileName: String
    public var format: LedgerImportFormat
    public var fileFingerprint: String
    public var counts: ImportCounts
    public var importedLogicalIDs: [UUID]
    public var importedRowNumbers: [Int]
    public var skippedRowNumbers: [Int]
    public var errorRowNumbers: [Int]
    public var conflictRowNumbers: [Int]
    /// 未知商家且未允许自动创建时，保留为待处理（交易 counterpartyID 为空）。
    public var unresolvedMerchantNames: [String]
    /// 本次因 `createCounterpartyIfMissing` 新建的商家 ID。
    public var createdCounterpartyIDs: [UUID]
    public var mappingSummary: String?
    /// true：同一 requestID 的重试，直接返回已持久化批次的结果，未重复写入。
    public var isReplay: Bool
    public var committedAt: Date

    public init(
        requestID: UUID,
        batchID: UUID?,
        fileName: String,
        format: LedgerImportFormat,
        fileFingerprint: String,
        counts: ImportCounts,
        importedLogicalIDs: [UUID] = [],
        importedRowNumbers: [Int] = [],
        skippedRowNumbers: [Int] = [],
        errorRowNumbers: [Int] = [],
        conflictRowNumbers: [Int] = [],
        unresolvedMerchantNames: [String] = [],
        createdCounterpartyIDs: [UUID] = [],
        mappingSummary: String? = nil,
        isReplay: Bool = false,
        committedAt: Date
    ) {
        self.requestID = requestID
        self.batchID = batchID
        self.fileName = fileName
        self.format = format
        self.fileFingerprint = fileFingerprint
        self.counts = counts
        self.importedLogicalIDs = importedLogicalIDs
        self.importedRowNumbers = importedRowNumbers
        self.skippedRowNumbers = skippedRowNumbers
        self.errorRowNumbers = errorRowNumbers
        self.conflictRowNumbers = conflictRowNumbers
        self.unresolvedMerchantNames = unresolvedMerchantNames
        self.createdCounterpartyIDs = createdCounterpartyIDs
        self.mappingSummary = mappingSummary
        self.isReplay = isReplay
        self.committedAt = committedAt
    }
}

// MARK: - 预览/提交内部输入

private struct ImportRowInput {
    var rowNumber: Int
    var lineNumber: Int
    var status: CSVImportRowStatus
    var transaction: TransactionAggregate?
    var logicalID: UUID?
    var externalID: String?
    var issues: [CSVImportIssue]
    var rawRow: [String]
    var merchantName: String?
    var duplicate: CSVImportDuplicateStatus?
}

private struct ImportProbe {
    let rowNumber: Int
    let probe: TransactionAggregate
}

// MARK: - LedgerStore：CSV 导入

extension LedgerStore {
    // MARK: Preview

    /// 解析并校验 CSV 文件，生成导入预览；**不写入账本**。
    ///
    /// - Ledger 自家 CSV：以 `payload_json` 为权威，解析后立即做与写账一致的业务校验
    ///   （`TransactionIntegrityAuditor` + 归档/引用/时间等写入门槛），并把业务校验失败的行标为 `.error`；
    ///   同一 logicalID / externalID 已存在且内容一致 → `.duplicate`（默认跳过），内容不同 → `.conflict`；
    ///   文件内重复同理；无 ID 的相似交易通过 `CSVSimilarTransactionMatcher` 生成候选，需显式决策。
    /// - 通用 CSV：必须显式提供 `mapping`（否则返回 `requiresConfiguration` 与配置问题，不产生任何行）；
    ///   不猜测方向/账户/币种/分类/标签；只支持收入/支出；未知商家记入 `unresolvedMerchantName`
    ///   （可提交时显式允许自动创建）。
    /// - 解析/版本等文件级问题进入 `fileIssues`（不抛出）；提交阶段会拒绝。
    public func prepareImport(
        data: Data,
        fileName: String,
        mapping: GenericCSVMapping? = nil,
        eventTimeZoneID: String? = nil,
        defaultExpenseCategoryID: UUID? = nil,
        defaultIncomeCategoryID: UUID? = nil,
        now: Date? = nil
    ) -> LedgerImportPreview {
        let preparedAt = now ?? nowProvider()
        let rawName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceName = rawName.isEmpty ? "导入.csv" : rawName
        let fingerprint = Self.importFingerprint(data)
        let timeZoneID = eventTimeZoneID ?? projection.settings.reportingTimeZoneID
        let existingAll = Self.existingTransactionsForImport(projection)
        let lookup = LedgerCSVLookup(
            accounts: projection.accounts,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties
        )

        func makePreview(
            format: LedgerImportFormat,
            schemaVersion: Int? = nil,
            headers: [String] = [],
            inputs: [ImportRowInput] = [],
            configurationIssues: [LedgerImportConfigurationIssue] = [],
            fileIssues: [CSVImportIssue] = [],
            mapping: GenericCSVMapping? = nil,
            mappingSummary: String? = nil
        ) -> LedgerImportPreview {
            finalizeImportPreview(
                sourceName: sourceName,
                format: format,
                schemaVersion: schemaVersion,
                headers: headers,
                inputs: inputs,
                configurationIssues: configurationIssues,
                fileIssues: fileIssues,
                mapping: mapping,
                mappingSummary: mappingSummary,
                eventTimeZoneID: timeZoneID,
                fingerprint: fingerprint,
                byteCount: data.count,
                preparedAt: preparedAt,
                existingAll: existingAll
            )
        }

        // 1) 格式识别（失败不抛，转成文件级问题）。
        let detection: CSVFormatDetection
        do {
            detection = try LedgerCSVImporter.detectFormat(data: data)
        } catch {
            return makePreview(
                format: .unrecognized,
                fileIssues: [Self.importFileIssue(code: "csv_parse_failed", message: "无法解析 CSV 文件：\(error.localizedDescription)")],
                mappingSummary: "无法解析"
            )
        }

        switch detection {
        case .empty:
            return makePreview(format: .empty, mappingSummary: "空文件")

        case .ledgerCSV(let version):
            do {
                let result = try LedgerCSVImporter.importCSV(
                    data: data,
                    options: LedgerCSVImportOptions(
                        lookup: lookup,
                        existingTransactions: existingAll,
                        validatesDisplayNames: true
                    )
                )
                var tracker = CSVImportDuplicateTracker(existing: existingAll)
                var inputs: [ImportRowInput] = []
                inputs.reserveCapacity(result.rows.count)
                for row in result.rows {
                    let duplicate = row.transaction.map { tracker.classify($0) }
                    inputs.append(ImportRowInput(
                        rowNumber: row.rowNumber,
                        lineNumber: row.lineNumber,
                        status: row.status,
                        transaction: row.transaction,
                        logicalID: row.logicalID ?? row.transaction?.logicalID,
                        externalID: row.externalID ?? row.transaction?.importExternalID,
                        issues: row.issues,
                        rawRow: row.rawRow,
                        merchantName: row.transaction?.counterpartyID.flatMap { projection.counterpartiesByID[$0]?.name },
                        duplicate: duplicate
                    ))
                }
                return makePreview(
                    format: .ledgerCSV(schemaVersion: version),
                    schemaVersion: version,
                    headers: result.headers,
                    inputs: inputs,
                    mappingSummary: "Ledger CSV schema_version=\(version)"
                )
            } catch {
                let message = (error as? LedgerCSVImportError)?.errorDescription ?? error.localizedDescription
                return makePreview(
                    format: .ledgerCSV(schemaVersion: version),
                    schemaVersion: version,
                    fileIssues: [Self.importFileIssue(code: "ledger_csv_invalid", message: message)],
                    mappingSummary: "Ledger CSV schema_version=\(version)"
                )
            }

        case .genericCSV:
            let table: GenericCSVTable
            do {
                table = try GenericCSVTableParser.parse(data: data)
            } catch {
                return makePreview(
                    format: .genericCSV,
                    fileIssues: [Self.importFileIssue(code: "csv_parse_failed", message: "无法解析 CSV 文件：\(error.localizedDescription)")],
                    mappingSummary: "通用 CSV"
                )
            }
            guard let mapping else {
                return makePreview(
                    format: .genericCSV,
                    headers: table.headers,
                    configurationIssues: [
                        LedgerImportConfigurationIssue(
                            code: "missing_mapping",
                            field: "mapping",
                            message: "这是通用 CSV，尚未配置列映射。请显式选择日期、账户、币种、金额列，以及金额正负到收入/支出的方向规则后再预览；Ledger 不会猜测列、账户、币种或方向。"
                        )
                    ],
                    mappingSummary: "通用 CSV（未配置映射）"
                )
            }
            let summary = Self.importMappingSummary(mapping, timeZoneID: timeZoneID)
            // 未分类默认项：从当前账本实际的系统“未分类”分类解析（不猜测用户分类）。
            let expenseDefault = defaultExpenseCategoryID
                ?? projection.categories.first(where: { $0.isSystem && $0.direction == .expense })?.id
            let incomeDefault = defaultIncomeCategoryID
                ?? projection.categories.first(where: { $0.isSystem && $0.direction == .income })?.id
            let options = GenericCSVImportOptions(
                mapping: mapping,
                eventTimeZoneID: timeZoneID,
                defaultExpenseCategoryID: expenseDefault,
                defaultIncomeCategoryID: incomeDefault,
                existingTransactions: existingAll
            )
            let genericLookup = GenericCSVLookup(
                accounts: projection.accounts,
                categories: projection.categories,
                tags: projection.tags,
                counterparties: projection.counterparties
            )
            do {
                let result = try GenericCSVImporter.importCSV(data: data, options: options, lookup: genericLookup)
                if result.requiresConfiguration {
                    return makePreview(
                        format: .genericCSV,
                        headers: result.headers,
                        configurationIssues: result.configurationIssues.map(LedgerImportConfigurationIssue.init),
                        mapping: mapping,
                        mappingSummary: summary
                    )
                }
                var tracker = CSVImportDuplicateTracker(existing: existingAll)
                var inputs: [ImportRowInput] = []
                inputs.reserveCapacity(result.rows.count)
                for row in result.rows {
                    let aggregate = row.draft?.makeAggregate()
                    let duplicate = aggregate.map { tracker.classify($0) }
                    inputs.append(ImportRowInput(
                        rowNumber: row.rowNumber,
                        lineNumber: row.lineNumber,
                        status: row.status,
                        transaction: aggregate,
                        logicalID: row.draft?.logicalID ?? aggregate?.logicalID,
                        externalID: row.draft?.importExternalID ?? aggregate?.importExternalID,
                        issues: row.issues,
                        rawRow: row.rawRow,
                        merchantName: row.draft?.merchantName,
                        duplicate: duplicate
                    ))
                }
                return makePreview(
                    format: .genericCSV,
                    headers: result.headers,
                    inputs: inputs,
                    mapping: mapping,
                    mappingSummary: summary
                )
            } catch {
                return makePreview(
                    format: .genericCSV,
                    headers: table.headers,
                    fileIssues: [Self.importFileIssue(code: "generic_csv_invalid", message: error.localizedDescription)],
                    mapping: mapping,
                    mappingSummary: summary
                )
            }
        }
    }

    // MARK: Commit

    /// 按预览与显式决策原子提交导入。
    ///
    /// 语义：
    /// - `error` / `duplicate` 行永不导入；`duplicate` 行传入 `.importNew` 视为非法决策；
    /// - `conflict` 行与带相似候选的有效行必须显式决策（缺失 → `.decisionRequired`，不写入）；
    /// - 冲突行选择 `.importNew` 时使用全新 logicalID（不会覆盖现有交易）；若因 externalID 冲突，
    ///   会给新交易的外部 ID 追加 `#import-<短ID>` 去重后缀，避免下一次导入再次命中旧外部 ID；
    /// - 选中的全部交易 + 可选新建的商家 + 一条 `ImportBatch` 在**同一次** `repository.commit` 中写入；
    ///   提交前重新做重复分类与完整业务校验（预览过期 → `.stalePreview`；业务失败 → `.validationFailed`，整批拒绝）；
    /// - 同一 `requestID` 重试是幂等的：已存在对应 ImportBatch 时直接返回既有结果（`isReplay == true`），
    ///   不会重复写入，也不会因预览已过期而失败。
    public func commitImport(
        preview: LedgerImportPreview,
        decisions: [Int: LedgerImportDecision] = [:],
        requestID: UUID
    ) async throws -> LedgerImportOutcome {
        let now = nowProvider()
        guard let dataset = projection.dataset else { throw LedgerStoreError.notReady }

        if preview.requiresConfiguration {
            throw LedgerImportError.requiresConfiguration(preview.configurationIssues.map(\.message))
        }
        if preview.hasBlockingFileIssues {
            throw LedgerImportError.fileIssue(preview.fileIssues.filter { $0.severity == .error }.map(\.message))
        }
        if preview.format == .empty || preview.rows.isEmpty {
            throw LedgerImportError.emptyFile
        }

        let batchID = DeterministicID.uuid("ledger.import.batch|\(requestID.uuidString.lowercased())")

        // 1) 幂等重放：同 requestID 的已成功批次直接返回既有结果（必须在过期检查之前）。
        if let existingBatch = projection.importBatches.first(where: { $0.id == batchID }) {
            guard existingBatch.fileFingerprint == preview.fileFingerprint,
                  existingBatch.mappingSummary == preview.mappingSummary,
                  existingBatch.counts.totalRows == preview.rows.count else {
                throw LedgerImportError.requestConflict(
                    "请求 ID \(requestID.uuidString) 已用于另一份导入数据；请为新导入生成新的 requestID，或使用原预览与决策重试。"
                )
            }
            let current = projection.transactionWinners.values
                .filter { $0.importBatchID == batchID && $0.deletedAt == nil }
                .sorted(by: LedgerProjection.transactionSort)
            return LedgerImportOutcome(
                requestID: requestID,
                batchID: batchID,
                fileName: existingBatch.sourceName ?? preview.fileName,
                format: preview.format,
                fileFingerprint: preview.fileFingerprint,
                counts: existingBatch.counts,
                importedLogicalIDs: current.map(\.logicalID),
                isReplay: true,
                committedAt: existingBatch.importedAt
            )
        }

        // 2) 预览过期检查：数据集/代与逐行重复分类必须仍与预览一致。
        guard preview.datasetID == dataset.id, preview.generation == dataset.generation else {
            throw LedgerImportError.stalePreview(
                rowNumbers: [],
                reason: "账本已恢复/清空或重新初始化（数据集或 generation 已变化）。"
            )
        }
        let rowsByNumber = Dictionary(preview.rows.map { ($0.rowNumber, $0) }, uniquingKeysWith: { first, _ in first })
        for key in decisions.keys where rowsByNumber[key] == nil {
            throw LedgerImportError.invalidDecision(rowNumber: key, reason: "CSV 中不存在第 \(key) 行。")
        }

        let currentExisting = Self.existingTransactionsForImport(projection)
        var tracker = CSVImportDuplicateTracker(existing: currentExisting)
        for row in preview.rows {
            guard let transaction = row.transaction else { continue }
            let fresh = tracker.classify(transaction)
            guard let cached = row.duplicate, cached == fresh else {
                throw LedgerImportError.stalePreview(
                    rowNumbers: [row.rowNumber],
                    reason: "该行相对当前账本的重复/冲突判定已变化（可能已有新导入或交易被修改/删除）。"
                )
            }
        }

        // 3) 决策解析。
        struct SelectedRow {
            let row: LedgerImportPreviewRow
            var transaction: TransactionAggregate
            let createCounterparty: Bool
        }
        var selected: [SelectedRow] = []
        var pendingRequired: [Int] = []
        var skippedRowNumbers: [Int] = []
        var pendingDetails: [String] = []

        for row in preview.rows {
            let decision = decisions[row.rowNumber]
            switch row.status {
            case .error:
                if let decision, decision.action != .skip {
                    throw LedgerImportError.invalidDecision(rowNumber: row.rowNumber, reason: "该行校验失败，不能导入，只能跳过。")
                }
            case .duplicate:
                if let decision, decision.action == .importNew {
                    throw LedgerImportError.invalidDecision(
                        rowNumber: row.rowNumber,
                        reason: "该行与已有交易内容一致，已按重复项跳过，不能重复导入。"
                    )
                }
                skippedRowNumbers.append(row.rowNumber)
            case .conflict:
                if let decision {
                    switch decision.action {
                    case .importNew:
                        guard let transaction = row.transaction else {
                            throw LedgerImportError.invalidDecision(rowNumber: row.rowNumber, reason: "该行没有可导入的交易候选。")
                        }
                        selected.append(SelectedRow(row: row, transaction: transaction, createCounterparty: decision.createCounterpartyIfMissing))
                    case .skip, .keepExisting:
                        skippedRowNumbers.append(row.rowNumber)
                    }
                } else {
                    pendingRequired.append(row.rowNumber)
                    pendingDetails.append("第 \(row.rowNumber) 行与现有交易冲突，请选择保留现有、跳过或作为新交易导入")
                }
            case .valid:
                if let decision {
                    switch decision.action {
                    case .importNew:
                        guard let transaction = row.transaction else {
                            throw LedgerImportError.invalidDecision(rowNumber: row.rowNumber, reason: "该行没有可导入的交易候选。")
                        }
                        selected.append(SelectedRow(row: row, transaction: transaction, createCounterparty: decision.createCounterpartyIfMissing))
                    case .skip, .keepExisting:
                        skippedRowNumbers.append(row.rowNumber)
                    }
                } else if row.requiresDecision {
                    pendingRequired.append(row.rowNumber)
                    pendingDetails.append("第 \(row.rowNumber) 行存在相似候选交易，请确认跳过/保留或作为新交易导入")
                } else {
                    guard let transaction = row.transaction else {
                        throw LedgerImportError.invalidDecision(rowNumber: row.rowNumber, reason: "该行没有可导入的交易候选。")
                    }
                    selected.append(SelectedRow(row: row, transaction: transaction, createCounterparty: false))
                }
            }
        }
        if !pendingRequired.isEmpty {
            throw LedgerImportError.decisionRequired(rowNumbers: pendingRequired.sorted(), details: pendingDetails)
        }

        // 4) 冲突行改键：不得覆盖现有 logicalID；外部 ID 冲突时追加去重后缀。
        let existingWinnerTransactions = projection.transactionWinners.values
        let existingLogicalIDs = Set(existingWinnerTransactions.map(\.logicalID))
        let existingExternalIDs = Set(existingWinnerTransactions.compactMap { transaction -> String? in
            guard let value = transaction.importExternalID?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        })
        var selectedLogicalIDs = Set<UUID>()
        var selectedExternalIDs = Set<String>()
        var selectionsWithIndex: [(index: Int, row: LedgerImportPreviewRow, createCounterparty: Bool)] = []
        for index in selected.indices {
            let row = selected[index].row
            var transaction = selected[index].transaction
            let isConflict = row.status == .conflict
            if isConflict, existingLogicalIDs.contains(transaction.logicalID) || selectedLogicalIDs.contains(transaction.logicalID) {
                let rekeyed = DeterministicID.uuid(
                    "ledger.import.asnew|\(requestID.uuidString.lowercased())|\(row.rowNumber)|\(transaction.logicalID.uuidString.lowercased())"
                )
                transaction.logicalID = rekeyed
            }
            if let extValue = transaction.importExternalID?.trimmingCharacters(in: .whitespacesAndNewlines), !extValue.isEmpty {
                if existingExternalIDs.contains(extValue) || selectedExternalIDs.contains(extValue) {
                    guard isConflict else {
                        throw LedgerImportError.validationFailed([
                            LedgerImportValidationIssue(
                                rowNumber: row.rowNumber,
                                logicalID: transaction.logicalID,
                                message: "外部交易 ID“\(extValue)”已存在且内容不同，不能重复导入；请选择跳过/保留现有，或为新交易提供新的外部 ID。"
                            )
                        ])
                    }
                    transaction.importExternalID = "\(extValue)#import-\(transaction.logicalID.uuidString.prefix(8).lowercased())"
                }
            }
            if existingLogicalIDs.contains(transaction.logicalID) || selectedLogicalIDs.contains(transaction.logicalID) {
                throw LedgerImportError.validationFailed([
                    LedgerImportValidationIssue(
                        rowNumber: row.rowNumber,
                        logicalID: transaction.logicalID,
                        message: "导入后将出现重复逻辑交易 ID \(transaction.logicalID.uuidString)，已拒绝整批导入。"
                    )
                ])
            }
            if let extValue = transaction.importExternalID?.trimmingCharacters(in: .whitespacesAndNewlines), !extValue.isEmpty,
               existingExternalIDs.contains(extValue) || selectedExternalIDs.contains(extValue) {
                throw LedgerImportError.validationFailed([
                    LedgerImportValidationIssue(
                        rowNumber: row.rowNumber,
                        logicalID: transaction.logicalID,
                        message: "外部交易 ID“\(extValue)”已存在，已拒绝整批导入。"
                    )
                ])
            }
            transaction.importBatchID = batchID
            // 注意：不覆写 `source` / `idempotencyKey` / `occurrenceKey` / 业务字段。
            // Ledger CSV 的 payload 是权威数据，重复导入的内容比较会核对这些字段；
            // 通用 CSV 的草稿聚合本身已将 source 设为 .importFile。只补齐导入簿记字段与时间。
            transaction.createdAt = now
            transaction.updatedAt = now
            transaction.deletedAt = nil
            selected[index].transaction = transaction
            selectedLogicalIDs.insert(transaction.logicalID)
            if let extValue = transaction.importExternalID?.trimmingCharacters(in: .whitespacesAndNewlines), !extValue.isEmpty {
                selectedExternalIDs.insert(extValue)
            }
            selectionsWithIndex.append((index, row, selected[index].createCounterparty))
        }

        // 5) 未知商家处理（通用 CSV）：可显式允许原子创建 Counterparty；否则保留待处理。
        var counterpartyRecords: [StoredRecord] = []
        var createdCounterpartyIDs: [UUID] = []
        var createdCounterpartyModels: [Counterparty] = []
        var createdByNormalizedName: [String: UUID] = [:]
        var unresolvedMerchantNames: [String] = []
        for item in selectionsWithIndex {
            let index = item.index
            let row = item.row
            guard let rawMerchant = row.merchantName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawMerchant.isEmpty else { continue }
            if selected[index].transaction.counterpartyID != nil { continue }
            let exactMatches = projection.counterparties.filter {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == rawMerchant
            }
            if exactMatches.count == 1, !exactMatches[0].archived {
                selected[index].transaction.counterpartyID = exactMatches[0].id
                continue
            }
            let normalized = rawMerchant.lowercased()
            if let createdID = createdByNormalizedName[normalized] {
                selected[index].transaction.counterpartyID = createdID
                continue
            }
            let insensitiveMatches = projection.counterparties.filter { $0.name.lowercased() == normalized }
            if insensitiveMatches.count == 1, !insensitiveMatches[0].archived {
                selected[index].transaction.counterpartyID = insensitiveMatches[0].id
                continue
            }
            guard item.createCounterparty else {
                if !unresolvedMerchantNames.contains(rawMerchant) { unresolvedMerchantNames.append(rawMerchant) }
                continue
            }
            guard rawMerchant.count <= 60 else {
                throw LedgerImportError.validationFailed([
                    LedgerImportValidationIssue(
                        rowNumber: row.rowNumber,
                        message: "商家名称“\(rawMerchant)”超过 60 个字符，不能自动创建交易对象；请缩短名称或先手工创建。"
                    )
                ])
            }
            if !insensitiveMatches.isEmpty {
                throw LedgerImportError.validationFailed([
                    LedgerImportValidationIssue(
                        rowNumber: row.rowNumber,
                        message: "已存在同名或归档的交易对象“\(rawMerchant)”，无法自动创建；请先在账本中处理该交易对象。"
                    )
                ])
            }
            let counterparty = Counterparty(id: UUID(), name: rawMerchant, kind: .merchant, archived: false)
            let record = try makeEntityRecord(entityType: .counterparty, logicalID: counterparty.id, payload: counterparty, now: now)
            counterpartyRecords.append(record)
            createdCounterpartyModels.append(counterparty)
            createdByNormalizedName[normalized] = counterparty.id
            createdCounterpartyIDs.append(counterparty.id)
            selected[index].transaction.counterpartyID = counterparty.id
        }

        // 6) 提交前最终业务校验（使用最终 logicalID / 商家关联，含跨行退款累计等）。
        let selectedTransactions = selected.map(\.transaction)
        var rowNumberByLogicalID: [UUID: Int] = [:]
        for item in selected { rowNumberByLogicalID[item.transaction.logicalID] = item.row.rowNumber }
        if !selectedTransactions.isEmpty {
            let existingIDs = Set(projection.transactions.map(\.logicalID))
            let audit = TransactionIntegrityAuditor.audit(
                candidates: projection.transactions + selectedTransactions,
                accounts: projection.accounts,
                accountTypes: projection.accountTypes,
                categories: projection.categories,
                tags: projection.tags,
                counterparties: projection.counterparties + createdCounterpartyModels,
                now: now
            )
            let messageByLogicalID = Dictionary(
                audit.issues.compactMap { issue -> (UUID, String)? in
                    guard let id = issue.logicalID else { return nil }
                    return (id, issue.message)
                },
                uniquingKeysWith: { first, second in first + "；" + second }
            )
            var problems: [LedgerImportValidationIssue] = []
            for transaction in selectedTransactions {
                if audit.invalidIDs.contains(transaction.logicalID) {
                    problems.append(LedgerImportValidationIssue(
                        rowNumber: rowNumberByLogicalID[transaction.logicalID],
                        logicalID: transaction.logicalID,
                        message: messageByLogicalID[transaction.logicalID] ?? "交易未通过完整性校验"
                    ))
                }
                let eligibility = importEligibilityMessages(for: transaction, now: now)
                if !eligibility.isEmpty {
                    problems.append(LedgerImportValidationIssue(
                        rowNumber: rowNumberByLogicalID[transaction.logicalID],
                        logicalID: transaction.logicalID,
                        message: eligibility.joined(separator: "；")
                    ))
                }
            }
            let invalidExisting = audit.invalidIDs.intersection(existingIDs)
            if !invalidExisting.isEmpty {
                let details = invalidExisting.sorted { $0.uuidString < $1.uuidString }.map { id in
                    messageByLogicalID[id] ?? id.uuidString
                }
                problems.append(LedgerImportValidationIssue(
                    rowNumber: nil,
                    logicalID: nil,
                    message: "导入所选交易后会导致已有交易失效（\(details.joined(separator: "；"))），已拒绝整批导入。"
                ))
            }
            if !problems.isEmpty {
                throw LedgerImportError.validationFailed(problems)
            }
        }

        // 7) 无选中行：不写任何记录（也不产生空 ImportBatch），返回明确报告。
        let errorRowNumbers = preview.rows.filter { $0.status == .error }.map(\.rowNumber)
        let conflictRowNumbers = preview.rows.filter { $0.status == .conflict }.map(\.rowNumber)
        guard !selected.isEmpty else {
            return LedgerImportOutcome(
                requestID: requestID,
                batchID: nil,
                fileName: preview.fileName,
                format: preview.format,
                fileFingerprint: preview.fileFingerprint,
                counts: Self.importFinalCounts(preview: preview, imported: 0),
                importedLogicalIDs: [],
                importedRowNumbers: [],
                skippedRowNumbers: skippedRowNumbers.sorted(),
                errorRowNumbers: errorRowNumbers,
                conflictRowNumbers: conflictRowNumbers,
                unresolvedMerchantNames: unresolvedMerchantNames.sorted(),
                createdCounterpartyIDs: [],
                mappingSummary: preview.mappingSummary,
                isReplay: false,
                committedAt: now
            )
        }

        // 8) 原子写入：商家 + 交易 + ImportBatch 一次 commit。
        let counts = Self.importFinalCounts(preview: preview, imported: selected.count)
        let batch = ImportBatch(
            id: batchID,
            fileFingerprint: preview.fileFingerprint,
            importedAt: now,
            status: .completed,
            counts: counts,
            sourceName: preview.fileName,
            format: preview.format.rawValue,
            mappingSummary: preview.mappingSummary
        )
        var upserts: [StoredRecord] = counterpartyRecords
        for item in selected {
            let record = try makeTransactionRecord(aggregate: item.transaction, parentRevisionID: nil, now: now)
            upserts.append(record)
        }
        let batchRecord = try makeEntityRecord(entityType: .importBatch, logicalID: batchID, payload: batch, now: now)
        upserts.append(batchRecord)

        try await commit(upserts: upserts)

        let importedLogicalIDs = selected.map(\.transaction.logicalID)
        let missing = importedLogicalIDs.filter {
            projection.transactionWinners[$0] == nil || projection.invalidTransactionIDs.contains($0)
        }
        if !missing.isEmpty {
            throw LedgerImportError.dataIncomplete(
                "导入已保存但 \(missing.count) 笔交易未进入投影；请刷新查看，使用同一 requestID 重试不会重复导入。"
            )
        }

        return LedgerImportOutcome(
            requestID: requestID,
            batchID: batchID,
            fileName: preview.fileName,
            format: preview.format,
            fileFingerprint: preview.fileFingerprint,
            counts: counts,
            importedLogicalIDs: importedLogicalIDs,
            importedRowNumbers: selected.map(\.row.rowNumber),
            skippedRowNumbers: skippedRowNumbers.sorted(),
            errorRowNumbers: errorRowNumbers,
            conflictRowNumbers: conflictRowNumbers,
            unresolvedMerchantNames: unresolvedMerchantNames.sorted(),
            createdCounterpartyIDs: createdCounterpartyIDs,
            mappingSummary: preview.mappingSummary,
            isReplay: false,
            committedAt: now
        )
    }

    // MARK: Helpers

    private func finalizeImportPreview(
        sourceName: String,
        format: LedgerImportFormat,
        schemaVersion: Int?,
        headers: [String],
        inputs: [ImportRowInput],
        configurationIssues: [LedgerImportConfigurationIssue],
        fileIssues: [CSVImportIssue],
        mapping: GenericCSVMapping?,
        mappingSummary: String?,
        eventTimeZoneID: String,
        fingerprint: String,
        byteCount: Int,
        preparedAt: Date,
        existingAll: [TransactionAggregate]
    ) -> LedgerImportPreview {
        var fileIssues = fileIssues
        let existingValid = projection.transactions
        let existingLogicalIDs = Set(projection.transactionWinners.keys)

        // 1) 为每个可解析候选构造“假设导入后”的探针交易（与现有 logicalID 冲突时先临时改键），
        //    一次性交给统一完整性审计（退款累计、分账份额、occurrence key、引用与结构等）。
        var probes: [ImportProbe] = []
        var usedLogicalIDs = existingLogicalIDs
        for input in inputs {
            guard let transaction = input.transaction, input.status == .valid || input.status == .conflict else { continue }
            var probe = transaction
            if usedLogicalIDs.contains(probe.logicalID) {
                probe.logicalID = DeterministicID.uuid(
                    "ledger.import.preview.probe|\(fingerprint)|\(input.rowNumber)|\(probe.logicalID.uuidString.lowercased())"
                )
            }
            usedLogicalIDs.insert(probe.logicalID)
            probes.append(ImportProbe(rowNumber: input.rowNumber, probe: probe))
        }

        var probeProblems: [Int: [String]] = [:]
        if !probes.isEmpty {
            let audit = TransactionIntegrityAuditor.audit(
                candidates: existingValid + probes.map(\.probe),
                accounts: projection.accounts,
                accountTypes: projection.accountTypes,
                categories: projection.categories,
                tags: projection.tags,
                counterparties: projection.counterparties,
                now: preparedAt
            )
            let messageByLogicalID = Dictionary(
                audit.issues.compactMap { issue -> (UUID, String)? in
                    guard let id = issue.logicalID else { return nil }
                    return (id, issue.message)
                },
                uniquingKeysWith: { first, second in first + "；" + second }
            )
            for probe in probes {
                var messages: [String] = []
                if audit.invalidIDs.contains(probe.probe.logicalID) {
                    messages.append(messageByLogicalID[probe.probe.logicalID] ?? "交易未通过完整性校验")
                } else {
                    messages.append(contentsOf: importEligibilityMessages(for: probe.probe, now: preparedAt))
                }
                if !messages.isEmpty { probeProblems[probe.rowNumber] = messages }
            }
            let invalidExisting = audit.invalidIDs.intersection(Set(existingValid.map(\.logicalID)))
            if !invalidExisting.isEmpty {
                let details = invalidExisting.sorted { $0.uuidString < $1.uuidString }.map { id in
                    messageByLogicalID[id] ?? id.uuidString
                }
                fileIssues.append(Self.importFileIssue(
                    code: "import_breaks_existing",
                    message: "导入所选交易后会导致已有交易失效（\(details.joined(separator: "；"))），提交将被阻止。"
                ))
            }
        }

        // 2) 汇总行：业务校验失败 → .error（仍保留候选交易与重复判定供诊断/重放）。
        let counterpartyName: @Sendable (UUID) -> String? = { [counterparties = projection.counterpartiesByID] id in
            counterparties[id]?.name
        }
        var rows: [LedgerImportPreviewRow] = []
        rows.reserveCapacity(inputs.count)
        for input in inputs {
            var status = input.status
            var issues = input.issues
            if status != .error, let messages = probeProblems[input.rowNumber] {
                status = .error
                issues.append(CSVImportIssue(
                    rowNumber: input.rowNumber,
                    lineNumber: input.lineNumber,
                    severity: .error,
                    code: "business_validation_failed",
                    message: messages.joined(separator: "；"),
                    rawRow: input.rawRow
                ))
            }

            var similar: [UUID] = []
            if status == .valid, let transaction = input.transaction,
               let summary = try? LedgerCSVRowMapper.summary(for: transaction),
               let summaryAccountID = summary.accountID {
                similar = CSVSimilarTransactionMatcher.candidates(
                    occurredAt: transaction.occurredAt,
                    accountID: summaryAccountID,
                    amountMinor: summary.amountMinor,
                    kind: transaction.kind,
                    counterpartyID: transaction.counterpartyID,
                    merchantName: input.merchantName,
                    existing: existingValid,
                    timeZoneID: transaction.eventTimeZoneID,
                    counterpartyName: counterpartyName
                )
            }

            let trimmedMerchant = input.merchantName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let unresolvedMerchant: String? = {
                guard status == .valid || status == .conflict,
                      let name = trimmedMerchant, !name.isEmpty,
                      input.transaction?.counterpartyID == nil else { return nil }
                return name
            }()

            let requiresDecision = status == .conflict || (status == .valid && !similar.isEmpty)
            let summary = input.transaction.flatMap { Self.importRowSummary(for: $0) }
            rows.append(LedgerImportPreviewRow(
                rowNumber: input.rowNumber,
                lineNumber: input.lineNumber,
                status: status,
                duplicate: input.duplicate,
                logicalID: input.logicalID ?? input.transaction?.logicalID,
                externalID: input.externalID ?? input.transaction?.importExternalID,
                summary: summary,
                transaction: input.transaction,
                issues: issues,
                rawRow: input.rawRow,
                similarCandidateIDs: similar,
                merchantName: trimmedMerchant,
                unresolvedMerchantName: unresolvedMerchant,
                requiresDecision: requiresDecision
            ))
        }

        return LedgerImportPreview(
            fileName: sourceName,
            format: format,
            schemaVersion: schemaVersion,
            headers: headers,
            rows: rows,
            fileIssues: fileIssues,
            configurationIssues: configurationIssues,
            genericMapping: mapping,
            mappingSummary: mappingSummary,
            eventTimeZoneID: eventTimeZoneID,
            fileFingerprint: fingerprint,
            byteCount: byteCount,
            preparedAt: preparedAt,
            datasetID: projection.dataset?.id,
            generation: projection.dataset?.generation
        )
    }

    /// 导入写入的统一门槛：归档实体不能用于新交易（结构/引用/累计等由 TransactionIntegrityAuditor 负责）。
    func importEligibilityMessages(for transaction: TransactionAggregate, now: Date) -> [String] {
        var messages: [String] = []
        var seen = Set<String>()
        func add(_ message: String) {
            if seen.insert(message).inserted { messages.append(message) }
        }
        if transaction.deletedAt != nil { add("导入行不能是已删除交易") }
        if transaction.occurredAt > now { add("交易发生时间晚于当前时间") }
        if TimeZone(identifier: transaction.eventTimeZoneID) == nil { add("交易时区标识无效") }
        for posting in transaction.postings {
            guard let account = projection.accountsByID[posting.accountID] else { continue }
            if account.isArchived { add("账户“\(account.name)”已归档，不能导入普通交易") }
        }
        for allocation in transaction.allocations {
            if let category = projection.categoriesByID[allocation.categoryID], category.archived {
                add("分类“\(category.name)”已归档，不能用于新交易")
            }
        }
        for tagID in transaction.tagIDs {
            if let tag = projection.tagsByID[tagID], tag.archived {
                add("标签“\(tag.name)”已归档，不能用于新交易")
            }
        }
        var counterpartyIDs = Set<UUID>()
        if let id = transaction.counterpartyID { counterpartyIDs.insert(id) }
        if let shared = transaction.sharedExpenseDetails {
            if let id = shared.payerCounterpartyID { counterpartyIDs.insert(id) }
            for participant in shared.participants { counterpartyIDs.insert(participant.counterpartyID) }
        }
        if let id = transaction.settlementDetails?.counterpartyID { counterpartyIDs.insert(id) }
        for id in counterpartyIDs {
            if let counterparty = projection.counterpartiesByID[id], counterparty.archived {
                add("交易对象“\(counterparty.name)”已归档，不能用于新交易")
            }
        }
        return messages
    }

    // MARK: Static helpers

    static func importFingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func importFileIssue(code: String, message: String) -> CSVImportIssue {
        CSVImportIssue(rowNumber: 0, lineNumber: nil, severity: .error, code: code, message: message, rawRow: [])
    }

    /// 重复分类/提交使用同一套“当前账本既有交易”（含墓碑与当前非法交易）输入，保证预览与提交一致。
    static func existingTransactionsForImport(_ projection: LedgerProjection) -> [TransactionAggregate] {
        projection.transactionWinners.values.sorted(by: { $0.logicalID.uuidString < $1.logicalID.uuidString })
    }

    static func importRowSummary(for transaction: TransactionAggregate) -> LedgerImportRowSummary? {
        let csvSummary = try? LedgerCSVRowMapper.summary(for: transaction)
        let accountPosting = transaction.postings.first(where: { $0.role == .account }) ?? transaction.postings.first
        let accountID = csvSummary?.accountID ?? accountPosting?.accountID
        var currencyCode = csvSummary?.currencyCode ?? accountPosting?.currencyCode ?? ""
        var amountMinor = csvSummary?.amountMinor ?? 0
        if csvSummary == nil, let accountPosting {
            currencyCode = accountPosting.currencyCode
            amountMinor = accountPosting.signedAmountMinor == Int64.min ? Int64.max : abs(accountPosting.signedAmountMinor)
        }
        let amountText: String
        if !currencyCode.isEmpty, CurrencyCatalog.currency(for: currencyCode) != nil {
            amountText = "\(CurrencyCatalog.decimalString(minor: amountMinor, currencyCode: currencyCode)) \(currencyCode)"
        } else {
            amountText = "\(amountMinor)"
        }
        var categoryIDs: [UUID] = []
        for allocation in transaction.allocations where !categoryIDs.contains(allocation.categoryID) {
            categoryIDs.append(allocation.categoryID)
        }
        return LedgerImportRowSummary(
            kind: transaction.kind,
            occurredAt: transaction.occurredAt,
            accountID: accountID,
            currencyCode: currencyCode,
            amountMinor: amountMinor,
            categoryIDs: categoryIDs,
            tagIDs: transaction.tagIDs,
            counterpartyID: transaction.counterpartyID,
            note: transaction.note,
            title: "\(transaction.kind.title) \(amountText)"
        )
    }

    static func importMappingSummary(_ mapping: GenericCSVMapping, timeZoneID: String) -> String {
        var parts: [String] = []
        parts.append("date=\(mapping.dateColumn)")
        parts.append("account=\(mapping.accountColumn)")
        parts.append("currency=\(mapping.currencyColumn)")
        parts.append("amount=\(mapping.amountColumn)")
        if let type = mapping.typeColumn { parts.append("type=\(type)") }
        if let category = mapping.categoryColumn, !category.isEmpty { parts.append("category=\(category)") }
        if let tags = mapping.tagsColumn, !tags.isEmpty { parts.append("tags=\(tags)") }
        if let note = mapping.noteColumn, !note.isEmpty { parts.append("note=\(note)") }
        if let merchant = mapping.merchantColumn, !merchant.isEmpty { parts.append("merchant=\(merchant)") }
        if let external = mapping.externalIDColumn, !external.isEmpty { parts.append("externalID=\(external)") }
        parts.append("positive=\(mapping.positiveDirection?.rawValue ?? "unset")")
        parts.append("negative=\(mapping.negativeDirection?.rawValue ?? "unset")")
        if let format = mapping.dateFormat, !format.isEmpty { parts.append("dateFormat=\(format)") }
        if let separator = mapping.amountDecimalSeparator { parts.append("decimal=\(separator)") }
        parts.append("tagSeparator=\(mapping.tagSeparator)")
        parts.append("timeZone=\(timeZoneID)")
        return "通用 CSV：" + parts.joined(separator: ", ")
    }

    static func importFinalCounts(preview: LedgerImportPreview, imported: Int) -> ImportCounts {
        let total = preview.rows.count
        let errors = preview.errorCount
        return ImportCounts(
            totalRows: total,
            valid: preview.validCount,
            conflicts: preview.conflictCount,
            errors: errors,
            imported: imported,
            skipped: max(0, total - imported - errors),
            duplicates: preview.duplicateCount
        )
    }
}

// MARK: - 导出编排：公共结果类型

public enum LedgerExportFormat: String, Codable, CaseIterable, Sendable {
    case csv
    case xlsx
    case pdf

    public var title: String {
        switch self {
        case .csv: return "CSV 账单"
        case .xlsx: return "Excel 工作簿"
        case .pdf: return "PDF 报表"
        }
    }

    public var fileExtension: String { rawValue }
}

/// 导出产物：Data + 建议文件名 + 范围/行数/敏感提示（写文件/ShareLink 由 UI 完成）。
public struct LedgerExportResult: Equatable, Sendable {
    public var data: Data
    public var format: LedgerExportFormat
    /// 建议文件名（含扩展名）；可直接用于临时文件写入或 ShareLink。
    public var fileName: String
    /// 实际导出的交易行数（空结果时为 0；CSV/XLSX 仍含表头，PDF 仍为有效报表）。
    public var rowCount: Int
    /// 筛选涉及的显式币种；nil 表示未按币种限制（XLSX 为全币种分表，CSV 含多币种列）。
    public var currencyCode: String?
    public var range: DateRange
    public var rangeLabel: String
    public var filterDescription: String?
    public var generatedAt: Date
    /// PDF 页数；CSV/XLSX 为 nil。
    public var pageCount: Int?
    /// 分享/写入前必须提示：导出文件含敏感财务信息，外部文件不保证加密。
    public var sensitiveWarning: String

    public init(
        data: Data,
        format: LedgerExportFormat,
        fileName: String,
        rowCount: Int,
        currencyCode: String? = nil,
        range: DateRange,
        rangeLabel: String,
        filterDescription: String? = nil,
        generatedAt: Date,
        pageCount: Int? = nil,
        sensitiveWarning: String = LedgerExportResult.defaultSensitiveWarning
    ) {
        self.data = data
        self.format = format
        self.fileName = fileName
        self.rowCount = rowCount
        self.currencyCode = currencyCode
        self.range = range
        self.rangeLabel = rangeLabel
        self.filterDescription = filterDescription
        self.generatedAt = generatedAt
        self.pageCount = pageCount
        self.sensitiveWarning = sensitiveWarning
    }

    public static let defaultSensitiveWarning = "导出文件包含敏感财务信息，请妥善保管并仅分享给可信对象；外部文件不保证加密。"
}

// MARK: - LedgerStore：导出编排

extension LedgerStore {
    /// 导出 CSV 账单（与账单查询同一过滤口径；空结果仍导出表头）。
    /// - 只导出当前有效（未删除、通过完整性审计）交易；逻辑一笔交易一行；UTF-8 BOM + RFC 4180。
    public func exportCSV(
        filter: TransactionFilter = .all,
        fileName: String? = nil,
        now: Date? = nil
    ) throws -> LedgerExportResult {
        let at = now ?? nowProvider()
        let query = try queryTransactions(filter)
        let lookup = LedgerCSVLookup(
            accounts: projection.accounts,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties
        )
        let data = try LedgerCSVExporter.export(transactions: query.transactions, lookup: lookup)
        let range = try exportRange(filter: filter, transactions: query.transactions, now: at)
        let rangeLabel = range.map { LedgerExportDateFormatting.rangeLabel(for: $0, calendar: projection.calendar) } ?? "全部"
        let description = exportFilterDescription(filter)
        let resolvedRange = range ?? derivedExportRange(transactions: query.transactions, now: at)
        let defaultName = "Ledger-账单-\(exportFilenameTimestamp(at)).csv"
        return LedgerExportResult(
            data: data,
            format: .csv,
            fileName: resolveExportFileName(fileName, defaultName: defaultName, expectedExtension: "csv"),
            rowCount: query.transactions.count,
            currencyCode: filter.effectiveCurrencyCode,
            range: resolvedRange,
            rangeLabel: rangeLabel,
            filterDescription: description,
            generatedAt: at,
            pageCount: nil
        )
    }

    /// 导出真实四表 XLSX 工作簿（账单明细、账户资金变动、分币种收支汇总、分类汇总）。
    /// - 过滤口径与账单查询一致；`currencyCode == nil` 时各币种独立汇总、不混币种；空结果仍生成有效工作簿。
    public func exportXLSX(
        filter: TransactionFilter = .all,
        fileName: String? = nil,
        now: Date? = nil,
        appVersion: String = LedgerBackupDefaults.appVersion
    ) throws -> LedgerExportResult {
        let at = now ?? nowProvider()
        let filtered = try transactions(matching: filter)
        let range = try exportRange(filter: filter, transactions: filtered, now: at)
            ?? derivedExportRange(transactions: filtered, now: at)
        let builder = LedgerExportDataBuilder(
            transactions: filtered,
            accounts: projection.accounts,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties,
            calendar: projection.calendar
        )
        let options = LedgerExportOptions(
            title: "Ledger 财务报表",
            range: range,
            currencyCode: filter.effectiveCurrencyCode,
            filterDescription: exportFilterDescription(filter),
            generatedAt: at,
            appVersion: appVersion,
            netWorthTransactions: projection.transactions,
            creator: "Ledger"
        )
        let data = try builder.xlsxData(options: options)
        let rangeLabel = LedgerExportDateFormatting.rangeLabel(for: range, calendar: projection.calendar)
        let defaultName = "Ledger-账单-\(exportFilenameTimestamp(at)).xlsx"
        return LedgerExportResult(
            data: data,
            format: .xlsx,
            fileName: resolveExportFileName(fileName, defaultName: defaultName, expectedExtension: "xlsx"),
            rowCount: filtered.count,
            currencyCode: filter.effectiveCurrencyCode,
            range: range,
            rangeLabel: rangeLabel,
            filterDescription: exportFilterDescription(filter),
            generatedAt: at,
            pageCount: nil
        )
    }

    /// 导出单币种原生分页 PDF 报表。
    ///
    /// - `currencyCode` 是报表币种（必填且必须受支持；不混币种）；`filter` 控制导出的交易范围。
    /// - 净资产按当前账本全部有效交易计算（`netWorthTransactions`），不受账单筛选影响；PDF 会注明口径。
    /// - 空结果仍生成含标题/范围/空说明的有效 PDF；`includeDetails` / `includeCharts` 控制明细与趋势。
    public func exportPDF(
        filter: TransactionFilter = .all,
        currencyCode: String,
        includeDetails: Bool = true,
        includeCharts: Bool = true,
        rangeLabel: String? = nil,
        fileName: String? = nil,
        now: Date? = nil,
        appVersion: String = LedgerBackupDefaults.appVersion
    ) throws -> LedgerExportResult {
        let at = now ?? nowProvider()
        let trimmedCurrency = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmedCurrency.isEmpty else { throw LedgerExportError.missingCurrencyForPDF }
        let filtered = try transactions(matching: filter)
        let range = try exportRange(filter: filter, transactions: filtered, now: at)
            ?? derivedExportRange(transactions: filtered, now: at)
        let trimmedLabel = rangeLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let builder = LedgerExportDataBuilder(
            transactions: filtered,
            accounts: projection.accounts,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties,
            calendar: projection.calendar
        )
        let options = LedgerExportOptions(
            title: "Ledger 财务报表",
            range: range,
            rangeLabel: trimmedLabel.isEmpty ? nil : trimmedLabel,
            currencyCode: trimmedCurrency,
            filterDescription: exportFilterDescription(filter),
            generatedAt: at,
            appVersion: appVersion,
            includeDetails: includeDetails,
            includeCharts: includeCharts,
            netWorthTransactions: projection.transactions,
            creator: "Ledger"
        )
        let pdf = try builder.pdfData(options: options)
        let defaultName = "Ledger-财务报表-\(trimmedCurrency)-\(exportFilenameTimestamp(at)).pdf"
        return LedgerExportResult(
            data: pdf.data,
            format: .pdf,
            fileName: resolveExportFileName(fileName, defaultName: defaultName, expectedExtension: "pdf"),
            rowCount: filtered.count,
            currencyCode: pdf.currencyCode,
            range: range,
            rangeLabel: pdf.rangeLabel,
            filterDescription: exportFilterDescription(filter),
            generatedAt: at,
            pageCount: pdf.pageCount
        )
    }

    // MARK: 导出内部 helper

    private func derivedExportRange(transactions: [TransactionAggregate], now: Date) -> DateRange {
        LedgerExportDataBuilder.derivedRange(transactions: transactions, calendar: projection.calendar, fallback: now)
    }

    /// 显式日期范围（校验合法）；筛选未指定日期时返回 nil，由调用方按过滤结果推导“全部”范围。
    private func exportRange(filter: TransactionFilter, transactions: [TransactionAggregate], now: Date) throws -> DateRange? {
        guard let explicit = filter.occurredAt else { return nil }
        guard explicit.start < explicit.end else { throw LedgerExportError.invalidRange }
        return explicit
    }

    private func exportFilenameTimestamp(_ date: Date) -> String {
        let text = LedgerExportDateFormatting.timestampText(date, calendar: projection.calendar)
        return text.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ":", with: "")
    }

    private func resolveExportFileName(_ raw: String?, defaultName: String, expectedExtension: String) -> String {
        guard let raw else { return defaultName }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultName }
        var base = (trimmed as NSString).lastPathComponent
        if base.isEmpty || base == "." || base == ".." { base = defaultName }
        let suffix = "." + expectedExtension
        if !base.lowercased().hasSuffix(suffix) { base += suffix }
        return base
    }

    private func exportFilterDescription(_ filter: TransactionFilter) -> String? {
        guard !filter.isEmpty else { return "筛选：全部" }
        var parts: [String] = []
        if let kinds = filter.kinds, !kinds.isEmpty {
            parts.append("类型：" + kinds.map(\.title).sorted().joined(separator: "/"))
        }
        if let ids = filter.accountIDs, !ids.isEmpty {
            parts.append("账户：" + exportNames(ids, lookup: { projection.accountsByID[$0]?.name }))
        }
        if let code = filter.currencyCode, !code.isEmpty {
            parts.append("币种：\(code.uppercased())")
        }
        if let ids = filter.categoryIDs, !ids.isEmpty {
            parts.append("分类：" + exportNames(ids, lookup: { projection.categoriesByID[$0]?.name }))
        }
        if let ids = filter.tagIDs, !ids.isEmpty {
            parts.append("标签：" + exportNames(ids, lookup: { projection.tagsByID[$0]?.name }))
        }
        if let ids = filter.counterpartyIDs, !ids.isEmpty {
            parts.append("商家：" + exportNames(ids, lookup: { projection.counterpartiesByID[$0]?.name }))
        }
        if let amount = filter.amountRange {
            var bounds: [String] = []
            if let min = amount.minMinor {
                bounds.append("≥ " + CurrencyCatalog.decimalString(minor: min, currencyCode: amount.currencyCode) + " " + amount.currencyCode)
            }
            if let max = amount.maxMinor {
                bounds.append("≤ " + CurrencyCatalog.decimalString(minor: max, currencyCode: amount.currencyCode) + " " + amount.currencyCode)
            }
            parts.append("金额：" + (bounds.isEmpty ? amount.currencyCode : bounds.joined(separator: " 且 ")))
        }
        if let range = filter.occurredAt {
            parts.append("日期：" + LedgerExportDateFormatting.rangeLabel(for: range, calendar: projection.calendar))
        }
        if let search = filter.searchText?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            parts.append("搜索：“\(search)”")
        }
        return "筛选：" + parts.joined(separator: "；")
    }

    private func exportNames(_ ids: Set<UUID>, lookup: (UUID) -> String?) -> String {
        let names = ids.compactMap(lookup).sorted()
        if names.count == ids.count, !names.isEmpty {
            return names.joined(separator: "、")
        }
        var text = names.joined(separator: "、")
        let unnamed = ids.count - names.count
        if unnamed > 0 {
            text += (text.isEmpty ? "" : "、") + "其他 \(unnamed) 项"
        }
        return text.isEmpty ? "全部" : text
    }
}
