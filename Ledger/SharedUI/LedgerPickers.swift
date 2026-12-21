import SwiftUI
import LedgerCore

// MARK: - 币种选择

/// 受支持币种列表选择器（用于 Onboarding、账户编辑等被 NavigationLink push 的场景）。
/// 自身不带 NavigationStack；选中后写回 `selection` 并返回上一页。
struct LedgerCurrencyPicker: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var choices: [Currency] {
        let all = CurrencyCatalog.choices(defaultCode: selection)
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return all }
        return all.filter {
            $0.code.localizedCaseInsensitiveContains(keyword)
                || $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.symbol.localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        List {
            if choices.isEmpty {
                Section {
                    Text("没有匹配的币种")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                }
            } else {
                ForEach(choices) { currency in
                    Button {
                        selection = currency.code
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Text(currency.symbol.trimmingCharacters(in: .whitespaces))
                                .font(.title3.weight(.semibold))
                                .frame(width: 48, alignment: .leading)
                                .foregroundStyle(.primary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(currency.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text("\(currency.code) · \(currency.minorUnit) 位小数")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if currency.code == selection {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(currency.name) \(currency.code)，\(currency.minorUnit) 位小数")
                    .accessibilityAddTraits(currency.code == selection ? .isSelected : [])
                    .accessibilityIdentifier("currencyOption.\(currency.code)")
                }
            }
        }
        .searchable(text: $query, prompt: "搜索币种代码或名称")
        .navigationTitle("选择币种")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 图标与颜色选择

/// 原生 SF Symbols 图标网格 + 调色板选择。放在 Form/List 的 Section 内使用。
struct LedgerIconColorPicker: View {
    @Binding var icon: String
    @Binding var colorHex: String

    private let columns = [GridItem(.adaptive(minimum: 46, maximum: 54), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("图标")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(LedgerIconCatalog.accountIcons) { option in
                        let selected = icon == option.symbol
                        Button {
                            icon = option.symbol
                        } label: {
                            Image(systemName: option.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(selected ? Color.white : Color(ledgerHex: colorHex))
                                .frame(width: 44, height: 44)
                                .background(
                                    selected ? Color(ledgerHex: colorHex) : Color(ledgerHex: colorHex).opacity(0.12),
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().strokeBorder(
                                        selected ? Color.primary.opacity(0.35) : Color.clear,
                                        lineWidth: 2
                                    )
                                )
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.label)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("iconOption.\(option.symbol)")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("颜色")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(LedgerPalette.colors) { option in
                        let selected = colorHex.uppercased() == option.hex.uppercased()
                        Button {
                            colorHex = option.hex
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(ledgerHex: option.hex))
                                    .frame(width: 32, height: 32)
                                    .overlay(
                                        Circle().strokeBorder(
                                            selected ? Color.primary.opacity(0.85) : Color.primary.opacity(0.12),
                                            lineWidth: selected ? 3 : 1
                                        )
                                    )
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 44, height: 44)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("colorOption.\(option.hex)")
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
