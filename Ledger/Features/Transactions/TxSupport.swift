import SwiftUI
import LedgerCore

// MARK: - Formatting

/// 账单/交易功能内的纯展示格式化工具。所有金额输出都必须经 `hidden` 判断，绝不绕过隐私遮罩。
enum TxFormat {
    static func money(
        _ minor: Int64,
        _ currencyCode: String,
        hidden: Bool,
        showSign: Bool = false,
        includeCode: Bool = false
    ) -> String {
        if hidden {
            return includeCode ? "•••• \(currencyCode)" : "••••"
        }
        return CurrencyCatalog.format(minor: minor, currencyCode: currencyCode, showSign: showSign, includeCode: includeCode)
    }

    static func decimal(_ minor: Int64, _ currencyCode: String) -> String {
        CurrencyCatalog.decimalString(minor: minor, currencyCode: currencyCode)
    }

    /// 金额遮罩开启时，对来自账本校验/完整性审计的错误文案做兜底脱敏：
    /// 若错误中带有金额数字（如“分类剩余可退 30.00，本次填写 50.00”），把数字替换为圆点，避免借错误文案泄露金额。
    static func privacySafe(_ message: String, hidden: Bool) -> String {
        guard hidden, !message.isEmpty else { return message }
        var result = message
        for pattern in ["[¥￥$€£]\\s*-?[0-9][0-9,.]*", "-?[0-9][0-9,.]*"] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "••••")
            }
        }
        return result
    }

    static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func dateTime(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%d年%d月%d日 %02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0
        )
    }

    static func date(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    static func shortDate(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    static func time(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func weekday(_ date: Date, calendar: ReportingCalendar) -> String {
        let symbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let index = max(0, min(6, calendar.calendar.component(.weekday, from: date) - 1))
        return symbols[index]
    }

    static func monthTitle(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月"
    }

    static func monthDayTitle(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    /// 日分组标题：今天/昨天优先，其它显示月日 + 星期。
    static func dayHeading(_ day: Date, calendar: ReportingCalendar, now: Date) -> String {
        let today = calendar.startOfDay(now)
        let target = calendar.startOfDay(day)
        if target == today { return "今天 · \(shortDate(day, calendar: calendar)) \(weekday(day, calendar: calendar))" }
        if let yesterday = calendar.calendar.date(byAdding: .day, value: -1, to: today), target == yesterday {
            return "昨天 · \(shortDate(day, calendar: calendar)) \(weekday(day, calendar: calendar))"
        }
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: day)
        return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日 \(weekday(day, calendar: calendar))"
    }

    /// 按指定固定时区展示时间（周期规则的锚点 / 下次日期 / occurrence 计划时间）。
    static func dateTime(_ date: Date, timeZoneID: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 0)!
        cal.locale = Locale(identifier: "zh_CN")
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%d年%d月%d日 %02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0
        )
    }

    static func frequencyDescription(_ rule: RecurringRule) -> String {
        "每 \(rule.interval) \(rule.frequency.title)"
    }

    static func timeZoneTitle(_ id: String) -> String {
        if let tz = TimeZone(identifier: id) {
            return "\(id)（UTC\(timeZoneOffset(tz))）"
        }
        return id
    }

    static func timeZoneOffset(_ tz: TimeZone) -> String {
        let seconds = tz.secondsFromGMT()
        let sign = seconds >= 0 ? "+" : "-"
        let absolute = abs(seconds)
        let hours = absolute / 3600
        let minutes = (absolute % 3600) / 60
        return String(format: "%@%02d:%02d", sign, hours, minutes)
    }
}

// MARK: - Privacy-aware amount view

/// 全功能统一金额文本：`services.isAmountHidden` 为真时只显示圆点，不泄露任何数字。
struct TxAmountText: View {
    @Environment(AppServices.self) private var services

    let minor: Int64
    let currencyCode: String
    var showSign: Bool = false
    var includeCode: Bool = false
    var font: Font = .body
    var weight: Font.Weight = .regular
    var color: Color = .primary

    var body: some View {
        let hidden = services.isAmountHidden
        Text(TxFormat.money(minor, currencyCode, hidden: hidden, showSign: showSign, includeCode: includeCode))
            .font(font)
            .fontWeight(weight)
            .foregroundStyle(color)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityLabel(
                hidden
                    ? "金额已隐藏"
                    : CurrencyCatalog.accessibilityText(minor: minor, currencyCode: currencyCode, signed: showSign)
            )
    }
}

// MARK: - Shared small components

