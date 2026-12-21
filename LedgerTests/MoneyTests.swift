import Foundation
import Testing
@testable import LedgerCore

@Suite("Money 精确金额与币种")
struct MoneyTests {
    @Test("T02 0.10 + 0.20 精确等于 0.30，全程无浮点")
    func decimalExactness() throws {
        let ten = try MoneyParser.parse("0.10", currencyCode: "CNY")
        let twenty = try MoneyParser.parse("0.20", currencyCode: "CNY")
        #expect(ten == 10)
        #expect(twenty == 20)
        let sum = try Money(amountMinor: ten, currencyCode: "CNY").adding(Money(amountMinor: twenty, currencyCode: "CNY"))
        #expect(sum.amountMinor == 30)
        #expect(sum.formatted == "¥0.30")
    }

    @Test("T02 拒绝过多小数位、非法字符与空值")
    func rejectsInvalidInput() {
        #expect(throws: MoneyError.tooManyFractionDigits(maximum: 2)) {
            try MoneyParser.parse("12.345", currencyCode: "CNY")
        }
        #expect(throws: MoneyError.emptyInput) {
            try MoneyParser.parse("   ", currencyCode: "CNY")
        }
        #expect(throws: MoneyError.zeroNotAllowed) {
            try MoneyParser.parse("0.00", currencyCode: "CNY")
        }
        #expect(throws: MoneyError.negativeNotAllowed) {
            try MoneyParser.parse("-1.00", currencyCode: "CNY")
        }
        for invalid in ["1,000.00", "1e3", "abc", "12.", ".", "1.2.3", "12 .34", "¥12"] {
            #expect(throws: MoneyError.self) {
                try MoneyParser.parse(invalid, currencyCode: "CNY")
            }
        }
    }

    @Test("T02 Int64 上下界与溢出拒绝")
    func overflowBoundaries() throws {
        #expect(try MoneyParser.parse("92233720368547758.07", currencyCode: "CNY") == Int64.max)
        #expect(try MoneyParser.parse("-92233720368547758.08", currencyCode: "CNY", allowNegative: true) == Int64.min)
        #expect(throws: MoneyError.overflow) {
            try MoneyParser.parse("92233720368547758.08", currencyCode: "CNY")
        }
        #expect(throws: MoneyError.overflow) {
            try MoneyParser.parse("-92233720368547758.09", currencyCode: "CNY", allowNegative: true)
        }
        #expect(throws: MoneyError.overflow) {
            try MoneyMath.add(Int64.max, 1)
        }
        #expect(throws: MoneyError.overflow) {
            try MoneyMath.negate(Int64.min)
        }
        #expect(throws: MoneyError.overflow) {
            try MoneyMath.sum([Int64.max, 1])
        }
    }

    @Test("T03 JPY 0 位与 KWD 3 位小数按币种精度解析/格式化")
    func currencyPrecision() throws {
        #expect(try MoneyParser.parse("100", currencyCode: "JPY") == 100)
        #expect(throws: MoneyError.tooManyFractionDigits(maximum: 0)) {
            try MoneyParser.parse("100.5", currencyCode: "JPY")
        }
        #expect(throws: MoneyError.tooManyFractionDigits(maximum: 0)) {
            try MoneyParser.parse("100.0", currencyCode: "JPY")
        }
        #expect(try MoneyParser.parse("10.123", currencyCode: "KWD") == 10_123)
        #expect(try MoneyParser.parse("10.12", currencyCode: "KWD") == 10_120)
        #expect(throws: MoneyError.tooManyFractionDigits(maximum: 3)) {
            try MoneyParser.parse("10.1234", currencyCode: "KWD")
        }
        #expect(CurrencyCatalog.format(minor: 100, currencyCode: "JPY") == "JP¥100")
        #expect(CurrencyCatalog.format(minor: 10_123, currencyCode: "KWD") == "KD 10.123")
        #expect(CurrencyCatalog.decimalString(minor: 10_123, currencyCode: "KWD") == "10.123")
        #expect(CurrencyCatalog.decimalString(minor: 100, currencyCode: "JPY") == "100")
    }

    @Test("金额格式化区分币种、带符号与千分组")
    func formatting() {
        #expect(CurrencyCatalog.format(minor: 1234, currencyCode: "CNY") == "¥12.34")
        #expect(CurrencyCatalog.format(minor: 108_766, currencyCode: "CNY") == "¥1,087.66")
        #expect(CurrencyCatalog.format(minor: -1234, currencyCode: "CNY") == "-¥12.34")
        #expect(CurrencyCatalog.format(minor: 10_500, currencyCode: "AUD") == "A$105.00")
        #expect(CurrencyCatalog.format(minor: 10_000, currencyCode: "USD") == "US$100.00")
        #expect(CurrencyCatalog.format(minor: 5_000, currencyCode: "CNY", showPlus: true) == "+¥50.00")
        #expect(CurrencyCatalog.format(minor: 5_000, currencyCode: "CNY", includeSymbol: false) == "50.00")
        #expect(CurrencyCatalog.format(minor: Int64.min, currencyCode: "CNY").hasPrefix("-¥92,233,720,368,547,758.08"))
        #expect(CurrencyCatalog.decimalString(minor: -1234, currencyCode: "CNY") == "-12.34")
        #expect(CurrencyCatalog.format(minor: 5000, currencyCode: "AUD", includeCode: true) == "A$50.00 AUD")
    }

    @Test("金额零值/负值仅在允许的 API 场景通过")
    func zeroNegativeRules() throws {
        #expect(try MoneyParser.parse("0", currencyCode: "CNY", allowZero: true) == 0)
        #expect(try MoneyParser.parse("-0.00", currencyCode: "CNY", allowNegative: true, allowZero: true) == 0)
        #expect(throws: MoneyError.zeroNotAllowed) {
            try MoneyParser.parse("0.00", currencyCode: "CNY")
        }
        #expect(throws: MoneyError.negativeNotAllowed) {
            try MoneyParser.parse("-0.01", currencyCode: "CNY")
        }
        #expect(throws: MoneyError.invalidCurrency("XXX")) {
            try MoneyParser.parse("1.00", currencyCode: "XXX")
        }
    }

    @Test("多币种不可直接相加；参考汇率只作展示推导")
    func currencySafetyAndRate() throws {
        let cny = try Money(amountMinor: 100, currencyCode: "CNY")
        let aud = try Money(amountMinor: 100, currencyCode: "AUD")
        #expect(throws: MoneyError.currencyMismatch("CNY", "AUD")) {
            _ = try cny.adding(aud)
        }
        let rate = MoneyMath.referenceRate(sourceAmountMinor: 50_000, sourceCurrencyCode: "CNY", targetAmountMinor: 10_500, targetCurrencyCode: "AUD")
        #expect(rate != nil)
        let formatted = MoneyParser.formatRate(try #require(rate))
        #expect(formatted == "0.21")
        #expect(MoneyMath.referenceRate(sourceAmountMinor: 0, sourceCurrencyCode: "CNY", targetAmountMinor: 10, targetCurrencyCode: "AUD") == nil)
        #expect(MoneyMath.percentString(numerator: 50, denominator: 0) == nil)
        #expect(MoneyMath.percentString(numerator: 1, denominator: 4) == "25%")
    }

    @Test("支持币种包含指定集合与三位小数币种")
    func currencyCatalog() {
        for code in ["CNY", "AUD", "USD", "JPY", "KRW", "KWD", "BHD", "OMR", "JOD", "TND", "LYD", "IQD"] {
            #expect(CurrencyCatalog.currency(for: code) != nil)
        }
        #expect(CurrencyCatalog.currency(for: "cny")?.minorUnit == 2)
        #expect(CurrencyCatalog.currency(for: "KWD")?.minorUnit == 3)
        #expect(CurrencyCatalog.supported.count >= 20)
        #expect(CurrencyCatalog.currency(for: "ZZZ") == nil)
        #expect(CurrencyCatalog.choices(defaultCode: "AUD").first?.code == "AUD")
        #expect(CurrencyCatalog.displayCurrency(for: "ZZZ").minorUnit == 2)
    }
}
