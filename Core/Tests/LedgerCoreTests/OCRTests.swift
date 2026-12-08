#if os(macOS)
import AppKit
import XCTest
@testable import LedgerCore

/// 画几张仿账单版式的图（商家是编的），走真实的文字识别再解析。
final class OCRTests: XCTestCase {
    struct T {
        var s: String, x: CGFloat, y: CGFloat, size: CGFloat
        var centered = false
        init(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, centered: Bool = false) {
            self.s = s; self.x = x; self.y = y; self.size = size; self.centered = centered
        }
    }

    func render(_ items: [T], dark: Bool = false) throws -> Data {
        let w = 1179, h = 2556
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (dark ? NSColor.black : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        for t in items {
            let a = NSAttributedString(string: t.s, attributes: [
                .font: NSFont.systemFont(ofSize: t.size, weight: t.size > 80 ? .semibold : .regular),
                .foregroundColor: dark ? NSColor.white : NSColor.black])
            let sz = a.size()
            a.draw(at: NSPoint(x: t.centered ? (CGFloat(w) - sz.width) / 2 : t.x, y: CGFloat(h) - t.y - sz.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func parse(_ name: String, _ items: [T], dark: Bool = false) throws -> ParsedReceipt {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let lines = try OCR.recognize(render(items, dark: dark))
        let r = ReceiptParser(mainCurrency: .HKD, dollarMeans: .HKD, calendar: cal).parse(lines)
        log("OCRCASE \(name): \(lines.map(\.text)) => \(r.kind) \(r.amountMinor ?? -1) \(r.currency) [\(r.merchant)] \(r.problems)")
        return r
    }

    func check(_ name: String, _ items: [T], dark: Bool = false, _ minor: Int, _ c: Currency, _ merchant: String,
               kind: EntryKind = .expense) throws {
        let r = try parse(name, items, dark: dark)
        XCTAssertEqual(r.amountMinor, minor, name)
        XCTAssertEqual(r.currency, c, name)
        XCTAssertEqual(r.kind, kind, name)
        XCTAssertEqual(r.merchant, merchant, name)
        XCTAssertTrue(r.isConfident, "\(name) \(r.problems)")
    }

    /// 标准输出在云端会丢，写到标准错误。
    func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

    let bar = [T("9:41", 130, 55, 48)]

    func wechatDetail() -> [T] {
        bar + [T("账单详情", 0, 170, 50, centered: true), T("山城小面馆", 0, 480, 50, centered: true),
               T("-25.00", 0, 570, 120, centered: true),
               T("当前状态", 60, 850, 42), T("支付成功", 340, 850, 42),
               T("支付时间", 60, 940, 42), T("2026年12月7日 18:32:10", 340, 940, 42),
               T("商品", 60, 1030, 42), T("收款码收款", 340, 1030, 42),
               T("支付方式", 60, 1120, 42), T("零钱", 340, 1120, 42),
               T("交易单号", 60, 1210, 42), T("4200002912202612071234567890", 340, 1210, 38)]
    }

    func testWeChatDetail() throws {
        try check("微信详情", wechatDetail(), 2500, .CNY, "山城小面馆")
        try check("微信详情深色", wechatDetail(), dark: true, 2500, .CNY, "山城小面馆")
    }

    func testPaySuccess() throws {
        try check("付款成功", bar + [
            T("支付成功", 0, 260, 54, centered: true), T("¥18.80", 0, 400, 130, centered: true),
            T("原价", 60, 700, 42), T("¥20.80", 950, 700, 42),
            T("立减优惠", 60, 790, 42), T("-¥2.00", 950, 790, 42),
            T("收款方", 60, 880, 42), T("晨光咖啡", 930, 880, 42), T("完成", 0, 2200, 50, centered: true)],
                  1880, .CNY, "晨光咖啡")
    }

    func testAlipayDetail() throws {
        try check("支付宝详情", bar + [
            T("账单详情", 0, 170, 50, centered: true), T("绿叶便利店", 0, 400, 48, centered: true),
            T("-1,234.50", 0, 490, 110, centered: true), T("交易成功", 0, 650, 42, centered: true),
            T("支付时间", 60, 850, 42), T("2026-12-07 08:15:30", 640, 850, 42),
            T("付款方式", 60, 940, 42), T("余额宝", 990, 940, 42),
            T("商品说明", 60, 1030, 42), T("早餐", 1030, 1030, 42),
            T("收单机构", 60, 1120, 42), T("某某支付有限公司", 780, 1120, 42)],
                  123450, .CNY, "绿叶便利店")
    }

    /// 繁体界面的支付宝：没有货币符号、银行卡付款、页面上有两个时间。
    func testAlipayTraditional() throws {
        let items = bar + [
            T("賬單詳情", 0, 200, 42, centered: true), T("全部賬單", 960, 200, 42), T("聯繫商家", 980, 425, 36),
            T("晨星打车", 0, 525, 44, centered: true), T("-19.54", 0, 610, 96, centered: true),
            T("自動扣款成功", 0, 742, 44, centered: true),
            T("管理免密支付", 75, 880, 40), T("晨星打车免密支付", 366, 880, 40),
            T("乘車時間", 75, 1016, 40), T("2026-12-08 07:03:50", 366, 1016, 40),
            T("付款方式", 75, 1116, 40), T("某某銀行儲蓄卡(0000)", 366, 1116, 40),
            T("商品說明", 75, 1296, 40), T("晨星打车订单", 366, 1296, 40),
            T("支付時間", 75, 1494, 40), T("2026–12–08 07:25:27", 366, 1494, 40),
            T("支付獎勵", 75, 1594, 40), T("立即领取10积分", 432, 1604, 40),
            T("賬單管理", 75, 2126, 46), T("賬單分類", 75, 2256, 40), T("交通出行", 900, 2256, 40)]
        try check("支付宝繁体", items, 1954, .CNY, "晨星打车")
        let r = try parse("支付宝繁体", items)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        XCTAssertEqual(r.date, cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 7, minute: 25, second: 27)))
        XCTAssertEqual(CategoryGuesser.guess(merchant: r.merchant, kind: r.kind, learned: [:]), "taxi")
    }

    func testWeChatTraditional() throws {
        try check("微信繁体", bar + [
            T("帳單詳情", 0, 170, 50, centered: true), T("山城小面馆", 0, 480, 50, centered: true),
            T("-25.00", 0, 570, 120, centered: true),
            T("目前狀態", 60, 850, 42), T("支付成功", 340, 850, 42),
            T("支付時間", 60, 940, 42), T("2026年12月7日 18:32:10", 340, 940, 42),
            T("商戶全稱", 60, 1030, 42), T("某某餐饮店", 340, 1030, 42),
            T("交易單號", 60, 1120, 42), T("4200002912202612071234567890", 340, 1120, 38)], 2500, .CNY, "山城小面馆")
    }

    func testApplePayHongKong() throws {
        try check("ApplePay港币", bar + [
            T("HK$63.00", 0, 330, 130, centered: true), T("Harbour Noodle", 0, 500, 50, centered: true),
            T("7/12/2026, 1:05 PM", 0, 580, 42, centered: true),
            T("Status: Approved", 60, 800, 46), T("Total", 60, 1000, 46), T("HK$63.00", 900, 1000, 46)],
                  6300, .HKD, "Harbour Noodle")
    }

    func testIncome() throws {
        try check("收款", bar + [
            T("账单详情", 0, 170, 50, centered: true), T("微信转账", 0, 480, 50, centered: true), T("+200.00", 0, 570, 120, centered: true),
            T("当前状态", 60, 850, 42), T("已存入零钱", 340, 850, 42)],
                  20000, .CNY, "微信转账", kind: .income)
    }

    func testListAsks() throws {
        let r = try parse("账单列表", bar + [
            T("账单", 0, 170, 50, centered: true),
            T("山城小面馆", 200, 500, 46), T("-25.00", 950, 500, 46), T("12月7日 18:32", 200, 570, 36),
            T("晨光咖啡", 200, 700, 46), T("-18.80", 950, 700, 46), T("12月7日 09:10", 200, 770, 36)])
        XCTAssertFalse(r.isConfident)
    }

    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }
    /// 2026-12-09 01:12，星期三
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 1, minute: 12))! }
    func day(_ d: Int, _ h: Int = 12, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    func list(_ name: String, _ items: [T], dark: Bool = false) throws -> ParsedList? {
        let lines = try OCR.recognize(render(items, dark: dark))
        let r = ReceiptParser(mainCurrency: .HKD, dollarMeans: .HKD, calendar: cal).parseList(lines, now: now)
        log("OCRCASE \(name): \(lines.map { "\($0.text)@\(($0.x * 100).rounded() / 100),\(($0.y * 1000).rounded() / 1000)" }) => \(String(describing: r))")
        return r
    }

    func testOctopusList() throws {
        let items = bar + [
            T("八達通 Octopus", 105, 385, 56), T("餘額", 97, 1112, 44), T("HK$93.20", 97, 1170, 78), T("增值", 955, 1140, 46),
            T("最新交易", 97, 1370, 58),
            T("九龍尖沙咀", 235, 1508, 46), T("HK$38.00", 852, 1508, 44), T("巴士", 235, 1568, 40), T("昨日", 235, 1616, 40),
            T("消費", 235, 1736, 46), T("HK$63.00", 852, 1736, 44), T("昨日", 235, 1794, 40),
            T("增值", 235, 1915, 46), T("+HK$200.00", 800, 1915, 44), T("昨日", 235, 1973, 40),
            T("广东省深圳市", 235, 2093, 46), T("HK$25.00", 852, 2093, 44), T("巴士", 235, 2152, 40), T("昨日", 235, 2200, 40),
            T("九龍尖沙咀", 235, 2320, 46), T("HK$38.00", 852, 2320, 44), T("巴士", 235, 2380, 40), T("星期一", 235, 2428, 40)]
        let r = try XCTUnwrap(list("八达通列表", items, dark: true))
        XCTAssertEqual(r.rows.map(\.amountMinor), [3800, 6300, 2500, 3800])
        XCTAssertEqual(r.rows.map(\.merchant), ["巴士 · 九龍尖沙咀", "八达通消费", "巴士 · 广东省深圳市", "巴士 · 九龍尖沙咀"])
        XCTAssertEqual(r.rows.map(\.date), [day(8), day(8), day(8), day(7)])
        XCTAssertTrue(r.rows.allSatisfy { $0.dayOnly && $0.currency == .HKD && $0.kind == .expense })
        XCTAssertEqual(r.transfers, 1)
        XCTAssertEqual(r.rows.map { CategoryGuesser.guess(merchant: $0.merchant, kind: $0.kind, learned: [:], detail: $0.detail) },
                       ["commute", "other", "commute", "commute"])
    }

    func testWeChatList() throws {
        let r = try XCTUnwrap(list("微信列表", bar + [
            T("账单", 0, 170, 50, centered: true),
            T("山城小面馆", 200, 500, 46), T("-25.00", 950, 500, 46), T("12月7日 18:32", 200, 570, 36),
            T("晨光咖啡", 200, 700, 46), T("-18.80", 950, 700, 46), T("12月7日 09:10", 200, 770, 36)]))
        XCTAssertEqual(r.rows.map(\.merchant), ["山城小面馆", "晨光咖啡"])
        XCTAssertEqual(r.rows.map(\.date), [day(7, 18, 32), day(7, 9, 10)])
        XCTAssertTrue(r.rows.allSatisfy { $0.currency == .CNY && !$0.dayOnly })
    }

    func testRidePage() throws {
        let items = bar + [
            T("厉害极了！本单节省", 44, 712, 42), T("3.15", 388, 696, 68), T("元", 524, 718, 38),
            T("行程结束 | 全程6.57公里，13分钟", 55, 850, 42),
            T("07:10", 84, 960, 34), T("某某小区东北侧", 197, 960, 34), T("07:23", 84, 1018, 34), T("某某口岸落客点", 197, 1018, 34),
            T("19.54", 50, 1140, 92), T("元", 256, 1188, 28), T("优惠3.15元", 294, 1186, 32), T("费用说明", 985, 1186, 34),
            T("开发票", 132, 1280, 34), T("联系客服", 370, 1280, 34), T("联系司机", 623, 1280, 34),
            T("活动专区", 55, 1436, 44), T("天天有优惠", 93, 1634, 40)]
        let lines = try OCR.recognize(render(items))
        let p = ReceiptParser(mainCurrency: .HKD, dollarMeans: .HKD, calendar: cal)
        let r = p.parse(lines, now: now)
        log("OCRCASE 行程页: \(lines) => \(r) \(p.candidates(lines))")
        XCTAssertNil(p.parseList(lines, now: now))
        XCTAssertEqual(r.amountMinor, 1954)
        XCTAssertEqual(r.currency, .CNY)
        XCTAssertEqual(r.merchant, "打车")
        XCTAssertEqual(r.date, day(8, 7, 23))
        XCTAssertTrue(r.dateGuessed)
        XCTAssertTrue(r.isConfident, "\(r.problems)")
    }

    func testDetailPagesAreNotLists() throws {
        XCTAssertNil(try list("微信详情不是列表", wechatDetail()))
    }

    /// 微信支付消息页：上面一张卡片被切掉，中间一笔，下面是无关通知。
    func testWeChatFeed() throws {
        let cut = bar + [
            T("Weixin Pay", 0, 180, 46, centered: true),
            T("优惠名称", 116, 355, 38), T("WeChat港幣錢包立減", 370, 355, 38),
            T("优惠价值", 116, 425, 38), T("1.08元立减", 370, 425, 38),
            T("累计节省", 116, 495, 38), T("使用微信支付累计节省¥3.19", 370, 495, 38),
            T("查看我的优惠", 116, 660, 38), T("昨天 20:26", 0, 828, 36, centered: true),
            T("某某游戏厅", 202, 965, 38), T("使用餘額支付", 0, 1175, 38, centered: true),
            T("¥ 4.90", 0, 1265, 96, centered: true), T("賬單詳情 >", 0, 1435, 36, centered: true),
            T("昨天 23:59", 0, 1658, 36, centered: true), T("微信支付分", 210, 1795, 40),
            T("「先享后付」服务启用通知", 116, 1960, 44), T("服务商家", 124, 2080, 38), T("某某充电", 350, 2080, 38),
            T("付款方式", 124, 2240, 38), T("优先从零钱自动支付", 350, 2240, 38),
            T("我的賬單", 230, 2380, 38), T("付款服務", 580, 2380, 38), T("優惠", 970, 2380, 38)]
        let r = try XCTUnwrap(list("微信消息页", cut, dark: true))
        XCTAssertEqual(r.rows.map(\.amountMinor), [490])
        XCTAssertEqual(r.rows.map(\.merchant), ["某某游戏厅"])
        XCTAssertEqual(r.rows.map(\.date), [day(8, 20, 26)])
        XCTAssertEqual(r.rows.map(\.currency), [.CNY])
        XCTAssertEqual(r.rows.map(\.kind), [.expense])
    }

    func testWeChatFeedWithTwoCards() throws {
        let r = try XCTUnwrap(list("微信消息页两笔", bar + [
            T("微信支付", 0, 180, 46, centered: true),
            T("星期一 18:32", 0, 400, 36, centered: true),
            T("山城小面馆", 202, 520, 38), T("使用零钱支付", 0, 720, 38, centered: true),
            T("¥25.00", 0, 810, 96, centered: true), T("账单详情", 0, 980, 36, centered: true),
            T("00:40", 0, 1250, 36, centered: true),
            T("晨光咖啡", 202, 1370, 38), T("使用零钱支付", 0, 1570, 38, centered: true),
            T("¥18.80", 0, 1660, 96, centered: true), T("账单详情", 0, 1830, 36, centered: true)]))
        XCTAssertEqual(r.rows.map(\.amountMinor), [2500, 1880])
        XCTAssertEqual(r.rows.map(\.merchant), ["山城小面馆", "晨光咖啡"])
        XCTAssertEqual(r.rows.map(\.date), [day(7, 18, 32), day(9, 0, 40)])
    }
}
#endif
