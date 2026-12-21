import SwiftUI
import LedgerCore

/// 账单筛选面板：所有条件在本地草稿上编辑，点“应用”才生效；“清空筛选”恢复不限。
struct BillsFilterSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @Binding var filter: TransactionFilter
    @Binding var datePreset: DateRangePreset
    @Binding var customStart: Date
    @Binding var customEnd: Date

    @State private var draft: TransactionFilter
    @State private var draftPreset: DateRangePreset
    @State private var draftStart: Date
    @State private var draftEnd: Date
    @State private var amountMinText: String
    @State private var amountMaxText: String
    @State private var validationMessage: String?

    init(
        filter: Binding<TransactionFilter>,
        datePreset: Binding<DateRangePreset>,
        customStart: Binding<Date>,
        customEnd: Binding<Date>
    ) {
        _filter = filter
        _datePreset = datePreset
        _customStart = customStart
        _customEnd = customEnd
        let initial = filter.wrappedValue
        var normalized = initial
        normalized.searchText = nil
        normalized.occurredAt = nil
        _draft = State(initialValue: normalized)
        let currency = initial.amountRange?.currencyCode ?? initial.currencyCode
        if normalized.currencyCode == nil, let currency { normalized.currencyCode = currency; _draft = State(initialValue: normalized) }
        _draftPreset = State(initialValue: datePreset.wrappedValue)
        _draftStart = State(initialValue: customStart.wrappedValue)
        _draftEnd = State(initialValue: customEnd.wrappedValue)
        if let range = initial.amountRange, let currency {
            _amountMinText = State(initialValue: range.minMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? "")
            _amountMaxText = State(initialValue: range.maxMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? "")
        } else {
            _amountMinText = State(initialValue: "")
            _amountMaxText = State(initialValue: "")
        }
    }

    private let kindGrid = [GridItem(.adaptive(minimum: 78), spacing: 8, alignment: .leading)]

    private var currencies: [String] {
        var codes = store.projection.knownCurrencyCodes
        for tx in store.projection.transactions { for code in tx.currencyCodes where !codes.contains(code) { codes.append(code) } }
        if let selected = draft.currencyCode, !codes.contains(selected) { codes.append(selected) }
        return codes
    }

    private var accounts: [Account] {
        store.projection.accounts
            .filter { !$0.isSystem }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    private var categories: [LedgerCore.Category] {
        store.projection.categories.sorted { lhs, rhs in
            if lhs.direction != rhs.direction { return lhs.direction == .expense }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }

    private func categoryTitle(_ category: LedgerCore.Category) -> String {
        if let parentID = category.parentID, let parent = store.projection.categoriesByID[parentID] {
            return "\(parent.name) / \(category.name)"
        }
        return category.name
    }

    private var tags: [LedgerCore.Tag] {
        store.projection.tags.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }

    private var counterparties: [Counterparty] {
        store.projection.counterparties.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }

    private var activeCount: Int {
        var count = 0
        if !(draft.kinds ?? []).isEmpty { count += 1 }
        if !(draft.accountIDs ?? []).isEmpty { count += 1 }
        if draft.currencyCode != nil { count += 1 }
        if !(draft.categoryIDs ?? []).isEmpty { count += 1 }
        if !(draft.tagIDs ?? []).isEmpty { count += 1 }
        if !(draft.counterpartyIDs ?? []).isEmpty { count += 1 }
        if draft.amountRange != nil || !TxFormat.trimmed(amountMinText).isEmpty || !TxFormat.trimmed(amountMaxText).isEmpty { count += 1 }
        if draftPreset != .all { count += 1 }
        return count
    }

    var body: some View {
        NavigationStack {
            Form {
                if let validationMessage {
                    Section {
                        TxErrorBanner(message: validationMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }

                typeSection
                currencyAndAmountSection
                accountSection
                categorySection
                tagSection
                counterpartySection
                dateSection
            }
            .navigationTitle("筛选账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("bills.filter.cancel")
                }
                ToolbarItem(placement: .principal) {
                    Text(activeCount > 0 ? "筛选账单（\(activeCount) 项）" : "筛选账单")
                        .font(.headline)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { apply() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("bills.filter.apply")
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        clearAll()
                    } label: {
                        Text("清空筛选")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("bills.filter.clear")

                    Button {
                        apply()
                    } label: {
                        Text(activeCount > 0 ? "应用筛选（\(activeCount) 项）" : "应用筛选")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("bills.filter.applyBottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
    }

    // MARK: - Sections

    private var typeSection: some View {
        Section {
            LazyVGrid(columns: kindGrid, alignment: .leading, spacing: 8) {
                ForEach(TransactionKind.allCases, id: \.self) { kind in
                    let selected = (draft.kinds ?? []).contains(kind)
                    Button {
                        var kinds = draft.kinds ?? []
                        if selected { kinds.remove(kind) } else { kinds.insert(kind) }
                        draft.kinds = kinds.isEmpty ? nil : kinds
                    } label: {
                        Text(kind.title)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .overlay(
                                Capsule().strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("bills.filter.kind.\(kind.rawValue)")
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("交易类型（可多选）")
        } footer: {
            Text("不选表示不限类型；转账、校准、退款、分账与结算均可单独筛选。")
        }
    }

    private var currencyAndAmountSection: some View {
        Section {
            Picker("币种", selection: Binding(
                get: { draft.currencyCode ?? "" },
                set: { newValue in
                    draft.currencyCode = newValue.isEmpty ? nil : newValue
                }
            )) {
                Text("不限").tag("")
                ForEach(currencies, id: \.self) { code in
                    Text("\(code) · \(CurrencyCatalog.displayCurrency(for: code).name)").tag(code)
                }
            }
            .accessibilityIdentifier("bills.filter.currency")

            if let currency = draft.currencyCode {
                HStack(spacing: 8) {
                    TextField("最小金额", text: $amountMinText)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("bills.filter.amountMin")
                    Text("–").foregroundStyle(.secondary)
                    TextField("最大金额", text: $amountMaxText)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("bills.filter.amountMax")
                }
                Text("金额区间币种：\(currency)（\(CurrencyCatalog.displayCurrency(for: currency).name)）。留空一端表示不限该端。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("金额区间必须先选择币种；请先在上方选择币种，再填写最小/最大金额。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("bills.filter.amountCurrencyHint")
            }
        } header: {
            Text("币种与金额区间")
        } footer: {
            Text("金额区间按所选币种的交易主金额匹配（限定账户时按该账户在该币种的资金腿）；不同币种绝不混算。")
        }
    }

    private var accountSection: some View {
        Section {
            if accounts.isEmpty {
                Text("还没有可筛选的账户")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(accounts) { account in
                    let selected = (draft.accountIDs ?? []).contains(account.id)
                    Button {
                        var ids = draft.accountIDs ?? []
                        if selected { ids.remove(account.id) } else { ids.insert(account.id) }
                        draft.accountIDs = ids.isEmpty ? nil : ids
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: account.icon.isEmpty ? "wallet.pass.fill" : account.icon)
                                .foregroundStyle(TxColor.from(hex: account.colorHex))
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            TxSelectionRow(
                                title: account.name,
                                subtitle: account.currencyCode
                                    + (account.isArchived ? " · 已归档" : "")
                                    + (account.isHidden ? " · 隐藏" : ""),
                                selected: selected
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bills.filter.account.\(account.id.uuidString)")
                }
            }
        } header: {
            Text("账户（可多选）")
        } footer: {
            Text("转账命中任一端即显示且不会重复；账户币种不同时按各自的资金腿匹配。")
        }
    }

    private var categorySection: some View {
        Section {
            ForEach(categories) { category in
                let selected = (draft.categoryIDs ?? []).contains(category.id)
                Button {
                    var ids = draft.categoryIDs ?? []
                    if selected { ids.remove(category.id) } else { ids.insert(category.id) }
                    draft.categoryIDs = ids.isEmpty ? nil : ids
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(TxColor.from(hex: category.colorHex))
                            .frame(width: 9, height: 9)
                            .accessibilityHidden(true)
                        TxSelectionRow(
                            title: categoryTitle(category),
                            subtitle: category.direction.title
                                + (category.parentID == nil ? " · 一级分类（含子分类）" : " · 二级分类")
                                + (category.archived ? " · 已归档" : ""),
                            selected: selected
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bills.filter.category.\(category.id.uuidString)")
            }
        } header: {
            Text("分类（可多选）")
        } footer: {
            Text("选择一级分类会包含其下全部二级分类；分类按 allocation 匹配。")
        }
    }

    private var tagSection: some View {
        Section {
            if tags.isEmpty {
                Text("还没有标签")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(tags) { tag in
                    let selected = (draft.tagIDs ?? []).contains(tag.id)
                    Button {
                        var ids = draft.tagIDs ?? []
                        if selected { ids.remove(tag.id) } else { ids.insert(tag.id) }
                        draft.tagIDs = ids.isEmpty ? nil : ids
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(TxColor.from(hex: tag.colorHex))
                                .frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                            TxSelectionRow(
                                title: tag.name,
                                subtitle: tag.archived ? "已归档" : nil,
                                selected: selected
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bills.filter.tag.\(tag.id.uuidString)")
                }
            }
        } header: {
            Text("标签（可多选，任一命中）")
        }
    }

    private var counterpartySection: some View {
        Section {
            if counterparties.isEmpty {
                Text("还没有商家或交易对象")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(counterparties) { item in
                    let selected = (draft.counterpartyIDs ?? []).contains(item.id)
                    Button {
                        var ids = draft.counterpartyIDs ?? []
                        if selected { ids.remove(item.id) } else { ids.insert(item.id) }
                        draft.counterpartyIDs = ids.isEmpty ? nil : ids
                    } label: {
                        TxSelectionRow(
                            title: item.name,
                            subtitle: item.kind.title + (item.archived ? " · 已归档" : ""),
                            selected: selected
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bills.filter.counterparty.\(item.id.uuidString)")
                }
            }
        } header: {
            Text("商家 / 交易对象（可多选，任一命中）")
        }
    }

    private var dateSection: some View {
        Section {
            Picker("日期范围", selection: $draftPreset) {
                ForEach(DateRangePreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .accessibilityIdentifier("bills.filter.datePreset")

            if draftPreset == .custom {
                DatePicker("开始日期", selection: $draftStart, displayedComponents: [.date])
                    .environment(\.timeZone, store.calendar.timeZone)
                    .accessibilityIdentifier("bills.filter.dateStart")
                DatePicker("结束日期", selection: $draftEnd, displayedComponents: [.date])
                    .environment(\.timeZone, store.calendar.timeZone)
                    .accessibilityIdentifier("bills.filter.dateEnd")
                Text("含开始与结束当日，按报表时区 \(store.settings.reportingTimeZoneID) 的自然日计算。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if draftPreset != .all {
                Text("按报表时区 \(store.settings.reportingTimeZoneID) 计算“\(draftPreset.title)”的自然区间；切换时会以当前时间为基准。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("日期范围")
        } footer: {
            Text("“全部”不限制日期；自定义范围包含起止两日。")
        }
    }

    // MARK: - Actions

    private func clearAll() {
        draft = TransactionFilter()
        draftPreset = .all
        amountMinText = ""
        amountMaxText = ""
        validationMessage = nil
    }

    private func apply() {
        validationMessage = nil
        var next = draft
        next.searchText = nil
        next.occurredAt = nil

        // 金额区间校验：必须先有币种；用 MoneyParser 严格解析，不静默舍入。
        let minRaw = TxFormat.trimmed(amountMinText)
        let maxRaw = TxFormat.trimmed(amountMaxText)
        if !minRaw.isEmpty || !maxRaw.isEmpty {
            guard let currency = draft.currencyCode else {
                validationMessage = "金额区间必须先选择币种；请先在上方选择币种后再填写金额。"
                return
            }
            do {
                let minValue = minRaw.isEmpty ? nil : try MoneyParser.parse(minRaw, currencyCode: currency, allowNegative: false, allowZero: true)
                let maxValue = maxRaw.isEmpty ? nil : try MoneyParser.parse(maxRaw, currencyCode: currency, allowNegative: false, allowZero: true)
                if let minValue, let maxValue, minValue > maxValue {
                    validationMessage = "最小金额不能大于最大金额。"
                    return
                }
                next.amountRange = AmountRangeFilter(minMinor: minValue, maxMinor: maxValue, currencyCode: currency)
            } catch {
                validationMessage = "金额区间格式有误：\(error.localizedDescription)"
                return
            }
        } else {
            next.amountRange = nil
        }

        if draftPreset == .custom {
            let startDay = store.calendar.startOfDay(draftStart)
            let endDay = store.calendar.startOfDay(draftEnd)
            if startDay > endDay {
                validationMessage = "开始日期不能晚于结束日期。"
                return
            }
            customStart = startDay
            customEnd = endDay
        }

        // 基础规则预检，给出明确提示；最终查询仍由 BillQueryEngine 校验。
        if let range = next.amountRange,
           let chosen = next.currencyCode?.uppercased(), chosen != range.currencyCode {
            validationMessage = "金额区间币种必须与账单币种筛选一致。"
            return
        }

        filter = next
        datePreset = draftPreset
        dismiss()
    }
}
