import Foundation

public struct ParsedRow: Equatable, Sendable {
    public var kind: EntryKind
    public var amountMinor: Int
    public var currency: Currency
    public var merchant: String
    /// 商家下面的小字，例如“巴士”，只用来猜分类。
    public var detail: String
    public var date: Date
    /// 页面只写了“昨日”“星期一”，没有几点几分。
    public var dayOnly: Bool
}

/// 一屏有好几笔的交易列表，例如八达通、微信账单、支付宝账单。
public struct ParsedList: Equatable, Sendable {
    public var rows: [ParsedRow]
    /// 增值、提现这类只是换个地方放钱，不算收支。
    public var transfers: Int
    /// 被屏幕边缘切掉、看不到日期或名称的。
    public var incomplete: Int
    public var currencyUnknown: Bool
    public var channel: String?
}

extension ReceiptParser {
    static let listHeaders = ["最新交易", "最近交易", "交易记录", "交易纪录", "Latest Transactions", "Recent Transactions"]
    static let transferWords = ["增值", "自动增值", "零钱提现", "零钱充值", "信用卡还款", "余额提现", "Top Up", "Add Value", "Reload"]
    static let transportWords = ["巴士", "小巴", "港铁", "地铁", "电车", "渡轮", "轻铁", "Bus", "MTR", "Tram", "Ferry", "Transit"]

    /// 不是列表就返回 nil。
    public func parseList(_ lines: [OCRLine], now: Date) -> ParsedList? {
        let sorted = lines.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
        let texts = sorted.map { Self.normalize($0.text) }
        let all = texts.joined(separator: "\n")
        let amounts = candidates(sorted).filter { $0.line.x > 0.45 && !$0.isBad && $0.minor > 0 }.sorted { $0.line.y < $1.line.y }
        if let feed = parseFeed(sorted, now: now) { return feed }
        guard !amounts.isEmpty else { return nil }

        let isOctopus = ["八达通", "Octopus"].contains { all.contains($0) }
        let pageCurrency: Currency?
        if Self.hkPageWords.contains(where: { all.contains($0) }) {
            pageCurrency = .HKD
        } else if Self.cnyPageWords.contains(where: { all.contains($0) }) || texts.contains(where: { ["账单", "全部账单", "我的账单"].contains($0) }) {
            pageCurrency = .CNY
        } else {
            pageCurrency = nil
        }

        var rows: [ParsedRow] = []
        var transfers = 0, incomplete = 0, unknown = false
        for (i, a) in amounts.enumerated() {
            let title = sorted.filter { $0.x < a.line.x - 0.05 && abs($0.y - a.line.y) < 0.015 && $0.text.contains(where: \.isLetter) }
                .max { $0.x < $1.x }
            guard let title else {
                incomplete += 1
                continue
            }
            let bottom = min(i + 1 < amounts.count ? amounts[i + 1].line.y - 0.012 : 1, title.y + 0.09)
            let under = sorted.filter { $0.y > title.y + 0.005 && $0.y < bottom }
            let left = under.filter { abs($0.x - title.x) < 0.06 }.map { Self.normalize($0.text) }
            let name = Self.clean(title.text)
            let plain = Self.normalize(name)
            if under.contains(where: { l in Self.notDoneWords.contains { Self.normalize(l.text).contains($0) } }) { continue }
            guard let when = left.lazy.compactMap({ relativeDate($0, now: now) }).first else {
                incomplete += 1
                continue
            }
            if Self.transferWords.contains(where: { plain.caseInsensitiveCompare($0) == .orderedSame || plain.hasPrefix($0 + "-") }) {
                transfers += 1
                continue
            }
            let detail = left.filter { relativeDate($0, now: now) == nil }.joined(separator: " ")
            let merchant: String
            if ["消费", "付款", "购物", "Purchase", "Payment"].contains(plain) {
                merchant = isOctopus ? "八达通消费" : ""
            } else if let t = Self.transportWords.first(where: { w in left.contains { $0.caseInsensitiveCompare(w) == .orderedSame } }) {
                merchant = "\(t) · \(name)"
            } else {
                merchant = name
            }
            if a.currency == nil && pageCurrency == nil { unknown = true }
            rows.append(ParsedRow(kind: a.sign > 0 ? .income : .expense, amountMinor: a.minor,
                                  currency: a.currency ?? pageCurrency ?? mainCurrency, merchant: merchant, detail: detail,
                                  date: when.date, dayOnly: when.dayOnly))
        }
        let dated = rows.count + transfers
        guard dated >= 2 || (dated == 1 && Self.listHeaders.contains { all.contains($0) }) else { return nil }
        return ParsedList(rows: rows, transfers: transfers, incomplete: incomplete, currencyUnknown: unknown,
                          channel: isOctopus ? "octopus" : nil)
    }

