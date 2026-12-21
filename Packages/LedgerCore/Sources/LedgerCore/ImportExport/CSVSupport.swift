import Foundation

// MARK: - RFC 4180 错误

/// CSV 解析/编码的结构性错误。所有位置均为 1 起始：
/// - `record`：逻辑记录序号（含表头；被跳过的空行不计入），与电子表格的“行号”一致；
/// - `line`：物理行号（字段内换行也计入）；
/// - `field`：字段（列）序号。
public enum CSVError: Error, LocalizedError, Equatable, Sendable {
    /// 文件不是合法 UTF-8。`byteOffset` 为从文件开头起的字节偏移（0 起始）。
    case invalidUTF8(byteOffset: Int)
    /// 检测到非 UTF-8 BOM（如 UTF-16/UTF-32）。Ledger 不猜测也不自动转码。
    case unsupportedEncoding(detected: String)
    /// 引号字段到文件结束仍未闭合。
    case unterminatedQuotedField(record: Int, field: Int, line: Int)
    /// 未加引号的字段中出现双引号。
    case unexpectedQuoteInUnquotedField(record: Int, field: Int, line: Int)
    /// 闭合引号之后出现除逗号、换行、文件结束以外的内容。
    case unexpectedCharacterAfterClosingQuote(record: Int, field: Int, line: Int, character: String)
    /// 记录列数与表头（或首条记录）不一致。
    case inconsistentColumnCount(record: Int, line: Int, expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8(let byteOffset):
            return "文件不是有效的 UTF-8 编码（第 \(byteOffset) 字节处无效）。请先转换为 UTF-8（可带或不带 BOM）；Ledger 不会猜测 GBK/GB18030 等其他编码。"
        case .unsupportedEncoding(let detected):
            return "检测到 \(detected) 编码标记：CSV 仅支持 UTF-8（含/不含 BOM）。请先转换为 UTF-8，Ledger 不会自动猜测编码。"
        case .unterminatedQuotedField(let record, let field, let line):
            return "第 \(line) 行（第 \(record) 条记录）第 \(field) 列的引号字段未闭合。"
        case .unexpectedQuoteInUnquotedField(let record, let field, let line):
            return "第 \(line) 行（第 \(record) 条记录）第 \(field) 列出现未转义的引号；含引号的字段必须整体用双引号包裹，并把内部引号写成两个双引号。"
        case .unexpectedCharacterAfterClosingQuote(let record, let field, let line, let character):
            return "第 \(line) 行（第 \(record) 条记录）第 \(field) 列在闭合引号后出现非法字符“\(character)”；闭合引号后只能是逗号、换行或文件结束。"
        case .inconsistentColumnCount(let record, let line, let expected, let actual):
            return "第 \(line) 行（第 \(record) 条记录）列数不一致：期望 \(expected) 列，实际 \(actual) 列。"
        }
    }
}

// MARK: - 文档模型

/// 一条 CSV 逻辑记录（已去掉行结束符）。
public struct CSVRow: Equatable, Sendable {
    /// 字段字符串（保留原始空白、引号转义后的内容与字段内换行）。
    public var values: [String]
    /// 1 起始的记录序号，含表头；空行不计入。与电子表格行号一致。
    public var recordNumber: Int
    /// 1 起始的物理起始行号；字段内含换行时后续物理行也计入。
    public var lineNumber: Int

    public init(values: [String], recordNumber: Int, lineNumber: Int) {
        self.values = values
        self.recordNumber = recordNumber
        self.lineNumber = lineNumber
    }
}

public struct CSVDocument: Equatable, Sendable {
    public var rows: [CSVRow]
    public var hasUTF8BOM: Bool

    public init(rows: [CSVRow], hasUTF8BOM: Bool = false) {
        self.rows = rows
        self.hasUTF8BOM = hasUTF8BOM
    }

    public var headers: [String]? { rows.first?.values }
    public var dataRows: [CSVRow] { rows.count > 1 ? Array(rows.dropFirst()) : [] }

    /// 表头名 → 0 起始列索引。重复表头以首次出现为准；调用方应先用 `duplicateHeaders` 拒绝重复表头。
    public var headerIndex: [String: Int] {
        var result: [String: Int] = [:]
        for (index, name) in (headers ?? []).enumerated() where result[name] == nil {
            result[name] = index
        }
        return result
    }

