import Foundation

/// 纯函数投影：从记录集合推导有效数据集、实体、交易 revision 胜者、冲突与完整性结果。
/// SwiftData/CloudKit 只负责搬运记录；这里不读取数据库，便于确定性单测与故障注入。
public enum LedgerProjectionEngine {
    private struct TransactionNode {
        let record: StoredRecord
        let aggregate: TransactionAggregate
        var revisionID: UUID { record.revisionID }
        var parentRevisionID: UUID? { record.parentRevisionID }
        var logicalID: UUID { aggregate.logicalID }
    }

    public static func build(records: [StoredRecord], now: Date = Date()) -> LedgerProjection {
        var issues: [ProjectionIntegrityIssue] = []

        // 1) 选择活动数据集：最高 generation；同代取 datasetID 字符串升序（确定性）。
        let datasets = decodeDatasets(records: records, issues: &issues)
        guard let maxGeneration = datasets.map(\.generation).max() else {
            var projection = LedgerProjection()
            projection.issues = issues
            return projection
        }
        let topCandidates = datasets.filter { $0.generation == maxGeneration }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard let dataset = topCandidates.first else {
            var projection = LedgerProjection()
            projection.issues = issues
            return projection
        }
        let conflictCandidates = topCandidates.count > 1 ? topCandidates.map(\.id) : []
        if topCandidates.count > 1 {
            issues.append(ProjectionIntegrityIssue(
                id: "dataset-conflict-\(dataset.id.uuidString.lowercased())",
                logicalID: dataset.id,
                entityType: .dataset,
                message: "检测到同一 generation 的多个完整恢复/数据集候选；已按确定性规则选用其中一个，其他候选记录不会进入当前余额。请先导出备份再决定是否清理。",
                isPending: true
            ))
        }

        let activeRecords = records.filter {
            $0.datasetID == dataset.id && $0.generation == dataset.generation
        }

        // 2) 设置。
        let decodedSettings = decodeEffective(
            activeRecords, type: .settings, as: LedgerSettings.self,
            payloadID: { $0.id }, label: "设置", issues: &issues
        )
        let rawSettings: LedgerSettings
        if let preferred = decodedSettings.first(where: { $0.id == LedgerBootstrap.settingsID }) {
            rawSettings = preferred
        } else if let first = decodedSettings.first {
            rawSettings = first
        } else {
            rawSettings = LedgerSettings()
        }
        let settings = sanitize(rawSettings, issues: &issues)
        let calendar = (try? ReportingCalendar(timeZoneID: settings.reportingTimeZoneID, firstWeekday: settings.firstWeekday))
            ?? ReportingCalendar.deviceDefault(now: now)

        // 3) 非交易实体（稳定 ID，LWW + tombstone）。
        let accountTypes = decodeEffective(activeRecords, type: .accountType, as: AccountType.self, payloadID: { $0.id }, label: "账户类型", issues: &issues)
            .sorted { $0.sortOrder == $1.sortOrder ? $0.name < $1.name : $0.sortOrder < $1.sortOrder }
        let accountGroups = decodeEffective(activeRecords, type: .accountGroup, as: AccountGroup.self, payloadID: { $0.id }, label: "账户分组", issues: &issues)
            .sorted { $0.sortOrder == $1.sortOrder ? $0.name < $1.name : $0.sortOrder < $1.sortOrder }
        let accounts = decodeEffective(activeRecords, type: .account, as: Account.self, payloadID: { $0.id }, label: "账户", issues: &issues)
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let categories = decodeEffective(activeRecords, type: .category, as: Category.self, payloadID: { $0.id }, label: "分类", issues: &issues)
            .sorted { $0.direction == $1.direction ? ($0.sortOrder == $1.sortOrder ? $0.name < $1.name : $0.sortOrder < $1.sortOrder) : ($0.direction == .expense && $1.direction == .income) }
        let tags = decodeEffective(activeRecords, type: .tag, as: Tag.self, payloadID: { $0.id }, label: "标签", issues: &issues)
            .sorted { $0.sortOrder == $1.sortOrder ? $0.name < $1.name : $0.sortOrder < $1.sortOrder }
        let counterparties = decodeEffective(activeRecords, type: .counterparty, as: Counterparty.self, payloadID: { $0.id }, label: "交易对象", issues: &issues)
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        let templates = decodeEffective(activeRecords, type: .template, as: TransactionTemplate.self, payloadID: { $0.id }, label: "模板", issues: &issues)
            .sorted { $0.sortOrder == $1.sortOrder ? $0.name < $1.name : $0.sortOrder < $1.sortOrder }
        let recurringRules = decodeEffective(activeRecords, type: .recurringRule, as: RecurringRule.self, payloadID: { $0.id }, label: "周期规则", issues: &issues)
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        let occurrenceEvents = decodeEffective(activeRecords, type: .occurrenceEvent, as: OccurrenceEventPayload.self, payloadID: { _ in nil }, label: "周期实例事件", issues: &issues)
            .sorted { $0.occurredSortKey < $1.occurredSortKey }
        let budgetPlans = decodeEffective(activeRecords, type: .budgetPlan, as: BudgetPlan.self, payloadID: { $0.id }, label: "预算计划", issues: &issues)
            .sorted { $0.startAt == $1.startAt ? $0.name < $1.name : $0.startAt < $1.startAt }
        let budgetPeriods = decodeEffective(activeRecords, type: .budgetPeriod, as: BudgetPeriod.self, payloadID: { $0.id }, label: "预算周期", issues: &issues)
            .sorted { $0.startAt < $1.startAt }
        let savingsGoals = decodeEffective(activeRecords, type: .savingsGoal, as: SavingsGoal.self, payloadID: { $0.id }, label: "储蓄目标", issues: &issues)
            .sorted { $0.createdAt < $1.createdAt }
        let savingsAllocations = decodeEffective(activeRecords, type: .savingsAllocation, as: SavingsAllocation.self, payloadID: { $0.id }, label: "储蓄分配", issues: &issues)
            .sorted { $0.occurredAt < $1.occurredAt }
        let importBatches = decodeEffective(activeRecords, type: .importBatch, as: ImportBatch.self, payloadID: { $0.id }, label: "导入批次", issues: &issues)
            .sorted { $0.importedAt > $1.importedAt }
        let notificationRecords = decodeEffective(activeRecords, type: .notificationRecord, as: NotificationRecord.self, payloadID: { $0.id }, label: "通知记录", issues: &issues)
        let syncConflicts = decodeEffective(activeRecords, type: .syncConflict, as: SyncConflict.self, payloadID: { $0.id }, label: "同步冲突", issues: &issues)

        // 4) 交易 revision DAG。
        let transactionRecords = activeRecords.filter { $0.entityType == .transaction }
        let nodes = decodeTransactionNodes(transactionRecords, issues: &issues)
        let nodesByLogical = Dictionary(grouping: nodes, by: \.logicalID)
        var requestKeyToLogicalID: [String: UUID] = [:]
        for node in nodes {
            if let key = node.aggregate.idempotencyKey, !key.isEmpty {
                requestKeyToLogicalID[key] = requestKeyToLogicalID[key] ?? node.logicalID
            }
        }
        let conflictByLogical = Dictionary(syncConflicts.map { ($0.logicalID, $0) }, uniquingKeysWith: { lhs, rhs in
            lhs.detectedAt >= rhs.detectedAt ? lhs : rhs
        })

        var transactionWinners: [UUID: TransactionAggregate] = [:]
        var transactionWinnerRevisionIDs: [UUID: UUID] = [:]
        var conflicts: [TransactionConflictView] = []
        var pending: [PendingTransactionRevision] = []

        for (logicalID, group) in nodesByLogical {
            let resolution = resolveGroup(
                logicalID: logicalID,
                nodes: group,
                resolvedConflict: conflictByLogical[logicalID],
                now: now,
                issues: &issues,
                pending: &pending
            )
            if let winner = resolution.winner {
                transactionWinners[logicalID] = winner.aggregate
                transactionWinnerRevisionIDs[logicalID] = winner.revisionID
            }
            if let conflict = resolution.conflict {
                conflicts.append(conflict)
            }
        }

        conflicts.sort {
            if $0.detectedAt != $1.detectedAt { return $0.detectedAt > $1.detectedAt }
            return $0.logicalID.uuidString < $1.logicalID.uuidString
        }
        pending.sort {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.revisionID.uuidString < $1.revisionID.uuidString
        }

        // 5) 完整性审计：非法/半解析交易不得进入余额、预算或统计。
        let nonDeleted = transactionWinners.values.filter { $0.deletedAt == nil }
        let audit = TransactionIntegrityAuditor.audit(
            candidates: nonDeleted,
            accounts: accounts,
            accountTypes: accountTypes,
            categories: categories,
            tags: tags,
            counterparties: counterparties,
            now: now
        )
        issues.append(contentsOf: audit.issues)
        issues.append(contentsOf: pending.map { item in
            ProjectionIntegrityIssue(
                id: "transaction-pending-\(item.revisionID.uuidString.lowercased())",
                logicalID: item.logicalID,
                entityType: .transaction,
                revisionID: item.revisionID,
                message: item.message,
                isPending: true
            )
        })

        return LedgerProjection(
            activeDatasetID: dataset.id,
            activeGeneration: dataset.generation,
            dataset: dataset,
            datasetConflictCandidates: conflictCandidates,
            settings: settings,
            calendar: calendar,
            accountTypes: accountTypes,
            accountGroups: accountGroups,
            accounts: accounts,
            categories: categories,
            tags: tags,
            counterparties: counterparties,
            templates: templates,
            recurringRules: recurringRules,
            occurrenceEvents: occurrenceEvents,
            budgetPlans: budgetPlans,
            budgetPeriods: budgetPeriods,
            savingsGoals: savingsGoals,
            savingsAllocations: savingsAllocations,
            importBatches: importBatches,
            notificationRecords: notificationRecords,
            syncConflicts: syncConflicts,
            transactions: audit.validTransactions,
            transactionWinners: transactionWinners,
            transactionWinnerRevisionIDs: transactionWinnerRevisionIDs,
            requestKeyToLogicalID: requestKeyToLogicalID,
            invalidTransactionIDs: audit.invalidIDs,
            conflicts: conflicts,
            pendingRevisions: pending,
            issues: issues
        )
    }

