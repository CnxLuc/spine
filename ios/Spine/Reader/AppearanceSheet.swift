import SwiftUI

/// Theme, type and spacing, changed live over the page behind the sheet.
struct AppearanceSheet: View {
    @Environment(ReaderSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 0) {
                ForEach(ThemeChoice.allCases) { choice in
                    ThemeSwatch(choice: choice, selected: settings.theme == choice) {
                        withAnimation(.easeInOut(duration: 0.3)) { settings.theme = choice }
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            VStack(spacing: 12) {
                SegmentRow(
                    options: ReaderFont.allCases,
                    selection: $settings.font,
                    label: { Text($0.label).font($0.preview(16)) }
                )
                HStack(spacing: 10) {
                    StepButton(label: "A", size: 14, enabled: settings.size > ReaderSettings.sizes.lowerBound) {
                        settings.size -= 1
                    }
                    .accessibilityLabel("Smaller text")
                    Text("\(settings.size)")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.ink2)
                        .contentTransition(.numericText())
                        .frame(width: 34)
                    StepButton(label: "A", size: 21, enabled: settings.size < ReaderSettings.sizes.upperBound) {
                        settings.size += 1
                    }
                    .accessibilityLabel("Larger text")
                }
                .frame(maxWidth: .infinity)
                SegmentRow(options: Leading.allCases, selection: $settings.leading, label: { Text($0.label).font(.system(size: 14, weight: .medium)) })
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .sensoryFeedback(.selection, trigger: settings.size)
        .sensoryFeedback(.selection, trigger: settings.theme)
    }
}

private struct ThemeSwatch: View {
    let choice: ThemeChoice
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    if choice == .auto {
                        Circle().fill(Theme.paper.palette.bg)
                        DiagonalHalf().fill(Theme.dusk.palette.bg)
                        Text("Aa").font(.serif(16)).foregroundStyle(.white).blendMode(.difference)
                    } else {
                        let swatch = Theme(rawValue: choice.rawValue)!.palette
                        Circle().fill(swatch.bg)
                        Text("Aa").font(.serif(16)).foregroundStyle(swatch.ink)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(palette.ink.opacity(0.14), lineWidth: 1))
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? palette.accent : .clear, lineWidth: 2))
                Text(choice.label)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? palette.ink : palette.ink3)
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(choice.label) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The lower right half of a square, for the Auto swatch: Paper above, Dusk below.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// A row of choices, the chosen one raised like the lens bar's.
struct SegmentRow<Option: Hashable & Identifiable, Label: View>: View {
    let options: [Option]
    @Binding var selection: Option
    @ViewBuilder let label: (Option) -> Label
    @Environment(\.palette) private var palette
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = option == selection
                label(option)
                    .foregroundStyle(selected ? palette.ink : palette.ink2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.isDark ? palette.ink.opacity(0.14) : palette.raised)
                                .shadow(color: palette.shadow, radius: 1.5, y: 1)
                                .matchedGeometryEffect(id: "thumb", in: thumb)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(duration: 0.35, bounce: 0.15)) { selection = option }
                    }
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(palette.chip, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .sensoryFeedback(.selection, trigger: selection)
    }
}

private struct StepButton: View {
    let label: String
    let size: CGFloat
    let enabled: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.serif(size))
                .foregroundStyle(enabled ? palette.ink : palette.ink4)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(palette.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .buttonRepeatBehavior(.enabled)
    }
}
