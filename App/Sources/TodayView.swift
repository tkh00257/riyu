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
                        VStack(alignment: .leading, spacing: 8) {
                            Text(b.leftMinor >= 0 ? "今天还能花" : "今天超了")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(Money.format(abs(b.leftMinor), main, cents: false))
                                .font(.system(size: 56, weight: .semibold, design: .rounded))
                                .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                                .foregroundStyle(b.leftMinor >= 0 ? Color.primary : Color.red)
                            DayMeter(spent: b.spentTodayMinor, limit: b.limitMinor).padding(.top, 4)
                            HStack {
                                Text("已花 \(Money.format(b.spentTodayMinor, main, cents: false))")
                                Spacer()
                                Text("额度 \(Money.format(b.limitMinor, main, cents: false))")
                            }
                            .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .padding(.vertical, 8)
                        .accessibilityElement(children: .combine)
                        if store.data.settings.budgetMode == .fixed {
                            Toggle("今天算休息日", isOn: Binding(get: { b.isRestDay }, set: { v in
                                store.update { $0.restOverrides[Days.key(now, store.calendar)] = v }
                            }))
                        } else {
                            LabeledContent("本期还剩", value: "\(b.daysLeft) 天 · \(Money.format(max(0, store.data.settings.periodBudgetMinor - b.spentPeriodMinor), main, cents: false))")
                                .monospacedDigit()
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("还没设预算").font(.headline)
                            Text("设一个每月预算，日余每天告诉你还能花多少。").font(.subheadline).foregroundStyle(.secondary)
                            Button("设预算") { showBudget = true }
                                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                                .padding(.top, 8)
                        }
                        .padding(.vertical, 8)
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
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await read(item) }
            }
        }
    }

    /// 今天、本月一共花了多少（全部支出）。
    private func spending(now: Date, main: Currency) -> some View {
        Section {
            HStack(spacing: 0) {
                tile("今天花了", Stats.spentToday(store.data, now: now, calendar: store.calendar), main)
                Divider()
                tile("\(store.calendar.component(.month, from: now))月花了",
                     Stats.spentThisMonth(store.data, now: now, calendar: store.calendar), main)
                    .padding(.leading, 16)
            }
            .padding(.vertical, 4)
        } footer: {
            Text(BudgetEngine.today(store.data, now: now, calendar: store.calendar).isConfigured
                 ? "含房租等固定开支；上面的额度只算日常开销。" : "含房租等固定开支。")
        }
    }

    private func tile(_ title: String, _ minor: Int, _ main: Currency) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(Money.format(minor, main, cents: false)).font(.title2.weight(.semibold)).monospacedDigit()
                .minimumScaleFactor(0.6).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
            Image(systemName: cat.icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color(.tertiarySystemFill)))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.merchant.isEmpty ? cat.name : entry.merchant).lineLimit(1)
                let sub = subtitle(cat.name)
                if !sub.isEmpty {
                    Text(sub).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text((entry.kind == .income ? "+" : "") + Money.format(entry.amountMinor, entry.currency))
                    .monospacedDigit()
                if entry.currency != main {
                    Text("≈ \(Money.format(store.money(entry), main))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// 有商家名时副标题写分类；没有时标题已经是分类，副标题只写时间。
    private func subtitle(_ category: String) -> String {
        let time = entry.dayOnly == true ? "" : entry.date.formatted(date: .omitted, time: .shortened)
        let showsCategory = !entry.merchant.isEmpty && entry.merchant != category
        return [showsCategory ? category : "", time].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// 今天额度的 24 格：用掉的变灰，剩下的是主色；超了全红。
struct DayMeter: View {
    let spent: Int
    let limit: Int

    var body: some View {
        let over = spent > limit
        let used = limit <= 0 ? 24 : min(24, Int((Double(spent) / Double(limit) * 24).rounded(.up)))
        HStack(spacing: 3) {
            ForEach(0..<24, id: \.self) { i in
                Capsule()
                    .fill(over ? Color.red : (i < used ? Color(.systemGray4) : Color.accentColor))
                    .frame(height: 14)
            }
        }
        .accessibilityHidden(true)
    }
}
