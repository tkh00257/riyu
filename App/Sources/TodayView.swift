import SwiftUI
import PhotosUI
import LedgerCore

struct TodayView: View {
    @EnvironmentObject var store: Store
    @State private var editing: EntryDraft?
    @State private var photo: PhotosPickerItem?
    @State private var showBudget = false
    @State private var isReading = false
    @State private var batch: BatchDraft?
    @State private var editingBalance = false

    var body: some View {
        // 每分钟刷新一次，跨过零点后数字会自动换成新的一天。
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(now: context.date)
        }
    }

    private func content(now: Date) -> some View {
        let b = BudgetEngine.today(store.data, now: now, calendar: store.calendar)
        let main = store.data.settings.mainCurrency
        let today = store.data.entries
            .filter { store.calendar.isDate($0.date, inSameDayAs: now) }
            .sorted { $0.date > $1.date }
        return NavigationStack {
            List {
                Section {
                    if b.isConfigured {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(b.leftMinor >= 0 ? "今天还能花" : "今天超了")
                                .font(.headline).foregroundStyle(.secondary)
                            Text(Money.format(abs(b.leftMinor), main, cents: false))
                                .font(.system(size: 58, weight: .semibold, design: .rounded))
                                .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                                .foregroundStyle(b.leftMinor >= 0 ? Color.primary : Color.red)
                            ProgressView(value: min(1, Double(b.spentTodayMinor) / Double(max(1, b.limitMinor))))
                                .tint(b.leftMinor >= 0 ? Color.accentColor : Color.red)
                            Text("今天额度 \(Money.format(b.limitMinor, main, cents: false))，已花 \(Money.format(b.spentTodayMinor, main, cents: false))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                        .accessibilityElement(children: .combine)
                    } else {
                        Button("先设预算，才能算今天还能花多少") { showBudget = true }
                    }
                    Picker("算法", selection: Binding(get: { store.data.settings.budgetMode },
                                                    set: { m in store.update { $0.settings.budgetMode = m } })) {
                        Text("剩余平摊").tag(BudgetMode.remaining)
                        Text("固定额度").tag(BudgetMode.fixed)
                    }
                    .pickerStyle(.segmented)
                    if store.data.settings.budgetMode == .fixed {
                        Toggle("今天算休息日", isOn: Binding(get: { b.isRestDay }, set: { v in
                            store.update { $0.restOverrides[Days.key(now, store.calendar)] = v }
                        }))
                    } else if b.isConfigured {
                        LabeledContent("本期已花 / 预算",
                                       value: "\(Money.format(b.spentPeriodMinor, main, cents: false)) / \(Money.format(store.data.settings.periodBudgetMinor, main, cents: false))")
                        LabeledContent("本期还剩", value: "\(b.daysLeft) 天")
                    }
                }
                spending(now: now, main: main)
                Section("今天的账") {
                    if today.isEmpty {
                        Text("还没有记账。付款后敲两下手机背面，或点右上角手动记。").foregroundStyle(.secondary)
                    }
                    ForEach(today) { e in
                        Button { editing = EntryDraft(e, isNew: false) } label: { EntryRow(entry: e) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("今天")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isReading { ProgressView() }
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("从截图记账", systemImage: "photo")
                    }
                    Button { editing = .blank(store) } label: { Label("手动记一笔", systemImage: "plus") }
                }
            }
            .sheet(item: $editing) { EntryEditor(draft: $0) }
            .sheet(item: $batch) { BatchReview(draft: $0) }
            .sheet(isPresented: $showBudget) { NavigationStack { BudgetForm(showsDone: true) } }
            .sheet(isPresented: $editingBalance) { BalanceForm(current: Stats.balance(store.data)) }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await read(item) }
            }
        }
    }

    /// 今天、本月花了多少，以及总余额。
    private func spending(now: Date, main: Currency) -> some View {
        Section {
            LabeledContent("今天已花", value: Money.format(Stats.spentToday(store.data, now: now, calendar: store.calendar), main, cents: false))
            LabeledContent("\(store.calendar.component(.month, from: now))月已花",
                           value: Money.format(Stats.spentThisMonth(store.data, now: now, calendar: store.calendar), main, cents: false))
            Button { editingBalance = true } label: {
                LabeledContent("总余额") {
                    if let left = Stats.balance(store.data) {
                        Text(Money.format(left, main, cents: false)).foregroundStyle(left >= 0 ? Color.primary : Color.red)
                    } else {
                        Text("点这里填").foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } footer: {
            Text("这里算全部支出，包括房租等固定开支；上面的额度只算日常开销。")
        }
        .monospacedDigit()
    }

    private func read(_ item: PhotosPickerItem) async {
        isReading = true
        defer { isReading = false }
        do {
            guard let raw = try await item.loadTransferable(type: Data.self) else { throw OCR.Failure.badImage }
            let lines = try await OCR.lines(from: raw)
            if let list = store.parser.parseList(lines, now: Date()) {
                batch = BatchDraft(list: list)
                return
            }
            let r = store.parser.parse(lines)
            var draft = EntryDraft(store.entry(from: r), isNew: true)
            draft.hint = r.problems.isEmpty ? nil : r.problems.joined(separator: "，")
            editing = draft
        } catch {
            store.message = "没能识别这张图：\(error.localizedDescription)"
        }
    }
}

struct EntryRow: View {
    @EnvironmentObject var store: Store
    let entry: Entry

    var body: some View {
        let cat = store.category(entry.categoryID)
        let main = store.data.settings.mainCurrency
        HStack(spacing: 12) {
            Image(systemName: cat.icon).frame(width: 28).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.merchant.isEmpty ? cat.name : entry.merchant).lineLimit(1)
                Text("\(cat.name)\(entry.dayOnly == true ? "" : " · " + entry.date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text((entry.kind == .income ? "+" : "") + Money.format(entry.amountMinor, entry.currency))
                    .monospacedDigit()
                    .foregroundStyle(entry.kind == .income ? Color.green : Color.primary)
                if entry.currency != main {
                    Text("≈ \(Money.format(store.money(entry), main))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
