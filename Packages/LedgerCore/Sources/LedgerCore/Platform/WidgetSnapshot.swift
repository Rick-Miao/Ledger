import Foundation

/// Widget 只读快照（带生成时间戳）。它是派生展示数据，绝不作为账本余额事实来源。
/// 默认不包含任何金额；只有用户明确允许敏感展示、金额未隐藏且应用未锁定时才写入金额。
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var currencyCode: String
    public var sensitiveDisplayAllowed: Bool
    public var netWorthMinor: Int64?
    public var assetMinor: Int64?
    public var liabilityMinor: Int64?
    public var monthlyExpenseMinor: Int64?
    public var monthlyIncomeMinor: Int64?
    public var budgetName: String?
    public var budgetUsageMinor: Int64?
    public var budgetAvailableMinor: Int64?
    public var budgetOverspent: Bool?
    public var accountCount: Int
    public var hasAnyData: Bool

    public init(
        generatedAt: Date,
        currencyCode: String,
        sensitiveDisplayAllowed: Bool = false,
        netWorthMinor: Int64? = nil,
        assetMinor: Int64? = nil,
        liabilityMinor: Int64? = nil,
        monthlyExpenseMinor: Int64? = nil,
        monthlyIncomeMinor: Int64? = nil,
        budgetName: String? = nil,
        budgetUsageMinor: Int64? = nil,
        budgetAvailableMinor: Int64? = nil,
        budgetOverspent: Bool? = nil,
        accountCount: Int = 0,
        hasAnyData: Bool = false
    ) {
        self.generatedAt = generatedAt
        self.currencyCode = currencyCode
        self.sensitiveDisplayAllowed = sensitiveDisplayAllowed
        self.netWorthMinor = netWorthMinor
        self.assetMinor = assetMinor
        self.liabilityMinor = liabilityMinor
        self.monthlyExpenseMinor = monthlyExpenseMinor
        self.monthlyIncomeMinor = monthlyIncomeMinor
        self.budgetName = budgetName
        self.budgetUsageMinor = budgetUsageMinor
        self.budgetAvailableMinor = budgetAvailableMinor
        self.budgetOverspent = budgetOverspent
        self.accountCount = accountCount
        self.hasAnyData = hasAnyData
    }

    public static let maximumFreshness: TimeInterval = 24 * 60 * 60

    public func isStale(at date: Date = Date()) -> Bool {
        date.timeIntervalSince(generatedAt) > Self.maximumFreshness
    }
}

public enum WidgetSnapshotStore {
    public static let appGroupID = "group.com.rickmiao.Ledger"
    public static let snapshotKey = "ledger.widget.snapshot.v1"
    public static let privacyHiddenKey = "ledger.amountsHidden"
    public static let lockStateKey = "ledger.lock.isLocked"
    public static let lockEnabledKey = "ledger.lock.enabled"

    public static func sharedDefaults() -> UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    public static func save(_ snapshot: WidgetSnapshot, defaults: UserDefaults? = nil) {
        let target = defaults ?? sharedDefaults()
        if let data = try? RecordPayloadCodec.encode(snapshot) {
            target.set(data, forKey: snapshotKey)
        }
    }

    public static func load(defaults: UserDefaults? = nil) -> WidgetSnapshot? {
        let target = defaults ?? sharedDefaults()
        guard let data = target.data(forKey: snapshotKey) else { return nil }
        return try? RecordPayloadCodec.decode(WidgetSnapshot.self, from: data)
    }

    public static func clear(defaults: UserDefaults? = nil) {
        let target = defaults ?? sharedDefaults()
        target.removeObject(forKey: snapshotKey)
        target.removeObject(forKey: privacyHiddenKey)
        target.removeObject(forKey: lockStateKey)
        target.removeObject(forKey: lockEnabledKey)
    }

    public static func isAmountsHiddenNow(defaults: UserDefaults? = nil) -> Bool {
        (defaults ?? sharedDefaults()).bool(forKey: privacyHiddenKey)
    }

    public static func isLockedNow(defaults: UserDefaults? = nil) -> Bool {
        (defaults ?? sharedDefaults()).bool(forKey: lockStateKey)
    }

    /// 供 Widget 读快照前立即判断是否仍允许展示敏感金额。
    public static func canDisplaySensitive(_ snapshot: WidgetSnapshot, defaults: UserDefaults? = nil) -> Bool {
        snapshot.sensitiveDisplayAllowed && !isAmountsHiddenNow(defaults: defaults) && !isLockedNow(defaults: defaults)
    }
}
