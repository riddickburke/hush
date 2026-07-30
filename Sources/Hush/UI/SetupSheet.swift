import SwiftUI
import AppKit

/// Everything machine-level in one sheet: the tools, the word list, updates.
/// Reachable but out of the way — the main window stays a list of videos.
struct SetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var runtime: Runtime
    @EnvironmentObject private var updater: Updater
    @EnvironmentObject private var prefs: Preferences

    @State private var tab: Tab = .tools

    enum Tab: String, CaseIterable, Identifiable {
        case tools, words, output, about
        var id: String { rawValue }
        var label: String {
            switch self {
            case .tools: return "Tools"
            case .words: return "Words"
            case .output: return "Output"
            case .about: return "About"
            }
        }
        var symbol: String {
            switch self {
            case .tools: return "wrench.and.screwdriver"
            case .words: return "text.badge.xmark"
            case .output: return "folder"
            case .about: return "info.circle"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { t in
                    Label(t.label, systemImage: t.symbol).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(14)

            Divider()

            Group {
                switch tab {
                case .tools: ToolsPane()
                case .words: WordsPane()
                case .output: OutputPane()
                case .about: AboutPane()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 560, height: 470)
    }
}

// MARK: - Tools

private struct ToolsPane: View {
    @EnvironmentObject private var runtime: Runtime

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    row("ffmpeg", runtime.ffmpeg)
                    row("ffprobe", runtime.ffprobe)
                    row("cleanvid", runtime.cleanvid)
                    row("python3", runtime.python)
                }

                HStack(spacing: 10) {
                    Button(runtime.cleanvid.isFound ? "Update cleanvid" : "Install cleanvid") {
                        runtime.installCleanvid(upgrade: runtime.cleanvid.isFound)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(runtime.busy || !runtime.python.isFound)

                    if !runtime.ffmpeg.isFound, runtime.brewPath != nil {
                        Button("Install ffmpeg") { runtime.installFFmpegViaHomebrew() }
                            .buttonStyle(.glass)
                            .disabled(runtime.busy)
                    }

                    Button("Re-check") { runtime.detect() }
                        .buttonStyle(.glass)
                        .disabled(runtime.busy)

                    if runtime.busy {
                        ProgressView().controlSize(.small)
                        Text(runtime.busyLabel).font(.caption).foregroundStyle(.secondary)
                    }
                }

                if !runtime.ffmpeg.isFound && runtime.brewPath == nil {
                    Text("ffmpeg has to come from somewhere Hush can't reach — install Homebrew, or download it from ffmpeg.org and point Hush at it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Locate ffmpeg…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.message = "Select the ffmpeg binary"
                        if panel.runModal() == .OK, let u = panel.url {
                            runtime.ffmpegOverride = u.path
                            runtime.detect()
                        }
                    }
                    .buttonStyle(.glass)
                }

                if !runtime.log.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Install log").font(.caption.weight(.semibold))
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(Array(runtime.log.enumerated()), id: \.offset) { i, line in
                                        Text(line)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .id(i)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                            }
                            .frame(height: 130)
                            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
                            .onChange(of: runtime.log.count) { _, n in
                                if n > 0 { proxy.scrollTo(n - 1) }
                            }
                        }
                    }
                }

                Text("cleanvid lives in its own Python environment inside Hush's support folder, so it can't collide with anything else on the Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }

    private func row(_ name: String, _ state: ToolState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: state.isFound ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(state.isFound ? .green : .secondary)
            Text(name).font(.system(size: 12, weight: .medium)).frame(width: 70, alignment: .leading)
            Text(state.version ?? (state.isFound ? "installed" : "not found"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .leading)
            Text(state.path ?? "")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Words

private struct WordsPane: View {
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var runtime: Runtime

    @State private var text = ""
    @State private var loaded = ""
    @State private var note: String?

    private var dirty: Bool { text != loaded }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $prefs.useOwnWordList) {
                Text("cleanvid's list").tag(false)
                Text("My list").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if prefs.useOwnWordList {
                Text("One per line. `word` mutes it; `word|replacement` also rewrites it in the cleaned subtitles.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $text)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))

                HStack {
                    Text("\(WordList.entryCount(text)) entries")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Revert") { load() }.buttonStyle(.glass).disabled(!dirty)
                    Button("Save") { save() }.buttonStyle(.glassProminent).disabled(!dirty)
                }
            } else {
                Text("Jobs use the word list that ships inside cleanvid. Hush doesn't carry one of its own.")
                    .font(.callout)
                Button("Copy it to my list") { seed() }
                    .buttonStyle(.glassProminent)
                    .disabled(!runtime.cleanvid.isFound)
                if !runtime.cleanvid.isFound {
                    Text("Install cleanvid first.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let note {
                Text(note).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(16)
        .onAppear { load() }
    }

    private func load() { text = WordList.load(); loaded = text; note = nil }

    private func save() {
        do { try WordList.save(text); loaded = text; note = nil }
        catch { note = "Couldn't save: \(error.localizedDescription)" }
    }

    private func seed() {
        guard let src = runtime.bundledSwearsPath() else {
            note = "Couldn't find cleanvid's list."
            return
        }
        do {
            try WordList.seed(from: src)
            load()
            prefs.useOwnWordList = true
        } catch {
            note = "Couldn't copy: \(error.localizedDescription)"
        }
    }
}

// MARK: - Output

private struct OutputPane: View {
    @EnvironmentObject private var prefs: Preferences

    var body: some View {
        Form {
            Section {
                Picker("Save cleaned videos", selection: $prefs.options.outputLocation) {
                    Text("Next to the original").tag(OutputLocation.alongsideInput)
                    Text("In one folder").tag(OutputLocation.folder)
                }
                if prefs.options.outputLocation == .folder {
                    HStack {
                        Text(prefs.options.outputFolder ?? "Not chosen")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(prefs.options.outputFolder == nil ? .red : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            if panel.runModal() == .OK, let u = panel.url {
                                prefs.options.outputFolder = u.path
                            }
                        }
                        .buttonStyle(.glass)
                    }
                }
                TextField("Name ending", text: $prefs.options.outputSuffix, prompt: Text("_clean"))
            } header: {
                Text("Where")
            } footer: {
                Text("Originals are only ever read. Everything Hush makes is a new file.")
            }

            Section {
                Toggle("Keep the cleaned subtitles too", isOn: $prefs.options.keepCleanSubs)
                Toggle("Put the subtitles inside the video", isOn: $prefs.options.embedSubs)
                Toggle("Mix surround down to stereo", isOn: $prefs.options.downmix)
                Stepper(value: $prefs.options.pad, in: 0...3, step: 0.25) {
                    Text("Extra silence: \(prefs.options.pad, format: .number.precision(.fractionLength(2)))s")
                }
                TextField("Subtitle language", text: $prefs.options.lang, prompt: Text("eng"))
            } header: {
                Text("How")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About / updates

private struct AboutPane: View {
    @EnvironmentObject private var updater: Updater

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tint)
            Text("Hush").font(.title2.weight(.semibold))
            Text("Version \(AppInfo.version)")
                .font(.caption).foregroundStyle(.secondary)

            Text("A friendly front end for cleanvid by mmguero, with ffmpeg doing the work underneath.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 330)

            HStack(spacing: 10) {
                Button("Check for Updates") { updater.check() }
                    .buttonStyle(.glassProminent)
                    .disabled(!updater.canCheck)

                switch updater.state {
                case .checking, .downloading:
                    ProgressView().controlSize(.small)
                case .upToDate(let v):
                    Label("\(v) is the latest", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                case .available(let release):
                    Button("Install \(release.version)") { updater.download(release) }
                        .buttonStyle(.glass)
                case .readyToRestart:
                    Button("Restart to Finish") { updater.installAndRestart() }
                        .buttonStyle(.glass)
                case .failed(let why):
                    Text(why).font(.caption).foregroundStyle(.red).lineLimit(2)
                case .idle:
                    EmptyView()
                }
            }
            Spacer()
        }
        .padding(16)
    }
}
