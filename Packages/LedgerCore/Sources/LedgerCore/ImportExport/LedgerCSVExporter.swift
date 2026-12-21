import Foundation

// MARK: - Ledger CSV 格式常量

/// Ledger 自家交易 CSV 的稳定列（31 列）。列名与顺序构成格式契约：
/// - `format` 固定为 `LedgerCSVSchema.formatIdentifier`（`ledger-csv`）；
/// - `schema_version` 固定为 `LedgerCSVSchema.currentSchemaVersion`（当前为 `1`）；
/// - 逻辑一笔交易一行；复杂嵌套（分账、退款、转账两端与手续费、周期来源等）完整保存在
///   `payload_json`（`LedgerCSVPayloadEnvelope`）与 `allocations_json`/`tags_json` 中。
public enum LedgerCSVColumn: String, CaseIterable, Sendable {
    case format
    case schemaVersion = "schema_version"
    case transactionID = "transaction_id"
    case occurredAt = "occurred_at"
    case eventTimeZoneID = "event_time_zone_id"
    case kind
    case accountID = "account_id"
    case accountName = "account_name"
    case currencyCode = "currency_code"
    case amountMinor = "amount_minor"
    case amount
    case targetAccountID = "target_account_id"
    case targetAccountName = "target_account_name"
    case targetCurrencyCode = "target_currency_code"
    case targetAmountMinor = "target_amount_minor"
    case targetAmount = "target_amount"
    case categoryIDs = "category_ids"
    case categoryNames = "category_names"
    case allocationsJSON = "allocations_json"
    case tagsJSON = "tags_json"
    case tagNames = "tag_names"
    case merchantID = "merchant_id"
    case merchant
    case note
    case originalTransactionID = "original_transaction_id"
    case occurrenceKey = "occurrence_key"
    case importBatchID = "import_batch_id"
    case importExternalID = "import_external_id"
    case source
    case payloadVersion = "payload_version"
    case payloadJSON = "payload_json"
}

public enum LedgerCSVSchema {
    /// 自家格式标识（写入 `format` 列）。
    public static let formatIdentifier = "ledger-csv"
    /// `payload_json` 封套的格式标识。
    public static let payloadFormatIdentifier = "ledger-transaction"
    /// 当前 CSV 列/schema 版本；遇到更大版本必须拒绝，不尝试降级解析。
    public static let currentSchemaVersion = 1
    /// 当前 payload 封套版本。
    public static let currentPayloadVersion = 1

    public static let columns: [String] = LedgerCSVColumn.allCases.map(\.rawValue)
    public static var header: [String] { columns }
    public static let requiredColumns: [String] = columns

    /// 需要公式注入防护（导出加 `'`、自家导入逆转义）的文本列。
    /// 数值列（`amount*`、`amount_minor` 等）、UUID/枚举/JSON 结构列不经过该变换。
    public static let formulaGuardedColumns: [String] = [
        LedgerCSVColumn.accountName.rawValue,
        LedgerCSVColumn.targetAccountName.rawValue,
        LedgerCSVColumn.categoryNames.rawValue,
        LedgerCSVColumn.tagNames.rawValue,
        LedgerCSVColumn.merchant.rawValue,
        LedgerCSVColumn.note.rawValue,
        LedgerCSVColumn.occurrenceKey.rawValue,
        LedgerCSVColumn.importExternalID.rawValue
    ]

    public static let formulaGuardedColumnSet: Set<String> = Set(formulaGuardedColumns)

    public static func columnIndex(for column: LedgerCSVColumn) -> Int {
        columns.firstIndex(of: column.rawValue) ?? 0
    }
}

// MARK: - 名称 lookup（导出/校验共用）

/// 导出时把稳定 ID 解析为人类可读名称；导入校验时用于核对名称快照列。
/// 所有闭包都在找不到时返回 nil —— 不猜测、不生成名称。
public struct LedgerCSVLookup: Sendable {
    public var accountName: @Sendable (UUID) -> String?
    public var categoryName: @Sendable (UUID) -> String?
    public var tagName: @Sendable (UUID) -> String?
    public var counterpartyName: @Sendable (UUID) -> String?

