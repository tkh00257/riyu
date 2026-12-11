import Foundation

/// 用户自己填的总余额：setAt 那一刻有多少钱。之后记的收支自动加减。
public struct Balance: Codable, Equatable, Sendable {
    public var amountMinor: Int
    public var currency: Currency
    public var setAt: Date

    public init(amountMinor: Int, currency: Currency, setAt: Date) {
        self.amountMinor = amountMinor
        self.currency = currency
        self.setAt = setAt
    }
}

/// 一个自然月的收支合计，金额是主货币的“分”。
public struct MonthTotal: Identifiable, Equatable, Sendable {
    /// yyyy-MM
    public var id: String
    public var start: Date
    public var month: Int
    public var expenseMinor: Int
    public var incomeMinor: Int
}

/// 统计一律算全部支出，包括房租这类固定开支；“今天还能花”只算日常开销，两者不同。
public enum Stats {
    /// [from, to) 之间的支出合计。
    public static func spent(_ data: AppData, from: Date, to: Date) -> Int {
        let main = data.settings.mainCurrency
        return data.entries.reduce(0) { sum, e in
            e.kind == .expense && e.date >= from && e.date < to ? sum + e.inMain(main, rates: data.rates) : sum
        }
    }

    public static func spentToday(_ data: AppData, now: Date, calendar cal: Calendar) -> Int {
        let start = cal.startOfDay(for: now)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        return spent(data, from: start, to: end)
    }

    /// 本自然月（1 号到月底）的支出。
    public static func spentThisMonth(_ data: AppData, now: Date, calendar cal: Calendar) -> Int {
        let start = Days.monthStart(now, cal)
        let end = cal.date(byAdding: .month, value: 1, to: start) ?? start
        return spent(data, from: start, to: end)
    }

    /// 上个月同期的支出：上个月 1 号到上个月的“今天此刻”。月底日子不够时按上个月最后一天算（3 月 31 日对 2 月底）。
    public static func spentSamePeriodLastMonth(_ data: AppData, now: Date, calendar cal: Calendar) -> Int {
        let thisMonth = Days.monthStart(now, cal)
        guard let lastMonth = cal.date(byAdding: .month, value: -1, to: thisMonth),
              let sameMoment = cal.date(byAdding: .month, value: -1, to: now) else { return 0 }
        return spent(data, from: lastMonth, to: min(sameMoment, thisMonth))
    }

    /// 最近 count 个自然月（含本月），从早到晚；没有账的月份也列出来，金额为 0。
    public static func months(_ data: AppData, count: Int, now: Date, calendar cal: Calendar) -> [MonthTotal] {
        let current = Days.monthStart(now, cal)
        var list: [MonthTotal] = (0..<max(1, count)).reversed().compactMap { back in
            guard let start = cal.date(byAdding: .month, value: -back, to: current) else { return nil }
            return MonthTotal(id: Days.monthKey(start, cal), start: start,
                              month: cal.component(.month, from: start), expenseMinor: 0, incomeMinor: 0)
        }
        let index = Dictionary(list.indices.map { (list[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        let main = data.settings.mainCurrency
        for e in data.entries {
            guard let i = index[Days.monthKey(e.date, cal)] else { continue }
            let m = e.inMain(main, rates: data.rates)
            if e.kind == .expense { list[i].expenseMinor += m } else { list[i].incomeMinor += m }
        }
        return list
    }

    /// 某个自然月各分类的支出，从多到少。
    public static func byCategory(_ data: AppData, month start: Date, calendar cal: Calendar) -> [(categoryID: String, minor: Int)] {
        let from = Days.monthStart(start, cal)
        let to = cal.date(byAdding: .month, value: 1, to: from) ?? from
        let main = data.settings.mainCurrency
        var sums: [String: Int] = [:]
        for e in data.entries where e.kind == .expense && e.date >= from && e.date < to {
            sums[e.categoryID, default: 0] += e.inMain(main, rates: data.rates)
        }
        return sums.map { (categoryID: $0.key, minor: $0.value) }
            .sorted { $0.minor != $1.minor ? $0.minor > $1.minor : $0.categoryID < $1.categoryID }
    }

    /// 现在的总余额（主货币）：填的数，减去之后的支出，加上之后的收入。没填过返回 nil。
    public static func balance(_ data: AppData) -> Int? {
        guard let b = data.balance else { return nil }
        let main = data.settings.mainCurrency
        var total = data.rates.convert(b.amountMinor, from: b.currency, to: main)
        for e in data.entries where e.date > b.setAt {
            let m = e.inMain(main, rates: data.rates)
            total += e.kind == .income ? m : -m
        }
        return total
    }
}
