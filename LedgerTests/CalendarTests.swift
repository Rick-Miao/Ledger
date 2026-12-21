import Foundation
import Testing
@testable import LedgerCore

@Suite("报表日历、半开区间与时间桶")
struct CalendarTests {
    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func nyCalendar() throws -> ReportingCalendar {
        try ReportingCalendar(timeZoneID: "America/New_York", firstWeekday: 1)
    }

    @Test("区间左闭右开与日期预设")
    func halfOpenRanges() throws {
        let calendar = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2)
        let now = utcDate(2026, 6, 15, 12)
        let month = try #require(try calendar.dateRange(preset: .month, now: now))
        #expect(month.start == utcDate(2026, 6, 1))
        #expect(month.end == utcDate(2026, 7, 1))
        #expect(month.contains(month.start))
        #expect(!month.contains(month.end))
        #expect(!month.contains(month.start.addingTimeInterval(-0.001)))
        #expect(month.isValid)

        let day = try #require(try calendar.dateRange(preset: .today, now: now))
        #expect(day.start == utcDate(2026, 6, 15))
        #expect(day.end == utcDate(2026, 6, 16))

        let week = try #require(try calendar.dateRange(preset: .week, now: now))
        #expect(week.start == utcDate(2026, 6, 15)) // Monday
        #expect(week.end == utcDate(2026, 6, 22))

        let year = try #require(try calendar.dateRange(preset: .year, now: now))
        #expect(year.start == utcDate(2026, 1, 1))
        #expect(year.end == utcDate(2027, 1, 1))

