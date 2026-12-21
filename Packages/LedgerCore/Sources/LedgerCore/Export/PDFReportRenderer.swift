//  PDFReportRenderer.swift
//  Ledger — native, paginated PDF report renderer (CoreGraphics + CoreText only).
//
//  Integration target:
//      Packages/LedgerCore/Sources/LedgerCore/Export/PDFReportRenderer.swift
//
//  What this file does
//  -------------------
//  * Lays out a `PDFReportDocument` (built by `PDFReportBuilder` from shared Ledger
//    statistics) into A4 pages: title/meta block, empty-data notice, net worth cards,
//    P&L overview cards, category tables (level 1 + level 2), a vector trend bar chart
//    + trend table, and the optional transaction detail table.
//  * Draws real PDF vector/text content with CoreGraphics (`CGContext` PDF consumer)
//    and CoreText (`CTFramesetter` / `CTFrameDraw`). No UIKit, no images, no screenshots,
//    no third-party dependency; works on macOS (swift test) and iOS.
//  * Chinese typography: PingFang SC is preferred (`PingFangSC-Regular` /
//    `PingFangSC-Semibold`); if unavailable, CoreText fallback candidates are probed for
//    real CJK glyph coverage (Hiragino Sans GB → Heiti SC → Songti SC → Arial Unicode MS)
//    and the chosen PostScript name is reported in `PDFReportRenderOutput`.
//  * Wrapping: every text block is measured with CoreText and wraps by word/character.
//    Table cells are capped by line count and truncated with an ellipsis ("…") using a
//    measured binary search so no text ever spills out of its row or page.
//  * Pagination: A4 (595.28 × 841.89 pt), content margins 40 pt left/right, ~56/54 pt
//    top/bottom; a subtle running header (title + currency/range) and footer
//    ("生成于 … · Ledger <version>" + "第 x / y 页") appear on every page. Table headers
//    are repeated at the top of every new page a table continues onto; headings keep at
//    least one table row with them.
//  * The chart is vector: bars and axes are drawn as filled rectangles / strokes, axis
//    labels and legend as CoreText. Only the chart scaling converts exact Int64 values to
//    Double for geometry; nothing is written back to accounting data.
//
//  Deliberate limits
//  -----------------
//  * Table cells display at most 2–3 lines (notes) and are ellipsized beyond that; the
//    complete untruncated text lives in the XLSX/CSV export.
//  * No hyperlinks, bookmarks, embedded raster images, encrypted PDF or digital signature.
//  * The renderer is synchronous and CPU-bound; call it off the main actor for large data.

import Foundation
import CoreGraphics
import CoreText

// MARK: - Public output

struct PDFReportRenderOutput: Sendable {
    public let data: Data
    public let pageCount: Int
    public let fontPostScriptName: String
    public let fontFallbackUsed: Bool
}

enum PDFReportRenderer {
    /// A4 in PostScript points (210 × 297 mm).
    static let pageSize = CGSize(width: 595.28, height: 841.89)
    /// Left and right content margin in points.
    static let horizontalMargin: CGFloat = 40

    /// Lays out and renders the document. Throws `LedgerExportError.pdfRenderFailed` on
    /// CoreGraphics/CoreText context creation failures.
    static func render(_ document: PDFReportDocument) throws -> PDFReportRenderOutput {
        let fonts = PDFFontBook()
        let metrics = PDFLayoutMetrics(pageSize: pageSize)
        let builder = PDFLayoutBuilder(document: document, fonts: fonts, metrics: metrics)
        builder.layout()
        return try builder.renderToPDF(fonts: fonts)
    }
}

// MARK: - Palette

struct PDFColor: Sendable, Equatable {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat
    let alpha: CGFloat

    init(hex: UInt32, alpha: CGFloat = 1) {
        self.red = CGFloat((hex >> 16) & 0xFF) / 255
        self.green = CGFloat((hex >> 8) & 0xFF) / 255
        self.blue = CGFloat(hex & 0xFF) / 255
        self.alpha = alpha
    }

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

enum PDFPalette {
    static let white = PDFColor(hex: 0xFFFFFF)
    static let ink = PDFColor(hex: 0x1F2933)
    static let secondary = PDFColor(hex: 0x52606D)
    static let muted = PDFColor(hex: 0x7B8794)
    static let accent = PDFColor(hex: 0x1F4E5F)
    static let rule = PDFColor(hex: 0xD5DEE3)
    static let zebra = PDFColor(hex: 0xF7F9FA)
    static let card = PDFColor(hex: 0xF5F8F9)
    static let chartBackground = PDFColor(hex: 0xF8FAFB)
    static let positive = PDFColor(hex: 0x1E7A56)
    static let negative = PDFColor(hex: 0xB3261E)
    static let expenseBar = PDFColor(hex: 0xD9822B)
    static let axis = PDFColor(hex: 0x9AA7B1)
    static let warningBackground = PDFColor(hex: 0xFFF7E0)
    static let warningBorder = PDFColor(hex: 0xE3C06A)
    static let totalBackground = PDFColor(hex: 0xE9F0F2)
    static let strongBackground = PDFColor(hex: 0xF2F7F8)
    static let headerText = PDFColor(hex: 0xFFFFFF)
}

// MARK: - Fonts

enum PDFFontWeight: Sendable {
    case regular
    case semibold
}

/// Resolves a Chinese-capable body font. PingFang SC is preferred; fallbacks are only
/// accepted when the candidate actually contains glyphs for a probe of common CJK
/// characters (and is installed according to CoreText), so "Helvetica fallback" silently
/// producing tofu boxes cannot happen on Apple platforms with Chinese fonts.
struct PDFFontBook {
    let regularName: String
    let semiboldName: String
    let fallbackUsed: Bool

