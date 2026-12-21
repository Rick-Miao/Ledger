import AppIntents
import Foundation
import LedgerCore

enum ShortcutTransactionKind: String, AppEnum {
    case expense
    case income
    case transfer
    case adjustment
    case sharedExpense

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "记账类型" }
    static var caseDisplayRepresentations: [ShortcutTransactionKind: DisplayRepresentation] {
        [
            .expense: "支出",
            .income: "收入",
            .transfer: "转账",
            .adjustment: "余额校准",
            .sharedExpense: "个人分账"
        ]
    }

    var transactionKind: TransactionKind {
        switch self {
        case .expense: return .expense
        case .income: return .income
        case .transfer: return .transfer
        case .adjustment: return .adjustment
        case .sharedExpense: return .sharedExpense
        }
    }
}

/// 只打开“记一笔”草稿，不直接写入；Siri 不朗读任何账目金额。
struct OpenQuickAddIntent: AppIntent {
    static let title: LocalizedStringResource = "用 Ledger 记一笔"
    static let description = IntentDescription("打开 Ledger 的记账草稿；需要你在应用内确认后才会保存。")
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "记账类型")
    var kind: ShortcutTransactionKind?

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        ShortcutRequestStore.post(.quickAdd(kind: kind?.transactionKind ?? .expense, templateID: nil, accountID: nil))
        return .result(dialog: "已打开 Ledger 记账草稿，请在确认后保存。")
    }
}

struct OpenBillsIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 Ledger 账单"
    static let description = IntentDescription("打开 Ledger 的账单页面。")
    static var supportedModes: IntentModes { .foreground }
    init() {}
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ShortcutRequestStore.post(.bills)
        return .result(dialog: "已打开 Ledger 账单。")
    }
}

struct OpenAccountsIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 Ledger 账户"
    static let description = IntentDescription("打开 Ledger 的账户页面。")
    static var supportedModes: IntentModes { .foreground }
    init() {}
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ShortcutRequestStore.post(.accounts)
        return .result(dialog: "已打开 Ledger 账户。")
    }
}

struct OpenStatisticsIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 Ledger 统计"
    static let description = IntentDescription("打开 Ledger 的统计页面。")
    static var supportedModes: IntentModes { .foreground }
    init() {}
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ShortcutRequestStore.post(.statistics)
        return .result(dialog: "已打开 Ledger 统计。")
    }
}

struct OpenTemplatesIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 Ledger 快速记账模板"
    static let description = IntentDescription("打开 Ledger 的模板列表，选择模板后填充草稿并确认。")
    static var supportedModes: IntentModes { .foreground }
    init() {}
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ShortcutRequestStore.post(.templates)
        return .result(dialog: "已打开 Ledger 模板列表。")
    }
}

struct LedgerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenQuickAddIntent(),
            phrases: ["用 \(.applicationName) 记一笔", "在 \(.applicationName) 记一笔"],
            shortTitle: "记一笔",
            systemImageName: "plus.circle.fill"
        )
        AppShortcut(
            intent: OpenBillsIntent(),
            phrases: ["打开 \(.applicationName) 账单"],
            shortTitle: "打开账单",
            systemImageName: "list.bullet.rectangle.portrait"
        )
        AppShortcut(
            intent: OpenStatisticsIntent(),
            phrases: ["查看 \(.applicationName) 统计"],
            shortTitle: "查看统计",
            systemImageName: "chart.xyaxis.line"
        )
        AppShortcut(
            intent: OpenTemplatesIntent(),
            phrases: ["打开 \(.applicationName) 记账模板"],
            shortTitle: "快速记账模板",
            systemImageName: "square.stack.3d.up.fill"
        )
    }
}
