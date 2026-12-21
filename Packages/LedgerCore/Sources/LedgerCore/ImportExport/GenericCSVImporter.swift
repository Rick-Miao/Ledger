import Foundation

// MARK: - 通用 CSV 显式映射（不猜测账户/币种/方向）

public enum GenericCSVDirection: String, Codable, CaseIterable, Sendable {
    case income
    case expense

    public var categoryDirection: CategoryDirection {
        self == .income ? .income : .expense
    }

    public var transactionKind: TransactionKind {
        self == .income ? .income : .expense
    }

    public var title: String {
        self == .income ? "收入" : "支出"
    }
}

/// 通用第三方 CSV → Ledger 收入/支出的显式列映射。
///
/// - 必填：`dateColumn`、`accountColumn`、`currencyColumn`、`amountColumn`；
/// - `positiveDirection` 与 `negativeDirection` 必须显式配置（金额正/负对应收入还是支出）；
///   缺失时整份映射返回 `configurationIssues`，不会猜测方向；
/// - 其余列均可选；未映射的列被忽略；
/// - `dateFormat` 为 nil 时只接受严格 ISO 8601（`yyyy-MM-dd`、`yyyy-MM-ddTHH:mm:ss`、
///   含时区的 RFC 3339）；其他格式必须显式给出 `dateFormat`（如 `yyyy/MM/dd`）；
/// - `amountDecimalSeparator` 为 nil 时只接受 `.` 小数；显式设为 `,` 后只接受 `,` 小数。
///   不支持千分位/货币符号/科学计数法，不做任何猜测或清洗；
/// - `tagSeparator` 默认 `;`（显式字符串，不按逗号猜测）。
///
/// 通用 CSV 只正式支持收入/支出：金额正负按方向规则转成 `income`/`expense` 并取绝对值；
/// 遇到转账、退款、分账等类型或方向，报错并引导使用 Ledger CSV / JSON 备份。
public struct GenericCSVMapping: Equatable, Sendable {
    public var dateColumn: String
    public var accountColumn: String
    public var currencyColumn: String
    public var amountColumn: String
    public var typeColumn: String?
    public var categoryColumn: String?
    public var tagsColumn: String?
    public var noteColumn: String?
    public var merchantColumn: String?
    public var externalIDColumn: String?
    public var positiveDirection: GenericCSVDirection?
    public var negativeDirection: GenericCSVDirection?
    public var dateFormat: String?
    public var amountDecimalSeparator: Character?
    public var tagSeparator: String

    public init(
        dateColumn: String,
        accountColumn: String,
        currencyColumn: String,
        amountColumn: String,
        typeColumn: String? = nil,
        categoryColumn: String? = nil,
        tagsColumn: String? = nil,
        noteColumn: String? = nil,
        merchantColumn: String? = nil,
        externalIDColumn: String? = nil,
        positiveDirection: GenericCSVDirection? = nil,
        negativeDirection: GenericCSVDirection? = nil,
        dateFormat: String? = nil,
        amountDecimalSeparator: Character? = nil,
        tagSeparator: String = ";"
    ) {
        self.dateColumn = dateColumn
        self.accountColumn = accountColumn
        self.currencyColumn = currencyColumn
        self.amountColumn = amountColumn
        self.typeColumn = typeColumn
        self.categoryColumn = categoryColumn
        self.tagsColumn = tagsColumn
        self.noteColumn = noteColumn
        self.merchantColumn = merchantColumn
        self.externalIDColumn = externalIDColumn
        self.positiveDirection = positiveDirection
        self.negativeDirection = negativeDirection
        self.dateFormat = dateFormat
        self.amountDecimalSeparator = amountDecimalSeparator
        self.tagSeparator = tagSeparator
    }
}

public enum GenericCSVConfigurationIssue: Error, LocalizedError, Equatable, Sendable {
    case missingRequiredColumn(field: String)
    case unknownColumn(field: String, column: String)
    case missingDirectionRule(positiveMissing: Bool, negativeMissing: Bool)
    case invalidAmountDecimalSeparator(String)
    case invalidTagSeparator
    case invalidDateFormat(String)
    case invalidTimeZoneIdentifier(String)

    public var code: String {
        switch self {
        case .missingRequiredColumn: return "missing_required_column"
        case .unknownColumn: return "unknown_column"
        case .missingDirectionRule: return "missing_direction_rule"
        case .invalidAmountDecimalSeparator: return "invalid_amount_decimal_separator"
        case .invalidTagSeparator: return "invalid_tag_separator"
        case .invalidDateFormat: return "invalid_date_format"
        case .invalidTimeZoneIdentifier: return "invalid_time_zone_identifier"
        }
    }

    /// 出问题的映射字段（如 `positiveDirection`）；与具体列无关时为 nil。
    public var field: String? {
        switch self {
        case .missingRequiredColumn(let field), .unknownColumn(let field, _): return field
        case .missingDirectionRule: return "positiveDirection/negativeDirection"
        case .invalidAmountDecimalSeparator: return "amountDecimalSeparator"
        case .invalidTagSeparator: return "tagSeparator"
        case .invalidDateFormat: return "dateFormat"
        case .invalidTimeZoneIdentifier: return "eventTimeZoneID"
        }
    }

    public var message: String {
        switch self {
        case .missingRequiredColumn(let field):
            return "缺少必填列映射：\(field)。请显式选择对应的 CSV 列。"
        case .unknownColumn(let field, let column):
            return "\(field) 指向的列“\(column)”不在 CSV 表头中（表头：见预览）。"
        case .missingDirectionRule(let positiveMissing, let negativeMissing):
            var missing: [String] = []
            if positiveMissing { missing.append("正数金额方向（positiveDirection）") }
            if negativeMissing { missing.append("负数金额方向（negativeDirection）") }
            return "未配置金额正负到收入/支出的方向规则：缺少 \(missing.joined(separator: "、"))。Ledger 不会根据金额符号或类型列猜测方向，请显式设置后再预览。"
        case .invalidAmountDecimalSeparator(let separator):
            return "amountDecimalSeparator“\(separator)”无效：只支持“.”或“,”。"
        case .invalidTagSeparator:
            return "tagSeparator 不能为空；标签分隔符必须显式配置（默认“;”）。"
        case .invalidDateFormat(let format):
            return "dateFormat“\(format)”无效。"
        case .invalidTimeZoneIdentifier(let identifier):
            return "eventTimeZoneID“\(identifier)”不是合法的时区标识；日期解析需要显式的导入时区。"
        }
    }

