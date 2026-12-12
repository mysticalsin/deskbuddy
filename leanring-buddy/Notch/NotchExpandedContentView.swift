//
//  NotchExpandedContentView.swift
//  leanring-buddy
//
//  Content of the expanded notch surface: status header with a stop button,
//  live waveform, thinking dots, the user's transcript, the streamed reply,
//  the muted-Mac notice, errors, transient messages and the chat composer.
//

import SwiftUI

struct NotchExpandedContentView: View {
    @ObservedObject var viewModel: NotchViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let activityHeader {
                NotchActivityHeaderView(
                    activityHeader: activityHeader,
                    isStopButtonVisible: isStopButtonVisible,
                    onStop: viewModel.requestStop
                )
            }

            if viewModel.activity == .listening {
                NotchListeningWaveformView(inputAudioLevel: viewModel.inputAudioLevel)
                    .frame(height: 26)
            }

            if !viewModel.userTranscriptText.isEmpty {
                Text(viewModel.userTranscriptText)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if viewModel.activity == .thinking && viewModel.assistantResponseText.isEmpty {
                NotchThinkingDotsView()
                    .frame(height: 14)
            }

            if !viewModel.assistantResponseText.isEmpty {
                NotchStreamingResponseTextView(responseText: viewModel.assistantResponseText)
            }

            if viewModel.activity == .copiedReplyBecauseMuted {
                NotchMutedReplyNoticeView(onUnmute: viewModel.requestUnmute)
            }

            if case .error(let errorMessage) = viewModel.activity {
                NotchInlineNoticeView(
                    systemImageName: "exclamationmark.triangle.fill",
                    tintColor: DS.Colors.destructiveText,
                    message: errorMessage
                )
            }

            if let transientMessageText = viewModel.transientMessageText {
                NotchInlineNoticeView(
                    systemImageName: "checkmark.circle.fill",
                    tintColor: DS.Colors.success,
                    message: transientMessageText
                )
            }

            if let suggestionOfferTitle = viewModel.suggestionOfferTitle {
                NotchSuggestionOfferView(
                    suggestionTitle: suggestionOfferTitle,
                    onAnswer: viewModel.answerSuggestionOffer(accepted:)
                )
            }

            if viewModel.isChatComposerOpen {
                NotchChatComposerView(viewModel: viewModel)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: DS.Animation.normal), value: viewModel.activity)
        .animation(.easeOut(duration: DS.Animation.normal), value: viewModel.isChatComposerOpen)
    }

    private var activityHeader: NotchActivityHeader? {
        switch viewModel.activity {
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return .speaking
        case .idle, .copiedReplyBecauseMuted, .error: return nil
        }
    }

    private var isStopButtonVisible: Bool {
        viewModel.activity == .thinking || viewModel.activity == .speaking
    }
}

// MARK: - Header

enum NotchActivityHeader {
    case listening
    case thinking
    case speaking

    var title: String {
        switch self {
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        }
    }

    var systemImageName: String {
        switch self {
        case .listening: return "mic.fill"
        case .thinking: return "sparkle"
        case .speaking: return "speaker.wave.2.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .listening: return DS.Colors.overlayCursorBlue
        case .thinking: return DS.Colors.accentText
        case .speaking: return DS.Colors.textSecondary
        }
    }
}

private struct NotchActivityHeaderView: View {
    let activityHeader: NotchActivityHeader
    let isStopButtonVisible: Bool
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: activityHeader.systemImageName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(activityHeader.tintColor)
                .frame(width: 14)
            Text(activityHeader.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textSecondary)
            Spacer(minLength: 0)
            if isStopButtonVisible {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                }
                .dsIconButtonStyle(size: 22, isDestructiveOnHover: true)
                .accessibilityLabel("Stop")
                .transition(.opacity)
            }
        }
        .frame(height: 22)
    }
}

// MARK: - Notices

private struct NotchInlineNoticeView: View {
    let systemImageName: String
    let tintColor: Color
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImageName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tintColor)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

private struct NotchMutedReplyNoticeView: View {
    let onUnmute: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.warningText)
            Text("Reply copied to clipboard. Your Mac is muted.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Unmute", action: onUnmute)
                .buttonStyle(NotchCapsuleButtonStyle())
        }
    }
}

/// Compact capsule button for actions inside the notch. Pointer cursor,
/// brightens on hover, dips on press.
struct NotchCapsuleButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(DS.Colors.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(
                Capsule().fill(isHovered ? DS.Colors.surface4 : DS.Colors.surface3)
            )
            .overlay(
                Capsule().stroke(isHovered ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .pointerCursor()
            .onHover { isHovering in
                isHovered = isHovering
            }
    }
}

// MARK: - Chat composer

private struct NotchChatComposerView: View {
    @ObservedObject var viewModel: NotchViewModel
    @FocusState private var isComposerFieldFocused: Bool

    private var hasDraftText: Bool {
        !viewModel.chatDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField(
                "",
                text: $viewModel.chatDraftText,
                prompt: Text("Ask Deskbuddy anything…").foregroundColor(DS.Colors.textTertiary)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(DS.Colors.textPrimary)
            .focused($isComposerFieldFocused)
            .onSubmit(viewModel.submitChatDraft)
            // Esc reaches SwiftUI as the field editor's cancelOperation.
            .onExitCommand(perform: viewModel.closeChatComposer)

            Button(action: viewModel.submitChatDraft) {
                Image(systemName: "arrow.up")
            }
            .dsIconButtonStyle(size: 24)
            .disabled(!hasDraftText)
            .opacity(hasDraftText ? 1 : 0.4)
            .accessibilityLabel("Send")
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(DS.Colors.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .stroke(isComposerFieldFocused ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 1)
        )
        .task {
            // The panel becomes key on the next main-queue turn after the
            // composer opens; focusing before that would be dropped.
            try? await Task.sleep(for: .milliseconds(60))
            isComposerFieldFocused = true
        }
    }
}

// MARK: - Suggestion offer

/// A proactive task suggestion with the two answers.
private struct NotchSuggestionOfferView: View {
    let suggestionTitle: String
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.accentText)
                Text("Want me to \(suggestionTitle)?")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button("Do it") { onAnswer(true) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.accentText)
                    .pointerCursor()
                Button("Not now") { onAnswer(false) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .pointerCursor()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