    /// 微信支付的消息页：一张张卡片，时间在卡片上方的正中间。
    func parseFeed(_ sorted: [OCRLine], now: Date) -> ParsedList? {
        let titles = sorted.filter { $0.y < 0.12 }
            .map { Self.normalize($0.text).replacingOccurrences(of: " ", with: "").lowercased() }
        guard titles.contains(where: { t in ["微信支付", "weixinpay", "wechatpay"].contains { t.contains($0) } }) else { return nil }
        let isHK = titles.contains { $0.contains("payhk") || $0.contains("香港") }
        let stamps = sorted.compactMap { l -> (y: Double, date: Date)? in
            guard l.y > 0.1, l.x > 0.25, let d = stamp(l.text, now: now) else { return nil }
            return (l.y, d)
        }
        guard !stamps.isEmpty else { return nil }
        let heights = sorted.map(\.height).sorted()
        let usual = heights[heights.count / 2]
        let amounts = candidates(sorted).filter { c in
            guard c.line.y > 0.1, !c.isBad, c.minor > 0 else { return false }
            let row = sorted.filter { abs($0.y - c.line.y) < 0.012 }.map { Self.normalize($0.text) }.joined()
            return c.line.height > usual * 1.5 || Self.goodContext.contains { row.contains($0) } || row.contains("退款金额")
        }.sorted { $0.line.y < $1.line.y }
        guard !amounts.isEmpty else { return nil }

        var rows: [ParsedRow] = []
        var incomplete = 0
        for (i, a) in amounts.enumerated() {
            // 中间有个没认出来的时间，就别拿更早的那个顶替。
            guard let when = stamps.last(where: { $0.y < a.line.y }),
                  !sorted.contains(where: { l in
                      l.x > 0.25 && l.y > when.y + 0.005 && l.y < a.line.y && Self.groups(#"(\d{1,2}[:：]\d{2})\s*$"#, l.text) != nil
                  }) else {
                incomplete += 1
                continue
            }
            let top = max(when.y, i > 0 ? amounts[i - 1].line.y : 0)
            let bottom = min(stamps.first { $0.y > a.line.y }?.y ?? 1, i + 1 < amounts.count ? amounts[i + 1].line.y : 1)
            let above = sorted.filter { $0.y > top + 0.005 && $0.y < a.line.y - 0.005 }
            let near = (above + sorted.filter { $0.y >= a.line.y - 0.005 && $0.y < min(bottom, a.line.y + 0.05) })
                .map { Self.normalize($0.text) }.joined(separator: "\n")
            if Self.notDoneWords.contains(where: { near.contains($0) }) { continue }
            let income = a.sign > 0 || (Self.incomeWords + ["退款到账", "退款金额", "收款到账", "收款金额"]).contains { near.contains($0) }
            // 卡片顶上靠左的是商家；“使用零钱支付”在正中间，不是商家。
            let header = above.last { $0.x < 0.3 && a.line.y - $0.y < 0.2 && Self.isName($0.text) }.map { Self.clean($0.text) }
            let card = sorted.filter { $0.y > a.line.y && $0.y < bottom }
            let name = header ?? labelled(card) ?? ""
            rows.append(ParsedRow(kind: income ? .income : .expense, amountMinor: a.minor,
                                  currency: a.currency ?? (isHK ? .HKD : .CNY), merchant: name, detail: "",
                                  date: when.date, dayOnly: false))
        }
        guard !rows.isEmpty else { return nil }
        return ParsedList(rows: rows, transfers: 0, incomplete: incomplete, currencyUnknown: false, channel: Self.feedChannel)
    }

    static let feedChannel = "wxfeed"

    /// 整行就是一个带钟点的时间，例如“昨天 20:26”“星期一 下午8:26”“12月7日 20:26”。
    func stamp(_ text: String, now: Date) -> Date? {
        let t = Self.normalize(text).replacingOccurrences(of: "：", with: ":").trimmingCharacters(in: .whitespaces)
        let day = #"(?:今天|今日|昨天|昨日|前天|前日|(?:星期|周|礼拜)[日天一二三四五六]|(?:20\d{2}年)?\s?\d{1,2}月\s?\d{1,2}日|\d{1,2}/\d{1,2}/\d{2,4}|Today|Yesterday|(?:Sun|Mon|Tue|Wed|Thu|Fri|Sat)[a-z]*)"#
        let part = #"(?:凌晨|清晨|早上|上午|中午|下午|傍晚|晚上|AM|PM)"#
        let p = "^(\(day)?[\\s,，]*\(part)?\\s*\\d{1,2}:\\d{2}(?::\\d{2})?\\s*\(part)?)$"
        guard Self.groups(p, t) != nil, let d = relativeDate(t, now: now), !d.dayOnly else { return nil }
        return d.date
    }

    /// “昨日”“星期一”“12月7日 18:32”“3小时前”等，换成具体日期。text 要先转成简体。
    func relativeDate(_ text: String, now: Date) -> (date: Date, dayOnly: Bool)? {
        let t = text.replacingOccurrences(of: "：", with: ":").trimmingCharacters(in: .whitespaces)
        guard t.count <= 30 else { return nil }
        if let d = date(in: t) { return (d, false) }
        let today = calendar.startOfDay(for: now)
        let clock = Self.groups(#"(?<!\d)(\d{1,2}):(\d{2})(?!\d)"#, t).flatMap { g -> (Int, Int)? in
            guard var h = Int(g[0]), let m = Int(g[1]), h < 24, m < 60 else { return nil }
            if h < 12, Self.groups("(下午|傍晚|晚上|PM)", t) != nil { h += 12 }
            if h == 12, Self.groups("(凌晨|AM)", t) != nil { h = 0 }
            return (h, m)
        }
        func on(_ day: Date) -> (date: Date, dayOnly: Bool)? {
            if let (h, m) = clock, let d = calendar.date(bySettingHour: h, minute: m, second: 0, of: day) { return (d, false) }
            // 没写时间就放在中午；当天还没到中午则用现在。
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            return (min(noon, now), true)
        }
        func ago(_ days: Int) -> (date: Date, dayOnly: Bool)? {
            calendar.date(byAdding: .day, value: -days, to: today).flatMap(on)
        }
        func ymd(_ y: Int, _ m: Int, _ d: Int) -> Date? {
            guard (1...12).contains(m), (1...31).contains(d),
                  let v = calendar.date(from: DateComponents(year: y, month: m, day: d)),
                  calendar.component(.day, from: v) == d else { return nil }
            return v
        }

        if let g = Self.groups(#"(\d{1,3})\s*(分钟|小时|minutes?|hours?|mins?|hrs?)\s*(?:前|ago)"#, t), let n = Int(g[0]) {
            let isHour = g[1].hasPrefix("小") || g[1].lowercased().hasPrefix("h")
            return (now.addingTimeInterval(Double(-n * (isHour ? 3600 : 60))), false)
        }
        if let g = Self.groups(#"(20\d{2})[-/.年]\s?(\d{1,2})[-/.月]\s?(\d{1,2})"#, t),
           let y = Int(g[0]), let m = Int(g[1]), let d = Int(g[2]), let v = ymd(y, m, d) { return on(v) }
        if let g = Self.groups(#"(?<!\d)(\d{1,2})/(\d{1,2})/(\d{2,4})(?!\d)"#, t),
           let a = Int(g[0]), let b = Int(g[1]), let y0 = Int(g[2]) {
            // 香港写日/月/年，美国写月/日/年：取离现在最近、又不在未来的那个。
            let y = y0 < 100 ? 2000 + y0 : y0
            if let v = [ymd(y, b, a), ymd(y, a, b)].compactMap({ $0 }).filter({ $0 <= now }).max() { return on(v) }
        }
        let year = calendar.component(.year, from: now)
        for p in [#"(?<!\d)(\d{1,2})月\s?(\d{1,2})日"#, #"(?<![\d-])(\d{1,2})-(\d{1,2})\s+\d{1,2}:\d{2}"#] {
            if let g = Self.groups(p, t), let m = Int(g[0]), let d = Int(g[1]), let v = ymd(year, m, d) {
                return on(v <= now ? v : (ymd(year - 1, m, d) ?? v))
            }
        }
        let low = t.lowercased()
        if low.contains("今日") || low.contains("今天") || low.contains("today") { return ago(0) }
        if low.contains("昨日") || low.contains("昨天") || low.contains("yesterday") { return ago(1) }
        if low.contains("前天") || low.contains("前日") { return ago(2) }
        var weekday: Int?
        if let g = Self.groups(#"(?:星期|周|礼拜)([日天一二三四五六])"#, t) {
            weekday = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7][g[0]]
        } else {
            weekday = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
                .firstIndex { Self.groups("^(\($0)(?:day|nesday|rsday|urday|sday)?)(?![a-z])", low) != nil }.map { $0 + 1 }
        }
        if let weekday {
            let back = (calendar.component(.weekday, from: now) - weekday + 7) % 7
            return ago(back == 0 ? 7 : back)
        }
        if clock != nil, Self.groups(#"^((?:凌晨|清晨|早上|上午|中午|下午|傍晚|晚上)?\s*\d{1,2}:\d{2}(?:\s*[AP]M)?)$"#, t) != nil { return on(today) }
        return nil
    }

    static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}

public enum BatchPlanner {
    /// 同一张列表隔天再截一次，只补新的。一屏里本来就有两笔一样的，两笔都算。
    public static func split(_ entries: [Entry], existing: [Entry], calendar cal: Calendar) -> (new: [Entry], seen: [Entry]) {
        var pool = existing.filter { $0.source != .recurring }
        var isSeen = [Bool](repeating: false, count: entries.count)
        for exactName in [true, false] {
            for (i, e) in entries.enumerated() where !isSeen[i] {
                if let k = pool.firstIndex(where: { o in
                    same(e, o, cal) && (exactName ? o.merchant == e.merchant : (o.channel == nil || o.channel == e.channel))
                }) {
                    pool.remove(at: k)
                    isSeen[i] = true
                }
            }
        }
        return (entries.indices.filter { !isSeen[$0] }.map { entries[$0] }, entries.indices.filter { isSeen[$0] }.map { entries[$0] })
    }

    static func same(_ a: Entry, _ b: Entry, _ cal: Calendar) -> Bool {
        guard a.kind == b.kind, a.amountMinor == b.amountMinor, a.currency == b.currency else { return false }
        if a.dayOnly == true || b.dayOnly == true { return cal.isDate(a.date, inSameDayAs: b.date) }
        return abs(a.date.timeIntervalSince(b.date)) <= Duplicates.window(a, b)
    }
}
