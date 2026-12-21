import Foundation
import Testing
@testable import LedgerCore

// MARK: - Fixtures

@MainActor
private func seedAccount(
    in world: M1World,
    id: UUID = UUID(),
    name: String,
    currency: String = "CNY",
    initial: Int64,
    opening: Date? = nil,
    typeName: String = "现金"
) async throws -> Account {
    let account = Account(
        id: id,
        name: name,
        typeID: try world.typeID(named: typeName),
        currencyCode: currency,
        initialBalanceMinor: initial,
        openingDate: world.calendar.startOfDay(opening ?? world.date(2026, 1, 1, 0, 0)),
        icon: "banknote.fill",
        colorHex: "#007AFF",
        sortOrder: 0
    )
    return try await world.store.addAccount(account)
}

@MainActor
private func csvLookup(_ store: LedgerStore) -> LedgerCSVLookup {
    LedgerCSVLookup(
        accounts: store.accounts,
        categories: store.categories,
        tags: store.tags,
        counterparties: store.counterparties
    )
}

private func refundDraft(
    original: TransactionAggregate,
    account: Account,
    amount: Int64,
    at date: Date
) -> TransactionDraft {
    TransactionDraft(
        kind: .refund,
        occurredAt: date,
        amountMinor: amount,
        accountID: account.id,
        refundOriginalTransactionID: original.logicalID,
        refundLines: [
            RefundLineDraft(
                originalAllocationID: original.allocations.first(where: { $0.signedAmountMinor > 0 })?.id,
                amountMinor: amount
            )
        ]
    )
}

private func genericMapping(
    dateColumn: String = "日期",
    accountColumn: String = "账户",
    currencyColumn: String = "币种",
    amountColumn: String = "金额",
    typeColumn: String? = nil,
    categoryColumn: String? = "分类",
    tagsColumn: String? = nil,
    noteColumn: String? = "备注",
    merchantColumn: String? = "商家",
    externalIDColumn: String? = "外部ID",
    positive: GenericCSVDirection? = .income,
    negative: GenericCSVDirection? = .expense
) -> GenericCSVMapping {
    GenericCSVMapping(
        dateColumn: dateColumn,
        accountColumn: accountColumn,
        currencyColumn: currencyColumn,
        amountColumn: amountColumn,
        typeColumn: typeColumn,
        categoryColumn: categoryColumn,
        tagsColumn: tagsColumn,
        noteColumn: noteColumn,
        merchantColumn: merchantColumn,
        externalIDColumn: externalIDColumn,
        positiveDirection: positive,
        negativeDirection: negative
    )
}

private enum ImportExpectationError: Error { case wrongCase(String) }

@MainActor
private func expectDecisionRequired(
    _ body: () async throws -> LedgerImportOutcome,
    expectedRows: [Int]
) async throws {
    do {
        _ = try await body()
        Issue.record("expected LedgerImportError.decisionRequired for rows \(expectedRows)")
    } catch let error as LedgerImportError {
        guard case .decisionRequired(let rows, _) = error else {
            Issue.record("expected decisionRequired, got \(error)")
            return
        }
        #expect(rows == expectedRows)
    }
}

// MARK: - Ledger CSV 导入

