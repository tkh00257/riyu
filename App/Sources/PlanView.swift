import SwiftUI
import LedgerCore

/// 主货币金额输入框。清空时写入 nil。
struct MoneyField: View {
    let title: String
    let currency: Currency
    @Binding var minor: Int?
    @State private var text = ""

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                Text(currency.symbol).foregroundStyle(.secondary)
                TextField("未填", text: $text)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    .frame(maxWidth: 130)
            }
        }
        .onAppear { text = minor.map(Money.plain) ?? "" }
        .onChange(of: text) { _, t in
            if t.isEmpty { minor = nil } else if let v = Money.parseMinor(t) { minor = v }
        }
    }
}

struct PlanView: View {
    @EnvironmentObject var store: Store
    @State private var editing: PlanMonth?
    @State private var building = false

    var body: some View {
        let main = store.data.settings.mainCurrency
        let current = Days.monthKey(Date(), store.calendar)
        NavigationStack {
            List {
                if store.data.plan.isEmpty {
                    ContentUnavailableView {
                        Label("还没有计划", systemImage: "calendar.badge.plus")
                    } description: {
                        Text("填上现在的现金和每月打算存多少，就能逐月核对。")
                    } actions: {
                        Button("生成计划") { building = true }.buttonStyle(.borderedProminent)
                    }
                }
                ForEach(store.data.plan) { m in
                    Button { editing = m } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(m.id).font(.headline)
                                if m.id == current { Text("本月").font(.caption).foregroundStyle(Color.accentColor) }
                            }
                            line("现金", m.targetCashMinor, m.actualCashMinor, main)
                            line("储蓄投资", m.targetSavingMinor, m.actualSavingMinor, main)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("计划")
            .toolbar {
                if !store.data.plan.isEmpty { Button("重新生成") { building = true } }
            }
            .sheet(item: $editing) { PlanMonthEditor(month: $0) }
            .sheet(isPresented: $building) { PlanBuilderForm() }
        }
    }

    private func line(_ name: String, _ target: Int, _ actual: Int?, _ c: Currency) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent("\(name)目标", value: Money.format(target, c, cents: false))
            if let actual {
                let d = actual - target
                LabeledContent("实际 \(Money.format(actual, c, cents: false))") {
                    Text(d >= 0 ? "达标，多 \(Money.format(d, c, cents: false))" : "差 \(Money.format(-d, c, cents: false))")
                        .foregroundStyle(d >= 0 ? Color.green : Color.red)
                }
            }
        }
        .font(.subheadline).monospacedDigit()
    }
}

struct PlanMonthEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var month: PlanMonth

    var body: some View {
        let main = store.data.settings.mainCurrency
        NavigationStack {
            Form {
                Section("实际有多少") {
                    MoneyField(title: "现金", currency: main, minor: $month.actualCashMinor)
                    MoneyField(title: "储蓄投资", currency: main, minor: $month.actualSavingMinor)
                }
                Section("目标") {
                    MoneyField(title: "现金", currency: main, minor: orZero($month.targetCashMinor))
                    MoneyField(title: "储蓄投资", currency: main, minor: orZero($month.targetSavingMinor))
                }
            }
            .navigationTitle(month.id)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let ok = store.update { d in
                            if let i = d.plan.firstIndex(where: { $0.id == month.id }) { d.plan[i] = month }
                        }
                        if ok { dismiss() }
                    }
                }
            }
        }
    }
}

func orZero(_ b: Binding<Int>) -> Binding<Int?> {
    Binding(get: { b.wrappedValue == 0 ? nil : b.wrappedValue }, set: { b.wrappedValue = $0 ?? 0 })
}

struct PlanBuilderForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var startCash: Int?
    @State private var monthlyCash: Int?
    @State private var startSaving: Int?
    @State private var monthlySaving: Int?
    @State private var count = 12

    var body: some View {
        let main = store.data.settings.mainCurrency
        NavigationStack {
            Form {
                Section("现金") {
                    MoneyField(title: "现在有", currency: main, minor: $startCash)
                    MoneyField(title: "每月增加", currency: main, minor: $monthlyCash)
                }
                Section("储蓄投资") {
                    MoneyField(title: "现在有", currency: main, minor: $startSaving)
                    MoneyField(title: "每月增加", currency: main, minor: $monthlySaving)
                }
                Section {
                    Stepper("从本月起 \(count) 个月", value: $count, in: 1...36)
                } footer: {
                    Text("本月的目标 = 现在有的 + 一个月增加额。重新生成会换掉目标，同月份填过的实际数会保留。")
                }
            }
            .navigationTitle("生成计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("生成") {
                        let cal = store.calendar
                        let ok = store.update { d in
                            d.plan = PlanBuilder.build(firstMonth: Date(), count: count, startCash: startCash ?? 0,
                                                       monthlyCash: monthlyCash ?? 0, startSaving: startSaving ?? 0,
                                                       monthlySaving: monthlySaving ?? 0, keeping: d.plan, calendar: cal)
                        }
                        if ok { dismiss() }
                    }
                }
            }
        }
    }
}
