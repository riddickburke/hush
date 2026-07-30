import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var runtime: Runtime
    @EnvironmentObject private var engine: QueueEngine
    @EnvironmentObject private var prompt: SubtitlePrompt

    @State private var dropTargeted = false
    @State private var showSetup = false

    var body: some View {
        ZStack(alignment: .bottom) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // The one persistent glass surface: it floats over the list and shows
            // what the queue is doing.
            if !engine.jobs.isEmpty {
                controlBar
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.28), value: engine.jobs.isEmpty)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let job = prompt.nextToOffer(engine: engine) {
                SubtitleBanner(job: job)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.28), value: engine.blockedCount)
        .toolbar { toolbarContent }
        .navigationTitle("Hush")
        .dropDestination(for: URL.self) { urls, _ in
            engine.add(urls: urls) > 0
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted { dropOverlay }
        }
        .sheet(isPresented: $showSetup) { SetupSheet() }
        .onChange(of: engine.blockedRevision) { _, _ in
            Task { @MainActor in prompt.pumpAutomatic(engine: engine) }
        }
        .onChange(of: runtime.ready) { _, ready in
            if !ready { showSetup = true }
        }
        .onAppear {
            if !runtime.ready && runtime.cleanvid == .missing { showSetup = true }
        }
    }

    // MARK: - Main area

    @ViewBuilder
    private var content: some View {
        if !runtime.ready {
            ContentUnavailableView {
                Label("Setup needed", systemImage: "wrench.and.screwdriver")
            } description: {
                Text(missingText)
            } actions: {
                Button("Open Setup") { showSetup = true }
                    .buttonStyle(.glassProminent)
            }
        } else if engine.jobs.isEmpty {
            ContentUnavailableView {
                Label("Drop a video", systemImage: "square.and.arrow.down")
            } description: {
                Text("Hush mutes the swearing and writes a new copy.\nYour original file is never changed.")
            } actions: {
                Button("Choose Video…") { pickVideos() }
                    .buttonStyle(.glassProminent)
            }
        } else {
            List(selection: Binding(
                get: { engine.selection },
                set: { engine.selection = $0 }
            )) {
                ForEach(engine.jobs) { job in
                    JobRowView(job: job)
                        .tag(job.id)
                        .contextMenu { rowMenu(job) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .safeAreaPadding(.bottom, 76)
        }
    }

    private var missingText: String {
        var missing: [String] = []
        if !runtime.ffmpeg.isFound { missing.append("ffmpeg") }
        if !runtime.ffprobe.isFound { missing.append("ffprobe") }
        if !runtime.cleanvid.isFound { missing.append("cleanvid") }
        return "Hush needs \(missing.formatted(.list(type: .and))). It can install cleanvid for you."
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                pickVideos()
            } label: {
                Label("Add Videos", systemImage: "plus")
            }
            .disabled(!runtime.ready)
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("At once", selection: Binding(
                    get: { engine.maxConcurrent },
                    set: { engine.maxConcurrent = $0 }
                )) {
                    ForEach(1...8, id: \.self) { n in
                        Text(n == 1 ? "One at a time" : "\(n) at a time").tag(n)
                    }
                }
                Divider()
                Toggle("Start automatically", isOn: $prefs.autoStart)
                Toggle("Ask for subtitles", isOn: $prompt.askAutomatically)
                Divider()
                Picker("Appearance", selection: $prefs.appearance) {
                    ForEach(Appearance.allCases) { a in
                        Label(a.label, systemImage: a.symbol).tag(a)
                    }
                }
                Divider()
                Button("Setup…") { showSetup = true }
            } label: {
                Label("Options", systemImage: "slider.horizontal.3")
            }
        }
    }

    // MARK: - Floating control bar

    private var controlBar: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 14) {
                Button {
                    engine.toggle()
                } label: {
                    Label(engine.running ? "Pause" : "Start",
                          systemImage: engine.running ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glassProminent)
                .disabled(!runtime.ready)
                .help(engine.running ? "Pause the queue" : "Start the queue")

                VStack(alignment: .leading, spacing: 3) {
                    Text(summary)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                    if engine.activeCount > 0 {
                        ProgressView(value: overallProgress)
                            .progressViewStyle(.linear)
                            .frame(width: 190)
                            .controlSize(.small)
                    } else {
                        Text(engine.running ? "Ready for more" : "Paused")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 190, alignment: .leading)

                if engine.activeCount > 0 {
                    Button {
                        engine.cancelAll()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .labelStyle(.iconOnly)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.glass)
                    .help("Stop everything")
                }

                if engine.doneCount + engine.failedCount > 0 {
                    Button {
                        engine.clearFinished()
                    } label: {
                        Label("Clear", systemImage: "checkmark.circle")
                            .labelStyle(.iconOnly)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.glass)
                    .help("Clear finished")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private var summary: String {
        var parts: [String] = []
        if engine.activeCount > 0 { parts.append("\(engine.activeCount) cleaning") }
        if engine.queuedCount > 0 { parts.append("\(engine.queuedCount) waiting") }
        if engine.doneCount > 0 { parts.append("\(engine.doneCount) done") }
        if engine.failedCount > 0 { parts.append("\(engine.failedCount) failed") }
        return parts.isEmpty ? "Nothing to do" : parts.joined(separator: " · ")
    }

    private var overallProgress: Double {
        let active = engine.jobs.filter { $0.status == .running }
        guard !active.isEmpty else { return 0 }
        return active.map(\.progress).reduce(0, +) / Double(active.count)
    }

    // MARK: - Drop overlay

    private var dropOverlay: some View {
        ZStack {
            Rectangle().fill(.clear)
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 34, weight: .light))
                Text("Drop to add")
                    .font(.title3.weight(.medium))
                Text("Folders are searched for videos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(30)
            .glassEffect(.regular.tint(.accentColor.opacity(0.28)), in: .rect(cornerRadius: 26))
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: - Actions

    private func pickVideos() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose videos to clean"
        panel.prompt = "Add"
        if panel.runModal() == .OK { engine.add(urls: panel.urls) }
    }

    @ViewBuilder
    private func rowMenu(_ job: Job) -> some View {
        if job.status.isBlocked {
            Button("Choose Subtitles…") {
                prompt.forget(job)
                prompt.ask(for: job, engine: engine)
            }
        }
        Button("Show Original in Finder") { reveal(job.input) }
        if let out = job.outputURL {
            Button("Play Cleaned Copy") { NSWorkspace.shared.open(out) }
            Button("Show Cleaned Copy in Finder") { reveal(out) }
        }
        Divider()
        Button("Use a Different Subtitle File…") {
            prompt.forget(job)
            prompt.ask(for: job, engine: engine)
        }
        Button("Copy cleanvid Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(job.commandLine, forType: .string)
        }
        .disabled(job.commandLine.isEmpty)
        Divider()
        if job.status.isTerminal {
            Button("Try Again") { engine.retry(job) }
        } else {
            Button("Cancel") { engine.cancel(job) }
        }
        Button("Remove", role: .destructive) { engine.remove(job) }
    }

    private func reveal(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

// MARK: - The subtitle question

private struct SubtitleBanner: View {
    @ObservedObject var job: Job
    @EnvironmentObject private var engine: QueueEngine
    @EnvironmentObject private var prompt: SubtitlePrompt

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "questionmark.bubble.fill")
                .font(.system(size: 17))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text("Which subtitles go with \(job.name)?")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(job.status.detail ?? "No subtitle file was found")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if engine.blockedCount > 1 {
                Text("+\(engine.blockedCount - 1)")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .glassEffect(.clear, in: .capsule)
            }

            Button("Choose…") {
                prompt.forget(job)
                prompt.ask(for: job, engine: engine)
            }
            .buttonStyle(.glassProminent)

            Button("Skip") { engine.skipSubtitles(job) }
                .buttonStyle(.glass)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(.orange.opacity(0.16)), in: .rect(cornerRadius: 18))
    }
}
