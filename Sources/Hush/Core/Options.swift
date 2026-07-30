import Foundation

/// Where the cleaned file goes. Source files are never touched — this only ever
/// picks a destination for something new.
enum OutputLocation: String, Codable, CaseIterable {
    case alongsideInput
    case folder

    var label: String {
        switch self {
        case .alongsideInput: return "next to the source"
        case .folder: return "one folder"
        }
    }
}

/// How subtitles are found when the job doesn't name a file explicitly.
enum SubtitleSource: String, Codable, CaseIterable {
    case auto          // sidecar .srt, else embedded track
    case embeddedOnly
    case sidecarOnly
    case download      // let cleanvid fetch via subliminal

    var label: String {
        switch self {
        case .auto: return "auto"
        case .embeddedOnly: return "embedded only"
        case .sidecarOnly: return "sidecar only"
        case .download: return "download"
        }
    }
}

/// What a job is actually for.
///
/// These are modes, not toggles. `--edl` sets cleanvid's `subsOnly` internally
/// (cleanvid.py: `self.subsOnly = subsOnly or edl or …`), so asking for an EDL
/// suppresses the cleaned video completely. Presenting it as a checkbox beside
/// the others produces a queue that reports success and writes no videos.
enum CleanMode: String, Codable, CaseIterable {
    case muteAudio
    case subtitlesOnly
    case edlOnly

    var label: String {
        switch self {
        case .muteAudio: return "mute audio"
        case .subtitlesOnly: return "subtitles only"
        case .edlOnly: return "edl only"
        }
    }

    var explanation: String {
        switch self {
        case .muteAudio:
            return "a copy of the video with the audio muted over each match"
        case .subtitlesOnly:
            return "only a cleaned .srt — the video is not written at all"
        case .edlOnly:
            return "only an mplayer .edl of the segments — no video, no muting"
        }
    }

    /// Basename extension of the artifact produced when no video is written.
    var artifactExtension: String? {
        switch self {
        case .muteAudio: return nil
        case .subtitlesOnly: return "srt"
        case .edlOnly: return "edl"
        }
    }
}

struct CleanOptions: Codable, Equatable {
    var lang: String = "eng"
    var pad: Double = 0
    var subtitleSource: SubtitleSource = .auto

    var mode: CleanMode = .muteAudio

    var embedSubs: Bool = false
    var fullSubs: Bool = false
    var burn: Bool = false
    var downmix: Bool = false

    var reEncodeVideo: Bool = false
    var reEncodeAudio: Bool = false
    var videoParams: String = "-c:v libx264 -preset slow -crf 22"
    var audioParams: String = "-c:a aac -ab 224k -ar 44100"

    var writeJSON: Bool = false
    var keepCleanSubs: Bool = false     // copy the cleaned .srt next to the output

    var audioStreamIndex: Int? = nil
    var threadsPerJob: Int? = nil

    var outputLocation: OutputLocation = .alongsideInput
    var outputFolder: String? = nil
    var outputSuffix: String = "_clean"

    var swearsPath: String? = nil       // nil = the app's own managed list

    /// `--burn` and `--embed-subs` both need the video re-encoded to mean
    /// anything; cleanvid will happily accept the combination and produce a file
    /// with no visible subtitles otherwise.
    var effectiveReEncodeVideo: Bool { reEncodeVideo || burn }

    /// Mirrors the guard at the top of cleanvid's `MultiplexCleanVideo`. Any of
    /// these on their own force a video out regardless of mode.
    var alwaysProducesVideo: Bool {
        effectiveReEncodeVideo || reEncodeAudio || embedSubs
    }

    /// False means no video will be written under any circumstances, so a missing
    /// output file is the expected result rather than a failure.
    var mayProduceVideo: Bool {
        alwaysProducesVideo || mode == .muteAudio
    }
}

struct JobCommand {
    var executable: String
    var arguments: [String]

    var displayLine: String {
        ([executable] + arguments).map { arg in
            arg.contains(" ") ? "\"\(arg)\"" : arg
        }.joined(separator: " ")
    }
}

enum CommandBuilder {
    /// Destination for the cleaned video. Guaranteed different from the input —
    /// a collision is treated as an error upstream rather than silently renamed.
    static func outputURL(for input: URL, options: CleanOptions) -> URL {
        let ext = input.pathExtension
        let base = input.deletingPathExtension().lastPathComponent
        let name = ext.isEmpty ? base + options.outputSuffix
                               : base + options.outputSuffix + "." + ext
        let dir: URL
        switch options.outputLocation {
        case .alongsideInput:
            dir = input.deletingLastPathComponent()
        case .folder:
            dir = options.outputFolder.map { URL(fileURLWithPath: $0) }
                ?? input.deletingLastPathComponent()
        }
        return dir.appendingPathComponent(name)
    }

    /// Builds the cleanvid invocation.
    ///
    /// `subtitleFile` is always a copy the app made inside the job's work
    /// directory. cleanvid derives `_utf8`, `_clean`, `.edl` and `.json` paths
    /// from whatever subtitle path it is handed, so pointing it at the work copy
    /// is what keeps those byproducts out of the user's media folder.
    static func build(
        cleanvid: String,
        input: URL,
        output: URL,
        subtitleFile: URL?,
        cleanSubsOutput: URL?,
        swearsFile: URL?,
        options: CleanOptions
    ) -> JobCommand {
        var args: [String] = ["-i", input.path, "-o", output.path]

        if let subtitleFile {
            args += ["-s", subtitleFile.path]
        }
        if let cleanSubsOutput {
            args += ["--subs-output", cleanSubsOutput.path]
        }
        if let swearsFile {
            args += ["-w", swearsFile.path]
        }

        args += ["-l", options.lang]

        if options.pad > 0 {
            args += ["-p", String(format: "%g", options.pad)]
        }
        if options.embedSubs { args.append("-e") }
        if options.fullSubs { args.append("-f") }
        if options.burn { args.append("-b") }
        if options.downmix { args.append("-d") }
        if options.writeJSON { args.append("--json") }

        switch options.mode {
        case .muteAudio: break
        case .subtitlesOnly: args.append("--subs-only")
        case .edlOnly: args.append("--edl")
        }

        if options.effectiveReEncodeVideo {
            args.append("--re-encode-video")
            args += ["-v", options.videoParams]
        }
        if options.reEncodeAudio {
            args.append("--re-encode-audio")
        }
        args += ["-a", options.audioParams]

        if let idx = options.audioStreamIndex {
            args += ["--audio-stream-index", String(idx)]
        }
        if let threads = options.threadsPerJob, threads > 0 {
            args += ["--threads", String(threads)]
        }

        // The app resolves subtitles itself, so cleanvid should never reach for
        // the network — except when the user explicitly asked it to.
        if subtitleFile != nil || options.subtitleSource != .download {
            args.append("--offline")
        }

        return JobCommand(executable: cleanvid, arguments: args)
    }
}
