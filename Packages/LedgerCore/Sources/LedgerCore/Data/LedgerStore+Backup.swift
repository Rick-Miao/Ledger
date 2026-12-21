import Foundation

// MARK: - 备份/恢复公共常量与小类型

public enum LedgerBackupDefaults {
    /// 与工程 MARKETING_VERSION 保持一致（备份封套 appVersion；调用方也可显式传入）。
    public static let appVersion = "1.0"
    /// 自动备份默认保留最近 7 份日备份（实际以 `settings.backupRetentionCount` 为准）。
    public static let automaticRetentionCount = 7
}

/// 云端传播状态：本服务只操作本机存储，无法确认 CloudKit / 其他设备是否已同步。
public enum BackupCloudPropagationState: String, Codable, Sendable {
    /// 未启用 iCloud 同步：仅本机生效。
    case localOnly
    /// 已在本机完成新 generation 切换；CloudKit 异步传播/云端切换尚未确认。
    case pendingCloudConfirmation

    public var title: String {
        switch self {
        case .localOnly: return "仅本机完成（未启用 iCloud 同步）"
        case .pendingCloudConfirmation: return "本机已完成，云端同步待确认"
        }
    }

    public var isConfirmed: Bool { false }
}

public enum LedgerBackupError: Error, LocalizedError, Equatable, Sendable {
    case notReady
    case backupFailed(String)
    case restoreNotReady(String)
    case stalePreview(String)
    case preRestoreBackupFailed(String)
    case invalidRestoreTarget(String)
    case restoreFailed(String)
    case saveFailed(String)
    case deleteAllFailed(String)
    case backupFileStore(String)

    public var errorDescription: String? {
        switch self {
        case .notReady:
            return "账本尚未加载完成，请稍后重试。"
        case .backupFailed(let detail):
            return "生成备份失败：\(detail)"
        case .restoreNotReady(let detail):
            return "无法恢复：\(detail)"
        case .stalePreview(let detail):
            return "恢复预览已过期：\(detail) 尚未写入任何数据。"
        case .preRestoreBackupFailed(let detail):
            return "写入恢复前备份失败，未执行恢复：\(detail)"
        case .invalidRestoreTarget(let detail):
            return "无法生成恢复计划：\(detail)"
        case .restoreFailed(let detail):
            return "恢复失败：\(detail)"
        case .saveFailed(let detail):
            return "恢复失败，原账本未改变：\(detail)"
        case .deleteAllFailed(let detail):
            return "全量删除失败，原账本未改变：\(detail)"
        case .backupFileStore(let detail):
            return "本地备份文件操作失败：\(detail)"
        }
    }
}

/// 自动备份运行状态。
public enum AutomaticBackupStatus: String, Codable, Sendable {
    /// 首次（或新的一天）写入自动备份。
    case created
    /// 同一报表自然日数据变化：原子替换当日快照。
    case updated
    /// 设置 `autoBackupEnabled == false`：跳过。
    case skippedDisabled
    /// 数据自上次自动备份以来没有变化：跳过，不产生新快照。
    case skippedUnchanged
    /// 今日自动快照已是当前数据：跳过。
    case skippedAlreadyBackedUpToday
    /// 账本尚未加载/没有数据集：跳过。
    case skippedNoData
    /// 生成或写入失败：保留旧备份、登记失败状态，不把未完成标为已备份。
    case failed

    public var didWrite: Bool { self == .created || self == .updated }
    public var wasSkipped: Bool {
        switch self {
        case .skippedDisabled, .skippedUnchanged, .skippedAlreadyBackedUpToday, .skippedNoData: return true
        default: return false
        }
    }
}

/// `performAutoBackupIfNeeded` 的结果。
public struct BackupRunResult: Equatable, Sendable {
    public var status: AutomaticBackupStatus
    /// 成功时：本次（或今日已存在）的自动备份；失败时为 nil。
    public var metadata: BackupMetadata?
    /// 运行前的最近一份自动备份（失败时用于证明旧备份仍在）。
    public var previousMetadata: BackupMetadata?
    public var failureMessage: String?
    public var occurredAt: Date
    public var isAutomatic: Bool
    public var pruned: [BackupMetadata]
    public var fingerprint: String?

    public init(
        status: AutomaticBackupStatus,
        metadata: BackupMetadata? = nil,
        previousMetadata: BackupMetadata? = nil,
        failureMessage: String? = nil,
        occurredAt: Date,
        isAutomatic: Bool = true,
        pruned: [BackupMetadata] = [],
        fingerprint: String? = nil
    ) {
        self.status = status
        self.metadata = metadata
        self.previousMetadata = previousMetadata
        self.failureMessage = failureMessage
        self.occurredAt = occurredAt
        self.isAutomatic = isAutomatic
        self.pruned = pruned
        self.fingerprint = fingerprint
    }

    /// 本次机会是否未失败（含按策略跳过）；只有 `status.didWrite` 才表示真正写出了新/更新的快照。
    public var succeeded: Bool { status != .failed }

    public var message: String {
        switch status {
        case .created: return "已创建自动备份（\(metadata?.filename ?? "")，\(metadata?.byteCount ?? 0) 字节）"
        case .updated: return "数据已变化，已更新今日自动备份（\(metadata?.filename ?? "")）"
        case .skippedDisabled: return "自动备份已关闭，未备份。"
        case .skippedUnchanged: return "数据较上次自动备份没有变化，已跳过。"
        case .skippedAlreadyBackedUpToday: return "今日自动备份已是最新，已跳过。"
        case .skippedNoData: return "账本尚未加载或没有可备份的数据，已跳过。"
        case .failed: return "自动备份失败：\(failureMessage ?? "未知错误")；旧备份保持不变。"
        }
    }
}

