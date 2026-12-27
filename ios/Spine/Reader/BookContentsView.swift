import SwiftUI

struct BookContentsView: View {
    let bookID: String
    let manifest: BookManifest
    let controller: ReaderController
    let navigate: (BookDestination) -> Void
    @Environment(Library.self) private var library
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette
    @State private var progress: [String: ChapterProgressState] = [:]
    @State private var counts: [String: Int] = [:]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(manifest.chapters) { entry in
                        VStack(alignment: .leading, spacing: 10) {
                            if let part = partHeading(entry) {
                                Text(part.title).kicker().padding(.top, 10)
                                if !part.summary.isEmpty {
                                    Text(part.summary).font(.serifItalic(16)).foregroundStyle(palette.ink2)
                                }
                            }
                            chapter(entry, active: entry.id == controller.currentChapterID)
                        }.id(entry.id)
                    }
                }
                .padding(18)
                .frame(maxWidth: 600)
            }
            .onChange(of: controller.currentChapterID, initial: true) { _, active in
                progress = library.chapterProgress(bookID)
                if let active { proxy.scrollTo(active, anchor: .top) }
            }
            .onChange(of: controller.marksRevision, initial: true) {
                counts = Dictionary(grouping: library.bookHighlights(bookID), by: \.chapter).mapValues(\.count)
            }
        }
    }

    private func partHeading(_ entry: BookChapterEntry) -> BookPartSummary? {
        let parts = controller.bookMode == .fiction ? [] : controller.bookMap?.synthesis.parts ?? []
        let mapped = parts.first { $0.chapters.contains(entry.id) }
        guard let name = entry.part ?? mapped?.title else { return nil }
        if entry.index > 0 {
            let previous = manifest.chapters[entry.index - 1]
            if (previous.part ?? parts.first { $0.chapters.contains(previous.id) }?.title) == name { return nil }
        }
        let summary = controller.bookMode == .fiction ? "" : mapped?.summary ?? ""
        return BookPartSummary(title: name, summary: summary, chapters: [])
    }

    static func visibleDigest(_ digest: BookChapterDigest?, mode: BookMode, index: Int, current: Int, finished: Bool) -> BookChapterDigest? {
        mode == .fiction && index > current && !finished ? nil : digest
    }

    private func chapter(_ entry: BookChapterEntry, active: Bool) -> some View {
        let saved = progress[entry.id]
        let digest = Self.visibleDigest(controller.bookMap?.chapters[entry.id], mode: controller.bookMode,
                                        index: entry.index, current: controller.currentChapterIndex, finished: saved?.finished == true)
        let fraction = active ? controller.meter.fraction : saved?.ratio ?? 0
        let wpm = speeds.effectiveWPM(for: URL(string: manifest.meta.url))
        let minutes = ReadingSpeed.minutes(words: entry.words, wpm: wpm)
        let cut = ReadingSpeed.minutes(words: Int((Double(entry.words) * 0.34).rounded()), wpm: wpm)
        return VStack(alignment: .leading, spacing: 8) {
            Button { navigate(.chapter(entry.id)) } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Ch. \(entry.index + 1)").kicker()
                        if saved?.finished == true { Image(systemName: "checkmark").accessibilityLabel("Finished") }
                        Spacer()
                        if let count = counts[entry.id] {
                            Label("\(count)", systemImage: "highlighter").accessibilityLabel("\(count) highlights")
                        }
                    }
                    .font(.caption).foregroundStyle(palette.accent)
                    Text(entry.title).font(.serif(20, weight: active ? .semibold : .medium, relativeTo: .headline))
                        .foregroundStyle(palette.ink)
                    if let digest {
                        AdaptiveStack(spacing: 8) {
                            Text(digest.role.replacingOccurrences(of: "-", with: " ").capitalized)
                                .padding(.horizontal, 8).padding(.vertical, 4).background(palette.chip, in: Capsule())
                            Label(digest.recommendedLens.capitalized, systemImage: "sparkle").foregroundStyle(palette.accent)
                                .accessibilityHint(digest.recommendedWhy)
                        }.font(.caption.weight(.medium))
                    }
                    Text("Full \(minutes) min · Supercut ~\(cut) min").font(.caption.monospacedDigit())
                    if let digest, controller.bookMode != .fiction || saved?.finished == true {
                        Text(digest.summary).font(.serif(16, relativeTo: .subheadline)).lineSpacing(2).lineLimit(3)
                    }
                    ProgressView(value: min(1, max(0, fraction))).tint(palette.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityAddTraits(active ? .isSelected : [])
            if active {
                ForEach(controller.sections) { section in
                    Button { navigate(.section(section.index)) } label: {
                        HStack(spacing: 8) {
                            let current = section.index == controller.currentSection
                            Circle().fill(current ? palette.accent : palette.line).frame(width: 5, height: 5)
                            Text(section.heading).font(.serif(16, weight: current ? .semibold : .regular))
                                .multilineTextAlignment(.leading)
                            Spacer()
                            if let minutes = section.minutes { Text("\(minutes) min").font(.caption) }
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .foregroundStyle(palette.ink2)
        .padding(12)
        .background(active ? palette.chip : .clear, in: RoundedRectangle(cornerRadius: 16))
        .animation(.easeInOut(duration: 0.24), value: active)
    }
}
