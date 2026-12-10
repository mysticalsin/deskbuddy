//
//  AgentEdgeShelfView.swift
//  leanring-buddy
//
//  SwiftUI content of the jobs edge shelf. Collapsed: a slim rail tucked
//  against the right screen edge with one status dot per job. Expanded (on
//  hover): a column of job cards with the title, status, current step or
//  commentary, a spinner while working, an inline answer field and option
//  buttons for a pending question, and Open output / Details / Cancel /
//  Remove actions. The surface is right-aligned and vertically centred in
//  the canvas; AgentEdgeShelfWindowManager relies on that for hit-testing.
//

import SwiftUI

struct AgentEdgeShelfView: View {
    @ObservedObject var jobsController: AgentJobsController
    @ObservedObject var presentation: AgentEdgeShelfPresentation

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled

    /// Newest first, capped so the rail never runs off the screen.
    private var visibleJobs: [AgentJob] {
        Array(jobsController.jobs.prefix(12))
    }

    var body: some View {
        surface
            .onGeometryChange(for: CGSize.self) { geometryProxy in
                geometryProxy.size
            } action: { renderedSurfaceSize in
                presentation.reportRenderedSurfaceSize(renderedSurfaceSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .animation(isReduceMotionEnabled ? .easeOut(duration: DS.Animation.fast) : .spring(response: 0.32, dampingFraction: 0.86), value: presentation.isExpanded)
    }

    @ViewBuilder
    private var surface: some View {
        if jobsController.jobs.isEmpty {
            Color.clear.frame(width: 0, height: 0)
        } else if presentation.isExpanded {
            AgentEdgeShelfDeckView(
                jobsController: jobsController,
                presentation: presentation,
                visibleJobs: visibleJobs
            )
            .transition(isReduceMotionEnabled ? .opacity : .move(edge: .trailing).combined(with: .opacity))
        } else {
            AgentEdgeShelfRailView(visibleJobs: visibleJobs)
                .transition(.opacity)
        }
    }
}

// MARK: - Status styling

enum AgentJobStatusStyle {
    static func color(for jobStatus: AgentJobStatus) -> Color {
        switch jobStatus {
        case .queued: return DS.Colors.textTertiary
        case .running: return DS.Colors.overlayCursorBlue
        case .waitingForAnswer: return DS.Colors.warning
        case .done: return DS.Colors.success
        case .failed: return DS.Colors.destructive
        case .cancelled: return DS.Colors.textTertiary
        }
    }

    static func symbolName(for jobStatus: AgentJobStatus) -> String {
        switch jobStatus {
        case .queued: return "clock"
        case .running: return "circle.dotted"
        case .waitingForAnswer: return "questionmark.bubble.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        }
    }
}

// MARK: - Collapsed rail

private struct AgentEdgeShelfRailView: View {
    let visibleJobs: [AgentJob]

    var body: some View {
        VStack(spacing: 7) {
            ForEach(visibleJobs) { job in
                AgentJobStatusDot(jobStatus: job.status)
            }
        }
        .padding(.vertical, 10)
        .frame(width: 18)
        .background(
            // Only the left corners round off; the right side runs into the
            // screen edge so the rail reads as tucked behind it.
            UnevenRoundedRectangle(
                topLeadingRadius: 9,
                bottomLeadingRadius: 9,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(DS.Colors.background.opacity(0.92))
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 9,
                bottomLeadingRadius: 9,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
            .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Background jobs: \(visibleJobs.count)")
    }
}

/// A status dot; a running job's dot breathes, one needing an answer has a ring.
private struct AgentJobStatusDot: View {
    let jobStatus: AgentJobStatus

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled
    @State private var isBreathingIn = false

    var body: some View {
        let dotColor = AgentJobStatusStyle.color(for: jobStatus)
        Circle()
            .fill(jobStatus == .queued || jobStatus == .cancelled ? Color.clear : dotColor)
            .overlay(Circle().stroke(dotColor, lineWidth: jobStatus == .queued || jobStatus == .cancelled ? 1.5 : 0))
            .frame(width: 7, height: 7)
            .padding(2)
            .overlay(
                Circle()
                    .stroke(dotColor.opacity(jobStatus == .waitingForAnswer ? 0.6 : 0), lineWidth: 1.5)
            )
            .opacity(jobStatus == .running && isBreathingIn ? 0.45 : 1)
            .onAppear { startBreathingIfRunning() }
            .onChange(of: jobStatus) { _, _ in startBreathingIfRunning() }
    }

    private func startBreathingIfRunning() {
        guard jobStatus == .running, !isReduceMotionEnabled else {
            isBreathingIn = false
            return
        }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
            isBreathingIn = true
        }
    }
}

// MARK: - Expanded deck

private struct AgentEdgeShelfDeckView: View {
    @ObservedObject var jobsController: AgentJobsController
    @ObservedObject var presentation: AgentEdgeShelfPresentation
    let visibleJobs: [AgentJob]

    @FocusState private var focusedAnswerJobID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Background jobs")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
                Spacer()
                if let harnessErrorMessage = jobsController.harnessErrorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.warning)
                        .nativeTooltip(harnessErrorMessage)
                }
            }
            .padding(.horizontal, 4)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(visibleJobs) { job in
                        AgentJobCardView(
                            job: job,
                            jobsController: jobsController,
                            presentation: presentation,
                            focusedAnswerJobID: $focusedAnswerJobID
                        )
                    }
                }
            }
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(width: 320)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge + 4, style: .continuous)
                .fill(DS.Colors.background.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge + 4, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .padding(.trailing, 10)
        .onChange(of: focusedAnswerJobID) { _, newFocusedAnswerJobID in
            presentation.isAnswerFieldFocused = newFocusedAnswerJobID != nil
        }
        .onChange(of: presentation.isAnswerFieldFocused) { _, isAnswerFieldFocused in
            // The window manager clears this on outside clicks and collapse.
            if !isAnswerFieldFocused {
                focusedAnswerJobID = nil
            }
        }
    }
}