    // MARK: - Transaction DAG

    private struct ResolutionResult {
        var winner: TransactionNode?
        var conflict: TransactionConflictView?
    }

    private static func resolveGroup(
        logicalID: UUID,
        nodes: [TransactionNode],
        resolvedConflict: SyncConflict?,
        now: Date,
        issues: inout [ProjectionIntegrityIssue],
        pending: inout [PendingTransactionRevision]
    ) -> ResolutionResult {
        let byRevision = Dictionary(nodes.map { ($0.revisionID, $0) }, uniquingKeysWith: { first, _ in first })

        // 从 root（parent nil）沿子边可达的节点才是连接完整的 revision。
        var children: [UUID: [UUID]] = [:]
        for node in nodes {
            if let parent = node.parentRevisionID { children[parent, default: []].append(node.revisionID) }
        }
        var connected: Set<UUID> = []
        var queue: [UUID] = nodes.filter { $0.parentRevisionID == nil }.map(\.revisionID)
        while let current = queue.popLast() {
            guard connected.insert(current).inserted else { continue }
            for child in children[current] ?? [] where !connected.contains(child) {
                queue.append(child)
            }
        }
        let connectedNodes = nodes.filter { connected.contains($0.revisionID) }
        for node in nodes where !connected.contains(node.revisionID) {
            let message: String
            if let parent = node.parentRevisionID, byRevision[parent] != nil {
                message = "revision 父子关系成环，暂不生效"
            } else {
                message = "等待父 revision 到达（同步依赖不完整），暂不生效"
            }
            pending.append(PendingTransactionRevision(
                logicalID: logicalID,
                revisionID: node.revisionID,
                parentRevisionID: node.parentRevisionID,
                createdAt: node.record.createdAt,
                message: message
            ))
        }
        guard !connectedNodes.isEmpty else { return ResolutionResult() }

        func childMap(_ subset: [TransactionNode]) -> [UUID: [UUID]] {
            var result: [UUID: [UUID]] = [:]
            for node in subset {
                if let parent = node.parentRevisionID { result[parent, default: []].append(node.revisionID) }
            }
            return result
        }

        var activeNodes = connectedNodes
        if let resolved = resolvedConflict,
           resolved.status == .resolved,
           let selectedID = resolved.selectedRevisionID,
           let selectedNode = connectedNodes.first(where: { $0.revisionID == selectedID }) {
            var ancestors: Set<UUID> = [selectedID]
            var cursor = selectedNode.parentRevisionID
            var guardCount = 0
            while let parentID = cursor, let parent = connectedNodes.first(where: { $0.revisionID == parentID }), guardCount <= nodes.count {
                ancestors.insert(parentID)
                cursor = parent.parentRevisionID
                guardCount += 1
            }
            // 被弃分支在解决时记入 conflict.revisionIDs；新到达的、从被弃分支继续派生的 revision 不在集合中，
            // 因而会重新形成多叶子并触发冲突提示，而不是被静默忽略。
            let ignored = Set(resolved.revisionIDs).subtracting(ancestors).subtracting([selectedID])
            let filtered = connectedNodes.filter { !ignored.contains($0.revisionID) }
            if !filtered.isEmpty { activeNodes = filtered }
        }

        let activeChildren = childMap(activeNodes)
        let leaves = activeNodes.filter { (activeChildren[$0.revisionID] ?? []).isEmpty }
        guard !leaves.isEmpty else { return ResolutionResult() }

        let orderedLeaves = leaves.sorted(by: revisionPreference)
        let winner = orderedLeaves[0]

        if orderedLeaves.count > 1 {
            let candidates = orderedLeaves.map { node in
                TransactionConflictCandidate(
                    revisionID: node.revisionID,
                    parentRevisionID: node.parentRevisionID,
                    createdAt: node.record.createdAt,
                    deviceID: node.record.deviceID,
                    aggregate: node.aggregate
                )
            }
            let conflict = TransactionConflictView(
                logicalID: logicalID,
                revisionIDs: orderedLeaves.map(\.revisionID),
                winnerRevisionID: winner.revisionID,
                candidates: candidates,
                detectedAt: resolvedConflict?.detectedAt ?? now
            )
            return ResolutionResult(winner: winner, conflict: conflict)
        }
        return ResolutionResult(winner: winner, conflict: nil)
    }