    init() {
        let names = (CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? []
        let available = Set(names)
        let probe = Array("中文账第页人民币元合计分类".utf16)

        func isValid(_ name: String) -> Bool {
            guard available.contains(name) else { return false }
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            var glyphs = [CGGlyph](repeating: 0, count: probe.count)
            return CTFontGetGlyphsForCharacters(font, probe, &glyphs, probe.count)
        }

        let preferredRegular = ["PingFangSC-Regular", "PingFangSC-Medium", "PingFangSC-Light"]
        let preferredSemibold = ["PingFangSC-Semibold", "PingFangSC-Medium", "PingFangSC-Regular"]
        let fallbackRegular = [
            "HiraginoSansGB-W3", "STHeitiSC-Light", "STHeitiSC-Medium",
            "STSongti-SC-Regular", "ArialUnicodeMS",
        ]
        let fallbackSemibold = [
            "HiraginoSansGB-W6", "STHeitiSC-Medium", "STHeitiSC-Light",
            "STSongti-SC-Bold", "STSongti-SC-Regular", "ArialUnicodeMS",
        ]

        let regular = preferredRegular.first(where: isValid)
            ?? fallbackRegular.first(where: isValid)
            ?? "Helvetica"
        let semibold = preferredSemibold.first(where: isValid)
            ?? fallbackSemibold.first(where: isValid)
            ?? regular
        self.regularName = regular
        self.semiboldName = semibold
        self.fallbackUsed = !regular.hasPrefix("PingFang")
    }

    func font(size: CGFloat, weight: PDFFontWeight) -> CTFont {
        let name = weight == .semibold ? semiboldName : regularName
        return CTFontCreateWithName(name as CFString, size, nil)
    }
}

// MARK: - Text primitives

enum PDFTextAlignment: Sendable {
    case left
    case center
    case right

    var ctTextAlignment: CTTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

private func makeAttributedString(
    text: String,
    fontSize: CGFloat,
    weight: PDFFontWeight,
    color: PDFColor,
    alignment: PDFTextAlignment,
    lineHeight: CGFloat,
    fonts: PDFFontBook
) -> NSAttributedString {
    let font = fonts.font(size: fontSize, weight: weight)
    var ctAlignment = alignment.ctTextAlignment
    var ctLineHeight = lineHeight
    let paragraphStyle: CTParagraphStyle = withUnsafePointer(to: &ctAlignment) { alignmentPointer in
        withUnsafePointer(to: &ctLineHeight) { lineHeightPointer in
            var settings = [
                CTParagraphStyleSetting(
                    spec: .alignment,
                    valueSize: MemoryLayout<CTTextAlignment>.size,
                    value: alignmentPointer
                ),
                CTParagraphStyleSetting(
                    spec: .minimumLineHeight,
                    valueSize: MemoryLayout<CGFloat>.size,
                    value: lineHeightPointer
                ),
                CTParagraphStyleSetting(
                    spec: .maximumLineHeight,
                    valueSize: MemoryLayout<CGFloat>.size,
                    value: lineHeightPointer
                ),
            ]
            return CTParagraphStyleCreate(&settings, settings.count)
        }
    }
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
    ]
    return NSAttributedString(string: text, attributes: attributes)
}

private func measureAttributedHeight(_ attributed: NSAttributedString, width: CGFloat) -> CGFloat {
    let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
    var fitRange = CFRange()
    let size = CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter,
        CFRange(location: 0, length: 0),
        nil,
        CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
        &fitRange
    )
    return size.height
}

private func drawAttributed(_ attributed: NSAttributedString, in rect: CGRect, ctx: CGContext) {
    let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
    let path = CGPath(rect: rect, transform: nil)
    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
    ctx.saveGState()
    CTFrameDraw(frame, ctx)
    ctx.restoreGState()
}

// MARK: - Layout model

struct PDFLayoutMetrics {
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let marginLeft: CGFloat = PDFReportRenderer.horizontalMargin
    let marginRight: CGFloat = PDFReportRenderer.horizontalMargin
    let contentTop: CGFloat = 56
    let contentBottom: CGFloat
    let contentWidth: CGFloat
    let headerTop: CGFloat = 24
    let headerRuleTop: CGFloat = 42
    let footerRuleTop: CGFloat
    let footerTop: CGFloat

    init(pageSize: CGSize) {
        self.pageWidth = pageSize.width
        self.pageHeight = pageSize.height
        self.contentWidth = pageSize.width - marginLeft - marginRight
        self.contentBottom = pageSize.height - 54
        self.footerRuleTop = pageSize.height - 42
        self.footerTop = pageSize.height - 34
    }

    var contentHeight: CGFloat { contentBottom - contentTop }
}

private struct PDFTextOp {
    let text: String
    let rect: CGRect
    let fontSize: CGFloat
    let weight: PDFFontWeight
    let color: PDFColor
    let alignment: PDFTextAlignment
    let lineHeight: CGFloat
}

private enum PDFDrawOp {
    case text(PDFTextOp)
    case fill(CGRect, PDFColor)
    case roundedRect(CGRect, CGFloat, fill: PDFColor?, stroke: PDFColor?, lineWidth: CGFloat)
    case line(CGPoint, CGPoint, CGFloat, PDFColor)
}

private final class PDFPagePlan {
    var ops: [PDFDrawOp] = []
}

private enum PDFRowEmphasis {
    case normal
    case strong
    case total
}

private struct PDFTableColumn {
    let title: String
    let width: CGFloat
    let alignment: PDFTextAlignment
    let maxLines: Int
}

private struct PDFTableRow {
    let cells: [String]
    let emphasis: PDFRowEmphasis
    let cellColors: [PDFColor?]

    init(cells: [String], emphasis: PDFRowEmphasis = .normal, cellColors: [PDFColor?] = []) {
        self.cells = cells
        self.emphasis = emphasis
        self.cellColors = cellColors
    }
}

// MARK: - Layout + render engine

private final class PDFLayoutBuilder {
    let document: PDFReportDocument
    let fonts: PDFFontBook
    let metrics: PDFLayoutMetrics

    private(set) var pages: [PDFPagePlan] = [PDFPagePlan()]
    var y: CGFloat
    private var heightCache: [String: CGFloat] = [:]

    init(document: PDFReportDocument, fonts: PDFFontBook, metrics: PDFLayoutMetrics) {
        self.document = document
        self.fonts = fonts
        self.metrics = metrics
        self.y = metrics.contentTop
    }

    var left: CGFloat { metrics.marginLeft }
    var right: CGFloat { metrics.marginLeft + metrics.contentWidth }
    var contentWidth: CGFloat { metrics.contentWidth }

