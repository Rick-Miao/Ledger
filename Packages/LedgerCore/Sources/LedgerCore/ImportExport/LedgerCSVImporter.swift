import Foundation

// MARK: - 格式识别

public enum CSVFormatDetection: Equatable, Sendable {
    /// Ledger 自家 CSV（表头含全部 Ledger 列，或 `format` 列声明为 `ledger-csv`）。
    case ledgerCSV(schemaVersion: Int)
    /// 其他 CSV：必须由用户显式提供 `GenericCSVMapping`，不猜测。
    case genericCSV
    /// 没有任何记录（空文件 / 仅 BOM / 仅空行）。
    case empty
}

public enum LedgerCSVImportError: Error, LocalizedError, Equatable, Sendable {
    case csv(CSVError)
    case emptyFile
    case notLedgerCSV(foundFormat: String?)
    case missingRequiredColumns([String])
    case duplicateHeaderColumns([String])
    case unsupportedSchemaVersion(found: Int, supported: Int)

    public var errorDescription: String? {
        switch self {
        case .csv(let error):
            return error.errorDescription
        case .emptyFile:
            return "CSV 文件为空或没有表头；Ledger CSV 至少需要一行表头。"
        case .notLedgerCSV(let foundFormat):
            let found = foundFormat.flatMap { $0.isEmpty ? nil : $0 } ?? "未提供"
            return "不是 Ledger 自家 CSV（format: \(found)；缺少 Ledger 表头）。通用 CSV 请使用 GenericCSVImporter 并显式配置映射，Ledger 不会猜测字段、账户、币种或方向。"
        case .missingRequiredColumns(let columns):
            return "Ledger CSV 缺少必需列：\(columns.joined(separator: ", "))。无法无损还原，拒绝导入。"
        case .duplicateHeaderColumns(let columns):
            return "CSV 表头存在重复列名：\(columns.joined(separator: ", "))。无法确定列语义，拒绝导入。"
        case .unsupportedSchemaVersion(let found, let supported):
            return "不支持的 Ledger CSV schema_version \(found)（当前支持 \(supported)）。未知或更新的版本拒绝导入，不尝试降级解析；请升级 Ledger 后再导入。"
        }
    }
}

// MARK: - 去重辅助

public enum CSVImportDuplicateMatch: String, Sendable {
    case logicalID = "logical_id"
    case externalID = "external_id"
}

public enum CSVImportDuplicateStatus: Equatable, Sendable {
    case new
    case duplicateExisting(logicalID: UUID, match: CSVImportDuplicateMatch)
    case conflictExisting(logicalID: UUID, match: CSVImportDuplicateMatch)
    case duplicateEarlierInFile(logicalID: UUID, match: CSVImportDuplicateMatch)
    case conflictEarlierInFile(logicalID: UUID, match: CSVImportDuplicateMatch)

    public var isNew: Bool {
        if case .new = self { return true }
        return false
    }

    public var isDuplicate: Bool {
        switch self {
        case .duplicateExisting, .duplicateEarlierInFile: return true
        default: return false
        }
    }

    public var isConflict: Bool {
        switch self {
        case .conflictExisting, .conflictEarlierInFile: return true
        default: return false
        }
    }

    /// 已存在/更早出现的同 ID 交易（用于提示与用户决策）。`.new` 时为 nil。
    public var existingLogicalID: UUID? {
        switch self {
        case .new: return nil
        case .duplicateExisting(let id, _), .conflictExisting(let id, _),
             .duplicateEarlierInFile(let id, _), .conflictEarlierInFile(let id, _):
            return id
        }
    }

    public var matchedBy: CSVImportDuplicateMatch? {
        switch self {
        case .new: return nil
        case .duplicateExisting(_, let match), .conflictExisting(_, let match),
             .duplicateEarlierInFile(_, let match), .conflictEarlierInFile(_, let match):
            return match
        }
    }
}

/// 重复 ID / 外部交易 ID 检测器（Ledger CSV 与通用 CSV 共用）。
///
/// 判定顺序：已存在交易的 logicalID → 已存在交易的 importExternalID → 本文件内已接受行的
/// logicalID → 本文件内已接受行的 importExternalID。
/// 内容一致（“内容比较”忽略 `importBatchID` / `createdAt` / `updatedAt` 等簿记字段，
/// 按外部 ID 匹配时还忽略 `logicalID`）→ 默认跳过（duplicate）；内容不同 → 冲突（conflict），
/// 需要用户明确选择，绝不静默覆盖或静默丢弃。
public struct CSVImportDuplicateTracker: Sendable {
    private var existingByLogicalID: [UUID: TransactionAggregate] = [:]
    private var existingByExternalID: [String: TransactionAggregate] = [:]
    private var acceptedByLogicalID: [UUID: TransactionAggregate] = [:]
    private var acceptedByExternalID: [String: TransactionAggregate] = [:]

    public init(existing: [TransactionAggregate] = []) {
        for transaction in existing.sorted(by: { $0.logicalID.uuidString < $1.logicalID.uuidString }) {
            if existingByLogicalID[transaction.logicalID] == nil {
                existingByLogicalID[transaction.logicalID] = transaction
            }
            if let external = transaction.importExternalID, !external.isEmpty, existingByExternalID[external] == nil {
                existingByExternalID[external] = transaction
            }
        }
    }