    /// 重复出现的表头名（按出现顺序去重）。空表返回空数组。
    public var duplicateHeaders: [String] {
        var seen = Set<String>()
        var duplicates: [String] = []
        for name in headers ?? [] where !seen.insert(name).inserted {
            if !duplicates.contains(name) { duplicates.append(name) }
        }
        return duplicates
    }
}

// MARK: - RFC 4180 解析器

/// 严格 RFC 4180 解析器（在 RFC 基础上兼容 LF / CR 行结束符与字段内换行）。
///
/// 约定：
/// - 输入必须为 UTF-8；允许文件开头带 UTF-8 BOM（EF BB BF），解析结果不含 BOM。
/// - 不进行任何 trim：字段空白原样保留（公式注入防护由 `CSVFormulaGuard` 在导出层负责）。
/// - 完全空白的行（行结束符前没有任何字符）默认跳过，不计入记录序号，但仍推进物理行号；
///   单字段空值请写成 `""`（序列化器会自动这样处理单列空行）。
/// - 引号字段内 `""` 表示一个 `"`，`\r` / `\n` 原样保留；闭合引号后只允许逗号、换行或 EOF。
/// - 默认所有记录列数必须一致（以首条记录或 `expectedColumnCount` 为准），否则抛
///   `CSVError.inconsistentColumnCount`。导入器可用 `allowsInconsistentColumnCount` 把不一致留给
///   逐行错误清单处理。
public enum CSVParser {
    public struct Options: Equatable, Sendable {
        public var skipBlankLines: Bool
        /// 若提供，所有记录的列数都必须等于该值（通常为表头列数）。
        public var expectedColumnCount: Int?
        /// 为 true 时不校验列数一致性，由调用方逐行处理（导入器用）。
        public var allowsInconsistentColumnCount: Bool

        public init(
            skipBlankLines: Bool = true,
            expectedColumnCount: Int? = nil,
            allowsInconsistentColumnCount: Bool = false
        ) {
            self.skipBlankLines = skipBlankLines
            self.expectedColumnCount = expectedColumnCount
            self.allowsInconsistentColumnCount = allowsInconsistentColumnCount
        }

        /// 默认：跳过空行、以首条记录列数为准、列数不一致报错。
        public static let strict = Options()
        /// 宽松：不校验列数（导入器逐行给出 `column_count_mismatch`）。
        public static let flexible = Options(allowsInconsistentColumnCount: true)
    }

    /// 解析 UTF-8 字节（可带 BOM）。
    public static func parse(_ data: Data, options: Options = .strict) throws -> CSVDocument {
        let bytes = [UInt8](data)
        // 先识别非 UTF-8 BOM，给出可操作的转换提示（绝不猜测解码）。
        if bytes.count >= 4 {
            if bytes[0] == 0xFF, bytes[1] == 0xFE, bytes[2] == 0x00, bytes[3] == 0x00 {
                throw CSVError.unsupportedEncoding(detected: "UTF-32 LE (FF FE 00 00)")
            }
            if bytes[0] == 0x00, bytes[1] == 0x00, bytes[2] == 0xFE, bytes[3] == 0xFF {
                throw CSVError.unsupportedEncoding(detected: "UTF-32 BE (00 00 FE FF)")
            }
        }
        if bytes.count >= 2 {
            if bytes[0] == 0xFF, bytes[1] == 0xFE {
                throw CSVError.unsupportedEncoding(detected: "UTF-16 LE (FF FE)")
            }
            if bytes[0] == 0xFE, bytes[1] == 0xFF {
                throw CSVError.unsupportedEncoding(detected: "UTF-16 BE (FE FF)")
            }
        }
        let hasBOM = bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF
        let start = hasBOM ? 3 : 0
        let body = start < bytes.count ? Array(bytes[start...]) : []
        if let invalid = firstInvalidUTF8Offset(in: body) {
            throw CSVError.invalidUTF8(byteOffset: invalid + start)
        }
        let text = String(decoding: body, as: UTF8.self)
        return try parseCharacters(text, hasUTF8BOM: hasBOM, options: options)
    }

