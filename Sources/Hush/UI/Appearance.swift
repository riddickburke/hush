import SwiftUI
import AppKit

/// Light, dark, or whatever the system is doing. That is the entire theming story
/// here — the palette comes from the system, not from us.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// SwiftUI's preferredColorScheme does not reach the window chrome or the
    /// file dialogs, so NSApp gets told as well.
    ///
    /// NSApp is an implicitly-unwrapped optional that is still nil during
    /// App.init() — touching it there is an immediate trap, not a no-op.
    func apply() {
        guard NSApp != nil else { return }
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
final class Preferences: ObservableObject {
    @Published var appearance: Appearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            appearance.apply()
        }
    }

    @Published var options: CleanOptions {
        didSet { persist(options, key: "defaults") }
    }

    @Published var useOwnWordList: Bool {
        didSet { UserDefaults.standard.set(useOwnWordList, forKey: "useOwnWordList") }
    }

    @Published var autoStart: Bool {
        didSet { UserDefaults.standard.set(autoStart, forKey: "autoStart") }
    }

    init() {
        let d = UserDefaults.standard
        appearance = Appearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        useOwnWordList = d.bool(forKey: "useOwnWordList")
        autoStart = d.object(forKey: "autoStart") as? Bool ?? true
        if let data = d.data(forKey: "defaults"),
           let decoded = try? JSONDecoder().decode(CleanOptions.self, from: data) {
            options = decoded
        } else {
            options = CleanOptions()
        }
    }

    var wordListURL: URL? { useOwnWordList ? Paths.swears : nil }

    private func persist<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Word list file (same contract as scrub, different surface)

enum WordList {
    static func load() -> String {
        (try? String(contentsOf: Paths.swears, encoding: .utf8)) ?? ""
    }

    static func save(_ text: String) throws {
        try text.write(to: Paths.swears, atomically: true, encoding: .utf8)
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: Paths.swears.path) }

    /// Seeds from cleanvid's own list rather than shipping one. The source file is
    /// only ever read.
    static func seed(from path: String) throws {
        try save(try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8))
    }

    static func entryCount(_ text: String) -> Int {
        text.split(separator: "\n").filter {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#")
        }.count
    }
}
