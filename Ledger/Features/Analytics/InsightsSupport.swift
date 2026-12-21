import SwiftUI
import Foundation
import Charts
import LedgerCore

// MARK: - 共用格式化
//
// 说明：Statistics / Budgets / Savings 三个 Feature 共用本文件中的展示组件。
// 所有类型均以 `Insights` 前缀命名，避免与其他 Feature 的同名辅助类型冲突。
// 金额隐私遮罩在本 Feature 内自实现：只读 `AppServices.isAmountHidden`，
// 不依赖 SharedUI，也不允许图表、轴、标签、占比或可达性文案泄露任何被遮罩数值。

enum InsightsFormat {
    /// 遮罩时的安全占位（不含任何数字）。
    static let maskedShort = "•••"
    static let maskedAmount = "••••"

    /// 带币种符号的遮罩占位；不泄露数值。
    static func hiddenAmount(currencyCode: String) -> String {
        CurrencyCatalog.displayCurrency(for: currencyCode).symbol + maskedAmount
    }

    /// 金额展示文本。遮罩时仅显示币种符号 + 圆点。
    static func amount(
        minor: Int64,
        currencyCode: String,
        isHidden: Bool,
        signed: Bool = false,
        showPlus: Bool = false,
        includeCode: Bool = false
    ) -> String {
        if isHidden { return hiddenAmount(currencyCode: currencyCode) }
        return CurrencyCatalog.format(
            minor: minor,
            currencyCode: currencyCode,
            showSign: signed,
            showPlus: showPlus,
            includeCode: includeCode
        )
    }

    /// VoiceOver 金额读法；遮罩时统一读“金额已隐藏”，不包含任何数值。
    static func amountAccessibilityLabel(
        minor: Int64,
        currencyCode: String,
        isHidden: Bool,
        signed: Bool = false
    ) -> String {
        if isHidden { return "金额已隐藏" }
        return CurrencyCatalog.accessibilityText(minor: minor, currencyCode: currencyCode, signed: signed)
    }

    /// 把百分数（25.0 表示 25%）格式化为 "25.0%"；nil 返回“不适用”。
    static func percentage(_ percent: Decimal?, fractionDigits: Int = 1, isHidden: Bool = false) -> String {
        if isHidden { return maskedShort }
        guard let percent else { return "不适用" }
        return percentageText(percent, fractionDigits: fractionDigits)
    }