    public init(
        accountName: @escaping @Sendable (UUID) -> String? = { _ in nil },
        categoryName: @escaping @Sendable (UUID) -> String? = { _ in nil },
        tagName: @escaping @Sendable (UUID) -> String? = { _ in nil },
        counterpartyName: @escaping @Sendable (UUID) -> String? = { _ in nil }
    ) {
        self.accountName = accountName
        self.categoryName = categoryName
        self.tagName = tagName
        self.counterpartyName = counterpartyName
    }

    /// 用当前账本实体构造按 ID 精确匹配的名称 lookup。
    public init(
        accounts: [Account],
        categories: [Category] = [],
        tags: [Tag] = [],
        counterparties: [Counterparty] = []
    ) {
        let accountNames = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let categoryNames = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let tagNames = Dictionary(tags.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let counterpartyNames = Dictionary(counterparties.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        self.accountName = { accountNames[$0] }
        self.categoryName = { categoryNames[$0] }
        self.tagName = { tagNames[$0] }
        self.counterpartyName = { counterpartyNames[$0] }
    }

    public static let empty = LedgerCSVLookup(
        accountName: { _ in nil },
        categoryName: { _ in nil },
        tagName: { _ in nil },
        counterpartyName: { _ in nil }
    )
}

// MARK: - 摘要列语义

/// 一行 Ledger CSV 的“业务摘要列”语义（权威数据始终在 `payload_json`）。
///
/// - `accountID` / `currencyCode` / `amountMinor`：主账户与主金额（绝对值）。
///   - 支出/收入：主账户 posting；`amountMinor` = 该 posting 绝对值（拆分时是账户总额）。
///   - 转账：源账户、源币种、源金额（`transferDetails`）；目标端写入 `target*`。
///   - 调整：主账户 posting / `adjustmentDetails.accountID`；金额 = `differenceMinor` 绝对值。
///   - 退款：主账户 posting（退款到账/冲回账户）绝对值。
///   - 分账：`totalMinor`；账户优先 `payerAccountID`，否则取主 posting 的账户（别人先付时为应付系统账户）。
///   - 分账结算：主账户 posting；金额 = `amountMinor`。
/// - `originalTransactionID`：`transaction.originalTransactionID`，否则回退退款/结算详情中的原交易 ID。
/// - 摘要列只用于人读、筛选预览与一致性校验；带符号资金变动、手续费、分账参与人、
///   退款明细等只在 `payload_json` / `allocations_json` 中，导入时以 payload 为准。
public struct LedgerCSVSummary: Equatable, Sendable {
    public var accountID: UUID?
    public var currencyCode: String
    public var amountMinor: Int64
    public var targetAccountID: UUID?
    public var targetCurrencyCode: String?
    public var targetAmountMinor: Int64?
    public var originalTransactionID: UUID?

    public init(
        accountID: UUID?,
        currencyCode: String,
        amountMinor: Int64,
        targetAccountID: UUID? = nil,
        targetCurrencyCode: String? = nil,
        targetAmountMinor: Int64? = nil,
        originalTransactionID: UUID? = nil
    ) {
        self.accountID = accountID
        self.currencyCode = currencyCode
        self.amountMinor = amountMinor
        self.targetAccountID = targetAccountID
        self.targetCurrencyCode = targetCurrencyCode
        self.targetAmountMinor = targetAmountMinor
        self.originalTransactionID = originalTransactionID
    }
}

public enum LedgerCSVExportError: Error, LocalizedError, Equatable, Sendable {
    case missingPostings(transactionID: UUID)
    case missingKindDetails(transactionID: UUID, kind: TransactionKind, detail: String)
    case unsupportedCurrency(code: String, transactionID: UUID)
    case amountOutOfRange(transactionID: UUID)
    case encodingFailed(transactionID: UUID, message: String)

    public var errorDescription: String? {
        switch self {
        case .missingPostings(let id):
            return "交易 \(id.uuidString) 没有任何 posting，无法导出。"
        case .missingKindDetails(let id, let kind, let detail):
            return "交易 \(id.uuidString)（\(kind.rawValue)）缺少 \(detail)，无法无损导出为 Ledger CSV；请先修复该交易。"
        case .unsupportedCurrency(let code, let id):
            return "交易 \(id.uuidString) 使用了不受支持的币种 \(code)，无法导出规范金额。"
        case .amountOutOfRange(let id):
            return "交易 \(id.uuidString) 的金额超出可导出范围（Int64 最小值无法取绝对值）。"
        case .encodingFailed(let id, let message):
            return "交易 \(id.uuidString) 的 JSON 字段编码失败：\(message)"
        }
    }
}

// MARK: - Payload 封套与编解码

/// `payload_json` 的版本化封套。`transaction` 是完整 `TransactionAggregate`，
/// 导入时以此重建交易，摘要列仅用于一致性校验（不能覆盖 payload）。
public struct LedgerCSVPayloadEnvelope: Codable, Equatable, Sendable {
    public var format: String
    public var payloadVersion: Int
    public var transaction: TransactionAggregate

    public init(
        transaction: TransactionAggregate,
        format: String = LedgerCSVSchema.payloadFormatIdentifier,
        payloadVersion: Int = LedgerCSVSchema.currentPayloadVersion
    ) {
        self.format = format
        self.payloadVersion = payloadVersion
        self.transaction = transaction
    }
}

/// Ledger CSV JSON 字段的唯一编码约定：
/// - 对象 key 排序、不转义斜杠、UTF-8；
/// - 日期使用 `Date` 的默认 Codable 表示（自 2001 参考日起的秒，Double 原值，`deferredToDate`）。
///   **不要**改用 `secondsSince1970` / `millisecondsSince1970`：前者在 2026 年量级的
///   Double 上会产生 1 ulp 误差，后者丢弃亚毫秒，均会让 payload 无法逐字段精确还原 `Date`。
///   人读时间见 `occurred_at` 列（ISO 8601，毫秒 + 时区）。
public enum LedgerCSVPayloadCodec {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .deferredToDate
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return decoder
    }

    public static func encodeString<T: Encodable>(_ value: T) throws -> String {
        let data = try makeEncoder().encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw LedgerCSVExportError.encodingFailed(transactionID: UUID(), message: "编码结果不是合法 UTF-8")
        }
        return string
    }