/// 恢复预览（只读；不写账本、不写备份文件）。
public struct RestorePreview: Equatable, Sendable {
    public var sourceName: String?
    public var byteCount: Int
    public var preparedAt: Date
    /// 调用方传入的 iCloud 同步状态（true 时预览/结果会提示同步影响与待确认）。
    public var cloudSyncEnabled: Bool
    /// 全部问题（error / warning，中文）。损坏、前向版本、业务校验失败等都在这里，不抛出破坏。
    public var issues: [BackupValidationIssue]
    /// 备份封套的可读预览（结构可读时非 nil，即使校验失败；用于展示双方计数）。
    public var backup: BackupPreview?
    public var backupCounts: BackupCountSnapshot?
    public var currentCounts: BackupCountSnapshot?
    /// 备份 vs 当前数量对比（备份结构可读且当前账本已加载时非 nil）。
    public var comparison: BackupRestoreComparison?
    public var backupDatasetID: UUID?
    public var backupGeneration: Int64?
    public var backupCreatedAt: Date?
    public var backupAppVersion: String?
    public var backupSchemaVersion: Int?
    public var checksum: String?
    public var currentDatasetID: UUID?
    public var currentGeneration: Int64?
    /// 预览时的当前账本状态指纹；提交时若不一致则拒绝（防止覆盖预览后新增的数据）。
    public var currentStateFingerprint: String?
    public var isBackupEmpty: Bool
    /// 中文摘要，可直接展示。
    public var summary: String
    internal let verifiedBackup: VerifiedBackup?

    public init(
        sourceName: String? = nil,
        byteCount: Int,
        preparedAt: Date,
        cloudSyncEnabled: Bool,
        issues: [BackupValidationIssue],
        backup: BackupPreview? = nil,
        backupCounts: BackupCountSnapshot? = nil,
        currentCounts: BackupCountSnapshot? = nil,
        comparison: BackupRestoreComparison? = nil,
        backupDatasetID: UUID? = nil,
        backupGeneration: Int64? = nil,
        backupCreatedAt: Date? = nil,
        backupAppVersion: String? = nil,
        backupSchemaVersion: Int? = nil,
        checksum: String? = nil,
        currentDatasetID: UUID? = nil,
        currentGeneration: Int64? = nil,
        currentStateFingerprint: String? = nil,
        isBackupEmpty: Bool = false,
        summary: String,
        verifiedBackup: VerifiedBackup? = nil
    ) {
        self.sourceName = sourceName
        self.byteCount = byteCount
        self.preparedAt = preparedAt
        self.cloudSyncEnabled = cloudSyncEnabled
        self.issues = issues
        self.backup = backup
        self.backupCounts = backupCounts
        self.currentCounts = currentCounts
        self.comparison = comparison
        self.backupDatasetID = backupDatasetID
        self.backupGeneration = backupGeneration
        self.backupCreatedAt = backupCreatedAt
        self.backupAppVersion = backupAppVersion
        self.backupSchemaVersion = backupSchemaVersion
        self.checksum = checksum
        self.currentDatasetID = currentDatasetID
        self.currentGeneration = currentGeneration
        self.currentStateFingerprint = currentStateFingerprint
        self.isBackupEmpty = isBackupEmpty
        self.summary = summary
        self.verifiedBackup = verifiedBackup
    }

    public var errors: [BackupValidationIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [BackupValidationIssue] { issues.filter { $0.severity == .warning } }
    public var hasErrors: Bool { !errors.isEmpty }
    /// 是否可提交恢复（校验通过且当前账本已加载）。
    public var canRestore: Bool { errors.isEmpty && verifiedBackup != nil && currentStateFingerprint != nil && currentDatasetID != nil }
    public var errorMessage: String? { errors.first?.message }
    public var backupEffectiveTransactionCount: Int { backupCounts?.effectiveTransactionCount ?? 0 }
    public var currentEffectiveTransactionCount: Int { currentCounts?.effectiveTransactionCount ?? 0 }
    public var backupTotalRecordCount: Int { backupCounts?.totalRecordCount ?? 0 }
    public var currentTotalRecordCount: Int { currentCounts?.totalRecordCount ?? 0 }
    public var requiresCloudSyncWarning: Bool { cloudSyncEnabled }
    public var cloudSyncWarningMessage: String {
        cloudSyncEnabled
            ? "iCloud 同步已开启：恢复会创建新的数据集 generation 全量替换当前账本；旧 generation 的迟到记录不会进入新投影，但云端切换由 CloudKit 异步传播，本机完成后仍需等待同步确认。"
            : "未启用 iCloud 同步：恢复仅在本机进行；云端与其他设备不受影响。"
    }
    public var backupSchemaVersionText: String {
        backupSchemaVersion.map { "schema v\($0)" } ?? "未知版本"
    }
}

/// 恢复提交结果。
public struct RestoreOutcome: Equatable, Sendable {
    public var restoredAt: Date
    public var previousDatasetID: UUID
    public var previousGeneration: Int64
    public var newDataset: LedgerDataset
    public var newDatasetID: UUID
    public var newGeneration: Int64
    /// 新代记录总数（dataset + settings + 全部业务记录，含墓碑）。
    public var recordCount: Int
    /// 恢复后有效交易数（通过校验并进入投影）。
    public var restoredTransactionCount: Int
    public var sourceName: String?
    public var backupCreatedAt: Date?
    public var backupChecksum: String?
    /// 恢复前写入的本地安全备份（失败时不会执行恢复；成功后保留，不参与自动保留清理）。
    public var preRestoreBackup: BackupMetadata?
    public var cloudSync: BackupCloudPropagationState
    public var cloudSyncMessage: String
    /// iCloud 开启时为 true：UI 必须提示同步影响/待确认，不能宣称所有设备已一致。
    public var requiresCloudSyncConfirmation: Bool
    public var warnings: [BackupValidationIssue]
    /// true：同一 requestID 的重试，直接返回既有恢复结果，未再次写入/递增 generation。
    public var isReplay: Bool

