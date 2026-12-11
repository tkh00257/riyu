import Foundation
import SwiftUI
import LedgerCore

/// 所有账目都在这台手机的一个文件里。
@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var data = AppData()
    @Published var message: String?
    /// 原文件读不出来时只读，避免覆盖掉还可能救回来的账目。
    @Published private(set) var isLocked = false

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.locale = Locale(identifier: "zh_CN")
        return c
    }
    private let fileURL: URL
    private var isRefreshing = false

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("ledger.json")
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            data = Demo.data(calendar: calendar)
            isDemo = true
            return
        }
        #endif
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            data = try Backup.decode(Data(contentsOf: fileURL))
        } catch {
            isLocked = true
            message = "账目文件读取失败，已停止写入以免覆盖。可以在设置里导入备份恢复。"
        }
    }
    private var isDemo = false

    /// 改数据的唯一入口：先写盘成功，再更新界面。
    @discardableResult
    func update(_ change: (inout AppData) -> Void) -> Bool {
        guard !isLocked else {
            message = "账目文件有问题，暂时不能写入。请先在设置里导入备份。"
            return false
        }
        var next = data
        change(&next)
        return commit(next)
    }

    private func commit(_ next: AppData) -> Bool {
        if !isDemo {
            do {
                try Backup.encode(next).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                message = "保存失败：\(error.localizedDescription)"
                return false
            }
        }
        data = next
        return true
    }

    func restore(from raw: Data) {
        do {
            let next = try Backup.decode(raw)
            // 原文件先留一份，导错了还能找回。
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let old = fileURL.deletingLastPathComponent().appendingPathComponent("before-restore.json")
                try? FileManager.default.removeItem(at: old)
                try FileManager.default.copyItem(at: fileURL, to: old)
            }
            if commit(next) {
                isLocked = false
                message = "已恢复 \(next.entries.count) 笔账目"
            }
        } catch Backup.Failure.newerVersion {
            message = "这份备份来自更新的版本，请先更新 App"
        } catch {
            message = "这个文件不是有效的备份，账目没有改动"
        }
    }

    // MARK: 账目

    var parser: ReceiptParser {
        ReceiptParser(mainCurrency: data.settings.mainCurrency, dollarMeans: data.settings.dollarMeans, calendar: calendar)
    }

    private func frozen(_ entry: Entry) -> Entry {
        var e = entry
        let main = data.settings.mainCurrency
        if e.currency == main {
            e.frozenRate = nil
            e.frozenMain = nil
        } else {
            e.frozenRate = data.rates.rate(from: e.currency, to: main)
            e.frozenMain = main
        }
        return e
    }

    @discardableResult
    func add(_ entry: Entry) -> Bool {
        let e = frozen(entry)
        return update { $0.entries.append(e) }
    }

    @discardableResult
    func replace(_ entry: Entry) -> Bool {
        guard let i = data.entries.firstIndex(where: { $0.id == entry.id }) else { return false }
        let old = data.entries[i]
        var e = old.currency == entry.currency ? entry : frozen(entry)
        if e.date != old.date { e.dayOnly = nil }
        return update {
            $0.entries[i] = e
            if old.categoryID != e.categoryID, !e.merchant.isEmpty { $0.learned[e.merchant] = e.categoryID }
        }
    }

    func delete(_ ids: Set<UUID>) {
        update { $0.entries.removeAll { ids.contains($0.id) } }
    }

    func entry(from r: ParsedReceipt, now: Date = Date()) -> Entry {
        // 识别出的时间在未来就不采用。
        let date = r.date.flatMap { $0 <= now.addingTimeInterval(300) ? $0 : nil } ?? now
        return Entry(kind: r.kind, amountMinor: r.amountMinor ?? 0, currency: r.currency, merchant: r.merchant,
                     categoryID: CategoryGuesser.guess(merchant: r.merchant, kind: r.kind, learned: data.learned),
                     date: date, source: .screenshot)
    }

    func entries(from list: ParsedList, currency: Currency? = nil) -> (new: [Entry], seen: [Entry]) {
        let all = list.rows.map { r in
            Entry(kind: r.kind, amountMinor: r.amountMinor,
                  currency: list.currencyUnknown ? (currency ?? r.currency) : r.currency, merchant: r.merchant,
                  categoryID: CategoryGuesser.guess(merchant: r.merchant, kind: r.kind, learned: data.learned, detail: r.detail),
                  date: r.date, source: .screenshot, dayOnly: r.dayOnly ? true : nil, channel: list.channel)
        }
        return BatchPlanner.split(all, existing: data.entries, calendar: calendar)
    }

    @discardableResult
    func addBatch(_ entries: [Entry]) -> Bool {
        let id = UUID()
        let ready = entries.map { e -> Entry in
            var e = frozen(e)
            e.batchID = id
            return e
        }
        guard update({ $0.entries.append(contentsOf: ready) }) else { return false }
        UserDefaults.standard.set(id.uuidString, forKey: "lastBatch")
        UserDefaults.standard.set(Date(), forKey: "lastBatchAt")
        return true
    }

    /// 一天之内可以把上一次批量记的整批撤销。
    var lastBatch: [Entry] {
        guard let s = UserDefaults.standard.string(forKey: "lastBatch"), let id = UUID(uuidString: s),
              let at = UserDefaults.standard.object(forKey: "lastBatchAt") as? Date, Date().timeIntervalSince(at) < 86400 else { return [] }
        return data.entries.filter { $0.batchID == id }
    }

    func category(_ id: String) -> LedgerCore.Category {
        data.categories.first { $0.id == id }
            ?? LedgerCore.Category(id: id, name: "其他", icon: "circle.grid.2x2", countsInDaily: true)
    }

    func money(_ e: Entry) -> Int { e.inMain(data.settings.mainCurrency, rates: data.rates) }

    // MARK: 打开 App 时

    func wake() async {
        postRecurring()
        await refreshRates(force: false)
    }

    func postRecurring() {
        guard !isLocked else { return }
        let r = RecurringEngine.due(data.recurring, now: Date(), calendar: calendar)
        guard !r.entries.isEmpty else { return }
        let new = r.entries.map(frozen)
        update {
            $0.entries.append(contentsOf: new)
            $0.recurring = r.rules
        }
    }

    func refreshRates(force: Bool) async {
        guard !isRefreshing, !isLocked, !isDemo else { return }
        if !force, let t = data.rates.updatedAt, calendar.isDateInToday(t) { return }
        isRefreshing = true
        defer { isRefreshing = false }
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else { return }
        do {
            let (raw, _) = try await URLSession.shared.data(from: url)
            guard let rates = Rates.decode(raw, now: Date()) else {
                if force { message = "汇率返回的数据不完整，继续用上次的" }
                return
            }
            update { $0.rates = rates }
        } catch {
            if force { message = "没连上网，继续用上次的汇率" }
        }
    }
}

