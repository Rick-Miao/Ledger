import Foundation
import Testing
@testable import LedgerCore

// MARK: - Fixtures

private func makeTempBackupDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ledger-dataops-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func decodeEnvelopeObject(_ data: Data) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: data, options: [])
    guard let dictionary = object as? [String: Any] else {
        throw BackupCodecTestFixtureError.notAnObject
    }
    return dictionary
}

private enum BackupCodecTestFixtureError: Error { case notAnObject }

private func writeJSONObject(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
}

@MainActor
private func sortedTransactions(_ store: LedgerStore) -> [TransactionAggregate] {
    store.transactions.sorted { lhs, rhs in
        if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt < rhs.occurredAt }
        return lhs.logicalID.uuidString < rhs.logicalID.uuidString
    }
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

// MARK: - Backup / Restore

@Suite("BackupRestoreStoreTests")
struct BackupRestoreStoreTests {
    @Test("Backup → restore roundtrip: balances/relations/tombstones preserved, generation increments, pre-restore backup, replay idempotent, old-generation late branch ignored")
    @MainActor
    func backupRestoreRoundTrip() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World()
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        let bank = try await world.addAccount(name: "银行卡", initial: 20_000)
        let tag = try await world.store.addTag(Tag(name: "旅行"))
        let merchant = try await world.store.addCounterparty(Counterparty(name: "星巴克"))

        let expense = try await world.addExpense(
            account: cash,
            amount: 3_000,
            category: "餐饮",
            at: world.date(2026, 6, 1, 9),
            note: "早餐, \"豆浆\"",
            tagIDs: [tag.id],
            counterpartyID: merchant.id
        )
        let refund = try await world.store.createTransaction(
            refundDraft(original: expense, account: cash, amount: 1_000, at: world.date(2026, 6, 2, 10)),
            requestID: UUID()
        )
        _ = try await world.transfer(from: cash, to: bank, amount: 2_000, at: world.date(2026, 6, 3, 11))
        _ = try await world.addIncome(account: bank, amount: 5_000, category: "工资", at: world.date(2026, 6, 4, 12))
        let deletedExpense = try await world.addExpense(
            account: bank, amount: 600, category: "餐饮", at: world.date(2026, 6, 4, 13), note: "已删除项"
        )
        try await world.store.deleteTransaction(id: deletedExpense.logicalID, requestID: UUID())

        // 旧 generation 的“迟到”记录：绝不能进入备份/恢复后的投影。
        let staleRecord = StoredRecord(
            recordID: UUID(),
            logicalID: UUID(),
            entityType: .transaction,
            datasetID: UUID(),
            generation: 0,
            revisionID: UUID(),
            parentRevisionID: nil,
            deviceID: "old-device",
            createdAt: world.date(2025, 1, 1, 0),
            updatedAt: world.date(2025, 1, 1, 0),
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(expense)
        )
        try await world.repository.commit(upserts: [staleRecord], deleting: [])
        await world.store.refresh()

        let oldDatasetID = try #require(world.store.projection.dataset?.id)
        let oldGeneration = try #require(world.store.projection.dataset?.generation)
        let originalTransactions = sortedTransactions(world.store)
        let originalBalances = world.store.currentBalances()
        let originalSettings = world.store.settings
        #expect(originalTransactions.count == 4, "有效交易：支出、退款、转账、收入（已删除项不计）")
        #expect(world.store.projection.transactionWinners[deletedExpense.logicalID]?.deletedAt != nil)

        // MARK: 生成备份（含墓碑 / 不含旧代 / 不含设备密钥）
        let snapshot = try world.store.makeBackupData(appVersion: "1.0-test", createdAt: world.now)
        #expect(snapshot.metadata.byteCount == snapshot.data.count)
        #expect(snapshot.metadata.schemaVersion == BackupCodec.currentSchemaVersion)
        #expect(snapshot.metadata.state == "completed")
        #expect(snapshot.metadata.isAutomatic == false)
        #expect(snapshot.metadata.filename.hasSuffix(".json"))
        #expect(snapshot.fingerprint.count == 64)
        let verified = try BackupCodec.decodeAndVerify(snapshot.data)
        #expect(verified.datasetID == oldDatasetID)
        #expect(verified.generation == oldGeneration)
        #expect(verified.settings == originalSettings)
        #expect(verified.checksum == snapshot.metadata.checksum)
        #expect(verified.createdAt == snapshot.metadata.createdAt)
        // 仅当前活动 dataset/generation 的记录；旧代记录被排除。
        #expect(verified.records.allSatisfy { $0.datasetID == oldDatasetID && $0.generation == oldGeneration })
        #expect(!verified.records.contains { $0.recordID == staleRecord.recordID })
        // 墓碑（删除标记）必须包含。
        #expect(verified.records.contains { $0.deletedAt != nil })
        #expect(verified.records.contains { $0.logicalID == deletedExpense.logicalID && $0.deletedAt != nil })
        let backedUpTransactionLogicalIDs = Set(verified.records.filter { $0.entityType == .transaction }.map(\.logicalID))
        #expect(backedUpTransactionLogicalIDs == Set(world.store.projection.transactionWinners.keys))
        // 备份文件为 UTF-8 JSON，不包含 Keychain/密码等内容。
        let backupText = try #require(String(data: snapshot.data, encoding: .utf8))
        #expect(backupText.contains("\"format\":\"ledger.backup\""))
        #expect(!backupText.lowercased().contains("keychain"))
        #expect(!backupText.lowercased().contains("password"))

        // MARK: 备份后修改：新增交易 + 修改设置；旧备份保持不变。
        let afterBackupExpense = try await world.addExpense(
            account: cash, amount: 999, category: "购物", at: world.date(2026, 6, 5, 10), note: "备份后新增"
        )
        try await world.store.updateSettings { settings in
            settings.defaultCurrencyCode = "USD"
            settings.onboardingCompleted = true
        }
        #expect(world.store.settings.defaultCurrencyCode == "USD")

        // MARK: 恢复预览（只读）
        let preview = world.store.prepareRestore(
            data: snapshot.data,
            sourceName: "ledger-backup.json",
            cloudSyncEnabled: true,
            now: world.now
        )
        #expect(preview.canRestore)
        #expect(preview.errors.isEmpty)
        #expect(preview.summary.contains("备份可恢复"))
        #expect(preview.backupDatasetID == oldDatasetID)
        #expect(preview.backupGeneration == oldGeneration)
        #expect(preview.currentDatasetID == oldDatasetID)
        #expect(preview.currentGeneration == oldGeneration)
        #expect(preview.backupCounts?.effectiveTransactionCount == 4)
        #expect(preview.currentCounts?.effectiveTransactionCount == 5)
        #expect(preview.comparison?.transactionDelta == -1)
        #expect(preview.requiresCloudSyncWarning)
        #expect(preview.cloudSyncWarningMessage.contains("generation"))
        #expect(preview.isBackupEmpty == false)
        #expect(preview.sourceName == "ledger-backup.json")
        #expect(preview.checksum == snapshot.metadata.checksum)
        // 预览不写备份目录、不改账本。
        #expect(try fileStore.listBackups().isEmpty)
        #expect(sortedTransactions(world.store).contains { $0.logicalID == afterBackupExpense.logicalID })