    public init(
        restoredAt: Date,
        previousDatasetID: UUID,
        previousGeneration: Int64,
        newDataset: LedgerDataset,
        recordCount: Int,
        restoredTransactionCount: Int,
        sourceName: String? = nil,
        backupCreatedAt: Date? = nil,
        backupChecksum: String? = nil,
        preRestoreBackup: BackupMetadata? = nil,
        cloudSync: BackupCloudPropagationState,
        cloudSyncMessage: String,
        requiresCloudSyncConfirmation: Bool,
        warnings: [BackupValidationIssue] = [],
        isReplay: Bool = false
    ) {
        self.restoredAt = restoredAt
        self.previousDatasetID = previousDatasetID
        self.previousGeneration = previousGeneration
        self.newDataset = newDataset
        self.newDatasetID = newDataset.id
        self.newGeneration = newDataset.generation
        self.recordCount = recordCount
        self.restoredTransactionCount = restoredTransactionCount
        self.sourceName = sourceName
        self.backupCreatedAt = backupCreatedAt
        self.backupChecksum = backupChecksum
        self.preRestoreBackup = preRestoreBackup
        self.cloudSync = cloudSync
        self.cloudSyncMessage = cloudSyncMessage
        self.requiresCloudSyncConfirmation = requiresCloudSyncConfirmation
        self.warnings = warnings
        self.isReplay = isReplay
    }
}

/// 全量删除结果。
public struct DeleteAllOutcome: Equatable, Sendable {
    public var deletedAt: Date
    public var previousDatasetID: UUID
    public var previousGeneration: Int64
    public var newDataset: LedgerDataset
    public var newDatasetID: UUID
    public var newGeneration: Int64
    /// 新空代记录数（dataset + settings + 默认账户类型/分组/分类；不含任何旧账本业务记录）。
    public var recordCount: Int
    /// 被清理的本地备份文件数（自动/手工/恢复前备份及索引）。
    public var clearedBackupCount: Int
    public var clearedBackupBytes: Int
    /// 账本已清空但清理本地备份目录失败时的警告（此时账本已为空白，可稍后重试清理）。
    public var backupCleanupWarning: String?
    public var cloudSync: BackupCloudPropagationState
    public var cloudSyncMessage: String
    public var requiresCloudSyncConfirmation: Bool
    /// 调用方平台清理钩子返回的说明（通知/Spotlight/Widget/Keychain 等由 UI/平台负责）。
    public var platformCleanupNotes: [String]
    /// true：同一 requestID 的重复调用，未再次清空或递增 generation。
    public var isReplay: Bool
    public var message: String

    public init(
        deletedAt: Date,
        previousDatasetID: UUID,
        previousGeneration: Int64,
        newDataset: LedgerDataset,
        recordCount: Int,
        clearedBackupCount: Int = 0,
        clearedBackupBytes: Int = 0,
        backupCleanupWarning: String? = nil,
        cloudSync: BackupCloudPropagationState,
        cloudSyncMessage: String,
        requiresCloudSyncConfirmation: Bool,
        platformCleanupNotes: [String] = [],
        isReplay: Bool = false,
        message: String
    ) {
        self.deletedAt = deletedAt
        self.previousDatasetID = previousDatasetID
        self.previousGeneration = previousGeneration
        self.newDataset = newDataset
        self.newDatasetID = newDataset.id
        self.newGeneration = newDataset.generation
        self.recordCount = recordCount
        self.clearedBackupCount = clearedBackupCount
        self.clearedBackupBytes = clearedBackupBytes
        self.backupCleanupWarning = backupCleanupWarning
        self.cloudSync = cloudSync
        self.cloudSyncMessage = cloudSyncMessage
        self.requiresCloudSyncConfirmation = requiresCloudSyncConfirmation
        self.platformCleanupNotes = platformCleanupNotes
        self.isReplay = isReplay
        self.message = message
    }
}

// MARK: - LedgerStore：JSON 备份

extension LedgerStore {
    // MARK: 生成备份

    /// 从当前活动 dataset/generation 的全部记录（含墓碑与历史 revision，不含旧代记录、不含 Keychain/设备密钥）
    /// 生成完整 JSON 备份；写盘前使用 `BackupValidator` 全量校验，保证可被自己恢复。
    ///
    /// - Parameters:
    ///   - appVersion: 备份封套 appVersion，默认 `LedgerBackupDefaults.appVersion`。
    ///   - createdAt: 快照时间；默认 `nowProvider()`。
    /// - Returns: `BackupSnapshot(data:metadata:fingerprint:)`；`metadata.filename` 为分享/保存时的建议文件名。
    public func makeBackupData(
        appVersion: String = LedgerBackupDefaults.appVersion,
        createdAt: Date? = nil
    ) throws -> BackupSnapshot {
        guard projection.dataset != nil else { throw LedgerBackupError.notReady }
        let at = createdAt ?? nowProvider()
        return try buildBackupSnapshot(appVersion: appVersion, createdAt: at, validate: true)
    }

    /// 手工创建一份本地备份（写入受保护备份目录 + 更新 sidecar 索引；不参与自动保留策略清理）。
    @discardableResult
    public func createManualBackup(
        fileStore: BackupFileStore? = nil,
        appVersion: String = LedgerBackupDefaults.appVersion,
        createdAt: Date? = nil
    ) throws -> BackupWriteResult {
        let at = createdAt ?? nowProvider()
        let store = resolveBackupFileStore(fileStore)
        do {
            let snapshot = try makeBackupData(appVersion: appVersion, createdAt: at)
            return try store.writeBackup(
                snapshot,
                kind: .manual,
                reportingTimeZoneID: projection.settings.reportingTimeZoneID,
                retentionCount: projection.settings.backupRetentionCount
            )
        } catch {
            _ = try? store.recordFailure(at: at, message: "手工备份失败：\(error.localizedDescription)", isAutomatic: false)
            throw error
        }
    }