    public static func encodePayload(_ envelope: LedgerCSVPayloadEnvelope) throws -> String {
        try encodeString(envelope)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        try makeDecoder().decode(type, from: Data(string.utf8))
    }

    public static func decodePayload(_ string: String) throws -> LedgerCSVPayloadEnvelope {
        try decode(LedgerCSVPayloadEnvelope.self, from: string)
    }
}

// MARK: - 时间列格式（occurred_at）

enum LedgerCSVDateFormatting {
    /// `occurred_at` 固定格式：ISO 8601 含时区与毫秒，例如 `2026-12-21T10:30:00.000+08:00` / `...Z`。
    /// 格式化为毫秒时向零截断（`floor` 到毫秒）；payload 中的精确 `Date` 不受影响。
    static func iso8601String(from date: Date, timeZoneID: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(identifier: "UTC")!
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: truncatedToMilliseconds(date))
    }

    static func truncatedToMilliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 * 1000) / 1000)
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 * 1000))
    }

    /// 解析 ISO 8601 时间：接受带毫秒或不带毫秒、带 `Z` 或 `±HH:MM` 偏移的完整日期时间。
    /// 不接受无时区的本地时间（`occurred_at` 必须显式含时区）。
    static func parseISO8601(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }
}

// MARK: - 行映射（导出与导入校验共用）

