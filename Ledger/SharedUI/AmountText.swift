import SwiftUI
import LedgerCore

/// 全局金额展示组件。
///
/// - 读取 `AppServices.isAmountHidden`：隐藏时只显示“币种符号 + 圆点”，绝不渲染真实数值（含符号位）。
/// - VoiceOver：隐藏时读“金额已隐藏”，可见时读 `CurrencyCatalog.accessibilityText`。
/// - 使用语义字体并跟随 Dynamic Type；不覆盖前景色，由调用方的 `.foregroundStyle` 控制。
/// - 不进行任何账务计算，仅展示 `Int64` 最小货币单位与明确币种。
struct AmountText: View {
    let minor: Int64
    let currencyCode: String
    var showSign: Bool
    var showPlus: Bool
    var includeCode: Bool
    var font: Font
    var weight: Font.Weight?
    /// VoiceOver 前缀，例如“当前余额”；隐藏时仍只读出“金额已隐藏”。
    var accessibilityPrefix: String?

    @Environment(AppServices.self) private var services

    init(
        minor: Int64,
        currencyCode: String,
        showSign: Bool = false,
        showPlus: Bool = false,
        includeCode: Bool = false,
        font: Font = .body,
        weight: Font.Weight? = nil,
        accessibilityPrefix: String? = nil
    ) {
        self.minor = minor
        self.currencyCode = currencyCode
        self.showSign = showSign
        self.showPlus = showPlus
        self.includeCode = includeCode
        self.font = font
        self.weight = weight
        self.accessibilityPrefix = accessibilityPrefix
    }

    private var currency: Currency {
        CurrencyCatalog.displayCurrency(for: currencyCode)
    }

    private var displayText: String {
        if services.isAmountHidden {
            let base = currency.symbol + "••••"
            return includeCode ? base + " " + currency.code : base
        }
        return CurrencyCatalog.format(
            minor: minor,
            currencyCode: currencyCode,
            showSign: showSign,
            showPlus: showPlus,
            includeCode: includeCode
        )
    }

    private var accessibilityText: String {
        if services.isAmountHidden {
            guard let accessibilityPrefix, !accessibilityPrefix.isEmpty else { return "金额已隐藏" }
            return "\(accessibilityPrefix)，金额已隐藏"
        }
        let value = CurrencyCatalog.accessibilityText(
            minor: minor,
            currencyCode: currencyCode,
            signed: showSign || showPlus
        )
        guard let accessibilityPrefix, !accessibilityPrefix.isEmpty else { return value }
        return "\(accessibilityPrefix)，\(value)"
    }

    var body: some View {
        Text(displayText)
            .font(font)
            .fontWeight(weight)
            .monospacedDigit()
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
    }
}
