import UIKit

/// iOS's share sheet, for a link made after the tap: SwiftUI's ShareLink wants
/// its link before it.
final class ShareSheet: NSObject, UIActivityItemSource {
    private let url: URL
    private let subject: String

    private init(url: URL, subject: String) {
        self.url = url
        self.subject = subject
    }

    static func show(_ url: URL, subject: String) async throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?
            .keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController {
            // An alert that's still closing can't present anything.
            if next.isBeingDismissed { try await Task.sleep(for: .milliseconds(50)) } else { top = next }
        }
        let sheet = UIActivityViewController(activityItems: [ShareSheet(url: url, subject: subject)], applicationActivities: nil)
        // On an iPad it hangs below the reader's Share button.
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.maxX - 84, y: top.view.safeAreaInsets.top + 44, width: 1, height: 1)
            popover.permittedArrowDirections = .up
        }
        top.present(sheet, animated: true)
    }

    // The link alone: Messages and the sheet itself show the page's own title
    // and picture (share/lib/page.js).
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { url }

    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String { subject }
}
