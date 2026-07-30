import Foundation
import SwiftUI

enum Paths {
    static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(AppIdentity.supportFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let venv = appSupport.appendingPathComponent("venv", isDirectory: true)
    static let venvCleanvid = venv.appendingPathComponent("bin/cleanvid")
    static let venvPython = venv.appendingPathComponent("bin/python3")
    static let swears = appSupport.appendingPathComponent("swears.txt")

    /// Per-job scratch. Everything cleanvid derives from the subtitle path lands
    /// here instead of in the user's media folder.
    static let work: URL = {
        let dir = appSupport.appendingPathComponent("work", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func workDir(for id: UUID) -> URL {
        let dir = work.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func clearWork() {
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
}

enum ToolState: Equatable {
    case unknown
    case missing
    case found(path: String, version: String?)

    var path: String? {
        if case .found(let p, _) = self { return p }
        return nil
    }
    var isFound: Bool { path != nil }
    var version: String? {
        if case .found(_, let v) = self { return v }
        return nil
    }
}

@MainActor
final class Runtime: ObservableObject {
    @Published var ffmpeg: ToolState = .unknown
    @Published var ffprobe: ToolState = .unknown
    @Published var cleanvid: ToolState = .unknown
    @Published var python: ToolState = .unknown
    @Published var brewPath: String? = nil

    @Published var busy: Bool = false
    @Published var busyLabel: String = ""
    @Published var log: [String] = []

    /// User overrides, persisted. Empty string means "detect".
    @AppStorage("ffmpegOverride") var ffmpegOverride: String = ""
    @AppStorage("cleanvidOverride") var cleanvidOverride: String = ""

    private var runningProcess: Process?

    /// Fired whenever detection finishes. Detection is asynchronous, so anything
    /// that refuses to act until the tools exist — probing, the queue pump — has
    /// to be nudged again afterwards or it waits forever.
    var onDetected: (() -> Void)?

    var ready: Bool { ffmpeg.isFound && ffprobe.isFound && cleanvid.isFound }

    var toolDirectories: [String] {
        var dirs: [String] = []
        if let p = ffmpeg.path { dirs.append((p as NSString).deletingLastPathComponent) }
        if let p = cleanvid.path { dirs.append((p as NSString).deletingLastPathComponent) }
        return dirs
    }

    // MARK: - Detection

    private var detecting = false

    func detect() {
        // onAppear can fire more than once, and each detection spawns half a dozen
        // `-version` subprocesses. One at a time is plenty.
        guard !detecting else { return }
        detecting = true
        let ffOverride = ffmpegOverride
        let cvOverride = cleanvidOverride
        Task.detached(priority: .userInitiated) {
            let ffmpeg = Self.locate("ffmpeg", override: ffOverride)
            let ffprobe: ToolState = {
                // ffprobe almost always sits beside ffmpeg; prefer that pairing so
                // a hand-picked ffmpeg doesn't get silently mixed with another build.
                if let ff = ffmpeg.path {
                    let sibling = (ff as NSString).deletingLastPathComponent + "/ffprobe"
                    if FileManager.default.isExecutableFile(atPath: sibling) {
                        return .found(path: sibling, version: Self.version(of: sibling, args: ["-version"]))
                    }
                }
                return Self.locate("ffprobe", override: "")
            }()

            var cleanvid: ToolState = .missing
            if !cvOverride.isEmpty, FileManager.default.isExecutableFile(atPath: cvOverride) {
                cleanvid = .found(path: cvOverride, version: Self.cleanvidVersion(nil))
            } else if FileManager.default.isExecutableFile(atPath: Paths.venvCleanvid.path) {
                cleanvid = .found(path: Paths.venvCleanvid.path, version: Self.cleanvidVersion(Paths.venvPython.path))
            } else {
                let found = Self.locate("cleanvid", override: "")
                if let p = found.path { cleanvid = .found(path: p, version: Self.cleanvidVersion(nil)) }
            }

            let python = Self.locate("python3", override: "")
            let brew = Self.which("brew")
            let resolvedCleanvid = cleanvid

            await MainActor.run {
                self.ffmpeg = ffmpeg
                self.ffprobe = ffprobe
                self.cleanvid = resolvedCleanvid
                self.python = python
                self.brewPath = brew
                self.detecting = false
                self.onDetected?()
            }
        }
    }

    nonisolated private static func locate(_ name: String, override: String) -> ToolState {
        if !override.isEmpty {
            if FileManager.default.isExecutableFile(atPath: override) {
                return .found(path: override, version: version(of: override, args: ["-version"]))
            }
            return .missing
        }
        let candidates = ["/opt/homebrew/bin/", "/usr/local/bin/", "/opt/local/bin/", "/usr/bin/"]
            .map { $0 + name }
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            return .found(path: c, version: version(of: c, args: ["-version"]))
        }
        if let p = which(name) {
            return .found(path: p, version: version(of: p, args: ["-version"]))
        }
        return .missing
    }

    nonisolated private static func which(_ name: String) -> String? {
        let r = Shell.run("/usr/bin/env", ["which", name], timeout: 10)
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.ok && !p.isEmpty && FileManager.default.isExecutableFile(atPath: p)) ? p : nil
    }

    nonisolated private static func version(of path: String, args: [String]) -> String? {
        // ffmpeg wants `-version`, python wants `--version`; asking python for
        // `-version` gets you "Unknown option: -e" printed as the version.
        let flag = (path as NSString).lastPathComponent.hasPrefix("python") ? ["--version"] : args
        let r = Shell.run(path, flag, timeout: 10)
        guard let first = (r.stdout + r.stderr).split(separator: "\n").first else { return nil }
        // "ffmpeg version 7.1 Copyright (c) ..." -> "7.1"
        let parts = first.split(separator: " ")
        if let idx = parts.firstIndex(of: "version"), idx + 1 < parts.count {
            return String(parts[idx + 1])
        }
        return String(first.prefix(40))
    }

    nonisolated private static func cleanvidVersion(_ pythonPath: String?) -> String? {
        let py = pythonPath ?? "/usr/bin/python3"
        guard FileManager.default.isExecutableFile(atPath: py) else { return nil }
        let r = Shell.run(py, ["-c", "import importlib.metadata as m; print(m.version('cleanvid'))"], timeout: 20)
        let v = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.ok && !v.isEmpty) ? v : nil
    }

    /// cleanvid's own swears.txt, used to seed the editable list. The app does not
    /// ship a word list of its own.
    func bundledSwearsPath() -> String? {
        guard let cv = cleanvid.path else { return nil }
        let py = FileManager.default.isExecutableFile(atPath: Paths.venvPython.path)
            ? Paths.venvPython.path
            : ((cv as NSString).deletingLastPathComponent + "/python3")
        guard FileManager.default.isExecutableFile(atPath: py) else { return nil }
        let r = Shell.run(py, ["-c", "import os, cleanvid; print(os.path.join(os.path.dirname(cleanvid.__file__), 'swears.txt'))"], timeout: 20)
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.ok && FileManager.default.fileExists(atPath: p)) ? p : nil
    }

    // MARK: - Install

    func installCleanvid(upgrade: Bool) {
        guard !busy else { return }
        guard let py = python.path else {
            log.append("no python3 found — install the Xcode command line tools or Homebrew python")
            return
        }
        busy = true
        busyLabel = upgrade ? "upgrading cleanvid" : "installing cleanvid"
        log.removeAll()
        appendLog("using python: \(py)")
        appendLog("venv: \(Paths.venv.path)")

        let venvExists = FileManager.default.fileExists(atPath: Paths.venvPython.path)
        let steps: [(String, [String])] = {
            var s: [(String, [String])] = []
            if !venvExists {
                s.append((py, ["-m", "venv", Paths.venv.path]))
            }
            s.append((Paths.venvPython.path, ["-m", "pip", "install", "--upgrade", "pip"]))
            s.append((Paths.venvPython.path, ["-m", "pip", "install", "--upgrade", "cleanvid"]))
            return s
        }()

        runSequence(steps) { [weak self] ok in
            guard let self else { return }
            self.appendLog(ok ? "done." : "failed — see the log above.")
            self.busy = false
            self.busyLabel = ""
            self.detect()
        }
    }

    func installFFmpegViaHomebrew() {
        guard !busy, let brew = brewPath else { return }
        busy = true
        busyLabel = "installing ffmpeg"
        log.removeAll()
        appendLog("this runs: \(brew) install ffmpeg")
        runSequence([(brew, ["install", "ffmpeg"])]) { [weak self] ok in
            guard let self else { return }
            self.appendLog(ok ? "done." : "failed — see the log above.")
            self.busy = false
            self.busyLabel = ""
            self.detect()
        }
    }

    func removeManagedRuntime() {
        guard !busy else { return }
        try? FileManager.default.removeItem(at: Paths.venv)
        log.removeAll()
        appendLog("removed \(Paths.venv.path)")
        detect()
    }

    func cancelInstall() {
        runningProcess?.terminate()
        runningProcess = nil
        busy = false
        busyLabel = ""
        appendLog("cancelled.")
    }

    private func runSequence(_ steps: [(String, [String])], done: @escaping (Bool) -> Void) {
        var remaining = steps
        guard !remaining.isEmpty else { done(true); return }
        let step = remaining.removeFirst()
        appendLog("$ \(step.0) \(step.1.joined(separator: " "))")
        runningProcess = Shell.stream(step.0, step.1, onLine: { [weak self] line in
            self?.appendLog(line)
        }, onExit: { [weak self] status in
            guard let self else { return }
            self.runningProcess = nil
            if status != 0 {
                self.appendLog("exit \(status)")
                done(false)
            } else {
                self.runSequence(remaining, done: done)
            }
        })
        if runningProcess == nil { done(false) }
    }

    private func appendLog(_ line: String) {
        log.append(line)
        if log.count > 800 { log.removeFirst(log.count - 800) }
    }
}
