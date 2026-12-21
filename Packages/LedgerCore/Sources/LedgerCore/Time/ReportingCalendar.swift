import Foundation

public enum ReportingCalendarError: Error, LocalizedError, Equatable, Sendable {
    case invalidTimeZone(String)
    case invalidFirstWeekday(Int)
    case invalidRange
    case tooManyBuckets(maximum: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidTimeZone(let id):
            return "无法识别报表时区：\(id)"
        case .invalidFirstWeekday(let value):
            return "每周起始日设置无效：\(value)"
        case .invalidRange:
            return "时间区间无效：起点必须早于终点"
        case .tooManyBuckets(let maximum):
            return "所选时间粒度过细（最多 \(maximum) 个分段），请选择更粗的粒度"
        }
    }
}

public enum DateRangePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case today
    case week
    case month
    case year
    case custom
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: return "今日"
        case .week: return "本周"
        case .month: return "本月"
        case .year: return "本年"
        case .custom: return "自定义"
        case .all: return "全部"
        }
    }
}

public enum DateBucketUnit: String, Codable, CaseIterable, Sendable, Identifiable {
    case day
    case week
    case month
    case year

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        }
    }
}

/// 左闭右开区间 `[start, end)`。所有账单/预算/统计查询统一使用它。
public struct DateRange: Codable, Equatable, Hashable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public var isValid: Bool { start < end }
    public var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// 判断时刻是否落在 `[start, end)`。
    public func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }

    public func clamped(to other: DateRange) -> DateRange? {
        let lower = max(start, other.start)
        let upper = min(end, other.end)
        guard lower < upper else { return nil }
        return DateRange(start: lower, end: upper)
    }
}

public struct ReportingCalendar: Equatable, Sendable {
    public let timeZoneID: String
    public let firstWeekday: Int

    public init(timeZoneID: String, firstWeekday: Int = 2) throws {
        guard TimeZone(identifier: timeZoneID) != nil else {
            throw ReportingCalendarError.invalidTimeZone(timeZoneID)
        }
        guard (1...7).contains(firstWeekday) else {
            throw ReportingCalendarError.invalidFirstWeekday(firstWeekday)
        }
        self.timeZoneID = timeZoneID
        self.firstWeekday = firstWeekday
    }

