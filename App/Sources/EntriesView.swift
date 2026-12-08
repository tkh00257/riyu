import SwiftUI
import LedgerCore

struct EntryDraft: Identifiable {
    var entry: Entry
    var amountText: String
    var isNew: Bool
    var hint: String?
    var id: UUID { entry.id }

    init(_ e: Entry, isNew: Bool) {
        entry = e
        amountText = e.amountMinor == 0 ? "" : Money.plain(e.amountMinor)
        self.isNew = isNew
    }

    @MainActor static func blank(_ store: Store) -> EntryDraft {
        EntryDraft(Entry(kind: .expense, amountMinor: 0, currency: store.data.settings.mainCurrency,
                         categoryID: "food", date: Date(), source: .manual), isNew: true)
    }
}

struct EntryEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var draft: EntryDraft
    @State private var askDuplicate = false
    @State private var askDelete = false
    @FocusState private var amountFocused: Bool

    private var minor: Int? { Money.parseMinor(draft.amountText).flatMap { $0 > 0 ? $0 : nil } }

    var body: some View {
        NavigationStack {
            Form {
                if let h = draft.hint {
                    Label("\(h)，请核对", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Section {
                    Picker("收支", selection: $draft.entry.kind) {
                        Text("支出").tag(EntryKind.expense)
                        Text("收入").tag(EntryKind.income)
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        TextField("金额", text: $draft.amountText)
                            .keyboardType(.decimalPad).font(.title2.monospacedDigit()).focused($amountFocused)
                        CurrencyPicker(title: "币种", selection: $draft.entry.currency).labelsHidden()
                    }
                }
                Section {
                    TextField("商家", text: $draft.entry.merchant)
                    Picker("分类", selection: $draft.entry.categoryID) {
                        ForEach(store.data.categories) { c in Label(c.name, systemImage: c.icon).tag(c.id) }
                    }
                    DatePicker("时间", selection: $draft.entry.date)
                    TextField("备注", text: $draft.entry.note)
                }
                if !draft.isNew {
                    Button("删除这笔", role: .destructive) { askDelete = true }
                }
            }
            .navigationTitle(draft.isNew ? "记一笔" : "修改")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save(force: false) }.disabled(minor == nil) }
            }
            .alert("疑似重复", isPresented: $askDuplicate) {
                Button("还是记下") { save(force: true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("几分钟内已经有一笔金额相同的账。")
            }
            .alert("删除这笔账？", isPresented: $askDelete) {
                Button("删除", role: .destructive) {
                    store.delete([draft.entry.id])
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .onAppear { if draft.isNew && draft.amountText.isEmpty { amountFocused = true } }
        }
    }

    private func save(force: Bool) {
        guard let minor else { return }
        var e = draft.entry
        e.amountMinor = minor
        e.merchant = e.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isNew && !force && Duplicates.find(e, in: store.data.entries) != nil {
            askDuplicate = true
            return
        }
        let saved = draft.isNew ? store.add(e) : store.replace(e)
        if saved { dismiss() }
    }
}

struct CurrencyPicker: View {
    let title: String
    @Binding var selection: Currency
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Currency.allCases) { c in Text("\(c.name) \(c.symbol)").tag(c) }
        }
    }
}

struct EntriesView: View {
    @EnvironmentObject var store: Store
    @State private var anchor = Date()
    @State private var editing: EntryDraft?
    @State private var search = ""
    @State private var askUndo = false

    private struct DayGroup: Identifiable {
        let id: Date
        let entries: [Entry]
    }

    var body: some View {
        let cal = store.calendar
        let main = store.data.settings.mainCurrency
        let period = Period.containing(anchor, startDay: store.data.settings.periodStartDay, calendar: cal)
        let inPeriod = store.data.entries.filter { period.contains($0.date) }
        let spent = inPeriod.filter { $0.kind == .expense }.reduce(0) { $0 + store.money($1) }
        let earned = inPeriod.filter { $0.kind == .income }.reduce(0) { $0 + store.money($1) }
        let groups = dayGroups(inPeriod.filter(matches))
        let undoable = store.lastBatch
        return NavigationStack {
            List {
                Section {
                    HStack {
                        Button { move(-1) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("上一期")
                        Spacer()
                        Text(title(period)).font(.headline)
                        Spacer()
                        Button { move(1) } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel("下一期").disabled(period.end > Date())
                    }
                    .buttonStyle(.borderless)
                    LabeledContent("支出", value: Money.format(spent, main))
                    LabeledContent("收入", value: Money.format(earned, main))
                    LabeledContent("结余", value: Money.format(earned - spent, main))
                }
                if !undoable.isEmpty {
                    Section {
                        Button("撤销刚才一次记的 \(undoable.count) 笔", role: .destructive) { askUndo = true }
                    }
                }
                if search.isEmpty && spent > 0 {
                    Section("支出去向") {
                        ForEach(byCategory(inPeriod), id: \.0) { id, sum in
                            VStack(alignment: .leading, spacing: 4) {
                                LabeledContent(store.category(id).name, value: Money.format(sum, main, cents: false))
                                ProgressView(value: Double(sum) / Double(spent))
                            }
                        }
                    }
                }
                ForEach(groups) { g in
                    Section(g.id.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN")))) {
                        ForEach(g.entries) { e in
                            Button { editing = EntryDraft(e, isNew: false) } label: { EntryRow(entry: e) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                if groups.isEmpty {
                    Text(search.isEmpty ? "这一期没有账目" : "没有找到").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("账目")
            .searchable(text: $search, prompt: "搜商家、备注、分类")
            .toolbar {
                Button { editing = .blank(store) } label: { Label("手动记一笔", systemImage: "plus") }
            }
            .sheet(item: $editing) { EntryEditor(draft: $0) }
            .alert("撤销这一批？", isPresented: $askUndo) {
                Button("撤销", role: .destructive) { store.delete(Set(store.lastBatch.map(\.id))) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会删掉上一次从交易列表记下的账，其他账不受影响。")
            }
        }
    }

    private func matches(_ e: Entry) -> Bool {
        search.isEmpty || [e.merchant, e.note, store.category(e.categoryID).name]
            .contains { $0.localizedCaseInsensitiveContains(search) }
    }
    private func dayGroups(_ entries: [Entry]) -> [DayGroup] {
        Dictionary(grouping: entries) { store.calendar.startOfDay(for: $0.date) }
            .map { DayGroup(id: $0.key, entries: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.id > $1.id }
    }
    private func byCategory(_ entries: [Entry]) -> [(String, Int)] {
        var sums: [String: Int] = [:]
        for e in entries where e.kind == .expense { sums[e.categoryID, default: 0] += store.money(e) }
        return sums.map { ($0.key, $0.value) }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    }
    private func move(_ n: Int) {
        let cal = store.calendar
        let p = Period.containing(anchor, startDay: store.data.settings.periodStartDay, calendar: cal)
        anchor = cal.date(byAdding: .month, value: n, to: p.start) ?? anchor
    }
    private func title(_ p: Period) -> String {
        let last = store.calendar.date(byAdding: .day, value: -1, to: p.end) ?? p.end
        let f = Date.FormatStyle.dateTime.month().day().locale(Locale(identifier: "zh_CN"))
        return "\(p.start.formatted(f)) – \(last.formatted(f))"
    }
}