@Suite("ImportExportStoreTests")
struct ImportExportStoreTests {
    @Test("Import Ledger CSV roundtrip: preview → commit → balances/relations; duplicate re-import skipped; same requestID replay is idempotent")
    @MainActor
    func ledgerCSVRoundTripImportAndReimport() async throws {
        let source = try await makeM1World()
        let cash = try await source.addAccount(name: "现金", initial: 100_000)
        let bank = try await source.addAccount(name: "银行卡", initial: 50_000)
        let tag = try await source.store.addTag(Tag(name: "旅行"))
        let merchant = try await source.store.addCounterparty(Counterparty(name: "星巴克"))

        let original = try await source.addExpense(
            account: cash,
            amount: 3_000,
            category: "餐饮",
            at: source.date(2026, 6, 1, 9),
            note: "早餐, \"豆浆\"\n第二行",
            tagIDs: [tag.id],
            counterpartyID: merchant.id
        )
        let refund = try await source.store.createTransaction(
            refundDraft(original: original, account: cash, amount: 1_000, at: source.date(2026, 6, 2, 10)),
            requestID: UUID()
        )
        _ = try await source.transfer(from: cash, to: bank, amount: 2_000, at: source.date(2026, 6, 3, 11))
        _ = try await source.addIncome(account: bank, amount: 5_000, category: "工资", at: source.date(2026, 6, 4, 12))

        let sourceTransactions = source.store.transactions
        #expect(sourceTransactions.count == 4)
        let sourceBalances = source.store.currentBalances()
        let csv = try LedgerCSVExporter.export(transactions: sourceTransactions, lookup: csvLookup(source.store))
        let sourceLogicalIDs = Set(sourceTransactions.map(\.logicalID))

        // 目标账本：同一账户 ID / 标签 ID / 商家 ID（Ledger CSV 不自动创建实体，需已存在）。
        let target = try await makeM1World()
        let targetCash = try await seedAccount(in: target, id: cash.id, name: "现金", initial: 100_000,
                                               opening: source.date(2026, 1, 1, 0, 0))
        _ = try await seedAccount(in: target, id: bank.id, name: "银行卡", initial: 50_000,
                                  opening: source.date(2026, 1, 1, 0, 0))
        _ = try await target.store.addTag(Tag(id: tag.id, name: "旅行"))
        _ = try await target.store.addCounterparty(Counterparty(id: merchant.id, name: "星巴克"))
        let attemptsBeforePreview = await target.repository.commitAttempts()

        // 预览：不落账、不提交。
        let preview = target.store.prepareImport(data: csv, fileName: "ledger-export.csv")
        #expect(preview.format == .ledgerCSV(schemaVersion: 1))
        #expect(preview.fileFingerprint == LedgerStore.importFingerprint(csv))
        #expect(preview.rows.count == 4)
        #expect(preview.rows.allSatisfy { $0.status == .valid })
        #expect(preview.rows.allSatisfy { $0.duplicate == .new })
        #expect(preview.errorCount == 0)
        #expect(preview.conflictCount == 0)
        #expect(preview.duplicateCount == 0)
        #expect(preview.validCount == 4)
        #expect(preview.requiresDecisionRowNumbers.isEmpty)
        #expect(preview.pendingMerchantNames.isEmpty)
        #expect(preview.fileIssues.isEmpty)
        #expect(preview.summaryText.contains("有效 4"))
        #expect(target.store.transactions.isEmpty)
        let previewAttempts = await target.repository.commitAttempts()
        #expect(previewAttempts == attemptsBeforePreview, "预览不得写入账本")
        for row in preview.rows {
            #expect(row.summary != nil)
            #expect(row.transaction != nil)
        }

        // 提交。
        let requestID = UUID()
        let outcome = try await target.store.commitImport(preview: preview, requestID: requestID)
        #expect(!outcome.isReplay)
        let batchID = try #require(outcome.batchID)
        #expect(outcome.importedLogicalIDs.count == 4)
        #expect(Set(outcome.importedLogicalIDs) == sourceLogicalIDs)
        #expect(outcome.counts.totalRows == 4)
        #expect(outcome.counts.valid == 4)
        #expect(outcome.counts.imported == 4)
        #expect(outcome.counts.conflicts == 0)
        #expect(outcome.counts.errors == 0)
        #expect(outcome.counts.duplicates == 0)
        #expect(outcome.counts.skipped == 0)
        #expect(outcome.errorRowNumbers.isEmpty)
        #expect(outcome.conflictRowNumbers.isEmpty)
        #expect(outcome.skippedRowNumbers.isEmpty)
        let commitAttemptsAfterImport = await target.repository.commitAttempts()
        #expect(commitAttemptsAfterImport == attemptsBeforePreview + 1, "商家之外的全部交易 + ImportBatch 应一次原子提交")

        // 余额/关系/字段与来源账本一致。
        #expect(target.store.currentBalances() == sourceBalances)
        #expect(target.store.currentBalance(for: targetCash.id) == 96_000)
        #expect(Set(target.store.transactions.map(\.logicalID)) == sourceLogicalIDs)
        let importedOriginal = try #require(target.store.projection.transactionWinners[original.logicalID])
        #expect(importedOriginal.note == "早餐, \"豆浆\"\n第二行")
        #expect(importedOriginal.tagIDs == [tag.id])
        #expect(importedOriginal.counterpartyID == merchant.id)
        #expect(importedOriginal.importBatchID == batchID)
        let importedRefund = try #require(target.store.projection.transactionWinners[refund.logicalID])
        #expect(importedRefund.refundDetails?.originalTransactionID == original.logicalID)
        #expect(importedRefund.importBatchID == batchID)
        #expect(target.store.projection.transactionWinners.values.allSatisfy { $0.importBatchID == batchID })
        // 交易原始 source / idempotencyKey 等 payload 字段必须保持不变，重复导入的内容比较才能判定一致。
        #expect(importedOriginal.source == .manual)
        #expect(importedOriginal.idempotencyKey == original.idempotencyKey)

        // ImportBatch 持久化（不是云业务记录之外的东西，而是可查询的 importBatch 实体）。
        let batches = target.store.projection.importBatches
        #expect(batches.count == 1)
        let batch = try #require(batches.first)
        #expect(batch.id == batchID)
        #expect(batch.fileFingerprint == LedgerStore.importFingerprint(csv))
        #expect(batch.sourceName == "ledger-export.csv")
        #expect(batch.format == "ledger-csv")
        #expect(batch.mappingSummary == "Ledger CSV schema_version=1")
        #expect(batch.counts == outcome.counts)
        #expect(batch.status == .completed)

        // 同一文件再次导入：全部按重复跳过，不新增交易/批次。
        let preview2 = target.store.prepareImport(data: csv, fileName: "ledger-export.csv")
        #expect(preview2.rows.count == 4)
        #expect(preview2.rows.allSatisfy { $0.status == .duplicate })
        #expect(preview2.rows.allSatisfy { $0.duplicate?.isDuplicate == true })
        #expect(preview2.duplicateCount == 4)
        #expect(preview2.requiresDecisionRowNumbers.isEmpty)
        let outcome2 = try await target.store.commitImport(preview: preview2, requestID: UUID())
        #expect(outcome2.batchID == nil)
        #expect(outcome2.importedLogicalIDs.isEmpty)
        #expect(outcome2.counts.imported == 0)
        #expect(outcome2.counts.duplicates == 4)
        #expect(outcome2.counts.skipped == 4)
        #expect(outcome2.skippedRowNumbers.count == 4)
        #expect(target.store.transactions.count == 4)
        #expect(target.store.projection.importBatches.count == 1)
        #expect(target.store.currentBalances() == sourceBalances)

        // 同一 requestID 重试（原预览此时已“过期”）：必须重放既有批次结果，不能再写。
        let attemptsBeforeReplay = await target.repository.commitAttempts()
        let replay = try await target.store.commitImport(preview: preview, requestID: requestID)
        #expect(replay.isReplay)
        #expect(replay.batchID == batchID)
        #expect(Set(replay.importedLogicalIDs) == sourceLogicalIDs)
        #expect(replay.counts.imported == 4)
        #expect(target.store.transactions.count == 4)
        #expect(target.store.projection.importBatches.count == 1)
        let replayAttempts = await target.repository.commitAttempts()
        #expect(replayAttempts == attemptsBeforeReplay, "幂等重放不得再写入")

        // 同一 requestID 用于不同文件 → 明确冲突，不能静默返回旧结果。
        let otherCSV = try LedgerCSVExporter.export(transactions: [source.store.projection.transactionWinners[original.logicalID]!], lookup: csvLookup(source.store))
        let otherPreview = target.store.prepareImport(data: otherCSV, fileName: "other.csv")
        do {
            _ = try await target.store.commitImport(preview: otherPreview, requestID: requestID)
            Issue.record("reusing a requestID with different import data must fail")
        } catch let error as LedgerImportError {
            if case .requestConflict = error {} else { Issue.record("expected requestConflict, got \(error)") }
        }
    }

    // MARK: Conflict decisions

