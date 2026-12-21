import Foundation

/// 恢复/全量清空计划的纯函数生成器。不读写 SwiftData、CloudKit 或任何持久化状态。
///
/// 约定：
/// - 新数据集 = 新 `datasetID`、`generation = 当前 generation + 1`、
///   `parentGeneration = 当前 generation`、`parentDatasetID = 当前 datasetID`、`status = .active`；
/// - 所有备份业务记录只重写 `datasetID` / `generation`，
///   保留 `recordID` / `logicalID` / `revisionID` / `parentRevisionID` / `deviceID` /
///   `createdAt` / `updatedAt` / `deletedAt` / `payloadVersion` / `payloadData` 字节不变；
/// - 额外生成新的 `Dataset` 与 `Settings` 记录（`entityType` 分别为 `.dataset` / `.settings`），
///   payload 使用共享 `RecordPayloadCodec`（毫秒日期 + sortedKeys）；
/// - `RestorePlan.records` 顺序固定为 `[datasetRecord, settingsRecord] + businessRecords`，
///   可直接交给 `LedgerRecordRepository.replaceAll(with:)` 整批替换。
///
/// **当前 generation 记录的处理**：`RestorePlan.replacesAllExistingRecords == true`，
/// repository 应在写入恢复前备份并停止写入后，整批删除/替换全部旧记录（含旧 generation），
/// 再插入 `plan.records`；失败回滚旧数据。若采用软隔离（保留旧记录供审计），旧记录不得带新
/// `datasetID` / `generation`，投影只接受活动数据集，因此旧 generation 的迟到记录不会复活。
/// 恢复不得提供未经验证的静默合并。
public enum BackupRestorePlanner {
    // MARK: - 恢复计划

    /// 由已校验备份生成整批替换的恢复计划。
    public static func makeRestorePlan(
        from backup: VerifiedBackup,
        target: BackupRestoreTarget
    ) throws -> RestorePlan {
        try validateTarget(target)
        let newGeneration = target.currentGeneration + 1
        let dataset = LedgerDataset(
            id: target.newDatasetID,
            generation: newGeneration,
            status: .active,
            createdAt: target.now,
            parentGeneration: target.currentGeneration,
            parentDatasetID: target.currentDatasetID
        )
        let datasetRecord = try makeDatasetRecord(dataset: dataset, deviceID: target.deviceID, now: target.now)
        let settingsRecord = try makeSettingsRecord(
            settings: backup.settings,
            datasetID: dataset.id,
            generation: dataset.generation,
            deviceID: target.deviceID,
            now: target.now
        )

        // 备份记录按原顺序重写 datasetID/generation；其余字段（含 payloadData 字节）原样保留。
        let businessRecords = backup.storedRecords.map { record in
            StoredRecord(
                recordID: record.recordID,
                logicalID: record.logicalID,
                entityType: record.entityType,
                datasetID: dataset.id,
                generation: dataset.generation,
                revisionID: record.revisionID,
                parentRevisionID: record.parentRevisionID,
                deviceID: record.deviceID,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt,
                deletedAt: record.deletedAt,
                payloadVersion: record.payloadVersion,
                payloadData: record.payloadData
            )
        }

        return RestorePlan(
            kind: .restoreBackup,
            dataset: dataset,
            settings: backup.settings,
            previousDatasetID: target.currentDatasetID,
            previousGeneration: target.currentGeneration,
            datasetRecord: datasetRecord,
            settingsRecord: settingsRecord,
            businessRecords: businessRecords,
            replacesAllExistingRecords: true,
            requiresPreRestoreBackup: true,
            backupChecksum: backup.checksum
        )
    }

    /// 便捷重载：显式传入当前 datasetID/generation/deviceID 等。
    public static func makeRestorePlan(
        from backup: VerifiedBackup,
        currentDatasetID: UUID,
        currentGeneration: Int64,
        deviceID: String,
        newDatasetID: UUID = UUID(),
        now: Date = Date()
    ) throws -> RestorePlan {
        try makeRestorePlan(
            from: backup,
            target: BackupRestoreTarget(
                currentDatasetID: currentDatasetID,
                currentGeneration: currentGeneration,
                deviceID: deviceID,
                newDatasetID: newDatasetID,
                now: now
            )
        )
    }

    // MARK: - 全量清空后的新 generation 空记录集