    /// 解析字符串（可带首字符 U+FEFF 作为 BOM）。
    public static func parse(_ text: String, options: Options = .strict) throws -> CSVDocument {
        try parse(Data(text.utf8), options: options)
    }

    /// 返回首个非法 UTF-8 序列的起始字节偏移（0 起始）；全部合法返回 nil。
    static func firstInvalidUTF8Offset(in bytes: [UInt8]) -> Int? {
        var index = 0
        let count = bytes.count
        while index < count {
            let lead = bytes[index]
            if lead < 0x80 { index += 1; continue }
            let length: Int
            let minimum: UInt32
            if lead & 0xE0 == 0xC0 {
                length = 2
                minimum = 0x80
            } else if lead & 0xF0 == 0xE0 {
                length = 3
                minimum = 0x800
            } else if lead & 0xF8 == 0xF0 {
                length = 4
                minimum = 0x10000
            } else {
                return index
            }
            guard index + length <= count else { return index }
            var scalar = UInt32(lead & (0xFF >> (length + 1)))
            for offset in 1..<length {
                let continuation = bytes[index + offset]
                guard continuation & 0xC0 == 0x80 else { return index }
                scalar = (scalar << 6) | UInt32(continuation & 0x3F)
            }
            if scalar < minimum || scalar > 0x10FFFF || (scalar >= 0xD800 && scalar <= 0xDFFF) {
                return index
            }
            index += length
        }
        return nil
    }

    private static func parseCharacters(_ text: String, hasUTF8BOM: Bool, options: Options) throws -> CSVDocument {
        // 必须按 Unicode 标量而不是 Character 迭代：Swift 把 "\r\n" 视为单个拓展字素簇，
        // 若按 Character 处理，CRLF 不会被识别为行结束符（字段内 CRLF 也无法精确保留/计数）。
        let scalars = Array(text.unicodeScalars)
        let total = scalars.count
        var rows: [CSVRow] = []
        var index = 0
        var physicalLine = 1

        func emit(_ fields: [String], startLine: Int) throws {
            let recordNumber = rows.count + 1
            let expected = options.expectedColumnCount ?? rows.first?.values.count
            if !options.allowsInconsistentColumnCount, let expected, fields.count != expected {
                throw CSVError.inconsistentColumnCount(
                    record: recordNumber,
                    line: startLine,
                    expected: expected,
                    actual: fields.count
                )
            }
            rows.append(CSVRow(values: fields, recordNumber: recordNumber, lineNumber: startLine))
        }

        while index < total {
            let recordStartLine = physicalLine
            var fields: [String] = []
            var fieldView = String.UnicodeScalarView()
            var inQuotes = false
            var wasQuoted = false
            var recordHasContent = false
            var recordEnded = false

            while index < total, !recordEnded {
                let scalar = scalars[index]

                if inQuotes {
                    if scalar == "\"" {
                        if index + 1 < total, scalars[index + 1] == "\"" {
                            fieldView.append("\"")
                            index += 2
                        } else {
                            inQuotes = false
                            index += 1
                        }
                    } else {
                        if scalar == "\n" {
                            physicalLine += 1
                        } else if scalar == "\r", index + 1 >= total || scalars[index + 1] != "\n" {
                            physicalLine += 1
                        }
                        fieldView.append(scalar)
                        index += 1
                    }
                    continue
                }

                if scalar == "\"" {
                    if fieldView.isEmpty, !wasQuoted {
                        inQuotes = true
                        wasQuoted = true
                        recordHasContent = true
                        index += 1
                    } else {
                        throw CSVError.unexpectedQuoteInUnquotedField(
                            record: rows.count + 1,
                            field: fields.count + 1,
                            line: physicalLine
                        )
                    }
                    continue
                }

                if scalar == "," {
                    fields.append(String(fieldView))
                    fieldView = String.UnicodeScalarView()
                    wasQuoted = false
                    recordHasContent = true
                    index += 1
                    continue
                }

                if scalar == "\r" || scalar == "\n" {
                    if scalar == "\r", index + 1 < total, scalars[index + 1] == "\n" {
                        index += 2
                    } else {
                        index += 1
                    }
                    physicalLine += 1
                    recordEnded = true
                    continue
                }

                if wasQuoted {
                    throw CSVError.unexpectedCharacterAfterClosingQuote(
                        record: rows.count + 1,
                        field: fields.count + 1,
                        line: physicalLine,
                        character: String(Character(scalar))
                    )
                }

                fieldView.append(scalar)
                recordHasContent = true
                index += 1
            }

            if inQuotes {
                throw CSVError.unterminatedQuotedField(
                    record: rows.count + 1,
                    field: fields.count + 1,
                    line: recordStartLine
                )
            }

            if recordHasContent {
                fields.append(String(fieldView))
                try emit(fields, startLine: recordStartLine)
            } else if recordEnded, !options.skipBlankLines {
                // 保留空行为单列空记录；多列表头下会触发列数不一致错误（调用方需显式选择该行为）。
                try emit([""], startLine: recordStartLine)
            }
            // 纯空行（skipBlankLines）或 EOF 处无内容：跳过。
        }

        return CSVDocument(rows: rows, hasUTF8BOM: hasUTF8BOM)
    }
}

