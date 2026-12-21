import Foundation

// MARK: - 备份文件类型 / 路径约定

/// 本地备份文件的类型（由文件名前缀决定，便于扫描重建与展示）。
public enum BackupFileKind: String, Codable, Sendable, CaseIterable {
    /// 自动日备份：`auto-<报表时区自然日 yyyy-MM-dd>.json`，同一自然日最多一份，可被当日更新覆盖。
    case automatic
    /// 手工备份：`manual-<yyyyMMdd-HHmmss>-<短随机>.json`，不会被自动保留策略清理。
    case manual
    /// 恢复前安全备份：`pre-restore-<yyyyMMdd-HHmmss>-<短随机>.json`，只在恢复成功时保留，不参与自动保留策略。
    case preRestore

    public init(filename: String) {
        if filename.hasPrefix("auto-") {
            self = .automatic
        } else if filename.hasPrefix("pre-restore-") {
            self = .preRestore
        } else {
            self = .manual
        }
    }

    public var title: String {
        switch self {
        case .automatic: return "自动备份"
        case .manual: return "手工备份"
        case .preRestore: return "恢复前备份"
        }
    }
}

public extension BackupMetadata {
    /// 由文件名前缀推导的备份类型（不参与 `Equatable`/`Codable`）。
    var fileKind: BackupFileKind { BackupFileKind(filename: filename) }
    var isSuccessful: Bool { state == "completed" }
    var isCorrupted: Bool { state == "corrupted" }
}

/// 备份写入结果。
public struct BackupWriteResult: Equatable, Sendable {
    /// 实际落盘的元数据（包含真实文件名）。
    public var metadata: BackupMetadata
    /// true：覆盖了同日自动备份（或显式同名文件）。
    public var replacedExistingFile: Bool
    /// 本次按保留策略清理掉的自动备份。
    public var pruned: [BackupMetadata]
    /// 写入后的本地 sidecar 索引。
    public var index: BackupFileIndex

    public init(metadata: BackupMetadata, replacedExistingFile: Bool, pruned: [BackupMetadata], index: BackupFileIndex) {
        self.metadata = metadata
        self.replacedExistingFile = replacedExistingFile
        self.pruned = pruned
        self.index = index
    }
}

/// 一次本地备份文件清理的结果。
public struct BackupDeleteResult: Equatable, Sendable {
    public var removedFileCount: Int
    public var removedByteCount: Int
    public var removedFilenames: [String]

    public init(removedFileCount: Int = 0, removedByteCount: Int = 0, removedFilenames: [String] = []) {
        self.removedFileCount = removedFileCount
        self.removedByteCount = removedByteCount
        self.removedFilenames = removedFilenames
    }
}

/// 最近一次备份失败记录（本地设备级元数据，不进入云同步业务记录）。
public struct BackupFailureRecord: Codable, Equatable, Sendable {
    public var at: Date
    public var message: String
    public var isAutomatic: Bool
    public var filename: String?

    public init(at: Date, message: String, isAutomatic: Bool, filename: String? = nil) {
        self.at = at
        self.message = message
        self.isAutomatic = isAutomatic
        self.filename = filename
    }
}

