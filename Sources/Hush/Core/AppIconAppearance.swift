import AppKit

/// Swaps the Dock icon between the black-tile and white-tile variants as the
/// system appearance changes.
///
/// The choice is made on **contrast, not matching**: the Dock is light in light
/// mode, so the black tile is the one that stands out there, and the white tile
/// is the one that stands out on a dark Dock. Matching the appearance instead
/// would sink a black icon into a black Dock.
///
/// Only the Dock icon can change at runtime. The Finder's icon comes from
/// CFBundleIconFile and stays whatever the bundle shipped.
@MainActor
enum AppIconAppearance {
    private static var observer: NSKeyValueObservation?

    static func start() {
        guard NSApp != nil else { return }
        apply()
        observer = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in apply() }
        }
    }

    static func stop() {
        observer?.invalidate()
        observer = nil
    }

    static func apply() {
        guard NSApp != nil else { return }
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let resource = isDark ? "AppIcon-white" : "AppIcon-black"

        guard let url = Bundle.main.url(forResource: resource, withExtension: "icns"),
              let image = NSImage(contentsOf: url) else {
            // Running unbundled, or an old bundle without both variants: leave
            // whatever icon is already there rather than blanking it.
            return
        }
        NSApp.applicationIconImage = image
    }
}
