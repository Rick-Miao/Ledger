import Foundation

/// 云同步业务记录的唯一持久化实体类型。所有字段有默认值/可选，无关系、无唯一约束。
public enum LedgerEntityType: String, Codable, CaseIterable, Sendable {
    case dataset
    case settings
    case accountType
    case accountGroup
    case account
    case category
    case tag
    case counterparty
    case transaction
    case template
    case recurringRule
    case occurrenceEvent
    case budgetPlan
    case budgetPeriod
    case savingsGoal
    case savingsAllocation
    case importBatch
    case notificationRecord
    case syncConflict
    case backupMetadata
}

/// 与 SwiftData `LedgerRecordEntity` 一一对应的值类型 DTO；持久化层和领域层只交换它。
public struct StoredRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var recordID: UUID
    public var logicalID: UUID
    public var entityType: LedgerEntityType
    public var datasetID: UUID
    public var generation: Int64
    public var revisionID: UUID
    public var parentRevisionID: UUID?
    public var deviceID: String
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var payloadVersion: Int
    public var payloadData: Data

    public var id: UUID { recordID }

    public init(
        recordID: UUID,
        logicalID: UUID,
        entityType: LedgerEntityType,
        datasetID: UUID,
        generation: Int64,
        revisionID: UUID,
        parentRevisionID: UUID? = nil,
        deviceID: String,
        createdAt: Date,
        updatedAt: Date,
        deletedAt: Date? = nil,
        payloadVersion: Int = 1,
        payloadData: Data
    ) {
        self.recordID = recordID
        self.logicalID = logicalID
        self.entityType = entityType
        self.datasetID = datasetID
        self.generation = generation
        self.revisionID = revisionID
        self.parentRevisionID = parentRevisionID
        self.deviceID = deviceID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.payloadVersion = payloadVersion
        self.payloadData = payloadData
    }
}
