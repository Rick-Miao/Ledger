import SwiftUI
import LocalAuthentication
import LedgerCore

/// 删除全部数据（不可撤销）。
///
/// 使用位置：
/// - 设置 → 数据 → 删除全部数据（`isLockRecovery == false`）：需通过 `await services.authorize(reason:)` 验证身份；
/// - 锁屏“忘记密码”恢复流程（`isLockRecovery == true`）：`services.isLocked == true`，应用密码不可用；
///   改用系统设备所有者验证（`LAContext.evaluatePolicy(.deviceOwnerAuthentication)`）。
///   若系统验证不可用，明确告知无法验证身份，仅允许输入确认短语 + 二次破坏性确认后继续（推荐保留数据等待解锁）。
/// - 无自身 `NavigationStack`：root 以 `NavigationStack { DeleteAllDataView(onFinished:) }` 呈现；
///   设置中以 `NavigationLink` push。
/// - 删除调用 dataops `store.deleteAllData(...)`，通过 `platformCleanup` 闭包同时清理
///   通知（NotificationCoordinator）、Spotlight、Widget 快照与应用锁/Keychain；
///   成功后展示完成状态（本地已清空、云端删除等待同步/未确认），不宣称所有设备已清除。
struct DeleteAllDataView: View {
    var onFinished: (() -> Void)?
    var isLockRecovery: Bool

    init(onFinished: (() -> Void)? = nil, isLockRecovery: Bool = false) {
        self.onFinished = onFinished
        self.isLockRecovery = isLockRecovery
    }

    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(NotificationCoordinator.self) private var notificationCoordinator
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(\.dismiss) private var dismiss

    static let confirmationPhrase = "删除全部数据"

    @State private var phrase = ""
    @State private var didLoad = false
    @State private var systemAuthAvailable = false
    @State private var systemVerified = false
    @State private var isRunningSystemAuth = false
    @State private var systemAuthMessage: String?
    @State private var isDeleting = false
    @State private var showFinalConfirm = false
    @State private var errorMessage: String?
    @State private var deleteRequestID: UUID?
    @State private var outcome: DeleteAllOutcome?

    // MARK: - Derived

    private var cloudSyncEnabled: Bool { syncMonitor.mode == .cloudKit }

