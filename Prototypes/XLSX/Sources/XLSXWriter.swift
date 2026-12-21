//  XLSXWriter.swift
//  Ledger — dependency-free XLSX (OOXML SpreadsheetML) writer.
//
//  Self-contained: Foundation only. No third-party code, no ZIP library, no deflate.
//  Intended integration target:
//      Packages/LedgerCore/Sources/LedgerCore/Export/XLSXWriter.swift
//
//  Properties guaranteed by this file
//  -----------------------------------
//  * .xlsx is a real ZIP archive: local file headers + central directory + EOCD,
//    CRC-32 per entry, UTF-8 entry names (general purpose flag bit 11), STORE only.
//  * Real SpreadsheetML 2006 parts: [Content_Types].xml, _rels/.rels, workbook,
//    workbook rels, styles, one worksheet per sheet, docProps/core.xml, docProps/app.xml.
//  * Text cells are inline strings (`t="inlineStr"`), never formulas and never shared
//    strings. No `<f>` element is ever emitted, so text beginning with = + - @ or a
//    tab is stored as literal text without mutating the user's content.
//  * Numeric cells are integers only and must satisfy |n| <= 2^53 - 1. A value that
//    does not fit is rejected with XLSXError.integerOutOfSafeRange; callers must
//    send such amounts through an exact text column instead (see LedgerXLSXExporter).
//  * XML 1.0 control characters that cannot be represented are replaced with U+FFFD;
//    CRLF/CR are normalised to LF. Literal `_xHHHH_` sequences in cell text are
//    escaped as `_x005F_xHHHH_` per the OOXML ST_Xstring rules so Excel displays the
//    literal text instead of decoding it as a control character.
//  * Six fixed visual styles (see XLSXCellStyle): body, header, integer,
//    signedInteger, count, warning.
//
//  Deliberately out of scope: deflate compression, shared strings, formulas, dates as
//  numeric serials, merged cells, charts, images, rich text, encryption, ZIP64.
//  These are documented in Docs/research/XLSX_NOTES.md.

import Foundation

// MARK: - Public document model

/// Package-level metadata written to docProps/core.xml and docProps/app.xml.
public struct XLSXDocumentProperties: Sendable, Equatable {
    /// Workbook title (docProps/core.xml `dc:title`).
    public var title: String
    /// Scope/filter summary (docProps/core.xml `dc:subject`).
    public var subject: String
    /// Longer description or sensitive-data notice (`dc:description`).
    public var description: String
    /// Author (`dc:creator`, `cp:lastModifiedBy`).
    public var creator: String
    /// Keywords (`cp:keywords`).
    public var keywords: String
    /// Creation/modification timestamp and the ZIP "last modified" timestamp.
    public var createdAt: Date

    public init(
        title: String = "",
        subject: String = "",
        description: String = "",
        creator: String = "Ledger",
        keywords: String = "",
        createdAt: Date = Date()
    ) {
        self.title = title
        self.subject = subject
        self.description = description
        self.creator = creator
        self.keywords = keywords
        self.createdAt = createdAt
    }
}

/// Fixed style palette. Raw values are the `cellXfs` indices in xl/styles.xml.
///
/// To add a style: append a case here, append a matching `<xf>` to `stylesXML`,
/// and bump the `count` attribute. Keeping the palette fixed keeps Excel/Numbers
/// compatibility review small and reproducible.
public enum XLSXCellStyle: Int, Sendable, CaseIterable {
    /// Default text cell: Calibri 11, wrap text, top aligned, thin grey border.
    case body = 0
    /// Header row: bold white on dark teal, centred, wrapped, thin border.
    case header = 1
    /// Non-negative integer: number format `#,##0`.
    case integer = 2
    /// Signed integer: number format `#,##0;[Red]-#,##0`.
    case signedInteger = 3
    /// Small non-negative count: number format `0`.
    case count = 4
    /// Amber warning cell for "numeric column intentionally left blank" notices.
    case warning = 5
}

/// One worksheet cell. Blank cells are emitted with their style so borders stay intact.
public struct XLSXCell: Sendable, Equatable {
    public enum Value: Sendable, Equatable {
        case blank
        case text(String)
        case integer(Int64)
    }

    public var value: Value
    /// `nil` picks the style implied by the value: `.body` for text/blank, `.integer` for integers.
    public var style: XLSXCellStyle?

    public init(value: Value, style: XLSXCellStyle? = nil) {
        self.value = value
        self.style = style
    }

