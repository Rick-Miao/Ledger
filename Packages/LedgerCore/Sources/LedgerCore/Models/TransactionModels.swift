import Foundation

public enum TransactionKind: String, Codable, CaseIterable, Sendable {
    case expense
    case income
    case transfer
    case adjustment
    case refund
    case sharedExpense
    case sharedSettlement

    public var title: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        case .adjustment: return "余额校准"
        case .refund: return "退款 / 冲回"
        case .sharedExpense: return "个人分账"
        case .sharedSettlement: return "分账结算"
        }
    }

    public var isCashFlow: Bool {
        switch self {
        case .expense, .income, .refund, .sharedExpense:
            return true
        case .transfer, .adjustment, .sharedSettlement:
            return false
        }
    }

    /// 普通记账类型（可手动新建）。退款、分账结算由专用入口创建。
    public var isManuallyCreatable: Bool {
        switch self {
        case .expense, .income, .transfer, .adjustment, .sharedExpense:
            return true
        case .refund, .sharedSettlement:
            return false
        }
    }
}

public enum TransactionSource: String, Codable, CaseIterable, Sendable {
    case manual
    case template
    case recurring
    case importFile = "import"
    case shortcut

    public var title: String {
        switch self {
        case .manual: return "手动"
        case .template: return "模板"
        case .recurring: return "周期"
        case .importFile: return "导入"
        case .shortcut: return "快捷指令"
        }
    }
}

public enum PostingRole: String, Codable, Sendable {
    case account
    case fee
    case receivable
    case payable

    public var title: String {
        switch self {
        case .account: return "账户"
        case .fee: return "手续费"
        case .receivable: return "分账应收"
        case .payable: return "分账应付"
        }
    }
}

public struct Posting: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var accountID: UUID
    public var currencyCode: String
    /// 带符号的最小货币单位变动：正数增加账户净头寸，负数减少。
    public var signedAmountMinor: Int64
    public var role: PostingRole

    public init(id: UUID = UUID(), accountID: UUID, currencyCode: String, signedAmountMinor: Int64, role: PostingRole = .account) {
        self.id = id
        self.accountID = accountID
        self.currencyCode = currencyCode
        self.signedAmountMinor = signedAmountMinor
        self.role = role
    }
}

/// 收支分类分配。正金额是原始收入/支出；负金额是退款/收入冲回。
public struct Allocation: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var categoryID: UUID
    public var direction: CategoryDirection
    public var currencyCode: String
    public var signedAmountMinor: Int64
    public var note: String?
    public var originalAllocationID: UUID?

    public init(
        id: UUID = UUID(),
        categoryID: UUID,
        direction: CategoryDirection,
        currencyCode: String,
        signedAmountMinor: Int64,
        note: String? = nil,
        originalAllocationID: UUID? = nil
    ) {
        self.id = id
        self.categoryID = categoryID
        self.direction = direction
        self.currencyCode = currencyCode
        self.signedAmountMinor = signedAmountMinor
        self.note = note
        self.originalAllocationID = originalAllocationID
    }
}

public enum SettlementDirection: String, Codable, Sendable {
    case receive
    case pay

    public var title: String {
        switch self {
        case .receive: return "收款"
        case .pay: return "还款"
        }
    }
}

public struct TransferFeeDetails: Codable, Equatable, Hashable, Sendable {
    public var accountID: UUID
    public var currencyCode: String
    public var amountMinor: Int64
    public var categoryID: UUID
    public var note: String?

    public init(accountID: UUID, currencyCode: String, amountMinor: Int64, categoryID: UUID, note: String? = nil) {
        self.accountID = accountID
        self.currencyCode = currencyCode
        self.amountMinor = amountMinor
        self.categoryID = categoryID
        self.note = note
    }
}

public struct TransferDetails: Codable, Equatable, Hashable, Sendable {
    public var sourceAccountID: UUID
    public var targetAccountID: UUID
    public var sourceAmountMinor: Int64
    public var targetAmountMinor: Int64
    public var sourceCurrencyCode: String
    public var targetCurrencyCode: String
    public var fee: TransferFeeDetails?