        #expect(try calendar.dateRange(preset: .all, now: now) == nil)
        let custom = DateRange(start: utcDate(2026, 2, 1), end: utcDate(2026, 2, 10))
        #expect(try calendar.dateRange(preset: .custom, now: now, custom: custom) == custom)
        #expect(throws: ReportingCalendarError.invalidRange) {
            _ = try calendar.dateRange(preset: .custom, now: now, custom: DateRange(start: custom.end, end: custom.start))
        }
    }

    @Test("周起始日遵循 firstWeekday 设置")
    func firstWeekday() throws {
        let monday = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2)
        // 2026-06-17 is Wednesday
        #expect(monday.startOfWeek(containing: utcDate(2026, 6, 17, 9)) == utcDate(2026, 6, 15))
        let sunday = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 1)
        #expect(sunday.startOfWeek(containing: utcDate(2026, 6, 17, 9)) == utcDate(2026, 6, 14))
        #expect(monday.weekdaySymbols == ["一", "二", "三", "四", "五", "六", "日"])
        #expect(sunday.weekdaySymbols.first == "日")
        #expect(throws: ReportingCalendarError.invalidFirstWeekday(0)) {
            _ = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 0)
        }
        #expect(throws: ReportingCalendarError.invalidTimeZone("Mars/Olympus")) {
            _ = try ReportingCalendar(timeZoneID: "Mars/Olympus", firstWeekday: 2)
        }
    }

    @Test("月长、闰年与月网格")
    func monthAndLeap() throws {
        let cal = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2)
        #expect(cal.end(of: .month, containing: utcDate(2026, 1, 10)) == utcDate(2026, 2, 1))
        #expect(cal.end(of: .month, containing: utcDate(2024, 2, 1)) == utcDate(2024, 3, 1))
        #expect(cal.end(of: .year, containing: utcDate(2024, 2, 29)) == utcDate(2025, 1, 1))

        let feb2024 = cal.monthGrid(for: utcDate(2024, 2, 10))
        #expect(feb2024.days.count == 29)
        #expect(feb2024.leadingBlankCount == 3) // 2024-02-01 Thursday, Monday-first => 3 blanks
        let feb2026 = cal.monthGrid(for: utcDate(2026, 2, 10))
        #expect(feb2026.days.count == 28)
        #expect(feb2026.days.first == utcDate(2026, 2, 1))
        #expect(feb2026.days.last == utcDate(2026, 2, 28))
    }

    @Test("报表时区决定交易日：同一 UTC 时刻可属于不同日期")
    func timeZoneDayBoundary() throws {
        let instant = utcDate(2026, 1, 1, 0, 30)
        let shanghai = try ReportingCalendar(timeZoneID: "Asia/Shanghai", firstWeekday: 1)
        let losAngeles = try ReportingCalendar(timeZoneID: "America/Los_Angeles", firstWeekday: 1)
        #expect(shanghai.dayKey(for: instant) == "2026-01-01")
        #expect(losAngeles.dayKey(for: instant) == "2025-12-31")
        #expect(shanghai.startOfDay(instant) == utcDate(2025, 12, 31, 16))
        #expect(losAngeles.startOfDay(instant) == utcDate(2025, 12, 31, 8))
    }

    @Test("T32 夏令时日的长度与日桶不使用固定 86400 秒")
    func dstDayLengths() throws {
        let ny = try nyCalendar()
        let spring = utcDate(2026, 3, 8, 5) // 2026-03-08 00:00 EST
        let springEnd = ny.end(of: .day, containing: spring)
        #expect(springEnd == utcDate(2026, 3, 9, 4)) // 23:00 local next day = 04:00Z
        #expect(springEnd.timeIntervalSince(spring) == 23 * 3600)

        let fall = utcDate(2026, 11, 1, 4) // 2026-11-01 00:00 EDT
        let fallEnd = ny.end(of: .day, containing: fall)
        #expect(fallEnd == utcDate(2026, 11, 2, 5))
        #expect(fallEnd.timeIntervalSince(fall) == 25 * 3600)

        let range = DateRange(start: spring, end: springEnd)
        let buckets = try ny.buckets(in: range, unit: .day)
        #expect(buckets.count == 1)
        #expect(buckets[0].duration == 23 * 3600)
        #expect(ny.dayKey(for: springEnd.addingTimeInterval(-1)) == "2026-03-08")
        #expect(ny.dayKey(for: springEnd) == "2026-03-09")
    }

    @Test("趋势桶按真实边界生成并裁剪首尾")
    func bucketing() throws {
        let cal = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2)
        let jan = DateRange(start: utcDate(2026, 1, 1), end: utcDate(2026, 4, 1))
        let months = try cal.buckets(in: jan, unit: .month)
        #expect(months.count == 3)
        #expect(months[0] == DateRange(start: utcDate(2026, 1, 1), end: utcDate(2026, 2, 1)))
        #expect(months[2] == DateRange(start: utcDate(2026, 3, 1), end: utcDate(2026, 4, 1)))

        // 周三开始的自定义区间：首周桶裁剪到周日结束。
        let partial = DateRange(start: utcDate(2026, 3, 4, 15), end: utcDate(2026, 3, 18, 10))
        let weeks = try cal.buckets(in: partial, unit: .week)
        #expect(weeks.count == 3)
        #expect(weeks[0].start == utcDate(2026, 3, 4, 15))
        #expect(weeks[0].end == utcDate(2026, 3, 9))
        #expect(weeks[1] == DateRange(start: utcDate(2026, 3, 9), end: utcDate(2026, 3, 16)))
        #expect(weeks[2] == DateRange(start: utcDate(2026, 3, 16), end: utcDate(2026, 3, 18, 10)))
        #expect(weeks.reduce(0) { $0 + $1.duration } == partial.duration)

        #expect(throws: ReportingCalendarError.invalidRange) {
            _ = try cal.buckets(in: DateRange(start: jan.end, end: jan.start), unit: .day)
        }
        #expect(throws: ReportingCalendarError.tooManyBuckets(maximum: 2)) {
            _ = try cal.buckets(in: jan, unit: .day, maximum: 2)
        }
        #expect(cal.autoGranularity(for: DateRange(start: utcDate(2026, 6, 1), end: utcDate(2026, 6, 16))) == .day)
        #expect(cal.autoGranularity(for: jan) == .month)
    }

    @Test("dayRange(from:through:) 含首尾日并转换为右开")
    func inclusiveDayRange() throws {
        let cal = try ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2)
        let range = try #require(cal.dayRange(from: utcDate(2026, 5, 3), through: utcDate(2026, 5, 5)))
        #expect(range.start == utcDate(2026, 5, 3))
        #expect(range.end == utcDate(2026, 5, 6))
        #expect(range.contains(utcDate(2026, 5, 5, 23, 59)))
        #expect(!range.contains(utcDate(2026, 5, 6)))
    }
}
