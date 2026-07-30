import SwiftUI

struct JobRowView: View {
    @ObservedObject var job: Job

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.status.symbol)
                .font(.system(size: 15))
                .foregroundStyle(job.status.tint)
                .frame(width: 22)
                .symbolEffect(.pulse, isActive: job.status.isActive)

            VStack(alignment: .leading, spacing: 2) {
                Text(job.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)

            trailing
        }
        .padding(.vertical, 5)
    }

    private var subtitle: String {
        if let detail = job.status.detail { return detail }
        switch job.status {
        case .running:
            // Labelled as approximate: cleanvid gives no progress channel, so this
            // is bytes on disk against the input's size.
            return job.indeterminate
                ? "Re-encoding — this takes a while"
                : "About \(Int(job.progress * 100))% · \(Fmt.bytes(job.bytesWritten)) written"
        case .done:
            return job.outputURL.map { "Saved as \($0.lastPathComponent)" } ?? "Done"
        case .unaltered:
            return "No swearing found in the subtitles"
        case .queued, .probing, .preparing:
            if let plan = job.plan { return friendlyPlan(plan) }
            return "Reading the file…"
        default:
            return job.plan.map(friendlyPlan) ?? ""
        }
    }

    private func friendlyPlan(_ plan: SubtitlePlan) -> String {
        switch plan {
        case .explicit(let u): return "Using \(u.lastPathComponent)"
        case .sidecar(let u): return "Found \(u.lastPathComponent)"
        case .embedded: return "Using the subtitles inside the video"
        case .download: return "Will look for subtitles online"
        case .unavailable(let why): return why
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch job.status {
        case .running where job.indeterminate:
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
        case .running:
            HStack(spacing: 8) {
                ProgressView(value: job.progress)
                    .progressViewStyle(.linear)
                    .frame(width: 110)
                    .controlSize(.small)
                Text(Fmt.percent(job.progress))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .probing, .preparing:
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
        case .done:
            Text(Fmt.duration(job.elapsed))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        default:
            Text(job.status.friendly)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(job.status.tint)
        }
    }
}
