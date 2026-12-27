import SwiftUI

/// The cover is decorative. The shelf always gives the title and author in
/// live type, even when the publisher supplied a jacket.
struct BookCover: View {
    let record: ArticleRecord
    let width: CGFloat
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @State private var jacket: UIImage?

    var body: some View {
        ZStack {
            if let jacket {
                Image(uiImage: jacket).resizable().interpolation(.high).scaledToFill()
            } else {
                ClothFace(title: record.title, byline: record.byline ?? "Spine", width: width)
            }
        }
        .bound(width: width)
        .accessibilityHidden(true)
        .task(id: record.id) {
            jacket = library.bookCoverImageData(record.id).flatMap { UIImage(data: $0) }
        }
    }
}

/// The cloth a book without a jacket is bound in, its title stamped on it. A
/// deep cloth in every theme: Night's accent is a light blue, and a shelf
/// bound in it glares.
struct ClothFace: View {
    let title: String
    let byline: String
    let width: CGFloat
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.solidAccent
            Canvas { context, size in
                for y in stride(from: 0.0, to: size.height, by: 2) {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)), with: .color(.white.opacity(0.16)))
                }
            }
            VStack(spacing: width * 0.1) {
                Text(title)
                    .font(.serif(fixed: width * 0.16, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(5).minimumScaleFactor(0.72)
                Rectangle().frame(width: width * 0.32, height: 0.6)
                Text(byline)
                    .font(.serif(fixed: width * 0.1)).italic().lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(palette.isDark ? palette.ink : palette.bg)
            .padding(.leading, width * 0.14).padding(.trailing, width * 0.08)
            .padding(.vertical, 8)
        }
    }
}

extension View {
    /// Shapes a cover into a book: its proportions, the groove along its
    /// spine, and its shadow.
    func bound(width: CGFloat) -> some View { modifier(BookBinding(width: width)) }
}

private struct BookBinding: ViewModifier {
    let width: CGFloat
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .frame(width: width, height: width * 1.48)
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.black.opacity(0.28), .white.opacity(0.18), .black.opacity(0.22), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: width * 0.12)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 5, topTrailingRadius: 5))
            .shadow(color: palette.shadow, radius: 5, x: 2, y: 4)
    }
}

struct FailedBookRow: View {
    let record: ArticleRecord
    @Environment(Library.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(record.title, systemImage: "exclamationmark.triangle").font(.headline)
            Text(record.failure ?? "Couldn’t import this book.").font(.subheadline)
            if library.working.contains(record.id) {
                ProgressView("Importing book…")
            } else {
                HStack(spacing: 10) {
                    Button("Retry") { library.retrySharedBook(record) }
                        .buttonStyle(SpineButtonStyle(.secondary, size: .compact))
                    Button("Remove", role: .destructive) { library.remove(record.id) }
                        .buttonStyle(SpineButtonStyle(.destructive, size: .compact))
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 10)
    }
}

struct BookRow: View {
    let record: ArticleRecord
    var selected = false
    var continuing = false
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 16) {
            BookCover(record: record, width: continuing ? 82 : 62)
            VStack(alignment: .leading, spacing: 7) {
                Text(record.byline ?? "Book").kicker().lineLimit(usually: 2)
                Text(record.title)
                    .font(.serif(continuing ? 23 : 20, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(record.isFinished ? palette.ink2 : palette.ink)
                    .lineLimit(usually: 3)
                if continuing, let title = record.currentChapterTitle {
                    Text(title).font(.serif(16, relativeTo: .subheadline)).italic().lineLimit(usually: 2)
                }
                Text(record.bookProgressLabel(at: speeds.effectiveWPM(for: record.url)) ?? "Book").font(.caption.monospacedDigit())
                if record.inProgress { ProgressBar(value: record.progress) }
                mapStatus
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(palette.accent.opacity(0.08), in: Capsule())
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(palette.ink2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, continuing ? 0 : 16)
        .background(selected && !continuing ? palette.chip : .clear, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var mapStatus: some View {
        switch BookMapRunner.shared.state(for: record.id) {
        case .digesting(let completed, let total):
            HStack { ProgressView().controlSize(.mini); Text("Mapping \(completed)/\(total)…") }
        case .synthesizing:
            HStack { ProgressView().controlSize(.mini); Text("Synthesizing…") }
        default:
            if record.hasBookMap == true { Label("Mapped", systemImage: "sparkle") }
        }
    }
}

struct ContinueBookCard: View {
    let record: ArticleRecord
    let selected: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Continue book", systemImage: "bookmark.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
            BookRow(record: record, selected: selected, continuing: true)
        }
        .padding(18)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24)
            .strokeBorder(selected ? palette.accent : palette.line, lineWidth: selected ? 1.5 : 0.5))
        .shadow(color: palette.softShadow, radius: 18, y: 8)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Continues where you left off")
    }
}