    /// 首次安装使用设备时区与设备的每周起始日；不把当前时区写死为固定值。
    public static func deviceDefault(now: Date = Date()) -> ReportingCalendar {
        let first = Calendar.current.firstWeekday
        return (try? ReportingCalendar(timeZoneID: TimeZone.current.identifier, firstWeekday: first))
            ?? (try! ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2))
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 0)!
    }

    public var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = timeZone
        value.firstWeekday = firstWeekday
        value.minimumDaysInFirstWeek = 4
        value.locale = Locale(identifier: "zh_CN")
        return value
    }

    /// 用于数据库/导出的稳定日历（时区无关，仅做日期分量）。
    public static var gregorianUTC: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.locale = Locale(identifier: "en_US_POSIX")
        return value
    }

    // MARK: - Boundaries

    public func startOfDay(_ date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    public func startOfWeek(containing date: Date) -> Date {
        let cal = calendar
        let dayStart = cal.startOfDay(for: date)
        let weekday = cal.component(.weekday, from: dayStart)
        let offset = (weekday - firstWeekday + 7) % 7
        return cal.date(byAdding: .day, value: -offset, to: dayStart) ?? dayStart
    }

    public func startOfMonth(containing date: Date) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: DateComponents(year: components.year, month: components.month, day: 1)) ?? startOfDay(date)
    }

    public func startOfYear(containing date: Date) -> Date {
        let year = calendar.component(.year, from: date)
        return calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? startOfDay(date)
    }

    public func start(of unit: DateBucketUnit, containing date: Date) -> Date {
        switch unit {
        case .day: return startOfDay(date)
        case .week: return startOfWeek(containing: date)
        case .month: return startOfMonth(containing: date)
        case .year: return startOfYear(containing: date)
        }
    }

    public func end(of unit: DateBucketUnit, containing date: Date) -> Date {
        let cal = calendar
        let start = start(of: unit, containing: date)
        switch unit {
        case .day:
            return cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        case .week:
            return cal.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        case .month:
            return cal.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86_400)
        case .year:
            return cal.date(byAdding: .year, value: 1, to: start) ?? start.addingTimeInterval(366 * 86_400)
        }
    }

    /// 将“起止日期（含两端）”转成 `[startOfDay(start), startOfDay(end) + 1 day)`。
    public func dayRange(from: Date, through: Date) -> DateRange? {
        let cal = calendar
        let lower = cal.startOfDay(for: min(from, through))
        let upperDay = cal.startOfDay(for: max(from, through))
        guard let upper = cal.date(byAdding: .day, value: 1, to: upperDay) else { return nil }
        return DateRange(start: lower, end: upper)
    }

    /// “当日”半开区间。
    public func dayRange(containing date: Date) -> DateRange {
        let start = startOfDay(date)
        return DateRange(start: start, end: end(of: .day, containing: date))
    }

    /// 预设范围；`all` 返回 nil，由调用方用实际数据边界决定。自定义范围原样返回并校验。
    public func dateRange(
        preset: DateRangePreset,
        now: Date,
        custom: DateRange? = nil
    ) throws -> DateRange? {
        switch preset {
        case .today:
            return dayRange(containing: now)
        case .week:
            let start = startOfWeek(containing: now)
            guard let end = calendar.date(byAdding: .day, value: 7, to: start) else {
                throw ReportingCalendarError.invalidRange
            }
            return DateRange(start: start, end: end)
        case .month:
            let start = startOfMonth(containing: now)
            guard let end = calendar.date(byAdding: .month, value: 1, to: start) else {
                throw ReportingCalendarError.invalidRange
            }
            return DateRange(start: start, end: end)
        case .year:
            let start = startOfYear(containing: now)
            guard let end = calendar.date(byAdding: .year, value: 1, to: start) else {
                throw ReportingCalendarError.invalidRange
            }
            return DateRange(start: start, end: end)
        case .custom:
            guard let custom, custom.isValid else { throw ReportingCalendarError.invalidRange }
            return custom
        case .all:
            return nil
        }
    }

    /// 按日历真实边界分桶，首尾桶按区间裁剪；绝不按固定 86400 秒累计。
    public func buckets(
        in range: DateRange,
        unit: DateBucketUnit,
        maximum: Int = 5000
    ) throws -> [DateRange] {
        guard range.isValid else { throw ReportingCalendarError.invalidRange }
        guard maximum > 0 else { throw ReportingCalendarError.tooManyBuckets(maximum: maximum) }
        var result: [DateRange] = []
        var cursor = range.start
        while cursor < range.end {
            if result.count >= maximum { throw ReportingCalendarError.tooManyBuckets(maximum: maximum) }
            let naturalEnd = end(of: unit, containing: cursor)
            let next = min(naturalEnd, range.end)
            guard next > cursor else { throw ReportingCalendarError.invalidRange }
            result.append(DateRange(start: cursor, end: next))
            cursor = next
        }
        return result
    }

    public func autoGranularity(for range: DateRange) -> DateBucketUnit {
        let days = max(1, range.duration / 86_400)
        if days <= 45 { return .day }
        // 75 天以上默认按月聚合；约三个月的自定义区间会用月桶，避免出现十几个周桶的拥挤图表。
        if days <= 75 { return .week }
        if days <= 365 * 3 + 1 { return .month }
        return .year
    }

    // MARK: - Labels and grids

    /// 稳定日键 `yyyy-MM-dd`（报表时区）。用于按日分组，不用来持久化事实。
    public func dayKey(for date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func monthKey(for date: Date) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    public func dayTitle(_ date: Date) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    public func shortDateTitle(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    public func compactDayTitle(_ date: Date) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return String(format: "%02d/%02d", c.month ?? 0, c.day ?? 0)
    }

    public func bucketTitle(_ range: DateRange, unit: DateBucketUnit) -> String {
        let start = range.start
        let c = calendar.dateComponents([.year, .month, .day], from: start)
        switch unit {
        case .day: return "\(c.month ?? 0)/\(c.day ?? 0)"
        case .week: return "\(c.month ?? 0)/\(c.day ?? 0) 周"
        case .month: return "\(c.year ?? 0)/\(c.month ?? 0)"
        case .year: return "\(c.year ?? 0)年"
        }
    }

    /// 返回该月每一天（报表时区零点）以及月初前需要留空的格数。
    public func monthGrid(for date: Date) -> (days: [Date], leadingBlankCount: Int) {
        let cal = calendar
        let monthStart = startOfMonth(containing: date)
        guard let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart) else {
            return ([], 0)
        }
        let weekday = cal.component(.weekday, from: monthStart)
        let leading = (weekday - firstWeekday + 7) % 7
        var days: [Date] = []
        var cursor = monthStart
        while cursor < monthEnd {
            days.append(cursor)
            guard let next = cal.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return (days, leading)
    }

    /// 以报表时区的 `weekday` 顺序返回 7 个列标题。
    public var weekdaySymbols: [String] {
        let symbols = ["日", "一", "二", "三", "四", "五", "六"]
        let start = max(1, min(7, firstWeekday)) - 1
        return (0..<7).map { symbols[(start + $0) % 7] }
    }

    public func addingDays(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    public func addingMonths(_ months: Int, to date: Date) -> Date {
        calendar.date(byAdding: .month, value: months, to: date) ?? date
    }

    public func date(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }
}
