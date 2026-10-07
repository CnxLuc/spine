import SwiftUI

/// One article in the list: the site, the title in the reader's serif, how
/// long it takes, and how long its supercut takes once ChatGPT has read it.
struct ArticleRow: View {
    let record: ArticleRecord
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Favicon(url: record.favicon, site: record.site, size: 15)
                    Text(record.site)
                        .kicker()
                        .lineLimit(1)
                }
                Text(record.title)
                    .font(.serif(19.5, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(record.isFinished ? palette.ink2 : palette.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                details
            }
            Spacer(minLength: 0)
            if let image = record.image, record.state == .ready {
                Thumbnail(url: image)
                    .padding(.top, 22)
            }
        }
        .padding(.vertical, 16)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var details: some View {
        switch record.state {
        case .finding:
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini).tint(palette.ink3)
                Text("Finding the article…")
            }
            .font(.system(size: 13))
            .foregroundStyle(palette.ink3)
        case .failed:
            Text(record.failure ?? "Spine couldn’t find an article here.")
                .font(.system(size: 13))
                .foregroundStyle(palette.ink3)
                .lineLimit(2)
        case .ready:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let minutes = record.minutes {
                        Text("\(minutes) min")
                    }
                    if let supercut = record.supercutMinutes {
                        Text("·").foregroundStyle(palette.ink4)
                        HStack(spacing: 3) {
                            Image(systemName: "sparkle").font(.system(size: 9, weight: .bold))
                            Text("\(supercut) min supercut")
                        }
                        .foregroundStyle(palette.accent)
                    }
                    if record.isFinished {
                        Text("·").foregroundStyle(palette.ink4)
                        Text("Finished")
                    } else if record.inProgress, let left = record.minutesLeft {
                        Text("·").foregroundStyle(palette.ink4)
                        Text("\(left) min left")
                    }
                }
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(palette.ink3)
                if record.inProgress {
                    ProgressBar(value: record.progress)
                        .frame(maxWidth: 160)
                }
            }
        }
    }
}

/// The article's picture, or nothing if it won't load.
private struct Thumbnail: View {
    let url: URL
    @Environment(\.palette) private var palette

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
            switch phase {
            case .success(let picture):
                picture.resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 70, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.ink.opacity(0.06), lineWidth: 0.5))
            case .failure:
                EmptyView()
            default:
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.chip).frame(width: 70, height: 70)
            }
        }
        .accessibilityHidden(true)
    }
}
