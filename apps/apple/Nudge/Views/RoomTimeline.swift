import Nudge
import SwiftUI

/// A room's timeline as it streams, with this device's messages on their way, in both layouts.
/// `blank` shows in a room with nothing said in it yet.
struct RoomTimeline<Blank: View>: View {
    @Environment(\.tide) private var tide
    let room: RoomModel
    let me: String?
    /// The assistant's display name, over its answers.
    let assistant: String
    /// How its robot looks.
    let look: RobotLook
    /// Over the conversation, where no bar says which room it is.
    var title: RoomTitle?
    @ViewBuilder let blank: Blank

    private var state: RoomState? { room.state }
    private static var bottom: String { "bottom" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: the view's window is at most 100 items, plus the pages loaded on
                // demand, and on iOS a LazyVStack pinned to the bottom re-estimates its rows'
                // heights against the anchor until the app hangs.
                VStack(alignment: .leading, spacing: 18) {
                    title
                    if let state, state.canLoadEarlier || state.loadingEarlier {
                        Button {
                            Task { await room.observed?.loadEarlier() }
                        } label: {
                            if state.loadingEarlier { ProgressView().controlSize(.small) } else { Text("Load earlier") }
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                    }
                    if let error = state?.earlierError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    // Tool calls, nudges and ended approvals are in the activity.
                    let transcript = room.transcript
                    let days = transcript.dayStarts()
                    // Tide says the time after a pause, rather than at each message.
                    let breaks = tide == nil ? [:] : transcript.timeBreaks()
                    let tools = tide == nil ? [:] : (state?.timeline ?? []).toolsUsed
                    ForEach(transcript, id: \.id) { item in
                        if tide != nil {
                            if let time = breaks[item.id] { TimeBreak(at: time, day: days[item.id] != nil) }
                        } else if let day = days[item.id] {
                            DayDivider(at: day)
                        }
                        TimelineRow(item: item, me: me, assistant: assistant, look: look, tools: tools[item.id] ?? 0)
                    }
                    ForEach(room.queued, id: \.id) { message in
                        QueuedRow(message: message, mine: message.author == nil || message.author?.id == me)
                    }
                    ForEach(state?.pending ?? [], id: \.requestId) { pending in
                        PendingRow(
                            message: pending, behindWork: room.running,
                            retry: { room.resend(pending.requestId) }, dismiss: { room.dismiss(pending.requestId) })
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(.horizontal, tide == nil ? 16 : 20)
                .padding(.vertical, 16)
                .lineSpacing(tide == nil ? 0 : 3)
                .textSelection(.enabled)
            }
            .defaultScrollAnchor(.bottom)
            // A short conversation starts under its title.
            .defaultScrollAnchor(title == nil ? .bottom : .top, for: .alignment)
            .scrollEdgeEffectHidden(tide != nil, for: .all)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: scrollKey) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            .overlay {
                if state == nil || (state?.room == nil && state?.status == .syncing) {
                    ProgressView()
                } else if room.empty {
                    blank
                }
            }
        }
    }

    /// What changes when the bottom of the timeline does: follow it.
    private var scrollKey: [String] {
        guard let state else { return [] }
        let transcript = room.transcript
        return [
            transcript.last.map(answerLength) ?? "", "\(transcript.count)",
            "\(state.pending.count)/\(state.queue.count)",
        ]
    }

    private func answerLength(_ item: TimelineItem) -> String {
        guard case .answer(let id, _, _, let parts, _, _, _) = item else { return item.id }
        return "\(id):\(parts.count):\(parts.last.map(partLength) ?? 0)"
    }

    private func partLength(_ part: Part) -> Int {
        switch part {
        case .text(let text), .reasoning(let text): text.count
        case .tool(let tool): (tool.output?.count ?? 0) + (tool.result?.count ?? 0)
        }
    }
}

/// The room's name as the start of its conversation; it opens the page about the room.
struct RoomTitle: View {
    let text: String
    let below: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.largeTitle.bold()).lineLimit(2)
                if !below.isEmpty {
                    Text(below).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint(Text("About this room"))
    }
}

/// A room that is gone, instead of its timeline.
struct RoomGone: View {
    let reason: GoneReason?

    var body: some View {
        ContentUnavailableView(
            reason == .removed ? "You left this room" : "No such room", systemImage: "questionmark.bubble")
    }
}

/// A message the server has, waiting for the answer going on.
struct QueuedRow: View {
    let message: QueuedMessage
    let mine: Bool

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            MessageBubble(
                text: message.text.isEmpty && !message.attachments.isEmpty ? attachmentsLine(message.attachments) : message.text,
                mine: mine, author: mine ? nil : message.author?.displayName)
                .opacity(0.6)
            WaitingLabel(next: message.mode == .steer)
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

/// Where a message stands that came while the assistant was at work.
struct WaitingLabel: View {
    /// Read during the work, at its next step, rather than after it.
    let next: Bool

    var body: some View {
        Label(next ? "Read at the next step" : "Waiting until this is done", systemImage: "clock")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

struct PendingRow: View {
    let message: PendingMessage
    /// The assistant is at work: the message waits for that once it is through.
    var behindWork = false
    let retry: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageBubble(
                text: message.text.isEmpty && !message.attachments.isEmpty ? attachmentsLine(message.attachments) : message.text,
                mine: true, author: nil
            ).opacity(0.6)
            switch message.state {
            case .sending where behindWork:
                WaitingLabel(next: message.whenBusy == .steer)
            case .sending:
                Label("Sending", systemImage: "arrow.up.circle").font(.caption).foregroundStyle(.secondary)
            case .waiting:
                Label("Waiting for the connection", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            case .failed(let error):
                VStack(alignment: .trailing, spacing: 6) {
                    Label("Not sent: \(error)", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Retry", systemImage: "arrow.clockwise", action: retry)
                                .buttonStyle(.glassProminent)
                            Button("Dismiss", role: .destructive, action: dismiss)
                                .buttonStyle(.glass)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