    /// 自动备份机会触发（前台/启动/回前台时调用）。
    ///
    /// - 关闭 `settings.autoBackupEnabled` → `.skippedDisabled`；
    /// - 数据未变化 → `.skippedUnchanged`；今日快照已是最新 → `.skippedAlreadyBackedUpToday`；
    /// - 首次/跨日且有变化 → `.created`；同日数据变化 → 原子替换当日 `auto-<yyyy-MM-dd>.json` → `.updated`；
    /// - 生成/写入失败 → `.failed`，保留旧备份并登记失败状态；不会把未完成标为已备份。
    /// - 保留最近 `settings.backupRetentionCount` 份日备份（只清理自动备份）。
    /// - 本方法不抛出：失败以 `.failed` 返回，UI 可通过 `backupStatus(fileStore:)` 展示。
    @discardableResult
    public func performAutoBackupIfNeeded(
        now: Date? = nil,
        fileStore: BackupFileStore? = nil,
        appVersion: String = LedgerBackupDefaults.appVersion
    ) -> BackupRunResult {
        let at = now ?? nowProvider()
        let store = resolveBackupFileStore(fileStore)
        let settings = projection.settings
        let retention = max(1, settings.backupRetentionCount)

        func skipped(_ status: AutomaticBackupStatus, metadata: BackupMetadata?, previous: BackupMetadata?, fingerprint: String?) -> BackupRunResult {
            let pruned = (try? store.pruneAutomaticBackups(keeping: retention)) ?? []
            return BackupRunResult(
                status: status,
                metadata: metadata,
                previousMetadata: previous,
                failureMessage: nil,
                occurredAt: at,
                isAutomatic: true,
                pruned: pruned,
                fingerprint: fingerprint
            )
        }

        guard settings.autoBackupEnabled else {
            return BackupRunResult(status: .skippedDisabled, occurredAt: at, isAutomatic: true)
        }
        guard projection.dataset != nil else {
            return BackupRunResult(status: .skippedNoData, occurredAt: at, isAutomatic: true)
        }

        do {
            let snapshot = try makeBackupData(appVersion: appVersion, createdAt: at)
            let timeZoneID = settings.reportingTimeZoneID
            let todayKey = BackupFileStore.dayKey(for: at, timeZoneID: timeZoneID)
            let todayFilename = BackupFileStore.automaticFilename(for: at, timeZoneID: timeZoneID)
            let index = (try? store.loadIndex()) ?? BackupFileIndex()
            let existing = try store.listBackups()
            let todayAuto = existing.first(where: { $0.filename == todayFilename && $0.isAutomatic })
            let latestAuto = existing.first(where: { $0.isAutomatic && $0.state == "completed" })

            if let todayAuto, todayAuto.state == "completed",
               index.lastAutomaticDayKey == todayKey,
               index.lastAutomaticFingerprint == snapshot.fingerprint {
                return skipped(.skippedAlreadyBackedUpToday, metadata: todayAuto, previous: todayAuto, fingerprint: snapshot.fingerprint)
            }
            if let latestAuto,
               index.lastAutomaticFingerprint == snapshot.fingerprint {
                return skipped(.skippedUnchanged, metadata: latestAuto, previous: latestAuto, fingerprint: snapshot.fingerprint)
            }

            let writeResult = try store.writeBackup(
                snapshot,
                kind: .automatic,
                reportingTimeZoneID: timeZoneID,
                retentionCount: retention
            )
            return BackupRunResult(
                status: writeResult.replacedExistingFile ? .updated : .created,
                metadata: writeResult.metadata,
                previousMetadata: latestAuto,
                failureMessage: nil,
                occurredAt: at,
                isAutomatic: true,
                pruned: writeResult.pruned,
                fingerprint: snapshot.fingerprint
            )
        } catch {
            let message = error.localizedDescription
            _ = try? store.recordFailure(at: at, message: message, isAutomatic: true)
            let previous = try? store.listBackups().first(where: { $0.isAutomatic && $0.state == "completed" })
            return BackupRunResult(
                status: .failed,
                metadata: nil,
                previousMetadata: previous,
                failureMessage: message,
                occurredAt: at,
                isAutomatic: true
            )
        }
    }

    // MARK: 列表 / 状态 / 读取 / 删除

    /// 备份页状态汇总（最近成功、大小、失败状态、各类数量）。
    public func backupStatus(fileStore: BackupFileStore? = nil) throws -> BackupStatusSummary {
        try resolveBackupFileStore(fileStore).statusSummary()
    }

    /// 列出本地备份（自动/手工/恢复前；按时间倒序；损坏条目 state == "corrupted"）。
    public func listBackups(fileStore: BackupFileStore? = nil) throws -> [BackupMetadata] {
        try resolveBackupFileStore(fileStore).listBackups()
    }

    /// 读取备份文件字节（用于 ShareLink / Files 导出 / 分享）。默认校验封套与 checksum。
    public func backupFileData(
        _ metadata: BackupMetadata,
        fileStore: BackupFileStore? = nil,
        verify: Bool = true
    ) throws -> Data {
        do {
            return try resolveBackupFileStore(fileStore).backupData(for: metadata, verify: verify)
        } catch let error as BackupFileStoreError {
            throw LedgerBackupError.backupFileStore(error.errorDescription ?? "\(error)")
        }
    }

    /// 备份文件 URL（可直接用于 ShareLink / 文件分享；文件位于应用受保护目录）。
    public func backupFileURL(_ metadata: BackupMetadata, fileStore: BackupFileStore? = nil) -> URL {
        resolveBackupFileStore(fileStore).backupURL(for: metadata)
    }

    /// 删除单份备份（按元数据）。
    public func deleteBackup(_ metadata: BackupMetadata, fileStore: BackupFileStore? = nil) throws {
        do {
            try resolveBackupFileStore(fileStore).deleteBackup(metadata)
        } catch let error as BackupFileStoreError {
            throw LedgerBackupError.backupFileStore(error.errorDescription ?? "\(error)")
        }
    }

    /// 删除单份备份（按元数据 ID）。
    public func deleteBackup(id: UUID, fileStore: BackupFileStore? = nil) throws {
        do {
            try resolveBackupFileStore(fileStore).deleteBackup(id: id)
        } catch let error as BackupFileStoreError {
            throw LedgerBackupError.backupFileStore(error.errorDescription ?? "\(error)")
        }
    }

    /// 清理超出保留数量的自动备份（默认使用 `settings.backupRetentionCount`）；手工/恢复前备份不受影响。
    @discardableResult
    public func pruneBackups(
        keeping retentionCount: Int? = nil,
        fileStore: BackupFileStore? = nil
    ) throws -> [BackupMetadata] {
        let store = resolveBackupFileStore(fileStore)
        let count = max(0, retentionCount ?? projection.settings.backupRetentionCount)
        let removed = try store.pruneAutomaticBackups(keeping: count)
        // 同步索引中的自动备份指纹/日期，避免删掉最新自动备份后错误跳过下次自动备份。
        if let index = try? store.loadIndex() {
            var updated = index
            let remainingAutos = (try? store.listBackups())?.filter { $0.isAutomatic && $0.state == "completed" } ?? []
            updated.lastAutomaticBackupAt = remainingAutos.first?.createdAt
            updated.lastAutomaticDayKey = remainingAutos.first.flatMap { Self.automaticDayKey(fromFilename: $0.filename) }
            if remainingAutos.isEmpty { updated.lastAutomaticFingerprint = nil }
            try? store.saveIndex(updated)
        }
        return removed
    }

    // MARK: 恢复预览

