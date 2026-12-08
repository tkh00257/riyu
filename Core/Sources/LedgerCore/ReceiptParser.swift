import Foundation

/// 一行识别出的文字。坐标都是 0–1，y 从上往下。
public struct OCRLine: Equatable, Sendable {
    public var text: String
    public var x: Double
    public var y: Double
    public var height: Double
    public init(_ text: String, x: Double = 0, y: Double, height: Double = 0.02) {
        self.text = text
        self.x = x
        self.y = y
        self.height = height
    }
}

public struct ParsedReceipt: Equatable, Sendable {
    public var kind: EntryKind
    public var amountMinor: Int?
    public var currency: Currency
    public var merchant: String
    public var date: Date?
    /// 空 = 认得清，可以直接记。
    public var problems: [String]
    /// 只有币种没认出来时，只问币种就够了。
    public var amountUnsure = false
    public var currencyUnknown = false
    /// 页面只有几点几分，日期是推算的。
    public var dateGuessed = false
    public var isConfident: Bool { amountMinor != nil && problems.isEmpty }
}

public struct ReceiptParser {
    public var mainCurrency: Currency
    public var dollarMeans: Currency
    public var calendar: Calendar

    public init(mainCurrency: Currency, dollarMeans: Currency, calendar: Calendar) {
        self.mainCurrency = mainCurrency
        self.dollarMeans = dollarMeans
        self.calendar = calendar
    }

    struct Candidate {
        var minor: Int
        var sign: Int
        var currency: Currency?
        var line: OCRLine
        var score: Double
        /// 优惠、余额、原价这类，不是实付金额。
        var isBad: Bool
    }

    static let amountPattern = #"(?<![\d.:])([+\-−–—]?)\s*(HK\$|HKD|US\$|USD|RMB|CNY|EUR|GBP|JPY|[¥￥$€£])?\s*([+\-−–—]?)\s*(\d{1,3}(?:,\d{3})+|\d+)(\.\d{1,2})?(?![\d:.])\s*(元|港币|港幣|港元|人民币|美元|HKD|CNY|RMB|USD)?"#
    static let badContext = ["优惠", "優惠", "立减", "原价", "原價", "余额", "馀额", "抵扣", "手续费", "手續費", "积分", "積分", "折扣", "节省", "奖励", "限额", "红包", "Balance", "Discount"]
    static let goodContext = ["实付", "實付", "支付金额", "付款金额", "付款金額", "交易金额", "交易金額", "合计", "合計", "总计", "總計", "Total", "Amount"]
    static let incomeWords = ["收款成功", "已收款", "已存入", "退款成功", "已退款", "转入成功", "入账", "入賬", "Received", "Refunded"]
    static let notDoneWords = ["支付失败", "付款失败", "交易失败", "交易关闭", "待支付", "待付款", "等待付款", "已全额退款", "确认付款", "立即付款", "Declined", "Pending"]
    static let cnyPageWords = ["账单管理", "账单分类", "商品说明", "商户全称", "免密支付", "微信支付", "零钱", "商户单号", "交易单号", "转账单号", "收单机构", "花呗", "余额宝", "支付宝", "商家订单号"]
    static let hkPageWords = ["AlipayHK", "WeChat Pay HK", "八达通", "八達通", "Octopus", "PayMe", "轉數快", "转数快"]
    static let genericWords = ["支付成功", "付款成功", "交易成功", "收款成功", "转账成功", "退款成功", "账单", "帳單", "账单详情", "完成", "返回", "全部账单", "当前状态", "详情", "交易详情", "Done", "Paid", "Completed", "Apple Pay", "微信支付", "支付宝", "联系商家", "自动扣款成功", "已支付", "微信支付凭证", "支付凭证", "Weixin Pay", "WeChat Pay", "查看我的优惠"]
    static let merchantLabels = ["商户全称", "商戶全稱", "收款方全称", "收款方", "收款人", "商户名称", "商户", "商戶", "交易对象", "对方账户", "商品说明", "商品", "Merchant"]

