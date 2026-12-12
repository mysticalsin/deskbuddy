//
//  SettingsComponents.swift
//  leanring-buddy
//
//  Shared building blocks for every page of the Home window's Settings, so
//  pages built by different features look the same: a page header, grouped
//  cards, and rows (plain, toggle, action, navigation link). Dark DS styling;
//  every clickable element shows a pointer cursor and a hover state.
//

import SwiftUI

/// Title + one-line subtitle at the top of a settings page.
struct SettingsPageHeader: View {
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Scrollable page body with the standard padding and spacing between groups.
struct SettingsPageScaffold<PageContent: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let pageContent: () -> PageContent

    init(_ title: String, subtitle: String? = nil, @ViewBuilder pageContent: @escaping () -> PageContent) {
        self.title = title
        self.subtitle = subtitle
        self.pageContent = pageContent
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.xxl) {
                SettingsPageHeader(title, subtitle: subtitle)
                pageContent()
            }
            .padding(DS.Spacing.xxl)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DS.Colors.background)
    }
}

/// A titled card of rows. Rows are separated by hairline dividers.
struct SettingsGroup<GroupContent: View>: View {
    let title: String?
    let caption: String?
    @ViewBuilder let groupContent: () -> GroupContent

    init(_ title: String? = nil, caption: String? = nil, @ViewBuilder groupContent: @escaping () -> GroupContent) {
        self.title = title
        self.caption = caption
        self.groupContent = groupContent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(DS.Colors.textTertiary)
            }
            VStack(spacing: 0) {
                groupContent()
            }
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .fill(DS.Colors.surface1)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
            )
            if let caption {
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Hairline between rows inside a `SettingsGroup`.
struct SettingsRowDivider: View {
    var body: some View {
        Divider()
            .overlay(DS.Colors.borderSubtle.opacity(0.6))
            .padding(.leading, DS.Spacing.lg)
    }
}

/// Label + optional caption on the left, any control on the right.
struct SettingsRow<TrailingContent: View>: View {
    let title: String
    let caption: String?
    @ViewBuilder let trailingContent: () -> TrailingContent

    init(_ title: String, caption: String? = nil, @ViewBuilder trailingContent: @escaping () -> TrailingContent) {
        self.title = title
        self.caption = caption
        self.trailingContent = trailingContent
    }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Spacing.lg) {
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
            Spacer(minLength: DS.Spacing.md)
            trailingContent()
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row whose control is a switch bound to a Bool.
struct SettingsToggleRow: View {
    let title: String
    let caption: String?
    @Binding var isOn: Bool

    init(_ title: String, caption: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title, caption: caption) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .pointerCursor()
        }
    }
}

/// A row with one small button on the right ("Check for updates", "Open").
struct SettingsActionRow: View {
    let title: String
    let caption: String?
    let buttonTitle: String
    let isDestructive: Bool
    let action: () -> Void

    init(_ title: String, caption: String? = nil, buttonTitle: String, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.caption = caption
        self.buttonTitle = buttonTitle
        self.isDestructive = isDestructive
        self.action = action
    }

    var body: some View {
        SettingsRow(title, caption: caption) {
            SettingsPillButton(buttonTitle, isDestructive: isDestructive, action: action)
        }
    }
}

/// Small capsule button used inside rows. Hover brightens it; the pointer
/// becomes a hand; disabled dims it and keeps the arrow.
struct SettingsPillButton: View {
    let title: String
    let isDestructive: Bool
    let isProminent: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    init(_ title: String, isDestructive: Bool = false, isProminent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isDestructive = isDestructive
        self.isProminent = isProminent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(foregroundColor)
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, 5)
                .background(Capsule().fill(backgroundColor))
                .overlay(Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovering in
            isHovered = isHovering && isEnabled
        }
        .pointerCursor(isEnabled: isEnabled)
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }

    private var foregroundColor: Color {
        if isProminent { return DS.Colors.textOnAccent }
        if isDestructive { return isHovered ? .white : DS.Colors.destructiveText }
        return isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary
    }

    private var backgroundColor: Color {
        if isProminent { return isHovered ? DS.Colors.accent.opacity(0.85) : DS.Colors.accent }
        if isDestructive { return isHovered ? DS.Colors.destructiveText.opacity(0.85) : Color.white.opacity(0.05) }
        return isHovered ? Color.white.opacity(0.12) : Color.white.opacity(0.06)
    }
}

/// Row of mutually exclusive chips (voice speed, cursor size…).
struct SettingsChipPicker<OptionValue: Hashable>: View {
    let options: [(value: OptionValue, label: String)]
    @Binding var selection: OptionValue

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            ForEach(options, id: \.value) { option in
                SettingsChip(label: option.label, isSelected: option.value == selection) {
                    selection = option.value
                }
            }
        }
    }
}

private struct SettingsChip: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? DS.Colors.textOnAccent : (isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary))
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, 5)
                .background(Capsule().fill(isSelected ? DS.Colors.accent : Color.white.opacity(isHovered ? 0.12 : 0.06)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
    }
}