    /// 恢复前准备：`BackupCodec.decodeAndVerify` + 当前账本计数 + 备份/当前对比。
    /// **不抛错、不写账本、不写备份文件**；损坏/前向版本/校验失败等进入 `issues`（中文）。
    public func prepareRestore(
        data: Data,
        sourceName: String? = nil,
        cloudSyncEnabled: Bool = false,
        now: Date? = nil
    ) -> RestorePreview {
        let at = now ?? nowProvider()
        let current = currentBackupState(now: at)
        let currentCounts = current?.counts
        let inspection = BackupCodec.inspect(data)
        var backupPreview = inspection.preview
        var issues = inspection.issues
        var errorMessage: String?
        var verified: VerifiedBackup?

        do {
            let decoded = try BackupCodec.decodeAndVerify(data)
            verified = decoded
            backupPreview = decoded.preview
            issues = decoded.warnings
        } catch {
            verified = nil
            errorMessage = error.localizedDescription
            if issues.isEmpty {
                issues = [
                    BackupValidationIssue(
                        code: .invalidEnvelope,
                        severity: .error,
                        message: error.localizedDescription
                    )
                ]
            }
        }

        // 当前账本未加载时不能安全恢复（无法给出当前计数/无法保证覆盖预览）。
        if current == nil {
            issues.append(BackupValidationIssue(
                code: .invalidRestoreTarget,
                severity: .error,
                message: "当前账本尚未加载完成，无法准备恢复；请先打开账本后重试。"
            ))
        }

        let backupCounts = backupPreview?.countSnapshot
        var comparison: BackupRestoreComparison?
        if let backupCounts, let currentCounts {
            comparison = BackupRestoreComparison(backup: backupCounts, current: currentCounts)
        }

        let errors = issues.filter { $0.severity == .error }
        let summary: String
        if let verified {
            let backupTx = verified.preview.countSnapshot.effectiveTransactionCount
            let currentTx = currentCounts?.effectiveTransactionCount ?? 0
            summary = "备份可恢复：schema v\(verified.envelope.schemaVersion) · 备份 \(backupTx) 笔有效交易 / 当前 \(currentTx) 笔有效交易 · 备份于 \(Self.restoreDateText(verified.createdAt))"
        } else if backupPreview != nil {
            summary = "备份无法恢复（\(errors.first?.message ?? errorMessage ?? "校验失败")）；仅可查看结构预览，当前账本未改变。"
        } else {
            summary = "无法读取备份文件：\(errors.first?.message ?? errorMessage ?? "校验失败")；当前账本未改变。"
        }

        return RestorePreview(
            sourceName: sourceName,
            byteCount: data.count,
            preparedAt: at,
            cloudSyncEnabled: cloudSyncEnabled,
            issues: issues,
            backup: backupPreview,
            backupCounts: backupCounts,
            currentCounts: currentCounts,
            comparison: comparison,
            backupDatasetID: backupPreview?.datasetID,
            backupGeneration: backupPreview?.generation,
            backupCreatedAt: backupPreview?.createdAt,
            backupAppVersion: backupPreview?.appVersion,
            backupSchemaVersion: backupPreview?.schemaVersion,
            checksum: verified?.checksum ?? Self.backupPrefixChecksum(data),
            currentDatasetID: current?.datasetID ?? projection.dataset?.id,
            currentGeneration: current?.generation ?? projection.dataset?.generation,
            currentStateFingerprint: current?.fingerprint,
            isBackupEmpty: backupPreview?.totalRecordCount == 0,
            summary: summary,
            verifiedBackup: verified
        )
    }

    // MARK: 恢复提交

