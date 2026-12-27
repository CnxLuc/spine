import SwiftUI

/// One article in the list: the site, the title in the reader's serif, how
/// long it takes, and how long its supercut takes once ChatGPT has read it.
struct ArticleRow: View {
    let record: ArticleRecord
    /// Subtle editorial selection marker when open in the split-view detail pane.
    var selected = false
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette

    private var wpm: Double { speeds.effectiveWPM(for: record.url) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                if Self.namesSite(record) {
                    HStack(spacing: 7) {
                        Favicon(url: record.favicon, site: record.site, size: 15)
                        Text(record.source)
                            .kicker()
                            .lineLimit(usually: 1)
                        // Never opened, like an unread letter.
                        if record.openedAt == nil, record.state == .ready {
                            Circle()
                                .fill(palette.accent)
                                .frame(width: 6, height: 6)
                                .accessibilityLabel("New")
                        }
                    }
                }
                Text(record.title)
                    .font(.serif(20, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(record.isFinished || record.state == .failed ? palette.ink2 : palette.ink)
                    .lineLimit(usually: 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = record.excerpt, record.state == .ready, summary.contains(where: \.isLetter) {
                    Text(summary)
                        .font(.serif(16, relativeTo: .subheadline))
                        .foregroundStyle(palette.ink2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.top, -3)
                }
                details
                    .padding(.top, 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 16)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.chip)
                    .padding(.horizontal, -12)
                    .padding(.vertical, 4)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(palette.accent)
                            .frame(width: 3)
                            .padding(.vertical, 14)
                            .offset(x: -12)
                    }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Whether the row names the site above the title. Until Spine has the
    /// page's own title, and when it couldn't open the page, the title is the
    /// site's name, so the row says it once, and VoiceOver too.
    static func namesSite(_ record: ArticleRecord) -> Bool {
        record.state == .ready || record.title.caseInsensitiveCompare(record.source) != .orderedSame
    }

    @ViewBuilder
    private var details: some View {
        switch record.state {
        case .finding:
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini).tint(palette.ink3)
                Text("Finding the article…")
            }
            .font(.footnote)
            .foregroundStyle(palette.ink3)
        case .failed:
            // Set apart from the pieces to read, with what went wrong. Not a
            // Label: the list would indent the row's separator to its text.
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "exclamationmark.circle")
                    .accessibilityHidden(true)
                Text(record.failure ?? "Spine couldn’t find an article here.")
                    .lineLimit(usually: 2)
            }
            .font(.footnote)
            .foregroundStyle(palette.ink2)
        case .ready:
            VStack(alignment: .leading, spacing: 8) {
                AdaptiveStack(spacing: 6) {
                    if let minutes = record.minutes(at: wpm) {
                        Text("\(minutes) min")
                    }
                    if let name = record.sharedBy {
                        Text("·").foregroundStyle(palette.ink4).separatorInLine()
                        Text("From \(name)").foregroundStyle(palette.ink2).lineLimit(1)
                    }
                    // Only the part the site shows everyone: it never counts as read.
                    if record.isPreview {
                        Text("·").foregroundStyle(palette.ink4).separatorInLine()
                        Text("Preview").foregroundStyle(palette.ink2)
                    }
                    if let supercut = record.supercutMinutes(at: wpm) {
                        Text("·").foregroundStyle(palette.ink4).separatorInLine()
                        HStack(spacing: 3) {
                            Image(systemName: "sparkle").font(.caption2.weight(.bold)).imageScale(.small)
                            Text("\(supercut) min supercut")
                        }
                        .foregroundStyle(palette.accent)
                    }
                    if record.isFinished {
                        Text("·").foregroundStyle(palette.ink4).separatorInLine()
                        Text("Finished")
                    } else if record.previewRead {
                        Text("·").foregroundStyle(palette.ink4).separatorInLine()
                        Text("Read as far as it goes")
                    } else if record.inProgress, let left = record.minutesLeft(at: wpm) {
                        Text("·").foregroundStyle(palette.ink4).separatorInLine()
                        Text("\(left) min left")
                    }
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(palette.ink3)
                if Self.showsBar(record) {
                    ProgressBar(value: record.progress)
                        .frame(maxWidth: 160)
                }
            }
        }
    }

    /// Whether the row has a bar for how far the reader is: a piece under
    /// way, or a preview read as far as it goes. A finished row has none,
    /// even a preview the reader marked finished.
    static func showsBar(_ record: ArticleRecord) -> Bool {
        !record.isFinished && (record.inProgress || record.previewRead)
    }
}
