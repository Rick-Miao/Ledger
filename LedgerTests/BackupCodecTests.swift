import Foundation
import Testing
@testable import LedgerCore

// Foundation / Testing 存在同名类型名，显式绑定到 LedgerCore 的模型类型。
private typealias Category = LedgerCore.Category
private typealias Tag = LedgerCore.Tag

// MARK: - Fixture IDs

private enum BID {
    static func u(_ key: String) -> UUID { DeterministicID.uuid("backup-tests.\(key)") }

    static let dataset = u("dataset")
    static let parentDataset = u("dataset.parent")
    static let restoredDataset = u("dataset.restored")
    static let emptiedDataset = u("dataset.emptied")

    static let cnyAccount = u("account.cny")
    static let audAccount = u("account.aud")
    static let tagTrip = u("tag.trip")
    static let tagRetired = u("tag.retired")
    static let cpMarket = u("cp.market")
    static let cpMing = u("cp.ming")
    static let cpHong = u("cp.hong")
    static let cpGang = u("cp.gang")
    static let participantMing = u("participant.ming")
    static let participantHong = u("participant.hong")
    static let participantOtherHong = u("participant.otherHong")

    static let template = u("template")
    static let rule = u("rule")
    static let occurrence = u("occurrence")
    static let budgetPlan = u("budget.plan")
    static let savingsGoal = u("savings.goal")
    static let savingsAllocation = u("savings.allocation")
    static let importBatch = u("import.batch")
    static let notification = u("notification")
    static let conflictTarget = u("tx.conflict.target")
    /// SyncConflict.init 的确定性 id：DeterministicID.uuid("syncConflict|<logicalID>")。
    static let syncConflict = DeterministicID.uuid("syncConflict|\(conflictTarget.uuidString.lowercased())")
    static let backupMetadata = u("backup.metadata")

    static let txExpense = u("tx.expense")
    static let txIncome = u("tx.income")
    static let txTransfer = u("tx.transfer")
    static let txRefund = u("tx.refund")
    static let txSharedIPaid = u("tx.shared.iPaid")
    static let txSettlementReceive = u("tx.settlement.receive")
    static let txSharedOtherPaid = u("tx.shared.otherPaid")
    static let txSettlementPay = u("tx.settlement.pay")
    static let txDeleted = u("tx.deleted")
    static let txAdjustment = u("tx.adjustment")
    static let txDeletedTombstoneRevision = u("rev.tx.deleted.tombstone")

    static let foodCategory = DeterministicID.uuid("category.expense.food")
    static let dailyCategory = DeterministicID.uuid("category.expense.daily")
    static let salaryCategory = DeterministicID.uuid("category.income.salary")
}

private struct FixtureError: Error {
    let message: String
}

private struct BackupUniverse: Sendable {
    let dataset: LedgerDataset
    let settings: LedgerSettings
    let records: [StoredRecord]
    let accountTypes: [AccountType]
    let accountGroups: [AccountGroup]
    let accounts: [Account]
    let categories: [Category]
    let tags: [Tag]
    let counterparties: [Counterparty]
    let transactions: [TransactionAggregate]
    let cnyAccount: Account
}

// MARK: - Fixture builder

/// 用真实 `TransactionValidator.build` 生成交易聚合（支出拆分、收入、带手续费跨币种转账、退款、
/// 我先付分账、分账收款、别人先付分账、分账还款、删除 tombstone revision、余额校准），
/// 再转换为共享 `StoredRecord`（payload 使用 `RecordPayloadCodec`）。
private enum BackupFixture {
    static let deviceID = "backup-test-device-A"
    static let restoreDeviceID = "backup-test-device-restore"
    static let appVersionString = "1.0.0-backup-tests"

    /// 2026-01-01T00:00:00Z，整数秒（毫秒对齐，roundtrip 精确）。
    static let t0 = Date(timeIntervalSince1970: 1_767_225_600)

    static func day(_ n: Int) -> Date { t0.addingTimeInterval(Double(n) * 86_400) }

    static let dataset = LedgerDataset(
        id: BID.dataset,
        generation: 3,
        status: .active,
        createdAt: day(0),
        parentGeneration: 2,
        parentDatasetID: BID.parentDataset
    )

    static let settings = LedgerSettings(
        id: LedgerBootstrap.settingsID,
        reportingTimeZoneID: "Asia/Shanghai",
        defaultCurrencyCode: "CNY",
        firstWeekday: 2,
        onboardingCompleted: true,
        autoBackupEnabled: true,
        backupRetentionCount: 7,
        notificationPreferences: NotificationPreferences(
            recurringReminders: true,
            budgetAlerts: true,
            dailyReminderEnabled: true,
            dailyReminderHour: 9,
            dailyReminderMinute: 30
        ),
        widgetShowsSensitiveAmounts: false,
        widgetCurrencyCode: "CNY"
    )

    static let universe: BackupUniverse = {
        do {
            return try makeUniverse()
        } catch {
            fatalError("构造 Backup 测试夹具失败：\(error)")
        }
    }()

    static func makeUniverse() throws -> BackupUniverse {
        let cashTypeID = DeterministicID.uuid("accountType.cash")
        let dailyGroupID = DeterministicID.uuid("accountGroup.daily")

        let accountTypes = LedgerBootstrap.defaultAccountTypes()
        let accountGroups = LedgerBootstrap.defaultAccountGroups()
        let categories = LedgerBootstrap.defaultCategories()

        let cnyAccount = Account(
            id: BID.cnyAccount,
            name: "现金 CNY",
            typeID: cashTypeID,
            groupID: dailyGroupID,
            currencyCode: "CNY",
            initialBalanceMinor: 100_000,
            openingDate: day(0),
            icon: "banknote.fill",
            colorHex: "#34C759",
            sortOrder: 0
        )
        let audAccount = Account(
            id: BID.audAccount,
            name: "旅行 AUD",
            typeID: cashTypeID,
            currencyCode: "AUD",
            initialBalanceMinor: 0,
            openingDate: day(0),
            icon: "wallet.pass.fill",
            colorHex: "#007AFF",
            sortOrder: 1
        )
        let receivableAccount = Account(
            id: DeterministicID.systemAccountID(kind: .receivable, currencyCode: "CNY"),
            name: "分账应收 CNY",
            typeID: cashTypeID,
            currencyCode: "CNY",
            initialBalanceMinor: 0,
            openingDate: day(0),
            systemKind: .receivable
        )
        let payableAccount = Account(
            id: DeterministicID.systemAccountID(kind: .payable, currencyCode: "CNY"),
            name: "分账应付 CNY",
            typeID: cashTypeID,
            currencyCode: "CNY",
            initialBalanceMinor: 0,
            openingDate: day(0),
            systemKind: .payable
        )
        let accounts = [cnyAccount, audAccount, receivableAccount, payableAccount]

        let tripTag = Tag(id: BID.tagTrip, name: "旅行", colorHex: "#5856D6", sortOrder: 0)
        let retiredTag = Tag(id: BID.tagRetired, name: "旧标签", colorHex: "#8E8E93", sortOrder: 1)
        let tags = [tripTag, retiredTag]

        let counterparties = [
            Counterparty(id: BID.cpMarket, name: "超市", kind: .merchant),
            Counterparty(id: BID.cpMing, name: "小明", kind: .person),
            Counterparty(id: BID.cpHong, name: "小红", kind: .person),
            Counterparty(id: BID.cpGang, name: "小刚", kind: .person)
        ]

        // MARK: transactions via real TransactionValidator.build

        var transactions: [TransactionAggregate] = []

        func context() -> TransactionValidationContext {
            TransactionValidationContext(
                accounts: accounts,
                accountTypes: accountTypes,
                categories: categories,
                tags: tags,
                counterparties: counterparties,
                existingTransactions: transactions,
                now: day(20),
                reportingTimeZoneID: "Asia/Shanghai"
            )
        }

        @discardableResult
        func build(_ draft: TransactionDraft, logicalID: UUID, idempotencyKey: String? = nil) throws -> TransactionAggregate {
            let tx = try TransactionValidator.build(
                draft: draft,
                logicalID: logicalID,
                existing: nil,
                idempotencyKey: idempotencyKey,
                context: context()
            )
            transactions.append(tx)
            return tx
        }

        // 1) 支出拆分：账户 -100.00，食品 60.00 + 日用 40.00。
        let expense = try build(
            TransactionDraft(
                kind: .expense,
                occurredAt: day(1),
                eventTimeZoneID: "Asia/Shanghai",
                note: "超市采购",
                tagIDs: [BID.tagTrip],
                counterpartyID: BID.cpMarket,
                source: .manual,
                amountMinor: 10_000,
                accountID: BID.cnyAccount,
                allocations: [
                    AllocationDraft(categoryID: BID.foodCategory, amountMinor: 6_000, note: "食品"),
                    AllocationDraft(categoryID: BID.dailyCategory, amountMinor: 4_000, note: "日用")
                ]
            ),
            logicalID: BID.txExpense,
            idempotencyKey: "backup-test-expense"
        )

        // 2) 收入：账户 +500.00，工资 500.00。
        let income = try build(
            TransactionDraft(
                kind: .income,
                occurredAt: day(2),
                eventTimeZoneID: "Asia/Shanghai",
                note: "工资",
                source: .manual,
                amountMinor: 50_000,
                accountID: BID.cnyAccount,
                allocations: [AllocationDraft(categoryID: BID.salaryCategory, amountMinor: 50_000)]
            ),
            logicalID: BID.txIncome
        )

        // 3) 跨币种转账 + 同账户手续费：CNY 500.00 + CNY 5.00 -> CNY -505.00，AUD +105.00，仅手续费 5.00 计支出。
        let transfer = try build(
            TransactionDraft(
                kind: .transfer,
                occurredAt: day(3),
                eventTimeZoneID: "Asia/Shanghai",
                note: "换汇",
                source: .manual,
                amountMinor: 50_000,
                accountID: BID.cnyAccount,
                targetAccountID: BID.audAccount,
                targetAmountMinor: 10_500,
                fee: TransferFeeDraft(accountID: BID.cnyAccount, amountMinor: 500, categoryID: BID.foodCategory, note: "汇费")
            ),
            logicalID: BID.txTransfer
        )
        guard transfer.postings.count == 2,
              transfer.postings.first(where: { $0.accountID == BID.cnyAccount })?.signedAmountMinor == -50_500,
              transfer.postings.first(where: { $0.accountID == BID.audAccount })?.signedAmountMinor == 10_500,
              transfer.allocations.count == 1 else {
            throw FixtureError(message: "转账夹具不符合预期：\(transfer.postings)")
        }

        // 4) 部分退款：原支出食品分配 60.00 → 退 30.00。
        guard let foodAllocation = expense.allocations.first(where: { $0.categoryID == BID.foodCategory }) else {
            throw FixtureError(message: "支出夹具缺少食品分配")
        }
        let refund = try build(
            TransactionDraft(
                kind: .refund,
                occurredAt: day(4),
                eventTimeZoneID: "Asia/Shanghai",
                note: "部分退款",
                source: .manual,
                amountMinor: 3_000,
                accountID: BID.cnyAccount,
                refundOriginalTransactionID: BID.txExpense,
                refundLines: [RefundLineDraft(originalAllocationID: foodAllocation.id, amountMinor: 3_000, note: "食品退款")]
            ),
            logicalID: BID.txRefund
        )
        guard refund.postings.count == 1, refund.postings[0].signedAmountMinor == 3_000,
              refund.allocations.count == 1, refund.allocations[0].signedAmountMinor == -3_000 else {
            throw FixtureError(message: "退款夹具不符合预期")
        }

        // 5) 我先付分账：总额 300.00，本人 100.00，小明 120.00，小红 80.00。
        let sharedIPaid = try build(
            TransactionDraft(
                kind: .sharedExpense,
                occurredAt: day(5),
                eventTimeZoneID: "Asia/Shanghai",
                note: "聚餐",
                source: .manual,
                amountMinor: 30_000,
                accountID: BID.cnyAccount,
                allocations: [AllocationDraft(categoryID: BID.foodCategory, amountMinor: 10_000)],
                sharedExpense: SharedExpenseDraft(
                    payerKind: .iPaid,
                    participants: [
                        ShareParticipantDraft(id: BID.participantMing, counterpartyID: BID.cpMing, allocatedMinor: 12_000),
                        ShareParticipantDraft(id: BID.participantHong, counterpartyID: BID.cpHong, allocatedMinor: 8_000)
                    ]
                )
            ),
            logicalID: BID.txSharedIPaid
        )
        guard let mingParticipant = sharedIPaid.sharedExpenseDetails?.participants.first(where: { $0.counterpartyID == BID.cpMing }) else {
            throw FixtureError(message: "分账夹具缺少小明参与人")
        }

        // 6) 分账收款：小明归还 50.00（应收上限 120.00）。
        _ = try build(
            TransactionDraft(
                kind: .sharedSettlement,
                occurredAt: day(6),
                eventTimeZoneID: "Asia/Shanghai",
                note: "小明还款",
                source: .manual,
                amountMinor: 5_000,
                accountID: BID.cnyAccount,
                settlement: SharedSettlementDraft(originalTransactionID: BID.txSharedIPaid, participantID: mingParticipant.id)
            ),
            logicalID: BID.txSettlementReceive
        )

        // 7) 别人先付分账：总额 100.00，本人 60.00，小红 40.00；小刚垫付。
        let sharedOtherPaid = try build(
            TransactionDraft(
                kind: .sharedExpense,
                occurredAt: day(7),
                eventTimeZoneID: "Asia/Shanghai",
                note: "小刚垫付",
                source: .manual,
                amountMinor: 10_000,
                allocations: [AllocationDraft(categoryID: BID.dailyCategory, amountMinor: 6_000)],
                sharedExpense: SharedExpenseDraft(
                    payerKind: .otherPaid,
                    payerCounterpartyID: BID.cpGang,
                    currencyCode: "CNY",
                    participants: [
                        ShareParticipantDraft(id: BID.participantOtherHong, counterpartyID: BID.cpHong, allocatedMinor: 4_000)
                    ]
                )
            ),
            logicalID: BID.txSharedOtherPaid
        )
        guard sharedOtherPaid.counterpartyID == nil else {
            throw FixtureError(message: "别人先付分账不应有交易对象")
        }

        // 8) 分账还款：还小刚 20.00（应付上限 60.00）。
        let settlementPay = try build(
            TransactionDraft(
                kind: .sharedSettlement,
                occurredAt: day(8),
                eventTimeZoneID: "Asia/Shanghai",
                note: "还小刚",
                source: .manual,
                amountMinor: 2_000,
                accountID: BID.cnyAccount,
                settlement: SharedSettlementDraft(originalTransactionID: BID.txSharedOtherPaid, participantID: nil)
            ),
            logicalID: BID.txSettlementPay
        )
        guard settlementPay.counterpartyID == BID.cpGang else {
            throw FixtureError(message: "还款对象应为小刚")
        }

        // 9) 之后被 tombstone 删除的支出。
        let deletedTransaction = try build(
            TransactionDraft(
                kind: .expense,
                occurredAt: day(9),
                eventTimeZoneID: "Asia/Shanghai",
                note: "待删除支出",
                source: .manual,
                amountMinor: 1_500,
                accountID: BID.cnyAccount,
                allocations: [AllocationDraft(categoryID: BID.dailyCategory, amountMinor: 1_500)]
            ),
            logicalID: BID.txDeleted
        )

        // 10) 余额校准：以当前账面余额 +12.34 作为实际余额。
        let bookBeforeAdjustment = try BalanceEngine.balance(
            for: cnyAccount,
            transactions: transactions,
            at: day(10),
            includeAtDate: true
        )
        _ = try build(
            TransactionDraft(
                kind: .adjustment,
                occurredAt: day(10),
                eventTimeZoneID: "Asia/Shanghai",
                note: "对账调整",
                source: .manual,
                accountID: BID.cnyAccount,
                adjustment: AdjustmentDraft(actualBalanceMinor: bookBeforeAdjustment + 1_234, reason: "对账差异")
            ),
            logicalID: BID.txAdjustment
        )

        // MARK: other business entities

        let template = TransactionTemplate(
            id: BID.template,
            name: "午餐模板",
            defaultDraft: TransactionDraft(
                kind: .expense,
                occurredAt: day(1),
                accountID: BID.cnyAccount,
                allocations: [AllocationDraft(categoryID: BID.foodCategory, amountMinor: 2_500)]
            ),
            sortOrder: 0,
            archived: false,
            createdAt: day(0),
            updatedAt: day(0)
        )

        let rule = RecurringRule(
            id: BID.rule,
            name: "每月房租",
            templateSnapshot: TransactionDraft(
                kind: .expense,
                occurredAt: day(1),
                accountID: BID.cnyAccount,
                allocations: [AllocationDraft(categoryID: BID.foodCategory, amountMinor: 300_000)]
            ),
            frequency: .monthly,
            interval: 1,
            anchorDate: day(0),
            timeZoneID: "Asia/Shanghai",
            endDate: day(365),
            mode: .remind,
            isEnabled: true,
            createdAt: day(0),
            updatedAt: day(0)
        )
        let occurrence = OccurrenceEventPayload(
            ruleID: BID.rule,
            ruleName: "每月房租",
            occurrenceKey: "\(BID.rule.uuidString.lowercased())|\(Int64(day(5).timeIntervalSince1970 * 1000))",
            scheduledAt: day(5),
            kind: .result,
            transactionID: BID.txExpense,
            autoGenerated: true,
            message: nil,
            recordedAt: day(5)
        )

        let budgetPlan = BudgetPlan(
            id: BID.budgetPlan,
            name: "月度总预算",
            currencyCode: "CNY",
            categoryID: nil,
            baseMinor: 500_000,
            periodKind: .monthly,
            startAt: day(0),
            endAt: day(90),
            rolloverEnabled: true,
            thresholdBasisPoints: [8_000, 10_000],
            active: true,
            createdAt: day(0),
            updatedAt: day(0)
        )
        let budgetPeriod = BudgetPeriod(
            planID: BID.budgetPlan,
            startAt: day(0),
            endAt: day(31),
            baseMinorSnapshot: 500_000,
            previousPeriodKey: nil,
            createdAt: day(0)
        )

        let savingsGoal = SavingsGoal(
            id: BID.savingsGoal,
            name: "旅行基金",
            currencyCode: "CNY",
            targetMinor: 300_000,
            dueDate: day(120),
            status: .active,
            icon: "target",
            colorHex: "#34C759",
            note: "去澳洲",
            createdAt: day(0),
            updatedAt: day(0)
        )
        let savingsAllocation = SavingsAllocation(
            id: BID.savingsAllocation,
            goalID: BID.savingsGoal,
            accountID: BID.cnyAccount,
            signedAmountMinor: 20_000,
            occurredAt: day(11),
            note: "首次存入"
        )

        let importBatch = ImportBatch(
            id: BID.importBatch,
            fileFingerprint: "fingerprint-bank-csv-001",
            importedAt: day(12),
            status: .completed,
            counts: ImportCounts(totalRows: 3, valid: 3, conflicts: 0, errors: 0, imported: 3, skipped: 0, duplicates: 0),
            sourceName: "bank.csv",
            format: "csv",
            mappingSummary: "date,amount,note"
        )
        let notification = NotificationRecord(
            id: BID.notification,
            dedupKey: "budget-threshold-2026-01-80",
            kind: .budgetThreshold,
            associatedID: BID.budgetPlan,
            requestedAt: day(13),
            status: .scheduled,
            detail: "预算达到 80%"
        )
        let syncConflict = SyncConflict(
            logicalID: BID.conflictTarget,
            revisionIDs: [BID.u("conflict.rev.a"), BID.u("conflict.rev.b")],
            selectedRevisionID: nil,
            status: .open,
            detectedAt: day(14)
        )
        let backupMetadata = BackupMetadata(
            id: BID.backupMetadata,
            createdAt: day(15),
            filename: "ledger-2026-01-15.json",
            schemaVersion: 1,
            byteCount: 4096,
            checksum: String(repeating: "a", count: 64),
            state: "completed",
            isAutomatic: true
        )

        // MARK: records（全部转换为共享 StoredRecord，payload 用 RecordPayloadCodec）

        var records: [StoredRecord] = []

        for type in accountTypes {
            records.append(try record("accountType.\(type.id.uuidString)", type: .accountType, logicalID: type.id, payload: type))
        }
        for group in accountGroups {
            records.append(try record("accountGroup.\(group.id.uuidString)", type: .accountGroup, logicalID: group.id, payload: group))
        }
        for account in accounts {
            records.append(try record("account.\(account.id.uuidString)", type: .account, logicalID: account.id, payload: account))
        }
        for category in categories {
            records.append(try record("category.\(category.id.uuidString)", type: .category, logicalID: category.id, payload: category))
        }
        // trip 标签 live；retired 标签先 live 再 tombstone 更新（同 logicalID 两个 revision）。
        records.append(try record("tag.trip.r1", type: .tag, logicalID: tripTag.id, payload: tripTag))
        let retiredR1 = try record("tag.retired.r1", type: .tag, logicalID: retiredTag.id, payload: retiredTag)
        let retiredR2 = try record(
            "tag.retired.r2",
            type: .tag,
            logicalID: retiredTag.id,
            payload: retiredTag,
            parentRevisionID: retiredR1.revisionID,
            createdAt: day(12),
            updatedAt: day(12),
            deletedAt: day(12)
        )
        records.append(contentsOf: [retiredR1, retiredR2])
        for cp in counterparties {
            records.append(try record("counterparty.\(cp.id.uuidString)", type: .counterparty, logicalID: cp.id, payload: cp))
        }
        records.append(try record("template", type: .template, logicalID: template.id, payload: template))
        records.append(try record("rule", type: .recurringRule, logicalID: rule.id, payload: rule))
        records.append(try record("occurrence", type: .occurrenceEvent, logicalID: BID.occurrence, payload: occurrence))
        records.append(try record("budget.plan", type: .budgetPlan, logicalID: budgetPlan.id, payload: budgetPlan))
        records.append(try record("budget.period", type: .budgetPeriod, logicalID: budgetPeriod.id, payload: budgetPeriod))
        records.append(try record("savings.goal", type: .savingsGoal, logicalID: savingsGoal.id, payload: savingsGoal))
        records.append(try record("savings.allocation", type: .savingsAllocation, logicalID: savingsAllocation.id, payload: savingsAllocation))
        records.append(try record("import.batch", type: .importBatch, logicalID: importBatch.id, payload: importBatch))
        records.append(try record("notification", type: .notificationRecord, logicalID: notification.id, payload: notification))
        records.append(try record("sync.conflict", type: .syncConflict, logicalID: syncConflict.id, payload: syncConflict))
        records.append(try record("backup.metadata", type: .backupMetadata, logicalID: backupMetadata.id, payload: backupMetadata))

        // 交易初始 revision：recordID == revisionID == logicalID；createdAt/updatedAt 与聚合一致。
        for tx in transactions {
            records.append(try record(
                "tx.\(tx.logicalID.uuidString).r1",
                type: .transaction,
                logicalID: tx.logicalID,
                payload: tx,
                revisionID: tx.logicalID,
                createdAt: tx.createdAt,
                updatedAt: tx.updatedAt
            ))
        }

        // txDeleted 的第二个 revision：tombstone（parent 指向初始 revision；createdAt 更新 → 胜出）。
        var deletedTombstone = deletedTransaction
        deletedTombstone.deletedAt = day(22)
        deletedTombstone.updatedAt = day(22)
        records.append(try record(
            "tx.deleted.tombstone",
            type: .transaction,
            logicalID: deletedTransaction.logicalID,
            payload: deletedTombstone,
            revisionID: BID.txDeletedTombstoneRevision,
            parentRevisionID: deletedTransaction.logicalID,
            createdAt: day(22),
            updatedAt: day(22),
            deletedAt: day(22)
        ))

        return BackupUniverse(
            dataset: dataset,
            settings: settings,
            records: records,
            accountTypes: accountTypes,
            accountGroups: accountGroups,
            accounts: accounts,
            categories: categories,
            tags: tags,
            counterparties: counterparties,
            transactions: transactions,
            cnyAccount: cnyAccount
        )
    }

