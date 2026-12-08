import Foundation

enum Currency: String, Codable, CaseIterable, Sendable {
    case cny = "CNY"
    case usd = "USD"
    case hkd = "HKD"
    case krw = "KRW"

    var symbol: String {
        switch self {
        case .cny: return "¥"
        case .usd: return "$"
        case .hkd: return "HK$"
        case .krw: return "₩"
        }
    }

    private static func cachedFormatter(digits: Int) -> NumberFormatter {
        let key = "TickBar.CurrencyFmt.\(digits)"
        if let existing = Thread.current.threadDictionary[key] as? NumberFormatter {
            return existing
        }
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        formatter.numberStyle = .decimal
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    func format(_ value: Decimal, fractionDigits: Int? = nil) -> String {
        let digits = fractionDigits ?? (self == .krw ? 0 : 2)
        let formatter = Self.cachedFormatter(digits: digits)
        let n = NSDecimalNumber(decimal: value)
        let text = formatter.string(from: n) ?? "\(value)"
        return "\(symbol)\(text)"
    }
}