    /// 分类候选交易；若为 `.new`，自动记为“本文件已接受”，供后续行检测文件内重复。
    public mutating func classify(_ candidate: TransactionAggregate) -> CSVImportDuplicateStatus {
        let external = candidate.importExternalID.flatMap { $0.isEmpty ? nil : $0 }

        if let existing = existingByLogicalID[candidate.logicalID] {
            let same = Self.contentMatches(candidate, existing, ignoringLogicalID: false)
            return same
                ? .duplicateExisting(logicalID: existing.logicalID, match: .logicalID)
                : .conflictExisting(logicalID: existing.logicalID, match: .logicalID)
        }
        if let external, let existing = existingByExternalID[external] {
            let same = Self.contentMatches(candidate, existing, ignoringLogicalID: true)
            return same
                ? .duplicateExisting(logicalID: existing.logicalID, match: .externalID)
                : .conflictExisting(logicalID: existing.logicalID, match: .externalID)
        }
        if let earlier = acceptedByLogicalID[candidate.logicalID] {
            let same = Self.contentMatches(candidate, earlier, ignoringLogicalID: false)
            return same
                ? .duplicateEarlierInFile(logicalID: earlier.logicalID, match: .logicalID)
                : .conflictEarlierInFile(logicalID: earlier.logicalID, match: .logicalID)
        }
        if let external, let earlier = acceptedByExternalID[external] {
            let same = Self.contentMatches(candidate, earlier, ignoringLogicalID: true)
            return same
                ? .duplicateEarlierInFile(logicalID: earlier.logicalID, match: .externalID)
                : .conflictEarlierInFile(logicalID: earlier.logicalID, match: .externalID)
        }

        acceptedByLogicalID[candidate.logicalID] = candidate
        if let external { acceptedByExternalID[external] = candidate }
        return .new
    }

    /// 比较业务内容（不是按修订/时间戳比较）。
    /// 忽略簿记字段：`importBatchID`、`createdAt`、`updatedAt`；`ignoringLogicalID` 为 true 时
    /// 还忽略 `logicalID`（用于外部交易 ID 匹配）。其余字段（含 `deletedAt`、`source`、
    /// `occurrenceKey`、`idempotencyKey`、postings/allocations/详情）全部参与比较。
    public static func contentMatches(
        _ lhs: TransactionAggregate,
        _ rhs: TransactionAggregate,
        ignoringLogicalID: Bool = false
    ) -> Bool {
        var a = lhs
        var b = rhs
        if ignoringLogicalID { a.logicalID = b.logicalID }
        a.importBatchID = nil
        b.importBatchID = nil
        a.createdAt = .distantPast
        b.createdAt = .distantPast
        a.updatedAt = .distantPast
        b.updatedAt = .distantPast
        return a == b
    }
}

// MARK: - 导入选项 / 结果模型

public struct LedgerCSVImportOptions: Sendable {
    /// 名称 lookup：用于校验 `account_name` / `category_names` / `tag_names` / `merchant` 等快照列。
    public var lookup: LedgerCSVLookup
    /// 当前账本已存在的交易（含墓碑），用于重复 ID / 外部交易 ID 检测。
    public var existingTransactions: [TransactionAggregate]
    /// 是否核对名称快照列（仅当 lookup 能解析出当前名称时核对；改名后无法区分“改名”与“篡改”，
    /// 如导入的是旧归档文件且允许名称快照不同，可设为 false）。
    public var validatesDisplayNames: Bool

    public init(
        lookup: LedgerCSVLookup = .empty,
        existingTransactions: [TransactionAggregate] = [],
        validatesDisplayNames: Bool = true
    ) {
        self.lookup = lookup
        self.existingTransactions = existingTransactions
        self.validatesDisplayNames = validatesDisplayNames
    }
}

public struct LedgerCSVImportRow: Equatable, Sendable {
    /// 1 起始记录序号（含表头，= 电子表格行号）。
    public var rowNumber: Int
    /// 1 起始物理行号。
    public var lineNumber: Int
    public var status: CSVImportRowStatus
    /// 仅 status != .error 时非 nil；`.valid` 行会被 `transactions` 输出。
    public var transaction: TransactionAggregate?
    public var logicalID: UUID?
    public var externalID: String?
    public var issues: [CSVImportIssue]
    public var rawRow: [String]

    public init(
        rowNumber: Int,
        lineNumber: Int,
        status: CSVImportRowStatus,
        transaction: TransactionAggregate?,
        logicalID: UUID?,
        externalID: String?,
        issues: [CSVImportIssue],
        rawRow: [String]
    ) {
        self.rowNumber = rowNumber
        self.lineNumber = lineNumber
        self.status = status
        self.transaction = transaction
        self.logicalID = logicalID
        self.externalID = externalID
        self.issues = issues
        self.rawRow = rawRow
    }

    public var rawRowCSV: String { CSVWriter.serializeRow(rawRow) }
}

public struct LedgerCSVImportResult: Equatable, Sendable {
    public var schemaVersion: Int
    public var headers: [String]
    /// 所有数据行（不含表头）的逐行校验结果。
    public var rows: [LedgerCSVImportRow]

