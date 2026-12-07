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
        print("OCRCASE \(name): \(lines.map(\.text)) => \(r.kind) \(r.amountMinor ?? -1) \(r.currency) [\(r.merchant)] \(r.problems)")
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
}
#endif
