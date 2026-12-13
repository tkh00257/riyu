import SwiftUI
import UniformTypeIdentifiers
import LedgerCore

struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var raw: Data
    init(raw: Data) { self.raw = raw }
    init(configuration: ReadConfiguration) throws { raw = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: raw) }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var exportFile: BackupFile?
    @State private var exporting = false
    @State private var importing = false
    @State private var pendingRestore: Data?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("预算") { BudgetForm(showsDone: false) }
                    NavigationLink("固定收支") { RecurringList() }
                    NavigationLink("分类") { CategoryList() }
                    NavigationLink("敲背面记账怎么设") { BackTapGuide() }
                }
                Section {
                    CurrencyPicker(title: "主货币", selection: bind(\.mainCurrency))
                    Picker("只写“$”时当作", selection: bind(\.dollarMeans)) {
                        Text("港币").tag(Currency.HKD)
                        Text("美元").tag(Currency.USD)
                    }
                    let s = store.data.settings
                    ForEach(Currency.allCases.filter { $0 != s.mainCurrency }) { c in
                        LabeledContent("1 \(c.name)", value: "\(store.data.rates.rate(from: c, to: s.mainCurrency).formatted(.number.precision(.fractionLength(4)))) \(s.mainCurrency.name)")
                    }
                    Button("现在更新汇率") { Task { await store.refreshRates(force: true) } }
                } header: {
                    Text("币种和汇率")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.data.rates.updatedAt.map { "上次更新：\($0.formatted(date: .abbreviated, time: .shortened))" } ?? "还没联网更新，正在用内置汇率")
                        Text("换主货币后，预算和计划里的数字不会自动换算，需要重新填。")
                        Link("Rates By Exchange Rate API", destination: URL(string: "https://www.exchangerate-api.com")!)
                    }
                }
                Section {
                    Button("导出备份") {
                        do {
                            exportFile = BackupFile(raw: try Backup.encode(store.data))
                            exporting = true
                        } catch { store.message = "导出失败：\(error.localizedDescription)" }
                    }
                    .disabled(store.isLocked)
                    Button("导入备份") { importing = true }
                } header: {
                    Text("数据")
                } footer: {
                    Text("账目只在这台手机里，删掉 App 就没了。建议每周导出一次到“文件”或 iCloud 云盘。备份没有加密，别随便发给别人。")
                }
            }
            .navigationTitle("设置")
            .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json,
                          defaultFilename: "日余备份-\(Days.key(Date(), store.calendar))") { r in
                if case .failure(let e) = r { store.message = "导出失败：\(e.localizedDescription)" }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
                do {
                    let url = try r.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    pendingRestore = try Data(contentsOf: url)
                } catch { store.message = "打不开这个文件：\(error.localizedDescription)" }
            }
            .alert("用备份替换现在的账目？", isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                   presenting: pendingRestore) { raw in
                Button("替换", role: .destructive) { store.restore(from: raw) }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("现在的 \(store.data.entries.count) 笔账目会被备份里的内容换掉。")
            }
        }
    }

    private func bind<T>(_ path: WritableKeyPath<LedgerCore.Settings, T>) -> Binding<T> {
        Binding(get: { store.data.settings[keyPath: path] },
                set: { v in store.update { $0.settings[keyPath: path] = v } })
    }
}

struct BudgetForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let showsDone: Bool

    var body: some View {
        let main = store.data.settings.mainCurrency
        Form {
            Section {
                Picker("每天额度怎么算", selection: Binding(get: { store.data.settings.budgetMode },
                                                     set: { m in store.update { $0.settings.budgetMode = m } })) {
                    Text("剩余平摊").tag(BudgetMode.remaining)
                    Text("固定额度").tag(BudgetMode.fixed)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("剩余平摊：本期还剩多少钱，平摊到剩下的每一天。固定额度：上班日、休息日各一个固定数。")
            }
            Section {
                MoneyField(title: "每期预算", currency: main, minor: money(\.periodBudgetMinor))
                Stepper("每月 \(store.data.settings.periodStartDay) 号开始",
                        value: Binding(get: { store.data.settings.periodStartDay },
                                       set: { v in store.update { $0.settings.periodStartDay = v } }), in: 1...28)
            } header: { Text("剩余平摊") } footer: {
                Text("只填日常花销，例如吃饭加零用。房租、通勤、固定收支不占这笔预算。")
            }
            Section("固定额度") {
                MoneyField(title: "上班日", currency: main, minor: money(\.workdayLimitMinor))
                MoneyField(title: "休息日", currency: main, minor: money(\.restdayLimitMinor))
            }
        }
        .navigationTitle("预算")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if showsDone { Button("完成") { dismiss() } } }
    }

    private func money(_ path: WritableKeyPath<LedgerCore.Settings, Int>) -> Binding<Int?> {
        Binding(get: { store.data.settings[keyPath: path] == 0 ? nil : store.data.settings[keyPath: path] },
                set: { v in store.update { $0.settings[keyPath: path] = v ?? 0 } })
    }
}