    /// 确定性胜出顺序：createdAt 较新优先；同一时间 tombstone 优先；再按 revisionID 字符串升序。
    private static func revisionPreference(_ lhs: TransactionNode, _ rhs: TransactionNode) -> Bool {
        if lhs.record.createdAt != rhs.record.createdAt {
            return lhs.record.createdAt > rhs.record.createdAt
        }
        let lhsDeleted = lhs.aggregate.deletedAt != nil
        let rhsDeleted = rhs.aggregate.deletedAt != nil
        if lhsDeleted != rhsDeleted { return lhsDeleted }
        return lhs.revisionID.uuidString < rhs.revisionID.uuidString
    }

    private static func decodeTransactionNodes(_ records: [StoredRecord], issues: inout [ProjectionIntegrityIssue]) -> [TransactionNode] {
        var decoded: [TransactionNode] = []
        for record in records {
            do {
                var aggregate = try RecordPayloadCodec.decode(TransactionAggregate.self, from: record.payloadData)
                guard aggregate.logicalID == record.logicalID else {
                    issues.append(ProjectionIntegrityIssue(
                        id: "transaction-mismatch-\(record.recordID.uuidString.lowercased())",
                        logicalID: record.logicalID,
                        entityType: .transaction,
                        revisionID: record.revisionID,
                        message: "交易记录 logicalID 与 payload 不一致，已忽略该 revision"
                    ))
                    continue
                }
                if aggregate.deletedAt == nil, let deletedAt = record.deletedAt {
                    aggregate.deletedAt = deletedAt
                }
                decoded.append(TransactionNode(record: record, aggregate: aggregate))
            } catch {
                issues.append(ProjectionIntegrityIssue(
                    id: "transaction-decode-\(record.recordID.uuidString.lowercased())",
                    logicalID: record.logicalID,
                    entityType: .transaction,
                    revisionID: record.revisionID,
                    message: "交易 revision 无法解码：\(error.localizedDescription)"
                ))
            }
        }

        // 同一 revisionID 的重复物理记录（自动同步可能引入）：取 updatedAt 较新者，再按 recordID 稳定排序。
        let grouped = Dictionary(grouping: decoded, by: \.revisionID)
        var result: [TransactionNode] = []
        for (_, group) in grouped {
            let sorted = group.sorted {
                if $0.record.updatedAt != $1.record.updatedAt { return $0.record.updatedAt > $1.record.updatedAt }
                return $0.record.recordID.uuidString < $1.record.recordID.uuidString
            }
            result.append(sorted[0])
        }
        return result
    }

