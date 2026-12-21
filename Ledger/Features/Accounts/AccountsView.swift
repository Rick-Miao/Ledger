import SwiftUI
import UIKit
import LedgerCore

/// 账户 Tab 根视图（自带 NavigationStack）。
///
/// - 按自定义分组 sortOrder 展示账户（进行中分组 → 已归档分组 → 未分组），按账户 sortOrder 排列。
/// - 分组标题按币种分别展示资产 / 负债 / 净资产（含隐藏与归档账户，绝不跨币种合计）。
/// - 隐藏账户折叠在“已隐藏账户”中并可显式显示；归档账户折叠在“已归档账户”中并可恢复。
/// - 每行菜单支持编辑、隐藏、归档（非零余额确认）、删除（展示影响；有引用则引导归档）。
/// - 工具栏提供新增、管理分组、管理账户类型、调整排序。
/// - 系统分账账户集中在可折叠“系统管理账户”区，只读，不提供编辑/隐藏/归档/删除。
struct AccountsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services

    @State private var activeSheet: AccountsSheet?
    @State private var errorMessage: String?
    @State private var isWorking = false

    @State private var hiddenExpanded: Set<String> = []
    @State private var archivedExpanded: Set<String> = []
    @State private var systemExpanded = false

    @State private var archiveTarget: Account?
    @State private var deleteTarget: Account?
    @State private var blockedDeleteAccount: Account?
    @State private var blockedDeleteMessage = ""

    private var groupSections: [AccountGroupSection] {
        AccountUISupport.groupSections(store: store)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if !store.isReady {
                    if let loadError = store.loadError {
                        loadFailureView(loadError)
                    } else if store.isLoading {
                        LedgerLoadingView(text: "正在加载账户…")
                    } else {
                        LedgerEmptyState(
                            systemImage: "building.columns",
                            title: "账本尚未准备完成",
                            message: "请重新加载账本数据后再查看账户。",
                            actionTitle: "重新加载",
                            actionSystemImage: "arrow.clockwise",
                            actionIdentifier: "accounts.retry"
                        ) {
                            Task { await store.load() }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    accountsList
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("账户")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        activeSheet = .accountEditor(AccountEditorTarget(accountID: nil))
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建账户")
                    .accessibilityIdentifier("accounts.add")

                    Menu {
                        Button {
                            activeSheet = .groups
                        } label: {
                            Label("管理分组", systemImage: "folder")
                        }
                        Button {
                            activeSheet = .types
                        } label: {
                            Label("管理账户类型", systemImage: "square.grid.2x2")
                        }
                        Button {
                            activeSheet = .reorder
                        } label: {
                            Label("调整账户排序", systemImage: "arrow.up.arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("账户管理")
                    .accessibilityIdentifier("accounts.menu")
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .accountEditor(let target):
                    AccountEditorSheet(accountID: target.accountID)
                case .groups:
                    AccountGroupManagementView()
                case .types:
                    AccountTypeManagementView()
                case .reorder:
                    AccountReorderView()
                }
            }
            .confirmationDialog(
                "归档账户？",
                isPresented: Binding(
                    get: { archiveTarget != nil },
                    set: { if !$0 { archiveTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: archiveTarget
            ) { account in
                Button("归档账户", role: .destructive) {
                    archiveAccount(account)
                }
                Button("取消", role: .cancel) {}
            } message: { account in
                Text(archiveMessage(for: account))
            }
            .confirmationDialog(
                "删除账户？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { account in
                Button("删除账户", role: .destructive) {
                    deleteAccount(account)
                }
                Button("取消", role: .cancel) {}
            } message: { account in
                Text(deleteMessage(for: account))
            }
            .alert(
                "无法删除账户",
                isPresented: Binding(
                    get: { blockedDeleteAccount != nil },
                    set: { if !$0 { blockedDeleteAccount = nil } }
                ),
                presenting: blockedDeleteAccount
            ) { account in
                if !account.isArchived {
                    Button("归档账户") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            archiveTarget = account
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(blockedDeleteMessage)
            }
        }
    }

    // MARK: - List

    private var accountsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let loadError = store.loadError {
                    LedgerErrorBanner(
                        message: loadError,
                        onRetry: { Task { await store.refresh() } },
                        onDismiss: { store.clearLoadError() }
                    )
                }
                if let errorMessage {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("accounts.error")
                }

                if store.regularAccounts.isEmpty {
                    LedgerCard {
                        LedgerEmptyState(
                            systemImage: "building.columns",
                            title: "还没有账户",
                            message: "创建第一个账户（如现金、银行卡或信用卡），开始记录真实余额与收支。若此前跳过了建账，现在可以从这里开始。",
                            actionTitle: "创建账户",
                            actionIdentifier: "accounts.empty.add"
                        ) {
                            activeSheet = .accountEditor(AccountEditorTarget(accountID: nil))
                        }
                    }
                } else {
                    netWorthSummaryCard
                    ForEach(groupSections) { section in
                        groupSectionView(section)
                    }
                }

                if !store.systemAccounts.isEmpty {
                    systemSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .refreshable { await store.refresh() }
        .overlay(alignment: .top) {
            if isWorking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在处理…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule(style: .continuous))
                .padding(.top, 6)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func loadFailureView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LedgerErrorBanner(
                message: message,
                onRetry: { Task { await store.refresh() } },
                onDismiss: { store.clearLoadError() }
            )
            Text("加载失败时不会展示任何账户或金额；请重试。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(16)
    }

    // MARK: - Net worth summary (all accounts, incl. hidden/archived/system)

    private var netWorthSummaryCard: some View {
        let summaries = store.netWorthByCurrency()
        return LedgerCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("各币种净资产", systemImage: "chart.pie.fill")
                    .font(.subheadline.weight(.semibold))

                if summaries.isEmpty {
                    Text("暂无账户余额")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(summaries) { summary in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\(summary.currencyCode) 净资产")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 8)
                                    AmountText(
                                        minor: summary.netMinor,
                                        currencyCode: summary.currencyCode,
                                        showSign: true,
                                        font: .subheadline,
                                        weight: .semibold,
                                        accessibilityPrefix: "\(summary.currencyCode) 净资产"
                                    )
                                }
                                HStack(spacing: 4) {
                                    Text("资产")
                                        .font(.caption2)
                                    AmountText(
                                        minor: summary.assetMinor,
                                        currencyCode: summary.currencyCode,
                                        font: .caption2,
                                        accessibilityPrefix: "资产"
                                    )
                                    Text("·")
                                        .font(.caption2)
                                    Text("负债")
                                        .font(.caption2)
                                    AmountText(
                                        minor: summary.liabilityMinor,
                                        currencyCode: summary.currencyCode,
                                        font: .caption2,
                                        accessibilityPrefix: "负债"
                                    )
                                    Spacer(minLength: 0)
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Text("各币种独立统计、不折算；包含隐藏、归档及系统分账账户。隐藏只影响列表展示，不影响净资产、账单与统计。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Group section

    private func groupSectionView(_ section: AccountGroupSection) -> some View {
        let summaries = AccountUISupport.currencySummaries(for: section.accounts, store: store)
        let visible = section.accounts.filter { !$0.isHidden && !$0.isArchived }
        let hidden = section.accounts.filter { $0.isHidden && !$0.isArchived }
        let archived = section.accounts.filter { $0.isArchived }

        return VStack(alignment: .leading, spacing: 10) {
            groupHeader(section: section, summaries: summaries)

            if visible.isEmpty && hidden.isEmpty && archived.isEmpty {
                Text("本组暂无账户")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }

            ForEach(visible) { account in
                accountCard(account)
            }

            if !hidden.isEmpty {
                LedgerCard(padding: 12) {
                    DisclosureGroup(isExpanded: hiddenBinding(section.id)) {
                        VStack(spacing: 8) {
                            ForEach(hidden) { account in
                                hiddenAccountRow(account)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        disclosureLabel(
                            systemImage: "eye.slash",
                            title: "已隐藏账户",
                            count: hidden.count
                        )
                    }
                    .accessibilityIdentifier("accounts.hiddenDisclosure")
                }
            }

            if !archived.isEmpty {
                LedgerCard(padding: 12) {
                    DisclosureGroup(isExpanded: archivedBinding(section.id)) {
                        VStack(spacing: 8) {
                            ForEach(archived) { account in
                                archivedAccountRow(account)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        disclosureLabel(
                            systemImage: "archivebox",
                            title: "已归档账户",
                            count: archived.count
                        )
                    }
                    .accessibilityIdentifier("accounts.archivedDisclosure")
                }
            }
        }
    }

    private func groupHeader(section: AccountGroupSection, summaries: [CurrencyNetWorth]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(section.title)
                    .font(.headline)
                if section.isArchivedGroup {
                    LedgerBadge("已归档", tint: .orange)
                }
                Spacer(minLength: 8)
                Text("\(section.accounts.count) 个账户")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !summaries.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(summaries) { summary in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text("\(summary.currencyCode) 净资产")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                AmountText(
                                    minor: summary.netMinor,
                                    currencyCode: summary.currencyCode,
                                    showSign: true,
                                    font: .caption,
                                    weight: .semibold,
                                    accessibilityPrefix: "\(section.title) \(summary.currencyCode) 净资产"
                                )
                            }
                            HStack(spacing: 4) {
                                Text("资产")
                                    .font(.caption2)
                                AmountText(minor: summary.assetMinor, currencyCode: summary.currencyCode, font: .caption2, accessibilityPrefix: "组内资产")
                                Text("·")
                                    .font(.caption2)
                                Text("负债")
                                    .font(.caption2)
                                AmountText(minor: summary.liabilityMinor, currencyCode: summary.currencyCode, font: .caption2, accessibilityPrefix: "组内负债")
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func disclosureLabel(systemImage: String, title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text("\(count)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
    }

    // MARK: - Row cards

    private func accountCard(_ account: Account) -> some View {
        let balance = store.currentBalance(for: account.id)
        let subtitle = AccountUISupport.rowSubtitle(for: account, store: store)
        return LedgerCard(padding: 12) {
            HStack(spacing: 6) {
                NavigationLink {
                    AccountDetailView(accountID: account.id)
                } label: {
                    AccountRowContent(account: account, balance: balance, subtitle: subtitle)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("accounts.row")

                Menu {
                    Button {
                        activeSheet = .accountEditor(AccountEditorTarget(accountID: account.id))
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    Button {
                        toggleHidden(account)
                    } label: {
                        Label(account.isHidden ? "取消隐藏" : "隐藏", systemImage: account.isHidden ? "eye.fill" : "eye.slash.fill")
                    }
                    Button {
                        archiveTarget = account
                    } label: {
                        Label("归档…", systemImage: "archivebox.fill")
                    }
                    Button(role: .destructive) {
                        requestDelete(account)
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
                .disabled(isWorking)
                .accessibilityLabel("\(account.name) 的操作")
                .accessibilityIdentifier("accounts.row.menu")
            }
        }
    }

    private func hiddenAccountRow(_ account: Account) -> some View {
        let balance = store.currentBalance(for: account.id)
        let subtitle = AccountUISupport.rowSubtitle(for: account, store: store)
        return HStack(spacing: 8) {
            NavigationLink {
                AccountDetailView(accountID: account.id)
            } label: {
                AccountRowContent(account: account, balance: balance, subtitle: subtitle, compact: true)
            }
            .buttonStyle(.plain)

            Button("显示") {
                toggleHidden(account)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isWorking)
            .accessibilityLabel("显示账户 \(account.name)")
            .accessibilityIdentifier("accounts.row.show")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func archivedAccountRow(_ account: Account) -> some View {
        let balance = store.currentBalance(for: account.id)
        let subtitle = AccountUISupport.rowSubtitle(for: account, store: store)
        return HStack(spacing: 8) {
            NavigationLink {
                AccountDetailView(accountID: account.id)
            } label: {
                AccountRowContent(account: account, balance: balance, subtitle: subtitle, compact: true)
            }
            .buttonStyle(.plain)

            Button("恢复") {
                restoreAccount(account)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isWorking)
            .accessibilityLabel("恢复账户 \(account.name)")
            .accessibilityIdentifier("accounts.row.restore")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - System managed accounts

    private var systemSection: some View {
        let accounts = store.systemAccounts.sorted { lhs, rhs in
            if lhs.currencyCode != rhs.currencyCode { return lhs.currencyCode < rhs.currencyCode }
            return (lhs.systemKind?.rawValue ?? "") < (rhs.systemKind?.rawValue ?? "")
        }
        return LedgerCard(padding: 12) {
            DisclosureGroup(isExpanded: $systemExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("由个人分账自动创建与管理，不能编辑、隐藏、归档或删除；余额计入同币种净资产，不出现在普通转账的账户选择中。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(accounts) { account in
                        systemAccountRow(account)
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.2.circle.fill")
                        .foregroundStyle(.indigo)
                        .accessibilityHidden(true)
                    Text("系统管理账户")
                        .font(.subheadline.weight(.semibold))
                    Text("\(accounts.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text("只读")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("accounts.systemDisclosure")
        }
    }

    private func systemAccountRow(_ account: Account) -> some View {
        let balance = store.currentBalance(for: account.id)
        let subtitle = AccountUISupport.rowSubtitle(for: account, store: store)
        return NavigationLink {
            AccountDetailView(accountID: account.id)
        } label: {
            AccountRowContent(account: account, balance: balance, subtitle: subtitle, compact: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accounts.systemRow")
    }

    // MARK: - Expansion bindings

    private func hiddenBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { hiddenExpanded.contains(key) },
            set: { isExpanded in
                if isExpanded { hiddenExpanded.insert(key) } else { hiddenExpanded.remove(key) }
            }
        )
    }

    private func archivedBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { archivedExpanded.contains(key) },
            set: { isExpanded in
                if isExpanded { archivedExpanded.insert(key) } else { archivedExpanded.remove(key) }
            }
        )
    }

    // MARK: - Messages

    private func archiveMessage(for account: Account) -> String {
        if store.currentBalance(for: account.id) != 0 {
            return "该账户当前余额不为零。归档后历史与余额仍保留并计入净资产，但不能再用于普通新交易；之后可随时恢复。"
        }
        return "归档后历史与余额仍保留并计入净资产，但不能再用于普通新交易；之后可随时恢复。"
    }

    private func deleteMessage(for account: Account) -> String {
        let impact = store.accountDeletionImpact(id: account.id)
        return "将删除账户“\(account.name)”。\(impact.summary)。删除后不可恢复。"
    }

    // MARK: - Actions

    private func toggleHidden(_ account: Account) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = account.id
        let targetHidden = !account.isHidden
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setAccountHidden(id: id, hidden: targetHidden)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func archiveAccount(_ account: Account) {
        guard !isWorking else { return }
        let confirmNonZero = store.currentBalance(for: account.id) != 0
        isWorking = true
        errorMessage = nil
        let id = account.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setAccountArchived(id: id, archived: true, confirmNonZero: confirmNonZero)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func restoreAccount(_ account: Account) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = account.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setAccountArchived(id: id, archived: false)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func requestDelete(_ account: Account) {
        let impact = store.accountDeletionImpact(id: account.id)
        if impact.hasReferences {
            let guidance = account.isArchived ? "该账户已归档，请保留归档状态以保存历史。" : "请改为归档以保留历史与余额。"
            blockedDeleteMessage = "账户“\(account.name)”仍被引用（\(impact.summary)），不能删除；\(guidance)"
            blockedDeleteAccount = account
        } else {
            deleteTarget = account
        }
    }

    private func deleteAccount(_ account: Account) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = account.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteAccount(id: id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Account row content

private struct AccountRowContent: View {
    let account: Account
    let balance: Int64
    let subtitle: String
    var compact: Bool = false

    var body: some View {
        let negative = balance < 0
        let amountMinor = negative ? AccountUISupport.magnitude(balance) : balance
        HStack(spacing: 10) {
            LedgerIconBadge(systemName: account.icon, colorHex: account.colorHex, size: compact ? 34 : 40)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(account.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if account.isHidden {
                        LedgerBadge("已隐藏")
                    }
                    if account.isArchived {
                        LedgerBadge("已归档", tint: .orange)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                AmountText(
                    minor: amountMinor,
                    currencyCode: account.currencyCode,
                    font: .subheadline,
                    weight: .semibold,
                    accessibilityPrefix: negative ? "当前欠款" : "当前余额"
                )
                Text(negative ? "欠款" : account.currencyCode)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Sheets

private enum AccountsSheet: Identifiable {
    case accountEditor(AccountEditorTarget)
    case groups
    case types
    case reorder

    var id: String {
        switch self {
        case .accountEditor(let target): return "editor-\(target.id.uuidString)"
        case .groups: return "groups"
        case .types: return "types"
        case .reorder: return "reorder"
        }
    }
}
