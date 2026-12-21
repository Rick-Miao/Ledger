import Foundation

public enum AccountNature: String, Codable, CaseIterable, Sendable {
    case asset
    case liability

    public var title: String {
        switch self {
        case .asset: return "资产"
        case .liability: return "负债"
        }
    }
}

public enum SystemAccountKind: String, Codable, CaseIterable, Sendable {
    case receivable
    case payable

    public var title: String {
        switch self {
        case .receivable: return "应收"
        case .payable: return "应付"
        }
    }

    public var accountNamePrefix: String {
        switch self {
        case .receivable: return "分账应收"
        case .payable: return "分账应付"
        }
    }
}

public struct AccountType: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var nature: AccountNature
    public var icon: String
    public var colorHex: String
    public var sortOrder: Int
    public var archived: Bool
    /// 仅信用卡类型启用额度/账单日/还款日配置；不自动推算银行规则。
    public var isCreditCard: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        nature: AccountNature,
        icon: String = "creditcard.fill",
        colorHex: String = "#007AFF",
        sortOrder: Int = 0,
        archived: Bool = false,
        isCreditCard: Bool = false
    ) {
        self.id = id
        self.name = name
        self.nature = nature
        self.icon = icon
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.archived = archived
        self.isCreditCard = isCreditCard
    }
}

public struct AccountGroup: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var sortOrder: Int
    public var archived: Bool

    public init(id: UUID = UUID(), name: String, sortOrder: Int = 0, archived: Bool = false) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.archived = archived
    }
}

public struct Account: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var typeID: UUID
    public var groupID: UUID?
    public var currencyCode: String
    /// 带符号初始余额：资产通常为正；负债欠款为负。
    public var initialBalanceMinor: Int64
    /// 初始余额生效日期（报表时区下当日零点对应的绝对时刻）。
    public var openingDate: Date
    public var icon: String
    public var colorHex: String
    public var sortOrder: Int
    public var isHidden: Bool
    public var isArchived: Bool
    public var creditLimitMinor: Int64?
    public var statementDay: Int?
    public var repaymentDay: Int?
    /// 系统管理的分账内部账户；按 (systemKind, currency) 唯一。
    public var systemKind: SystemAccountKind?

    public var isSystem: Bool { systemKind != nil }

    public init(
        id: UUID = UUID(),
        name: String,
        typeID: UUID,
        groupID: UUID? = nil,
        currencyCode: String,
        initialBalanceMinor: Int64 = 0,
        openingDate: Date = Date(),
        icon: String = "wallet.pass.fill",
        colorHex: String = "#007AFF",
        sortOrder: Int = 0,
        isHidden: Bool = false,
        isArchived: Bool = false,
        creditLimitMinor: Int64? = nil,
        statementDay: Int? = nil,
        repaymentDay: Int? = nil,
        systemKind: SystemAccountKind? = nil
    ) {
        self.id = id
        self.name = name
        self.typeID = typeID
        self.groupID = groupID
        self.currencyCode = currencyCode
        self.initialBalanceMinor = initialBalanceMinor
        self.openingDate = openingDate
        self.icon = icon
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.isHidden = isHidden
        self.isArchived = isArchived
        self.creditLimitMinor = creditLimitMinor
        self.statementDay = statementDay
        self.repaymentDay = repaymentDay
        self.systemKind = systemKind
    }
}

public enum CategoryDirection: String, Codable, CaseIterable, Sendable {
    case income
    case expense

    public var title: String {
        switch self {
        case .income: return "收入"
        case .expense: return "支出"
        }
    }
}

public struct Category: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var direction: CategoryDirection
    public var parentID: UUID?
    public var icon: String
    public var colorHex: String
    public var sortOrder: Int
    public var archived: Bool
    /// “未分类”系统分类不可删除/归档，保证每笔收支始终有合法分类。
    public var isSystem: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        direction: CategoryDirection,
        parentID: UUID? = nil,
        icon: String = "tag.fill",
        colorHex: String = "#8E8E93",
        sortOrder: Int = 0,
        archived: Bool = false,
        isSystem: Bool = false
    ) {
        self.id = id
        self.name = name
        self.direction = direction
        self.parentID = parentID
        self.icon = icon
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.archived = archived
        self.isSystem = isSystem
    }
}

public struct Tag: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var colorHex: String
    public var sortOrder: Int
    public var archived: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = "#5856D6",
        sortOrder: Int = 0,
        archived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.archived = archived
    }
}

public enum CounterpartyKind: String, Codable, CaseIterable, Sendable {
    case merchant
    case person
    case other

    public var title: String {
        switch self {
        case .merchant: return "商家"
        case .person: return "联系人"
        case .other: return "其他"
        }
    }
}

public struct Counterparty: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: CounterpartyKind
    public var archived: Bool

    public init(id: UUID = UUID(), name: String, kind: CounterpartyKind = .merchant, archived: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.archived = archived
    }
}