/// 本地 sidecar 索引（`index.json`）：记录备份元数据、最近成功/失败与自动备份状态。
/// 只保存在本机备份目录，不写入 SwiftData/CloudKit 业务记录，也不包含任何账本内容或密钥。
public struct BackupFileIndex: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var metadata: [BackupMetadata]
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var lastFailure: BackupFailureRecord?
    /// 最近一次自动备份成功时的时间 / 报表时区自然日 / 纯业务数据指纹。
    public var lastAutomaticBackupAt: Date?
    public var lastAutomaticDayKey: String?
    public var lastAutomaticFingerprint: String?
    /// 最近一次恢复前安全备份的文件名（用于重放恢复时返回 preRestoreBackup）。
    public var lastPreRestoreBackupFilename: String?

    public static let currentSchemaVersion = 1

    public init(
        schemaVersion: Int = BackupFileIndex.currentSchemaVersion,
        metadata: [BackupMetadata] = [],
        lastAttemptAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        lastFailure: BackupFailureRecord? = nil,
        lastAutomaticBackupAt: Date? = nil,
        lastAutomaticDayKey: String? = nil,
        lastAutomaticFingerprint: String? = nil,
        lastPreRestoreBackupFilename: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.metadata = metadata
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.lastFailure = lastFailure
        self.lastAutomaticBackupAt = lastAutomaticBackupAt
        self.lastAutomaticDayKey = lastAutomaticDayKey
        self.lastAutomaticFingerprint = lastAutomaticFingerprint
        self.lastPreRestoreBackupFilename = lastPreRestoreBackupFilename
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, metadata, lastAttemptAt, lastSuccessAt, lastFailure
        case lastAutomaticBackupAt, lastAutomaticDayKey, lastAutomaticFingerprint
        case lastPreRestoreBackupFilename
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.metadata = try container.decodeIfPresent([BackupMetadata].self, forKey: .metadata) ?? []
        self.lastAttemptAt = try container.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        self.lastSuccessAt = try container.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        self.lastFailure = try container.decodeIfPresent(BackupFailureRecord.self, forKey: .lastFailure)
        self.lastAutomaticBackupAt = try container.decodeIfPresent(Date.self, forKey: .lastAutomaticBackupAt)
        self.lastAutomaticDayKey = try container.decodeIfPresent(String.self, forKey: .lastAutomaticDayKey)
        self.lastAutomaticFingerprint = try container.decodeIfPresent(String.self, forKey: .lastAutomaticFingerprint)
        self.lastPreRestoreBackupFilename = try container.decodeIfPresent(String.self, forKey: .lastPreRestoreBackupFilename)
    }
}

/// 备份页展示状态汇总（最近成功、大小、失败状态等）。
public struct BackupStatusSummary: Equatable, Sendable {
    /// 目录中实际存在的备份（含损坏条目），按时间倒序。
    public var backups: [BackupMetadata]
    public var latestSuccess: BackupMetadata?
    public var latestAutomatic: BackupMetadata?
    public var latestManual: BackupMetadata?
    public var latestPreRestore: BackupMetadata?
    public var latestFailure: BackupFailureRecord?
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    /// 最近一次失败发生在最近一次成功之后（或从未成功）。
    public var hasFailureAfterLastSuccess: Bool
    public var totalByteCount: Int
    public var automaticCount: Int
    public var manualCount: Int
    public var preRestoreCount: Int
    public var corruptedCount: Int

    public init(
        backups: [BackupMetadata] = [],
        latestSuccess: BackupMetadata? = nil,
        latestAutomatic: BackupMetadata? = nil,
        latestManual: BackupMetadata? = nil,
        latestPreRestore: BackupMetadata? = nil,
        latestFailure: BackupFailureRecord? = nil,
        lastAttemptAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        hasFailureAfterLastSuccess: Bool = false,
        totalByteCount: Int = 0,
        automaticCount: Int = 0,
        manualCount: Int = 0,
        preRestoreCount: Int = 0,
        corruptedCount: Int = 0
    ) {
        self.backups = backups
        self.latestSuccess = latestSuccess
        self.latestAutomatic = latestAutomatic
        self.latestManual = latestManual
        self.latestPreRestore = latestPreRestore
        self.latestFailure = latestFailure
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.hasFailureAfterLastSuccess = hasFailureAfterLastSuccess
        self.totalByteCount = totalByteCount
        self.automaticCount = automaticCount
        self.manualCount = manualCount
        self.preRestoreCount = preRestoreCount
        self.corruptedCount = corruptedCount
    }

    /// 中文状态摘要（备份页可直接展示）。
    public var stateDescription: String {
        if let failure = latestFailure, hasFailureAfterLastSuccess {
            return "最近备份失败：\(failure.message)"
        }
        if latestSuccess != nil { return "最近备份成功" }
        if latestFailure != nil { return "最近备份失败：\(latestFailure?.message ?? "")" }
        return "尚未备份"
    }
}

public enum BackupFileStoreError: Error, LocalizedError, Equatable, Sendable {
    case directoryUnavailable(String)
    case writeFailed(String)
    case readFailed(String)
    case backupNotFound(String)
    case indexCorrupted(String)
    case invalidFilename(String)

