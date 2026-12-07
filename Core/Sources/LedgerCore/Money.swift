import Foundation

public enum Money {
    /// "1,234.5" → 123450；不合法返回 nil。
    public static func parseMinor(_ text: String) -> Int? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "。", with: ".")
        guard !cleaned.isEmpty else { return nil }
        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let whole = parts[0].isEmpty ? "0" : String(parts[0])
        guard whole.count <= 10, whole.allSatisfy({ $0.isASCII && $0.isNumber }), let w = Int(whole) else { return nil }
        var cents = 0
        if parts.count == 2 {
            let f = String(parts[1])
            guard f.count <= 2, f.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            cents = Int(f.padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0
        }
        return w * 100 + cents
    }

    /// 输入框用的纯数字文本。
    public static func plain(_ minor: Int) -> String {
        let a = abs(minor)
        let sign = minor < 0 ? "-" : ""
        if a % 100 == 0 { return "\(sign)\(a / 100)" }
        let c = a % 100
        return "\(sign)\(a / 100).\(c < 10 ? "0" : "")\(c)"
    }

    /// 显示用：带币种和千分位。
    public static func format(_ minor: Int, _ currency: Currency, cents: Bool = true) -> String {
        let a = abs(minor)
        let shownWhole = cents ? a / 100 : (a + 50) / 100
        var digits = String(shownWhole)
        var grouped = ""
        while digits.count > 3 {
            grouped = "," + digits.suffix(3) + grouped
            digits = String(digits.dropLast(3))
        }
        grouped = digits + grouped
        if cents {
            let c = a % 100
            grouped += ".\(c < 10 ? "0" : "")\(c)"
        }
        let sign = (minor < 0 && (cents || shownWhole != 0)) ? "-" : ""
        return "\(sign)\(currency.symbol)\(grouped)"
    }
}

public struct Rates: Codable, Equatable, Sendable {
    /// 1 美元 = 多少该货币。
    public var perUSD: [String: Double]
    public var updatedAt: Date?

    public init(perUSD: [String: Double], updatedAt: Date?) {
        self.perUSD = perUSD
        self.updatedAt = updatedAt
    }

    /// 首次安装且没网时用（2026 年 12 月初的水平）。
    public static let fallback = Rates(
        perUSD: ["USD": 1, "CNY": 6.705, "HKD": 7.835, "EUR": 0.9255, "GBP": 0.7708, "JPY": 160.9],
        updatedAt: nil)

    public func rate(from: Currency, to: Currency) -> Double {
        if from == to { return 1 }
        let f = perUSD[from.rawValue] ?? Rates.fallback.perUSD[from.rawValue] ?? 1
        let t = perUSD[to.rawValue] ?? Rates.fallback.perUSD[to.rawValue] ?? 1
        return t / f
    }

    public func convert(_ minor: Int, from: Currency, to: Currency) -> Int {
        Int((Double(minor) * rate(from: from, to: to)).rounded())
    }

    private struct Response: Decodable {
        let result: String
        let rates: [String: Double]
    }

    /// 解析 open.er-api.com 的返回；缺任何一种货币都不采用，避免算错账。
    public static func decode(_ data: Data, now: Date) -> Rates? {
        guard let r = try? JSONDecoder().decode(Response.self, from: data), r.result == "success" else { return nil }
        var kept: [String: Double] = [:]
        for c in Currency.allCases {
            guard let v = r.rates[c.rawValue], v.isFinite, v > 0 else { return nil }
            kept[c.rawValue] = v
        }
        return Rates(perUSD: kept, updatedAt: now)
    }
}

public extension Entry {
    func inMain(_ main: Currency, rates: Rates) -> Int {
        if currency == main { return amountMinor }
        if let r = frozenRate, frozenMain == main { return Int((Double(amountMinor) * r).rounded()) }
        return rates.convert(amountMinor, from: currency, to: main)
    }
}
