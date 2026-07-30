import SwiftUI

// How Core's job states look here: SF Symbols and system colours, so the app
// tracks whatever the OS decides those mean.
extension JobStatus {
    var symbol: String {
        switch self {
        case .queued: return "clock"
        case .probing: return "magnifyingglass"
        case .needsSubtitles: return "questionmark.bubble"
        case .preparing: return "gearshape"
        case .running: return "waveform"
        case .done: return "checkmark.circle.fill"
        case .unaltered: return "equal.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .queued: return .secondary
        case .probing, .preparing: return .teal
        case .needsSubtitles: return .orange
        case .running: return .accentColor
        case .done: return .green
        case .unaltered: return .yellow
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }

    /// Plain-language version for a UI with room to breathe.
    var friendly: String {
        switch self {
        case .queued: return "Waiting"
        case .probing: return "Reading"
        case .needsSubtitles: return "Needs subtitles"
        case .preparing: return "Preparing"
        case .running: return "Cleaning"
        case .done: return "Done"
        case .unaltered: return "Nothing to mute"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }
}