    /// 非交易实体 / 交易 revision 的通用记录构造器：recordID == revisionID。
    static func record<T: Encodable>(
        _ key: String,
        type: LedgerEntityType,
        logicalID: UUID,
        payload: T,
        revisionID: UUID? = nil,
        parentRevisionID: UUID? = nil,
        createdAt: Date = day(0),
        updatedAt: Date? = nil,
        deletedAt: Date? = nil
    ) throws -> StoredRecord {
        let revision = revisionID ?? BID.u("rev.\(key)")
        return StoredRecord(
            recordID: revision,
            logicalID: logicalID,
            entityType: type,
            datasetID: dataset.id,
            generation: dataset.generation,
            revisionID: revision,
            parentRevisionID: parentRevisionID,
            deviceID: deviceID,
            createdAt: createdAt,
            updatedAt: updatedAt ?? createdAt,
            deletedAt: deletedAt,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(payload)
        )
    }

    // MARK: Envelope helpers

    static func envelope(
        records: [StoredRecord]? = nil,
        dataset: LedgerDataset = BackupFixture.dataset,
        settings: LedgerSettings = BackupFixture.settings,
        createdAt: Date? = nil,
        appVersion: String = appVersionString
    ) throws -> BackupEnvelope {
        try BackupCodec.makeEnvelope(
            dataset: dataset,
            settings: settings,
            storedRecords: records ?? universe.records,
            appVersion: appVersion,
            createdAt: createdAt ?? day(30)
        )
    }

    static func encoded(
        records: [StoredRecord]? = nil,
        dataset: LedgerDataset = BackupFixture.dataset,
        settings: LedgerSettings = BackupFixture.settings,
        createdAt: Date? = nil
    ) throws -> Data {
        let envelope = try envelope(records: records, dataset: dataset, settings: settings, createdAt: createdAt)
        return try BackupCodec.encode(envelope)
    }

    // MARK: JSON tampering helpers

    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FixtureError(message: "顶层不是 JSON 对象")
        }
        return object
    }

    static func jsonData(_ object: Any, pretty: Bool = false) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        return try JSONSerialization.data(withJSONObject: object, options: options)
    }

    /// 修改封套 JSON（不重算 checksum）。
    static func tampered(_ data: Data, _ mutate: (inout [String: Any]) throws -> Void) throws -> Data {
        var root = try jsonObject(data)
        try mutate(&root)
        return try jsonData(root)
    }

    /// 重新计算 checksum（模拟能重算摘要的攻击者/迁移工具）：只改 `checksum`，正文保持修改后的值。
    static func reseal(_ data: Data) throws -> Data {
        var root = try jsonObject(data)
        root.removeValue(forKey: "checksum")
        let body = try jsonData(root)
        root["checksum"] = BackupCodec.sha256Hex(body)
        return try jsonData(root)
    }

    static func recordIndex(in root: [String: Any], logicalID: UUID, entityType: String? = nil) throws -> Int {
        guard let records = root["records"] as? [[String: Any]] else {
            throw FixtureError(message: "records 不是对象数组")
        }
        guard let index = records.firstIndex(where: { record in
            let matchesLogicalID = (record["logicalID"] as? String).flatMap(UUID.init(uuidString:)) == logicalID
            let matchesType = entityType == nil || (record["entityType"] as? String) == entityType
            return matchesLogicalID && matchesType
        }) else {
            throw FixtureError(message: "找不到 logicalID=\(logicalID.uuidString) 的 \(entityType ?? "任意") 记录")
        }
        return index
    }

    /// 修改某条记录的外层字段（entityType / datasetID / revisionID 等），不重算 checksum。
    static func mutateRecord(
        _ data: Data,
        logicalID: UUID,
        entityType: String? = nil,
        _ mutate: (inout [String: Any]) throws -> Void
    ) throws -> Data {
        var root = try jsonObject(data)
        let index = try recordIndex(in: root, logicalID: logicalID, entityType: entityType)
        var records = root["records"] as? [[String: Any]] ?? []
        var record = records[index]
        try mutate(&record)
        records[index] = record
        root["records"] = records
        return try jsonData(root)
    }

    /// 修改某条记录 payloadData 内的业务字段（payload 仍是合法 JSON 文本），不重算 checksum。
    static func mutatePayload(
        _ data: Data,
        logicalID: UUID,
        entityType: String = "transaction",
        _ mutate: (inout [String: Any]) throws -> Void
    ) throws -> Data {
        var root = try jsonObject(data)
        let index = try recordIndex(in: root, logicalID: logicalID, entityType: entityType)
        var records = root["records"] as? [[String: Any]] ?? []
        var record = records[index]
        guard let payloadString = record["payloadData"] as? String else {
            throw FixtureError(message: "payloadData 不是字符串")
        }
        var payload = try jsonObject(Data(payloadString.utf8))
        try mutate(&payload)
        record["payloadData"] = String(decoding: try jsonData(payload), as: UTF8.self)
        records[index] = record
        root["records"] = records
        return try jsonData(root)
    }
}

// MARK: - Shared assertion helpers

private func captureBackupError(_ body: () throws -> Void) -> BackupError? {
    do {
        try body()
        return nil
    } catch let error as BackupError {
        return error
    } catch {
        return nil
    }
}

private func isChecksumMismatch(_ error: BackupError?) -> Bool {
    if case .checksumMismatch = error { return true }
    return false
}

private func validationIssues(_ error: BackupError?) -> [BackupValidationIssue] {
    if case .validationFailed(let issues) = error { return issues }
    return []
}

private func milliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
}

// MARK: - Tests

@Suite("Backup JSON 完整备份、摘要与恢复校验")
struct BackupCodecTests {
    private var universe: BackupUniverse { BackupFixture.universe }

    // MARK: 1. 摘要与规范 JSON

    @Test("Backup SHA-256 已知向量与 canonical JSON")
    func testSHA256AndCanonicalJSON() throws {
        #expect(BackupCodec.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(BackupCodec.sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(BackupCodec.sha256Hex("") == BackupCodec.sha256Hex(Data()))

        struct Sample: Encodable {
            let b: Int
            let a: String
            let nested: [String: Int]
        }
        let data = try BackupCodec.canonicalJSONData(Sample(b: 2, a: "x/y 中文", nested: ["z": 1, "a": 2]))
        let text = String(decoding: data, as: UTF8.self)
        // key 升序；斜杠不转义；无多余空白。
        #expect(text == #"{"a":"x/y 中文","b":2,"nested":{"a":2,"z":1}}"#)

        // 封套 checksum 为 64 位小写十六进制，且可复算。
        let envelope = try BackupFixture.envelope()
        #expect(envelope.checksum.count == 64)
        #expect(envelope.checksum == envelope.checksum.lowercased())
        #expect(BackupCodec.isValidChecksumHex(envelope.checksum))
        #expect(try BackupCodec.computeChecksum(for: envelope) == envelope.checksum)
        #expect(!BackupCodec.isValidChecksumHex("xyz"))
        #expect(!BackupCodec.isValidChecksumHex(String(repeating: "a", count: 63)))
    }

    // MARK: 2. 完整 roundtrip 与稳定摘要

