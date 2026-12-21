import Foundation
import Testing
@testable import LedgerCore

@Suite("M4 交易 revision、冲突、待解析与 dataset generation 投影")
@MainActor
struct ProjectionTests {
    private func syntheticRevision(
        base: TransactionAggregate,
        logicalID: UUID? = nil,
        parentRevisionID: UUID?,
        revisionID: UUID = UUID(),
        createdAt: Date,
        deviceID: String = "remote-device",
        deletedAt: Date? = nil,
        mutate: (inout TransactionAggregate) -> Void
    ) throws -> StoredRecord {
        var copy = base
        if let logicalID { copy.logicalID = logicalID }
        mutate(&copy)
        copy.createdAt = createdAt
        copy.updatedAt = createdAt
        copy.deletedAt = deletedAt
        return StoredRecord(
            recordID: revisionID,
            logicalID: copy.logicalID,
            entityType: .transaction,
            datasetID: LedgerBootstrap.initialDatasetID,
            generation: 1,
            revisionID: revisionID,
            parentRevisionID: parentRevisionID,
            deviceID: deviceID,
            createdAt: createdAt,
            updatedAt: createdAt,
            deletedAt: deletedAt,
            payloadVersion: copy.payloadVersion,
            payloadData: try RecordPayloadCodec.encode(copy)
        )
    }

    private func setExpenseAmount(_ aggregate: inout TransactionAggregate, _ minor: Int64, note: String? = nil) {
        aggregate.allocations = aggregate.allocations.map {
            Allocation(id: $0.id, categoryID: $0.categoryID, direction: .expense, currencyCode: $0.currencyCode, signedAmountMinor: minor, note: $0.note)
        }
        aggregate.postings = aggregate.postings.map {
            Posting(id: $0.id, accountID: $0.accountID, currencyCode: $0.currencyCode, signedAmountMinor: -minor, role: $0.role)
        }
        if let note { aggregate.note = note }
    }

    private func amount(_ aggregate: TransactionAggregate) -> Int64 {
        aggregate.allocations.reduce(0) { $0 + $1.signedAmountMinor }
    }

    private func seededWorld(records: [StoredRecord], now: Date) async throws -> M1World {
        let clock = MutableTestClock(now)
        let repository = InMemoryRecordRepository(initial: records)
        let store = LedgerStore(repository: repository, deviceID: "m4-test-device", nowProvider: { clock.now })
        await store.load()
        if let error = store.loadError { throw LedgerStoreError.dataIncomplete(error) }
        return M1World(store: store, repository: repository, clock: clock)
    }

    @Test("同父多分支冲突：确定性选一版计余额、不重复入账、冲突可查看并保留候选")
    func conflictingBranchesCountOnce() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let base = try await w.addExpense(account: cash, amount: 1_000, note: "原始版本")
        let snapshot = await w.repository.snapshot()
        let root = try #require(snapshot.first(where: { $0.entityType == .transaction && $0.logicalID == base.logicalID }))
        let branchA = try syntheticRevision(base: base, parentRevisionID: root.revisionID, createdAt: w.now.addingTimeInterval(60)) {
            self.setExpenseAmount(&$0, 2_000, note: "分支 A（较早）")
        }
        let branchB = try syntheticRevision(base: base, parentRevisionID: root.revisionID, createdAt: w.now.addingTimeInterval(120)) {
            self.setExpenseAmount(&$0, 3_000, note: "分支 B（较晚）")
        }
        let projection = LedgerProjectionEngine.build(records: snapshot + [branchA, branchB], now: w.now.addingTimeInterval(600))