public struct NotificationPreferences: Codable, Equatable, Hashable, Sendable {
    public var recurringReminders: Bool
    public var budgetAlerts: Bool
    public var dailyReminderEnabled: Bool
    public var dailyReminderHour: Int
    public var dailyReminderMinute: Int

    public init(
        recurringReminders: Bool = true,
        budgetAlerts: Bool = true,
        dailyReminderEnabled: Bool = false,
        dailyReminderHour: Int = 20,
        dailyReminderMinute: Int = 0
    ) {
        self.recurringReminders = recurringReminders
        self.budgetAlerts = budgetAlerts
        self.dailyReminderEnabled = dailyReminderEnabled
        self.dailyReminderHour = dailyReminderHour
        self.dailyReminderMinute = dailyReminderMinute
    }
}

public struct LedgerSettings: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var reportingTimeZoneID: String
    public var defaultCurrencyCode: String
    public var firstWeekday: Int
    public var onboardingCompleted: Bool
    public var autoBackupEnabled: Bool
    public var backupRetentionCount: Int
    public var notificationPreferences: NotificationPreferences
    /// Widget 是否允许展示金额（默认关闭，仅显示安全入口/遮盖状态）。
    public var widgetShowsSensitiveAmounts: Bool
    /// 用户为 Widget 选择的币种；nil 时回退 defaultCurrencyCode。
    public var widgetCurrencyCode: String?

    public init(
        id: UUID = LedgerBootstrap.settingsID,
        reportingTimeZoneID: String = TimeZone.current.identifier,
        defaultCurrencyCode: String = "CNY",
        firstWeekday: Int = Calendar.current.firstWeekday,
        onboardingCompleted: Bool = false,
        autoBackupEnabled: Bool = true,
        backupRetentionCount: Int = 7,
        notificationPreferences: NotificationPreferences = NotificationPreferences(),
        widgetShowsSensitiveAmounts: Bool = false,
        widgetCurrencyCode: String? = nil
    ) {
        self.id = id
        self.reportingTimeZoneID = reportingTimeZoneID
        self.defaultCurrencyCode = defaultCurrencyCode
        self.firstWeekday = firstWeekday
        self.onboardingCompleted = onboardingCompleted
        self.autoBackupEnabled = autoBackupEnabled
        self.backupRetentionCount = backupRetentionCount
        self.notificationPreferences = notificationPreferences
        self.widgetShowsSensitiveAmounts = widgetShowsSensitiveAmounts
        self.widgetCurrencyCode = widgetCurrencyCode
    }
}

public enum DatasetStatus: String, Codable, Sendable {
    case active
    case superseded
}

public struct LedgerDataset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var generation: Int64
    public var status: DatasetStatus
    public var createdAt: Date
    public var parentGeneration: Int64?
    public var parentDatasetID: UUID?

    public init(
        id: UUID,
        generation: Int64,
        status: DatasetStatus = .active,
        createdAt: Date = Date(),
        parentGeneration: Int64? = nil,
        parentDatasetID: UUID? = nil
    ) {
        self.id = id
        self.generation = generation
        self.status = status
        self.createdAt = createdAt
        self.parentGeneration = parentGeneration
        self.parentDatasetID = parentDatasetID
    }
}

/// 交易对象/账户类型等实体的默认预置。使用确定性 ID，避免多设备首次启动产生重复默认项。
public enum LedgerBootstrap {
    public static let initialDatasetID = DeterministicID.uuid("ledger.dataset.initial")
    public static let settingsID = DeterministicID.uuid("ledger.settings")
    // 必须与 defaultCategories() 的确定性 key 一致（`expense.uncategorized` / `income.uncategorized`）。
    // 曾经误用 `unclassified`，导致默认分类/手续费回退找不到系统“未分类”分类；保留常量名以免破坏 API。
    public static let expenseUnclassifiedCategoryID = DeterministicID.uuid("category.expense.uncategorized")
    public static let incomeUnclassifiedCategoryID = DeterministicID.uuid("category.income.uncategorized")
    public static let creditCardTypeID = DeterministicID.uuid("accountType.creditCard")

    public static func defaultAccountTypes() -> [AccountType] {
        [
            AccountType(id: DeterministicID.uuid("accountType.cash"), name: "现金", nature: .asset, icon: "banknote.fill", colorHex: "#34C759", sortOrder: 0),
            AccountType(id: DeterministicID.uuid("accountType.bankCard"), name: "银行卡", nature: .asset, icon: "creditcard.fill", colorHex: "#007AFF", sortOrder: 1),
            AccountType(id: DeterministicID.uuid("accountType.savings"), name: "储蓄", nature: .asset, icon: "building.columns.fill", colorHex: "#30B0C7", sortOrder: 2),
            AccountType(id: DeterministicID.uuid("accountType.eWallet"), name: "电子钱包", nature: .asset, icon: "wallet.pass.fill", colorHex: "#FF9500", sortOrder: 3),
            AccountType(id: creditCardTypeID, name: "信用卡", nature: .liability, icon: "creditcard.trianglebadge.exclamationmark.fill", colorHex: "#AF52DE", sortOrder: 4, isCreditCard: true),
            AccountType(id: DeterministicID.uuid("accountType.otherLiability"), name: "其他负债", nature: .liability, icon: "doc.text.fill", colorHex: "#FF3B30", sortOrder: 5),
            AccountType(id: DeterministicID.uuid("accountType.otherAsset"), name: "其他资产", nature: .asset, icon: "cube.fill", colorHex: "#8E8E93", sortOrder: 6)
        ]
    }

