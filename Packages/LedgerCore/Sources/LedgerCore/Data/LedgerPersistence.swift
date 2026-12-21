import Foundation
import SwiftData

public enum LedgerPersistenceMode: String, Sendable {
    case cloudKit
    case localOnly
    case inMemory
}

public struct LedgerPersistenceHandle: Sendable {
    public let container: ModelContainer
    public let mode: LedgerPersistenceMode
    public let fallbackReason: String?

    public init(container: ModelContainer, mode: LedgerPersistenceMode, fallbackReason: String? = nil) {
        self.container = container
        self.mode = mode
        self.fallbackReason = fallbackReason
    }
}

public enum LedgerPersistence {
    public static let cloudContainerID = "iCloud.com.rickmiao.Ledger"
    public static let modelName = "Ledger"

    /// 应用主库。默认尝试 SwiftData + CloudKit 私有库；只有容器初始化失败时才回退到独立本地库。
    /// 不回退删除任何数据；回退原因交给同步状态 UI 展示。测试/预览 explicitly 使用内存本地库。
    public static func makeAppHandle(
        cloudKitEnabled: Bool = true,
        inMemory: Bool = false,
        storeURL: URL? = nil
    ) -> LedgerPersistenceHandle {
        let schema = Schema(versionedSchema: LedgerSchemaV1.self)
        if inMemory {
            do {
                let config = ModelConfiguration(
                    "LedgerPreview",
                    schema: schema,
                    isStoredInMemoryOnly: true,
                    allowsSave: true,
                    cloudKitDatabase: .none
                )
                let container = try ModelContainer(for: schema, configurations: [config])
                return LedgerPersistenceHandle(container: container, mode: .inMemory)
            } catch {
                fatalError("无法创建内存账本容器：\(error.localizedDescription)")
            }
        }

        let cloudError: String?
        if cloudKitEnabled {
            do {
                let config: ModelConfiguration
                if let storeURL {
                    config = ModelConfiguration("LedgerCloud", schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .private(cloudContainerID))
                } else {
                    config = ModelConfiguration("LedgerCloud", schema: schema, isStoredInMemoryOnly: false, allowsSave: true, cloudKitDatabase: .private(cloudContainerID))
                }
                let container = try ModelContainer(for: schema, configurations: [config])
                return LedgerPersistenceHandle(container: container, mode: .cloudKit)
            } catch {
                cloudError = error.localizedDescription
                // 不删库、不重建；改用独立命名的本地库，避免把未同步数据与云库混为同一文件。
            }
        } else {
            cloudError = nil
        }

        do {
            let config: ModelConfiguration
            if let storeURL {
                config = ModelConfiguration("LedgerLocal", schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .none)
            } else {
                config = ModelConfiguration("LedgerLocal", schema: schema, isStoredInMemoryOnly: false, allowsSave: true, cloudKitDatabase: .none)
            }
            let container = try ModelContainer(for: schema, configurations: [config])
            return LedgerPersistenceHandle(container: container, mode: .localOnly, fallbackReason: cloudError)
        } catch {
            fatalError("无法创建本地账本容器：\(error.localizedDescription)" + (cloudError.map { "；CloudKit 失败原因：\($0)" } ?? ""))
        }
    }

    public static func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema(versionedSchema: LedgerSchemaV1.self)
        let config = ModelConfiguration("LedgerTests", schema: schema, isStoredInMemoryOnly: true, allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }
}

/// SwiftData 持久化适配：每次操作在 actor 隔离的独立 ModelContext 中执行，失败 rollback。
public actor SwiftDataLedgerRepository: LedgerRecordRepository {
    private let modelContainer: ModelContainer

    public init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    public func fetchAll() async throws -> [StoredRecord] {
        let context = ModelContext(modelContainer)
        do {
            let entities = try context.fetch(FetchDescriptor<LedgerRecordEntity>())
            return entities.compactMap { $0.toStoredRecord() }
        } catch {
            throw LedgerRepositoryError.persistence(error.localizedDescription)
        }
    }

    public func commit(upserts: [StoredRecord], deleting: [UUID]) async throws {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        do {
            for stored in upserts {
                let targetID = stored.recordID
                var descriptor = FetchDescriptor<LedgerRecordEntity>(
                    predicate: #Predicate<LedgerRecordEntity> { $0.recordID == targetID }
                )
                descriptor.fetchLimit = 1
                if let existing = try context.fetch(descriptor).first {
                    existing.apply(stored)
                } else {
                    context.insert(LedgerRecordEntity(stored: stored))
                }
            }
            for id in deleting {
                let targetID = id
                let descriptor = FetchDescriptor<LedgerRecordEntity>(
                    predicate: #Predicate<LedgerRecordEntity> { $0.recordID == targetID }
                )
                for object in try context.fetch(descriptor) { context.delete(object) }
            }
            try context.save()
        } catch {
            context.rollback()
            throw LedgerRepositoryError.persistence(error.localizedDescription)
        }
    }

    public func replaceAll(with records: [StoredRecord]) async throws {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        do {
            let existing = try context.fetch(FetchDescriptor<LedgerRecordEntity>())
            for object in existing { context.delete(object) }
            for stored in records { context.insert(LedgerRecordEntity(stored: stored)) }
            try context.save()
        } catch {
            context.rollback()
            throw LedgerRepositoryError.persistence(error.localizedDescription)
        }
    }
}