        // MARK: 提交恢复
        let requestID = UUID()
        let outcome = try await world.store.commitRestore(
            preview,
            requestID: requestID,
            fileStore: fileStore,
            cloudSyncEnabled: true,
            now: world.now
        )
        #expect(!outcome.isReplay)
        #expect(outcome.newDatasetID != oldDatasetID)
        #expect(outcome.newGeneration == oldGeneration + 1)
        #expect(outcome.previousDatasetID == oldDatasetID)
        #expect(outcome.previousGeneration == oldGeneration)
        #expect(outcome.recordCount == verified.records.count + 2)
        #expect(outcome.restoredTransactionCount == originalTransactions.count)
        #expect(outcome.cloudSync == .pendingCloudConfirmation)
        #expect(outcome.requiresCloudSyncConfirmation)
        #expect(outcome.cloudSyncMessage.contains("CloudKit"))
        #expect(outcome.cloudSyncMessage.contains("尚未确认"))
        #expect(outcome.sourceName == "ledger-backup.json")
        #expect(outcome.backupChecksum == verified.checksum)
        #expect(outcome.backupCreatedAt == verified.createdAt)

        // 投影/内存状态完全切到备份状态。
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(world.store.settings == originalSettings)
        #expect(world.store.settings.defaultCurrencyCode == "CNY")
        #expect(world.store.settings.onboardingCompleted == true)
        #expect(sortedTransactions(world.store) == originalTransactions)
        #expect(world.store.currentBalances() == originalBalances)
        #expect(world.store.projection.transactionWinners[afterBackupExpense.logicalID] == nil, "备份后新增的交易在恢复后不应存在")
        #expect(world.store.projection.transactionWinners[refund.logicalID]?.refundDetails?.originalTransactionID == expense.logicalID)
        #expect(world.store.projection.transactionWinners[deletedExpense.logicalID]?.deletedAt != nil)
        #expect(world.store.projection.transactionWinners[expense.logicalID]?.tagIDs == [tag.id])
        #expect(world.store.projection.transactionWinners[expense.logicalID]?.counterpartyID == merchant.id)

        // 恢复前安全备份：含修改后的旧账本状态（备份后新增的交易在 pre-restore 里）。
        let preMeta = try #require(outcome.preRestoreBackup)
        #expect(preMeta.fileKind == .preRestore)
        #expect(preMeta.isAutomatic == false)
        let backupsAfterRestore = try fileStore.listBackups()
        #expect(backupsAfterRestore.map(\.filename) == [preMeta.filename])
        #expect(backupsAfterRestore.first?.checksum == preMeta.checksum)
        let preData = try fileStore.backupData(for: preMeta)
        let preVerified = try BackupCodec.decodeAndVerify(preData)
        #expect(preVerified.datasetID == oldDatasetID)
        #expect(preVerified.generation == oldGeneration)
        let preTransactionIDs = Set(preVerified.storedRecords.filter { $0.entityType == .transaction }.map(\.logicalID))
        #expect(preTransactionIDs.contains(afterBackupExpense.logicalID), "恢复前备份必须保留恢复前的账本状态")
        #expect(preVerified.settings.defaultCurrencyCode == "USD")

        // 仓库中只剩新 generation 记录，旧记录/迟到记录被整批替换清除。
        let repoRecordsAfterRestore = await world.repository.snapshot()
        #expect(!repoRecordsAfterRestore.isEmpty)
        #expect(repoRecordsAfterRestore.allSatisfy { $0.datasetID == outcome.newDatasetID && $0.generation == outcome.newGeneration })
        #expect(!repoRecordsAfterRestore.contains { $0.recordID == staleRecord.recordID })
        #expect(repoRecordsAfterRestore.count == outcome.recordCount)