    @Test("Backup 完整封套 roundtrip：全部实体、真实交易、稳定 checksum 与投影一致")
    func testFullBackupRoundTripAndStableChecksum() throws {
        let deviceID = BackupFixture.deviceID
        let envelope = try BackupFixture.envelope()
        #expect(envelope.format == "ledger.backup")
        #expect(envelope.schemaVersion == 1)
        #expect(envelope.appVersion == BackupFixture.appVersionString)
        #expect(envelope.algorithm == "SHA-256")
        #expect(envelope.datasetID == BID.dataset)
        #expect(envelope.generation == 3)
        #expect(envelope.dataset.status == .active)
        #expect(envelope.dataset.parentGeneration == 2)
        #expect(envelope.dataset.parentDatasetID == BID.parentDataset)
        #expect(envelope.settings == universe.settings)
        #expect(envelope.records.count == universe.records.count)

        let data = try BackupCodec.encode(envelope)
        // 严格字段白名单：封套只包含约定字段（不含 Keychain/密码/生物识别等任何额外/敏感资料）。
        let rawRoot = try BackupFixture.jsonObject(data)
        let rawSettings = try #require(rawRoot["settings"] as? [String: Any])
        let rawDataset = try #require(rawRoot["dataset"] as? [String: Any])
        let rawRecords = try #require(rawRoot["records"] as? [[String: Any]])
        #expect(Set(rawRoot.keys) == BackupCodec.topLevelKeys)
        #expect(Set(rawSettings.keys) == BackupCodec.settingsKeys)
        #expect(Set(rawDataset.keys) == BackupCodec.datasetKeys)
        // 可选字段（parentRevisionID/deletedAt 为 nil 时）按 JSONEncoder 约定省略；所有出现的 key 必须在白名单内，
        // 且含 parentRevisionID + deletedAt 的 tombstone revision 拥有完整字段集合。
        for record in rawRecords {
            #expect(Set(record.keys).isSubset(of: BackupCodec.recordKeys))
        }
        #expect(rawRecords.contains(where: { Set($0.keys) == BackupCodec.recordKeys }))
        let rawText = String(decoding: data, as: UTF8.self).lowercased()
        #expect(!rawText.contains("keychain"))
        #expect(!rawText.contains("password"))
        #expect(!rawText.contains("biometric"))
        #expect(!rawText.contains("faceid"))

        // 同一封套重复编码稳定；解码 → 再编码得到完全相同的字节与 checksum。
        let dataAgain = try BackupCodec.encode(envelope)
        #expect(data == dataAgain)
        let decoded = try BackupCodec.decode(data)
        #expect(decoded == envelope)
        #expect(decoded.checksum == envelope.checksum)
        #expect(try BackupCodec.encode(decoded, validate: false) == data)

        // 格式化输出不改变 checksum 校验。
        let pretty = try BackupCodec.encode(envelope, prettyPrinted: true)
        #expect(pretty != data)
        #expect(String(decoding: pretty, as: UTF8.self).contains("\n"))
        let prettyVerified = try BackupCodec.decodeAndVerify(pretty)
        #expect(prettyVerified.checksum == envelope.checksum)
        #expect(try BackupCodec.encode(prettyVerified.envelope, validate: false) == data)

        let verified = try BackupCodec.decodeAndVerify(data)
        #expect(verified.checksum == envelope.checksum)
        #expect(verified.dataset == universe.dataset)
        #expect(verified.settings == universe.settings)
        #expect(verified.storedRecords == universe.records)
        #expect(verified.records == envelope.records)
        #expect(verified.warnings.isEmpty)
        #expect(verified.storedRecords.allSatisfy { $0.deviceID == deviceID })

        // 预览计数。
        let preview = verified.preview
        #expect(preview.hasCorruption == false)
        #expect(preview.hasUnknownEntityTypes == false)
        #expect(preview.unknownEntityTypes.isEmpty)
        #expect(preview.errorCount == 0)
        #expect(preview.warningCount == 0)
        #expect(preview.isEmpty == false)
        #expect(preview.hasNoEffectiveRecords == false)
        #expect(preview.totalRecordCount == universe.records.count)
        #expect(preview.tombstoneRecordCount == 2)
        #expect(preview.liveRecordCount == universe.records.count - 2)
        #expect(preview.effectiveTransactionCount == 9)
        #expect(preview.invalidTransactionCount == 0)
        #expect(preview.pendingRevisionCount == 0)
        #expect(preview.conflictCount == 0)
        #expect(preview.effectiveAccountCount == 4)
        #expect(preview.effectiveAccountTypeCount == universe.accountTypes.count)
        #expect(preview.effectiveAccountGroupCount == universe.accountGroups.count)
        #expect(preview.effectiveCategoryCount == universe.categories.count)
        #expect(preview.effectiveTagCount == 1)
        #expect(preview.effectiveCounterpartyCount == 4)
        #expect(preview.effectiveBudgetPlanCount == 1)
        #expect(preview.effectiveBudgetPeriodCount == 1)
        #expect(preview.effectiveSavingsGoalCount == 1)
        #expect(preview.effectiveSavingsAllocationCount == 1)
        #expect(preview.effectiveTemplateCount == 1)
        #expect(preview.effectiveRecurringRuleCount == 1)
        #expect(preview.effectiveOccurrenceEventCount == 1)
        #expect(preview.effectiveImportBatchCount == 1)
        #expect(preview.effectiveNotificationRecordCount == 1)
        #expect(preview.effectiveSyncConflictCount == 1)
        #expect(preview.effectiveRecordCount == preview.effectiveEntityCounts.values.reduce(0, +))
        // tag(1) + counterparty(4) + template/rule/occurrence/budgetPlan/budgetPeriod/goal/allocation/importBatch/notification/syncConflict(10)
        let expectedEffectiveRecordCount = 9 + 4 + universe.accountTypes.count + universe.accountGroups.count
            + universe.categories.count + 1 + 4 + 10
        #expect(preview.effectiveRecordCount == expectedEffectiveRecordCount)
        #expect(preview.recordCountsByEntityType["transaction"] == 11)
        #expect(preview.recordCountsByEntityType["tag"] == 3)
        #expect(preview.tombstoneCountsByEntityType["transaction"] == 1)
        #expect(preview.tombstoneCountsByEntityType["tag"] == 1)
        #expect(preview.liveRecordCountsByEntityType["tag"] == 2)
        #expect(preview.recordCountsByEntityType["backupMetadata"] == 1)
        // dataset/settings 在封套顶层而非 records。
        #expect(preview.recordCountsByEntityType["dataset"] == nil)
        #expect(preview.recordCountsByEntityType["settings"] == nil)

        // 类型化 payload：全部 revision 可解码 + 有效交易与真实 TransactionValidator 输出一致。
        let payloads = verified.payloads
        #expect(payloads.transactions.count == 11)
        #expect(payloads.effectiveTransactions.count == 9)
        #expect(payloads.accounts == universe.accounts)
        #expect(payloads.accountTypes == universe.accountTypes)
        #expect(payloads.categories == universe.categories)
        #expect(payloads.budgetPlans.count == 1)
        #expect(payloads.savingsGoals.count == 1)
        #expect(payloads.templates.count == 1)
        #expect(payloads.recurringRules.count == 1)
        #expect(payloads.occurrenceEvents.count == 1)
        #expect(payloads.syncConflicts.count == 1)
        #expect(payloads.backupMetadata.count == 1)
        for expected in universe.transactions where expected.logicalID != BID.txDeleted {
            let actual = payloads.effectiveTransactions.first(where: { $0.logicalID == expected.logicalID })
            #expect(actual == expected, "有效交易 \(expected.logicalID.uuidString) 应与真实构建结果一致")
        }
        #expect(payloads.effectiveTransactions.contains(where: { $0.logicalID == BID.txDeleted }) == false)
        let refund = try #require(payloads.transactions.first(where: { $0.logicalID == BID.txRefund }))
        #expect(refund.kind == .refund)
        #expect(refund.refundDetails?.lines.count == 1)
        #expect(refund.allocations.first?.signedAmountMinor == -3_000)
        let transfer = try #require(payloads.effectiveTransactions.first(where: { $0.logicalID == BID.txTransfer }))
        #expect(transfer.postings.first(where: { $0.accountID == BID.cnyAccount })?.signedAmountMinor == -50_500)
        #expect(transfer.postings.first(where: { $0.accountID == BID.audAccount })?.signedAmountMinor == 10_500)
        #expect(transfer.allocations.count == 1)
        let shared = try #require(payloads.effectiveTransactions.first(where: { $0.logicalID == BID.txSharedIPaid }))
        #expect(shared.sharedExpenseDetails?.totalMinor == 30_000)
        #expect(shared.sharedExpenseDetails?.ownMinor == 10_000)

        // inspect 对有效备份与 decodeAndVerify 一致。
        let inspection = BackupCodec.inspect(data)
        #expect(inspection.isValid)
        #expect(inspection.hasCorruption == false)
        #expect(inspection.issues.isEmpty)
        #expect(inspection.preview == preview)
        #expect(BackupCodec.preview(data).preview == preview)
    }

    // MARK: 3. 任意封套/记录字段篡改 → checksum 拒绝

    @Test("Backup 任一封套或记录字段被篡改（未重算摘要）都会被 SHA-256 拒绝")
    func testEveryEnvelopeAndRecordFieldTamperIsRejectedByChecksum() throws {
        let data = try BackupFixture.encoded()
        typealias Mutation = (inout [String: Any]) throws -> Void

        func setRecordField(_ index: Int, _ key: String, _ value: Any) -> Mutation {
            { root in
                var records = root["records"] as? [[String: Any]] ?? []
                records[index][key] = value
                root["records"] = records
            }
        }
        func mutateNested(_ key: String, _ nestedKey: String, _ value: Any) -> Mutation {
            { root in
                var nested = root[key] as? [String: Any] ?? [:]
                nested[nestedKey] = value
                root[key] = nested
            }
        }

        let mutations: [(String, Mutation)] = [
            ("appVersion", { $0["appVersion"] = "9.9.9" }),
            ("createdAt", { root in
                let current = (root["createdAt"] as? NSNumber)?.doubleValue ?? 0
                root["createdAt"] = NSNumber(value: current + 1)
            }),
            ("datasetID", { $0["datasetID"] = UUID().uuidString }),
            ("generation", { root in
                let current = (root["generation"] as? NSNumber)?.int64Value ?? 0
                root["generation"] = NSNumber(value: current + 1)
            }),
            ("dataset.status", mutateNested("dataset", "status", "superseded")),
            ("dataset.createdAt", { root in
                var dataset = root["dataset"] as? [String: Any] ?? [:]
                let current = (dataset["createdAt"] as? NSNumber)?.doubleValue ?? 0
                dataset["createdAt"] = NSNumber(value: current + 1)
                root["dataset"] = dataset
            }),
            ("dataset.parentGeneration", mutateNested("dataset", "parentGeneration", NSNumber(value: 1))),
            ("dataset.parentDatasetID", mutateNested("dataset", "parentDatasetID", UUID().uuidString)),
            ("settings.defaultCurrencyCode", mutateNested("settings", "defaultCurrencyCode", "USD")),
            ("settings.reportingTimeZoneID", mutateNested("settings", "reportingTimeZoneID", "UTC")),
            ("settings.firstWeekday", mutateNested("settings", "firstWeekday", NSNumber(value: 1))),
            ("settings.notificationPreferences.dailyReminderHour", { root in
                var settings = root["settings"] as? [String: Any] ?? [:]
                var prefs = settings["notificationPreferences"] as? [String: Any] ?? [:]
                prefs["dailyReminderHour"] = NSNumber(value: 10)
                settings["notificationPreferences"] = prefs
                root["settings"] = settings
            }),
            ("records[0].createdAt", setRecordField(0, "createdAt", NSNumber(value: milliseconds(BackupFixture.day(1))))),
            ("records[0].updatedAt", setRecordField(0, "updatedAt", NSNumber(value: milliseconds(BackupFixture.day(1))))),
            ("records[0].deletedAt", setRecordField(0, "deletedAt", NSNumber(value: milliseconds(BackupFixture.day(1))))),
            ("records[0].deviceID", setRecordField(0, "deviceID", "other-device")),
            ("records[0].recordID", setRecordField(0, "recordID", UUID().uuidString)),
            ("records[0].logicalID", setRecordField(0, "logicalID", UUID().uuidString)),
            ("records[0].revisionID", setRecordField(0, "revisionID", UUID().uuidString)),
            ("records[0].parentRevisionID", setRecordField(0, "parentRevisionID", UUID().uuidString)),
            ("records[0].entityType", setRecordField(0, "entityType", "template")),
            ("records[0].datasetID", setRecordField(0, "datasetID", UUID().uuidString)),
            ("records[0].generation", setRecordField(0, "generation", NSNumber(value: 4))),
            ("records[0].payloadVersion", setRecordField(0, "payloadVersion", NSNumber(value: 2))),
            ("records[0].payloadData", { root in
                var records = root["records"] as? [[String: Any]] ?? []
                let current = records[0]["payloadData"] as? String ?? ""
                records[0]["payloadData"] = current + " "
                root["records"] = records
            }),
            ("records[10].updatedAt", setRecordField(10, "updatedAt", NSNumber(value: milliseconds(BackupFixture.day(1))))),
            ("records[10].payloadData", { root in
                var records = root["records"] as? [[String: Any]] ?? []
                let current = records[10]["payloadData"] as? String ?? ""
                records[10]["payloadData"] = current.replacingOccurrences(of: "现金 CNY", with: "现金 CNY（改）")
                root["records"] = records
            }),
            ("checksum", { $0["checksum"] = String(repeating: "0", count: 64) })
        ]

        for (name, mutation) in mutations {
            let tampered = try BackupFixture.tampered(data, mutation)
            #expect(tampered != data, "\(name): 篡改应改变字节")
            let error = captureBackupError { _ = try BackupCodec.decodeAndVerify(tampered) }
            #expect(isChecksumMismatch(error), "\(name): 期望 checksumMismatch，实际 \(String(describing: error))")
            #expect(error?.errorDescription?.contains("SHA-256") == true, "\(name): 中文错误应提到 SHA-256")
            #expect(error?.errorDescription?.contains("未做任何修改") == true, "\(name): 中文错误应说明原数据未修改")

            let inspection = BackupCodec.inspect(tampered)
            #expect(inspection.isValid == false, "\(name): inspect 应判定无效")
            #expect(inspection.hasCorruption == true, "\(name): inspect 应标记损坏")
            #expect(inspection.preview != nil, "\(name): 结构可读时应仍能给出预览")
            #expect(inspection.issues.contains(where: { $0.code == .checksumMismatch }), "\(name): inspect 应报告 checksumMismatch")
        }
    }

    // MARK: 4. 摘要自洽但业务非法仍被拒绝