    public var errorDescription: String? { message }
}

/// 通用 CSV 映射的实体解析闭包集合。所有“存在性/归属”判断都通过调用方传入的 lookup 显式完成：
/// 账户、币种、分类、标签均由闭包解析；找不到即报错（不自动创建、不猜测默认值）。
public struct GenericCSVCategoryMatch: Equatable, Sendable {
    public var id: UUID
    public var direction: CategoryDirection?

    public init(id: UUID, direction: CategoryDirection? = nil) {
        self.id = id
        self.direction = direction
    }
}

public struct GenericCSVLookup: Sendable {
    /// 账户名 → 账户 ID（找不到返回 nil；重名时也应返回 nil，不猜测）。
    public var accountID: @Sendable (String) -> UUID?
    /// 账户 ID → 账户币种（用于核对行币种；找不到返回 nil）。
    public var accountCurrencyCode: @Sendable (UUID) -> String?
    /// 账户是否已归档（归档账户不能导入普通交易）。
    public var accountIsArchived: @Sendable (UUID) -> Bool
    /// 分类名 + 交易方向 → 分类（找不到/重名返回 nil）。
    public var category: @Sendable (String, CategoryDirection) -> GenericCSVCategoryMatch?
    /// 标签名 → 标签 ID。
    public var tagID: @Sendable (String) -> UUID?
    /// 商家/联系人名 → 往来对象 ID；找不到返回 nil（草稿仍保留 merchantName，由 store 决定是否新建/关联）。
    public var counterpartyID: @Sendable (String) -> UUID?
    /// 显式币种存在性校验（默认使用 `CurrencyCatalog`）。
    public var currencyIsSupported: @Sendable (String) -> Bool

    public init(
        accountID: @escaping @Sendable (String) -> UUID? = { _ in nil },
        accountCurrencyCode: @escaping @Sendable (UUID) -> String? = { _ in nil },
        accountIsArchived: @escaping @Sendable (UUID) -> Bool = { _ in false },
        category: @escaping @Sendable (String, CategoryDirection) -> GenericCSVCategoryMatch? = { _, _ in nil },
        tagID: @escaping @Sendable (String) -> UUID? = { _ in nil },
        counterpartyID: @escaping @Sendable (String) -> UUID? = { _ in nil },
        currencyIsSupported: @escaping @Sendable (String) -> Bool = { CurrencyCatalog.currency(for: $0) != nil }
    ) {
        self.accountID = accountID
        self.accountCurrencyCode = accountCurrencyCode
        self.accountIsArchived = accountIsArchived
        self.category = category
        self.tagID = tagID
        self.counterpartyID = counterpartyID
        self.currencyIsSupported = currencyIsSupported
    }

    /// 以当前账本实体构造按“去首尾空白后的精确名称”解析的 lookup。
    /// 同名实体多于一个时返回 nil（不猜测选哪一个）；同名分类按（名称, 方向）消歧。
    public init(
        accounts: [Account],
        categories: [Category] = [],
        tags: [Tag] = [],
        counterparties: [Counterparty] = []
    ) {
        let accountsByName = Dictionary(grouping: accounts, by: { $0.name.csvTrimmed })
        let accountsByID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let categoriesByKey = Dictionary(grouping: categories, by: { $0.name.csvTrimmed + "|" + $0.direction.rawValue })
        let tagsByName = Dictionary(grouping: tags, by: { $0.name.csvTrimmed })
        let counterpartiesByName = Dictionary(grouping: counterparties, by: { $0.name.csvTrimmed })

        self.accountID = { raw in
            let key = raw.csvTrimmed
            guard let matches = accountsByName[key], matches.count == 1 else { return nil }
            return matches[0].id
        }
        self.accountCurrencyCode = { id in accountsByID[id]?.currencyCode }
        self.accountIsArchived = { id in accountsByID[id]?.isArchived ?? false }
        self.category = { raw, direction in
            let key = raw.csvTrimmed + "|" + direction.rawValue
            guard let matches = categoriesByKey[key], matches.count == 1 else { return nil }
            return GenericCSVCategoryMatch(id: matches[0].id, direction: matches[0].direction)
        }
        self.tagID = { raw in
            let key = raw.csvTrimmed
            guard let matches = tagsByName[key], matches.count == 1 else { return nil }
            return matches[0].id
        }
        self.counterpartyID = { raw in
            let key = raw.csvTrimmed
            guard let matches = counterpartiesByName[key], matches.count == 1 else { return nil }
            return matches[0].id
        }
        self.currencyIsSupported = { CurrencyCatalog.currency(for: $0) != nil }
    }

    public static let empty = GenericCSVLookup(
        accountID: { _ in nil },
        accountCurrencyCode: { _ in nil },
        accountIsArchived: { _ in false },
        category: { _, _ in nil },
        tagID: { _ in nil },
        counterpartyID: { _ in nil },
        currencyIsSupported: { CurrencyCatalog.currency(for: $0) != nil }
    )
}

// MARK: - 待导入草稿

/// 通用 CSV 解析后的待导入草稿（尚未写入，也未做 store 级业务校验）。
///
/// 通用 CSV 只产生 `income` / `expense`：账户 posting 为 `±amountMinor`（收入为正、支出为负），
/// 单一分类 allocation 为正金额；`amountMinor` 是正数绝对值。`logicalID` 在存在外部交易 ID 时
/// 由 `DeterministicID` 派生（同一外部 ID 跨次导入稳定，便于去重）；否则为新的随机 UUID，
/// 重复消费靠相似候选匹配由用户确认，不自动删除。
public struct ImportedTransactionDraft: Equatable, Sendable {
    public var logicalID: UUID
    /// 仅 `.income` 或 `.expense`。
    public var kind: TransactionKind
    public var occurredAt: Date
    public var eventTimeZoneID: String
    public var accountID: UUID
    public var currencyCode: String
    /// 正数绝对值（最小货币单位）。
    public var amountMinor: Int64
    public var categoryID: UUID
    public var tagIDs: [UUID]
    public var note: String?
    public var counterpartyID: UUID?
    /// 通用 CSV 中的商家名称原文；存在同名往来对象时 `counterpartyID` 同步解析。
    public var merchantName: String?
    public var importExternalID: String?

