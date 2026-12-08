import XCTest
@testable import LedgerCore

final class LedgerCoreTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        c.locale = Locale(identifier: "zh_CN")
        return c
    }()
    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))!
    }
    var parser: ReceiptParser { ReceiptParser(mainCurrency: .HKD, dollarMeans: .HKD, calendar: cal) }

    // MARK: 金额
    func testMoney() {
        XCTAssertEqual(Money.parseMinor("1,234.5"), 123450)
        XCTAssertEqual(Money.parseMinor("0.07"), 7)
        XCTAssertNil(Money.parseMinor("12.345"))
        XCTAssertNil(Money.parseMinor("abc"))
        XCTAssertEqual(Money.format(123456789, .HKD), "HK$1,234,567.89")
        XCTAssertEqual(Money.format(-5, .CNY), "-¥0.05")
        XCTAssertEqual(Money.format(15050, .HKD, cents: false), "HK$151")
        XCTAssertEqual(Money.plain(705), "7.05")
    }

    // MARK: 截图识别
    func testWeChatDetail() {
        let r = parser.parse([
            OCRLine("18:40", x: 0.1, y: 0.02), OCRLine("账单详情", x: 0.4, y: 0.07, height: 0.022),
            OCRLine("兰州拉面", x: 0.4, y: 0.17, height: 0.022), OCRLine("-25.00", x: 0.4, y: 0.22, height: 0.045),
            OCRLine("当前状态", x: 0.05, y: 0.32), OCRLine("支付成功", x: 0.3, y: 0.32),
            OCRLine("支付时间", x: 0.05, y: 0.36), OCRLine("2026年12月7日 18:32:10", x: 0.3, y: 0.36),
            OCRLine("交易单号", x: 0.05, y: 0.44), OCRLine("4200002912202612071234567890", x: 0.3, y: 0.44)])
        XCTAssertTrue(r.isConfident, "\(r.problems)")
        XCTAssertEqual(r.amountMinor, 2500)
        XCTAssertEqual(r.currency, .CNY)
        XCTAssertEqual(r.kind, .expense)
        XCTAssertEqual(r.merchant, "兰州拉面")
        XCTAssertEqual(r.date, day(2026, 12, 7, 18, 32).addingTimeInterval(10))
    }

    func testAlipaySuccessWithDiscount() {
        let r = parser.parse([
            OCRLine("支付成功", x: 0.4, y: 0.12, height: 0.025), OCRLine("¥18.80", x: 0.35, y: 0.2, height: 0.05),
            OCRLine("原价 ¥20.80", x: 0.35, y: 0.26), OCRLine("立减优惠", x: 0.05, y: 0.32), OCRLine("-¥2.00", x: 0.8, y: 0.32),
            OCRLine("收款方", x: 0.05, y: 0.37), OCRLine("瑞幸咖啡", x: 0.7, y: 0.37)])
        XCTAssertTrue(r.isConfident, "\(r.problems)")
        XCTAssertEqual(r.amountMinor, 1880)
        XCTAssertEqual(r.merchant, "瑞幸咖啡")
        XCTAssertEqual(CategoryGuesser.guess(merchant: r.merchant, kind: r.kind, learned: [:]), "coffee")
    }

    func testApplePayHongKong() {
        let r = parser.parse([
            OCRLine("HK$63.00", x: 0.3, y: 0.15, height: 0.05), OCRLine("Cafe de Coral", x: 0.35, y: 0.21, height: 0.022),
            OCRLine("2026/12/7, 13:05", x: 0.35, y: 0.25), OCRLine("Status: Approved", x: 0.05, y: 0.35),
            OCRLine("Total", x: 0.05, y: 0.5), OCRLine("HK$63.00", x: 0.7, y: 0.5)])
        XCTAssertTrue(r.isConfident, "\(r.problems)")
        XCTAssertEqual(r.amountMinor, 6300)
        XCTAssertEqual(r.currency, .HKD)
        XCTAssertEqual(r.merchant, "Cafe de Coral")
    }

    func testUnclearPagesAsk() {
        let list = parser.parse([
            OCRLine("兰州拉面", y: 0.2), OCRLine("-25.00", x: 0.8, y: 0.2),
            OCRLine("滴滴出行", y: 0.3), OCRLine("-31.50", x: 0.8, y: 0.3)])
        XCTAssertFalse(list.isConfident)
        XCTAssertFalse(parser.parse([OCRLine("你好", y: 0.3), OCRLine("18:40", y: 0.02)]).isConfident)
        let pending = parser.parse([OCRLine("¥88.00", y: 0.2, height: 0.05), OCRLine("待支付", y: 0.3)])
        XCTAssertFalse(pending.isConfident)
        let noCurrency = parser.parse([OCRLine("-88.00", y: 0.2, height: 0.05)])
        XCTAssertFalse(noCurrency.isConfident)
        XCTAssertTrue(noCurrency.currencyUnknown)
        XCTAssertFalse(noCurrency.amountUnsure)
        XCTAssertTrue(list.amountUnsure)
        let unpaid = parser.parse([OCRLine("¥88.00", y: 0.2, height: 0.05), OCRLine("等待付款", y: 0.3), OCRLine("餘額 ¥100.00", y: 0.5)])
        XCTAssertEqual(unpaid.amountMinor, 8800)
        XCTAssertEqual(ReceiptParser.normalize("賬單管理 帳單 商戶全稱 支付獎勵"), "账单管理 账单 商户全称 支付奖励")
    }

    func testIncomeAndDollar() {
        let r = parser.parse([OCRLine("+200.00", y: 0.2, height: 0.05), OCRLine("零钱", y: 0.4)])
        XCTAssertEqual(r.kind, .income)
        var us = parser
        us.dollarMeans = .USD
        XCTAssertEqual(us.parse([OCRLine("$4.50", y: 0.2, height: 0.05)]).currency, .USD)
        XCTAssertEqual(parser.parse([OCRLine("$4.50", y: 0.2, height: 0.05)]).currency, .HKD)
    }

    // MARK: 预算
    func testPeriod() {
        let p = Period.containing(day(2026, 12, 7), startDay: 23, calendar: cal)
        XCTAssertEqual(p.start, day(2026, 11, 23, 0))
        XCTAssertEqual(p.end, day(2026, 12, 23, 0))
        XCTAssertEqual(Period.containing(day(2026, 12, 23, 0), startDay: 23, calendar: cal).start, day(2026, 12, 23, 0))
    }

    func testTodayBudget() {
        var d = AppData()
        d.settings.periodStartDay = 1
        d.settings.periodBudgetMinor = 310_000
        d.entries = [
            Entry(kind: .expense, amountMinor: 60_000, currency: .HKD, categoryID: "food", date: day(2026, 12, 3), source: .manual),
            Entry(kind: .expense, amountMinor: 5_000, currency: .HKD, categoryID: "food", date: day(2026, 12, 7, 9), source: .manual),
            Entry(kind: .expense, amountMinor: 757_900, currency: .HKD, categoryID: "home", date: day(2026, 12, 1), source: .manual),
            Entry(kind: .income, amountMinor: 999, currency: .HKD, categoryID: "food", date: day(2026, 12, 7), source: .manual)]
        let t = BudgetEngine.today(d, now: day(2026, 12, 7), calendar: cal)
        XCTAssertEqual(t.daysLeft, 25)
        XCTAssertEqual(t.limitMinor, 10_000)
        XCTAssertEqual(t.leftMinor, 5_000)

        d.settings.budgetMode = .fixed
        d.settings.workdayLimitMinor = 15_000
        d.settings.restdayLimitMinor = 12_500
        XCTAssertEqual(BudgetEngine.today(d, now: day(2026, 12, 7), calendar: cal).limitMinor, 15_000)
        XCTAssertEqual(BudgetEngine.today(d, now: day(2026, 12, 12), calendar: cal).limitMinor, 12_500)
        d.restOverrides["2026-12-07"] = true
        XCTAssertEqual(BudgetEngine.today(d, now: day(2026, 12, 7), calendar: cal).limitMinor, 12_500)
    }

    // MARK: 固定收支
    func testRecurringBackfillsOnce() {
        let r = Recurring(name: "房租", kind: .expense, amountMinor: 645_000, currency: .CNY, categoryID: "home",
                          day: 31, startDate: day(2027, 1, 15))
        let a = RecurringEngine.due([r], now: day(2027, 3, 30), calendar: cal)
        XCTAssertEqual(a.entries.map(\.date), [day(2027, 1, 31, 0), day(2027, 2, 28, 0)])
        XCTAssertTrue(RecurringEngine.due(a.rules, now: day(2027, 3, 30), calendar: cal).entries.isEmpty)
        XCTAssertEqual(RecurringEngine.due(a.rules, now: day(2027, 3, 31), calendar: cal).entries.count, 1)
    }

    func testRecurringSkipsDayBeforeStart() {
        let r = Recurring(name: "工资", kind: .income, amountMinor: 1, currency: .HKD, categoryID: "salary",
                          day: 1, startDate: day(2026, 12, 7))
        XCTAssertTrue(RecurringEngine.due([r], now: day(2026, 12, 20), calendar: cal).entries.isEmpty)
        XCTAssertEqual(RecurringEngine.due([r], now: day(2027, 1, 1), calendar: cal).entries.count, 1)
    }

    // MARK: 其他
    func testDuplicates() {
        let a = Entry(kind: .expense, amountMinor: 2500, currency: .CNY, merchant: "拉面", date: day(2026, 12, 7), source: .screenshot)
        var b = Entry(kind: .expense, amountMinor: 2500, currency: .CNY, merchant: "拉面", date: day(2026, 12, 7, 12, 2), source: .screenshot)
        XCTAssertNotNil(Duplicates.find(b, in: [a]))
        b.date = day(2026, 12, 7, 12, 4)
        XCTAssertNil(Duplicates.find(b, in: [a]))
    }

    func testRates() {
        XCTAssertEqual(Rates.fallback.convert(10_000, from: .HKD, to: .CNY), 8558)
        let ok = #"{"result":"success","rates":{"USD":1,"CNY":7,"HKD":7.8,"EUR":0.9,"GBP":0.8,"JPY":150}}"#
        XCTAssertNotNil(Rates.decode(Data(ok.utf8), now: day(2026, 12, 7)))
        XCTAssertNil(Rates.decode(Data(#"{"result":"success","rates":{"USD":1}}"#.utf8), now: day(2026, 12, 7)))
        let e = Entry(kind: .expense, amountMinor: 10_000, currency: .CNY, date: day(2026, 12, 7), source: .manual,
                      frozenRate: 1.2, frozenMain: .HKD)
        XCTAssertEqual(e.inMain(.HKD, rates: .fallback), 12_000)
    }

    func testPlanAndBackup() throws {
        let p = PlanBuilder.build(firstMonth: day(2026, 12, 7), count: 7, startCash: 1_850_000, monthlyCash: 550_000,
                                  startSaving: 0, monthlySaving: 150_000,
                                  keeping: [PlanMonth(id: "2027-01", targetCashMinor: 0, targetSavingMinor: 0, actualCashMinor: 5)],
                                  calendar: cal)
        XCTAssertEqual(p.first?.id, "2026-12")
        XCTAssertEqual(p.first?.targetCashMinor, 2_400_000)
        XCTAssertEqual(p.last?.targetCashMinor, 5_700_000)
        XCTAssertEqual(p[1].actualCashMinor, 5)

        var d = AppData()
        d.plan = p
        d.entries = [Entry(kind: .expense, amountMinor: 1, currency: .HKD, date: day(2026, 12, 7), source: .manual)]
        XCTAssertEqual(try Backup.decode(Backup.encode(d)), d)
        XCTAssertThrowsError(try Backup.decode(Data("x".utf8)))
        d.version = 2
        XCTAssertThrowsError(try Backup.decode(Backup.encode(d)))
    }

    // MARK: 交易列表
    func testRelativeDates() {
        let now = day(2026, 12, 9, 1, 12)
        func d(_ t: String) -> Date? { parser.relativeDate(t, now: now)?.date }
        XCTAssertEqual(d("昨日"), day(2026, 12, 8))
        XCTAssertEqual(d("昨天 18:32"), day(2026, 12, 8, 18, 32))
        XCTAssertEqual(d("今日"), now)
        XCTAssertEqual(d("星期一"), day(2026, 12, 7))
        XCTAssertEqual(d("星期三"), day(2026, 12, 2))
        XCTAssertEqual(d("Monday"), day(2026, 12, 7))
        XCTAssertEqual(d("12-07 18:32"), day(2026, 12, 7, 18, 32))
        XCTAssertEqual(d("12月30日"), day(2025, 12, 30))
        XCTAssertEqual(d("5/12/2026"), day(2026, 12, 5))
        XCTAssertEqual(d("3小时前"), now.addingTimeInterval(-10800))
        XCTAssertNil(d("巴士"))
        XCTAssertEqual(d("昨天 晚上8:26"), day(2026, 12, 8, 20, 26))
        XCTAssertEqual(d("Yesterday 8:26 PM"), day(2026, 12, 8, 20, 26))
        XCTAssertEqual(d("Mon 20:26"), day(2026, 12, 7, 20, 26))
        XCTAssertNil(d("Monster Cafe"))
        XCTAssertEqual(parser.stamp("昨天20:26", now: now), day(2026, 12, 8, 20, 26))
        XCTAssertNil(parser.stamp("每周一会员日 20:26", now: now))
        XCTAssertNil(parser.stamp("昨天", now: now))
        XCTAssertEqual(parser.stamp("星期—18:32", now: now), day(2026, 12, 7, 18, 32))
        XCTAssertNil(d("周大福"))
    }

    func testBalanceIsNotSpending() {
        let r = parser.parse([OCRLine("餘額", x: 0.08, y: 0.44), OCRLine("HK$93.20", x: 0.08, y: 0.47, height: 0.04)])
        XCTAssertFalse(r.isConfident)
    }

    func testBatchSkipsWhatIsAlreadyThere() {
        func e(_ m: Int, _ d: Int, _ name: String, dayOnly: Bool = true, channel: String? = "octopus") -> Entry {
            Entry(kind: .expense, amountMinor: m, currency: .HKD, merchant: name, date: day(2026, 12, d), source: .screenshot,
                  dayOnly: dayOnly ? true : nil, channel: channel)
        }
        let shot = [e(3800, 8, "巴士"), e(3800, 8, "巴士"), e(6300, 8, "八达通消费"), e(3800, 7, "巴士")]
        let first = BatchPlanner.split(shot, existing: [], calendar: cal)
        XCTAssertEqual(first.new.count, 4)
        XCTAssertTrue(BatchPlanner.split(shot, existing: first.new, calendar: cal).new.isEmpty)
        // 改过商家名也认得；只记过一笔时补另一笔；别的渠道同价的不算重复。
        XCTAssertEqual(BatchPlanner.split(shot, existing: [e(6300, 8, "午饭"), e(3800, 8, "巴士")], calendar: cal).new.count, 2)
        XCTAssertEqual(BatchPlanner.split([e(6300, 8, "八达通消费")], existing: [e(6300, 8, "别家", channel: "x")], calendar: cal).new.count, 1)
    }

    func testGuessedDateLooksBackAWeek() {
        let old = Entry(kind: .expense, amountMinor: 1954, currency: .CNY, merchant: "高德打车", date: day(2026, 12, 8, 7, 25), source: .screenshot)
        let new = Entry(kind: .expense, amountMinor: 1954, currency: .CNY, merchant: "打车", date: day(2026, 12, 10, 7, 23), source: .screenshot)
        XCTAssertNil(Duplicates.find(new, in: [old], calendar: cal))
        XCTAssertNotNil(Duplicates.find(new, in: [old], calendar: cal, dateGuessed: true))
    }

    func testOldBackupsStillOpen() throws {
        let old = Entry(kind: .expense, amountMinor: 1, currency: .HKD, date: day(2026, 12, 7), source: .manual)
        var d = AppData()
        d.entries = [old]
        let text = String(decoding: try Backup.encode(d), as: UTF8.self)
        XCTAssertFalse(text.contains("batchID"))
        XCTAssertEqual(try Backup.decode(Data(text.utf8)).entries, [old])
    }
}
