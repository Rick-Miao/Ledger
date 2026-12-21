import Foundation

extension LedgerStore {
    public func notificationRecords() -> [NotificationRecord] {
        projection.notificationRecords
    }

    public func notificationRecord(forDedupKey key: String) -> NotificationRecord? {
        projection.notificationRecords.first(where: { $0.dedupKey == key })
    }

    /// 幂等记录一次通知请求（即使系统未授权也保留应用内可观察状态，不阻断核心功能）。
    /// 同 dedupKey 只维护一条 NotificationRecord；重复调用不会增加记录。
    @discardableResult
    public func recordNotificationRequest(
        dedupKey: String,
        kind: LedgerNotificationKind,
        associatedID: UUID? = nil,
        status: NotificationRequestStatus,
        detail: String? = nil
    ) async throws -> NotificationRecord {
        let existing = notificationRecord(forDedupKey: dedupKey)
        var record = existing ?? NotificationRecord(
            dedupKey: dedupKey,
            kind: kind,
            associatedID: associatedID,
            requestedAt: nowProvider(),
            status: status,
            detail: detail
        )
        record.associatedID = associatedID ?? record.associatedID
        record.requestedAt = nowProvider()
        record.status = status
        record.detail = detail
        let now = nowProvider()
        let stored = try makeEntityRecord(entityType: .notificationRecord, logicalID: record.id, payload: record, now: now)
        try await commit(upserts: [stored])
        return record
    }
}
