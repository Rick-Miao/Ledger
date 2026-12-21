import Foundation
import Testing
@testable import LedgerCore

// MARK: - Test fixtures & helpers

private enum Fixtures {
    static let ruleID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static let otherRuleID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    static let accountID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static func draft(note: String = "房租", amountMinor: Int64 = 350_000) -> TransactionDraft {
        TransactionDraft(kind: .expense, note: note, amountMinor: amountMinor, accountID: accountID)
    }

    static func rule(
        id: UUID = Fixtures.ruleID,
        name: String = "房租",
        note: String = "房租",
        frequency: RecurrenceUnit,
        interval: Int = 1,
        anchor: Date,
        timeZoneID: String = "UTC",
        endDate: Date? = nil,
        mode: RecurrenceMode = .automatic,
        isEnabled: Bool = true
    ) -> RecurringRule {
        RecurringRule(
            id: id,
            name: name,
            templateSnapshot: draft(note: note),
            frequency: frequency,
            interval: interval,
            anchorDate: anchor,
            timeZoneID: timeZoneID,
            endDate: endDate,
            mode: mode,
            isEnabled: isEnabled,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}

private func utcDate(
    _ year: Int, _ month: Int, _ day: Int,
    _ hour: Int = 9, _ minute: Int = 0, _ second: Int = 0
) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func localDate(
    _ timeZoneID: String,
    _ year: Int, _ month: Int, _ day: Int,
    _ hour: Int = 9, _ minute: Int = 0, _ second: Int = 0
) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZoneID)!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

/// 规则时区下的本地时间标签，例如 "2026-02-28 09:00"。
private func localLabel(_ date: Date, timeZoneID: String) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZoneID)!
    let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(
        format: "%04d-%02d-%02d %02d:%02d",
        components.year ?? 0, components.month ?? 0, components.day ?? 0,
        components.hour ?? 0, components.minute ?? 0
    )
}

/// 用 ReportingCalendar 取报表时区下的日键，验证跨时区同日边界。
private func dayKey(_ date: Date, timeZoneID: String) -> String {
    let reporting = try! ReportingCalendar(timeZoneID: timeZoneID, firstWeekday: 2)
    return reporting.dayKey(for: date)
}

private func engineError<T>(_ body: () throws -> T) -> RecurringEngineError? {
    do {
        _ = try body()
        return nil
    } catch let error as RecurringEngineError {
        return error
    } catch {
        return nil
    }
}

private func dueDates(_ rule: RecurringRule, through: Date, limit: Int = 500) throws -> [Date] {
    try RecurringEngine.occurrences(for: rule, through: through, limit: limit).occurrences.map(\.scheduledAt)
}

// MARK: - Occurrence identity

@Suite("RecurringEngine 周期日程与幂等")
struct RecurringEngineTests {

    @Test("occurrence key = ruleUUID(小写)|scheduledAtUTC 毫秒，跨调用稳定且可解析")
    func occurrenceKeyFormatAndParsing() {
        let ruleID = Fixtures.ruleID
        let date = Date(timeIntervalSince1970: 1_800_000_000.123)
        let key = RecurringEngine.occurrenceKey(ruleID: ruleID, scheduledAt: date)
        #expect(key == "11111111-2222-3333-4444-555555555555|1800000000123")
        #expect(RecurringEngine.utcMilliseconds(date) == 1_800_000_000_123)
        #expect(RecurringEngine.occurrenceKey(ruleID: ruleID, scheduledAt: date) == key)
        #expect(RecurringEngine.ruleID(fromOccurrenceKey: key) == ruleID)
        #expect(RecurringEngine.scheduledAt(fromOccurrenceKey: key) == Date(timeIntervalSince1970: 1_800_000_000.123))

        // 规则 UUID 参与 key：不同规则同一时刻必不同；同一规则相差 1ms 必不同。
        let otherKey = RecurringEngine.occurrenceKey(ruleID: Fixtures.otherRuleID, scheduledAt: date)
        #expect(otherKey != key)
        let nextMillisecond = RecurringEngine.occurrenceKey(ruleID: ruleID, scheduledAt: date.addingTimeInterval(0.001))
        #expect(nextMillisecond != key)

        // 毫秒四舍五入口径与 BudgetPeriodKey 一致。
        #expect(RecurringEngine.utcMilliseconds(Date(timeIntervalSince1970: 1_800_000_000.1236)) == 1_800_000_000_124)
        #expect(RecurringEngine.utcMilliseconds(Date(timeIntervalSince1970: 1_800_000_000.1234)) == 1_800_000_000_123)

        // 非法 key 不 crash，返回 nil。
        #expect(RecurringEngine.ruleID(fromOccurrenceKey: "not-a-key") == nil)
        #expect(RecurringEngine.ruleID(fromOccurrenceKey: "\(ruleID.uuidString)|abc") == nil)
        #expect(RecurringEngine.scheduledAt(fromOccurrenceKey: "\(ruleID.uuidString)|abc") == nil)
        #expect(RecurringEngine.scheduledAt(fromOccurrenceKey: "missing-separator") == nil)
        #expect(RecurringEngine.scheduledAt(fromOccurrenceKey: "\(ruleID.uuidString)|1000|extra") == nil)
    }

    @Test("交易逻辑 ID / 事件 ID 由 occurrence key 确定性派生")
    func deterministicIdentifiers() throws {
        let ruleID = Fixtures.ruleID
        let anchor = utcDate(2026, 1, 31, 9)
        let key = RecurringEngine.occurrenceKey(ruleID: ruleID, scheduledAt: anchor)

        let transactionID = RecurringEngine.transactionID(forOccurrenceKey: key)
        #expect(transactionID == RecurringEngine.transactionID(forOccurrenceKey: key))
        #expect(transactionID == DeterministicID.uuid("recurring.transaction|\(key)"))
        #expect(transactionID != RecurringEngine.transactionID(forOccurrenceKey: "\(key)0"))
        #expect(RecurringEngine.transactionID(ruleID: ruleID, scheduledAt: anchor) == transactionID)

        let resultEventID = RecurringEngine.occurrenceEventID(forOccurrenceKey: key, kind: .result)
        #expect(resultEventID == DeterministicID.uuid("recurring.event|\(key)|result"))
        #expect(resultEventID != RecurringEngine.occurrenceEventID(forOccurrenceKey: key, kind: .skip))

        #expect(RecurringEngine.notificationDedupKey(forOccurrenceKey: key) == "recurring.due|\(key)")

        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let occurrence = try RecurringEngine.occurrence(for: rule, index: 0)
        #expect(occurrence.occurrenceKey == key)
        #expect(occurrence.deterministicTransactionID == transactionID)

        // 两套完全独立构造的同等规则（模拟两台设备）得到相同 key 与相同交易 ID。
        let deviceA = Fixtures.rule(id: ruleID, frequency: .monthly, anchor: anchor)
        let deviceB = Fixtures.rule(id: ruleID, frequency: .monthly, anchor: anchor)
        let a = try RecurringEngine.occurrences(for: deviceA, through: utcDate(2026, 3, 31, 23)).occurrences
        let b = try RecurringEngine.occurrences(for: deviceB, through: utcDate(2026, 3, 31, 23)).occurrences
        #expect(a.map(\.occurrenceKey) == b.map(\.occurrenceKey))
        #expect(a.map(\.deterministicTransactionID) == b.map(\.deterministicTransactionID))
        #expect(Set(a.map(\.deterministicTransactionID)).count == a.count)
    }

    // MARK: T14 monthly 31st / leap year

    @Test("T14：每月 31 日锚点，非闰年 1/31 → 2/28 → 3/31，各一次且恢复锚点日")
    func monthly31NonLeapYear() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let through = utcDate(2026, 4, 30, 9)

