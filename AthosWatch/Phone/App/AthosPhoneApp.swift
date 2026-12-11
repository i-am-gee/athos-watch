import SwiftUI

@main
struct AthosPhoneApp: App {
    @StateObject private var store = PromiseStore()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .tint(Theme.accent)
        }
    }
}

struct RootTabView: View {
    /// 支持启动参数：模拟器里没法脚本点击 TabBar，
    /// 直接让某一页成为首屏，截图和验收才有稳定的入口。
    @State private var selection = Self.initialTab

    private static var initialTab: Int {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-showAudio") { return 1 }
        if args.contains("-showReview") { return 2 }
        return 0
    }

    var body: some View {
        TabView(selection: $selection) {
            PromiseHomeView()
                .tabItem { Label("答应了什么", systemImage: "checkmark.seal.fill") }
                .tag(0)

            // 录音放在中间：它是每天都会翻的东西，不是设置项。
            AudioLibraryView()
                .tabItem { Label("录音", systemImage: "waveform.circle.fill") }
                .tag(1)

            ReviewView()
                .tabItem { Label("复盘", systemImage: "chart.bar.doc.horizontal") }
                .tag(2)
        }
    }
}