    /// 事务性提交恢复。
    ///
    /// 顺序：校验预览 → 写恢复前安全备份（失败即中止，旧账本不动）→ `BackupCodec.makeRestorePlan`
    /// （新 datasetID、generation+1、全部备份记录重写 dataset/generation）→ `repository.replaceAll` 整批替换
    /// → 重新加载内存 records/投影 → 返回 outcome。
    ///
    /// - 失败（`replaceAll` 抛错）时原账本与内存状态不变，恢复前备份保留；可用同一 requestID 重试。
    /// - 传入 `requestID` 时，重试（含成功后的重复点击）幂等：新 datasetID 由 requestID 确定性派生，
    ///   若当前活动数据集已是该 ID 则直接返回既有结果（`isReplay == true`），不会再次递增 generation。
    /// - `cloudSyncEnabled` 由调用方根据 iCloud 持久化模式传入；true 时 outcome 为
    ///   `.pendingCloudConfirmation`，仅代表本机完成，云端仍待 CloudKit 异步确认。
    @discardableResult
    public func commitRestore(
        _ preview: RestorePreview,
        requestID: UUID? = nil,
        fileStore: BackupFileStore? = nil,
        cloudSyncEnabled: Bool = false,
        appVersion: String = LedgerBackupDefaults.appVersion,
        now: Date? = nil
    ) async throws -> RestoreOutcome {
        let at = now ?? nowProvider()
        let store = resolveBackupFileStore(fileStore)
        guard let dataset = projection.dataset else { throw LedgerBackupError.notReady }
        let derivedNewDatasetID: UUID? = requestID.map {
            DeterministicID.uuid("ledger.restore.dataset|\($0.uuidString.lowercased())")
        }

        // 1) 幂等重放：同一 requestID 已成功恢复（当前活动数据集就是该请求派生的新数据集）。
        if let derivedNewDatasetID, dataset.id == derivedNewDatasetID {
            let previousID = preview.currentDatasetID ?? dataset.parentDatasetID ?? dataset.id
            let previousGeneration = preview.currentGeneration ?? dataset.parentGeneration ?? max(0, dataset.generation - 1)
            return RestoreOutcome(
                restoredAt: at,
                previousDatasetID: previousID,
                previousGeneration: previousGeneration,
                newDataset: dataset,
                recordCount: activeGenerationRecordCount(datasetID: dataset.id, generation: dataset.generation),
                restoredTransactionCount: projection.transactions.count,
                sourceName: preview.sourceName,
                backupCreatedAt: preview.backupCreatedAt,
                backupChecksum: preview.checksum,
                preRestoreBackup: preRestoreMetadata(in: store),
                cloudSync: cloudSyncEnabled ? .pendingCloudConfirmation : .localOnly,
                cloudSyncMessage: Self.restoreCloudMessage(cloudSyncEnabled: cloudSyncEnabled),
                requiresCloudSyncConfirmation: cloudSyncEnabled,
                warnings: preview.warnings,
                isReplay: true
            )
        }

        // 2) 预览必须有效，且账本自预览以来没有变化。
        guard let verified = preview.verifiedBackup, preview.errors.isEmpty else {
            throw LedgerBackupError.restoreNotReady(preview.errorMessage ?? preview.summary)
        }
        guard preview.currentDatasetID == dataset.id, preview.currentGeneration == dataset.generation else {
            throw LedgerBackupError.stalePreview("账本数据集或 generation 在预览后已变化（可能已恢复/清空）。")
        }
        guard let current = currentBackupState(now: at),
              let previewFingerprint = preview.currentStateFingerprint,
              previewFingerprint == current.fingerprint else {
            throw LedgerBackupError.stalePreview("账本内容在预览后已发生变化，请重新预览确认后再恢复。")
        }

        // 3) 先写恢复前安全备份（使用当前原始记录，不做领域校验，确保即使当前数据有问题也能留住原账本）。
        let preSnapshot: BackupSnapshot
        do {
            preSnapshot = try buildBackupSnapshot(appVersion: appVersion, createdAt: at, validate: false)
        } catch {
            throw LedgerBackupError.preRestoreBackupFailed(error.localizedDescription)
        }
        let preWrite: BackupWriteResult
        do {
            preWrite = try store.writeBackup(
                preSnapshot,
                kind: .preRestore,
                reportingTimeZoneID: projection.settings.reportingTimeZoneID,
                retentionCount: projection.settings.backupRetentionCount
            )
        } catch {
            throw LedgerBackupError.preRestoreBackupFailed(error.localizedDescription)
        }

        // 4) 生成整批替换计划（新 datasetID / generation + 1 / 全部业务记录重写 datasetID+generation）。
        let newDatasetID = derivedNewDatasetID ?? UUID()
        let plan: RestorePlan
        do {
            plan = try BackupCodec.makeRestorePlan(
                from: verified,
                currentDatasetID: dataset.id,
                currentGeneration: dataset.generation,
                deviceID: deviceID,
                newDatasetID: newDatasetID,
                now: at
            )
        } catch {
            throw LedgerBackupError.invalidRestoreTarget(error.localizedDescription)
        }

        // 5) 事务性整批替换；失败时仓库回滚，内存状态从未改动。
        let previousRecords = Array(recordsByID.values)
        do {
            try await repository.replaceAll(with: plan.records)
        } catch {
            _ = try? store.recordFailure(at: at, message: "恢复失败：\(error.localizedDescription)", isAutomatic: false)
            throw LedgerBackupError.saveFailed(error.localizedDescription)
        }

        // 6) 重新加载内存状态：清空旧记录/投影与旧运行期状态，全部来自新数据集。
        recordsByID = Self.backupDeduplicated(plan.records)
        lastRecurringRuns = []
        lastRecurringRunAt = nil
        clearLoadError()
        rebuildProjection(now: at)

        guard projection.dataset?.id == plan.newDatasetID, projection.dataset?.generation == plan.newGeneration else {
            // 理论上不会发生；尝试回滚以保住旧账本。
            try? await repository.replaceAll(with: previousRecords)
            recordsByID = Self.backupDeduplicated(previousRecords)
            rebuildProjection(now: at)
            throw LedgerBackupError.restoreFailed("新数据集未能激活，已尝试回滚原账本并保留恢复前备份。")
        }

        // 恢复后重建冲突记录（与常规加载一致；失败不影响已完成的恢复）。
        try? await reconcileConflictsIfNeeded()

        let activeCount = activeGenerationRecordCount(datasetID: plan.newDatasetID, generation: plan.newGeneration)
        return RestoreOutcome(
            restoredAt: at,
            previousDatasetID: dataset.id,
            previousGeneration: dataset.generation,
            newDataset: plan.dataset,
            recordCount: activeCount,
            restoredTransactionCount: projection.transactions.count,
            sourceName: preview.sourceName,
            backupCreatedAt: verified.createdAt,
            backupChecksum: verified.checksum,
            preRestoreBackup: preWrite.metadata,
            cloudSync: cloudSyncEnabled ? .pendingCloudConfirmation : .localOnly,
            cloudSyncMessage: Self.restoreCloudMessage(cloudSyncEnabled: cloudSyncEnabled),
            requiresCloudSyncConfirmation: cloudSyncEnabled,
            warnings: preview.warnings,
            isReplay: false
        )
    }

    // MARK: 全量清空