struct TxEmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 42, weight: .regular))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

struct TxErrorBanner: View {
    @Environment(AppServices.self) private var services

    let message: String
    var retryTitle: String? = nil
    var retry: (() -> Void)? = nil

    var body: some View {
        let display = TxFormat.privacySafe(message, hidden: services.isAmountHidden)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(display)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let retryTitle, let retry {
                    Button(retryTitle, action: retry)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("错误：\(display)")
    }
}

struct TxInfoBanner: View {
    let message: String
    var systemImage: String = "info.circle.fill"
    var tint: Color = .accentColor

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct TxTagChip: View {
    let text: String
    var tint: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
    }
}

struct TxDetailRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
    }
}

struct TxSectionCard<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 表单内 NavigationLink 的“标题 + 当前值”样式（不自行绘制箭头，交给系统 disclosure）。
struct TxFormValueRow: View {
    let title: String
    var value: String? = nil
    var placeholder: String = "请选择"
    var isError: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            Text(text.isEmpty ? placeholder : text)
                .foregroundStyle(isError ? Color.red : (text.isEmpty ? Color.secondary : Color.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct TxInlineFieldError: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Color helper

enum TxColor {
    static func from(hex: String) -> Color {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return .accentColor }
        let r = Double((rgb & 0xFF0000) >> 16) / 255
        let g = Double((rgb & 0x00FF00) >> 8) / 255
        let b = Double(rgb & 0x0000FF) / 255
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - Transaction presentation (pure display helpers)

struct TxAmountLine: Identifiable, Equatable {
    var id: String
    var minor: Int64
    var currencyCode: String
    var label: String?
}

@MainActor
enum TxPresentation {
    static func kindSymbol(_ kind: TransactionKind) -> String {
        switch kind {
        case .expense: return "arrow.up.right.circle.fill"
        case .income: return "arrow.down.left.circle.fill"
        case .transfer: return "arrow.left.arrow.right.circle.fill"
        case .adjustment: return "scalemass.fill"
        case .refund: return "arrow.uturn.backward.circle.fill"
        case .sharedExpense: return "person.2.circle.fill"
        case .sharedSettlement: return "checkmark.circle.fill"
        }
    }

    static func kindTint(_ kind: TransactionKind) -> Color {
        switch kind {
        case .expense: return .orange
        case .income: return .green
        case .transfer: return .blue
        case .adjustment: return .purple
        case .refund: return .teal
        case .sharedExpense: return .indigo
        case .sharedSettlement: return .mint
        }
    }

    static func account(_ id: UUID?, store: LedgerStore) -> Account? {
        guard let id else { return nil }
        return store.projection.accountsByID[id]
    }

    static func accountName(_ id: UUID?, store: LedgerStore) -> String {
        guard let id else { return "未指定账户" }
        return store.projection.accountsByID[id]?.name ?? "已不存在的账户"
    }

    static func counterpartyName(_ id: UUID?, store: LedgerStore) -> String {
        guard let id else { return "未指定" }
        return store.projection.counterpartiesByID[id]?.name ?? "已不存在的交易对象"
    }

    static func categoryPath(_ id: UUID, store: LedgerStore) -> String {
        guard let category = store.projection.categoriesByID[id] else { return "已不存在的分类" }
        if let parentID = category.parentID, let parent = store.projection.categoriesByID[parentID] {
            return "\(parent.name) / \(category.name)"
        }
        return category.name
    }

    static func allocationCategories(_ tx: TransactionAggregate, store: LedgerStore) -> [String] {
        var seen = Set<UUID>()
        var names: [String] = []
        for allocation in tx.allocations where seen.insert(allocation.categoryID).inserted {
            names.append(categoryPath(allocation.categoryID, store: store))
        }
        return names
    }

    static func tagNames(_ tx: TransactionAggregate, store: LedgerStore) -> [String] {
        tx.tagIDs.compactMap { store.projection.tagsByID[$0]?.name }
    }

    static func title(_ tx: TransactionAggregate, store: LedgerStore) -> String {
        if let note = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            return note
        }
        if let cp = tx.counterpartyID, let name = store.projection.counterpartiesByID[cp]?.name, !name.isEmpty {
            return name
        }
        if tx.kind == .transfer { return "转账" }
        if tx.kind == .adjustment { return "余额校准" }
        if tx.kind == .sharedSettlement { return "分账结算" }
        if let first = tx.allocations.first, let category = store.projection.categoriesByID[first.categoryID] {
            return category.name
        }
        if let shared = tx.sharedExpenseDetails {
            switch shared.payerKind {
            case .iPaid: return "我先付 · 个人分账"
            case .otherPaid: return "别人先付 · 个人分账"
            }
        }
        if tx.kind == .refund {
            return tx.refundDetails?.originalKind == .income ? "收入冲回" : "支出退款"
        }
        return tx.kind.title
    }

    /// 列表副标题（不含金额；金额由独立的 `TxAmountText` 展示）。
    static func subtitle(_ tx: TransactionAggregate, store: LedgerStore) -> String {
        var parts: [String] = []
        switch tx.kind {
        case .expense, .income:
            let categories = allocationCategories(tx, store: store)
            if !categories.isEmpty { parts.append(categories.joined(separator: "、")) }
            if let account = account(tx.postings.first(where: { $0.role == .account })?.accountID, store: store) {
                parts.append(account.name)
            }
        case .transfer:
            if let details = tx.transferDetails {
                parts.append("\(accountName(details.sourceAccountID, store: store)) → \(accountName(details.targetAccountID, store: store))")
                if details.fee != nil { parts.append("含手续费") }
            }
        case .adjustment:
            if let details = tx.adjustmentDetails {
                parts.append(accountName(details.accountID, store: store))
            }
        case .refund:
            if let details = tx.refundDetails {
                let prefix = details.originalKind == .income ? "冲回" : "退款"
                let names = details.lines.compactMap { store.projection.categoriesByID[$0.categoryID]?.name }
                parts.append(names.isEmpty ? prefix : "\(prefix) · \(names.joined(separator: "、"))")
            }
            if let accountID = tx.postings.first(where: { $0.role == .account })?.accountID {
                parts.append(accountName(accountID, store: store))
            }
        case .sharedExpense:
            if let shared = tx.sharedExpenseDetails {
                switch shared.payerKind {
                case .iPaid:
                    parts.append("我先付")
                    if let accountID = shared.payerAccountID { parts.append(accountName(accountID, store: store)) }
                case .otherPaid:
                    parts.append("\(counterpartyName(shared.payerCounterpartyID, store: store)) 垫付")
                }
            }
        case .sharedSettlement:
            if let details = tx.settlementDetails {
                parts.append(details.direction == .receive ? "收款" : "还款")
                parts.append(counterpartyName(details.counterpartyID, store: store))
                if let accountID = tx.postings.first(where: { $0.role == .account })?.accountID {
                    parts.append(accountName(accountID, store: store))
                }
            }
        }
        if let cp = tx.counterpartyID, !parts.contains(where: { $0.contains(store.projection.counterpartiesByID[cp]?.name ?? "\u{0}") }) {
            if let name = store.projection.counterpartiesByID[cp]?.name {
                parts.insert(name, at: 0)
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func currencyTotals(_ allocations: [Allocation], direction: CategoryDirection?) -> [(code: String, total: Int64)] {
        var order: [String] = []
        var totals: [String: Int64] = [:]
        for allocation in allocations {
            if let direction, allocation.direction != direction { continue }
            if totals[allocation.currencyCode] == nil { order.append(allocation.currencyCode) }
            totals[allocation.currencyCode] = (totals[allocation.currencyCode] ?? 0) &+ allocation.signedAmountMinor
        }
        return order.map { ($0, totals[$0] ?? 0) }
    }

    /// 列表右侧展示的主金额行（带符号，支出为负、收入为正；转账两端币种分别列出）。
    static func amountLines(_ tx: TransactionAggregate, store: LedgerStore) -> [TxAmountLine] {
        switch tx.kind {
        case .expense:
            let totals = currencyTotals(tx.allocations, direction: .expense)
            if !totals.isEmpty {
                return totals.enumerated().map { index, item in
                    TxAmountLine(id: "expense-\(index)-\(item.code)", minor: -item.total, currencyCode: item.code, label: nil)
                }
            }
            return fallbackPostingLines(tx, store: store, role: .account)
        case .income:
            let totals = currencyTotals(tx.allocations, direction: .income)
            if !totals.isEmpty {
                return totals.enumerated().map { index, item in
                    TxAmountLine(id: "income-\(index)-\(item.code)", minor: item.total, currencyCode: item.code, label: nil)
                }
            }
            return fallbackPostingLines(tx, store: store, role: .account)
        case .refund:
            let totals = currencyTotals(tx.allocations, direction: nil)
            let isExpenseRefund = tx.refundDetails?.originalKind != .income
            if !totals.isEmpty {
                return totals.enumerated().map { index, item in
                    TxAmountLine(
                        id: "refund-\(index)-\(item.code)",
                        minor: isExpenseRefund ? -item.total : item.total,
                        currencyCode: item.code,
                        label: nil
                    )
                }
            }
            let lines = fallbackPostingLines(tx, store: store, role: .account)
            return lines.enumerated().map { index, line in
                TxAmountLine(id: "refund-posting-\(index)", minor: line.minor, currencyCode: line.currencyCode, label: nil)
            }
        case .transfer:
            guard let details = tx.transferDetails else {
                return fallbackPostingLines(tx, store: store, role: .account)
            }
            var lines: [TxAmountLine] = [
                TxAmountLine(id: "transfer-source", minor: -details.sourceAmountMinor, currencyCode: details.sourceCurrencyCode, label: "转出"),
                TxAmountLine(id: "transfer-target", minor: details.targetAmountMinor, currencyCode: details.targetCurrencyCode, label: "转入")
            ]
            if let fee = details.fee {
                lines.append(TxAmountLine(id: "transfer-fee", minor: -fee.amountMinor, currencyCode: fee.currencyCode, label: "手续费"))
            }
            return lines
        case .adjustment:
            if let details = tx.adjustmentDetails {
                let code = tx.postings.first?.currencyCode ?? account(details.accountID, store: store)?.currencyCode ?? store.settings.defaultCurrencyCode
                return [TxAmountLine(id: "adjustment", minor: details.differenceMinor, currencyCode: code, label: "差额")]
            }
            return fallbackPostingLines(tx, store: store, role: .account)
        case .sharedExpense:
            guard let shared = tx.sharedExpenseDetails else {
                return fallbackPostingLines(tx, store: store, role: .account)
            }
            let amount = shared.payerKind == .iPaid ? -shared.totalMinor : -shared.ownMinor
            return [TxAmountLine(id: "shared", minor: amount, currencyCode: shared.currencyCode, label: shared.payerKind == .iPaid ? "总付款" : "本人份额")]
        case .sharedSettlement:
            guard let details = tx.settlementDetails else {
                return fallbackPostingLines(tx, store: store, role: .account)
            }
            let signed = details.direction == .receive ? details.amountMinor : -details.amountMinor
            return [TxAmountLine(id: "settlement", minor: signed, currencyCode: details.currencyCode, label: details.direction.title)]
        }
    }

    private static func fallbackPostingLines(_ tx: TransactionAggregate, store: LedgerStore, role: PostingRole) -> [TxAmountLine] {
        var seen = Set<String>()
        var lines: [TxAmountLine] = []
        for posting in tx.postings where posting.role == role || (role == .account && posting.role != .fee && posting.role != .receivable && posting.role != .payable) {
            let key = "\(posting.accountID.uuidString)-\(posting.currencyCode)"
            guard seen.insert(key).inserted else { continue }
            lines.append(TxAmountLine(id: "posting-\(key)", minor: posting.signedAmountMinor, currencyCode: posting.currencyCode, label: nil))
        }
        if lines.isEmpty {
            let code = tx.primaryCurrencyCode
            lines.append(TxAmountLine(id: "fallback", minor: 0, currencyCode: code, label: nil))
        }
        return lines
    }

    /// 行级 VoiceOver 摘要（隐藏金额时不会出现任何数字）。
    static func accessibilitySummary(_ tx: TransactionAggregate, store: LedgerStore, hidden: Bool, calendar: ReportingCalendar) -> String {
        let title = title(tx, store: store)
        let subtitle = subtitle(tx, store: store)
        let amounts: String
        if hidden {
            amounts = "金额已隐藏"
        } else {
            amounts = amountLines(tx, store: store)
                .map { line in
                    let label = line.label.map { "\($0) " } ?? ""
                    return label + CurrencyCatalog.accessibilityText(minor: line.minor, currencyCode: line.currencyCode, signed: true)
                }
                .joined(separator: "，")
        }
        var parts = [title, tx.kind.title]
        if !subtitle.isEmpty { parts.append(subtitle) }
        parts.append(amounts)
        parts.append(TxFormat.dateTime(tx.occurredAt, calendar: calendar))
        return parts.joined(separator: "，")
    }

    /// 非列表场景下的简短金额文字（会遵守 hidden 参数；调用方必须传入 `services.isAmountHidden`）。
    static func plainAmount(_ minor: Int64, _ currencyCode: String, hidden: Bool, showSign: Bool = false) -> String {
        TxFormat.money(minor, currencyCode, hidden: hidden, showSign: showSign)
    }
}