    public var errorDescription: String? {
        switch self {
        case .directoryUnavailable(let detail): return "备份目录不可用：\(detail)"
        case .writeFailed(let detail): return "写入备份失败：\(detail)"
        case .readFailed(let detail): return "读取备份失败：\(detail)"
        case .backupNotFound(let detail): return "找不到备份文件：\(detail)"
        case .indexCorrupted(let detail): return "本地备份索引损坏：\(detail)"
        case .invalidFilename(let detail): return "备份文件名无效：\(detail)"
        }
    }
}

// MARK: - 备份快照

/// 一份完整 JSON 备份的数据 + 元数据 + 纯业务数据指纹。
public struct BackupSnapshot: Equatable, Sendable {
    /// 完整备份 JSON 字节（UTF-8 规范 JSON；包含全部当前代记录及墓碑）。
    public var data: Data
    /// 元数据（`filename` 在单独 `makeBackupData` 时为建议文件名；写盘后由文件服务更新为真实文件名）。
    public var metadata: BackupMetadata
    /// 与 `createdAt` / `appVersion` 无关的纯业务数据指纹；数据未变化时稳定，用于自动备份节流。
    public var fingerprint: String

    public init(data: Data, metadata: BackupMetadata, fingerprint: String) {
        self.data = data
        self.metadata = metadata
        self.fingerprint = fingerprint
    }
}

// MARK: - 本地备份文件服务

