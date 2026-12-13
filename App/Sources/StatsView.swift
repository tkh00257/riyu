import SwiftUI
import Charts
import LedgerCore

/// 每个月花了多少：柱状图 + 选中月份的分类明细 + 逐月列表。
struct StatsView: View {
    @EnvironmentObject var store: Store
    @State private var pickedID: String?
    @State private var dragLabel: String?
    @State private var editingBalance = false

    var body: some View {
        let main = store.data.settings.mainCurrency
        let all = Stats.months(store.data, count: 12, now: Date(), calendar: store.calendar)
        // 第一笔账之前的空月份不画。
        let shown = Array(all.drop { $0.expenseMinor == 0 && $0.incomeMinor == 0 && $0.id != all.last?.id })
        let picked = shown.first { $0.id == pickedID } ?? shown.last
        let hasAny = shown.contains { $0.expenseMinor > 0 }
        NavigationStack {
            List {
                balanceSection(main: main)
                if hasAny, let picked {
                    Section {
                        VStack(alignment: .leading, spacing: 0) {
                            headline(picked, in: shown, main: main)
                            chart(shown, picked: picked, main: main).padding(.top, 16)
                        }
                        .padding(.vertical, 8)
                    } footer: {
                        Text("点柱子看那个月 · 港币以外按汇率换算 · 含房租等固定开支，不含收入")
                    }
                    detail(picked, in: shown, main: main)
                    Section("每月") {
                        ForEach(shown.reversed()) { m in
                            Button { pickedID = m.id } label: {
                                LabeledContent(title(m)) {
                                    Text(Money.format(m.expenseMinor, main, cents: false))
                                        .foregroundStyle(m.id == picked.id ? Color.accentColor : Color.primary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .monospacedDigit()
                } else {
                    ContentUnavailableView("还没有支出", systemImage: "chart.bar",
                                           description: Text("记几笔账之后，这里会按月画出你花了多少。"))
                }
            }
            .navigationTitle("统计")
            .sheet(isPresented: $editingBalance) { BalanceForm(current: Stats.balance(store.data)) }
        }
    }

    /// 总余额：填一次，之后每记一笔支出就扣掉，收入就加上。
    private func balanceSection(main: Currency) -> some View {
        Section {
            Button { editingBalance = true } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("总余额").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        if store.data.balance != nil { Text("重填").font(.subheadline).foregroundStyle(Color.accentColor) }
                    }
                    if let left = Stats.balance(store.data) {
                        Text(Money.format(left, main, cents: false))
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .foregroundStyle(left >= 0 ? Color.primary : Color.red)
                    } else {
                        Text("点这里填现在总共有多少钱").foregroundStyle(Color.accentColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .monospacedDigit()
        } footer: {
            if let b = store.data.balance {
                Text("\(b.setAt.formatted(.dateTime.month().day().hour().minute())) 填的，之后记的支出自动扣掉、收入自动加上。对不上就点一下重填。")
            }
        }
    }

    /// 图上方先给结论：这个月花了多少，比上个月多还是少。
    private func headline(_ m: MonthTotal, in months: [MonthTotal], main: Currency) -> some View {
        let isCurrent = m.id == months.last?.id
        let prev = months.firstIndex { $0.id == m.id }.flatMap { $0 > 0 ? months[$0 - 1] : nil }
        let base = isCurrent ? Stats.spentSamePeriodLastMonth(store.data, now: Date(), calendar: store.calendar)
                             : (prev?.expenseMinor ?? 0)
        let d = m.expenseMinor - base
        return VStack(alignment: .leading, spacing: 2) {
            Text(isCurrent ? "\(title(m))至今花了" : "\(title(m))花了").font(.subheadline).foregroundStyle(.secondary)
            Text(Money.format(m.expenseMinor, main, cents: false)).font(.title.weight(.semibold)).monospacedDigit()
            if let prev, base > 0 {
                let which = isCurrent ? "比\(prev.month)月同期" : "比\(prev.month)月"
                Label(d == 0 ? "\(which)持平" : "\(which)\(d > 0 ? "多" : "少") \(Money.format(abs(d), main, cents: false))",
                      systemImage: d > 0 ? "arrow.up" : (d < 0 ? "arrow.down" : "equal"))
                    .font(.subheadline).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ months: [MonthTotal], picked: MonthTotal, main: Currency) -> some View {
        // 月均只算过完的月份，本月还没过完不算进去。
        let full = months.dropLast().filter { $0.expenseMinor > 0 }
        let avg = full.isEmpty ? nil : Double(full.reduce(0) { $0 + $1.expenseMinor }) / Double(full.count) / 100
        return Chart {
            ForEach(months) { m in
                BarMark(x: .value("月份", "\(m.month)月"), y: .value("支出", Double(m.expenseMinor) / 100))
                    .foregroundStyle(m.id == picked.id ? Color.accentColor : Color(.systemGray3))
                    .cornerRadius(5)
            }
            if let avg {
                RuleMark(y: .value("月均", avg))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("月均 \(Money.format(Int(avg * 100), main, cents: false))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing) { v in
                AxisGridLine()
                AxisValueLabel { if let y = v.as(Double.self) { Text(short(y)) } }
            }
        }
        .chartXSelection(value: $dragLabel)
        .onChange(of: dragLabel) { _, label in
            // 松手后系统会把选择清空，所以另存一份。
            if let label, let m = months.first(where: { "\($0.month)月" == label }) { pickedID = m.id }
        }
        .frame(height: 200)
    }

    /// 纵轴标签尽量短：5千、1.2万。
    private func short(_ y: Double) -> String {
        if y >= 10_000 { return String(format: y.truncatingRemainder(dividingBy: 10_000) == 0 ? "%.0f万" : "%.1f万", y / 10_000) }
        if y >= 1_000 { return String(format: y.truncatingRemainder(dividingBy: 1_000) == 0 ? "%.0f千" : "%.1f千", y / 1_000) }
        return String(format: "%.0f", y)
    }

    private func detail(_ m: MonthTotal, in months: [MonthTotal], main: Currency) -> some View {
        let cats = Stats.byCategory(store.data, month: m.start, calendar: store.calendar)
        return Section("\(title(m)) · 按分类") {
            ForEach(cats, id: \.categoryID) { c in
                let cat = store.category(c.categoryID)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(cat.name)
                        Spacer()
                        Text(Money.format(c.minor, main, cents: false))
                    }
                    HStack(spacing: 8) {
                        ProgressView(value: Double(c.minor), total: Double(max(1, m.expenseMinor))).tint(Color.primary)
                        Text("\(Int((Double(c.minor) / Double(max(1, m.expenseMinor)) * 100).rounded()))%")
                            .font(.footnote).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if m.incomeMinor > 0 {
                LabeledContent("这个月收入", value: "+" + Money.format(m.incomeMinor, main, cents: false))
            }
        }
        .monospacedDigit()
    }

    private func title(_ m: MonthTotal) -> String {
        let year = store.calendar.component(.year, from: m.start)
        return year == store.calendar.component(.year, from: Date()) ? "\(m.month)月" : "\(year)年\(m.month)月"
    }
}

/// 填总余额。之后记的支出自动扣掉，收入自动加上。
struct BalanceForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var minor: Int?

    init(current: Int?) {
        _minor = State(initialValue: current.flatMap { $0 >= 0 ? $0 : nil })
    }

    var body: some View {
        let main = store.data.settings.mainCurrency
        NavigationStack {
            Form {
                Section {
                    MoneyField(title: "现在总共有", currency: main, minor: $minor)
                } footer: {
                    Text("填所有账户加起来现在有多少钱。之后记的支出会自动扣掉，收入会自动加上；对不上时回来重填一次就行。")
                }
                if store.data.balance != nil {
                    Section {
                        Button("不显示余额", role: .destructive) {
                            if store.update({ $0.balance = nil }) { dismiss() }
                        }
                    }
                }
            }
            .navigationTitle("总余额")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let minor else { return }
                        if store.update({ $0.balance = Balance(amountMinor: minor, currency: main, setAt: Date()) }) { dismiss() }
                    }
                    .disabled(minor == nil)
                }
            }
        }
    }
}
