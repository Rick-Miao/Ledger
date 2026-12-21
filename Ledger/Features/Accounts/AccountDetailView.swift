import Charts
import SwiftUI
import UIKit
import LedgerCore

/// 账户详情（被 AccountsView 的 NavigationLink push；不自带 NavigationStack）。
///
/// - 当前余额 / 初始余额 / 开户日 / 信用额度使用与可用（未配置额度不伪造）。
/// - 余额趋势：Swift Charts + `BalanceEngine` 从事实派生；金额隐藏时完全不渲染图表与坐标轴。
/// - 账户端流水：点击通过 `AppRouter.openTransactionDetail` 跳转。
/// - 记账 / 转账 / 校准 / 编辑 / 隐藏 / 归档（非零余额确认）/ 恢复 / 删除（展示影响，违规引导归档）。
/// - 系统分账账户只读：不提供编辑、隐藏、归档、删除与记账入口。
struct AccountDetailView: View {
    let accountID: UUID

    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var showEditor = false
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var showArchiveConfirm = false
    @State private var showDeleteConfirm = false
    @State private var showDeleteBlocked = false
    @State private var blockedDeleteMessage = ""
    @State private var isRevealing = false

    // MARK: - Derived state

    private var account: Account? {
        store.accounts.first { $0.id == accountID }
    }

    private var balance: Int64 {
        guard let account else { return 0 }
        return store.currentBalance(for: account.id)
    }

    private var accountTransactions: [TransactionAggregate] {
        guard let account else { return [] }
        return AccountUISupport.transactions(for: account, store: store)
    }

    private var trendPoints: [AccountBalancePoint] {
        guard let account else { return [] }
        return AccountTrendBuilder.points(for: account, store: store, days: 30)
    }

    private var archiveConfirmMessage: String {
        let hasNonZero = balance != 0
        if hasNonZero {
            return "该账户当前余额不为零。归档后历史与余额仍保留并计入净资产，但不能再用于普通新交易；之后可随时恢复。"
        }
        return "归档后历史与余额仍保留并计入净资产，但不能再用于普通新交易；之后可随时恢复。"
    }

