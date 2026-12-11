import Foundation

public enum Currency: String, Codable, CaseIterable, Identifiable, Sendable {
    case HKD, CNY, USD, EUR, GBP, JPY
    public var id: String { rawValue }
    public var symbol: String {
        switch self {
        case .HKD: return "HK$"
        case .CNY: return "¥"
        case .USD: return "US$"
        case .EUR: return "€"
        case .GBP: return "£"
        case .JPY: return "JP¥"
        }
    }
    public var name: String {
        switch self {
        case .HKD: return "港币"
        case .CNY: return "人民币"
        case .USD: return "美元"
        case .EUR: return "欧元"
        case .GBP: return "英镑"
        case .JPY: return "日元"
        }
    }
}

public enum EntryKind: String, Codable, CaseIterable, Sendable {
    case expense, income
}

public enum EntrySource: String, Codable, Sendable {
    case screenshot, manual, recurring
}

/// 金额一律用“分”存整数，避免小数误差。
public struct Entry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: EntryKind
    public var amountMinor: Int
    public var currency: Currency
    public var merchant: String
    public var categoryID: String
    public var date: Date
    public var source: EntrySource
    public var note: String
    public var recurringID: UUID?
    /// 记账当天的汇率（1 单位原币 = 多少主货币），旧账不会随汇率变动。
    public var frozenRate: Double?
    public var frozenMain: Currency?
    /// 以下三项 1.2 新增，旧账目里没有。
    /// 只知道哪一天，不知道几点。
    public var dayOnly: Bool?
    /// 从哪种列表来的，例如 octopus。
    public var channel: String?
    /// 同一次批量记下的，方便一起撤销。
    public var batchID: UUID?

    public init(id: UUID = UUID(), kind: EntryKind, amountMinor: Int, currency: Currency,
                merchant: String = "", categoryID: String = "other", date: Date,
                source: EntrySource, note: String = "", recurringID: UUID? = nil,
                frozenRate: Double? = nil, frozenMain: Currency? = nil,
                dayOnly: Bool? = nil, channel: String? = nil, batchID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.amountMinor = amountMinor
        self.currency = currency
        self.merchant = merchant
        self.categoryID = categoryID
        self.date = date
        self.source = source
        self.note = note
        self.recurringID = recurringID
        self.frozenRate = frozenRate
        self.frozenMain = frozenMain
        self.dayOnly = dayOnly
        self.channel = channel
        self.batchID = batchID
    }
}

public struct Category: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    /// 是否占用“今天还能花多少”。房租、车费这类固定开支不占用。
    public var countsInDaily: Bool

    public init(id: String, name: String, icon: String, countsInDaily: Bool) {
        self.id = id
        self.name = name
        self.icon = icon
        self.countsInDaily = countsInDaily
    }

    public static let defaults: [Category] = [
        Category(id: "food", name: "吃饭", icon: "fork.knife", countsInDaily: true),
        Category(id: "coffee", name: "咖啡零食", icon: "cup.and.saucer", countsInDaily: true),
        Category(id: "shopping", name: "购物", icon: "bag", countsInDaily: true),
        Category(id: "fun", name: "娱乐", icon: "ticket", countsInDaily: true),
        Category(id: "pet", name: "宠物", icon: "pawprint", countsInDaily: true),
        Category(id: "taxi", name: "打车", icon: "car", countsInDaily: true),
        Category(id: "health", name: "医疗", icon: "cross.case", countsInDaily: true),
        Category(id: "other", name: "其他", icon: "circle.grid.2x2", countsInDaily: true),
        Category(id: "commute", name: "通勤", icon: "tram", countsInDaily: false),
        Category(id: "home", name: "房租水电", icon: "house", countsInDaily: false),
        Category(id: "subscription", name: "话费订阅", icon: "repeat", countsInDaily: false),
        Category(id: "travel", name: "旅行大额", icon: "airplane", countsInDaily: false),
        Category(id: "saving", name: "储蓄投资", icon: "banknote", countsInDaily: false),
        Category(id: "tax", name: "税", icon: "doc.text", countsInDaily: false),
        Category(id: "salary", name: "工资", icon: "briefcase", countsInDaily: false),
        Category(id: "refund", name: "退款收款", icon: "arrow.uturn.left", countsInDaily: false)
    ]
}

public struct Recurring: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: EntryKind
    public var amountMinor: Int
    public var currency: Currency
    public var categoryID: String
    /// 每月几号；当月没有这一天就记在月底。
    public var day: Int
    public var isActive: Bool
    /// 只补记这个日期当天及以后的。
    public var startDate: Date
    /// 已经处理到哪个月，格式 yyyy-MM。
    public var lastPosted: String?

    public init(id: UUID = UUID(), name: String, kind: EntryKind, amountMinor: Int, currency: Currency,
                categoryID: String, day: Int, isActive: Bool = true, startDate: Date, lastPosted: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.amountMinor = amountMinor
        self.currency = currency
        self.categoryID = categoryID
        self.day = day
        self.isActive = isActive
        self.startDate = startDate
        self.lastPosted = lastPosted
    }
}

public enum BudgetMode: String, Codable, CaseIterable, Sendable {
    case remaining, fixed
}

public struct Settings: Codable, Equatable, Sendable {
    public var mainCurrency: Currency = .HKD
    /// 截图里只有一个“$”时当成哪种货币。
    public var dollarMeans: Currency = .HKD
    public var budgetMode: BudgetMode = .remaining
    /// 以下金额都是主货币的“分”。
    public var periodBudgetMinor: Int = 0
    public var workdayLimitMinor: Int = 0
    public var restdayLimitMinor: Int = 0
    /// 预算周期从每月几号开始（1–28）。
    public var periodStartDay: Int = 1
    public init() {}
}

public struct PlanMonth: Identifiable, Codable, Equatable, Sendable {
    /// yyyy-MM
    public var id: String
    public var targetCashMinor: Int
    public var targetSavingMinor: Int
    public var actualCashMinor: Int?
    public var actualSavingMinor: Int?

    public init(id: String, targetCashMinor: Int, targetSavingMinor: Int,
                actualCashMinor: Int? = nil, actualSavingMinor: Int? = nil) {
        self.id = id
        self.targetCashMinor = targetCashMinor
        self.targetSavingMinor = targetSavingMinor
        self.actualCashMinor = actualCashMinor
        self.actualSavingMinor = actualSavingMinor
    }
}

public struct AppData: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var entries: [Entry] = []
    public var categories: [Category] = Category.defaults
    public var recurring: [Recurring] = []
    public var plan: [PlanMonth] = []
    public var settings = Settings()
    public var rates = Rates.fallback
    /// 用户改过分类的商家，下次直接沿用。
    public var learned: [String: String] = [:]
    /// yyyy-MM-dd → 当天是否算休息日（覆盖周末规则）。
    public var restOverrides: [String: Bool] = [:]
    /// 1.3 新增，旧账本和旧备份里没有，读出来是 nil。
    public var balance: Balance?
    public init() {}
}