    public init(
        sourceAccountID: UUID,
        targetAccountID: UUID,
        sourceAmountMinor: Int64,
        targetAmountMinor: Int64,
        sourceCurrencyCode: String,
        targetCurrencyCode: String,
        fee: TransferFeeDetails? = nil
    ) {
        self.sourceAccountID = sourceAccountID
        self.targetAccountID = targetAccountID
        self.sourceAmountMinor = sourceAmountMinor
        self.targetAmountMinor = targetAmountMinor
        self.sourceCurrencyCode = sourceCurrencyCode
        self.targetCurrencyCode = targetCurrencyCode
        self.fee = fee
    }
}

public struct AdjustmentDetails: Codable, Equatable, Hashable, Sendable {
    public var accountID: UUID
    public var actualBalanceMinor: Int64
    /// 保存时计算的账面余额快照（不含本校准）；仅用于解释，后续回填不改写。
    public var bookBalanceMinor: Int64
    public var differenceMinor: Int64
    public var reason: String?

    public init(accountID: UUID, actualBalanceMinor: Int64, bookBalanceMinor: Int64, differenceMinor: Int64, reason: String? = nil) {
        self.accountID = accountID
        self.actualBalanceMinor = actualBalanceMinor
        self.bookBalanceMinor = bookBalanceMinor
        self.differenceMinor = differenceMinor
        self.reason = reason
    }
}

public struct RefundLine: Codable, Equatable, Hashable, Sendable {
    public var originalAllocationID: UUID
    public var categoryID: UUID
    public var amountMinor: Int64

    public init(originalAllocationID: UUID, categoryID: UUID, amountMinor: Int64) {
        self.originalAllocationID = originalAllocationID
        self.categoryID = categoryID
        self.amountMinor = amountMinor
    }
}

public struct RefundDetails: Codable, Equatable, Hashable, Sendable {
    public var originalTransactionID: UUID
    /// 原交易是 expense 或 income；该方向决定退款/冲回的收支与账户符号。
    public var originalKind: TransactionKind
    public var lines: [RefundLine]

    public init(originalTransactionID: UUID, originalKind: TransactionKind, lines: [RefundLine]) {
        self.originalTransactionID = originalTransactionID
        self.originalKind = originalKind
        self.lines = lines
    }

    public var isExpenseRefund: Bool { originalKind == .expense }
}

public enum SharePayerKind: String, Codable, Sendable {
    case iPaid
    case otherPaid

    public var title: String {
        switch self {
        case .iPaid: return "我先付"
        case .otherPaid: return "别人先付"
        }
    }
}

public struct ShareParticipant: Codable, Identifiable, Equatable, Hashable, Sendable {
    /// 在这次分账中的稳定参与人 ID，用于结算关联。
    public var id: UUID
    public var counterpartyID: UUID
    public var allocatedMinor: Int64

    public init(id: UUID = UUID(), counterpartyID: UUID, allocatedMinor: Int64) {
        self.id = id
        self.counterpartyID = counterpartyID
        self.allocatedMinor = allocatedMinor
    }
}

public struct SharedExpenseDetails: Codable, Equatable, Hashable, Sendable {
    public var payerKind: SharePayerKind
    /// 我先付时的实际付款账户；别人先付时可为 nil。
    public var payerAccountID: UUID?
    /// 别人先付时的垫付联系人；我先付时为 nil。
    public var payerCounterpartyID: UUID?
    public var totalMinor: Int64
    public var ownMinor: Int64
    /// 仅包含“其他人”的份额；ownMinor = totalMinor - sum(allocatedMinor)。
    public var participants: [ShareParticipant]
    public var currencyCode: String

