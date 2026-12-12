//
//  MemorySettingsPage.swift
//  leanring-buddy
//
//  Settings > Memory: the memory switch, every remembered fact with a
//  delete button, "Show file in Finder", and "Clear all" with confirmation.
//
//  The integrator passes this as `HomeSettingsPageProviders.memory`:
//  `{ AnyView(MemorySettingsPage(memoryStore: UserMemoryStore.shared)) }`.
//

import AppKit
import SwiftUI

struct MemorySettingsPage: View {
    @ObservedObject var memoryStore: UserMemoryStore

    @State private var isClearConfirmationPresented = false

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Memory"),
            subtitle: String(localized: "Things Deskbuddy remembers about you across conversations. Stored only on this Mac.")
        ) {
            SettingsGroup {
                SettingsToggleRow(
                    String(localized: "Remember things about me"),
                    caption: String(localized: "When you share something worth keeping, or say “remember that…”, Deskbuddy saves it here."),
                    isOn: $memoryStore.isMemoryEnabled
                )
            }

            SettingsGroup(
                String(localized: "What Deskbuddy remembers"),
                caption: String(localized: "\(memoryStore.fileCharacterCount) of \(UserMemoryDocument.maximumFileCharacterCount) characters used. When it fills up, the oldest facts make room for new ones.")
            ) {
                if memoryStore.facts.isEmpty {
                    Text("Nothing yet.")
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                        .padding(DS.Spacing.lg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    // Newest first: what was just saved is what the user
                    // most likely came here to check.
                    let newestFirstFacts = Array(memoryStore.facts.reversed())
                    ForEach(Array(newestFirstFacts.enumerated()), id: \.element) { factIndex, fact in
                        if factIndex > 0 {
                            SettingsRowDivider()
                        }
                        RememberedFactRow(fact: fact) {
                            memoryStore.remove(fact)
                        }
                    }
                }
            }

            SettingsGroup {
                SettingsActionRow(
                    String(localized: "Memory file"),
                    caption: String(localized: "memory.md is plain text; you can edit it in any editor."),
                    buttonTitle: String(localized: "Show in Finder")
                ) {
                    revealMemoryFileInFinder()
                }
                SettingsRowDivider()
                SettingsActionRow(
                    String(localized: "Forget everything"),
                    caption: String(localized: "Deletes every remembered fact."),
                    buttonTitle: String(localized: "Clear all"),
                    isDestructive: true
                ) {
                    isClearConfirmationPresented = true
                }
                .disabled(memoryStore.facts.isEmpty)
            }
        }
        .onAppear {
            // Pick up edits the user made to memory.md in another editor.
            memoryStore.reload()
        }
        .alert(Text("Forget everything Deskbuddy remembers?"), isPresented: $isClearConfirmationPresented) {
            Button("Clear all", role: .destructive) {
                memoryStore.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }

    private func revealMemoryFileInFinder() {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: memoryStore.fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([memoryStore.fileURL])
        } else {
            // No fact saved yet, so no file: open the folder it will live in.
            let memoryFolderURL = memoryStore.fileURL.deletingLastPathComponent()
            try? fileManager.createDirectory(at: memoryFolderURL, withIntermediateDirectories: true)
            NSWorkspace.shared.open(memoryFolderURL)
        }
    }
}

/// One fact; the delete button appears when the row is hovered, so the list
/// reads as plain text until you point at it.
private struct RememberedFactRow: View {
    let fact: String
    let onDelete: () -> Void

    @State private var isRowHovered = false
    @State private var isDeleteButtonHovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.md) {
            Text(fact)
                .font(.system(size: 13))
                .foregroundColor(DS.Colors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(isDeleteButtonHovered ? DS.Colors.destructiveText : DS.Colors.textTertiary)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                            .fill(Color.white.opacity(isDeleteButtonHovered ? 0.08 : 0))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isRowHovered ? 1 : 0)
            .onHover { isHovering in
                isDeleteButtonHovered = isHovering
            }
            .pointerCursor()
            .help(Text("Forget this"))
            .accessibilityLabel(Text("Forget this"))
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
        .background(Color.white.opacity(isRowHovered ? 0.03 : 0))
        .contentShape(Rectangle())
        .onHover { isHovering in
            isRowHovered = isHovering
        }
        .animation(.easeOut(duration: DS.Animation.fast), value: isRowHovered)
    }
}
