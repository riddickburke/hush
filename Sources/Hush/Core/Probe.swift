import Foundation

struct AudioStream: Identifiable, Equatable {
    let index: Int              // absolute stream index, which is what cleanvid wants
    let codec: String
    let sampleRate: String
    let channels: Int
    let layout: String
    let language: String
    let title: String?

    var id: Int { index }

    var summary: String {
        var parts = ["\(index):", codec]
        if !sampleRate.isEmpty { parts.append("\(sampleRate) Hz") }
        parts.append(layout.isEmpty ? "\(channels) ch" : layout)
        parts.append(language)
        if let title, !title.isEmpty { parts.append("“\(title)”") }
        return parts.joined(separator: " ")
    }
}

struct SubtitleStream: Identifiable, Equatable {
    let index: Int
    let codec: String
    let language: String
    let title: String?

    var id: Int { index }

    /// Image-based subtitle formats carry no text, so there is nothing to match
    /// a word list against — these can't be used no matter what ffmpeg is asked.
    var isTextBased: Bool {
        ["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text", "eia_608", "subviewer"].contains(codec)
    }

    var summary: String {
        var parts = ["\(index):", codec, language]
        if let title, !title.isEmpty { parts.append("“\(title)”") }
        if !isTextBased { parts.append("(image-based)") }
        return parts.joined(separator: " ")
    }
}

struct MediaInfo: Equatable {
    var duration: Double?
    var sizeBytes: Int64
    var container: String
    var videoCodec: String?
    var audio: [AudioStream]
    var subtitles: [SubtitleStream]

    static let empty = MediaInfo(duration: nil, sizeBytes: 0, container: "", videoCodec: nil, audio: [], subtitles: [])
}

enum ProbeError: LocalizedError {
    case noFFprobe
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noFFprobe: return "ffprobe not found"
        case .failed(let m): return m
        }
    }
}

enum Probe {
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mkv", "avi", "mov", "wmv", "flv", "webm", "mpg", "mpeg",
        "m2ts", "ts", "vob", "ogv", "3gp", "divx", "asf", "rmvb", "mts"
    ]

    static func probe(_ url: URL, ffprobePath: String) throws -> MediaInfo {
        let r = Shell.run(ffprobePath,
                          ["-v", "quiet", "-print_format", "json",
                           "-show_format", "-show_streams", url.path],
                          timeout: 60)
        guard r.ok else {
            throw ProbeError.failed("ffprobe exited \(r.status): \(r.stderr.isEmpty ? "no output" : r.stderr.prefix(200).description)")
        }
        guard !r.stdout.isEmpty, let data = r.stdout.data(using: .utf8) else {
            throw ProbeError.failed("ffprobe exited 0 but produced no output")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ProbeError.failed("ffprobe returned unparseable json (\(r.stdout.count) bytes)")
        }

        let format = root["format"] as? [String: Any] ?? [:]
        let streams = root["streams"] as? [[String: Any]] ?? []

        var info = MediaInfo.empty
        info.duration = (format["duration"] as? String).flatMap(Double.init)
        let onDisk = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        info.sizeBytes = (format["size"] as? String).flatMap { Int64($0) } ?? onDisk?.int64Value ?? 0
        info.container = (format["format_name"] as? String) ?? url.pathExtension

        for s in streams {
            let type = s["codec_type"] as? String ?? ""
            let index = s["index"] as? Int ?? -1
            let codec = s["codec_name"] as? String ?? "unknown"
            let tags = s["tags"] as? [String: Any] ?? [:]
            let lang = (tags["language"] as? String) ?? (tags["LANGUAGE"] as? String) ?? "und"
            let title = (tags["title"] as? String) ?? (tags["TITLE"] as? String)

            switch type {
            case "video":
                if info.videoCodec == nil, codec != "mjpeg", codec != "png" { info.videoCodec = codec }
            case "audio":
                info.audio.append(AudioStream(
                    index: index,
                    codec: codec,
                    sampleRate: (s["sample_rate"] as? String) ?? "",
                    channels: (s["channels"] as? Int) ?? 0,
                    layout: (s["channel_layout"] as? String) ?? "",
                    language: lang,
                    title: title))
            case "subtitle":
                info.subtitles.append(SubtitleStream(index: index, codec: codec, language: lang, title: title))
            default:
                break
            }
        }
        return info
    }
}

// MARK: - Subtitle resolution
//
// cleanvid, left to itself, writes `<video>.eng.srt` next to the source when it
// extracts embedded subtitles, and derives `_utf8` / `_clean` / `.edl` / `.json`
// paths from whatever subtitle path it was handed. Resolving subtitles here and
// handing it a copy in the job's work directory is what keeps the user's media
// folder untouched.

enum SubtitlePlan: Equatable {
    case explicit(URL)                       // user picked a file
    case sidecar(URL)                        // found next to the video
    case embedded(SubtitleStream)            // extract with ffmpeg
    case download                            // hand off to cleanvid/subliminal
    case unavailable(String)                 // reason, shown as a distinct state

