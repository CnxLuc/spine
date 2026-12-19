import SwiftUI

/// The outline beside the text, on a phone: every section with its note and
/// how far through it you are. Tap one to go there.
struct ContentsSheet: View {
    let title: String
    let sections: [SectionEntry]
    /// True when rendered inside the unfolded Companion Split pane beside the text.
    var embedded = false
    let onJump: (Int) -> Void
    let onTop: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: onTop) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Contents").kicker()
                            Text(title)
                                .font(.serif(24, weight: .semibold, relativeTo: .title2))
                                .foregroundStyle(palette.ink)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 18)

                    ForEach(sections) { section in
                        Button { onJump(section.index) } label: { row(section) }
                            .buttonStyle(PressStyle())
                            .id(section.index)
                    }
                }
                .padding(.leading, 22)
                .padding(.trailing, embedded ? 26 : 22)
                .padding(.top, embedded ? 18 : 28)
                .padding(.bottom, 30)
            }
            // The sections the sheet opens with may be old: the reader's own,
            // asked for as it opens, can name another chapter. Each time the
            // chapter being read changes, the list goes to it: centred, or at
            // the accessibility sizes, where a chapter is taller than the
            // sheet, from its heading.
            .onChange(of: sections.first(where: \.current)?.index, initial: true) { _, current in
                if let current { proxy.scrollTo(current, anchor: type.isAccessibilitySize ? .top : .center) }
            }
        }
    }

    private func row(_ section: SectionEntry) -> some View {
        HStack(alignment: .top, spacing: 14) {
            // A hairline that fills as you read through the section.
            Capsule()
                .fill(palette.line)
                .frame(width: 3)
                .overlay(alignment: .top) {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(palette.accent)
                            .frame(height: proxy.size.height * section.done)
                    }
                }
                .padding(.vertical, 3)
            VStack(alignment: .leading, spacing: 5) {
                AdaptiveStack(alignment: .firstTextBaseline, spacing: 6) {
                    if section.synthetic {
                        Text("✦").font(.caption2).foregroundStyle(palette.accent)
                            .accessibilityLabel("Suggested chapter")
                    }
                    Text(section.heading)
                        .font(.serif(18, weight: section.current ? .semibold : .medium, relativeTo: .headline))
                        .foregroundStyle(section.back ? palette.ink3 : palette.ink)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if let minutes = section.minutes {
                        Text("\(minutes) min")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.ink3)
                    }
                }
                if let summary = section.summary {
                    Text(summary)
                        .font(.serif(15.5, relativeTo: .subheadline))
                        .foregroundStyle(palette.ink2)
                        .lineSpacing(2)
                        .lineLimit(usually: section.current ? nil : 4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 12)
        .background {
            if section.current {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.chip)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(section.current ? [.isButton, .isSelected] : .isButton)
    }
}

/// A footnote, without leaving your place.
struct FootnoteSheet: View {
    let note: Footnote
    var embedded = false
    let onGo: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(note.label.isEmpty ? "Note" : "Note \(note.label)").kicker()
                Text(note.text)
                    .font(.serif(18, relativeTo: .body))
                    .foregroundStyle(palette.ink)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                if note.canJump {
                    Button(action: onGo) {
                        Label("Go to the note", systemImage: "arrow.down.to.line")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.ink2)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, embedded ? 28 : 24)
            .padding(.top, embedded ? 20 : 30)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Another way to read a list: the order the author chose, and the others
/// ChatGPT found, each with a line on what it shows.
struct RegroupSheet: View {
    let choice: RegroupChoice
    var embedded = false
    let onPick: (Int) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Group this list").kicker()
                    Text("\(choice.sentence)…")
                        .font(.serif(23, weight: .semibold, relativeTo: .title2))
                        .foregroundStyle(palette.ink)
                }
                VStack(spacing: 8) {
                    ForEach(choice.options) { option in
                        Button {
                            Haptics.selection()
                            onPick(option.index)
                        } label: {
                            HStack(alignment: .top, spacing: 14) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(option.name)
                                        .font(.serif(18.5, weight: option.checked ? .semibold : .regular, relativeTo: .body))
                                        .foregroundStyle(palette.ink)
                                        .multilineTextAlignment(.leading)
                                    if !option.about.isEmpty {
                                        Text(option.about)
                                            .font(.subheadline)
                                            .foregroundStyle(palette.ink2)
                                            .multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                                    .opacity(option.checked ? 1 : 0)
                                    .padding(.top, 3)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(option.checked ? palette.chip2 : palette.chip, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityAddTraits(option.checked ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, embedded ? 26 : 22)
            .padding(.top, embedded ? 18 : 28)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
