import Foundation

public enum Days {
    public static func key(_ date: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(two(c.month ?? 0))-\(two(c.day ?? 0))"
    }
    public static func monthKey(_ date: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month], from: date)
        return "\(c.year ?? 0)-\(two(c.month ?? 0))"
    }
    static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    /// 当月第 day 天的零点；超出当月天数就取月底。
    static func dayInMonth(_ monthStart: Date, _ day: Int, _ cal: Calendar) -> Date {
        let count = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 28
        let d = min(max(day, 1), count)
        return cal.date(byAdding: .day, value: d - 1, to: monthStart) ?? monthStart
    }
    static func monthStart(_ date: Date, _ cal: Calendar) -> Date {
        cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
    }
}

public struct Period: Equatable, Sendable {
    public let start: Date
    public let end: Date   // 不含

    public static func containing(_ date: Date, startDay: Int, calendar cal: Calendar) -> Period {
        let d = min(max(startDay, 1), 28)
        let month = Days.monthStart(date, cal)
        var start = Days.dayInMonth(month, d, cal)
        if date < start, let prev = cal.date(byAdding: .month, value: -1, to: start) { start = prev }
        let end = cal.date(byAdding: .month, value: 1, to: start) ?? start
        return Period(start: start, end: end)
    }
    public func contains(_ date: Date) -> Bool { date >= start && date < end }
}

public struct TodayBudget: Equatable, Sendable {
    public var limitMinor: Int
    public var spentTodayMinor: Int
    public var spentPeriodMinor: Int
    public var daysLeft: Int
    public var isRestDay: Bool
    public var isConfigured: Bool
    public var leftMinor: Int { limitMinor - spentTodayMinor }
}

public enum BudgetEngine {
    public static func isRestDay(_ date: Date, overrides: [String: Bool], calendar cal: Calendar) -> Bool {
        if let o = overrides[Days.key(date, cal)] { return o }
        return cal.isDateInWeekend(date)
    }

    public static func today(_ data: AppData, now: Date, calendar cal: Calendar) -> TodayBudget {
        let s = data.settings
        let period = Period.containing(now, startDay: s.periodStartDay, calendar: cal)
        let dayStart = cal.startOfDay(for: now)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let daily = Set(data.categories.filter(\.countsInDaily).map(\.id))

        var before = 0, today = 0
        for e in data.entries where e.kind == .expense && e.source != .recurring && daily.contains(e.categoryID) {
            guard period.contains(e.date) else { continue }
            let m = e.inMain(s.mainCurrency, rates: data.rates)
            if e.date < dayStart { before += m } else if e.date < dayEnd { today += m }
        }
        let daysLeft = max(1, cal.dateComponents([.day], from: dayStart, to: period.end).day ?? 1)
        let rest = isRestDay(now, overrides: data.restOverrides, calendar: cal)

        let limit: Int
        let configured: Bool
        switch s.budgetMode {
        case .remaining:
            let remaining = s.periodBudgetMinor - before
            limit = remaining > 0 ? remaining / daysLeft : 0
            configured = s.periodBudgetMinor > 0
        case .fixed:
            limit = rest ? s.restdayLimitMinor : s.workdayLimitMinor
            configured = s.workdayLimitMinor > 0 || s.restdayLimitMinor > 0
        }
        return TodayBudget(limitMinor: limit, spentTodayMinor: today, spentPeriodMinor: before + today,
                           daysLeft: daysLeft, isRestDay: rest, isConfigured: configured)
    }
}

public enum RecurringEngine {
    /// 返回该补记的账目，并更新每条规则处理到哪个月。重复调用不会重复记。
    public static func due(_ rules: [Recurring], now: Date, calendar cal: Calendar) -> (entries: [Entry], rules: [Recurring]) {
        var out: [Entry] = []
        var updated = rules
        for i in updated.indices where updated[i].isActive {
            let r = updated[i]
            var month = Days.monthStart(r.startDate, cal)
            let earliest = cal.startOfDay(for: r.startDate)
            var steps = 0
            while month <= now && steps < 240 {
                steps += 1
                let key = Days.monthKey(month, cal)
                let date = Days.dayInMonth(month, r.day, cal)
                let done = r.lastPosted.map { key <= $0 } ?? false
                if !done && date >= earliest && date <= now {
                    out.append(Entry(kind: r.kind, amountMinor: r.amountMinor, currency: r.currency,
                                     merchant: r.name, categoryID: r.categoryID, date: date,
                                     source: .recurring, recurringID: r.id))
                    updated[i].lastPosted = key
                }
                guard let next = cal.date(byAdding: .month, value: 1, to: month) else { break }
                month = next
            }
        }
        return (out, updated)
    }
}

public enum Duplicates {
    /// 微信消息页几分钟内的几笔共用一个时间，放宽到十分钟。
    static func window(_ a: Entry, _ b: Entry) -> TimeInterval {
        a.channel == ReceiptParser.feedChannel || b.channel == ReceiptParser.feedChannel ? 600 : 180
    }

    /// 三分钟内、同金额同币种，而且商家相同（或有一边没认出商家）。
    /// 有一边只知道日期时，同一天同金额就算；日期是推算的，就看前后七天。
    public static func find(_ e: Entry, in entries: [Entry], window: TimeInterval = 180,
                            calendar: Calendar = .current, dateGuessed: Bool = false) -> Entry? {
        entries.first { o in
            guard o.id != e.id, o.source != .recurring, o.kind == e.kind,
                  o.amountMinor == e.amountMinor, o.currency == e.currency else { return false }
            if dateGuessed { return abs(o.date.timeIntervalSince(e.date)) <= 7 * 86400 }
            if o.dayOnly == true || e.dayOnly == true { return calendar.isDate(o.date, inSameDayAs: e.date) }
            if o.channel == ReceiptParser.feedChannel { return abs(o.date.timeIntervalSince(e.date)) <= Self.window(o, e) }
            return abs(o.date.timeIntervalSince(e.date)) <= window
                && (o.merchant.isEmpty || e.merchant.isEmpty || o.merchant == e.merchant)
        }
    }
}

public enum PlanBuilder {
    /// 从 firstMonth 开始，按每月固定增加额生成目标；已填的实际数保留。
    public static func build(firstMonth: Date, count: Int, startCash: Int, monthlyCash: Int,
                             startSaving: Int, monthlySaving: Int, keeping old: [PlanMonth],
                             calendar cal: Calendar) -> [PlanMonth] {
        let base = Days.monthStart(firstMonth, cal)
        let byID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (0..<max(0, min(count, 60))).compactMap { i in
            guard let m = cal.date(byAdding: .month, value: i, to: base) else { return nil }
            let key = Days.monthKey(m, cal)
            return PlanMonth(id: key,
                             targetCashMinor: startCash + monthlyCash * (i + 1),
                             targetSavingMinor: startSaving + monthlySaving * (i + 1),
                             actualCashMinor: byID[key]?.actualCashMinor,
                             actualSavingMinor: byID[key]?.actualSavingMinor)
        }
    }
}

public enum Backup {
    public enum Failure: Error, Equatable { case unreadable, newerVersion }

    public static func encode(_ data: AppData) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return try e.encode(data)
    }
    public static func decode(_ raw: Data) throws -> AppData {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let v = try? d.decode(AppData.self, from: raw) else { throw Failure.unreadable }
        guard v.version <= 1 else { throw Failure.newerVersion }
        return v
    }
}
