import Foundation
import Testing
import SwiftData
@testable import LedgerCore

private typealias Tag = LedgerCore.Tag

@Suite("SwiftData 记录层、重启、替换与失败回滚")
@MainActor
struct PersistenceTests {
    private func fixedNow() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
    }

    private func makeStore(repository: SwiftDataLedgerRepository, clock: MutableTestClock) async -> LedgerStore {
        let store = LedgerStore(repository: repository, deviceID: "persistence-test-device", nowProvider: { clock.now })
        await store.load()
        return store
    }

    @Test("SwiftData 内存库：bootstrap 落库、账户/交易/标签写入后新 store 重载仍一致")
    func inMemoryRoundTrip() async throws {
        let clock = MutableTestClock(fixedNow())
        let container = try LedgerPersistence.makeInMemoryContainer()
        let repository = SwiftDataLedgerRepository(modelContainer: container)
        let store = await makeStore(repository: repository, clock: clock)
        #expect(store.loadError == nil)
        #expect(store.isReady)
        #expect(store.settings.onboardingCompleted == false)
        #expect(store.accountTypes.count >= 7)
        #expect(store.categories.count >= 15)
        let initialRecords = try await repository.fetchAll()
        #expect(initialRecords.count == store.accountTypes.count + store.categories.count + store.accountGroups.count + 2)

        let cashType = try #require(store.accountTypes.first(where: { $0.name == "现金" }))
        let food = try #require(store.categories.first(where: { $0.direction == .expense && $0.name == "餐饮" }))
        try await store.completeOnboarding(OnboardingSetup(defaultCurrencyCode: "CNY", reportingTimeZoneID: "UTC", firstWeekday: 2, firstAccount: nil))
        let account = Account(
            id: UUID(),
            name: "现金",
            typeID: cashType.id,
            currencyCode: "CNY",
            initialBalanceMinor: 100_000,
            openingDate: clock.now
        )
        _ = try await store.addAccount(account)
        let tag = try await store.addTag(Tag(name: "测试标签"))
        let draft = TransactionDraft(
            kind: .expense,
            occurredAt: clock.now,
            note: "持久化测试",
            tagIDs: [tag.id],
            amountMinor: 1_234,
            accountID: account.id,
            allocations: [AllocationDraft(categoryID: food.id, amountMinor: 1_234)]
        )
        let created = try await store.createTransaction(draft, requestID: UUID())
        #expect(store.currentBalance(for: account.id) == 98_766)

        // 同一容器新建 repository + store，模拟进程重启后重新加载（不重复 bootstrap）。
        let repository2 = SwiftDataLedgerRepository(modelContainer: container)
        let store2 = await makeStore(repository: repository2, clock: clock)
        #expect(store2.loadError == nil)
        #expect(store2.settings.onboardingCompleted == true)
        #expect(store2.accounts.count == 1)
        #expect(store2.tags.count == 1)
        #expect(store2.transactions.count == 1)
        #expect(store2.transactions.first?.logicalID == created.logicalID)
        #expect(store2.currentBalance(for: account.id) == 98_766)
        #expect(store2.settings.reportingTimeZoneID == "UTC")
        #expect(store2.projection.invalidTransactionIDs.isEmpty)
    }

    private func phaseOneFileStore(url: URL) async throws -> (accountID: UUID, transactionID: UUID) {
        let schema = Schema(versionedSchema: LedgerSchemaV1.self)
        let config = ModelConfiguration("LedgerPersistenceFileTest", schema: schema, url: url, allowsSave: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let repository = SwiftDataLedgerRepository(modelContainer: container)
        let clock = MutableTestClock(fixedNow())
        let store = await makeStore(repository: repository, clock: clock)
        #expect(store.loadError == nil)
        try await store.completeOnboarding(OnboardingSetup(defaultCurrencyCode: "AUD", reportingTimeZoneID: "Australia/Sydney", firstWeekday: 2, firstAccount: nil))
        let type = try #require(store.accountTypes.first(where: { $0.name == "银行卡" }))
        let account = Account(id: UUID(), name: "AUD 储蓄", typeID: type.id, currencyCode: "AUD", initialBalanceMinor: 50_000, openingDate: clock.now)
        _ = try await store.addAccount(account)
        let taxCandidates = store.categories.filter { $0.direction == .expense && $0.parentID == nil && $0.name == "购物" }
        let tax = try #require(taxCandidates.first)
        let tx = try await store.createTransaction(
            TransactionDraft(kind: .expense, occurredAt: clock.now, amountMinor: 1_500, accountID: account.id, allocations: [AllocationDraft(categoryID: tax.id, amountMinor: 1_500)]),
            requestID: UUID()
        )
        return (account.id, tx.logicalID)
    }

    private func phaseTwoReadFileStore(url: URL, accountID: UUID, transactionID: UUID) async throws {
        let schema = Schema(versionedSchema: LedgerSchemaV1.self)
        let config = ModelConfiguration("LedgerPersistenceFileTest", schema: schema, url: url, allowsSave: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let repository = SwiftDataLedgerRepository(modelContainer: container)
        let store = await makeStore(repository: repository, clock: MutableTestClock(fixedNow()))
        #expect(store.loadError == nil)
        #expect(store.settings.defaultCurrencyCode == "AUD")
        #expect(store.settings.reportingTimeZoneID == "Australia/Sydney")
        #expect(store.transactions.count == 1)
        #expect(store.transactions.first?.logicalID == transactionID)
        #expect(store.currentBalance(for: accountID) == 48_500)
        #expect(store.projection.pendingRevisions.isEmpty)
        #expect(store.projection.conflicts.isEmpty)
    }

    @Test("文件型 SwiftData store：真正落盘并在新容器重启后恢复账本")
    func fileBackedRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LedgerPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Ledger.store")
        let ids = try await phaseOneFileStore(url: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        try await phaseTwoReadFileStore(url: url, accountID: ids.accountID, transactionID: ids.transactionID)
    }

    @Test("记录仓库 upsert 同 recordID 更新、按 recordID 删除；未知类型记录被 fetch 丢弃而不是崩溃")
    func repositoryUpsertDelete() async throws {
        let container = try LedgerPersistence.makeInMemoryContainer()
        let repository = SwiftDataLedgerRepository(modelContainer: container)
        let now = fixedNow()
        let id = UUID()
        let payload = try RecordPayloadCodec.encode(Tag(id: id, name: "初始", colorHex: "#123456"))
        let record = StoredRecord(
            recordID: id, logicalID: id, entityType: .tag, datasetID: LedgerBootstrap.initialDatasetID,
            generation: 1, revisionID: UUID(), parentRevisionID: nil, deviceID: "test",
            createdAt: now, updatedAt: now, deletedAt: nil, payloadVersion: 1, payloadData: payload
        )
        try await repository.commit(upserts: [record], deleting: [])
        var fetched = try await repository.fetchAll()
        #expect(fetched.count == 1)
        #expect(fetched.first?.payloadData == payload)

        let updatedPayload = try RecordPayloadCodec.encode(Tag(id: id, name: "改名", colorHex: "#654321"))
        var updated = record
        updated.revisionID = UUID()
        updated.updatedAt = now.addingTimeInterval(10)
        updated.payloadData = updatedPayload
        try await repository.commit(upserts: [updated], deleting: [])
        fetched = try await repository.fetchAll()
        #expect(fetched.count == 1)
        #expect(fetched.first?.revisionID == updated.revisionID)
        let decodedTag = try RecordPayloadCodec.decode(Tag.self, from: fetched.first!.payloadData)
        #expect(decodedTag.name == "改名")

        try await repository.commit(upserts: [], deleting: [id])
        let afterDelete = try await repository.fetchAll()
        #expect(afterDelete.isEmpty)

        // 插入一个未知 entityTypeRaw 的物理行：不应导致 store 崩溃，投影会报告问题并忽略。
        let context = ModelContext(container)
        context.insert(LedgerRecordEntity(
            recordID: UUID(), logicalID: UUID(), entityTypeRaw: "futureEntity", datasetID: LedgerBootstrap.initialDatasetID,
            generation: 1, revisionID: UUID(), deviceID: "future", createdAt: now, updatedAt: now, payloadData: Data("{}".utf8)
        ))
        try context.save()
        let afterUnknown = try await repository.fetchAll()
        #expect(afterUnknown.isEmpty)
    }

    @Test("replaceAll 原子替换为新 dataset/generation 记录集；旧记录不再存在")
    func replaceAllAtomically() async throws {
        let container = try LedgerPersistence.makeInMemoryContainer()
        let repository = SwiftDataLedgerRepository(modelContainer: container)
        let now = fixedNow()
        let oldID = UUID()
        func tagRecord(id: UUID, name: String, dataset: UUID, generation: Int64) throws -> StoredRecord {
            StoredRecord(
                recordID: id, logicalID: id, entityType: .tag, datasetID: dataset, generation: generation,
                revisionID: UUID(), parentRevisionID: nil, deviceID: "test", createdAt: now, updatedAt: now,
                deletedAt: nil, payloadVersion: 1, payloadData: try RecordPayloadCodec.encode(Tag(id: id, name: name))
            )
        }
        try await repository.commit(upserts: [try tagRecord(id: oldID, name: "旧", dataset: UUID(), generation: 1)], deleting: [])
        let newDataset = UUID()
        let newID = UUID()
        try await repository.replaceAll(with: [try tagRecord(id: newID, name: "新", dataset: newDataset, generation: 2)])
        let fetched = try await repository.fetchAll()
        #expect(fetched.count == 1)
        #expect(fetched.first?.logicalID == newID)
        #expect(fetched.first?.datasetID == newDataset)
        #expect(fetched.first?.generation == 2)
        #expect(!fetched.contains(where: { $0.logicalID == oldID }))
    }

    @Test("InMemory 仓库 replace 失败时保留原数据集，不产生半替换")
    func inMemoryReplacementFailureKeepsOldData() async throws {
        let now = fixedNow()
        let record = StoredRecord(
            recordID: UUID(), logicalID: UUID(), entityType: .tag, datasetID: UUID(), generation: 1,
            revisionID: UUID(), parentRevisionID: nil, deviceID: "test", createdAt: now, updatedAt: now,
            payloadVersion: 1, payloadData: try RecordPayloadCodec.encode(Tag(name: "保留"))
        )
        let repository = InMemoryRecordRepository(initial: [record])
        await repository.setFailNextReplace(true)
        await #expect(throws: LedgerRepositoryError.self) {
            try await repository.replaceAll(with: [])
        }
        let afterFailure = try await repository.fetchAll()
        #expect(afterFailure.map(\.recordID) == [record.recordID])
        try await repository.replaceAll(with: [])
        let afterReplace = try await repository.fetchAll()
        #expect(afterReplace.isEmpty)
    }
}