    public static func defaultAccountGroups() -> [AccountGroup] {
        [
            AccountGroup(id: DeterministicID.uuid("accountGroup.daily"), name: "日常账户", sortOrder: 0),
            AccountGroup(id: DeterministicID.uuid("accountGroup.savings"), name: "储蓄与投资", sortOrder: 1),
            AccountGroup(id: DeterministicID.uuid("accountGroup.credit"), name: "信用与负债", sortOrder: 2)
        ]
    }

    /// 预置分类：收入/支出各一组、最多两级；带系统“未分类”。
    public static func defaultCategories() -> [Category] {
        var categories: [Category] = []

        func add(
            _ key: String,
            _ name: String,
            direction: CategoryDirection,
            parent: UUID? = nil,
            icon: String = "tag.fill",
            colorHex: String = "#8E8E93",
            order: Int,
            system: Bool = false
        ) {
            categories.append(Category(
                id: DeterministicID.uuid("category.\(key)"),
                name: name,
                direction: direction,
                parentID: parent,
                icon: icon,
                colorHex: colorHex,
                sortOrder: order,
                isSystem: system
            ))
        }

        let foodID = DeterministicID.uuid("category.expense.food")
        add("expense.food", "餐饮", direction: .expense, icon: "fork.knife", colorHex: "#FF9500", order: 0)
        add("expense.food.breakfast", "早餐", direction: .expense, parent: foodID, icon: "sunrise.fill", colorHex: "#FFB340", order: 0)
        add("expense.food.lunch", "午餐", direction: .expense, parent: foodID, icon: "sun.max.fill", colorHex: "#FF9500", order: 1)
        add("expense.food.dinner", "晚餐", direction: .expense, parent: foodID, icon: "moon.stars.fill", colorHex: "#FF6B22", order: 2)

        let transitID = DeterministicID.uuid("category.expense.transit")
        add("expense.transit", "交通", direction: .expense, icon: "car.fill", colorHex: "#007AFF", order: 1)
        add("expense.transit.public", "公共交通", direction: .expense, parent: transitID, icon: "tram.fill", colorHex: "#007AFF", order: 0)
        add("expense.transit.taxi", "打车", direction: .expense, parent: transitID, icon: "car.side.fill", colorHex: "#5AC8FA", order: 1)
        add("expense.transit.fuel", "加油", direction: .expense, parent: transitID, icon: "fuelpump.fill", colorHex: "#0A84FF", order: 2)

        add("expense.daily", "日用品", direction: .expense, icon: "cart.fill", colorHex: "#34C759", order: 2)
        add("expense.rent", "房租", direction: .expense, icon: "house.fill", colorHex: "#5856D6", order: 3)
        add("expense.study", "学习", direction: .expense, icon: "book.fill", colorHex: "#30B0C7", order: 4)
        add("expense.entertainment", "娱乐", direction: .expense, icon: "gamecontroller.fill", colorHex: "#AF52DE", order: 5)
        add("expense.medical", "医疗", direction: .expense, icon: "cross.case.fill", colorHex: "#FF3B30", order: 6)
        add("expense.shopping", "购物", direction: .expense, icon: "bag.fill", colorHex: "#FF2D55", order: 7)
        add("expense.telecom", "通讯", direction: .expense, icon: "phone.fill", colorHex: "#64D2FF", order: 8)
        add("expense.uncategorized", "未分类", direction: .expense, icon: "tray.fill", colorHex: "#8E8E93", order: 99, system: true)

        add("income.salary", "工资", direction: .income, icon: "banknote.fill", colorHex: "#34C759", order: 0)
        add("income.bonus", "奖金", direction: .income, icon: "gift.fill", colorHex: "#30B0C7", order: 1)
        add("income.investment", "投资收益", direction: .income, icon: "chart.line.uptrend.xyaxis", colorHex: "#007AFF", order: 2)
        add("income.other", "其他收入", direction: .income, icon: "plus.circle.fill", colorHex: "#8E8E93", order: 3)
        add("income.uncategorized", "未分类", direction: .income, icon: "tray.fill", colorHex: "#8E8E93", order: 99, system: true)

        return categories
    }
}
