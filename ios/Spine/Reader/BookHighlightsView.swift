import SwiftUI

struct BookHighlightsView: View {
    let bookID: String
    let manifest: BookManifest
    let controller: ReaderController
    let navigate: (BookDestination) -> Void
    let onAsk: (ChatPassage) -> Void
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @State private var marks: [String: [BookHighlightRecord]] = [:]

    var body: some View {
        ScrollView {
            if marks.isEmpty {
                ContentUnavailableView("No marks yet", systemImage: "highlighter",
                    description: Text("Select words in the book to highlight them or leave a margin note."))
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(manifest.chapters) { entry in
                        if let group = marks[entry.id] {
                            Text("Ch. \(entry.index + 1) · \(entry.title)").kicker().padding(.top, 10)
                            ForEach(group) { mark in
                                Button { navigate(.chapter(entry.id, sentence: mark.sentenceN)) } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Circle().fill(color(mark.color)).frame(width: 9, height: 9)
                                            .accessibilityLabel(mark.color)
                                        VStack(alignment: .leading, spacing: 8) {
                                            Text(mark.quote ?? "View passage").font(.serif(18)).lineSpacing(3)
                                                .foregroundStyle(palette.ink).lineLimit(usually: 6)
                                            if let note = mark.note, !note.isEmpty {
                                                Text(note).font(.serifItalic(17)).foregroundStyle(palette.ink2)
                                                    .padding(.leading, 10)
                                                    .overlay(alignment: .leading) { Rectangle().fill(color(mark.color)).frame(width: 2) }
                                            }
                                        }
                                    }
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(PressStyle())
                                .contextMenu {
                                    if let passage = passage(mark, entry) {
                                        Button { onAsk(passage) } label: {
                                            Label("Ask about this passage", systemImage: "bubble.left.and.bubble.right")
                                        }
                                    }
                                    Button { navigate(.chapter(entry.id, sentence: mark.sentenceN)) } label: {
                                        Label("Jump to passage", systemImage: "text.alignleft")
                                    }
                                }
                                Divider()
                            }
                        }
                    }
                }.padding(22).frame(maxWidth: 580)
            }
        }
        .onChange(of: controller.marksRevision, initial: true) {
            marks = Dictionary(grouping: library.bookHighlights(bookID), by: \.chapter)
        }
    }

    /// A mark made before Spine kept its words has nothing to ask about.
    private func passage(_ mark: BookHighlightRecord, _ entry: BookChapterEntry) -> ChatPassage? {
        guard let quote = mark.quote, !quote.isEmpty else { return nil }
        return ChatPassage(quote: quote, chapterId: entry.id, chapterIndex: entry.index, chapterTitle: entry.title,
                           firstSentence: mark.sentenceN, lastSentence: mark.sentenceN, note: mark.note,
                           truncated: ChatPassage.isCut(markQuote: quote))
    }

    private func color(_ name: String) -> Color {
        switch name {
        case "mint": .mint
        case "blue": .blue
        case "pink": .pink
        default: Color(hex: 0xe3b13c)
        }
    }
}