    @Test("Import conflict requires explicit decision: keepExisting vs import as new logicalID; valid rows in the same file still import once")
    @MainActor
    func conflictRequiresExplicitDecision() async throws {
        let cashID = UUID()
        let source = try await makeM1World()
        let sourceCash = try await seedAccount(in: source, id: cashID, name: "现金", initial: 100_000)
        let txA = try await source.addExpense(account: sourceCash, amount: 1_000, category: "餐饮",
                                              at: source.date(2026, 6, 1, 9), note: "咖啡")
        let txB = try await source.addExpense(account: sourceCash, amount: 2_000, category: "餐饮",
                                              at: source.date(2026, 6, 2, 12), note: "午餐")
        let data1 = try LedgerCSVExporter.export(transactions: [txA, txB], lookup: csvLookup(source.store))

        let target = try await makeM1World()
        let targetCash = try await seedAccount(in: target, id: cashID, name: "现金", initial: 100_000)
        let preview1 = target.store.prepareImport(data: data1, fileName: "ledger.csv")
        #expect(preview1.validCount == 2)
        let import1 = try await target.store.commitImport(preview: preview1, requestID: UUID())
        #expect(import1.counts.imported == 2)
        #expect(target.store.transactions.count == 2)

        // 用户修改了 txA（同 logicalID、内容不同）；txB 保持不变。
        var editedDraft = try target.expenseDraft(account: targetCash, amount: 1_500, category: "餐饮",
                                                  at: target.date(2026, 6, 1, 9), note: "咖啡(改)")
        editedDraft.source = .manual
        _ = try await target.store.updateTransaction(id: txA.logicalID, draft: editedDraft, requestID: UUID())
        #expect(target.store.projection.transactionWinners[txA.logicalID]?.postings.first?.signedAmountMinor == -1_500)

        // 源账本新增第三笔（不同日期/金额/分类 → 不会与现有相似），重新导出三行。
        let txC = try await source.addExpense(account: sourceCash, amount: 700, category: "交通",
                                              at: source.date(2026, 6, 3, 10), note: "地铁")
        let data2 = try LedgerCSVExporter.export(transactions: [txA, txB, txC], lookup: csvLookup(source.store))
        let preview2 = target.store.prepareImport(data: data2, fileName: "ledger-v2.csv")
        #expect(preview2.rows.count == 3)
        let conflictRow = try #require(preview2.rows.first(where: { $0.logicalID == txA.logicalID }))
        let duplicateRow = try #require(preview2.rows.first(where: { $0.logicalID == txB.logicalID }))
        let validRow = try #require(preview2.rows.first(where: { $0.logicalID == txC.logicalID }))
        #expect(conflictRow.status == .conflict)
        #expect(conflictRow.duplicate?.isConflict == true)
        #expect(conflictRow.requiresDecision)
        #expect(conflictRow.canImportAsNew)
        #expect(conflictRow.issues.contains { $0.severity == .conflict })
        #expect(duplicateRow.status == .duplicate)
        #expect(duplicateRow.requiresDecision == false)
        #expect(validRow.status == .valid)
        #expect(validRow.similarCandidateIDs.isEmpty)
        #expect(validRow.requiresDecision == false)
        #expect(preview2.requiresDecisionRowNumbers == [conflictRow.rowNumber])
        #expect(preview2.conflictCount == 1)
        #expect(preview2.duplicateCount == 1)
        #expect(preview2.validCount == 1)
        #expect(preview2.recommendedDecisions[conflictRow.rowNumber] == .keepExisting)
        #expect(preview2.recommendedDecisions[validRow.rowNumber] == .importNew())

        // 未显式决策冲突行 → 整批不写入。
        let attemptsBefore = await target.repository.commitAttempts()
        try await expectDecisionRequired({
            try await target.store.commitImport(preview: preview2, requestID: UUID())
        }, expectedRows: [conflictRow.rowNumber])
        let attemptsAfterRejectedDecision = await target.repository.commitAttempts()
        #expect(attemptsAfterRejectedDecision == attemptsBefore)
        #expect(target.store.transactions.count == 2)
        #expect(target.store.projection.importBatches.count == 1)

        // 显式 keepExisting：冲突行保留旧值，valid 行照常导入，重复行跳过；批次计数如实报告。
        let outcomeKeep = try await target.store.commitImport(
            preview: preview2,
            decisions: [conflictRow.rowNumber: .keepExisting],
            requestID: UUID()
        )
        #expect(outcomeKeep.importedLogicalIDs == [txC.logicalID])
        #expect(outcomeKeep.importedRowNumbers == [validRow.rowNumber])
        #expect(outcomeKeep.skippedRowNumbers.sorted() == [duplicateRow.rowNumber, conflictRow.rowNumber].sorted())
        #expect(outcomeKeep.conflictRowNumbers == [conflictRow.rowNumber])
        #expect(outcomeKeep.counts.valid == 1)
        #expect(outcomeKeep.counts.conflicts == 1)
        #expect(outcomeKeep.counts.duplicates == 1)
        #expect(outcomeKeep.counts.imported == 1)
        #expect(outcomeKeep.counts.skipped == 2)
        #expect(outcomeKeep.counts.errors == 0)
        let batchKeepID = try #require(outcomeKeep.batchID)
        #expect(target.store.projection.transactionWinners[txA.logicalID]?.postings.first?.signedAmountMinor == -1_500)
        #expect(target.store.projection.transactionWinners[txA.logicalID]?.importBatchID == import1.batchID)
        #expect(target.store.projection.transactionWinners[txC.logicalID]?.importBatchID == batchKeepID)
        #expect(target.store.transactions.count == 3)
        let batchKeep = try #require(target.store.projection.importBatches.first(where: { $0.id == batchKeepID }))
        #expect(batchKeep.counts == outcomeKeep.counts)

        // 新的预览：txA 仍冲突，txB / txC 重复。把冲突行显式作为新交易导入（新 logicalID，不覆盖旧交易）。
        let preview3 = target.store.prepareImport(data: data2, fileName: "ledger-v2.csv")
        let conflictRow3 = try #require(preview3.rows.first(where: { $0.logicalID == txA.logicalID }))
        #expect(conflictRow3.status == .conflict)
        #expect(preview3.rows.filter { $0.logicalID == txB.logicalID }.first?.status == .duplicate)
        #expect(preview3.rows.filter { $0.logicalID == txC.logicalID }.first?.status == .duplicate)
        let outcomeNew = try await target.store.commitImport(
            preview: preview3,
            decisions: [conflictRow3.rowNumber: .importNew()],
            requestID: UUID()
        )
        #expect(outcomeNew.importedLogicalIDs.count == 1)
        let newLogicalID = try #require(outcomeNew.importedLogicalIDs.first)
        #expect(newLogicalID != txA.logicalID)
        #expect(outcomeNew.conflictRowNumbers == [conflictRow3.rowNumber])
        #expect(outcomeNew.counts.imported == 1)
        #expect(outcomeNew.counts.conflicts == 1)
        #expect(outcomeNew.counts.duplicates == 2)
        #expect(outcomeNew.counts.skipped == 2)
        #expect(target.store.transactions.count == 4)
        // 旧交易保持 1500；新交易为 CSV 里的 1000，两条都计入余额。
        #expect(target.store.projection.transactionWinners[txA.logicalID]?.postings.first?.signedAmountMinor == -1_500)
        let newTx = try #require(target.store.projection.transactionWinners[newLogicalID])
        #expect(newTx.postings.first?.signedAmountMinor == -1_000)
        #expect(newTx.note == "咖啡")
        #expect(newTx.importBatchID == outcomeNew.batchID)
        #expect(target.store.currentBalance(for: targetCash.id) == 100_000 - 1_500 - 2_000 - 700 - 1_000)
        // 新交易未被标记为外部 ID 冲突（原交易无 external ID）。
        #expect(newTx.importExternalID == nil)
    }

    // MARK: Invalid rows