    public init(
        logicalID: UUID,
        kind: TransactionKind,
        occurredAt: Date,
        eventTimeZoneID: String,
        accountID: UUID,
        currencyCode: String,
        amountMinor: Int64,
        categoryID: UUID,
        tagIDs: [UUID] = [],
        note: String? = nil,
        counterpartyID: UUID? = nil,
        merchantName: String? = nil,
        importExternalID: String? = nil
    ) {
        self.logicalID = logicalID
        self.kind = kind
        self.occurredAt = occurredAt
        self.eventTimeZoneID = eventTimeZoneID
        self.accountID = accountID
        self.currencyCode = currencyCode
        self.amountMinor = amountMinor
        self.categoryID = categoryID
        self.tagIDs = tagIDs
        self.note = note
        self.counterpartyID = counterpartyID
        self.merchantName = merchantName
        self.importExternalID = importExternalID
    }

    /// 生成待 store 校验/提交的收入或支出聚合。附件、ImportBatch 关联与业务校验由 store 层负责。
    /// 仅 `kind == .income` 生成收入；其余按支出处理（导入器只产生这两种）。
    public func makeAggregate(importBatchID: UUID? = nil, createdAt: Date = Date()) -> TransactionAggregate {
        let isIncome = kind == .income
        // posting / allocation ID 由草稿 logicalID 确定性派生：同一草稿重复生成聚合时字节/内容一致，
        // 外部交易 ID 去重与重新导入才能判定“内容相同”（不用随机 ID 干扰比较）。
        let posting = Posting(
            id: DeterministicID.uuid("ledger.csv.generic.posting|\(logicalID.uuidString)"),
            accountID: accountID,
            currencyCode: currencyCode,
            signedAmountMinor: isIncome ? amountMinor : -amountMinor,
            role: .account
        )
        let allocation = Allocation(
            id: DeterministicID.uuid("ledger.csv.generic.allocation|\(logicalID.uuidString)"),
            categoryID: categoryID,
            direction: isIncome ? .income : .expense,
            currencyCode: currencyCode,
            signedAmountMinor: amountMinor
        )
        return TransactionAggregate(
            logicalID: logicalID,
            kind: kind,
            occurredAt: occurredAt,
            eventTimeZoneID: eventTimeZoneID,
            note: note,
            counterpartyID: counterpartyID,
            tagIDs: tagIDs,
            source: .importFile,
            postings: [posting],
            allocations: [allocation],
            importBatchID: importBatchID,
            importExternalID: importExternalID,
            createdAt: createdAt,
            updatedAt: createdAt
        )
    }
}

// MARK: - 通用 CSV 表（raw rows + headers）

public enum GenericCSVImportError: Error, LocalizedError, Equatable, Sendable {
    case csv(CSVError)
    case emptyFile
    case emptyHeader(columnIndex: Int)
    case duplicateHeader(name: String)

    public var errorDescription: String? {
        switch self {
        case .csv(let error):
            return error.errorDescription
        case .emptyFile:
            return "CSV 文件为空或没有表头。"
        case .emptyHeader(let columnIndex):
            return "第 \(columnIndex) 列表头为空，无法映射列。"
        case .duplicateHeader(let name):
            return "CSV 表头存在重复列名“\(name)”（去除首尾空白后）；无法确定列语义，请先修正表头。"
        }
    }
}

public struct GenericCSVRow: Equatable, Sendable {
    /// 1 起始记录序号（含表头，= 电子表格行号）。
    public var recordNumber: Int
    /// 1 起始物理行号。
    public var lineNumber: Int
    public var values: [String]

    public init(recordNumber: Int, lineNumber: Int, values: [String]) {
        self.recordNumber = recordNumber
        self.lineNumber = lineNumber
        self.values = values
    }
}

/// 通用 CSV 的原始表：表头（已去首尾空白）+ 原始行。`rows` 的列数可能少于/多于表头
/// （宽松解析），由 `GenericCSVImporter` 逐行给出 `column_count_mismatch` 错误。
public struct GenericCSVTable: Equatable, Sendable {
    public var headers: [String]
    public var rows: [GenericCSVRow]
    public var hasUTF8BOM: Bool

    public init(headers: [String], rows: [GenericCSVRow], hasUTF8BOM: Bool = false) {
        self.headers = headers
        self.rows = rows
        self.hasUTF8BOM = hasUTF8BOM
    }

    public var headerIndex: [String: Int] {
        var result: [String: Int] = [:]
        for (index, name) in headers.enumerated() where result[name] == nil {
            result[name] = index
        }
        return result
    }
}

public enum GenericCSVTableParser {
    /// 解析 UTF-8 CSV（可带 BOM）为原始表。表头去首尾空白；空表头/重复表头报错。
    /// 列数不一致不在解析阶段抛出，由导入器逐行报告。
    public static func parse(data: Data) throws -> GenericCSVTable {
        let document: CSVDocument
        do {
            document = try CSVParser.parse(data, options: .flexible)
        } catch let error as CSVError {
            throw GenericCSVImportError.csv(error)
        }
        return try parse(document: document)
    }

    public static func parse(text: String) throws -> GenericCSVTable {
        try parse(data: Data(text.utf8))
    }

    public static func parse(document: CSVDocument) throws -> GenericCSVTable {
        guard let headerRow = document.rows.first else {
            throw GenericCSVImportError.emptyFile
        }
        var headers: [String] = []
        var seen = Set<String>()
        for (index, raw) in headerRow.values.enumerated() {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw GenericCSVImportError.emptyHeader(columnIndex: index + 1) }
            guard seen.insert(name).inserted else { throw GenericCSVImportError.duplicateHeader(name: name) }
            headers.append(name)
        }
        let rows = document.dataRows.map {
            GenericCSVRow(recordNumber: $0.recordNumber, lineNumber: $0.lineNumber, values: $0.values)
        }
        return GenericCSVTable(headers: headers, rows: rows, hasUTF8BOM: document.hasUTF8BOM)
    }
}

// MARK: - 导入选项 / 结果模型

public struct GenericCSVImportOptions: Sendable {
    public var mapping: GenericCSVMapping
    /// 导入时区：用于解析不带时区的日期（`dateFormat` / `yyyy-MM-dd` / 本地时间）并写入
    /// `TransactionAggregate.eventTimeZoneID`。必须显式提供（不猜测设备/报表时区）。
    public var eventTimeZoneID: String
    /// 缺失/空分类时的默认未分类分类 ID；未提供则缺分类行报错（`missing_category`）。
    public var defaultExpenseCategoryID: UUID?
    public var defaultIncomeCategoryID: UUID?
    /// 已存在交易（含墓碑）：用于按外部交易 ID 去重（已存在且内容一致 → 跳过；内容不同 → 冲突）。
    public var existingTransactions: [TransactionAggregate]

