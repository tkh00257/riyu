import AppIntents
import Foundation
import LedgerCore

enum KindOption: String, AppEnum {
    case expense, income
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "收支"
    static var caseDisplayRepresentations: [KindOption: DisplayRepresentation] = [.expense: "支出", .income: "收入"]
}

enum CurrencyOption: String, AppEnum {
    case HKD, CNY, USD, EUR, GBP, JPY
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "币种"
    static var caseDisplayRepresentations: [CurrencyOption: DisplayRepresentation] = [
        .HKD: "港币", .CNY: "人民币", .USD: "美元", .EUR: "欧元", .GBP: "英镑", .JPY: "日元"
    ]
}

/// 快捷指令里的动作：截屏 → 识别截图记账。认得清就直接记，认不清才问。
struct RecordScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "识别截图记账"
    static var description = IntentDescription("从付款页截图里认出金额、商家和币种并记下。认不清时才会问你。")
    static var openAppWhenRun = false

    @Parameter(title: "截图", supportedTypeIdentifiers: ["public.image"])
    var image: IntentFile

    @Parameter(title: "金额")
    var amount: Double?

    @Parameter(title: "币种")
    var currency: CurrencyOption?

    @Parameter(title: "收支")
    var kind: KindOption?

    static var parameterSummary: some ParameterSummary {
        Summary("识别\(\.$image)并记账")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = Store.shared
        let lines = try await OCR.lines(from: image.data)
        if let list = store.parser.parseList(lines, now: Date()) {
            return .result(value: try await record(list, store))
        }
        var receipt = store.parser.parse(lines)

        let why = receipt.problems.joined(separator: "，")
        if receipt.amountUnsure {
            let guess = receipt.amountMinor.map { "，看到的是 \(Money.plain($0))" } ?? ""
            amount = try await $amount.requestValue(IntentDialog(stringLiteral: "\(why)\(guess)。这笔是多少钱？"))
            guard let v = amount, v > 0, v < 100_000_000 else { throw RecordError.badAmount }
            receipt.amountMinor = Int((v * 100).rounded())
            kind = try await $kind.requestValue(IntentDialog(stringLiteral: "支出还是收入？"))
            if let k = kind.flatMap({ EntryKind(rawValue: $0.rawValue) }) { receipt.kind = k }
        }
        if receipt.currencyUnknown || receipt.amountUnsure {
            let shown = receipt.amountMinor.map(Money.plain) ?? ""
            currency = try await $currency.requestValue(IntentDialog(stringLiteral: "\(shown) 是哪种货币？"))
            if let c = currency.flatMap({ Currency(rawValue: $0.rawValue) }) { receipt.currency = c }
        }

        let entry = store.entry(from: receipt)
        let shown = Money.format(entry.amountMinor, entry.currency)
        if Duplicates.find(entry, in: store.data.entries, calendar: store.calendar, dateGuessed: receipt.dateGuessed) != nil {
            try await requestConfirmation(
                result: .result(dialog: IntentDialog(stringLiteral: "最近记过一笔 \(shown)，还要再记一次吗？")))
        }
        guard store.add(entry) else { throw RecordError.notSaved }

        let name = entry.merchant.isEmpty ? store.category(entry.categoryID).name : entry.merchant
        let verb = entry.kind == .income ? "收入" : "支出"
        let b = BudgetEngine.today(store.data, now: Date(), calendar: store.calendar)
        let left = b.isConfigured ? "，今天还能花 \(Money.format(b.leftMinor, store.data.settings.mainCurrency, cents: false))" : ""
        // 记的是以前的账单时说明日期，免得在“今天”里找不到。
        let day = store.calendar.isDateInToday(entry.date) ? "" : "（记在 \(Days.key(entry.date, store.calendar))）"
        return .result(value: "已记\(verb) \(shown) · \(name)\(day)\(left)")
    }

    /// 交易列表：新的一次记完，记过的跳过。
    @MainActor
    private func record(_ list: ParsedList, _ store: Store) async throws -> String {
        var chosen: Currency?
        if list.currencyUnknown {
            currency = try await $currency.requestValue(IntentDialog(stringLiteral: "这些账是哪种货币？"))
            chosen = currency.flatMap { Currency(rawValue: $0.rawValue) }
        }
        let (new, seen) = store.entries(from: list, currency: chosen)
        var notes: [String] = []
        if !seen.isEmpty { notes.append("\(seen.count) 笔记过了") }
        if list.transfers > 0 { notes.append("增值等 \(list.transfers) 笔不算消费") }
        if list.incomplete > 0 { notes.append("\(list.incomplete) 笔没显示完整，滑一下再敲") }
        let tail = notes.isEmpty ? "" : "（\(notes.joined(separator: "，"))）"
        guard !new.isEmpty else { return "没有新的账\(tail)" }
        guard store.addBatch(new) else { throw RecordError.notSaved }
        if new.count == 1, let e = new.first {
            let name = e.merchant.isEmpty ? store.category(e.categoryID).name : e.merchant
            let day = store.calendar.isDateInToday(e.date) ? "" : "（记在 \(Days.key(e.date, store.calendar))）"
            return "已记\(e.kind == .income ? "收入" : "支出") \(Money.format(e.amountMinor, e.currency)) · \(name)\(day)\(tail)"
        }
        let spent = new.filter { $0.kind == .expense }.reduce(0) { $0 + store.money($1) }
        return "已记 \(new.count) 笔，支出共 \(Money.format(spent, store.data.settings.mainCurrency))\(tail)"
    }
}

enum RecordError: Error, CustomLocalizedStringResourceConvertible {
    case badAmount, notSaved
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .badAmount: return "金额不对，这笔没有记"
        case .notSaved: return "没保存成功，请打开日余看看原因"
        }
    }
}
