import Foundation

/// 受支持的 ISO 4217 币种及其最小货币单位精度。
///
/// 应用不做实时汇率或本位币折算；此目录只决定输入解析、格式化与币种标注。
public struct Currency: Codable, Hashable, Sendable, Identifiable {
    public let code: String
    public let name: String
    public let symbol: String
    public let minorUnit: Int

    public var id: String { code }

    public init(code: String, name: String, symbol: String, minorUnit: Int) {
        self.code = code
        self.name = name
        self.symbol = symbol
        self.minorUnit = minorUnit
    }

    /// 最小货币单位的整数倍（10^minorUnit）。0 位小数币种为 1。
    public var minorUnitScale: Int64 {
        var value: Int64 = 1
        for _ in 0..<minorUnit { value *= 10 }
        return value
    }
}

public enum CurrencyCatalog {
    /// 明确支持、可在账户/预算/目标/筛选中选择的 ISO 4217 币种。
    /// 覆盖 PRD 点名的 CNY/AUD/USD/JPY/KRW，以及三位小数币种 KWD/BHD/OMR/JOD/TND/LYD/IQD。
    public static let supported: [Currency] = [
        Currency(code: "CNY", name: "人民币", symbol: "¥", minorUnit: 2),
        Currency(code: "AUD", name: "澳大利亚元", symbol: "A$", minorUnit: 2),
        Currency(code: "USD", name: "美元", symbol: "US$", minorUnit: 2),
        Currency(code: "JPY", name: "日元", symbol: "JP¥", minorUnit: 0),
        Currency(code: "KRW", name: "韩元", symbol: "₩", minorUnit: 0),
        Currency(code: "HKD", name: "港币", symbol: "HK$", minorUnit: 2),
        Currency(code: "SGD", name: "新加坡元", symbol: "S$", minorUnit: 2),
        Currency(code: "GBP", name: "英镑", symbol: "£", minorUnit: 2),
        Currency(code: "EUR", name: "欧元", symbol: "€", minorUnit: 2),
        Currency(code: "CAD", name: "加拿大元", symbol: "C$", minorUnit: 2),
        Currency(code: "NZD", name: "新西兰元", symbol: "NZ$", minorUnit: 2),
        Currency(code: "CHF", name: "瑞士法郎", symbol: "CHF ", minorUnit: 2),
        Currency(code: "TWD", name: "新台币", symbol: "NT$", minorUnit: 2),
        Currency(code: "THB", name: "泰铢", symbol: "฿", minorUnit: 2),
        Currency(code: "MYR", name: "马来西亚林吉特", symbol: "RM", minorUnit: 2),
        Currency(code: "INR", name: "印度卢比", symbol: "₹", minorUnit: 2),
        Currency(code: "PHP", name: "菲律宾比索", symbol: "₱", minorUnit: 2),
        Currency(code: "VND", name: "越南盾", symbol: "₫", minorUnit: 0),
        Currency(code: "AED", name: "阿联酋迪拉姆", symbol: "AED ", minorUnit: 2),
        Currency(code: "SAR", name: "沙特里亚尔", symbol: "SAR ", minorUnit: 2),
        Currency(code: "TRY", name: "土耳其里拉", symbol: "₺", minorUnit: 2),
        Currency(code: "KWD", name: "科威特第纳尔", symbol: "KD ", minorUnit: 3),
        Currency(code: "BHD", name: "巴林第纳尔", symbol: "BD ", minorUnit: 3),
        Currency(code: "OMR", name: "阿曼里亚尔", symbol: "OMR ", minorUnit: 3),
        Currency(code: "JOD", name: "约旦第纳尔", symbol: "JD ", minorUnit: 3),
        Currency(code: "TND", name: "突尼斯第纳尔", symbol: "DT ", minorUnit: 3),
        Currency(code: "LYD", name: "利比亚第纳尔", symbol: "LD ", minorUnit: 3),
        Currency(code: "IQD", name: "伊拉克第纳尔", symbol: "IQD ", minorUnit: 3)
    ]

    public static let defaultCode = "CNY"

    private static let byCode: [String: Currency] = Dictionary(
        uniqueKeysWithValues: supported.map { ($0.code, $0) }
    )