// MARK: - RFC 4180 序列化器

/// 规范 CSV 序列化：
/// - 默认输出 UTF-8 BOM（EF BB BF）+ CRLF 行结束符；
/// - 字段含逗号、双引号、CR、LF，或首尾为空白，或为“单列行中的空字段”时加双引号；
/// - 内部双引号写为两个双引号；字段内 CR/LF 原样保留（不规范化），以支持精确往返。
public enum CSVWriter {
    public struct Options: Equatable, Sendable {
        public var includeUTF8BOM: Bool
        public var lineEnding: String

        public init(includeUTF8BOM: Bool = true, lineEnding: String = "\r\n") {
            self.includeUTF8BOM = includeUTF8BOM
            self.lineEnding = lineEnding
        }

        /// 规范输出：UTF-8 BOM + CRLF。
        public static let canonical = Options()
    }

    /// 转义单个字段。`isOnlyField` 为 true 时，空字段写成 `""`，避免被解析器当作空行跳过。
    public static func escapeField(_ field: String, isOnlyField: Bool = false) -> String {
        let scalars = field.unicodeScalars
        // 注意：String.contains("\r") 按 Character 比较，而 "\r\n" 是单个字素簇；
        // 因此 CR/LF 检测必须基于 Unicode 标量。
        let containsLineBreak = scalars.contains { $0 == "\r" || $0 == "\n" }
        let needsQuote: Bool
        if field.isEmpty {
            needsQuote = isOnlyField
        } else if scalars.contains(",") || scalars.contains("\"") || containsLineBreak {
            needsQuote = true
        } else if let first = field.first, first.isWhitespace, first != " " {
            // 制表符等非空格空白开头时也加引号，避免外部工具折叠。
            needsQuote = true
        } else if field.first == " " || field.last == " " || field.first == "\t" || field.last == "\t" {
            needsQuote = true
        } else {
            needsQuote = false
        }
        guard needsQuote else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// 序列化一条记录（不含行结束符，不含 BOM）。用于错误清单中的 `raw_row_csv`。
    public static func serializeRow(_ fields: [String]) -> String {
        let onlyField = fields.count == 1
        return fields.map { escapeField($0, isOnlyField: onlyField) }.joined(separator: ",")
    }

    /// 序列化整个文档为字符串（默认带 BOM 字符 U+FEFF，每条记录以 CRLF 结束）。
    public static func serialize(_ rows: [[String]], options: Options = .canonical) -> String {
        var result = options.includeUTF8BOM ? "\u{FEFF}" : ""
        for row in rows {
            result += serializeRow(row)
            result += options.lineEnding
        }
        return result
    }

    /// 序列化整个文档为 UTF-8 字节（默认以 EF BB BF 开头）。
    public static func data(_ rows: [[String]], options: Options = .canonical) -> Data {
        let string = serialize(rows, options: options)
        if options.includeUTF8BOM {
            // 直接用字节拼 BOM，避免依赖 U+FEFF 在字符串中的编码行为。
            let body = String(string.dropFirst())
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(Data(body.utf8))
            return data
        }
        return Data(string.utf8)
    }
}

// MARK: - 公式注入防护（Ledger 自家格式）

/// 文本列公式注入防护。
///
/// 危险前导字符：`= + - @`、制表符、CR、LF（与 Excel/Numbers 将单元格识别为公式的字符集一致）。
/// 导出时，若文本“去掉开头连续的若干单引号后”的首字符为危险字符，则在最前面加一个 `'`。
/// 例如：
/// - `=SUM(A1)` → `'=SUM(A1)`
/// - `'=SUM(A1)`（用户原文以单引号开头）→ `''=SUM(A1)`
/// - `''=SUM(A1)` → `'''=SUM(A1)`
/// - `'普通文本`、`''` → 不变（去掉所有前导单引号后不是危险字符）。
///
/// 自家导入时执行可逆的逆操作：仅当字符串以 `'` 开头，且去掉**所有**前导 `'` 后紧跟危险字符时，
/// 去掉最前面的一个 `'`。这样：
/// - 导出 → 导入对所有文本（包括本身以 `'` 开头、以 `'=` 开头的文本）都是精确恒等；
/// - 用户真实的前导单引号（如 `'普通文本`）不会被误删；
/// - 只有 Ledger 自家格式（根据 `format` + `schema_version` 识别）的文本列才调用 `unescape`，
///   通用第三方 CSV 与 JSON/备份不经过此变换。
public enum CSVFormulaGuard {
    public static let escapePrefix: Character = "'"
    /// 危险前导字符（文档用）。实际判定基于 Unicode 标量，避免 CRLF 被当作单个 Character 漏判。
    public static let dangerousLeadingCharacters: Set<Character> = ["=", "+", "-", "@", "\t", "\r", "\n"]
    static let dangerousLeadingScalars: Set<Unicode.Scalar> = ["=", "+", "-", "@", "\t", "\r", "\n"]