    var shortLabel: String {
        switch self {
        case .explicit(let u): return "srt: \(u.lastPathComponent)"
        case .sidecar(let u): return "sidecar: \(u.lastPathComponent)"
        case .embedded(let s): return "embedded \(s.index) (\(s.codec)/\(s.language))"
        case .download: return "download"
        case .unavailable: return "none"
        }
    }
}

enum SubtitleResolver {
    /// Sidecar files, preferring an exact language match, then a bare `.srt`.
    static func sidecar(for video: URL, lang: String) -> URL? {
        let dir = video.deletingLastPathComponent()
        let base = video.deletingPathExtension().lastPathComponent.lowercased()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }

        let srts = entries.filter { ["srt", "ass", "ssa", "vtt"].contains($0.pathExtension.lowercased()) }
        let matching = srts.filter { $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(base) }
        guard !matching.isEmpty else { return nil }

        let two = String(lang.prefix(2)).lowercased()
        func score(_ u: URL) -> Int {
            let stem = u.deletingPathExtension().lastPathComponent.lowercased()
            let suffix = stem.dropFirst(base.count).trimmingCharacters(in: CharacterSet(charactersIn: ".-_ "))
            if suffix.isEmpty { return 2 }
            if suffix == lang.lowercased() || suffix == two { return 3 }
            // Anything the app itself produced is not an input.
            if suffix.contains("clean") || suffix.contains("utf8") { return -1 }
            return 1
        }
        return matching.map { ($0, score($0)) }
            .filter { $0.1 > 0 }
            .max { $0.1 < $1.1 }?.0
    }

    static func plan(for video: URL, info: MediaInfo, options: CleanOptions, explicit: URL?) -> SubtitlePlan {
        if let explicit { return .explicit(explicit) }

        let lang = options.lang
        let two = String(lang.prefix(2)).lowercased()

        func embeddedMatch() -> SubtitleStream? {
            let text = info.subtitles.filter { $0.isTextBased }
            if let exact = text.first(where: { $0.language.lowercased() == lang.lowercased() || $0.language.lowercased() == two }) {
                return exact
            }
            return text.first
        }

        switch options.subtitleSource {
        case .sidecarOnly:
            if let s = sidecar(for: video, lang: lang) { return .sidecar(s) }
            return .unavailable("no .srt next to the video")

        case .embeddedOnly:
            if let e = embeddedMatch() { return .embedded(e) }
            if info.subtitles.isEmpty { return .unavailable("no subtitle tracks in this file") }
            return .unavailable("subtitle tracks are image-based (\(info.subtitles.map(\.codec).joined(separator: ", ")))")

        case .download:
            if let s = sidecar(for: video, lang: lang) { return .sidecar(s) }
            if let e = embeddedMatch() { return .embedded(e) }
            return .download

        case .auto:
            if let s = sidecar(for: video, lang: lang) { return .sidecar(s) }
            if let e = embeddedMatch() { return .embedded(e) }
            if info.subtitles.isEmpty {
                return .unavailable("no subtitles — add an .srt or switch the source to download")
            }
            return .unavailable("only image-based subtitles (\(info.subtitles.map(\.codec).joined(separator: ", ")))")
        }
    }

    /// Materialises the plan into a file inside `workDir`. Returns nil when the
    /// plan is `.download`, which means cleanvid handles it.
    static func materialise(_ plan: SubtitlePlan, video: URL, workDir: URL,
                            ffmpegPath: String, log: (String) -> Void) throws -> URL? {
        let dest = workDir.appendingPathComponent("subs.srt")

        switch plan {
        case .download:
            return nil

        case .unavailable(let reason):
            throw ProbeError.failed(reason)

        case .explicit(let src), .sidecar(let src):
            if src.pathExtension.lowercased() == "srt" {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: src, to: dest)
            } else {
                // ass/ssa/vtt need converting; pysrt only reads SubRip.
                log("converting \(src.lastPathComponent) to srt")
                let r = Shell.run(ffmpegPath, ["-hide_banner", "-loglevel", "error", "-y",
                                               "-i", src.path, dest.path], timeout: 120)
                guard r.ok, FileManager.default.fileExists(atPath: dest.path) else {
                    throw ProbeError.failed("could not convert \(src.lastPathComponent): \(r.stderr)")
                }
            }
            return dest

        case .embedded(let stream):
            log("extracting subtitle stream \(stream.index) (\(stream.codec))")
            let r = Shell.run(ffmpegPath, ["-hide_banner", "-loglevel", "error", "-y",
                                           "-i", video.path,
                                           "-map", "0:\(stream.index)",
                                           "-c:s", "srt", dest.path], timeout: 300)
            guard r.ok, FileManager.default.fileExists(atPath: dest.path) else {
                throw ProbeError.failed("could not extract subtitle stream \(stream.index): \(r.stderr)")
            }
            return dest
        }
    }
}
