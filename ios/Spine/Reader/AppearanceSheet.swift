import SwiftUI

/// Theme, type and spacing, changed live over the page behind the sheet. At
/// the accessibility text sizes each row becomes a list, and the sheet
/// scrolls, so every name shows whole.
struct AppearanceSheet: View {
    /// Shows the unfolded Book / Scroll layout selector when on the Duo book canvas.
    var showDuoLayout = false
    /// Shows the same selector for a phone's one page, or any canvas narrower than a book.
    var showCompactLayout = false
    /// Shows the editorial column width selector on wide screens in scroll mode.
    var showWidth = false
    /// Slightly tighter vertical padding when shown inside a live popover.
    var inPopover = false

    @Environment(ReaderSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let listed = type.isAccessibilitySize
        Group {
            if inPopover, !listed {
                controls(listed: false)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    controls(listed: listed)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: inPopover ? 520 : nil)
            }
        }
        .sensoryFeedback(.selection, trigger: settings.size)
        .sensoryFeedback(.selection, trigger: settings.theme)
    }

    private func controls(listed: Bool) -> some View {
        @Bindable var settings = settings
        let themes = listed
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 0))
        return VStack(alignment: .leading, spacing: inPopover ? 18 : 22) {
            themes {
                ForEach(ThemeChoice.allCases) { choice in
                    ThemeSwatch(choice: choice, selected: settings.theme == choice, listed: listed) {
                        withAnimation(.easeInOut(duration: 0.3)) { settings.theme = choice }
                    }
                    .frame(maxWidth: .infinity, alignment: listed ? .leading : .center)
                }
            }

            VStack(spacing: 12) {
                SegmentRow(
                    options: ReaderFont.allCases,
                    selection: $settings.font,
                    label: { Text($0.label).font($0.preview) }
                )
                HStack(spacing: 10) {
                    StepButton(label: "A", size: 14, enabled: settings.size > ReaderSettings.sizes.lowerBound) {
                        settings.size -= 1
                    }
                    .accessibilityLabel("Smaller text")
                    Text("\(settings.size)")
                        .font(.footnote.weight(.medium).monospacedDigit())
                        .foregroundStyle(palette.ink2)
                        .contentTransition(.numericText())
                        .frame(minWidth: 34)
                    StepButton(label: "A", size: 21, enabled: settings.size < ReaderSettings.sizes.upperBound) {
                        settings.size += 1
                    }
                    .accessibilityLabel("Larger text")
                }
                .frame(maxWidth: .infinity)
                SegmentRow(options: Leading.allCases, selection: $settings.leading, label: { Text($0.label).font(.subheadline.weight(.medium)) })
                if showDuoLayout || showCompactLayout {
                    SegmentRow(
                        options: DuoReadingMode.allCases,
                        selection: showDuoLayout ? $settings.duoLayout : $settings.compactLayout,
                        label: { mode in
                            HStack(spacing: 6) {
                                Image(systemName: mode.symbol)
                                    .font(.subheadline.weight(.medium))
                                    .accessibilityHidden(true)
                                Text(mode.label)
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                    )
                }
                if showWidth {
                    SegmentRow(
                        options: ReaderWidth.allCases,
                        selection: $settings.width,
                        label: { Text($0.label).font(.subheadline.weight(.medium)) }
                    )
                }
            }
        }
        .padding(.horizontal, inPopover ? 18 : 22)
        .padding(.top, inPopover ? 18 : 26)
        .padding(.bottom, inPopover ? 18 : 8)
    }
}

private struct ThemeSwatch: View {
    let choice: ThemeChoice
    let selected: Bool
    /// One theme to a line, its name beside the swatch.
    let listed: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let layout = listed ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 7))
        Button(action: action) {
            layout {
                // A picture of the theme's paper and ink, the same size at
                // every text size; the name beside it grows.
                ZStack {
                    if choice == .auto {
                        Circle().fill(Theme.paper.palette.bg)
                        DiagonalHalf().fill(Theme.dusk.palette.bg)
                        Text("Aa").font(.serif(fixed: 16)).foregroundStyle(.white).blendMode(.difference)
                    } else {
                        let swatch = Theme(rawValue: choice.rawValue)!.palette
                        Circle().fill(swatch.bg)
                        Text("Aa").font(.serif(fixed: 16)).foregroundStyle(swatch.ink)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(palette.ink.opacity(0.14), lineWidth: 1))
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? palette.accent : .clear, lineWidth: 2))
                .accessibilityHidden(true)
                Text(choice.label)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? palette.ink : palette.ink3)
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(choice.label) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The lower right half of a square, for the Auto swatch: Paper above, Dusk below.
private nonisolated struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// A row of choices, the chosen one raised like the lens bar's. At the
/// accessibility text sizes the choices stand one above the other.
struct SegmentRow<Option: Hashable & Identifiable, Label: View>: View {
    let options: [Option]
    @Binding var selection: Option
    /// Longer names get more room, so the gaps between them are even.
    var fitsNames = false
    @ViewBuilder let label: (Option) -> Label
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @Namespace private var thumb

    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0))
            : fitsNames ? AnyLayout(EvenGaps()) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(options) { option in
                let selected = option == selection
                label(option)
                    .foregroundStyle(selected ? palette.ink : palette.ink2)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 38)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.isDark ? palette.secondaryFill : palette.raised)
                                .overlay {
                                    if palette.isDark {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(palette.buttonHairline, lineWidth: 0.75)
                                    }
                                }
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

/// Gives each view the width it asks for and an equal share of what's left.
private nonisolated struct EvenGaps: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: proposal.width ?? sizes.reduce(0) { $0 + $1.width }, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let share = (bounds.width - widths.reduce(0, +)) / CGFloat(max(1, subviews.count))
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: max(0, width + share), height: bounds.height))
            x += width + share
        }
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
                .foregroundStyle(enabled ? palette.ink : palette.disabledLabel)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 40)
                .background(enabled ? palette.secondaryFill : palette.disabledFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(enabled ? palette.buttonHairline : LinearGradient(colors: [palette.line.opacity(0.6)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                )
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .buttonRepeatBehavior(.enabled)
    }
}