    public func parse(_ lines: [OCRLine], now: Date = Date()) -> ParsedReceipt {
        let sorted = lines.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
        // 关键词一律转成简体再比，繁体界面也能认；商家名保留原样。
        let all = sorted.map { Self.normalize($0.text) }.joined(separator: "\n")
        var problems: [String] = []

        let cands = candidates(sorted).sorted { $0.score > $1.score }
        guard let best = cands.first else {
            return ParsedReceipt(kind: .expense, amountMinor: nil, currency: mainCurrency, merchant: "",
                                 date: paidDate(sorted), problems: ["没找到金额"], amountUnsure: true)
        }
        if best.score < 3 { problems.append("金额不太确定") }
        if let rival = cands.first(where: { $0.minor != best.minor }), best.score - rival.score < 2 {
            problems.append("页面上有好几个金额")
        }
        if best.minor == 0 { problems.append("金额是 0") }
        if Self.notDoneWords.contains(where: { all.contains($0) }) { problems.append("这笔可能没付成功或已退款") }

        let amountUnsure = !problems.isEmpty
        var currencyUnknown = false

        let currency: Currency
        if let c = best.currency {
            currency = c
        } else if Self.hkPageWords.contains(where: { all.contains($0) }) {
            currency = .HKD
        } else if Self.cnyPageWords.contains(where: { all.contains($0) }) {
            currency = .CNY
        } else if let c = onlyCurrency(cands) {
            currency = c
        } else {
            currency = mainCurrency
            currencyUnknown = true
            problems.append("没认出币种")
        }

        let kind: EntryKind
        if best.sign > 0 {
            kind = .income
        } else if best.sign < 0 {
            kind = .expense
        } else {
            kind = Self.incomeWords.contains(where: { all.contains($0) }) ? .income : .expense
        }
        var name = merchant(sorted, amount: best.line)
        var when = paidDate(sorted)
        var guessed = false
        if when == nil {
            // 没有完整日期，但写了“昨日 18:32”这类的，只有一个就用它。
            // 只有钟点、没有日子的不算。
            let dated = sorted.filter { $0.y > 0.06 && Self.groups(#"^(\s*\d{1,2}[:：]\d{2}.*)$"#, $0.text) == nil }
            let s = Set(dated.compactMap { stamp($0.text, now: now) })
            if s.count == 1 { when = s.first }
        }
        if Self.isRide(all) {
            // 打车 App 的行程页：金额上方是地址，不是商家；时间只有几点几分。
            name = Self.rideBrands.first { all.localizedCaseInsensitiveContains($0.0) }?.1 ?? "打车"
            if when == nil, let t = lastClock(sorted, now: now) {
                when = t
                guessed = true
            }
        }
        return ParsedReceipt(kind: kind, amountMinor: best.minor, currency: currency,
                             merchant: name, date: when, problems: problems,
                             amountUnsure: amountUnsure, currencyUnknown: currencyUnknown, dateGuessed: guessed)
    }

    static let rideBrands = [("高德", "高德打车"), ("gaode", "高德打车"), ("滴滴", "滴滴出行"), ("uber", "Uber"), ("曹操出行", "曹操出行"), ("t3出行", "T3出行")]

    static func isRide(_ all: String) -> Bool {
        all.contains("行程结束") || all.contains("行程已结束") || (all.contains("联系司机") && all.contains("公里"))
    }

    /// 页面上标了币种的金额都是同一种，就用它。
    func onlyCurrency(_ cands: [Candidate]) -> Currency? {
        let known = Set(cands.compactMap(\.currency))
        return known.count == 1 ? known.first : nil
    }

    /// 最后一个“几点几分”（下车时间），取最近一次已经过去的。
    func lastClock(_ lines: [OCRLine], now: Date) -> Date? {
        let g = lines.filter { $0.y > 0.06 }.compactMap { Self.groups(#"^\W*(\d{1,2}):(\d{2})(?!\d)"#, $0.text) }.last
        guard let g, let h = Int(g[0]), let m = Int(g[1]), h < 24, m < 60,
              let t = calendar.date(bySettingHour: h, minute: m, second: 0, of: now) else { return nil }
        return t <= now ? t : calendar.date(byAdding: .day, value: -1, to: t)
    }

    func candidates(_ lines: [OCRLine]) -> [Candidate] {
        guard let re = try? NSRegularExpression(pattern: Self.amountPattern) else { return [] }
        let tallest = max(lines.map(\.height).max() ?? 0.02, 0.0001)
        var out: [Candidate] = []
        for line in lines {
            let text = line.text
            if Self.looksLikeDate(text) { continue }
            let ns = text as NSString
            let found = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for m in found {
                func g(_ i: Int) -> String {
                    let r = m.range(at: i)
                    return r.location == NSNotFound ? "" : ns.substring(with: r)
                }
                let signText = g(1).isEmpty ? g(3) : g(1)
                let end = m.range.location + m.range.length
                let after = Self.normalize(ns.substring(from: end)).trimmingCharacters(in: .whitespaces)
                // “6.57 公里”“9.5 折”不是钱。
                if g(6).isEmpty, Self.units.contains(where: { after.lowercased().hasPrefix($0) }) { continue }
                let rowLines = lines.filter { abs($0.y - line.y) < 0.012 }
                var currency = currencyFrom(prefix: g(2), suffix: g(6))
                // “元”字比金额小很多时，会被认成右边单独一段。
                if currency == nil, after.isEmpty,
                   let next = rowLines.filter({ $0.x > line.x }).min(by: { $0.x < $1.x }), next.text.hasPrefix("元") {
                    currency = .CNY
                }
                let hasCents = !g(5).isEmpty
                // 没有小数、也没有币种的数字多半是单号、日期或数量。
                guard hasCents || currency != nil else { continue }
                guard let minor = Money.parseMinor(g(4) + g(5)) else { continue }

                var score = 3 * line.height / tallest
                if !signText.isEmpty { score += 1.5 }
                if currency != nil { score += 1 }
                if hasCents { score += 0.5 }
                let matched = ns.substring(with: m.range).trimmingCharacters(in: .whitespaces)
                if matched.count == text.trimmingCharacters(in: .whitespaces).count { score += 0.5 }
                let row = Self.normalize(rowLines.map(\.text).joined(separator: " "))
                // 只看紧挨着这个数字的说明，同一行的“优惠 3.15 元”不影响旁边的实付金额。
                var label = Self.normalize(ns.substring(to: m.range.location))
                if let cut = label.lastIndex(where: \.isNumber) { label = String(label[label.index(after: cut)...]) }
                if !label.contains(where: \.isLetter), m.range.location == 0 || !label.contains("元"),
                   let left = rowLines.filter({ $0.x < line.x }).max(by: { $0.x < $1.x }) {
                    label += Self.normalize(left.text)
                }
                let over = lines.filter { $0.y < line.y - 0.005 && line.y - $0.y < 0.045 && abs($0.x - line.x) < 0.06 }
                    .map { Self.normalize($0.text) }
                // “19.54 优惠3.15元”连成一行时，打头的是实付，后面的小字常被认错，一律不当金额。
                let isTrailing = m.range.location > 0 && found.first?.range.location == 0
                    && !Self.goodContext.contains { label.contains($0) }
                let isBad = Self.badContext.contains { label.contains($0) }
                    || ["优惠", "红包", "立减", "积分"].contains { after.hasPrefix($0) }
                    || over.contains { t in ["余额", "馀额", "Balance"].contains { t.hasPrefix($0) } }
                    || isTrailing
                if isBad { score -= 4 }
                if Self.goodContext.contains(where: { row.contains($0) }) { score += 1.5 }
                let sign = signText.isEmpty ? 0 : (signText == "+" ? 1 : -1)
                out.append(Candidate(minor: minor, sign: sign, currency: currency, line: line, score: score, isBad: isBad))
            }
        }
        return out
    }

    func currencyFrom(prefix: String, suffix: String) -> Currency? {
        switch prefix {
        case "HK$", "HKD": return .HKD
        case "US$", "USD": return .USD
        case "¥", "￥", "RMB", "CNY": return .CNY
        case "€", "EUR": return .EUR
        case "£", "GBP": return .GBP
        case "JPY": return .JPY
        case "$":
            if suffix == "HKD" { return .HKD }
            if suffix == "USD" { return .USD }
            return dollarMeans
        default: break
        }
        switch suffix {
        case "港币", "港幣", "港元", "HKD": return .HKD
        case "元", "人民币", "CNY", "RMB": return .CNY
        case "美元", "USD": return .USD
        default: return nil
        }
    }

    static let units = ["公里", "千米", "km", "米", "分钟", "小时", "%", "折", "kg", "公斤", "°", "星"]

    static func normalize(_ t: String) -> String {
        let hans = t.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? t
        return hans.replacingOccurrences(of: "帐", with: "账")
            // “星期一”的“一”常被认成横线。
            .replacingOccurrences(of: "(星期|礼拜|周)[-–—−ー]", with: "$1一", options: .regularExpression)
            .replacingOccurrences(of: "[–—−]", with: "-", options: .regularExpression)
    }

    /// 页面上可能有好几个时间（例如乘车时间），优先用付款时间。
    func paidDate(_ lines: [OCRLine]) -> Date? {
        let labels = ["支付时间", "付款时间", "交易时间", "转账时间", "收款时间", "创建时间"]
        for label in labels {
            guard let l = lines.first(where: { Self.normalize($0.text).hasPrefix(label) }) else { continue }
            let row = lines.filter { abs($0.y - l.y) < 0.012 }.map { Self.normalize($0.text) }.joined(separator: " ")
            if let d = date(in: row) { return d }
        }
        return date(in: lines.map { Self.normalize($0.text) }.joined(separator: "\n"))
    }

    static func looksLikeDate(_ t: String) -> Bool {
        t.range(of: #"\d{4}[-/.年]\s?\d{1,2}[-/.月]\s?\d{1,2}|\d{1,2}:\d{2}"#, options: .regularExpression) != nil
    }

    func date(in text: String) -> Date? {
        let p = #"(20\d{2})[-/.年]\s?(\d{1,2})[-/.月]\s?(\d{1,2})日?\s*(\d{1,2}):(\d{2})(?::(\d{2}))?"#
        guard let re = try? NSRegularExpression(pattern: p) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func n(_ i: Int) -> Int? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : Int(ns.substring(with: r))
        }
        guard let mo = n(2), let d = n(3), let h = n(4), let mi = n(5),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60 else { return nil }
        var c = DateComponents()
        c.year = n(1); c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = n(6) ?? 0
        return calendar.date(from: c)
    }

    func merchant(_ lines: [OCRLine], amount: OCRLine) -> String {
        // 微信、支付宝账单详情：商家名就在大号金额上方。
        let above = lines.filter { $0.y < amount.y - 0.005 && $0.y > 0.06 && amount.y - $0.y < 0.12 }
        if let l = above.last(where: { Self.isName($0.text) }) { return Self.clean(l.text) }

        if let l = labelled(lines) { return l }
        // Apple Pay 交易详情：商家名在金额下方。
        let below = lines.filter { $0.y > amount.y + 0.005 && $0.y - amount.y < 0.1 }
        if let l = below.first(where: { Self.isName($0.text) }) { return Self.clean(l.text) }
        return ""
    }

    /// “收款方 某某店”这种带说明的商家名。
    func labelled(_ lines: [OCRLine]) -> String? {
        for label in Self.merchantLabels {
            for l in lines where Self.normalize(l.text).hasPrefix(label) {
                let rest = String(l.text.dropFirst(label.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :："))
                if Self.isName(rest) { return Self.clean(rest) }
                if rest.isEmpty,
                   let v = lines.first(where: { $0.x > l.x && abs($0.y - l.y) < 0.012 && Self.isName($0.text) }) {
                    return Self.clean(v.text)
                }
            }
        }
        return nil
    }

    static func isName(_ t: String) -> Bool {
        let s = clean(t)
        guard s.count >= 2, s.contains(where: { $0.isLetter }), !looksLikeDate(s) else { return false }
        let n = normalize(s)
        if groups("^(使用.*(?:支付|付款))$", n) != nil { return false }
        if genericWords.contains(n) || merchantLabels.contains(n) { return false }
        if (badContext + goodContext + notDoneWords).contains(where: { n.contains($0) }) { return false }
        return !["付款方式", "支付方式", "支付时间", "付款时间", "创建时间", "交易时间", "当前状态", "状态", "Status"].contains(where: { n.hasPrefix($0) })
    }

    static func clean(_ t: String) -> String {
        String(t.trimmingCharacters(in: CharacterSet(charactersIn: " >〉›")).prefix(40))
    }
}

public enum CategoryGuesser {
    static let rules: [(String, [String])] = [
        ("coffee", ["咖啡", "coffee", "starbucks", "星巴克", "瑞幸", "luckin", "奶茶", "喜茶", "蜜雪", "便利店", "7-eleven", "全家", "ok便利"]),
        ("taxi", ["滴滴", "uber", "打车", "的士", "出租", "高德打车"]),
        ("commute", ["地铁", "地鐵", "港铁", "港鐵", "mtr", "巴士", "公交", "深圳通", "八达通", "octopus", "跨境"]),
        ("subscription", ["话费", "移动", "联通", "电信", "apple.com/bill", "netflix", "spotify", "claude", "openai", "订阅"]),
        ("travel", ["机票", "酒店", "携程", "ctrip", "trip.com", "航空", "airbnb", "12306", "铁路"]),
        ("pet", ["宠物", "猫", "pet"]),
        ("health", ["药", "医院", "诊所", "health", "pharmacy", "万宁", "屈臣氏"]),
        ("home", ["房租", "物业", "水费", "电费", "燃气", "管理费"]),
        ("fun", ["影院", "电影", "cinema", "steam", "ktv", "游戏"]),
        ("food", ["餐", "饭", "面", "粉", "食", "外卖", "美团", "饿了么", "麦当劳", "mcdonald", "肯德基", "kfc", "茶餐厅", "restaurant", "foodpanda", "keeta", "火锅", "烧"]),
        ("shopping", ["淘宝", "天猫", "京东", "拼多多", "超市", "百佳", "惠康", "山姆", "盒马", "uniqlo", "优衣库", "amazon"])
    ]

    public static func guess(merchant: String, kind: EntryKind, learned: [String: String], detail: String = "") -> String {
        if let l = learned[merchant], !merchant.isEmpty { return l }
        if kind == .income { return merchant.contains("工资") ? "salary" : "refund" }
        // 八达通在店里付的钱看不出买了什么，别当成车费。
        if merchant == "八达通消费" { return "other" }
        let m = ReceiptParser.normalize(merchant + " " + detail).lowercased()
        for (id, words) in rules where words.contains(where: { m.contains($0) }) { return id }
        return "other"
    }
}