    public static func text(_ text: String, style: XLSXCellStyle? = nil) -> XLSXCell {
        XLSXCell(value: .text(text), style: style)
    }

    public static func integer(_ value: Int64, style: XLSXCellStyle? = nil) -> XLSXCell {
        XLSXCell(value: .integer(value), style: style)
    }

    public static func blank(style: XLSXCellStyle? = nil) -> XLSXCell {
        XLSXCell(value: .blank, style: style)
    }

    /// Blank, default (body) style.
    public static let empty = XLSXCell(value: .blank)
}

/// A column definition: header title + width in Excel character units.
public struct XLSXColumn: Sendable, Equatable {
    public var title: String
    public var width: Double

    public init(_ title: String, width: Double = 16) {
        self.title = title
        self.width = width
    }
}

/// One worksheet: header row is generated from `columns`, followed by `rows`.
public struct XLSXSheet: Sendable, Equatable {
    public var name: String
    public var columns: [XLSXColumn]
    public var rows: [[XLSXCell]]
    /// Freeze the header row (row 1) with a frozen pane. Default true.
    public var freezeHeader: Bool
    /// Emit an AutoFilter over the table when the sheet has at least one data row. Default true.
    public var autoFilter: Bool

    public init(
        name: String,
        columns: [XLSXColumn],
        rows: [[XLSXCell]] = [],
        freezeHeader: Bool = true,
        autoFilter: Bool = true
    ) {
        self.name = name
        self.columns = columns
        self.rows = rows
        self.freezeHeader = freezeHeader
        self.autoFilter = autoFilter
    }
}

/// A complete workbook: metadata plus sheets in tab order.
public struct XLSXWorkbook: Sendable, Equatable {
    public var properties: XLSXDocumentProperties
    public var sheets: [XLSXSheet]

    public init(
        properties: XLSXDocumentProperties = XLSXDocumentProperties(),
        sheets: [XLSXSheet]
    ) {
        self.properties = properties
        self.sheets = sheets
    }
}

/// Every failure the writer can report. All are thrown before any bytes are returned,
/// so a failed call never yields a partially written archive.
public enum XLSXError: Error, Equatable, CustomStringConvertible, Sendable {
    case noSheets
    case noColumns(sheet: String)
    case tooManySheets(count: Int)
    case invalidSheetName(name: String, reason: String)
    case duplicateSheetName(name: String)
    case tooManyRows(sheet: String, dataRowCount: Int)
    case tooManyColumns(sheet: String, count: Int)
    case rowColumnMismatch(sheet: String, row: Int, expected: Int, actual: Int)
    case textTooLong(sheet: String, row: Int, column: Int, length: Int)
    case integerOutOfSafeRange(sheet: String, row: Int, column: Int, value: Int64)
    case invalidColumnWidth(sheet: String, column: Int, width: Double)
    case archiveTooLarge(reason: String)

    public var description: String {
        switch self {
        case .noSheets:
            return "XLSX workbook must contain at least one sheet."
        case .noColumns(let sheet):
            return "Sheet '\(sheet)' must contain at least one column."
        case .tooManySheets(let count):
            return "XLSX workbook has \(count) sheets; at most \(XLSXWriter.maxSheetCount) are supported."
        case .invalidSheetName(let name, let reason):
            return "Invalid sheet name '\(name)': \(reason)"
        case .duplicateSheetName(let name):
            return "Duplicate sheet name '\(name)' (Excel compares sheet names case-insensitively)."
        case .tooManyRows(let sheet, let dataRowCount):
            return "Sheet '\(sheet)' has \(dataRowCount) data rows; at most \(XLSXWriter.maxRowsPerSheet - 1) fit in one Excel worksheet."
        case .tooManyColumns(let sheet, let count):
            return "Sheet '\(sheet)' has \(count) columns; at most \(XLSXWriter.maxColumnsPerSheet) fit in one Excel worksheet."
        case .rowColumnMismatch(let sheet, let row, let expected, let actual):
            return "Sheet '\(sheet)' row \(row) has \(actual) cells but the sheet defines \(expected) columns."
        case .textTooLong(let sheet, let row, let column, let length):
            return "Sheet '\(sheet)' \(XLSXWriter.columnName(column - 1))\(row) text is \(length) UTF-16 units; Excel allows at most \(XLSXWriter.maxCellTextLength) per cell."
        case .integerOutOfSafeRange(let sheet, let row, let column, let value):
            return "Sheet '\(sheet)' \(XLSXWriter.columnName(column - 1))\(row) numeric value \(value) exceeds Excel's safe integer range ±\(XLSXWriter.safeIntegerLimit); write an exact text column instead."
        case .invalidColumnWidth(let sheet, let column, let width):
            return "Sheet '\(sheet)' column \(column) has invalid width \(width); expected a finite value in 1...255."
        case .archiveTooLarge(let reason):
            return "XLSX archive exceeds a ZIP32 limit: \(reason)"
        }
    }
}

