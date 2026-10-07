import UIKit

/// The small taps the phone gives back: choosing a lens, opening a fold,
/// notes arriving.
enum Haptics {
    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func tap(_ style: String) {
        switch style {
        case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
        case "soft": UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7)
        case "rigid": UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}