    public init(
        payerKind: SharePayerKind,
        payerAccountID: UUID?,
        payerCounterpartyID: UUID?,
        totalMinor: Int64,
        ownMinor: Int64,
        participants: [ShareParticipant],
        currencyCode: String
    ) {
        self.payerKind = payerKind
        self.payerAccountID = payerAccountID
        self.payerCounterpartyID = payerCounterpartyID
        self.totalMinor = totalMinor
        self.ownMinor = ownMinor
        self.participants = participants
        self.currencyCode = currencyCode
    }
}

public struct SharedSettlementDetails: Codable, Equatable, Hashable, Sendable {
    public var originalTransactionID: UUID
    /// 我先付：收款对象对应的 participant；别人先付：nil（偿还给垫付联系人）。
    public var participantID: UUID?
    public var counterpartyID: UUID
    public var direction: SettlementDirection
    public var amountMinor: Int64
    public var currencyCode: String

    public init(
        originalTransactionID: UUID,
        participantID: UUID?,
        counterpartyID: UUID,
        direction: SettlementDirection,
        amountMinor: Int64,
        currencyCode: String
    ) {
        self.originalTransactionID = originalTransactionID
        self.participantID = participantID
        self.counterpartyID = counterpartyID
        self.direction = direction
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
    }
}

/// 一个完整、不可分割的交易业务聚合。所有账户变动、分类分配、关联与专有数据一次保存。
public struct TransactionAggregate: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID { logicalID }
    public var logicalID: UUID
    public var kind: TransactionKind
    public var occurredAt: Date
    public var eventTimeZoneID: String
    public var note: String?
    public var counterpartyID: UUID?
    public var tagIDs: [UUID]
    public var source: TransactionSource
    public var payloadVersion: Int
    public var postings: [Posting]
    public var allocations: [Allocation]
    public var originalTransactionID: UUID?
    public var occurrenceKey: String?
    public var importBatchID: UUID?
    /// 通用 CSV 的外部交易 ID；用于在同一逻辑账本内识别重复导入。Ledger 自家 CSV 使用稳定 logicalID。
    public var importExternalID: String?
    public var idempotencyKey: String?
    public var templateID: UUID?
    public var recurringRuleID: UUID?
    public var transferDetails: TransferDetails?
    public var adjustmentDetails: AdjustmentDetails?
    public var refundDetails: RefundDetails?
    public var sharedExpenseDetails: SharedExpenseDetails?
    public var settlementDetails: SharedSettlementDetails?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        logicalID: UUID = UUID(),
        kind: TransactionKind,
        occurredAt: Date,
        eventTimeZoneID: String,
        note: String? = nil,
        counterpartyID: UUID? = nil,
        tagIDs: [UUID] = [],
        source: TransactionSource = .manual,
        payloadVersion: Int = 1,
        postings: [Posting],
        allocations: [Allocation],
        originalTransactionID: UUID? = nil,
        occurrenceKey: String? = nil,
        importBatchID: UUID? = nil,
        importExternalID: String? = nil,
        idempotencyKey: String? = nil,
        templateID: UUID? = nil,
        recurringRuleID: UUID? = nil,
        transferDetails: TransferDetails? = nil,
        adjustmentDetails: AdjustmentDetails? = nil,
        refundDetails: RefundDetails? = nil,
        sharedExpenseDetails: SharedExpenseDetails? = nil,
        settlementDetails: SharedSettlementDetails? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.logicalID = logicalID
        self.kind = kind
        self.occurredAt = occurredAt
        self.eventTimeZoneID = eventTimeZoneID
        self.note = note
        self.counterpartyID = counterpartyID
        self.tagIDs = tagIDs
        self.source = source
        self.payloadVersion = payloadVersion
        self.postings = postings
        self.allocations = allocations
        self.originalTransactionID = originalTransactionID
        self.occurrenceKey = occurrenceKey
        self.importBatchID = importBatchID
        self.importExternalID = importExternalID
        self.idempotencyKey = idempotencyKey
        self.templateID = templateID
        self.recurringRuleID = recurringRuleID
        self.transferDetails = transferDetails
        self.adjustmentDetails = adjustmentDetails
        self.refundDetails = refundDetails
        self.sharedExpenseDetails = sharedExpenseDetails
        self.settlementDetails = settlementDetails
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }

    public var currencyCodes: [String] {
        var seen: [String] = []
        for code in postings.map(\.currencyCode) + allocations.map(\.currencyCode) {
            if !seen.contains(code) { seen.append(code) }
        }
        return seen
    }

    /// 用于列表展示的主币种：优先分配币种，其次 posting。
    public var primaryCurrencyCode: String {
        allocations.first?.currencyCode ?? postings.first?.currencyCode ?? transferDetails?.sourceCurrencyCode ?? "CNY"
    }

    /// 收入毛额（仅正 income allocation），用于概览。
    public var grossIncomeMinor: Int64 {
        allocations.filter { $0.direction == .income && $0.signedAmountMinor > 0 }.reduce(0) { $0 + $1.signedAmountMinor }
    }

    /// 净收入 = 正收入 + 负收入冲回。
    public var netIncomeMinor: Int64 {
        allocations.filter { $0.direction == .income }.reduce(0) { $0 + $1.signedAmountMinor }
    }

    /// 净支出 = 正支出 + 负退款。
    public var netExpenseMinor: Int64 {
        allocations.filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
    }
}

