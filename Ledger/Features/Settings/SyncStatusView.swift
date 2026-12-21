import SwiftUI
import LedgerCore

/// iCloud 同步状态页。
///
/// - 只读 `SyncMonitor` 的真实状态与事件时间；不提供假的同步开关或“立即同步”占位按钮。
/// - 刷新调用 `await syncMonitor.refreshAccountStatus()`（仅 CloudKit 模式真正检查账号）。
/// - 明确说明本地优先、异步同步、离线可用、账号切换风险与恢复/删除的 generation 隔离；
///   不把“本地保存成功”或“容器已创建”宣称为已同步。
struct SyncStatusView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(SyncMonitor.self) private var syncMonitor

    @State private var isRefreshing = false

    private var timeZoneID: String { store.calendar.timeZoneID }

    private var isCloudMode: Bool { syncMonitor.mode == .cloudKit }

    private var modeTitle: String {
        switch syncMonitor.mode {
        case .cloudKit: return "SwiftData + CloudKit 私有库（本地优先）"
        case .localOnly: return "仅本机存储"
        case .inMemory: return "内存模式（仅本次运行）"
        }
    }

    private var modeSymbol: String {
        switch syncMonitor.mode {
        case .cloudKit: return "icloud.fill"
        case .localOnly: return "iphone"
        case .inMemory: return "memorychip"
        }
    }

    private var statusTint: Color {
        switch syncMonitor.mode {
        case .inMemory: return .secondary
        case .localOnly:
            return syncMonitor.fallbackReason == nil ? .secondary : .orange
        case .cloudKit:
            if let account = syncMonitor.accountStatus {
                switch account {
                case .available:
                    if syncMonitor.isSyncing { return .blue }
                    if syncMonitor.lastFailureAt != nil { return .orange }
                    return .green
                case .noAccount, .restricted, .temporarilyUnavailable, .couldNotDetermine:
                    return .orange
                @unknown default:
                    return .secondary
                }
            }
            return syncMonitor.accountError == nil ? .blue : .orange
        }
    }

    var body: some View {
        List {
            fallbackSection
            statusSection
            timelineSection
            diagnosticsSection
            explanationSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("iCloud 同步")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            if isCloudMode { await syncMonitor.refreshAccountStatus() }
        }
        .task {
            if isCloudMode {
                await syncMonitor.refreshAccountStatus()
            }
        }
    }

    // MARK: - Fallback

    @ViewBuilder
    private var fallbackSection: some View {
        if let fallbackReason = syncMonitor.fallbackReason, !fallbackReason.isEmpty {
            Section {
                SettingsNoticeBanner(
                    message: "云端存储初始化失败，已回退到独立本地库（不会删除或重建账本），本地记账不受影响。原因：\(fallbackReason)",
                    style: .warning
                )
                .accessibilityIdentifier("syncStatus.fallbackReason")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: modeSymbol)
                        .font(.title2)
                        .foregroundStyle(statusTint)
                        .frame(width: 34)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(syncMonitor.statusHeadline)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(modeTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if syncMonitor.isSyncing || syncMonitor.isCheckingAccount {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(syncMonitor.isSyncing ? "iCloud 同步中" : "正在检查 iCloud 账号")
                    }
                }

                Text(syncMonitor.detailText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let accountError = syncMonitor.accountError, !accountError.isEmpty {
                    Label("账号状态检查失败：\(accountError)", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("syncStatus.accountError")
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("syncStatus.headlineBlock")

            HStack {
                Label("iCloud 账号状态", systemImage: "person.crop.circle")
                Spacer(minLength: 8)
                Text(syncMonitor.accountStatusLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(syncMonitor.accountStatusLabel == "已登录" ? Color.green : Color.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("iCloud 账号状态，\(syncMonitor.accountStatusLabel)")
            .accessibilityIdentifier("syncStatus.accountStatus")

            HStack {
                Label("持久化模式", systemImage: "internaldrive")
                Spacer(minLength: 8)
                Text(modeTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("持久化模式，\(modeTitle)")
            .accessibilityIdentifier("syncStatus.mode")

            Button {
                refreshAccountStatus()
            } label: {
                HStack(spacing: 8) {
                    Label("刷新账号状态", systemImage: "arrow.clockwise")
                    Spacer(minLength: 8)
                    if isRefreshing || syncMonitor.isCheckingAccount {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(!isCloudMode || isRefreshing || syncMonitor.isCheckingAccount)
            .accessibilityIdentifier("syncStatus.refresh")
            .accessibilityHint(isCloudMode ? "重新向 CloudKit 查询 iCloud 账号状态" : "当前不是 CloudKit 模式，无需检查账号状态")
        } header: {
            Text("同步状态")
        } footer: {
            if isCloudMode {
                Text("刷新只会向 CloudKit 查询账号登录/可用状态，不会强制触发上传或下载，也不会把未发生的事件标为成功。")
            } else {
                Text("当前不是 CloudKit 模式，因此没有账号状态可刷新；本地功能完全可用。模式由 App 启动时的持久化配置决定，本页不提供虚假的同步开关。")
            }
        }
    }

    // MARK: - Timeline

    private var timelineSection: some View {
        Section {
            timelineRow(
                icon: "arrow.up.circle.fill",
                tint: .blue,
                title: "最近上传成功",
                value: dateText(syncMonitor.lastExportSuccessAt),
                identifier: "syncStatus.lastExportSuccess"
            )
            timelineRow(
                icon: "arrow.down.circle.fill",
                tint: .green,
                title: "最近拉取成功",
                value: dateText(syncMonitor.lastImportSuccessAt),
                identifier: "syncStatus.lastImportSuccess"
            )
            timelineRow(
                icon: syncMonitor.lastFailureAt == nil ? "circle.dashed" : "exclamationmark.triangle.fill",
                tint: syncMonitor.lastFailureAt == nil ? .secondary : .red,
                title: "最近失败",
                value: dateText(syncMonitor.lastFailureAt),
                identifier: "syncStatus.lastFailure"
            )
            if let message = syncMonitor.lastFailureMessage, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("syncStatus.lastFailureMessage")
            }
            if let event = syncMonitor.lastEventDescription, !event.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("最近事件")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(event)
                        .font(.subheadline)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("syncStatus.lastEvent")
            }
        } header: {
            Text("系统同步事件（只展示真实观察）")
        } footer: {
            Text("时间来自 CloudKit 持久化容器事件；所有时间按报表时区（\(LedgerDateText.timeZoneSummary(timeZoneID))）显示。“尚未观察”表示本机启动后还没有收到对应事件，不等于失败，也不代表已同步。只有近期成功上传事件才显示“最近上传成功”。")
        }
    }

    private func timelineRow(icon: String, tint: Color, title: String, value: String, identifier: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(value == "尚未观察到" ? .secondary : .primary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(value)")
        .accessibilityIdentifier(identifier)
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "尚未观察到" }
        return SettingsFormatters.dateTime(date, timeZoneID: timeZoneID)
    }

    // MARK: - Diagnostics

    private var conflictCount: Int { store.projection.conflicts.count }
    private var pendingCount: Int { store.projection.pendingRevisions.count }
    private var invalidCount: Int { store.projection.invalidTransactionIDs.count }
    private var issueCount: Int { store.projection.issues.count }
    private var datasetConflictCount: Int { store.projection.datasetConflictCandidates.count }

    private var hasDiagnostics: Bool {
        conflictCount + pendingCount + invalidCount + issueCount + datasetConflictCount > 0
    }

    private var diagnosticsSection: some View {
        Section {
            diagnosticRow(title: "未解决冲突", value: conflictCount, identifier: "syncStatus.diag.conflicts")
            diagnosticRow(title: "待解析修订（缺父节点）", value: pendingCount, identifier: "syncStatus.diag.pending")
            diagnosticRow(title: "未通过完整性审计的交易", value: invalidCount, identifier: "syncStatus.diag.invalid")
            diagnosticRow(title: "完整性问题", value: issueCount, identifier: "syncStatus.diag.issues")
            diagnosticRow(title: "同代数据集候选", value: datasetConflictCount, identifier: "syncStatus.diag.datasets")

            HStack {
                Text("当前数据集代")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Text("generation \(store.projection.activeGeneration)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("syncStatus.diag.generation")

            if hasDiagnostics {
                VStack(alignment: .leading, spacing: 6) {
                    Label("本地存在需要关注的数据", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("冲突的弃选分支与待解析修订不会参与余额、统计、预算或导出；只应用确定性胜出的一版，不会重复计入。完整性问题与非法交易会阻断相关记录入账，请在对应账单/详情中修复后再继续。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(diagnosticMessages.enumerated()), id: \.offset) { _, message in
                        Text("· \(message)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityIdentifier("syncStatus.diag.attention")
            } else {
                SettingsNoticeBanner(message: "当前本地投影未发现冲突、待解析修订或完整性问题。", style: .success)
                    .accessibilityIdentifier("syncStatus.diag.clear")
            }
        } header: {
            Text("本地投影诊断")
        } footer: {
            Text("诊断来自本机已验证投影（与余额、统计、导出共用同一份事实）。这些计数不代表云端已有同样数量的记录；云端到达的新数据会在本机重新投影后更新。")
        }
    }

    private var diagnosticMessages: [String] {
        var messages: [String] = []
        for conflict in store.projection.conflicts.prefix(3) {
            messages.append("交易 \(shortID(conflict.logicalID)) 存在 \(conflict.revisionIDs.count) 个冲突版本，已按确定性规则选用其中一版。")
        }
        for pending in store.projection.pendingRevisions.prefix(2) {
            messages.append("交易 \(shortID(pending.logicalID))：\(pending.message)")
        }
        for issue in store.projection.issues.prefix(3) {
            messages.append(issue.message)
        }
        if datasetConflictCount > 0 {
            messages.append("发现 \(datasetConflictCount) 个同代数据集候选，已按确定性规则选择当前活动数据集。")
        }
        if messages.count > 8 {
            messages = Array(messages.prefix(8))
        }
        return messages
    }

    private func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }

    private func diagnosticRow(title: String, value: Int, identifier: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text("\(value)")
                .font(.subheadline.monospacedDigit().weight(value > 0 ? .semibold : .regular))
                .foregroundStyle(value > 0 ? Color.orange : Color.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(value)")
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Explanation

    private var explanationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                explanationRow(
                    icon: "iphone.and.arrow.forward",
                    title: "本地优先，不阻塞记账",
                    text: "每次保存先写入本机 SwiftData 并立即重建投影；CloudKit 私有库由系统在后台异步上传/拉取。余额、预算、统计始终来自本机已验证的投影，不依赖云端即时返回。"
                )
                explanationRow(
                    icon: "wifi.slash",
                    title: "未登录 / 无网 / 权限受限仍可记账",
                    text: "未登录 iCloud、iCloud 受限、无网络或系统配额不足时，本地记账完全可用。此时不会显示“已同步”，账号状态与最近事件会如实反映当前情况。"
                )
                explanationRow(
                    icon: "clock.arrow.circlepath",
                    title: "不保证跨设备即时一致",
                    text: "CloudKit 为最终一致：不同设备可能在不同时间看到变化。请以本机投影为准，不要在另一台设备尚未收到数据时重复录入或修改同一笔交易。"
                )
                explanationRow(
                    icon: "person.2.badge.key",
                    title: "切换 iCloud 账号的风险",
                    text: "不同 Apple 账户对应不同的私有数据库，切换账号后不会自动合并前一账号的财务数据。切换前请先在“备份与恢复”创建 JSON 完整备份；不要把旧账号账本与其他账号账本混为一份。"
                )
                explanationRow(
                    icon: "arrow.triangle.2.circlepath.circle",
                    title: "恢复与删除使用新 generation",
                    text: "完整恢复会全量替换为新的 dataset/generation，并把旧代记录隔离；全量删除会生成新的空代。旧 generation 的迟到记录不会复活进入当前投影，云端删除/切换需等待 CloudKit 异步确认，不能宣称所有设备已即时清除。"
                )
                explanationRow(
                    icon: "lock.shield",
                    title: "隐私边界",
                    text: "iCloud 私有库由 Apple 账户与系统保护，但不是端到端加密的账本承诺；应用锁只是本地访问保护。完整备份 JSON 含全部财务数据，分享或保存到外部位置时请自行妥善保管。"
                )
            }
            .padding(.vertical, 4)
        } header: {
            Text("iCloud 同步如何工作")
        } footer: {
            Text("本页只读取 SyncMonitor 的真实状态，不提供“立即同步”或假装可用的同步开关；CloudKit 的同步时机完全由系统调度。")
        }
    }

    private func explanationRow(icon: String, title: String, text: String) -> some View {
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

    // MARK: - Actions

    private func refreshAccountStatus() {
        guard isCloudMode, !isRefreshing, !syncMonitor.isCheckingAccount else { return }
        isRefreshing = true
        Task { @MainActor in
            defer { isRefreshing = false }
            await syncMonitor.refreshAccountStatus()
        }
    }
}
