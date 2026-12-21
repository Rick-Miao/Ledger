import Foundation

extension LedgerStore {
    // MARK: - Rule validation / CRUD

    /// 周期规则必须金额完整，且模板引用当前均有效；任何缺失/归档引用都明确报错，不替换。
    private func validatedRecurringDraft(_ input: TransactionDraft) throws -> TransactionDraft {
        let draft = try validatedTemplateDraft(input)
        guard draft.kind == .expense || draft.kind == .income || draft.kind == .transfer else {
            throw LedgerStoreError.invalidInput("周期规则仅支持收入、支出与转账")
        }
        guard let amount = draft.amountMinor, amount > 0 else {
            throw LedgerStoreError.invalidInput("周期规则必须填写固定金额")
        }
        switch draft.kind {
        case .expense, .income:
            guard draft.allocations.allSatisfy({ ($0.amountMinor ?? 0) > 0 }) else {
                throw LedgerStoreError.invalidInput("周期规则每个分类都必须填写金额")
            }
            let sum = try draft.allocations.reduce(0) { try MoneyMath.add($0, $1.amountMinor ?? 0) }
            guard sum == amount else {
                throw LedgerStoreError.invalidInput("周期规则分类金额合计必须等于总金额")
            }
        case .transfer:
            guard let targetAmount = draft.targetAmountMinor, targetAmount > 0 else {
                throw LedgerStoreError.invalidInput("周期转账必须填写两端金额")
            }
            if let fee = draft.fee {
                guard let feeAmount = fee.amountMinor, feeAmount > 0 else {
                    throw LedgerStoreError.invalidInput("周期转账手续费必须填写金额；无手续费请关闭手续费项")
                }
                _ = feeAmount
            }
        default:
            break
        }
        return draft
    }

    private func validateRule(_ input: RecurringRule, existing: RecurringRule?) throws -> RecurringRule {
        var candidate = input
        candidate.name = try validateName(candidate.name, label: "周期规则", maxLength: 50)
        if TimeZone(identifier: candidate.timeZoneID) == nil {
            throw LedgerStoreError.invalidInput("无法识别周期规则时区")
        }
        if candidate.interval < 1 {
            throw LedgerStoreError.invalidInput("周期间隔必须至少为 1")
        }
        if let endDate = candidate.endDate, endDate < candidate.anchorDate {
            throw LedgerStoreError.invalidInput("周期结束时间不能早于起始日")
        }
        candidate.templateSnapshot = try validatedRecurringDraft(candidate.templateSnapshot)
        candidate.templateSnapshot.eventTimeZoneID = candidate.timeZoneID
        try RecurringEngine.validate(candidate)
        candidate.createdAt = existing?.createdAt ?? nowProvider()
        candidate.updatedAt = nowProvider()
        if let existing {
            candidate.id = existing.id
        }
        return candidate
    }

    @discardableResult
    public func createRecurringRule(_ rule: RecurringRule) async throws -> RecurringRule {
        var candidate = rule
        if candidate.id == UUID() { candidate.id = UUID() }
        if projection.recurringRules.contains(where: { $0.id == candidate.id }) {
            throw LedgerStoreError.invalidInput("周期规则 ID 已存在，请重试")
        }
        candidate = try validateRule(candidate, existing: nil)
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .recurringRule, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    /// 修改规则只改变未来 occurrence key；既往交易与已生成结果不受影响；旧 pending 保留当时模板快照。
    @discardableResult
    public func updateRecurringRule(_ rule: RecurringRule) async throws -> RecurringRule {
        guard let existing = projection.recurringRules.first(where: { $0.id == rule.id }) else {
            throw LedgerStoreError.notFound("周期规则")
        }
        let candidate = try validateRule(rule, existing: existing)
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .recurringRule, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func setRecurringRuleEnabled(id: UUID, enabled: Bool) async throws {
        guard var rule = projection.recurringRules.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("周期规则")
        }
        guard rule.isEnabled != enabled else { return }
        rule.isEnabled = enabled
        rule.updatedAt = nowProvider()
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .recurringRule, logicalID: id, payload: rule, now: now)
        try await commit(upserts: [record])
    }