// MARK: - Drafts

public struct AllocationDraft: Codable, Equatable, Hashable, Sendable {
    public var categoryID: UUID?
    public var amountMinor: Int64?
    public var note: String?
    public var originalAllocationID: UUID?

    public init(categoryID: UUID? = nil, amountMinor: Int64? = nil, note: String? = nil, originalAllocationID: UUID? = nil) {
        self.categoryID = categoryID
        self.amountMinor = amountMinor
        self.note = note
        self.originalAllocationID = originalAllocationID
    }
}

public struct TransferFeeDraft: Codable, Equatable, Hashable, Sendable {
    public var accountID: UUID?
    public var amountMinor: Int64?
    public var categoryID: UUID?
    public var note: String?

    public init(accountID: UUID? = nil, amountMinor: Int64? = nil, categoryID: UUID? = nil, note: String? = nil) {
        self.accountID = accountID
        self.amountMinor = amountMinor
        self.categoryID = categoryID
        self.note = note
    }
}

public struct RefundLineDraft: Codable, Equatable, Hashable, Sendable {
    public var originalAllocationID: UUID?
    public var amountMinor: Int64?
    public var note: String?

    public init(originalAllocationID: UUID? = nil, amountMinor: Int64? = nil, note: String? = nil) {
        self.originalAllocationID = originalAllocationID
        self.amountMinor = amountMinor
        self.note = note
    }
}

public struct ShareParticipantDraft: Codable, Equatable, Hashable, Sendable {
    /// 编辑原分账时保留 participant ID；新分账可留空由 store 生成。
    public var id: UUID?
    public var counterpartyID: UUID?
    public var allocatedMinor: Int64?

    public init(id: UUID? = nil, counterpartyID: UUID? = nil, allocatedMinor: Int64? = nil) {
        self.id = id
        self.counterpartyID = counterpartyID
        self.allocatedMinor = allocatedMinor
    }
}

public struct SharedExpenseDraft: Codable, Equatable, Hashable, Sendable {
    public var payerKind: SharePayerKind
    /// 别人先付时的垫付联系人。
    public var payerCounterpartyID: UUID?
    /// 别人先付时没有个人付款账户，必须显式提供币种；我先付时由付款账户推导并校验。
    public var currencyCode: String?
    public var participants: [ShareParticipantDraft]

    public init(
        payerKind: SharePayerKind = .iPaid,
        payerCounterpartyID: UUID? = nil,
        currencyCode: String? = nil,
        participants: [ShareParticipantDraft] = []
    ) {
        self.payerKind = payerKind
        self.payerCounterpartyID = payerCounterpartyID
        self.currencyCode = currencyCode
        self.participants = participants
    }
}