    // MARK: Coordinates / page flow

    /// Converts a top-down rectangle (distance from the page's top edge) to PDF user space
    /// (origin bottom-left, y up), which is what CoreGraphics/CoreText expect here.
    func pdfRect(x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x, y: metrics.pageHeight - top - height, width: width, height: height)
    }

    func newPage() {
        pages.append(PDFPagePlan())
        y = metrics.contentTop
    }

    /// Starts a new page when `height` does not fit below the cursor. When the cursor is
    /// already at the top of a fresh page, never loops (a single block taller than the
    /// page is drawn anyway; all callers bound their blocks to well under a page).
    func ensure(_ height: CGFloat) {
        if y + height > metrics.contentBottom + 0.01, y > metrics.contentTop + 0.01 {
            newPage()
        }
    }

    // MARK: Measurement

    private func cacheKey(text: String, fontSize: CGFloat, weight: PDFFontWeight, width: CGFloat, lineHeight: CGFloat) -> String {
        "\(weight == .semibold ? "S" : "R")|\(fontSize)|\(width)|\(lineHeight)|\(text)"
    }

    /// CoreText never packs lines tighter than the font's own ascent + descent (+ leading),
    /// even when `maximumLineHeight` asks for less. Using the effective line height for
    /// measurement, truncation limits and drawing keeps them consistent: a one-line heading
    /// at 12.5 pt is 18 pt tall, not an overflowing 17 pt line.
    func effectiveLineHeight(_ requested: CGFloat, fontSize: CGFloat, weight: PDFFontWeight) -> CGFloat {
        let font = fonts.font(size: fontSize, weight: weight)
        let natural = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        return max(requested, natural)
    }

    func measure(_ text: String, fontSize: CGFloat, weight: PDFFontWeight, width: CGFloat, lineHeight: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let effective = effectiveLineHeight(lineHeight, fontSize: fontSize, weight: weight)
        let cacheable = text.count <= 120
        let key = cacheKey(text: text, fontSize: fontSize, weight: weight, width: width, lineHeight: effective)
        if cacheable, let cached = heightCache[key] { return cached }
        let attributed = makeAttributedString(
            text: text,
            fontSize: fontSize,
            weight: weight,
            color: PDFPalette.ink,
            alignment: .left,
            lineHeight: effective,
            fonts: fonts
        )
        let measured = measureAttributedHeight(attributed, width: width)
        let height = max(effective, (measured - 0.05).rounded(.up))
        if cacheable { heightCache[key] = height }
        return height
    }