    /// 百分数（25.0 表示 25%）的纯数字文本，不附加“不适用”语义。
    static func percentageText(_ percent: Decimal, fractionDigits: Int = 1) -> String {
        var scaled = percent
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, fractionDigits, .plain)
        var body = NSDecimalNumber(decimal: rounded).stringValue
        if fractionDigits > 0 {
            if let dot = body.firstIndex(of: ".") {
                let current = body.distance(from: body.index(after: dot), to: body.endIndex)
                if current < fractionDigits {
                    body += String(repeating: "0", count: fractionDigits - current)
                }
            } else {
                body += "." + String(repeating: "0", count: fractionDigits)
            }
        }
        return body + "%"
    }

    /// 变化率文本（0.5 表示 +50%）；上期为 0 → “不适用”；遮罩 → “•••”。
    static func changeRateText(_ rate: Decimal?, isHidden: Bool) -> String {
        if isHidden { return maskedShort }
        guard let rate else { return PeriodComparisonMetric.notApplicableText }
        var scaled = rate * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 1, .plain)
        if rounded == 0 { return "0.0%" }
        let body = NSDecimalNumber(decimal: rounded).stringValue
        let padded = body.contains(".") ? body : body + ".0"
        return rounded > 0 ? "+" + padded + "%" : padded + "%"
    }

    /// 把 `BudgetPeriodView` / `SavingsGoalView` 的万分比进度转换为展示百分比文本。
    static func basisPointsText(_ basisPoints: Int?, isHidden: Bool) -> String {
        if isHidden { return maskedShort }
        guard let basisPoints else { return "不适用" }
        return percentageText(Decimal(basisPoints) / 100, fractionDigits: 1)
    }

    /// 时间戳：2026年12月21日 18:17（报表时区）。
    static func timestamp(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日 \(String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))"
    }

    /// 半开区间 `[start, end)` 的直观展示：把排他终点换算为“含当天”的最后一天。
    /// 同日区间显示为单日；空区间明确标注。
    static func dateRange(_ range: DateRange, calendar: ReportingCalendar, includeTime: Bool = false) -> String {
        guard range.start < range.end else {
            return "\(calendar.shortDateTitle(range.start))（空区间）"
        }
        let inclusiveEnd = range.end.addingTimeInterval(-1)
        let startDay = calendar.startOfDay(range.start)
        let endDay = calendar.startOfDay(inclusiveEnd)
        let startText = calendar.shortDateTitle(range.start)

        // 带时间的区间（如“截至相同进度”）优先展示真实排他终点：非零点则写“（终点不含）”。
        if includeTime {
            let endParts = calendar.calendar.dateComponents([.hour, .minute, .second], from: range.end)
            let endIsMidnight = (endParts.hour ?? 0) == 0 && (endParts.minute ?? 0) == 0 && (endParts.second ?? 0) == 0
            if !endIsMidnight {
                let startWithTime = "\(startText) \(timeText(range.start, calendar: calendar))"
                let endWithTime = "\(calendar.shortDateTitle(range.end)) \(timeText(range.end, calendar: calendar))"
                return "\(startWithTime) 至 \(endWithTime)（终点不含）"
            }
        }

        if startDay == endDay {
            return startText
        }
        return "\(startText) – \(calendar.shortDateTitle(inclusiveEnd))"
    }

    static func timeText(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// 区间说明（左闭右开、报表时区）。
    static func rangeFootnote(_ range: DateRange, calendar: ReportingCalendar) -> String {
        "区间：\(dateRange(range, calendar: calendar))（报表时区 \(calendar.timeZoneID)，左闭右开，终点不含）"
    }

    /// 取一个金额输入字符串的规范十进制（用于快速填入上限）。
    static func decimalString(minor: Int64, currencyCode: String) -> String {
        CurrencyCatalog.decimalString(minor: minor, currencyCode: currencyCode)
    }

    /// 把用户输入的百分比阈值（如 "80, 100" / "80.5"）解析为整数 basis points（80% → 8000）。
    /// 全程整数运算，不经过浮点；非法输入返回 nil 并给出中文原因。
    static func parseThresholdBasisPoints(_ raw: String) -> Result<[Int], InsightsInputError> {
        let normalized = raw
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "；", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: " ", with: ",")
            .replacingOccurrences(of: "\n", with: ",")
            .replacingOccurrences(of: "％", with: "")
            .replacingOccurrences(of: "%", with: "")
        let pieces = normalized.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !pieces.isEmpty else {
            return .failure(InsightsInputError("请至少设置一个提醒阈值，例如 80, 100（默认 100%）"))
        }
        var values: [Int] = []
        for piece in pieces {
            let parts = piece.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2, let whole = Int(parts[0]), whole >= 0 else {
                return .failure(InsightsInputError("阈值“\(piece)”格式无效：请输入百分比数字，例如 80 或 100"))
            }
            let fractionRaw = parts.count == 2 ? String(parts[1]) : ""
            guard fractionRaw.allSatisfy({ $0.isNumber }) else {
                return .failure(InsightsInputError("阈值“\(piece)”格式无效：百分比最多保留两位小数"))
            }
            if fractionRaw.count > 2 {
                return .failure(InsightsInputError("阈值“\(piece)”小数过多：百分比最多保留两位小数"))
            }
            let padded = fractionRaw + String(repeating: "0", count: max(0, 2 - fractionRaw.count))
            let fraction = Int(padded) ?? 0
            let basis = whole * 100 + fraction
            guard basis > 0 else {
                return .failure(InsightsInputError("阈值“\(piece)”必须大于 0%"))
            }
            guard basis <= 1_000_000 else {
                return .failure(InsightsInputError("阈值“\(piece)”过大：最多 10000%"))
            }
            values.append(basis)
        }
        let unique = Array(Set(values)).sorted()
        return .success(unique)
    }

    /// 把 basis points 还原为可编辑的百分比字符串（8000 → "80"，8500 → "80.5"）。
    static func thresholdInputText(_ basisPoints: [Int]) -> String {
        let normalized = basisPoints.isEmpty ? [10000] : basisPoints
        return normalized.map { bps -> String in
            let whole = bps / 100
            let rem = bps % 100
            if rem == 0 { return String(whole) }
            if rem % 10 == 0 { return "\(whole).\(rem / 10)" }
            return String(format: "%d.%02d", whole, rem)
        }.joined(separator: ", ")
    }
}