// MARK: - Writer

/// Pure-Swift, dependency-free XLSX writer.
///
/// ```swift
/// let workbook = XLSXWorkbook(
///     properties: .init(title: "示例", createdAt: Date()),
///     sheets: [XLSXSheet(name: "明细", columns: [XLSXColumn("名称", width: 24)], rows: [[.text("中文")]])]
/// )
/// let data = try XLSXWriter.write(workbook)
/// try data.write(to: url, options: .atomic)
/// ```
public enum XLSXWriter {
    /// Largest integer that Excel can store without losing unit precision (2^53 - 1).
    public static let safeIntegerLimit: Int64 = 9_007_199_254_740_991
    public static let maxSheetNameLength = 31
    public static let maxRowsPerSheet = 1_048_576
    public static let maxColumnsPerSheet = 16_384
    public static let maxCellTextLength = 32_767
    /// Conservative cap so the archive stays under ZIP32's 65,535-entry limit.
    public static let maxSheetCount = 65_000

    /// Serialises the workbook to a complete .xlsx archive.
    /// - Throws: `XLSXError` for invalid sheet names, unsafe numeric cells, oversized text, etc.
    public static func write(_ workbook: XLSXWorkbook) throws -> Data {
        try validate(workbook)

        let properties = workbook.properties
        let createdAt = properties.createdAt
        let isoCreatedAt = iso8601UTC(createdAt)

        var parts: [(name: String, xml: String)] = []
        parts.append(("[Content_Types].xml", contentTypesXML(sheetCount: workbook.sheets.count)))
        parts.append(("_rels/.rels", rootRelsXML()))
        parts.append(("docProps/core.xml", coreXML(properties, isoCreatedAt: isoCreatedAt)))
        parts.append(("docProps/app.xml", appXML(sheetNames: workbook.sheets.map(\.name))))
        parts.append(("xl/workbook.xml", workbookXML(sheetNames: workbook.sheets.map(\.name))))
        parts.append(("xl/_rels/workbook.xml.rels", workbookRelsXML(sheetCount: workbook.sheets.count)))
        parts.append(("xl/styles.xml", stylesXML))
        for (index, sheet) in workbook.sheets.enumerated() {
            parts.append(("xl/worksheets/sheet\(index + 1).xml", worksheetXML(sheet, isFirst: index == 0)))
        }

        var zip = ZIPBuilder(dosTime: dosTime(createdAt), dosDate: dosDate(createdAt))
        for part in parts {
            try zip.add(name: part.name, data: Data(part.xml.utf8))
        }
        return try zip.finish()
    }

    /// Serialises and writes atomically to `url`. The caller owns the output location
    /// (Ledger should generate into a protected temporary directory, then share).
    public static func write(_ workbook: XLSXWorkbook, to url: URL) throws {
        try write(workbook).write(to: url, options: .atomic)
    }

