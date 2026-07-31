import SwiftUI
import AppKit

/// Files handed over by the Finder — dropped on the dock icon, "Open With", or
/// `open -a Hush …`. Held outside the App struct because the delegate exists
/// before the scene's state objects do.
final class OpenFileBus: ObservableObject {
    static let shared = OpenFileBus()
    @Published var pending: [URL] = []
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        OpenFileBus.shared.pending.append(contentsOf: urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct HushApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var prefs: Preferences
    @StateObject private var runtime: Runtime
    @StateObject private var engine: QueueEngine
    @StateObject private var updater = Updater()
    @StateObject private var prompt = SubtitlePrompt()

    init() {
        let p = Preferences()
        let rt = Runtime()
        _prefs = StateObject(wrappedValue: p)
        _runtime = StateObject(wrappedValue: rt)
        _engine = StateObject(wrappedValue: QueueEngine(
            runtime: rt,
            defaults: p.options,
            swearsProvider: { p.wordListURL }))
    }

    var body: some Scene {
        Window("Hush", id: "hush") {
            ContentView()
                .environmentObject(prefs)
                .environmentObject(runtime)
                .environmentObject(engine)
                .environmentObject(updater)
                .environmentObject(prompt)
                .preferredColorScheme(prefs.appearance.colorScheme)
                .frame(minWidth: 620, minHeight: 420)
                .onAppear {
                    prefs.appearance.apply()
                    AppIconAppearance.start()
                    engine.swearsProvider = { [weak prefs] in prefs?.wordListURL }
                    engine.autoStart = prefs.autoStart
                    runtime.onDetected = { [weak engine] in engine?.runtimeDidChange() }
                    runtime.detect()
                    // Dev harness: answer the subtitle question from the
                    // environment instead of a modal panel.
                    if let stub = ProcessInfo.processInfo.environment["HUSH_TEST_SRT"], !stub.isEmpty {
                        prompt.picker = { _ in URL(fileURLWithPath: stub) }
                    }
                    // Regenerable scratch left behind by a crash or force-quit.
                    Paths.clearWork()
                    if DevCapture.claimTour() { runCaptureTour() }
                }
                .onChange(of: prefs.options) { _, new in
                    engine.defaults = new
                    engine.recheckBlocked()
                }
                .onChange(of: prefs.autoStart) { _, new in engine.autoStart = new }
                .onChange(of: prefs.appearance) { _, _ in AppIconAppearance.apply() }
                .onReceive(OpenFileBus.shared.$pending) { urls in
                    guard !urls.isEmpty else { return }
                    engine.add(urls: urls)
                    OpenFileBus.shared.pending = []
                }
        }
        .defaultSize(width: 820, height: 560)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Videos…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { engine.add(urls: panel.urls) }
                }
                .keyboardShortcut("o")
            }
            CommandGroup(replacing: .appInfo) {
                Button("Check for Updates…") { updater.check() }
            }
        }
    }

    /// Walks the app's surfaces and snapshots each one; only ever runs with
    /// HUSH_SHOT_DIR set. See DevCapture.
    private func runCaptureTour() {
        Task { @MainActor in
            func wait(_ s: Double) async {
                try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
            }
            await wait(2.5); DevCapture.snap("01-running")
            await wait(6);   DevCapture.snap("02-progress")
            prefs.appearance = .light; await wait(1.2); DevCapture.snap("03-light")
            prefs.appearance = .dark;  await wait(1.2); DevCapture.snap("04-dark")
            prefs.appearance = .system
        }
    }
}
