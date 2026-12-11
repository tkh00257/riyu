import XCTest
@testable import LedgerCore

final class StatsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        c.locale = Locale(identifier: "zh_CN")
        return c
    }()
    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))!
    }
    func spend(_ minor: Int, _ date: Date, _ cat: String = "food", _ c: Currency = .HKD,
               _ kind: EntryKind = .expense, _ source: EntrySource = .manual) -> Entry {
        Entry(kind: kind, amountMinor: minor, currency: c, categoryID: cat, date: date, source: source)
    }
    var data: AppData {
        var d = AppData()
        d.rates = Rates(perUSD: ["USD": 1, "CNY": 7, "HKD": 7.8, "EUR": 1, "GBP": 1, "JPY": 150], updatedAt: nil)
        return d
    }

    func testTodayAndMonthCountEveryExpense() {
        var d = data
        let now = day(2026, 12, 11, 15)
        var cny = spend(1000, day(2026, 12, 11, 9), "food", .CNY)
        cny.frozenRate = 1.1
        cny.frozenMain = .HKD
        d.entries = [
            cny,                                                        // 今天，按记账时汇率 11.00
            spend(500_000, day(2026, 12, 1, 0), "home", .HKD, .expense, .recurring), // 房租也算
            spend(2000, day(2026, 12, 10)),                             // 本月昨天
            spend(9000, day(2026, 12, 11, 10), "salary", .HKD, .income),// 收入不算
            spend(3000, day(2026, 11, 30, 23, 59)),                     // 上个月
            spend(4000, day(2027, 1, 1, 0))                             // 下个月
        ]
        XCTAssertEqual(Stats.spentToday(d, now: now, calendar: cal), 1100)
        XCTAssertEqual(Stats.spentThisMonth(d, now: now, calendar: cal), 1100 + 500_000 + 2000)
    }

    func testMonthsListsEmptyMonthsInOrder() {
        var d = data
        d.entries = [spend(1000, day(2026, 10, 5)), spend(2500, day(2026, 12, 2)), spend(500, day(2026, 12, 3)),
                     spend(7000, day(2026, 12, 3), "salary", .HKD, .income), spend(999, day(2026, 8, 31))]
        let m = Stats.months(d, count: 3, now: day(2026, 12, 11), calendar: cal)
        XCTAssertEqual(m.map(\.id), ["2026-10", "2026-11", "2026-12"])
        XCTAssertEqual(m.map(\.month), [10, 11, 12])
        XCTAssertEqual(m.map(\.expenseMinor), [1000, 0, 3000])
        XCTAssertEqual(m[2].incomeMinor, 7000)
    }

    func testMonthsAcrossNewYear() {
        let m = Stats.months(data, count: 12, now: day(2027, 2, 1), calendar: cal)
        XCTAssertEqual(m.count, 12)
        XCTAssertEqual(m.first?.id, "2026-03")
        XCTAssertEqual(m.last?.id, "2027-02")
        XCTAssertEqual(Set(m.map(\.month)).count, 12)
    }

    func testByCategory() {
        var d = data
        d.entries = [spend(1000, day(2026, 12, 2), "food"), spend(3000, day(2026, 12, 3), "taxi"),
                     spend(500, day(2026, 12, 4), "food"), spend(8000, day(2026, 11, 4), "fun")]
        let r = Stats.byCategory(d, month: day(2026, 12, 20), calendar: cal)
        XCTAssertEqual(r.map(\.categoryID), ["taxi", "food"])
        XCTAssertEqual(r.map(\.minor), [3000, 1500])
    }

    func testBalanceFollowsEntriesAfterItWasSet() {
        var d = data
        XCTAssertNil(Stats.balance(d))
        let setAt = day(2026, 12, 10, 12)
        d.balance = Balance(amountMinor: 1_000_000, currency: .HKD, setAt: setAt)
        d.entries = [
            spend(5000, day(2026, 12, 10, 11)),                          // 填之前的，已经算在余额里
            spend(2000, day(2026, 12, 10, 13)),
            spend(700, day(2026, 12, 11), "food", .CNY),                 // ¥7 ≈ HK$7.80
            spend(30_000, day(2026, 12, 11), "salary", .HKD, .income)
        ]
        XCTAssertEqual(Stats.balance(d), 1_000_000 - 2000 - 780 + 30_000)
        d.settings.mainCurrency = .CNY                                   // 换主货币也能换算
        let r = d.rates
        XCTAssertEqual(Stats.balance(d), r.convert(1_000_000, from: .HKD, to: .CNY) - r.convert(2000, from: .HKD, to: .CNY)
                       - 700 + r.convert(30_000, from: .HKD, to: .CNY))
    }

    func testBalanceSurvivesBackupAndOldFilesStillOpen() throws {
        var d = AppData()
        d.balance = Balance(amountMinor: 123_45, currency: .CNY, setAt: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(try Backup.decode(Backup.encode(d)).balance, d.balance)

        let old = try JSONSerialization.jsonObject(with: Backup.encode(AppData())) as! [String: Any]
        XCTAssertNil(old["balance"])
        let reread = try Backup.decode(JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(reread.balance)
    }

    func testSamePeriodLastMonth() {
        var d = data
        d.entries = [spend(1000, day(2026, 11, 3)), spend(2000, day(2026, 11, 11, 14)),
                     spend(4000, day(2026, 11, 11, 16)),      // 比“此刻”晚，不算
                     spend(8000, day(2026, 11, 25)), spend(500, day(2026, 12, 2))]
        XCTAssertEqual(Stats.spentSamePeriodLastMonth(d, now: day(2026, 12, 11, 15), calendar: cal), 3000)
        // 3 月 31 日对的是 2 月底，整个 2 月都算
        d.entries = [spend(1000, day(2027, 2, 1)), spend(2000, day(2027, 2, 28, 20)), spend(300, day(2027, 3, 1))]
        XCTAssertEqual(Stats.spentSamePeriodLastMonth(d, now: day(2027, 3, 31, 23), calendar: cal), 3000)
    }
}
