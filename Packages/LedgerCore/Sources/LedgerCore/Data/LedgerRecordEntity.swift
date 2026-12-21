import Foundation
import SwiftData

/// SwiftData + CloudKit 的单一记录实体。
///
/// CloudKit 兼容约束：全部存储属性有默认值或为可选；无关系；无唯一约束；无删除规则。
/// 业务对象由 `entityTypeRaw` + 版本化 `payloadData` 表达；交易聚合的完整性由聚合 payload 保证。
@Model
public final class LedgerRecordEntity {
    public var recordID: UUID = UUID()
    public var logicalID: UUID = UUID()
    public var entityTypeRaw: String = ""
    public var datasetID: UUID = UUID()
    public var generation: Int64 = 0
    public var revisionID: UUID = UUID()
    public var parentRevisionID: UUID?
    public var deviceID: String = ""
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var deletedAt: Date?
    public var payloadVersion: Int = 1
    public var payloadData: Data = Data()

    public init(
        recordID: UUID = UUID(),
        logicalID: UUID = UUID(),
        entityTypeRaw: String = "",
        datasetID: UUID = UUID(),
        generation: Int64 = 0,
        revisionID: UUID = UUID(),
        parentRevisionID: UUID? = nil,
        deviceID: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        payloadVersion: Int = 1,
        payloadData: Data = Data()
    ) {
        self.recordID = recordID
        self.logicalID = logicalID
        self.entityTypeRaw = entityTypeRaw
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

    public convenience init(stored: StoredRecord) {
        self.init(
            recordID: stored.recordID,
            logicalID: stored.logicalID,
            entityTypeRaw: stored.entityType.rawValue,
            datasetID: stored.datasetID,
            generation: stored.generation,
            revisionID: stored.revisionID,
            parentRevisionID: stored.parentRevisionID,
            deviceID: stored.deviceID,
            createdAt: stored.createdAt,
            updatedAt: stored.updatedAt,
            deletedAt: stored.deletedAt,
            payloadVersion: stored.payloadVersion,
            payloadData: stored.payloadData
        )
    }

    public func apply(_ stored: StoredRecord) {
        recordID = stored.recordID
        logicalID = stored.logicalID
        entityTypeRaw = stored.entityType.rawValue
        datasetID = stored.datasetID
        generation = stored.generation
        revisionID = stored.revisionID
        parentRevisionID = stored.parentRevisionID
        deviceID = stored.deviceID
        createdAt = stored.createdAt
        updatedAt = stored.updatedAt
        deletedAt = stored.deletedAt
        payloadVersion = stored.payloadVersion
        payloadData = stored.payloadData
    }

    public func toStoredRecord() -> StoredRecord? {
        guard let entityType = LedgerEntityType(rawValue: entityTypeRaw) else { return nil }
        return StoredRecord(
            recordID: recordID,
            logicalID: logicalID,
            entityType: entityType,
            datasetID: datasetID,
            generation: generation,
            revisionID: revisionID,
            parentRevisionID: parentRevisionID,
            deviceID: deviceID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            payloadVersion: payloadVersion,
            payloadData: payloadData
        )
    }
}