struct RecurringList: View {
    @EnvironmentObject var store: Store
    @State private var editing: Recurring?

    var body: some View {
        List {
            ForEach(store.data.recurring) { r in
                Button { editing = r } label: {
                    LabeledContent {
                        Text((r.kind == .income ? "+" : "") + Money.format(r.amountMinor, r.currency))
                    } label: {
                        Text(r.name)
                        Text(r.isActive ? "每月 \(r.day) 号" : "已停用")
                    }
                }
                .buttonStyle(.plain)
            }
            .onDelete { idx in store.update { $0.recurring.remove(atOffsets: idx) } }
            if store.data.recurring.isEmpty {
                Text("例如每月 23 号工资、1 号房租。到日子自动记，没打开 App 会在下次打开时补上。").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("固定收支")
        .toolbar {
            Button {
                editing = Recurring(name: "", kind: .expense, amountMinor: 0, currency: store.data.settings.mainCurrency,
                                    categoryID: "home", day: 1, startDate: Date())
            } label: { Label("新增", systemImage: "plus") }
        }
        .sheet(item: $editing) { RecurringEditor(rule: $0) }
    }
}

struct RecurringEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var rule: Recurring

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称，例如房租", text: $rule.name)
                Picker("收支", selection: $rule.kind) {
                    Text("支出").tag(EntryKind.expense)
                    Text("收入").tag(EntryKind.income)
                }
                .pickerStyle(.segmented)
                CurrencyPicker(title: "币种", selection: $rule.currency)
                MoneyField(title: "金额", currency: rule.currency, minor: orZero($rule.amountMinor))
                Picker("分类", selection: $rule.categoryID) {
                    ForEach(store.data.categories) { c in Label(c.name, systemImage: c.icon).tag(c.id) }
                }
                Stepper("每月 \(rule.day) 号", value: $rule.day, in: 1...31)
                Toggle("启用", isOn: $rule.isActive)
            }
            .navigationTitle("固定收支")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(rule.amountMinor <= 0 || rule.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        let ok = store.update { d in
            if let i = d.recurring.firstIndex(where: { $0.id == rule.id }) {
                // 停用一段时间再启用，不补记停用期间的。
                if rule.isActive && !d.recurring[i].isActive { rule.startDate = Date() }
                d.recurring[i] = rule
            } else {
                d.recurring.append(rule)
            }
        }
        if ok {
            store.postRecurring()
            dismiss()
        }
    }
}

struct CategoryList: View {
    @EnvironmentObject var store: Store
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                ForEach(store.data.categories) { c in
                    Toggle(isOn: Binding(get: { c.countsInDaily }, set: { v in
                        store.update { d in
                            if let i = d.categories.firstIndex(where: { $0.id == c.id }) { d.categories[i].countsInDaily = v }
                        }
                    })) { Label(c.name, systemImage: c.icon) }
                }
            } footer: { Text("打开的分类会占用“今天还能花多少”。") }
            Section("新增分类") {
                HStack {
                    TextField("名称", text: $newName)
                    Button("添加") {
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        let c = LedgerCore.Category(id: UUID().uuidString, name: name, icon: "tag", countsInDaily: true)
                        if store.update({ $0.categories.append(c) }) { newName = "" }
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .navigationTitle("分类")
    }
}

struct BackTapGuide: View {
    var body: some View {
        List {
            Section("一、建快捷指令（捷徑）") {
                Text("1. 打开系统的“快捷指令”，新建一个，取名“记账”。")
                Text("2. 搜“截屏”（繁体搜“截圖”），选“截屏 / 拍攝螢幕截圖”。不要选“自动化”里的那个。")
                Text("3. 搜“日余”，选“识别截图记账”。点里面的“截图”，用“选择变量 / 選擇變數”接到上一步的截屏。接好后字会变亮。")
                Text("4. 搜“显示通知 / 顯示通知”，内容选上一步的结果。")
            }
            Section("二、绑定敲背面") {
                Text("简体：设置 › 辅助功能 › 触控 › 轻点背面 › 轻点两下 › 记账")
                Text("繁体：設定 › 輔助使用 › 觸控 › 背面輕點 › 點兩下 › 捷徑 › 记账")
            }
            Section("三、试一次") {
                Text("打开微信或支付宝里一笔账单的详情页，敲两下背面。第一次会问是否允许，选“始终允许”。")
                Text("单笔详情页最准。八达通、微信、支付宝的交易列表也可以，会把看得见的几笔一次记完，记过的不会重复记。")
                Text("记错了一批，到“账目”里点“撤销刚才一次记的”。")
                Text("账目按账单上的付款时间记。以前的账单在“账目”里找，不会出现在“今天”。")
            }
        }
        .navigationTitle("敲背面记账")
        .navigationBarTitleDisplayMode(.inline)
    }
}