    /// 全量删除账本数据并回到 onboarding 未完成的新空账本。
    ///
    /// - **认证/二次确认由调用方（UI）完成**；store 不认证。
    /// - 生成全新 datasetID 与 `generation = 当前 + 1`（parent 记录旧代），新代记录 =
    ///   新 dataset + 默认 settings（onboardingCompleted=false、autoBackupEnabled=true、retention=7）
    ///   + `LedgerBootstrap` 默认账户类型/分组/预置分类；**不保留任何旧用户业务记录**。
    /// - `repository.replaceAll` 事务替换全部记录；失败保留旧数据与旧备份（备份只在切换成功后清理）。
    /// - 成功后重新加载内存状态、清空运行期状态，并清空**应用管理的本地备份目录**
    ///   （自动/手工/恢复前备份 + 索引；用户自行导出到外部目录的副本不受控制）。
    /// - 通知/Spotlight/Widget/Keychain 等平台清理由调用方通过 `platformCleanup` 钩子完成；
    ///   返回值中的说明会写入 `platformCleanupNotes`。
    /// - 传入 `requestID` 时幂等：新 datasetID 由 requestID 确定性派生；同一 requestID 再次调用
    ///   （含成功后重复点击）直接返回既有空代结果，不会再次清空或递增 generation。
    /// - `cloudSyncEnabled == true` 时仅代表**本机完成**：云端删除/旧代隔离由 CloudKit 异步传播，
    ///   返回 `.pendingCloudConfirmation` 且 `requiresCloudSyncConfirmation == true`，不代表其他设备已即时清除。
    @discardableResult
    public func deleteAllData(
        requestID: UUID? = nil,
        fileStore: BackupFileStore? = nil,
        cloudSyncEnabled: Bool = false,
        now: Date? = nil,
        platformCleanup: (@MainActor @Sendable () async -> [String])? = nil
    ) async throws -> DeleteAllOutcome {
        let at = now ?? nowProvider()
        let store = resolveBackupFileStore(fileStore)
        guard let dataset = projection.dataset else { throw LedgerBackupError.notReady }
        let derivedNewDatasetID: UUID? = requestID.map {
            DeterministicID.uuid("ledger.deleteall.dataset|\($0.uuidString.lowercased())")
        }

        // 幂等重放：当前活动数据集已是该请求派生的空代 → 返回既有结果，不再清空、不再递增 generation。
        if let derivedNewDatasetID, dataset.id == derivedNewDatasetID {
            let recordCount = activeGenerationRecordCount(datasetID: dataset.id, generation: dataset.generation)
            let previousID = dataset.parentDatasetID ?? dataset.id
            let previousGeneration = dataset.parentGeneration ?? max(0, dataset.generation - 1)
            return DeleteAllOutcome(
                deletedAt: at,
                previousDatasetID: previousID,
                previousGeneration: previousGeneration,
                newDataset: dataset,
                recordCount: recordCount,
                clearedBackupCount: 0,
                clearedBackupBytes: 0,
                backupCleanupWarning: nil,
                cloudSync: cloudSyncEnabled ? .pendingCloudConfirmation : .localOnly,
                cloudSyncMessage: Self.deleteAllCloudMessage(cloudSyncEnabled: cloudSyncEnabled),
                requiresCloudSyncConfirmation: cloudSyncEnabled,
                platformCleanupNotes: [],
                isReplay: true,
                message: "重复的全量删除请求（同一 requestID）已处理：未再次清空账本或递增 generation。"
            )
        }

        // 1) 构建新空代：新 dataset + 默认 settings + 默认类型/分组/分类。
        let newDatasetID = derivedNewDatasetID ?? UUID()
        let freshSettings = Self.freshBootstrapSettings()
        let plan: RestorePlan
        do {
            plan = try BackupCodec.makeEmptyGenerationPlan(
                settings: freshSettings,
                currentDatasetID: dataset.id,
                currentGeneration: dataset.generation,
                deviceID: deviceID,
                newDatasetID: newDatasetID,
                now: at
            )
        } catch {
            throw LedgerBackupError.deleteAllFailed("无法生成新空代计划：\(error.localizedDescription)")
        }
        var records = plan.records
        do {
            for type in LedgerBootstrap.defaultAccountTypes() {
                records.append(try makeBootstrapResetRecord(
                    entityType: .accountType,
                    logicalID: type.id,
                    payload: type,
                    datasetID: plan.newDatasetID,
                    generation: plan.newGeneration,
                    now: at
                ))
            }
            for group in LedgerBootstrap.defaultAccountGroups() {
                records.append(try makeBootstrapResetRecord(
                    entityType: .accountGroup,
                    logicalID: group.id,
                    payload: group,
                    datasetID: plan.newDatasetID,
                    generation: plan.newGeneration,
                    now: at
                ))
            }
            for category in LedgerBootstrap.defaultCategories() {
                records.append(try makeBootstrapResetRecord(
                    entityType: .category,
                    logicalID: category.id,
                    payload: category,
                    datasetID: plan.newDatasetID,
                    generation: plan.newGeneration,
                    now: at
                ))
            }
        } catch {
            throw LedgerBackupError.deleteAllFailed("无法生成默认账户类型/分类记录：\(error.localizedDescription)")
        }

        // 2) 事务性整批替换；失败保留旧数据、旧同内存状态与旧备份。
        do {
            try await repository.replaceAll(with: records)
        } catch {
            throw LedgerBackupError.deleteAllFailed(error.localizedDescription)
        }

        // 3) 重新加载内存状态（旧记录/旧投影全部丢弃）。
        recordsByID = Self.backupDeduplicated(records)
        lastRecurringRuns = []
        lastRecurringRunAt = nil
        clearLoadError()
        rebuildProjection(now: at)
        guard projection.dataset?.id == plan.newDatasetID, projection.dataset?.generation == plan.newGeneration else {
            throw LedgerBackupError.deleteAllFailed("新空数据集未能激活；请刷新后检查数据。")
        }

        // 4) 切换成功后再清空应用管理的本地备份目录。
        var clearedCount = 0
        var clearedBytes = 0
        var cleanupWarning: String?
        do {
            let cleared = try store.deleteAllBackups()
            clearedCount = cleared.removedFileCount
            clearedBytes = cleared.removedByteCount
        } catch {
            cleanupWarning = "账本已清空，但清理本地备份文件失败：\(error.localizedDescription)。请稍后在备份管理中重试清理。"
        }

        // 5) 平台清理钩子（通知/Spotlight/Widget/Keychain 等由调用方负责）。
        var platformNotes: [String] = []
        if let platformCleanup {
            platformNotes = await platformCleanup()
        }

        let activeCount = activeGenerationRecordCount(datasetID: plan.newDatasetID, generation: plan.newGeneration)
        let baseMessage = "本地账本已清空并切换到新的空 generation（旧 generation 记录不再进入投影）；应用管理的本地备份已清理。"
        let message = cleanupWarning.map { "\(baseMessage) \($0)" } ?? baseMessage
        return DeleteAllOutcome(
            deletedAt: at,
            previousDatasetID: dataset.id,
            previousGeneration: dataset.generation,
            newDataset: plan.dataset,
            recordCount: activeCount,
            clearedBackupCount: clearedCount,
            clearedBackupBytes: clearedBytes,
            backupCleanupWarning: cleanupWarning,
            cloudSync: cloudSyncEnabled ? .pendingCloudConfirmation : .localOnly,
            cloudSyncMessage: Self.deleteAllCloudMessage(cloudSyncEnabled: cloudSyncEnabled),
            requiresCloudSyncConfirmation: cloudSyncEnabled,
            platformCleanupNotes: platformNotes,
            isReplay: false,
            message: message
        )
    }

    // MARK: - 内部 helpers

    private func resolveBackupFileStore(_ fileStore: BackupFileStore?) -> BackupFileStore {
        fileStore ?? BackupFileStore.standard()
    }