    public init(schemaVersion: Int, headers: [String], rows: [LedgerCSVImportRow]) {
        self.schemaVersion = schemaVersion
        self.headers = headers
        self.rows = rows
    }

    public var totalRows: Int { rows.count }
    /// 可导入的新增交易（仅 `status == .valid`）。重复/冲突/错误行不包含在内。
    public var transactions: [TransactionAggregate] {
        rows.filter { $0.status == .valid }.compactMap(\.transaction)
    }
    public var issues: [CSVImportIssue] { rows.flatMap(\.issues) }
    public var errors: [CSVImportIssue] { issues.filter { $0.severity == .error } }
    public var conflicts: [CSVImportIssue] { issues.filter { $0.severity == .conflict } }
    /// 供 store 做重复检测/ImportBatch 记录的逻辑 ID 与外部交易 ID 清单（含校验失败但已解析出的 ID）。
    public var identities: [CSVImportCandidateIdentity] {
        rows.compactMap { row in
            guard row.logicalID != nil || row.externalID != nil else { return nil }
            return CSVImportCandidateIdentity(rowNumber: row.rowNumber, logicalID: row.logicalID, externalID: row.externalID)
        }
    }

    /// 预览/提交计数。`imported` 由 store 在真正写入后传入；预览阶段保持 0。
    /// `skipped` 与 `duplicates` 均为默认跳过的重复行数（内容一致）。
    public func counts(imported: Int = 0) -> ImportCounts {
        let duplicateCount = rows.filter { $0.status == .duplicate }.count
        return ImportCounts(
            totalRows: rows.count,
            valid: rows.filter { $0.status == .valid }.count,
            conflicts: rows.filter { $0.status == .conflict }.count,
            errors: rows.filter { $0.status == .error }.count,
            imported: imported,
            skipped: duplicateCount,
            duplicates: duplicateCount
        )
    }

    /// 错误清单（含行号、字段、原因、原始行），可导出 CSV。
    public func issueReport() -> CSVImportIssueReport {
        CSVImportIssueReport(issues: issues, originalHeaders: headers)
    }
}

// MARK: - 导入器

/// Ledger 自家 CSV 导入（无损往返）。
///
/// 流程：
/// 1. 严格解析 UTF-8 RFC 4180（非法编码/引号错误等文件级错误抛出 `LedgerCSVImportError`）；
/// 2. 校验表头与 `format` / `schema_version`（未知前向版本整文件拒绝）；
/// 3. 逐行校验 `format`、UUID、`payload_json`（`LedgerCSVPayloadEnvelope` 封套 + 结构完整性），
///    任何一行缺失/损坏 payload 都记为错误，绝不降级为普通支出；
/// 4. 以 payload 为权威，核对所有简化摘要列（金额、币种、账户、时间、类型、JSON 字段、
///    文本、关系 ID、来源等）；简化列与 payload 不一致即该行错误，不允许篡改；
/// 5. 重复 ID / 外部 ID：已存在且内容一致 → `.duplicate`（默认跳过）；内容不同 →
///    `.conflict`（需用户明确处理，默认不导入）；文件内重复同理。
///
/// 账户/分类/标签/商家是否存在、余额/退款累计/分账上限等完整业务规则由 store 的
/// `TransactionValidator` / `TransactionIntegrityAuditor` 在提交时统一校验；本导入器只做
/// CSV 结构、payload 完整性与摘要一致性校验。
public enum LedgerCSVImporter {
    /// 识别 CSV 是否为 Ledger 自家格式，供 UI 决定走 Ledger 无损导入还是通用 CSV 映射。
    public static func detectFormat(data: Data) throws -> CSVFormatDetection {
        let document: CSVDocument
        do {
            document = try CSVParser.parse(data, options: .flexible)
        } catch let error as CSVError {
            throw LedgerCSVImportError.csv(error)
        }
        return detectFormat(document: document)
    }

    public static func detectFormat(document: CSVDocument) -> CSVFormatDetection {
        guard let headers = document.headers else { return .empty }
        let headerSet = Set(headers)
        let required = Set(LedgerCSVSchema.requiredColumns)
        let versionIndex = headers.firstIndex(of: "schema_version")
        let version = document.dataRows.compactMap { row -> Int? in
            guard let versionIndex, versionIndex < row.values.count else { return nil }
            return Int(row.values[versionIndex].trimmingCharacters(in: .whitespacesAndNewlines))
        }.first ?? LedgerCSVSchema.currentSchemaVersion

        if required.isSubset(of: headerSet) {
            return .ledgerCSV(schemaVersion: version)
        }
        // Ledger 表头特征：schema_version + transaction_id 同时存在（或某行 format 声明 ledger-csv）。
        // 即使缺少部分列，也识别为 Ledger 以便报“缺失列”，不静默转通用映射。
        let hasLedgerSignature = headerSet.contains("schema_version") && headerSet.contains("transaction_id")
        if hasLedgerSignature {
            return .ledgerCSV(schemaVersion: version)
        }
        if let formatIndex = headers.firstIndex(of: "format"),
           document.dataRows.contains(where: {
               formatIndex < $0.values.count && $0.values[formatIndex] == LedgerCSVSchema.formatIdentifier
           }) {
            // 声明为 Ledger 格式但表头不完整：仍交给 LedgerCSVImporter 报缺失列。
            return .ledgerCSV(schemaVersion: version)
        }
        return .genericCSV
    }

