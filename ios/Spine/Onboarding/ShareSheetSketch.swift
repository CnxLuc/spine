import SwiftUI

/// Sharing in two beats: the Share button in Safari's bar, then Spine in the
/// share sheet's row of apps.
struct ShareSheetSketch: View {
    /// Whether its page of the welcome is showing.
    let active: Bool

    private enum Beat { case rest, tap, sheet }

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var beat = Beat.rest

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            trail
            sheet
        }
        .frame(maxWidth: 350)
        .task(id: active && !reduceMotion) {
            guard active, !reduceMotion else {
                // Standing still, it shows both beats at once.
                beat = reduceMotion ? .sheet : .rest
                return
            }
            while true {
                guard await step(.tap, .spring(duration: 0.45, bounce: 0.4), after: 0.7),
                      await step(.sheet, .spring(duration: 0.6, bounce: 0.4), after: 0.55),
                      await step(.rest, .easeInOut(duration: 0.6), after: 2.4) else { return }
            }
        }
        .accessibilityHidden(true)
    }

    private func step(_ next: Beat, _ animation: Animation, after seconds: Double) async -> Bool {
        guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return false }
        withAnimation(animation) { beat = next }
        return true
    }

    private var addressBar: some View {
        let pressed = beat != .rest
        return HStack(spacing: 6) {
            Image(systemName: "textformat.size")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.ink3)
                .frame(width: 40)
            Spacer(minLength: 0)
            Image(systemName: "lock.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.ink3)
            Text(verbatim: "example.com")
                .font(.system(size: 15))
                .foregroundStyle(palette.ink)
            Spacer(minLength: 0)
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 40, height: 40)
                .background(palette.accent.opacity(pressed ? 0.18 : 0.08), in: Circle())
                .scaleEffect(beat == .tap ? 1.16 : 1)
        }
        .padding(.horizontal, 5)
        .frame(height: 50)
        .background(palette.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.line, lineWidth: 0.5))
        .shadow(color: palette.softShadow, radius: 12, y: 5)
    }

    /// From the Share button down to the sheet it opens.
    private var trail: some View {
        VStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(beat == .rest ? palette.ink4.opacity(0.6) : palette.accent)
                    .frame(width: 4, height: 4)
                    .animation(.easeOut(duration: 0.2).delay(Double(index) * 0.1), value: beat)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Under the middle of the Share button.
        .padding(.trailing, 23)
    }

    private var sheet: some View {
        VStack(spacing: 18) {
            Capsule().fill(palette.ink4.opacity(0.6)).frame(width: 36, height: 5)
            // The row runs past the sheet's edge: there's more to the right.
            Color.clear.frame(height: 84).overlay(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(0..<5, id: \.self) { index in
                        if index == 1 { spine } else { otherApp }
                    }
                }
                .fixedSize()
                .padding(.leading, 20)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background(palette.raised)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(palette.line, lineWidth: 0.5))
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(palette.raised).shadow(color: palette.shadow, radius: 26, y: 12))
    }

    private var spine: some View {
        let lifted = beat == .sheet
        return VStack(spacing: 8) {
            SpineMark()
                .frame(width: 60, height: 60)
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(palette.accent, lineWidth: 2).padding(-3).opacity(lifted ? 1 : 0))
                .scaleEffect(lifted ? 1.1 : 1)
                .offset(y: lifted ? -3 : 0)
            Text("Spine")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.ink)
        }
    }

    private var otherApp: some View {
        VStack(spacing: 13) {
            RoundedRectangle(cornerRadius: 14.4, style: .continuous).fill(palette.chip2).frame(width: 60, height: 60)
            Capsule().fill(palette.chip2).frame(width: 38, height: 6)
        }
        .opacity(beat == .sheet ? 0.6 : 1)
    }
}
