import Foundation
import SwiftData

/// 当前记录 schema。所有业务实体共享单一云模型；逻辑字段由 payloadVersion 演进。
public enum LedgerSchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    public static var models: [any PersistentModel.Type] { [LedgerRecordEntity.self] }
}

public enum LedgerMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [LedgerSchemaV1.self] }
    public static var stages: [MigrationStage] { [] }
}