    public init(
        mapping: GenericCSVMapping,
        eventTimeZoneID: String,
        defaultExpenseCategoryID: UUID? = nil,
        defaultIncomeCategoryID: UUID? = nil,
        existingTransactions: [TransactionAggregate] = []
    ) {
        self.mapping = mapping
        self.eventTimeZoneID = eventTimeZoneID
        self.defaultExpenseCategoryID = defaultExpenseCategoryID
        self.defaultIncomeCategoryID = defaultIncomeCategoryID
        self.existingTransactions = existingTransactions
    }
}

public struct GenericCSVImportRow: Equatable, Sendable {
    /// 1 起始记录序号（含表头，= 电子表格行号）。
    public var rowNumber: Int
    public var lineNumber: Int
    public var status: CSVImportRowStatus
    /// 已解析出的草稿（error 行为 nil；duplicate/conflict 行保留以便预览）。
    public var draft: ImportedTransactionDraft?
    public var issues: [CSVImportIssue]
    public var rawRow: [String]

    public init(
        rowNumber: Int,
        lineNumber: Int,
        status: CSVImportRowStatus,
        draft: ImportedTransactionDraft?,
        issues: [CSVImportIssue],
        rawRow: [String]
    ) {
        self.rowNumber = rowNumber
        self.lineNumber = lineNumber
        self.status = status
        self.draft = draft
        self.issues = issues
        self.rawRow = rawRow
    }

    public var rawRowCSV: String { CSVWriter.serializeRow(rawRow) }
}

public struct GenericCSVImportResult: Equatable, Sendable {
    public var headers: [String]
    public var mapping: GenericCSVMapping
    /// 非空表示映射/参数不完整，需要用户配置后才能预览（此时 `rows` 为空，不猜测任何字段）。
    public var configurationIssues: [GenericCSVConfigurationIssue]
    public var totalRows: Int
    public var rows: [GenericCSVImportRow]

    public init(
        headers: [String],
        mapping: GenericCSVMapping,
        configurationIssues: [GenericCSVConfigurationIssue],
        totalRows: Int,
        rows: [GenericCSVImportRow]
    ) {
        self.headers = headers
        self.mapping = mapping
        self.configurationIssues = configurationIssues
        self.totalRows = totalRows
        self.rows = rows
    }

    /// true：需要用户先补全映射/参数，当前不会产生任何草稿。
    public var requiresConfiguration: Bool { !configurationIssues.isEmpty }

    /// 待导入的新增草稿（仅 `status == .valid`）。重复/冲突/错误行不包含在内。
    public var drafts: [ImportedTransactionDraft] {
        rows.filter { $0.status == .valid }.compactMap(\.draft)
    }
    public var issues: [CSVImportIssue] { rows.flatMap(\.issues) }
    public var errors: [CSVImportIssue] { issues.filter { $0.severity == .error } }
    public var conflicts: [CSVImportIssue] { issues.filter { $0.severity == .conflict } }

    /// 供 store 做重复检测/ImportBatch 记录的逻辑 ID 与外部交易 ID 清单。
    public var identities: [CSVImportCandidateIdentity] {
        rows.compactMap { row in
            guard let draft = row.draft else { return nil }
            return CSVImportCandidateIdentity(rowNumber: row.rowNumber, logicalID: draft.logicalID, externalID: draft.importExternalID)
        }
    }

    /// 预览/提交计数。`imported` 由 store 在写入后传入。
    public func counts(imported: Int = 0) -> ImportCounts {
        let duplicateCount = rows.filter { $0.status == .duplicate }.count
        return ImportCounts(
            totalRows: totalRows,
            valid: rows.filter { $0.status == .valid }.count,
            conflicts: rows.filter { $0.status == .conflict }.count,
            errors: rows.filter { $0.status == .error }.count,
            imported: imported,
            skipped: duplicateCount,
            duplicates: duplicateCount
        )
    }

    public func issueReport() -> CSVImportIssueReport {
        CSVImportIssueReport(issues: issues, originalHeaders: headers)
    }
}

// MARK: - 通用 CSV 导入器

