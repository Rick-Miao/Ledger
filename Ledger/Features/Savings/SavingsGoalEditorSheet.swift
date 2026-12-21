import SwiftUI
import Foundation
import LedgerCore

/// 新建 / 编辑储蓄目标（自带 NavigationStack 的 sheet）。
/// 名称、币种、目标金额（> 0）、可选截止日、图标、颜色、备注；错误保留输入。
struct SavingsGoalEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let existing: SavingsGoal?
    let defaultCurrencyCode: String
    let onSaved: () -> Void

    @State private var name: String
    @State private var currencyCode: String
    @State private var targetText: String
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var icon: String
    @State private var colorHex: String
    @State private var note: String
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var hasAllocations = false
    @State private var didInitialize = false
    @State private var draftID: UUID

    init(existing: SavingsGoal? = nil, defaultCurrencyCode: String, onSaved: @escaping () -> Void = {}) {
        self.existing = existing
        self.defaultCurrencyCode = defaultCurrencyCode
        self.onSaved = onSaved
        let now = Date()
        _name = State(initialValue: existing?.name ?? "")
        _currencyCode = State(initialValue: existing?.currencyCode ?? defaultCurrencyCode)
        _targetText = State(initialValue: existing.map { CurrencyCatalog.decimalString(minor: $0.targetMinor, currencyCode: $0.currencyCode) } ?? "")
        _hasDueDate = State(initialValue: existing?.dueDate != nil)
        _dueDate = State(initialValue: existing?.dueDate ?? Calendar(identifier: .gregorian).date(byAdding: .day, value: 90, to: now) ?? now)
        _icon = State(initialValue: existing?.icon ?? "target")
        _colorHex = State(initialValue: existing?.colorHex ?? "#34C759")
        _note = State(initialValue: existing?.note ?? "")
        _draftID = State(initialValue: existing?.id ?? UUID())
    }

    private var selectedAccent: Color {
        Color.insightsColor(colorHex, fallback: .accentColor)
    }

    private var currencyBinding: Binding<String> {
        Binding(
            get: { currencyCode.isEmpty ? defaultCurrencyCode : currencyCode },
            set: { currencyCode = $0 }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        InsightsBanner(style: .error, message: errorMessage, identifier: "savingsEditor.error")
                    }
                }

                Section {
                    InsightsBanner(
                        style: .info,
                        message: "储蓄目标是预算式资金标记（earmark）：保存目标不会改变任何账户真实余额，也不产生收入或支出。分配、释放与关闭处置在目标详情中进行。"
                    )
                }

                Section {
                    TextField("目标名称", text: $name)
                        .accessibilityIdentifier("savingsEditor.name")
                    Picker("目标币种", selection: currencyBinding) {
                        ForEach(CurrencyCatalog.allCodes, id: \.self) { code in
                            Text("\(CurrencyCatalog.displayCurrency(for: code).name)（\(code)）").tag(code)
                        }
                    }
                    .disabled(hasAllocations)
                    .accessibilityIdentifier("savingsEditor.currency")
                    if hasAllocations {
                        Text("该目标已有分配记录，不能变更币种；如需换币种请释放并新建目标。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("名称与币种")
                } footer: {
                    Text("目标只能使用同币种资产账户进行 earmark 分配；不同币种目标相互独立，不做折算或合计。")
                }

                Section {
                    HStack {
                        TextField("目标金额", text: $targetText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("savingsEditor.target")
                        Text(currencyBinding.wrappedValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("目标金额（必须大于 0）")
                } footer: {
                    Text("金额按币种最小单位精确解析，拒绝非法格式或超过币种精度。进度 = 净已分配 ÷ 目标金额，允许达到或超过目标并如实展示。")
                }

                Section {
                    Toggle("设置截止日", isOn: $hasDueDate)
                        .accessibilityIdentifier("savingsEditor.hasDue")
                    if hasDueDate {
                        DatePicker("截止日", selection: $dueDate, displayedComponents: .date)
                            .accessibilityIdentifier("savingsEditor.due")
                    }
                } header: {
                    Text("截止日（可选）")
                } footer: {
                    Text("截止日仅作展示与逾期提示，不会自动扣款、转账或修改分配。")
                }

                Section {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                        ForEach(SavingsIconCatalog.options, id: \.symbol) { option in
                            Button {
                                icon = option.symbol
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: option.symbol)
                                        .font(.title3)
                                        .foregroundStyle(icon == option.symbol ? Color.white : selectedAccent)
                                        .frame(width: 40, height: 40)
                                        .background(icon == option.symbol ? selectedAccent : selectedAccent.opacity(0.12), in: Circle())
                                    Text(option.title)
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(icon == option.symbol ? selectedAccent.opacity(0.10) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("图标：\(option.title)")
                            .accessibilityAddTraits(icon == option.symbol ? .isSelected : [])
                            .accessibilityIdentifier("savingsEditor.icon.\(option.symbol)")
                        }
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 10) {
                        ForEach(SavingsPalette.options, id: \.hex) { option in
                            Button {
                                colorHex = option.hex
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color.insightsColor(option.hex, fallback: .accentColor))
                                        .frame(width: 34, height: 34)
                                    if colorHex.lowercased() == option.hex.lowercased() {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("颜色：\(option.name)")
                            .accessibilityAddTraits(colorHex.lowercased() == option.hex.lowercased() ? .isSelected : [])
                            .accessibilityIdentifier("savingsEditor.color.\(option.hex.replacingOccurrences(of: "#", with: ""))")
                        }
                    }
                } header: {
                    Text("图标与颜色")
                }

                Section {
                    TextField("备注（可选）", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("savingsEditor.note")
                } header: {
                    Text("备注")
                } footer: {
                    Text("可选，最多 500 字；保存时会去除首尾空白。")
                }
            }
            .navigationTitle(existing == nil ? "新建储蓄目标" : "编辑储蓄目标")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("savingsEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("保存")
                        }
                    }
                    .disabled(isSaving)
                    .accessibilityIdentifier("savingsEditor.save")
                }
            }
        }
        .task { initializeIfNeeded() }
    }

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        if currencyCode.isEmpty { currencyCode = defaultCurrencyCode }
        if let existing {
            hasAllocations = store.projection.savingsAllocations.contains { $0.goalID == existing.id }
        }
    }

    @MainActor
    private func save() async {
        guard !isSaving else { return }
        errorMessage = nil

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "请输入目标名称（不能为空，最多 50 个字符）。"
            return
        }
        let currency = currencyBinding.wrappedValue
        guard CurrencyCatalog.currency(for: currency) != nil else {
            errorMessage = "目标币种不受支持，请重新选择。"
            return
        }
        let targetMinor: Int64
        do {
            targetMinor = try MoneyParser.parse(targetText, currencyCode: currency, allowNegative: false, allowZero: false)
        } catch {
            errorMessage = "目标金额无效：\(error.localizedDescription)。输入已保留，请修正后重试。"
            return
        }
        guard targetMinor > 0 else {
            errorMessage = "目标金额必须大于 0。"
            return
        }
        if let existing, hasAllocations, currency != existing.currencyCode {
            errorMessage = "该目标已有分配记录，不能变更币种；请先释放分配或新建目标。"
            return
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = store.now()

        var goal: SavingsGoal
        if let existing {
            goal = existing
            goal.name = trimmedName
            goal.currencyCode = currency
            goal.targetMinor = targetMinor
            goal.dueDate = hasDueDate ? dueDate : nil
            goal.icon = icon
            goal.colorHex = colorHex
            goal.note = trimmedNote.isEmpty ? nil : trimmedNote
            goal.updatedAt = now
        } else {
            goal = SavingsGoal(
                id: draftID,
                name: trimmedName,
                currencyCode: currency,
                targetMinor: targetMinor,
                dueDate: hasDueDate ? dueDate : nil,
                status: .active,
                icon: icon,
                colorHex: colorHex,
                note: trimmedNote.isEmpty ? nil : trimmedNote,
                createdAt: now,
                updatedAt: now
            )
        }

        isSaving = true
        do {
            if existing != nil {
                _ = try await store.updateSavingsGoal(goal)
            } else {
                _ = try await store.createSavingsGoal(goal)
            }
            isSaving = false
            onSaved()
            dismiss()
        } catch {
            isSaving = false
            errorMessage = "保存失败：\(error.localizedDescription)。已填写的输入保持不变，请修正后重试。"
        }
    }
}