    /// 删除规则只 tombstone 规则定义；历史事件与已生成交易全部保留。
    public func deleteRecurringRule(id: UUID) async throws {
        guard let rule = projection.recurringRules.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("周期规则")
        }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .recurringRule, logicalID: id, payload: rule, now: now, deletedAt: now)
        try await commit(upserts: [record])
    }

    // MARK: - Occurrence transaction / event builders

    private func makeOccurrenceEventRecord(_ event: OccurrenceEventPayload, now: Date) throws -> StoredRecord {
        let eventID = RecurringEngine.occurrenceEventID(forOccurrenceKey: event.occurrenceKey, kind: event.kind)
        return try makeEntityRecord(entityType: .occurrenceEvent, logicalID: eventID, payload: event, now: now)
    }

    /// 尝试为到期实例生成交易 + result 事件；若交易已存在（崩溃恢复/跨设备已生成），只补 result 事件。
    /// 返回记录与实际创建的交易（已有则返回既有交易，created=false）。
    private func buildOccurrence(
        ruleID: UUID,
        ruleName: String,
        snapshot: TransactionDraft,
        timeZoneID: String,
        occurrenceKey: String,
        scheduledAt: Date,
        logicalID: UUID,
        autoGenerated: Bool,
        now: Date
    ) throws -> (records: [StoredRecord], transaction: TransactionAggregate, created: Bool) {
        // 同一 occurrence key 已有任意有效/已删除交易：绝不创建第二笔。
        let sameKey = projection.transactionWinners.values
            .filter { $0.occurrenceKey == occurrenceKey }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.logicalID.uuidString < $1.logicalID.uuidString
            }
        let existing = projection.transactionWinners[logicalID] ?? sameKey.first
        if let existing {
            let event = OccurrenceEventPayload(
                ruleID: ruleID,
                ruleName: ruleName,
                occurrenceKey: occurrenceKey,
                scheduledAt: scheduledAt,
                kind: .result,
                transactionID: existing.logicalID,
                autoGenerated: autoGenerated,
                recordedAt: now
            )
            let record = try makeOccurrenceEventRecord(event, now: now)
            return ([record], existing, false)
        }

        var draft = snapshot
        draft.occurredAt = scheduledAt
        draft.eventTimeZoneID = timeZoneID
        draft.source = .recurring
        draft.templateID = nil
        let context = makeValidationContext(now: now)
        let aggregate = try TransactionValidator.build(
            draft: draft,
            logicalID: logicalID,
            existing: nil,
            idempotencyKey: "recurring|\(occurrenceKey)",
            occurrenceKey: occurrenceKey,
            recurringRuleID: ruleID,
            context: context
        )
        let txRecord = try makeTransactionRecord(aggregate: aggregate, parentRevisionID: nil, now: now)
        let event = OccurrenceEventPayload(
            ruleID: ruleID,
            ruleName: ruleName,
            occurrenceKey: occurrenceKey,
            scheduledAt: scheduledAt,
            kind: .result,
            transactionID: logicalID,
            autoGenerated: autoGenerated,
            recordedAt: now
        )
        let eventRecord = try makeOccurrenceEventRecord(event, now: now)
        return ([txRecord, eventRecord], aggregate, true)
    }

    // MARK: - Catch-up processing

    public var pendingRecurringOccurrences: [OccurrenceView] {
        RecurringEngine.pending(in: RecurringEngine.merge(projection.occurrenceEvents))
    }

    public func occurrenceViews(ruleID: UUID? = nil) -> [OccurrenceView] {
        var events = projection.occurrenceEvents
        if let ruleID { events = events.filter { $0.ruleID == ruleID } }
        return RecurringEngine.merge(events)
    }

    public func nextRecurringOccurrence(ruleID: UUID, after date: Date? = nil) throws -> RecurringOccurrence? {
        guard let rule = projection.recurringRules.first(where: { $0.id == ruleID }) else {
            throw LedgerStoreError.notFound("周期规则")
        }
        return try RecurringEngine.nextOccurrence(after: date ?? nowProvider(), rule: rule)
    }

    /// 启动/回前台/后台机会调用：对到期实例补算，自动模式生成交易，仅提醒模式产生 pending；绝不生成未来交易。
    /// 每规则单次最多 maxPerRule 条并报告剩余；跨设备重复由 occurrence key/确定性 ID 防重。
    @discardableResult
    public func processRecurringDue(
        now: Date? = nil,
        maxPerRule: Int = RecurringEngine.defaultMaxPerRun,
        ruleID: UUID? = nil
    ) async throws -> [RecurringRunSummary] {
        let at = now ?? nowProvider()
        let rules = projection.recurringRules
            .filter { ruleID == nil || $0.id == ruleID }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        var summaries: [RecurringRunSummary] = []

        for rule in rules {
            let events = projection.occurrenceEvents.filter { $0.ruleID == rule.id }
            let plan: RecurringRunPlan
            do {
                plan = try RecurringEngine.plan(for: rule, events: events, through: at, maxPerRun: maxPerRule, now: at)
            } catch {
                let summary = RecurringRunSummary(
                    ruleID: rule.id,
                    ruleName: rule.name,
                    errorCount: 1,
                    messages: ["周期规则无法补算：\(error.localizedDescription)"],
                    ranAt: at
                )
                summaries.append(summary)
                continue
            }
            guard rule.isEnabled else {
                summaries.append(RecurringRunSummary(
                    ruleID: rule.id,
                    ruleName: rule.name,
                    messages: plan.messages.isEmpty ? ["规则已停用，未执行补算。"] : plan.messages,
                    ranAt: at
                ))
                continue
            }

            var records: [StoredRecord] = []
            var createdCount = 0
            var newPendingCount = 0
            var newErrorCount = 0
            var messages = plan.messages

            for action in plan.actions {
                switch action.kind {
                case .autoGenerate:
                    do {
                        let result = try buildOccurrence(
                            ruleID: rule.id,
                            ruleName: rule.name,
                            snapshot: rule.templateSnapshot,
                            timeZoneID: rule.timeZoneID,
                            occurrenceKey: action.occurrenceKey,
                            scheduledAt: action.scheduledAt,
                            logicalID: action.deterministicTransactionID,
                            autoGenerated: true,
                            now: at
                        )
                        records.append(contentsOf: result.records)
                        if result.created { createdCount += 1 }
                    } catch {
                        let message = "「\(rule.name)」的实例未能自动生成：\(error.localizedDescription)"
                        var errorEvent = RecurringEngine.event(
                            for: rule,
                            action: action,
                            kind: .error,
                            message: message,
                            recordedAt: at
                        )
                        errorEvent.templateSnapshot = rule.templateSnapshot
                        records.append(try makeOccurrenceEventRecord(errorEvent, now: at))
                        newErrorCount += 1
                        messages.append(message)
                    }
                case .remindPending:
                    let eventID = RecurringEngine.occurrenceEventID(forOccurrenceKey: action.occurrenceKey, kind: .pending)
                    if let existing = latestLocalRecord(entityType: .occurrenceEvent, logicalID: eventID), existing.deletedAt == nil {
                        continue
                    }
                    var event = RecurringEngine.event(
                        for: rule,
                        action: action,
                        kind: .pending,
                        recordedAt: at
                    )
                    event.templateSnapshot = rule.templateSnapshot
                    records.append(try makeOccurrenceEventRecord(event, now: at))
                    newPendingCount += 1
                }
            }

            if !records.isEmpty {
                try await commit(upserts: records)
            }
            let summary = RecurringRunSummary(
                ruleID: rule.id,
                ruleName: rule.name,
                processedFrom: plan.processedFrom,
                processedThrough: plan.processedThrough,
                createdCount: createdCount,
                pendingCount: plan.existingPending.count + newPendingCount,
                skippedCount: plan.skippedCount,
                errorCount: plan.errors.count + newErrorCount,
                remainingCount: plan.remainingCount,
                messages: messages,
                ranAt: at
            )
            summaries.append(summary)
        }

        lastRecurringRuns = summaries
        lastRecurringRunAt = at
        return summaries
    }

    // MARK: - Confirm / skip / retry

    /// 确认仅提醒模式的待处理实例：以 pending 时的模板快照入账，不绕过统一校验；成功写 result 事件。
    @discardableResult
    public func confirmPendingOccurrence(occurrenceKey: String, requestID: UUID? = nil) async throws -> TransactionAggregate {
        _ = requestID
        let matchingEvents = projection.occurrenceEvents.filter { $0.occurrenceKey == occurrenceKey }
        guard !matchingEvents.isEmpty else { throw LedgerStoreError.notFound("待确认的周期实例") }
        let view = RecurringEngine.merge(matchingEvents).first(where: { $0.occurrenceKey == occurrenceKey })
        if let view, view.status == .autoGenerated || view.status == .confirmed {
            if let txID = view.transactionID, let existing = projection.transactionWinners[txID] {
                return existing
            }
            throw LedgerStoreError.notFound("该实例对应的交易")
        }
        if let view, view.status == .skipped {
            throw LedgerStoreError.notAllowed("该实例已跳过，不能确认生成；如需入账请手动记一笔或重新创建周期规则")
        }
        guard let pending = matchingEvents
            .filter({ $0.kind == .pending })
            .sorted(by: { $0.recordedAt > $1.recordedAt })
            .first else {
            throw LedgerStoreError.notAllowed("该实例当前不是待确认状态")
        }
        let rule = projection.recurringRules.first(where: { $0.id == pending.ruleID })
        guard let snapshot = pending.templateSnapshot ?? rule?.templateSnapshot else {
            throw LedgerStoreError.dataIncomplete("待确认实例缺少规则快照，无法生成交易；请跳过后重新创建规则")
        }
        let now = nowProvider()
        guard pending.scheduledAt <= now else {
            throw LedgerStoreError.invalidInput("该周期实例尚未到期，不能提前入账")
        }
        let logicalID = RecurringEngine.transactionID(forOccurrenceKey: occurrenceKey)
        let timeZoneID = rule?.timeZoneID ?? projection.settings.reportingTimeZoneID
        let result = try buildOccurrence(
            ruleID: pending.ruleID,
            ruleName: pending.ruleName,
            snapshot: snapshot,
            timeZoneID: timeZoneID,
            occurrenceKey: occurrenceKey,
            scheduledAt: pending.scheduledAt,
            logicalID: logicalID,
            autoGenerated: false,
            now: now
        )
        try await commit(upserts: result.records)
        guard let winner = projection.transactionWinners[result.transaction.logicalID] else {
            throw LedgerStoreError.dataIncomplete("确认后无法投影交易")
        }
        return winner
    }

    /// 跳过某实例（可为 pending 或未来下一次）：持久化 skip 事件，后续补算/其他设备不再创建。
    public func skipOccurrence(occurrenceKey: String, requestID: UUID? = nil) async throws {
        _ = requestID
        let existingView = RecurringEngine.merge(projection.occurrenceEvents.filter { $0.occurrenceKey == occurrenceKey })
            .first(where: { $0.occurrenceKey == occurrenceKey })
        if existingView?.status == .skipped { return }
        if let existingView, existingView.status == .autoGenerated || existingView.status == .confirmed {
            throw LedgerStoreError.notAllowed("该实例已生成交易，不能跳过；如不需要可删除对应交易")
        }
        let eventID = RecurringEngine.occurrenceEventID(forOccurrenceKey: occurrenceKey, kind: .skip)
        if let local = latestLocalRecord(entityType: .occurrenceEvent, logicalID: eventID), local.deletedAt == nil {
            return
        }
        guard let ruleID = RecurringEngine.ruleID(fromOccurrenceKey: occurrenceKey),
              let scheduledAt = RecurringEngine.scheduledAt(fromOccurrenceKey: occurrenceKey) else {
            throw LedgerStoreError.invalidInput("无效的周期实例 key")
        }
        let rule = projection.recurringRules.first(where: { $0.id == ruleID })
        let occurrence = RecurringOccurrence(ruleID: ruleID, index: 0, scheduledAt: scheduledAt)
        let now = nowProvider()
        let event: OccurrenceEventPayload
        if let rule {
            event = RecurringEngine.event(for: rule, occurrence: occurrence, kind: .skip, recordedAt: now)
        } else {
            event = OccurrenceEventPayload(
                ruleID: ruleID,
                ruleName: existingView?.ruleName ?? "已删除的周期规则",
                occurrenceKey: occurrenceKey,
                scheduledAt: scheduledAt,
                kind: .skip,
                recordedAt: now
            )
        }
        let record = try makeEntityRecord(entityType: .occurrenceEvent, logicalID: eventID, payload: event, now: now)
        try await commit(upserts: [record])
    }

    /// 跳过下一次尚未生成/未确认的实例；返回实际被跳过的实例。
    @discardableResult
    public func skipNextRecurringOccurrence(ruleID: UUID) async throws -> OccurrenceView {
        guard let rule = projection.recurringRules.first(where: { $0.id == ruleID }) else {
            throw LedgerStoreError.notFound("周期规则")
        }
        let now = nowProvider()
        var cursor = now
        for _ in 0..<1_000 {
            guard let next = try RecurringEngine.nextOccurrence(after: cursor, rule: rule) else {
                throw LedgerStoreError.notFound("未来周期实例")
            }
            let view = RecurringEngine.merge(projection.occurrenceEvents.filter { $0.occurrenceKey == next.occurrenceKey })
                .first(where: { $0.occurrenceKey == next.occurrenceKey })
            if view?.status == .skipped || view?.status == .autoGenerated || view?.status == .confirmed {
                cursor = next.scheduledAt
                continue
            }
            try await skipOccurrence(occurrenceKey: next.occurrenceKey)
            if let after = RecurringEngine.merge(projection.occurrenceEvents.filter { $0.occurrenceKey == next.occurrenceKey }).first {
                return after
            }
        }
        throw LedgerStoreError.invalidInput("下一次实例不可跳过，请检查周期规则")
    }

    /// 规则修复后的显式重试：清除该规则已记录的 error 事件，再补算一次。不会自动覆盖 result/skip/pending。
    @discardableResult
    public func retryFailedRecurringOccurrences(ruleID: UUID) async throws -> [RecurringRunSummary] {
        guard projection.recurringRules.contains(where: { $0.id == ruleID }) else {
            throw LedgerStoreError.notFound("周期规则")
        }
        let now = nowProvider()
        var tombstones: [StoredRecord] = []
        for event in projection.occurrenceEvents where event.ruleID == ruleID && event.kind == .error {
            let eventID = RecurringEngine.occurrenceEventID(forOccurrenceKey: event.occurrenceKey, kind: .error)
            tombstones.append(try makeEntityRecord(entityType: .occurrenceEvent, logicalID: eventID, payload: event, now: now, deletedAt: now))
        }
        if !tombstones.isEmpty {
            try await commit(upserts: tombstones)
        }
        return try await processRecurringDue(now: now, ruleID: ruleID)
    }
}