    /// 文本原始首字符是否为危险字符（未经过导出转义）。按 Unicode 标量判断，
    /// 因此以 CRLF 开头的文本也会被识别为以 CR 开头。
    public static func hasDangerousLeadingCharacter(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        return dangerousLeadingScalars.contains(first)
    }

    /// 文本是否需要加 `'` 前缀（考虑开头连续单引号的歧义消解）。
    public static func needsEscaping(_ text: String) -> Bool {
        var rest = text.unicodeScalars[...]
        while rest.first == "'" { rest = rest.dropFirst() }
        guard let first = rest.first else { return false }
        return dangerousLeadingScalars.contains(first)
    }

    /// 导出时调用：需要时加一个 `'` 前缀。
    public static func escape(_ text: String) -> String {
        needsEscaping(text) ? String(escapePrefix) + text : text
    }

    /// 仅用于 Ledger 自家 CSV 文本列：逆转 `escape`。其他来源（通用 CSV、用户手填）不要调用。
    public static func unescape(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.first == "'" else { return text }
        var rest = scalars.dropFirst()
        while rest.first == "'" { rest = rest.dropFirst() }
        guard let first = rest.first, dangerousLeadingScalars.contains(first) else { return text }
        return String(scalars.dropFirst())
    }
}

// MARK: - 导入结果 / 错误清单模型（Ledger 与通用 CSV 共用）

public enum CSVImportIssueSeverity: String, Codable, Sendable {
    /// 校验失败，该行不会导入。
    case error
    /// 冲突（如同一 ID 内容不同），需要用户明确选择，默认不导入。
    case conflict
    case warning
}

/// 单行导入状态。
public enum CSVImportRowStatus: String, Codable, Sendable {
    /// 可导入（预览结果为新增）。
    case valid
    /// 已存在相同 ID/外部 ID 且内容一致，默认跳过（不重复入账）。
    case duplicate
    /// 相同 ID/外部 ID 但内容不同，需要用户明确处理，默认不导入。
    case conflict
    /// 校验失败，不导入。
    case error
}

/// 供 store / 预览做重复检测的候选身份。`logicalID` 为交易稳定 ID，`externalID` 为通用 CSV 外部交易 ID。
public struct CSVImportCandidateIdentity: Equatable, Sendable {
    public var rowNumber: Int
    public var logicalID: UUID?
    public var externalID: String?