/// 通用第三方 CSV 导入（显式映射；只支持收入/支出）。
///
/// 不猜测：账户、币种、交易方向、日期格式、小数分隔符都必须由映射/lookup 显式给出。
/// 错误行不产生草稿；重复外部 ID 且内容一致默认跳过，内容不同报冲突；无外部 ID 的相似记录
/// 由 `CSVSimilarTransactionMatcher` 生成候选供用户确认（不自动删除）。
/// 附件关联、ImportBatch、最终业务校验与事务性写入由 store 层负责。
public enum GenericCSVImporter {
    /// 校验映射/参数是否完整可执行；不读取数据行。
    public static func validateConfiguration(
        mapping: GenericCSVMapping,
        headers: [String],
        eventTimeZoneID: String
    ) -> [GenericCSVConfigurationIssue] {
        var issues: [GenericCSVConfigurationIssue] = []
        let headerSet = Set(headers)

        func check(_ field: String, _ raw: String?, required: Bool) {
            let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if value.isEmpty {
                if required { issues.append(.missingRequiredColumn(field: field)) }
                return
            }
            if !headerSet.contains(value) {
                issues.append(.unknownColumn(field: field, column: value))
            }
        }

        check("dateColumn", mapping.dateColumn, required: true)
        check("accountColumn", mapping.accountColumn, required: true)
        check("currencyColumn", mapping.currencyColumn, required: true)
        check("amountColumn", mapping.amountColumn, required: true)
        check("typeColumn", mapping.typeColumn, required: false)
        check("categoryColumn", mapping.categoryColumn, required: false)
        check("tagsColumn", mapping.tagsColumn, required: false)
        check("noteColumn", mapping.noteColumn, required: false)
        check("merchantColumn", mapping.merchantColumn, required: false)
        check("externalIDColumn", mapping.externalIDColumn, required: false)

        if mapping.positiveDirection == nil || mapping.negativeDirection == nil {
            issues.append(.missingDirectionRule(
                positiveMissing: mapping.positiveDirection == nil,
                negativeMissing: mapping.negativeDirection == nil
            ))
        }
        if let separator = mapping.amountDecimalSeparator, separator != "." && separator != "," {
            issues.append(.invalidAmountDecimalSeparator(String(separator)))
        }
        if mapping.tagSeparator.isEmpty {
            issues.append(.invalidTagSeparator)
        }
        if let format = mapping.dateFormat, format.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.invalidDateFormat(format))
        }
        if TimeZone(identifier: eventTimeZoneID) == nil {
            issues.append(.invalidTimeZoneIdentifier(eventTimeZoneID))
        }
        return issues
    }

    /// 解析并校验整份通用 CSV。文件级解析错误抛出 `GenericCSVImportError`；
    /// 映射问题返回 `configurationIssues`；行级问题进入 `rows` / `issues`。
    public static func importCSV(
        data: Data,
        options: GenericCSVImportOptions,
        lookup: GenericCSVLookup
    ) throws -> GenericCSVImportResult {
        let table = try GenericCSVTableParser.parse(data: data)
        return importCSV(table: table, options: options, lookup: lookup)
    }

    public static func importCSV(
        table: GenericCSVTable,
        options: GenericCSVImportOptions,
        lookup: GenericCSVLookup
    ) -> GenericCSVImportResult {
        let mapping = options.mapping
        let configIssues = validateConfiguration(
            mapping: mapping,
            headers: table.headers,
            eventTimeZoneID: options.eventTimeZoneID
        )
        guard configIssues.isEmpty else {
            return GenericCSVImportResult(
                headers: table.headers,
                mapping: mapping,
                configurationIssues: configIssues,
                totalRows: table.rows.count,
                rows: []
            )
        }

        let headerIndex = table.headerIndex
        let timeZone = TimeZone(identifier: options.eventTimeZoneID) ?? TimeZone(identifier: "UTC")!
        let dateColumn = mapping.dateColumn.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountColumn = mapping.accountColumn.trimmingCharacters(in: .whitespacesAndNewlines)
        let currencyColumn = mapping.currencyColumn.trimmingCharacters(in: .whitespacesAndNewlines)
        let amountColumn = mapping.amountColumn.trimmingCharacters(in: .whitespacesAndNewlines)
        let typeColumn = normalizedOptionalColumn(mapping.typeColumn)
        let categoryColumn = normalizedOptionalColumn(mapping.categoryColumn)
        let tagsColumn = normalizedOptionalColumn(mapping.tagsColumn)
        let noteColumn = normalizedOptionalColumn(mapping.noteColumn)
        let merchantColumn = normalizedOptionalColumn(mapping.merchantColumn)
        let externalIDColumn = normalizedOptionalColumn(mapping.externalIDColumn)

        var tracker = CSVImportDuplicateTracker(existing: options.existingTransactions)
        var rows: [GenericCSVImportRow] = []
        rows.reserveCapacity(table.rows.count)

        for row in table.rows {
            rows.append(evaluateRow(
                row,
                headers: table.headers,
                headerIndex: headerIndex,
                dateColumn: dateColumn,
                accountColumn: accountColumn,
                currencyColumn: currencyColumn,
                amountColumn: amountColumn,
                typeColumn: typeColumn,
                categoryColumn: categoryColumn,
                tagsColumn: tagsColumn,
                noteColumn: noteColumn,
                merchantColumn: merchantColumn,
                externalIDColumn: externalIDColumn,
                options: options,
                timeZone: timeZone,
                lookup: lookup,
                tracker: &tracker
            ))
        }

        return GenericCSVImportResult(
            headers: table.headers,
            mapping: mapping,
            configurationIssues: [],
            totalRows: table.rows.count,
            rows: rows
        )
    }

    // MARK: - 单行求值

    private static func evaluateRow(
        _ row: GenericCSVRow,
        headers: [String],
        headerIndex: [String: Int],
        dateColumn: String,
        accountColumn: String,
        currencyColumn: String,
        amountColumn: String,
        typeColumn: String?,
        categoryColumn: String?,
        tagsColumn: String?,
        noteColumn: String?,
        merchantColumn: String?,
        externalIDColumn: String?,
        options: GenericCSVImportOptions,
        timeZone: TimeZone,
        lookup: GenericCSVLookup,
        tracker: inout CSVImportDuplicateTracker
    ) -> GenericCSVImportRow {
        let mapping = options.mapping
        let rowNumber = row.recordNumber
        let lineNumber = row.lineNumber
        let rawRow = row.values
        var issues: [CSVImportIssue] = []

        func addIssue(column: String?, severity: CSVImportIssueSeverity = .error, code: String, message: String) {
            let columnIndex = column.flatMap { headerIndex[$0] }.map { $0 + 1 }
            issues.append(CSVImportIssue(
                rowNumber: rowNumber,
                lineNumber: lineNumber,
                column: column,
                columnIndex: columnIndex,
                severity: severity,
                code: code,
                message: message,
                rawRow: rawRow
            ))
        }

        func value(_ column: String?) -> String {
            guard let column, let index = headerIndex[column], index < rawRow.count else { return "" }
            return rawRow[index]
        }

        func trimmedValue(_ column: String?) -> String {
            value(column).csvTrimmed
        }

        // 1) 列数一致性。
        guard rawRow.count == headers.count else {
            addIssue(
                column: nil, code: "column_count_mismatch",
                message: "列数不一致：表头 \(headers.count) 列，本行 \(rawRow.count) 列；无法可靠映射字段，本行不导入。"
            )
            return GenericCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .error,
                draft: nil, issues: issues, rawRow: rawRow
            )
        }

        // 2) 日期（显式格式或严格 ISO 8601；不猜测）。
        var occurredAt: Date?
        let dateRaw = trimmedValue(dateColumn)
        if dateRaw.isEmpty {
            addIssue(column: dateColumn, code: "missing_value", message: "日期为空。")
        } else if let parsed = parseDate(dateRaw, format: mapping.dateFormat, timeZone: timeZone) {
            occurredAt = parsed
        } else {
            let expectation = mapping.dateFormat.map { "显式格式“\($0)”" }
                ?? "严格 ISO 8601（yyyy-MM-dd、yyyy-MM-ddTHH:mm:ss 或含时区的 RFC 3339）"
            addIssue(column: dateColumn, code: "invalid_date", message: "日期“\(dateRaw)”无法按\(expectation)解析；Ledger 不会猜测日期格式，请显式配置 dateFormat。")
        }

        // 3) 账户（必须存在且未归档；不猜测、不自动创建）。
        var accountID: UUID?
        var accountCurrency: String?
        let accountRaw = trimmedValue(accountColumn)
        if accountRaw.isEmpty {
            addIssue(column: accountColumn, code: "missing_value", message: "账户为空；不会猜测默认账户。")
        } else if let resolved = lookup.accountID(accountRaw) {
            accountID = resolved
            accountCurrency = lookup.accountCurrencyCode(resolved)
            if lookup.accountIsArchived(resolved) {
                addIssue(column: accountColumn, code: "archived_account", message: "账户“\(accountRaw)”已归档，不能导入普通收支交易。")
            }
        } else {
            addIssue(column: accountColumn, code: "unknown_account", message: "账户“\(accountRaw)”不存在于当前账本（或存在重名无法确定）；不会猜测或自动创建账户。")
        }

        // 4) 币种（显式存在性校验；不猜测默认币种）。
        var currency: Currency?
        let currencyRaw = trimmedValue(currencyColumn).uppercased()
        if currencyRaw.isEmpty {
            addIssue(column: currencyColumn, code: "missing_value", message: "币种为空；不会猜测默认币种。")
        } else if lookup.currencyIsSupported(currencyRaw), let resolved = CurrencyCatalog.currency(for: currencyRaw) {
            currency = resolved
        } else {
            addIssue(column: currencyColumn, code: "unsupported_currency", message: "币种“\(currencyRaw)”不受支持或未通过币种校验；不会猜测币种。")
        }

        if accountID != nil, let currency {
            if let accountCurrency {
                if accountCurrency.uppercased() != currency.code {
                    addIssue(
                        column: currencyColumn, code: "currency_mismatch",
                        message: "行币种 \(currency.code) 与账户“\(accountRaw)”的币种 \(accountCurrency.uppercased()) 不一致。"
                    )
                }
            } else {
                addIssue(
                    column: currencyColumn, code: "account_currency_unverified",
                    message: "无法确认账户“\(accountRaw)”的币种，不能核对行币种 \(currency.code)。"
                )
            }
        }

        // 5) 金额（按显式小数分隔符与币种精度严格解析；不猜测千分位/符号）。
        var signedAmount: Int64?
        let amountRaw = value(amountColumn)
        let amountTrimmed = amountRaw.csvTrimmed
        if amountTrimmed.isEmpty {
            addIssue(column: amountColumn, code: "missing_value", message: "金额为空。")
        } else if let currency {
            do {
                let parsed = try parseAmount(amountRaw, currency: currency, separator: mapping.amountDecimalSeparator)
                if parsed == Int64.min {
                    addIssue(column: amountColumn, code: "invalid_amount", message: "金额“\(amountTrimmed)”绝对值超出可导入范围。")
                } else {
                    signedAmount = parsed
                }
            } catch let failure as GenericCSVValueFailure {
                addIssue(column: amountColumn, code: "invalid_amount", message: failure.message)
            } catch {
                addIssue(column: amountColumn, code: "invalid_amount", message: "金额“\(amountTrimmed)”无法解析：\(error.localizedDescription)")
            }
        }

        // 6) 方向：金额正负 → 显式方向规则；不根据类型列/符号猜测。
        var direction: GenericCSVDirection?
        if let signedAmount {
            if signedAmount > 0 {
                direction = mapping.positiveDirection
            } else if signedAmount < 0 {
                direction = mapping.negativeDirection
            } else {
                addIssue(column: amountColumn, code: "invalid_amount", message: "金额不能为 0。")
            }
            if direction == nil, signedAmount != 0 {
                addIssue(
                    column: amountColumn, code: "direction_rule_missing",
                    message: "未配置该金额符号对应的方向规则；Ledger 不会猜测收入/支出方向，请显式配置 positiveDirection 与 negativeDirection。"
                )
            }
        }

        // 7) 类型列（可选）：只接受与金额方向一致的收入/支出；复杂类型报错并引导。
        if let typeColumn, let direction {
            let typeRaw = trimmedValue(typeColumn)
            if !typeRaw.isEmpty {
                if let parsed = parseSimpleType(typeRaw) {
                    if parsed != direction {
                        addIssue(
                            column: typeColumn, code: "type_direction_conflict",
                            message: "类型列“\(typeRaw)”表示\(parsed.title)，但金额符号按方向规则表示\(direction.title)；不猜测以哪个为准，请修正映射或数据。"
                        )
                    }
                } else if isComplexTransactionType(typeRaw) {
                    addIssue(
                        column: typeColumn, code: "unsupported_transaction_type",
                        message: "类型“\(typeRaw)”属于转账/退款/分账/调整等复杂交易；通用 CSV 只正式支持收入/支出。请改用 Ledger 自家 CSV 或 JSON 备份导入，以免丢失关联与资金两端。"
                    )
                } else {
                    addIssue(
                        column: typeColumn, code: "invalid_type",
                        message: "无法识别类型“\(typeRaw)”；只接受 income/expense（或“收入”/“支出”），不猜测。"
                    )
                }
            }
        }

        // 8) 分类：解析（名称+方向）或使用显式默认未分类 ID；两者都没有则报错。
        var categoryID: UUID?
        if let direction {
            let expectedDirection = direction.categoryDirection
            let categoryRaw = trimmedValue(categoryColumn)
            if let categoryColumn, !categoryRaw.isEmpty {
                if let match = lookup.category(categoryRaw, expectedDirection) {
                    if let matchDirection = match.direction, matchDirection != expectedDirection {
                        addIssue(
                            column: categoryColumn, code: "category_direction_mismatch",
                            message: "分类“\(categoryRaw)”方向为\(matchDirection.title)，与交易方向\(expectedDirection.title)不一致。"
                        )
                    } else {
                        categoryID = match.id
                    }
                } else {
                    addIssue(
                        column: categoryColumn, code: "unknown_category",
                        message: "分类“\(categoryRaw)”（\(expectedDirection.title)）不存在于当前账本；不会猜测或自动创建分类。"
                    )
                }
            } else {
                let defaultID = expectedDirection == .income
                    ? options.defaultIncomeCategoryID
                    : options.defaultExpenseCategoryID
                if let defaultID {
                    categoryID = defaultID
                } else {
                    addIssue(
                        column: categoryColumn, code: "missing_category",
                        message: "该行缺少分类，且未提供默认\(expectedDirection == .income ? "收入" : "支出")未分类分类 ID；请显式传入默认未分类分类，或补齐分类列。"
                    )
                }
            }
        }

        // 9) 标签：按显式分隔符拆分并逐一解析；未知标签报错（不自动创建）。
        var tagIDs: [UUID] = []
        if let tagsColumn {
            let raw = value(tagsColumn)
            if !raw.csvTrimmed.isEmpty {
                let names = raw.components(separatedBy: mapping.tagSeparator)
                    .map(\.csvTrimmed)
                    .filter { !$0.isEmpty }
                for name in names {
                    if let id = lookup.tagID(name) {
                        if !tagIDs.contains(id) { tagIDs.append(id) }
                    } else {
                        addIssue(column: tagsColumn, code: "unknown_tag", message: "标签“\(name)”不存在于当前账本；不会猜测或自动创建标签。")
                    }
                }
            }
        }

        // 10) 备注：原样保留（不 trim、不做公式逆变换；仅 Ledger 自家格式文本列做逆转义）。
        var note: String?
        if let noteColumn {
            let raw = value(noteColumn)
            note = raw.isEmpty ? nil : raw
        }

        // 11) 商家：保留名称；存在同名往来对象时解析 ID，否则由 store 决定是否新建/关联。
        var merchantName: String?
        var counterpartyID: UUID?
        if let merchantColumn {
            let raw = trimmedValue(merchantColumn)
            if !raw.isEmpty {
                merchantName = raw
                counterpartyID = lookup.counterpartyID(raw)
            }
        }

        // 12) 外部交易 ID。
        var externalID: String?
        if let externalIDColumn {
            let raw = trimmedValue(externalIDColumn)
            if !raw.isEmpty { externalID = raw }
        }

        // 有任一错误 → 本行不产生草稿（默认拒绝非法行混入）。
        guard !issues.contains(where: { $0.severity == .error }),
              let occurredAt, let accountID, let currency, let signedAmount, let direction, let categoryID
        else {
            return GenericCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .error,
                draft: nil, issues: issues, rawRow: rawRow
            )
        }

        let logicalID: UUID
        if let externalID {
            logicalID = DeterministicID.uuid("ledger.csv.generic.externalID|\(externalID)")
        } else {
            logicalID = UUID()
        }

        let draft = ImportedTransactionDraft(
            logicalID: logicalID,
            kind: direction.transactionKind,
            occurredAt: occurredAt,
            eventTimeZoneID: options.eventTimeZoneID,
            accountID: accountID,
            currencyCode: currency.code,
            amountMinor: Int64(signedAmount.magnitude),
            categoryID: categoryID,
            tagIDs: tagIDs,
            note: note,
            counterpartyID: counterpartyID,
            merchantName: merchantName,
            importExternalID: externalID
        )

        // 13) 外部交易 ID 去重：内容一致 → 跳过；内容不同 → 冲突，不静默覆盖。
        let candidate = draft.makeAggregate()
        let duplicateStatus = tracker.classify(candidate)
        switch duplicateStatus {
        case .new:
            return GenericCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .valid,
                draft: draft, issues: issues, rawRow: rawRow
            )
        case .duplicateExisting, .duplicateEarlierInFile:
            return GenericCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .duplicate,
                draft: draft, issues: issues, rawRow: rawRow
            )
        case .conflictExisting(let existingID, let match), .conflictEarlierInFile(let existingID, let match):
            let inFile: Bool
            if case .conflictEarlierInFile = duplicateStatus { inFile = true } else { inFile = false }
            let column = externalIDColumn
            switch match {
            case .logicalID:
                addIssue(
                    column: column, severity: .conflict, code: "duplicate_id_content_mismatch",
                    message: "\(inFile ? "本文件内更早的行" : "现有账本")已存在相同逻辑交易 ID \(existingID.uuidString)，但内容不同（外部交易 ID“\(externalID ?? "")”）。默认不导入、不覆盖；请明确选择保留现有、覆盖或放弃该行。"
                )
            case .externalID:
                addIssue(
                    column: column, severity: .conflict, code: "duplicate_external_id_content_mismatch",
                    message: "\(inFile ? "本文件内更早的行" : "现有账本")已存在相同外部交易 ID“\(externalID ?? "")”（交易 \(existingID.uuidString)），但内容不同。默认不导入、不覆盖；请明确选择保留现有、覆盖或放弃该行。"
                )
            }
            return GenericCSVImportRow(
                rowNumber: rowNumber, lineNumber: lineNumber, status: .conflict,
                draft: draft, issues: issues, rawRow: rawRow
            )
        }
    }

    // MARK: - 解析辅助

    private static func normalizedOptionalColumn(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 日期解析：有 `dateFormat` 时严格按该格式（时区 = 导入时区）；否则仅严格 ISO 8601。
    static func parseDate(_ raw: String, format: String?, timeZone: TimeZone) -> Date? {
        let trimmed = raw.csvTrimmed
        guard !trimmed.isEmpty else { return nil }
        if let format, !format.isEmpty {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            formatter.isLenient = false
            guard let date = formatter.date(from: trimmed) else { return nil }
            // 防止 DateFormatter 接受多余尾随字符（某些格式下会宽松匹配前缀）。
            // 若格式自带时区标记（X/Z/z），同一时刻可能输出与输入不同的合法写法（Z 与 +00:00），
            // 此时不做字符串回写比较；无时区标记的格式用严格回写比较拦截尾随内容。
            let hasZoneToken = format.rangeOfCharacter(from: CharacterSet(charactersIn: "XZz")) != nil
            if !hasZoneToken, formatter.string(from: date) != trimmed { return nil }
            return date
        }
        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.calendar = Calendar(identifier: .gregorian)
        dateOnly.timeZone = timeZone
        dateOnly.dateFormat = "yyyy-MM-dd"
        dateOnly.isLenient = false
        if let date = dateOnly.date(from: trimmed), dateOnly.string(from: date) == trimmed { return date }

        let localDateTime = DateFormatter()
        localDateTime.locale = Locale(identifier: "en_US_POSIX")
        localDateTime.calendar = Calendar(identifier: .gregorian)
        localDateTime.timeZone = timeZone
        localDateTime.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        localDateTime.isLenient = false
        if let date = localDateTime.date(from: trimmed), localDateTime.string(from: date) == trimmed { return date }

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }

    /// 金额解析：按币种精度、显式小数分隔符严格解析十进制字符串；不猜测千分位/货币符号。
    static func parseAmount(_ raw: String, currency: Currency, separator: Character?) throws -> Int64 {
        let trimmed = raw.csvTrimmed
        guard !trimmed.isEmpty else { throw GenericCSVValueFailure(message: "金额为空。") }
        let decimalSeparator: Character = separator ?? "."
        let normalized: String
        if decimalSeparator == "," {
            if trimmed.contains(".") {
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”包含“.”；已配置小数分隔符为“,”，不支持千分位或混合分隔符（不猜测），请使用纯十进制金额。")
            }
            let commaCount = trimmed.filter { $0 == "," }.count
            if commaCount > 1 {
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”包含多个逗号；不支持千分位（不猜测），请使用纯十进制金额。")
            }
            normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        } else {
            if trimmed.contains(",") {
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”包含逗号；如“,”是小数分隔符请显式设置 amountDecimalSeparator=','，否则请去掉千分位（不猜测）。")
            }
            let dotCount = trimmed.filter { $0 == "." }.count
            if dotCount > 1 {
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”包含多个小数点；不支持千分位（不猜测），请使用规范十进制金额。")
            }
            normalized = trimmed
        }
        do {
            return try MoneyParser.parse(normalized, currencyCode: currency.code, allowNegative: true, allowZero: false)
        } catch let error as MoneyError {
            switch error {
            case .zeroNotAllowed:
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”为 0；收支金额必须大于 0。")
            case .tooManyFractionDigits(let maximum):
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”小数位数超过 \(currency.code) 支持的 \(maximum) 位；不静默舍入。")
            case .overflow:
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”超出可精确表示的范围。")
            case .negativeNotAllowed:
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”不能为负数。")
            case .emptyInput:
                throw GenericCSVValueFailure(message: "金额为空。")
            case .invalidFormat(let detail):
                throw GenericCSVValueFailure(message: "金额“\(trimmed)”格式不正确：\(detail)（只接受十进制数字，可带正负号；不支持千分位、货币符号、科学计数法）。")
            case .invalidCurrency(let code):
                throw GenericCSVValueFailure(message: "币种“\(code)”不受支持。")
            case .currencyMismatch:
                throw GenericCSVValueFailure(message: "金额币种不一致。")
            }
        }
    }

    /// 收入/支出类型词（大小写不敏感；仅这些显式词）。
    private static func parseSimpleType(_ raw: String) -> GenericCSVDirection? {
        switch raw.csvTrimmed.lowercased() {
        case "income", "收入": return .income
        case "expense", "支出": return .expense
        default: return nil
        }
    }

    /// 转账/退款/分账/结算/调整等复杂交易类型词：明确拒绝并引导使用 Ledger CSV / JSON。
    private static func isComplexTransactionType(_ raw: String) -> Bool {
        let lowered = raw.csvTrimmed.lowercased()
        let compact = lowered.filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
        let keywords = [
            "transfer", "refund", "reversal", "shared", "sharedexpense", "sharedsettlement",
            "settlement", "adjustment", "balanceadjustment", "split",
            "转账", "退款", "冲回", "分账", "结算", "调整", "校准", "报销"
        ]
        return keywords.contains { compact.contains($0) }
    }

    private static func describe(_ error: Error) -> String {
        let text = String(describing: error)
        return text.count > 300 ? String(text.prefix(300)) + "…" : text
    }
}