public enum LedgerCSVRowMapper {
    /// 推导业务摘要列（规则见 `LedgerCSVSummary` 文档）。
    public static func summary(for transaction: TransactionAggregate) throws -> LedgerCSVSummary {
        let transactionID = transaction.logicalID
        guard !transaction.postings.isEmpty else {
            throw LedgerCSVExportError.missingPostings(transactionID: transactionID)
        }
        let accountPostings = transaction.postings.filter { $0.role == .account }
        let primary = accountPostings.first ?? transaction.postings[0]

        func absolute(_ value: Int64) throws -> Int64 {
            guard value != Int64.min else { throw LedgerCSVExportError.amountOutOfRange(transactionID: transactionID) }
            return value < 0 ? -value : value
        }
        func checkedCurrency(_ code: String) throws -> String {
            guard CurrencyCatalog.currency(for: code) != nil else {
                throw LedgerCSVExportError.unsupportedCurrency(code: code, transactionID: transactionID)
            }
            return code
        }

        let originalID = transaction.originalTransactionID
            ?? transaction.refundDetails?.originalTransactionID
            ?? transaction.settlementDetails?.originalTransactionID

        switch transaction.kind {
        case .expense, .income:
            return LedgerCSVSummary(
                accountID: primary.accountID,
                currencyCode: try checkedCurrency(primary.currencyCode),
                amountMinor: try absolute(primary.signedAmountMinor),
                originalTransactionID: originalID
            )
        case .transfer:
            guard let details = transaction.transferDetails else {
                throw LedgerCSVExportError.missingKindDetails(transactionID: transactionID, kind: .transfer, detail: "transferDetails")
            }
            return LedgerCSVSummary(
                accountID: details.sourceAccountID,
                currencyCode: try checkedCurrency(details.sourceCurrencyCode),
                amountMinor: try absolute(details.sourceAmountMinor),
                targetAccountID: details.targetAccountID,
                targetCurrencyCode: try checkedCurrency(details.targetCurrencyCode),
                targetAmountMinor: try absolute(details.targetAmountMinor),
                originalTransactionID: originalID
            )
        case .adjustment:
            let amount: Int64
            if let details = transaction.adjustmentDetails {
                amount = try absolute(details.differenceMinor)
            } else {
                amount = try absolute(primary.signedAmountMinor)
            }
            return LedgerCSVSummary(
                accountID: primary.accountID,
                currencyCode: try checkedCurrency(primary.currencyCode),
                amountMinor: amount,
                originalTransactionID: originalID
            )
        case .refund:
            guard transaction.refundDetails != nil else {
                throw LedgerCSVExportError.missingKindDetails(transactionID: transactionID, kind: .refund, detail: "refundDetails")
            }
            return LedgerCSVSummary(
                accountID: primary.accountID,
                currencyCode: try checkedCurrency(primary.currencyCode),
                amountMinor: try absolute(primary.signedAmountMinor),
                originalTransactionID: originalID
            )
        case .sharedExpense:
            guard let details = transaction.sharedExpenseDetails else {
                throw LedgerCSVExportError.missingKindDetails(transactionID: transactionID, kind: .sharedExpense, detail: "sharedExpenseDetails")
            }
            return LedgerCSVSummary(
                accountID: details.payerAccountID ?? primary.accountID,
                currencyCode: try checkedCurrency(details.currencyCode),
                amountMinor: try absolute(details.totalMinor),
                originalTransactionID: originalID
            )
        case .sharedSettlement:
            guard let details = transaction.settlementDetails else {
                throw LedgerCSVExportError.missingKindDetails(transactionID: transactionID, kind: .sharedSettlement, detail: "settlementDetails")
            }
            return LedgerCSVSummary(
                accountID: primary.accountID,
                currencyCode: try checkedCurrency(details.currencyCode),
                amountMinor: try absolute(details.amountMinor),
                originalTransactionID: originalID
            )
        }
    }