    @Test("Import invalid business rows never enter the ledger, are reported in counts, and error CSV is exportable")
    @MainActor
    func invalidBusinessRowsAreReportedAndExcluded() async throws {
        let cashID = UUID()
        let source = try await makeM1World()
        let sourceCash = try await seedAccount(in: source, id: cashID, name: "现金", initial: 100_000)
        _ = try await seedAccount(in: source, name: "仅源账本账户", initial: 50_000)
        let valid = try await source.addExpense(account: sourceCash, amount: 1_200, category: "餐饮",
                                                at: source.date(2026, 6, 1, 9), note: "有效行")
        let otherAccount = try await source.account(named: "仅源账本账户")
        let orphan = try await source.addExpense(account: otherAccount, amount: 800, category: "餐饮",
                                                 at: source.date(2026, 6, 2, 9), note: "引用缺失账户")
        let data = try LedgerCSVExporter.export(transactions: [valid, orphan], lookup: csvLookup(source.store))

        let target = try await makeM1World()
        let targetCash = try await seedAccount(in: target, id: cashID, name: "现金", initial: 100_000)
        let preview = target.store.prepareImport(data: data, fileName: "mixed.csv")
        #expect(preview.format == .ledgerCSV(schemaVersion: 1))
        #expect(preview.rows.count == 2)
        #expect(preview.fileIssues.isEmpty, "行级业务错误不应阻断整份文件")
        let validRow = try #require(preview.rows.first(where: { $0.logicalID == valid.logicalID }))
        let orphanRow = try #require(preview.rows.first(where: { $0.logicalID == orphan.logicalID }))
        #expect(validRow.status == .valid)
        #expect(validRow.requiresDecision == false)
        #expect(orphanRow.status == .error)
        #expect(orphanRow.canImportAsNew == false)
        #expect(orphanRow.issues.contains { $0.code == "business_validation_failed" && $0.severity == .error })
        #expect(orphanRow.issues.contains { $0.message.contains("账户") })
        #expect(preview.validCount == 1)
        #expect(preview.errorCount == 1)
        #expect(preview.conflictCount == 0)
        #expect(preview.rows.map(\.status) == [.valid, .error])

        // 错误清单 CSV：含表头与失败原因；被拒原始行 + 原表头可重新导出修正。
        let issuesText = try #require(String(data: preview.issuesCSVData(), encoding: .utf8))
        #expect(issuesText.contains("row_number"))
        #expect(issuesText.contains("business_validation_failed"))
        let rejectedData = try #require(preview.rejectedRowsCSVData())
        let rejectedRows = try CSVParser.parse(rejectedData).rows
        #expect(rejectedRows.first?.values == preview.headers)
        #expect(rejectedRows.count == 2)
        #expect(rejectedRows[1].values == orphanRow.rawRow)

        // 给 error 行传 importNew 是非法决策（不会偷偷写入）；账本不变。
        do {
            _ = try await target.store.commitImport(
                preview: preview,
                decisions: [orphanRow.rowNumber: .importNew()],
                requestID: UUID()
            )
            Issue.record("importNew on an error row must be rejected")
        } catch let error as LedgerImportError {
            if case .invalidDecision(let rowNumber, _) = error {
                #expect(rowNumber == orphanRow.rowNumber)
            } else {
                Issue.record("expected invalidDecision, got \(error)")
            }
        }
        #expect(target.store.transactions.isEmpty)
        #expect(target.store.projection.importBatches.isEmpty)

        // 默认提交：只写入有效行；错误行被拒绝并进入报告。
        let outcome = try await target.store.commitImport(preview: preview, requestID: UUID())
        let batchID = try #require(outcome.batchID)
        #expect(outcome.importedLogicalIDs == [valid.logicalID])
        #expect(outcome.importedRowNumbers == [validRow.rowNumber])
        #expect(outcome.errorRowNumbers == [orphanRow.rowNumber])
        #expect(outcome.counts.totalRows == 2)
        #expect(outcome.counts.valid == 1)
        #expect(outcome.counts.errors == 1)
        #expect(outcome.counts.imported == 1)
        #expect(outcome.counts.skipped == 0)
        #expect(target.store.transactions.count == 1)
        #expect(target.store.projection.transactionWinners[orphan.logicalID] == nil)
        #expect(target.store.currentBalance(for: targetCash.id) == 98_800)
        #expect(target.store.projection.importBatches.first?.id == batchID)
        #expect(target.store.projection.importBatches.first?.counts == outcome.counts)
        #expect(target.store.projection.importBatches.first?.counts.errors == 1)
    }

    @Test("Import malformed payload row is excluded, other rows import atomically, and issue CSV identifies it")
    @MainActor
    func malformedPayloadRowIsExcluded() async throws {
        let cashID = UUID()
        let source = try await makeM1World()
        let sourceCash = try await seedAccount(in: source, id: cashID, name: "现金", initial: 100_000)
        let good = try await source.addExpense(account: sourceCash, amount: 1_200, category: "餐饮",
                                               at: source.date(2026, 6, 1, 9), note: "好行")
        let bad = try await source.addExpense(account: sourceCash, amount: 800, category: "餐饮",
                                              at: source.date(2026, 6, 2, 9), note: "坏行")
        let exported = try LedgerCSVExporter.export(transactions: [good, bad], lookup: csvLookup(source.store))
        let parsed = try CSVParser.parse(exported)
        let header = try #require(parsed.headers)
        let payloadIndex = try #require(header.firstIndex(of: "payload_json"))
        let rowNumberIndex = try #require(header.firstIndex(of: "transaction_id"))
        var rows = parsed.rows.map(\.values)
        let badRowIndex = try #require(rows.firstIndex(where: { $0.count > rowNumberIndex && $0[rowNumberIndex] == bad.logicalID.uuidString }))
        rows[badRowIndex][payloadIndex] = "{\"format\":\"ledger-transaction\",\"payloadVersion\":1,\"transaction\":{\"broken\":"
        let corrupted = CSVWriter.data(rows)

        let target = try await makeM1World()
        let targetCash = try await seedAccount(in: target, id: cashID, name: "现金", initial: 100_000)
        let preview = target.store.prepareImport(data: corrupted, fileName: "corrupted.csv")
        #expect(preview.rows.count == 2)
        let goodRow = try #require(preview.rows.first(where: { $0.logicalID == good.logicalID }))
        let badRow = try #require(preview.rows.first(where: { $0.logicalID == bad.logicalID }))
        #expect(goodRow.status == .valid)
        #expect(badRow.status == .error)
        #expect(badRow.issues.contains { $0.severity == .error })
        #expect(preview.errorCount == 1)
        #expect(preview.validCount == 1)
        let issuesText = try #require(String(data: preview.issuesCSVData(), encoding: .utf8))
        #expect(issuesText.contains("row_number"))
        #expect(issuesText.contains(String(badRow.rowNumber)))

        let outcome = try await target.store.commitImport(preview: preview, requestID: UUID())
        #expect(outcome.importedLogicalIDs == [good.logicalID])
        #expect(outcome.errorRowNumbers == [badRow.rowNumber])
        #expect(outcome.counts.imported == 1)
        #expect(outcome.counts.errors == 1)
        #expect(target.store.transactions.count == 1)
        #expect(target.store.projection.transactionWinners[bad.logicalID] == nil)
        #expect(target.store.currentBalance(for: targetCash.id) == 98_800)
    }