    private func buildBackupSnapshot(appVersion: String, createdAt: Date, validate: Bool) throws -> BackupSnapshot {
        guard projection.dataset != nil else { throw LedgerBackupError.notReady }
        let records = Array(recordsByID.values)
        let envelope: BackupEnvelope
        do {
            envelope = try BackupCodec.makeEnvelope(fromStoredRecords: records, appVersion: appVersion, createdAt: createdAt)
        } catch let error as BackupError {
            throw LedgerBackupError.backupFailed(error.errorDescription ?? error.localizedDescription)
        } catch {
            throw LedgerBackupError.backupFailed(error.localizedDescription)
        }
        let data: Data
        do {
            data = try BackupCodec.encode(envelope, validate: validate)
        } catch let error as BackupError {
            throw LedgerBackupError.backupFailed(error.errorDescription ?? error.localizedDescription)
        } catch {
            throw LedgerBackupError.backupFailed(error.localizedDescription)
        }
        let fingerprint: String
        do {
            fingerprint = try Self.backupFingerprint(envelope: envelope)
        } catch {
            throw LedgerBackupError.backupFailed("无法计算数据指纹：\(error.localizedDescription)")
        }
        let metadata = BackupMetadata(
            id: DeterministicID.uuid("ledger.backup.snapshot|\(fingerprint)"),
            createdAt: envelope.createdAt,
            filename: Self.suggestedShareFilename(createdAt: envelope.createdAt, timeZoneID: envelope.settings.reportingTimeZoneID, fingerprint: fingerprint),
            schemaVersion: envelope.schemaVersion,
            byteCount: data.count,
            checksum: envelope.checksum,
            state: "completed",
            isAutomatic: false
        )
        return BackupSnapshot(data: data, metadata: metadata, fingerprint: fingerprint)
    }

    private func currentBackupState(now: Date) -> (counts: BackupCountSnapshot, fingerprint: String, datasetID: UUID, generation: Int64)? {
        guard let dataset = projection.dataset else { return nil }
        let records = Array(recordsByID.values)
        guard let envelope = try? BackupCodec.makeEnvelope(fromStoredRecords: records, appVersion: LedgerBackupDefaults.appVersion, createdAt: now),
              let fingerprint = try? Self.backupFingerprint(envelope: envelope) else { return nil }
        let report = BackupValidator.validate(envelope)
        return (report.preview.countSnapshot, fingerprint, dataset.id, dataset.generation)
    }

    private func activeGenerationRecordCount(datasetID: UUID, generation: Int64) -> Int {
        recordsByID.values.filter { $0.datasetID == datasetID && $0.generation == generation }.count
    }

    private func preRestoreMetadata(in store: BackupFileStore) -> BackupMetadata? {
        guard let index = try? store.loadIndex(), let filename = index.lastPreRestoreBackupFilename else { return nil }
        return (try? store.listBackups())?.first(where: { $0.filename == filename })
    }

    /// 与 createdAt / appVersion 无关的纯业务数据指纹：同一数据（含 settings/dataset/记录含墓碑）稳定。
    static func backupFingerprint(envelope: BackupEnvelope) throws -> String {
        var probe = envelope
        probe.createdAt = Date(timeIntervalSince1970: 0)
        probe.appVersion = "fingerprint"
        return try BackupCodec.computeChecksum(for: probe)
    }

    static func backupDeduplicated(_ records: [StoredRecord]) -> [UUID: StoredRecord] {
        var result: [UUID: StoredRecord] = [:]
        for record in records {
            if let existing = result[record.recordID] {
                if record.updatedAt > existing.updatedAt
                    || (record.updatedAt == existing.updatedAt && record.revisionID.uuidString < existing.revisionID.uuidString) {
                    result[record.recordID] = record
                }
            } else {
                result[record.recordID] = record
            }
        }
        return result
    }

    static func suggestedShareFilename(createdAt: Date, timeZoneID: String, fingerprint: String) -> String {
        "Ledger-backup-\(BackupFileStore.timestampToken(createdAt, timeZoneID: timeZoneID))-\(fingerprint.prefix(8)).json"
    }

    static func freshBootstrapSettings() -> LedgerSettings {
        let firstWeekday = (1...7).contains(Calendar.current.firstWeekday) ? Calendar.current.firstWeekday : 2
        return LedgerSettings(
            id: LedgerBootstrap.settingsID,
            reportingTimeZoneID: TimeZone.current.identifier,
            defaultCurrencyCode: CurrencyCatalog.defaultCode,
            firstWeekday: firstWeekday,
            onboardingCompleted: false,
            autoBackupEnabled: true,
            backupRetentionCount: LedgerBackupDefaults.automaticRetentionCount
        )
    }

    private func makeBootstrapResetRecord<T: Encodable>(
        entityType: LedgerEntityType,
        logicalID: UUID,
        payload: T,
        datasetID: UUID,
        generation: Int64,
        now: Date
    ) throws -> StoredRecord {
        let revisionID = DeterministicID.uuid(
            "ledger.record.reset|\(datasetID.uuidString.lowercased())|\(generation)|\(entityType.rawValue)|\(logicalID.uuidString.lowercased())"
        )
        return StoredRecord(
            recordID: logicalID,
            logicalID: logicalID,
            entityType: entityType,
            datasetID: datasetID,
            generation: generation,
            revisionID: revisionID,
            parentRevisionID: nil,
            deviceID: deviceID,
            createdAt: now,
            updatedAt: now,
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(payload)
        )
    }

    static func automaticDayKey(fromFilename filename: String) -> String? {
        guard filename.hasPrefix("auto-"), filename.hasSuffix(".json") else { return nil }
        let start = filename.index(filename.startIndex, offsetBy: 5)
        let end = filename.index(filename.endIndex, offsetBy: -5)
        guard start < end else { return nil }
        return String(filename[start..<end])
    }

    /// 从封套 JSON 中尽力读取 checksum（校验失败时预览仍可展示它，便于排错）。仅用于只读预览。
    private static func backupPrefixChecksum(_ data: Data) -> String? {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let checksum = raw["checksum"] as? String, !checksum.isEmpty else { return nil }
        return checksum
    }

    static func restoreCloudMessage(cloudSyncEnabled: Bool) -> String {
        if cloudSyncEnabled {
            return "已在本机切换到新的数据集 generation 并整批替换全部记录。旧 generation 的迟到记录不会进入当前投影；CloudKit 将异步传播本次恢复，云端切换尚未确认，不代表所有设备已一致。"
        }
        return "未启用 iCloud 同步：已在本机切换到新的数据集 generation 并整批替换全部记录，仅本机生效。"
    }

    static func deleteAllCloudMessage(cloudSyncEnabled: Bool) -> String {
        if cloudSyncEnabled {
            return "本地已清空并切换到新的空 generation，旧 generation 记录不会再进入当前投影；应用管理的本地备份已清理。云端删除与旧数据清除由 CloudKit 异步传播，尚未确认，不代表其他设备已即时清除。用户自行导出到外部目录（Files/iCloud Drive）的副本需自行删除。"
        }
        return "未启用 iCloud 同步：本地已清空并切换到新的空 generation，应用管理的本地备份已清理，仅本机生效。用户自行导出到外部目录的副本需自行删除。"
    }

    static func restoreDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