    /// 生成一条完整 Ledger CSV 记录（列顺序 = `LedgerCSVSchema.columns`）。
    /// 文本列经 `CSVFormulaGuard.escape`；数值/ID/JSON 列不转义。
    public static func row(for transaction: TransactionAggregate, lookup: LedgerCSVLookup = .empty) throws -> [String] {
        let summary = try summary(for: transaction)
        let transactionID = transaction.logicalID

        let allocationsJSON: String
        let tagsJSON: String
        let payloadJSON: String
        do {
            allocationsJSON = try LedgerCSVPayloadCodec.encodeString(transaction.allocations)
            tagsJSON = try LedgerCSVPayloadCodec.encodeString(transaction.tagIDs)
            payloadJSON = try LedgerCSVPayloadCodec.encodePayload(LedgerCSVPayloadEnvelope(transaction: transaction))
        } catch let error as LedgerCSVExportError {
            throw error
        } catch {
            throw LedgerCSVExportError.encodingFailed(transactionID: transactionID, message: error.localizedDescription)
        }

        // 分类/标签名称快照：按首次出现顺序去重，仅包含 lookup 能解析出的名称。
        var uniqueCategoryIDs: [UUID] = []
        for allocation in transaction.allocations where !uniqueCategoryIDs.contains(allocation.categoryID) {
            uniqueCategoryIDs.append(allocation.categoryID)
        }
        let categoryNames = uniqueCategoryIDs.compactMap { lookup.categoryName($0) }.joined(separator: " | ")

        var uniqueTagIDs: [UUID] = []
        for tagID in transaction.tagIDs where !uniqueTagIDs.contains(tagID) {
            uniqueTagIDs.append(tagID)
        }
        let tagNames = uniqueTagIDs.compactMap { lookup.tagName($0) }.joined(separator: " | ")

        let accountName = summary.accountID.flatMap { lookup.accountName($0) } ?? ""
        let targetAccountName = summary.targetAccountID.flatMap { lookup.accountName($0) } ?? ""
        let merchant = transaction.counterpartyID.flatMap { lookup.counterpartyName($0) } ?? ""

        let amountText = CurrencyCatalog.decimalString(minor: summary.amountMinor, currencyCode: summary.currencyCode)
        let targetAmountText = summary.targetAmountMinor.map {
            CurrencyCatalog.decimalString(minor: $0, currencyCode: summary.targetCurrencyCode ?? "")
        } ?? ""

        func text(_ raw: String) -> String { CSVFormulaGuard.escape(raw) }

        var values: [String] = []
        values.reserveCapacity(LedgerCSVSchema.columns.count)
        values.append(LedgerCSVSchema.formatIdentifier)
        values.append(String(LedgerCSVSchema.currentSchemaVersion))
        values.append(transactionID.uuidString)
        values.append(LedgerCSVDateFormatting.iso8601String(from: transaction.occurredAt, timeZoneID: transaction.eventTimeZoneID))
        values.append(transaction.eventTimeZoneID)
        values.append(transaction.kind.rawValue)
        values.append(summary.accountID?.uuidString ?? "")
        values.append(text(accountName))
        values.append(summary.currencyCode)
        values.append(String(summary.amountMinor))
        values.append(amountText)
        values.append(summary.targetAccountID?.uuidString ?? "")
        values.append(text(targetAccountName))
        values.append(summary.targetCurrencyCode ?? "")
        values.append(summary.targetAmountMinor.map(String.init) ?? "")
        values.append(targetAmountText)
        values.append(uniqueCategoryIDs.map(\.uuidString).joined(separator: ";"))
        values.append(text(categoryNames))
        values.append(allocationsJSON)
        values.append(tagsJSON)
        values.append(text(tagNames))
        values.append(transaction.counterpartyID?.uuidString ?? "")
        values.append(text(merchant))
        values.append(text(transaction.note ?? ""))
        values.append(summary.originalTransactionID?.uuidString ?? "")
        values.append(text(transaction.occurrenceKey ?? ""))
        values.append(transaction.importBatchID?.uuidString ?? "")
        values.append(text(transaction.importExternalID ?? ""))
        values.append(transaction.source.rawValue)
        values.append(String(transaction.payloadVersion))
        values.append(payloadJSON)
        return values
    }
}

// MARK: - 导出器

/// Ledger 自家 CSV 导出。
///
/// - 只用传入的 `transactions`（不查询数据库）：调用方负责范围/账户/币种/分类/类型筛选与排序；
///   已标记 `deletedAt != nil` 的墓碑交易会被跳过，不导出。
/// - 空结果仍导出表头（UTF-8 BOM + CRLF）。
/// - 不校验账户/分类引用是否存在于当前账本；这属于投影/`TransactionIntegrityAuditor` 的职责，
///   调用方应只传入有效交易。
public enum LedgerCSVExporter {
    /// 导出为 UTF-8 字节（带 BOM、CRLF 行结束符）。
    public static func export(transactions: [TransactionAggregate], lookup: LedgerCSVLookup = .empty) throws -> Data {
        CSVWriter.data(try exportRows(transactions: transactions, lookup: lookup))
    }

    /// 导出为字符串（首字符为 U+FEFF BOM，行结束符 CRLF）。
    public static func exportString(transactions: [TransactionAggregate], lookup: LedgerCSVLookup = .empty) throws -> String {
        CSVWriter.serialize(try exportRows(transactions: transactions, lookup: lookup))
    }

    /// 导出为二维字段数组（首行为表头）。测试/预览/其他导出格式可复用。
    public static func exportRows(transactions: [TransactionAggregate], lookup: LedgerCSVLookup = .empty) throws -> [[String]] {
        var rows: [[String]] = [LedgerCSVSchema.header]
        rows.reserveCapacity(transactions.count + 1)
        for transaction in transactions where !transaction.isDeleted {
            rows.append(try LedgerCSVRowMapper.row(for: transaction, lookup: lookup))
        }
        return rows
    }
}