    // MARK: Generic CSV

    @Test("Generic CSV: missing mapping/direction requires configuration; explicit mapping imports only income/expense; unknown merchant needs explicit opt-in")
    @MainActor
    func genericCSVExplicitMappingFlow() async throws {
        let world = try await makeM1World()
        let cash = try await seedAccount(in: world, name: "现金", initial: 100_000)
        let csv = CSVWriter.data([
            ["日期", "账户", "币种", "金额", "类型", "分类", "备注", "商家", "外部ID"],
            ["2026-06-01", "现金", "CNY", "-12.34", "支出", "餐饮", "午餐", "星巴克", "G-001"],
            ["2026-06-02", "现金", "CNY", "100.00", "收入", "工资", "工资到账", "", "G-002"]
        ])

        // 1) 没有映射：需要配置，不产生任何行，不猜测字段/方向。
        let unmapped = world.store.prepareImport(data: csv, fileName: "generic.csv")
        #expect(unmapped.format == .genericCSV)
        #expect(unmapped.requiresConfiguration)
        #expect(unmapped.rows.isEmpty)
        #expect(unmapped.configurationIssues.contains { $0.code == "missing_mapping" })
        #expect(unmapped.headers == ["日期", "账户", "币种", "金额", "类型", "分类", "备注", "商家", "外部ID"])
        do {
            _ = try await world.store.commitImport(preview: unmapped, requestID: UUID())
            Issue.record("unmapped generic CSV must not be committable")
        } catch let error as LedgerImportError {
            if case .requiresConfiguration = error {} else { Issue.record("expected requiresConfiguration, got \(error)") }
        }

        // 2) 有映射但缺方向规则：仍需要配置，不产生任何行。
        let noDirection = world.store.prepareImport(
            data: csv,
            fileName: "generic.csv",
            mapping: genericMapping(positive: nil, negative: nil),
            eventTimeZoneID: "UTC"
        )
        #expect(noDirection.requiresConfiguration)
        #expect(noDirection.rows.isEmpty)
        #expect(noDirection.configurationIssues.contains { $0.code == "missing_direction_rule" })

        // 3) 显式映射 + 方向规则：两行有效；未知商家进入待处理。
        let mapping = genericMapping(typeColumn: "类型")
        let preview = world.store.prepareImport(
            data: csv,
            fileName: "generic.csv",
            mapping: mapping,
            eventTimeZoneID: "UTC"
        )
        #expect(!preview.requiresConfiguration)
        #expect(preview.configurationIssues.isEmpty)
        #expect(preview.rows.count == 2)
        #expect(preview.rows.allSatisfy { $0.status == .valid })
        #expect(preview.mappingSummary?.contains("date=日期") == true)
        #expect(preview.mappingSummary?.contains("positive=income") == true)
        #expect(preview.pendingMerchantNames == ["星巴克"])
        let firstRow = preview.rows[0]
        #expect(firstRow.logicalID == DeterministicID.uuid("ledger.csv.generic.externalID|G-001"))
        #expect(firstRow.externalID == "G-001")
        #expect(firstRow.unresolvedMerchantName == "星巴克")
        #expect(firstRow.merchantName == "星巴克")
        #expect(firstRow.requiresDecision == false)
        #expect(firstRow.summary?.kind == .expense)
        #expect(firstRow.summary?.amountMinor == 1_234)
        #expect(firstRow.summary?.currencyCode == "CNY")
        #expect(preview.rows[1].summary?.kind == .income)
        #expect(preview.rows[1].summary?.amountMinor == 10_000)
        #expect(preview.rows[1].unresolvedMerchantName == nil)

        // 默认决策：不自动创建商家；交易导入为 counterpartyID == nil，待处理商家在 outcome 报告。
        let outcome = try await world.store.commitImport(preview: preview, requestID: UUID())
        let batchID = try #require(outcome.batchID)
        #expect(outcome.importedLogicalIDs.count == 2)
        #expect(outcome.unresolvedMerchantNames == ["星巴克"])
        #expect(outcome.createdCounterpartyIDs.isEmpty)
        #expect(world.store.counterparties.isEmpty)
        #expect(world.store.transactions.count == 2)
        #expect(world.store.currentBalance(for: cash.id) == 100_000 - 1_234 + 10_000)
        let importedExpense = try #require(world.store.projection.transactionWinners[DeterministicID.uuid("ledger.csv.generic.externalID|G-001")])
        #expect(importedExpense.kind == .expense)
        #expect(importedExpense.postings.first?.signedAmountMinor == -1_234)
        #expect(importedExpense.counterpartyID == nil)
        #expect(importedExpense.importExternalID == "G-001")
        #expect(importedExpense.importBatchID == batchID)
        #expect(importedExpense.source == .importFile)
        #expect(importedExpense.note == "午餐")
        #expect(importedExpense.eventTimeZoneID == "UTC")
        let importedIncome = try #require(world.store.projection.transactionWinners[DeterministicID.uuid("ledger.csv.generic.externalID|G-002")])
        #expect(importedIncome.kind == .income)
        #expect(importedIncome.postings.first?.signedAmountMinor == 10_000)
        let batch = try #require(world.store.projection.importBatches.first(where: { $0.id == batchID }))
        #expect(batch.format == "generic-csv")
        #expect(batch.sourceName == "generic.csv")
        #expect(batch.mappingSummary?.contains("type=类型") == true)
        #expect(batch.counts.imported == 2)

        // 重复导入同文件（外部 ID 命中，内容一致）→ 跳过，不新增。
        let previewAgain = world.store.prepareImport(data: csv, fileName: "generic.csv", mapping: mapping, eventTimeZoneID: "UTC")
        #expect(previewAgain.rows.allSatisfy { $0.status == .duplicate })
        #expect(previewAgain.rows.allSatisfy { $0.duplicate?.isDuplicate == true && $0.duplicate?.matchedBy != nil })
        let outcomeAgain = try await world.store.commitImport(preview: previewAgain, requestID: UUID())
        #expect(outcomeAgain.importedLogicalIDs.isEmpty)
        #expect(outcomeAgain.batchID == nil)
        #expect(world.store.transactions.count == 2)

        // 4) 未知商家 + 显式允许：一次事务原子创建商家并关联（同名两行共用一个新商家）。
        let merchantCSV = CSVWriter.data([
            ["日期", "账户", "币种", "金额", "分类", "备注", "商家", "外部ID"],
            ["2026-06-04", "现金", "CNY", "-8.00", "餐饮", "咖啡", "星巴克", "G-003"],
            ["2026-06-05", "现金", "CNY", "-6.00", "餐饮", "咖啡2", "星巴克", "G-004"]
        ])
        let merchantMapping = genericMapping(typeColumn: nil)
        let merchantPreview = world.store.prepareImport(data: merchantCSV, fileName: "merchants.csv", mapping: merchantMapping, eventTimeZoneID: "UTC")
        #expect(merchantPreview.rows.count == 2)
        #expect(merchantPreview.pendingMerchantNames == ["星巴克"])
        #expect(merchantPreview.rows.allSatisfy { $0.unresolvedMerchantName == "星巴克" })
        let merchantDecisions: [Int: LedgerImportDecision] = [
            merchantPreview.rows[0].rowNumber: .importNew(createCounterpartyIfMissing: true),
            merchantPreview.rows[1].rowNumber: .importNew(createCounterpartyIfMissing: true)
        ]
        let attemptsBefore = await world.repository.commitAttempts()
        let merchantOutcome = try await world.store.commitImport(
            preview: merchantPreview,
            decisions: merchantDecisions,
            requestID: UUID()
        )
        #expect(merchantOutcome.counts.imported == 2)
        #expect(merchantOutcome.unresolvedMerchantNames.isEmpty)
        #expect(merchantOutcome.createdCounterpartyIDs.count == 1)
        let createdID = try #require(merchantOutcome.createdCounterpartyIDs.first)
        #expect(world.store.counterparties.map(\.id) == [createdID])
        #expect(world.store.counterparties.first?.name == "星巴克")
        let merchantCommitAttempts = await world.repository.commitAttempts()
        #expect(merchantCommitAttempts == attemptsBefore + 1, "新建商家 + 交易 + ImportBatch 应一次原子提交")
        let g3 = try #require(world.store.projection.transactionWinners[DeterministicID.uuid("ledger.csv.generic.externalID|G-003")])
        let g4 = try #require(world.store.projection.transactionWinners[DeterministicID.uuid("ledger.csv.generic.externalID|G-004")])
        #expect(g3.counterpartyID == createdID)
        #expect(g4.counterpartyID == createdID)
        #expect(world.store.currentBalance(for: cash.id) == 100_000 - 1_234 + 10_000 - 800 - 600)

        // 之后同名商家可被解析（不再待处理）：新外部 ID 行直接关联现有商家。
        let nextCSV = CSVWriter.data([
            ["日期", "账户", "币种", "金额", "分类", "备注", "商家", "外部ID"],
            ["2026-06-06", "现金", "CNY", "-5.00", "餐饮", "咖啡3", "星巴克", "G-005"]
        ])
        let nextPreview = world.store.prepareImport(data: nextCSV, fileName: "next.csv", mapping: merchantMapping, eventTimeZoneID: "UTC")
        #expect(nextPreview.rows.count == 1)
        #expect(nextPreview.rows[0].status == .valid)
        #expect(nextPreview.rows[0].transaction?.counterpartyID == createdID)
        #expect(nextPreview.rows[0].unresolvedMerchantName == nil)
        #expect(nextPreview.pendingMerchantNames.isEmpty)
    }

