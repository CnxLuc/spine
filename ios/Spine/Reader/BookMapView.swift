import SwiftUI

enum BookDestination {
    case chapter(String, sentence: Int? = nil)
    case section(Int)
    case turn(Int, boundary: Bool = false)
    case back
}

struct BookMapView: View {
    let record: ArticleRecord
    let controller: ReaderController
    let manifest: BookManifest
    let navigate: (BookDestination) -> Void
    let showNotes: () -> Void
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 16) {
                    BookCover(record: record, width: 76)
                    VStack(alignment: .leading, spacing: 7) {
                        if let author = record.byline { Text(author).kicker() }
                        Text(record.title).font(.serif(24, weight: .semibold, relativeTo: .title2))
                        if let subtitle = record.subtitle {
                            Text(subtitle).font(.serifItalic(17)).foregroundStyle(palette.ink2)
                        }
                        Text("Ch. \(controller.currentChapterIndex + 1) of \(controller.chapterCount) · \(Int((controller.bookRatio * 100).rounded()))%")
                            .font(.caption.monospacedDigit()).foregroundStyle(palette.ink2)
                        ProgressBar(value: controller.bookRatio)
                    }
                }
                BookMapControls(bookID: record.id, controller: controller, showNotes: showNotes)
                CatchUpCard(bookID: record.id, controller: controller)
                    .id(controller.currentChapterID)
                if let spine = controller.bookMap?.synthesis {
                    Divider()
                    if controller.bookMode == .fiction {
                        DisclosureGroup("Whole book · contains spoilers") {
                            synthesis(spine).padding(.top, 16)
                        }
                        .font(.subheadline.weight(.medium))
                    } else {
                        synthesis(spine)
                    }
                }
            }
            .foregroundStyle(palette.ink)
            .tint(palette.accent)
            .padding(22)
            .frame(maxWidth: 580, alignment: .leading)
        }
    }

    private func synthesis(_ spine: BookSynthesis) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Thesis").kicker()
            Text(spine.thesis)
                .font(.serif(22, weight: .medium, relativeTo: .title3)).lineSpacing(4)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(palette.accent).frame(width: 2) }
            Text("Structural arc").kicker().padding(.top, 6)
            Text(spine.arc)
            Divider()
            Text("Reading paths").kicker()
            path("Fast path", spine.readingPaths.fastPath)
            path("Deep path", spine.readingPaths.deepPath)
            if !spine.coreConcepts.isEmpty {
                Divider()
                Text("Core concepts & threads").kicker()
                ForEach(spine.coreConcepts.indices, id: \.self) { i in
                    let concept = spine.coreConcepts[i]
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(concept.summary)
                            chips(concept.chapters)
                        }.padding(.top, 8)
                    } label: {
                        Text(concept.name).font(.serif(19, weight: .semibold))
                    }
                }
            }
            if !spine.tensionsAndLimits.isEmpty {
                Divider()
                Text("Tensions & limits").kicker()
                ForEach(spine.tensionsAndLimits.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(palette.accent)
                        Text(spine.tensionsAndLimits[i]).font(.serifItalic(18))
                    }
                }
            }
        }
        .font(.serif(17)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    private func path(_ name: String, _ path: BookReadingPath) -> some View {
        // ChatGPT worked these out at the average pace.
        let minutes = ReadingSpeed.scaleMinutes(path.minutes, wpm: speeds.effectiveWPM(for: record.url))
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(name) · \(minutes) min").font(.subheadline.weight(.semibold))
            Text(path.note).foregroundStyle(palette.ink2)
            if let ids = path.chapters, !ids.isEmpty { chips(ids) }
        }
    }

    private func chips(_ ids: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 6)], spacing: 6) {
            ForEach(ids, id: \.self) { id in
                if let chapter = manifest.chapters.first(where: { $0.id == id }) {
                    Button { navigate(.chapter(id)) } label: {
                        Text("Ch. \(chapter.index + 1)")
                            .font(.footnote.weight(.semibold)).foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(palette.accent.opacity(palette.isDark ? 0.14 : 0.09), in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.accent.opacity(palette.isDark ? 0.28 : 0.16), lineWidth: 0.75))
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Chapter \(chapter.index + 1), \(chapter.title)")
                }
            }
        }
    }
}

