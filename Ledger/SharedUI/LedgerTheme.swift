import Foundation
import SwiftUI
import LedgerCore

// MARK: - Hex 颜色

extension Color {
    /// 将 `#RRGGBB`（或 `RRGGBB`）转为 SwiftUI Color；非法输入回退为系统灰，绝不崩溃。
    /// 命名带 `ledgerHex` 前缀以避免与其他 Feature 的颜色扩展冲突。
    init(ledgerHex raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        let value: UInt64 = cleaned.count == 6 ? (UInt64(cleaned, radix: 16) ?? 0x8E8E93) : 0x8E8E93
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}

// MARK: - 主题色板与图标目录

struct LedgerColorOption: Identifiable, Hashable, Sendable {
    let hex: String
    let name: String
    var id: String { hex }
}

struct LedgerIconOption: Identifiable, Hashable, Sendable {
    let symbol: String
    let label: String
    var id: String { symbol }
}

enum LedgerPalette {
    static let colors: [LedgerColorOption] = [
        LedgerColorOption(hex: "#007AFF", name: "蓝色"),
        LedgerColorOption(hex: "#34C759", name: "绿色"),
        LedgerColorOption(hex: "#FF9500", name: "橙色"),
        LedgerColorOption(hex: "#FF3B30", name: "红色"),
        LedgerColorOption(hex: "#AF52DE", name: "紫色"),
        LedgerColorOption(hex: "#5856D6", name: "靛蓝"),
        LedgerColorOption(hex: "#FF2D55", name: "玫红"),
        LedgerColorOption(hex: "#30B0C7", name: "青色"),
        LedgerColorOption(hex: "#FFD60A", name: "黄色"),
        LedgerColorOption(hex: "#A2845E", name: "棕色"),
        LedgerColorOption(hex: "#64D2FF", name: "浅蓝"),
        LedgerColorOption(hex: "#8E8E93", name: "灰色")
    ]

    static let defaultAccountColorHex = "#007AFF"
    static let defaultAccountIcon = "wallet.pass.fill"
}

enum LedgerIconCatalog {
    /// 账户/类型可选的 SF Symbols 图标（全部为 iOS 26 可用的系统符号）。
    static let accountIcons: [LedgerIconOption] = [
        LedgerIconOption(symbol: "wallet.pass.fill", label: "钱包"),
        LedgerIconOption(symbol: "banknote.fill", label: "现金"),
        LedgerIconOption(symbol: "creditcard.fill", label: "银行卡"),
        LedgerIconOption(symbol: "creditcard.trianglebadge.exclamationmark.fill", label: "信用卡"),
        LedgerIconOption(symbol: "building.columns.fill", label: "储蓄"),
        LedgerIconOption(symbol: "house.fill", label: "房屋"),
        LedgerIconOption(symbol: "car.fill", label: "汽车"),
        LedgerIconOption(symbol: "airplane", label: "旅行"),
        LedgerIconOption(symbol: "gift.fill", label: "礼物"),
        LedgerIconOption(symbol: "cart.fill", label: "购物"),
        LedgerIconOption(symbol: "fork.knife", label: "餐饮"),
        LedgerIconOption(symbol: "gamecontroller.fill", label: "娱乐"),
        LedgerIconOption(symbol: "book.fill", label: "学习"),
        LedgerIconOption(symbol: "cross.case.fill", label: "医疗"),
        LedgerIconOption(symbol: "briefcase.fill", label: "工作"),
        LedgerIconOption(symbol: "piggybank.fill", label: "储蓄罐"),
        LedgerIconOption(symbol: "chart.line.uptrend.xyaxis", label: "投资"),
        LedgerIconOption(symbol: "dollarsign.circle.fill", label: "美元"),
        LedgerIconOption(symbol: "yensign.circle.fill", label: "日元"),
        LedgerIconOption(symbol: "eurosign.circle.fill", label: "欧元"),
        LedgerIconOption(symbol: "bitcoinsign.circle.fill", label: "数字资产"),
        LedgerIconOption(symbol: "doc.text.fill", label: "票据"),
        LedgerIconOption(symbol: "cube.fill", label: "其他资产"),
        LedgerIconOption(symbol: "tray.fill", label: "其他")
    ]
}

// MARK: - 日期与时区展示

/// 只负责 UI 展示的日期/时区格式化；所有格式化按报表时区（Gregorian）进行，不参与账务计算。
enum LedgerDateText {
    private static let chineseLocale = Locale(identifier: "zh_CN")

    private static func formatter(_ format: String, timeZoneID: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = chineseLocale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone.current
        formatter.dateFormat = format
        return formatter
    }

    /// 例如 “12月21日”。
    static func dayTitle(_ date: Date, timeZoneID: String) -> String {
        formatter("M月d日", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “12月21日 星期日”。
    static func dayWithWeekday(_ date: Date, timeZoneID: String) -> String {
        formatter("M月d日 EEEE", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “2026年12月21日”。
    static func fullDate(_ date: Date, timeZoneID: String) -> String {
        formatter("yyyy年M月d日", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “12月21日 14:30”；跨年时带上年份。
    static func dateTime(_ date: Date, timeZoneID: String, now: Date = Date()) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let currentYear = calendar.component(.year, from: now)
        let year = calendar.component(.year, from: date)
        let format = year == currentYear ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm"
        return formatter(format, timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “12/21”，用于图表横轴。
    static func shortNumeric(_ date: Date, timeZoneID: String) -> String {
        formatter("M/d", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “2026年12月”。
    static func monthTitle(_ date: Date, timeZoneID: String) -> String {
        formatter("yyyy年M月", timeZoneID: timeZoneID).string(from: date)
    }

    /// 例如 “12月1日 – 12月31日”。
    static func rangeTitle(_ start: Date, _ end: Date, timeZoneID: String) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let lastDay = calendar.date(byAdding: .day, value: -1, to: end) ?? end
        return "\(dayTitle(start, timeZoneID: timeZoneID)) – \(dayTitle(lastDay, timeZoneID: timeZoneID))"
    }

    /// 周日起始的星期标题（1 = 周日 … 7 = 周六）。
    static func weekdayName(_ weekday: Int) -> String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let index = min(max(weekday, 1), 7) - 1
        return names[index]
    }

    static func greeting(now: Date, timeZoneID: String = TimeZone.current.identifier) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        let hour = calendar.component(.hour, from: now)
        switch hour {
        case 0..<6: return "夜深了"
        case 6..<12: return "早上好"
        case 12..<14: return "中午好"
        case 14..<18: return "下午好"
        default: return "晚上好"
        }
    }

    /// 例如 “Asia/Shanghai”。
    static func timeZoneCity(_ identifier: String) -> String {
        let parts = identifier.split(separator: "/")
        let city = parts.last.map(String.init) ?? identifier
        return city.replacingOccurrences(of: "_", with: " ")
    }

    /// 例如 “GMT+8”。
    static func timeZoneOffset(_ identifier: String, at date: Date = Date()) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return "" }
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds >= 0 ? "+" : "-"
        let minutes = abs(seconds) / 60
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "GMT\(sign)\(hours)" : String(format: "GMT%@%d:%02d", sign, hours, remainder)
    }

    /// 例如 “Asia/Shanghai（GMT+8）”。
    static func timeZoneSummary(_ identifier: String, at date: Date = Date()) -> String {
        let offset = timeZoneOffset(identifier, at: date)
        return offset.isEmpty ? timeZoneCity(identifier) : "\(timeZoneCity(identifier))（\(offset)）"
    }
}