    private func trimTrailingWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let previous = text.index(before: end)
            if text[previous].isWhitespace {
                end = previous
            } else {
                break
            }
        }
        return String(text[..<end])
    }

    /// Fits text into `maxLines` lines at `width`, appending "…" via a measured binary
    /// search when it would overflow. CoreText's own truncating-tail frame mode was not
    /// reliable for multi-line frames, so truncation is performed on the string.
    func fitText(
        _ text: String,
        fontSize: CGFloat,
        weight: PDFFontWeight,
        width: CGFloat,
        lineHeight: CGFloat,
        maxLines: Int?
    ) -> (text: String, height: CGFloat) {
        guard !text.isEmpty else { return ("", 0) }
        let effective = effectiveLineHeight(lineHeight, fontSize: fontSize, weight: weight)
        let fullHeight = measure(text, fontSize: fontSize, weight: weight, width: width, lineHeight: lineHeight)
        guard let maxLines else { return (text, fullHeight) }
        let limit = effective * CGFloat(maxLines)
        if fullHeight <= limit + 0.01 { return (text, fullHeight) }

        let characters = Array(text)
        var low = 0
        var high = characters.count - 1
        var best = 0
        while low <= high {
            let mid = (low + high) / 2
            let prefix = trimTrailingWhitespace(String(characters[0..<mid]))
            let candidate = prefix + "…"
            let candidateHeight = measure(candidate, fontSize: fontSize, weight: weight, width: width, lineHeight: lineHeight)
            if candidateHeight <= limit + 0.01 {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        let prefix = trimTrailingWhitespace(String(characters[0..<best]))
        let result = prefix.isEmpty ? "…" : prefix + "…"
        let resultHeight = measure(result, fontSize: fontSize, weight: weight, width: width, lineHeight: lineHeight)
        return (result, min(limit, max(effective, resultHeight)))
    }

    // MARK: Primitive drawing ops

    private func append(_ op: PDFDrawOp) {
        pages[pages.count - 1].ops.append(op)
    }

    func addFill(x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, color: PDFColor) {
        guard width > 0, height > 0 else { return }
        append(.fill(pdfRect(x: x, top: top, width: width, height: height), color))
    }

    func addRoundedRect(
        x: CGFloat,
        top: CGFloat,
        width: CGFloat,
        height: CGFloat,
        radius: CGFloat,
        fill: PDFColor,
        stroke: PDFColor?,
        lineWidth: CGFloat
    ) {
        guard width > 0, height > 0 else { return }
        append(.roundedRect(
            pdfRect(x: x, top: top, width: width, height: height),
            radius,
            fill: fill,
            stroke: stroke,
            lineWidth: lineWidth
        ))
    }

    /// Line in top-down coordinates.
    func addLine(x1: CGFloat, top1: CGFloat, x2: CGFloat, top2: CGFloat, width: CGFloat, color: PDFColor) {
        append(.line(
            CGPoint(x: x1, y: metrics.pageHeight - top1),
            CGPoint(x: x2, y: metrics.pageHeight - top2),
            width,
            color
        ))
    }

    func addHorizontalRule(color: PDFColor = PDFPalette.rule, thickness: CGFloat = 0.7) {
        addLine(x1: left, top1: y, x2: right, top2: y, width: thickness, color: color)
        y += thickness
    }

    // MARK: Text helpers

    @discardableResult
    func addText(
        _ text: String,
        x: CGFloat,
        top: CGFloat,
        width: CGFloat,
        fontSize: CGFloat,
        weight: PDFFontWeight = .regular,
        color: PDFColor = PDFPalette.ink,
        alignment: PDFTextAlignment = .left,
        lineHeight: CGFloat? = nil,
        maxLines: Int? = nil
    ) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let requestedLineHeight = lineHeight ?? (fontSize * 1.42)
        let resolvedLineHeight = effectiveLineHeight(requestedLineHeight, fontSize: fontSize, weight: weight)
        let fitted = fitText(
            text,
            fontSize: fontSize,
            weight: weight,
            width: width,
            lineHeight: resolvedLineHeight,
            maxLines: maxLines
        )
        guard !fitted.text.isEmpty else { return 0 }
        let rect = pdfRect(x: x, top: top, width: width, height: fitted.height + 0.75)
        append(.text(PDFTextOp(
            text: fitted.text,
            rect: rect,
            fontSize: fontSize,
            weight: weight,
            color: color,
            alignment: alignment,
            lineHeight: resolvedLineHeight
        )))
        return fitted.height
    }

    @discardableResult
    func addParagraph(
        _ text: String,
        fontSize: CGFloat,
        weight: PDFFontWeight = .regular,
        color: PDFColor = PDFPalette.secondary,
        lineHeight: CGFloat? = nil,
        maxLines: Int? = nil,
        spacingAfter: CGFloat = 4
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let requestedLineHeight = lineHeight ?? (fontSize * 1.45)
        let resolvedLineHeight = effectiveLineHeight(requestedLineHeight, fontSize: fontSize, weight: weight)
        let fitted = fitText(
            text,
            fontSize: fontSize,
            weight: weight,
            width: contentWidth,
            lineHeight: resolvedLineHeight,
            maxLines: maxLines
        )
        ensure(fitted.height)
        _ = addText(
            fitted.text,
            x: left,
            top: y,
            width: contentWidth,
            fontSize: fontSize,
            weight: weight,
            color: color,
            lineHeight: resolvedLineHeight
        )
        y += fitted.height + spacingAfter
        return fitted.height
    }

    func addNoteBox(_ text: String, fill: PDFColor, stroke: PDFColor, fontSize: CGFloat = 8.8, maxLines: Int = 6) {
        let padding: CGFloat = 9
        let innerWidth = contentWidth - padding * 2
        let lineHeight = effectiveLineHeight(fontSize * 1.45, fontSize: fontSize, weight: .regular)
        let fitted = fitText(
            text,
            fontSize: fontSize,
            weight: .regular,
            width: innerWidth,
            lineHeight: lineHeight,
            maxLines: maxLines
        )
        let boxHeight = fitted.height + padding * 2
        ensure(boxHeight + 4)
        let boxTop = y
        addRoundedRect(
            x: left,
            top: boxTop,
            width: contentWidth,
            height: boxHeight,
            radius: 4,
            fill: fill,
            stroke: stroke,
            lineWidth: 0.6
        )
        _ = addText(
            fitted.text,
            x: left + padding,
            top: boxTop + padding,
            width: innerWidth,
            fontSize: fontSize,
            weight: .regular,
            color: PDFPalette.ink,
            lineHeight: lineHeight
        )
        y = boxTop + boxHeight + 10
    }

    func addSectionHeading(_ title: String, topGap: CGFloat = 12, reserveBelow: CGFloat = 54) {
        y += topGap
        ensure(24 + reserveBelow)
        let height = addText(
            title,
            x: left,
            top: y,
            width: contentWidth,
            fontSize: 12.5,
            weight: .semibold,
            color: PDFPalette.accent,
            lineHeight: 17,
            maxLines: 1
        )
        y += height + 5
    }

    // MARK: Cards

    func addCards(_ cards: [PDFReportDocument.CardEntry], columns: Int, cardHeight: CGFloat, valueFontSize: CGFloat) {
        guard !cards.isEmpty, columns > 0 else { return }
        let gap: CGFloat = 8
        let cardWidth = (contentWidth - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let rowCount = (cards.count + columns - 1) / columns
        let totalHeight = CGFloat(rowCount) * cardHeight + CGFloat(max(0, rowCount - 1)) * gap
        ensure(totalHeight + 4)
        let baseTop = y
        for (index, card) in cards.enumerated() {
            let row = index / columns
            let column = index % columns
            let x = left + CGFloat(column) * (cardWidth + gap)
            let top = baseTop + CGFloat(row) * (cardHeight + gap)
            addRoundedRect(
                x: x,
                top: top,
                width: cardWidth,
                height: cardHeight,
                radius: 4,
                fill: PDFPalette.card,
                stroke: PDFPalette.rule,
                lineWidth: 0.6
            )
            _ = addText(
                card.label,
                x: x + 8,
                top: top + 6,
                width: cardWidth - 16,
                fontSize: 7.8,
                weight: .semibold,
                color: PDFPalette.muted,
                lineHeight: 10.5,
                maxLines: 1
            )
            _ = addText(
                card.value,
                x: x + 8,
                top: top + 18,
                width: cardWidth - 16,
                fontSize: valueFontSize,
                weight: .semibold,
                color: card.isNegative ? PDFPalette.negative : PDFPalette.ink,
                lineHeight: valueFontSize * 1.4,
                maxLines: 2
            )
        }
        y = baseTop + totalHeight + 8
    }

    // MARK: Table

    func addTable(
        columns: [PDFTableColumn],
        rows: [PDFTableRow],
        zebra: Bool,
        bodyFontSize: CGFloat,
        bodyLineHeight: CGFloat,
        headerFontSize: CGFloat,
        headerLineHeight: CGFloat
    ) {
        guard !columns.isEmpty else { return }
        let padH: CGFloat = 4
        let padV: CGFloat = 3.2
        let headerPadV: CGFloat = 3.6
        let minRowHeight: CGFloat = 17

        func headerTextHeight(_ column: PDFTableColumn) -> CGFloat {
            measure(
                column.title,
                fontSize: headerFontSize,
                weight: .semibold,
                width: max(1, column.width - 2 * padH),
                lineHeight: headerLineHeight
            )
        }
        let headerContentHeight = columns.map(headerTextHeight).max() ?? headerLineHeight
        let headerHeight = max(minRowHeight, headerContentHeight + headerPadV * 2)

        func drawHeader() {
            let top = y
            addFill(x: left, top: top, width: contentWidth, height: headerHeight, color: PDFPalette.accent)
            var x = left
            for column in columns {
                _ = addText(
                    column.title,
                    x: x + padH,
                    top: top + headerPadV,
                    width: max(1, column.width - 2 * padH),
                    fontSize: headerFontSize,
                    weight: .semibold,
                    color: PDFPalette.headerText,
                    alignment: column.alignment,
                    lineHeight: headerLineHeight,
                    maxLines: column.maxLines
                )
                x += column.width
            }
            y = top + headerHeight
        }

        ensure(headerHeight + minRowHeight + 2)
        drawHeader()

        for (index, row) in rows.enumerated() {
            let weight: PDFFontWeight = row.emphasis == .normal ? .regular : .semibold
            var cellHeights: [CGFloat] = []
            cellHeights.reserveCapacity(columns.count)
            for (columnIndex, column) in columns.enumerated() {
                let cell = columnIndex < row.cells.count ? row.cells[columnIndex] : ""
                let fitted = fitText(
                    cell,
                    fontSize: bodyFontSize,
                    weight: weight,
                    width: max(1, column.width - 2 * padH),
                    lineHeight: bodyLineHeight,
                    maxLines: column.maxLines
                )
                cellHeights.append(fitted.height)
            }
            let contentHeight = cellHeights.max() ?? bodyLineHeight
            let rowHeight = max(minRowHeight, contentHeight + padV * 2)

            if y + rowHeight > metrics.contentBottom + 0.01 {
                newPage()
                drawHeader()
            }

            let top = y
            switch row.emphasis {
            case .normal:
                if zebra, index % 2 == 1 {
                    addFill(x: left, top: top, width: contentWidth, height: rowHeight, color: PDFPalette.zebra)
                }
            case .strong:
                addFill(x: left, top: top, width: contentWidth, height: rowHeight, color: PDFPalette.strongBackground)
            case .total:
                addFill(x: left, top: top, width: contentWidth, height: rowHeight, color: PDFPalette.totalBackground)
                addLine(x1: left, top1: top, x2: right, top2: top, width: 0.8, color: PDFPalette.accent)
            }

            var x = left
            for (columnIndex, column) in columns.enumerated() {
                let cell = columnIndex < row.cells.count ? row.cells[columnIndex] : ""
                let tint = columnIndex < row.cellColors.count ? row.cellColors[columnIndex] : nil
                _ = addText(
                    cell,
                    x: x + padH,
                    top: top + padV,
                    width: max(1, column.width - 2 * padH),
                    fontSize: bodyFontSize,
                    weight: weight,
                    color: tint ?? PDFPalette.ink,
                    alignment: column.alignment,
                    lineHeight: bodyLineHeight,
                    maxLines: column.maxLines
                )
                x += column.width
            }

            addLine(
                x1: left,
                top1: top + rowHeight,
                x2: right,
                top2: top + rowHeight,
                width: 0.5,
                color: PDFPalette.rule
            )
            y = top + rowHeight
        }
    }

    // MARK: Sections

    func layout() {
        layoutTitleBlock()
        if let emptyNote = document.emptyNote {
            addNoteBox(emptyNote, fill: PDFPalette.warningBackground, stroke: PDFPalette.warningBorder)
        }
        layoutNetWorth()
        layoutOverview()
        for section in document.categorySections {
            layoutCategorySection(section)
        }
        if let trend = document.trendSection {
            layoutTrendSection(trend)
        }
        if let detail = document.detailSection {
            layoutDetailSection(detail)
        }
    }

    private func layoutTitleBlock() {
        ensure(120)
        let titleHeight = addText(
            document.title,
            x: left,
            top: y,
            width: contentWidth,
            fontSize: 22,
            weight: .semibold,
            color: PDFPalette.ink,
            lineHeight: 29,
            maxLines: 2
        )
        y += titleHeight + 3
        if let subtitle = document.subtitle, !subtitle.isEmpty {
            let subtitleHeight = addText(
                subtitle,
                x: left,
                top: y,
                width: contentWidth,
                fontSize: 11.5,
                weight: .regular,
                color: PDFPalette.secondary,
                lineHeight: 16,
                maxLines: 2
            )
            y += subtitleHeight + 4
        }
        y += 4

        let labelWidth: CGFloat = 58
        let valueX = left + 64
        let valueWidth = contentWidth - 64
        for entry in document.metaEntries {
            let fitted = fitText(
                entry.value,
                fontSize: 9,
                weight: .regular,
                width: valueWidth,
                lineHeight: 13,
                maxLines: 3
            )
            ensure(fitted.height + 2)
            _ = addText(
                entry.label,
                x: left,
                top: y,
                width: labelWidth,
                fontSize: 8.5,
                weight: .semibold,
                color: PDFPalette.muted,
                lineHeight: 13,
                maxLines: 1
            )
            _ = addText(
                fitted.text,
                x: valueX,
                top: y,
                width: valueWidth,
                fontSize: 9,
                weight: .regular,
                color: PDFPalette.ink,
                lineHeight: 13
            )
            y += fitted.height + 2.5
        }
        y += 7
        addHorizontalRule(color: PDFPalette.rule, thickness: 0.7)
        y += 12
    }

    private func layoutNetWorth() {
        addSectionHeading(document.netWorthTitle)
        addCards(document.netWorthCards, columns: 3, cardHeight: 58, valueFontSize: 13)
        addParagraph(
            document.netWorthNote,
            fontSize: 7.8,
            color: PDFPalette.muted,
            lineHeight: 11.2,
            maxLines: 6,
            spacingAfter: 8
        )
    }

    private func layoutOverview() {
        addSectionHeading(document.overviewTitle)
        addCards(document.overviewCards, columns: 4, cardHeight: 52, valueFontSize: 10.8)
        addParagraph(
            document.overviewNote,
            fontSize: 7.8,
            color: PDFPalette.muted,
            lineHeight: 11.2,
            maxLines: 8,
            spacingAfter: 8
        )
    }

    private func layoutCategorySection(_ section: PDFReportDocument.CategorySection) {
        addSectionHeading(section.title)
        guard !section.entries.isEmpty else {
            addParagraph(
                section.emptyText,
                fontSize: 9,
                color: PDFPalette.secondary,
                lineHeight: 13,
                maxLines: 2,
                spacingAfter: 10
            )
            return
        }
        let nameWidth: CGFloat = contentWidth - 300
        let columns: [PDFTableColumn] = [
            PDFTableColumn(title: "分类", width: nameWidth, alignment: .left, maxLines: 2),
            PDFTableColumn(title: "毛额", width: 100, alignment: .right, maxLines: 2),
            PDFTableColumn(title: section.offsetColumnTitle, width: 100, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "净额", width: 100, alignment: .right, maxLines: 2),
        ]
        var rows: [PDFTableRow] = section.entries.map { entry in
            let name = entry.depth == 0 ? entry.name : "    · \(entry.name)"
            return PDFTableRow(
                cells: [name, entry.grossText, entry.offsetText, entry.netText],
                emphasis: entry.depth == 0 ? .strong : .normal,
                cellColors: [nil, nil, nil, entry.netIsNegative ? PDFPalette.negative : nil]
            )
        }
        rows.append(PDFTableRow(
            cells: ["合计（仅一级行）", section.totalGrossText, section.totalOffsetText, section.totalNetText],
            emphasis: .total,
            cellColors: [nil, nil, nil, section.totalNetIsNegative ? PDFPalette.negative : nil]
        ))
        addTable(
            columns: columns,
            rows: rows,
            zebra: true,
            bodyFontSize: 8.4,
            bodyLineHeight: 11.6,
            headerFontSize: 8.2,
            headerLineHeight: 11
        )
        y += 5
        addParagraph(
            section.footnote,
            fontSize: 7.6,
            color: PDFPalette.muted,
            lineHeight: 10.8,
            maxLines: 5,
            spacingAfter: 8
        )
    }

    private func layoutTrendSection(_ section: PDFReportDocument.TrendSection) {
        addSectionHeading(section.title)
        guard !section.points.isEmpty else {
            addParagraph(
                section.emptyText,
                fontSize: 9,
                color: PDFPalette.secondary,
                lineHeight: 13,
                maxLines: 2,
                spacingAfter: 10
            )
            return
        }
        addTrendChart(section)
        y += 6

        let firstWidth: CGFloat = 62
        let valueWidth = (contentWidth - firstWidth) / 7
        let columns: [PDFTableColumn] = [
            PDFTableColumn(title: "分段", width: firstWidth, alignment: .left, maxLines: 1),
            PDFTableColumn(title: "总收入", width: valueWidth, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "收入冲回", width: valueWidth, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "净收入", width: valueWidth, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "总支出", width: valueWidth, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "退款", width: valueWidth, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "净支出", width: valueWidth, alignment: .right, maxLines: 2),
            PDFTableColumn(title: "结余", width: valueWidth, alignment: .right, maxLines: 2),
        ]
        let rows: [PDFTableRow] = section.points.map { point in
            PDFTableRow(
                cells: [
                    point.label,
                    point.grossIncomeText,
                    point.incomeReversalText,
                    point.netIncomeText,
                    point.grossExpenseText,
                    point.refundText,
                    point.netExpenseText,
                    point.balanceText,
                ],
                emphasis: .normal,
                cellColors: [
                    nil,
                    nil,
                    nil,
                    point.netIncomeMinor < 0 ? PDFPalette.negative : nil,
                    nil,
                    nil,
                    point.netExpenseMinor < 0 ? PDFPalette.negative : nil,
                    point.balanceMinor < 0 ? PDFPalette.negative : nil,
                ]
            )
        }
        addTable(
            columns: columns,
            rows: rows,
            zebra: true,
            bodyFontSize: 7.6,
            bodyLineHeight: 10.4,
            headerFontSize: 7.6,
            headerLineHeight: 10.4
        )
        y += 5
        addParagraph(
            section.footnote,
            fontSize: 7.6,
            color: PDFPalette.muted,
            lineHeight: 10.8,
            maxLines: 4,
            spacingAfter: 8
        )
    }

    private func addTrendChart(_ section: PDFReportDocument.TrendSection) {
        let chartHeight: CGFloat = 158
        ensure(chartHeight + 8)
        let boxTop = y
        addRoundedRect(
            x: left,
            top: boxTop,
            width: contentWidth,
            height: chartHeight,
            radius: 4,
            fill: PDFPalette.chartBackground,
            stroke: PDFPalette.rule,
            lineWidth: 0.6
        )

        // Legend
        let legendTop = boxTop + 9
        addFill(x: left + 12, top: legendTop + 2, width: 7, height: 7, color: PDFPalette.positive)
        _ = addText(
            "净收入", x: left + 22, top: legendTop, width: 50,
            fontSize: 7.2, weight: .regular, color: PDFPalette.secondary, lineHeight: 11, maxLines: 1
        )
        addFill(x: left + 72, top: legendTop + 2, width: 7, height: 7, color: PDFPalette.expenseBar)
        _ = addText(
            "净支出", x: left + 82, top: legendTop, width: 50,
            fontSize: 7.2, weight: .regular, color: PDFPalette.secondary, lineHeight: 11, maxLines: 1
        )
        _ = addText(
            "柱高按绝对值等比缩放", x: right - 140, top: legendTop, width: 130,
            fontSize: 6.8, weight: .regular, color: PDFPalette.muted, alignment: .right, lineHeight: 11, maxLines: 1
        )

        let plotLeft = left + 52
        let plotRight = right - 10
        let plotTop = boxTop + 28
        let plotBottom = boxTop + chartHeight - 22
        let plotHeight = plotBottom - plotTop
        let plotWidth = plotRight - plotLeft

        let points = section.points
        let count = points.count
        guard count > 0 else {
            y = boxTop + chartHeight + 8
            return
        }

        var maxPositiveMinor: Int64 = 0
        var maxNegativeMinor: Int64 = 0
        for point in points {
            for value in [point.netIncomeMinor, point.netExpenseMinor] {
                if value > maxPositiveMinor { maxPositiveMinor = value }
                if value < 0 {
                    let magnitude = value == Int64.min ? Int64.max : -value
                    if magnitude > maxNegativeMinor { maxNegativeMinor = magnitude }
                }
            }
        }
        let maxPositive = Double(maxPositiveMinor)
        let maxNegative = Double(maxNegativeMinor)
        let totalRange = maxPositive + maxNegative
        let baselineY: CGFloat
        if totalRange <= 0 {
            baselineY = plotTop + plotHeight / 2
        } else {
            baselineY = plotTop + plotHeight * CGFloat(maxPositive / totalRange)
        }

        addLine(x1: plotLeft, top1: baselineY, x2: plotRight, top2: baselineY, width: 0.7, color: PDFPalette.axis)

        if maxPositiveMinor > 0 {
            let label = "+" + CurrencyCatalog.format(minor: maxPositiveMinor, currencyCode: section.currencyCode, includeSymbol: true)
            _ = addText(
                label, x: left + 5, top: plotTop - 3, width: 43,
                fontSize: 6.2, weight: .regular, color: PDFPalette.muted,
                alignment: .right, lineHeight: 9, maxLines: 1
            )
        }
        if maxNegativeMinor > 0 {
            let label = "-" + CurrencyCatalog.format(minor: maxNegativeMinor, currencyCode: section.currencyCode, includeSymbol: true)
            _ = addText(
                label, x: left + 5, top: plotBottom - 8, width: 43,
                fontSize: 6.2, weight: .regular, color: PDFPalette.muted,
                alignment: .right, lineHeight: 9, maxLines: 1
            )
        }

        if totalRange <= 0 {
            _ = addText(
                "各分段无收支变动", x: plotLeft, top: baselineY - 16, width: plotWidth,
                fontSize: 8, weight: .regular, color: PDFPalette.muted,
                alignment: .center, lineHeight: 12, maxLines: 1
            )
        } else {
            let groupWidth = plotWidth / CGFloat(count)
            let barWidth = max(1.0, min(8.0, groupWidth * 0.30))
            for (index, point) in points.enumerated() {
                let centerX = plotLeft + groupWidth * (CGFloat(index) + 0.5)
                if point.netIncomeMinor != 0 {
                    let magnitude = CGFloat(abs(Double(point.netIncomeMinor)) / totalRange) * plotHeight
                    let topY = point.netIncomeMinor > 0 ? baselineY - magnitude : baselineY
                    addFill(
                        x: centerX - barWidth - 0.8,
                        top: topY,
                        width: barWidth,
                        height: magnitude,
                        color: PDFPalette.positive
                    )
                }
                if point.netExpenseMinor != 0 {
                    let magnitude = CGFloat(abs(Double(point.netExpenseMinor)) / totalRange) * plotHeight
                    let topY = point.netExpenseMinor > 0 ? baselineY - magnitude : baselineY
                    addFill(
                        x: centerX + 0.8,
                        top: topY,
                        width: barWidth,
                        height: magnitude,
                        color: PDFPalette.expenseBar
                    )
                }
            }

            let stride = max(1, Int(ceil(Double(count) / 12.0)))
            var labelWidth = max(28, min(44, groupWidth))
            if labelWidth > groupWidth * CGFloat(stride) - 2 {
                labelWidth = max(20, groupWidth * CGFloat(stride) - 2)
            }
            for (index, point) in points.enumerated() where index % stride == 0 || index == count - 1 {
                let centerX = plotLeft + groupWidth * (CGFloat(index) + 0.5)
                _ = addText(
                    point.label,
                    x: centerX - labelWidth / 2,
                    top: plotBottom + 4,
                    width: labelWidth,
                    fontSize: 6.4,
                    weight: .regular,
                    color: PDFPalette.muted,
                    alignment: .center,
                    lineHeight: 9,
                    maxLines: 1
                )
            }
        }

        y = boxTop + chartHeight + 8
    }

    private func layoutDetailSection(_ section: PDFReportDocument.DetailSection) {
        addSectionHeading(section.title)
        guard !section.rows.isEmpty else {
            addParagraph(
                section.emptyText,
                fontSize: 9,
                color: PDFPalette.secondary,
                lineHeight: 13,
                maxLines: 2,
                spacingAfter: 10
            )
            return
        }

        let dateWidth: CGFloat = 60
        let kindWidth: CGFloat = 32
        let accountWidth: CGFloat = 82
        let categoryWidth: CGFloat = 114
        let partyWidth: CGFloat = 62
        let noteWidth: CGFloat = 80
        let amountWidth = contentWidth - (dateWidth + kindWidth + accountWidth + categoryWidth + partyWidth + noteWidth)

        let columns: [PDFTableColumn] = [
            PDFTableColumn(title: "日期", width: dateWidth, alignment: .left, maxLines: 2),
            PDFTableColumn(title: "类型", width: kindWidth, alignment: .left, maxLines: 2),
            PDFTableColumn(title: "账户", width: accountWidth, alignment: .left, maxLines: 2),
            PDFTableColumn(title: "分类 / 说明", width: categoryWidth, alignment: .left, maxLines: 2),
            PDFTableColumn(title: "商家 / 标签", width: partyWidth, alignment: .left, maxLines: 2),
            PDFTableColumn(title: "备注", width: noteWidth, alignment: .left, maxLines: 3),
            PDFTableColumn(title: "收支影响(\(section.currencyCode))", width: amountWidth, alignment: .right, maxLines: 2),
        ]

        var rows: [PDFTableRow] = section.rows.map { row in
            let amountColor: PDFColor?
            switch row.amountTone {
            case .positive: amountColor = PDFPalette.positive
            case .negative: amountColor = PDFPalette.negative
            case .neutral: amountColor = nil
            }
            return PDFTableRow(
                cells: [
                    row.dateText,
                    row.kindText,
                    row.accountText,
                    row.categoryText,
                    row.partyText,
                    row.noteText,
                    row.amountText,
                ],
                emphasis: .normal,
                cellColors: [nil, nil, nil, nil, nil, nil, amountColor]
            )
        }
        let totalColor: PDFColor?
        switch section.totalTone {
        case .positive: totalColor = PDFPalette.positive
        case .negative: totalColor = PDFPalette.negative
        case .neutral: totalColor = nil
        }
        rows.append(PDFTableRow(
            cells: [section.totalLabel, "", "", "", "", "", section.totalText],
            emphasis: .total,
            cellColors: [nil, nil, nil, nil, nil, nil, totalColor]
        ))

        addTable(
            columns: columns,
            rows: rows,
            zebra: true,
            bodyFontSize: 7.6,
            bodyLineHeight: 10.5,
            headerFontSize: 7.6,
            headerLineHeight: 10.4
        )
        y += 5
        addParagraph(
            section.footnote,
            fontSize: 7.6,
            color: PDFPalette.muted,
            lineHeight: 10.8,
            maxLines: 5,
            spacingAfter: 8
        )
    }

    // MARK: Rendering

    private func drawTextOp(_ op: PDFTextOp, ctx: CGContext) {
        let attributed = makeAttributedString(
            text: op.text,
            fontSize: op.fontSize,
            weight: op.weight,
            color: op.color,
            alignment: op.alignment,
            lineHeight: op.lineHeight,
            fonts: fonts
        )
        drawAttributed(attributed, in: op.rect, ctx: ctx)
    }

    private func draw(_ op: PDFDrawOp, ctx: CGContext) {
        switch op {
        case .text(let textOp):
            drawTextOp(textOp, ctx: ctx)
        case .fill(let rect, let color):
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
        case .roundedRect(let rect, let radius, let fill, let stroke, let lineWidth):
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            if let fill {
                ctx.addPath(path)
                ctx.setFillColor(fill.cgColor)
                ctx.fillPath()
            }
            if let stroke {
                ctx.addPath(path)
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.strokePath()
            }
        case .line(let from, let to, let width, let color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.butt)
            ctx.move(to: from)
            ctx.addLine(to: to)
            ctx.strokePath()
        }
    }

    private func drawFixedText(
        _ text: String,
        x: CGFloat,
        top: CGFloat,
        width: CGFloat,
        height: CGFloat,
        fontSize: CGFloat,
        weight: PDFFontWeight,
        color: PDFColor,
        alignment: PDFTextAlignment,
        lineHeight: CGFloat,
        ctx: CGContext
    ) {
        guard !text.isEmpty else { return }
        let op = PDFTextOp(
            text: text,
            rect: pdfRect(x: x, top: top, width: width, height: height),
            fontSize: fontSize,
            weight: weight,
            color: color,
            alignment: alignment,
            lineHeight: lineHeight
        )
        drawTextOp(op, ctx: ctx)
    }

    private func drawPageChrome(pageIndex: Int, pageCount: Int, ctx: CGContext) {
        // Running header: report title on the left, currency + range on the right.
        drawFixedText(
            document.headerLeft,
            x: left, top: metrics.headerTop, width: 280, height: 14,
            fontSize: 8.2, weight: .semibold, color: PDFPalette.accent,
            alignment: .left, lineHeight: 11, ctx: ctx
        )
        drawFixedText(
            document.headerRight,
            x: right - 235, top: metrics.headerTop, width: 235, height: 14,
            fontSize: 7.8, weight: .regular, color: PDFPalette.muted,
            alignment: .right, lineHeight: 11, ctx: ctx
        )
        ctx.setStrokeColor(PDFPalette.rule.cgColor)
        ctx.setLineWidth(0.7)
        ctx.move(to: CGPoint(x: left, y: metrics.pageHeight - metrics.headerRuleTop))
        ctx.addLine(to: CGPoint(x: right, y: metrics.pageHeight - metrics.headerRuleTop))
        ctx.strokePath()

        // Running footer: generated stamp + app version on the left, "第 x / y 页" right.
        ctx.setStrokeColor(PDFPalette.rule.cgColor)
        ctx.setLineWidth(0.7)
        ctx.move(to: CGPoint(x: left, y: metrics.pageHeight - metrics.footerRuleTop))
        ctx.addLine(to: CGPoint(x: right, y: metrics.pageHeight - metrics.footerRuleTop))
        ctx.strokePath()

        drawFixedText(
            document.footerLeft,
            x: left, top: metrics.footerTop, width: 380, height: 12,
            fontSize: 7.4, weight: .regular, color: PDFPalette.muted,
            alignment: .left, lineHeight: 10, ctx: ctx
        )
        drawFixedText(
            "第 \(pageIndex + 1) / \(pageCount) 页",
            x: right - 120, top: metrics.footerTop, width: 120, height: 12,
            fontSize: 8.2, weight: .semibold, color: PDFPalette.secondary,
            alignment: .right, lineHeight: 10, ctx: ctx
        )
    }

    func renderToPDF(fonts: PDFFontBook) throws -> PDFReportRenderOutput {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw LedgerExportError.pdfRenderFailed("无法创建 PDF 数据消费者。")
        }
        var mediaBox = CGRect(
            x: 0,
            y: 0,
            width: metrics.pageWidth,
            height: metrics.pageHeight
        )
        let auxiliaryInfo: [CFString: Any] = [
            kCGPDFContextTitle: document.title,
            kCGPDFContextAuthor: "Ledger",
            kCGPDFContextCreator: "Ledger PDFReportRenderer (CoreGraphics + CoreText)",
            kCGPDFContextSubject: document.documentSubject,
            kCGPDFContextKeywords: "Ledger, PDF, 财务报表",
        ]
        guard let ctx = CGContext(
            consumer: consumer,
            mediaBox: &mediaBox,
            auxiliaryInfo as CFDictionary
        ) else {
            throw LedgerExportError.pdfRenderFailed("无法创建 PDF 图形上下文。")
        }

        let pageCount = pages.count
        for (index, page) in pages.enumerated() {
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.setFillColor(PDFPalette.white.cgColor)
            ctx.fill(mediaBox)
            drawPageChrome(pageIndex: index, pageCount: pageCount, ctx: ctx)
            for op in page.ops {
                draw(op, ctx: ctx)
            }
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()

        let bytes = data as Data
        guard bytes.count > 100 else {
            throw LedgerExportError.pdfRenderFailed("PDF 数据为空。")
        }
        return PDFReportRenderOutput(
            data: bytes,
            pageCount: pageCount,
            fontPostScriptName: fonts.regularName,
            fontFallbackUsed: fonts.fallbackUsed
        )
    }
}