    /// 全量删除/清空后的“新 generation 空记录集”计划：只包含新的 Dataset 与 Settings 记录，
    /// `businessRecords` 为空。旧记录由 repository 清空（整批替换）或隔离到旧 generation；
    /// 不在此函数中触碰存储。
    public static func makeEmptyGenerationPlan(
        settings: LedgerSettings,
        target: BackupRestoreTarget
    ) throws -> RestorePlan {
        try validateTarget(target)
        let newGeneration = target.currentGeneration + 1
        let dataset = LedgerDataset(
            id: target.newDatasetID,
            generation: newGeneration,
            status: .active,
            createdAt: target.now,
            parentGeneration: target.currentGeneration,
            parentDatasetID: target.currentDatasetID
        )
        let datasetRecord = try makeDatasetRecord(dataset: dataset, deviceID: target.deviceID, now: target.now)
        let settingsRecord = try makeSettingsRecord(
            settings: settings,
            datasetID: dataset.id,
            generation: dataset.generation,
            deviceID: target.deviceID,
            now: target.now
        )
        return RestorePlan(
            kind: .emptyGeneration,
            dataset: dataset,
            settings: settings,
            previousDatasetID: target.currentDatasetID,
            previousGeneration: target.currentGeneration,
            datasetRecord: datasetRecord,
            settingsRecord: settingsRecord,
            businessRecords: [],
            replacesAllExistingRecords: true,
            requiresPreRestoreBackup: true,
            backupChecksum: nil
        )
    }

    /// 便捷重载：显式传入当前 datasetID/generation/deviceID 等。
    public static func makeEmptyGenerationPlan(
        settings: LedgerSettings,
        currentDatasetID: UUID,
        currentGeneration: Int64,
        deviceID: String,
        newDatasetID: UUID = UUID(),
        now: Date = Date()
    ) throws -> RestorePlan {
        try makeEmptyGenerationPlan(
            settings: settings,
            target: BackupRestoreTarget(
                currentDatasetID: currentDatasetID,
                currentGeneration: currentGeneration,
                deviceID: deviceID,
                newDatasetID: newDatasetID,
                now: now
            )
        )
    }

    // MARK: - Dataset / Settings 记录

    /// 生成一条 `entityType == .dataset` 的存储记录。
    ///
    /// 与 `LedgerStore` 约定一致：`recordID == logicalID == dataset.id`；`revisionID` 由
    /// dataset id + generation 确定性派生（同代重建幂等，跨代不同）。payload 为 `LedgerDataset` JSON。
    /// 该记录带 `datasetID == dataset.id`、`generation == dataset.generation`，可被投影引擎直接识别为活动数据集。
    public static func makeDatasetRecord(
        dataset: LedgerDataset,
        deviceID: String,
        now: Date = Date()
    ) throws -> StoredRecord {
        let revisionID = DeterministicID.uuid(
            "ledger.record.dataset.rev|\(dataset.id.uuidString.lowercased())|\(dataset.generation)"
        )
        let payload: Data
        do {
            payload = try RecordPayloadCodec.encode(dataset)
        } catch {
            throw BackupError.encodingFailed(detail: "无法编码数据集记录：\(error.localizedDescription)")
        }
        return StoredRecord(
            recordID: dataset.id,
            logicalID: dataset.id,
            entityType: .dataset,
            datasetID: dataset.id,
            generation: dataset.generation,
            revisionID: revisionID,
            parentRevisionID: nil,
            deviceID: deviceID,
            createdAt: now,
            updatedAt: now,
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: payload
        )
    }

    /// 生成一条 `entityType == .settings` 的存储记录。
    ///
    /// 与 `LedgerStore` 约定一致：`recordID == logicalID == settings.id`；`revisionID` 由
    /// datasetID + generation + settings.id 确定性派生。payload 为 `LedgerSettings` JSON。
    /// 带 `datasetID == datasetID`、`generation == generation`。
    public static func makeSettingsRecord(
        settings: LedgerSettings,
        datasetID: UUID,
        generation: Int64,
        deviceID: String,
        now: Date = Date()
    ) throws -> StoredRecord {
        let revisionID = DeterministicID.uuid(
            "ledger.record.settings.rev|\(datasetID.uuidString.lowercased())|\(generation)|\(settings.id.uuidString.lowercased())"
        )
        let payload: Data
        do {
            payload = try RecordPayloadCodec.encode(settings)
        } catch {
            throw BackupError.encodingFailed(detail: "无法编码设置记录：\(error.localizedDescription)")
        }
        return StoredRecord(
            recordID: settings.id,
            logicalID: settings.id,
            entityType: .settings,
            datasetID: datasetID,
            generation: generation,
            revisionID: revisionID,
            parentRevisionID: nil,
            deviceID: deviceID,
            createdAt: now,
            updatedAt: now,
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: payload
        )
    }

    // MARK: - Target validation

    static func validateTarget(_ target: BackupRestoreTarget) throws {
        if target.deviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw BackupError.invalidRestoreTarget("deviceID 不能为空，恢复记录需要标注写入设备")
        }
        if target.currentGeneration < 1 {
            throw BackupError.invalidRestoreTarget("当前 generation 必须 ≥ 1（收到 \(target.currentGeneration)）")
        }
        if target.currentGeneration == Int64.max {
            throw BackupError.invalidRestoreTarget("当前 generation 已达 Int64 上限，无法递增")
        }
        if target.newDatasetID == target.currentDatasetID {
            throw BackupError.invalidRestoreTarget("恢复必须使用新的 datasetID；新 datasetID 不能等于当前 datasetID")
        }
    }
}
