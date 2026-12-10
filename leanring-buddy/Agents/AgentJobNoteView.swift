//
//  AgentJobNoteView.swift
//  leanring-buddy
//
//  The "ink note" for one background job: a normal-level window styled as a
//  sheet of ruled paper with ink-blue writing. It shows the task, the plan
//  with tick boxes, the agent's report.md, the files in output/, the full
//  timeline (commentary, tool steps, plan updates, questions and answers),
//  and a field for sending the job more instructions. Opened from a shelf
//  card's Details button; one window per job, reused if already open.
//

import AppKit
import SwiftUI

// MARK: - Window management

@MainActor
final class AgentJobNoteWindowManager: NSObject, NSWindowDelegate {
    private let jobsController: AgentJobsController
    private var noteWindowsByJobID: [String: NSWindow] = [:]

    init(jobsController: AgentJobsController) {
        self.jobsController = jobsController
    }

    func showNote(forJobID jobID: String) {
        guard let job = jobsController.job(withID: jobID) else { return }

        let noteWindow = noteWindowsByJobID[jobID] ?? makeNoteWindow(for: job)
        noteWindowsByJobID[jobID] = noteWindow

        // Deskbuddy is a menu bar app; a regular window has to activate it to
        // come to the front and take typing.
        NSApp.activate()
        noteWindow.makeKeyAndOrderFront(nil)
    }

    private func makeNoteWindow(for job: AgentJob) -> NSWindow {
        let noteWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        noteWindow.title = job.title
        noteWindow.titlebarAppearsTransparent = true
        noteWindow.titleVisibility = .hidden
        noteWindow.isMovableByWindowBackground = true
        noteWindow.isReleasedWhenClosed = false
        noteWindow.minSize = NSSize(width: 420, height: 420)
        noteWindow.level = .normal
        noteWindow.backgroundColor = NSColor(AgentInkNotePalette.paper)
        noteWindow.delegate = self
        noteWindow.contentView = NSHostingView(rootView: AgentJobNoteView(jobID: job.id, jobsController: jobsController))
        noteWindow.center()
        return noteWindow
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }
        noteWindowsByJobID = noteWindowsByJobID.filter { $0.value !== closingWindow }
    }
}

// MARK: - Palette

/// Paper and ink colours of the note. Our own look: warm off-white paper,
/// faint blue rules, a soft red margin line and dark blue ink.
enum AgentInkNotePalette {
    static let paper = Color(hex: "#FBF7EC")
    static let rule = Color(hex: "#C9D7EA").opacity(0.55)
    static let margin = Color(hex: "#E9A3A3").opacity(0.7)
    static let ink = Color(hex: "#1F2E4D")
    static let fadedInk = Color(hex: "#1F2E4D").opacity(0.55)
    static let accentInk = Color(hex: "#2B5FB8")
    static let tick = Color(hex: "#2E8B57")
    static let warningInk = Color(hex: "#B5452F")

    static let rowHeight: CGFloat = 26
    static let marginInset: CGFloat = 54

    static func handwriting(size: CGFloat) -> Font {
        .custom("Noteworthy", size: size)
    }
}

// MARK: - Note view

struct AgentJobNoteView: View {
    let jobID: String
    @ObservedObject var jobsController: AgentJobsController

    @State private var reportMarkdown: String?
    @State private var steerDraftText = ""

