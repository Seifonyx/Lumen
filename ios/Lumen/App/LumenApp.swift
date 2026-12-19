import SwiftUI
import LumenCore
import GoogleSignIn

@main @MainActor struct LumenApp: App {
    @State private var runtime: LumenRuntime
    @AppStorage("lumen.appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppDiagnostics.start()
        _ = FirebaseClientConfiguration.configure()
        UserDefaults.standard.removeObject(forKey: "lumen.auth-user")
        _runtime = State(initialValue: LumenRuntime())
    }
    private var preferredScheme: ColorScheme? {
        switch appearance { case "light": .light; case "dark": .dark; default: nil }
    }
    /// Google's sign-in return, or a lumen:// link (from a Shortcut, a widget or another app) to start a chat.
    private func open(_ url: URL) {
        if GIDSignIn.sharedInstance.handle(url) { return }
        guard case .newChat(let prompt)? = LumenLink(url: url) else { return }
        var request = ComposerRequest(text: prompt)
        #if DEBUG && targetEnvironment(simulator)
        // UI tests stand in for Siri's Ask Lumen (which sends) with a link; real links never send.
        if DebugIntegration.enabled, URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "send" }) == true {
            request.send = true
        }
        #endif
        LumenRequests.shared.pending = request
    }

    var body: some Scene {
        WindowGroup {
            @Bindable var updater = runtime.updater
            RootView(composer: runtime.composer, engine: runtime.engine, auth: runtime.auth,
                     connections: runtime.connections, sync: runtime.sync)
                .environment(runtime.dictation)
                .environment(runtime.readAloud)
                .environment(\.knowledge, runtime.knowledge)
                .environment(runtime.notifier)
                .environment(runtime.updater)
                .environment(LumenRequests.shared)
                // A newer version, offered once by itself; afterwards it waits in Settings › About.
                .sheet(item: $updater.offer) { update in
                    UpdateSheet(update: update)
                        .environment(runtime.updater)
                        .preferredColorScheme(preferredScheme)
                        .tint(LumenPalette.ink)
                        .toggleStyle(LumenSwitchStyle())
                }
                .preferredColorScheme(preferredScheme)
                // Ordinary controls (Back, Done, menus) take the text colour: Lumen's own colour is kept for the
                // few buttons that matter on each screen, such as Send.
                .tint(LumenPalette.ink)
                .toggleStyle(LumenSwitchStyle())
                .task { await runtime.start() }
                .task { await runtime.updater.start() }
                .onChange(of: runtime.auth.currentUser?.id) { _, _ in runtime.accountChanged() }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    runtime.sync.retry()
                    Task { await runtime.updater.checkIfDue(offering: true) }
                }
                .onOpenURL(perform: open)
        }
    }
}
