import Foundation

/// The essay a new library starts with, so Spine shows what it does before
/// anything is shared to it or anyone signs in: Ralph Waldo Emerson's
/// "Self-Reliance" (1841), in Standard Ebooks' public-domain edition.
///
/// The article is what the phone's reader finds in
/// https://standardebooks.org/ebooks/ralph-waldo-emerson/essays/text/self-reliance,
/// with its title, author, date and icon put right. The notes are the ones
/// Claude Opus 5.5 wrote for that text through the browser extension
/// (node test/ai.mjs <url> --engine=claude-code). They fit its sentences
/// (fingerprint 991f72d7), so the reader shows them as saved notes, with every
/// lens ready, and asks ChatGPT for nothing.
///
/// The files are in the shapes the library saves:
///
///   self-reliance-record.json    the record, as Library's index keeps it
///   self-reliance-article.json   article.json, the article as the reader rebuilt it
///   self-reliance-notes.json     notes.json, in the extension's shape
enum Sample {
    /// The record the library shows, with its id worked out as any article's is.
    static let record: ArticleRecord? = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? file("record"), var record = try? decoder.decode(ArticleRecord.self, from: data) else {
            return nil
        }
        record.id = ArticleRecord.id(for: record.url)
        return record
    }()

    /// One of the sample's files: record, article or notes.
    static func file(_ name: String) throws -> Data {
        guard let url = Bundle.main.url(forResource: "self-reliance-\(name)", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}
