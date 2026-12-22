import SwiftUI

/// The files Spine takes, slipping into a book bound like those on the shelf.
struct BookImportSketch: View {
    /// Whether its page of the welcome is showing.
    let active: Bool

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gathered = false

    private let cover: CGFloat = 142

    var body: some View {
        ZStack(alignment: .bottom) {
            // Behind the book, fanned out like a hand of cards.
            ZStack {
                sheet("EPUB", x: -84, y: 16, angle: -13, delay: 0)
                sheet("MD", x: 84, y: 16, angle: 13, delay: 0.24, label: .trailing)
                sheet("PDF", x: 0, y: -12, angle: 0, delay: 0.12)
            }
            .padding(.bottom, cover * 1.48 - 62)
            ClothFace(title: "Walden", byline: "Henry David Thoreau", width: cover)
                .bound(width: cover)
                .overlay(alignment: .bottomTrailing) { files.offset(x: 40, y: 14) }
        }
        .frame(height: 332, alignment: .bottom)
        .padding(.bottom, 14)
        .task(id: active && !reduceMotion) {
            guard active, !reduceMotion else {
                gathered = false
                return
            }
            repeat { gathered.toggle() } while (try? await Task.sleep(for: .seconds(2.6))) != nil
        }
        .accessibilityHidden(true)
    }

    private func sheet(_ format: String, x: CGFloat, y: CGFloat, angle: Double, delay: Double, label: Alignment = .leading) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8, bottomTrailingRadius: 8, topTrailingRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: format)
                .font(.system(size: 13, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(palette.accent)
                // On the side of the card the book leaves in view.
                .frame(maxWidth: .infinity, alignment: label)
                .padding(.bottom, 2)
            ForEach([1, 0.86, 0.94, 0.6], id: \.self) { length in
                Capsule().fill(palette.chip2).frame(width: 66 * length, height: 5)
            }
        }
        .padding(13)
        .frame(width: 92, height: 122, alignment: .topLeading)
        .background(palette.raised, in: shape)
        .overlay(shape.strokeBorder(palette.line, lineWidth: 0.75))
        .shadow(color: palette.softShadow, radius: 8, y: 4)
        .rotationEffect(.degrees(gathered ? angle * 0.7 : angle))
        .offset(x: gathered ? x * 0.86 : x, y: gathered ? y + 9 : y)
        .animation(.easeInOut(duration: 2.4).delay(delay), value: gathered)
    }

    private var files: some View {
        HStack(spacing: 5) {
            Image(systemName: "plus").font(.system(size: 12, weight: .bold))
            Text("Files").font(.system(size: 14, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(palette.solidAccent, in: Capsule())
        // Cut out of the page, so it reads as lying on the book.
        .overlay(Capsule().strokeBorder(palette.bg, lineWidth: 2.5).padding(-2.5))
        .shadow(color: palette.softShadow, radius: 6, y: 3)
    }
}
