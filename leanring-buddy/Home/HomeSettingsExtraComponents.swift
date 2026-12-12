//
//  HomeSettingsExtraComponents.swift
//  leanring-buddy
//
//  Building blocks the Home pages need beyond `SettingsComponents.swift`
//  (which stays untouched): a selectable list row, a search field, a text
//  field row that commits on Return, key caps, level bars, colour swatches,
//  voice tiles and removable chips. Same DS styling; every clickable element
//  has a pointer cursor and a hover state.
//

import AppKit
import SwiftUI

/// A full-width row that selects one option in a list (devices, languages).
/// A checkmark marks the selection; hover tints the row.
struct HomeSettingsSelectableRow: View {
    let title: String
    let caption: String?
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    init(_ title: String, caption: String? = nil, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.caption = caption
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                    if let caption {
                        Text(caption)
                            .font(.system(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: DS.Spacing.md)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(DS.Colors.accentText)
                    .opacity(isSelected ? 1 : 0)
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(isHovered ? 0.05 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }
}

/// Rounded search field with a magnifier and a clear button.
struct HomeSettingsSearchField: View {
    let placeholder: String
    @Binding var text: String

    @State private var isClearButtonHovered = false

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(isClearButtonHovered ? DS.Colors.textSecondary : DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .onHover { isHovering in
                    isClearButtonHovered = isHovering
                }
                .pointerCursor()
                .help(Text("Clear search"))
            }
        }
        .padding(.horizontal, DS.Spacing.sm)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
        )
    }
}

/// Title + caption on top, a text field below that saves on Return or when
/// focus leaves it, plus a "Clear" pill when a value is set. Used for the
/// developer overrides, where an empty value means "use the default".
struct HomeSettingsTextFieldRow: View {
    let title: String
    let caption: String?
    let placeholder: String
    let savedValue: String
    let onCommit: (String) -> Void
    let trailingButtonTitle: String?
    let trailingButtonAction: (() -> Void)?

    @State private var draftValue: String = ""
    @FocusState private var isFieldFocused: Bool

    init(
        _ title: String,
        caption: String? = nil,
        placeholder: String,
        savedValue: String,
        trailingButtonTitle: String? = nil,
        trailingButtonAction: (() -> Void)? = nil,
        onCommit: @escaping (String) -> Void
    ) {
        self.title = title
        self.caption = caption
        self.placeholder = placeholder
        self.savedValue = savedValue
        self.trailingButtonTitle = trailingButtonTitle
        self.trailingButtonAction = trailingButtonAction
        self.onCommit = onCommit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                if let caption {
                    Text(caption)
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: DS.Spacing.sm) {
                TextField(placeholder, text: $draftValue)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(DS.Colors.textPrimary)
                    .focused($isFieldFocused)
                    .onSubmit(commitDraftIfChanged)
                    .padding(.horizontal, DS.Spacing.sm)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                            .stroke(isFieldFocused ? DS.Colors.accent : DS.Colors.borderSubtle, lineWidth: isFieldFocused ? 1 : 0.5)
                    )
                if let trailingButtonTitle, let trailingButtonAction {
                    SettingsPillButton(trailingButtonTitle, action: trailingButtonAction)
                }
                if !savedValue.isEmpty {
                    SettingsPillButton(String(localized: "Clear")) {
                        draftValue = ""
                        onCommit("")
                    }
                }
            }
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            draftValue = savedValue
        }
        .onChange(of: savedValue) { _, newSavedValue in
            draftValue = newSavedValue
        }
        .onChange(of: isFieldFocused) { _, isNowFocused in
            if !isNowFocused {
                commitDraftIfChanged()
            }
        }
    }

    private func commitDraftIfChanged() {
        let trimmedDraftValue = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedDraftValue != savedValue else { return }
        onCommit(trimmedDraftValue)
    }
}

/// Key caps such as ⌃ ⌥ or "esc".
struct HomeKeyCapsView: View {
    let keyCapLabels: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keyCapLabels.enumerated()), id: \.offset) { _, keyCapLabel in
                Text(keyCapLabel)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(DS.Colors.textPrimary)
                    .frame(minWidth: 22)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                            .fill(DS.Colors.surface3)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                            .stroke(DS.Colors.borderStrong, lineWidth: 0.5)
                    )
            }
        }
    }
}

/// A row of bars lit up to the current input level.
struct HomeMicrophoneLevelBars: View {
    let inputLevel: Double
    let totalBarCount = 16

    var body: some View {
        let litBarCount = MicrophoneLevelMath.litBarCount(forLevel: inputLevel, totalBarCount: totalBarCount)
        HStack(spacing: 3) {
            ForEach(0..<totalBarCount, id: \.self) { barIndex in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(barIndex < litBarCount ? barColor(forBarIndex: barIndex) : Color.white.opacity(0.08))
                    .frame(width: 5, height: 14)
            }
        }
        .animation(.linear(duration: 0.08), value: litBarCount)
        .accessibilityElement()
        .accessibilityLabel(Text("Input level"))
        .accessibilityValue(Text("\(Int((inputLevel * 100).rounded())) percent"))
    }

    /// The last few bars turn amber so a too-hot mic is visible.
    private func barColor(forBarIndex barIndex: Int) -> Color {
        barIndex >= totalBarCount - 3 ? DS.Colors.warning : DS.Colors.success
    }
}

/// A round colour swatch; the selected one gets a ring.
struct HomeCursorColorSwatch: View {
    let color: Color
    let colorName: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 22, height: 22)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(isSelected ? 0.95 : (isHovered ? 0.5 : 0)), lineWidth: 2)
                        .padding(-4)
                )
                .padding(4)
                .scaleEffect(isHovered && !isSelected ? 1.08 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
        .help(Text(colorName))
        .accessibilityLabel(Text(colorName))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }
}

/// A tile in the speaker-voice grid.
struct HomeVoiceTile: View {
    let voiceName: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: isSelected ? "waveform.circle.fill" : "waveform.circle")
                    .font(.system(size: 14))
                    .foregroundColor(isSelected ? DS.Colors.accentText : DS.Colors.textTertiary)
                Text(voiceName)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(isSelected ? DS.Colors.accentSubtle : Color.white.opacity(isHovered ? 0.08 : 0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(isSelected ? DS.Colors.accent : DS.Colors.borderSubtle, lineWidth: isSelected ? 1 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }
}

/// A word chip with a remove button (personal dictionary).
struct HomeRemovableChip: View {
    let label: String
    let removeAction: () -> Void

    @State private var isRemoveButtonHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
            Button(action: removeAction) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(isRemoveButtonHovered ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Color.white.opacity(isRemoveButtonHovered ? 0.15 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering in
                isRemoveButtonHovered = isHovering
            }
            .pointerCursor()
            .help(Text("Remove \(label)"))
            .accessibilityLabel(Text("Remove \(label)"))
        }
        .padding(.leading, DS.Spacing.sm)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 0.5))
    }
}

/// A short status line under a group (info, warning or error tint).
struct HomeSettingsInlineNotice: View {
    enum Tone {
        case info
        case warning
    }

    let message: String
    let tone: Tone

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: tone == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.system(size: 11))
                .foregroundColor(tone == .warning ? DS.Colors.warning : DS.Colors.textTertiary)
            Text(message)
                .font(.system(size: 11))
                .foregroundColor(tone == .warning ? DS.Colors.warningText : DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