    public static func importCSV(data: Data, options: LedgerCSVImportOptions = LedgerCSVImportOptions()) throws -> LedgerCSVImportResult {
        let document: CSVDocument
        do {
            document = try CSVParser.parse(data, options: .flexible)
        } catch let error as CSVError {
            throw LedgerCSVImportError.csv(error)
        }
        return try importCSV(document: document, options: options)
    }

    public static func importCSV(document: CSVDocument, options: LedgerCSVImportOptions = LedgerCSVImportOptions()) throws -> LedgerCSVImportResult {
        guard let headerRow = document.rows.first else {
            throw LedgerCSVImportError.emptyFile
        }
        let headers = headerRow.values
        let duplicateHeaders = document.duplicateHeaders
        guard duplicateHeaders.isEmpty else {
            throw LedgerCSVImportError.duplicateHeaderColumns(duplicateHeaders)
        }
        let dataRows = document.dataRows

        // 先判断是否为 Ledger 格式；通用 CSV 明确拒绝（引导走显式映射）。
        let headerSet = Set(headers)
        let missing = LedgerCSVSchema.requiredColumns.filter { !headerSet.contains($0) }
        if !missing.isEmpty {
            let formatIndex = headers.firstIndex(of: "format")
            let claimedFormat = formatIndex.flatMap { index in
                dataRows.compactMap { index < $0.values.count ? $0.values[index] : nil }
                    .first { !$0.isEmpty }
            }
            let hasLedgerSignature = headerSet.contains("schema_version") && headerSet.contains("transaction_id")
            if claimedFormat == LedgerCSVSchema.formatIdentifier || hasLedgerSignature {
                throw LedgerCSVImportError.missingRequiredColumns(missing)
            }
            throw LedgerCSVImportError.notLedgerCSV(foundFormat: claimedFormat)
        }

        // 文件级版本检查：任何一行声明了非当前整数版本（尤其是未知前向版本）→ 整文件拒绝。
        if let versionIndex = headers.firstIndex(of: "schema_version") {
            for row in dataRows where versionIndex < row.values.count {
                let raw = row.values[versionIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                if let version = Int(raw), version != LedgerCSVSchema.currentSchemaVersion {
                    throw LedgerCSVImportError.unsupportedSchemaVersion(
                        found: version,
                        supported: LedgerCSVSchema.currentSchemaVersion
                    )
                }
            }
        }

        let headerIndex = document.headerIndex
        var tracker = CSVImportDuplicateTracker(existing: options.existingTransactions)
        var resultRows: [LedgerCSVImportRow] = []
        resultRows.reserveCapacity(dataRows.count)

        for row in dataRows {
            resultRows.append(validateRow(
                row,
                headers: headers,
                headerIndex: headerIndex,
                options: options,
                tracker: &tracker
            ))
        }

        return LedgerCSVImportResult(
            schemaVersion: LedgerCSVSchema.currentSchemaVersion,
            headers: headers,
            rows: resultRows
        )
    }

    // MARK: - 单行校验

    private static func validateRow(
        _ row: CSVRow,
        headers: [String],
        headerIndex: [String: Int],
        options: LedgerCSVImportOptions,
        tracker: inout CSVImportDuplicateTracker
    ) -> LedgerCSVImportRow {
        let rowNumber = row.recordNumber
        let lineNumber = row.lineNumber
        let rawRow = row.values
        var issues: [CSVImportIssue] = []

        func addIssue(
            _ column: LedgerCSVColumn? = nil,
            severity: CSVImportIssueSeverity = .error,
            code: String,
            message: String
        ) {
            let name = column?.rawValue
            let columnIndex = name.flatMap { headerIndex[$0] }.map { $0 + 1 }
            issues.append(CSVImportIssue(
                rowNumber: rowNumber,
                lineNumber: lineNumber,
                column: name,
                columnIndex: columnIndex,
                severity: severity,
                code: code,
                message: message,
                rawRow: rawRow
            ))
        }

        func cell(_ column: LedgerCSVColumn) -> String {
            guard let index = headerIndex[column.rawValue], index < rawRow.count else { return "" }
            return rawRow[index]
        }

        func trimmedCell(_ column: LedgerCSVColumn) -> String {
            cell(column).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 1) 列数一致性（宽松解析后在此逐行报告）。
        guard rawRow.count == headers.count else {
            addIssue(
                code: "column_count_mismatch",
                message: "列数不一致：表头 \(headers.count) 列，本行 \(rawRow.count) 列；无法可靠映射字段，本行不导入。"
            )
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .error,
                transaction: nil, logicalID: nil, externalID: nil, issues: issues, rawRow: rawRow
            )
        }

        // 2) format / schema_version（行级）。
        let rowFormat = trimmedCell(.format)
        if rowFormat != LedgerCSVSchema.formatIdentifier {
            addIssue(
                .format, code: "format_mismatch",
                message: "本行 format 为“\(rowFormat)”，必须为“\(LedgerCSVSchema.formatIdentifier)”；非 Ledger 行不按 Ledger 格式导入。"
            )
        }
        let versionRaw = trimmedCell(.schemaVersion)
        if versionRaw.isEmpty {
            addIssue(.schemaVersion, code: "schema_version_invalid", message: "本行缺少 schema_version。")
        } else if Int(versionRaw) == nil {
            addIssue(.schemaVersion, code: "schema_version_invalid", message: "本行 schema_version“\(versionRaw)”不是整数。")
        } else if Int(versionRaw) != LedgerCSVSchema.currentSchemaVersion {
            addIssue(
                .schemaVersion, code: "schema_version_mismatch",
                message: "本行 schema_version“\(versionRaw)”与支持的版本 \(LedgerCSVSchema.currentSchemaVersion) 不一致。"
            )
        }

        // 3) transaction_id。
        let columnTransactionID = trimmedCell(.transactionID)
        let parsedTransactionID = UUID(uuidString: columnTransactionID)
        if parsedTransactionID == nil {
            addIssue(
                .transactionID, code: "invalid_transaction_id",
                message: columnTransactionID.isEmpty
                    ? "transaction_id 为空；Ledger CSV 必须以稳定交易 ID 识别记录。"
                    : "transaction_id“\(columnTransactionID)”不是合法 UUID。"
            )
        }

        // 4) payload_json（权威数据；缺失/损坏 → 错误，不降级）。
        let payloadRaw = cell(.payloadJSON)
        var parsedTransaction: TransactionAggregate?
        if payloadRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addIssue(
                .payloadJSON, code: "missing_payload_json",
                message: "payload_json 为空；Ledger CSV 必须由完整 payload 无损还原（转账/退款/分账等复杂记录不得降级为普通支出），本行不导入。请使用 Ledger 导出文件，或改用通用 CSV 显式映射。"
            )
        } else {
            do {
                let envelope = try LedgerCSVPayloadCodec.decodePayload(payloadRaw)
                if envelope.format != LedgerCSVSchema.payloadFormatIdentifier {
                    addIssue(
                        .payloadJSON, code: "unsupported_payload_format",
                        message: "payload_json 的 format 为“\(envelope.format)”，必须为“\(LedgerCSVSchema.payloadFormatIdentifier)”。"
                    )
                } else if envelope.payloadVersion > LedgerCSVSchema.currentPayloadVersion {
                    addIssue(
                        .payloadJSON, code: "unsupported_payload_version",
                        message: "payload_json 版本 \(envelope.payloadVersion) 高于当前支持的 \(LedgerCSVSchema.currentPayloadVersion)；前向版本拒绝导入，不降级。"
                    )
                } else if envelope.payloadVersion < 1 {
                    addIssue(.payloadJSON, code: "invalid_payload_version", message: "payload_json 版本 \(envelope.payloadVersion) 无效。")
                } else {
                    parsedTransaction = envelope.transaction
                }
            } catch {
                addIssue(
                    .payloadJSON, code: "invalid_payload_json",
                    message: "payload_json 无法解析为 Ledger 交易封套（JSON 损坏、字段缺失或类型不符）：\(describe(error))"
                )
            }
        }

