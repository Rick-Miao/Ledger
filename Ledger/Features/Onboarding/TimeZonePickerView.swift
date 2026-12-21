import Foundation
import SwiftUI

/// 报表时区选择器（被 Onboarding 的 NavigationLink push；不自带 NavigationStack）。
struct LedgerTimeZonePicker: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var allIdentifiers: [String] {
        TimeZone.knownTimeZoneIdentifiers.sorted { lhs, rhs in
            if lhs == selection { return true }
            if rhs == selection { return false }
            let leftCity = LedgerDateText.timeZoneCity(lhs)
            let rightCity = LedgerDateText.timeZoneCity(rhs)
            let order = leftCity.localizedCompare(rightCity)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs < rhs
        }
    }

    private var filteredIdentifiers: [String] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return allIdentifiers }
        return allIdentifiers.filter { identifier in
            identifier.localizedCaseInsensitiveContains(keyword)
                || LedgerDateText.timeZoneCity(identifier).localizedCaseInsensitiveContains(keyword)
                || LedgerDateText.timeZoneSummary(identifier).localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        List {
            if filteredIdentifiers.isEmpty {
                Section {
                    Text("没有匹配的时区")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                }
            } else {
                Section {
                    ForEach(filteredIdentifiers, id: \.self) { identifier in
                        Button {
                            selection = identifier
                            dismiss()
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(LedgerDateText.timeZoneCity(identifier))
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text(identifier)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text(LedgerDateText.timeZoneOffset(identifier))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if identifier == selection {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(LedgerDateText.timeZoneCity(identifier))，\(identifier)，\(LedgerDateText.timeZoneOffset(identifier))")
                        .accessibilityAddTraits(identifier == selection ? .isSelected : [])
                        .accessibilityIdentifier("timeZoneOption.\(identifier)")
                    }
                } footer: {
                    Text("账单分日、月度预算与报表都按此 Gregorian 日历时区计算；日期展示也使用该时区。")
                }
            }
        }
        .searchable(text: $query, prompt: "搜索城市或时区标识")
        .navigationTitle("选择报表时区")
        .navigationBarTitleDisplayMode(.inline)
    }
}