    private var job: AgentJob? {
        jobsController.job(withID: jobID)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            AgentInkNotePaperBackground()

            if let job {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 22) {
                        header(for: job)
                        section(title: "Task") {
                            Text(job.prompt)
                                .font(.system(size: 13, design: .serif))
                                .foregroundColor(AgentInkNotePalette.ink)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !job.plan.isEmpty {
                            section(title: "Plan") { planList(for: job) }
                        }
                        if let reportMarkdown, !reportMarkdown.isEmpty {
                            section(title: "Report") { AgentInkNoteMarkdownView(markdown: reportMarkdown) }
                        }
                        if !job.outputFileNames.isEmpty {
                            section(title: "Files") { outputFileList(for: job) }
                        }
                        section(title: "Timeline") { timelineList(for: job) }
                    }
                    .padding(.leading, AgentInkNotePalette.marginInset + 14)
                    .padding(.trailing, 28)
                    .padding(.top, 44)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

            } else {
                Text("This job was removed.")
                    .font(AgentInkNotePalette.handwriting(size: 18))
                    .foregroundColor(AgentInkNotePalette.fadedInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if job != nil {
                steerComposer
            }
        }
        .frame(minWidth: 420, minHeight: 420)
        .task(id: job?.lastEventSeq) {
            reloadReport()
        }
        .onChange(of: job?.status) { _, _ in
            reloadReport()
        }
    }

    private func reloadReport() {
        reportMarkdown = jobsController.reportMarkdown(jobID: jobID)
    }

    // MARK: Header

    private func header(for job: AgentJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(job.title)
                    .font(AgentInkNotePalette.handwriting(size: 26))
                    .foregroundColor(AgentInkNotePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                statusStamp(for: job)
            }

            HStack(spacing: 10) {
                Text(job.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11))
                    .foregroundColor(AgentInkNotePalette.fadedInk)
                if let inputTokenCount = job.inputTokenCount, let outputTokenCount = job.outputTokenCount {
                    Text("\(inputTokenCount + outputTokenCount) tokens")
                        .font(.system(size: 11))
                        .foregroundColor(AgentInkNotePalette.fadedInk)
                }
                Spacer()
                Button("Open folder") {
                    jobsController.revealOutput(jobID: job.id)
                }
                .buttonStyle(AgentInkNoteButtonStyle())
                if !job.status.isFinished {
                    Button("Cancel") {
                        jobsController.cancel(jobID: job.id)
                    }
                    .buttonStyle(AgentInkNoteButtonStyle(isWarning: true))
                }
            }

            if let errorMessage = job.errorMessage, job.status == .failed {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(AgentInkNotePalette.warningInk)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A slightly rotated rubber-stamp label for the status.
    private func statusStamp(for job: AgentJob) -> some View {
        let stampColor: Color = {
            switch job.status {
            case .done: return AgentInkNotePalette.tick
            case .failed: return AgentInkNotePalette.warningInk
            case .waitingForAnswer: return Color(hex: "#C17F12")
            case .queued, .running, .cancelled: return AgentInkNotePalette.accentInk
            }
        }()
        return Text(job.status.displayName.uppercased())
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .kerning(1.2)
            .foregroundColor(stampColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(stampColor, lineWidth: 1.5))
            .rotationEffect(.degrees(-4))
    }

    // MARK: Sections

    private func section<SectionContent: View>(title: String, @ViewBuilder content: () -> SectionContent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(AgentInkNotePalette.handwriting(size: 17))
                .foregroundColor(AgentInkNotePalette.accentInk)
            content()
        }
    }

    private func planList(for job: AgentJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(job.plan.enumerated()), id: \.offset) { _, planStep in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: planStep.isCompleted ? "checkmark.square" : (planStep.isInProgress ? "arrow.right.square" : "square"))
                        .font(.system(size: 13))
                        .foregroundColor(planStep.isCompleted ? AgentInkNotePalette.tick : AgentInkNotePalette.ink)
                    Text(planStep.title)
                        .font(AgentInkNotePalette.handwriting(size: 15))
                        .foregroundColor(planStep.isCompleted ? AgentInkNotePalette.fadedInk : AgentInkNotePalette.ink)
                        .strikethrough(planStep.isCompleted, color: AgentInkNotePalette.fadedInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func outputFileList(for job: AgentJob) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(job.outputFileNames, id: \.self) { outputFileName in
                AgentInkNoteFileRow(fileName: outputFileName) {
                    jobsController.openOutputFile(jobID: job.id, fileName: outputFileName)
                }
            }
        }
    }

    private func timelineList(for job: AgentJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if job.timeline.isEmpty {
                Text(job.status.isFinished ? "Nothing was recorded." : "Getting started…")
                    .font(AgentInkNotePalette.handwriting(size: 14))
                    .foregroundColor(AgentInkNotePalette.fadedInk)
            }
            ForEach(Array(job.timeline.enumerated()), id: \.offset) { _, timelineEntry in
                AgentInkNoteTimelineRow(timelineEntry: timelineEntry)
            }
        }
    }

    // MARK: Steer composer

    private var steerComposer: some View {
        let isJobFinished = job?.status.isFinished ?? true
        let hasDraftText = !steerDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 8) {
            TextField(
                "",
                text: $steerDraftText,
                prompt: Text(isJobFinished ? "Ask for a follow-up…" : "Add instructions for the agent…")
                    .foregroundColor(AgentInkNotePalette.fadedInk)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(AgentInkNotePalette.ink)
            .onSubmit(sendSteerDraft)

            Button("Send", action: sendSteerDraft)
                .buttonStyle(AgentInkNoteButtonStyle())
                .disabled(!hasDraftText)
                .opacity(hasDraftText ? 1 : 0.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AgentInkNotePalette.paper.opacity(0.97))
        .overlay(alignment: .top) {
            Rectangle().fill(AgentInkNotePalette.rule).frame(height: 1)
        }
    }

    private func sendSteerDraft() {
        let trimmedSteerText = steerDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSteerText.isEmpty else { return }
        jobsController.steer(jobID: jobID, text: trimmedSteerText)
        steerDraftText = ""
    }
}

// MARK: - Pieces