/// Shared by the map and reading notes. Mapping requires separate book consent.
struct BookMapControls: View {
    let bookID: String
    let controller: ReaderController
    var showNotes: (() -> Void)? = nil
    @Environment(Library.self) private var library
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    private let runner = BookMapRunner.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Book Map").kicker()
            Picker("Book mode", selection: Binding(get: { controller.bookMode }, set: { mode in
                guard mode != controller.bookMode else { return }
                let restart = mapping
                if restart { runner.cancel(bookID: bookID) }
                library.setBookMode(bookID, mode)
                controller.updateBookContext()
                if restart { runner.startAutomatically(bookID: bookID) }
            })) {
                Text("Non-fiction").tag(BookMode.nonfiction)
                Text("Fiction").tag(BookMode.fiction)
            }.pickerStyle(.segmented)
            switch runner.state(for: bookID) {
            case .digesting(let count, let total):
                Text("Mapping chapter \(min(count + 1, total)) of \(total)…")
                ProgressView(value: Double(count), total: Double(max(1, total)))
            case .synthesizing:
                HStack { ProgressView().controlSize(.small); Text("Synthesizing the book’s spine…") }
            case .failed(let reason):
                Text(reason).foregroundStyle(palette.ink2)
            default:
                EmptyView()
            }
            if mapping {
                Button("Cancel") { runner.cancel(bookID: bookID) }
                    .buttonStyle(SpineButtonStyle(.secondary, size: .compact))
            } else {
                if canRun {
                    Text("Mapping sends excerpts from each chapter to ChatGPT on your plan to build the Book Spine and chapter digests. With automatic reading on, Spine will also map future books and send chapters as you open them.")
                        .font(.footnote).foregroundStyle(palette.ink2)
                }
                HStack {
                    if controller.bookMap != nil {
                        Label("Ready", systemImage: "sparkle").foregroundStyle(palette.ink2)
                        Spacer()
                    }
                    if canRun {
                        let mapped = controller.bookMap != nil
                        Button(mapped ? "Run again" : "Map this book") {
                            AppGroup.defaults.set(true, forKey: "bookMapConsent")
                            runner.start(bookID: bookID, force: true)
                        }
                        .buttonStyle(SpineButtonStyle(mapped ? .secondary : .primary, size: .compact))
                    } else if let showNotes {
                        Button("Reading notes", action: showNotes)
                            .buttonStyle(SpineButtonStyle(.secondary, size: .compact))
                    }
                }
                if !canRun && controller.bookMap == nil {
                    Text(account.planRefused ? ReadError.planAdvice : "Enable reading with ChatGPT to map this book.")
                        .font(.footnote).foregroundStyle(palette.ink2)
                }
            }
        }
        .font(.subheadline.weight(.medium))
        .tint(palette.accent)
    }

    private var canRun: Bool { consent && account.signedIn && !account.planRefused }
    private var mapping: Bool {
        switch runner.state(for: bookID) {
        case .digesting, .synthesizing: true
        default: false
        }
    }
}

private struct CatchUpCard: View {
    let bookID: String
    let controller: ReaderController
    @Environment(\.palette) private var palette
    @Environment(ChatGPTAccount.self) private var account
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    @State private var recap: BookRecap?
    @State private var failure: String?
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { running = true } label: {
                HStack {
                    Text("Where was I?").font(.serif(21, weight: .semibold, relativeTo: .title3))
                    Spacer()
                    if running { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.counterclockwise").foregroundStyle(palette.accent) }
                }.frame(minHeight: 36).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .disabled(running || !account.signedIn || account.planRefused || !consent)
            if !account.signedIn || account.planRefused || !consent {
                Text("Catch-up is available when reading with ChatGPT.").font(.footnote).foregroundStyle(palette.ink2)
            } else if let failure {
                Text(failure).font(.footnote)
            } else if let recap, recap.sentenceN == (controller.currentSentenceN ?? 0) {
                Text(recap.headline).font(.serif(19, weight: .medium))
                Text(recap.recap)
                Text(recap.lastThread).font(.serifItalic(17)).foregroundStyle(palette.accent)
                if !recap.entities.isEmpty {
                    Text("People & concepts").kicker()
                    ForEach(recap.entities.indices, id: \.self) { i in
                        let entity = recap.entities[i]
                        Text("\(Text(entity.name).bold())  \(entity.note)").font(.subheadline)
                    }
                }
            } else {
                Text("ChatGPT uses earlier chapter summaries and text up to your last sentence.").font(.footnote).foregroundStyle(palette.ink2)
            }
        }
        .font(.serif(17)).lineSpacing(3)
        .padding(16)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 18))
        .task(id: running) {
            guard running else { return }
            defer { running = false }
            failure = nil
            recap = nil
            await controller.command("save")
            guard let place = controller.currentPlace, controller.articleID == bookID else { return }
            let sentences = await controller.currentChapterSentences()
            guard !Task.isCancelled, place.chapterId == controller.currentChapterID else { return }
            do {
                recap = try await BookMapRunner.shared.runRecap(bookID: bookID, chapterId: place.chapterId,
                    chapterIndex: place.chapterIndex, currentSentenceN: place.n ?? 0, chapterSentences: sentences)
            } catch { failure = error.localizedDescription }
        }
    }
}
