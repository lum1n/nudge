import Nudge
import SwiftUI

/// One item of a room's transcript: a message, an answer or a marker. Nudges and ended
/// approvals are in the activity (`ActivityView`).
struct TimelineRow: View {
    @Environment(\.tide) private var tide
    let item: TimelineItem
    let me: String?
    /// The assistant's display name, over each of its answers.
    let assistant: String
    /// How its robot looks, beside them.
    var look: RobotLook = .nudge
    /// How many tools the answer used, said over it in Tide.
    var tools = 0

    var body: some View {
        switch item {
        // Someone else's private message: the server sent it empty, so it is a line, not a bubble.
        case .user(_, let text, _, _, _, _, let privateTo?, let attachments) where text.isEmpty && attachments.isEmpty:
            PrivateLine(text: "\(privateTo.displayName) sent a private message")
        case .user(_, let text, let author, let sentAt, _, _, let privateTo, let attachments):
            let mine = author == nil || author?.id == me
            VStack(alignment: mine ? .trailing : .leading, spacing: tide == nil ? 2 : 6) {
                if privateTo != nil, tide == nil { OnlyYou() }
                if !attachments.isEmpty {
                    // The name goes over the files, the bubble under them without it.
                    if !mine, let author {
                        Text(author.displayName).font(.caption).foregroundStyle(.secondary)
                    }
                    MessageAttachments(attachments: attachments, mine: mine)
                }
                if !text.isEmpty || attachments.isEmpty {
                    MessageBubble(text: text, mine: mine, author: mine || !attachments.isEmpty ? nil : author?.displayName, sentAt: sentAt, secret: privateTo != nil)
                }
                if privateTo != nil, tide != nil { OnlyYou() }
            }
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        case .nudge, .approval:
            EmptyView()
        case .answer(_, let status, _, _, _, _, let privateTo?) where privateTo.id != me:
            PrivateLine(
                text: status == .running
                    ? "Answering \(privateTo.displayName) privately…" : "Answered \(privateTo.displayName) privately")
        case .answer(_, let status, let error, let parts, let startedAt, let promptedBy, let privateTo):
            // Straight on the page, under the assistant's name; what people wrote has a tint. One no
            // one asked for just now says which nudge or watch prompted it.
            VStack(alignment: .leading, spacing: 8) {
                if tide == nil {
                    AnswerHeader(name: assistant, startedAt: startedAt, promptedBy: promptedBy, appearance: look)
                    if privateTo != nil { OnlyYou() }
                } else {
                    // The only one who writes straight on the page needs no name.
                    if let promptedBy { PromptedLabel(promptedBy: promptedBy) }
                    if tools > 0 { ToolsUsed(count: tools) }
                }
                AnswerView(status: status, error: error, parts: parts)
                CopyButton(text: parts.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n\n"))
                if privateTo != nil, tide != nil { OnlyYou() }
            }
            .padding(.trailing, tide == nil ? 0 : 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: assistant))
        case .marker(_, let kind):
            Text(kind == .compacted ? "Earlier messages summarized" : "Conversation started over")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.fill.quaternary, in: .capsule)
                .frame(maxWidth: .infinity)
        }
    }
}

func date(_ milliseconds: Double) -> Date {
    Date(timeIntervalSince1970: milliseconds / 1000)
}

extension PromptedBy {
    var label: String {
        switch self {
        case .nudge: "Nudge"
        case .watch: "Watch"
        }
    }

    var symbol: String {
        switch self {
        case .nudge: "bell.fill"
        case .watch: "eye.fill"
        }
    }

    var color: Color {
        switch self {
        case .nudge: .orange
        case .watch: .indigo
        }
    }
}

/// Whose answer it is, its robot at rest, when it started, and the nudge or watch that prompted it.
struct AnswerHeader: View {
    let name: String
    let startedAt: Double?
    var promptedBy: PromptedBy? = nil
    var appearance: RobotLook = .nudge