        #expect(projection.transactions.count == 1)
        #expect(projection.conflicts.count == 1)
        let conflict = try #require(projection.conflicts.first)
        #expect(conflict.candidates.count == 2)
        #expect(conflict.winnerRevisionID == branchB.revisionID)
        #expect(projection.transactionWinnerRevisionIDs[base.logicalID] == branchB.revisionID)
        #expect(amount(try #require(projection.transactions.first)) == 3_000)
        #expect((try BalanceEngine.currentBalance(for: projection.accountsByID[cash.id]!, transactions: projection.transactions, now: w.now.addingTimeInterval(600))) == 97_000)
        #expect(Set(conflict.candidates.map(\.revisionID)) == Set([branchA.revisionID, branchB.revisionID]))
        #expect(conflict.candidates.first?.aggregate.note == "分支 B（较晚）")
    }

    @Test("确定性比较键：createdAt 相同则 tombstone 优先，再按 revisionID 升序")
    func deterministicTieBreak() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let base = try await w.addExpense(account: cash, amount: 1_000)
        let snapshot = await w.repository.snapshot()
        let root = try #require(snapshot.first(where: { $0.entityType == .transaction && $0.logicalID == base.logicalID }))
        let tie = w.now.addingTimeInterval(60)
        let edit = try syntheticRevision(base: base, parentRevisionID: root.revisionID, createdAt: tie) {
            self.setExpenseAmount(&$0, 2_000, note: "编辑")
        }
        let deletion = try syntheticRevision(base: base, parentRevisionID: root.revisionID, createdAt: tie, deletedAt: tie) {
            $0.note = "删除"
        }
        let projection = LedgerProjectionEngine.build(records: snapshot + [edit, deletion], now: w.now.addingTimeInterval(600))
        #expect(projection.conflicts.count == 1)
        #expect(projection.transactionWinnerRevisionIDs[base.logicalID] == deletion.revisionID)
        #expect(projection.transactions.isEmpty) // tombstone 生效，不进入余额
        #expect(projection.invalidTransactionIDs.isEmpty)
        #expect(projection.conflicts.first?.candidates.count == 2)
    }

    @Test("缺少父 revision 的链待解析、不参与余额；父到达后自动恢复为完整交易")
    func pendingRevisionRecovery() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let base = try await w.addExpense(account: cash, amount: 1_000)
        let snapshot = await w.repository.snapshot()
        let newLogicalID = UUID()
        let rootRevisionID = UUID()
        let child = try syntheticRevision(base: base, logicalID: newLogicalID, parentRevisionID: rootRevisionID, createdAt: w.now.addingTimeInterval(30)) {
            self.setExpenseAmount(&$0, 4_000, note: "后到 revision")
        }

        let before = LedgerProjectionEngine.build(records: snapshot + [child], now: w.now.addingTimeInterval(60))
        #expect(before.transactions.count == 1) // 仅原交易；子 revision 待解析
        #expect(before.pendingRevisions.map(\.revisionID) == [child.revisionID])
        #expect(before.transactionWinners[newLogicalID] == nil)
        #expect(before.issues.contains(where: { $0.isPending && $0.logicalID == newLogicalID }))

        let root = try syntheticRevision(base: base, logicalID: newLogicalID, parentRevisionID: nil, revisionID: rootRevisionID, createdAt: w.now) {
            self.setExpenseAmount(&$0, 1_500, note: "根 revision")
        }
        let after = LedgerProjectionEngine.build(records: snapshot + [child, root], now: w.now.addingTimeInterval(60))
        #expect(after.transactions.count == 2)
        #expect(after.pendingRevisions.isEmpty)
        #expect(after.conflicts.isEmpty)
        #expect(after.transactionWinnerRevisionIDs[newLogicalID] == child.revisionID)
        #expect(amount(try #require(after.transactionWinners[newLogicalID])) == 4_000)
        let account = try #require(after.accountsByID[cash.id])
        // 原交易 1,000 + 新交易 4,000（child 胜出）；期初 100,000 → 95,000。
        #expect((try BalanceEngine.currentBalance(for: account, transactions: after.transactions, now: w.now.addingTimeInterval(60))) == 95_000)
    }

    @Test("解决冲突保留一方；其他分支被弃且余额按保留版本；被弃分支新 revision 到达时重新报冲突")
    func resolveConflictAndReopenOnStaleBranchEdit() async throws {
        let draftWorld = try await makeM1World()
        let cash = try await draftWorld.addAccount(name: "现金", initial: 100_000)
        let base = try await draftWorld.addExpense(account: cash, amount: 1_000, note: "原始")
        let snapshot = await draftWorld.repository.snapshot()
        let root = try #require(snapshot.first(where: { $0.entityType == .transaction && $0.logicalID == base.logicalID }))
        let branchA = try syntheticRevision(base: base, parentRevisionID: root.revisionID, createdAt: draftWorld.now.addingTimeInterval(60)) {
            self.setExpenseAmount(&$0, 2_000, note: "保留 A")
        }
        let branchB = try syntheticRevision(base: base, parentRevisionID: root.revisionID, createdAt: draftWorld.now.addingTimeInterval(120)) {
            self.setExpenseAmount(&$0, 3_000, note: "B")
        }
        let w = try await seededWorld(records: snapshot + [branchA, branchB], now: draftWorld.now.addingTimeInterval(600))
        #expect(w.store.projection.conflicts.count == 1)
        let conflict = try #require(w.store.projection.conflicts.first)
        #expect(conflict.winnerRevisionID == branchB.revisionID)
        #expect(w.store.currentBalance(for: cash.id) == 97_000)
        // 首次冲突已由 store 持久化供诊断。
        #expect(w.store.projection.syncConflicts.contains(where: { $0.logicalID == base.logicalID && $0.status == .open }))

        try await w.store.resolveConflict(logicalID: base.logicalID, keeping: branchA.revisionID)
        #expect(w.store.projection.conflicts.isEmpty)
        #expect(w.store.projection.transactionWinnerRevisionIDs[base.logicalID] == branchA.revisionID)
        #expect(w.store.currentBalance(for: cash.id) == 98_000)
        #expect(w.store.projection.transactions.count == 1)
        let resolved = try #require(w.store.projection.syncConflicts.first(where: { $0.logicalID == base.logicalID }))
        #expect(resolved.status == .resolved)
        #expect(resolved.selectedRevisionID == branchA.revisionID)

        // 被弃分支上的新编辑迟到：不能直接结果覆盖，必须重新暴露冲突。
        let staleChild = try syntheticRevision(base: base, parentRevisionID: branchB.revisionID, createdAt: w.now.addingTimeInterval(30)) {
            self.setExpenseAmount(&$0, 3_500, note: "被弃分支上的新编辑")
        }
        try await w.repository.commit(upserts: [staleChild], deleting: [])
        await w.store.refresh()
        #expect(w.store.projection.conflicts.count == 1)
        #expect(Set(try #require(w.store.projection.conflicts.first).revisionIDs) == Set([branchA.revisionID, staleChild.revisionID]))
        // 仍只计一个确定性版本（较新的 staleChild）。旧分支不会导致双计。
        #expect(w.store.projection.transactions.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 96_500)
    }

    @Test("同一 revisionID 的重复物理记录去重；tombstone 与非法聚合不进入余额/统计")
    func dedupeAndInvalidExcluded() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let base = try await w.addExpense(account: cash, amount: 1_000)
        let snapshot = await w.repository.snapshot()
        let root = try #require(snapshot.first(where: { $0.entityType == .transaction && $0.logicalID == base.logicalID }))
        var duplicate = root
        duplicate.recordID = UUID()
        duplicate.updatedAt = root.updatedAt.addingTimeInterval(10)
        duplicate.payloadData = root.payloadData
        let projectionDedup = LedgerProjectionEngine.build(records: snapshot + [duplicate], now: w.now.addingTimeInterval(30))
        #expect(projectionDedup.transactions.count == 1)
        #expect(projectionDedup.conflicts.isEmpty)
        #expect((try BalanceEngine.currentBalance(for: projectionDedup.accountsByID[cash.id]!, transactions: projectionDedup.transactions, now: w.now.addingTimeInterval(30))) == 99_000)

        // 非法交易：账户不存在 / posting 与 allocation 不一致；整笔排除。
        var broken = base
        broken.allocations[0].signedAmountMinor = 999
        let brokenRecord = try syntheticRevision(base: broken, logicalID: UUID(), parentRevisionID: nil, createdAt: w.now.addingTimeInterval(200)) { _ in }
        let projectionBroken = LedgerProjectionEngine.build(records: snapshot + [brokenRecord], now: w.now.addingTimeInterval(300))
        #expect(projectionBroken.invalidTransactionIDs.contains(brokenRecord.logicalID))
        #expect(projectionBroken.transactions.count == 1)
        #expect(projectionBroken.issues.contains(where: { $0.logicalID == brokenRecord.logicalID }))
        #expect((try BalanceEngine.currentBalance(for: projectionBroken.accountsByID[cash.id]!, transactions: projectionBroken.transactions, now: w.now.addingTimeInterval(300))) == 99_000)
    }

    @Test("新 dataset generation 隔离旧代；全量删除后旧代迟到记录不复活")
    func datasetGenerationIsolation() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        _ = try await w.addExpense(account: cash, amount: 5_000)
        let oldRecords = await w.repository.snapshot()
        let oldDataset = try #require(oldRecords.compactMap { record -> LedgerDataset? in
            guard record.entityType == .dataset else { return nil }
            return try? RecordPayloadCodec.decode(LedgerDataset.self, from: record.payloadData)
        }.first)
        let newDatasetID = UUID()
        let newGeneration = oldDataset.generation + 1
        let now = w.now.addingTimeInterval(100)

        func rewrite(_ record: StoredRecord, keepRevisionIdentity: Bool) throws -> StoredRecord {
            if record.entityType == .dataset {
                let newDataset = LedgerDataset(
                    id: newDatasetID,
                    generation: newGeneration,
                    status: .active,
                    createdAt: now,
                    parentGeneration: oldDataset.generation,
                    parentDatasetID: oldDataset.id
                )
                return StoredRecord(
                    recordID: newDatasetID,
                    logicalID: newDatasetID,
                    entityType: .dataset,
                    datasetID: newDatasetID,
                    generation: newGeneration,
                    revisionID: UUID(),
                    parentRevisionID: nil,
                    deviceID: "restore-device",
                    createdAt: now,
                    updatedAt: now,
                    deletedAt: nil,
                    payloadVersion: 1,
                    payloadData: try RecordPayloadCodec.encode(newDataset)
                )
            }
            var copy = record
            copy.datasetID = newDatasetID
            copy.generation = newGeneration
            if keepRevisionIdentity {
                copy.recordID = record.recordID
            } else {
                copy.recordID = UUID()
            }
            return copy
        }

        // 新 generation 只保留 settings + 默认分类等，不包含旧交易（模拟全量删除/恢复后的空账本）。
        var newRecords: [StoredRecord] = []
        for record in oldRecords where record.entityType != .transaction {
            newRecords.append(try rewrite(record, keepRevisionIdentity: false))
        }
        let combined = oldRecords + newRecords
        let projection = LedgerProjectionEngine.build(records: combined, now: now)
        #expect(projection.activeDatasetID == newDatasetID)
        #expect(projection.activeGeneration == newGeneration)
        #expect(projection.transactions.isEmpty)
        #expect(projection.accounts.first(where: { $0.id == cash.id }) != nil)
        #expect((try BalanceEngine.currentBalance(for: projection.accountsByID[cash.id]!, transactions: projection.transactions, now: now)) == 100_000) // 期初余额仍在，旧交易不复活

        // 旧代设备迟到写入交易 revision（datasetID 仍为旧代）也不能进入当前投影。
        let oldTx = try #require(oldRecords.first(where: { $0.entityType == .transaction }))
        var lateRecord = oldTx
        lateRecord.recordID = UUID()
        lateRecord.revisionID = UUID()
        lateRecord.parentRevisionID = nil
        lateRecord.createdAt = now.addingTimeInterval(50)
        lateRecord.updatedAt = lateRecord.createdAt
        let afterLate = LedgerProjectionEngine.build(records: combined + [lateRecord], now: now.addingTimeInterval(100))
        #expect(afterLate.activeDatasetID == newDatasetID)
        #expect(afterLate.transactions.isEmpty)
        #expect(afterLate.pendingRevisions.isEmpty) // 旧 dataset 的记录直接被忽略，不混入当前代待解析列表
        #expect((try BalanceEngine.currentBalance(for: afterLate.accountsByID[cash.id]!, transactions: afterLate.transactions, now: now.addingTimeInterval(100))) == 100_000)
    }
}
