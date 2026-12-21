import Foundation
import CoreFoundation
import CryptoKit

/// 完整 JSON 备份的编解码入口。
///
/// 设计要点：
/// - **规范 JSON**：key 升序、无多余空白、不转义 `/`、UTF-8 无 BOM；日期为 Unix 毫秒（Int64）。
///   共享的 `RecordPayloadCodec` 已定义同样的 payload 编码约定（毫秒日期 + sortedKeys），
///   备份信封与 payloadData 文本都复用该约定。
/// - **checksum**：`SHA-256`，64 位小写十六进制，覆盖除 `checksum` 自身以外的**全部**封套字段
///   （含 format/schemaVersion/appVersion/createdAt/datasetID/generation/dataset/settings/records/
///   algorithm 以及 records 内每条记录的所有字段与 payloadData 原文）。校验时按原始 JSON 对象
///   去掉 `checksum` 后重新规范序列化再计算，因此字段顺序/空白不影响校验，而任何字段改动都会失配。
///   摘要**不是**身份鉴权，也不是加密。
/// - **前向版本拒绝**：`schemaVersion > currentSchemaVersion` 在解析记录之前即抛出
///   `BackupError.unsupportedSchemaVersion`，不返回部分结果、不触碰任何存储。
/// - **严格字段**：封套顶层、dataset、settings、notificationPreferences、每条 record 出现未知字段
///   一律拒绝（`BackupError.unexpectedField`），避免“校验通过但数据被静默忽略”。
/// - **不得只验 checksum**：`decodeAndVerify` 在摘要通过后继续执行 `BackupValidator` 的
///   记录/领域/引用/累计校验（复用 `LedgerProjectionEngine` 与 `TransactionIntegrityAuditor`）。
public enum BackupCodec {
    public static let format = BackupFormat.identifier
    public static let currentSchemaVersion = BackupFormat.currentSchemaVersion
    public static let checksumAlgorithm = BackupFormat.checksumAlgorithm

    // MARK: - 规范 JSON / SHA-256

    /// 规范 JSON 数据：按 key 升序、无多余空白、不转义斜杠，UTF-8 无 BOM。
    /// 仅适用于 JSON 对象/数组（与 `JSONSerialization` 一致）；用于 checksum 输入与稳定输出。
    public static func canonicalJSONData<T: Encodable>(_ value: T) throws -> Data {
        let encoded: Data
        do {
            encoded = try RecordPayloadCodec.encode(value)
        } catch {
            throw BackupError.encodingFailed(detail: "无法编码为 JSON：\(error.localizedDescription)")
        }
        return try canonicalize(encodedJSON: encoded)
    }