        // 旧 generation 记录“迟到”写入：不得进入新投影/余额。
        var lateAggregate = try RecordPayloadCodec.decode(TransactionAggregate.self, from: try #require(repoRecordsAfterRestore.first(where: { $0.entityType == .transaction })?.payloadData))
        lateAggregate.logicalID = expense.logicalID
        lateAggregate.postings = lateAggregate.postings.map { posting in
            var copy = posting
            copy.signedAmountMinor = -999_999
            return copy
        }
        let lateOldRecord = StoredRecord(
            recordID: UUID(),
            logicalID: expense.logicalID,
            entityType: .transaction,
            datasetID: oldDatasetID,
            generation: oldGeneration,
            revisionID: UUID(),
            parentRevisionID: nil,
            deviceID: "late-old-device",
            createdAt: world.date(2026, 6, 6, 0),
            updatedAt: world.date(2026, 6, 6, 0),
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(lateAggregate)
        )
        try await world.repository.commit(upserts: [lateOldRecord], deleting: [])
        await world.store.refresh()
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(sortedTransactions(world.store) == originalTransactions, "旧 generation 的迟到记录不得复活/影响余额")
        #expect(world.store.currentBalances() == originalBalances)
        #expect(world.store.recordsByID[lateOldRecord.recordID] != nil)
        #expect(world.store.projection.transactionWinners[expense.logicalID]?.postings.first?.signedAmountMinor == -3_000)

        // 用同一仓库重新加载一个 store：恢复结果真实持久化。
        let reloaded = LedgerStore(repository: world.repository, deviceID: "reload-device", nowProvider: { world.clock.now })
        await reloaded.load()
        #expect(reloaded.projection.dataset?.id == outcome.newDatasetID)
        #expect(reloaded.projection.dataset?.generation == outcome.newGeneration)
        #expect(sortedTransactions(reloaded) == originalTransactions)
        #expect(reloaded.currentBalances() == originalBalances)

        // 同一 requestID 重试：重放既有结果，不再次递增 generation，不再写备份。
        let backupFilesBeforeReplay = try fileStore.listBackups().map(\.filename)
        let replay = try await world.store.commitRestore(
            preview,
            requestID: requestID,
            fileStore: fileStore,
            cloudSyncEnabled: true,
            now: world.now
        )
        #expect(replay.isReplay)
        #expect(replay.newDatasetID == outcome.newDatasetID)
        #expect(replay.newGeneration == outcome.newGeneration)
        #expect(replay.previousDatasetID == oldDatasetID)
        #expect(replay.previousGeneration == oldGeneration)
        #expect(replay.preRestoreBackup?.filename == preMeta.filename)
        let backupFilesAfterReplay = try fileStore.listBackups().map(\.filename)
        #expect(backupFilesAfterReplay == backupFilesBeforeReplay)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(sortedTransactions(world.store) == originalTransactions)

        // 恢复后可继续记账（新 generation 继续累加；旧记录不影响）。
        let cashAfterRestore = try await world.account(named: "现金")
        let newExpense = try await world.addExpense(
            account: cashAfterRestore, amount: 500, category: "餐饮", at: world.date(2026, 6, 6, 9), note: "恢复后记账"
        )
        #expect(world.store.projection.transactionWinners[newExpense.logicalID] != nil)
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        let newRecord = try #require(world.store.recordsByID.values.first {
            $0.entityType == .transaction && $0.logicalID == newExpense.logicalID
        })
        #expect(newRecord.datasetID == outcome.newDatasetID)
        #expect(newRecord.generation == outcome.newGeneration)
        _ = tag
        _ = merchant
        _ = refund
    }

    @Test("Restore rejects corrupted checksum, forward schema, truncated JSON and invalid business data without touching the ledger; cancel writes nothing")
    @MainActor
    func restoreRejectsBadBackupsAndLeavesLedgerIntact() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World()
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        let bank = try await world.addAccount(name: "银行卡", initial: 10_000)
        _ = try await world.addExpense(account: cash, amount: 2_000, category: "餐饮", at: world.date(2026, 6, 1, 9), note: "原始")
        _ = try await world.transfer(from: cash, to: bank, amount: 1_000, at: world.date(2026, 6, 2, 10))

        let snapshot = try world.store.makeBackupData(appVersion: "1.0-test", createdAt: world.now)
        let datasetID = try #require(world.store.projection.dataset?.id)
        let generation = try #require(world.store.projection.dataset?.generation)
        let transactionsBefore = sortedTransactions(world.store)
        let balancesBefore = world.store.currentBalances()
        let repoCountBefore = await world.repository.snapshot().count

        func assertUnchanged(_ label: String) async {
            #expect(world.store.projection.dataset?.id == datasetID, "\(label)：数据集不得改变")
            #expect(world.store.projection.dataset?.generation == generation, "\(label)：generation 不得改变")
            #expect(sortedTransactions(world.store) == transactionsBefore, "\(label)：交易不得改变")
            #expect(world.store.currentBalances() == balancesBefore, "\(label)：余额不得改变")
            let repoCount = await world.repository.snapshot().count
            #expect(repoCount == repoCountBefore, "\(label)：仓库记录数不得改变")
            #expect((try? fileStore.listBackups())?.isEmpty == true, "\(label)：不得写入备份文件")
        }

        // 1) 篡改字段（checksum 失配）
        var tamperedObject = try decodeEnvelopeObject(snapshot.data)
        tamperedObject["appVersion"] = "9.9-tampered"
        let tampered = try writeJSONObject(tamperedObject)
        let tamperedPreview = world.store.prepareRestore(data: tampered, cloudSyncEnabled: false, now: world.now)
        #expect(!tamperedPreview.canRestore)
        #expect(tamperedPreview.errors.contains { $0.code == .checksumMismatch })
        #expect(tamperedPreview.errorMessage != nil)
        #expect(tamperedPreview.summary.contains("无法恢复") || tamperedPreview.summary.contains("无法读取"))
        do {
            _ = try await world.store.commitRestore(tamperedPreview, fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
            Issue.record("tampered backup must not be restorable")
        } catch let error as LedgerBackupError {
            if case .restoreNotReady = error {} else { Issue.record("expected restoreNotReady, got \(error)") }
        }
        await assertUnchanged("checksum mismatch")

        // 2) 未知前向 schema 版本
        var forwardObject = try decodeEnvelopeObject(snapshot.data)
        forwardObject["schemaVersion"] = 999
        let forward = try writeJSONObject(forwardObject)
        let forwardPreview = world.store.prepareRestore(data: forward, cloudSyncEnabled: false, now: world.now)
        #expect(!forwardPreview.canRestore)
        #expect(forwardPreview.errors.contains { $0.code == .unsupportedSchemaVersion })
        #expect(forwardPreview.errorMessage?.contains("版本") == true)
        #expect(forwardPreview.errorMessage?.contains("升级") == true)
        do {
            _ = try await world.store.commitRestore(forwardPreview, fileStore: fileStore, now: world.now)
            Issue.record("forward-schema backup must not be restorable")
        } catch let error as LedgerBackupError {
            if case .restoreNotReady = error {} else { Issue.record("expected restoreNotReady, got \(error)") }
        }
        await assertUnchanged("forward schema")

        // 3) 截断/损坏 JSON
        let truncated = snapshot.data.prefix(snapshot.data.count / 2)
        let truncatedPreview = world.store.prepareRestore(data: Data(truncated), cloudSyncEnabled: false, now: world.now)
        #expect(!truncatedPreview.canRestore)
        #expect(!truncatedPreview.errors.isEmpty)
        do {
            _ = try await world.store.commitRestore(truncatedPreview, fileStore: fileStore, now: world.now)
            Issue.record("truncated backup must not be restorable")
        } catch let error as LedgerBackupError {
            if case .restoreNotReady = error {} else { Issue.record("expected restoreNotReady, got \(error)") }
        }
        await assertUnchanged("truncated json")

        // 4) checksum 合法但业务非法（交易引用不存在的账户）— 必须靠完整性校验拒绝
        let verified = try BackupCodec.decodeAndVerify(snapshot.data)
        var records = verified.storedRecords
        let txIndex = try #require(records.firstIndex(where: { $0.entityType == .transaction }))
        var aggregate = try RecordPayloadCodec.decode(TransactionAggregate.self, from: records[txIndex].payloadData)
        aggregate.postings[0].accountID = UUID()
        records[txIndex].payloadData = try RecordPayloadCodec.encode(aggregate)
        let invalidEnvelope = try BackupCodec.makeEnvelope(
            dataset: verified.dataset,
            settings: verified.settings,
            storedRecords: records,
            appVersion: "1.0-test",
            createdAt: snapshot.metadata.createdAt
        )
        let invalidData = try BackupCodec.encode(invalidEnvelope, validate: false)
        #expect(try BackupCodec.decode(invalidData).checksum.count == 64, "封套 checksum 必须合法")
        let invalidPreview = world.store.prepareRestore(data: invalidData, cloudSyncEnabled: false, now: world.now)
        #expect(!invalidPreview.canRestore)
        #expect(!invalidPreview.errors.isEmpty)
        #expect(invalidPreview.errorMessage != nil)
        #expect(invalidPreview.errors.contains { issue in
            issue.code == .unresolvedReference || issue.code == .invalidTransaction || issue.code == .invalidPosting || issue.code == .invalidPayload
        })
        do {
            _ = try await world.store.commitRestore(invalidPreview, fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
            Issue.record("business-invalid backup must not be restorable")
        } catch let error as LedgerBackupError {
            if case .restoreNotReady = error {} else { Issue.record("expected restoreNotReady, got \(error)") }
        }
        await assertUnchanged("business invalid")

        // 5) 合法预览但“用户取消”：不调用 commit → 什么都不发生（无备份、无记录变化）。
        let validPreview = world.store.prepareRestore(data: snapshot.data, cloudSyncEnabled: true, now: world.now)
        #expect(validPreview.canRestore)
        await assertUnchanged("cancel before commit")
    }

    @Test("Restore failure keeps old ledger and pre-restore backup; retry succeeds; stale preview is rejected without writes")
    @MainActor
    func restoreFailureRetryAndStalePreview() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World()
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        _ = try await world.addExpense(account: cash, amount: 1_000, category: "餐饮", at: world.date(2026, 6, 1, 9), note: "旧状态")
        let snapshot = try world.store.makeBackupData(appVersion: "1.0-test", createdAt: world.now)

        // 备份后新增一笔，预览里作为“将被覆盖”的当前数据。
        let extra = try await world.addExpense(account: cash, amount: 500, category: "餐饮", at: world.date(2026, 6, 2, 9), note: "将被覆盖")
        let preview = world.store.prepareRestore(data: snapshot.data, cloudSyncEnabled: false, now: world.now)
        #expect(preview.canRestore)
        #expect(preview.currentCounts?.effectiveTransactionCount == 2)
        #expect(preview.backupCounts?.effectiveTransactionCount == 1)

        let oldDatasetID = try #require(world.store.projection.dataset?.id)
        let oldGeneration = try #require(world.store.projection.dataset?.generation)
        let transactionsBefore = sortedTransactions(world.store)
        let balancesBefore = world.store.currentBalances()
        let repoBefore = await world.repository.snapshot()

        // 模拟 replaceAll 失败：旧账本、内存状态、旧备份全部保留；恢复前备份已写出。
        let requestID = UUID()
        await world.repository.setFailNextReplace(true)
        do {
            _ = try await world.store.commitRestore(preview, requestID: requestID, fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
            Issue.record("replaceAll failure must surface as an error")
        } catch let error as LedgerBackupError {
            if case .saveFailed = error {} else { Issue.record("expected saveFailed, got \(error)") }
        }
        #expect(world.store.projection.dataset?.id == oldDatasetID)
        #expect(world.store.projection.dataset?.generation == oldGeneration)
        #expect(sortedTransactions(world.store) == transactionsBefore)
        #expect(world.store.currentBalances() == balancesBefore)
        let repoAfterFailure = await world.repository.snapshot()
        #expect(repoAfterFailure.count == repoBefore.count)
        #expect(repoAfterFailure.contains { $0.logicalID == extra.logicalID })
        let filesAfterFailure = try fileStore.listBackups()
        #expect(filesAfterFailure.count == 1, "失败时恢复前备份保留，旧备份不丢")
        #expect(filesAfterFailure.first?.fileKind == .preRestore)
        let failureBackupData = try fileStore.backupData(for: try #require(filesAfterFailure.first))
        let failureBackup = try BackupCodec.decodeAndVerify(failureBackupData)
        #expect(failureBackup.datasetID == oldDatasetID)
        #expect(failureBackup.storedRecords.contains { $0.logicalID == extra.logicalID })

        // 同一 requestID 重试（无故障）：成功恢复，只递增一次 generation。
        let outcome = try await world.store.commitRestore(preview, requestID: requestID, fileStore: fileStore, cloudSyncEnabled: false, now: world.now)
        #expect(!outcome.isReplay)
        #expect(outcome.newDatasetID != oldDatasetID)
        #expect(outcome.newGeneration == oldGeneration + 1)
        #expect(outcome.cloudSync == .localOnly)
        #expect(!outcome.requiresCloudSyncConfirmation)
        #expect(outcome.restoredTransactionCount == 1)
        #expect(sortedTransactions(world.store).count == 1)
        #expect(world.store.projection.transactionWinners[extra.logicalID] == nil)
        #expect(world.store.currentBalance(for: cash.id) == 99_000)
        let filesAfterSuccess = try fileStore.listBackups()
        #expect(filesAfterSuccess.filter { $0.fileKind == .preRestore }.count == 2, "失败尝试与成功尝试各保留一份恢复前备份")
        #expect(filesAfterSuccess.contains { $0.filename == outcome.preRestoreBackup?.filename })

        // 预览过期：prepare 之后账本又被修改 → 提交必须拒绝且不写盘。
        let freshPreview = world.store.prepareRestore(data: snapshot.data, cloudSyncEnabled: false, now: world.now)
        #expect(freshPreview.canRestore)
        _ = try await world.addExpense(account: try await world.account(named: "现金"), amount: 300, category: "餐饮", at: world.date(2026, 6, 3, 9), note: "预览后新增")
        let datasetBeforeStale = world.store.projection.dataset?.id
        let generationBeforeStale = world.store.projection.dataset?.generation
        let transactionsBeforeStale = sortedTransactions(world.store)
        let filesBeforeStale = try fileStore.listBackups().map(\.filename)
        do {
            _ = try await world.store.commitRestore(freshPreview, requestID: UUID(), fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
            Issue.record("stale preview must be rejected")
        } catch let error as LedgerBackupError {
            if case .stalePreview = error {} else { Issue.record("expected stalePreview, got \(error)") }
        }
        #expect(world.store.projection.dataset?.id == datasetBeforeStale)
        #expect(world.store.projection.dataset?.generation == generationBeforeStale)
        #expect(sortedTransactions(world.store) == transactionsBeforeStale)
        #expect(try fileStore.listBackups().map(\.filename) == filesBeforeStale, "过期预览被拒时不得写恢复前备份")
    }

    // MARK: Automatic backups

    @Test("Auto backup: day throttling, same-day update after data change, retention (7), manual backup survives pruning, failure keeps old backups and reports state, recovery succeeds")
    @MainActor
    func automaticBackupThrottlingRetentionAndFailure() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World(now: try {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return calendar.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 10, minute: 0))!
        }())
        let cash = try await world.addAccount(name: "现金", initial: 100_000)

        // 1) 首次有数据：创建当日自动备份。
        let r1 = world.store.performAutoBackupIfNeeded(now: world.now, fileStore: fileStore)
        #expect(r1.status == .created)
        #expect(r1.succeeded)
        let auto1 = try #require(r1.metadata)
        #expect(auto1.filename == "auto-2026-06-01.json")
        #expect(auto1.isAutomatic)
        #expect(auto1.fileKind == .automatic)
        #expect(r1.pruned.isEmpty)
        let auto1Data = try fileStore.backupData(for: auto1)
        let auto1Verified = try BackupCodec.decodeAndVerify(auto1Data)
        #expect(auto1Verified.datasetID == world.store.projection.dataset?.id)
        #expect(try fileStore.listBackups().count == 1)
        let status1 = try world.store.backupStatus(fileStore: fileStore)
        #expect(status1.latestSuccess?.filename == auto1.filename)
        #expect(status1.latestAutomatic?.filename == auto1.filename)
        #expect(status1.latestFailure == nil)
        #expect(status1.hasFailureAfterLastSuccess == false)
        #expect(status1.stateDescription == "最近备份成功")
        #expect(status1.totalByteCount == auto1.byteCount)
        #expect(status1.automaticCount == 1)

        // 2) 数据未变化 / 今日已备份：跳过，不重复写。
        let r2 = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(30), fileStore: fileStore)
        #expect(r2.status == .skippedAlreadyBackedUpToday)
        #expect(r2.metadata?.filename == auto1.filename)
        #expect(r2.status.wasSkipped)
        #expect(r2.metadata?.checksum == auto1.checksum)
        #expect(try fileStore.listBackups().count == 1)

        // 3) 同日数据变化：原子替换当日快照（文件名不变，内容更新）。
        _ = try await world.addExpense(account: cash, amount: 1_200, category: "餐饮", at: world.clock.now, note: "第一天")
        let updateAt = world.now.addingTimeInterval(60)
        let r3 = world.store.performAutoBackupIfNeeded(now: updateAt, fileStore: fileStore)
        #expect(r3.status == .updated)
        let autoUpdated = try #require(r3.metadata)
        #expect(autoUpdated.filename == auto1.filename)
        #expect(autoUpdated.checksum != auto1.checksum)
        #expect(autoUpdated.createdAt > auto1.createdAt)
        #expect(r3.previousMetadata?.filename == auto1.filename)
        #expect(r3.previousMetadata?.checksum == auto1.checksum)
        #expect(try fileStore.listBackups().map(\.filename) == [auto1.filename])
        let updatedData = try fileStore.backupData(for: autoUpdated)
        let updatedVerified = try BackupCodec.decodeAndVerify(updatedData)
        #expect(updatedVerified.storedRecords.contains { $0.entityType == .transaction })
        let r3b = world.store.performAutoBackupIfNeeded(now: updateAt.addingTimeInterval(1), fileStore: fileStore)
        #expect(r3b.status == .skippedAlreadyBackedUpToday)

        // 4) 跨日但数据未变化：跳过（不产生空转的日备份）。
        world.clock.advance(seconds: 24 * 60 * 60)
        #expect(BackupFileStore.dayKey(for: world.now, timeZoneID: "UTC") == "2026-06-02")
        let r4 = world.store.performAutoBackupIfNeeded(now: world.now, fileStore: fileStore)
        #expect(r4.status == .skippedUnchanged)
        #expect(r4.metadata?.filename == auto1.filename)
        #expect(try fileStore.listBackups().map(\.filename) == [auto1.filename])

        // 5) 新的一天数据变化：创建新日备份。
        _ = try await world.addExpense(account: cash, amount: 1_300, category: "餐饮", at: world.clock.now, note: "第二天")
        let r5 = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(5), fileStore: fileStore)
        #expect(r5.status == .created)
        #expect(r5.metadata?.filename == "auto-2026-06-02.json")
        #expect(try fileStore.listBackups().filter { $0.isAutomatic }.count == 2)

        // 6) 连续 8 天：自动备份总数达到 10，按默认保留 7 份裁剪最旧的。
        for day in 3...10 {
            world.clock.advance(seconds: 24 * 60 * 60)
            _ = try await world.addExpense(account: cash, amount: 1_000 + Int64(day), category: "餐饮", at: world.clock.now, note: "第\(day)天")
            let result = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(5), fileStore: fileStore)
            #expect(result.status == .created)
            #expect(result.metadata?.filename == "auto-2026-06-\(String(format: "%02d", day)).json")
        }
        let afterTenDays = try fileStore.listBackups()
        let automaticAfterTenDays = afterTenDays.filter { $0.isAutomatic }
        #expect(automaticAfterTenDays.count == 7)
        #expect(automaticAfterTenDays.first?.filename == "auto-2026-06-10.json")
        #expect(automaticAfterTenDays.last?.filename == "auto-2026-06-04.json")
        #expect(!automaticAfterTenDays.contains { $0.filename == "auto-2026-06-01.json" })
        #expect(!automaticAfterTenDays.contains { $0.filename == "auto-2026-06-03.json" })
        #expect(FileManager.default.fileExists(atPath: fileStore.url(forFilename: "auto-2026-06-01.json").path) == false)

        // 7) 手工备份：独立文件、带 manual 前缀，不参与自动保留清理。
        let manual = try world.store.createManualBackup(fileStore: fileStore, createdAt: world.now.addingTimeInterval(20))
        #expect(manual.metadata.fileKind == .manual)
        #expect(manual.metadata.filename.hasPrefix("manual-"))
        #expect(manual.metadata.isAutomatic == false)
        #expect(manual.metadata.checksum.count == 64)
        #expect(try fileStore.listBackups().count == 8)
        let statusWithManual = try world.store.backupStatus(fileStore: fileStore)
        #expect(statusWithManual.latestManual?.filename == manual.metadata.filename)
        #expect(statusWithManual.latestSuccess?.filename == manual.metadata.filename)
        #expect(statusWithManual.manualCount == 1)
        #expect(statusWithManual.automaticCount == 7)

        // 手工备份可读取（含校验），删除单份只删对应文件。
        let manualData = try world.store.backupFileData(manual.metadata, fileStore: fileStore)
        #expect(manualData.count == manual.metadata.byteCount)
        #expect(try world.store.backupFileURL(manual.metadata, fileStore: fileStore).lastPathComponent == manual.metadata.filename)
        try world.store.deleteBackup(manual.metadata, fileStore: fileStore)
        #expect(try fileStore.listBackups().count == 7)
        #expect(!FileManager.default.fileExists(atPath: fileStore.backupURL(for: manual.metadata).path))
        #expect(try world.store.backupStatus(fileStore: fileStore).manualCount == 0)
        // 删除不存在的备份 ID 明确报错。
        do {
            try world.store.deleteBackup(id: UUID(), fileStore: fileStore)
            Issue.record("deleting an unknown backup id must throw")
        } catch let error as LedgerBackupError {
            if case .backupFileStore = error {} else { Issue.record("expected backupFileStore error, got \(error)") }
        }

        // 8) 手动裁剪到最近 3 份自动备份（手工/恢复前备份不受影响；自动指纹状态同步）。
        let pruned = try world.store.pruneBackups(keeping: 3, fileStore: fileStore)
        #expect(pruned.count == 4)
        let afterPrune = try fileStore.listBackups().filter { $0.isAutomatic }
        #expect(afterPrune.map(\.filename) == ["auto-2026-06-10.json", "auto-2026-06-09.json", "auto-2026-06-08.json"])

        // 9) 关闭自动备份：跳过，不产生文件/不改变状态。
        let filesBeforeDisabled = try fileStore.listBackups().map(\.filename)
        try await world.store.updateSettings { $0.autoBackupEnabled = false }
        let disabled = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(30), fileStore: fileStore)
        #expect(disabled.status == .skippedDisabled)
        #expect(try fileStore.listBackups().map(\.filename) == filesBeforeDisabled)

        // 10) 重新开启：仅开关变化不算账本数据变化（今日快照仍是最新）→ 跳过；随后新增交易 → 更新今日快照。
        try await world.store.updateSettings { $0.autoBackupEnabled = true }
        let reenabledUnchanged = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(40), fileStore: fileStore)
        #expect(reenabledUnchanged.status == .skippedAlreadyBackedUpToday)
        _ = try await world.addExpense(account: cash, amount: 555, category: "餐饮", at: world.clock.now, note: "重新开启后新增")
        let reenabled = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(45), fileStore: fileStore)
        #expect(reenabled.status == .updated)
        #expect(reenabled.metadata?.filename == "auto-2026-06-10.json")
        #expect(reenabled.metadata?.filename == "auto-2026-06-10.json")

        // 11) 当前数据损坏（引用不存在账户的非法交易）：自动备份失败 → 旧备份保留、登记失败状态、不产生假成功。
        let dataset = try #require(world.store.projection.dataset)
        let validTx = try #require(world.store.transactions.first)
        var badAggregate = validTx
        badAggregate.logicalID = UUID()
        badAggregate.postings = badAggregate.postings.map { posting in
            var copy = posting
            copy.accountID = UUID()
            return copy
        }
        let badTimestamp = world.now.addingTimeInterval(100)
        let badRecord = StoredRecord(
            recordID: badAggregate.logicalID,
            logicalID: badAggregate.logicalID,
            entityType: .transaction,
            datasetID: dataset.id,
            generation: dataset.generation,
            revisionID: UUID(),
            parentRevisionID: nil,
            deviceID: "test-bad",
            createdAt: badTimestamp,
            updatedAt: badTimestamp,
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(badAggregate)
        )
        try await world.repository.commit(upserts: [badRecord], deleting: [])
        await world.store.refresh()
        let filesBeforeFailure = try fileStore.listBackups().map(\.filename)
        let failed = world.store.performAutoBackupIfNeeded(now: badTimestamp, fileStore: fileStore)
        #expect(failed.status == .failed)
        #expect(!failed.succeeded)
        #expect(failed.metadata == nil)
        #expect(failed.failureMessage != nil)
        #expect(failed.previousMetadata != nil)
        #expect(try fileStore.listBackups().map(\.filename) == filesBeforeFailure, "失败必须保留旧备份，不能删除或损坏它们")
        let failedStatus = try world.store.backupStatus(fileStore: fileStore)
        #expect(failedStatus.latestFailure != nil)
        #expect(failedStatus.hasFailureAfterLastSuccess)
        #expect(failedStatus.latestSuccess != nil, "失败不应清空最近成功记录")
        #expect(failedStatus.stateDescription.contains("失败"))
        #expect(failedStatus.latestSuccess?.filename == "auto-2026-06-10.json")

        // 12) 修复数据并继续记账后：自动备份恢复成功，失败状态不再“晚于最近成功”。
        try await world.repository.commit(upserts: [], deleting: [badRecord.recordID])
        await world.store.refresh()
        _ = try await world.addExpense(account: cash, amount: 777, category: "餐饮", at: world.clock.now, note: "修复后新增")
        let recovered = world.store.performAutoBackupIfNeeded(now: world.now.addingTimeInterval(240), fileStore: fileStore)
        #expect(recovered.status == .updated)
        #expect(recovered.metadata?.filename == "auto-2026-06-10.json")
        let recoveredStatus = try world.store.backupStatus(fileStore: fileStore)
        #expect(recoveredStatus.latestFailure != nil)
        #expect(!recoveredStatus.hasFailureAfterLastSuccess)
        #expect(recoveredStatus.stateDescription == "最近备份成功")
        #expect(recoveredStatus.latestSuccess?.checksum == recovered.metadata?.checksum)
    }

    @Test("Auto backup day key follows the reporting time zone (Asia/Shanghai), not the device/UTC calendar day")
    @MainActor
    func automaticBackupUsesReportingTimeZoneDayKey() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // 2026-06-15 23:30 UTC == 2026-06-16 07:30 Asia/Shanghai
        let instant = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 23, minute: 30))!
        let world = try await makeM1World(now: instant, timeZoneID: "Asia/Shanghai")
        #expect(world.store.settings.reportingTimeZoneID == "Asia/Shanghai")
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        _ = try await world.addExpense(account: cash, amount: 1_200, category: "餐饮", at: world.date(2026, 6, 15, 12), note: "晚间消费")

        #expect(BackupFileStore.dayKey(for: instant, timeZoneID: "Asia/Shanghai") == "2026-06-16")
        #expect(BackupFileStore.dayKey(for: instant, timeZoneID: "UTC") == "2026-06-15")

        let first = world.store.performAutoBackupIfNeeded(now: instant, fileStore: fileStore)
        #expect(first.status == .created)
        #expect(first.metadata?.filename == "auto-2026-06-16.json")
        let index1 = try fileStore.loadIndex()
        #expect(index1.lastAutomaticDayKey == "2026-06-16")

        // 同一上海自然日内（UTC 仍为 06-15）→ 跳过。
        let sameDay = world.store.performAutoBackupIfNeeded(now: instant.addingTimeInterval(60 * 60), fileStore: fileStore)
        #expect(sameDay.status == .skippedAlreadyBackedUpToday)
        #expect(try fileStore.listBackups().map(\.filename) == ["auto-2026-06-16.json"])

        // 跨越上海零点（UTC 仍为 2026-06-16）：数据变化 → 新建 06-17 的日备份。
        let nextShanghaiDay = instant.addingTimeInterval(17 * 60 * 60) // 2026-06-16 16:30 UTC == 2026-06-17 00:30 +08
        #expect(BackupFileStore.dayKey(for: nextShanghaiDay, timeZoneID: "Asia/Shanghai") == "2026-06-17")
        #expect(BackupFileStore.dayKey(for: nextShanghaiDay, timeZoneID: "UTC") == "2026-06-16")
        world.clock.now = nextShanghaiDay
        _ = try await world.addExpense(account: cash, amount: 800, category: "餐饮", at: nextShanghaiDay, note: "凌晨消费")
        let second = world.store.performAutoBackupIfNeeded(now: nextShanghaiDay.addingTimeInterval(60), fileStore: fileStore)
        #expect(second.status == .created)
        #expect(second.metadata?.filename == "auto-2026-06-17.json")
        let names = try fileStore.listBackups().map(\.filename)
        #expect(names == ["auto-2026-06-17.json", "auto-2026-06-16.json"])
    }

    @Test("Backup file store: sidecar index rebuilds from disk after loss; corrupted backup is detected, unreadable, and deletable")
    @MainActor
    func backupFileStoreIndexRebuildAndCorruptionDetection() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World()
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        _ = try await world.addExpense(account: cash, amount: 1_200, category: "餐饮", at: world.date(2026, 6, 1, 9), note: "午餐")

        let auto = world.store.performAutoBackupIfNeeded(now: world.now, fileStore: fileStore)
        #expect(auto.status == .created)
        let manual = try world.store.createManualBackup(fileStore: fileStore, createdAt: world.now.addingTimeInterval(10))
        #expect(try fileStore.listBackups().count == 2)

        // 删除 sidecar 索引 → 扫描目录重建元数据（分类/大小/校验和/自动标记）。
        try FileManager.default.removeItem(at: fileStore.indexURL)
        #expect(!FileManager.default.fileExists(atPath: fileStore.indexURL.path))
        let rebuilt = try fileStore.listBackups()
        #expect(rebuilt.count == 2)
        #expect(rebuilt.allSatisfy { $0.state == "completed" })
        let rebuiltAuto = try #require(rebuilt.first(where: { $0.filename == auto.metadata?.filename }))
        let rebuiltManual = try #require(rebuilt.first(where: { $0.filename == manual.metadata.filename }))
        #expect(rebuiltAuto.isAutomatic)
        #expect(rebuiltAuto.fileKind == .automatic)
        #expect(rebuiltManual.isAutomatic == false)
        #expect(rebuiltManual.fileKind == .manual)
        #expect(rebuiltManual.checksum == manual.metadata.checksum)
        #expect(rebuiltManual.byteCount == manual.metadata.byteCount)
        #expect(rebuiltManual.id == manual.metadata.id)
        let rebuiltIndex = try fileStore.loadIndex()
        #expect(rebuiltIndex.metadata.count == 2)
        #expect(rebuiltIndex.lastSuccessAt == rebuilt.first?.createdAt)
        let rebuiltStatus = try world.store.backupStatus(fileStore: fileStore)
        #expect(rebuiltStatus.automaticCount == 1)
        #expect(rebuiltStatus.manualCount == 1)
        #expect(rebuiltStatus.corruptedCount == 0)

        // 追加垃圾字节破坏手工备份 → 列表标为 corrupted，读取校验失败，可删除。
        let manualURL = fileStore.backupURL(for: manual.metadata)
        let handle = try FileHandle(forWritingTo: manualURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("tampered-garbage".utf8))
        try handle.close()
        let afterCorruption = try fileStore.listBackups()
        let corrupted = try #require(afterCorruption.first(where: { $0.filename == manual.metadata.filename }))
        #expect(corrupted.state == "corrupted")
        #expect(corrupted.isCorrupted)
        #expect(corrupted.isAutomatic == false)
        #expect(corrupted.byteCount == manual.metadata.byteCount + "tampered-garbage".utf8.count)
        let corruptedStatus = try world.store.backupStatus(fileStore: fileStore)
        #expect(corruptedStatus.corruptedCount == 1)
        #expect(corruptedStatus.latestSuccess?.filename == auto.metadata?.filename, "损坏文件不能算最近成功")
        #expect(corruptedStatus.latestManual == nil)
        do {
            _ = try world.store.backupFileData(corrupted, fileStore: fileStore)
            Issue.record("corrupted backup data must fail verification")
        } catch let error as LedgerBackupError {
            if case .backupFileStore = error {} else { Issue.record("expected backupFileStore error, got \(error)") }
        }
        // 损坏条目仍可被用户删除。
        try world.store.deleteBackup(corrupted, fileStore: fileStore)
        #expect(!FileManager.default.fileExists(atPath: manualURL.path))
        #expect(try fileStore.listBackups().map(\.filename) == [auto.metadata?.filename ?? ""])
        #expect(try world.store.backupStatus(fileStore: fileStore).corruptedCount == 0)
    }

    // MARK: Delete all

    @Test("Delete all: clears ledger and app-managed backups, rebuilds fresh default generation (onboarding incomplete), old generation late branch ignored, ledger remains usable, requestID replay is non-destructive")
    @MainActor
    func deleteAllClearsLedgerBackupsAndOldGeneration() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World()
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        let bank = try await world.addAccount(name: "银行卡", initial: 20_000)
        let tag = try await world.store.addTag(Tag(name: "旅行"))
        _ = try await world.addExpense(account: cash, amount: 3_000, category: "餐饮", at: world.date(2026, 6, 1, 9), note: "清空前", tagIDs: [tag.id])
        _ = try await world.transfer(from: cash, to: bank, amount: 1_000, at: world.date(2026, 6, 2, 10))

        // 自动备份 + 手工备份 + 一次恢复产生的恢复前备份（3 类本地备份都要被清空）。
        #expect(world.store.performAutoBackupIfNeeded(now: world.now, fileStore: fileStore).status == .created)
        _ = try world.store.createManualBackup(fileStore: fileStore, createdAt: world.now.addingTimeInterval(10))
        let preRestoreSnapshot = try world.store.makeBackupData(appVersion: "1.0-test", createdAt: world.now.addingTimeInterval(20))
        _ = try await world.addExpense(account: cash, amount: 400, category: "餐饮", at: world.date(2026, 6, 3, 10), note: "恢复前新增")
        let restorePreview = world.store.prepareRestore(data: preRestoreSnapshot.data, cloudSyncEnabled: true, now: world.now)
        #expect(restorePreview.canRestore)
        let restoreOutcome = try await world.store.commitRestore(
            restorePreview, requestID: UUID(), fileStore: fileStore, cloudSyncEnabled: true, now: world.now
        )
        let preRestoreFile = try #require(restoreOutcome.preRestoreBackup)
        let backupsBeforeDelete = try fileStore.listBackups()
        #expect(backupsBeforeDelete.count == 3)
        #expect(Set(backupsBeforeDelete.map(\.fileKind)) == Set([.automatic, .manual, .preRestore]))
        #expect(backupsBeforeDelete.contains { $0.filename == preRestoreFile.filename })
        #expect(world.store.transactions.count == 2)

        let previousDataset = try #require(world.store.projection.dataset)
        let repoBeforeDelete = await world.repository.snapshot()
        let oldTransactionRecords = repoBeforeDelete.filter { $0.entityType == .transaction }
        #expect(oldTransactionRecords.count >= 2)

        // MARK: 全量删除
        let deleteRequestID = UUID()
        let outcome = try await world.store.deleteAllData(
            requestID: deleteRequestID,
            fileStore: fileStore,
            cloudSyncEnabled: true,
            now: world.now,
            platformCleanup: { ["通知已取消", "Spotlight 索引与 Widget 快照已清理"] }
        )
        #expect(!outcome.isReplay)
        #expect(outcome.previousDatasetID == previousDataset.id)
        #expect(outcome.previousGeneration == previousDataset.generation)
        #expect(outcome.newDatasetID != previousDataset.id)
        #expect(outcome.newGeneration == previousDataset.generation + 1)
        #expect(outcome.recordCount == 2 + LedgerBootstrap.defaultAccountTypes().count + LedgerBootstrap.defaultAccountGroups().count + LedgerBootstrap.defaultCategories().count)
        #expect(outcome.clearedBackupCount == 3)
        #expect(outcome.clearedBackupBytes > 0)
        #expect(outcome.backupCleanupWarning == nil)
        #expect(outcome.cloudSync == .pendingCloudConfirmation)
        #expect(outcome.requiresCloudSyncConfirmation)
        #expect(outcome.cloudSyncMessage.contains("CloudKit"))
        #expect(outcome.cloudSyncMessage.contains("尚未确认"))
        #expect(outcome.message.contains("清空"))
        #expect(outcome.platformCleanupNotes == ["通知已取消", "Spotlight 索引与 Widget 快照已清理"])

        // 回到 onboarding 未完成的新空账本 + 默认类型/分组/分类 + 默认 settings。
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(world.store.projection.dataset?.parentDatasetID == previousDataset.id)
        #expect(world.store.projection.dataset?.parentGeneration == previousDataset.generation)
        #expect(world.store.transactions.isEmpty)
        #expect(world.store.accounts.isEmpty)
        #expect(world.store.tags.isEmpty)
        #expect(world.store.counterparties.isEmpty)
        #expect(world.store.projection.importBatches.isEmpty)
        let actualTypeIDs = world.store.accountTypes.map(\.id).sorted { $0.uuidString < $1.uuidString }
        let expectedTypeIDs = LedgerBootstrap.defaultAccountTypes().map(\.id).sorted { $0.uuidString < $1.uuidString }
        #expect(actualTypeIDs == expectedTypeIDs)
        #expect(world.store.accountGroups.count == LedgerBootstrap.defaultAccountGroups().count)
        #expect(world.store.categories.count == LedgerBootstrap.defaultCategories().count)
        let systemUnclassified = world.store.categories.filter(\.isSystem)
        #expect(systemUnclassified.count == 2)
        #expect(systemUnclassified.contains { $0.direction == .expense && !$0.archived })
        #expect(systemUnclassified.contains { $0.direction == .income && !$0.archived })
        #expect(world.store.settings.id == LedgerBootstrap.settingsID)
        #expect(world.store.settings.onboardingCompleted == false)
        #expect(world.store.settings.autoBackupEnabled == true)
        #expect(world.store.settings.backupRetentionCount == 7)
        #expect(world.store.settings.defaultCurrencyCode == "CNY")
        #expect(world.store.currentBalances().isEmpty)

        // 应用管理的本地备份目录被清空（自动/手工/恢复前备份 + 索引）。
        #expect(try fileStore.listBackups().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        let statusAfterDelete = try world.store.backupStatus(fileStore: fileStore)
        #expect(statusAfterDelete.backups.isEmpty)
        #expect(statusAfterDelete.latestSuccess == nil)
        #expect(statusAfterDelete.latestFailure == nil)
        #expect(statusAfterDelete.stateDescription == "尚未备份")

        // 仓库只剩新空代记录，旧代/旧业务记录均被清除。
        let repoAfterDelete = await world.repository.snapshot()
        #expect(repoAfterDelete.count == outcome.recordCount)
        #expect(repoAfterDelete.allSatisfy { $0.datasetID == outcome.newDatasetID && $0.generation == outcome.newGeneration })
        #expect(!repoAfterDelete.contains { $0.recordID == oldTransactionRecords[0].recordID })

        // 旧 generation 的迟到分支（包括旧交易 revision）写入仓库后，不得进入新投影/余额。
        let lateOldRecord = StoredRecord(
            recordID: UUID(),
            logicalID: oldTransactionRecords[0].logicalID,
            entityType: oldTransactionRecords[0].entityType,
            datasetID: oldTransactionRecords[0].datasetID,
            generation: oldTransactionRecords[0].generation,
            revisionID: UUID(),
            parentRevisionID: oldTransactionRecords[0].revisionID,
            deviceID: "late-old-device",
            createdAt: world.date(2026, 6, 4, 0),
            updatedAt: world.date(2026, 6, 4, 0),
            deletedAt: nil,
            payloadVersion: oldTransactionRecords[0].payloadVersion,
            payloadData: oldTransactionRecords[0].payloadData
        )
        try await world.repository.commit(upserts: [lateOldRecord], deleting: [])
        await world.store.refresh()
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(world.store.transactions.isEmpty, "旧 generation 记录迟到不得复活")
        #expect(world.store.projection.transactionWinners.isEmpty)
        #expect(world.store.currentBalances().isEmpty)
        #expect(world.store.recordsByID[lateOldRecord.recordID] != nil)

        // 新空账本可以继续记账（使用重建的默认类型/分类）。
        let newCash = try await world.addAccount(name: "新现金", initial: 100_000)
        let newExpense = try await world.addExpense(account: newCash, amount: 500, category: "餐饮", at: world.clock.now, note: "清空后")
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(world.store.transactions.count == 1)
        #expect(world.store.currentBalance(for: newCash.id) == 99_500)
        #expect(world.store.projection.transactionWinners[newExpense.logicalID] != nil)
        let newRecord = try #require(world.store.recordsByID.values.first { $0.entityType == .transaction && $0.logicalID == newExpense.logicalID })
        #expect(newRecord.datasetID == outcome.newDatasetID)
        #expect(newRecord.generation == outcome.newGeneration)
        #expect(world.store.settings.onboardingCompleted == false)

        // 同一 requestID 重放：不清空清空后新增的数据，不递增 generation。
        let replay = try await world.store.deleteAllData(
            requestID: deleteRequestID,
            fileStore: fileStore,
            cloudSyncEnabled: true,
            now: world.now
        )
        #expect(replay.isReplay)
        #expect(replay.newDatasetID == outcome.newDatasetID)
        #expect(replay.newGeneration == outcome.newGeneration)
        #expect(replay.previousDatasetID == previousDataset.id)
        #expect(replay.previousGeneration == previousDataset.generation)
        #expect(replay.clearedBackupCount == 0)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(world.store.transactions.count == 1, "重复的全量删除请求（同 requestID）不得再清空")
        #expect(world.store.accounts.count == 1)
        #expect(world.store.currentBalance(for: newCash.id) == 99_500)
    }

    @Test("Delete all failure keeps old ledger, in-memory projection and backups; retry with the same requestID succeeds once and remains replayable")
    @MainActor
    func deleteAllFailureKeepsOldDataAndBackups() async throws {
        let dir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileStore = BackupFileStore(directory: dir)

        let world = try await makeM1World()
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        _ = try await world.addExpense(account: cash, amount: 2_000, category: "餐饮", at: world.date(2026, 6, 1, 9), note: "保留")
        #expect(world.store.performAutoBackupIfNeeded(now: world.now, fileStore: fileStore).status == .created)
        _ = try world.store.createManualBackup(fileStore: fileStore, createdAt: world.now.addingTimeInterval(5))

        let datasetID = try #require(world.store.projection.dataset?.id)
        let generation = try #require(world.store.projection.dataset?.generation)
        let transactionsBefore = sortedTransactions(world.store)
        let balancesBefore = world.store.currentBalances()
        let repoCountBefore = await world.repository.snapshot().count
        let fileNamesBefore = try fileStore.listBackups().map(\.filename)
        #expect(fileNamesBefore.count == 2)

        let requestID = UUID()
        await world.repository.setFailNextReplace(true)
        do {
            _ = try await world.store.deleteAllData(requestID: requestID, fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
            Issue.record("replaceAll failure must surface")
        } catch let error as LedgerBackupError {
            if case .deleteAllFailed = error {} else { Issue.record("expected deleteAllFailed, got \(error)") }
        }
        #expect(world.store.projection.dataset?.id == datasetID)
        #expect(world.store.projection.dataset?.generation == generation)
        #expect(sortedTransactions(world.store) == transactionsBefore)
        #expect(world.store.currentBalances() == balancesBefore)
        #expect(world.store.accounts.count == 1)
        let repoAfterFailure = await world.repository.snapshot()
        #expect(repoAfterFailure.count == repoCountBefore)
        #expect(try fileStore.listBackups().map(\.filename) == fileNamesBefore, "失败时不得清空备份（备份只在切换成功后清理）")

        // 重试同 requestID：成功，只清空/递增一次。
        let outcome = try await world.store.deleteAllData(requestID: requestID, fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
        #expect(!outcome.isReplay)
        #expect(outcome.newGeneration == generation + 1)
        #expect(outcome.clearedBackupCount == 2)
        #expect(world.store.transactions.isEmpty)
        #expect(world.store.projection.dataset?.id == outcome.newDatasetID)
        #expect(world.store.projection.dataset?.generation == outcome.newGeneration)
        #expect(try fileStore.listBackups().isEmpty)

        // 继续记账后，同 requestID 重放仍不清空新增数据。
        let newCash = try await world.addAccount(name: "新现金", initial: 50_000)
        _ = try await world.addExpense(account: newCash, amount: 100, category: "餐饮", at: world.clock.now)
        let replay = try await world.store.deleteAllData(requestID: requestID, fileStore: fileStore, cloudSyncEnabled: true, now: world.now)
        #expect(replay.isReplay)
        #expect(replay.newDatasetID == outcome.newDatasetID)
        #expect(replay.newGeneration == outcome.newGeneration)
        #expect(world.store.transactions.count == 1)
        #expect(world.store.accounts.count == 1)
    }
}
