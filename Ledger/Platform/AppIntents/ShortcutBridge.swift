import Foundation
import LedgerCore

/// App Intents / Widget 深链的中性请求。Intent 不直接写账：只投递“打开草稿/页面”的意图，
/// 由解锁后的根视图打开表单，最终保存仍走 LedgerStore 的统一校验。
enum ShortcutRequest: Codable, Equatable, Sendable {
    case quickAdd(kind: TransactionKind, templateID: UUID?, accountID: UUID?)
    case bills
    case accounts
    case statistics
    case templates
    case budgets
    case savings
    case settings
}

enum ShortcutRequestStore {
    static let key = "ledger.pendingShortcut.v1"

    private static func targets() -> [UserDefaults] {
        var result: [UserDefaults] = []
        if let group = UserDefaults(suiteName: WidgetSnapshotStore.appGroupID) { result.append(group) }
        result.append(.standard)
        return result
    }

    static func post(_ request: ShortcutRequest) {
        guard let data = try? RecordPayloadCodec.encode(request) else { return }
        for defaults in targets() { defaults.set(data, forKey: key) }
    }

    /// 首次调用后清除；锁定/未完成引导时由根视图保留至可处理。
    static func peek() -> ShortcutRequest? {
        for defaults in targets() {
            guard let data = defaults.data(forKey: key) else { continue }
            if let request = try? RecordPayloadCodec.decode(ShortcutRequest.self, from: data) { return request }
        }
        return nil
    }

    static func consume() -> ShortcutRequest? {
        guard let request = peek() else { return nil }
        clear()
        return request
    }

    static func clear() {
        for defaults in targets() { defaults.removeObject(forKey: key) }
    }

    /// URL 深链解析（Widget / Spotlight / 快捷指令共用）：`ledger://quick-add?kind=expense&template=...`。
    static func request(from url: URL) -> ShortcutRequest? {
        guard url.scheme?.lowercased() == "ledger" else { return nil }
        let host = (url.host ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        func uuid(_ name: String) -> UUID? { query[name].flatMap(UUID.init(uuidString:)) }
        switch host {
        case "quick-add", "quickadd", "add":
            let kind = TransactionKind(rawValue: query["kind"] ?? "expense") ?? .expense
            let allowed: Set<TransactionKind> = [.expense, .income, .transfer, .adjustment, .sharedExpense]
            let safeKind = allowed.contains(kind) ? kind : .expense
            return .quickAdd(kind: safeKind, templateID: uuid("template"), accountID: uuid("account"))
        case "bills": return .bills
        case "accounts": return .accounts
        case "statistics", "stats": return .statistics
        case "templates": return .templates
        case "budgets": return .budgets
        case "savings": return .savings
        case "settings": return .settings
        case "overview", "home": return nil
        default: return nil
        }
    }
}