    private var trimmedPhrase: String {
        phrase.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isPhraseMatched: Bool {
        trimmedPhrase == Self.confirmationPhrase
    }

    /// 锁屏恢复 + 系统验证可用时，必须先通过系统验证；系统验证不可用时允许“无身份验证”的降级路径。
    private var authRequirementSatisfied: Bool {
        if isLockRecovery, systemAuthAvailable {
            return systemVerified
        }
        return true
    }

    private var canRequestDelete: Bool {
        isPhraseMatched && authRequirementSatisfied && !isDeleting && didLoad
    }

    private var blockerMessage: String? {
        if !didLoad { return "正在准备…" }
        if !isPhraseMatched {
            return "请输入完整确认短语“\(Self.confirmationPhrase)”以启用删除按钮。"
        }
        if isLockRecovery, systemAuthAvailable, !systemVerified {
            return "请先完成系统设备验证（设备密码或系统生物识别），验证通过后才能删除。"
        }
        return nil
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let outcome {
                completionForm(outcome)
            } else {
                confirmationForm
            }
        }
        .navigationTitle("删除全部数据")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if outcome != nil {
                    Button("完成") { finish() }
                        .accessibilityIdentifier("deleteAll.doneToolbar")
                } else {
                    Button("取消") { dismiss() }
                        .disabled(isDeleting)
                        .accessibilityIdentifier("deleteAll.cancel")
                }
            }
        }
        .interactiveDismissDisabled(isDeleting)
        .task {
            guard !didLoad else { return }
            systemAuthAvailable = isLockRecovery ? services.canUseSystemAuthentication() : false
            didLoad = true
        }
        .confirmationDialog(
            "确认删除全部数据？",
            isPresented: $showFinalConfirm,
            titleVisibility: .visible
        ) {
            Button("永久删除全部数据", role: .destructive) {
                performDelete()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(finalConfirmMessage)
        }
    }

    // MARK: - Confirmation form

    private var confirmationForm: some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("deleteAll.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if isLockRecovery {
                lockRecoveryNoticeSection
                lockRecoveryAuthSection
            }

            impactSection
            phraseSection
            actionSection
            externalCopySection
        }
        .disabled(isDeleting)
    }

    // MARK: - Lock recovery notice / system auth

    private var lockRecoveryNoticeSection: some View {
        Section {
            SettingsNoticeBanner(
                message: "你正在从锁屏“忘记密码”流程清除数据。此流程无法使用应用密码验证；如系统支持设备所有者验证（设备密码 / 系统生物识别），需先通过系统验证。\n\n如果只是暂时无法解锁，推荐做法是保留数据、等待用应用密码解锁；删除全部数据不可撤销，且会同时清空应用管理的本地备份。",
                style: .warning
            )
            .accessibilityIdentifier("deleteAll.lockRecoveryNotice")
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
    }

    private var lockRecoveryAuthSection: some View {
        Section {
            if systemAuthAvailable {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: systemVerified ? "checkmark.shield.fill" : "lock.shield")
                        .font(.title3)
                        .foregroundStyle(systemVerified ? Color.green : Color.orange)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(systemVerified ? "系统设备验证已通过" : "需要系统设备验证")
                            .font(.body.weight(.semibold))
                        Text(systemVerified
                             ? "已完成系统设备所有者验证，可以输入确认短语并继续删除。"
                             : "请使用设备密码或系统生物识别验证设备所有者身份；验证失败或取消不会删除任何数据。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("deleteAll.systemAuthStatus")

                if !systemVerified {
                    Button {
                        runSystemAuthentication()
                    } label: {
                        HStack(spacing: 8) {
                            if isRunningSystemAuth {
                                ProgressView()
                            } else {
                                Image(systemName: "faceid")
                            }
                            Text(isRunningSystemAuth ? "正在等待系统验证…" : "进行系统设备验证")
                                .font(.body.weight(.semibold))
                        }
                    }
                    .disabled(isRunningSystemAuth || isDeleting)
                    .accessibilityIdentifier("deleteAll.systemAuth")
                }

                if let systemAuthMessage {
                    Label(systemAuthMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("deleteAll.systemAuthMessage")
                }
            } else {
                SettingsNoticeBanner(
                    message: "此设备未设置可用的系统验证凭据（设备密码 / 系统生物识别），无法验证你的身份。若你仍要继续清除：必须输入确认短语并在二次确认中明确确认；更推荐保留数据、等待使用应用密码解锁。",
                    style: .warning
                )
                .accessibilityIdentifier("deleteAll.systemAuthUnavailable")
            }
        } header: {
            Text("身份验证（锁屏恢复流程）")
        } footer: {
            Text("锁屏恢复流程中应用密码不可用，因此不调用应用密码授权；系统设备所有者验证只在本机由系统完成，结果仅用于本次删除确认，不会修改或找回应用密码。")
        }
    }

    private func runSystemAuthentication() {
        guard isLockRecovery, systemAuthAvailable, !isRunningSystemAuth else { return }
        errorMessage = nil
        systemAuthMessage = nil
        isRunningSystemAuth = true
        Task { @MainActor in
            defer { isRunningSystemAuth = false }
            let context = LAContext()
            let reason = "通过系统设备所有者验证后，允许清除 Ledger 的全部数据"
            do {
                let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                if ok {
                    systemVerified = true
                    systemAuthMessage = nil
                    errorMessage = nil
                } else {
                    systemVerified = false
                    systemAuthMessage = "系统验证未通过，未执行删除；数据保持不变。"
                }
            } catch {
                systemVerified = false
                let nsError = error as NSError
                if nsError.domain == LAError.errorDomain,
                   nsError.code == LAError.userCancel.rawValue
                    || nsError.code == LAError.systemCancel.rawValue
                    || nsError.code == LAError.appCancel.rawValue {
                    systemAuthMessage = "已取消系统验证；未执行删除，数据保持不变。"
                } else {
                    systemAuthMessage = "系统验证不可用或未通过：\(error.localizedDescription)。未执行删除；数据保持不变。"
                }
            }
        }
    }

    // MARK: - Impact

    private var impactSection: some View {
        Section {
            impactRow(
                icon: "iphone",
                tint: .red,
                title: "本机账本与设置（立即清空）",
                text: "全部账户、交易与历史修订、分类、标签、交易对象、模板、周期规则、预算、储蓄目标、导入批次、通知记录与冲突记录都会从当前数据集移除，并生成新的空数据集与 generation。保留预置默认类型/分组/分类；账本回到首次启动（首次设置未完成，自动备份恢复默认开启、默认币种 CNY）。"
            )
            impactRow(
                icon: "externaldrive.fill",
                tint: .red,
                title: "App 管理的本地备份（立即清空）",
                text: "自动备份、手工备份、恢复前备份与备份索引全部删除，删除后无法用这些备份恢复。若要保留退路，请先取消本页并把 JSON 完整备份保存到 App 之外的 Files / iCloud Drive；但外部副本也需你自行管理。"
            )
            impactRow(
                icon: "icloud.fill",
                tint: .orange,
                title: "iCloud 与其他设备（异步、未确认）",
                text: cloudSyncEnabled
                    ? "当前已启用 iCloud：会以新的空 generation 与旧代隔离来请求云端清除，旧 generation 的迟到记录不会复活进入当前投影；但 CloudKit 删除/传播是异步的，本机完成时只标记“云端删除待确认”，不代表其他设备已立即清空。离线设备或尚未同步的设备可能仍显示旧数据，直到系统完成同步。"
                    : "当前未启用 iCloud 同步（仅本机存储 / 内存模式）：删除仅在本机生效，不涉及云端或其他设备。若以后启用 iCloud，请先创建完整备份并留意账号切换风险。"
            )
            impactRow(
                icon: "square.and.arrow.up",
                tint: .orange,
                title: "外部导出的副本（App 无法控制）",
                text: "你已通过系统分享保存到 Files、iCloud Drive、AirDrop、其他设备或发送给他人的 CSV、Excel、PDF 与 JSON 备份不会随本操作删除，需要你自行找到并删除。"
            )
            impactRow(
                icon: "bell.badge",
                tint: .blue,
                title: "通知、Spotlight、Widget 与本地缓存",
                text: "会同时清除本应用待发/已送达通知、Spotlight 功能入口索引、Widget 只读快照并刷新时间线；若已启用应用锁，还会一并清除本机 Keychain 中的应用密码记录与生物识别启用状态，避免清空后被旧密码锁住。"
            )
            impactRow(
                icon: "exclamationmark.triangle.fill",
                tint: .red,
                title: "不可撤销",
                text: "删除完成后无法在 App 内撤销或找回；只有你事先保存到 App 之外且未删除的 JSON 完整备份才可能用于恢复。请确认你理解以上全部影响。"
            )
        } header: {
            Text("删除影响范围（请逐项阅读）")
        } footer: {
            Text("本页不会删除系统其他 App 的数据，也不会清除你的 Apple 账户或 iCloud 账号。仅删除本 App 管理的账本、备份与缓存。")
        }
    }

    private func impactRow(icon: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Phrase

    private var phraseSection: some View {
        Section {
            TextField("请输入：\(Self.confirmationPhrase)", text: $phrase)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .disabled(isDeleting)
                .accessibilityIdentifier("deleteAll.phrase")

            HStack {
                Label(
                    isPhraseMatched ? "确认短语已匹配" : "需要精确输入确认短语",
                    systemImage: isPhraseMatched ? "checkmark.circle.fill" : "text.cursor"
                )
                .font(.footnote)
                .foregroundStyle(isPhraseMatched ? Color.green : Color.secondary)
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("deleteAll.phraseStatus")
        } header: {
            Text("输入确认短语（第一重确认）")
        } footer: {
            Text("请手动输入“\(Self.confirmationPhrase)”以表明你理解此操作不可撤销；首尾空格会被忽略，其他任意差异都将无法匹配。")
        }
    }

    // MARK: - Action

    private var actionSection: some View {
        Section {
            Button(role: .destructive) {
                requestDelete()
            } label: {
                HStack(spacing: 8) {
                    if isDeleting {
                        ProgressView()
                    } else {
                        Image(systemName: "trash.fill")
                    }
                    Text(isDeleting ? "正在删除…" : "删除全部数据…")
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!canRequestDelete || isDeleting)
            .accessibilityIdentifier("deleteAll.request")

            if let blockerMessage {
                Label(blockerMessage, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("deleteAll.blocker")
            }

            if isDeleting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在验证身份、生成新空数据集并清理备份/通知/Spotlight/Widget；请保持本页打开。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("执行删除（第二重确认）")
        } footer: {
            Text(isLockRecovery
                 ? "点击后会再次弹出最终确认；确认后（若系统验证可用，需已验证通过）才会执行删除。取消、系统验证失败或删除失败都不会清除原数据。"
                 : "点击后会再次弹出最终确认；确认后还会通过应用锁验证身份（启用时），然后才执行删除。取消或身份验证失败不会清除原数据。")
        }
    }

    private var finalConfirmMessage: String {
        var parts: [String] = []
        parts.append("即将永久删除本机全部账本数据、应用管理的本地备份（含手工/恢复前备份）与缓存，并生成新的空数据集。此操作不可撤销。")
        if cloudSyncEnabled {
            parts.append("iCloud 已启用：将请求以新空 generation 清除云端；CloudKit 异步传播，完成时仅标记“云端删除待确认”，不代表其他设备已立即清空。")
        } else {
            parts.append("当前未启用 iCloud 同步，删除仅在本机生效。")
        }
        parts.append("已保存到 Files、iCloud Drive 或其他设备的外部导出副本不会被删除，需你自行处理。")
        if isLockRecovery, !systemAuthAvailable {
            parts.append("本机无法进行系统设备验证，你已明确选择在未验证身份的情况下继续删除。")
        }
        return parts.joined(separator: "\n\n")
    }

    private func requestDelete() {
        guard canRequestDelete, !isDeleting else { return }
        errorMessage = nil
        showFinalConfirm = true
    }

    // MARK: - Perform

    private func performDelete() {
        guard !isDeleting else { return }
        errorMessage = nil
        if isLockRecovery {
            if systemAuthAvailable, !systemVerified {
                errorMessage = "请先完成系统设备验证后再删除；数据未改变。"
                return
            }
        } else if services.isLocked {
            errorMessage = "当前已锁定，无法执行删除；请先解锁后再试。数据未改变。"
            return
        }

        let rid: UUID
        if let existing = deleteRequestID {
            rid = existing
        } else {
            rid = UUID()
            deleteRequestID = rid
        }
        let cloud = cloudSyncEnabled
        isDeleting = true
        Task { @MainActor in
            defer { isDeleting = false }
            await Task.yield()

            if !isLockRecovery {
                let authorized = await services.authorize(reason: "删除全部账本数据")
                guard authorized else {
                    errorMessage = "未通过身份验证，已取消删除；原数据保持不变。"
                    return
                }
            }

            do {
                let result = try await store.deleteAllData(
                    requestID: rid,
                    cloudSyncEnabled: cloud,
                    now: store.now(),
                    platformCleanup: {
                        var notes: [String] = []
                        await notificationCoordinator.clearAll()
                        notes.append("已清除本应用待发与已送达通知")
                        await SpotlightCoordinator.shared.clearAll()
                        notes.append("已清理 Spotlight 功能入口索引")
                        WidgetSnapshotCoordinator.shared.clear()
                        notes.append("已清空 Widget 只读快照并刷新时间线")
                        services.clearAppLockAfterErase()
                        notes.append("已清除应用锁、生物识别启用状态与本机 Keychain 密码记录")
                        return notes
                    }
                )
                outcome = result
                errorMessage = nil
            } catch {
                // 失败时 store 保留原数据与备份；同一 requestID 可安全重试（幂等）。
                errorMessage = "删除失败，原数据未被清除：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Completion

    private func completionForm(_ outcome: DeleteAllOutcome) -> some View {
        Form {
            Section {
                SettingsNoticeBanner(
                    message: outcome.isReplay
                        ? "同一删除请求已处理过：未再次清空或递增 generation。"
                        : "本机数据已清空：已生成新的空数据集 generation \(outcome.newGeneration)，并刷新账本。",
                    style: .success
                )
                .accessibilityIdentifier("deleteAll.success")

                completionRow("新数据集 generation", "\(outcome.newGeneration)（原 generation \(outcome.previousGeneration)）")
                completionRow("新空代记录数", "\(outcome.recordCount) 条（仅默认类型/分组/分类与默认设置）")
                completionRow("清空本地备份", "\(outcome.clearedBackupCount) 份 · \(SettingsFormatters.byteCount(outcome.clearedBackupBytes))")
                completionRow("删除时间", SettingsFormatters.dateTime(outcome.deletedAt, timeZoneID: store.calendar.timeZoneID))
                if outcome.isReplay {
                    Text("同一 requestID 的幂等重放：本次未再次递增 generation，也未再次清空数据。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("删除完成 · 本机")
            }

            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: outcome.requiresCloudSyncConfirmation ? "icloud.fill" : "iphone")
                        .foregroundStyle(outcome.requiresCloudSyncConfirmation ? Color.orange : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(outcome.cloudSync.title)
                            .font(.subheadline.weight(.semibold))
                        Text(outcome.cloudSyncMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("deleteAll.cloudOutcome")

                if outcome.requiresCloudSyncConfirmation {
                    Text("云端删除等待同步 / 未确认：这不代表其他设备已立即清除。请保持联网并在其他设备联网后检查；离线设备可能仍保留旧数据直到系统完成同步。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("deleteAll.cloudPendingNote")
                } else {
                    Text("当前未启用 iCloud 同步；删除仅在本机生效，没有云端待确认项。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("云端删除与旧代隔离状态")
            }

            Section {
                if !outcome.platformCleanupNotes.isEmpty {
                    ForEach(Array(outcome.platformCleanupNotes.enumerated()), id: \.offset) { pair in
                        Label(pair.element, systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let warning = outcome.backupCleanupWarning, !warning.isEmpty {
                    Label("备份目录清理提示：\(warning)", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !outcome.message.isEmpty {
                    Text(outcome.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("平台清理与提示")
            }

            Section {
                Label("本地已清空：本机账本与 App 管理的备份/缓存已清除。", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                Label("外部副本不在 App 控制范围内：已保存到 Files、iCloud Drive、AirDrop、其他设备或发送给他人的 CSV / Excel / PDF / JSON 文件不会被删除，请自行删除。", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label("云端与其他设备：仅代表本机完成；CloudKit 异步传播，未确认前不会宣称所有设备已清除。", systemImage: "icloud.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label("应用锁：已一并清除本机密码记录与生物识别启用状态；之后回到首次启动可重新选择是否启用。", systemImage: "lock.open.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("你需要知道的完成状态")
            } footer: {
                Text("关闭本页后将回到首次启动（首次设置未完成）。若你还有外部 JSON 完整备份，可以在重新完成首次设置后到“备份与恢复”从文件恢复。")
            }

            Section {
                Button {
                    finish()
                } label: {
                    Label("完成并返回", systemImage: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("deleteAll.done")
            } footer: {
                Text("不会保留旧账本的任何界面状态；账本已回到默认空数据集与首次启动设置。")
            }
        }
    }

    private func completionRow(_ title: String, _ value: String) -> some View {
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

    // MARK: - External copy notice

    private var externalCopySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("先备份到 App 之外？", systemImage: "externaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                Text("本操作会清空 App 管理的全部本地备份。若你希望保留退路，请先取消本页，到“备份与恢复”创建手工完整备份并通过系统分享保存到 Files / iCloud Drive（注意：JSON 备份含完整财务数据且不加密，请妥善保管）。已保存到外部位置的文件不会被本操作删除。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Finish

    private func finish() {
        if let onFinished {
            onFinished()
        } else {
            // 设置内 push：收起设置 sheet 并返回；store.settings.onboardingCompleted == false，
            // root 会自动切回首次启动。
            router.isSettingsPresented = false
            dismiss()
        }
    }
}