// MARK: - 相似候选匹配（预览用；不自动删除）

public enum CSVSimilarTransactionMatcher {
    /// 按“同一天（指定时区）+ 同账户 + 同金额 + 同类型 + 商家”返回已存在交易的逻辑 ID 候选。
    ///
    /// - 用于没有外部交易 ID 的通用 CSV 行：给用户预览可能重复的记录，由用户明确跳过或保留；
    ///   本函数不修改、不删除任何交易。
    /// - 商家比较：草稿有 `counterpartyID` 时按 ID 相等；否则若 `merchantName` 非空，按
    ///   `counterpartyName` lookup 解析出的现有商家名称做去空白、大小写/变音不敏感比较；
    ///   草稿没有任何商家信息时不按商家过滤（仍匹配日期+账户+金额+类型）。
    /// - 金额比较使用 `LedgerCSVRowMapper.summary` 的主金额（收入/支出为账户 posting 绝对值）。
    /// - 返回按 `occurredAt` 升序、再按 `logicalID.uuidString` 升序排列（稳定）。
    public static func candidates(
        for draft: ImportedTransactionDraft,
        existing: [TransactionAggregate],
        timeZoneID: String? = nil,
        counterpartyName: @escaping @Sendable (UUID) -> String? = { _ in nil }
    ) -> [UUID] {
        candidates(
            occurredAt: draft.occurredAt,
            accountID: draft.accountID,
            amountMinor: draft.amountMinor,
            kind: draft.kind,
            counterpartyID: draft.counterpartyID,
            merchantName: draft.merchantName,
            existing: existing,
            timeZoneID: timeZoneID ?? draft.eventTimeZoneID,
            counterpartyName: counterpartyName
        )
    }

