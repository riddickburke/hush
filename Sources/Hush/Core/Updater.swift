import Foundation
import AppKit
import SwiftUI

enum AppInfo {
    /// Read from the bundle, which build.sh generates from the VERSION file. That
    /// file is the only place the number lives.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// owner/repo, also stamped in by build.sh. The key is deliberately
    /// app-neutral: Core is byte-identical across both apps.
    static var updateRepo: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "UpdateRepo") as? String
        guard let value, !value.isEmpty, value.contains("/") else { return nil }
        return value
    }

    static var bundleURL: URL { Bundle.main.bundleURL }

    /// Running from `swift run` there is no .app to replace.
    static var isBundled: Bool { bundleURL.pathExtension == "app" }
}

struct Release: Equatable {
    var tag: String
    var version: String
    var notes: String
    var zipURL: URL?
    var pageURL: URL?
}

@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(Release)
        case downloading(Double)
        case readyToRestart
        case failed(String)
    }

    @Published var state: State = .idle
    @Published var lastChecked: Date? = nil

    private var stagedApp: URL? = nil

    var canCheck: Bool {
        if case .checking = state { return false }
        if case .downloading = state { return false }
        return AppInfo.updateRepo != nil
    }

    func check() {
        guard let repo = AppInfo.updateRepo else {
            state = .failed("no update repository configured")
            return
        }
        state = .checking
        Task {
            do {
                let release = try await fetchLatest(repo: repo)
                lastChecked = Date()
                if Self.compare(release.version, AppInfo.version) > 0 {
                    state = .available(release)
                } else {
                    state = .upToDate(AppInfo.version)
                }
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func download(_ release: Release) {
        guard let zip = release.zipURL else {
            if let page = release.pageURL { NSWorkspace.shared.open(page) }
            return
        }
        guard AppInfo.isBundled else {
            state = .failed("not running from an .app bundle — nothing to replace")
            return
        }
        state = .downloading(0)
        Task {
            do {
                let staged = try await downloadAndStage(zip)
                stagedApp = staged
                state = .readyToRestart
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// Hands the swap to a detached shell script, because the bundle being
    /// replaced is the one currently executing — the process has to be gone
    /// before its own directory can be overwritten.
    func installAndRestart() {
        guard let staged = stagedApp, AppInfo.isBundled else { return }
        let target = AppInfo.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier

        let script = """
        #!/bin/sh
        set -e
        TARGET="$1"
        NEW="$2"
        PID="$3"
        case "$TARGET" in
          *.app) ;;
          *) exit 1 ;;
        esac
        [ -d "$NEW" ] || exit 1
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          sleep 0.2
          i=$((i+1))
          [ "$i" -gt 150 ] && exit 1
        done
        rm -rf "$TARGET"
        /usr/bin/ditto "$NEW" "$TARGET"
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        /usr/bin/open "$TARGET"
        rm -rf "$(dirname "$NEW")"
        """

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(AppIdentity.name.lowercased())-update-\(UUID().uuidString).sh")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [scriptURL.path, target.path, staged.path, String(pid)]
            try proc.run()
        } catch {
            state = .failed("could not start the installer: \(error.localizedDescription)")
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: - Network

    private func fetchLatest(repo: String) async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("\(AppIdentity.name.lowercased())/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 {
            throw UpdateError.message("no releases published yet")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.message("github returned \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdateError.message("could not read the release feed")
        }

        let tag = (root["tag_name"] as? String) ?? ""
        let assets = (root["assets"] as? [[String: Any]]) ?? []
        let zip = assets.first { ($0["name"] as? String)?.lowercased().hasSuffix(".zip") == true }
        let zipURL = (zip?["browser_download_url"] as? String).flatMap(URL.init(string:))

        return Release(
            tag: tag,
            version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
            notes: (root["body"] as? String) ?? "",
            zipURL: zipURL,
            pageURL: (root["html_url"] as? String).flatMap(URL.init(string:)))
    }

    private func downloadAndStage(_ url: URL) async throws -> URL {
        let (tempFile, response) = try await URLSession.shared.download(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.message("download failed (\((response as? HTTPURLResponse)?.statusCode ?? -1))")
        }

        let stageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(AppIdentity.name.lowercased())-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

        let zipPath = stageDir.appendingPathComponent("download.zip")
        try FileManager.default.moveItem(at: tempFile, to: zipPath)

        let unpack = stageDir.appendingPathComponent("unpacked", isDirectory: true)
        let result = Shell.run("/usr/bin/ditto", ["-x", "-k", zipPath.path, unpack.path], timeout: 180)
        guard result.ok else {
            throw UpdateError.message("could not unpack the download: \(result.stderr)")
        }

        // Only ever install something that is actually an app bundle.
        guard let app = try Self.findApp(in: unpack) else {
            throw UpdateError.message("the download did not contain a .app")
        }
        return app
    }

    nonisolated private static func findApp(in dir: URL) throws -> URL? {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        if let direct = entries.first(where: { $0.pathExtension == "app" }) { return direct }
        for entry in entries {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue,
               let nested = try findApp(in: entry) {
                return nested
            }
        }
        return nil
    }

    /// Numeric-component comparison. Returns > 0 when `a` is newer than `b`.
    nonisolated static func compare(_ a: String, _ b: String) -> Int {
        let lhs = a.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let rhs = b.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }
}

enum UpdateError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
