import AppIntents
import Foundation

/// Spine in Shortcuts, Siri and the Action button: save a link for later, or
/// open it to read now.
struct AddToSpine: AppIntent {
    static let title: LocalizedStringResource = "Add to Spine"
    static let description = IntentDescription("Saves an article to your Spine library, to read later.")

    @Parameter(title: "Link")
    var url: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$url) to Spine")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let link = Links.first(in: url.absoluteString) else {
            throw $url.needsValueError("Which web page should Spine save?")
        }
        // The same inbox the share sheet uses; the app finds the article when it opens.
        try Inbox.put(url: link, title: nil, page: nil)
        return .result(dialog: "Saved to Spine.")
    }
}

struct ReadInSpine: AppIntent {
    static let title: LocalizedStringResource = "Read in Spine"
    static let description = IntentDescription("Opens an article in Spine to read it now.")

    @Parameter(title: "Link")
    var url: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Read \(\.$url) in Spine")
    }

    func perform() async throws -> some IntentResult & OpensIntent {
        guard let link = Links.first(in: url.absoluteString),
              var parts = URLComponents(string: "spine://open") else {
            throw $url.needsValueError("Which web page should Spine open?")
        }
        parts.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        return .result(opensIntent: OpenURLIntent(parts.url!))
    }
}

struct SpineShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddToSpine(),
            phrases: ["Add to \(.applicationName)", "Save to \(.applicationName)"],
            shortTitle: "Add to Spine",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: ReadInSpine(),
            phrases: ["Read in \(.applicationName)"],
            shortTitle: "Read in Spine",
            systemImageName: "book"
        )
    }
}
