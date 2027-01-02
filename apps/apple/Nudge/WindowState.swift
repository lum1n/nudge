import Nudge
import SwiftUI

/// One window's own state: the room it shows, whether it is on screen, and the links opened in
/// it. The iPad, the Mac and the iPhone Duo's inner display run several windows of the app, and
/// each picks its own room.
@MainActor @Observable
final class WindowState {
    /// The room on screen here, also chosen by tapping a notification.
    var selectedRoom: RoomRef?
    /// This window's scene phase; the app keeps its sockets while any window is not in the
    /// background.
    var phase: ScenePhase = .background
    /// A pairing link opened while signed out, or for another server.
    var pendingLink: PairingLink?
    /// A join link: an admin elsewhere invited the player.
    var pendingJoin: JoinLink?
    /// A sign-in link from the QR code of a browser that shows the web UI.
    var pendingSignIn: SignInLink?

    /// What is open over or beside the room. Here, so it stays when the layout changes with the
    /// width, as when the iPhone Duo closes; another room starts with none of it.
    var activity = false
    var browser = false
    var info = false

    /// The rooms visited here, with what was being written in each.
    private(set) var rooms: [RoomRef: RoomModel] = [:]
    /// The rooms that were at work when the player left them.
    var drops = Drops<RoomRef>()
    /// The room `show` was last called with.
    @ObservationIgnored private var shown: RoomRef?
    @ObservationIgnored private var closing: Task<Void, Never>?

    init(selectedRoom: RoomRef? = nil) {
        self.selectedRoom = selectedRoom
    }

    /// The room on screen.
    var room: RoomModel? { selectedRoom.flatMap { rooms[$0] } }

    /// Follows the room now on screen, and lets go of the one before it.
    func show(_ ref: RoomRef?, client: NudgeClient?) {
        if ref != shown {
            activity = false
            browser = false
            info = false
            drops.move(from: shown, to: ref, working: shown.flatMap { rooms[$0] }?.running ?? false)
            shown = ref
        }
        if let ref, let client { peek(ref, client: client) }
        settle()
    }

    /// Follows a room that comes into view beside the one on screen; `settle` lets go of it again
    /// if the player doesn't go there.
    func peek(_ ref: RoomRef, client: NudgeClient) {
        closing?.cancel()
        if rooms[ref]?.client !== client {
            // Joined again since: the files uploaded with the old client stay behind, the text comes along.
            let fresh = RoomModel(ref: ref, client: client)
            if let old = rooms[ref] {
                fresh.draft = old.draft
                fresh.secret = old.secret
                old.close()
            }
            rooms[ref] = fresh
        }
        rooms[ref]?.open()
    }

    /// Lets go of every room but the one on screen, once they have slid out of view.
    func settle() {
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled, let self else { return }
            for (ref, room) in rooms where ref != shown { room.close() }
        }
    }

    /// Drops what is kept of a deleted room.
    func forget(_ ref: RoomRef) {
        if selectedRoom == ref { selectedRoom = nil }
        rooms.removeValue(forKey: ref)?.close()
        drops.remove(ref)
    }

    /// Drops every room, on signing out: nothing written or shown stays in memory.
    func forgetRooms() {
        selectedRoom = nil
        shown = nil
        closing?.cancel()
        for room in rooms.values { room.close() }
        rooms = [:]
        drops = Drops()
    }
}
