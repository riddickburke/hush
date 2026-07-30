import AppKit
import SwiftUI

/// Development-only screenshot harness, entirely gated behind an environment
/// variable so it costs nothing at runtime.
///
///     HUSH_SHOT_DIR=/tmp/shots open -a Hush …
///
/// An app can always snapshot its own views, which means this works on a machine
/// where the terminal has not been granted Screen Recording. That is the whole
/// reason it exists — checking the layout is otherwise impossible headless.
enum DevCapture {
    static var directory: URL? = {
        guard let raw = ProcessInfo.processInfo.environment["HUSH_SHOT_DIR"], !raw.isEmpty else { return nil }
        let url = URL(fileURLWithPath: raw)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static var enabled: Bool { directory != nil }

    /// onAppear can fire more than once for the same scene; two overlapping tours
    /// race and each snapshot lands a step out of sync.
    private static var tourStarted = false

    @MainActor
    static func claimTour() -> Bool {
        guard enabled, !tourStarted else { return false }
        tourStarted = true
        return true
    }

    /// Posts a real key event into the app's own event queue, which is the same
    /// path a physical keypress takes — so this exercises the actual monitor and
    /// the typing gate, not a stubbed-out copy of them.
    @MainActor
    static func press(_ character: String, keyCode: UInt16) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)
        else { return }
        NSApp.postEvent(event, atStart: false)
    }

    @MainActor
    static func snap(_ name: String) {
        guard let directory,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let view = window.contentView,
              view.bounds.width > 1 else { return }

        // Caveat worth knowing before trusting the output: Liquid Glass surfaces
        // and List are composited by the window server rather than drawn into the
        // view's own layer, so they come back blank here. This is useful for
        // checking layout and copy, not for checking materials. The APIs that
        // would capture them (ScreenCaptureKit; CGWindowListCreateImage, removed
        // in macOS 26) both require Screen Recording permission.
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