    @Test("Backup 摘要可重算但业务被篡改时，仍被领域校验拒绝（不只看 checksum）")
    func testRecomputedChecksumStillRejectsTamperedBusinessData() throws {
        let data = try BackupFixture.encoded()
        let mutated = try BackupFixture.mutatePayload(data, logicalID: BID.txExpense) { payload in
            // 把支出 posting 从 -100.00 改为 -99.99，分类分配合计仍为 100.00。
            var postings = payload["postings"] as? [[String: Any]] ?? []
            var posting = postings[0]
            let current = (posting["signedAmountMinor"] as? NSNumber)?.int64Value ?? 0
            posting["signedAmountMinor"] = NSNumber(value: current + 1)
            postings[0] = posting
            payload["postings"] = postings
        }
        let bad = try BackupFixture.reseal(mutated)

        // checksum 已自洽：只解码封套会成功（decode 只做封套级校验）。
        let decoded = try BackupCodec.decode(bad)
        #expect(decoded.checksum == BackupCodec.sha256Hex(try BackupFixture.tampered(bad) { $0.removeValue(forKey: "checksum") }))
        #expect(BackupCodec.inspect(bad).isValid == false)

        let error = captureBackupError { _ = try BackupCodec.decodeAndVerify(bad) }
        let issues = validationIssues(error)
        #expect(error != nil)
        #expect(issues.contains(where: {
            $0.severity == .error && $0.code == .invalidTransaction && $0.logicalID == BID.txExpense
                && $0.message.contains("分类分配合计")
        }), "应给出审计器的中文原因：\(issues.map(\.message))")

        let inspection = BackupCodec.inspect(bad)
        #expect(inspection.isValid == false)
        #expect(inspection.hasCorruption == true)
        // txExpense 失效后，引用它的退款也一并被审计为无效（不产生半套投影）：7 有效 / 2 无效。
        #expect(inspection.preview?.effectiveTransactionCount == 7)
        #expect(inspection.preview?.invalidTransactionCount == 2)
        #expect(inspection.preview?.hasCorruption == true)
        #expect(inspection.preview?.recordCountsByEntityType["transaction"] == 11)

        // 直接调用 validate 同样给出 error（可用于对已解码封套再校验）。
        let report = BackupValidator.validate(decoded)
        #expect(report.isValid == false)
        #expect(report.errors.contains(where: { $0.code == .invalidTransaction && $0.logicalID == BID.txExpense }))
        #expect(report.errors.contains(where: { $0.code == .invalidTransaction && $0.logicalID == BID.txRefund }))
        #expect(report.preview.effectiveTransactionCount == 7)
        #expect(report.preview.invalidTransactionCount == 2)
    }

    // MARK: 5. 前向版本 / 格式 / 算法 / 严格字段

    @Test("Backup 未知前向 schemaVersion、未知 format、未知字段与坏摘要格式均被拒绝")
    func testForwardSchemaVersionAndUnknownFormatRejected() throws {
        let data = try BackupFixture.encoded()

        // 前向版本：即使带未来字段，也先以版本错误拒绝（不尝试解析记录）。
        let forward = try BackupFixture.tampered(data) { root in
            root["schemaVersion"] = NSNumber(value: 2)
            root["futureEnvelopeField"] = ["nested": true]
            root["records"] = []
        }
        let forwardError = captureBackupError { _ = try BackupCodec.decodeAndVerify(forward) }
        #expect(forwardError == .unsupportedSchemaVersion(found: 2, supported: 1))
        #expect(forwardError?.errorDescription?.contains("高于") == true)
        #expect(forwardError?.errorDescription?.contains("2") == true)
        #expect(forwardError?.errorDescription?.contains("未做任何修改") == true)
        let forwardInspection = BackupCodec.inspect(forward)
        #expect(forwardInspection.preview == nil)
        #expect(forwardInspection.isValid == false)
        #expect(forwardInspection.hasCorruption == true)
        #expect(forwardInspection.errors.first?.code == .unsupportedSchemaVersion)

        // 旧/非法版本。
        let zero = try BackupFixture.tampered(data) { $0["schemaVersion"] = NSNumber(value: 0) }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(zero) } == .invalidSchemaVersion(0))
        #expect(BackupCodec.inspect(zero).preview == nil)

        let nonInteger = try BackupFixture.tampered(data) { $0["schemaVersion"] = "1" }
        if case .malformedField(let path, _)? = captureBackupError { _ = try BackupCodec.decodeAndVerify(nonInteger) } {
            #expect(path == "schemaVersion")
        } else {
            Issue.record("schemaVersion 非整数应为 malformedField")
        }

        let missingVersion = try BackupFixture.tampered(data) { $0.removeValue(forKey: "schemaVersion") }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(missingVersion) } == .missingField("schemaVersion"))

        // 未知 format / 缺失 format。
        let otherFormat = try BackupFixture.tampered(data) { $0["format"] = "other.app.backup" }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(otherFormat) } == .unsupportedFormat(found: "other.app.backup"))
        #expect(BackupCodec.inspect(otherFormat).preview == nil)
        let missingFormat = try BackupFixture.tampered(data) { $0.removeValue(forKey: "format") }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(missingFormat) } == .missingField("format"))

        // 摘要算法 / checksum 格式。
        let badAlgorithm = try BackupFixture.tampered(data) { $0["algorithm"] = "SHA-512" }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(badAlgorithm) } == .unsupportedChecksumAlgorithm("SHA-512"))
        #expect(BackupCodec.inspect(badAlgorithm).preview == nil)
        let badChecksumFormat = try BackupFixture.tampered(data) { $0["checksum"] = "not-a-hex-digest" }
        let badChecksumError = captureBackupError { _ = try BackupCodec.decodeAndVerify(badChecksumFormat) }
        if case .invalidChecksum? = badChecksumError { } else { Issue.record("坏 checksum 应为 invalidChecksum") }
        #expect(badChecksumError?.errorDescription?.contains("摘要") == true)
        let missingChecksum = try BackupFixture.tampered(data) { $0.removeValue(forKey: "checksum") }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(missingChecksum) } == .missingField("checksum"))

        // 严格字段白名单：顶层 / dataset / settings / notificationPreferences / record。
        let unknownTop = try BackupFixture.tampered(data) { $0["futureField"] = true }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(unknownTop) } == .unexpectedField("futureField"))
        let unknownDataset = try BackupFixture.tampered(data) { root in
            var dataset = root["dataset"] as? [String: Any] ?? [:]
            dataset["futureField"] = true
            root["dataset"] = dataset
        }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(unknownDataset) } == .unexpectedField("dataset.futureField"))
        let unknownSettings = try BackupFixture.tampered(data) { root in
            var settings = root["settings"] as? [String: Any] ?? [:]
            settings["futureField"] = true
            root["settings"] = settings
        }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(unknownSettings) } == .unexpectedField("settings.futureField"))
        let unknownPrefs = try BackupFixture.tampered(data) { root in
            var settings = root["settings"] as? [String: Any] ?? [:]
            var prefs = settings["notificationPreferences"] as? [String: Any] ?? [:]
            prefs["futureField"] = true
            settings["notificationPreferences"] = prefs
            root["settings"] = settings
        }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(unknownPrefs) } == .unexpectedField("settings.notificationPreferences.futureField"))
        let unknownRecord = try BackupFixture.tampered(data) { root in
            var records = root["records"] as? [[String: Any]] ?? []
            records[2]["futureField"] = true
            root["records"] = records
        }
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(unknownRecord) } == .unexpectedField("records[2].futureField"))
    }

    // MARK: 6. 损坏 / 截断 / 非对象 JSON

    @Test("Backup 空文件、损坏 JSON、截断与非对象 JSON 均给出中文错误且无预览")
    func testCorruptedTruncatedAndNonObjectJSONRejected() throws {
        let data = try BackupFixture.encoded()

        let emptyError = captureBackupError { _ = try BackupCodec.decodeAndVerify(Data()) }
        #expect(emptyError == .emptyData)
        #expect(emptyError?.errorDescription?.contains("为空") == true)

        let garbage = Data("{ this is not json".utf8)
        let garbageError = captureBackupError { _ = try BackupCodec.decodeAndVerify(garbage) }
        if case .invalidJSON? = garbageError { } else { Issue.record("损坏 JSON 应为 invalidJSON，实际 \(String(describing: garbageError))") }
        #expect(garbageError?.errorDescription?.contains("JSON") == true)
        #expect(garbageError?.errorDescription?.contains("损坏") == true)

        let truncated = data.prefix(data.count / 2)
        let truncatedError = captureBackupError { _ = try BackupCodec.decodeAndVerify(Data(truncated)) }
        if case .invalidJSON? = truncatedError { } else { Issue.record("截断 JSON 应为 invalidJSON，实际 \(String(describing: truncatedError))") }

        let arrayError = captureBackupError { _ = try BackupCodec.decodeAndVerify(Data("[]".utf8)) }
        #expect(arrayError == .notBackupObject)
        #expect(arrayError?.errorDescription?.contains("顶层") == true)

        let jsonFragmentError = captureBackupError { _ = try BackupCodec.decodeAndVerify(Data("\"just a string\"".utf8)) }
        #expect(jsonFragmentError != nil)

        for broken in [Data(), garbage, Data(truncated), Data("[]".utf8)] {
            let inspection = BackupCodec.inspect(broken)
            #expect(inspection.preview == nil)
            #expect(inspection.isValid == false)
            #expect(inspection.hasCorruption == true)
            #expect(inspection.errors.isEmpty == false)
            #expect(inspection.errors.allSatisfy { $0.message.contains("备份") || $0.message.contains("JSON") || $0.message.contains("顶层") })
        }
    }

    // MARK: 7. 空备份与新 generation 空计划

    @Test("Backup 空备份可校验；恢复计划与全量清空计划只含新 Dataset + Settings")
    func testEmptyBackupValidatesAndPlansEmptyGeneration() throws {
        let emptyEnvelope = try BackupFixture.envelope(records: [])
        #expect(emptyEnvelope.records.isEmpty)
        let data = try BackupCodec.encode(emptyEnvelope)
        let verified = try BackupCodec.decodeAndVerify(data)

        #expect(verified.preview.isEmpty)
        #expect(verified.preview.hasNoEffectiveRecords == false)
        #expect(verified.preview.totalRecordCount == 0)
        #expect(verified.preview.liveRecordCount == 0)
        #expect(verified.preview.tombstoneRecordCount == 0)
        #expect(verified.preview.effectiveRecordCount == 0)
        #expect(verified.preview.effectiveTransactionCount == 0)
        #expect(verified.preview.effectiveAccountCount == 0)
        #expect(verified.preview.effectiveBudgetPlanCount == 0)
        #expect(verified.preview.effectiveSavingsGoalCount == 0)
        #expect(verified.preview.hasCorruption == false)
        #expect(verified.preview.hasUnknownEntityTypes == false)
        #expect(verified.payloads == VerifiedBackupPayloads())
        #expect(verified.storedRecords.isEmpty)
        #expect(verified.warnings.isEmpty)

        let target = BackupRestoreTarget(
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: BID.restoredDataset,
            now: BackupFixture.day(40)
        )
        let restorePlan = try verified.makeRestorePlan(target)
        #expect(restorePlan.kind == .restoreBackup)
        #expect(restorePlan.isBackupEmpty)
        #expect(restorePlan.businessRecords.isEmpty)
        #expect(restorePlan.records.count == 2)
        #expect(restorePlan.records.map(\.entityType) == [.dataset, .settings])
        #expect(restorePlan.dataset.id == BID.restoredDataset)
        #expect(restorePlan.dataset.generation == 4)
        #expect(restorePlan.dataset.parentGeneration == 3)
        #expect(restorePlan.dataset.parentDatasetID == BID.dataset)
        #expect(restorePlan.settings == universe.settings)
        #expect(restorePlan.requiresPreRestoreBackup)
        #expect(restorePlan.replacesAllExistingRecords)
        #expect(restorePlan.backupChecksum == verified.checksum)

        let emptyGeneration = try BackupCodec.makeEmptyGenerationPlan(
            settings: universe.settings,
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: BID.restoredDataset,
            now: BackupFixture.day(40)
        )
        #expect(emptyGeneration.kind == .emptyGeneration)
        #expect(emptyGeneration.businessRecords.isEmpty)
        #expect(emptyGeneration.records.count == 2)
        #expect(emptyGeneration.backupChecksum == nil)
        #expect(emptyGeneration.dataset == restorePlan.dataset)
        #expect(emptyGeneration.settings == universe.settings)
        // 相同目标下，空备份恢复与“全量清空后新 generation 空记录集”生成完全相同的两条记录。
        #expect(emptyGeneration.records == restorePlan.records)
        #expect(emptyGeneration.summary.contains("清空"))
        #expect(restorePlan.summary.contains("完整替换"))

        // 空 generation 记录可被投影引擎接受：活动数据集为新 generation，无任何业务实体。
        let projection = LedgerProjectionEngine.build(records: emptyGeneration.records, now: BackupFixture.day(41))
        #expect(projection.activeDatasetID == BID.restoredDataset)
        #expect(projection.activeGeneration == 4)
        #expect(projection.dataset == emptyGeneration.dataset)
        #expect(projection.settings == universe.settings)
        #expect(projection.accounts.isEmpty)
        #expect(projection.transactions.isEmpty)
        #expect(projection.transactionWinners.isEmpty)
        #expect(projection.hasIssues == false)

        let comparison = BackupCodec.comparison(
            backup: verified,
            current: BackupCountSnapshot(effectiveTransactionCount: 12, effectiveAccountCount: 3, effectiveBudgetPlanCount: 2, effectiveSavingsGoalCount: 1, effectiveRecordCount: 30, totalRecordCount: 33, tombstoneRecordCount: 2)
        )
        #expect(comparison.isBackupEmpty)
        #expect(comparison.transactionDelta == -12)
        #expect(comparison.accountDelta == -3)
        #expect(comparison.summary.contains("备份为空"))
    }

    // MARK: 8. RestorePlan 完整替换语义

    @Test("Backup RestorePlan：新 datasetID、generation+1、parent 血缘、全量重写且不混入旧代记录")
    func testRestorePlanRewritesDatasetGenerationAndPreservesRecords() throws {
        let data = try BackupFixture.encoded()
        let verified = try BackupCodec.decodeAndVerify(data)
        let newDatasetID = BID.restoredDataset
        let now = BackupFixture.day(40)
        let target = BackupRestoreTarget(
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: newDatasetID,
            now: now
        )
        let plan = try verified.makeRestorePlan(target)

        #expect(plan.kind == .restoreBackup)
        #expect(plan.previousDatasetID == BID.dataset)
        #expect(plan.previousGeneration == 3)
        #expect(plan.dataset.id == newDatasetID)
        #expect(plan.dataset.id != BID.dataset)
        #expect(plan.dataset.generation == 4)
        #expect(plan.dataset.parentGeneration == 3)
        #expect(plan.dataset.parentDatasetID == BID.dataset)
        #expect(plan.dataset.status == .active)
        #expect(plan.dataset.createdAt == now)
        #expect(plan.newDatasetID == newDatasetID)
        #expect(plan.newGeneration == 4)
        #expect(plan.parentGeneration == 3)
        #expect(plan.parentDatasetID == BID.dataset)
        #expect(plan.settings == universe.settings)
        #expect(plan.requiresPreRestoreBackup)
        #expect(plan.isFullReplacement)
        #expect(plan.replacesAllExistingRecords)
        #expect(plan.backupChecksum == verified.checksum)
        #expect(plan.records.count == universe.records.count + 2)
        #expect(plan.records.count == plan.businessRecords.count + 2)
        #expect(plan.records[0] == plan.datasetRecord)
        #expect(plan.records[1] == plan.settingsRecord)
        #expect(plan.allRecords == plan.records)

        // Dataset 记录：新 datasetID/generation/血缘；payload 可解码回 plan.dataset。
        let datasetRecord = plan.datasetRecord
        #expect(datasetRecord.entityType == .dataset)
        #expect(datasetRecord.logicalID == newDatasetID)
        #expect(datasetRecord.datasetID == newDatasetID)
        #expect(datasetRecord.generation == 4)
        // 与 LedgerStore 约定一致：非交易记录 recordID == logicalID；revisionID 单独派生。
        #expect(datasetRecord.recordID == newDatasetID)
        #expect(datasetRecord.logicalID == newDatasetID)
        #expect(datasetRecord.revisionID != datasetRecord.recordID)
        #expect(datasetRecord.parentRevisionID == nil)
        #expect(datasetRecord.deviceID == BackupFixture.restoreDeviceID)
        #expect(datasetRecord.createdAt == now)
        #expect(datasetRecord.updatedAt == now)
        #expect(datasetRecord.deletedAt == nil)
        #expect(try RecordPayloadCodec.decode(LedgerDataset.self, from: datasetRecord.payloadData) == plan.dataset)

        // Settings 记录：沿用备份设置；同 dataset/generation。
        let settingsRecord = plan.settingsRecord
        #expect(settingsRecord.entityType == .settings)
        #expect(settingsRecord.logicalID == universe.settings.id)
        #expect(settingsRecord.recordID == universe.settings.id)
        #expect(settingsRecord.revisionID != settingsRecord.recordID)
        #expect(settingsRecord.datasetID == newDatasetID)
        #expect(settingsRecord.generation == 4)
        #expect(settingsRecord.deviceID == BackupFixture.restoreDeviceID)
        #expect(try RecordPayloadCodec.decode(LedgerSettings.self, from: settingsRecord.payloadData) == universe.settings)

        // 全部记录（含 dataset/settings）都属于新 dataset/generation，绝不混入旧 datasetID / 旧 generation。
        #expect(plan.records.allSatisfy { $0.datasetID == newDatasetID })
        #expect(plan.records.allSatisfy { $0.generation == 4 })
        #expect(plan.records.contains(where: { $0.datasetID == BID.dataset }) == false)
        #expect(plan.records.contains(where: { $0.generation == 3 }) == false)
        #expect(Set(plan.records.map(\.recordID)).count == plan.records.count)
        #expect(Set(plan.records.map(\.revisionID)).count == plan.records.count)

        // 业务记录：只重写 datasetID/generation，其余字段与 payload 字节完全保留（顺序一致）。
        #expect(plan.businessRecords.count == verified.storedRecords.count)
        for (original, rewritten) in zip(verified.storedRecords, plan.businessRecords) {
            #expect(rewritten.recordID == original.recordID)
            #expect(rewritten.logicalID == original.logicalID)
            #expect(rewritten.entityType == original.entityType)
            #expect(rewritten.revisionID == original.revisionID)
            #expect(rewritten.parentRevisionID == original.parentRevisionID)
            #expect(rewritten.deviceID == original.deviceID)
            #expect(rewritten.createdAt == original.createdAt)
            #expect(rewritten.updatedAt == original.updatedAt)
            #expect(rewritten.deletedAt == original.deletedAt)
            #expect(rewritten.payloadVersion == original.payloadVersion)
            #expect(rewritten.payloadData == original.payloadData)
            #expect(rewritten.datasetID == newDatasetID)
            #expect(rewritten.generation == 4)
            #expect(rewritten.deletedAt != nil || rewritten.datasetID != BID.dataset)
        }

        // tombstone 保留：txDeleted 的两个 revision（原版 + tombstone）都在业务记录中，parent 关系与 payload 不变。
        let deletedRevisions = plan.businessRecords.filter { $0.logicalID == BID.txDeleted }
        #expect(deletedRevisions.count == 2)
        let tombstone = try #require(deletedRevisions.first(where: { $0.deletedAt != nil }))
        #expect(tombstone.revisionID == BID.txDeletedTombstoneRevision)
        #expect(tombstone.parentRevisionID == BID.txDeleted)
        #expect(tombstone.entityType == .transaction)
        #expect(tombstone.deletedAt == BackupFixture.day(22))
        let tombstonePayload = try RecordPayloadCodec.decode(TransactionAggregate.self, from: tombstone.payloadData)
        #expect(tombstonePayload.logicalID == BID.txDeleted)
        #expect(tombstonePayload.deletedAt == BackupFixture.day(22))
        let originalDeletedRevision = try #require(deletedRevisions.first(where: { $0.deletedAt == nil }))
        #expect(originalDeletedRevision.revisionID == BID.txDeleted)
        #expect(originalDeletedRevision.parentRevisionID == nil)

        // 恢复后的记录集交给 lead 的投影引擎：新 generation 生效、旧代不参与、余额/实体齐全。
        let restored = LedgerProjectionEngine.build(records: plan.records, now: BackupFixture.day(41))
        #expect(restored.activeDatasetID == newDatasetID)
        #expect(restored.activeGeneration == 4)
        #expect(restored.dataset == plan.dataset)
        #expect(restored.dataset?.parentGeneration == 3)
        #expect(restored.dataset?.parentDatasetID == BID.dataset)
        #expect(restored.settings == universe.settings)
        #expect(restored.accounts.count == 4)
        #expect(restored.accountTypes.count == universe.accountTypes.count)
        #expect(restored.categories.count == universe.categories.count)
        #expect(restored.transactions.count == 9)
        #expect(restored.invalidTransactionIDs.isEmpty)
        #expect(restored.pendingRevisions.isEmpty)
        #expect(restored.transactionWinners.count == 10)
        #expect(restored.transactionWinners[BID.txDeleted]?.deletedAt != nil)
        #expect(restored.transaction(id: BID.txExpense)?.logicalID == BID.txExpense)
        #expect(restored.transactions.contains(where: { $0.logicalID == BID.txDeleted }) == false)
        #expect(restored.issues.isEmpty)
        #expect(restored.hasIssues == false)

        // 旧 generation（当前数据）与新计划同时交给投影：只接受新 generation 记录；旧代被 generation 仲裁隔离。
        let oldRecord = try BackupFixture.record(
            "old.account",
            type: .account,
            logicalID: BID.u("old.account"),
            payload: Account(id: BID.u("old.account"), name: "旧账户", typeID: DeterministicID.uuid("accountType.cash"), currencyCode: "CNY", openingDate: BackupFixture.day(0))
        )
        let mixed = LedgerProjectionEngine.build(records: plan.records + [oldRecord], now: BackupFixture.day(41))
        #expect(mixed.activeDatasetID == newDatasetID)
        #expect(mixed.activeGeneration == 4)
        #expect(mixed.accounts.count == 4)
        #expect(mixed.accounts.contains(where: { $0.id == BID.u("old.account") }) == false)

        // 旧 generation 里同一 logicalID 的迟到/残留记录（更新时间更晚）也不能覆盖新代数据或复活。
        let staleSameLogicalAccount = try BackupFixture.record(
            "stale.cny.account",
            type: .account,
            logicalID: BID.cnyAccount,
            payload: Account(
                id: BID.cnyAccount,
                name: "旧代现金（不应生效）",
                typeID: DeterministicID.uuid("accountType.cash"),
                currencyCode: "CNY",
                openingDate: BackupFixture.day(0)
            ),
            createdAt: BackupFixture.day(50),
            updatedAt: BackupFixture.day(50)
        )
        let mixedWithStale = LedgerProjectionEngine.build(records: plan.records + [staleSameLogicalAccount], now: BackupFixture.day(51))
        #expect(mixedWithStale.activeDatasetID == newDatasetID)
        #expect(mixedWithStale.activeGeneration == 4)
        #expect(mixedWithStale.accounts.count == 4)
        #expect(mixedWithStale.accounts.first(where: { $0.id == BID.cnyAccount })?.name == "现金 CNY")
        #expect(mixedWithStale.transactions.count == 9)

        // 当前侧计数快照可直接由投影构造；与备份对比确定等价。
        let restoredProjection = LedgerProjectionEngine.build(records: plan.records, now: BackupFixture.day(41))
        let restoredSnapshot = BackupCountSnapshot(
            projection: restoredProjection,
            totalRecordCount: plan.businessRecords.count,
            tombstoneRecordCount: plan.businessRecords.filter { $0.deletedAt != nil }.count
        )
        #expect(restoredSnapshot.effectiveTransactionCount == verified.preview.effectiveTransactionCount)
        #expect(restoredSnapshot.effectiveAccountCount == verified.preview.effectiveAccountCount)
        #expect(restoredSnapshot.effectiveBudgetPlanCount == verified.preview.effectiveBudgetPlanCount)
        #expect(restoredSnapshot.effectiveSavingsGoalCount == verified.preview.effectiveSavingsGoalCount)
        #expect(restoredSnapshot.effectiveRecordCount == verified.preview.effectiveRecordCount)
        #expect(restoredSnapshot.totalRecordCount == verified.preview.totalRecordCount)
        #expect(restoredSnapshot.tombstoneRecordCount == verified.preview.tombstoneRecordCount)
        let roundTripComparison = verified.comparison(withCurrent: restoredSnapshot)
        #expect(roundTripComparison.transactionDelta == 0)
        #expect(roundTripComparison.accountDelta == 0)
        #expect(roundTripComparison.budgetPlanDelta == 0)
        #expect(roundTripComparison.savingsGoalDelta == 0)
        #expect(roundTripComparison.recordDelta == 0)
        #expect(roundTripComparison.totalRecordDelta == 0)
        #expect(roundTripComparison.tombstoneDelta == 0)

        // 便捷重载与 target 版本一致（随机 newDatasetID 不参与比较）。
        let planViaLabels = try BackupCodec.makeRestorePlan(
            from: verified,
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: newDatasetID,
            now: now
        )
        #expect(planViaLabels == plan)
    }

    // MARK: 9. tombstone 永不复活

    @Test("Backup tombstone 保留且有效计数排除；仅 tombstone 的备份可校验但不产生有效实体")
    func testTombstonesArePreservedButNeverEffective() throws {
        let data = try BackupFixture.encoded()
        let verified = try BackupCodec.decodeAndVerify(data)

        // 历史 revision 仍在 payloads / storedRecords 中。
        #expect(verified.storedRecords.contains(where: { $0.revisionID == BID.txDeletedTombstoneRevision }))
        #expect(verified.storedRecords.contains(where: { $0.revisionID == BID.txDeleted }))
        #expect(verified.payloads.transactions.contains(where: { $0.logicalID == BID.txDeleted && $0.deletedAt != nil }))
        // 有效交易不含已删除交易；标签 tombstone 不进入有效标签。
        #expect(verified.effectiveTransactions.contains(where: { $0.logicalID == BID.txDeleted }) == false)
        #expect(verified.preview.effectiveTransactionCount == 9)
        #expect(verified.preview.effectiveTagCount == 1)
        #expect(verified.preview.tombstoneRecordCount == 2)
        #expect(verified.preview.recordCountsByEntityType["tag"] == 3)
        #expect(verified.preview.liveRecordCountsByEntityType["tag"] == 2)

        // 仅保留 tombstone 记录的备份：2 条 tombstone，无有效实体；缺失父 revision 仅 warning，仍可恢复（保留待解析状态）。
        let tombstoneRecords = universe.records.filter { $0.deletedAt != nil }
        #expect(tombstoneRecords.count == 2)
        let tombstoneEnvelope = try BackupFixture.envelope(records: tombstoneRecords)
        let tombstoneData = try BackupCodec.encode(tombstoneEnvelope)
        let tombstoneVerified = try BackupCodec.decodeAndVerify(tombstoneData)
        #expect(tombstoneVerified.preview.totalRecordCount == 2)
        #expect(tombstoneVerified.preview.tombstoneRecordCount == 2)
        #expect(tombstoneVerified.preview.liveRecordCount == 0)
        #expect(tombstoneVerified.preview.effectiveRecordCount == 0)
        #expect(tombstoneVerified.preview.effectiveTransactionCount == 0)
        #expect(tombstoneVerified.preview.effectiveTagCount == 0)
        #expect(tombstoneVerified.preview.hasNoEffectiveRecords)
        #expect(tombstoneVerified.preview.hasCorruption == false)
        #expect(tombstoneVerified.warnings.contains(where: { $0.code == .missingParentRevision }) == true)
        #expect(tombstoneVerified.warnings.contains(where: { $0.code == .missingParentRevision && $0.logicalID == BID.txDeleted }) == true)
        #expect(tombstoneVerified.warnings.contains(where: { $0.code == .missingParentRevision && $0.logicalID == BID.tagRetired }) == true)
        #expect(tombstoneVerified.payloads.effectiveTransactions.isEmpty)

        // 恢复后投影：tombstone 胜出且不参与任何有效交易/标签。
        let plan = try tombstoneVerified.makeRestorePlan(
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: BID.restoredDataset,
            now: BackupFixture.day(40)
        )
        #expect(plan.businessRecords.count == 2)
        let restored = LedgerProjectionEngine.build(records: plan.records, now: BackupFixture.day(41))
        #expect(restored.activeGeneration == 4)
        #expect(restored.transactions.isEmpty)
        #expect(restored.tags.isEmpty)
        // 仅剩 tombstone revision、其父 revision 不在备份中 → 待解析、无胜出版本（不会复活旧数据）。
        #expect(restored.transactionWinners.isEmpty)
        #expect(restored.pendingRevisions.count == 1)
        #expect(restored.pendingRevisions.first?.logicalID == BID.txDeleted)
        #expect(restored.pendingRevisions.first?.revisionID == BID.txDeletedTombstoneRevision)
        #expect(restored.hasIssues == true)
    }

    // MARK: 10. 重复 recordID / revisionID；合法的多 revision

    @Test("Backup 重复 recordID、重复 revisionID 被拒绝；同 logicalID 的 revision 链合法")
    func testDuplicateRecordIDsAndRevisionIDsRejected() throws {
        let baseRecords = universe.records

        // 10.1 完全重复的物理记录（recordID + revisionID 都重复）。
        let duplicateRecordEnvelope = try BackupFixture.envelope(records: baseRecords + [baseRecords[0]])
        let duplicateRecordData = try BackupCodec.encode(duplicateRecordEnvelope, validate: false)
        let duplicateRecordError = captureBackupError { _ = try BackupCodec.decodeAndVerify(duplicateRecordData) }
        let duplicateRecordIssues = validationIssues(duplicateRecordError)
        #expect(duplicateRecordIssues.contains(where: { $0.code == .duplicateRecordID }))
        #expect(duplicateRecordIssues.contains(where: { $0.code == .duplicateRevisionID && $0.recordID == baseRecords[0].recordID }))
        let duplicateRecordInspection = BackupCodec.inspect(duplicateRecordData)
        #expect(duplicateRecordInspection.isValid == false)
        #expect(duplicateRecordInspection.preview?.hasCorruption == true)
        #expect(duplicateRecordInspection.issues.contains(where: { $0.code == .duplicateRecordID }))
        #expect(duplicateRecordInspection.issues.contains(where: { $0.code == .duplicateRevisionID }))

        // 10.2 不同 recordID、相同 revisionID：仍拒绝（同一 revision 不能有两个物理记录）。
        var sameRevision = baseRecords[0]
        sameRevision.recordID = BID.u("duplicate.recordID")
        let duplicateRevisionEnvelope = try BackupFixture.envelope(records: baseRecords + [sameRevision])
        let duplicateRevisionData = try BackupCodec.encode(duplicateRevisionEnvelope, validate: false)
        let duplicateRevisionError = captureBackupError { _ = try BackupCodec.decodeAndVerify(duplicateRevisionData) }
        let duplicateRevisionIssues = validationIssues(duplicateRevisionError)
        #expect(duplicateRevisionIssues.contains(where: { $0.code == .duplicateRevisionID }))
        #expect(duplicateRevisionIssues.contains(where: { $0.code == .duplicateRecordID }) == false)
        #expect(captureBackupError { _ = try BackupCodec.encode(try BackupFixture.envelope(records: baseRecords + [sameRevision])) } != nil,
                "encode 默认 validate=true 也必须拒绝重复 revision")

        // 10.3 同 logicalID 的合法 revision 链（live v2 覆盖 v1）：允许，并按 updatedAt 取最新。
        let tripRecord = try #require(baseRecords.first(where: { $0.entityType == .tag && $0.logicalID == BID.tagTrip }))
        let updatedTrip = Tag(id: BID.tagTrip, name: "旅行（新）", colorHex: "#5856D6", sortOrder: 0)
        let tripV2 = try BackupFixture.record(
            "tag.trip.r2",
            type: .tag,
            logicalID: BID.tagTrip,
            payload: updatedTrip,
            parentRevisionID: tripRecord.revisionID,
            createdAt: BackupFixture.day(13),
            updatedAt: BackupFixture.day(13)
        )
        let chainEnvelope = try BackupFixture.envelope(records: baseRecords + [tripV2])
        let chainData = try BackupCodec.encode(chainEnvelope)
        let chainVerified = try BackupCodec.decodeAndVerify(chainData)
        #expect(chainVerified.warnings.isEmpty)
        #expect(chainVerified.preview.hasCorruption == false)
        #expect(chainVerified.preview.effectiveTagCount == 1)
        #expect(chainVerified.preview.recordCountsByEntityType["tag"] == 4)
        #expect(chainVerified.payloads.tags.count == 4)
        #expect(chainVerified.effectiveTransactions.count == 9)
        let effectiveTrip = try #require(chainVerified.payloads.effectiveTransactions.isEmpty ? nil : chainVerified.payloads.tags)
        _ = effectiveTrip

        // 实际有效标签通过投影验证（投影需要 dataset/settings 记录，故用恢复计划的完整记录集）：
        // 新名称生效（旧 v1 被 v2 取代）。
        let chainPlan = try chainVerified.makeRestorePlan(
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: BID.restoredDataset,
            now: BackupFixture.day(40)
        )
        let chainProjection = LedgerProjectionEngine.build(records: chainPlan.records, now: BackupFixture.day(41))
        let tags = chainProjection.tags.filter { $0.id == BID.tagTrip }
        #expect(tags.count == 1)
        #expect(tags.first?.name == "旅行（新）")
        #expect(tags.contains(where: { $0.id == BID.tagRetired }) == false)
    }

    // MARK: 11. revision 链错误与待解析

    @Test("Backup revision 父节点错误、成环被拒绝；缺失父 revision 仅警告并保持待解析")
    func testRevisionChainErrorsAndPendingRevisions() throws {
        let baseRecords = universe.records

        // 11.1 父 revision 指向另一 logicalID 的记录 → 错误。
        let otherTagID = BID.u("tag.other")
        let tripRecord = try #require(baseRecords.first(where: { $0.entityType == .tag && $0.logicalID == BID.tagTrip }))
        let otherTag = Tag(id: otherTagID, name: "另一标签")
        let crossParent = try BackupFixture.record(
            "tag.other.r1",
            type: .tag,
            logicalID: otherTagID,
            payload: otherTag,
            parentRevisionID: tripRecord.revisionID,
            createdAt: BackupFixture.day(13)
        )
        let crossEnvelope = try BackupFixture.envelope(records: baseRecords + [crossParent])
        let crossData = try BackupCodec.encode(crossEnvelope, validate: false)
        let crossError = captureBackupError { _ = try BackupCodec.decodeAndVerify(crossData) }
        #expect(validationIssues(crossError).contains(where: {
            $0.code == .invalidRevisionChain && $0.logicalID == otherTagID && $0.message.contains("另一逻辑记录")
        }))

        // 11.2 成环（交易 revision 互指）：错误，且投影视为待解析（两个 revision 均不进入有效交易）。
        let incomeRecord = try #require(baseRecords.first(where: { $0.entityType == .transaction && $0.logicalID == BID.txIncome }))
        let incomeAggregate = try RecordPayloadCodec.decode(TransactionAggregate.self, from: incomeRecord.payloadData)
        let cycleRevA = BID.u("rev.tx.cycle.a")
        let cycleRevB = BID.u("rev.tx.cycle.b")
        let cycleRecordA = try BackupFixture.record(
            "tx.cycle.a",
            type: .transaction,
            logicalID: BID.txIncome,
            payload: incomeAggregate,
            revisionID: cycleRevA,
            parentRevisionID: cycleRevB,
            createdAt: BackupFixture.day(24),
            updatedAt: BackupFixture.day(24)
        )
        let cycleRecordB = try BackupFixture.record(
            "tx.cycle.b",
            type: .transaction,
            logicalID: BID.txIncome,
            payload: incomeAggregate,
            revisionID: cycleRevB,
            parentRevisionID: cycleRevA,
            createdAt: BackupFixture.day(24),
            updatedAt: BackupFixture.day(24)
        )
        let cycleRecords = baseRecords.filter { !($0.entityType == .transaction && $0.logicalID == BID.txIncome) }
            + [cycleRecordA, cycleRecordB]
        let cycleEnvelope = try BackupFixture.envelope(records: cycleRecords)
        let cycleData = try BackupCodec.encode(cycleEnvelope, validate: false)
        let cycleError = captureBackupError { _ = try BackupCodec.decodeAndVerify(cycleData) }
        let cycleIssues = validationIssues(cycleError)
        #expect(cycleIssues.contains(where: { $0.code == .invalidRevisionChain && $0.message.contains("成环") }))
        #expect(cycleIssues.contains(where: { $0.code == .invalidRevisionChain && $0.logicalID == BID.txIncome && $0.recordID == cycleRevA }))
        #expect(cycleIssues.contains(where: { $0.code == .invalidRevisionChain && $0.logicalID == BID.txIncome && $0.recordID == cycleRevB }))
        let cycleInspection = BackupCodec.inspect(cycleData)
        #expect(cycleInspection.isValid == false)
        #expect(cycleInspection.preview?.hasCorruption == true)
        #expect(cycleInspection.preview?.pendingRevisionCount == 2)
        #expect(cycleInspection.preview?.effectiveTransactionCount == 8)
        #expect(cycleInspection.preview?.invalidTransactionCount == 0)

        // 11.3 缺失父 revision：仅警告，交易保持待解析、不进入有效交易。
        var pendingIncome = try #require(baseRecords.first(where: { $0.entityType == .transaction && $0.logicalID == BID.txIncome }))
        pendingIncome.parentRevisionID = BID.u("missing.parent.revision")
        var recordsWithMissingParent = baseRecords
        recordsWithMissingParent.removeAll { $0.recordID == pendingIncome.recordID }
        recordsWithMissingParent.append(pendingIncome)
        let pendingEnvelope = try BackupFixture.envelope(records: recordsWithMissingParent)
        let pendingData = try BackupCodec.encode(pendingEnvelope) // warning 不阻止 encode
        let pendingVerified = try BackupCodec.decodeAndVerify(pendingData)
        #expect(pendingVerified.warnings.contains(where: { $0.code == .missingParentRevision && $0.logicalID == BID.txIncome }))
        #expect(pendingVerified.warnings.allSatisfy { $0.severity == .warning })
        #expect(pendingVerified.preview.hasCorruption == false)
        #expect(pendingVerified.preview.effectiveTransactionCount == 8)
        #expect(pendingVerified.preview.pendingRevisionCount == 1)
        #expect(pendingVerified.preview.invalidTransactionCount == 0)
        #expect(pendingVerified.payloads.transactions.count == 11)
        #expect(pendingVerified.effectiveTransactions.contains(where: { $0.logicalID == BID.txIncome }) == false)
        #expect(pendingVerified.effectiveTransactions.contains(where: { $0.logicalID == BID.txExpense }) == true)

        // 投影同样把该分支列为待解析（与 lead 的引擎语义一致）。
        let pendingPlan = try pendingVerified.makeRestorePlan(
            currentDatasetID: BID.dataset,
            currentGeneration: 3,
            deviceID: BackupFixture.restoreDeviceID,
            newDatasetID: BID.restoredDataset,
            now: BackupFixture.day(40)
        )
        let projection = LedgerProjectionEngine.build(records: pendingPlan.records, now: BackupFixture.day(41))
        #expect(projection.pendingRevisions.count == 1)
        #expect(projection.pendingRevisions.first?.logicalID == BID.txIncome)
        #expect(projection.transactions.count == 8)
        #expect(projection.transactionWinners[BID.txIncome] == nil)
    }

    // MARK: 12. 未知 / 保留实体、payloadVersion

    @Test("Backup 未知实体类型、records 内 dataset/settings、未来 payloadVersion 被拒绝并反映在预览")
    func testUnknownReservedAndUnsupportedPayloadRecordsRejected() throws {
        let data = try BackupFixture.encoded()

        // 12.1 未知实体类型（实体类型 raw 保留在预览中）。
        let unknownData = try BackupFixture.mutateRecord(data, logicalID: BID.syncConflict, entityType: "syncConflict") { record in
            record["entityType"] = "futureEntityType"
        }
        let unknownSealed = try BackupFixture.reseal(unknownData)
        let unknownError = captureBackupError { _ = try BackupCodec.decodeAndVerify(unknownSealed) }
        let unknownIssues = validationIssues(unknownError)
        #expect(unknownIssues.contains(where: { $0.code == .unknownEntityType && $0.entityType == "futureEntityType" }))
        #expect(unknownIssues.contains(where: { $0.code == .unknownEntityType && $0.logicalID == BID.syncConflict }))
        let unknownInspection = BackupCodec.inspect(unknownSealed)
        #expect(unknownInspection.isValid == false)
        #expect(unknownInspection.preview?.hasUnknownEntityTypes == true)
        #expect(unknownInspection.preview?.hasCorruption == true)
        #expect(unknownInspection.preview?.unknownEntityTypes == ["futureEntityType"])
        #expect(unknownInspection.preview?.unknownRecordCount == 1)
        #expect(unknownInspection.preview?.recordCountsByEntityType["futureEntityType"] == 1)
        #expect(unknownInspection.preview?.effectiveSyncConflictCount == 0)

        // 12.2 records 中放 dataset/settings（应位于封套顶层）→ 拒绝。
        let reservedData = try BackupFixture.mutateRecord(data, logicalID: universe.accountTypes[0].id, entityType: "accountType") { record in
            record["entityType"] = "dataset"
        }
        let reservedSealed = try BackupFixture.reseal(reservedData)
        let reservedError = captureBackupError { _ = try BackupCodec.decodeAndVerify(reservedSealed) }
        #expect(validationIssues(reservedError).contains(where: { $0.code == .reservedEntityType && $0.entityType == "dataset" }))
        #expect(validationIssues(reservedError).contains(where: { $0.code == .reservedEntityType && $0.message.contains("dataset/settings") }))

        // 12.3 未来 payloadVersion（record 级）。
        let futurePayloadData = try BackupFixture.mutateRecord(data, logicalID: BID.notification, entityType: "notificationRecord") { record in
            record["payloadVersion"] = NSNumber(value: 2)
        }
        let futurePayloadSealed = try BackupFixture.reseal(futurePayloadData)
        let futurePayloadError = captureBackupError { _ = try BackupCodec.decodeAndVerify(futurePayloadSealed) }
        #expect(validationIssues(futurePayloadError).contains(where: {
            $0.code == .unsupportedPayloadVersion && $0.logicalID == BID.notification && $0.message.contains("前向 payload")
        }))
        #expect(BackupCodec.inspect(futurePayloadSealed).preview?.hasCorruption == true)

        // 12.4 交易 payload 内 payloadVersion 与记录不一致（记录 1 / payload 2）。
        let mismatchVersionData = try BackupFixture.mutatePayload(data, logicalID: BID.txIncome) { payload in
            payload["payloadVersion"] = NSNumber(value: 2)
        }
        let mismatchVersionSealed = try BackupFixture.reseal(mismatchVersionData)
        let mismatchVersionError = captureBackupError { _ = try BackupCodec.decodeAndVerify(mismatchVersionSealed) }
        #expect(validationIssues(mismatchVersionError).contains(where: {
            $0.code == .unsupportedPayloadVersion && $0.logicalID == BID.txIncome && $0.message.contains("payloadVersion")
        }))
    }

    // MARK: 13. payload 损坏 / 身份不一致 / 非交易记录身份

    @Test("Backup payload 损坏、payload 身份不一致、dataset/generation 与 recordID 不一致被拒绝")
    func testInvalidPayloadAndIdentityTamperingRejected() throws {
        let data = try BackupFixture.encoded()

        // 13.1 payloadData 不是合法 JSON → invalidPayload；投影丢弃该记录；其他记录仍可预览。
        let corruptData = try BackupFixture.mutateRecord(data, logicalID: BID.syncConflict, entityType: "syncConflict") { record in
            record["payloadData"] = "{ this is not a json payload"
        }
        let corruptSealed = try BackupFixture.reseal(corruptData)
        let corruptError = captureBackupError { _ = try BackupCodec.decodeAndVerify(corruptSealed) }
        #expect(validationIssues(corruptError).contains(where: {
            $0.code == .invalidPayload && $0.logicalID == BID.syncConflict && $0.message.contains("无法解码")
        }))
        let corruptInspection = BackupCodec.inspect(corruptSealed)
        #expect(corruptInspection.isValid == false)
        #expect(corruptInspection.preview?.hasCorruption == true)
        #expect(corruptInspection.preview?.effectiveSyncConflictCount == 0)
        #expect(corruptInspection.preview?.recordCountsByEntityType["syncConflict"] == 1)
        #expect(corruptInspection.preview?.effectiveTransactionCount == 9)

        // 13.2 template payload.id 与 record.logicalID 不一致 → identityMismatch；不进入有效模板。
        let identityData = try BackupFixture.mutatePayload(data, logicalID: BID.template, entityType: "template") { payload in
            payload["id"] = UUID().uuidString
        }
        let identitySealed = try BackupFixture.reseal(identityData)
        let identityError = captureBackupError { _ = try BackupCodec.decodeAndVerify(identitySealed) }
        #expect(validationIssues(identityError).contains(where: {
            $0.code == .identityMismatch && $0.logicalID == BID.template && $0.message.contains("payload 的 id")
        }))
        let identityInspection = BackupCodec.inspect(identitySealed)
        #expect(identityInspection.preview?.effectiveTemplateCount == 0)
        #expect(identityInspection.preview?.effectiveTransactionCount == 9)
        #expect(identityInspection.preview?.effectiveAccountCount == 4)

        // 13.3 交易 payload.logicalID 与 record.logicalID 不一致 → identityMismatch（投影也会忽略该 revision）。
        let txIdentityData = try BackupFixture.mutatePayload(data, logicalID: BID.txIncome) { payload in
            payload["logicalID"] = UUID().uuidString
        }
        let txIdentitySealed = try BackupFixture.reseal(txIdentityData)
        let txIdentityError = captureBackupError { _ = try BackupCodec.decodeAndVerify(txIdentitySealed) }
        #expect(validationIssues(txIdentityError).contains(where: {
            $0.code == .identityMismatch && $0.logicalID == BID.txIncome && $0.message.contains("交易 payload 的 logicalID")
        }))

        // 13.4 record.datasetID 与封套不一致 → identityMismatch；该记录被投影丢弃。
        let datasetMismatchData = try BackupFixture.mutateRecord(data, logicalID: BID.tagTrip, entityType: "tag") { record in
            record["datasetID"] = UUID().uuidString
        }
        let datasetMismatchSealed = try BackupFixture.reseal(datasetMismatchData)
        let datasetMismatchError = captureBackupError { _ = try BackupCodec.decodeAndVerify(datasetMismatchSealed) }
        let datasetMismatchIssues = validationIssues(datasetMismatchError)
        #expect(datasetMismatchIssues.contains(where: {
            $0.code == .identityMismatch && $0.logicalID == BID.tagTrip && $0.message.contains("datasetID")
        }))
        #expect(datasetMismatchIssues.contains(where: { $0.code == .invalidTransaction && $0.logicalID == BID.txExpense }),
                "tag 被排除后引用它的支出应被审计为无效")
        #expect(BackupCodec.inspect(datasetMismatchSealed).preview?.effectiveTagCount == 0)

        // 13.5 record.generation 与封套不一致 → identityMismatch。
        let generationMismatchData = try BackupFixture.mutateRecord(data, logicalID: BID.template, entityType: "template") { record in
            record["generation"] = NSNumber(value: 4)
        }
        let generationMismatchSealed = try BackupFixture.reseal(generationMismatchData)
        let generationMismatchError = captureBackupError { _ = try BackupCodec.decodeAndVerify(generationMismatchSealed) }
        #expect(validationIssues(generationMismatchError).contains(where: {
            $0.code == .identityMismatch && $0.logicalID == BID.template && $0.message.contains("generation")
        }))

        // 13.6 交易 recordID != revisionID → identityMismatch（不可变 revision 语义）。
        let recordIDMismatchData = try BackupFixture.mutateRecord(data, logicalID: BID.txIncome, entityType: "transaction") { record in
            record["recordID"] = UUID().uuidString
        }
        let recordIDMismatchSealed = try BackupFixture.reseal(recordIDMismatchData)
        let recordIDMismatchError = captureBackupError { _ = try BackupCodec.decodeAndVerify(recordIDMismatchSealed) }
        #expect(validationIssues(recordIDMismatchError).contains(where: {
            $0.code == .identityMismatch && $0.logicalID == BID.txIncome && $0.message.contains("recordID 必须等于 revisionID")
        }))
    }

    // MARK: 14. 交易领域篡改（摘要重算后仍被拒）

    @Test("Backup 交易领域校验：拆分/手续费/退款/分账/结算/校准/角色/RID 篡改均被拒绝")
    func testTransactionDomainTamperingIsRejectedBeyondChecksum() throws {
        let data = try BackupFixture.encoded()

        struct Scenario {
            let name: String
            let logicalID: UUID
            let expectedCode: BackupValidationCode
            let messageContains: String
            let expectsInvalidTransaction: Bool
            let mutation: (inout [String: Any]) throws -> Void
        }

        func postingIndex(accountID: UUID, in payload: [String: Any]) throws -> Int {
            let postings = payload["postings"] as? [[String: Any]] ?? []
            guard let index = postings.firstIndex(where: {
                (($0["accountID"] as? String).flatMap(UUID.init(uuidString:))) == accountID
            }) else {
                throw FixtureError(message: "找不到账户 \(accountID.uuidString) 的 posting")
            }
            return index
        }

        let scenarios: [Scenario] = [
            Scenario(
                name: "expense-拆分类别合计不符",
                logicalID: BID.txExpense,
                expectedCode: .invalidTransaction,
                messageContains: "分类分配合计",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var allocations = payload["allocations"] as? [[String: Any]] ?? []
                    allocations[0]["signedAmountMinor"] = NSNumber(value: 5_000)
                    payload["allocations"] = allocations
                }
            ),
            Scenario(
                name: "expense-同一账户重复posting",
                logicalID: BID.txExpense,
                expectedCode: .invalidPosting,
                messageContains: "同一账户",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var postings = payload["postings"] as? [[String: Any]] ?? []
                    var duplicate = postings[0]
                    duplicate["id"] = UUID().uuidString
                    postings.append(duplicate)
                    payload["postings"] = postings
                }
            ),
            Scenario(
                name: "income-分配币种不一致",
                logicalID: BID.txIncome,
                expectedCode: .invalidTransaction,
                messageContains: "币种",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var allocations = payload["allocations"] as? [[String: Any]] ?? []
                    allocations[0]["currencyCode"] = "USD"
                    payload["allocations"] = allocations
                }
            ),
            Scenario(
                name: "income-分配方向错误",
                logicalID: BID.txIncome,
                expectedCode: .invalidTransaction,
                messageContains: "方向",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var allocations = payload["allocations"] as? [[String: Any]] ?? []
                    allocations[0]["direction"] = "expense"
                    payload["allocations"] = allocations
                }
            ),
            Scenario(
                name: "transfer-手续费并入付款账户金额被改",
                logicalID: BID.txTransfer,
                expectedCode: .invalidTransaction,
                messageContains: "转账账户变动",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var postings = payload["postings"] as? [[String: Any]] ?? []
                    guard let index = postings.firstIndex(where: { (($0["accountID"] as? String).flatMap(UUID.init(uuidString:))) == BID.cnyAccount }) else {
                        throw FixtureError(message: "找不到 CNY posting")
                    }
                    postings[index]["signedAmountMinor"] = NSNumber(value: -50_000)
                    payload["postings"] = postings
                }
            ),
            Scenario(
                name: "transfer-手续费分配被删",
                logicalID: BID.txTransfer,
                expectedCode: .invalidTransaction,
                messageContains: "手续费",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    payload["allocations"] = []
                }
            ),
            Scenario(
                name: "refund-累计超过原分类可退金额",
                logicalID: BID.txRefund,
                expectedCode: .invalidTransaction,
                messageContains: "退款",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var details = payload["refundDetails"] as? [String: Any] ?? [:]
                    var lines = details["lines"] as? [[String: Any]] ?? []
                    lines[0]["amountMinor"] = NSNumber(value: 7_000)
                    details["lines"] = lines
                    payload["refundDetails"] = details
                    var allocations = payload["allocations"] as? [[String: Any]] ?? []
                    allocations[0]["signedAmountMinor"] = NSNumber(value: -7_000)
                    payload["allocations"] = allocations
                    var postings = payload["postings"] as? [[String: Any]] ?? []
                    postings[0]["signedAmountMinor"] = NSNumber(value: 7_000)
                    payload["postings"] = postings
                }
            ),
            Scenario(
                name: "refund-发生时间早于原交易",
                logicalID: BID.txRefund,
                expectedCode: .invalidRefund,
                messageContains: "早于原交易",
                expectsInvalidTransaction: false,
                mutation: { payload in
                    payload["occurredAt"] = NSNumber(value: milliseconds(BackupFixture.day(0)))
                }
            ),
            Scenario(
                name: "refund-退款明细分类快照被改",
                logicalID: BID.txRefund,
                expectedCode: .invalidRefund,
                messageContains: "退款明细的 categoryID",
                expectsInvalidTransaction: false,
                mutation: { payload in
                    var details = payload["refundDetails"] as? [String: Any] ?? [:]
                    var lines = details["lines"] as? [[String: Any]] ?? []
                    lines[0]["categoryID"] = BID.dailyCategory.uuidString
                    details["lines"] = lines
                    payload["refundDetails"] = details
                }
            ),
            Scenario(
                name: "sharedExpense-参与人份额合计不等于总额-本人",
                logicalID: BID.txSharedIPaid,
                expectedCode: .invalidTransaction,
                messageContains: "分账总额",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var details = payload["sharedExpenseDetails"] as? [String: Any] ?? [:]
                    var participants = details["participants"] as? [[String: Any]] ?? []
                    participants[0]["allocatedMinor"] = NSNumber(value: 11_000)
                    details["participants"] = participants
                    payload["sharedExpenseDetails"] = details
                }
            ),
            Scenario(
                name: "settlement-累计超过参与人未结金额",
                logicalID: BID.txSettlementReceive,
                expectedCode: .invalidTransaction,
                messageContains: "结算累计",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var details = payload["settlementDetails"] as? [String: Any] ?? [:]
                    details["amountMinor"] = NSNumber(value: 13_000)
                    payload["settlementDetails"] = details
                    var postings = payload["postings"] as? [[String: Any]] ?? []
                    for index in postings.indices {
                        let current = (postings[index]["signedAmountMinor"] as? NSNumber)?.int64Value ?? 0
                        postings[index]["signedAmountMinor"] = NSNumber(value: current > 0 ? 13_000 : -13_000)
                    }
                    payload["postings"] = postings
                }
            ),
            Scenario(
                name: "settlement-counterpartyID 与详情不一致",
                logicalID: BID.txSettlementReceive,
                expectedCode: .invalidSettlement,
                messageContains: "counterpartyID",
                expectsInvalidTransaction: false,
                mutation: { payload in
                    payload["counterpartyID"] = UUID().uuidString
                }
            ),
            Scenario(
                name: "adjustment-实际/账面/差额不相等",
                logicalID: BID.txAdjustment,
                expectedCode: .invalidTransaction,
                messageContains: "差额",
                expectsInvalidTransaction: true,
                mutation: { payload in
                    var details = payload["adjustmentDetails"] as? [String: Any] ?? [:]
                    let current = (details["differenceMinor"] as? NSNumber)?.int64Value ?? 0
                    details["differenceMinor"] = NSNumber(value: current + 1)
                    payload["adjustmentDetails"] = details
                }
            ),
            Scenario(
                name: "expense-重复 tagID",
                logicalID: BID.txExpense,
                expectedCode: .invalidTransaction,
                messageContains: "重复标签",
                expectsInvalidTransaction: false,
                mutation: { payload in
                    var tagIDs = payload["tagIDs"] as? [String] ?? []
                    if let first = tagIDs.first { tagIDs.append(first) }
                    payload["tagIDs"] = tagIDs
                }
            ),
            Scenario(
                name: "expense-非转账使用 fee role",
                logicalID: BID.txExpense,
                expectedCode: .invalidPosting,
                messageContains: "fee",
                expectsInvalidTransaction: false,
                mutation: { payload in
                    var postings = payload["postings"] as? [[String: Any]] ?? []
                    postings[0]["role"] = "fee"
                    payload["postings"] = postings
                }
            ),
            Scenario(
                name: "expense-重复 posting id",
                logicalID: BID.txExpense,
                expectedCode: .invalidPosting,
                messageContains: "posting",
                expectsInvalidTransaction: false,
                mutation: { payload in
                    var postings = payload["postings"] as? [[String: Any]] ?? []
                    guard let duplicateID = postings.first?["id"] else { return }
                    postings.append(["id": duplicateID, "accountID": postings[0]["accountID"] as Any, "currencyCode": postings[0]["currencyCode"] as Any, "signedAmountMinor": NSNumber(value: 1), "role": "account"])
                    payload["postings"] = postings
                }
            )
        ]

        for scenario in scenarios {
            let mutated = try BackupFixture.mutatePayload(data, logicalID: scenario.logicalID, scenario.mutation)
            let sealed = try BackupFixture.reseal(mutated)

            let error = captureBackupError { _ = try BackupCodec.decodeAndVerify(sealed) }
            let issues = validationIssues(error)
            #expect(error != nil, "\(scenario.name): 应被拒绝")
            #expect(issues.contains(where: {
                $0.severity == .error && $0.logicalID == scenario.logicalID
                    && $0.code == scenario.expectedCode && $0.message.contains(scenario.messageContains)
            }), "\(scenario.name): 期望 \(scenario.expectedCode.rawValue) 含“\(scenario.messageContains)”，实际：\(issues.map { "\($0.code.rawValue):\($0.message)" })")

            let inspection = BackupCodec.inspect(sealed)
            #expect(inspection.isValid == false, "\(scenario.name): inspect 应无效")
            #expect(inspection.preview?.hasCorruption == true, "\(scenario.name): 应标记损坏")
            if scenario.expectsInvalidTransaction {
                #expect((inspection.preview?.invalidTransactionCount ?? 0) >= 1, "\(scenario.name): 应计入无效交易")
                #expect((inspection.preview?.effectiveTransactionCount ?? 99) <= 8, "\(scenario.name): 无效交易不计入有效交易")
            }
        }
        _ = postingIndex // 保留辅助函数以避免未使用告警（供后续场景扩展）
    }

    // MARK: 15. 引用完整性

    @Test("Backup 引用完整性：缺少标签/账户/分类/账户类型被拒；分类层级与储蓄币种错误被拒")
    func testReferenceIntegrityValidation() throws {
        let baseRecords = universe.records

        // 15.1 删除被 txExpense 引用的 trip 标签 → 该交易无效（引用缺失）。
        let withoutTag = baseRecords.filter { !($0.entityType == .tag && $0.logicalID == BID.tagTrip) }
        let withoutTagEnvelope = try BackupFixture.envelope(records: withoutTag)
        let withoutTagData = try BackupCodec.encode(withoutTagEnvelope, validate: false)
        let withoutTagError = captureBackupError { _ = try BackupCodec.decodeAndVerify(withoutTagData) }
        #expect(validationIssues(withoutTagError).contains(where: {
            $0.code == .invalidTransaction && $0.logicalID == BID.txExpense && $0.message.contains("引用的标签不存在")
        }))
        let withoutTagInspection = BackupCodec.inspect(withoutTagData)
        // txExpense 引用缺失标签而无效；依赖它的退款一并无效（7 有效 / 2 无效）。
        #expect(withoutTagInspection.preview?.effectiveTransactionCount == 7)
        #expect(withoutTagInspection.preview?.invalidTransactionCount == 2)
        #expect(withoutTagInspection.preview?.effectiveTagCount == 0)

        // 15.2 删除 AUD 账户 → 转账无效。
        let withoutAud = baseRecords.filter { !($0.entityType == .account && $0.logicalID == BID.audAccount) }
        let withoutAudData = try BackupCodec.encode(try BackupFixture.envelope(records: withoutAud), validate: false)
        let withoutAudError = captureBackupError { _ = try BackupCodec.decodeAndVerify(withoutAudData) }
        #expect(validationIssues(withoutAudError).contains(where: {
            $0.code == .invalidTransaction && $0.logicalID == BID.txTransfer && $0.message.contains("转账源或目标账户不存在")
        }))
        #expect(BackupCodec.inspect(withoutAudData).preview?.effectiveTransactionCount == 8)

        // 15.3 预算计划引用不存在的分类 → unresolvedReference。
        let data = try BackupFixture.encoded()
        let budgetData = try BackupFixture.reseal(try BackupFixture.mutatePayload(data, logicalID: BID.budgetPlan, entityType: "budgetPlan") { payload in
            payload["categoryID"] = UUID().uuidString
        })
        let budgetError = captureBackupError { _ = try BackupCodec.decodeAndVerify(budgetData) }
        #expect(validationIssues(budgetError).contains(where: {
            $0.code == .unresolvedReference && $0.logicalID == BID.budgetPlan && $0.message.contains("引用的分类")
        }))
        #expect(BackupCodec.inspect(budgetData).preview?.hasCorruption == true)

        // 15.4 分类超过两级：expense.food 的父分类设为它的子分类 expense.food.lunch。
        let lunchID = DeterministicID.uuid("category.expense.food.lunch")
        let hierarchyData = try BackupFixture.reseal(try BackupFixture.mutatePayload(data, logicalID: BID.foodCategory, entityType: "category") { payload in
            payload["parentID"] = lunchID.uuidString
        })
        let hierarchyError = captureBackupError { _ = try BackupCodec.decodeAndVerify(hierarchyData) }
        #expect(validationIssues(hierarchyError).contains(where: {
            $0.code == .invalidEntity && $0.logicalID == BID.foodCategory && $0.message.contains("最多两级")
        }))

        // 15.5 账户引用不存在的账户类型 → unresolvedReference。
        let accountTypeData = try BackupFixture.reseal(try BackupFixture.mutatePayload(data, logicalID: BID.cnyAccount, entityType: "account") { payload in
            payload["typeID"] = UUID().uuidString
        })
        let accountTypeError = captureBackupError { _ = try BackupCodec.decodeAndVerify(accountTypeData) }
        #expect(validationIssues(accountTypeError).contains(where: {
            $0.code == .unresolvedReference && $0.logicalID == BID.cnyAccount && $0.message.contains("引用的账户类型")
        }))
        // 交易引用完整，因此账户类型的字段错误不会让交易无效（但备份整体被拒）。
        #expect(BackupCodec.inspect(accountTypeData).preview?.invalidTransactionCount == 0)
        #expect(BackupCodec.inspect(accountTypeData).preview?.hasCorruption == true)

        // 15.6 储蓄分配与目标币种不一致 → invalidSavings。
        let savingsData = try BackupFixture.reseal(try BackupFixture.mutatePayload(data, logicalID: BID.savingsGoal, entityType: "savingsGoal") { payload in
            payload["currencyCode"] = "USD"
        })
        let savingsError = captureBackupError { _ = try BackupCodec.decodeAndVerify(savingsData) }
        #expect(validationIssues(savingsError).contains(where: {
            $0.code == .invalidSavings && $0.logicalID == BID.savingsAllocation && $0.message.contains("同币种")
        }))

        // 15.7 同步冲突 selectedRevisionID 不在候选内：仅警告（存储层在冲突消失时会记录新 winner），不拒绝备份。
        let conflictData = try BackupFixture.reseal(try BackupFixture.mutatePayload(data, logicalID: BID.syncConflict, entityType: "syncConflict") { payload in
            payload["selectedRevisionID"] = UUID().uuidString
        })
        let conflictVerified = try BackupCodec.decodeAndVerify(conflictData)
        #expect(conflictVerified.warnings.contains(where: {
            $0.code == .invalidEntity && $0.logicalID == BID.syncConflict && $0.message.contains("selectedRevisionID")
        }))
        #expect(conflictVerified.preview.hasCorruption == false)
        #expect(conflictVerified.preview.effectiveSyncConflictCount == 1)
    }

    // MARK: 16. 预览与当前 vs 备份对比

    @Test("Backup 预览计数与“当前 vs 备份”对比 helper")
    func testPreviewCountsAndComparisonHelper() throws {
        let data = try BackupFixture.encoded()
        let verified = try BackupCodec.decodeAndVerify(data)
        let preview = verified.preview

        #expect(preview.datasetID == BID.dataset)
        #expect(preview.generation == 3)
        #expect(preview.parentGeneration == 2)
        #expect(preview.createdAt == BackupFixture.day(30))
        #expect(preview.appVersion == BackupFixture.appVersionString)
        #expect(preview.schemaVersion == 1)
        #expect(preview.settings == universe.settings)
        #expect(preview.transactionRevisionCount == 11)
        #expect(preview.totalRecordCount == universe.records.count)
        #expect(preview.effectiveTransactionCount == 9)
        #expect(preview.effectiveEntityCounts["transaction"] == 9)
        #expect(preview.effectiveEntityCounts["account"] == 4)
        #expect(preview.effectiveEntityCounts["budgetPlan"] == 1)
        #expect(preview.effectiveEntityCounts["savingsGoal"] == 1)
        #expect(preview.effectiveEntityCounts["tag"] == 1)

        // 当前侧由调用方注入（例如来自活动投影）。
        let current = BackupCountSnapshot(
            effectiveTransactionCount: 5,
            effectiveAccountCount: 2,
            effectiveBudgetPlanCount: 0,
            effectiveSavingsGoalCount: 1,
            effectiveRecordCount: 10,
            totalRecordCount: 12,
            tombstoneRecordCount: 1
        )
        let comparison = verified.comparison(withCurrent: current)
        #expect(comparison.backup == preview.countSnapshot)
        #expect(comparison.current == current)
        #expect(comparison.transactionDelta == 4)
        #expect(comparison.accountDelta == 2)
        #expect(comparison.budgetPlanDelta == 1)
        #expect(comparison.savingsGoalDelta == 0)
        #expect(comparison.recordDelta == preview.effectiveRecordCount - 10)
        #expect(comparison.totalRecordDelta == universe.records.count - 12)
        #expect(comparison.tombstoneDelta == 2 - 1)
        #expect(comparison.isBackupEmpty == false)
        #expect(comparison.backupHasNoEffectiveRecords == false)
        #expect(comparison.summary.contains("备份：有效交易 9 笔、账户 4 个、预算 1 个、储蓄目标 1 个、删除标记 2 条"))
        #expect(comparison.summary.contains("当前：有效交易 5 笔、账户 2 个、预算 0 个、储蓄目标 1 个、删除标记 1 条"))
        #expect(comparison.summary.contains("+4"))
        #expect(comparison.summary.contains("完整替换") == false)
        #expect(comparison.summary.contains("整批替换"))

        // BackupCodec 便捷入口与 CountSnapshot 直传。
        #expect(BackupCodec.comparison(backup: verified, current: current) == comparison)
        #expect(BackupCodec.comparison(backup: preview, current: current) == comparison)
        #expect(BackupCodec.comparison(backup: preview.countSnapshot, current: current) == comparison)
        #expect(BackupCodec.comparison(backup: preview.countSnapshot, current: current).backup == preview.countSnapshot)
        #expect(comparison.backup.effectiveRecordCount == preview.effectiveRecordCount)
        #expect(comparison.backup.effectiveTransactionCount == preview.effectiveTransactionCount)

        // 空备份 vs 非空当前：负 delta 与空备份提示。
        let emptyVerified = try BackupCodec.decodeAndVerify(try BackupCodec.encode(try BackupFixture.envelope(records: [])))
        let emptyComparison = BackupCodec.comparison(backup: emptyVerified, current: current)
        #expect(emptyComparison.backup == BackupCountSnapshot())
        #expect(emptyComparison.transactionDelta == -5)
        #expect(emptyComparison.accountDelta == -2)
        #expect(emptyComparison.isBackupEmpty)
        #expect(emptyComparison.summary.contains("备份为空"))

        // 仅 tombstone 备份：有记录但无有效实体。
        let onlyTombstones = universe.records.filter { $0.deletedAt != nil }
        let onlyTombstonesData = try BackupCodec.encode(try BackupFixture.envelope(records: onlyTombstones))
        let tombstonePreview = try BackupCodec.decodeAndVerify(onlyTombstonesData).preview
        #expect(tombstonePreview.isEmpty == false)
        #expect(tombstonePreview.hasNoEffectiveRecords)
        #expect(tombstonePreview.tombstoneRecordCount == 2)
        #expect(tombstonePreview.effectiveRecordCount == 0)
        let tombstoneComparison = BackupCodec.comparison(backup: tombstonePreview, current: current)
        #expect(tombstoneComparison.backupHasNoEffectiveRecords)
        #expect(tombstoneComparison.isBackupEmpty == false)
    }

    // MARK: 17. 设置 / 数据集 / 恢复目标校验

    @Test("Backup 设置与数据集字段校验；警告不阻止恢复；恢复目标非法参数被拒绝")
    func testSettingsDatasetAndTargetValidation() throws {
        let verified = try BackupCodec.decodeAndVerify(try BackupFixture.encoded())

        func expectInvalidSettings(_ name: String, _ settings: LedgerSettings) throws {
            let envelope = try BackupFixture.envelope(settings: settings)
            let data = try BackupCodec.encode(envelope, validate: false)
            let error = captureBackupError { _ = try BackupCodec.decodeAndVerify(data) }
            let issues = validationIssues(error)
            #expect(issues.contains(where: { $0.code == .invalidSettings && $0.severity == .error }), "\(name): \(issues.map(\.message))")
            let inspection = BackupCodec.inspect(data)
            #expect(inspection.isValid == false, "\(name)")
            #expect(inspection.preview?.hasCorruption == true, "\(name)")
            // 默认 encode(validate: true) 必须直接拒绝写盘/输出。
            let writeError = captureBackupError { _ = try BackupCodec.encode(try BackupFixture.envelope(settings: settings)) }
            #expect(validationIssues(writeError).contains(where: { $0.code == .invalidSettings }), "\(name): encode 默认应校验")
        }

        var settings = universe.settings
        settings.reportingTimeZoneID = "Mars/Olympus"
        try expectInvalidSettings("坏时区", settings)

        settings = universe.settings
        settings.defaultCurrencyCode = "cny"
        try expectInvalidSettings("小写币种", settings)

        settings = universe.settings
        settings.defaultCurrencyCode = "XYZ"
        try expectInvalidSettings("未知币种", settings)

        settings = universe.settings
        settings.firstWeekday = 9
        try expectInvalidSettings("每周起始日", settings)

        settings = universe.settings
        settings.backupRetentionCount = 0
        try expectInvalidSettings("保留数量", settings)

        settings = universe.settings
        settings.notificationPreferences.dailyReminderHour = 25
        try expectInvalidSettings("提醒小时", settings)

        settings = universe.settings
        settings.widgetCurrencyCode = "ZZZ"
        try expectInvalidSettings("Widget 币种", settings)

        // 数据集 generation 无效。
        let badGenerationDataset = LedgerDataset(
            id: BID.dataset,
            generation: 0,
            status: .active,
            createdAt: BackupFixture.day(0),
            parentGeneration: nil,
            parentDatasetID: nil
        )
        let badGenerationData = try BackupCodec.encode(try BackupFixture.envelope(dataset: badGenerationDataset), validate: false)
        let badGenerationError = captureBackupError { _ = try BackupCodec.decodeAndVerify(badGenerationData) }
        #expect(validationIssues(badGenerationError).contains(where: { $0.code == .invalidDataset && $0.message.contains("generation 必须 ≥ 1") }))
        let badGenerationInspection = BackupCodec.inspect(badGenerationData)
        #expect(badGenerationInspection.isValid == false)
        #expect(badGenerationInspection.preview?.hasCorruption == true)

        // parentGeneration 必须小于 generation。
        let badParentDataset = LedgerDataset(
            id: BID.dataset,
            generation: 3,
            status: .active,
            createdAt: BackupFixture.day(0),
            parentGeneration: 3,
            parentDatasetID: BID.parentDataset
        )
        let badParentData = try BackupCodec.encode(try BackupFixture.envelope(dataset: badParentDataset), validate: false)
        let badParentError = captureBackupError { _ = try BackupCodec.decodeAndVerify(badParentData) }
        #expect(validationIssues(badParentError).contains(where: { $0.code == .invalidDataset && $0.message.contains("parentGeneration") }))

        // 警告级：dataset 状态为 superseded / 只提供一半血缘 —— 仍可 encode 与恢复，但带 warning、不算损坏。
        let supersededDataset = LedgerDataset(
            id: BID.dataset,
            generation: 3,
            status: .superseded,
            createdAt: BackupFixture.day(0),
            parentGeneration: 2,
            parentDatasetID: BID.parentDataset
        )
        let supersededVerified = try BackupCodec.decodeAndVerify(try BackupCodec.encode(try BackupFixture.envelope(dataset: supersededDataset)))
        #expect(supersededVerified.warnings.contains(where: { $0.code == .invalidDataset && $0.message.contains("superseded") }))
        #expect(supersededVerified.preview.hasCorruption == false)
        #expect(supersededVerified.preview.effectiveTransactionCount == 9)

        let partialParentDataset = LedgerDataset(
            id: BID.dataset,
            generation: 3,
            status: .active,
            createdAt: BackupFixture.day(0),
            parentGeneration: 2,
            parentDatasetID: nil
        )
        let partialVerified = try BackupCodec.decodeAndVerify(try BackupCodec.encode(try BackupFixture.envelope(dataset: partialParentDataset)))
        #expect(partialVerified.warnings.contains(where: { $0.code == .invalidDataset && $0.message.contains("血缘信息不完整") }))
        #expect(partialVerified.preview.hasCorruption == false)

        // 恢复目标参数校验。
        let now = BackupFixture.day(40)
        let invalidTargets: [(String, BackupRestoreTarget)] = [
            ("同一 datasetID", BackupRestoreTarget(currentDatasetID: BID.dataset, currentGeneration: 3, deviceID: "dev", newDatasetID: BID.dataset, now: now)),
            ("空 deviceID", BackupRestoreTarget(currentDatasetID: BID.dataset, currentGeneration: 3, deviceID: "   ", newDatasetID: BID.restoredDataset, now: now)),
            ("generation 为 0", BackupRestoreTarget(currentDatasetID: BID.dataset, currentGeneration: 0, deviceID: "dev", newDatasetID: BID.restoredDataset, now: now)),
            ("generation 溢出", BackupRestoreTarget(currentDatasetID: BID.dataset, currentGeneration: Int64.max, deviceID: "dev", newDatasetID: BID.restoredDataset, now: now))
        ]
        for (name, target) in invalidTargets {
            let error = captureBackupError { _ = try verified.makeRestorePlan(target) }
            if case .invalidRestoreTarget? = error {
                #expect(error?.errorDescription?.contains("恢复目标") == true, "\(name)")
            } else {
                Issue.record("\(name): 期望 invalidRestoreTarget，实际 \(String(describing: error))")
            }
            let emptyError = captureBackupError {
                _ = try BackupCodec.makeEmptyGenerationPlan(settings: universe.settings, target: target)
            }
            if case .invalidRestoreTarget? = emptyError { } else {
                Issue.record("\(name): makeEmptyGenerationPlan 也应拒绝，实际 \(String(describing: emptyError))")
            }
        }
    }

    // MARK: 18. BackupStoredRecord ↔ StoredRecord 无损转换

    @Test("Backup BackupStoredRecord 与 StoredRecord 无损往返；非 UTF-8 与未知实体类型报中文错误")
    func testBackupStoredRecordLosslessConversion() throws {
        let stored = try #require(universe.records.first(where: { $0.entityType == .transaction && $0.logicalID == BID.txExpense }))
        let wire = try BackupStoredRecord(stored)
        #expect(wire.recordID == stored.recordID)
        #expect(wire.logicalID == stored.logicalID)
        #expect(wire.entityTypeRaw == "transaction")
        #expect(wire.entityType == .transaction)
        #expect(wire.datasetID == stored.datasetID)
        #expect(wire.generation == stored.generation)
        #expect(wire.revisionID == stored.revisionID)
        #expect(wire.parentRevisionID == stored.parentRevisionID)
        #expect(wire.deviceID == stored.deviceID)
        #expect(wire.createdAt == stored.createdAt)
        #expect(wire.updatedAt == stored.updatedAt)
        #expect(wire.deletedAt == stored.deletedAt)
        #expect(wire.payloadVersion == stored.payloadVersion)
        #expect(wire.payloadData == String(decoding: stored.payloadData, as: UTF8.self))
        #expect(wire.payloadDataBytes == stored.payloadData)
        #expect(wire.isTombstone == false)
        #expect(try wire.toStoredRecord() == stored)
        #expect(try stored.toBackupStoredRecord() == wire)

        // 含中文/emoji/引号/换行的 payload 文本：UTF-8 Data ↔ String 无损。
        let tricky = "{\"note\":\"备注😀 / 斜杠 \\\"引号\\\"\\n第二行\",\"amount\":123}"
        let trickyRecord = try BackupFixture.record(
            "tricky",
            type: .template,
            logicalID: BID.template,
            payload: TransactionTemplate(
                id: BID.template,
                name: "模板😀",
                defaultDraft: TransactionDraft(kind: .expense, note: tricky),
                createdAt: BackupFixture.day(0),
                updatedAt: BackupFixture.day(0)
            )
        )
        let trickyWire = try BackupStoredRecord(trickyRecord)
        #expect(trickyWire.payloadData.contains("备注😀"))
        #expect(try trickyWire.toStoredRecord() == trickyRecord)
        #expect(try trickyWire.toStoredRecord().payloadData == trickyRecord.payloadData)

        // 非严格 UTF-8 payload → 中文错误（不替换、不修复）。
        let invalidUTF8 = StoredRecord(
            recordID: BID.u("invalid.utf8"),
            logicalID: BID.u("invalid.utf8"),
            entityType: .notificationRecord,
            datasetID: BID.dataset,
            generation: 3,
            revisionID: BID.u("invalid.utf8"),
            deviceID: "dev",
            createdAt: BackupFixture.day(0),
            updatedAt: BackupFixture.day(0),
            payloadVersion: 1,
            payloadData: Data([0xFF, 0xFE, 0xFD])
        )
        let conversionError = captureBackupError { _ = try BackupStoredRecord(invalidUTF8) }
        if case .invalidRecordPayload(let recordID, let detail)? = conversionError {
            #expect(recordID == invalidUTF8.recordID)
            #expect(detail.contains("UTF-8"))
        } else {
            Issue.record("非 UTF-8 payload 应抛 invalidRecordPayload，实际 \(String(describing: conversionError))")
        }
        #expect(conversionError?.errorDescription?.contains("UTF-8") == true)

        // 未知实体类型不能映射回 StoredRecord。
        let unknownWire = BackupStoredRecord(
            recordID: BID.u("unknown.wire"),
            logicalID: BID.u("unknown.wire"),
            entityTypeRaw: "futureEntityType",
            datasetID: BID.dataset,
            generation: 3,
            revisionID: BID.u("unknown.wire"),
            deviceID: "dev",
            createdAt: BackupFixture.day(0),
            updatedAt: BackupFixture.day(0),
            payloadVersion: 1,
            payloadData: "{}"
        )
        #expect(unknownWire.entityType == nil)
        let unknownError = captureBackupError { _ = try unknownWire.toStoredRecord() }
        #expect(unknownError == .unknownEntityType("futureEntityType"))
        #expect(unknownError?.errorDescription?.contains("未知实体类型") == true)

        // 封套 JSON 的 wire key 为 `entityType`（与 StoredRecord 对齐），不是 `entityTypeRaw`。
        let data = try BackupFixture.encoded()
        let root = try BackupFixture.jsonObject(data)
        let records = try #require(root["records"] as? [[String: Any]])
        #expect(records[0]["entityType"] as? String == universe.records[0].entityType.rawValue)
        #expect(records[0]["entityTypeRaw"] == nil)
        #expect(records[0]["payloadData"] is String)
        // payloadData 保持为可读 JSON 文本，不是 base64。
        let payloadText = try #require(records[0]["payloadData"] as? String)
        #expect(payloadText.hasPrefix("{"))
        #expect(payloadText.contains("\"name\""))
    }

    // MARK: 19. encode 默认校验、inspect 不抛错

    @Test("Backup encode 默认拒绝非法封套；inspect 永不抛错并给出中文问题/损坏标记")
    func testEncodeValidatesByDefaultAndInspectNeverThrows() throws {
        let data = try BackupFixture.encoded()
        let verified = try BackupCodec.decodeAndVerify(data)

        // 有效封套：inspect 与 decodeAndVerify 一致。
        let inspection = BackupCodec.inspect(data)
        #expect(inspection.isValid)
        #expect(inspection.hasCorruption == false)
        #expect(inspection.issues.isEmpty)
        #expect(inspection.preview == verified.preview)
        #expect(inspection.errorCount == 0)

        // 构造非法封套（重复 recordID）：encode(validate: false) 可落盘用于测试；默认 encode 拒绝。
        let duplicateEnvelope = try BackupFixture.envelope(records: universe.records + [universe.records[0]])
        let defaultError = captureBackupError { _ = try BackupCodec.encode(duplicateEnvelope) }
        #expect(validationIssues(defaultError).contains(where: { $0.code == .duplicateRecordID }))
        #expect(defaultError?.errorDescription?.contains("校验未通过") == true)

        let unchecked = try BackupCodec.encode(duplicateEnvelope, validate: false)
        // 未校验落盘的非法备份：decode 只验封套级（checksum 合法），decodeAndVerify 才拒绝。
        let envelopeOnly = try BackupCodec.decode(unchecked)
        #expect(envelopeOnly.checksum == duplicateEnvelope.checksum)
        #expect(captureBackupError { _ = try BackupCodec.decodeAndVerify(unchecked) } != nil)

        // inspect 不抛错：返回 issues + 可读预览（有错误但结构可读）。
        let badInspection = BackupCodec.inspect(unchecked)
        #expect(badInspection.isValid == false)
        #expect(badInspection.hasCorruption == true)
        #expect(badInspection.preview != nil)
        #expect(badInspection.errors.contains(where: { $0.code == .duplicateRecordID }))
        #expect(badInspection.preview?.hasCorruption == true)
        #expect(badInspection.preview?.errorCount == badInspection.errorCount)

        // 直接 validate 已解码封套（含摘要篡改）：报告 checksumMismatch 与 hasCorruption。
        var checksumTampered = verified.envelope
        checksumTampered.checksum = String(repeating: "0", count: 64)
        let tamperedReport = BackupValidator.validate(checksumTampered)
        #expect(tamperedReport.isValid == false)
        #expect(tamperedReport.errors.contains(where: { $0.code == .checksumMismatch }))
        #expect(tamperedReport.preview.hasCorruption == true)
        #expect(tamperedReport.preview.effectiveTransactionCount == 9)
        #expect(tamperedReport.payloads.effectiveTransactions.count == 9)

        // 完全不同类型的输入：inspect 返回中文错误而不是抛出/崩溃。
        let binary = Data([0x00, 0xFF, 0x10, 0x80, 0x7F])
        let binaryInspection = BackupCodec.inspect(binary)
        #expect(binaryInspection.preview == nil)
        #expect(binaryInspection.isValid == false)
        #expect(binaryInspection.errors.count == 1)
        #expect(binaryInspection.errors[0].code == .invalidEnvelope)
        #expect(binaryInspection.errors[0].message.contains("备份"))

        // 调用方取消恢复/校验失败不应修改任何数据：这里用“原字节保持不变 + 不返回 VerifiedBackup”验证纯函数语义。
        let original = try BackupFixture.encoded()
        _ = captureBackupError { _ = try BackupCodec.decodeAndVerify(Data("corrupted".utf8)) }
        #expect(try BackupFixture.encoded() == original)
        #expect(try BackupCodec.decodeAndVerify(original).checksum == verified.checksum)
    }

    // MARK: 20. 毫秒时间编码

    @Test("Backup 毫秒时间编码：decode→encode checksum 可复算，原始 JSON 日期为毫秒数字")
    func testMillisecondDateRoundTripAndStableChecksum() throws {
        let base = BackupFixture.day(1)
        let created = Date(timeIntervalSince1970: base.timeIntervalSince1970 + 0.1237)
        let updated = Date(timeIntervalSince1970: base.timeIntervalSince1970 + 2.9876)
        let tag = Tag(id: BID.tagTrip, name: "毫秒标签", colorHex: "#5856D6", sortOrder: 0)
        let record = try BackupFixture.record(
            "tag.ms",
            type: .tag,
            logicalID: BID.tagTrip,
            payload: tag,
            createdAt: created,
            updatedAt: updated
        )
        let envelopeCreatedAt = Date(timeIntervalSince1970: BackupFixture.day(30).timeIntervalSince1970 + 0.5555)
        let envelope = try BackupFixture.envelope(records: [record], createdAt: envelopeCreatedAt)
        let data = try BackupCodec.encode(envelope)
        let verified = try BackupCodec.decodeAndVerify(data)

        #expect(verified.preview.effectiveTagCount == 1)
        #expect(verified.warnings.isEmpty)
        // 毫秒精度（亚毫秒部分被保留为小数毫秒）在 roundtrip 后不漂移超过 1 微秒。
        #expect(abs(verified.storedRecords[0].createdAt.timeIntervalSince(created)) < 0.000_001)
        #expect(abs(verified.storedRecords[0].updatedAt.timeIntervalSince(updated)) < 0.000_001)
        #expect(abs(verified.envelope.createdAt.timeIntervalSince(envelopeCreatedAt)) < 0.000_001)

        // decode → encode 字节与 checksum 完全稳定可复算。
        let reencoded = try BackupCodec.encode(verified.envelope, validate: false)
        #expect(reencoded == data)
        #expect(verified.checksum == envelope.checksum)
        #expect(try BackupCodec.computeChecksum(for: verified.envelope) == verified.checksum)

        // 原始 JSON 中日期是毫秒数字（不是 ISO 字符串）。
        let root = try BackupFixture.jsonObject(data)
        #expect(root["createdAt"] is NSNumber)
        #expect(root["datasetID"] is String)
        let records = try #require(root["records"] as? [[String: Any]])
        #expect(records[0]["createdAt"] is NSNumber)
        #expect(records[0]["updatedAt"] is NSNumber)
        let createdMs = try #require((records[0]["createdAt"] as? NSNumber)?.doubleValue)
        #expect(abs(createdMs - created.timeIntervalSince1970 * 1000) < 0.001)
        let updatedMs = try #require((records[0]["updatedAt"] as? NSNumber)?.doubleValue)
        #expect(abs(updatedMs - updated.timeIntervalSince1970 * 1000) < 0.001)
    }

    // MARK: 21. 从存储层全部记录生成备份

    @Test("Backup 从存储层全部记录生成：选出活动 dataset、剥离 dataset/settings、忽略旧代、稳定排序")
    func testMakeEnvelopeFromStoreRecordsSelectsActiveDataset() throws {
        let u = universe
        let now = BackupFixture.day(30)
        // 按 lead 的 LedgerStore 约定生成当前 dataset/settings 记录（recordID == logicalID）。
        let datasetRecord = try BackupRestorePlanner.makeDatasetRecord(dataset: u.dataset, deviceID: "store-device", now: BackupFixture.day(0))
        let settingsRecord = try BackupRestorePlanner.makeSettingsRecord(
            settings: u.settings,
            datasetID: u.dataset.id,
            generation: u.dataset.generation,
            deviceID: "store-device",
            now: BackupFixture.day(0)
        )

        // 旧 generation：dataset 记录 + 与当前账户同 logicalID 的旧代账户（updatedAt 更晚，也不得覆盖/混入）。
        let oldDataset = LedgerDataset(
            id: BID.parentDataset,
            generation: 2,
            status: .superseded,
            createdAt: BackupFixture.day(-5),
            parentGeneration: 1,
            parentDatasetID: BID.u("dataset.root")
        )
        let oldDatasetRecord = try BackupRestorePlanner.makeDatasetRecord(dataset: oldDataset, deviceID: "store-device", now: BackupFixture.day(-5))
        let oldAccount = Account(
            id: BID.cnyAccount,
            name: "旧代现金",
            typeID: DeterministicID.uuid("accountType.cash"),
            currencyCode: "CNY",
            openingDate: BackupFixture.day(0)
        )
        let oldAccountRecord = StoredRecord(
            recordID: BID.cnyAccount,
            logicalID: BID.cnyAccount,
            entityType: .account,
            datasetID: oldDataset.id,
            generation: 2,
            revisionID: BID.u("old.cny.rev"),
            deviceID: "old-device",
            createdAt: BackupFixture.day(0),
            updatedAt: BackupFixture.day(50),
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(oldAccount)
        )
        let allRecords = [datasetRecord, settingsRecord, oldDatasetRecord, oldAccountRecord] + u.records

        let envelope = try BackupCodec.makeEnvelope(
            fromStoredRecords: allRecords,
            appVersion: BackupFixture.appVersionString,
            createdAt: now
        )
        #expect(envelope.datasetID == u.dataset.id)
        #expect(envelope.generation == 3)
        #expect(envelope.dataset == BackupDatasetInfo(dataset: u.dataset))
        #expect(envelope.settings == u.settings)
        #expect(envelope.records.count == u.records.count)
        #expect(envelope.records.contains(where: { $0.entityTypeRaw == "dataset" || $0.entityTypeRaw == "settings" }) == false)
        #expect(envelope.records.contains(where: { $0.deviceID == "old-device" }) == false)
        #expect(envelope.records.contains(where: { $0.datasetID != u.dataset.id || $0.generation != 3 }) == false)

        // 业务记录按 (entityType, logicalID, revisionID) 确定性排序。
        let sortKeys = envelope.records.map { [$0.entityTypeRaw, $0.logicalID.uuidString, $0.revisionID.uuidString] }
        #expect(sortKeys == sortKeys.sorted { $0.lexicographicallyPrecedes($1) })

        // 生成的备份可完整恢复；与显式传入 dataset/settings 的编码路径字节一致。
        let data = try BackupCodec.encode(envelope)
        let verified = try BackupCodec.decodeAndVerify(data)
        #expect(verified.preview.effectiveTransactionCount == 9)
        #expect(verified.preview.effectiveAccountCount == 4)
        #expect(verified.preview.tombstoneRecordCount == 2)
        #expect(verified.preview.hasCorruption == false)
        #expect(verified.warnings.isEmpty)
        let fromRecordsData = try BackupCodec.encode(
            fromStoredRecords: allRecords,
            appVersion: BackupFixture.appVersionString,
            createdAt: now
        )
        #expect(fromRecordsData == data)

        // 没有 dataset 记录 → 中文错误，不产生备份。
        let noDatasetError = captureBackupError {
            _ = try BackupCodec.makeEnvelope(fromStoredRecords: u.records, appVersion: "x", createdAt: now)
        }
        #expect(noDatasetError == .missingDataset)
        #expect(noDatasetError?.errorDescription?.contains("活动数据集") == true)
    }
}
