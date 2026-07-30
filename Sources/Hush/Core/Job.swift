import Foundation
import SwiftUI

enum JobStatus: Equatable {
    case queued
    case probing
    /// Nothing to read the words out of. Not a failure — the app asks for a file
    /// and carries on, which is the whole flow for a video with no subtitles.
    case needsSubtitles(String)
    case preparing
    case running
    case done
    case unaltered      // cleanvid found nothing to mute, so it wrote nothing
    case failed(String)
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .done, .unaltered, .failed, .cancelled: return true
        default: return false
        }
    }

    var isActive: Bool {
        switch self {
        case .probing, .preparing, .running: return true
        default: return false
        }
    }

    /// Waiting on the person, not on the machine.
    var isBlocked: Bool {
        if case .needsSubtitles = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .queued: return "queued"
        case .probing: return "probing"
        case .needsSubtitles: return "needs subtitles"
        case .preparing: return "preparing"
        case .running: return "running"
        case .done: return "done"
        case .unaltered: return "nothing to mute"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }

    /// The reason, when there is one worth showing.
    var detail: String? {
        switch self {
        case .needsSubtitles(let why): return why
        case .failed(let why): return why
        default: return nil
        }
    }
}

@MainActor
final class Job: ObservableObject, Identifiable {
    let id = UUID()
    let input: URL

    @Published var status: JobStatus = .queued
    @Published var info: MediaInfo? = nil
    @Published var plan: SubtitlePlan? = nil
    @Published var options: CleanOptions
    @Published var explicitSubs: URL? = nil

    /// Fraction of the expected output written so far. Always an estimate — see
    /// `progressIsMeasured`.
    @Published var progress: Double = 0
    @Published var bytesWritten: Int64 = 0
    @Published var expectedBytes: Int64 = 0
    @Published var indeterminate: Bool = false

    @Published var log: [String] = []
    @Published var outputURL: URL? = nil
    @Published var cleanSubsURL: URL? = nil
    @Published var commandLine: String = ""
    @Published var startedAt: Date? = nil
    @Published var finishedAt: Date? = nil

    /// cleanvid runs ffmpeg with `-nostats -loglevel error`, so no real progress
    /// ever reaches us. What the meter shows is bytes landed in the output file
    /// against the input's size — a measured number, but only an approximation of
    /// completion. Never presented as anything else.
    let progressIsMeasured = false

    init(input: URL, options: CleanOptions) {
        self.input = input
        self.options = options
    }

    var name: String { input.lastPathComponent }

    var elapsed: TimeInterval? {
        guard let startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }

    var eta: TimeInterval? {
        guard status == .running, progress > 0.02, progress < 1, let e = elapsed else { return nil }
        return e * (1 - progress) / progress
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    func reset() {
        status = .queued
        progress = 0
        bytesWritten = 0
        indeterminate = false
        log.removeAll()
        outputURL = nil
        cleanSubsURL = nil
        startedAt = nil
        finishedAt = nil
    }
}

// MARK: - Formatting helpers used across the UI

enum Fmt {
    static func duration(_ seconds: TimeInterval?) -> String {
        guard let s = seconds, s.isFinite, s >= 0 else { return "--:--" }
        let total = Int(s.rounded())
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec)
                     : String(format: "%d:%02d", m, sec)
    }

    static func bytes(_ b: Int64) -> String {
        guard b > 0 else { return "0 B" }
        let units = ["B", "K", "M", "G", "T"]
        var value = Double(b)
        var idx = 0
        while value >= 1024, idx < units.count - 1 { value /= 1024; idx += 1 }
        return idx == 0 ? "\(Int(value)) B" : String(format: "%.1f%@", value, units[idx])
    }

    static func percent(_ f: Double) -> String {
        guard f.isFinite else { return "  0%" }
        return String(format: "%3d%%", Int((max(0, min(1, f)) * 100).rounded()))
    }
}
