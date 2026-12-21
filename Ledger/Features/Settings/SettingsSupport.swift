import SwiftUI
import UIKit
import LedgerCore

// MARK: - 版本与格式化

/// 设置/关于/数据管理页面共用的只读展示信息；版本来自实际 Bundle，不写死。
enum SettingsInfo {
    static var appVersionShort: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "未知" : trimmed
    }

    static var appBuild: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "未知" : trimmed
    }

    /// 例如 “1.0（构建 1）”。
    static var appVersionText: String {
        "版本 \(appVersionShort)（构建 \(appBuild)）"
    }

    /// 供导出/备份封套使用的简洁版本号（Bundle 缺失时回退 1.0，仅用于文件元数据）。
    static var appVersionForExport: String {
        appVersionShort == "未知" ? "1.0" : appVersionShort
    }
}

enum SettingsFormatters {
    private static func formatter(_ format: String, timeZoneID: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        formatter.dateFormat = format
        return formatter
    }

    /// 例如 “2026年12月21日 18:30”。
    static func dateTime(_ date: Date, timeZoneID: String) -> String {
        formatter("yyyy年M月d日 HH:mm", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “12月21日 18:30”。
    static func shortDateTime(_ date: Date, timeZoneID: String) -> String {
        formatter("M月d日 HH:mm", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “2026年12月21日”。
    static func day(_ date: Date, timeZoneID: String) -> String {
        formatter("yyyy年M月d日", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “18:30”。
    static func time(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", min(max(hour, 0), 23), min(max(minute, 0), 59))
    }

    /// 例如 “12 KB”。
    static func byteCount(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .file)
    }
}

// MARK: - 图标目录与选择器

enum SettingsIconCatalog {
    /// 分类可选 SF Symbols（覆盖预置分类的图标，并补充常见生活分类）。
    static let categoryIcons: [LedgerIconOption] = [
        LedgerIconOption(symbol: "tag.fill", label: "标签"),
        LedgerIconOption(symbol: "fork.knife", label: "餐饮"),
        LedgerIconOption(symbol: "sunrise.fill", label: "早餐"),
        LedgerIconOption(symbol: "sun.max.fill", label: "午餐"),
        LedgerIconOption(symbol: "moon.stars.fill", label: "晚餐"),
        LedgerIconOption(symbol: "cup.and.saucer.fill", label: "咖啡"),
        LedgerIconOption(symbol: "car.fill", label: "汽车"),
        LedgerIconOption(symbol: "tram.fill", label: "公共交通"),
        LedgerIconOption(symbol: "car.side.fill", label: "打车"),
        LedgerIconOption(symbol: "fuelpump.fill", label: "加油"),
        LedgerIconOption(symbol: "airplane", label: "旅行"),
        LedgerIconOption(symbol: "cart.fill", label: "日用品"),
        LedgerIconOption(symbol: "bag.fill", label: "购物"),
        LedgerIconOption(symbol: "house.fill", label: "居家"),
        LedgerIconOption(symbol: "book.fill", label: "学习"),
        LedgerIconOption(symbol: "graduationcap.fill", label: "教育"),
        LedgerIconOption(symbol: "gamecontroller.fill", label: "娱乐"),
        LedgerIconOption(symbol: "film.fill", label: "影视"),
        LedgerIconOption(symbol: "music.note", label: "音乐"),
        LedgerIconOption(symbol: "cross.case.fill", label: "医疗"),
        LedgerIconOption(symbol: "phone.fill", label: "通讯"),
        LedgerIconOption(symbol: "wifi", label: "网络"),
        LedgerIconOption(symbol: "bolt.fill", label: "水电"),
        LedgerIconOption(symbol: "banknote.fill", label: "工资/现金"),
        LedgerIconOption(symbol: "gift.fill", label: "奖金/礼物"),
        LedgerIconOption(symbol: "chart.line.uptrend.xyaxis", label: "投资"),
        LedgerIconOption(symbol: "dollarsign.circle.fill", label: "理财"),
        LedgerIconOption(symbol: "briefcase.fill", label: "工作"),
        LedgerIconOption(symbol: "figure.run", label: "运动"),
        LedgerIconOption(symbol: "pawprint.fill", label: "宠物"),
        LedgerIconOption(symbol: "sparkles", label: "美容"),
        LedgerIconOption(symbol: "heart.fill", label: "爱好"),
        LedgerIconOption(symbol: "plus.circle.fill", label: "其他收入"),
        LedgerIconOption(symbol: "tray.fill", label: "其他")
    ]
}

/// 设置内分类/标签等编辑用图标+颜色选择器，放在 Form/List 的 Section 内。
struct SettingsIconColorPicker: View {
    @Binding var icon: String
    @Binding var colorHex: String
    var icons: [LedgerIconOption] = SettingsIconCatalog.categoryIcons
    var identifierPrefix: String = "settings.icon"

    private let columns = [GridItem(.adaptive(minimum: 46, maximum: 56), spacing: 8)]

    private var selectedColor: Color { Color(ledgerHex: colorHex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("图标")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(icons) { option in
                        let selected = icon == option.symbol
                        Button {
                            icon = option.symbol
                        } label: {
                            Image(systemName: option.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(selected ? Color.white : selectedColor)
                                .frame(width: 44, height: 44)
                                .background(
                                    selected ? selectedColor : selectedColor.opacity(0.12),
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
                        .accessibilityIdentifier("\(identifierPrefix).icon.\(option.symbol)")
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
                        .accessibilityIdentifier("\(identifierPrefix).color.\(option.hex)")
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// 仅颜色选择（用于没有独立图标的标签编辑）。
struct SettingsColorSwatchPicker: View {
    @Binding var colorHex: String
    var identifierPrefix: String = "settings.color"

    private let columns = [GridItem(.adaptive(minimum: 46, maximum: 56), spacing: 8)]

    var body: some View {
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
                .accessibilityIdentifier("\(identifierPrefix).color.\(option.hex)")
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 设置行 / 提示横幅

/// 设置列表中的统一行标签：系统色块图标 + 标题 + 可选副标题/右侧值。
struct SettingsRowLabel: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor
    var subtitle: String? = nil
    var value: String? = nil
    var destructive: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(destructive ? Color.red : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let value, !value.isEmpty {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
        }
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }
}

/// 成功/提示横幅（错误使用 SharedUI 的 `LedgerErrorBanner`，以统一样式并支持重试/关闭）。
struct SettingsNoticeBanner: View {
    enum Style {
        case success
        case info
        case warning

        var tint: Color {
            switch self {
            case .success: return .green
            case .info: return .blue
            case .warning: return .orange
            }
        }

        var systemImage: String {
            switch self {
            case .success: return "checkmark.circle.fill"
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            }
        }
    }

    let message: String
    var style: Style = .success
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: style.systemImage)
                .font(.subheadline)
                .foregroundStyle(style.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(message)

                if let onDismiss {
                    Button("关闭", action: onDismiss)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("settingsNotice.dismiss")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style.tint.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 小工具

enum SettingsSorting {
    /// 在同一同级分组（可选过滤）中把指定元素与相邻元素交换，返回新的完整同级顺序。
    static func moving<T: Identifiable>(
        _ item: T,
        in items: [T],
        offset: Int,
        where predicate: (T) -> Bool
    ) -> [T]? where T.ID: Equatable {
        let filtered = items.filter(predicate)
        guard let index = filtered.firstIndex(where: { $0.id == item.id }) else { return nil }
        let target = index + offset
        guard filtered.indices.contains(target) else { return nil }
        var reordered = filtered
        reordered.swapAt(index, target)
        return reordered
    }

    static func canMove<T: Identifiable>(
        _ item: T,
        in items: [T],
        offset: Int,
        where predicate: (T) -> Bool
    ) -> Bool where T.ID: Equatable {
        let filtered = items.filter(predicate)
        guard let index = filtered.firstIndex(where: { $0.id == item.id }) else { return false }
        return filtered.indices.contains(index + offset)
    }
}