    /// 对已编码的 JSON 字节做规范重排（解析 → sortedKeys + withoutEscapingSlashes 重新序列化）。
    public static func canonicalize(encodedJSON data: Data) throws -> Data {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw BackupError.encodingFailed(detail: "内部 JSON 无法解析：\(error.localizedDescription)")
        }
        do {
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        } catch {
            throw BackupError.encodingFailed(detail: "无法生成规范 JSON：\(error.localizedDescription)")
        }
    }

    /// SHA-256（小写十六进制）。
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-256（小写十六进制），先按 UTF-8 编码。
    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    /// 计算封套的 SHA-256（覆盖除 `checksum` 自身外的全部字段）。不要求当前 `checksum` 值正确。
    public static func computeChecksum(for envelope: BackupEnvelope) throws -> String {
        let body = BackupChecksumBody(envelope)
        let canonical = try canonicalJSONData(body)
        return sha256Hex(canonical)
    }

    /// 计算并写回 `envelope.checksum`，返回摘要。不执行领域校验（供测试/迁移工具构造封套）。
    @discardableResult
    public static func seal(_ envelope: inout BackupEnvelope) throws -> String {
        let checksum = try computeChecksum(for: envelope)
        envelope.checksum = checksum
        return checksum
    }

    // MARK: - 编码

    /// 编码为完整备份 JSON。
    ///
    /// - Parameters:
    ///   - validate: 默认 `true`：先校验（`BackupValidator.validate`），任何 error 级问题都会抛
    ///     `BackupError.validationFailed`，保证写出的备份可被自己恢复。`false` 仅供测试/迁移构造
    ///     带合法摘要的非法封套，生产代码不要使用。
    ///   - prettyPrinted: 格式化输出（人工阅读）；不影响 checksum（校验基于规范正文，不基于文件字节）。
    public static func encode(
        _ envelope: BackupEnvelope,
        validate: Bool = true,
        prettyPrinted: Bool = false
    ) throws -> Data {
        var sealed = envelope
        let checksum = try computeChecksum(for: sealed)
        sealed.checksum = checksum
        if validate {
            let report = BackupValidator.validate(sealed)
            guard report.isValid else {
                throw BackupError.validationFailed(report.errors)
            }
        }
        return try serialize(sealed, prettyPrinted: prettyPrinted)
    }

    /// 生成封套（已写入正确 checksum，但不做领域校验）。
    public static func makeEnvelope(
        dataset: LedgerDataset,
        settings: LedgerSettings,
        storedRecords: [StoredRecord],
        appVersion: String,
        createdAt: Date = Date()
    ) throws -> BackupEnvelope {
        let records = try storedRecords.map { try BackupStoredRecord($0) }
        return try makeEnvelope(
            dataset: dataset,
            settings: settings,
            records: records,
            appVersion: appVersion,
            createdAt: createdAt
        )
    }

    /// 生成封套（已写入正确 checksum，但不做领域校验）。
    public static func makeEnvelope(
        dataset: LedgerDataset,
        settings: LedgerSettings,
        records: [BackupStoredRecord],
        appVersion: String,
        createdAt: Date = Date()
    ) throws -> BackupEnvelope {
        var envelope = BackupEnvelope(
            dataset: dataset,
            settings: settings,
            records: records,
            appVersion: appVersion,
            createdAt: createdAt
        )
        try seal(&envelope)
        return envelope
    }

    /// 便捷编码：由领域 `LedgerDataset` + `LedgerSettings` + 存储层 `StoredRecord` 数组生成完整备份。
    public static func encode(
        dataset: LedgerDataset,
        settings: LedgerSettings,
        storedRecords: [StoredRecord],
        appVersion: String,
        createdAt: Date = Date(),
        validate: Bool = true,
        prettyPrinted: Bool = false
    ) throws -> Data {
        let envelope = try makeEnvelope(
            dataset: dataset,
            settings: settings,
            storedRecords: storedRecords,
            appVersion: appVersion,
            createdAt: createdAt
        )
        return try encode(envelope, validate: validate, prettyPrinted: prettyPrinted)
    }

    /// 便捷编码：由 `BackupStoredRecord` 数组生成完整备份。
    public static func encode(
        dataset: LedgerDataset,
        settings: LedgerSettings,
        records: [BackupStoredRecord],
        appVersion: String,
        createdAt: Date = Date(),
        validate: Bool = true,
        prettyPrinted: Bool = false
    ) throws -> Data {
        let envelope = try makeEnvelope(
            dataset: dataset,
            settings: settings,
            records: records,
            appVersion: appVersion,
            createdAt: createdAt
        )
        return try encode(envelope, validate: validate, prettyPrinted: prettyPrinted)
    }

    private static func serialize(_ envelope: BackupEnvelope, prettyPrinted: Bool) throws -> Data {
        let encoded: Data
        do {
            encoded = try RecordPayloadCodec.encode(envelope)
        } catch {
            throw BackupError.encodingFailed(detail: error.localizedDescription)
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: encoded, options: [])
        } catch {
            throw BackupError.encodingFailed(detail: "封套 JSON 无法解析：\(error.localizedDescription)")
        }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted { options.insert(.prettyPrinted) }
        do {
            return try JSONSerialization.data(withJSONObject: object, options: options)
        } catch {
            throw BackupError.encodingFailed(detail: "无法输出规范 JSON：\(error.localizedDescription)")
        }
    }

    // MARK: - 从存储层记录集合直接生成备份

    /// 便捷集成：直接把存储层 `fetchAll()` 的全部记录（可含 dataset/settings 记录与旧代记录）
    /// 生成备份封套。
    ///
    /// 选择规则：
    /// - 用 `LedgerProjectionEngine` 选出活动数据集（最高 generation，同代取 datasetID 升序）；
    /// - 仅纳入 `datasetID`/`generation` 等于活动数据集的业务记录（含 tombstone 与历史 revision）；
    /// - `dataset`/`settings` 记录被提升到封套顶层，不会重复进入 `records`；旧 generation 记录被忽略；
    /// - 业务记录按 `(entityType, logicalID, revisionID)` 排序，同一记录集合生成稳定可复现的备份。
    ///
    /// 找不到活动 dataset 记录时抛 `BackupError.missingDataset`（中文提示）。
    public static func makeEnvelope(
        fromStoredRecords records: [StoredRecord],
        appVersion: String,
        createdAt: Date = Date()
    ) throws -> BackupEnvelope {
        let projection = LedgerProjectionEngine.build(records: records, now: createdAt)
        guard let dataset = projection.dataset else {
            throw BackupError.missingDataset
        }
        // 尽量保留存储中的原始 settings（即使非法也让校验器发现，而不是静默使用引擎修复后的值）。
        let settings: LedgerSettings
        let settingsCandidates = records
            .filter {
                $0.entityType == .settings && $0.deletedAt == nil
                    && $0.datasetID == dataset.id && $0.generation == dataset.generation
            }
            .sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.revisionID.uuidString < $1.revisionID.uuidString
            }
        if let raw = settingsCandidates.first,
           let decoded = try? RecordPayloadCodec.decode(LedgerSettings.self, from: raw.payloadData) {
            settings = decoded
        } else {
            settings = projection.settings
        }
        let business = records
            .filter {
                $0.datasetID == dataset.id && $0.generation == dataset.generation
                    && $0.entityType != .dataset && $0.entityType != .settings
            }
            .sorted { lhs, rhs in
                if lhs.entityType.rawValue != rhs.entityType.rawValue {
                    return lhs.entityType.rawValue < rhs.entityType.rawValue
                }
                if lhs.logicalID.uuidString != rhs.logicalID.uuidString {
                    return lhs.logicalID.uuidString < rhs.logicalID.uuidString
                }
                return lhs.revisionID.uuidString < rhs.revisionID.uuidString
            }
        let wire = try business.map { try BackupStoredRecord($0) }
        return try makeEnvelope(
            dataset: dataset,
            settings: settings,
            records: wire,
            appVersion: appVersion,
            createdAt: createdAt
        )
    }

    /// 便捷集成：从存储层全部记录直接生成完整备份数据（等价于 `makeEnvelope(fromStoredRecords:)` + `encode`）。
    public static func encode(
        fromStoredRecords records: [StoredRecord],
        appVersion: String,
        createdAt: Date = Date(),
        validate: Bool = true,
        prettyPrinted: Bool = false
    ) throws -> Data {
        let envelope = try makeEnvelope(fromStoredRecords: records, appVersion: appVersion, createdAt: createdAt)
        return try encode(envelope, validate: validate, prettyPrinted: prettyPrinted)
    }

    // MARK: - 解码

    /// 解码并校验封套级约束（格式、schema 版本、未知字段、摘要算法、SHA-256 checksum）。
    /// 不做记录/领域校验，返回的 `BackupEnvelope` 已通过完整性摘要校验。
    public static func decode(_ data: Data) throws -> BackupEnvelope {
        try decodeEnvelope(data, verifyChecksum: true)
    }

    /// 解码 + 完整性/领域校验；全部通过才返回 `VerifiedBackup`，否则抛中文 `BackupError`，
    /// **不产生部分结果**。`warning` 级问题保留在 `VerifiedBackup.warnings` 中。
    public static func decodeAndVerify(_ data: Data) throws -> VerifiedBackup {
        let envelope = try decode(data)
        let report = BackupValidator.validate(envelope)
        guard report.isValid else {
            throw BackupError.validationFailed(report.errors)
        }
        let stored: [StoredRecord]
        do {
            stored = try envelope.records.map { try $0.toStoredRecord() }
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.validationFailed([
                BackupValidationIssue(
                    code: .identityMismatch,
                    severity: .error,
                    message: "记录无法映射回 StoredRecord：\(error.localizedDescription)"
                )
            ])
        }
        return VerifiedBackup(
            envelope: envelope,
            dataset: envelope.ledgerDataset,
            settings: envelope.settings,
            storedRecords: stored,
            payloads: report.payloads,
            preview: report.preview,
            warnings: report.warnings
        )
    }

    /// 恢复预览入口：**不抛错**。即使摘要不符、领域非法也能返回中文问题与（结构可读时）预览计数；
    /// JSON 损坏/前向版本/未知 format 时 `preview == nil`，`issues` 给出原因。
    /// 本方法只读，不修改任何数据。
    public static func inspect(_ data: Data) -> BackupInspection {
        do {
            let envelope = try decode(data)
            let report = BackupValidator.validate(envelope)
            return BackupInspection(preview: report.preview, issues: report.issues)
        } catch let error as BackupError {
            // 摘要不符时仍尽量给出预览（结构可读）；校验会重新报告 checksumMismatch。
            if let envelope = try? decodeEnvelope(data, verifyChecksum: false) {
                let report = BackupValidator.validate(envelope)
                if !report.issues.isEmpty {
                    return BackupInspection(preview: report.preview, issues: report.issues)
                }
            }
            return BackupInspection(preview: nil, issues: [issue(from: error)])
        } catch {
            return BackupInspection(
                preview: nil,
                issues: [
                    BackupValidationIssue(
                        code: .invalidEnvelope,
                        severity: .error,
                        message: "读取备份失败：\(error.localizedDescription)"
                    )
                ]
            )
        }
    }

    /// `inspect` 的别名，语义为“恢复前预览”。
    public static func preview(_ data: Data) -> BackupInspection {
        inspect(data)
    }

    // MARK: - 比较

    public static func comparison(
        backup: BackupPreview,
        current: BackupCountSnapshot
    ) -> BackupRestoreComparison {
        BackupRestoreComparison(backup: backup.countSnapshot, current: current)
    }

    public static func comparison(
        backup: VerifiedBackup,
        current: BackupCountSnapshot
    ) -> BackupRestoreComparison {
        BackupRestoreComparison(backup: backup.preview.countSnapshot, current: current)
    }

    public static func comparison(
        backup: BackupCountSnapshot,
        current: BackupCountSnapshot
    ) -> BackupRestoreComparison {
        BackupRestoreComparison(backup: backup, current: current)
    }

    // MARK: - 恢复计划（转发 BackupRestorePlanner）

    public static func makeRestorePlan(
        from backup: VerifiedBackup,
        target: BackupRestoreTarget
    ) throws -> RestorePlan {
        try BackupRestorePlanner.makeRestorePlan(from: backup, target: target)
    }

    public static func makeRestorePlan(
        from backup: VerifiedBackup,
        currentDatasetID: UUID,
        currentGeneration: Int64,
        deviceID: String,
        newDatasetID: UUID = UUID(),
        now: Date = Date()
    ) throws -> RestorePlan {
        try BackupRestorePlanner.makeRestorePlan(
            from: backup,
            currentDatasetID: currentDatasetID,
            currentGeneration: currentGeneration,
            deviceID: deviceID,
            newDatasetID: newDatasetID,
            now: now
        )
    }

    public static func makeEmptyGenerationPlan(
        settings: LedgerSettings,
        target: BackupRestoreTarget
    ) throws -> RestorePlan {
        try BackupRestorePlanner.makeEmptyGenerationPlan(settings: settings, target: target)
    }

    public static func makeEmptyGenerationPlan(
        settings: LedgerSettings,
        currentDatasetID: UUID,
        currentGeneration: Int64,
        deviceID: String,
        newDatasetID: UUID = UUID(),
        now: Date = Date()
    ) throws -> RestorePlan {
        try BackupRestorePlanner.makeEmptyGenerationPlan(
            settings: settings,
            currentDatasetID: currentDatasetID,
            currentGeneration: currentGeneration,
            deviceID: deviceID,
            newDatasetID: newDatasetID,
            now: now
        )
    }

    // MARK: - 解码内部实现

    /// 封套顶层允许的 JSON key（`records` 内字段见 `recordKeys`）。
    static let topLevelKeys: Set<String> = [
        "format", "schemaVersion", "appVersion", "createdAt", "datasetID", "generation",
        "dataset", "settings", "records", "algorithm", "checksum"
    ]
    static let datasetKeys: Set<String> = [
        "status", "createdAt", "parentGeneration", "parentDatasetID"
    ]
    static let settingsKeys: Set<String> = [
        "id", "reportingTimeZoneID", "defaultCurrencyCode", "firstWeekday", "onboardingCompleted",
        "autoBackupEnabled", "backupRetentionCount", "notificationPreferences",
        "widgetShowsSensitiveAmounts", "widgetCurrencyCode"
    ]
    static let notificationPreferenceKeys: Set<String> = [
        "recurringReminders", "budgetAlerts", "dailyReminderEnabled", "dailyReminderHour", "dailyReminderMinute"
    ]
    static let recordKeys: Set<String> = [
        "recordID", "logicalID", "entityType", "datasetID", "generation", "revisionID",
        "parentRevisionID", "deviceID", "createdAt", "updatedAt", "deletedAt",
        "payloadVersion", "payloadData"
    ]

    static func isValidChecksumHex(_ value: String) -> Bool {
        guard value.count == BackupFormat.checksumHexLength else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 97...102, 65...70: return true
            default: return false
            }
        }
    }

    private static func decodeEnvelope(_ data: Data, verifyChecksum: Bool) throws -> BackupEnvelope {
        guard !data.isEmpty else { throw BackupError.emptyData }

        let rawAny: Any
        do {
            rawAny = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw BackupError.invalidJSON(detail: error.localizedDescription)
        }
        guard let raw = rawAny as? [String: Any] else {
            throw BackupError.notBackupObject
        }

        // 1) 先读 format / schemaVersion：前向版本必须在解析记录之前拒绝。
        guard let formatValue = raw["format"] else { throw BackupError.missingField("format") }
        guard let format = formatValue as? String else {
            throw BackupError.malformedField(path: "format", detail: "必须是字符串")
        }
        guard format == BackupFormat.identifier else {
            throw BackupError.unsupportedFormat(found: format)
        }

        guard let versionValue = raw["schemaVersion"] else { throw BackupError.missingField("schemaVersion") }
        guard !isJSONBoolean(versionValue), let schemaVersion = versionValue as? Int else {
            throw BackupError.malformedField(path: "schemaVersion", detail: "必须是整数")
        }
        if schemaVersion > BackupFormat.currentSchemaVersion {
            throw BackupError.unsupportedSchemaVersion(
                found: schemaVersion,
                supported: BackupFormat.currentSchemaVersion
            )
        }
        if schemaVersion < 1 {
            throw BackupError.invalidSchemaVersion(schemaVersion)
        }
        if schemaVersion != BackupFormat.currentSchemaVersion {
            throw BackupError.unsupportedLegacySchemaVersion(
                found: schemaVersion,
                supported: BackupFormat.currentSchemaVersion
            )
        }

        // 2) 严格字段白名单（顶层 / dataset / settings / 每条 record）。
        if let unexpected = unknownKeys(in: raw, allowed: topLevelKeys).first {
            throw BackupError.unexpectedField(unexpected)
        }
        if let datasetRaw = raw["dataset"] as? [String: Any],
           let unexpected = unknownKeys(in: datasetRaw, allowed: datasetKeys).first {
            throw BackupError.unexpectedField("dataset.\(unexpected)")
        }
        if let settingsRaw = raw["settings"] as? [String: Any] {
            if let unexpected = unknownKeys(in: settingsRaw, allowed: settingsKeys).first {
                throw BackupError.unexpectedField("settings.\(unexpected)")
            }
            if let prefsRaw = settingsRaw["notificationPreferences"] as? [String: Any],
               let unexpected = unknownKeys(in: prefsRaw, allowed: notificationPreferenceKeys).first {
                throw BackupError.unexpectedField("settings.notificationPreferences.\(unexpected)")
            }
        }
        if let recordsRaw = raw["records"] {
            guard let recordsArray = recordsRaw as? [Any] else {
                throw BackupError.malformedField(path: "records", detail: "必须是数组")
            }
            for (index, item) in recordsArray.enumerated() {
                guard let recordRaw = item as? [String: Any] else {
                    throw BackupError.malformedField(path: "records[\(index)]", detail: "必须是 JSON 对象")
                }
                if let unexpected = unknownKeys(in: recordRaw, allowed: recordKeys).first {
                    throw BackupError.unexpectedField("records[\(index)].\(unexpected)")
                }
            }
        }

        // 3) 摘要算法与 checksum 格式。
        guard let algorithmValue = raw["algorithm"] else { throw BackupError.missingField("algorithm") }
        guard let algorithm = algorithmValue as? String else {
            throw BackupError.malformedField(path: "algorithm", detail: "必须是字符串")
        }
        guard algorithm == BackupFormat.checksumAlgorithm else {
            throw BackupError.unsupportedChecksumAlgorithm(algorithm)
        }
        guard let checksumValue = raw["checksum"] else { throw BackupError.missingField("checksum") }
        guard let storedChecksum = checksumValue as? String else {
            throw BackupError.invalidChecksum(detail: "checksum 必须是字符串")
        }
        guard isValidChecksumHex(storedChecksum) else {
            throw BackupError.invalidChecksum(
                detail: "checksum 必须是 \(BackupFormat.checksumHexLength) 位十六进制 SHA-256（当前为“\(storedChecksum)”）"
            )
        }

        // 4) 类型化解码（按共享毫秒日期 + sortedKeys 约定）。
        let envelope: BackupEnvelope
        do {
            envelope = try RecordPayloadCodec.makeDecoder().decode(BackupEnvelope.self, from: data)
        } catch let error as DecodingError {
            throw mapDecodingError(error)
        } catch {
            throw BackupError.malformedField(path: "$", detail: error.localizedDescription)
        }

        // 5) 摘要校验：对原始 JSON 对象去掉 checksum 后规范序列化再哈希，覆盖所有业务字段。
        guard verifyChecksum else { return envelope }
        let body = raw.filter { $0.key != "checksum" }
        let canonicalBody: Data
        do {
            canonicalBody = try JSONSerialization.data(
                withJSONObject: body,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw BackupError.invalidJSON(detail: "无法规范化封套正文：\(error.localizedDescription)")
        }
        let computed = sha256Hex(canonicalBody)
        if storedChecksum.lowercased() != computed {
            throw BackupError.checksumMismatch(stored: storedChecksum, computed: computed)
        }
        return envelope
    }

    /// 在 Darwin 上 `NSNumber(value: 1) is Bool` 也为 true，必须用 CoreFoundation 类型 ID 区分 JSON 布尔。
    private static func isJSONBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func unknownKeys(in dictionary: [String: Any], allowed: Set<String>) -> [String] {
        dictionary.keys.filter { !allowed.contains($0) }.sorted()
    }

    private static func mapDecodingError(_ error: DecodingError) -> BackupError {
        func render(_ codingPath: [CodingKey], extra: String? = nil) -> String {
            var result = ""
            for key in codingPath {
                if let index = key.intValue {
                    result += "[\(index)]"
                } else {
                    if !result.isEmpty { result += "." }
                    result += key.stringValue
                }
            }
            if let extra {
                if let index = Int(extra) {
                    result += "[\(index)]"
                } else {
                    if !result.isEmpty { result += "." }
                    result += extra
                }
            }
            return result.isEmpty ? "$" : result
        }
        switch error {
        case .keyNotFound(let key, let context):
            if context.codingPath.isEmpty { return .missingField(key.stringValue) }
            return .malformedField(path: render(context.codingPath, extra: key.stringValue), detail: "缺少必要字段")
        case .typeMismatch(_, let context):
            return .malformedField(path: render(context.codingPath), detail: "字段类型不匹配")
        case .valueNotFound(_, let context):
            return .malformedField(path: render(context.codingPath), detail: "字段值缺失（应为非空）")
        case .dataCorrupted(let context):
            return .malformedField(path: render(context.codingPath), detail: "字段数据损坏或无法解析")
        @unknown default:
            return .malformedField(path: "$", detail: "未知的解码错误")
        }
    }

    private static func issue(from error: BackupError) -> BackupValidationIssue {
        let code: BackupValidationCode
        switch error {
        case .unsupportedFormat:
            code = .invalidFormat
        case .unsupportedSchemaVersion, .unsupportedLegacySchemaVersion, .invalidSchemaVersion:
            code = .unsupportedSchemaVersion
        case .unsupportedChecksumAlgorithm:
            code = .unsupportedChecksumAlgorithm
        case .invalidChecksum:
            code = .invalidChecksum
        case .checksumMismatch:
            code = .checksumMismatch
        case .invalidRestoreTarget:
            code = .invalidRestoreTarget
        case .missingDataset:
            code = .invalidDataset
        case .validationFailed(let issues):
            return issues.first ?? BackupValidationIssue(
                code: .invalidEnvelope,
                severity: .error,
                message: error.errorDescription ?? "备份校验未通过"
            )
        default:
            code = .invalidEnvelope
        }
        return BackupValidationIssue(
            code: code,
            severity: .error,
            message: error.errorDescription ?? "读取备份失败"
        )
    }
}

/// checksum 正文：封套去掉 `checksum` 字段后的全部字段。
private struct BackupChecksumBody: Encodable {
    let format: String
    let schemaVersion: Int
    let appVersion: String
    let createdAt: Date
    let datasetID: UUID
    let generation: Int64
    let dataset: BackupDatasetInfo
    let settings: LedgerSettings
    let records: [BackupStoredRecord]
    let algorithm: String

    init(_ envelope: BackupEnvelope) {
        self.format = envelope.format
        self.schemaVersion = envelope.schemaVersion
        self.appVersion = envelope.appVersion
        self.createdAt = envelope.createdAt
        self.datasetID = envelope.datasetID
        self.generation = envelope.generation
        self.dataset = envelope.dataset
        self.settings = envelope.settings
        self.records = envelope.records
        self.algorithm = envelope.algorithm
    }
}