/// Ruled paper with a red margin line.
private struct AgentInkNotePaperBackground: View {
    var body: some View {
        Canvas { graphicsContext, canvasSize in
            graphicsContext.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(AgentInkNotePalette.paper))

            var ruledLinesPath = Path()
            var ruleY: CGFloat = 70
            while ruleY < canvasSize.height {
                ruledLinesPath.move(to: CGPoint(x: 0, y: ruleY))
                ruledLinesPath.addLine(to: CGPoint(x: canvasSize.width, y: ruleY))
                ruleY += AgentInkNotePalette.rowHeight
            }
            graphicsContext.stroke(ruledLinesPath, with: .color(AgentInkNotePalette.rule), lineWidth: 1)

            var marginLinePath = Path()
            marginLinePath.move(to: CGPoint(x: AgentInkNotePalette.marginInset, y: 0))
            marginLinePath.addLine(to: CGPoint(x: AgentInkNotePalette.marginInset, y: canvasSize.height))
            graphicsContext.stroke(marginLinePath, with: .color(AgentInkNotePalette.margin), lineWidth: 1.2)
        }
        .ignoresSafeArea()
    }
}

private struct AgentInkNoteTimelineRow: View {
    let timelineEntry: AgentJobTimelineEntry

    private var symbolName: String {
        switch timelineEntry.kind {
        case .commentary: return "text.bubble"
        case .thinking: return "brain"
        case .toolStarted: return "hammer"
        case .toolFinished: return "checkmark"
        case .planUpdated: return "list.bullet"
        case .compacted: return "archivebox"
        case .question: return "questionmark.circle"
        case .answer: return "arrowshape.turn.up.left"
        case .turnEnded: return "flag.checkered"
        case .userMessage: return "person"
        }
    }

    private var textColor: Color {
        switch timelineEntry.kind {
        case .thinking, .toolFinished, .compacted: return AgentInkNotePalette.fadedInk
        case .question: return Color(hex: "#C17F12")
        case .userMessage, .answer: return AgentInkNotePalette.accentInk
        default: return AgentInkNotePalette.ink
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(timelineEntry.date.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(AgentInkNotePalette.fadedInk)
                .frame(width: 58, alignment: .leading)
            Image(systemName: symbolName)
                .font(.system(size: 11))
                .foregroundColor(textColor)
                .frame(width: 14)
            Text(timelineEntry.text)
                .font(timelineEntry.kind == .commentary ? AgentInkNotePalette.handwriting(size: 14) : .system(size: 12))
                .italic(timelineEntry.kind == .thinking)
                .foregroundColor(textColor)
                .lineLimit(timelineEntry.kind == .thinking ? 4 : nil)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AgentInkNoteFileRow: View {
    let fileName: String
    let openFile: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: openFile) {
            HStack(spacing: 8) {
                Image(systemName: "doc")
                    .font(.system(size: 12))
                Text(fileName)
                    .font(.system(size: 13))
                    .underline(isHovered)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundColor(isHovered ? AgentInkNotePalette.accentInk : AgentInkNotePalette.ink)
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 5).fill(AgentInkNotePalette.accentInk.opacity(isHovered ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering in
            isHovered = isHovering
        }
        .accessibilityLabel("Open \(fileName)")
    }
}

/// Renders report.md line by line: headings, bullets, and inline markdown
/// (bold, italics, code, links) for everything else.
private struct AgentInkNoteMarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, markdownLine in
                lineView(for: markdownLine)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func lineView(for markdownLine: String) -> some View {
        let trimmedLine = markdownLine.trimmingCharacters(in: .whitespaces)
        if trimmedLine.isEmpty {
            Spacer().frame(height: 4)
        } else if trimmedLine.hasPrefix("#") {
            let headingText = trimmedLine.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            Text(headingText)
                .font(AgentInkNotePalette.handwriting(size: 16).weight(.bold))
                .foregroundColor(AgentInkNotePalette.ink)
        } else if trimmedLine.hasPrefix("- ") || trimmedLine.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundColor(AgentInkNotePalette.accentInk)
                inlineMarkdownText(String(trimmedLine.dropFirst(2)))
            }
        } else {
            inlineMarkdownText(trimmedLine)
        }
    }

    private func inlineMarkdownText(_ lineText: String) -> some View {
        let attributedLine = (try? AttributedString(
            markdown: lineText,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(lineText)
        return Text(attributedLine)
            .font(.system(size: 13, design: .serif))
            .foregroundColor(AgentInkNotePalette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Outlined ink button: pointer cursor, tinted fill on hover, dips on press.
private struct AgentInkNoteButtonStyle: ButtonStyle {
    var isWarning = false
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let buttonInk = isWarning ? AgentInkNotePalette.warningInk : AgentInkNotePalette.accentInk
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(buttonInk)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(buttonInk.opacity(isHovered ? 0.12 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(buttonInk.opacity(0.7), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .pointerCursor()
            .onHover { isHovering in
                isHovered = isHovering
            }
    }
}