        // 5) payload 结构完整性（不替代 store 的业务校验，只拦截无法无损重建/明显损坏的 payload）。
        var payloadStructurallyValid = parsedTransaction != nil
        if let transaction = parsedTransaction {
            let structural = structuralIssues(for: transaction)
            for item in structural {
                addIssue(.payloadJSON, code: item.code, message: item.message)
            }
            if !structural.isEmpty { payloadStructurallyValid = false }

            if let parsedTransactionID, parsedTransactionID != transaction.logicalID {
                addIssue(
                    .transactionID, code: "payload_field_mismatch",
                    message: "transaction_id 与 payload.logicalID 不一致（payload 为 \(transaction.logicalID.uuidString)）；已校验的 payload 是权威数据，简化列不能覆盖它。"
                )
            }
        }

        // 6) 以 payload 为权威核对全部摘要列。
        if let transaction = parsedTransaction, payloadStructurallyValid {
            validateSummaryColumns(
                transaction: transaction,
                cell: cell,
                addIssue: addIssue,
                options: options
            )
        }

        let payloadLogicalID = parsedTransaction?.logicalID
        let resolvedLogicalID = payloadLogicalID ?? parsedTransactionID
        let resolvedExternalID = parsedTransaction?.importExternalID

        let hasError = issues.contains { $0.severity == .error }
        guard !hasError, let transaction = parsedTransaction else {
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .error,
                transaction: nil, logicalID: resolvedLogicalID, externalID: resolvedExternalID,
                issues: issues, rawRow: rawRow
            )
        }

        // 7) 重复 ID / 外部 ID 检测。
        let duplicateStatus = tracker.classify(transaction)
        switch duplicateStatus {
        case .new:
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .valid,
                transaction: transaction, logicalID: transaction.logicalID,
                externalID: transaction.importExternalID, issues: issues, rawRow: rawRow
            )
        case .duplicateExisting(let existingID, let match):
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .duplicate,
                transaction: transaction, logicalID: transaction.logicalID,
                externalID: transaction.importExternalID, issues: issues, rawRow: rawRow
            )
            .withDuplicateNote(existingID: existingID, match: match, inFile: false)
        case .duplicateEarlierInFile(let existingID, let match):
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .duplicate,
                transaction: transaction, logicalID: transaction.logicalID,
                externalID: transaction.importExternalID, issues: issues, rawRow: rawRow
            )
            .withDuplicateNote(existingID: existingID, match: match, inFile: true)
        case .conflictExisting(let existingID, let match):
            addDuplicateConflictIssue(
                existingID: existingID, match: match, inFile: false,
                transaction: transaction, addIssue: addIssue
            )
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .conflict,
                transaction: transaction, logicalID: transaction.logicalID,
                externalID: transaction.importExternalID, issues: issues, rawRow: rawRow
            )
        case .conflictEarlierInFile(let existingID, let match):
            addDuplicateConflictIssue(
                existingID: existingID, match: match, inFile: true,
                transaction: transaction, addIssue: addIssue
            )
            return LedgerCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .conflict,
                transaction: transaction, logicalID: transaction.logicalID,
                externalID: transaction.importExternalID, issues: issues, rawRow: rawRow
            )
        }
    }

    // MARK: - Payload 结构校验

    private static func structuralIssues(for transaction: TransactionAggregate) -> [(code: String, message: String)] {
        var result: [(code: String, message: String)] = []
        let id = transaction.logicalID.uuidString

        if transaction.postings.isEmpty {
            result.append((
                "invalid_payload_structure",
                "交易 \(id) 的 payload 没有任何 postings，无法无损还原资金变动。"
            ))
        }
        let requiredDetail: String?
        switch transaction.kind {
        case .transfer: requiredDetail = transaction.transferDetails == nil ? "transferDetails" : nil
        case .refund: requiredDetail = transaction.refundDetails == nil ? "refundDetails" : nil
        case .sharedExpense: requiredDetail = transaction.sharedExpenseDetails == nil ? "sharedExpenseDetails" : nil
        case .sharedSettlement: requiredDetail = transaction.settlementDetails == nil ? "settlementDetails" : nil
        case .expense, .income, .adjustment: requiredDetail = nil
        }
        if let requiredDetail {
            result.append((
                "invalid_payload_structure",
                "交易 \(id) 类型为 \(transaction.kind.rawValue)，但 payload 缺少 \(requiredDetail)，无法无损还原；拒绝降级为普通收支。"
            ))
        }
        let currencyCodes = transaction.postings.map(\.currencyCode) + transaction.allocations.map(\.currencyCode)
        let unsupported = Set(currencyCodes.filter { CurrencyCatalog.currency(for: $0) == nil }).sorted()
        if !unsupported.isEmpty {
            result.append((
                "invalid_payload_currency",
                "交易 \(id) 的 payload 使用了不受支持的币种：\(unsupported.joined(separator: ", "))。"
            ))
        }
        if TimeZone(identifier: transaction.eventTimeZoneID) == nil {
            result.append((
                "invalid_payload_timezone",
                "交易 \(id) 的 eventTimeZoneID“\(transaction.eventTimeZoneID)”不是合法的时区标识。"
            ))
        }
        if transaction.payloadVersion < 1 || transaction.payloadVersion > LedgerCSVSchema.currentPayloadVersion {
            result.append((
                "unsupported_payload_version",
                "交易 \(id) 的 payloadVersion \(transaction.payloadVersion) 不在支持范围 1...\(LedgerCSVSchema.currentPayloadVersion)。"
            ))
        }
        return result
    }

    // MARK: - 摘要列一致性校验

    private static func validateSummaryColumns(
        transaction: TransactionAggregate,
        cell: (LedgerCSVColumn) -> String,
        addIssue: (LedgerCSVColumn?, CSVImportIssueSeverity, String, String) -> Void,
        options: LedgerCSVImportOptions
    ) {
        let expected: [String]
        do {
            expected = try LedgerCSVRowMapper.row(for: transaction, lookup: options.lookup)
        } catch {
            addIssue(
                .payloadJSON, .error, "invalid_payload_structure",
                "无法从 payload 生成一致的摘要列：\(error.localizedDescription)"
            )
            return
        }

        func expectedCell(_ column: LedgerCSVColumn) -> String {
            expected[LedgerCSVSchema.columnIndex(for: column)]
        }

        func trimmedActual(_ column: LedgerCSVColumn) -> String {
            cell(column).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func mismatch(_ column: LedgerCSVColumn, _ detail: String) {
            addIssue(
                column, .error, "payload_field_mismatch",
                "\(column.rawValue) 与 payload_json 不一致：\(detail)。已校验的 payload 是权威数据，简化字段不能篡改；本行不导入。"
            )
        }

        func compareExact(_ column: LedgerCSVColumn) {
            let actual = trimmedActual(column)
            let wanted = expectedCell(column)
            if actual != wanted { mismatch(column, "期望“\(wanted)”，实际“\(actual)”") }
        }

        func compareInt(_ column: LedgerCSVColumn, wanted: Int64, allowEmpty: Bool = false) {
            let actual = trimmedActual(column)
            if allowEmpty, actual.isEmpty, wanted == 0 { return }
            guard let value = Int64(actual) else {
                mismatch(column, "期望整数 \(wanted)，实际“\(actual)”无法解析为整数")
                return
            }
            if value != wanted { mismatch(column, "期望 \(wanted)，实际 \(value)") }
        }

        func compareUUID(_ column: LedgerCSVColumn, wanted: UUID?) {
            let actual = trimmedActual(column)
            if let wanted {
                guard let value = UUID(uuidString: actual) else {
                    mismatch(column, "期望 UUID \(wanted.uuidString)，实际“\(actual)”不是合法 UUID")
                    return
                }
                if value != wanted { mismatch(column, "期望 \(wanted.uuidString)，实际 \(value.uuidString)") }
            } else if !actual.isEmpty {
                mismatch(column, "payload 中该引用为空，实际“\(actual)”")
            }
        }

        func compareJSON<T: Decodable & Equatable>(_ column: LedgerCSVColumn, as type: T.Type, wanted: T) {
            let actual = trimmedActual(column)
            do {
                let decoded = try LedgerCSVPayloadCodec.decode(T.self, from: actual)
                if decoded != wanted { mismatch(column, "JSON 内容与 payload 不一致") }
            } catch {
                mismatch(column, "不是合法 JSON 或结构不符：\(describe(error))")
            }
        }

        func compareGuardedText(_ column: LedgerCSVColumn, wantedRaw: String) {
            let actualRaw = CSVFormulaGuard.unescape(cell(column))
            if actualRaw != wantedRaw {
                mismatch(column, "期望“\(wantedRaw)”，实际（逆转义后）“\(actualRaw)”")
            }
        }

        /// 名称快照列：仅当 lookup 能解析出当前名称时才核对；查不到时视为“当前账本无此实体”，
        /// 不拿空名称去误报旧归档文件。空单元格表示“导出时未提供名称快照（lookup 为空）”，
        /// 允许用任意 lookup 导入；非空时若 lookup 能解析则必须与当前名称一致。
        func compareName(_ column: LedgerCSVColumn, entityID: UUID?, resolvedName: String?) {
            let actualRaw = CSVFormulaGuard.unescape(cell(column))
            if actualRaw.isEmpty { return }
            if let resolvedName {
                if actualRaw != resolvedName {
                    mismatch(column, "名称与当前账本不一致（或列被篡改）：期望“\(resolvedName)”，实际“\(actualRaw)”")
                }
            } else if entityID == nil {
                mismatch(column, "payload 中没有对应引用，名称列应为空，实际“\(actualRaw)”")
            }
        }

        // 关键身份/枚举/时间列。
        compareExact(.eventTimeZoneID)
        compareExact(.kind)
        compareExact(.currencyCode)
        compareExact(.source)
        compareInt(.payloadVersion, wanted: Int64(transaction.payloadVersion))

        let occurredRaw = trimmedActual(.occurredAt)
        if let parsed = LedgerCSVDateFormatting.parseISO8601(occurredRaw) {
            let expectedMilliseconds = LedgerCSVDateFormatting.milliseconds(transaction.occurredAt)
            let actualMilliseconds = Int64((parsed.timeIntervalSince1970 * 1000).rounded())
            if actualMilliseconds != expectedMilliseconds {
                mismatch(.occurredAt, "发生时间与 payload 不一致（期望毫秒 \(expectedMilliseconds)，实际 \(actualMilliseconds)）")
            }
        } else {
            addIssue(
                .occurredAt, .error, "invalid_occurred_at",
                "occurred_at“\(occurredRaw)”不是合法的 ISO 8601 时间（必须含时区，可含毫秒），无法与 payload 核对。"
            )
        }

        // 摘要金额/账户/目标列（与 LedgerCSVRowMapper 使用同一推导）。
        do {
            let summary = try LedgerCSVRowMapper.summary(for: transaction)
            compareUUID(.accountID, wanted: summary.accountID)
            compareInt(.amountMinor, wanted: summary.amountMinor)
            let amountWanted = CurrencyCatalog.decimalString(minor: summary.amountMinor, currencyCode: summary.currencyCode)
            if trimmedActual(.amount) != amountWanted {
                mismatch(.amount, "期望规范化金额“\(amountWanted)”，实际“\(trimmedActual(.amount))”")
            }
            compareUUID(.targetAccountID, wanted: summary.targetAccountID)
            compareExact(.targetCurrencyCode)
            compareInt(.targetAmountMinor, wanted: summary.targetAmountMinor ?? 0, allowEmpty: true)
            let targetWanted: String
            if let targetMinor = summary.targetAmountMinor, let targetCurrency = summary.targetCurrencyCode {
                targetWanted = CurrencyCatalog.decimalString(minor: targetMinor, currencyCode: targetCurrency)
            } else {
                targetWanted = ""
            }
            if trimmedActual(.targetAmount) != targetWanted {
                mismatch(.targetAmount, "期望“\(targetWanted)”，实际“\(trimmedActual(.targetAmount))”")
            }
            compareUUID(.originalTransactionID, wanted: summary.originalTransactionID)

            // 名称快照列。
            if options.validatesDisplayNames {
                compareName(.accountName, entityID: summary.accountID, resolvedName: summary.accountID.flatMap { options.lookup.accountName($0) })
                compareName(.targetAccountName, entityID: summary.targetAccountID, resolvedName: summary.targetAccountID.flatMap { options.lookup.accountName($0) })
            }
        } catch {
            addIssue(
                .payloadJSON, .error, "invalid_payload_structure",
                "无法从 payload 推导摘要金额：\(error.localizedDescription)"
            )
            return
        }

        compareUUID(.merchantID, wanted: transaction.counterpartyID)
        if options.validatesDisplayNames {
            let merchantID = transaction.counterpartyID
            if let merchantID {
                if let resolved = options.lookup.counterpartyName(merchantID) {
                    compareName(.merchant, entityID: merchantID, resolvedName: resolved)
                }
            } else {
                compareName(.merchant, entityID: nil, resolvedName: nil)
            }
        }

        // 分类/标签 ID 列表。
        var uniqueCategoryIDs: [UUID] = []
        for allocation in transaction.allocations where !uniqueCategoryIDs.contains(allocation.categoryID) {
            uniqueCategoryIDs.append(allocation.categoryID)
        }
        let actualCategoryRaw = trimmedActual(.categoryIDs)
        let actualCategoryIDs: [UUID]? = actualCategoryRaw.isEmpty ? [] : {
            let parts = actualCategoryRaw.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var ids: [UUID] = []
            for part in parts {
                guard let id = UUID(uuidString: part) else { return nil }
                ids.append(id)
            }
            return ids
        }()
        if let actualCategoryIDs {
            if actualCategoryIDs != uniqueCategoryIDs {
                mismatch(.categoryIDs, "期望“\(uniqueCategoryIDs.map(\.uuidString).joined(separator: ";"))”，实际“\(actualCategoryRaw)”")
            }
        } else {
            mismatch(.categoryIDs, "“\(actualCategoryRaw)”包含非法 UUID")
        }

        var uniqueTagIDs: [UUID] = []
        for tagID in transaction.tagIDs where !uniqueTagIDs.contains(tagID) {
            uniqueTagIDs.append(tagID)
        }
        let actualTagRaw = trimmedActual(.tagsJSON)
        do {
            let actualTags = try LedgerCSVPayloadCodec.decode([UUID].self, from: actualTagRaw)
            if actualTags != transaction.tagIDs {
                mismatch(.tagsJSON, "标签 ID 列表与 payload.tagIDs 不一致")
            }
        } catch {
            mismatch(.tagsJSON, "不是合法的 UUID 数组 JSON：\(describe(error))")
        }

        compareJSON(.allocationsJSON, as: [Allocation].self, wanted: transaction.allocations)

        if options.validatesDisplayNames {
            // 名称快照为空表示导出时未提供 lookup；仅在非空且全部可解析时核对名称文本。
            let actualCategoryNames = CSVFormulaGuard.unescape(cell(.categoryNames))
            let categoryNamesResolved = uniqueCategoryIDs.allSatisfy { options.lookup.categoryName($0) != nil }
            if !actualCategoryNames.isEmpty, categoryNamesResolved {
                let wanted = uniqueCategoryIDs.compactMap { options.lookup.categoryName($0) }.joined(separator: " | ")
                compareGuardedText(.categoryNames, wantedRaw: wanted)
            }
            let actualTagNames = CSVFormulaGuard.unescape(cell(.tagNames))
            let tagNamesResolved = uniqueTagIDs.allSatisfy { options.lookup.tagName($0) != nil }
            if !actualTagNames.isEmpty, tagNamesResolved {
                let wanted = uniqueTagIDs.compactMap { options.lookup.tagName($0) }.joined(separator: " | ")
                compareGuardedText(.tagNames, wantedRaw: wanted)
            }
        }

        // 文本列（公式注入转义后必须逆转义还原，且与 payload 一致）。
        compareGuardedText(.note, wantedRaw: transaction.note ?? "")
        compareGuardedText(.occurrenceKey, wantedRaw: transaction.occurrenceKey ?? "")
        compareGuardedText(.importExternalID, wantedRaw: transaction.importExternalID ?? "")
        compareUUID(.importBatchID, wanted: transaction.importBatchID)
    }

    private static func addDuplicateConflictIssue(
        existingID: UUID,
        match: CSVImportDuplicateMatch,
        inFile: Bool,
        transaction: TransactionAggregate,
        addIssue: (LedgerCSVColumn?, CSVImportIssueSeverity, String, String) -> Void
    ) {
        switch match {
        case .logicalID:
            let source = inFile ? "本文件内更早的行" : "现有账本"
            addIssue(
                .transactionID, .conflict, "duplicate_id_content_mismatch",
                "\(source)已存在相同交易 ID \(existingID.uuidString)，但内容不同。默认不导入、不覆盖；请明确选择保留现有、覆盖或放弃该行（不静默处理）。"
            )
        case .externalID:
            let external = transaction.importExternalID ?? ""
            let source = inFile ? "本文件内更早的行" : "现有账本"
            addIssue(
                .importExternalID, .conflict, "duplicate_external_id_content_mismatch",
                "\(source)已存在相同外部交易 ID“\(external)”（交易 \(existingID.uuidString)），但内容不同。默认不导入、不覆盖；请明确选择保留现有、覆盖或放弃该行。"
            )
        }
    }

    private static func describe(_ error: Error) -> String {
        let text = String(describing: error)
        return text.count > 300 ? String(text.prefix(300)) + "…" : text
    }
}

private extension LedgerCSVImportRow {
    /// 重复行（内容一致，默认跳过）不进入错误清单；保持 issues 为空，用状态表达“已跳过”。
    func withDuplicateNote(existingID: UUID, match: CSVImportDuplicateMatch, inFile: Bool) -> LedgerCSVImportRow {
        self
    }
}
