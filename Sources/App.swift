import SwiftUI

@main
struct EmulatorApp: App {
    @StateObject private var fileStore = QEMUFileStore()
    @StateObject private var library = DeviceLibrary()
    @StateObject private var builtInJIT = BuiltInJIT.shared

    var body: some Scene {
        WindowGroup {
            ClassicRootView()
                .environmentObject(fileStore)
                .environmentObject(library)
                .environmentObject(builtInJIT)
        }
    }
}

/// The pages, or the screen of the device while one runs.
struct ClassicRootView: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @Environment(\.scenePhase) private var scenePhase
    /// Pages can be chosen with the launch argument -page, for test/ui.
    @State private var selectedTab = UserDefaults.standard.integer(forKey: "page")
    /// How often each one was chosen while it was shown already, which leads back to its first page
    @State private var returns = [0, 0, 0]

    var body: some View {
        Group {
            if let engine = fileStore.engine {
                EmulatorScreen(engine: engine)
            } else {
                pages
            }
        }
        .preferredColorScheme(fileStore.engine == nil ? Classic.look.scheme : .dark)
        .onAppear { fileStore.waitForJIT() }
        .onChange(of: scenePhase) { _, phase in
            fileStore.setInBackground(phase == .background)
            if phase == .active {
                Look.shared.followSystem()
                fileStore.waitForJIT()
            } else {
                fileStore.stopWaitingForJIT()
            }
        }
    }

    private var pages: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // Each keeps the page that it is on.
                ZStack {
                    tab(0) { HomePage { selectedTab = 1 } }
                    tab(1) { VersionsPage() }
                    tab(2) { SettingsPage() }
                }
                if Classic.look.style != .glass { tabBar }
            }
            if Classic.look.style == .glass { tabBar }
        }
        .tint(Classic.detail)
    }

    private var tabBar: some View {
        ClassicTabBar(selection: Binding { selectedTab } set: { tab in
            if tab == selectedTab { returns[tab] += 1 } else { selectedTab = tab }
        })
    }

    private func tab(_ index: Int, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack { content() }
            .environment(\.returnsToFirstPage, returns[index])
            .environment(\.isTabShown, selectedTab == index)
            .opacity(selectedTab == index ? 1 : 0)
            .allowsHitTesting(selectedTab == index)
    }
}
