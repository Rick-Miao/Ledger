import Foundation

public enum MoneyError: Error, LocalizedError, Equatable, Sendable {
    case invalidCurrency(String)
    case emptyInput
    case invalidFormat(String)
    case tooManyFractionDigits(maximum: Int)
    case negativeNotAllowed
    case zeroNotAllowed
    case overflow
    case currencyMismatch(String, String)

    public var errorDescription: String? {
        switch self {
        case .invalidCurrency(let code):
            return "不支持的币种：\(code)"
        case .emptyInput:
            return "请输入金额"
        case .invalidFormat(let detail):
            return "金额格式不正确：\(detail)"
        case .tooManyFractionDigits(let maximum):
            return maximum == 0
                ? "该币种不支持小数金额"
                : "该币种最多支持 \(maximum) 位小数"
        case .negativeNotAllowed:
            return "金额不能为负数"
        case .zeroNotAllowed:
            return "金额必须大于 0"
        case .overflow:
            return "金额超出可精确表示的范围"
        case .currencyMismatch(let lhs, let rhs):
            return "币种不一致：\(lhs) 与 \(rhs) 不能直接相加"
        }
    }
}

/// 仅用于账务的精确整数运算。禁止在核心金额路径使用 Float/Double。
public enum MoneyMath {
    public static func add(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        if overflow { throw MoneyError.overflow }
        return value
    }

    public static func subtract(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (value, overflow) = lhs.subtractingReportingOverflow(rhs)
        if overflow { throw MoneyError.overflow }
        return value
    }

    public static func negate(_ value: Int64) throws -> Int64 {
        if value == Int64.min { throw MoneyError.overflow }
        return -value
    }

    public static func sum(_ values: some Sequence<Int64>) throws -> Int64 {
        var total: Int64 = 0
        for value in values {
            total = try add(total, value)
        }
        return total
    }

    /// 展示层参考汇率（目标币种主单位 / 源币种主单位）。使用 Decimal 推导，绝不回写账务金额。
    public static func referenceRate(
        sourceAmountMinor: Int64,
        sourceCurrencyCode: String,
        targetAmountMinor: Int64,
        targetCurrencyCode: String
    ) -> Decimal? {
        guard let source = CurrencyCatalog.currency(for: sourceCurrencyCode),
              let target = CurrencyCatalog.currency(for: targetCurrencyCode),
              sourceAmountMinor > 0, targetAmountMinor > 0 else { return nil }
        let numerator = Decimal(targetAmountMinor) * decimalPower10(source.minorUnit)
        let denominator = Decimal(sourceAmountMinor) * decimalPower10(target.minorUnit)
        guard denominator != 0 else { return nil }
        return numerator / denominator
    }

    public static func decimalPower10(_ exponent: Int) -> Decimal {
        var result = Decimal(1)
        for _ in 0..<max(0, exponent) { result *= 10 }
        return result
    }

    /// 仅用于展示百分比等派生值；无账务写回。
    public static func percentString(numerator: Int64, denominator: Int64, fractionDigits: Int = 1) -> String? {
        guard denominator != 0 else { return nil }
        let value = (Decimal(numerator) * 100) / Decimal(denominator)
        var rounded = Decimal()
        var input = value
        NSDecimalRound(&rounded, &input, fractionDigits, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue + "%"
    }
}

public struct Money: Codable, Hashable, Sendable {
    public let amountMinor: Int64
    public let currencyCode: String

    public init(amountMinor: Int64, currencyCode: String) throws {
        guard CurrencyCatalog.currency(for: currencyCode) != nil else {
            throw MoneyError.invalidCurrency(currencyCode)
        }
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode.uppercased()
    }

    public var currency: Currency {
        CurrencyCatalog.displayCurrency(for: currencyCode)
    }

    public func adding(_ other: Money) throws -> Money {
        guard other.currencyCode == currencyCode else {
            throw MoneyError.currencyMismatch(currencyCode, other.currencyCode)
        }
        return try Money(amountMinor: MoneyMath.add(amountMinor, other.amountMinor), currencyCode: currencyCode)
    }

    public func subtracting(_ other: Money) throws -> Money {
        guard other.currencyCode == currencyCode else {
            throw MoneyError.currencyMismatch(currencyCode, other.currencyCode)
        }
        return try Money(amountMinor: MoneyMath.subtract(amountMinor, other.amountMinor), currencyCode: currencyCode)
    }

    public func negated() throws -> Money {
        try Money(amountMinor: MoneyMath.negate(amountMinor), currencyCode: currencyCode)
    }