    public static func candidates(
        occurredAt: Date,
        accountID: UUID,
        amountMinor: Int64,
        kind: TransactionKind,
        counterpartyID: UUID? = nil,
        merchantName: String? = nil,
        existing: [TransactionAggregate],
        timeZoneID: String,
        counterpartyName: @escaping @Sendable (UUID) -> String? = { _ in nil }
    ) -> [UUID] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(identifier: "UTC")!
        let wantedMerchant = merchantName?.csvTrimmed

        var matches: [(date: Date, id: UUID)] = []
        for transaction in existing where !transaction.isDeleted && transaction.kind == kind {
            guard calendar.isDate(transaction.occurredAt, inSameDayAs: occurredAt) else { continue }
            guard let summary = try? LedgerCSVRowMapper.summary(for: transaction) else { continue }
            guard summary.accountID == accountID, summary.amountMinor == amountMinor else { continue }
            if let counterpartyID {
                guard transaction.counterpartyID == counterpartyID else { continue }
            } else if let wantedMerchant, !wantedMerchant.isEmpty {
                guard let existingCounterpartyID = transaction.counterpartyID,
                      let existingName = counterpartyName(existingCounterpartyID)?.csvTrimmed,
                      !existingName.isEmpty,
                      existingName.compare(wantedMerchant, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                else { continue }
            }
            matches.append((transaction.occurredAt, transaction.logicalID))
        }
        var seen = Set<UUID>()
        return matches
            .sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.id.uuidString < $1.id.uuidString
            }
            .map(\.id)
            .filter { seen.insert($0).inserted }
    }
}

// MARK: - 内部辅助

private struct GenericCSVValueFailure: Error {
    let message: String
}

private extension String {
    var csvTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