    @Test("Generic CSV: unconfigured direction, complex types, direction conflicts and unknown accounts/categories are errors and never imported")
    @MainActor
    func genericCSVRejectsComplexAndUnconfiguredRows() async throws {
        let world = try await makeM1World()
        _ = try await seedAccount(in: world, name: "现金", initial: 100_000)
        let mapping = genericMapping(typeColumn: "类型")
        let csv = CSVWriter.data([
            ["日期", "账户", "币种", "金额", "类型", "分类", "备注", "商家", "外部ID"],
            ["2026-06-06", "现金", "CNY", "-50.00", "转账", "餐饮", "转账尝试", "", "G-010"],
            ["2026-06-07", "现金", "CNY", "20.00", "支出", "餐饮", "方向冲突", "", "G-011"],
            ["2026-06-08", "不存在账户", "CNY", "-10.00", "支出", "餐饮", "未知账户", "", "G-012"],
            ["2026-06-09", "现金", "CNY", "-10.00", "支出", "不存在分类", "未知分类", "", "G-013"],
            ["2026-06-10", "现金", "JPY", "-10.00", "支出", "餐饮", "币种不匹配", "", "G-014"]
        ])
        let preview = world.store.prepareImport(data: csv, fileName: "bad-generic.csv", mapping: mapping, eventTimeZoneID: "UTC")
        #expect(!preview.requiresConfiguration)
        #expect(preview.rows.count == 5)
        #expect(preview.rows.allSatisfy { $0.status == .error })
        #expect(preview.errorCount == 5)
        #expect(preview.validCount == 0)
        let codes = Set(preview.errors.map(\.code))
        #expect(codes.contains("unsupported_transaction_type"))
        #expect(codes.contains("type_direction_conflict"))
        #expect(codes.contains("unknown_account"))
        #expect(codes.contains("unknown_category"))
        #expect(codes.contains("currency_mismatch"))
        #expect(preview.issuesCSVData().isEmpty == false)

        let outcome = try await world.store.commitImport(preview: preview, requestID: UUID())
        #expect(outcome.importedLogicalIDs.isEmpty)
        #expect(outcome.batchID == nil)
        #expect(outcome.counts.imported == 0)
        #expect(outcome.counts.errors == 5)
        #expect(outcome.errorRowNumbers.count == 5)
        #expect(world.store.transactions.isEmpty)
        #expect(world.store.projection.importBatches.isEmpty)

        // 映射指向不存在的列 → 配置问题，不生成行。
        let badColumn = world.store.prepareImport(
            data: csv,
            fileName: "bad-mapping.csv",
            mapping: genericMapping(dateColumn: "没有这一列"),
            eventTimeZoneID: "UTC"
        )
        #expect(badColumn.requiresConfiguration)
        #expect(badColumn.rows.isEmpty)
        #expect(badColumn.configurationIssues.contains { $0.code == "unknown_column" && $0.field == "dateColumn" })
    }

