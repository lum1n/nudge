// What one window keeps of a room: its view while it is on screen, and the message being written
// in it, which stays when the player goes to another room, or the iPhone Duo opens or closes.
import Foundation
import Nudge
import Observation
import SwiftUI

@MainActor @Observable
final class RoomModel: Identifiable {
    let ref: RoomRef
    let client: NudgeClient
    /// The room's view while it is open; nil for a room only its draft is kept of.
    private(set) var observed: ObservedRoom?
    /// The files picked for the next message, uploaded as they are picked.
    let attachments: AttachmentDrafts
    var draft = ""
    /// Whether the next message is private, in a room with someone to keep it from.
    var secret = false
    /// The composer's dictation, here so the robot listens along.
    let dictation = Dictation()
    /// Whether the draft shows a dictation: typing takes over from it.
    private(set) var dictating = false
    /// The draft when dictation started, and the draft it wrote last.
    @ObservationIgnored private var before = ""
    @ObservationIgnored private var written = ""
    /// How the last turn ended, shown for a moment while nothing else goes on.
    var afterglow: Mood?
    /// The time, again every minute: enough to notice the room going quiet.
    var now = Date.now
    /// The approvals put off, to write first; the line above the composer brings them back.
    var putOff: Set<String> = []
    var problem: String?

    nonisolated var id: RoomRef { ref }
    var roomId: String { ref.room }

    /// `observed` is for previews; `open` follows the real room.
    init(ref: RoomRef, client: NudgeClient, observed: ObservedRoom? = nil) {
        self.ref = ref
        self.client = client
        self.observed = observed
        attachments = AttachmentDrafts(client: client, room: ref.room)
    }

    /// Follows the room. Only rooms on screen are: the server holds back the pushes of a room that
    /// is followed.
    func open() {
        if observed == nil { observed = client.observeRoomState(roomId) }
    }

    /// Lets go of the room's view; the draft stays.
    func close() {
        observed?.close()
        observed = nil
        afterglow = nil
        stopDictating()
    }

    // MARK: What it shows

    var state: RoomState? { observed?.value }
    var transcript: [TimelineItem] { state?.timeline.transcript ?? [] }
    var running: Bool { state?.live?.running == true }
    var approvals: [Approval] { state?.approvals.filter { $0.status == .pending } ?? [] }

    /// Others' queued messages and this device's that went through, waiting for the answer.
    var queued: [QueuedMessage] {
        let pending = Set(state?.pending.map(\.requestId) ?? [])
        return (state?.queue ?? []).filter { !$0.nudge && !pending.contains($0.requestId ?? "") }
    }

    /// Nothing said in the room yet, nor on its way.
    var empty: Bool { transcript.isEmpty && queued.isEmpty && (state?.pending.isEmpty ?? true) }

    /// The robot's mood, with a moment of joy or gloom when a turn ends while watching.
    var mood: Mood {
        let mood = RoomMood.of(
            timeline: state?.timeline ?? [], live: state?.live, approvals: state?.approvals ?? [],
            now: now.timeIntervalSince1970 * 1000, listening: dictation.phase == .listening)
        if let afterglow, mood == .idle { return afterglow }
        return mood
    }

    var moodLabel: String { RoomMood.label(mood, timeline: state?.timeline ?? [], live: state?.live) }

    /// The microphone's loudness while dictating, for the robot to follow.
    var level: (@MainActor () -> Double)? {
        guard dictation.phase == .listening else { return nil }
        return { [dictation] in Double(dictation.level) }
    }

    /// Whose location the assistant knows here, for everyone in the room to see; empty for none.
    func locationNote(me: String?) -> String {
        let names = (state?.sharingLocation ?? []).map { $0.id == me ? "you" : $0.displayName }
        guard !names.isEmpty else { return "" }
        let verb = names == ["you"] || names.count > 1 ? "are" : "is"
        return "📍 Knows where \(names.joined(separator: " and ")) \(verb)"
    }

    // MARK: Writing

    /// Only in a shared room is there anyone to keep a message from.
    var canBePrivate: Bool { state?.room.map { $0.kind != .personal } ?? false }
    var hasContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.drafts.isEmpty
    }
    /// No text and no file ready, or a file still uploading.
    var nothingToSend: Bool {
        (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.ready.isEmpty)
            || attachments.uploading
    }

    func send() {
        stopDictating()
        guard !nothingToSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments.take()
        let isPrivate = secret && canBePrivate
        draft = ""
        // A refused message stays in `pending`, marked failed, with Retry and Dismiss.
        Task { _ = try? await client.send(room: roomId, text: text, whenBusy: nil, private: isPrivate, attachments: files) }
    }

    func stop() { attempt { [client, roomId] in try await client.abort(room: roomId) } }

    func resend(_ requestId: String) {
        attempt { [client, roomId] in _ = try await client.resend(room: roomId, requestId: requestId) }
    }

    func dismiss(_ requestId: String) { client.dismiss(room: roomId, requestId: requestId) }

    func decide(_ approval: Approval, _ approve: Bool, _ inputs: [String: String]?, always: Bool) async throws {
        _ = try await client.decide(room: roomId, approvalId: approval.id, approve: approve, inputs: inputs, always: always)
    }

    private func attempt(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() } catch { problem = explain(error) }
        }
    }

    // MARK: Dictating into the draft

    /// Throws what stopped it from starting.
    func dictate(_ speech: Speech) async throws {
        before = draft
        written = draft
        dictating = true
        do {
            try await dictation.start(speech)
        } catch {
            dictating = false
            throw error
        }
    }

    /// Puts what was heard after what was typed before the dictation.
    func heard(_ text: String) {
        guard dictating else { return }
        let all = [before.trimmingCharacters(in: .whitespacesAndNewlines), text]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        written = all
        draft = all
    }

    /// The last words are in, which may come with the end of it.
    func finishedDictating() {
        heard(dictation.text)
        dictating = false
    }

    /// Typed into, or sent: the dictation stops, and what it heard stays.
    func drafted(_ text: String) {
        if dictating, text != written { stopDictating() }
    }

    private func stopDictating() {
        dictating = false
        dictation.cancel()
    }
}

/// What a room on screen needs, in both layouts: its moods followed, its cards, files and private
/// values within reach of the messages, and a word when something went wrong.
struct RoomUpkeep: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    let room: RoomModel

    func body(content: Content) -> some View {
        content
            .environment(\.openActivity, { window.activity = true })
            .environment(\.openBrowser, { window.browser = true })
            .environment(\.pressCard, { [client = room.client, id = room.roomId] callId, card, button, values in
                try await client.press(room: id, callId: callId, card: card, button: button, values: values)
            })
            .environment(\.attachmentSource, AttachmentSource(client: room.client, room: room.roomId))
            .environment(\.privateValues, model.session(for: room.ref.account)?.privateValues ?? [])
            .alert(
                "Something went wrong",
                isPresented: Binding(get: { room.problem != nil }, set: { if !$0 { room.problem = nil } })
            ) {
                Button("OK") { room.problem = nil }
            } message: {
                Text(room.problem ?? "")
            }
            .onChange(of: RoomMood.lastAnswerMark(room.state?.timeline ?? [])) { before, after in
                room.afterglow = RoomMood.afterglow(from: before, to: after)
            }
            .task(id: room.afterglow) {
                guard let afterglow = room.afterglow else { return }
                try? await Task.sleep(for: .seconds(RoomMood.duration(afterglow)))
                if !Task.isCancelled { room.afterglow = nil }
            }
            .task {
                while !Task.isCancelled {
                    room.now = .now
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }
}
