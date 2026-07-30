import Foundation
import SwiftUI

private struct PreparedJob {
    var command: JobCommand
    var output: URL
    var workDir: URL
    var expectedBytes: Int64
    var indeterminate: Bool
    var info: MediaInfo
    var plan: SubtitlePlan
    var notes: [String]
}

@MainActor
final class QueueEngine: ObservableObject {
    @Published private(set) var jobs: [Job] = []
    @Published var selection: UUID? = nil
    @Published var running: Bool = false      // the pump is allowed to start work

    /// Bumped whenever a job enters or leaves the "waiting on a subtitle file"
    /// state. Job is its own ObservableObject, so a status change inside one does
    /// not notify the engine — without this the automatic prompt never fires.
    @Published private(set) var blockedRevision: Int = 0
    @Published var maxConcurrent: Int {
        didSet {
            UserDefaults.standard.set(maxConcurrent, forKey: "maxConcurrent")
            pump()
        }
    }

    let runtime: Runtime
    var defaults: CleanOptions
    var swearsProvider: () -> URL?
    var overwriteExisting: Bool = false
    var autoStart: Bool = true

    private var processes: [UUID: Process] = [:]
    private var probing: Set<UUID> = []
    private var pollTimer: Timer?

    init(runtime: Runtime, defaults: CleanOptions, swearsProvider: @escaping () -> URL?) {
        self.runtime = runtime
        self.defaults = defaults
        self.swearsProvider = swearsProvider
        let stored = UserDefaults.standard.integer(forKey: "maxConcurrent")
        // ffmpeg remuxing is mostly I/O; the default leaves headroom rather than
        // saturating every core and making the machine unusable.
        self.maxConcurrent = stored > 0 ? stored : max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 3))
    }

    // MARK: - Derived counts

    var queuedCount: Int { jobs.filter { $0.status == .queued }.count }
    var activeCount: Int { jobs.filter { $0.status.isActive }.count }
    var doneCount: Int { jobs.filter { $0.status == .done || $0.status == .unaltered }.count }
    var failedCount: Int {
        jobs.filter {
            if case .failed = $0.status { return true }
            return $0.status == .cancelled
        }.count
    }
    var hasWork: Bool { queuedCount > 0 || activeCount > 0 }

    var selectedJob: Job? { jobs.first { $0.id == selection } }

    /// Jobs that can't start until someone hands over a subtitle file, oldest
    /// first. The UI walks this one at a time rather than stacking file dialogs.
    var awaitingSubtitles: [Job] { jobs.filter { $0.status.isBlocked } }
    var blockedCount: Int { awaitingSubtitles.count }

    // MARK: - Mutating the queue

    @discardableResult
    func add(urls: [URL]) -> Int {
        var added = 0
        for url in expand(urls) {
            guard !jobs.contains(where: { $0.input == url }) else { continue }
            let job = Job(input: url, options: defaults)
            jobs.append(job)
            added += 1
            probe(job)
        }
        if selection == nil { selection = jobs.first?.id }
        if added > 0, autoStart, !running {
            start()
        } else if running {
            pump()
        }
        return added
    }

    /// Folders are walked one level deep by default and fully when they contain
    /// only more folders — dropping a season folder should just work.
    private func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let item = e?.nextObject() as? URL {
                    if Probe.videoExtensions.contains(item.pathExtension.lowercased()) {
                        out.append(item.resolvingSymlinksInPath())
                    }
                }
            } else if Probe.videoExtensions.contains(url.pathExtension.lowercased()) {
                out.append(url.resolvingSymlinksInPath())
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func remove(_ job: Job) {
        cancel(job)
        jobs.removeAll { $0.id == job.id }
        if selection == job.id { selection = jobs.first?.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.status.isTerminal }
        if let sel = selection, !jobs.contains(where: { $0.id == sel }) {
            selection = jobs.first?.id
        }
    }

    func retry(_ job: Job) {
        guard job.status.isTerminal else { return }
        job.reset()
        // A retry has to re-ask the subtitle question, not silently inherit the
        // old answer's absence.
        refreshPlan(job)
        if running { pump() }
    }

    func move(_ job: Job, to index: Int) {
        guard let from = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        let clamped = max(0, min(jobs.count - 1, index))
        let item = jobs.remove(at: from)
        jobs.insert(item, at: clamped)
    }

    // MARK: - Run control

    func start() {
        running = true
        startPolling()
        pump()
    }

    func pause() {
        // Only stops new work from starting; jobs already handed to ffmpeg run on.
        running = false
    }

    func toggle() { running ? pause() : start() }

    func cancel(_ job: Job) {
        if let proc = processes[job.id] {
            proc.terminate()
            processes[job.id] = nil
        }
        if job.status.isActive || job.status == .queued {
            job.status = .cancelled
            job.finishedAt = Date()
            job.appendLog("cancelled")
            // A half-written output is ours, not the user's — safe to remove.
            if let out = job.outputURL, FileManager.default.fileExists(atPath: out.path) {
                try? FileManager.default.removeItem(at: out)
                job.appendLog("removed partial output")
            }
            cleanupWork(job.id)
        }
        pump()
    }

    func cancelAll() {
        running = false
        for job in jobs where job.status.isActive || job.status == .queued {
            cancel(job)
        }
    }

    private func pump() {
        guard running else { return }
        guard runtime.ready else { return }
        while activeCount < maxConcurrent, let next = jobs.first(where: { $0.status == .queued }) {
            launch(next)
        }
        if !hasWork { stopPolling() }
    }

    // MARK: - Probing

    func probe(_ job: Job) {
        guard let ffprobe = runtime.ffprobe.path else { return }
        guard !probing.contains(job.id) else { return }
        probing.insert(job.id)
        let input = job.input
        let options = job.options
        let explicit = job.explicitSubs
        Task.detached(priority: .utility) {
            let result: Result<MediaInfo, Error>
            do { result = .success(try Probe.probe(input, ffprobePath: ffprobe)) }
            catch { result = .failure(error) }

            await MainActor.run {
                self.probing.remove(job.id)
                switch result {
                case .success(let info):
                    job.info = info
                    let plan = SubtitleResolver.plan(for: input, info: info, options: options, explicit: explicit)
                    job.plan = plan
                    // Catch this here rather than letting the job start and fail:
                    // a video with no subtitles just needs to be asked about.
                    if case .unavailable(let reason) = plan, job.status == .queued {
                        job.status = .needsSubtitles(reason)
                        self.blockedRevision += 1
                    }
                case .failure(let error):
                    job.appendLog("probe failed: \(error.localizedDescription)")
                    job.status = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Called when tool detection finishes. Jobs added before ffprobe was known
    /// have no media info and never got a chance to start.
    func runtimeDidChange() {
        guard runtime.ready else { return }
        for job in jobs where job.info == nil && !job.status.isTerminal {
            probe(job)
        }
        pump()
    }

    /// Recomputes the subtitle plan after an option or subtitle-path change, and
    /// moves the job in or out of the blocked state to match.
    func refreshPlan(_ job: Job) {
        guard let info = job.info else { probe(job); return }
        let plan = SubtitleResolver.plan(for: job.input, info: info,
                                         options: job.options, explicit: job.explicitSubs)
        job.plan = plan
        if case .unavailable(let reason) = plan {
            if job.status == .queued {
                job.status = .needsSubtitles(reason)
                blockedRevision += 1
            }
        } else if job.status.isBlocked {
            job.status = .queued
            blockedRevision += 1
        }
    }

    /// The answer to "which .srt goes with this video". Puts the job straight back
    /// in line; with the queue armed it starts immediately.
    func provideSubtitles(_ job: Job, url: URL) {
        job.explicitSubs = url
        job.appendLog("using \(url.lastPathComponent)")
        refreshPlan(job)
        if job.status.isBlocked || job.status == .queued {
            job.status = .queued
        }
        if running { pump() } else if autoStart { start() }
    }

    /// Explicitly give up on one, so the prompt stops coming back.
    func skipSubtitles(_ job: Job) {
        guard job.status.isBlocked else { return }
        job.status = .failed(job.status.detail ?? "no subtitles")
        job.finishedAt = Date()
        blockedRevision += 1
    }

    func skipAllAwaitingSubtitles() {
        for job in awaitingSubtitles { skipSubtitles(job) }
    }

    /// Re-examines every job that is waiting, in case options changed underneath.
    func recheckBlocked() {
        for job in jobs where job.status.isBlocked { refreshPlan(job) }
    }

    // MARK: - Launching

    private func launch(_ job: Job) {
        guard let ffprobe = runtime.ffprobe.path,
              let ffmpeg = runtime.ffmpeg.path,
              let cleanvid = runtime.cleanvid.path else { return }

        job.status = .preparing
        job.startedAt = Date()
        job.progress = 0
        job.bytesWritten = 0
        job.appendLog("preparing")

        let input = job.input
        let options = job.options
        let explicit = job.explicitSubs
        let existingInfo = job.info
        let id = job.id
        let swears = swearsProvider()
        let overwrite = overwriteExisting

        Task.detached(priority: .userInitiated) {
            var notes: [String] = []
            do {
                let info = try existingInfo ?? Probe.probe(input, ffprobePath: ffprobe)
                let plan = SubtitleResolver.plan(for: input, info: info, options: options, explicit: explicit)

                // A job can reach here before its probe finished, so the "no
                // subtitles" case has to be caught on this path too — otherwise
                // dropping a single video races the probe and hard-fails instead
                // of asking.
                if case .unavailable(let reason) = plan {
                    await MainActor.run {
                        job.info = info
                        job.plan = plan
                        job.status = .needsSubtitles(reason)
                        job.startedAt = nil
                        job.appendLog(reason)
                        self.blockedRevision += 1
                        self.cleanupWork(id)
                        self.pump()
                    }
                    return
                }

                var output = CommandBuilder.outputURL(for: input, options: options)
                if output.standardizedFileURL == input.standardizedFileURL {
                    throw ProbeError.failed("output would overwrite the source — change the suffix or output folder")
                }
                let outDir = output.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                if !overwrite, FileManager.default.fileExists(atPath: output.path) {
                    output = Self.uniqueURL(output)
                    notes.append("output existed; writing \(output.lastPathComponent)")
                }

                let workDir = Paths.workDir(for: id)
                let subsFile = try SubtitleResolver.materialise(
                    plan, video: input, workDir: workDir, ffmpegPath: ffmpeg,
                    log: { notes.append($0) })

                if case .download = plan {
                    notes.append("cleanvid will download subtitles; it writes them next to the source video")
                }

                let cleanSubs = workDir.appendingPathComponent("clean.srt")
                let command = CommandBuilder.build(
                    cleanvid: cleanvid, input: input, output: output,
                    subtitleFile: subsFile, cleanSubsOutput: cleanSubs,
                    swearsFile: swears, options: options)

                // Remuxing copies the video stream, so the output lands within a
                // few percent of the input's size. Re-encoding has no such
                // relationship, so no percentage is claimed at all.
                let reEncoding = options.effectiveReEncodeVideo || options.reEncodeAudio
                let measurable = options.mayProduceVideo && !reEncoding
                let prepared = PreparedJob(
                    command: command, output: output, workDir: workDir,
                    expectedBytes: measurable ? info.sizeBytes : 0,
                    indeterminate: !measurable,
                    info: info, plan: plan, notes: notes)

                await MainActor.run { self.startProcess(job, prepared) }
            } catch {
                let collected = notes
                await MainActor.run {
                    for n in collected { job.appendLog(n) }
                    job.status = .failed(error.localizedDescription)
                    job.finishedAt = Date()
                    job.appendLog(error.localizedDescription)
                    self.cleanupWork(id)
                    self.pump()
                }
            }
        }
    }

    private func startProcess(_ job: Job, _ prepared: PreparedJob) {
        guard job.status == .preparing else { return }   // cancelled while preparing

        job.info = prepared.info
        job.plan = prepared.plan
        job.outputURL = prepared.output
        job.expectedBytes = prepared.expectedBytes
        job.indeterminate = prepared.indeterminate
        job.commandLine = prepared.command.displayLine
        for n in prepared.notes { job.appendLog(n) }
        job.appendLog("subtitles: \(prepared.plan.shortLabel)")
        job.appendLog("$ \(prepared.command.displayLine)")
        job.status = .running

        startPolling()

        let proc = Shell.stream(
            prepared.command.executable, prepared.command.arguments,
            extraPath: runtime.toolDirectories,
            onLine: { [weak job] line in
                // cleanvid is quiet unless something went wrong; urllib3's
                // LibreSSL warning is the one routine exception.
                guard let job, !line.contains("NotOpenSSLWarning"), !line.hasPrefix("warnings.warn") else { return }
                job.appendLog(line)
            },
            onExit: { [weak self] status in
                self?.finish(job, status: status, prepared: prepared)
            })

        if let proc {
            processes[job.id] = proc
        } else {
            job.status = .failed("could not launch cleanvid")
            job.finishedAt = Date()
            pump()
        }
    }

    private func finish(_ job: Job, status: Int32, prepared: PreparedJob) {
        processes[job.id] = nil
        job.finishedAt = Date()

        if job.status == .cancelled {
            cleanupWork(job.id)
            pump()
            return
        }

        let options = job.options
        let outExists = FileManager.default.fileExists(atPath: prepared.output.path)

        guard status == 0 else {
            let tail = job.log.suffix(3).joined(separator: " / ")
            job.status = .failed(tail.isEmpty ? "cleanvid exited \(status)" : tail)
            if outExists { try? FileManager.default.removeItem(at: prepared.output) }
            job.appendLog("exit \(status)")
            cleanupWork(job.id)
            pump()
            return
        }

        if !options.mayProduceVideo {
            // subtitles-only and edl modes never write a video; the artifact is
            // the whole point, so its absence is the failure.
            collectSideFiles(job, prepared)
            let artifact = options.mode.artifactExtension.map {
                prepared.output.deletingPathExtension().appendingPathExtension($0)
            }
            if let artifact, FileManager.default.fileExists(atPath: artifact.path) {
                job.progress = 1
                job.outputURL = artifact
                job.status = .done
                job.appendLog("wrote \(artifact.lastPathComponent)")
            } else {
                job.status = .unaltered
                job.progress = 0
                job.appendLog("no matches in the subtitles — cleanvid wrote nothing")
            }
        } else if outExists {
            job.progress = 1
            job.bytesWritten = fileSize(prepared.output)
            job.status = .done
            collectSideFiles(job, prepared)
            job.appendLog("wrote \(prepared.output.lastPathComponent) (\(Fmt.bytes(job.bytesWritten)))")
        } else if options.alwaysProducesVideo {
            // Re-encoding or embedding always writes a file; success with nothing
            // on disk means something went wrong quietly.
            job.status = .failed("cleanvid reported success but wrote no output")
        } else {
            // cleanvid's "unalteredVideo" path: nothing in the subtitles matched
            // the word list, so it deliberately produced no file.
            job.status = .unaltered
            job.progress = 0
            job.appendLog("no matches in the subtitles — cleanvid wrote nothing")
        }

        cleanupWork(job.id)
        pump()
    }

    /// Copies the cleaned subtitle / EDL / JSON byproducts out of the work
    /// directory next to the output, when asked. They are never written into the
    /// source folder unless that is also the output folder.
    private func collectSideFiles(_ job: Job, _ prepared: PreparedJob) {
        let fm = FileManager.default
        let outBase = prepared.output.deletingPathExtension()
        let options = job.options
        let pairs: [(String, String, Bool)] = [
            ("clean.srt", "srt", options.keepCleanSubs || options.mode == .subtitlesOnly),
            ("clean.edl", "edl", options.mode == .edlOnly),
            ("clean.json", "json", options.writeJSON),
        ]
        for (name, ext, wanted) in pairs where wanted {
            let src = prepared.workDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = outBase.appendingPathExtension(ext)
            try? fm.removeItem(at: dst)
            do {
                try fm.copyItem(at: src, to: dst)
                if ext == "srt" { job.cleanSubsURL = dst }
                job.appendLog("wrote \(dst.lastPathComponent)")
            } catch {
                job.appendLog("could not write \(dst.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private func cleanupWork(_ id: UUID) {
        try? FileManager.default.removeItem(at: Paths.work.appendingPathComponent(id.uuidString))
    }

    nonisolated private static func uniqueURL(_ url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while n < 1000 {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
        return url
    }

    private func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: - Progress polling
    //
    // There is no progress channel to read: cleanvid invokes ffmpeg with
    // `-nostats -loglevel error` and blocks on it. Watching the output file grow
    // is the only honest signal available, and the UI labels it as an estimate.

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func poll() {
        var anyActive = false
        for job in jobs where job.status == .running {
            anyActive = true
            guard let out = job.outputURL else { continue }
            let size = fileSize(out)
            job.bytesWritten = size
            if !job.indeterminate, job.expectedBytes > 0 {
                job.progress = min(0.99, Double(size) / Double(job.expectedBytes))
            }
        }
        if !anyActive && !hasWork { stopPolling() }
        objectWillChange.send()
    }
}