    @Test("Generic CSV without external ID: similar candidate requires explicit decision (never silently imports or deletes); re-import is guarded")
    @MainActor
    func genericSimilarCandidateRequiresExplicitDecision() async throws {
        let world = try await makeM1World()
        let cash = try await seedAccount(in: world, name: "现金", initial: 100_000)
        let existing = try await world.addExpense(
            account: cash,
            amount: 2_000,
            category: "餐饮",
            at: world.date(2026, 6, 5, 12),
            note: "已有消费"
        )
        let mapping = genericMapping(merchantColumn: nil, externalIDColumn: nil)
        let csv = CSVWriter.data([
            ["日期", "账户", "币种", "金额", "分类", "备注"],
            ["2026-06-05", "现金", "CNY", "-20.00", "餐饮", "可能是重复消费"]
        ])

        let preview = world.store.prepareImport(data: csv, fileName: "similar.csv", mapping: mapping, eventTimeZoneID: "UTC")
        #expect(preview.rows.count == 1)
        let row = try #require(preview.rows.first)
        #expect(row.status == .valid, "没有 external ID 的新行本身是有效候选")
        #expect(row.logicalID != existing.logicalID)
        #expect(row.similarCandidateIDs == [existing.logicalID], "同日 + 同账户 + 同金额 + 同类型应生成相似候选")
        #expect(row.requiresDecision)
        #expect(preview.requiresDecisionRowNumbers == [row.rowNumber])
        #expect(preview.actionableNewCount == 0)
        #expect(preview.recommendedDecisions[row.rowNumber] == .skip)
        #expect(preview.pendingDecisionCount == 1)

        // 默认无决策 → 拒绝，不导入、不删除已有交易。
        let attemptsBefore = await world.repository.commitAttempts()
        try await expectDecisionRequired({
            try await world.store.commitImport(preview: preview, requestID: UUID())
        }, expectedRows: [row.rowNumber])
        let attemptsAfterSkip = await world.repository.commitAttempts()
        #expect(attemptsAfterSkip == attemptsBefore)
        #expect(world.store.transactions.count == 1)
        #expect(world.store.currentBalance(for: cash.id) == 98_000)

        // 显式跳过：保留已有交易，不新增。
        let skipped = try await world.store.commitImport(
            preview: preview,
            decisions: [row.rowNumber: .skip],
            requestID: UUID()
        )
        #expect(skipped.importedLogicalIDs.isEmpty)
        #expect(skipped.batchID == nil)
        #expect(skipped.skippedRowNumbers == [row.rowNumber])
        #expect(world.store.transactions.count == 1)
        #expect(world.store.currentBalance(for: cash.id) == 98_000)
        #expect(world.store.projection.transactionWinners[existing.logicalID]?.postings.first?.signedAmountMinor == -2_000)

        // 重新预览 + 显式“作为新交易导入”：两笔都保留（绝不误删真实重复消费）。
        let preview2 = world.store.prepareImport(data: csv, fileName: "similar.csv", mapping: mapping, eventTimeZoneID: "UTC")
        let row2 = try #require(preview2.rows.first)
        #expect(row2.requiresDecision)
        #expect(row2.similarCandidateIDs == [existing.logicalID])
        let imported = try await world.store.commitImport(
            preview: preview2,
            decisions: [row2.rowNumber: .importNew()],
            requestID: UUID()
        )
        let batchID = try #require(imported.batchID)
        let newLogicalID = try #require(imported.importedLogicalIDs.first)
        #expect(newLogicalID != existing.logicalID)
        #expect(imported.counts.imported == 1)
        #expect(imported.counts.conflicts == 0)
        #expect(world.store.transactions.count == 2)
        #expect(world.store.projection.transactionWinners[existing.logicalID]?.postings.first?.signedAmountMinor == -2_000)
        #expect(world.store.projection.transactionWinners[newLogicalID]?.importBatchID == batchID)
        #expect(world.store.currentBalance(for: cash.id) == 100_000 - 4_000)

        // 再次导入同一无 ID 文件：现在与两笔都相似 → 又需显式决策，不能静默重复入账。
        let preview3 = world.store.prepareImport(data: csv, fileName: "similar.csv", mapping: mapping, eventTimeZoneID: "UTC")
        let row3 = try #require(preview3.rows.first)
        #expect(row3.status == .valid)
        #expect(row3.requiresDecision)
        #expect(Set(row3.similarCandidateIDs) == Set([existing.logicalID, newLogicalID]))
        try await expectDecisionRequired({
            try await world.store.commitImport(preview: preview3, requestID: UUID())
        }, expectedRows: [row3.rowNumber])
        #expect(world.store.transactions.count == 2)
    }

    // MARK: Idempotency / atomicity

    @Test("Import commit is atomic: repository failure leaves no transactions/batch/merchant; retry with same requestID succeeds exactly once")
    @MainActor
    func importFailureIsAtomicAndRetryIsIdempotent() async throws {
        let world = try await makeM1World()
        let cash = try await seedAccount(in: world, name: "现金", initial: 100_000)
        let mapping = genericMapping(typeColumn: nil)
        let csv = CSVWriter.data([
            ["日期", "账户", "币种", "金额", "分类", "备注", "商家", "外部ID"],
            ["2026-06-04", "现金", "CNY", "-8.00", "餐饮", "咖啡", "星巴克", "G-101"],
            ["2026-06-05", "现金", "CNY", "-6.00", "餐饮", "咖啡2", "星巴克", "G-102"]
        ])
        let preview = world.store.prepareImport(data: csv, fileName: "atomic.csv", mapping: mapping, eventTimeZoneID: "UTC")
        #expect(preview.rows.count == 2)
        let decisions: [Int: LedgerImportDecision] = [
            preview.rows[0].rowNumber: .importNew(createCounterpartyIfMissing: true),
            preview.rows[1].rowNumber: .importNew(createCounterpartyIfMissing: true)
        ]
        let requestID = UUID()
        let recordsBefore = await world.repository.snapshot().count
        let attemptsBefore = await world.repository.commitAttempts()

        // 模拟落盘失败：整批回滚（商家/交易/ImportBatch 均不落盘）。
        await world.repository.setFailNextCommit(true)
        do {
            _ = try await world.store.commitImport(preview: preview, decisions: decisions, requestID: requestID)
            Issue.record("expected commit failure to surface")
        } catch let error as LedgerStoreError {
            if case .saveFailed = error {} else { Issue.record("expected saveFailed, got \(error)") }
        }
        let failedAttempts = await world.repository.commitAttempts()
        let failedRecordCount = await world.repository.snapshot().count
        #expect(failedAttempts == attemptsBefore + 1)
        #expect(failedRecordCount == recordsBefore)
        #expect(world.store.transactions.isEmpty)
        #expect(world.store.counterparties.isEmpty)
        #expect(world.store.projection.importBatches.isEmpty)
        #expect(world.store.currentBalance(for: cash.id) == 100_000)

        // 重试同一 requestID + 同一预览/决策：成功，且只写一次。
        let outcome = try await world.store.commitImport(preview: preview, decisions: decisions, requestID: requestID)
        #expect(!outcome.isReplay)
        let batchID = try #require(outcome.batchID)
        #expect(outcome.importedLogicalIDs.count == 2)
        #expect(outcome.createdCounterpartyIDs.count == 1)
        #expect(world.store.transactions.count == 2)
        #expect(world.store.counterparties.count == 1)
        #expect(world.store.projection.importBatches.count == 1)
        #expect(world.store.currentBalance(for: cash.id) == 100_000 - 1_400)

        // 再点一次（同 requestID）：重放，不新增。
        let replay = try await world.store.commitImport(preview: preview, decisions: decisions, requestID: requestID)
        #expect(replay.isReplay)
        #expect(replay.batchID == batchID)
        #expect(replay.counts.imported == 2)
        #expect(world.store.transactions.count == 2)
        #expect(world.store.counterparties.count == 1)
        #expect(world.store.projection.importBatches.count == 1)
        #expect(world.store.currentBalance(for: cash.id) == 100_000 - 1_400)
    }