private struct AgentJobCardView: View {
    let job: AgentJob
    @ObservedObject var jobsController: AgentJobsController
    @ObservedObject var presentation: AgentEdgeShelfPresentation
    var focusedAnswerJobID: FocusState<String?>.Binding

    @State private var isCardHovered = false
    @State private var answerDraftText = ""

    private var isWorking: Bool {
        job.status == .queued || job.status == .running
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            if let activityDescription = job.currentActivityDescription, job.pendingQuestion == nil {
                Text(activityDescription)
                    .font(.system(size: 12))
                    .foregroundColor(job.status == .failed ? DS.Colors.destructiveText : DS.Colors.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let pendingQuestion = job.pendingQuestion {
                questionSection(pendingQuestion)
            }

            actionRow
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(isCardHovered ? DS.Colors.surface2 : DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .stroke(job.status == .waitingForAnswer ? DS.Colors.warning.opacity(0.5) : DS.Colors.borderSubtle, lineWidth: 1)
        )
        .animation(.easeOut(duration: DS.Animation.fast), value: isCardHovered)
        .onHover { isHovering in
            isCardHovered = isHovering
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: AgentJobStatusStyle.symbolName(for: job.status))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(AgentJobStatusStyle.color(for: job.status))

            Text(job.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(2)

            Spacer(minLength: 4)

            if isWorking {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 14, height: 14)
            }

            Text(job.status.displayName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(AgentJobStatusStyle.color(for: job.status))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(AgentJobStatusStyle.color(for: job.status).opacity(0.14)))
        }
    }

    @ViewBuilder
    private func questionSection(_ pendingQuestion: AgentJobPendingQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pendingQuestion.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if !pendingQuestion.options.isEmpty {
                // Options wrap into rows of whatever fits.
                AgentShelfFlowLayout(spacing: 6) {
                    ForEach(pendingQuestion.options, id: \.self) { optionText in
                        Button(optionText) {
                            submitAnswer(optionText, to: pendingQuestion)
                        }
                        .buttonStyle(AgentShelfCapsuleButtonStyle(isProminent: true))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(
                    "",
                    text: $answerDraftText,
                    prompt: Text("Type an answer…").foregroundColor(DS.Colors.textTertiary)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
                .focused(focusedAnswerJobID, equals: job.id)
                .onSubmit {
                    submitAnswer(answerDraftText, to: pendingQuestion)
                }
                // Esc gives the keyboard back without answering.
                .onExitCommand {
                    focusedAnswerJobID.wrappedValue = nil
                }
                .overlay(IBeamCursorView())

                Button {
                    submitAnswer(answerDraftText, to: pendingQuestion)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .dsIconButtonStyle(size: 22)
                .disabled(answerDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send answer")
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous).fill(DS.Colors.surface3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(focusedAnswerJobID.wrappedValue == job.id ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 1)
            )
        }
    }

    private var actionRow: some View {
        HStack(spacing: 6) {
            if job.status == .done {
                Button("Open output") {
                    jobsController.revealOutput(jobID: job.id)
                }
                .buttonStyle(AgentShelfCapsuleButtonStyle(isProminent: true))
            }

            Button("Details") {
                presentation.onOpenJobDetailRequested?(job.id)
            }
            .buttonStyle(AgentShelfCapsuleButtonStyle(isProminent: false))

            Spacer(minLength: 0)

            if job.status.isFinished {
                Button {
                    jobsController.removeJob(jobID: job.id)
                } label: {
                    Image(systemName: "trash")
                }
                .dsIconButtonStyle(size: 24, isDestructiveOnHover: true, tooltip: "Remove from list")
                .accessibilityLabel("Remove job")
            } else {
                Button {
                    jobsController.cancel(jobID: job.id)
                } label: {
                    Image(systemName: "stop.fill")
                }
                .dsIconButtonStyle(size: 24, isDestructiveOnHover: true, tooltip: "Cancel job")
                .accessibilityLabel("Cancel job")
            }
        }
    }

    private func submitAnswer(_ answerText: String, to pendingQuestion: AgentJobPendingQuestion) {
        let trimmedAnswerText = answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAnswerText.isEmpty else { return }
        jobsController.answer(jobID: job.id, questionID: pendingQuestion.questionID, text: trimmedAnswerText)
        answerDraftText = ""
        // Hands the keyboard back to the user's app.
        focusedAnswerJobID.wrappedValue = nil
    }
}

// MARK: - Controls

/// Small capsule button for shelf cards: pointer cursor, brightens on hover,
/// dips on press. Prominent ones use the accent colour.
struct AgentShelfCapsuleButtonStyle: ButtonStyle {
    let isProminent: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(isProminent ? DS.Colors.textOnAccent : DS.Colors.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(backgroundColor))
            .overlay(Capsule().stroke(isProminent ? Color.clear : (isHovered ? DS.Colors.borderStrong : DS.Colors.borderSubtle), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .pointerCursor()
            .onHover { isHovering in
                isHovered = isHovering
            }
    }

    private var backgroundColor: Color {
        if isProminent {
            return isHovered ? DS.Colors.accentHover : DS.Colors.accent
        }
        return isHovered ? DS.Colors.surface4 : DS.Colors.surface3
    }
}

/// Lays children out left to right, wrapping to a new row when full.
struct AgentShelfFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rowFrames = arrangeSubviews(maximumWidth: proposal.width ?? .infinity, subviews: subviews)
        let totalWidth = rowFrames.map(\.maxX).max() ?? 0
        let totalHeight = rowFrames.map(\.maxY).max() ?? 0
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let subviewFrames = arrangeSubviews(maximumWidth: bounds.width, subviews: subviews)
        for (subview, subviewFrame) in zip(subviews, subviewFrames) {
            subview.place(
                at: CGPoint(x: bounds.minX + subviewFrame.minX, y: bounds.minY + subviewFrame.minY),
                proposal: ProposedViewSize(subviewFrame.size)
            )
        }
    }

    private func arrangeSubviews(maximumWidth: CGFloat, subviews: Subviews) -> [CGRect] {
        var subviewFrames: [CGRect] = []
        var cursorX: CGFloat = 0
        var cursorY: CGFloat = 0
        var currentRowHeight: CGFloat = 0
        for subview in subviews {
            let subviewSize = subview.sizeThatFits(.unspecified)
            if cursorX > 0 && cursorX + subviewSize.width > maximumWidth {
                cursorX = 0
                cursorY += currentRowHeight + spacing
                currentRowHeight = 0
            }
            subviewFrames.append(CGRect(origin: CGPoint(x: cursorX, y: cursorY), size: subviewSize))
            cursorX += subviewSize.width + spacing
            currentRowHeight = max(currentRowHeight, subviewSize.height)
        }
        return subviewFrames
    }
}