    // MARK: - Generic effective entity decoding

    private static func decodeDatasets(records: [StoredRecord], issues: inout [ProjectionIntegrityIssue]) -> [LedgerDataset] {
        let datasetRecords = records.filter { $0.entityType == .dataset }
        let decoded = decodeEffective(datasetRecords, type: .dataset, as: LedgerDataset.self, payloadID: { $0.id }, label: "数据集", issues: &issues, requireActiveContext: false)
        var byID: [UUID: LedgerDataset] = [:]
        for dataset in decoded {
            if let existing = byID[dataset.id], existing.generation > dataset.generation { continue }
            if let existing = byID[dataset.id], existing.generation == dataset.generation,
               existing.createdAt > dataset.createdAt { continue }
            byID[dataset.id] = dataset
        }
        return Array(byID.values)
    }

    /// 每个 logicalID 选择 updatedAt 最新、revisionID 字符串升序的物理记录；tombstone 不返回。
    private static func decodeEffective<T: Decodable>(
        _ records: [StoredRecord],
        type entityType: LedgerEntityType,
        as payloadType: T.Type,
        payloadID: (T) -> UUID?,
        label: String,
        issues: inout [ProjectionIntegrityIssue],
        requireActiveContext: Bool = true
    ) -> [T] {
        let filtered = records.filter { $0.entityType == entityType }
        let grouped = Dictionary(grouping: filtered, by: \.logicalID)
        var result: [T] = []
        for (logicalID, group) in grouped {
            let chosen = group.sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.revisionID.uuidString < rhs.revisionID.uuidString
            }.first
            guard let chosen, chosen.deletedAt == nil else { continue }
            do {
                let payload = try RecordPayloadCodec.decode(payloadType, from: chosen.payloadData)
                if let id = payloadID(payload), id != logicalID {
                    issues.append(ProjectionIntegrityIssue(
                        id: "\(entityType.rawValue)-mismatch-\(chosen.recordID.uuidString.lowercased())",
                        logicalID: logicalID,
                        entityType: entityType,
                        revisionID: chosen.revisionID,
                        message: "\(label)记录 logicalID 与 payload 不一致，已忽略"
                    ))
                    continue
                }
                result.append(payload)
            } catch {
                issues.append(ProjectionIntegrityIssue(
                    id: "\(entityType.rawValue)-decode-\(chosen.recordID.uuidString.lowercased())",
                    logicalID: logicalID,
                    entityType: entityType,
                    revisionID: chosen.revisionID,
                    message: "\(label)记录无法解码：\(error.localizedDescription)"
                ))
            }
        }
        return result
    }

    private static func sanitize(_ raw: LedgerSettings, issues: inout [ProjectionIntegrityIssue]) -> LedgerSettings {
        var settings = raw
        var repaired: [String] = []
        if TimeZone(identifier: settings.reportingTimeZoneID) == nil {
            settings.reportingTimeZoneID = TimeZone.current.identifier
            repaired.append("报表时区")
        }
        if !(1...7).contains(settings.firstWeekday) {
            settings.firstWeekday = 2
            repaired.append("每周起始日")
        }
        if CurrencyCatalog.currency(for: settings.defaultCurrencyCode) == nil {
            settings.defaultCurrencyCode = CurrencyCatalog.defaultCode
            repaired.append("默认币种")
        }
        if settings.backupRetentionCount < 1 || settings.backupRetentionCount > 60 {
            settings.backupRetentionCount = 7
            repaired.append("备份保留数量")
        }
        if !repaired.isEmpty {
            issues.append(ProjectionIntegrityIssue(
                id: "settings-repaired",
                logicalID: settings.id,
                entityType: .settings,
                message: "设置中的\(repaired.joined(separator: "、"))无效，已回退到安全默认值"
            ))
        }
        return settings
    }
}

private extension OccurrenceEventPayload {
    /// 仅用于稳定排序。
    var occurredSortKey: String {
        String(format: "%020.3f|%@|%@", scheduledAt.timeIntervalSince1970, occurrenceKey, kind.rawValue)
    }
}