#if DEBUG
/// 只给云端截图用，正式安装包里没有。
enum Demo {
    static func data(calendar cal: Calendar) -> AppData {
        var d = AppData()
        let now = Date()
        d.settings.periodBudgetMinor = 440_000
        d.settings.workdayLimitMinor = 15_000
        d.settings.restdayLimitMinor = 12_500
        func e(_ minutes: Int, _ m: Int, _ c: Currency, _ name: String, _ cat: String, _ s: EntrySource = .screenshot) -> Entry {
            Entry(kind: .expense, amountMinor: m, currency: c, merchant: name, categoryID: cat,
                  date: now.addingTimeInterval(Double(-minutes * 60)), source: s)
        }
        d.entries = [e(1, 2500, .CNY, "示例面馆", "food"), e(3, 3800, .HKD, "示例咖啡", "coffee"),
                     e(1500, 6300, .HKD, "示例茶餐厅", "food"), e(1600, 5500, .HKD, "跨境巴士", "commute"),
                     e(3000, 12900, .CNY, "示例超市", "shopping", .manual)]
        // 前几个月的账，给统计页的图用。
        for (back, total) in [(5, 520_000), (4, 610_000), (3, 480_000), (2, 705_000), (1, 590_000)] {
            guard let day = cal.date(byAdding: .month, value: -back, to: now) else { continue }
            d.entries.append(Entry(kind: .expense, amountMinor: 500_000, currency: .HKD, merchant: "房租", categoryID: "home",
                                   date: day, source: .recurring))
            d.entries.append(Entry(kind: .expense, amountMinor: total - 500_000, currency: .HKD, merchant: "示例餐厅",
                                   categoryID: "food", date: day, source: .manual))
        }
        d.balance = Balance(amountMinor: 3_200_000, currency: .HKD, setAt: now.addingTimeInterval(-2 * 86400))
        d.recurring = [Recurring(name: "房租", kind: .expense, amountMinor: 500_000, currency: .CNY, categoryID: "home",
                                 day: 1, startDate: now)]
        d.plan = PlanBuilder.build(firstMonth: now, count: 6, startCash: 1_000_000, monthlyCash: 300_000,
                                   startSaving: 0, monthlySaving: 100_000, keeping: [], calendar: cal)
        d.plan[0].actualCashMinor = 1_260_000
        return d
    }
}
#endif