    private var deleteConfirmMessage: String {
        guard let account else { return "" }
        let impact = store.accountDeletionImpact(id: account.id)
        return "将删除账户“\(account.name)”。\(impact.summary)。删除后不可恢复。"
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let account {
                content(for: account)
            } else {
                LedgerEmptyState(
                    systemImage: "questionmark.folder",
                    title: "账户不存在",
                    message: "该账户可能已被删除。"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
            }
        }
        .navigationTitle(account?.name ?? "账户详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let account, !account.isSystem {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { showEditor = true }
                        .accessibilityIdentifier("accountDetail.edit")
                }
            }
        }
        .sheet(isPresented: $showEditor) {
            if let account {
                AccountEditorSheet(accountID: account.id)
            }
        }
        .confirmationDialog("归档账户？", isPresented: $showArchiveConfirm, titleVisibility: .visible) {
            Button("归档账户", role: .destructive) {
                if let account {
                    performArchive(account, confirmNonZero: store.currentBalance(for: account.id) != 0)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(archiveConfirmMessage)
        }
        .confirmationDialog("删除账户？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除账户", role: .destructive) {
                if let account { performDelete(account) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(deleteConfirmMessage)
        }
        .alert("无法删除账户", isPresented: $showDeleteBlocked) {
            if let account, !account.isArchived {
                Button("归档账户") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        showArchiveConfirm = true
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(blockedDeleteMessage)
        }
    }

    // MARK: - Content

    private func content(for account: Account) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let loadError = store.loadError {
                    LedgerErrorBanner(
                        message: loadError,
                        onRetry: { Task { await store.refresh() } },
                        onDismiss: { store.clearLoadError() }
                    )
                }
                if let errorMessage {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("accountDetail.error")
                }
                if account.isSystem {
                    systemNotice
                }
                heroCard(account)
                if account.isSystem == false, hasCreditConfiguration(account) || isCreditCardAccount(account) {
                    creditCard(account)
                }
                quickActions(account)
                trendCard(account)
                transactionsCard(account)
                infoCard(account)
                if !account.isSystem {
                    managementCard(account)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .refreshable { await store.refresh() }
    }

    private var systemNotice: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(.indigo)
                .accessibilityHidden(true)
            Text("系统分账往来账户由个人分账自动创建与管理，不能编辑、隐藏、归档或删除；其余额计入同币种净资产。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func hasCreditConfiguration(_ account: Account) -> Bool {
        account.creditLimitMinor != nil
            || account.statementDay != nil
            || account.repaymentDay != nil
    }

    private func isCreditCardAccount(_ account: Account) -> Bool {
        AccountUISupport.accountType(for: account, store: store)?.isCreditCard == true
    }

    // MARK: - Hero

    private func heroCard(_ account: Account) -> some View {
        let current = balance
        let negative = current < 0
        let amountMinor = negative ? AccountUISupport.magnitude(current) : current
        let typeName = AccountUISupport.typeName(for: account, store: store)
        let groupName = AccountUISupport.groupName(for: account, store: store)
        return LedgerCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    LedgerIconBadge(systemName: account.icon, colorHex: account.colorHex, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.name)
                            .font(.headline)
                            .lineLimit(2)
                        Text(groupName.map { "\(typeName) · \($0)" } ?? typeName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 4) {
                        if account.isSystem { LedgerBadge("系统管理", tint: .indigo) }
                        if account.isArchived { LedgerBadge("已归档", tint: .orange) }
                        if account.isHidden { LedgerBadge("已隐藏", tint: .secondary) }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text(negative ? "当前欠款" : "当前余额")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    AmountText(
                        minor: amountMinor,
                        currencyCode: account.currencyCode,
                        font: .system(.largeTitle, design: .rounded).weight(.bold),
                        accessibilityPrefix: negative ? "当前欠款" : "当前余额"
                    )
                    .accessibilityIdentifier("accountDetail.balance")
                    if negative {
                        HStack(spacing: 4) {
                            Text("账面余额（带符号）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            AmountText(
                                minor: current,
                                currencyCode: account.currencyCode,
                                showSign: true,
                                font: .caption,
                                accessibilityPrefix: "账面余额"
                            )
                        }
                    }
                }

                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("初始余额")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            minor: account.initialBalanceMinor,
                            currencyCode: account.currencyCode,
                            showSign: true,
                            font: .subheadline,
                            weight: .semibold,
                            accessibilityPrefix: "初始余额"
                        )
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("开户日")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(LedgerDateText.fullDate(account.openingDate, timeZoneID: store.calendar.timeZoneID))
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Credit card

    private func creditCard(_ account: Account) -> some View {
        let credit = AccountUISupport.creditSummary(for: account, balance: balance)
        return LedgerCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Label("信用卡与额度", systemImage: "creditcard.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    if let credit, credit.isOverLimit {
                        LedgerBadge("已超额度", tint: .red)
                    }
                }

                if let credit {
                    VStack(spacing: 8) {
                        detailAmountRow(title: "信用额度", minor: credit.limitMinor, currencyCode: account.currencyCode, prefix: "信用额度")
                        detailAmountRow(title: "已用额度", minor: credit.usedMinor, currencyCode: account.currencyCode, prefix: "已用额度")
                        detailAmountRow(title: "可用额度", minor: credit.availableMinor, currencyCode: account.currencyCode, prefix: "可用额度")
                    }
                    LedgerProgressBar(
                        fraction: credit.limitMinor > 0 ? Double(credit.usedMinor) / Double(credit.limitMinor) : 0,
                        tint: credit.isOverLimit ? .red : .accentColor,
                        overage: credit.isOverLimit
                    )
                    if credit.isOverLimit {
                        Text("当前欠款已超过信用额度。")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if balance > 0 {
                        Text("当前为贷方余额（溢缴款），已用额度按 0 计。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("已用额度按当前欠款计算；可用额度 = 信用额度 − 已用额度（不低于 0）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("未配置信用额度")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("可在编辑账户中选择性地设置信用额度；未设置时不会显示或推算额度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if account.statementDay != nil || account.repaymentDay != nil {
                    Divider()
                    if let day = account.statementDay {
                        infoRow("账单日", value: "每月 \(day) 日")
                    }
                    if let day = account.repaymentDay {
                        infoRow("还款日", value: "每月 \(day) 日")
                    }
                    Text("账单日与还款日仅用于提示展示，不自动推算银行结算规则。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Quick actions

    @ViewBuilder
    private func quickActions(_ account: Account) -> some View {
        if account.isSystem {
            EmptyView()
        } else if account.isArchived {
            LedgerCard {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "archivebox.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("账户已归档")
                            .font(.subheadline.weight(.semibold))
                        Text("恢复后才能继续记账、转账与余额校准。历史与余额仍保留。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("恢复") { restoreAccount(account) }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                        .accessibilityIdentifier("accountDetail.restore")
                }
            }
        } else {
            LedgerCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("快捷操作")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    actionRow(
                        title: "记一笔",
                        detail: "新增收入、支出或个人分账",
                        systemImage: "plus.circle.fill",
                        identifier: "accountDetail.add"
                    ) {
                        router.openQuickAdd(accountID: account.id)
                    }
                    actionRow(
                        title: "转账",
                        detail: "在此账户与其他账户之间转账",
                        systemImage: "arrow.left.arrow.right",
                        identifier: "accountDetail.transfer"
                    ) {
                        router.openQuickAdd(kind: .transfer, accountID: account.id)
                    }
                    actionRow(
                        title: "余额校准",
                        detail: "按实际余额校准账面差额，不计收支",
                        systemImage: "slider.horizontal.3",
                        identifier: "accountDetail.adjust"
                    ) {
                        router.openQuickAdd(kind: .adjustment, accountID: account.id)
                    }
                    if account.isHidden {
                        Text("该账户已隐藏：仍可记账；隐藏只影响账户列表展示。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func actionRow(
        title: String,
        detail: String,
        systemImage: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Balance trend

    private func trendCard(_ account: Account) -> some View {
        let points = trendPoints
        return LedgerCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("余额趋势")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text("近 30 天 · 按报表时区")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if services.isAmountHidden {
                    LedgerPrivacyPlaceholder(
                        message: "余额趋势已隐藏",
                        detail: "显示金额后查看走势与坐标轴；隐藏时不渲染任何数值或轴标签。",
                        actionTitle: "显示金额",
                        actionIdentifier: "accountDetail.trendReveal"
                    ) {
                        revealAmounts()
                    }
                } else if points.count < 2 {
                    VStack(spacing: 6) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("开户时间较短，暂无足够的历史日期绘制趋势。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if let only = points.first {
                            AmountText(
                                minor: only.minor,
                                currencyCode: account.currencyCode,
                                showSign: true,
                                font: .title3,
                                weight: .semibold,
                                accessibilityPrefix: "当前余额"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else {
                    trendChart(account: account, points: points)
                    trendSummary(account: account, points: points)
                }
            }
        }
    }

    private func trendChart(account: Account, points: [AccountBalancePoint]) -> some View {
        let code = account.currencyCode
        let timeZoneID = store.calendar.timeZoneID
        return Chart(points) { point in
            AreaMark(
                x: .value("日期", point.date),
                y: .value("余额", Double(point.minor))
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            LineMark(
                x: .value("日期", point.date),
                y: .value("余额", Double(point.minor))
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(Color.accentColor)
            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                    .foregroundStyle(Color.primary.opacity(0.08))
                AxisTick()
                    .foregroundStyle(Color.primary.opacity(0.2))
                AxisValueLabel {
                    if let raw = value.as(Double.self) {
                        Text(axisAmountLabel(raw, currencyCode: code))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .minimumScaleFactor(0.6)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                    .foregroundStyle(Color.primary.opacity(0.05))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(LedgerDateText.shortNumeric(date, timeZoneID: timeZoneID))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(height: 200)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("余额趋势")
        .accessibilityValue(trendAccessibilitySummary(account: account, points: points))
        .accessibilityIdentifier("accountDetail.trendChart")
    }

    private func trendSummary(account: Account, points: [AccountBalancePoint]) -> some View {
        let minPoint = points.min { $0.minor < $1.minor }
        let maxPoint = points.max { $0.minor < $1.minor }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                trendFigure("期初", point: points.first, currencyCode: account.currencyCode)
                trendFigure("期末", point: points.last, currencyCode: account.currencyCode)
                Spacer(minLength: 0)
            }
            HStack(alignment: .top, spacing: 16) {
                trendFigure("最高", point: maxPoint, currencyCode: account.currencyCode)
                trendFigure("最低", point: minPoint, currencyCode: account.currencyCode)
                Spacer(minLength: 0)
            }
            Text("趋势由 BalanceEngine 从初始余额与有效交易资金变动派生（含转账与校准），不依赖收支公式。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func trendFigure(_ label: String, point: AccountBalancePoint?, currencyCode: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let point {
                AmountText(
                    minor: point.minor,
                    currencyCode: currencyCode,
                    showSign: true,
                    font: .subheadline,
                    weight: .semibold,
                    accessibilityPrefix: label
                )
            } else {
                Text("—")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func trendAccessibilitySummary(account: Account, points: [AccountBalancePoint]) -> String {
        guard let first = points.first, let last = points.last else { return "暂无趋势数据" }
        let minPoint = points.min { $0.minor < $1.minor } ?? first
        let maxPoint = points.max { $0.minor < $1.minor } ?? first
        return "近 30 天余额趋势，期初 \(CurrencyCatalog.accessibilityText(minor: first.minor, currencyCode: account.currencyCode, signed: true))，期末 \(CurrencyCatalog.accessibilityText(minor: last.minor, currencyCode: account.currencyCode, signed: true))，最高 \(CurrencyCatalog.accessibilityText(minor: maxPoint.minor, currencyCode: account.currencyCode, signed: true))，最低 \(CurrencyCatalog.accessibilityText(minor: minPoint.minor, currencyCode: account.currencyCode, signed: true))。"
    }

    /// 仅用于图表 Y 轴刻度标签的展示格式化；不是账务计算，不回写。
    private func axisAmountLabel(_ value: Double, currencyCode: String) -> String {
        let rounded = Int64(value.rounded())
        return CurrencyCatalog.format(minor: rounded, currencyCode: currencyCode, includeSymbol: false)
    }

    // MARK: - Transactions

    private func transactionsCard(_ account: Account) -> some View {
        let transactions = accountTransactions
        return LedgerCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("账户流水")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text("\(transactions.count) 笔有效交易")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if transactions.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("该账户还没有交易")
                            .font(.subheadline.weight(.semibold))
                        if account.isArchived {
                            Text("账户已归档，恢复后可继续记账。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if account.isSystem {
                            Text("发生个人分账或结算后，这里会出现往来流水。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("记一笔") {
                                router.openQuickAdd(accountID: account.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("accountDetail.emptyAdd")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(transactions.enumerated()), id: \.element.logicalID) { index, transaction in
                            Button {
                                router.openTransactionDetail(transaction.logicalID)
                            } label: {
                                AccountTransactionRow(
                                    transaction: transaction,
                                    account: account,
                                    subtitle: LedgerTransactionStyle.subtitle(for: transaction, store: store),
                                    accountSideMinor: AccountUISupport.accountSideAmount(for: transaction, accountID: account.id)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("accountDetail.transactionRow")
                            if index < transactions.count - 1 {
                                Divider().padding(.leading, 44)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Info

    private func infoCard(_ account: Account) -> some View {
        LedgerCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("账户信息")
                    .font(.subheadline.weight(.semibold))
                infoRow("账户类型", value: AccountUISupport.typeName(for: account, store: store))
                infoRow("分组", value: AccountUISupport.groupName(for: account, store: store) ?? "未分组")
                infoRow("币种", value: "\(CurrencyCatalog.displayCurrency(for: account.currencyCode).name)（\(account.currencyCode)）")
                infoRow("开户日", value: LedgerDateText.fullDate(account.openingDate, timeZoneID: store.calendar.timeZoneID))
                detailAmountRow(title: "初始余额", minor: account.initialBalanceMinor, currencyCode: account.currencyCode, prefix: "初始余额", showSign: true)
                Text("初始余额仅在账户没有交易时可修改；已有交易后请使用余额校准，系统不会改写既往交易。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Management

    private func managementCard(_ account: Account) -> some View {
        LedgerCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("账户管理")
                    .font(.subheadline.weight(.semibold))

                if isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在处理…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }

                Button {
                    toggleHidden(account)
                } label: {
                    managementLabel(
                        title: account.isHidden ? "取消隐藏" : "隐藏账户",
                        systemImage: account.isHidden ? "eye.fill" : "eye.slash.fill",
                        tint: .primary
                    )
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
                .accessibilityIdentifier("accountDetail.hideToggle")
                Text(account.isHidden
                    ? "该账户当前已隐藏：在账户页的“已隐藏账户”折叠区可重新显示。隐藏不影响净资产、统计与账单。"
                    : "隐藏只影响账户列表展示；不影响净资产、统计与账单。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                if account.isArchived {
                    Button {
                        restoreAccount(account)
                    } label: {
                        managementLabel(title: "恢复账户", systemImage: "arrow.uturn.backward.circle.fill", tint: .accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                    .accessibilityIdentifier("accountDetail.archiveToggle")
                    Text("恢复后可继续用于普通新交易。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        showArchiveConfirm = true
                    } label: {
                        managementLabel(title: "归档账户…", systemImage: "archivebox.fill", tint: .orange)
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                    .accessibilityIdentifier("accountDetail.archiveToggle")
                    Text("归档后保留历史与账面余额并计入净资产，但不能再用于普通新交易；非零余额会再次确认。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                Button {
                    requestDelete(account)
                } label: {
                    managementLabel(title: "删除账户…", systemImage: "trash.fill", tint: .red)
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
                .accessibilityIdentifier("accountDetail.delete")
                Text("仅在账户没有任何交易、模板、周期规则或储蓄分配引用时可删除；否则会展示影响并引导归档。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func managementLabel(title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .foregroundStyle(tint)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - Shared rows

    private func detailAmountRow(
        title: String,
        minor: Int64,
        currencyCode: String,
        prefix: String? = nil,
        showSign: Bool = false
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            AmountText(
                minor: minor,
                currencyCode: currencyCode,
                showSign: showSign,
                font: .subheadline,
                weight: .semibold,
                accessibilityPrefix: prefix ?? title
            )
        }
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Actions

    private func revealAmounts() {
        guard !isRevealing else { return }
        isRevealing = true
        Task { @MainActor in
            defer { isRevealing = false }
            let revealed = await services.revealAmounts()
            if !revealed {
                errorMessage = "未能验证身份，金额仍保持隐藏。请重试。"
            }
        }
    }

    private func toggleHidden(_ account: Account) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let targetHidden = !account.isHidden
        let id = account.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.setAccountHidden(id: id, hidden: targetHidden)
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

    private func performArchive(_ account: Account, confirmNonZero: Bool) {
        guard !isWorking else { return }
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

    private func requestDelete(_ account: Account) {
        let impact = store.accountDeletionImpact(id: account.id)
        if impact.hasReferences {
            let guidance = account.isArchived ? "该账户已归档，请保留归档状态以保存历史。" : "请改为归档以保留历史与余额。"
            blockedDeleteMessage = "账户“\(account.name)”仍被引用（\(impact.summary)），不能删除；\(guidance)"
            showDeleteBlocked = true
        } else {
            showDeleteConfirm = true
        }
    }

    private func performDelete(_ account: Account) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let id = account.id
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await store.deleteAccount(id: id)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Account transaction row

private struct AccountTransactionRow: View {
    let transaction: TransactionAggregate
    let account: Account
    let subtitle: String
    let accountSideMinor: Int64

    var body: some View {
        let tint = LedgerTransactionStyle.tint(for: transaction.kind)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: LedgerTransactionStyle.icon(for: transaction.kind))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.14), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(LedgerTransactionStyle.title(for: transaction))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 8)

            AmountText(
                minor: accountSideMinor,
                currencyCode: account.currencyCode,
                showSign: true,
                font: .subheadline,
                weight: .semibold,
                accessibilityPrefix: "账户变动"
            )
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