/// 输入校验错误（纯展示；不写回账务）。
struct InsightsInputError: Error, LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - 颜色

extension Color {
    /// 解析 `#RRGGBB` / `RRGGBB` / `#RRGGBBAA`；非法返回 nil。
    init?(insightsHex raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard trimmed.count == 6 || trimmed.count == 8, let value = UInt64(trimmed, radix: 16) else {
            return nil
        }
        let r, g, b, a: Double
        if trimmed.count == 6 {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        } else {
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
            a = Double(value & 0xFF) / 255
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    static func insightsColor(_ hex: String?, fallback: Color = .accentColor) -> Color {
        guard let hex, let parsed = Color(insightsHex: hex) else { return fallback }
        return parsed
    }
}

// MARK: - 加载状态

enum InsightsLoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

// MARK: - 金额文本（隐私遮罩核心组件）

/// 金额展示文本：读取全局 `AppServices.isAmountHidden`。
/// 遮罩时显示“币种符号 + ••••”，VoiceOver 读“金额已隐藏”，不包含任何数值。
struct InsightsAmountText: View {
    @Environment(AppServices.self) private var services

    let minor: Int64
    let currencyCode: String
    var signed: Bool = false
    var showPlus: Bool = false
    var includeCode: Bool = false
    var font: Font = .body
    var fontWeight: Font.Weight? = nil
    var color: Color? = nil
    var lineLimit: Int? = 1

    var body: some View {
        let hidden = services.isAmountHidden
        Text(InsightsFormat.amount(
            minor: minor,
            currencyCode: currencyCode,
            isHidden: hidden,
            signed: signed,
            showPlus: showPlus,
            includeCode: includeCode
        ))
        .font(font)
        .fontWeight(fontWeight)
        .foregroundStyle(color ?? Color.primary)
        .monospacedDigit()
        .lineLimit(lineLimit)
        .minimumScaleFactor(0.75)
        .accessibilityLabel(InsightsFormat.amountAccessibilityLabel(
            minor: minor,
            currencyCode: currencyCode,
            isHidden: hidden,
            signed: signed
        ))
    }
}

/// 百分比文本（份额 / 进度 / 变化率），遮罩时显示“•••”。
struct InsightsPercentText: View {
    @Environment(AppServices.self) private var services

    /// 百分数（25.0 表示 25%）；与 `CategoryStatistic.sharePercent` 口径一致。
    let percent: Decimal?
    var fractionDigits: Int = 1
    var font: Font = .subheadline
    var color: Color = .secondary
    var notApplicableText: String = "不适用"

    var body: some View {
        let hidden = services.isAmountHidden
        Group {
            if hidden {
                Text(InsightsFormat.maskedShort)
                    .accessibilityLabel("占比已隐藏")
            } else if let percent {
                Text(InsightsFormat.percentageText(percent, fractionDigits: fractionDigits))
                    .monospacedDigit()
            } else {
                Text(notApplicableText)
            }
        }
        .font(font)
        .foregroundStyle(color)
    }
}

// MARK: - 卡片 / 标题

struct InsightsCard<Content: View>: View {
    let title: String?
    let systemImage: String?
    let footnote: String?
    let content: Content

    init(_ title: String? = nil, systemImage: String? = nil, footnote: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.footnote = footnote
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            content
            if let footnote {
                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
    }
}

/// 小节标题（用于自定义分组，不放进卡片时）。
struct InsightsSectionTitle: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 空态 / 错误 / 提示 / 加载

struct InsightsEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var actionIdentifier: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, 4)
                    .accessibilityIdentifier(actionIdentifier ?? "")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
    }
}

enum InsightsBannerStyle {
    case info
    case warning
    case error
    case success

    var icon: String {
        switch self {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        case .success: return .green
        }
    }
}