    /// A1-style column name for a zero-based column index: 0 -> "A", 25 -> "Z", 26 -> "AA".
    static func columnName(_ zeroBasedIndex: Int) -> String {
        precondition(zeroBasedIndex >= 0, "column index must be non-negative")
        var n = zeroBasedIndex + 1
        var scalars: [Unicode.Scalar] = []
        while n > 0 {
            let remainder = (n - 1) % 26
            scalars.append(Unicode.Scalar(65 + remainder)!)
            n = (n - 1) / 26
        }
        var result = ""
        for scalar in scalars.reversed() {
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    // MARK: Validation

    private static func validate(_ workbook: XLSXWorkbook) throws {
        guard !workbook.sheets.isEmpty else { throw XLSXError.noSheets }
        guard workbook.sheets.count <= maxSheetCount else {
            throw XLSXError.tooManySheets(count: workbook.sheets.count)
        }

        var seenNames = Set<String>()
        for sheet in workbook.sheets {
            try validateSheetName(sheet.name)
            guard seenNames.insert(sheet.name.lowercased()).inserted else {
                throw XLSXError.duplicateSheetName(name: sheet.name)
            }
            guard !sheet.columns.isEmpty else { throw XLSXError.noColumns(sheet: sheet.name) }
            guard sheet.columns.count <= maxColumnsPerSheet else {
                throw XLSXError.tooManyColumns(sheet: sheet.name, count: sheet.columns.count)
            }
            for (c, column) in sheet.columns.enumerated() {
                guard column.width.isFinite, column.width >= 1, column.width <= 255 else {
                    throw XLSXError.invalidColumnWidth(sheet: sheet.name, column: c + 1, width: column.width)
                }
                if column.title.utf16.count > maxCellTextLength {
                    throw XLSXError.textTooLong(
                        sheet: sheet.name, row: 1, column: c + 1, length: column.title.utf16.count
                    )
                }
            }
            guard sheet.rows.count <= maxRowsPerSheet - 1 else {
                throw XLSXError.tooManyRows(sheet: sheet.name, dataRowCount: sheet.rows.count)
            }
            for (r, row) in sheet.rows.enumerated() {
                guard row.count <= sheet.columns.count else {
                    throw XLSXError.rowColumnMismatch(
                        sheet: sheet.name, row: r + 2, expected: sheet.columns.count, actual: row.count
                    )
                }
                for (c, cell) in row.enumerated() {
                    switch cell.value {
                    case .blank:
                        continue
                    case .text(let text):
                        let length = text.utf16.count
                        if length > maxCellTextLength {
                            throw XLSXError.textTooLong(
                                sheet: sheet.name, row: r + 2, column: c + 1, length: length
                            )
                        }
                    case .integer(let value):
                        if value.magnitude > UInt64(safeIntegerLimit) {
                            throw XLSXError.integerOutOfSafeRange(
                                sheet: sheet.name, row: r + 2, column: c + 1, value: value
                            )
                        }
                    }
                }
            }
        }
    }

    private static func validateSheetName(_ name: String) throws {
        guard !name.isEmpty else {
            throw XLSXError.invalidSheetName(name: name, reason: "must not be empty")
        }
        guard name.utf16.count <= maxSheetNameLength else {
            throw XLSXError.invalidSheetName(
                name: name, reason: "must be at most \(maxSheetNameLength) characters"
            )
        }
        if name.hasPrefix("'") || name.hasSuffix("'") {
            throw XLSXError.invalidSheetName(name: name, reason: "must not start or end with an apostrophe")
        }
        let forbidden = CharacterSet(charactersIn: "[]:*?/\\")
        if name.rangeOfCharacter(from: forbidden) != nil {
            throw XLSXError.invalidSheetName(name: name, reason: "must not contain any of [ ] : * ? / \\")
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw XLSXError.invalidSheetName(name: name, reason: "must not be blank")
        }
        for scalar in name.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            throw XLSXError.invalidSheetName(name: name, reason: "must not contain control characters")
        }
    }

    // MARK: OOXML parts

    private static func contentTypesXML(sheetCount: Int) -> String {
        var xml = XLSXXML.header
        xml += "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        xml += "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
        xml += "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        xml += "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
        for index in 1...sheetCount {
            xml += "<Override PartName=\"/xl/worksheets/sheet\(index).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        xml += "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        xml += "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>"
        xml += "<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>"
        xml += "</Types>"
        return xml
    }

    private static func rootRelsXML() -> String {
        var xml = XLSXXML.header
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        xml += "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>"
        xml += "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>"
        xml += "<Relationship Id=\"rId3\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties\" Target=\"docProps/app.xml\"/>"
        xml += "</Relationships>"
        return xml
    }

    private static func workbookXML(sheetNames: [String]) -> String {
        var xml = XLSXXML.header
        xml += "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
        xml += "<workbookPr date1904=\"false\"/>"
        xml += "<bookViews><workbookView xWindow=\"0\" yWindow=\"0\" windowWidth=\"28800\" windowHeight=\"16000\" activeTab=\"0\"/></bookViews>"
        xml += "<sheets>"
        for (index, name) in sheetNames.enumerated() {
            xml += "<sheet name=\"\(XLSXXML.attribute(name))\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }
        xml += "</sheets>"
        xml += "<calcPr calcId=\"191029\"/>"
        xml += "</workbook>"
        return xml
    }

    private static func workbookRelsXML(sheetCount: Int) -> String {
        var xml = XLSXXML.header
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for index in 1...sheetCount {
            xml += "<Relationship Id=\"rId\(index)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(index).xml\"/>"
        }
        xml += "<Relationship Id=\"rId\(sheetCount + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        xml += "</Relationships>"
        return xml
    }

    private static func coreXML(_ properties: XLSXDocumentProperties, isoCreatedAt: String) -> String {
        var xml = XLSXXML.header
        xml += "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" xmlns:dcmitype=\"http://purl.org/dc/dcmitype/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">"
        if !properties.title.isEmpty {
            xml += "<dc:title>\(XLSXXML.text(properties.title))</dc:title>"
        }
        if !properties.subject.isEmpty {
            xml += "<dc:subject>\(XLSXXML.text(properties.subject))</dc:subject>"
        }
        if !properties.creator.isEmpty {
            xml += "<dc:creator>\(XLSXXML.text(properties.creator))</dc:creator>"
        }
        if !properties.keywords.isEmpty {
            xml += "<cp:keywords>\(XLSXXML.text(properties.keywords))</cp:keywords>"
        }
        if !properties.description.isEmpty {
            xml += "<dc:description>\(XLSXXML.text(properties.description))</dc:description>"
        }
        let creator = XLSXXML.text(properties.creator)
        xml += "<cp:lastModifiedBy>\(creator)</cp:lastModifiedBy>"
        xml += "<dcterms:created xsi:type=\"dcterms:W3CDTF\">\(isoCreatedAt)</dcterms:created>"
        xml += "<dcterms:modified xsi:type=\"dcterms:W3CDTF\">\(isoCreatedAt)</dcterms:modified>"
        xml += "<cp:revision>1</cp:revision>"
        xml += "</cp:coreProperties>"
        return xml
    }

    private static func appXML(sheetNames: [String]) -> String {
        var xml = XLSXXML.header
        xml += "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\" xmlns:vt=\"http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes\">"
        xml += "<Application>Ledger XLSXWriter (pure Swift)</Application>"
        xml += "<DocSecurity>0</DocSecurity>"
        xml += "<ScaleCrop>false</ScaleCrop>"
        xml += "<HeadingPairs><vt:vector size=\"2\" baseType=\"variant\"><vt:variant><vt:lpstr>工作表</vt:lpstr></vt:variant><vt:variant><vt:i4>\(sheetNames.count)</vt:i4></vt:variant></vt:vector></HeadingPairs>"
        xml += "<TitlesOfParts><vt:vector size=\"\(sheetNames.count)\" baseType=\"lpstr\">"
        for name in sheetNames {
            xml += "<vt:lpstr>\(XLSXXML.text(name))</vt:lpstr>"
        }
        xml += "</vt:vector></TitlesOfParts>"
        xml += "<Company>Ledger</Company>"
        xml += "<LinksUpToDate>false</LinksUpToDate>"
        xml += "<SharedDoc>false</SharedDoc>"
        xml += "<HyperlinksChanged>false</HyperlinksChanged>"
        xml += "<AppVersion>1.0</AppVersion>"
        xml += "</Properties>"
        return xml
    }

    /// One worksheet. Cells are written in row-major order with explicit references so
    /// blank-but-styled cells (e.g. an omitted numeric amount) keep the table borders.
    private static func worksheetXML(_ sheet: XLSXSheet, isFirst: Bool) -> String {
        let columnCount = sheet.columns.count
        let excelRowCount = 1 + sheet.rows.count
        let lastColumn = columnName(columnCount - 1)
        let dimension = "A1:\(lastColumn)\(excelRowCount)"

        var xml = XLSXXML.header
        xml += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        xml += "<dimension ref=\"\(dimension)\"/>"
        xml += "<sheetViews><sheetView\(isFirst ? " tabSelected=\"1\"" : "") showGridLines=\"0\" workbookViewId=\"0\">"
        if sheet.freezeHeader {
            xml += "<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>"
            xml += "<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/>"
        } else {
            xml += "<selection activeCell=\"A1\" sqref=\"A1\"/>"
        }
        xml += "</sheetView></sheetViews>"
        xml += "<sheetFormatPr defaultRowHeight=\"18\"/>"
        xml += "<cols>"
        for (index, column) in sheet.columns.enumerated() {
            xml += "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(widthText(column.width))\" customWidth=\"1\"/>"
        }
        xml += "</cols>"
        xml += "<sheetData>"

        // Header row (row 1), fixed height so wrapped CJK headers stay readable.
        xml += "<row r=\"1\" ht=\"36\" customHeight=\"1\">"
        for (index, column) in sheet.columns.enumerated() {
            let reference = "\(columnName(index))1"
            xml += "<c r=\"\(reference)\" t=\"inlineStr\" s=\"\(XLSXCellStyle.header.rawValue)\">"
            xml += "<is><t xml:space=\"preserve\">\(XLSXXML.cellText(column.title))</t></is></c>"
        }
        xml += "</row>"

        for (rowIndex, row) in sheet.rows.enumerated() {
            let excelRow = rowIndex + 2
            xml += "<row r=\"\(excelRow)\">"
            for columnIndex in 0..<columnCount {
                let reference = "\(columnName(columnIndex))\(excelRow)"
                let cell = columnIndex < row.count ? row[columnIndex] : XLSXCell.empty
                switch cell.value {
                case .blank:
                    let style = (cell.style ?? .body).rawValue
                    xml += "<c r=\"\(reference)\" s=\"\(style)\"/>"
                case .text(let text):
                    let style = (cell.style ?? .body).rawValue
                    xml += "<c r=\"\(reference)\" t=\"inlineStr\" s=\"\(style)\">"
                    xml += "<is><t xml:space=\"preserve\">\(XLSXXML.cellText(text))</t></is></c>"
                case .integer(let value):
                    let style = (cell.style ?? .integer).rawValue
                    xml += "<c r=\"\(reference)\" s=\"\(style)\"><v>\(value)</v></c>"
                }
            }
            xml += "</row>"
        }

        xml += "</sheetData>"
        // A filter over a single header row has no useful range; only emit it with data.
        if sheet.autoFilter, !sheet.rows.isEmpty {
            xml += "<autoFilter ref=\"\(dimension)\"/>"
        }
        xml += "<pageMargins left=\"0.5\" right=\"0.5\" top=\"0.6\" bottom=\"0.6\" header=\"0.3\" footer=\"0.3\"/>"
        xml += "</worksheet>"
        return xml
    }

    private static func widthText(_ width: Double) -> String {
        let rounded = (width * 100).rounded() / 100
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(rounded)
    }

    /// Six cell formats, indices matching `XLSXCellStyle.rawValue`.
    /// 0 body, 1 header, 2 #,##0, 3 #,##0;[Red]-#,##0, 4 0, 5 warning.
    private static let stylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
    <numFmts count="1"><numFmt numFmtId="164" formatCode="#,##0;[Red]-#,##0"/></numFmts>
    <fonts count="3">
    <font><sz val="11"/><color rgb="FF1F2933"/><name val="Calibri"/><family val="2"/></font>
    <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/><family val="2"/></font>
    <font><sz val="11"/><color rgb="FF9C0006"/><name val="Calibri"/><family val="2"/></font>
    </fonts>
    <fills count="4">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF1F4E5F"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFFF2CC"/><bgColor indexed="64"/></patternFill></fill>
    </fills>
    <borders count="2">
    <border><left/><right/><top/><bottom/><diagonal/></border>
    <border><left style="thin"><color rgb="FFD5DEE3"/></left><right style="thin"><color rgb="FFD5DEE3"/></right><top style="thin"><color rgb="FFD5DEE3"/></top><bottom style="thin"><color rgb="FFD5DEE3"/></bottom><diagonal/></border>
    </borders>
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
    <cellXfs count="6">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>
    <xf numFmtId="3" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="top"/></xf>
    <xf numFmtId="164" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="top"/></xf>
    <xf numFmtId="1" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="top"/></xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
    </cellXfs>
    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
    <dxfs count="0"/>
    <tableStyles count="0" defaultTableStyle="TableStyleMedium2" defaultPivotStyle="PivotStyleLight16"/>
    </styleSheet>
    """

    // MARK: Dates

    private static func iso8601UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func utcComponents(_ date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    private static func dosDate(_ date: Date) -> UInt16 {
        let components = utcComponents(date)
        let year = min(max(components.year ?? 1980, 1980), 2107)
        let month = min(max(components.month ?? 1, 1), 12)
        let day = min(max(components.day ?? 1, 1), 31)
        return UInt16(((year - 1980) << 9) | (month << 5) | day)
    }

    private static func dosTime(_ date: Date) -> UInt16 {
        let components = utcComponents(date)
        let hour = min(max(components.hour ?? 0, 0), 23)
        let minute = min(max(components.minute ?? 0, 0), 59)
        let second = min(max(components.second ?? 0, 0), 59)
        return UInt16((hour << 11) | (minute << 5) | (second / 2))
    }
}

// MARK: - XML text handling

/// Internal XML helpers. `cellText()` implements the three layers that matter for
/// safe worksheet text: XML 1.0 sanitising, OOXML ST_Xstring control-word escaping,
/// then XML entity escaping. `text()`/`attribute()` are for docProps and sheet names.
enum XLSXXML {
    static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    /// Escaped, sanitised text for element content that is NOT an ST_Xstring cell
    /// (docProps, app.xml sheet titles).
    static func text(_ raw: String) -> String {
        escape(sanitize(raw))
    }

    /// Escaped, sanitised text for an XML attribute (sheet names, etc.).
    static func attribute(_ raw: String) -> String {
        escape(sanitize(raw))
    }

    /// XML-ready content for `<t>` inside an inline string. Always pair with
    /// `xml:space="preserve"` (the worksheet writer does).
    static func cellText(_ raw: String) -> String {
        escape(escapeOOXMLControlWords(sanitize(raw)))
    }

    /// 1. Normalise CRLF and bare CR to LF.
    /// 2. Replace scalars that XML 1.0 cannot represent with U+FFFD (visible, never silent).
    private static func sanitize(_ raw: String) -> String {
        var output = ""
        output.reserveCapacity(raw.utf8.count)
        var previousWasCR = false
        for scalar in raw.unicodeScalars {
            if scalar.value == 0x0D {
                output.unicodeScalars.append("\n")
                previousWasCR = true
                continue
            }
            if previousWasCR {
                previousWasCR = false
                if scalar.value == 0x0A { continue }
            }
            if isValidXMLScalar(scalar.value) {
                output.unicodeScalars.append(scalar)
            } else {
                output.unicodeScalars.append("\u{FFFD}")
            }
        }
        return output
    }

    private static func isValidXMLScalar(_ value: UInt32) -> Bool {
        switch value {
        case 0x09, 0x0A, 0x0D:
            return true
        case 0x20...0xD7FF:
            return true
        case 0xE000...0xFFFD:
            return true
        case 0x10000...0x10FFFF:
            return true
        default:
            return false
        }
    }

    /// 3. Per OOXML ST_Xstring, a literal `_xHHHH_` in user text must be written as
    /// `_x005F_xHHHH_` (the underscore is itself escaped as `_x005F_`), otherwise
    /// Excel decodes it as a control character. openpyxl does not reverse this
    /// escaping when reading string cells; that is an openpyxl limitation, recorded
    /// in Docs/research/XLSX_NOTES.md and exercised by out/edge-cases.xlsx.
    private static func escapeOOXMLControlWords(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count >= 7 else { return text }
        var output = ""
        output.reserveCapacity(text.utf8.count + 8)
        var index = 0
        while index < scalars.count {
            let isUnderscore = scalars[index].value == 0x5F
            let isX = index + 1 < scalars.count
                && (scalars[index + 1].value == 0x78 || scalars[index + 1].value == 0x58)
            if isUnderscore && isX && index + 6 < scalars.count && scalars[index + 6].value == 0x5F {
                var allHex = true
                for offset in 2...5 where !isHexDigit(scalars[index + offset].value) {
                    allHex = false
                    break
                }
                if allHex {
                    output += "_x005F_"
                    for offset in 1...6 {
                        output.unicodeScalars.append(scalars[index + offset])
                    }
                    index += 7
                    continue
                }
            }
            output.unicodeScalars.append(scalars[index])
            index += 1
        }
        return output
    }

    private static func isHexDigit(_ value: UInt32) -> Bool {
        switch value {
        case 0x30...0x39, 0x41...0x46, 0x61...0x66:
            return true
        default:
            return false
        }
    }

    /// XML entity escaping. `&`, `<`, `>`, `"`, `'` are all escaped so the same helper
    /// is safe for both element content and attribute values.
    static func escape(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count + 16)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: output += "&amp;"
            case 0x3C: output += "&lt;"
            case 0x3E: output += "&gt;"
            case 0x22: output += "&quot;"
            case 0x27: output += "&apos;"
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output
    }
}

// MARK: - ZIP (STORE only, ZIP32)

/// Minimal ZIP32 writer: STORE method, CRC-32, UTF-8 names, central directory, EOCD.
/// No data descriptors, no extra fields, no ZIP64. Rejects archives that would need
/// offsets, sizes or entry counts beyond ZIP32 limits instead of silently truncating.
private struct ZIPBuilder {
    private struct Entry {
        let nameBytes: [UInt8]
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
    }

    private var archive = Data()
    private var entries: [Entry] = []
    private let dosTimeValue: UInt16
    private let dosDateValue: UInt16

    init(dosTime: UInt16, dosDate: UInt16) {
        self.dosTimeValue = dosTime
        self.dosDateValue = dosDate
    }

    mutating func add(name: String, data payload: Data) throws {
        let nameBytes = Array(name.utf8)
        guard nameBytes.count <= Int(UInt16.max) else {
            throw XLSXError.archiveTooLarge(reason: "entry name longer than 65535 bytes: \(name)")
        }
        guard entries.count < 65_535 else {
            throw XLSXError.archiveTooLarge(reason: "more than 65535 ZIP entries")
        }
        guard payload.count <= Int(UInt32.max) else {
            throw XLSXError.archiveTooLarge(reason: "entry '\(name)' larger than 4 GiB")
        }
        let needed = UInt64(archive.count) + 30 + UInt64(nameBytes.count) + UInt64(payload.count)
        guard needed <= UInt64(UInt32.max) else {
            throw XLSXError.archiveTooLarge(reason: "local file header offset would exceed ZIP32 limits")
        }

        let crc = CRC32.checksum(payload)
        let offset = UInt32(archive.count)

        appendUInt32LE(0x0403_4B50)          // local file header signature
        appendUInt16LE(20)                   // version needed to extract (2.0)
        appendUInt16LE(0x0800)               // general purpose flags: bit 11 = UTF-8 names
        appendUInt16LE(0)                    // compression method 0 = stored
        appendUInt16LE(dosTimeValue)
        appendUInt16LE(dosDateValue)
        appendUInt32LE(crc)
        appendUInt32LE(UInt32(payload.count)) // compressed size == uncompressed size
        appendUInt32LE(UInt32(payload.count))
        appendUInt16LE(UInt16(nameBytes.count))
        appendUInt16LE(0)                    // extra field length
        archive.append(contentsOf: nameBytes)
        archive.append(payload)

        entries.append(Entry(nameBytes: nameBytes, crc: crc, size: UInt32(payload.count), offset: offset))
    }

    mutating func finish() throws -> Data {
        guard entries.count <= 65_535 else {
            throw XLSXError.archiveTooLarge(reason: "more than 65535 ZIP entries")
        }
        let centralDirectoryOffset = archive.count

        for entry in entries {
            appendUInt32LE(0x0201_4B50)      // central directory file header signature
            appendUInt16LE(20)               // version made by (MS-DOS / 2.0)
            appendUInt16LE(20)               // version needed to extract (2.0)
            appendUInt16LE(0x0800)           // UTF-8 names
            appendUInt16LE(0)                // stored
            appendUInt16LE(dosTimeValue)
            appendUInt16LE(dosDateValue)
            appendUInt32LE(entry.crc)
            appendUInt32LE(entry.size)       // compressed size
            appendUInt32LE(entry.size)       // uncompressed size
            appendUInt16LE(UInt16(entry.nameBytes.count))
            appendUInt16LE(0)                // extra field length
            appendUInt16LE(0)                // file comment length
            appendUInt16LE(0)                // disk number start
            appendUInt16LE(0)                // internal file attributes
            appendUInt32LE(0)                // external file attributes
            appendUInt32LE(entry.offset)     // relative offset of local header
            archive.append(contentsOf: entry.nameBytes)
        }

        let centralDirectorySize = archive.count - centralDirectoryOffset
        let totalWithEOCD = UInt64(archive.count) + 22
        guard totalWithEOCD <= UInt64(UInt32.max) else {
            throw XLSXError.archiveTooLarge(reason: "archive or central directory exceeds ZIP32 limits")
        }

        appendUInt32LE(0x0605_4B50)          // end of central directory signature
        appendUInt16LE(0)                    // number of this disk
        appendUInt16LE(0)                    // disk where central directory starts
        appendUInt16LE(UInt16(entries.count)) // entries on this disk
        appendUInt16LE(UInt16(entries.count)) // total entries
        appendUInt32LE(UInt32(centralDirectorySize))
        appendUInt32LE(UInt32(centralDirectoryOffset))
        appendUInt16LE(0)                    // ZIP file comment length
        return archive
    }

    private mutating func appendUInt16LE(_ value: UInt16) {
        archive.append(UInt8(truncatingIfNeeded: value))
        archive.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private mutating func appendUInt32LE(_ value: UInt32) {
        archive.append(UInt8(truncatingIfNeeded: value))
        archive.append(UInt8(truncatingIfNeeded: value >> 8))
        archive.append(UInt8(truncatingIfNeeded: value >> 16))
        archive.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}

/// Standard reflected CRC-32 (IEEE 802.3 polynomial 0xEDB88320), as required by ZIP.
private enum CRC32 {
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            table[index] = value
        }
        return table
    }()

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { buffer in
            for byte in buffer {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
