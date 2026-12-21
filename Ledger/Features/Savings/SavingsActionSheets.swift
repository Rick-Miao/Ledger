import SwiftUI
import Foundation
import LedgerCore

// MARK: - 分配 / 释放 sheet

/// 分配或释放储蓄 earmark（自带 NavigationStack 的 sheet）。
/// 分配：只列同币种、合格资产账户，显示可分配额度；金额 > 0 且 ≤ 可分配。
/// 释放：按账户净额，金额 > 0 且 ≤ 该账户净已分配。
/// 失败保留输入并展示原因；同一打开会话使用稳定 requestID，重试幂等，不会重复记录。
struct SavingsAllocationSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let mode: SavingsAllocationMode
    let goalID: UUID
    let goalName: String
    let currencyCode: String
    let onDone: () -> Void

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var eligibleAccounts: [SavingsEligibleAccount] = []
    @State private var releaseEarmarks: [SavingsGoalAccountEarmark] = []
    @State private var selectedAccountID: UUID?
    @State private var amountText: String = ""
    @State private var note: String = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var requestID = UUID()
    @State private var goalAllocatableMinor: Int64 = 0
    @State private var goalNetAllocatedMinor: Int64 = 0

    private var selectedLimitMinor: Int64 {
        switch mode {
        case .allocate:
            return eligibleAccounts.first(where: { $0.accountID == selectedAccountID })?.allocatableMinor ?? 0
        case .release:
            return releaseEarmarks.first(where: { $0.accountID == selectedAccountID })?.netAllocatedMinor ?? 0
        }
    }

    private var releaseTotalMinor: Int64 {
        releaseEarmarks.reduce(Int64(0)) { $0 + max(0, $1.netAllocatedMinor) }
    }

    private var hasSelectableAccount: Bool {
        switch mode {
        case .allocate:
            return eligibleAccounts.contains { $0.allocatableMinor > 0 }
        case .release:
            return releaseEarmarks.contains { $0.netAllocatedMinor > 0 }
        }
    }

    private var confirmIdentifier: String {
        mode == .allocate ? "savings.allocateConfirm" : "savings.releaseConfirm"
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        InsightsBanner(style: .error, message: errorMessage, identifier: "savingsAllocation.error")
                    }
                }

                Section {
                    HStack {
                        Text("目标")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(goalName)
                            .fontWeight(.semibold)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("币种")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(currencyCode)
                    }
                    HStack {
                        Text("目标净已分配")
                            .foregroundStyle(.secondary)
                        Spacer()
                        InsightsAmountText(minor: goalNetAllocatedMinor, currencyCode: currencyCode, signed: true, font: .body.weight(.medium))
                    }
                    if mode == .allocate {
                        HStack {
                            Text("可继续分配合计")
                                .foregroundStyle(.secondary)
                            Spacer()
                            InsightsAmountText(minor: goalAllocatableMinor, currencyCode: currencyCode, font: .body.weight(.medium))
                        }
                    } else {
                        HStack {
                            Text("可释放净额合计")
                                .foregroundStyle(.secondary)
                            Spacer()
                            InsightsAmountText(minor: releaseTotalMinor, currencyCode: currencyCode, font: .body.weight(.medium))
                        }
                    }
                }

                Section {
                    InsightsBanner(style: .info, message: mode.explainer)
                }

                Section {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在载入账户额度…")
                                .foregroundStyle(.secondary)
                        }
                    } else if let loadError {
                        InsightsBanner(style: .error, message: "账户额度载入失败：\(loadError)", retryTitle: "重试", onRetry: { load() })
                    } else if !hasSelectableAccount {
                        InsightsEmptyState(
                            systemImage: mode == .allocate ? "building.columns" : "tray",
                            title: mode == .allocate ? "没有可新增分配的账户" : "没有可释放的分配",
                            message: mode == .allocate
                                ? "需要同币种、未归档、非系统的资产账户，且其可分配额度（max(0, 当前余额) − 已保留）大于 0。请先向同币种资产账户存入资金，或释放其它目标的占用。"
                                : "该目标当前没有正的按账户净分配。释放只能减少已有净分配，不能超过净额。"
                        )
                    } else if mode == .allocate {
                        ForEach(eligibleAccounts, id: \.accountID) { account in
                            accountOptionRow(
                                accountID: account.accountID,
                                title: account.accountName,
                                primaryLabel: "可分配",
                                primaryMinor: account.allocatableMinor,
                                secondary: "当前余额 \(InsightsFormat.amount(minor: account.currentBalanceMinor, currencyCode: account.currencyCode, isHidden: services.isAmountHidden)) · 已保留 \(InsightsFormat.amount(minor: account.earmarkedMinor, currencyCode: account.currencyCode, isHidden: services.isAmountHidden)) · 可分配额度 \(InsightsFormat.amount(minor: account.allocatableMinor, currencyCode: account.currencyCode, isHidden: services.isAmountHidden))",
                                enabled: account.allocatableMinor > 0
                            )
                        }
                    } else {
                        ForEach(releaseEarmarks, id: \.accountID) { earmark in
                            accountOptionRow(
                                accountID: earmark.accountID,
                                title: earmark.accountName ?? SavingsDisplay.accountName(earmark.accountID, accounts: store.accounts),
                                primaryLabel: "可释放净额",
                                primaryMinor: earmark.netAllocatedMinor,
                                secondary: "当前余额 \(InsightsFormat.amount(minor: earmark.accountCurrentBalanceMinor ?? 0, currencyCode: currencyCode, isHidden: services.isAmountHidden)) · 账户可分配 \(InsightsFormat.amount(minor: earmark.accountAvailableMinor ?? 0, currencyCode: currencyCode, isHidden: services.isAmountHidden))",
                                enabled: earmark.netAllocatedMinor > 0
                            )
                        }
                    }
                } header: {
                    Text(mode == .allocate ? "选择同币种资产账户" : "选择要释放的账户")
                } footer: {
                    Text(mode == .allocate
                         ? "只列出同币种、资产性质、未归档、非系统的账户；同一账户多个目标的分配总额不会超过其正余额减已保留额度。保存时再次校验。"
                         : "按 (目标, 账户) 的净分配额释放；释放金额必须大于 0 且不超过该账户净额。保存时再次校验。")
                }

                if hasSelectableAccount {
                    Section {
                        HStack {
                            TextField(mode == .allocate ? "分配金额" : "释放金额", text: $amountText)
                                .keyboardType(.decimalPad)
                                .accessibilityIdentifier("savingsAllocation.amount")
                            Text(currencyCode)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        if selectedLimitMinor > 0 {
                            HStack {
                                Text(mode == .allocate ? "所选账户可分配额度" : "所选账户可释放净额")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                InsightsAmountText(minor: selectedLimitMinor, currencyCode: currencyCode, font: .footnote.weight(.semibold))
                            }
                            Button {
                                amountText = CurrencyCatalog.decimalString(minor: selectedLimitMinor, currencyCode: currencyCode)
                            } label: {
                                Label(mode == .allocate ? "填入全部可分配额度" : "填入全部可释放净额", systemImage: "arrow.up.to.line")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("savingsAllocation.fillMax")
                        }
                        TextField("备注（可选）", text: $note, axis: .vertical)
                            .lineLimit(2...4)
                            .accessibilityIdentifier("savingsAllocation.note")
                    } header: {
                        Text(mode == .allocate ? "分配金额（必须大于 0，且不超过可分配额度）" : "释放金额（必须大于 0，且不超过该账户净已分配）")
                    } footer: {
                        Text("金额按币种最小单位精确解析，拒绝非法格式、超过精度、0 或负数；错误会保留输入且不会写入任何记录。")
                    }
                }
            }
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("savingsAllocation.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text(mode.confirmTitle)
                        }
                    }
                    .disabled(isSaving || isLoading || !hasSelectableAccount || selectedAccountID == nil)
                    .accessibilityIdentifier(confirmIdentifier)
                }
            }
        }
        .task { load() }
        .accessibilityIdentifier(mode == .allocate ? "savings.allocateSheet" : "savings.releaseSheet")
    }

    @ViewBuilder
    private func accountOptionRow(
        accountID: UUID,
        title: String,
        primaryLabel: String,
        primaryMinor: Int64,
        secondary: String,
        enabled: Bool
    ) -> some View {
        let isSelected = selectedAccountID == accountID
        Button {
            selectedAccountID = accountID
            errorMessage = nil
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(enabled ? Color.primary : Color.secondary)
                        Spacer(minLength: 4)
                        Text(primaryLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(
                            minor: primaryMinor,
                            currencyCode: currencyCode,
                            font: .footnote.weight(.semibold),
                            color: primaryMinor > 0 ? .primary : .secondary
                        )
                    }
                    Text(secondary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !enabled {
                        Text(mode == .allocate ? "该账户当前可分配额度为 0，不能新增分配。" : "该账户没有正的净分配可释放。")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(optionAccessibilityLabel(
            title: title,
            primaryLabel: primaryLabel,
            primaryMinor: primaryMinor,
            secondary: secondary,
            isSelected: isSelected
        ))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("savingsAllocation.account.\(accountID.uuidString)")
    }

    private func optionAccessibilityLabel(
        title: String,
        primaryLabel: String,
        primaryMinor: Int64,
        secondary: String,
        isSelected: Bool
    ) -> String {
        let amountText = services.isAmountHidden
            ? "金额已隐藏"
            : CurrencyCatalog.accessibilityText(minor: primaryMinor, currencyCode: currencyCode)
        let secondaryText = services.isAmountHidden ? "账户余额与额度已隐藏" : secondary
        return "\(title)，\(primaryLabel) \(amountText)，\(secondaryText)\(isSelected ? "，已选择" : "")"
    }

    private func load() {
        isLoading = true
        loadError = nil
        do {
            guard let view = try store.savingsGoalView(id: goalID) else {
                loadError = "目标不存在或已删除，请返回列表刷新。"
                isLoading = false
                return
            }
            goalNetAllocatedMinor = view.netAllocatedMinor
            goalAllocatableMinor = view.allocatableMinor
            switch mode {
            case .allocate:
                eligibleAccounts = try store.eligibleSavingsAccounts(forGoalID: goalID)
                if selectedAccountID == nil || !eligibleAccounts.contains(where: { $0.accountID == selectedAccountID && $0.allocatableMinor > 0 }) {
                    selectedAccountID = eligibleAccounts.first(where: { $0.allocatableMinor > 0 })?.accountID ?? eligibleAccounts.first?.accountID
                }
            case .release:
                releaseEarmarks = view.accountEarmarks.filter { $0.netAllocatedMinor > 0 }
                if selectedAccountID == nil || !releaseEarmarks.contains(where: { $0.accountID == selectedAccountID }) {
                    selectedAccountID = releaseEarmarks.first?.accountID
                }
            }
            isLoading = false
        } catch {
            isLoading = false
            loadError = error.localizedDescription
        }
    }

    @MainActor
    private func save() async {
        guard !isSaving else { return }
        errorMessage = nil

        guard let accountID = selectedAccountID else {
            errorMessage = mode == .allocate ? "请先选择要分配的同币种资产账户。" : "请先选择要释放的账户。"
            return
        }

        let amountMinor: Int64
        do {
            amountMinor = try MoneyParser.parse(amountText, currencyCode: currencyCode, allowNegative: false, allowZero: false)
        } catch {
            errorMessage = "金额无效：\(error.localizedDescription)。输入已保留，请修正后重试。"
            return
        }
        guard amountMinor > 0 else {
            errorMessage = "金额必须大于 0。"
            return
        }

        // 以刚读取的最新额度做前置校验（最终仍由 store 引擎校验并落库）；不改变用户已选账户。
        switch mode {
        case .allocate:
            let fresh = (try? store.eligibleSavingsAccounts(forGoalID: goalID)) ?? eligibleAccounts
            eligibleAccounts = fresh
            goalNetAllocatedMinor = (try? store.savingsGoalView(id: goalID)?.netAllocatedMinor) ?? goalNetAllocatedMinor
            goalAllocatableMinor = (try? store.savingsGoalView(id: goalID)?.allocatableMinor) ?? goalAllocatableMinor
            guard let account = fresh.first(where: { $0.accountID == accountID }) else {
                errorMessage = "所选账户不再可用于新增分配，请重新选择账户。输入金额与备注已保留。"
                return
            }
            guard amountMinor <= account.allocatableMinor else {
                errorMessage = "分配金额超过该账户可分配额度（\(InsightsFormat.amount(minor: account.allocatableMinor, currencyCode: currencyCode, isHidden: services.isAmountHidden))）。请调整金额或选择其它账户；输入已保留。"
                return
            }
        case .release:
            if let freshView = try? store.savingsGoalView(id: goalID) {
                releaseEarmarks = freshView.accountEarmarks.filter { $0.netAllocatedMinor > 0 }
                goalNetAllocatedMinor = freshView.netAllocatedMinor
                goalAllocatableMinor = freshView.allocatableMinor
            }
            guard let earmark = releaseEarmarks.first(where: { $0.accountID == accountID }), earmark.netAllocatedMinor > 0 else {
                errorMessage = "所选账户当前没有正净分配可释放，请重新选择账户。输入金额与备注已保留。"
                return
            }
            guard amountMinor <= earmark.netAllocatedMinor else {
                errorMessage = "释放金额超过该账户净已分配（\(InsightsFormat.amount(minor: earmark.netAllocatedMinor, currencyCode: currencyCode, isHidden: services.isAmountHidden))）。请调整金额；输入已保留。"
                return
            }
        }

        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        do {
            switch mode {
            case .allocate:
                _ = try await store.allocateToSavingsGoal(
                    goalID: goalID,
                    accountID: accountID,
                    amountMinor: amountMinor,
                    requestID: requestID,
                    note: trimmedNote.isEmpty ? nil : trimmedNote
                )
            case .release:
                _ = try await store.releaseFromSavingsGoal(
                    goalID: goalID,
                    accountID: accountID,
                    amountMinor: amountMinor,
                    requestID: requestID,
                    note: trimmedNote.isEmpty ? nil : trimmedNote
                )
            }
            isSaving = false
            onDone()
            dismiss()
        } catch {
            isSaving = false
            // 重新读取额度，保留金额、备注与稳定 requestID，便于修正后幂等重试。
            load()
            errorMessage = "保存失败：\(error.localizedDescription)。输入已保留，可修正后重试。"
        }
    }
}

// MARK: - 关闭目标（完成 / 归档 / 取消 + 明确处置）

/// 完成 / 归档 / 取消储蓄目标：必须由用户明确选择结束状态与“保留分配 / 释放分配”，再调用 `store.closeSavingsGoal`。
/// 未选择完整时确认按钮禁用；失败保留选择并展示原因，不关闭表单。
struct SavingsCloseSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let goalView: SavingsGoalView
    let onClosed: () -> Void

    @State private var selectedStatus: SavingsGoalStatus?
    @State private var disposition: SavingsDisposition?
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var currency: String { goalView.goal.currencyCode }

    private var positiveEarmarkAccounts: [SavingsGoalAccountEarmark] {
        goalView.accountEarmarks.filter { $0.netAllocatedMinor > 0 }
    }

    private var releaseTotalMinor: Int64 {
        positiveEarmarkAccounts.reduce(Int64(0)) { $0 + $1.netAllocatedMinor }
    }

    private var canConfirm: Bool {
        selectedStatus != nil && disposition != nil && !isSaving
    }

    private var confirmTitle: String {
        guard let selectedStatus else { return "请选择结束状态与分配处置" }
        switch selectedStatus {
        case .completed: return "确认完成目标"
        case .archived: return "确认归档目标"
        case .cancelled: return "确认取消目标"
        case .active: return "确认关闭目标"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        InsightsBanner(style: .error, message: errorMessage, identifier: "savingsClose.error")
                    }
                }

                Section {
                    HStack {
                        Text("目标")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(goalView.goal.name)
                            .fontWeight(.semibold)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("目标金额")
                            .foregroundStyle(.secondary)
                        Spacer()
                        InsightsAmountText(minor: goalView.targetMinor, currencyCode: currency, font: .body.weight(.medium))
                    }
                    HStack {
                        Text("净已分配")
                            .foregroundStyle(.secondary)
                        Spacer()
                        InsightsAmountText(minor: goalView.netAllocatedMinor, currencyCode: currency, signed: true, font: .body.weight(.semibold))
                    }
                    if positiveEarmarkAccounts.isEmpty {
                        Text("当前没有正的按账户净分配；无论保留还是释放，都不会生成新的释放记录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(positiveEarmarkAccounts, id: \.accountID) { earmark in
                            HStack {
                                Text(earmark.accountName ?? SavingsDisplay.accountName(earmark.accountID, accounts: store.accounts))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                InsightsAmountText(minor: earmark.netAllocatedMinor, currencyCode: currency, font: .footnote.weight(.medium))
                            }
                        }
                    }
                } header: {
                    Text("即将结束的目标")
                } footer: {
                    Text("关闭后不可重新开启。完成、归档、取消均不会改变账户真实余额或收支；只有你明确选择的处置会改变 earmark 记录。")
                }

                Section {
                    statusOption(.completed, title: "完成目标", description: "目标达成或提前完成；历史分配记录保留。")
                    statusOption(.archived, title: "归档目标", description: "结束跟踪并保留历史；适用于暂时不再关注的目标。")
                    statusOption(.cancelled, title: "取消目标", description: "放弃该目标；历史分配记录仍保留。")
                } header: {
                    Text("第一步：选择结束状态（必选）")
                }

                Section {
                    dispositionOption(.retain, title: "保留分配", description: "不新增任何分配记录；已有 earmark 原样保留，目标关闭后仍占用账户可分配额度（可在关闭后逐笔“释放资金”）。不为零的 earmark：\(positiveEarmarkAccounts.isEmpty ? "无" : "\(positiveEarmarkAccounts.count) 个账户")。")
                    dispositionOption(.release, title: "释放分配", description: "为每个有正净分配的账户生成负额释放记录，将目标净 earmark 归零；不改变账户真实余额与收支。合计释放金额见下。")
                    if disposition == .release {
                        HStack {
                            Text("将释放合计")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            InsightsAmountText(minor: releaseTotalMinor, currencyCode: currency, font: .body.weight(.semibold), color: .orange)
                        }
                        if !positiveEarmarkAccounts.isEmpty {
                            Text("释放账户：\(positiveEarmarkAccounts.map { $0.accountName ?? SavingsDisplay.accountName($0.accountID, accounts: store.accounts) }.joined(separator: "、"))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } header: {
                    Text("第二步：选择分配处置（必选；不默认保留或释放）")
                } footer: {
                    Text("必须明确选择“保留分配”或“释放分配”后才能关闭目标；系统不会替你默认。选择保留后，已保留金额仍计入账户 earmark；选择释放将写入负额分配记录。")
                }

                Section {
                    Button {
                        Task { await confirm() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSaving {
                                ProgressView()
                            } else {
                                Text(confirmTitle)
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canConfirm)
                    .accessibilityIdentifier("savings.closeConfirm")
                    if !canConfirm && !isSaving {
                        Text("请先选择结束状态，并明确选择保留分配或释放分配。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("savings.closeHint")
                    }
                }
            }
            .navigationTitle("结束储蓄目标")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("savingsClose.cancel")
                }
            }
        }
        .accessibilityIdentifier("savings.closeSheet")
    }

    private func statusOption(_ status: SavingsGoalStatus, title: String, description: String) -> some View {
        let isSelected = selectedStatus == status
        return Button {
            selectedStatus = status
            errorMessage = nil
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(description)\(isSelected ? "，已选择" : "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("savingsClose.status.\(status.rawValue)")
    }

    private func dispositionOption(_ option: SavingsDisposition, title: String, description: String) -> some View {
        let isSelected = disposition == option
        return Button {
            disposition = option
            errorMessage = nil
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(description)\(isSelected ? "，已选择" : "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("savingsClose.disposition.\(option.rawValue)")
    }

    @MainActor
    private func confirm() async {
        guard !isSaving else { return }
        guard let status = selectedStatus else {
            errorMessage = "请先选择结束状态：完成、归档或取消。"
            return
        }
        guard let chosenDisposition = disposition else {
            errorMessage = "请明确选择“保留分配”或“释放分配”，系统不会默认处置。"
            return
        }
        errorMessage = nil
        isSaving = true
        do {
            _ = try await store.closeSavingsGoal(id: goalView.goal.id, to: status, disposition: chosenDisposition)
            isSaving = false
            onClosed()
            dismiss()
        } catch {
            isSaving = false
            errorMessage = "关闭失败：\(error.localizedDescription)。已保留你的选择与输入，可修正后重试或取消。"
        }
    }
}