public struct SharedSettlementDraft: Codable, Equatable, Hashable, Sendable {
    public var originalTransactionID: UUID?
    public var participantID: UUID?

    public init(originalTransactionID: UUID? = nil, participantID: UUID? = nil) {
        self.originalTransactionID = originalTransactionID
        self.participantID = participantID
    }
}

public struct AdjustmentDraft: Codable, Equatable, Hashable, Sendable {
    public var actualBalanceMinor: Int64?
    public var reason: String?

    public init(actualBalanceMinor: Int64? = nil, reason: String? = nil) {
        self.actualBalanceMinor = actualBalanceMinor
        self.reason = reason
    }
}

/// 表单/模板/周期规则共用的交易草稿。金额等字段允许为 nil 以支持模板半成品；
/// 真正写入前由 TransactionValidator 统一校验完整性与业务规则。
public struct TransactionDraft: Codable, Equatable, Hashable, Sendable {
    public var kind: TransactionKind
    public var occurredAt: Date
    public var eventTimeZoneID: String?
    public var note: String?
    public var tagIDs: [UUID]
    public var counterpartyID: UUID?
    public var source: TransactionSource
    /// 主金额（正）：支出/收入总额、退款总额、转账源金额、分账总额、结算金额；校准不用。
    public var amountMinor: Int64?
    /// 主账户：收入/支出/校准账户、转账源账户、退款到账账户、我先付付款账户、结算现金账户。
    public var accountID: UUID?
    /// 支出/收入/分账本人份额的分类分配；支持拆分。模板中金额/分类可为空。
    public var allocations: [AllocationDraft]
    public var targetAccountID: UUID?
    public var targetAmountMinor: Int64?
    public var fee: TransferFeeDraft?
    public var refundOriginalTransactionID: UUID?
    public var refundLines: [RefundLineDraft]
    public var sharedExpense: SharedExpenseDraft?
    public var settlement: SharedSettlementDraft?
    public var adjustment: AdjustmentDraft?
    public var templateID: UUID?

    public init(
        kind: TransactionKind = .expense,
        occurredAt: Date = Date(),
        eventTimeZoneID: String? = nil,
        note: String? = nil,
        tagIDs: [UUID] = [],
        counterpartyID: UUID? = nil,
        source: TransactionSource = .manual,
        amountMinor: Int64? = nil,
        accountID: UUID? = nil,
        allocations: [AllocationDraft] = [],
        targetAccountID: UUID? = nil,
        targetAmountMinor: Int64? = nil,
        fee: TransferFeeDraft? = nil,
        refundOriginalTransactionID: UUID? = nil,
        refundLines: [RefundLineDraft] = [],
        sharedExpense: SharedExpenseDraft? = nil,
        settlement: SharedSettlementDraft? = nil,
        adjustment: AdjustmentDraft? = nil,
        templateID: UUID? = nil
    ) {
        self.kind = kind
        self.occurredAt = occurredAt
        self.eventTimeZoneID = eventTimeZoneID
        self.note = note
        self.tagIDs = tagIDs
        self.counterpartyID = counterpartyID
        self.source = source
        self.amountMinor = amountMinor
        self.accountID = accountID
        self.allocations = allocations
        self.targetAccountID = targetAccountID
        self.targetAmountMinor = targetAmountMinor
        self.fee = fee
        self.refundOriginalTransactionID = refundOriginalTransactionID
        self.refundLines = refundLines
        self.sharedExpense = sharedExpense
        self.settlement = settlement
        self.adjustment = adjustment
        self.templateID = templateID
    }

    public static func emptyExpense(now: Date = Date(), accountID: UUID? = nil, categoryID: UUID? = nil) -> TransactionDraft {
        TransactionDraft(
            kind: .expense,
            occurredAt: now,
            accountID: accountID,
            allocations: [AllocationDraft(categoryID: categoryID)]
        )
    }
}