    public var formatted: String {
        CurrencyCatalog.format(minor: amountMinor, currencyCode: currencyCode)
    }

    public var decimalString: String {
        CurrencyCatalog.decimalString(minor: amountMinor, currencyCode: currencyCode)
    }
}

/// 严格金额输入解析器：只接受普通十进制字符串（可带前导正负号），不猜测分组分隔符或科学计数法。
public enum MoneyParser {
    /// 按币种精度解析为最小货币单位。
    /// - Parameters:
    ///   - raw: 用户输入或导入的十进制字符串，可有首尾空白；不允许千分位逗号、科学计数法。
    ///   - currencyCode: 必须是目录内币种。
    ///   - allowNegative: 仅初始余额/实际余额/带符号调整使用。
    ///   - allowZero: 仅初始余额、实际余额、目标目标额允许为 0 的场景使用。
    public static func parse(
        _ raw: String,
        currencyCode: String,
        allowNegative: Bool = false,
        allowZero: Bool = false
    ) throws -> Int64 {
        guard let currency = CurrencyCatalog.currency(for: currencyCode) else {
            throw MoneyError.invalidCurrency(currencyCode)
        }
        return try parse(raw, minorUnit: currency.minorUnit, allowNegative: allowNegative, allowZero: allowZero)
    }

    public static func parse(
        _ raw: String,
        minorUnit: Int,
        allowNegative: Bool = false,
        allowZero: Bool = false
    ) throws -> Int64 {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MoneyError.emptyInput }

        let scalars = Array(trimmed.unicodeScalars)
        var index = 0
        var negative = false
        if scalars[index].value == 45 { // -
            negative = true
            index += 1
        } else if scalars[index].value == 43 { // +
            index += 1
        }
        guard index < scalars.count else {
            throw MoneyError.invalidFormat("符号后缺少数字")
        }
        if negative && !allowNegative { throw MoneyError.negativeNotAllowed }

        var wholeDigits: [UInt8] = []
        var fractionDigits: [UInt8] = []
        var sawDot = false
        for scalar in scalars[index...] {
            let value = scalar.value
            if value == 46 { // .
                if sawDot { throw MoneyError.invalidFormat("只能有一个小数点") }
                sawDot = true
            } else if value >= 48 && value <= 57 {
                if sawDot { fractionDigits.append(UInt8(value - 48)) }
                else { wholeDigits.append(UInt8(value - 48)) }
            } else {
                throw MoneyError.invalidFormat("只允许数字和小数点")
            }
        }

        if sawDot && fractionDigits.isEmpty {
            throw MoneyError.invalidFormat("小数点后需要数字")
        }
        if wholeDigits.isEmpty && fractionDigits.isEmpty {
            throw MoneyError.invalidFormat("没有数字")
        }
        if fractionDigits.count > minorUnit {
            throw MoneyError.tooManyFractionDigits(maximum: minorUnit)
        }
        if minorUnit == 0 && sawDot {
            throw MoneyError.tooManyFractionDigits(maximum: 0)
        }

        // 补齐到币种精度，得到以最小货币单位计的数字串。
        var digits = wholeDigits + fractionDigits + Array(repeating: 0, count: max(0, minorUnit - fractionDigits.count))
        while digits.first == 0 { digits.removeFirst() }

        if digits.count > 19 { throw MoneyError.overflow }
        var magnitude: UInt64 = 0
        for digit in digits {
            let (multiplied, mulOverflow) = magnitude.multipliedReportingOverflow(by: 10)
            if mulOverflow { throw MoneyError.overflow }
            let (added, addOverflow) = multiplied.addingReportingOverflow(UInt64(digit))
            if addOverflow { throw MoneyError.overflow }
            magnitude = added
        }

        if magnitude == 0 && !allowZero { throw MoneyError.zeroNotAllowed }

        if negative {
            let minMagnitude = UInt64(Int64.max) + 1
            guard magnitude <= minMagnitude else { throw MoneyError.overflow }
            if magnitude == minMagnitude { return Int64.min }
            return -Int64(magnitude)
        } else {
            guard magnitude <= UInt64(Int64.max) else { throw MoneyError.overflow }
            return Int64(magnitude)
        }
    }

    /// 用于辅助输入汇率等仅显示场景：返回规范十进制字符串，不参与持久化金额。
    public static func formatRate(_ rate: Decimal, maxFractionDigits: Int = 6) -> String {
        var value = rate
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, maxFractionDigits, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue
    }
}