    /// 仅接受目录中明确支持的币种；调用方必须处理 nil，不可静默降级。
    public static func currency(for code: String) -> Currency? {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return byCode[normalized]
    }

    public static var allCodes: [String] { supported.map(\.code) }

    /// 展示用币种选择顺序：默认币种在前，其余按中文名称排序。
    public static func choices(defaultCode: String = defaultCode) -> [Currency] {
        let preferred = currency(for: defaultCode)
        return supported.sorted {
            if $0.code == preferred?.code { return true }
            if $1.code == preferred?.code { return false }
            if $0.code == "CNY" { return true }
            if $1.code == "CNY" { return false }
            return $0.name.localizedCompare($1.name) == .orderedAscending
        }
    }

    /// 依据默认币种做展示回退（未知币种按两位小数展示，同时保留代码）。
    public static func displayCurrency(for code: String) -> Currency {
        if let currency = currency(for: code) { return currency }
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return Currency(code: normalized.isEmpty ? "???" : normalized, name: normalized, symbol: normalized + " ", minorUnit: 2)
    }

    // MARK: - Formatting

    /// 将 Int64 最小货币单位格式化为含千分组的金额字符串。
    ///
    /// 说明：展示层字符串拼接，不进行任何账务舍入。负号位于币种符号之前；
    /// 币种符号带明确区分（A$ / US$ / JP¥ 等）。
    public static func format(
        minor: Int64,
        currencyCode: String,
        showSign: Bool = false,
        showPlus: Bool = false,
        includeSymbol: Bool = true,
        includeCode: Bool = false
    ) -> String {
        let currency = displayCurrency(for: currencyCode)
        let magnitude = minor.magnitude
        let scale = UInt64(currency.minorUnitScale)
        let whole = magnitude / scale
        let fraction = magnitude % scale

        var grouped = groupDigits(String(whole))
        if currency.minorUnit > 0 {
            let raw = String(fraction)
            let padded = String(repeating: "0", count: max(0, currency.minorUnit - raw.count)) + raw
            grouped += "." + padded
        }

        let prefix: String
        if minor < 0 {
            prefix = "-"
        } else if (showSign || showPlus) && minor > 0 {
            prefix = "+"
        } else {
            prefix = ""
        }

        let body: String
        if includeSymbol {
            body = currency.symbol + grouped
        } else {
            body = grouped
        }
        if includeCode {
            return prefix + body + " " + currency.code
        }
        return prefix + body
    }

    /// 导出与输入回显使用的规范十进制字符串：无币种符号、无千分组，小数位数等于币种精度。
    public static func decimalString(minor: Int64, currencyCode: String) -> String {
        let currency = displayCurrency(for: currencyCode)
        let magnitude = minor.magnitude
        let scale = UInt64(currency.minorUnitScale)
        let whole = magnitude / scale
        let fraction = magnitude % scale
        var result = (minor < 0 ? "-" : "") + String(whole)
        if currency.minorUnit > 0 {
            let raw = String(fraction)
            result += "." + String(repeating: "0", count: max(0, currency.minorUnit - raw.count)) + raw
        }
        return result
    }

    /// VoiceOver 友好的完整读法，例如“人民币 1,087.66 元”。
    public static func accessibilityText(
        minor: Int64,
        currencyCode: String,
        signed: Bool = false
    ) -> String {
        let currency = displayCurrency(for: currencyCode)
        let number = decimalString(minor: minor, currencyCode: currencyCode)
        let numeric = number.hasPrefix("-") ? String(number.dropFirst()) : number
        let sign = minor < 0 ? "负 " : (signed && minor > 0 ? "正 " : "")
        return "\(sign)\(currency.name) \(numeric) \(currency.code)"
    }

    private static let groupingLocale = Locale(identifier: "en_US_POSIX")

    private static func groupDigits(_ digits: String) -> String {
        guard digits.count > 3 else { return digits }
        var result = ""
        let chars = Array(digits)
        for (index, char) in chars.enumerated() {
            if index > 0 && (chars.count - index) % 3 == 0 { result.append(",") }
            result.append(char)
        }
        return result
    }
}
