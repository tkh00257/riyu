import SwiftUI

@main
struct RiyuApp: App {
    @StateObject private var store = Store.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .onChange(of: phase, initial: true) { _, p in
                    if p == .active { Task { await store.wake() } }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @State private var tab = RootView.initialTab

    static var initialTab: Int {
        #if DEBUG
        return UserDefaults.standard.integer(forKey: "tab")
        #else
        return 0
        #endif
    }

    var body: some View {
        TabView(selection: $tab) {
            TodayView().tabItem { Label("今天", systemImage: "sun.max") }.tag(0)
            EntriesView().tabItem { Label("账目", systemImage: "list.bullet") }.tag(1)
            PlanView().tabItem { Label("计划", systemImage: "calendar") }.tag(2)
            StatsView().tabItem { Label("统计", systemImage: "chart.bar") }.tag(3)
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }.tag(4)
        }
        .alert("提示", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
    }
}