    var body: some View {
        HStack(spacing: 6) {
            Portrait(appearance: appearance, size: 20)
            Text(name).font(.subheadline.weight(.semibold))
            if let promptedBy { PromptedLabel(promptedBy: promptedBy) }
            if let startedAt {
                Text(date(startedAt), format: .dateTime.hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What prompted an answer no one asked for just now.
private struct PromptedLabel: View {
    let promptedBy: PromptedBy

    var body: some View {
        Label(promptedBy.label, systemImage: promptedBy.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(promptedBy.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(promptedBy.color.opacity(0.15), in: .capsule)
    }
}

/// That an answer was looked up or worked out with tools; tapping it shows them.
private struct ToolsUsed: View {
    @Environment(\.openActivity) private var openActivity
    let count: Int

    var body: some View {
        Button { openActivity?() } label: {
            Label {
                count == 1 ? Text("Used 1 tool") : Text("Used \(count) tools")
            } icon: {
                Image(systemName: "wrench.and.screwdriver")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(openActivity == nil)
    }
}

/// The time, in the middle of the conversation after a pause, with the day where a new one starts.
struct TimeBreak: View {
    let at: Double
    let day: Bool

    var body: some View {
        let time = date(at).formatted(.dateTime.hour().minute())
        Text(verbatim: day ? "\(dayLabel(at)) \(time)" : time)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
    }
}

/// "Today", "Yesterday" or the date.
private func dayLabel(_ at: Double) -> String {
    let day = date(at)
    let calendar = Calendar.current
    if calendar.isDateInToday(day) { return String(localized: "Today") }
    if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
    let thisYear = calendar.isDate(day, equalTo: .now, toGranularity: .year)
    let format = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
    return day.formatted(thisYear ? format : format.year())
}

/// Where a new day starts in the transcript, in the layout with a sidebar.
struct DayDivider: View {
    let at: Double

    var body: some View {
        HStack(spacing: 10) {
            line
            Text(dayLabel(at)).font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
            line
        }
        .padding(.vertical, 4)
    }

    private var line: some View { Rectangle().fill(.separator).frame(height: 1) }
}

/// Something private to someone else happened here; the server didn't say what.
struct PrivateLine: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "lock.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }
}

/// Marks what is the reader's alone, so they know the others don't see it.
struct OnlyYou: View {
    @Environment(\.tide) private var tide

    var body: some View {
        if tide == nil {
            Label("Only you", systemImage: "lock.fill").font(.caption2).foregroundStyle(.purple)
        } else {
            Label("Only you see this", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// What someone wrote, on a plain tint: the reader's own in the app's colour. Glass is kept for
/// what can be pressed.
struct MessageBubble: View {
    @Environment(\.tide) private var tide
    @Environment(\.colorSchemeContrast) private var contrast
    let text: String
    let mine: Bool
    /// Someone else's name, shown above their message.
    let author: String?
    /// When it was sent, in ms since the epoch, shown under it.
    var sentAt: Double? = nil
    /// Only the reader sees it: an outline in Tide.
    var secret = false

    private var ground: AnyShapeStyle {
        guard let tide else {
            return mine ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.fill.tertiary)
        }
        if secret, !tide.dark { return AnyShapeStyle(.clear) }
        return AnyShapeStyle(mine ? tide.bubble : tide.fill)
    }

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: tide == nil ? 20 : 21, style: .continuous)
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            if let author {
                Text(author)
                    .font(tide == nil ? .caption : .footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, tide == nil ? 0 : 15)
            }
            InkText(text)
                .padding(.horizontal, tide == nil ? 14 : 15)
                .padding(.vertical, 9)
                .background(ground, in: outline)
                .overlay {
                    if contrast == .increased {
                        outline.strokeBorder(.secondary)
                    } else if secret, let tide {
                        outline.strokeBorder(tide.faint, lineWidth: 1.5)
                    }
                }
            HStack(spacing: 0) {
                CopyButton(text: text)
                if let sentAt, tide == nil {
                    Text(date(sentAt), format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, tide == nil ? 40 : 56)
    }
}

/// The assistant's answer as it streams: its text in the transcript; what it thought and the
/// tools it used in the activity.
struct AnswerView: View {
    let status: AnswerStatus
    let error: String?
    let parts: [Part]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let text):
                    InkText(markdown(text))
                case .reasoning(let text):
                    DisclosureGroup("Thinking") {
                        InkText(text).font(.callout).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.fill.quaternary, in: .rect(cornerRadius: 14))
                case .tool(let tool) where tool.needsLogin:
                    // The browser stopped for a login only a person can type.
                    LoginButton()
                case .tool(let tool) where tool.card != nil:
                    // A card a tool showed in the chat (ADR 27).
                    CardView(tool: tool, card: tool.card!)
                case .tool(let tool):
                    ToolView(tool: tool)
                }
            }
            switch status {
            case .running where parts.isEmpty:
                WorkingButton()
            case .stopped:
                Label("Stopped", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
            case .failed:
                Label(error ?? "Couldn't answer", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red)
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Inline markdown (bold, code, links), with the text's own line breaks.
    private func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

extension EnvironmentValues {
    /// Opens the room's browser, to log in where it asks.
    @Entry var openBrowser: (() -> Void)?
}

extension EnvironmentValues {
    /// Opens the room's activity: the tool calls, nudges and approvals behind the transcript.
    @Entry var openActivity: (() -> Void)?
}

/// An answer at work with nothing to say yet; tapping it shows what it is doing.
struct WorkingButton: View {
    @Environment(\.openActivity) private var openActivity

    var body: some View {
        Button { openActivity?() } label: {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Working…")
            }
        }
        .buttonStyle(.plain)
        .font(.callout)
        .foregroundStyle(.secondary)
        .disabled(openActivity == nil)
    }
}

struct LoginButton: View {
    @Environment(\.openBrowser) private var openBrowser

    var body: some View {
        Button("Open the room's browser to log in", systemImage: "globe") { openBrowser?() }
            .buttonStyle(.glassProminent)
            .disabled(openBrowser == nil)
    }
}

struct ToolView: View {
    let tool: ToolPart
    @State private var open = false

    private var progress: String? {
        tool.output?.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }.map { String($0.prefix(100)) }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 6) {
                if tool.argsJson != "{}" {
                    InkText(tool.argsJson).font(.caption.monospaced())
                }
                if let output = tool.result ?? tool.output {
                    InkText(output + (tool.truncated == true ? " …" : ""))
                        .font(.caption.monospaced())
                        .foregroundStyle(tool.isError == true ? .red : .secondary)
                        .lineLimit(30)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 6) {
                switch tool.status {
                case .pending, .running: ProgressView().controlSize(.mini)
                case .done:
                    Image(systemName: tool.isError == true ? "xmark.circle" : "checkmark.circle")
                        .foregroundStyle(tool.isError == true ? .red : .green)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.name).font(.callout.monospaced())
                    // What a running tool is doing: its last printed line, like `Clicking "Search"…`.
                    if tool.status != .done, !open, let line = progress {
                        Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.fill.quaternary, in: .rect(cornerRadius: 14))
    }
}

/// An action the assistant wants to take, waiting for a member to approve it.
struct ApprovalCard: View {
    let summary: String
    let status: ApprovalStatus
    let decidedBy: String?
    /// Approved by a standing rule, `decidedBy` being its owner, rather than by someone answering.
    var auto = false
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(status == .pending ? "Needs approval" : "Approval", systemImage: "hand.raised.fill")
                .font(.caption.bold())
                .foregroundStyle(.orange)
            InkText(summary)
            if status == .pending {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Approve", systemImage: "checkmark") { decide(true) }
                            .buttonStyle(.glassProminent)
                        Button("Deny", systemImage: "xmark", role: .destructive) { decide(false) }
                            .buttonStyle(.glass)
                    }
                }
            } else {
                Text(outcome).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(status == .pending ? 0.2 : 0.1), in: .rect(cornerRadius: 22))
    }

    private var outcome: String {
        if auto, status != .pending, status != .denied {
            let approved = decidedBy.map { String(localized: "Approved automatically (\($0)'s rule)") }
                ?? String(localized: "Approved automatically by a standing rule")
            switch status {
            case .done: return String(localized: "\(approved), done")
            case .failed: return String(localized: "\(approved), but it failed")
            default: return approved
            }
        }
        let by = decidedBy.map { " by \($0)" } ?? ""
        switch status {
        case .pending: return ""
        case .approved: return "Approved\(by)"
        case .denied: return "Denied\(by)"
        case .done: return "Approved\(by), done"
        case .failed: return "Approved\(by), but it failed"
        }
    }
}