/// 本地备份文件服务（纯 Foundation；目录可注入，测试使用临时目录）。
///
/// 目录约定（默认）：`Application Support/Ledger/Backups/`
/// - `auto-<yyyy-MM-dd>.json`：按报表时区自然日的自动快照（同一天最多一份，数据变化时原子替换）；
/// - `manual-<yyyyMMdd-HHmmss>-<短随机>.json`：手工创建；
/// - `pre-restore-<yyyyMMdd-HHmmss>-<短随机>.json`：恢复前安全备份；
/// - `index.json`：sidecar 索引（`BackupMetadata` + 最近成功/失败 + 自动备份指纹），**不进入云同步业务记录**。
///
/// 所有写入均使用原子写（先写临时文件再替换）；失败不会破坏既有备份。iOS 上使用完整文件保护。
/// 保留策略只清理自动备份（默认保留最近 N 份日备份）；手工/恢复前备份须由用户显式删除或全量清空。
public struct BackupFileStore: Sendable {
    public static let indexFilename = "index.json"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.standardizedFileURL
    }

    /// 默认备份目录：`Application Support/Ledger/Backups`（不写死到具体用户名，测试请注入临时目录）。
    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Ledger", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
    }

    /// 使用默认受保护目录的备份文件服务（`Application Support/Ledger/Backups`）。
    public static func standard() -> BackupFileStore {
        BackupFileStore(directory: defaultDirectory())
    }

    // MARK: Paths / naming

    public func url(forFilename filename: String) -> URL {
        directory.appendingPathComponent(filename, isDirectory: false)
    }

    public func backupURL(for metadata: BackupMetadata) -> URL {
        url(forFilename: metadata.filename)
    }

    public var indexURL: URL { url(forFilename: Self.indexFilename) }

    /// 报表时区自然日 key（`yyyy-MM-dd`）。时区非法时回退 UTC，保证文件名稳定。
    public static func dayKey(for date: Date, timeZoneID: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 0)!
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 自动备份文件名：`auto-<报表时区自然日>.json`。
    public static func automaticFilename(for date: Date, timeZoneID: String) -> String {
        "auto-\(dayKey(for: date, timeZoneID: timeZoneID)).json"
    }

    static func timestampToken(_ date: Date, timeZoneID: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 0)!
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    static func metadataID(forFilename filename: String) -> UUID {
        DeterministicID.uuid("ledger.backup.file|\(filename)")
    }

    static func safeFilename(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = (trimmed as NSString).lastPathComponent
        guard !base.isEmpty, base != ".", base != "..", !base.hasPrefix("."),
              base.lowercased() != indexFilename,
              !base.contains("/"), !base.contains("\\") else { return nil }
        return base
    }

    // MARK: Directory / index

    public func ensureDirectory() throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw BackupFileStoreError.directoryUnavailable("备份路径不是目录：\(directory.path)")
            }
            return
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw BackupFileStoreError.directoryUnavailable("无法创建备份目录：\(error.localizedDescription)")
        }
        Self.applyDirectoryProtection(directory)
    }

    private static func applyDirectoryProtection(_ directory: URL) {
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: directory.path
        )
        #endif
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        do {
            try data.write(to: url, options: options)
        } catch {
            throw BackupFileStoreError.writeFailed("\(url.lastPathComponent)：\(error.localizedDescription)")
        }
    }

    public func loadIndex() throws -> BackupFileIndex {
        let url = indexURL
        guard FileManager.default.fileExists(atPath: url.path) else { return BackupFileIndex() }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw BackupFileStoreError.readFailed("无法读取备份索引：\(error.localizedDescription)")
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            return try decoder.decode(BackupFileIndex.self, from: data)
        } catch {
            throw BackupFileStoreError.indexCorrupted(error.localizedDescription)
        }
    }

    public func saveIndex(_ index: BackupFileIndex) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data: Data
        do {
            data = try encoder.encode(index)
        } catch {
            throw BackupFileStoreError.writeFailed("无法编码备份索引：\(error.localizedDescription)")
        }
        try writeAtomically(data, to: indexURL)
    }

    // MARK: Listing / reconciliation

    /// 扫描备份目录并校正 sidecar 索引；返回实际存在的备份（含损坏条目），按 `createdAt` 倒序。
    public func listBackups() throws -> [BackupMetadata] {
        try ensureDirectory()
        let fileManager = FileManager.default
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: directory.path)
        } catch {
            throw BackupFileStoreError.readFailed("无法列出备份目录：\(error.localizedDescription)")
        }
        var disk: [String: (size: Int, modifiedAt: Date)] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        for name in names where name.hasSuffix(".json") && name != Self.indexFilename && !name.hasPrefix(".") {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            if let values = try? url.resourceValues(forKeys: Set(keys)),
               values.isRegularFile == true {
                disk[name] = (values.fileSize ?? 0, values.contentModificationDate ?? Date())
            }
        }

        var index = (try? loadIndex()) ?? BackupFileIndex()
        var byFilename: [String: BackupMetadata] = [:]
        for meta in index.metadata where disk[meta.filename] != nil {
            byFilename[meta.filename] = meta
        }
        for (name, info) in disk {
            if let existing = byFilename[name], existing.byteCount == info.size, existing.state == "completed" {
                continue
            }
            let url = directory.appendingPathComponent(name, isDirectory: false)
            let kind = BackupFileKind(filename: name)
            if let data = try? Data(contentsOf: url), let envelope = try? BackupCodec.decode(data) {
                byFilename[name] = BackupMetadata(
                    id: Self.metadataID(forFilename: name),
                    createdAt: envelope.createdAt,
                    filename: name,
                    schemaVersion: envelope.schemaVersion,
                    byteCount: data.count,
                    checksum: envelope.checksum,
                    state: "completed",
                    isAutomatic: kind == .automatic
                )
            } else {
                let existing = byFilename[name]
                byFilename[name] = BackupMetadata(
                    id: Self.metadataID(forFilename: name),
                    createdAt: existing?.createdAt ?? info.modifiedAt,
                    filename: name,
                    schemaVersion: existing?.schemaVersion ?? 0,
                    byteCount: info.size,
                    checksum: existing?.checksum ?? "",
                    state: "corrupted",
                    isAutomatic: kind == .automatic
                )
            }
        }
        let sorted = Self.sortMetadataDescending(Array(byFilename.values))
        var needsSave = false
        if index.metadata != sorted {
            index.metadata = sorted
            needsSave = true
        }
        let latestSuccess = sorted.first(where: { $0.state == "completed" })?.createdAt
        if index.lastSuccessAt != latestSuccess {
            index.lastSuccessAt = latestSuccess
            needsSave = true
        }
        if needsSave {
            try saveIndex(index)
        }
        return sorted
    }

    private static func sortMetadataDescending(_ items: [BackupMetadata]) -> [BackupMetadata] {
        items.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.filename > rhs.filename
        }
    }

    /// 备份状态摘要：最近成功/大小/失败状态/各类数量。
    public func statusSummary() throws -> BackupStatusSummary {
        let backups = try listBackups()
        let index = (try? loadIndex()) ?? BackupFileIndex()
        let completed = backups.filter { $0.state == "completed" }
        let latestSuccess = completed.first
        let latestAutomatic = completed.first(where: { $0.isAutomatic })
        let latestManual = completed.first(where: { $0.fileKind == .manual })
        let latestPreRestore = completed.first(where: { $0.fileKind == .preRestore })
        let failure = index.lastFailure
        let failureAfterSuccess: Bool = {
            guard let failure else { return false }
            guard let successAt = latestSuccess?.createdAt else { return true }
            return failure.at >= successAt
        }()
        return BackupStatusSummary(
            backups: backups,
            latestSuccess: latestSuccess,
            latestAutomatic: latestAutomatic,
            latestManual: latestManual,
            latestPreRestore: latestPreRestore,
            latestFailure: failure,
            lastAttemptAt: index.lastAttemptAt,
            lastSuccessAt: latestSuccess?.createdAt,
            hasFailureAfterLastSuccess: failureAfterSuccess,
            totalByteCount: backups.reduce(0) { $0 + $1.byteCount },
            automaticCount: backups.filter { $0.isAutomatic }.count,
            manualCount: backups.filter { $0.fileKind == .manual }.count,
            preRestoreCount: backups.filter { $0.fileKind == .preRestore }.count,
            corruptedCount: backups.filter { $0.state != "completed" }.count
        )
    }

    // MARK: Read / export

    /// 读取备份文件字节（用于分享/导出/恢复）；默认校验封套与 checksum，损坏文件会抛中文错误。
    public func backupData(for metadata: BackupMetadata, verify: Bool = true) throws -> Data {
        let url = backupURL(for: metadata)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BackupFileStoreError.backupNotFound(metadata.filename)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw BackupFileStoreError.readFailed("\(metadata.filename)：\(error.localizedDescription)")
        }
        if verify {
            do {
                let envelope = try BackupCodec.decode(data)
                if !metadata.checksum.isEmpty, envelope.checksum.lowercased() != metadata.checksum.lowercased() {
                    throw BackupFileStoreError.readFailed("\(metadata.filename) 的校验值与本地索引不一致，可能被替换或损坏。")
                }
            } catch let error as BackupFileStoreError {
                throw error
            } catch {
                throw BackupFileStoreError.readFailed("\(metadata.filename) 完整性校验失败：\(error.localizedDescription)")
            }
        }
        return data
    }

    // MARK: Write

    /// 写入一份备份快照（原子写 + 更新 sidecar 索引 + 自动备份保留策略）。
    ///
    /// - `kind == .automatic`：文件名固定为 `auto-<报表时区自然日>.json`，同一自然日覆盖为最新快照；
    ///   写入后只保留最近 `retentionCount` 份自动备份（`retentionCount < 1` 表示不清理）。
    /// - `kind == .manual` / `.preRestore`：每次生成唯一文件名，不参与自动保留清理。
    public func writeBackup(
        _ snapshot: BackupSnapshot,
        kind: BackupFileKind = .manual,
        reportingTimeZoneID: String,
        retentionCount: Int = 7,
        filename: String? = nil
    ) throws -> BackupWriteResult {
        try ensureDirectory()
        let createdAt = snapshot.metadata.createdAt
        let dayKey = Self.dayKey(for: createdAt, timeZoneID: reportingTimeZoneID)
        let resolvedFilename: String
        if let filename {
            guard let safe = Self.safeFilename(filename) else {
                throw BackupFileStoreError.invalidFilename("“\(filename)”不是安全的备份文件名（不得包含路径、不得为 index.json 或隐藏文件）。")
            }
            resolvedFilename = safe
        } else {
            switch kind {
            case .automatic:
                resolvedFilename = "auto-\(dayKey).json"
            case .manual:
                resolvedFilename = "manual-\(Self.timestampToken(createdAt, timeZoneID: reportingTimeZoneID))-\(Self.randomToken()).json"
            case .preRestore:
                resolvedFilename = "pre-restore-\(Self.timestampToken(createdAt, timeZoneID: reportingTimeZoneID))-\(Self.randomToken()).json"
            }
        }
        let fileURL = url(forFilename: resolvedFilename)
        let replacedExisting = FileManager.default.fileExists(atPath: fileURL.path)
        try writeAtomically(snapshot.data, to: fileURL)
        Self.applyDirectoryProtection(directory)

        var index = (try? loadIndex()) ?? BackupFileIndex()
        let metadata = BackupMetadata(
            id: Self.metadataID(forFilename: resolvedFilename),
            createdAt: createdAt,
            filename: resolvedFilename,
            schemaVersion: snapshot.metadata.schemaVersion,
            byteCount: snapshot.data.count,
            checksum: snapshot.metadata.checksum,
            state: "completed",
            isAutomatic: kind == .automatic
        )
        index.metadata.removeAll { $0.filename == resolvedFilename || $0.id == metadata.id }
        index.metadata.append(metadata)
        index.lastAttemptAt = Self.later(index.lastAttemptAt, createdAt)
        index.lastSuccessAt = Self.later(index.lastSuccessAt, createdAt)
        if kind == .automatic {
            index.lastAutomaticBackupAt = createdAt
            index.lastAutomaticDayKey = dayKey
            index.lastAutomaticFingerprint = snapshot.fingerprint
        }
        if kind == .preRestore {
            index.lastPreRestoreBackupFilename = resolvedFilename
        }

        // 自动备份保留策略：只清理最旧的自动备份；手工/恢复前备份不受影响。
        var pruned: [BackupMetadata] = []
        if kind == .automatic, retentionCount > 0 {
            let others = Self.sortMetadataDescending(index.metadata.filter { $0.isAutomatic && $0.filename != resolvedFilename })
            let keepOthers = max(0, retentionCount - 1)
            let toRemove = Array(others.dropFirst(keepOthers))
            for old in toRemove {
                let oldURL = url(forFilename: old.filename)
                if FileManager.default.fileExists(atPath: oldURL.path) {
                    do {
                        try FileManager.default.removeItem(at: oldURL)
                    } catch {
                        throw BackupFileStoreError.writeFailed("无法清理旧自动备份 \(old.filename)：\(error.localizedDescription)")
                    }
                }
            }
            let removedNames = Set(toRemove.map(\.filename))
            index.metadata.removeAll { removedNames.contains($0.filename) }
            pruned = toRemove
        }

        index.metadata = Self.sortMetadataDescending(index.metadata)
        if let latest = index.metadata.first(where: { $0.state == "completed" }) {
            index.lastSuccessAt = latest.createdAt
        }
        try saveIndex(index)
        return BackupWriteResult(metadata: metadata, replacedExistingFile: replacedExisting, pruned: pruned, index: index)
    }

    /// 失败时登记失败状态（保留旧备份与既有索引；`lastSuccessAt` 不变）。
    @discardableResult
    public func recordFailure(
        at: Date,
        message: String,
        isAutomatic: Bool,
        filename: String? = nil
    ) throws -> BackupFileIndex {
        try ensureDirectory()
        var index = (try? loadIndex()) ?? BackupFileIndex()
        index.lastAttemptAt = Self.later(index.lastAttemptAt, at)
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        index.lastFailure = BackupFailureRecord(
            at: at,
            message: trimmed.isEmpty ? "备份失败" : trimmed,
            isAutomatic: isAutomatic,
            filename: filename
        )
        try saveIndex(index)
        return index
    }

    // MARK: Delete / retention

    /// 删除单份备份（按元数据）。不存在时也清理索引条目，不抛错。
    public func deleteBackup(_ metadata: BackupMetadata) throws {
        try ensureDirectory()
        let fileURL = backupURL(for: metadata)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                throw BackupFileStoreError.writeFailed("无法删除 \(metadata.filename)：\(error.localizedDescription)")
            }
        }
        var index = (try? loadIndex()) ?? BackupFileIndex()
        index.metadata.removeAll { $0.filename == metadata.filename || $0.id == metadata.id }
        if index.lastPreRestoreBackupFilename == metadata.filename {
            index.lastPreRestoreBackupFilename = nil
        }
        index.metadata = Self.sortMetadataDescending(index.metadata)
        index.lastSuccessAt = index.metadata.first(where: { $0.state == "completed" })?.createdAt
        if let latestAuto = index.metadata.first(where: { $0.isAutomatic }) {
            index.lastAutomaticBackupAt = latestAuto.createdAt
            index.lastAutomaticDayKey = Self.dayKeyFromAutomaticFilename(latestAuto.filename)
        } else {
            index.lastAutomaticBackupAt = nil
            index.lastAutomaticDayKey = nil
            index.lastAutomaticFingerprint = nil
        }
        try saveIndex(index)
    }

    public func deleteBackup(id: UUID) throws {
        let backups = try listBackups()
        guard let match = backups.first(where: { $0.id == id }) else {
            throw BackupFileStoreError.backupNotFound("ID \(id.uuidString)")
        }
        try deleteBackup(match)
    }

    /// 清理超出保留数量的自动备份（只动自动备份；返回被删除的条目）。
    public func pruneAutomaticBackups(keeping count: Int) throws -> [BackupMetadata] {
        let backups = try listBackups()
        let automatics = Self.sortMetadataDescending(backups.filter { $0.isAutomatic })
        let keep = max(0, count)
        guard automatics.count > keep else { return [] }
        let toRemove = Array(automatics.dropFirst(keep))
        var index = (try? loadIndex()) ?? BackupFileIndex()
        for old in toRemove {
            let oldURL = url(forFilename: old.filename)
            if FileManager.default.fileExists(atPath: oldURL.path) {
                do {
                    try FileManager.default.removeItem(at: oldURL)
                } catch {
                    throw BackupFileStoreError.writeFailed("无法清理自动备份 \(old.filename)：\(error.localizedDescription)")
                }
            }
            let oldID = old.id
            let oldName = old.filename
            index.metadata.removeAll { $0.id == oldID || $0.filename == oldName }
        }
        index.metadata = Self.sortMetadataDescending(index.metadata)
        index.lastSuccessAt = index.metadata.first(where: { $0.state == "completed" })?.createdAt
        if let latestAuto = index.metadata.first(where: { $0.isAutomatic }) {
            index.lastAutomaticBackupAt = latestAuto.createdAt
            index.lastAutomaticDayKey = Self.dayKeyFromAutomaticFilename(latestAuto.filename)
        } else {
            index.lastAutomaticBackupAt = nil
            index.lastAutomaticDayKey = nil
            index.lastAutomaticFingerprint = nil
        }
        try saveIndex(index)
        return toRemove
    }

    /// 清空整个备份目录（应用管理的全部备份：自动、手工、恢复前备份与索引）。
    /// 外部导出/用户自行保存到 Files/iCloud Drive 的副本不在此目录，不受影响。
    @discardableResult
    public func deleteAllBackups() throws -> BackupDeleteResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else {
            return BackupDeleteResult()
        }
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: directory.path)
        } catch {
            throw BackupFileStoreError.readFailed("无法列出备份目录：\(error.localizedDescription)")
        }
        var removedNames: [String] = []
        var removedBytes = 0
        for name in names {
            let itemURL = directory.appendingPathComponent(name, isDirectory: false)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: itemURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let isIndex = name == Self.indexFilename
            let size = (try? fileManager.attributesOfItem(atPath: itemURL.path)[.size] as? NSNumber)?.intValue ?? 0
            do {
                try fileManager.removeItem(at: itemURL)
            } catch {
                throw BackupFileStoreError.writeFailed("无法删除备份文件 \(name)：\(error.localizedDescription)")
            }
            // 清理计数只统计备份文件本身（自动/手工/恢复前）；sidecar 索引一并删除但不计入份数/字节。
            if !isIndex {
                removedNames.append(name)
                removedBytes += size
            }
        }
        return BackupDeleteResult(removedFileCount: removedNames.count, removedByteCount: removedBytes, removedFilenames: removedNames.sorted())
    }

    // MARK: Internal helpers

    private static func later(_ lhs: Date?, _ rhs: Date) -> Date {
        guard let lhs else { return rhs }
        return max(lhs, rhs)
    }

    private static func randomToken() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
    }

    private static func dayKeyFromAutomaticFilename(_ filename: String) -> String? {
        guard filename.hasPrefix("auto-"), filename.hasSuffix(".json") else { return nil }
        let start = filename.index(filename.startIndex, offsetBy: 5)
        let end = filename.index(filename.endIndex, offsetBy: -5)
        guard start < end else { return nil }
        return String(filename[start..<end])
    }
}