        let page = try RecurringEngine.occurrences(for: rule, through: through)
        #expect(page.occurrences.map(\.scheduledAt) == [
            utcDate(2026, 1, 31, 9),
            utcDate(2026, 2, 28, 9),
            utcDate(2026, 3, 31, 9),
            utcDate(2026, 4, 30, 9),
        ])
        #expect(page.occurrences.map(\.index) == [0, 1, 2, 3])
        #expect(page.totalDueCount == 4)
        #expect(page.remainingCount == 0)
        #expect(!page.isTruncated)

        // 边界时刻：到期时刻含等号；早 1 秒不算到期。
        #expect(try RecurringEngine.occurrenceCount(for: rule, through: utcDate(2026, 2, 28, 8, 59, 59)) == 1)
        #expect(try RecurringEngine.occurrenceCount(for: rule, through: utcDate(2026, 2, 28, 9, 0, 0)) == 2)
        #expect(try RecurringEngine.occurrenceCount(for: rule, through: utcDate(2026, 3, 30, 23, 59, 59)) == 2)
        #expect(try RecurringEngine.occurrenceCount(for: rule, through: utcDate(2026, 3, 31, 9, 0, 0)) == 3)

        // 2 月只有 28 天、3 月恢复 31 日；不会出现 2/31 或 3/28 之类的漂移。
        #expect(try RecurringEngine.occurrence(for: rule, index: 1).scheduledAt == utcDate(2026, 2, 28, 9))
        #expect(try RecurringEngine.occurrence(for: rule, index: 2).scheduledAt == utcDate(2026, 3, 31, 9))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 3, 28, 12), rule: rule)))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 31, 12), rule: rule))
    }

    @Test("闰年：1/31 → 2/29 → 3/31；2/29 年度锚点在平年取 2/28、闰年恢复 2/29")
    func leapYearClampingAndRestore() throws {
        // 2028 是闰年：月度 31 日锚点在 2 月夹到 29 日，3 月恢复 31 日。
        let monthly = Fixtures.rule(frequency: .monthly, anchor: utcDate(2028, 1, 31, 9))
        #expect(try dueDates(monthly, through: utcDate(2028, 4, 30, 23)) == [
            utcDate(2028, 1, 31, 9),
            utcDate(2028, 2, 29, 9),
            utcDate(2028, 3, 31, 9),
            utcDate(2028, 4, 30, 9),
        ])

        // 2027（平年）2 月仍为 28 日。
        let monthly2027 = Fixtures.rule(frequency: .monthly, anchor: utcDate(2027, 1, 31, 9))
        #expect(try dueDates(monthly2027, through: utcDate(2027, 3, 31, 9)) == [
            utcDate(2027, 1, 31, 9),
            utcDate(2027, 2, 28, 9),
            utcDate(2027, 3, 31, 9),
        ])

        // 2/29 年度锚点：平年 2/28，闰年 2/29（不会漂到 3 月）。
        let yearly = Fixtures.rule(frequency: .yearly, anchor: utcDate(2024, 2, 29, 9))
        let years = try dueDates(yearly, through: utcDate(2029, 12, 31, 23))
        #expect(years == [
            utcDate(2024, 2, 29, 9),
            utcDate(2025, 2, 28, 9),
            utcDate(2026, 2, 28, 9),
            utcDate(2027, 2, 28, 9),
            utcDate(2028, 2, 29, 9),
            utcDate(2029, 2, 28, 9),
        ])
        #expect(years.allSatisfy { localLabel($0, timeZoneID: "UTC").hasPrefix("20") && localLabel($0, timeZoneID: "UTC").contains("-02-") })
        #expect(try RecurringEngine.occurs(on: utcDate(2024, 2, 29, 0, 1), rule: yearly))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2024, 2, 28, 12), rule: yearly)))
        #expect(try RecurringEngine.occurs(on: utcDate(2025, 2, 28, 12), rule: yearly))
        #expect(try RecurringEngine.occurs(on: utcDate(2028, 2, 29, 23, 59), rule: yearly))
    }

    // MARK: interval N

    @Test("interval N：daily / weekly / monthly / yearly 的 N 倍步进")
    func intervalN() throws {
        let daily = Fixtures.rule(frequency: .daily, interval: 3, anchor: utcDate(2026, 1, 1, 9))
        #expect(try dueDates(daily, through: utcDate(2026, 1, 10, 23)) == [
            utcDate(2026, 1, 1, 9), utcDate(2026, 1, 4, 9), utcDate(2026, 1, 7, 9), utcDate(2026, 1, 10, 9),
        ])
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 1, 10, 9), rule: daily)?.scheduledAt == utcDate(2026, 1, 13, 9))

        let weekly = Fixtures.rule(frequency: .weekly, interval: 2, anchor: utcDate(2026, 1, 7, 9)) // 周三
        #expect(try dueDates(weekly, through: utcDate(2026, 1, 27, 23)) == [
            utcDate(2026, 1, 7, 9), utcDate(2026, 1, 21, 9),
        ])
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 1, 21, 9), rule: weekly)?.scheduledAt == utcDate(2026, 2, 4, 9))

        let monthly = Fixtures.rule(frequency: .monthly, interval: 3, anchor: utcDate(2026, 1, 31, 9))
        #expect(try dueDates(monthly, through: utcDate(2027, 2, 1, 0)) == [
            utcDate(2026, 1, 31, 9),
            utcDate(2026, 4, 30, 9),
            utcDate(2026, 7, 31, 9),
            utcDate(2026, 10, 31, 9),
            utcDate(2027, 1, 31, 9),
        ])
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2027, 1, 31, 9), rule: monthly)?.scheduledAt == utcDate(2027, 4, 30, 9))

        let yearly = Fixtures.rule(frequency: .yearly, interval: 2, anchor: utcDate(2024, 2, 29, 9))
        #expect(try dueDates(yearly, through: utcDate(2030, 12, 31, 23)) == [
            utcDate(2024, 2, 29, 9),
            utcDate(2026, 2, 28, 9),
            utcDate(2028, 2, 29, 9),
            utcDate(2030, 2, 28, 9),
        ])
    }

    // MARK: endDate

    @Test("endDate 含端点：恰在 endDate 的实例保留，之后停止；endDate == anchor 仅一次")
    func endDateInclusive() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let end = utcDate(2026, 3, 31, 9)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor, endDate: end)
        let throughNextYear = utcDate(2027, 12, 31, 23)

        let page = try RecurringEngine.occurrences(for: rule, through: throughNextYear)
        #expect(page.occurrences.map(\.scheduledAt) == [
            utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9), utcDate(2026, 3, 31, 9),
        ])
        #expect(page.totalDueCount == 3)
        #expect(page.remainingCount == 0)
        #expect(try RecurringEngine.nextOccurrence(after: end, rule: rule) == nil)
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 2, 28, 9), rule: rule)?.scheduledAt == end)
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 31, 23), rule: rule))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 4, 30, 9), rule: rule)))

        // endDate 早 1 秒：3/31 实例被排除。
        let earlyEnd = Fixtures.rule(frequency: .monthly, anchor: anchor, endDate: end.addingTimeInterval(-1))
        #expect(try dueDates(earlyEnd, through: throughNextYear) == [
            utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9),
        ])
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 2, 28, 9), rule: earlyEnd) == nil)

        // endDate == anchor：只保留起始实例一次。
        let single = Fixtures.rule(frequency: .daily, anchor: anchor, endDate: anchor)
        #expect(try dueDates(single, through: throughNextYear) == [anchor])
        #expect(try RecurringEngine.occurrenceCount(for: single, through: throughNextYear) == 1)
        #expect(try RecurringEngine.nextOccurrence(after: anchor, rule: single) == nil)
    }

    // MARK: Validation

    @Test("起始日合理性校验：非法时区 / interval < 1 / endDate 早于 anchor；参数非法抛错")
    func validation() throws {
        let anchor = utcDate(2026, 1, 31, 9)

        let valid = Fixtures.rule(frequency: .monthly, anchor: anchor)
        #expect(RecurringEngine.validationIssues(for: valid).isEmpty)
        #expect(engineError { try RecurringEngine.validate(valid) } == nil)

        let badTimeZone = Fixtures.rule(frequency: .monthly, anchor: anchor, timeZoneID: "Mars/Olympus")
        #expect(RecurringEngine.validationIssues(for: badTimeZone) == [.invalidTimeZone("Mars/Olympus")])
        #expect(engineError { try RecurringEngine.occurrences(for: badTimeZone, through: anchor) } == .invalidTimeZone("Mars/Olympus"))
        #expect(engineError { try RecurringEngine.validate(badTimeZone) } == .invalidTimeZone("Mars/Olympus"))
        #expect(engineError { try RecurringEngine.calendar(for: badTimeZone) } == .invalidTimeZone("Mars/Olympus"))

        let badInterval = Fixtures.rule(frequency: .daily, interval: 0, anchor: anchor)
        #expect(RecurringEngine.validationIssues(for: badInterval) == [.invalidInterval(0)])
        #expect(engineError { try RecurringEngine.nextOccurrence(after: anchor, rule: badInterval) } == .invalidInterval(0))

        let negativeInterval = Fixtures.rule(frequency: .daily, interval: -2, anchor: anchor)
        #expect(RecurringEngine.validationIssues(for: negativeInterval) == [.invalidInterval(-2)])

        let badEnd = Fixtures.rule(frequency: .monthly, anchor: anchor, endDate: anchor.addingTimeInterval(-1))
        #expect(RecurringEngine.validationIssues(for: badEnd) == [
            .endDateBeforeAnchor(anchor: anchor, endDate: anchor.addingTimeInterval(-1)),
        ])
        #expect(engineError { try RecurringEngine.occurrences(for: badEnd, through: anchor) } == .endDateBeforeAnchor(anchor: anchor, endDate: anchor.addingTimeInterval(-1)))

        // 多个问题按固定顺序全部报告。
        let many = Fixtures.rule(frequency: .daily, interval: 0, anchor: anchor, timeZoneID: "Bad/Zone", endDate: anchor.addingTimeInterval(-10))
        #expect(RecurringEngine.validationIssues(for: many) == [
            .invalidTimeZone("Bad/Zone"),
            .invalidInterval(0),
            .endDateBeforeAnchor(anchor: anchor, endDate: anchor.addingTimeInterval(-10)),
        ])

        // 运行参数：负数 limit / maxPerRun / index 抛错；limit 0 合法（只数数）。
        #expect(engineError { try RecurringEngine.occurrences(for: valid, through: anchor, limit: -1) } == .invalidLimit(-1))
        #expect(engineError { try RecurringEngine.plan(for: valid, events: [], through: anchor, maxPerRun: -1) } == .invalidLimit(-1))
        #expect(engineError { try RecurringEngine.occurrence(for: valid, index: -1) } == .invalidIndex(-1))
        let zeroLimit = try RecurringEngine.occurrences(for: valid, through: anchor, limit: 0)
        #expect(zeroLimit.occurrences.isEmpty)
        #expect(zeroLimit.remainingCount == 1)
        #expect(zeroLimit.totalDueCount == 1)
        #expect(zeroLimit.isTruncated)
    }

    // MARK: next / occurs / occurrence(on:)

    @Test("nextOccurrence / occurs(on:) / occurrence(on:) / occurrence(index:) 与日程一致")
    func nextOccurrenceAndDayQueries() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let through = utcDate(2026, 5, 31, 9)
        let all = try RecurringEngine.occurrences(for: rule, through: through).occurrences
        #expect(all.map(\.scheduledAt) == [
            utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9), utcDate(2026, 3, 31, 9),
            utcDate(2026, 4, 30, 9), utcDate(2026, 5, 31, 9),
        ])

        // anchor 之前 → anchor；恰在实例上 → 严格下一个。
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2025, 12, 31, 9), rule: rule)?.scheduledAt == anchor)
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 1, 31, 8, 59, 59), rule: rule)?.scheduledAt == anchor)
        #expect(try RecurringEngine.nextOccurrence(after: anchor, rule: rule)?.scheduledAt == utcDate(2026, 2, 28, 9))
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 2, 28, 9), rule: rule)?.scheduledAt == utcDate(2026, 3, 31, 9))
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 3, 1, 0), rule: rule)?.scheduledAt == utcDate(2026, 3, 31, 9))

        // 链式 next 与 occurrences 完全一致（含索引递增）。
        var cursor = Date(timeIntervalSince1970: 0)
        var chained: [(Date, Int)] = []
        while let next = try RecurringEngine.nextOccurrence(after: cursor, rule: rule), next.scheduledAt <= through {
            chained.append((next.scheduledAt, next.index))
            cursor = next.scheduledAt
        }
        #expect(chained.map(\.0) == all.map(\.scheduledAt))
        #expect(chained.map(\.1) == [0, 1, 2, 3, 4])

        // occurs(on:) 按规则时区的本地日历日判断（传入任意时刻）。
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 2, 28, 0, 0), rule: rule))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 2, 28, 23, 59, 59), rule: rule))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 2, 27, 23, 59, 59), rule: rule)))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 3, 1, 0, 0), rule: rule)))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 31, 0, 0), rule: rule))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 4, 30, 23, 59), rule: rule))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 5, 1, 0, 0), rule: rule)))

        let march = try RecurringEngine.occurrence(on: utcDate(2026, 3, 31, 12), rule: rule)
        #expect(march?.scheduledAt == utcDate(2026, 3, 31, 9))
        #expect(march?.index == 2)
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 30, 12), rule: rule) == nil)

        // 午夜实例：occurs(on:) 不应因为 dayStart 恰等于实例而漏判。
        let midnight = Fixtures.rule(frequency: .monthly, anchor: utcDate(2026, 1, 31, 0, 0))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 2, 28, 0, 0), rule: midnight))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 2, 28, 23, 59, 59), rule: midnight))
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 2, 27, 23, 59, 59), rule: midnight)))
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 2, 28, 0, 0), rule: midnight)?.scheduledAt == utcDate(2026, 2, 28, 0, 0))
    }

    // MARK: limit / remaining / older anchors

    @Test("limit 截断：remaining/isTruncated/totalDueCount 准确，limit 0 只数数，through 之前为空")
    func limitAndRemaining() throws {
        let anchor = utcDate(2026, 1, 1, 9)
        let rule = Fixtures.rule(frequency: .daily, anchor: anchor)
        let through = utcDate(2026, 1, 10, 9)

        let page = try RecurringEngine.occurrences(for: rule, through: through, limit: 3)
        #expect(page.occurrences.map(\.scheduledAt) == [utcDate(2026, 1, 1, 9), utcDate(2026, 1, 2, 9), utcDate(2026, 1, 3, 9)])
        #expect(page.occurrences.map(\.index) == [0, 1, 2])
        #expect(page.remainingCount == 7)
        #expect(page.totalDueCount == 10)
        #expect(page.isTruncated)
        #expect(page.hasMore)

        let full = try RecurringEngine.occurrences(for: rule, through: through, limit: 20)
        #expect(full.occurrences.count == 10)
        #expect(full.remainingCount == 0)
        #expect(full.totalDueCount == 10)
        #expect(!full.isTruncated)
        #expect(full.hasMore == false)
        #expect(full.occurrences.last?.scheduledAt == through)

        // 默认 limit = 100，本例全部返回。
        let defaultPage = try RecurringEngine.occurrences(for: rule, through: through)
        #expect(defaultPage.occurrences.count == 10)
        #expect(defaultPage.remainingCount == 0)

        let zero = try RecurringEngine.occurrences(for: rule, through: through, limit: 0)
        #expect(zero.occurrences.isEmpty)
        #expect(zero.remainingCount == 10)
        #expect(zero.totalDueCount == 10)
        #expect(zero.isTruncated)

        // 早 1 秒：只到 1/9，共 9 条。
        let beforeLast = try RecurringEngine.occurrences(for: rule, through: through.addingTimeInterval(-1), limit: 100)
        #expect(beforeLast.occurrences.count == 9)
        #expect(beforeLast.occurrences.last?.scheduledAt == utcDate(2026, 1, 9, 9))

        // through 早于 anchor：没有到期实例，不算截断。
        let none = try RecurringEngine.occurrences(for: rule, through: anchor.addingTimeInterval(-1))
        #expect(none.occurrences.isEmpty)
        #expect(none.remainingCount == 0)
        #expect(none.totalDueCount == 0)
        #expect(!none.isTruncated)
        #expect(try RecurringEngine.occurrenceCount(for: rule, through: anchor.addingTimeInterval(-1)) == 0)
    }

    @Test("较早 anchor 不逐日/逐月遍历：daily 1970 / weekly 2000 / monthly 1900 的计数与截断正确")
    func olderAnchorsUseEstimation() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        utc.locale = Locale(identifier: "en_US_POSIX")

        // daily：1970-01-01 09:00 UTC → 2026-01-01 09:00 UTC。
        let dailyStart = utcDate(1970, 1, 1, 9)
        let dailyEnd = utcDate(2026, 1, 1, 9)
        let days = utc.dateComponents([.day], from: dailyStart, to: dailyEnd).day!
        let daily = Fixtures.rule(frequency: .daily, anchor: dailyStart)
        let dailyPage = try RecurringEngine.occurrences(for: daily, through: dailyEnd, limit: 2)
        #expect(dailyPage.totalDueCount == days + 1)
        #expect(dailyPage.remainingCount == days + 1 - 2)
        #expect(dailyPage.occurrences.map(\.scheduledAt) == [dailyStart, utcDate(1970, 1, 2, 9)])
        #expect(try RecurringEngine.occurrenceCount(for: daily, through: utcDate(2025, 12, 31, 9)) == days)
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2025, 12, 31, 9), rule: daily)?.scheduledAt == dailyEnd)

        // weekly：2000-01-05（周三）每 7 天，至 2026-01-05；最后一条落在 2025-12-31。
        let weeklyStart = utcDate(2000, 1, 5, 9)
        let weeklyEnd = utcDate(2026, 1, 5, 9)
        let weeklyDays = utc.dateComponents([.day], from: weeklyStart, to: weeklyEnd).day!
        let weeklyExpected = weeklyDays / 7 + 1
        let weekly = Fixtures.rule(frequency: .weekly, anchor: weeklyStart)
        let weeklyPage = try RecurringEngine.occurrences(for: weekly, through: weeklyEnd, limit: 2)
        #expect(weeklyPage.totalDueCount == weeklyExpected)
        #expect(weeklyPage.remainingCount == weeklyExpected - 2)
        #expect(weeklyPage.occurrences.map(\.scheduledAt) == [weeklyStart, utcDate(2000, 1, 12, 9)])
        let lastWeekly = utc.date(byAdding: .day, value: (weeklyExpected - 1) * 7, to: weeklyStart)
        #expect(try RecurringEngine.occurrence(for: weekly, index: weeklyExpected - 1).scheduledAt == lastWeekly)
        #expect(try RecurringEngine.occurrenceCount(for: weekly, through: weeklyEnd) == weeklyExpected)

        // monthly：1900-01-31（1900 不是闰年）至 2026-12-31 09:00 → 1524 条。
        let monthlyStart = utcDate(1900, 1, 31, 9)
        let monthlyEnd = utcDate(2026, 12, 31, 9)
        let monthly = Fixtures.rule(frequency: .monthly, anchor: monthlyStart)
        let monthlyPage = try RecurringEngine.occurrences(for: monthly, through: monthlyEnd, limit: 3)
        #expect(monthlyPage.totalDueCount == 1524)
        #expect(monthlyPage.remainingCount == 1521)
        #expect(monthlyPage.occurrences.map(\.scheduledAt) == [
            utcDate(1900, 1, 31, 9), utcDate(1900, 2, 28, 9), utcDate(1900, 3, 31, 9),
        ])
        #expect(try RecurringEngine.occurrenceCount(for: monthly, through: utcDate(2026, 12, 30, 9)) == 1523)

        // 老 anchor 的补算计划也只取预算内条数，剩余用 O(1) 计数（不枚举 1524 条）。
        let oldPlan = try RecurringEngine.plan(for: monthly, events: [], through: monthlyEnd, maxPerRun: 2, now: utcDate(2026, 12, 31, 23))
        #expect(oldPlan.dueCount == 1524)
        #expect(oldPlan.actions.map(\.scheduledAt) == [utcDate(1900, 1, 31, 9), utcDate(1900, 2, 28, 9)])
        #expect(oldPlan.remainingCount == 1522)
        #expect(oldPlan.processedFrom == utcDate(1900, 1, 31, 9))
        #expect(oldPlan.processedThrough == utcDate(1900, 2, 28, 9))

        // yearly：1900-02-28 起每年 → 2026-02-28 09:00 共 127 条。
        let yearly = Fixtures.rule(frequency: .yearly, anchor: utcDate(1900, 2, 28, 9))
        let yearlyPage = try RecurringEngine.occurrences(for: yearly, through: utcDate(2026, 2, 28, 9), limit: 2)
        #expect(yearlyPage.totalDueCount == 127)
        #expect(yearlyPage.remainingCount == 125)
        #expect(yearlyPage.occurrences.map(\.scheduledAt) == [utcDate(1900, 2, 28, 9), utcDate(1901, 2, 28, 9)])
    }

    // MARK: DST

    @Test("DST 春季（America/New_York 2026-03-08）：每日 09:00 保持本地钟点，UTC 间隔 23h 后恢复 24h")
    func dstSpringForwardPreservesWallClock() throws {
        let ny = "America/New_York"
        let anchor = localDate(ny, 2026, 3, 7, 9, 0)
        #expect(anchor == utcDate(2026, 3, 7, 14, 0)) // EST = UTC-5
        let rule = Fixtures.rule(frequency: .daily, anchor: anchor, timeZoneID: ny)
        let page = try RecurringEngine.occurrences(for: rule, through: localDate(ny, 2026, 3, 9, 23), limit: 10)

        #expect(page.occurrences.map(\.scheduledAt) == [
            utcDate(2026, 3, 7, 14, 0), // 09:00 EST
            utcDate(2026, 3, 8, 13, 0), // 09:00 EDT
            utcDate(2026, 3, 9, 13, 0), // 09:00 EDT
        ])
        #expect(page.occurrences.map { localLabel($0.scheduledAt, timeZoneID: ny) } == [
            "2026-03-07 09:00", "2026-03-08 09:00", "2026-03-09 09:00",
        ])
        #expect(page.occurrences[1].scheduledAt.timeIntervalSince(page.occurrences[0].scheduledAt) == 23 * 3600)
        #expect(page.occurrences[2].scheduledAt.timeIntervalSince(page.occurrences[1].scheduledAt) == 24 * 3600)
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 8, 13, 0), rule: rule))
        // 3/8 14:00Z 是纽约 10:00 EDT，仍属 3/8 本地日 → 该日实例是 13:00Z（09:00 EDT），不是 14:00Z。
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 8, 14, 0), rule: rule)?.scheduledAt == utcDate(2026, 3, 8, 13, 0))
        // UTC 已是 3/9，但纽约本地仍是 3/8 晚上 → 仍归属 3/8 的实例。
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 9, 2, 0), rule: rule)?.scheduledAt == utcDate(2026, 3, 8, 13, 0))
    }

    @Test("DST 春季不存在的本地 02:30：按 Calendar 顺延到 03:30（仍在 3/8），次日恢复 02:30，无重复")
    func dstSpringNonexistentLocalTime() throws {
        let ny = "America/New_York"
        let anchor = localDate(ny, 2026, 3, 7, 2, 30) // 07:30Z EST
        let rule = Fixtures.rule(frequency: .daily, anchor: anchor, timeZoneID: ny)
        let page = try RecurringEngine.occurrences(for: rule, through: localDate(ny, 2026, 3, 9, 12), limit: 10)

        let labels = page.occurrences.map { localLabel($0.scheduledAt, timeZoneID: ny) }
        #expect(labels == ["2026-03-07 02:30", "2026-03-08 03:30", "2026-03-09 02:30"])
        // 不存在的 02:30 被 Calendar 顺延到 03:30 EDT（07:30Z），与前一天 02:30 EST 恰好相隔 24h。
        #expect(page.occurrences[1].scheduledAt == utcDate(2026, 3, 8, 7, 30))
        #expect(page.occurrences[1].scheduledAt.timeIntervalSince(page.occurrences[0].scheduledAt) == 24 * 3600)
        #expect(page.occurrences[2].scheduledAt.timeIntervalSince(page.occurrences[1].scheduledAt) == 23 * 3600)

        // 无重复、严格递增，且每天恰好一个实例。
        let dates = page.occurrences.map(\.scheduledAt)
        #expect(Set(dates).count == dates.count)
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 })
        #expect(page.totalDueCount == 3)
    }

    @Test("DST 秋季（America/New_York 2026-11-01）：每日 01:30 保持本地钟点，UTC 间隔 24h 后 25h，无重复漏计")
    func dstFallBackPreservesWallClock() throws {
        let ny = "America/New_York"
        let anchor = localDate(ny, 2026, 10, 31, 1, 30)
        #expect(anchor == utcDate(2026, 10, 31, 5, 30)) // EDT = UTC-4
        let rule = Fixtures.rule(frequency: .daily, anchor: anchor, timeZoneID: ny)
        let page = try RecurringEngine.occurrences(for: rule, through: localDate(ny, 2026, 11, 3, 12), limit: 10)

        #expect(page.occurrences.map(\.scheduledAt) == [
            utcDate(2026, 10, 31, 5, 30), // 01:30 EDT
            utcDate(2026, 11, 1, 5, 30), // 01:30 EDT（回拨前的第一次 01:30）
            utcDate(2026, 11, 2, 6, 30), // 01:30 EST
            utcDate(2026, 11, 3, 6, 30), // 01:30 EST
        ])
        #expect(page.occurrences.map { localLabel($0.scheduledAt, timeZoneID: ny) } == [
            "2026-10-31 01:30", "2026-11-01 01:30", "2026-11-02 01:30", "2026-11-03 01:30",
        ])
        #expect(page.occurrences[1].scheduledAt.timeIntervalSince(page.occurrences[0].scheduledAt) == 24 * 3600)
        #expect(page.occurrences[2].scheduledAt.timeIntervalSince(page.occurrences[1].scheduledAt) == 25 * 3600)
        #expect(page.occurrences[3].scheduledAt.timeIntervalSince(page.occurrences[2].scheduledAt) == 24 * 3600)
        #expect(page.totalDueCount == 4)
        #expect(Set(page.occurrences.map(\.scheduledAt)).count == 4)

        // 取回拨后的第二个 01:30（06:30Z）：nextOccurrence 仍严格推进到次日 01:30 EST。
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 11, 1, 6, 30), rule: rule)?.scheduledAt == utcDate(2026, 11, 2, 6, 30))
    }

    @Test("DST 下的 weekly / monthly / yearly：保持本地锚点日与钟点，不存在时刻顺延后恢复")
    func dstForWeeklyMonthlyYearly() throws {
        let ny = "America/New_York"

        // weekly：周日 09:00 跨春季 DST，本地 09:00 不变；3/8 与 3/15 均为 EDT。
        let weekly = Fixtures.rule(frequency: .weekly, anchor: localDate(ny, 2026, 3, 1, 9), timeZoneID: ny)
        #expect(try dueDates(weekly, through: localDate(ny, 2026, 3, 15, 23)) == [
            utcDate(2026, 3, 1, 14, 0), // 09:00 EST
            utcDate(2026, 3, 8, 13, 0), // 09:00 EDT
            utcDate(2026, 3, 15, 13, 0), // 09:00 EDT
        ])

        // monthly：每月 8 日 02:30；2026-03-08 不存在 02:30 → 03:30，4 月恢复 02:30。
        let monthly = Fixtures.rule(frequency: .monthly, anchor: localDate(ny, 2026, 1, 8, 2, 30), timeZoneID: ny)
        let monthlyPage = try RecurringEngine.occurrences(for: monthly, through: localDate(ny, 2026, 4, 8, 23), limit: 10)
        #expect(monthlyPage.occurrences.map { localLabel($0.scheduledAt, timeZoneID: ny) } == [
            "2026-01-08 02:30", "2026-02-08 02:30", "2026-03-08 03:30", "2026-04-08 02:30",
        ])
        #expect(try RecurringEngine.occurs(on: localDate(ny, 2026, 3, 8, 12), rule: monthly))
        #expect(try RecurringEngine.occurs(on: localDate(ny, 2026, 4, 8, 12), rule: monthly))

        // yearly：每年 3/8 02:30；2025 正常 02:30，2026 顺延 03:30，2027 恢复 02:30。
        let yearly = Fixtures.rule(frequency: .yearly, anchor: localDate(ny, 2025, 3, 8, 2, 30), timeZoneID: ny)
        let yearlyPage = try RecurringEngine.occurrences(for: yearly, through: localDate(ny, 2027, 3, 8, 23), limit: 10)
        #expect(yearlyPage.occurrences.map { localLabel($0.scheduledAt, timeZoneID: ny) } == [
            "2025-03-08 02:30", "2026-03-08 03:30", "2027-03-08 02:30",
        ])
        #expect(yearlyPage.occurrences[1].scheduledAt == utcDate(2026, 3, 8, 7, 30))
        #expect(yearlyPage.occurrences[2].scheduledAt == utcDate(2027, 3, 8, 7, 30))
    }

    // MARK: Cross-timezone

    @Test("跨时区同一天边界：本地 23:30 锚点按规则时区归属；同一瞬间在不同规则时区可能属不同日")
    func crossTimeZoneSameDayBoundary() throws {
        let la = "America/Los_Angeles"
        let sh = "Asia/Shanghai"
        let anchorLA = localDate(la, 2026, 1, 31, 23, 30) // 2026-02-01T07:30Z（UTC 已是 2/1）
        let anchorSH = localDate(sh, 2026, 1, 31, 23, 30) // 2026-01-31T15:30Z（UTC 仍是 1/31）
        #expect(anchorLA == utcDate(2026, 2, 1, 7, 30))
        #expect(anchorSH == utcDate(2026, 1, 31, 15, 30))
        #expect(anchorLA.timeIntervalSince(anchorSH) == 16 * 3600)

        // ReportingCalendar 验证同一瞬间的本地日归属。
        #expect(dayKey(anchorLA, timeZoneID: la) == "2026-01-31")
        #expect(dayKey(anchorLA, timeZoneID: "UTC") == "2026-02-01")
        #expect(dayKey(anchorSH, timeZoneID: sh) == "2026-01-31")
        #expect(dayKey(anchorSH, timeZoneID: "UTC") == "2026-01-31")

        let ruleLA = Fixtures.rule(frequency: .daily, interval: 2, anchor: anchorLA, timeZoneID: la)
        let ruleSH = Fixtures.rule(frequency: .daily, interval: 2, anchor: anchorSH, timeZoneID: sh)

        // 同一瞬间 2026-02-01T00:30Z：LA 本地 1/31 16:30（有实例），上海本地 2/1 08:30（间隔 2 只有 1/31、2/2，无实例）。
        let instant = utcDate(2026, 2, 1, 0, 30)
        #expect(dayKey(instant, timeZoneID: la) == "2026-01-31")
        #expect(dayKey(instant, timeZoneID: sh) == "2026-02-01")
        #expect(try RecurringEngine.occurs(on: instant, rule: ruleLA))
        #expect(!(try RecurringEngine.occurs(on: instant, rule: ruleSH)))

        // 2/2 00:30Z：上海本地 2/2 08:30（有实例），LA 本地 2/1 16:30（无实例）。
        let feb2 = utcDate(2026, 2, 2, 0, 30)
        #expect(dayKey(feb2, timeZoneID: sh) == "2026-02-02")
        #expect(dayKey(feb2, timeZoneID: la) == "2026-02-01")
        #expect(try RecurringEngine.occurs(on: feb2, rule: ruleSH))
        #expect(!(try RecurringEngine.occurs(on: feb2, rule: ruleLA)))

        // 本地 23:30 的下一实例是本地 2/2 23:30（UTC 2/3 07:30），不是 UTC 次日零点。
        #expect(try RecurringEngine.nextOccurrence(after: anchorLA, rule: ruleLA)?.scheduledAt == localDate(la, 2026, 2, 2, 23, 30))
        #expect(try RecurringEngine.nextOccurrence(after: anchorLA, rule: ruleLA)?.scheduledAt == utcDate(2026, 2, 3, 7, 30))
        #expect(try RecurringEngine.nextOccurrence(after: anchorSH, rule: ruleSH)?.scheduledAt == localDate(sh, 2026, 2, 2, 23, 30))
        #expect(try RecurringEngine.nextOccurrence(after: anchorSH, rule: ruleSH)?.scheduledAt == utcDate(2026, 2, 2, 15, 30))

        // 同样写 “1/31 23:30” 的两条规则因时区不同 → UTC 毫秒不同 → key 不同。
        #expect(ruleLA.id == ruleSH.id)
        let laFirst = try RecurringEngine.occurrence(for: ruleLA, index: 0)
        let shFirst = try RecurringEngine.occurrence(for: ruleSH, index: 0)
        #expect(laFirst.scheduledAt == anchorLA)
        #expect(shFirst.scheduledAt == anchorSH)
        #expect(laFirst.occurrenceKey != shFirst.occurrenceKey)
        #expect(laFirst.deterministicTransactionID != shFirst.deterministicTransactionID)

        // LA 的 1/31 23:30 实例在 UTC 2/1 07:30；上海规则下同样瞬间本地是 2/1 15:30 → 不算实例。
        #expect(try RecurringEngine.occurs(on: anchorLA, rule: ruleLA))
        #expect(!(try RecurringEngine.occurs(on: anchorLA, rule: ruleSH)))
        #expect(try RecurringEngine.occurs(on: anchorSH, rule: ruleSH))
        // anchorSH（1/31 15:30Z）在 LA 是 1/31 07:30：LA 当天有 23:30 的实例（anchorLA），
        // 但该日实例时刻不是 anchorSH 本身 —— occurs(on:) 按本地日判定，occurrence(on:) 给出真正时刻。
        #expect(try RecurringEngine.occurs(on: anchorSH, rule: ruleLA))
        #expect(try RecurringEngine.occurrence(on: anchorSH, rule: ruleLA)?.scheduledAt == anchorLA)
        // LA 本地 2/1 不在间隔 2 的排期中（1/31、2/2…）；2/2 才是实例日。
        #expect(!(try RecurringEngine.occurs(on: utcDate(2026, 2, 1, 12, 0), rule: ruleLA)))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 2, 2, 12, 0), rule: ruleLA))
    }

    @Test("跨时区 DST 差异：同一 UTC 时刻，纽约与上海规则的本地日不同，但各自日程无重复漏计")
    func crossTimeZoneDSTDifference() throws {
        // 纽约 2026-03-08 仍是 03:00 左右切换；上海无 DST。每日 09:00 本地。
        let ny = "America/New_York"
        let sh = "Asia/Shanghai"
        let nyRule = Fixtures.rule(frequency: .daily, anchor: localDate(ny, 2026, 3, 7, 9), timeZoneID: ny)
        let shRule = Fixtures.rule(frequency: .daily, anchor: localDate(sh, 2026, 3, 7, 9), timeZoneID: sh)
        let nyDates = try dueDates(nyRule, through: localDate(ny, 2026, 3, 9, 23))
        let shDates = try dueDates(shRule, through: localDate(sh, 2026, 3, 9, 23))
        #expect(nyDates == [utcDate(2026, 3, 7, 14), utcDate(2026, 3, 8, 13), utcDate(2026, 3, 9, 13)])
        #expect(shDates == [utcDate(2026, 3, 7, 1), utcDate(2026, 3, 8, 1), utcDate(2026, 3, 9, 1)])
        // 同一 UTC 瞬间 2026-03-08T13:00Z：纽约本地恰是 09:00 EDT（当日实例就是该时刻）；
        // 上海本地是 3/8 21:00，当日实例为 01:00Z（09:00 CST）——两个规则都把 3/8 当作自己的本地日，
        // 但实例时刻不同（纽约因 DST 提前了 1 小时）。
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 8, 13), rule: nyRule))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 8, 13), rule: shRule))
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 8, 13), rule: nyRule)?.scheduledAt == utcDate(2026, 3, 8, 13))
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 8, 13), rule: shRule)?.scheduledAt == utcDate(2026, 3, 8, 1))
        // 同一 UTC 瞬间 2026-03-08T01:00Z：上海恰是 09:00 CST；纽约本地仍是 3/7 21:00 EST，当日实例为 3/7 14:00Z。
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 8, 1), rule: shRule))
        #expect(try RecurringEngine.occurs(on: utcDate(2026, 3, 8, 1), rule: nyRule))
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 8, 1), rule: shRule)?.scheduledAt == utcDate(2026, 3, 8, 1))
        #expect(try RecurringEngine.occurrence(on: utcDate(2026, 3, 8, 1), rule: nyRule)?.scheduledAt == utcDate(2026, 3, 7, 14))
        // nextOccurrence 按各自本地日推进：从 3/8 13:00Z 起，纽约下一次 3/9 13:00Z（EDT），上海下一次 3/9 01:00Z（CST）。
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 3, 8, 13), rule: nyRule)?.scheduledAt == utcDate(2026, 3, 9, 13))
        #expect(try RecurringEngine.nextOccurrence(after: utcDate(2026, 3, 8, 13), rule: shRule)?.scheduledAt == utcDate(2026, 3, 9, 1))
    }

    // MARK: Estimation consistency

    @Test("估算与逐项一致：多组频率/间隔/闰年/DST 的 count、next、occurs、index 全对齐")
    func estimationConsistencyAcrossCases() throws {
        let cases: [(unit: RecurrenceUnit, interval: Int, anchor: Date, tz: String, through: Date)] = [
            (.daily, 3, localDate("America/New_York", 2026, 3, 1, 2, 30), "America/New_York", localDate("America/New_York", 2026, 12, 31, 23)),
            (.weekly, 2, utcDate(2024, 1, 31, 9), "UTC", utcDate(2026, 1, 31, 23)),
            (.monthly, 2, utcDate(2024, 1, 31, 9), "UTC", utcDate(2027, 12, 31, 23)),
            (.monthly, 1, localDate("Asia/Shanghai", 2023, 1, 31, 9), "Asia/Shanghai", localDate("Asia/Shanghai", 2028, 12, 31, 23)),
            (.yearly, 1, utcDate(2024, 2, 29, 9), "UTC", utcDate(2035, 12, 31, 23)),
            (.yearly, 2, localDate("America/New_York", 2025, 3, 8, 2, 30), "America/New_York", localDate("America/New_York", 2032, 12, 31, 23)),
        ]

        for testCase in cases {
            let rule = Fixtures.rule(
                frequency: testCase.unit,
                interval: testCase.interval,
                anchor: testCase.anchor,
                timeZoneID: testCase.tz
            )
            let page = try RecurringEngine.occurrences(for: rule, through: testCase.through, limit: 1000)
            #expect(page.remainingCount == 0, "用例应少于 1000 条：\(testCase.unit) \(testCase.interval)")
            #expect(page.totalDueCount == page.occurrences.count)
            #expect(page.occurrences.first?.scheduledAt == testCase.anchor)
            #expect(page.occurrences.last.map { $0.scheduledAt <= testCase.through } == true)

            for (index, occurrence) in page.occurrences.enumerated() {
                #expect(occurrence.index == index)
                #expect(occurrence.ruleID == rule.id)
                #expect(occurrence.occurrenceKey == RecurringEngine.occurrenceKey(ruleID: rule.id, scheduledAt: occurrence.scheduledAt))
                #expect(try RecurringEngine.occurrence(for: rule, index: index).scheduledAt == occurrence.scheduledAt)

                // 到该实例时刻（含）共 index+1 条；早 1ms 共 index 条。
                #expect(try RecurringEngine.occurrenceCount(for: rule, through: occurrence.scheduledAt) == index + 1)
                #expect(try RecurringEngine.occurrenceCount(for: rule, through: occurrence.scheduledAt.addingTimeInterval(-0.001)) == index)
                #expect(try RecurringEngine.nextOccurrence(after: occurrence.scheduledAt.addingTimeInterval(-0.001), rule: rule)?.scheduledAt == occurrence.scheduledAt)
                #expect(try RecurringEngine.occurs(on: occurrence.scheduledAt, rule: rule))

                if index > 0 {
                    #expect(occurrence.scheduledAt > page.occurrences[index - 1].scheduledAt)
                }
                if index + 1 < page.occurrences.count {
                    #expect(try RecurringEngine.nextOccurrence(after: occurrence.scheduledAt, rule: rule)?.scheduledAt == page.occurrences[index + 1].scheduledAt)
                } else {
                    #expect(try RecurringEngine.nextOccurrence(after: occurrence.scheduledAt, rule: rule)?.scheduledAt ?? .distantFuture > testCase.through)
                }
            }

            // 任意 limit 截断：前缀一致、remaining 准确。
            let limited = try RecurringEngine.occurrences(for: rule, through: testCase.through, limit: 3)
            #expect(limited.occurrences == Array(page.occurrences.prefix(min(3, page.occurrences.count))))
            #expect(limited.remainingCount == max(0, page.occurrences.count - 3))
            #expect(limited.totalDueCount == page.occurrences.count)
        }
    }

    // MARK: Event merge

    @Test("事件归并：result > skip > pending > error；同 key 只一个视图；最新同类事件生效；确定性排序")
    func eventMergePriority() throws {
        let base = utcDate(2026, 1, 31, 9)
        func at(_ dayOffset: Int) -> Date { base.addingTimeInterval(Double(dayOffset) * 86_400) }
        let keys = (0...12).map { RecurringEngine.occurrenceKey(ruleID: Fixtures.ruleID, scheduledAt: at($0)) }
        let t = { (offset: TimeInterval) in Date(timeIntervalSince1970: 1_800_000_000 + offset) }

        func raw(
            _ index: Int,
            _ kind: OccurrenceEventKind,
            _ recordedAt: TimeInterval,
            transactionID: UUID? = nil,
            autoGenerated: Bool? = nil,
            message: String? = nil,
            ruleName: String = "房租"
        ) -> OccurrenceEventPayload {
            OccurrenceEventPayload(
                ruleID: Fixtures.ruleID,
                ruleName: ruleName,
                occurrenceKey: keys[index],
                scheduledAt: at(index),
                kind: kind,
                transactionID: transactionID,
                autoGenerated: autoGenerated,
                message: message,
                recordedAt: t(recordedAt)
            )
        }

        let tx0 = UUID(uuidString: "00000000-0000-0000-0000-0000000000A0")!
        let tx1 = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let tx4 = UUID(uuidString: "00000000-0000-0000-0000-0000000000A4")!
        let tx5a = UUID(uuidString: "00000000-0000-0000-0000-0000000000A5")!
        let tx5b = UUID(uuidString: "00000000-0000-0000-0000-0000000000B5")!
        let tx12 = UUID(uuidString: "00000000-0000-0000-0000-0000000000C2")!

        var events: [OccurrenceEventPayload] = []
        // k0：error + result(auto) → result(auto) 生效；ruleName 取生效事件（新名）。
        events.append(raw(0, .error, 10, message: "第一次失败", ruleName: "旧名"))
        events.append(raw(0, .result, 20, transactionID: tx0, autoGenerated: true, ruleName: "新名"))
        // k1：result(confirmed) 在前、error 在后 → result 仍优先。
        events.append(raw(1, .result, 10, transactionID: tx1, autoGenerated: false))
        events.append(raw(1, .error, 20, message: "迟到的错误"))
        // k2：pending + skip → skip 生效（skip > pending）。
        events.append(raw(2, .pending, 10))
        events.append(raw(2, .skip, 20, message: "本月跳过"))
        // k3：error + pending → pending（pending > error）。
        events.append(raw(3, .error, 10, message: "失败"))
        events.append(raw(3, .pending, 20))
        // k4：skip + result(confirmed) → result 生效（result > skip）。
        events.append(raw(4, .skip, 10))
        events.append(raw(4, .result, 20, transactionID: tx4, autoGenerated: false))
        // k5：同一 recordedAt 的 auto 与 confirmed 两个 result → 固定规则选 confirmed，且与输入顺序无关。
        events.append(raw(5, .result, 20, transactionID: tx5a, autoGenerated: true))
        events.append(raw(5, .result, 20, transactionID: tx5b, autoGenerated: false))
        // k6：两个 error → 最新（recordedAt 大）生效为 message。
        events.append(raw(6, .error, 10, message: "网络失败"))
        events.append(raw(6, .error, 20, message: "账户已归档"))
        // k7：result 缺 transactionID → 回退到由 key 派生的确定性交易 ID。
        events.append(raw(7, .result, 10, transactionID: nil, autoGenerated: true))
        // k8：pending + error + 重复 pending → pending，只输出一个视图；message 取生效 pending。
        events.append(raw(8, .pending, 10, message: "待确认"))
        events.append(raw(8, .error, 15, message: "失败"))
        events.append(raw(8, .pending, 30, message: "最新待确认"))
        // k9：仅 skip。
        events.append(raw(9, .skip, 10))
        // k10：result(confirmed) 在前、pending 在后 → confirmed（result 优先）。
        events.append(raw(10, .result, 10, transactionID: tx1, autoGenerated: false))
        events.append(raw(10, .pending, 20))
        // k11：skip + pending + error → skip。
        events.append(raw(11, .skip, 10))
        events.append(raw(11, .pending, 20))
        events.append(raw(11, .error, 30, message: "也失败了"))
        // k12：auto result 在前、confirmed result 在后 → 最新 confirmed 生效。
        events.append(raw(12, .result, 10, transactionID: tx5a, autoGenerated: true))
        events.append(raw(12, .result, 20, transactionID: tx12, autoGenerated: false))

        let views = RecurringEngine.merge(events)
        #expect(views.count == 13)
        #expect(views.map(\.occurrenceKey) == keys)
        #expect(views.map(\.status) == [
            .autoGenerated, .confirmed, .skipped, .pending, .confirmed, .confirmed, .error,
            .autoGenerated, .pending, .skipped, .confirmed, .skipped, .confirmed,
        ])
        #expect(views.map(\.transactionID) == [
            tx0, tx1, nil, nil, tx4, tx5b, nil, RecurringEngine.transactionID(forOccurrenceKey: keys[7]), nil, nil, tx1, nil, tx12,
        ])
        #expect(views[0].ruleName == "新名")
        #expect(views[0].message == nil)
        #expect(views[2].message == "本月跳过")
        #expect(views[6].message == "账户已归档")
        #expect(views[8].message == "最新待确认")

        // 幂等/顺序无关：重复事件与任意输入排列归并结果相同。
        #expect(RecurringEngine.merge(events + events) == views)
        #expect(RecurringEngine.merge(events.reversed()) == views)
        #expect(RecurringEngine.mergeOccurrences(events) == views)
        #expect(RecurringEngine.merge([]).isEmpty)

        // 状态 helper。
        #expect(RecurringEngine.hasResult(for: keys[0], in: events))
        #expect(RecurringEngine.hasResult(for: keys[10], in: events))
        #expect(!RecurringEngine.hasResult(for: keys[2], in: events))
        #expect(!RecurringEngine.hasResult(for: keys[6], in: events))
        #expect(RecurringEngine.isSkipped(for: keys[2], in: events))
        #expect(RecurringEngine.isSkipped(for: keys[9], in: events))
        #expect(RecurringEngine.isSkipped(for: keys[11], in: events))
        #expect(!RecurringEngine.isSkipped(for: keys[4], in: events)) // skip 被 result 覆盖
        #expect(!RecurringEngine.isSkipped(for: keys[0], in: events))
        #expect(RecurringEngine.pending(in: events).map(\.occurrenceKey) == [keys[3], keys[8]])
        #expect(RecurringEngine.latestError(for: keys[6], in: events)?.message == "账户已归档")
        #expect(RecurringEngine.latestError(for: keys[6], in: events)?.kind == .error)
        // latestError 是历史最近错误事件：即使之后 result 覆盖了有效状态。
        #expect(RecurringEngine.latestError(for: keys[0], in: events)?.message == "第一次失败")
        #expect(RecurringEngine.latestError(for: keys[2], in: events) == nil)
        #expect(RecurringEngine.latestError(for: keys[0], in: views) == nil) // 有效状态是 autoGenerated
        #expect(RecurringEngine.latestError(for: keys[6], in: views)?.message == "账户已归档")

        // view 版 helper。
        #expect(RecurringEngine.hasResult(for: keys[0], in: views))
        #expect(RecurringEngine.hasResult(for: keys[4], in: views))
        #expect(!RecurringEngine.hasResult(for: keys[2], in: views))
        #expect(RecurringEngine.isSkipped(for: keys[2], in: views))
        #expect(!RecurringEngine.isSkipped(for: keys[4], in: views))
        #expect(RecurringEngine.pending(in: views).map(\.occurrenceKey) == [keys[3], keys[8]])
        #expect(RecurringEngine.sortedOccurrences(Array(views.reversed())) == views)

        // 同 scheduledAt 的 view 按 occurrenceKey 稳定排序。
        let sameTimeA = OccurrenceView(ruleID: Fixtures.ruleID, ruleName: "r", occurrenceKey: "a", scheduledAt: base, status: .pending)
        let sameTimeB = OccurrenceView(ruleID: Fixtures.ruleID, ruleName: "r", occurrenceKey: "b", scheduledAt: base, status: .pending)
        #expect(RecurringEngine.sortedOccurrences([sameTimeB, sameTimeA]).map(\.occurrenceKey) == ["a", "b"])
    }

    @Test("同 key 的 result / pending 不重复：同一交易 ID 重放只产生一个视图；event 工厂与 followUp 映射正确")
    func mergeDeduplicatesSameKey() throws {
        let rule = Fixtures.rule(frequency: .monthly, anchor: utcDate(2026, 1, 31, 9))
        let occurrences = try RecurringEngine.occurrences(for: rule, through: utcDate(2026, 3, 31, 23)).occurrences
        let jan = occurrences[0]

        let autoEvent = RecurringEngine.event(for: rule, occurrence: jan, kind: .result, autoGenerated: true, recordedAt: Date(timeIntervalSince1970: 100))
        #expect(autoEvent.transactionID == jan.deterministicTransactionID)
        #expect(autoEvent.occurrenceKey == jan.occurrenceKey)
        #expect(autoEvent.scheduledAt == jan.scheduledAt)
        #expect(autoEvent.ruleID == rule.id)
        #expect(autoEvent.ruleName == rule.name)

        let pendingEvent = RecurringEngine.event(for: rule, occurrence: jan, kind: .pending, recordedAt: Date(timeIntervalSince1970: 110))
        #expect(pendingEvent.transactionID == nil)
        let confirmedEvent = RecurringEngine.event(for: rule, occurrence: jan, kind: .result, transactionID: jan.deterministicTransactionID, autoGenerated: false, recordedAt: Date(timeIntervalSince1970: 120))

        // 同 key：pending + 自动 result + 用户确认 result → 只一个视图，confirmed 最新生效，交易 ID 一致。
        let merged = RecurringEngine.merge([pendingEvent, autoEvent, confirmedEvent])
        #expect(merged.count == 1)
        #expect(merged[0].status == .confirmed)
        #expect(merged[0].transactionID == jan.deterministicTransactionID)
        #expect(RecurringEngine.pending(in: [pendingEvent, autoEvent, confirmedEvent]).isEmpty)
    }

    // MARK: Skip / T14 plan

    @Test("T14：skip 持久化后不再生成；result 不重复生成；剩余新实例继续补算（自动模式）")
    func skipBlocksGenerationAndCatchUpContinues() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor) // automatic
        let through = utcDate(2026, 3, 31, 23)
        let occurrences = try RecurringEngine.occurrences(for: rule, through: through, limit: 10).occurrences
        #expect(occurrences.map(\.scheduledAt) == [utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9), utcDate(2026, 3, 31, 9)])
        let jan = occurrences[0]
        let feb = occurrences[1]
        let mar = occurrences[2]

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var events: [OccurrenceEventPayload] = [
            RecurringEngine.event(for: rule, occurrence: jan, kind: .result, autoGenerated: true, recordedAt: now.addingTimeInterval(10)),
            RecurringEngine.event(for: rule, occurrence: feb, kind: .skip, message: "本月跳过", recordedAt: now.addingTimeInterval(20)),
        ]
        // 即使 skip 之后又出现 pending/error 事件，skip 仍生效且不生成。
        events.append(RecurringEngine.event(for: rule, occurrence: feb, kind: .pending, recordedAt: now.addingTimeInterval(30)))
        events.append(RecurringEngine.event(for: rule, occurrence: feb, kind: .error, message: "不该重试", recordedAt: now.addingTimeInterval(40)))

        let merged = RecurringEngine.merge(events)
        #expect(merged.map(\.occurrenceKey) == [jan.occurrenceKey, feb.occurrenceKey])
        #expect(merged.map(\.status) == [.autoGenerated, .skipped])
        #expect(RecurringEngine.isSkipped(for: feb.occurrenceKey, in: events))
        #expect(!RecurringEngine.hasResult(for: feb.occurrenceKey, in: merged))
        // 另一设备重放相同 skip 事件：仍只有一个 skip 视图，没有 Feb 交易。
        let replay = RecurringEngine.merge(events + events)
        #expect(replay == merged)
        #expect(replay.filter { $0.occurrenceKey == feb.occurrenceKey }.count == 1)
        #expect(!replay.contains { $0.transactionID == feb.deterministicTransactionID })

        // 补算计划：Jan 已处理、Feb 已跳过、只有 Mar 需要自动生成。
        let plan = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 10, now: now)
        #expect(plan.dueCount == 3)
        #expect(plan.alreadyProcessed.map(\.occurrenceKey) == [jan.occurrenceKey])
        #expect(plan.skipped.map(\.occurrenceKey) == [feb.occurrenceKey])
        #expect(plan.actions.map(\.occurrenceKey) == [mar.occurrenceKey])
        #expect(plan.actions.map(\.index) == [2])
        #expect(plan.actions.map(\.kind) == [.autoGenerate])
        #expect(plan.actions[0].scheduledAt == mar.scheduledAt)
        #expect(plan.actions[0].deterministicTransactionID == mar.deterministicTransactionID)
        #expect(plan.remainingCount == 0)
        #expect(plan.existingPending.isEmpty)
        #expect(plan.errors.isEmpty)
        #expect(plan.dueFrom == anchor)
        #expect(plan.dueThrough == mar.scheduledAt)
        #expect(plan.processedFrom == mar.scheduledAt)
        #expect(plan.processedThrough == mar.scheduledAt)
        #expect(plan.createdCount == 1)
        #expect(plan.pendingCount == 0)
        #expect(plan.skippedCount == 1)
        #expect(plan.errorCount == 0)
        #expect(plan.alreadyProcessedCount == 1)
        #expect(plan.messages.isEmpty)

        let summary = plan.summary
        #expect(summary == RecurringEngine.summary(from: plan))
        #expect(summary.ruleID == rule.id)
        #expect(summary.ruleName == rule.name)
        #expect(summary.processedFrom == mar.scheduledAt)
        #expect(summary.processedThrough == mar.scheduledAt)
        #expect(summary.createdCount == 1)
        #expect(summary.pendingCount == 0)
        #expect(summary.skippedCount == 1)
        #expect(summary.errorCount == 0)
        #expect(summary.remainingCount == 0)
        #expect(summary.messages.isEmpty)
        #expect(summary.ranAt == now)
        #expect(try RecurringEngine.summary(for: rule, events: events, through: through, maxPerRun: 10, now: now) == summary)

        // 应用 Mar 动作（followUp 自动映射为 result, autoGenerated=true, 交易 ID = 确定性 ID）后重放：不再生成。
        let applyEvents = plan.actions.map { RecurringEngine.followUpEvent(for: rule, action: $0, recordedAt: now.addingTimeInterval(50)) }
        #expect(applyEvents.count == 1)
        #expect(applyEvents[0].kind == .result)
        #expect(applyEvents[0].autoGenerated == true)
        #expect(applyEvents[0].transactionID == mar.deterministicTransactionID)
        events.append(contentsOf: applyEvents)

        let after = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 10, now: now.addingTimeInterval(60))
        #expect(after.actions.isEmpty)
        #expect(after.remainingCount == 0)
        #expect(after.skippedCount == 1)
        #expect(after.alreadyProcessedCount == 2)
        #expect(after.processedFrom == nil)
        #expect(after.processedThrough == nil)
        #expect(after.summary.createdCount == 0)
        #expect(after.summary.skippedCount == 1)
        #expect(after.summary.pendingCount == 0)
        #expect(after.summary.errorCount == 0)
        #expect(after.summary.remainingCount == 0)
        #expect(after.dueCount == 3)

        // 持久化的 skip 事件仍保留在归并视图中。
        let finalViews = RecurringEngine.merge(events)
        #expect(finalViews.map(\.status) == [.autoGenerated, .skipped, .autoGenerated])
    }

    // MARK: Two-device replay

    @Test("两设备重放：同一 plan 幂等、交易 ID 相同且唯一；合并双方结果日志只有 3 个视图、重放不再生成")
    func twoDeviceReplayIsIdempotent() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let through = utcDate(2026, 3, 31, 23)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deviceA = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let deviceB = Fixtures.rule(frequency: .monthly, anchor: anchor)

        let planA = try RecurringEngine.plan(for: deviceA, events: [], through: through, maxPerRun: 10, now: now)
        let planB = try RecurringEngine.plan(for: deviceB, events: [], through: through, maxPerRun: 10, now: now)
        #expect(planA == planB)
        #expect(planA.actions.count == 3)
        #expect(planA.actions.map(\.scheduledAt) == [utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9), utcDate(2026, 3, 31, 9)])
        #expect(Set(planA.actions.map(\.occurrenceKey)).count == 3)
        #expect(Set(planA.actions.map(\.deterministicTransactionID)).count == 3)

        // 两台设备各自执行同一 plan（时钟不同）：得到同一组确定性交易 ID。
        let eventsA = planA.actions.map { RecurringEngine.followUpEvent(for: deviceA, action: $0, recordedAt: now.addingTimeInterval(1)) }
        let eventsB = planB.actions.map { RecurringEngine.followUpEvent(for: deviceB, action: $0, recordedAt: now.addingTimeInterval(2)) }
        #expect(eventsA.map(\.transactionID) == eventsB.map(\.transactionID))
        #expect(eventsA.map(\.occurrenceKey) == eventsB.map(\.occurrenceKey))

        let mergedA = RecurringEngine.merge(eventsA)
        let mergedB = RecurringEngine.merge(eventsB)
        #expect(mergedA == mergedB)
        #expect(mergedA.map(\.status) == [.autoGenerated, .autoGenerated, .autoGenerated])
        #expect(Set(mergedA.compactMap(\.transactionID)).count == 3)

        // 双方日志都同步后：同一 key 两个 result 事件合并为一个视图，交易 ID 集合仍是 3 个（不会累计成 6 笔）。
        let combinedEvents = eventsA + eventsB
        let combined = RecurringEngine.merge(combinedEvents)
        #expect(combinedEvents.count == 6)
        #expect(combined.count == 3)
        #expect(combined.allSatisfy { $0.status == .autoGenerated })
        #expect(combined.compactMap(\.transactionID) == planA.actions.map(\.deterministicTransactionID))
        #expect(Set(combined.compactMap(\.transactionID)).count == 3)

        // 重放（任一设备再次补算）→ 没有新动作；已处理 3 条，剩余 0。
        for rule in [deviceA, deviceB] {
            let replay = try RecurringEngine.plan(for: rule, events: combinedEvents, through: through, maxPerRun: 10, now: now.addingTimeInterval(3))
            #expect(replay.actions.isEmpty)
            #expect(replay.alreadyProcessed.count == 3)
            #expect(replay.remainingCount == 0)
            #expect(replay.createdCount == 0)
            #expect(replay.summary.createdCount == 0)
            #expect(replay.summary.remainingCount == 0)
            #expect(replay.processedFrom == nil)
            #expect(replay.processedThrough == nil)
        }
    }

    // MARK: Rule edits vs old keys

    @Test("修改规则只影响未来新 key：旧 key/旧交易 ID/旧事件不变；改 anchor 后的新排期不被旧 skip 阻挡")
    func ruleEditsDoNotRewriteOldKeys() throws {
        let oldAnchor = utcDate(2026, 1, 31, 9)
        let oldRule = Fixtures.rule(name: "旧房租", note: "旧备注", frequency: .monthly, anchor: oldAnchor)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldOccurrences = try RecurringEngine.occurrences(for: oldRule, through: utcDate(2026, 3, 1, 0), limit: 10).occurrences
        #expect(oldOccurrences.map(\.scheduledAt) == [utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9)])
        let jan = oldOccurrences[0]
        let feb = oldOccurrences[1]

        let oldEvents: [OccurrenceEventPayload] = [
            RecurringEngine.event(for: oldRule, occurrence: jan, kind: .result, autoGenerated: true, recordedAt: now.addingTimeInterval(1)),
            RecurringEngine.event(for: oldRule, occurrence: feb, kind: .skip, message: "旧规则跳过", recordedAt: now.addingTimeInterval(2)),
        ]

        // 1) 仅改名/改模板/updatedAt：日程 key 与交易 ID 完全不变。
        var renamed = oldRule
        renamed.name = "新房租"
        renamed.templateSnapshot = Fixtures.draft(note: "新备注", amountMinor: 400_000)
        renamed.updatedAt = now
        let renamedOccurrences = try RecurringEngine.occurrences(for: renamed, through: utcDate(2026, 3, 1, 0), limit: 10).occurrences
        #expect(renamedOccurrences.map(\.occurrenceKey) == oldOccurrences.map(\.occurrenceKey))
        #expect(renamedOccurrences.map(\.deterministicTransactionID) == oldOccurrences.map(\.deterministicTransactionID))
        // 旧 key 仍可用 ruleID + 旧 scheduledAt 独立重算，不受规则对象当前字段影响。
        #expect(RecurringEngine.occurrenceKey(ruleID: oldRule.id, scheduledAt: jan.scheduledAt) == jan.occurrenceKey)
        #expect(RecurringEngine.occurrenceKey(ruleID: oldRule.id, scheduledAt: feb.scheduledAt) == feb.occurrenceKey)
        #expect(jan.deterministicTransactionID == RecurringEngine.transactionID(ruleID: oldRule.id, scheduledAt: jan.scheduledAt))

        // 旧事件仍按原 key / 原交易 ID / 原名（事件快照）归并。
        let oldViews = RecurringEngine.merge(oldEvents)
        #expect(oldViews.map(\.occurrenceKey) == [jan.occurrenceKey, feb.occurrenceKey])
        #expect(oldViews.map(\.ruleName) == ["旧房租", "旧房租"])
        #expect(oldViews.map(\.status) == [.autoGenerated, .skipped])
        #expect(oldViews[0].transactionID == jan.deterministicTransactionID)

        // 2) 改 anchor（31 日 → 15 日）与 interval：新排期是全新 key，与旧 key 不相交。
        var edited = oldRule
        edited.name = "新房租"
        edited.templateSnapshot = Fixtures.draft(note: "新备注", amountMinor: 400_000)
        edited.anchorDate = utcDate(2026, 1, 15, 9)
        edited.interval = 2 // 每两月：1/15、3/15…
        edited.updatedAt = now
        let editedOccurrences = try RecurringEngine.occurrences(for: edited, through: utcDate(2026, 4, 30, 23), limit: 10).occurrences
        #expect(editedOccurrences.map(\.scheduledAt) == [utcDate(2026, 1, 15, 9), utcDate(2026, 3, 15, 9)])
        #expect(Set(editedOccurrences.map(\.occurrenceKey)).isDisjoint(with: Set(oldOccurrences.map(\.occurrenceKey))))
        #expect(Set(editedOccurrences.map(\.deterministicTransactionID)).isDisjoint(with: Set(oldOccurrences.map(\.deterministicTransactionID))))

        // 旧的事件日志（旧 key）不影响新规则的新 key：旧 skip（2/28）不会阻挡新排期；两个新实例都是待自动生成。
        let editedPlan = try RecurringEngine.plan(for: edited, events: oldEvents, through: utcDate(2026, 4, 30, 23), maxPerRun: 10, now: now)
        #expect(editedPlan.actions.map(\.scheduledAt) == [utcDate(2026, 1, 15, 9), utcDate(2026, 3, 15, 9)])
        #expect(editedPlan.actions.allSatisfy { $0.kind == .autoGenerate })
        #expect(editedPlan.actions.allSatisfy { Set(oldEvents.map(\.occurrenceKey)).contains($0.occurrenceKey) == false })
        #expect(editedPlan.alreadyProcessed.isEmpty)
        #expect(editedPlan.skipped.isEmpty)
        #expect(editedPlan.dueCount == 2)
        #expect(editedPlan.remainingCount == 0)

        // 3) 未改 anchor 的规则：旧 skip 仍阻止旧 key 再生成；只有后续新实例（3/31）被补算。
        let oldPlan = try RecurringEngine.plan(for: oldRule, events: oldEvents, through: utcDate(2026, 3, 31, 23), maxPerRun: 10, now: now)
        #expect(oldPlan.actions.map(\.scheduledAt) == [utcDate(2026, 3, 31, 9)])
        #expect(oldPlan.actions[0].kind == .autoGenerate)
        #expect(oldPlan.skipped.map(\.occurrenceKey) == [feb.occurrenceKey])
        #expect(oldPlan.alreadyProcessed.map(\.occurrenceKey) == [jan.occurrenceKey])
        #expect(oldPlan.dueCount == 3)
        #expect(oldPlan.remainingCount == 0)
        #expect(oldPlan.summary.createdCount == 1)
        #expect(oldPlan.summary.skippedCount == 1)
    }

    // MARK: Automatic vs remind

    @Test("SERVICE 自动模式 vs 仅提醒：自动生成 result；仅提醒只建 pending 不生成交易；确认后 confirmed；跳过阻止")
    func automaticVersusRemindMode() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let through = utcDate(2026, 3, 31, 23)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let autoRule = Fixtures.rule(frequency: .monthly, anchor: anchor, mode: .automatic)
        let remindRule = Fixtures.rule(frequency: .monthly, anchor: anchor, mode: .remind)

        // 自动模式：3 个 autoGenerate 动作。
        let autoPlan = try RecurringEngine.plan(for: autoRule, events: [], through: through, maxPerRun: 10, now: now)
        #expect(autoPlan.mode == .automatic)
        #expect(autoPlan.actions.count == 3)
        #expect(autoPlan.actions.allSatisfy { $0.kind == .autoGenerate })
        #expect(autoPlan.actions.map(\.scheduledAt) == [anchor, utcDate(2026, 2, 28, 9), utcDate(2026, 3, 31, 9)])
        #expect(autoPlan.summary.createdCount == 3)
        #expect(autoPlan.summary.pendingCount == 0)
        #expect(autoPlan.summary.processedFrom == anchor)
        #expect(autoPlan.summary.processedThrough == utcDate(2026, 3, 31, 9))
        // followUpEvent 映射：autoGenerate → result(autoGenerated = true, 交易 ID = 确定性 ID)。
        let autoFollowUps = autoPlan.actions.map { RecurringEngine.followUpEvent(for: autoRule, action: $0, recordedAt: now.addingTimeInterval(1)) }
        #expect(autoFollowUps.allSatisfy { $0.kind == .result && $0.autoGenerated == true })
        #expect(autoFollowUps.map(\.transactionID) == autoPlan.actions.map(\.deterministicTransactionID))
        #expect(autoPlan.actions.map(\.deterministicTransactionID) == autoPlan.actions.map { RecurringEngine.transactionID(forOccurrenceKey: $0.occurrenceKey) })

        // 仅提醒模式：同样到期实例 → 只产生 remindPending；createdCount = 0，pendingCount = 3。
        let remindPlan = try RecurringEngine.plan(for: remindRule, events: [], through: through, maxPerRun: 10, now: now)
        #expect(remindPlan.mode == .remind)
        #expect(remindPlan.actions.count == 3)
        #expect(remindPlan.actions.allSatisfy { $0.kind == .remindPending })
        #expect(remindPlan.actions.map(\.scheduledAt) == autoPlan.actions.map(\.scheduledAt))
        // pending 保留同一确定性交易 ID，供用户确认时使用；remind 动作本身不得入账。
        #expect(remindPlan.actions.map(\.deterministicTransactionID) == autoPlan.actions.map(\.deterministicTransactionID))
        #expect(remindPlan.summary.createdCount == 0)
        #expect(remindPlan.summary.pendingCount == 3)
        #expect(remindPlan.summary.skippedCount == 0)
        #expect(remindPlan.summary.errorCount == 0)
        #expect(remindPlan.summary.remainingCount == 0)
        #expect(remindPlan.processedFrom == anchor)
        #expect(remindPlan.processedThrough == utcDate(2026, 3, 31, 9))

        // 落库 pending 事件（followUpEvent 映射 remindPending → pending，无 transactionID）。
        var reminderEvents = remindPlan.actions.map { RecurringEngine.followUpEvent(for: remindRule, action: $0, recordedAt: now.addingTimeInterval(2)) }
        #expect(reminderEvents.allSatisfy { $0.kind == .pending && $0.transactionID == nil && $0.autoGenerated == nil })
        let pendingViews = RecurringEngine.merge(reminderEvents)
        #expect(pendingViews.map(\.status) == [.pending, .pending, .pending])
        #expect(pendingViews.allSatisfy { $0.transactionID == nil })
        #expect(RecurringEngine.pending(in: reminderEvents).count == 3)
        #expect(RecurringEngine.pending(in: pendingViews).count == 3)
        for action in remindPlan.actions {
            #expect(RecurringEngine.notificationDedupKey(forOccurrenceKey: action.occurrenceKey) == "recurring.due|\(action.occurrenceKey)")
        }

        // 再次补算：pending 已存在 → 不再重复 pending，也不自动生成；existingPending 3。
        let secondRun = try RecurringEngine.plan(for: remindRule, events: reminderEvents, through: through, maxPerRun: 10, now: now.addingTimeInterval(3))
        #expect(secondRun.actions.isEmpty)
        #expect(secondRun.remainingCount == 0)
        #expect(secondRun.existingPending.map(\.occurrenceKey) == remindPlan.actions.map(\.occurrenceKey))
        #expect(secondRun.pendingCount == 3)
        #expect(secondRun.summary.createdCount == 0)
        #expect(secondRun.summary.pendingCount == 3)
        #expect(secondRun.processedFrom == nil)
        #expect(secondRun.processedThrough == nil)

        // 用户确认第 1 条（result, confirmed=false / autoGenerated false，交易 ID = 动作的确定性 ID）。
        let firstAction = remindPlan.actions[0]
        let secondAction = remindPlan.actions[1]
        reminderEvents.append(RecurringEngine.event(for: remindRule, action: firstAction, kind: .result, autoGenerated: false, recordedAt: now.addingTimeInterval(4)))
        // 用户跳过第 2 条。
        reminderEvents.append(RecurringEngine.event(for: remindRule, action: secondAction, kind: .skip, message: "这个月不交", recordedAt: now.addingTimeInterval(5)))

        let afterUserViews = RecurringEngine.merge(reminderEvents)
        #expect(afterUserViews.map(\.status) == [.confirmed, .skipped, .pending])
        #expect(afterUserViews[0].transactionID == firstAction.deterministicTransactionID)
        #expect(afterUserViews[1].transactionID == nil)

        let afterUserPlan = try RecurringEngine.plan(for: remindRule, events: reminderEvents, through: through, maxPerRun: 10, now: now.addingTimeInterval(6))
        #expect(afterUserPlan.actions.isEmpty)
        #expect(afterUserPlan.alreadyProcessed.map(\.occurrenceKey) == [firstAction.occurrenceKey])
        #expect(afterUserPlan.skipped.map(\.occurrenceKey) == [secondAction.occurrenceKey])
        #expect(afterUserPlan.existingPending.map(\.occurrenceKey) == [remindPlan.actions[2].occurrenceKey])
        #expect(afterUserPlan.summary.createdCount == 0)
        #expect(afterUserPlan.summary.pendingCount == 1)
        #expect(afterUserPlan.summary.skippedCount == 1)
        #expect(afterUserPlan.summary.errorCount == 0)
        #expect(afterUserPlan.summary.remainingCount == 0)

        // 已有 pending 的实例，即使规则后来切到自动模式，也不得静默自动生成（pending 等待用户确认，防止重复）。
        let autoWithPending = try RecurringEngine.plan(for: autoRule, events: reminderEvents, through: through, maxPerRun: 10, now: now.addingTimeInterval(7))
        #expect(autoWithPending.actions.isEmpty)
        #expect(autoWithPending.existingPending.map(\.occurrenceKey) == [remindPlan.actions[2].occurrenceKey])
        #expect(autoWithPending.pendingCount == 1)
        #expect(autoWithPending.summary.createdCount == 0)
    }

    // MARK: Error

    @Test("错误状态：error 不自动重生成、不占上限；成功后 result 覆盖 error；pending 优先于 error")
    func errorStateAndResultOverride() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let through = utcDate(2026, 3, 31, 23)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let occurrences = try RecurringEngine.occurrences(for: rule, through: through, limit: 10).occurrences
        let jan = occurrences[0]
        let feb = occurrences[1]
        let mar = occurrences[2]

        let errorEvent = RecurringEngine.event(for: rule, occurrence: jan, kind: .error, message: "账户已归档", recordedAt: now.addingTimeInterval(1))
        #expect(errorEvent.transactionID == nil)
        let errorViews = RecurringEngine.merge([errorEvent])
        #expect(errorViews.count == 1)
        #expect(errorViews[0].status == .error)
        #expect(errorViews[0].message == "账户已归档")
        #expect(errorViews[0].transactionID == nil)

        let plan = try RecurringEngine.plan(for: rule, events: [errorEvent], through: through, maxPerRun: 10, now: now.addingTimeInterval(2))
        #expect(plan.errors.map(\.occurrenceKey) == [jan.occurrenceKey])
        #expect(plan.errors[0].message == "账户已归档")
        #expect(plan.actions.map(\.occurrenceKey) == [feb.occurrenceKey, mar.occurrenceKey]) // 不重试 Jan
        #expect(plan.actions.allSatisfy { $0.kind == .autoGenerate })
        #expect(plan.alreadyProcessed.isEmpty)
        #expect(plan.remainingCount == 0)
        #expect(plan.processedFrom == feb.scheduledAt)
        #expect(plan.processedThrough == mar.scheduledAt)
        #expect(plan.summary.createdCount == 2)
        #expect(plan.summary.errorCount == 1)
        #expect(plan.summary.pendingCount == 0)
        #expect(plan.summary.remainingCount == 0)
        #expect(plan.summary.messages.contains("账户已归档"))
        #expect(plan.errorCount == 1)

        // 成功结果写入后覆盖 error（即使之后又记录了一条更晚的 error，result 仍优先）。
        let successEvent = RecurringEngine.event(for: rule, occurrence: jan, kind: .result, autoGenerated: true, recordedAt: now.addingTimeInterval(10))
        let lateError = RecurringEngine.event(for: rule, occurrence: jan, kind: .error, message: "迟到的失败", recordedAt: now.addingTimeInterval(20))
        let overrideViews = RecurringEngine.merge([errorEvent, successEvent, lateError])
        let janView = overrideViews.first { $0.occurrenceKey == jan.occurrenceKey }
        #expect(overrideViews.count == 1)
        #expect(janView?.status == .autoGenerated)
        #expect(janView?.transactionID == jan.deterministicTransactionID)
        #expect(janView?.message == nil) // 生效的 result 事件没有 message
        #expect(RecurringEngine.latestError(for: jan.occurrenceKey, in: [errorEvent, successEvent, lateError])?.message == "迟到的失败")
        #expect(RecurringEngine.latestError(for: jan.occurrenceKey, in: overrideViews) == nil)

        let afterSuccess = try RecurringEngine.plan(
            for: rule,
            events: [errorEvent, successEvent, lateError],
            through: through,
            maxPerRun: 10,
            now: now.addingTimeInterval(30)
        )
        #expect(afterSuccess.errors.isEmpty)
        #expect(afterSuccess.errorCount == 0)
        #expect(afterSuccess.alreadyProcessed.map(\.occurrenceKey) == [jan.occurrenceKey])
        #expect(afterSuccess.actions.map(\.occurrenceKey) == [feb.occurrenceKey, mar.occurrenceKey])
        #expect(afterSuccess.summary.errorCount == 0)
        #expect(afterSuccess.summary.createdCount == 2)
        #expect(!afterSuccess.summary.messages.contains("账户已归档"))

        // error + pending：pending 生效（pending > error），plan 归为 existingPending 而非 errors。
        let pendingEvent = RecurringEngine.event(for: rule, occurrence: feb, kind: .pending, recordedAt: now.addingTimeInterval(40))
        let febError = RecurringEngine.event(for: rule, occurrence: feb, kind: .error, message: "失败", recordedAt: now.addingTimeInterval(50))
        let pendingPlan = try RecurringEngine.plan(
            for: rule,
            events: [errorEvent, successEvent, lateError, pendingEvent, febError],
            through: through,
            maxPerRun: 10,
            now: now.addingTimeInterval(60)
        )
        #expect(pendingPlan.errors.isEmpty)
        #expect(pendingPlan.existingPending.map(\.occurrenceKey) == [feb.occurrenceKey])
        #expect(pendingPlan.actions.map(\.occurrenceKey) == [mar.occurrenceKey])
        #expect(pendingPlan.summary.pendingCount == 1)
        #expect(pendingPlan.summary.errorCount == 0)

        // 错误事件不占补算上限：error 的 Jan 之后，maxPerRun = 1 仍先补 Feb，不重复处理 Jan。
        let limited = try RecurringEngine.plan(for: rule, events: [errorEvent], through: through, maxPerRun: 1, now: now)
        #expect(limited.actions.map(\.occurrenceKey) == [feb.occurrenceKey])
        #expect(limited.errors.map(\.occurrenceKey) == [jan.occurrenceKey])
        #expect(limited.remainingCount == 1)
    }

    // MARK: maxPerRun / remaining

    @Test("每规则单次最多 maxPerRun 条：分批推进、remaining 递减、最终全部处理且不重复")
    func maxPerRunProgressesInBatches() throws {
        let anchor = utcDate(2026, 1, 1, 9)
        let through = utcDate(2026, 1, 5, 9) // 5 条到期
        let rule = Fixtures.rule(frequency: .daily, anchor: anchor)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 未执行任何动作前，maxPerRun = 0 只数数：无动作、remaining = 5、无处理范围。
        let dryRun = try RecurringEngine.plan(for: rule, events: [], through: through, maxPerRun: 0, now: now)
        #expect(dryRun.actions.isEmpty)
        #expect(dryRun.dueCount == 5)
        #expect(dryRun.remainingCount == 5)
        #expect(dryRun.isTruncated)
        #expect(dryRun.processedFrom == nil)
        #expect(dryRun.processedThrough == nil)
        #expect(dryRun.summary.createdCount == 0)
        #expect(dryRun.summary.remainingCount == 5)
        #expect(dryRun.messages.contains { $0.contains("仍有 5 条") })

        var events: [OccurrenceEventPayload] = []
        var created: [RecurringPlannedAction] = []
        var summaries: [RecurringRunSummary] = []

        // 第 1 次：1/1、1/2，remaining 3。
        let p1 = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 2, now: now.addingTimeInterval(1))
        #expect(p1.actions.map(\.scheduledAt) == [utcDate(2026, 1, 1, 9), utcDate(2026, 1, 2, 9)])
        #expect(p1.remainingCount == 3)
        #expect(p1.dueCount == 5)
        #expect(p1.processedFrom == utcDate(2026, 1, 1, 9))
        #expect(p1.processedThrough == utcDate(2026, 1, 2, 9))
        #expect(p1.summary.createdCount == 2)
        #expect(p1.summary.remainingCount == 3)
        #expect(p1.messages.contains { $0.contains("仍有 3 条") })
        created.append(contentsOf: p1.actions)
        summaries.append(p1.summary)
        events.append(contentsOf: p1.actions.map { RecurringEngine.followUpEvent(for: rule, action: $0, recordedAt: now.addingTimeInterval(2)) })

        // 第 2 次：已处理的 1/1、1/2 不再占预算 → 1/3、1/4，remaining 1。
        let p2 = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 2, now: now.addingTimeInterval(3))
        #expect(p2.actions.map(\.scheduledAt) == [utcDate(2026, 1, 3, 9), utcDate(2026, 1, 4, 9)])
        #expect(p2.alreadyProcessed.map(\.scheduledAt) == [utcDate(2026, 1, 1, 9), utcDate(2026, 1, 2, 9)])
        #expect(p2.remainingCount == 1)
        #expect(p2.processedFrom == utcDate(2026, 1, 3, 9))
        #expect(p2.processedThrough == utcDate(2026, 1, 4, 9))
        #expect(p2.summary.createdCount == 2)
        #expect(p2.summary.remainingCount == 1)
        created.append(contentsOf: p2.actions)
        summaries.append(p2.summary)
        events.append(contentsOf: p2.actions.map { RecurringEngine.followUpEvent(for: rule, action: $0, recordedAt: now.addingTimeInterval(4)) })

        // 第 3 次：只剩 1/5，全部完成，remaining 0、无截断提示。
        let p3 = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 2, now: now.addingTimeInterval(5))
        #expect(p3.actions.map(\.scheduledAt) == [utcDate(2026, 1, 5, 9)])
        #expect(p3.alreadyProcessed.count == 4)
        #expect(p3.remainingCount == 0)
        #expect(!p3.isTruncated)
        #expect(p3.summary.createdCount == 1)
        #expect(p3.summary.remainingCount == 0)
        #expect(!p3.messages.contains { $0.contains("仍有") })
        created.append(contentsOf: p3.actions)
        summaries.append(p3.summary)
        events.append(contentsOf: p3.actions.map { RecurringEngine.followUpEvent(for: rule, action: $0, recordedAt: now.addingTimeInterval(6)) })

        // 第 4 次：全部已处理，无动作。
        let p4 = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 2, now: now.addingTimeInterval(7))
        #expect(p4.actions.isEmpty)
        #expect(p4.alreadyProcessed.count == 5)
        #expect(p4.remainingCount == 0)
        #expect(p4.summary.createdCount == 0)
        #expect(p4.processedFrom == nil)
        #expect(p4.processedThrough == nil)

        // 5 条全部创建，时间不重不漏，交易 ID 唯一；summary 合计 = 5。
        #expect(created.map(\.scheduledAt) == (0..<5).map { utcDate(2026, 1, 1 + $0, 9) })
        #expect(Set(created.map(\.occurrenceKey)).count == 5)
        #expect(Set(created.map(\.deterministicTransactionID)).count == 5)
        #expect(summaries.reduce(0) { $0 + $1.createdCount } == 5)
        #expect(summaries.reduce(0) { $0 + $1.remainingCount } == 3 + 1 + 0)
    }

    @Test("历史 skip/pending/error 不占用 maxPerRun：7 条到期中前 6 条已有事件，max=1 仍补到最新的新实例")
    func existingStatesDoNotConsumeBudget() throws {
        let anchor = utcDate(2026, 1, 1, 9)
        let through = utcDate(2026, 1, 7, 9) // 7 条
        let rule = Fixtures.rule(frequency: .daily, anchor: anchor)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let occurrences = try RecurringEngine.occurrences(for: rule, through: through, limit: 10).occurrences
        #expect(occurrences.count == 7)

        var events: [OccurrenceEventPayload] = []
        for index in 0..<4 {
            events.append(RecurringEngine.event(for: rule, occurrence: occurrences[index], kind: .skip, recordedAt: now.addingTimeInterval(Double(index))))
        }
        events.append(RecurringEngine.event(for: rule, occurrence: occurrences[4], kind: .error, message: "失败", recordedAt: now.addingTimeInterval(10)))
        events.append(RecurringEngine.event(for: rule, occurrence: occurrences[5], kind: .pending, recordedAt: now.addingTimeInterval(20)))

        let plan = try RecurringEngine.plan(for: rule, events: events, through: through, maxPerRun: 1, now: now.addingTimeInterval(30))
        #expect(plan.actions.map(\.occurrenceKey) == [occurrences[6].occurrenceKey]) // 最新一条新实例仍被补算
        #expect(plan.actions[0].scheduledAt == utcDate(2026, 1, 7, 9))
        #expect(plan.remainingCount == 0)
        #expect(plan.dueCount == 7)
        #expect(plan.skipped.count == 4)
        #expect(plan.errors.count == 1)
        #expect(plan.existingPending.count == 1)
        #expect(plan.alreadyProcessed.isEmpty)
        #expect(plan.processedFrom == utcDate(2026, 1, 7, 9))
        #expect(plan.processedThrough == utcDate(2026, 1, 7, 9))
        #expect(plan.summary.createdCount == 1)
        #expect(plan.summary.pendingCount == 1)
        #expect(plan.summary.skippedCount == 4)
        #expect(plan.summary.errorCount == 1)
        #expect(plan.summary.remainingCount == 0)
        #expect(plan.messages.contains("失败"))
    }

    @Test("计划只认当前规则真实到期实例：未来事件、其他规则事件、改 anchor 前的旧 key 事件均不参与")
    func planIgnoresFutureOtherRuleAndStaleEvents() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let occurrences = try RecurringEngine.occurrences(for: rule, through: utcDate(2026, 3, 31, 23), limit: 10).occurrences
        #expect(occurrences.count == 3)
        let jan = occurrences[0]
        let feb = occurrences[1]
        let mar = occurrences[2]

        // 未来事件（3/31）在 through = 2/28 时不计入。
        let futureEvent = RecurringEngine.event(for: rule, occurrence: mar, kind: .result, autoGenerated: true, recordedAt: now.addingTimeInterval(1))
        let throughFeb = utcDate(2026, 2, 28, 23)
        let febPlan = try RecurringEngine.plan(for: rule, events: [futureEvent], through: throughFeb, maxPerRun: 10, now: now)
        #expect(febPlan.dueCount == 2)
        #expect(febPlan.actions.map(\.scheduledAt) == [utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9)])
        #expect(febPlan.alreadyProcessed.isEmpty)
        #expect(febPlan.remainingCount == 0)

        // through 延到 3 月后，3/31 才成为已处理。
        let marPlan = try RecurringEngine.plan(for: rule, events: [futureEvent], through: utcDate(2026, 3, 31, 23), maxPerRun: 10, now: now)
        #expect(marPlan.dueCount == 3)
        #expect(marPlan.alreadyProcessed.map(\.occurrenceKey) == [mar.occurrenceKey])
        #expect(marPlan.actions.map(\.occurrenceKey) == [jan.occurrenceKey, feb.occurrenceKey])

        // 其他规则（不同 ruleID）的 result 事件不参与本规则。
        let otherRule = Fixtures.rule(id: Fixtures.otherRuleID, frequency: .monthly, anchor: anchor)
        let otherOcc = try RecurringEngine.occurrence(for: otherRule, index: 0)
        #expect(otherOcc.occurrenceKey != jan.occurrenceKey)
        let otherEvent = RecurringEngine.event(for: otherRule, occurrence: otherOcc, kind: .result, autoGenerated: true, recordedAt: now.addingTimeInterval(2))
        let otherPlan = try RecurringEngine.plan(for: rule, events: [otherEvent], through: utcDate(2026, 3, 31, 23), maxPerRun: 10, now: now)
        #expect(otherPlan.actions.map(\.scheduledAt) == [jan.scheduledAt, feb.scheduledAt, mar.scheduledAt])
        #expect(otherPlan.alreadyProcessed.isEmpty)
        #expect(otherPlan.remainingCount == 0)

        // 旧 anchor 规则产生的 key 事件（scheduledAt 在当前排期中不是真实实例）不参与当前规则。
        let oldRule = Fixtures.rule(frequency: .monthly, anchor: utcDate(2026, 1, 15, 9))
        let oldOcc = try RecurringEngine.occurrence(for: oldRule, index: 0)
        let staleEvent = RecurringEngine.event(for: oldRule, occurrence: oldOcc, kind: .result, autoGenerated: true, recordedAt: now.addingTimeInterval(3))
        let changedRule = Fixtures.rule(frequency: .monthly, anchor: anchor)
        let stalePlan = try RecurringEngine.plan(for: changedRule, events: [staleEvent], through: utcDate(2026, 3, 31, 23), maxPerRun: 10, now: now)
        #expect(stalePlan.actions.count == 3)
        #expect(stalePlan.alreadyProcessed.isEmpty)
        #expect(stalePlan.remainingCount == 0)
    }

    // MARK: Disabled

    @Test("停用规则：日程仍可计算下次日期，但补算计划为空且不标记 remaining；历史事件保留")
    func disabledRulePlanning() throws {
        let anchor = utcDate(2026, 1, 31, 9)
        let through = utcDate(2026, 3, 31, 23)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rule = Fixtures.rule(frequency: .monthly, anchor: anchor, isEnabled: false)
        #expect(RecurringEngine.validationIssues(for: rule).isEmpty)

        // 停用不影响纯日程查询（UI 可展示“下次日期”）；是否执行补算由 plan 拦截。
        #expect(try RecurringEngine.occurrences(for: rule, through: through).occurrences.count == 3)
        #expect(try RecurringEngine.nextOccurrence(after: anchor, rule: rule)?.scheduledAt == utcDate(2026, 2, 28, 9))

        let existingEvent = RecurringEngine.event(
            for: rule,
            occurrence: try RecurringEngine.occurrence(for: rule, index: 0),
            kind: .result,
            autoGenerated: true,
            recordedAt: now
        )
        let plan = try RecurringEngine.plan(for: rule, events: [existingEvent], through: through, maxPerRun: 10, now: now)
        #expect(!plan.ruleIsEnabled)
        #expect(plan.actions.isEmpty)
        #expect(plan.remainingCount == 0)
        #expect(!plan.isTruncated)
        #expect(plan.dueCount == 0)
        #expect(plan.dueFrom == nil)
        #expect(plan.dueThrough == nil)
        #expect(plan.processedFrom == nil)
        #expect(plan.processedThrough == nil)
        #expect(plan.alreadyProcessed.isEmpty)
        #expect(plan.skipped.isEmpty)
        #expect(plan.errors.isEmpty)
        #expect(plan.existingPending.isEmpty)
        #expect(plan.messages == ["规则已停用，未执行补算。"])
        let summary = plan.summary
        #expect(summary.createdCount == 0)
        #expect(summary.pendingCount == 0)
        #expect(summary.skippedCount == 0)
        #expect(summary.errorCount == 0)
        #expect(summary.remainingCount == 0)
        #expect(summary.messages == ["规则已停用，未执行补算。"])
        #expect(summary.processedFrom == nil)
        #expect(summary.processedThrough == nil)
        #expect(summary.ranAt == now)

        // 历史事件本身不受停用影响，仍能归并展示。
        #expect(RecurringEngine.merge([existingEvent]).map(\.status) == [.autoGenerated])
    }
}
