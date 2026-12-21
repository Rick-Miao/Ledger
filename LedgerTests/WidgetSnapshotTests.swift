import Foundation
import Testing
@testable import LedgerCore

@Suite("Widget 只读快照与隐私门禁")
struct WidgetSnapshotTests {
    @Test("快照编码/解码保留时间戳与字段；敏感展示需同时满足允许、未隐藏、未锁定")
    func snapshotRoundTripAndPrivacyGate() throws {
        let suite = "ledger.widget.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            currencyCode: "AUD",
            sensitiveDisplayAllowed: true,
            netWorthMinor: 123_456,
            assetMinor: 200_000,
            liabilityMinor: 76_544,
            monthlyExpenseMinor: 45_600,
            monthlyIncomeMinor: 100_000,
            budgetName: "月度预算",
            budgetUsageMinor: 45_600,
            budgetAvailableMinor: 150_000,
            budgetOverspent: false,
            accountCount: 3,
            hasAnyData: true
        )
        WidgetSnapshotStore.save(snapshot, defaults: defaults)
        let loaded = try #require(WidgetSnapshotStore.load(defaults: defaults))
        #expect(loaded == snapshot)
        #expect(loaded.currencyCode == "AUD")
        #expect(loaded.netWorthMinor == 123_456)
        #expect(!loaded.isStale(at: now.addingTimeInterval(60)))
        #expect(loaded.isStale(at: now.addingTimeInterval(WidgetSnapshot.maximumFreshness + 1)))

        #expect(WidgetSnapshotStore.canDisplaySensitive(snapshot, defaults: defaults))
        WidgetSnapshotStore.save(snapshot, defaults: defaults)
        defaults.set(true, forKey: WidgetSnapshotStore.privacyHiddenKey)
        #expect(!WidgetSnapshotStore.canDisplaySensitive(snapshot, defaults: defaults))
        defaults.set(false, forKey: WidgetSnapshotStore.privacyHiddenKey)
        defaults.set(true, forKey: WidgetSnapshotStore.lockStateKey)
        #expect(!WidgetSnapshotStore.canDisplaySensitive(snapshot, defaults: defaults))
        defaults.set(false, forKey: WidgetSnapshotStore.lockStateKey)
        #expect(WidgetSnapshotStore.canDisplaySensitive(snapshot, defaults: defaults))

        var disallowed = snapshot
        disallowed.sensitiveDisplayAllowed = false
        #expect(!WidgetSnapshotStore.canDisplaySensitive(disallowed, defaults: defaults))
    }

    @Test("空快照/默认值不伪造金额或额度；清空后读不到旧快照")
    func emptySnapshotAndClear() {
        let suite = "ledger.widget.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // 快照日期按毫秒精度编解码；测试使用整秒时间，避免 Date() 亚毫秒截断造成误报。
        let empty = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 1_800_000_000), currencyCode: "CNY", sensitiveDisplayAllowed: false, accountCount: 0, hasAnyData: false)
        #expect(empty.netWorthMinor == nil)
        #expect(empty.assetMinor == nil)
        #expect(empty.liabilityMinor == nil)
        #expect(empty.monthlyExpenseMinor == nil)
        WidgetSnapshotStore.save(empty, defaults: defaults)
        #expect(WidgetSnapshotStore.load(defaults: defaults) == empty)
        WidgetSnapshotStore.clear(defaults: defaults)
        #expect(WidgetSnapshotStore.load(defaults: defaults) == nil)
        #expect(!WidgetSnapshotStore.isAmountsHiddenNow(defaults: defaults))
        #expect(!WidgetSnapshotStore.isLockedNow(defaults: defaults))
    }
}