/// 内联提示条（警告 / 错误 / 说明 / 成功）。错误提示不会清空表单输入。
struct InsightsBanner: View {
    let style: InsightsBannerStyle
    let message: String
    var retryTitle: String? = nil
    var onRetry: (() -> Void)? = nil
    var identifier: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: style.icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(style.tint)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retryTitle, let onRetry {
                Button(retryTitle, action: onRetry)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style.tint.opacity(0.35), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bannerAccessibilityPrefix)：\(message)")
        .accessibilityIdentifier(identifier ?? "")
    }

    private var bannerAccessibilityPrefix: String {
        switch style {
        case .info: return "说明"
        case .warning: return "注意"
        case .error: return "错误"
        case .success: return "成功"
        }
    }
}

/// 读取中占位。
struct InsightsLoadingView: View {
    var message: String = "正在载入…"

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 24)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }
}

/// 隐私遮罩下的图表安全占位：不渲染 Chart，不暴露任何金额、轴刻度或可达性数值。
struct InsightsChartPlaceholder: View {
    var height: CGFloat = 190
    var message: String = "金额已隐藏，图表已遮盖"

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemFill))
            VStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }
}

// MARK: - 进度条

/// 展示用进度条：比例只做视觉裁剪（0...1），金额判断一律在引擎内用 Int64 完成。
/// 遮罩时完全不填充，避免泄露比例。
struct InsightsProgressBar: View {
    @Environment(AppServices.self) private var services

    /// 已裁剪到 [0, 1] 的比例。
    let clampedRatio: Double
    var tint: Color = .accentColor
    var height: CGFloat = 10
    var accessibilityLabel: String = "进度"

    var body: some View {
        let hidden = services.isAmountHidden
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.tertiarySystemFill))
                if !hidden {
                    Capsule()
                        .fill(tint)
                        .frame(width: max(0, min(1, clampedRatio)) * geometry.size.width)
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(hidden ? "金额已隐藏" : "\(Int((min(1, max(0, clampedRatio)) * 100).rounded()))%")
    }
}

// MARK: - 小徽标

struct InsightsBadge: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

/// 带边框的轻量可选芯片（用于预设、分类方向等小选择）。
struct InsightsChoiceChip: View {
    let title: String
    let isSelected: Bool
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .background(
                isSelected ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - 半开区间的日期解析（本地时区 / 报表日历）

enum InsightsRangeResolver {
    /// 解析预设范围。`.all` 使用所选币种的实际数据边界：
    /// 起点 = min(最早交易发生日, 最早账户开户日)，终点 = 今天结束（含今天）。
    /// 若该币种没有任何账户与交易，回退为“本月”，保证不出现无边界区间。
    static func resolve(
        preset: DateRangePreset,
        now: Date,
        customStart: Date,
        customEnd: Date,
        calendar: ReportingCalendar,
        transactions: [TransactionAggregate],
        accounts: [Account],
        currencyCode: String
    ) throws -> DateRange {
        switch preset {
        case .today, .week, .month, .year:
            if let range = try calendar.dateRange(preset: preset, now: now) { return range }
            throw ReportingCalendarError.invalidRange
        case .custom:
            let start = calendar.startOfDay(customStart)
            let end = calendar.startOfDay(customEnd)
            guard end >= start else { throw ReportingCalendarError.invalidRange }
            guard let exclusiveEnd = calendar.calendar.date(byAdding: .day, value: 1, to: end) else {
                throw ReportingCalendarError.invalidRange
            }
            return DateRange(start: start, end: exclusiveEnd)
        case .all:
            var candidates: [Date] = []
            for tx in transactions where tx.deletedAt == nil {
                let touches = tx.allocations.contains { $0.currencyCode == currencyCode }
                    || tx.postings.contains { $0.currencyCode == currencyCode }
                if touches { candidates.append(tx.occurredAt) }
            }
            for account in accounts where account.currencyCode == currencyCode {
                candidates.append(account.openingDate)
            }
            let today = calendar.startOfDay(now)
            guard let earliest = candidates.min() else {
                // 无数据：以今天为单日区间，诚实展示零值。
                return calendar.dayRange(containing: now)
            }
            let start = min(calendar.startOfDay(earliest), today)
            let end = calendar.dayRange(containing: now).end
            return DateRange(start: start, end: end)
        }
    }

    /// 历史月/本期区间（用于日历账单轻量摘要，始终取当前自然月）。
    static func currentMonth(now: Date, calendar: ReportingCalendar) -> DateRange {
        (try? calendar.dateRange(preset: .month, now: now)) ?? calendar.dayRange(containing: now)
    }
}
