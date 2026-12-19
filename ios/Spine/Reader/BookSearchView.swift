import SwiftUI

struct BookSearchView: View {
    let bookID: String
    let manifest: BookManifest
    let navigate: (BookDestination) -> Void
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @State private var query = ""
    @State private var results: [String: [BookSearchHit]] = [:]
    @State private var searched = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search this book", text: $query)
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(12).background(palette.chip, in: RoundedRectangle(cornerRadius: 14)).padding(18)
            ScrollView {
                let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !term.isEmpty {
                    if searched != term {
                        ProgressView()
                    } else if results.isEmpty {
                        ContentUnavailableView.search(text: term)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(manifest.chapters) { chapter in
                                if let hits = results[chapter.id] {
                                    Text("Ch. \(chapter.index + 1) · \(chapter.title)").kicker().padding(.top, 8)
                                    ForEach(hits) { hit in
                                        Button {
                                            focused = false
                                            navigate(.chapter(chapter.id, sentence: hit.sentenceN))
                                        } label: {
                                            Text(snippet(hit.snippet, term: term))
                                                .font(.serif(17)).lineSpacing(3).multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(PressStyle())
                                        Divider()
                                    }
                                }
                            }
                        }.padding(.horizontal, 22).padding(.bottom, 24)
                    }
                }
            }.scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(palette.ink)
        .frame(maxWidth: 580)
        .onAppear { focused = true }
        .task(id: query) {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { results = [:]; searched = ""; return }
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            let hits = library.searchBook(bookID, query: term)
            results = Dictionary(grouping: hits, by: \.chapterId)
            searched = term
        }
    }

    private func snippet(_ text: String, term: String) -> AttributedString {
        var result = AttributedString(text)
        if let range = result.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            result[range].font = .serif(17, weight: .bold)
            result[range].foregroundColor = palette.accent
        }
        return result
    }
}
