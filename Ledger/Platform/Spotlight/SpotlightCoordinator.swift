import Foundation
import Observation
import CoreSpotlight
import UniformTypeIdentifiers

/// 仅索引非敏感功能入口（“记一笔 / 账单 / 账户 / 统计”等）；绝不索引交易备注、商家、余额或账户名。
@MainActor
@Observable
final class SpotlightCoordinator {
    static let shared = SpotlightCoordinator()

    private(set) var isEnabled: Bool
    private(set) var lastError: String?
    private(set) var lastIndexedAt: Date?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let enabledKey = "ledger.spotlight.enabled"
    @ObservationIgnored private let domainIdentifier = "com.rickmiao.Ledger.entry"
    @ObservationIgnored private let isUITesting: Bool

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isUITesting = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        if defaults.object(forKey: enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = defaults.bool(forKey: enabledKey)
        }
    }

    /// 供测试注入独立 defaults；生产共享实例由 `shared` 提供。
    static func makeForTesting(defaults: UserDefaults) -> SpotlightCoordinator {
        SpotlightCoordinator(defaults: defaults)
    }

    struct Entry: Sendable {
        let identifier: String
        let title: String
        let description: String
        let keywords: [String]
        let request: ShortcutRequest
    }

    static let entries: [Entry] = [
        Entry(identifier: "ledger.entry.quickAdd", title: "记一笔", description: "打开 Ledger 记账草稿", keywords: ["Ledger", "记账", "记一笔"], request: .quickAdd(kind: .expense, templateID: nil, accountID: nil)),
        Entry(identifier: "ledger.entry.bills", title: "账单", description: "打开 Ledger 账单列表", keywords: ["Ledger", "账单", "流水"], request: .bills),
        Entry(identifier: "ledger.entry.accounts", title: "账户", description: "打开 Ledger 账户列表", keywords: ["Ledger", "账户", "资产"], request: .accounts),
        Entry(identifier: "ledger.entry.statistics", title: "统计", description: "打开 Ledger 统计报表", keywords: ["Ledger", "统计", "报表"], request: .statistics),
        Entry(identifier: "ledger.entry.templates", title: "快速记账模板", description: "打开 Ledger 模板列表", keywords: ["Ledger", "模板", "快速记账"], request: .templates),
        Entry(identifier: "ledger.entry.budgets", title: "预算", description: "打开 Ledger 预算", keywords: ["Ledger", "预算"], request: .budgets),
        Entry(identifier: "ledger.entry.savings", title: "储蓄目标", description: "打开 Ledger 储蓄目标", keywords: ["Ledger", "储蓄", "目标"], request: .savings)
    ]

    func route(for identifier: String) -> ShortcutRequest? {
        Self.entries.first(where: { $0.identifier == identifier })?.request
    }

    /// 默认索引页面/动作入口；不索引任何财务内容，不需要读取账本。
    func refreshIndex() async {
        guard isEnabled else {
            await clearAll()
            return
        }
        guard !isUITesting else { return }
        let items: [CSSearchableItem] = Self.entries.map { entry in
            let attributes = CSSearchableItemAttributeSet(contentType: .application)
            attributes.title = entry.title
            attributes.contentDescription = entry.description
            attributes.keywords = entry.keywords
            return CSSearchableItem(
                uniqueIdentifier: entry.identifier,
                domainIdentifier: domainIdentifier,
                attributeSet: attributes
            )
        }
        do {
            try await index(items)
            lastIndexedAt = Date()
            lastError = nil
        } catch {
            lastError = "Spotlight 索引入口失败：\(error.localizedDescription)"
        }
    }

    func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        defaults.set(enabled, forKey: enabledKey)
        if enabled {
            await refreshIndex()
        } else {
            await clearAll()
        }
    }

    /// 删除全部数据/关闭入口时清理本应用索引的入口。
    func clearAll() async {
        guard !isUITesting else { return }
        do {
            try await deleteDomain()
            lastError = nil
        } catch {
            lastError = "清理 Spotlight 索引失败：\(error.localizedDescription)"
        }
    }

    private func index(_ items: [CSSearchableItem]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            CSSearchableIndex.default().indexSearchableItems(items) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private func deleteDomain() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier]) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}
