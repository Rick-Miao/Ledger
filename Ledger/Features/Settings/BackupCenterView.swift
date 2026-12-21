import SwiftUI
import UIKit
import UniformTypeIdentifiers
import LedgerCore

// MARK: - 备份中心

/// 备份中心：自动备份开关与保留份数、状态摘要、本地备份列表、手工备份、分享、删除单份、
/// Files JSON 选择与备份项恢复（预览 → 二次确认 → `commitRestore`）。
///
/// - 无自身 `NavigationStack`（由设置页 push）。
/// - 所有备份/恢复/删除都调用 dataops 的真实 API（`BackupFileStore` / `LedgerStore+Backup`），不自行读写封套。
/// - 分享前提示 JSON 含完整财务数据且不加密；恢复前展示双方计数、问题、iCloud 同步影响与自动恢复前备份。
struct BackupCenterView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(SyncMonitor.self) private var syncMonitor

    @State private var didLoad = false
    @State private var status: BackupStatusSummary?

    @State private var autoBackupEnabled = true
    @State private var retentionCount = 7
    @State private var isSavingSettings = false

    @State private var isCreating = false
    @State private var isAutoRunning = false
    @State private var isPreparingRestore = false
    @State private var isDeleting = false

    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var restoreOutcomeMessage: String?
    /// 最近一次错误是否来自“备份设置保存失败”，用于决定错误横幅是否提供“重试保存设置”。
    @State private var pendingSettingsRetry = false

    @State private var showCreateConfirm = false
    @State private var deleteTarget: BackupMetadata?
    @State private var shareWarningTarget: BackupMetadata?
    @State private var shareSheetItem: BackupShareItem?
    @State private var restoreFlow: RestoreFlowInput?
    @State private var showRestoreImporter = false

    // MARK: - Derived

    private var timeZoneID: String { store.calendar.timeZoneID }

    private var cloudSyncEnabled: Bool { syncMonitor.mode == .cloudKit }

    private var backups: [BackupMetadata] { status?.backups ?? [] }

    private var isBusy: Bool {
        isCreating || isAutoRunning || isPreparingRestore || isDeleting || isSavingSettings
    }

    var body: some View {
        List {
            messageSections
            autoBackupSection
            statusSection
            backupListSection
            guidanceSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    refreshStatus()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isBusy)
                .accessibilityLabel("刷新备份状态")
                .accessibilityIdentifier("backupCenter.refresh")
            }
        }
        .task {
            await loadInitial()
        }
        .fileImporter(
            isPresented: $showRestoreImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleRestoreFileResult(result)
        }
        .confirmationDialog(
            "创建手工备份？",
            isPresented: $showCreateConfirm,
            titleVisibility: .visible
        ) {
            Button("验证并创建备份") {
                createManualBackup()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把当前完整账本（全部记录、关系、规则、历史与删除标记）写入本机受保护备份目录。备份不包含应用密码、生物识别资料或 Keychain 内容；手工备份不会被自动保留策略清理，也不会自动复制到外部位置。\(services.isAppLockEnabled ? "继续后需要验证身份。" : "")")
        }
        .confirmationDialog(
            "删除这份备份？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { metadata in
            Button("删除备份", role: .destructive) {
                deleteBackup(metadata)
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: { metadata in
            Text("将删除本地备份“\(metadata.filename)”（\(SettingsFormatters.byteCount(metadata.byteCount))）。此操作不可撤销；你已分享或保存到 Files / iCloud Drive 的外部副本不受影响，需自行删除。")
        }
        .confirmationDialog(
            "分享完整 JSON 备份？",
            isPresented: Binding(
                get: { shareWarningTarget != nil },
                set: { if !$0 { shareWarningTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: shareWarningTarget
        ) { metadata in
            Button("继续，查看分享选项") {
                let url = store.backupFileURL(metadata)
                shareWarningTarget = nil
                shareSheetItem = BackupShareItem(url: url, metadata: metadata)
            }
            Button("取消", role: .cancel) { shareWarningTarget = nil }
        } message: { metadata in
            Text("“\(metadata.filename)”是完整 JSON 备份，包含你的全部财务数据（金额、账户、交易、备注等），且文件不加密。分享或保存到外部位置后请自行妥善保管，不要发送给不可信对象。")
        }
        .sheet(item: $shareSheetItem) { item in
            BackupShareSheet(item: item)
        }
        .sheet(item: $restoreFlow, onDismiss: {
            loadStatus()
        }) { input in
            RestoreFlowSheet(input: input) { outcome in
                restoreOutcomeMessage = outcomeSummary(outcome)
            }
        }
    }

    // MARK: - Messages

    @ViewBuilder
    private var messageSections: some View {
        if errorMessage != nil || infoMessage != nil || restoreOutcomeMessage != nil {
            Section {
                if let errorMessage {
                    LedgerErrorBanner(
                        message: errorMessage,
                        onRetry: pendingSettingsRetry ? { retrySaveSettings() } : nil,
                        onDismiss: { self.errorMessage = nil }
                    )
                    .accessibilityIdentifier("backupCenter.error")
                }
                if let infoMessage {
                    SettingsNoticeBanner(message: infoMessage, style: .info, onDismiss: { self.infoMessage = nil })
                        .accessibilityIdentifier("backupCenter.info")
                }
                if let restoreOutcomeMessage {
                    SettingsNoticeBanner(message: restoreOutcomeMessage, style: .success, onDismiss: { self.restoreOutcomeMessage = nil })
                        .accessibilityIdentifier("backupCenter.restoreOutcome")
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Auto backup settings

    private var autoBackupSection: some View {
        Section {
            Toggle(isOn: autoBackupBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动备份")
                    Text(autoBackupEnabled ? "默认开启：数据变化后按日报表时区自然日生成，最多保留 \(retentionCount) 份" : "已关闭：不会自动创建备份；仍可手工创建或从文件恢复")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(isBusy)
            .accessibilityIdentifier("backupCenter.autoBackupToggle")

            Stepper(value: retentionBinding, in: 1...60) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动备份保留份数：\(retentionCount) 份")
                        .font(.body)
                    Text("仅保留最近 \(retentionCount) 份自动日备份；手工备份与恢复前备份不会被自动清理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(isBusy)
            .accessibilityIdentifier("backupCenter.retentionStepper")

            Button {
                triggerAutoBackupNow()
            } label: {
                HStack(spacing: 8) {
                    Label("立即检查自动备份", systemImage: "clock.arrow.circlepath")
                    Spacer(minLength: 8)
                    if isAutoRunning { ProgressView().controlSize(.small) }
                    if isSavingSettings { ProgressView().controlSize(.small) }
                }
            }
            .disabled(isBusy)
            .accessibilityIdentifier("backupCenter.autoNow")

            Button {
                showCreateConfirm = true
            } label: {
                HStack(spacing: 8) {
                    Label("立即创建手工备份", systemImage: "plus.square.on.square")
                    Spacer(minLength: 8)
                    if isCreating { ProgressView().controlSize(.small) }
                }
            }
            .disabled(isBusy)
            .accessibilityIdentifier("backupCenter.createManual")

            Button {
                errorMessage = nil
                showRestoreImporter = true
            } label: {
                HStack(spacing: 8) {
                    Label("从文件选择 JSON 备份恢复…", systemImage: "folder.badge.gearshape")
                    Spacer(minLength: 8)
                    if isPreparingRestore { ProgressView().controlSize(.mini) }
                }
            }
            .disabled(isBusy)
            .accessibilityIdentifier("backupCenter.restoreFromFile")
        } header: {
            Text("备份设置与操作")
        } footer: {
            Text("自动备份默认开启；只在前台/系统可用机会且数据有变化时按报表时区自然日生成，每日最多一份，系统不保证精确时刻，也不能替代你自行保存到 Files / iCloud Drive 的外部副本。保留份数只影响自动备份，手工与恢复前备份需手动删除。修改立即保存到账本设置。")
        }
    }

    private var autoBackupBinding: Binding<Bool> {
        Binding(
            get: { autoBackupEnabled },
            set: { newValue in
                guard didLoad, newValue != autoBackupEnabled else { return }
                autoBackupEnabled = newValue
                persistAutoBackup()
            }
        )
    }

    private var retentionBinding: Binding<Int> {
        Binding(
            get: { retentionCount },
            set: { newValue in
                let clamped = min(max(newValue, 1), 60)
                guard didLoad, clamped != retentionCount else { return }
                retentionCount = clamped
                persistRetention()
            }
        )
    }

    private func persistAutoBackup() {
        errorMessage = nil
        pendingSettingsRetry = false
        let enabled = autoBackupEnabled
        let retention = retentionCount
        isSavingSettings = true
        Task { @MainActor in
            defer { isSavingSettings = false }
            do {
                try await store.updateSettings { settings in
                    settings.autoBackupEnabled = enabled
                    settings.backupRetentionCount = retention
                }
                if !enabled {
                    infoMessage = "自动备份已关闭；已有备份全部保留，可手动创建或删除。"
                } else {
                    infoMessage = "自动备份已开启；数据变化后会在前台/系统机会按日生成快照。"
                    // 等设置写入成功后再触发自动备份机会，避免读到旧开关而误报“已关闭”。
                    let result = store.performAutoBackupIfNeeded(now: store.now(), appVersion: SettingsInfo.appVersionForExport)
                    applyAutoResult(result, announce: result.status.didWrite)
                }
                loadStatus()
            } catch {
                // 保留当前开关选择，方便用户重试。
                pendingSettingsRetry = true
                errorMessage = "保存自动备份开关失败：\(error.localizedDescription)"
            }
        }
    }

    private func persistRetention() {
        errorMessage = nil
        pendingSettingsRetry = false
        let count = retentionCount
        let enabled = autoBackupEnabled
        isSavingSettings = true
        Task { @MainActor in
            defer { isSavingSettings = false }
            do {
                try await store.updateSettings { settings in
                    settings.backupRetentionCount = count
                    settings.autoBackupEnabled = enabled
                }
                let removed = try store.pruneBackups(keeping: count)
                if removed.isEmpty {
                    infoMessage = "自动备份保留份数已设为 \(count) 份。"
                } else {
                    infoMessage = "自动备份保留份数已设为 \(count) 份；已清理 \(removed.count) 份较旧的自动备份。"
                }
                loadStatus()
            } catch {
                pendingSettingsRetry = true
                errorMessage = "保存保留份数失败：\(error.localizedDescription)"
            }
        }
    }

    private func retrySaveSettings() {
        errorMessage = nil
        pendingSettingsRetry = false
        let enabled = autoBackupEnabled
        let retention = retentionCount
        isSavingSettings = true
        Task { @MainActor in
            defer { isSavingSettings = false }
            do {
                try await store.updateSettings { settings in
                    settings.autoBackupEnabled = enabled
                    settings.backupRetentionCount = retention
                }
                let removed = try store.pruneBackups(keeping: retention)
                if !removed.isEmpty {
                    infoMessage = "设置已保存；已清理 \(removed.count) 份较旧的自动备份。"
                } else {
                    infoMessage = "备份设置已保存。"
                }
                if enabled {
                    let result = store.performAutoBackupIfNeeded(now: store.now(), appVersion: SettingsInfo.appVersionForExport)
                    applyAutoResult(result, announce: result.status.didWrite)
                }
                loadStatus()
            } catch {
                pendingSettingsRetry = true
                errorMessage = "保存备份设置失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            if let status {
                SettingsNoticeBanner(
                    message: status.stateDescription,
                    style: status.hasFailureAfterLastSuccess ? .warning : (status.latestSuccess != nil ? .success : .info)
                )
                .accessibilityIdentifier("backupCenter.statusBanner")

                statusRow(
                    title: "最近成功备份",
                    value: status.latestSuccess.map { "\(SettingsFormatters.dateTime($0.createdAt, timeZoneID: timeZoneID)) · \(SettingsFormatters.byteCount($0.byteCount))" } ?? "尚未备份",
                    identifier: "backupCenter.latestSuccess"
                )
                statusRow(
                    title: "最近自动备份",
                    value: status.latestAutomatic.map { "\(SettingsFormatters.dateTime($0.createdAt, timeZoneID: timeZoneID)) · \(SettingsFormatters.byteCount($0.byteCount))" } ?? "暂无自动备份",
                    identifier: "backupCenter.latestAutomatic"
                )
                statusRow(
                    title: "最近尝试时间",
                    value: status.lastAttemptAt.map { SettingsFormatters.dateTime($0, timeZoneID: timeZoneID) } ?? "尚未尝试",
                    identifier: "backupCenter.lastAttempt"
                )
                statusRow(
                    title: "本地备份总量",
                    value: "\(status.backups.count) 份 · \(SettingsFormatters.byteCount(status.totalByteCount))",
                    identifier: "backupCenter.total"
                )
                statusRow(
                    title: "备份类型",
                    value: "自动 \(status.automaticCount) · 手工 \(status.manualCount) · 恢复前 \(status.preRestoreCount)",
                    identifier: "backupCenter.kinds"
                )
                if let failure = status.latestFailure {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .accessibilityHidden(true)
                            Text("最近失败：\(SettingsFormatters.dateTime(failure.at, timeZoneID: timeZoneID))")
                                .font(.subheadline.weight(.semibold))
                            if failure.isAutomatic { LedgerBadge("自动", tint: .blue) } else { LedgerBadge("手工", tint: .purple) }
                        }
                        Text(failure.message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if status.hasFailureAfterLastSuccess {
                            Text("最近一次成功备份发生在该失败之前；旧备份仍保留，可继续用于恢复。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("backupCenter.latestFailure")
                }
                if status.corruptedCount > 0 {
                    Label("发现 \(status.corruptedCount) 个损坏或无法识别的备份文件：无法恢复或分享，可在下方列表中删除。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("backupCenter.corruptedWarning")
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取本地备份状态…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("备份状态")
        } footer: {
            Text("状态与列表来自本机受保护备份目录（Application Support/Ledger/Backups）；自动备份每日最多一份并只保留最近若干份。备份生成/写入失败时不会把未完成标为已备份，旧备份保持不变。")
        }
    }

    private func statusRow(title: String, value: String, identifier: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(value)")
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Backup list

    private var backupListSection: some View {
        Section {
            if let errorMessage {
                // 行内操作（删除/读取备份）失败时，错误也出现在列表顶部，避免用户在主按钮区域看不到顶部横幅。
                LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                    .accessibilityIdentifier("backupCenter.listError")
            }
            if backups.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("还没有本地备份")
                        .font(.subheadline.weight(.semibold))
                    Text("自动备份默认开启；也可以立即创建一份手工备份，或从 Files 选择已有 JSON 备份进行恢复。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        showCreateConfirm = true
                    } label: {
                        Label("立即创建手工备份", systemImage: "plus.square.on.square")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityIdentifier("backupCenter.empty.create")
                }
                .padding(.vertical, 6)
            } else {
                ForEach(backups) { metadata in
                    backupRow(metadata)
                }
            }
        } header: {
            Text("本地备份列表（\(backups.count) 份）")
        } footer: {
            Text("点按右侧菜单可分享、恢复或删除单份备份。分享的是完整 JSON 备份（含全部财务数据且不加密）；恢复前会先校验并预览、二次确认，自动写入恢复前备份后整批替换。")
        }
    }

    private func backupRow(_ metadata: BackupMetadata) -> some View {
        HStack(alignment: .center, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                LedgerIconBadge(systemName: iconName(for: metadata), colorHex: iconColorHex(for: metadata), size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(metadata.fileKind.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if metadata.isCorrupted {
                            LedgerBadge("已损坏", tint: .red)
                        } else if metadata.isAutomatic {
                            LedgerBadge("自动", tint: .blue)
                        } else if metadata.fileKind == .manual {
                            LedgerBadge("手工", tint: .purple)
                        } else {
                            LedgerBadge("恢复前", tint: .orange)
                        }
                    }
                    Text("\(SettingsFormatters.dateTime(metadata.createdAt, timeZoneID: timeZoneID)) · \(SettingsFormatters.byteCount(metadata.byteCount))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(metadata.filename)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if metadata.isCorrupted {
                        Text("文件损坏或内容无法识别；无法恢复或分享，可删除。")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(rowAccessibilityLabel(metadata))
            .accessibilityIdentifier("backupCenter.row.\(metadata.filename)")

            Menu {
                if metadata.isCorrupted {
                    Button {
                    } label: {
                        Label("已损坏，无法分享或恢复", systemImage: "exclamationmark.triangle")
                    }
                    .disabled(true)
                } else {
                    Button {
                        errorMessage = nil
                        infoMessage = nil
                        shareWarningTarget = metadata
                    } label: {
                        Label("分享…", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        beginRestore(from: metadata)
                    } label: {
                        Label("恢复此备份…", systemImage: "arrow.counterclockwise.circle")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    deleteTarget = metadata
                } label: {
                    Label("删除…", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("\(metadata.filename) 的操作")
            .accessibilityIdentifier("backupCenter.row.menu.\(metadata.filename)")
        }
        .padding(.vertical, 2)
    }

    private func rowAccessibilityLabel(_ metadata: BackupMetadata) -> String {
        var parts: [String] = [metadata.fileKind.title]
        parts.append(SettingsFormatters.dateTime(metadata.createdAt, timeZoneID: timeZoneID))
        parts.append(SettingsFormatters.byteCount(metadata.byteCount))
        if metadata.isCorrupted { parts.append("已损坏，无法恢复或分享") }
        return parts.joined(separator: "，")
    }

    private func iconName(for metadata: BackupMetadata) -> String {
        if metadata.isCorrupted { return "doc.badge.ellipsis" }
        switch metadata.fileKind {
        case .automatic: return "clock.arrow.circlepath"
        case .manual: return "hand.tap.fill"
        case .preRestore: return "arrow.uturn.backward.circle.fill"
        }
    }

    private func iconColorHex(for metadata: BackupMetadata) -> String {
        if metadata.isCorrupted { return "#FF3B30" }
        switch metadata.fileKind {
        case .automatic: return "#007AFF"
        case .manual: return "#AF52DE"
        case .preRestore: return "#FF9500"
        }
    }

    // MARK: - Guidance

    private var guidanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                guidanceRow(
                    icon: "exclamationmark.triangle.fill",
                    title: "JSON 备份含完整财务数据",
                    text: "完整备份包含全部业务记录、稳定 ID、关系、规则、历史与删除标记，不含应用密码、生物识别资料或 Keychain 内容。备份文件不加密；通过系统分享保存到 Files / iCloud Drive 后，请自行控制访问与保留期限。"
                )
                guidanceRow(
                    icon: "arrow.counterclockwise.circle.fill",
                    title: "恢复是整批替换，不做静默合并",
                    text: "恢复前会校验版本、SHA-256 校验值、字段、金额、引用与业务完整性，并预览备份与当前的有效交易/账户/预算/目标数量、警告与错误。未知前向版本、损坏或不合法备份会被拒绝，原账本不变。确认后会先自动写入恢复前备份，再以新的 dataset/generation 整批替换；失败保留原账本。"
                )
                guidanceRow(
                    icon: "icloud.fill",
                    title: "iCloud 同步与恢复/删除的边界",
                    text: cloudSyncEnabled
                        ? "当前持久化模式为 SwiftData + CloudKit：恢复会生成新的 generation 并全量替换，旧 generation 的迟到记录不会复活；云端切换/删除需 CloudKit 异步传播，结果只标注“本机已完成，云端待确认”，不代表其他设备已即时一致。恢复后建议等待同步事件，并在其他设备检查。"
                        : "当前未启用 iCloud 同步（仅本机存储或内存模式）：恢复/删除只在本机生效，不存在云端等待确认问题。若之后启用 iCloud，请先创建手工完整备份，并留意账号切换风险。"
                )
                guidanceRow(
                    icon: "externaldrive.fill",
                    title: "外部副本不受 App 控制",
                    text: "自动/手工/恢复前备份只保存在本机受保护目录；删除全部数据会清空该目录，但已分享到 Files、iCloud Drive、AirDrop 或发送给他人的副本不受影响，需要你自行删除。"
                )
            }
            .padding(.vertical, 4)
        } header: {
            Text("备份与恢复如何工作")
        } footer: {
            Text("本页不提供假的“云端已备份”状态：只展示本机真实备份文件与失败记录；iCloud 同步状态以“iCloud 同步”页为准。")
        }
    }

    private func guidanceRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Load / status

    private func loadInitial() async {
        guard !didLoad else { return }
        autoBackupEnabled = store.settings.autoBackupEnabled
        retentionCount = store.settings.backupRetentionCount
        didLoad = true
        await Task.yield()
        // 打开备份中心也是一次前台自动备份机会：按 store 的幂等/节流逻辑尝试一次。
        let result = store.performAutoBackupIfNeeded(now: store.now(), appVersion: SettingsInfo.appVersionForExport)
        applyAutoResult(result, announce: result.status.didWrite)
        loadStatus()
    }

    private func refreshStatus() {
        errorMessage = nil
        pendingSettingsRetry = false
        loadStatus()
    }

    private func loadStatus() {
        do {
            status = try store.backupStatus()
        } catch {
            pendingSettingsRetry = false
            errorMessage = "读取本地备份状态失败：\(error.localizedDescription)"
        }
    }

    private func applyAutoResult(_ result: BackupRunResult, announce: Bool) {
        switch result.status {
        case .failed:
            pendingSettingsRetry = false
            errorMessage = result.message
        default:
            if announce {
                var text = result.message
                if !result.pruned.isEmpty {
                    text += "（已按保留策略清理 \(result.pruned.count) 份旧自动备份）"
                }
                infoMessage = text
            }
        }
    }

    // MARK: - Auto / Manual create

    private func triggerAutoBackupNow(showMessage: Bool = true) {
        guard !isAutoRunning else { return }
        errorMessage = nil
        pendingSettingsRetry = false
        if showMessage { infoMessage = nil }
        isAutoRunning = true
        Task { @MainActor in
            defer { isAutoRunning = false }
            await Task.yield()
            let result = store.performAutoBackupIfNeeded(now: store.now(), appVersion: SettingsInfo.appVersionForExport)
            applyAutoResult(result, announce: showMessage)
            loadStatus()
        }
    }

    private func createManualBackup() {
        guard !isCreating else { return }
        pendingSettingsRetry = false
        if services.isLocked {
            errorMessage = "当前已锁定，无法创建备份；请先解锁后再试。"
            return
        }
        errorMessage = nil
        infoMessage = nil
        restoreOutcomeMessage = nil
        isCreating = true
        Task { @MainActor in
            defer { isCreating = false }
            await Task.yield()
            let authorized = await services.authorize(reason: "创建完整 JSON 备份")
            guard authorized else {
                errorMessage = "未通过身份验证，已取消创建备份；未写入任何文件。"
                return
            }
            do {
                let result = try store.createManualBackup(
                    appVersion: SettingsInfo.appVersionForExport,
                    createdAt: store.now()
                )
                infoMessage = "已创建手工备份：\(result.metadata.filename)（\(SettingsFormatters.byteCount(result.metadata.byteCount))）。"
                loadStatus()
            } catch {
                errorMessage = "创建备份失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Delete

    private func deleteBackup(_ metadata: BackupMetadata) {
        guard !isDeleting else { return }
        errorMessage = nil
        pendingSettingsRetry = false
        infoMessage = nil
        restoreOutcomeMessage = nil
        isDeleting = true
        let filename = metadata.filename
        Task { @MainActor in
            defer { isDeleting = false }
            await Task.yield()
            do {
                try store.deleteBackup(metadata)
                infoMessage = "已删除备份“\(filename)”。"
                loadStatus()
            } catch {
                errorMessage = "删除备份失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Restore

    private func beginRestore(from metadata: BackupMetadata) {
        guard !isPreparingRestore else { return }
        errorMessage = nil
        pendingSettingsRetry = false
        infoMessage = nil
        restoreOutcomeMessage = nil
        isPreparingRestore = true
        let cloud = cloudSyncEnabled
        Task { @MainActor in
            defer { isPreparingRestore = false }
            await Task.yield()
            do {
                let data = try store.backupFileData(metadata, verify: true)
                let preview = store.prepareRestore(
                    data: data,
                    sourceName: metadata.filename,
                    cloudSyncEnabled: cloud,
                    now: store.now()
                )
                restoreFlow = RestoreFlowInput(
                    data: data,
                    sourceName: metadata.filename,
                    preview: preview,
                    cloudSyncEnabled: cloud
                )
            } catch {
                errorMessage = "读取备份失败：\(error.localizedDescription)。原账本未改变。"
            }
        }
    }

    private func handleRestoreFileResult(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }
            pendingSettingsRetry = false
            errorMessage = "选择恢复文件失败：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName = name.isEmpty ? "恢复.json" : name
                let cloud = cloudSyncEnabled
                errorMessage = nil
                pendingSettingsRetry = false
                infoMessage = nil
                restoreOutcomeMessage = nil
                isPreparingRestore = true
                Task { @MainActor in
                    defer { isPreparingRestore = false }
                    await Task.yield()
                    let preview = store.prepareRestore(
                        data: data,
                        sourceName: resolvedName,
                        cloudSyncEnabled: cloud,
                        now: store.now()
                    )
                    restoreFlow = RestoreFlowInput(
                        data: data,
                        sourceName: resolvedName,
                        preview: preview,
                        cloudSyncEnabled: cloud
                    )
                }
            } catch {
                pendingSettingsRetry = false
                errorMessage = "无法读取恢复文件“\(url.lastPathComponent)”：\(error.localizedDescription)。原账本未改变。"
            }
        }
    }

    private func outcomeSummary(_ outcome: RestoreOutcome) -> String {
        var parts: [String] = []
        parts.append("恢复完成：已切换到新的数据集 generation \(outcome.newGeneration)，共 \(outcome.recordCount) 条记录、\(outcome.restoredTransactionCount) 笔有效交易。")
        if let pre = outcome.preRestoreBackup {
            parts.append("恢复前已自动写入安全备份 \(pre.filename)（\(SettingsFormatters.byteCount(pre.byteCount))），可在备份列表中随时恢复回来。")
        }
        parts.append(outcome.cloudSyncMessage)
        if !outcome.warnings.isEmpty {
            parts.append("有 \(outcome.warnings.count) 条提示，请在恢复结果中查看。")
        }
        return parts.joined(separator: " ")
    }
}

// MARK: - 分享/恢复输入模型

private struct BackupShareItem: Identifiable {
    let id = UUID()
    let url: URL
    let metadata: BackupMetadata
}

private struct RestoreFlowInput: Identifiable {
    let id = UUID()
    let data: Data
    let sourceName: String
    let preview: RestorePreview
    let cloudSyncEnabled: Bool
}

// MARK: - 分享备份面板

/// 分享完整 JSON 备份：先展示敏感提示，再通过 `ShareLink` 调起系统分享/存储到 Files。
private struct BackupShareSheet: View {
    let item: BackupShareItem

    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerStore.self) private var store

    private var timeZoneID: String { store.calendar.timeZoneID }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SettingsNoticeBanner(
                        message: "这是完整 JSON 备份，包含全部财务数据（交易、金额、账户、分类、标签、备注、规则等），且文件不加密。请只分享给可信对象，并妥善保管保存后的文件；外部副本不保证加密，也不受 App 管理。",
                        style: .warning
                    )
                    .accessibilityIdentifier("backupShare.warning")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)

                Section {
                    HStack {
                        Text("备份类型")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(item.metadata.fileKind.title)
                    }
                    HStack {
                        Text("创建时间")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(SettingsFormatters.dateTime(item.metadata.createdAt, timeZoneID: timeZoneID))
                            .monospacedDigit()
                    }
                    HStack {
                        Text("文件大小")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(SettingsFormatters.byteCount(item.metadata.byteCount))
                            .monospacedDigit()
                    }
                    Text(item.metadata.filename)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("backupShare.filename")
                } header: {
                    Text("备份文件")
                }

                Section {
                    if FileManager.default.fileExists(atPath: item.url.path) {
                        ShareLink(item: item.url) {
                            Label("打开系统分享 / 存储到“文件”", systemImage: "square.and.arrow.up")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("backupShare.share")
                    } else {
                        Label("备份文件已不存在（可能已被删除或清理）；请返回备份列表刷新。", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } footer: {
                    Text("在系统分享面板中可选择“存储到文件”、iCloud Drive、AirDrop 或可信联系人。分享完成并保存后，请自行管理外部副本的保留与删除；App 无法删除你保存到外部的文件。")
                }
            }
            .navigationTitle("分享备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("backupShare.done")
                }
            }
        }
    }
}

// MARK: - 恢复流程

/// 恢复流程：展示预览（双方计数、错误/警告、iCloud 同步影响）→ 二次确认 → `commitRestore` → 展示结果。
/// 取消/失败都不会调用 commit 或在失败时保留原账本；成功后同步刷新父页状态。
private struct RestoreFlowSheet: View {
    let input: RestoreFlowInput
    let onRestored: (RestoreOutcome) -> Void

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var requestID: UUID?
    @State private var isCommitting = false
    @State private var errorMessage: String?
    @State private var showConfirm = false
    @State private var outcome: RestoreOutcome?

    private var preview: RestorePreview { input.preview }
    private var timeZoneID: String { store.calendar.timeZoneID }

    var body: some View {
        NavigationStack {
            Group {
                if let outcome {
                    outcomeForm(outcome)
                } else {
                    previewForm
                }
            }
            .navigationTitle(outcome == nil ? "恢复预览" : "恢复完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if outcome != nil {
                        Button("完成") { dismiss() }
                            .accessibilityIdentifier("restore.done")
                    } else {
                        Button("取消") { dismiss() }
                            .disabled(isCommitting)
                            .accessibilityIdentifier("restore.cancel")
                    }
                }
            }
            .interactiveDismissDisabled(isCommitting)
            .disabled(isCommitting)
            .confirmationDialog(
                "确认恢复并替换当前账本？",
                isPresented: $showConfirm,
                titleVisibility: .visible
            ) {
                Button("确认恢复", role: .destructive) {
                    commitRestore()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(confirmMessage)
            }
        }
    }

    // MARK: - Preview form

    private var previewForm: some View {
        Form {
            Section {
                SettingsNoticeBanner(
                    message: preview.summary,
                    style: preview.canRestore ? (preview.warnings.isEmpty ? .info : .warning) : .warning
                )
                .accessibilityIdentifier("restore.summary")
                if !preview.canRestore {
                    Text("当前备份不能恢复；原账本未改变。请根据下方错误更换文件，或先修正备份来源。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)

            previewMetaSection
            if !preview.errors.isEmpty { previewErrorsSection }
            if let comparison = preview.comparison { comparisonSection(comparison) }
            if !preview.warnings.isEmpty { previewWarningsSection }
            cloudSyncSection
            preRestoreNoteSection
            actionSection
        }
    }

    private var previewMetaSection: some View {
        Section {
            metaRow("来源", preview.sourceName ?? "文件恢复")
            metaRow("文件大小", SettingsFormatters.byteCount(preview.byteCount))
            if let created = preview.backupCreatedAt {
                metaRow("备份创建时间", SettingsFormatters.dateTime(created, timeZoneID: timeZoneID))
            }
            if let appVersion = preview.backupAppVersion {
                metaRow("备份 App 版本", appVersion)
            }
            metaRow("备份格式版本", preview.backupSchemaVersionText)
            if let checksum = preview.checksum, !checksum.isEmpty {
                Text("SHA-256：\(checksum)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("restore.checksum")
            }
            if preview.isBackupEmpty {
                Label("该备份为空：恢复后将得到空账本（仅保留设置与默认数据）。", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("restore.emptyBackup")
            }
        } header: {
            Text("备份信息（已校验）")
        } footer: {
            Text("预览阶段只解析与校验，不写账本、不写备份文件；取消本页不会做任何修改。")
        }
    }

    private var previewErrorsSection: some View {
        Section {
            ForEach(Array(preview.errors.enumerated()), id: \.offset) { pair in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                    Text(pair.element.message)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("阻断问题（\(preview.errors.count) 条，无法恢复）")
        } footer: {
            Text("损坏、SHA-256 校验失败、未知前向版本、字段/引用/金额校验失败等都会在此列出并阻止恢复；原账本与现有备份不会被修改。")
        }
    }

    private func comparisonSection(_ comparison: BackupRestoreComparison) -> some View {
        Section {
            countRow(title: "有效交易", backup: comparison.backup.effectiveTransactionCount, current: comparison.current.effectiveTransactionCount, identifier: "restore.count.transactions")
            countRow(title: "账户", backup: comparison.backup.effectiveAccountCount, current: comparison.current.effectiveAccountCount, identifier: "restore.count.accounts")
            countRow(title: "预算", backup: comparison.backup.effectiveBudgetPlanCount, current: comparison.current.effectiveBudgetPlanCount, identifier: "restore.count.budgets")
            countRow(title: "储蓄目标", backup: comparison.backup.effectiveSavingsGoalCount, current: comparison.current.effectiveSavingsGoalCount, identifier: "restore.count.savings")
            countRow(title: "有效记录", backup: comparison.backup.effectiveRecordCount, current: comparison.current.effectiveRecordCount, identifier: "restore.count.records")
            countRow(title: "删除标记", backup: comparison.backup.tombstoneRecordCount, current: comparison.current.tombstoneRecordCount, identifier: "restore.count.tombstones")
            countRow(title: "物理记录总数", backup: comparison.backup.totalRecordCount, current: comparison.current.totalRecordCount, identifier: "restore.count.total")

            Text(comparison.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("restore.comparisonSummary")
        } header: {
            Text("恢复预览对比（备份 vs 当前）")
        } footer: {
            Text("恢复是整批替换：当前账本会被备份内容完整覆盖，不做静默合并。上表让你在确认前看清双方记录数与变化；恢复后如需撤回，可用自动写入的恢复前备份再次恢复。")
        }
    }

    private func countRow(title: String, backup: Int, current: Int, identifier: String) -> some View {
        let delta = backup - current
        let deltaText = delta == 0 ? "不变" : (delta > 0 ? "+\(delta)" : "\(delta)")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 1) {
                Text("备份 \(backup) / 当前 \(current)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.primary)
                Text("变化 \(deltaText)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(delta == 0 ? Color.secondary : Color.orange)
            }
            .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，备份 \(backup)，当前 \(current)，变化 \(deltaText)")
        .accessibilityIdentifier(identifier)
    }

    private var previewWarningsSection: some View {
        Section {
            ForEach(Array(preview.warnings.enumerated()), id: \.offset) { pair in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(pair.element.message)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("提示与警告（\(preview.warnings.count) 条，不阻止恢复）")
        } footer: {
            Text("例如缺少父 revision 的分支会保持待解析、不参与投影；仅记录一半数据集血缘等。请阅读后再确认恢复。")
        }
    }

    private var cloudSyncSection: some View {
        Section {
            if input.cloudSyncEnabled {
                SettingsNoticeBanner(
                    message: "iCloud 同步已开启：\(preview.cloudSyncWarningMessage)",
                    style: .warning
                )
                .accessibilityIdentifier("restore.cloudWarning")
                Text("恢复会使用新的 dataset generation 全量替换本机账本，并替代旧 generation；旧 generation 的迟到记录不会复活进入当前投影。云端切换/上传/删除由 CloudKit 异步传播，本机完成后只标记“云端待确认”，不代表其他设备已即时一致。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SettingsNoticeBanner(
                    message: "当前未启用 iCloud 同步：恢复只在本机生效，不存在云端等待确认；已完成的数据集 generation 切换即为最终状态。",
                    style: .info
                )
                .accessibilityIdentifier("restore.localOnly")
            }
        } header: {
            Text("iCloud 同步影响")
        }
    }

    private var preRestoreNoteSection: some View {
        Section {
            Label("恢复前会自动写入一份“恢复前备份”到本机受保护备份目录；若写入失败或替换失败，原账本保持不变，可重试或取消。", systemImage: "shield.lefthalf.filled")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("restore.preRestoreNote")
        } footer: {
            Text("恢复前备份属于“恢复前备份”类型，不参与自动保留策略清理，需你手动删除；恢复完成后可在备份列表中找到并再次恢复。")
        }
    }

    private var actionSection: some View {
        Section {
            if let errorMessage {
                LedgerErrorBanner(
                    message: errorMessage,
                    onRetry: preview.canRestore ? { commitRestore() } : nil,
                    onDismiss: { self.errorMessage = nil }
                )
                .accessibilityIdentifier("restore.error")
            }

            Button(role: .destructive) {
                showConfirm = true
            } label: {
                HStack(spacing: 8) {
                    if isCommitting {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                    }
                    Text(isCommitting ? "正在恢复…" : "恢复此备份…")
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .disabled(!preview.canRestore || isCommitting)
            .accessibilityIdentifier("restore.commit")

            if !preview.canRestore {
                Text("该备份存在阻断问题，不能恢复；请关闭本页并更换备份文件。原账本未改变。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("确认恢复")
        } footer: {
            Text("点击“恢复此备份”后会再次弹出二次确认，说明双方记录数、替换影响与 iCloud 同步后果；确认后才写入恢复前备份并整批替换。取消或失败都不会破坏当前账本。")
        }
    }

    private var confirmMessage: String {
        var parts: [String] = []
        let source = preview.sourceName ?? "所选备份"
        parts.append("将用“\(source)”整批替换当前账本。")
        if let comparison = preview.comparison {
            parts.append(comparison.summary)
        }
        parts.append("恢复前会自动写入恢复前备份。")
        if input.cloudSyncEnabled {
            parts.append("iCloud 同步已开启：恢复使用新的 dataset generation，旧代记录不会复活；云端切换由 CloudKit 异步传播，本机完成仅代表“云端待确认”，不代表其他设备已即时清除或一致。")
        } else {
            parts.append("当前未启用 iCloud 同步，仅本机生效。")
        }
        parts.append("此操作会替换当前账本，请确认后再继续。")
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Commit

    private func commitRestore() {
        guard preview.canRestore, !isCommitting else { return }
        let rid: UUID
        if let existing = requestID {
            rid = existing
        } else {
            rid = UUID()
            requestID = rid
        }
        errorMessage = nil
        isCommitting = true
        Task { @MainActor in
            defer { isCommitting = false }
            await Task.yield()
            do {
                let result = try await store.commitRestore(
                    preview,
                    requestID: rid,
                    cloudSyncEnabled: input.cloudSyncEnabled,
                    appVersion: SettingsInfo.appVersionForExport,
                    now: store.now()
                )
                outcome = result
                onRestored(result)
                errorMessage = nil
            } catch {
                // 失败时原账本与恢复前备份保持不变；保留同一 requestID 供幂等重试。
                errorMessage = "恢复失败，原账本未改变：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Outcome

    private func outcomeForm(_ outcome: RestoreOutcome) -> some View {
        Form {
            Section {
                SettingsNoticeBanner(
                    message: outcome.isReplay
                        ? "已返回同一请求的既有恢复结果（幂等重放，未重复恢复）。"
                        : "恢复完成：本机账本已整批替换为新的数据集 generation \(outcome.newGeneration)。",
                    style: .success
                )
                .accessibilityIdentifier("restore.success")
                if outcome.isReplay {
                    Text("该请求此前已完成恢复；本次未再次递增 generation 或改写数据。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)

            Section {
                metaRow("恢复来源", outcome.sourceName ?? input.sourceName)
                metaRow("恢复时间", SettingsFormatters.dateTime(outcome.restoredAt, timeZoneID: timeZoneID))
                metaRow("新数据集 generation", "\(outcome.newGeneration)（原 generation \(outcome.previousGeneration)）")
                metaRow("恢复记录数", "\(outcome.recordCount) 条")
                metaRow("有效交易", "\(outcome.restoredTransactionCount) 笔")
                metaRow("数据集隔离", "已切换到新数据集，旧 generation 记录不会进入当前投影")
            } header: {
                Text("恢复结果")
            }

            Section {
                if let pre = outcome.preRestoreBackup {
                    metaRow("恢复前备份文件", pre.filename)
                    metaRow("恢复前备份大小", SettingsFormatters.byteCount(pre.byteCount))
                    metaRow("恢复前备份时间", SettingsFormatters.dateTime(pre.createdAt, timeZoneID: timeZoneID))
                    Text("如发现恢复结果不是预期，可在备份列表中找到这份“恢复前备份”再恢复回来。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("未找到恢复前备份信息；本次结果可能为同一请求的幂等重放。如需撤回，请查看备份列表中的恢复前备份。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("恢复前安全备份")
            }

            Section {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: outcome.requiresCloudSyncConfirmation ? "icloud.fill" : "iphone")
                        .foregroundStyle(outcome.requiresCloudSyncConfirmation ? Color.orange : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(outcome.cloudSync.title)
                            .font(.subheadline.weight(.semibold))
                        Text(outcome.cloudSyncMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("restore.cloudOutcome")
            } header: {
                Text("iCloud 同步影响与确认状态")
            } footer: {
                Text(outcome.requiresCloudSyncConfirmation
                     ? "本机已完成恢复；云端切换与旧代清理由 CloudKit 异步传播，未确认前不会宣称其他设备已一致或已清除。请稍后在“iCloud 同步”页查看真实事件，并在其他设备检查。"
                     : "当前未启用 iCloud 同步：恢复仅本机生效，无需云端确认。")
            }

            if !outcome.warnings.isEmpty {
                Section {
                    ForEach(Array(outcome.warnings.enumerated()), id: \.offset) { pair in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            Text(pair.element.message)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } header: {
                    Text("恢复结果提示（\(outcome.warnings.count) 条）")
                }
            }

            Section {
                Button {
                    dismiss()
                } label: {
                    Label("完成并返回备份中心", systemImage: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("restore.doneBottom")
            } footer: {
                Text("返回后备份列表会刷新（包含本次恢复前备份）；恢复后的账本投影已由 store 重建，账单、统计、预算与 Widget 快照将使用新数据。")
            }
        }
    }

    private func metaRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(value)")
    }
}