    // MARK: Export orchestration

    @Test("Export orchestration: CSV / XLSX / PDF with filters, empty results, custom file names and sensitive warning")
    @MainActor
    func exportOrchestration() async throws {
        let world = try await makeM1World()
        let cash = try await seedAccount(in: world, name: "现金", initial: 100_000)
        let bank = try await seedAccount(in: world, name: "银行卡", initial: 20_000)
        let expense = try await world.addExpense(
            account: cash,
            amount: 1_234,
            category: "餐饮",
            at: world.date(2026, 6, 5, 9),
            note: "午餐, \"加辣\""
        )
        _ = try await world.addIncome(account: bank, amount: 5_000, category: "工资", at: world.date(2026, 6, 6, 10))
        _ = try await world.transfer(from: cash, to: bank, amount: 2_000, at: world.date(2026, 6, 7, 11))

        // CSV：全部
        let csv = try world.store.exportCSV()
        #expect(csv.format == .csv)
        #expect(csv.rowCount == 3)
        #expect(Array(csv.data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(csv.fileName.hasSuffix(".csv"))
        #expect(csv.pageCount == nil)
        #expect(csv.sensitiveWarning.contains("敏感"))
        let csvDoc = try CSVParser.parse(csv.data)
        #expect(csvDoc.headers == LedgerCSVSchema.header)
        #expect(csvDoc.dataRows.count == 3)
        #expect(csv.data.count > 100)
        #expect(csv.filterDescription == "筛选：全部")

        // CSV：按类型 + 日期过滤 + 自定义文件名
        let dayStart = world.calendar.startOfDay(world.date(2026, 6, 5, 0))
        let dayEnd = world.calendar.addingDays(1, to: dayStart)
        let expenseFilter = TransactionFilter(
            kinds: [.expense],
            occurredAt: DateRange(start: dayStart, end: dayEnd)
        )
        let filteredCSV = try world.store.exportCSV(filter: expenseFilter, fileName: "我的账单")
        #expect(filteredCSV.rowCount == 1)
        #expect(filteredCSV.fileName == "我的账单.csv")
        #expect(filteredCSV.filterDescription?.contains("类型：支出") == true)
        #expect(filteredCSV.filterDescription?.contains("日期：") == true)
        let filteredDoc = try CSVParser.parse(filteredCSV.data)
        #expect(filteredDoc.dataRows.count == 1)
        #expect(filteredDoc.dataRows[0].values.contains(expense.logicalID.uuidString))

        // CSV：空结果仍导出表头
        let emptyFilter = TransactionFilter(kinds: [.refund])
        let emptyCSV = try world.store.exportCSV(filter: emptyFilter)
        #expect(emptyCSV.rowCount == 0)
        let emptyDoc = try CSVParser.parse(emptyCSV.data)
        #expect(emptyDoc.headers == LedgerCSVSchema.header)
        #expect(emptyDoc.dataRows.isEmpty)

        // XLSX：全部 → 真实 ZIP/OOXML，含四表；可指定过滤与空结果
        let xlsx = try world.store.exportXLSX()
        #expect(xlsx.format == .xlsx)
        #expect(xlsx.rowCount == 3)
        #expect(Array(xlsx.data.prefix(2)) == [0x50, 0x4B], "xlsx 必须是 ZIP 容器（PK 魔数）")
        #expect(xlsx.data.count > 1_000)
        #expect(xlsx.fileName.hasSuffix(".xlsx"))
        #expect(xlsx.pageCount == nil)
        let xlsxBytesText = String(decoding: xlsx.data, as: UTF8.self)
        for sheet in [LedgerXLSXExporter.transactionSheetName, LedgerXLSXExporter.movementSheetName,
                      LedgerXLSXExporter.currencySummarySheetName, LedgerXLSXExporter.categorySummarySheetName] {
            #expect(xlsxBytesText.contains(sheet), "xlsx 应包含工作表：\(sheet)")
        }
        let incomeXLSX = try world.store.exportXLSX(filter: TransactionFilter(kinds: [.income]), fileName: "收入")
        #expect(incomeXLSX.rowCount == 1)
        #expect(incomeXLSX.fileName == "收入.xlsx")
        let emptyXLSX = try world.store.exportXLSX(filter: emptyFilter)
        #expect(emptyXLSX.rowCount == 0)
        #expect(Array(emptyXLSX.data.prefix(2)) == [0x50, 0x4B])

        // PDF：单币种、指定范围标签、明细/图表开关；空结果也生成有效 PDF
        let pdf = try world.store.exportPDF(
            currencyCode: "CNY",
            includeDetails: true,
            includeCharts: false,
            rangeLabel: "我的报表范围"
        )
        #expect(pdf.format == .pdf)
        #expect(pdf.rowCount == 3)
        #expect(pdf.currencyCode == "CNY")
        #expect(pdf.rangeLabel == "我的报表范围")
        #expect(pdf.pageCount ?? 0 >= 1)
        #expect(Array(pdf.data.prefix(5)) == Array("%PDF-".utf8))
        #expect(pdf.fileName.hasSuffix(".pdf"))
        #expect(pdf.fileName.contains("CNY"))
        #expect(pdf.sensitiveWarning.contains("敏感"))

        let emptyPDF = try world.store.exportPDF(
            filter: emptyFilter,
            currencyCode: "CNY",
            includeDetails: false,
            includeCharts: false
        )
        #expect(emptyPDF.rowCount == 0)
        #expect(Array(emptyPDF.data.prefix(5)) == Array("%PDF-".utf8))
        #expect(emptyPDF.pageCount ?? 0 >= 1)

        let filteredPDF = try world.store.exportPDF(
            filter: TransactionFilter(kinds: [.expense]),
            currencyCode: "CNY",
            includeDetails: false,
            includeCharts: false,
            fileName: "支出报表"
        )
        #expect(filteredPDF.rowCount == 1)
        #expect(filteredPDF.fileName == "支出报表.pdf")

        // PDF 币种必填（UI 需显式选择币种）
        do {
            _ = try world.store.exportPDF(currencyCode: "   ")
            Issue.record("empty currencyCode for PDF must throw")
        } catch let error as LedgerExportError {
            #expect(error == .missingCurrencyForPDF)
        }
        _ = cash
        _ = bank
    }
}
