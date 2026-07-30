import Foundation
import AppKit

/// Drives the "which .srt goes with this video" question.
///
/// The rule is: never stack dialogs, and never ask twice about the same video in
/// one pass. Both apps use this, so the flow is identical in each — only the
/// banner around it looks different.
@MainActor
final class SubtitlePrompt: ObservableObject {
    /// Ask automatically as soon as a video turns out to have no subtitles. On by
    /// default: the whole point is that you hand over a video and get asked.
    @Published var askAutomatically: Bool {
        didSet { UserDefaults.standard.set(askAutomatically, forKey: "askForSubtitlesAutomatically") }
    }

    @Published private(set) var isAsking = false

    /// Videos already declined in this pass, so an auto-ask doesn't loop on a
    /// cancelled dialog.
    private var declined: Set<UUID> = []

    init() {
        askAutomatically = UserDefaults.standard.object(forKey: "askForSubtitlesAutomatically") as? Bool ?? true
    }

    static let subtitleExtensions = ["srt", "ass", "ssa", "vtt"]

    /// How the file gets chosen. Swappable so the flow can be driven without a
    /// modal dialog — `NSOpenPanel.runModal()` blocks, which otherwise makes this
    /// path impossible to exercise except by hand.
    var picker: (Job) -> URL? = SubtitlePrompt.openPanel

    static func openPanel(for job: Job) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "subtitles for \(job.name)"
        panel.prompt = "use this"
        panel.allowedContentTypes = subtitleExtensions.compactMap { .init(filenameExtension: $0) }
        // Start where the video is; the .srt is usually right there under another
        // name, which is exactly the case automatic matching missed.
        panel.directoryURL = job.input.deletingLastPathComponent()
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Asks about one job. `engine` is updated on the way out.
    func ask(for job: Job, engine: QueueEngine) {
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }

        if let url = picker(job) {
            declined.remove(job.id)
            engine.provideSubtitles(job, url: url)
        } else {
            declined.insert(job.id)
        }
    }

    /// Called whenever the queue changes. Asks about the next blocked job if
    /// automatic asking is on and nothing has been declined for it yet.
    func pumpAutomatic(engine: QueueEngine) {
        guard askAutomatically, !isAsking else { return }
        guard let next = engine.awaitingSubtitles.first(where: { !declined.contains($0.id) }) else { return }
        ask(for: next, engine: engine)
    }

    /// The next job worth showing a prompt for, declined ones included — the
    /// banner still offers them, it just doesn't reopen the dialog by itself.
    func nextToOffer(engine: QueueEngine) -> Job? {
        engine.awaitingSubtitles.first
    }

    func forget(_ job: Job) {
        declined.remove(job.id)
    }

    func reset() {
        declined.removeAll()
    }
}
