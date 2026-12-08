import SwiftUI
import LedgerCore

struct BatchDraft: Identifiable {
    let id = UUID()
    let list: ParsedList
}

/// 从相册选了交易列表截图时，先看一眼再记。
struct BatchReview: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let draft: BatchDraft
    @State private var rows: [Entry] = []
    @State private var seen: Set<UUID> = []
    @State private var chosen: Set<UUID> = []
    @State private var currency: Currency = .HKD

    var body: some View {
        NavigationStack {
            List {
                if draft.list.currencyUnknown {
                    CurrencyPicker(title: "这些账的币种", selection: $currency)
                }
                Section {
                    ForEach(rows) { e in
                        Toggle(isOn: Binding(get: { chosen.contains(e.id) }, set: { on in
                            if on { chosen.insert(e.id) } else { chosen.remove(e.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\((e.kind == .income ? "+" : "") + Money.format(e.amountMinor, e.currency)) · \(e.merchant.isEmpty ? store.category(e.categoryID).name : e.merchant)")
                                Text("\(Days.key(e.date, store.calendar)) · \(store.category(e.categoryID).name)\(seen.contains(e.id) ? " · 可能记过了" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text(footer)
                }
            }
            .navigationTitle("认出 \(rows.count) 笔")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("记下 \(chosen.count) 笔") {
                        if store.addBatch(rows.filter { chosen.contains($0.id) }) { dismiss() }
                    }
                    .disabled(chosen.isEmpty)
                }
            }
            .onAppear {
                currency = store.data.settings.mainCurrency
                load()
            }
            .onChange(of: currency) { _, _ in if draft.list.currencyUnknown { load() } }
        }
    }

    private var footer: String {
        var s: [String] = []
        if draft.list.transfers > 0 { s.append("增值、提现等 \(draft.list.transfers) 笔不算收支，没有列出。") }
        if draft.list.incomplete > 0 { s.append("\(draft.list.incomplete) 笔没显示完整，滑一下再截一张。") }
        return s.joined(separator: "\n")
    }

    private func load() {
        let r = store.entries(from: draft.list, currency: currency)
        rows = (r.new + r.seen).sorted { $0.date > $1.date }
        seen = Set(r.seen.map(\.id))
        chosen = Set(r.new.map(\.id))
    }
}