    public init(rowNumber: Int, logicalID: UUID?, externalID: String?) {
        self.rowNumber = rowNumber
        self.logicalID = logicalID
        self.externalID = externalID
    }
}

/// 错误清单条目：行号、字段、原因与原始行。
///
/// - `rowNumber`：1 起始记录序号（含表头，与电子表格行号一致）；
/// - `lineNumber`：1 起始物理行号（字段内换行导致两者可能不同）；
/// - `column` / `columnIndex`：出错的表头名与 1 起始列号（整行错误时为 nil）；
/// - `rawRow`：原始字段值，可再次序列化为 CSV；
/// - `rawRowCSV`：原始行的规范 CSV 文本（无 BOM、无行结束符）。
public struct CSVImportIssue: Equatable, Sendable {
    public var rowNumber: Int
    public var lineNumber: Int?
    public var column: String?
    public var columnIndex: Int?
    public var severity: CSVImportIssueSeverity
    public var code: String
    public var message: String
    public var rawRow: [String]

    public init(
        rowNumber: Int,
        lineNumber: Int?,
        column: String? = nil,
        columnIndex: Int? = nil,
        severity: CSVImportIssueSeverity = .error,
        code: String,
        message: String,
        rawRow: [String]
    ) {
        self.rowNumber = rowNumber
        self.lineNumber = lineNumber
        self.column = column
        self.columnIndex = columnIndex
        self.severity = severity
        self.code = code
        self.message = message
        self.rawRow = rawRow
    }

    /// 原始行的规范 CSV 文本（单条记录、无行结束符），可直接再解析。
    public var rawRowCSV: String { CSVWriter.serializeRow(rawRow) }
}

/// 可下载/可重导出的错误清单。默认导出 UTF-8 BOM + CRLF 的 CSV：
/// `row_number, physical_line, column_index, field, severity, code, reason, raw_row_csv`。
///
/// - 所有文本单元格同样经过 `CSVFormulaGuard` 转义，避免错误清单本身在电子表格中触发公式；
///   `raw_row_csv` 因此是“导出转义后的原始行文本”，需要原始字段请用 `issue.rawRow`。
/// - `rejectedRowsCSV()` 以原始表头 + 被拒绝/冲突的原始行重新生成可修正后再次导入的 CSV。
public struct CSVImportIssueReport: Equatable, Sendable {
    public static let reportColumns: [String] = [
        "row_number", "physical_line", "column_index", "field", "severity", "code", "reason", "raw_row_csv"
    ]

    public var issues: [CSVImportIssue]
    /// 原始文件表头；用于 `rejectedRowsCSV()`。
    public var originalHeaders: [String]

    public init(issues: [CSVImportIssue], originalHeaders: [String] = []) {
        self.issues = issues
        self.originalHeaders = originalHeaders
    }

    /// 错误清单导出内容：首行为 `reportColumns`，其后每个 issue 一行。
    public var exportRows: [[String]] {
        var rows: [[String]] = [Self.reportColumns]
        for issue in issues {
            rows.append([
                String(issue.rowNumber),
                issue.lineNumber.map(String.init) ?? "",
                issue.columnIndex.map(String.init) ?? "",
                issue.column.flatMap { $0.isEmpty ? nil : $0 } ?? "",
                issue.severity.rawValue,
                issue.code,
                issue.message,
                issue.rawRowCSV
            ].map { CSVFormulaGuard.escape($0) })
        }
        return rows
    }

    /// 错误清单 CSV（UTF-8 BOM + CRLF）。
    public func csvData() -> Data {
        CSVWriter.data(exportRows)
    }

    public func csvString() -> String {
        CSVWriter.serialize(exportRows)
    }

    /// 把校验失败/冲突的原始行连同原表头重新导出为可修正后再次导入的 CSV（BOM + CRLF）。
    /// 同一行只输出一次。原始表头为空时返回 nil。
    public func rejectedRowsCSV() -> Data? {
        guard !originalHeaders.isEmpty else { return nil }
        var seen = Set<Int>()
        var rows: [[String]] = [originalHeaders]
        for issue in issues where issue.severity == .error || issue.severity == .conflict {
            if seen.insert(issue.rowNumber).inserted {
                rows.append(issue.rawRow)
            }
        }
        return CSVWriter.data(rows)
    }
}
