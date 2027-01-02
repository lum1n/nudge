#if os(iOS)
import Nudge
import SwiftUI

/// The app on the iPhone: the room, and everything else behind the composer. Swiped sideways the
/// composer goes from room to room, pulled up it is the drawer, and when something waits for a yes
/// it grows into that. Every drag has a button that does the same.
struct TideView: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The player's home.
    let home: Session
    let actions: RoomActions

    /// Where the surface is: pulled up to the drawer (1), grown into an approval (1).
    @State private var pull = 0.0
    @State private var swell = 0.0
    /// How far a swipe has moved the rooms, in rooms.
    @State private var side = 0.0
    @State private var drag: Drag?
    /// The approval in the surface; stays while it shrinks away.
    @State private var held: Held?
    /// The player asked for the approval, so it comes even while they write.
    @State private var called = false
    @FocusState private var writing: Bool
    @State private var field = CGRect.zero

    @State private var size = CGSize.zero
    @State private var bottom = 0.0
    @State private var rowHeight = 56.0
    @State private var askHeight = 260.0
    @State private var lineHeight = 44.0

    private struct Drag {
        let way: SeaDrag
        /// How high the surface's upper edge was when it started.
        let top: Double
    }

    private struct Held {
        let approval: Approval
        let room: RoomModel
    }

    var body: some View {
        let places = places
        let index = places.firstIndex { $0.id == window.selectedRoom } ?? 0
        ZStack {
            Color.clear
                .onGeometryChange(for: Frame.self) {
                    Frame(size: $0.size, bottom: $0.safeAreaInsets.bottom)
                } action: {
                    size = $0.size
                    bottom = $0.bottom
                }
            if window.selectedRoom == nil {
                ProgressView()
            } else {
                RoomPager(places: places, index: index, side: side, width: size.width, covered: covered)
                    .accessibilityHidden(pull > 0.5)
            }
            RibbonView(
                mood: window.room?.mood ?? .idle, look: at.look, level: window.room?.level, offline: problem != nil
            )
            .frame(height: 340)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.container, edges: .bottom)
            if pull > 0 {
                Color.black.opacity(0.25 * min(1, pull))
                    .ignoresSafeArea()
                    .onTapGesture { openDrawer(false) }
                    .accessibilityHidden(true)
            }
            sea(places, index)
        }
        // Values the player keeps to themselves may be in any room's nudges.
        .environment(\.privateValues, model.sessions.flatMap(\.privateValues))
        .task(id: needsRoom) { await pickRoom() }
        .onChange(of: window.selectedRoom) {
            if pull > 0 { openDrawer(false) }
        }
        .onChange(of: asking?.id, initial: true) { ask() }
        .sensoryFeedback(.selection, trigger: window.selectedRoom)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: pull > 0.5)
        .sensoryFeedback(trigger: asking?.id) { _, id in id == nil ? nil : .warning }
        .sensoryFeedback(trigger: window.room?.afterglow) { _, mood in mood == .happy ? .success : nil }
    }

    private struct Frame: Equatable {
        var size: CGSize
        var bottom: Double
    }

    // MARK: What it shows

    /// The assistant of the room on screen.
    private var at: Session { window.selectedRoom.flatMap { model.session(for: $0.account) } ?? home }
    private var problem: String? { at.connectionProblem }

    /// Every room, home's first, in an order that keeps still.
    private var places: [TidePlace] {
        let several = model.sessions.count > 1
        func place(_ session: Session, _ ref: RoomRef, _ name: String) -> TidePlace {
            TidePlace(
                id: ref, name: name, assistant: session.account.assistantName, named: several,
                me: session.me?.player.id, look: session.look)
        }
        var all = model.sessions.flatMap { session in
            session.rooms.inPlace.map { place(session, session.ref($0.room), $0.room.name) }
        }
        // Opened from a notification or just made, before the list has it.
        if let ref = window.selectedRoom, !all.contains(where: { $0.id == ref }) {
            all.append(place(at, ref, window.rooms[ref]?.state?.room?.name ?? ""))
        }
        return all
    }

    private var entries: [(ref: RoomRef, entry: RoomListEntry)] {
        model.sessions.flatMap { session in session.rooms.inPlace.map { (session.ref($0.room), $0) } }
    }

    private var coming: [ComingDay<RoomRef>] {
        comingUp(
            model.sessions.flatMap { session -> [ComingNudge<RoomRef>] in
                let names = Dictionary(session.rooms.map { ($0.room.id, $0.room.name) }, uniquingKeysWith: { a, _ in a })
                return (session.roomList.value?.view?.nudges ?? []).map { nudge in
                    ComingNudge(
                        nudge, at: RoomRef(account: session.account.keychainAccount, room: nudge.roomId),
                        room: names[nudge.roomId] ?? "")
                }
            }, now: window.room?.now ?? .now)
    }

    private var line: StatusLine<RoomRef> {
        StatusLine(
            online: problem == nil, approvalsHere: window.room?.approvals.count ?? 0,
            elsewhere: entries.filter { $0.ref != window.selectedRoom }
                .map { (place: $0.ref, room: $0.entry.room.name, approvals: Int($0.entry.pendingApprovals)) },
            working: working, next: coming.first?.nudges.first)
    }

    /// What the assistant does here, in words; nil when it does nothing.
    private var working: String? {
        guard let room = window.room else { return nil }
        switch room.state?.live?.status {
        case .retrying(let attempt, _, let error)?: return String(localized: "Trying again (\(attempt)): \(error)")
        case .compacting?: return String(localized: "Summarizing the conversation so far…")
        case .compactionFailed(let error)?: return String(localized: "Couldn't summarize: \(error)")
        case nil: break
        }
        guard room.running else { return nil }
        return room.moodLabel.isEmpty ? String(localized: "Answering") : room.moodLabel
    }

    private var space: SeaSpace {
        // The home indicator takes some 34 points; more than this is a keyboard.
        SeaSpace(height: size.height, bottom: bottom, keyboard: bottom > 120, row: rowHeight, ask: askHeight)
    }

    /// The height the surface at rest or grown, and the line, take from the conversation.
    private var covered: Double {
        let shape = SeaShape(pull: 0, swell: asking == nil ? 0 : 1, in: space)
        return max(0, shape.lift + shape.height + 4 + lineHeight + 8)
    }

    private func sea(_ places: [TidePlace], _ index: Int) -> some View {
        Sea(pull: pull, swell: swell, space: space, tint: tint) {
            VStack(alignment: .leading, spacing: 4) {
                drops(places)
                StatusLineView(
                    line: line, problem: problem, mood: window.room?.mood ?? .idle, look: at.look,
                    level: window.room?.level, dots: dots, index: index, side: side, drawerOpen: pull > 0.5,
                    stop: stop, tap: tapped, step: { step($0, places, index) })
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lineHeight = $0 }
        } row: {
            Group {
                if let room = window.room {
                    TideComposer(
                        room: room, name: places.indices.contains(index) ? places[index].name : "",
                        neighbour: neighbour(places, index)?.name, side: side, focused: $writing, field: $field,
                        pan: pan(places, index))
                } else {
                    Color.clear.frame(height: 56)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
        } drawer: {
            VStack(spacing: 0) {
                Button { openDrawer(false) } label: {
                    Capsule().fill(.secondary).frame(width: 36, height: 5)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .gesture(pan(places, index))
                DrawerView(
                    coming: coming, homes: model.sessions, selected: window.selectedRoom, actions: actions,
                    hasRoom: window.room != nil,
                    go: { ref in
                        openDrawer(false)
                        window.selectedRoom = ref
                    },
                    activity: {
                        openDrawer(false)
                        window.activity = true
                    },
                    info: {
                        openDrawer(false)
                        window.info = true
                    })
            }
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { openDrawer(false) }
        } ask: {
            if let held {
                approval(held).id(held.approval.id)
            }
        }
    }

    /// Orange while it asks, the app's colour while what is written stays private.
    private var tint: Color? {
        if swell > 0 { return .orange.opacity(0.18) }
        guard let room = window.room, room.secret, room.canBePrivate else { return nil }
        return .accentColor.opacity(0.22)
    }

    /// Stop, while the round button sends or listens instead.
    private var stop: (() -> Void)? {
        guard let room = window.room, room.running, room.hasContent || room.dictation.phase != .idle || swell > 0 else { return nil }
        return room.stop
    }

    private var dots: [StatusLineView.Dot] {
        let work = Dictionary(entries.map { ($0.ref, $0.entry) }, uniquingKeysWith: { a, _ in a })
        return places.map { place in
            let entry = work[place.id]
            return .init(
                id: place.id, name: place.name, running: entry?.running ?? false, waiting: (entry?.pendingApprovals ?? 0) > 0)
        }
    }

    @ViewBuilder private func drops(_ places: [TidePlace]) -> some View {
        if !window.drops.all.isEmpty {
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(window.drops.all) { drop in
                            if let place = places.first(where: { $0.id == drop.place }) {
                                DropView(state: drop.state, room: place.name, look: place.look) {
                                    window.selectedRoom = drop.place
                                } dismiss: {
                                    withAnimation(.smooth) { window.drops.remove(drop.place) }
                                }
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .animation(.smooth, value: window.drops)
        }
    }

    // MARK: Approvals

    /// The first that waits here and wasn't put off.
    private var asking: Approval? {
        window.room.flatMap { room in room.approvals.first { !room.putOff.contains($0.id) } }
    }

    private func ask() {
        defer { called = false }
        guard let room = window.room, let approval = asking else {
            withAnimation(spring()) { swell = 0 }
            return
        }
        // It doesn't take the surface from under the player's fingers; the line says it waits.
        if !called, pull > 0.5 || (writing && !room.draft.isEmpty) || room.dictation.phase != .idle {
            room.putOff.insert(approval.id)
            return
        }
        held = Held(approval: approval, room: room)
        writing = false
        withAnimation(spring()) {
            swell = 1
            pull = 0
        }
    }

    private func approval(_ held: Held) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Later") { held.room.putOff.insert(held.approval.id) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHint(Text("Back to the message field"))
            }
            PendingApprovalCard(approval: held.approval, wants: { height in withAnimation(.smooth) { askHeight = height + 44 + 16 } }) { approve, inputs, always in
                try await held.room.decide(held.approval, approve, inputs, always: always)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    // MARK: Going places

    /// Nothing is picked yet, and the list may say what to open.
    private var needsRoom: Bool { window.selectedRoom == nil && home.roomList.value?.status == .live }

    private func pickRoom() async {
        guard needsRoom else { return }
        if let first = home.rooms.inPlace.first {
            window.selectedRoom = home.ref(first.room)
        } else {
            await actions.openPersonalRoom(home, in: window)
        }
    }

    private func tapped(_ tap: StatusLine<RoomRef>.Tap) {
        switch tap {
        case .approval:
            called = true
            window.room?.putOff = []
        case .room(let ref): window.selectedRoom = ref
        case .activity: window.activity = true
        case .drawer: openDrawer(pull < 0.5)
        }
    }

    private func openDrawer(_ open: Bool, velocity: Double = 0) {
        if open { writing = false }
        withAnimation(spring(velocity)) { pull = open ? 1 : 0 }
    }

    private func step(_ by: Int, _ places: [TidePlace], _ index: Int) {
        land(Settle(to: min(max(index + by, 0), places.count - 1), velocity: 0), places, index)
    }

    /// The rooms slide on to the one a swipe ends in, or back.
    private func land(_ settle: Settle<Int>, _ places: [TidePlace], _ index: Int) {
        guard places.indices.contains(settle.to) else { return }
        withAnimation(spring(settle.velocity)) {
            if settle.to != index { window.selectedRoom = places[settle.to].id }
            side = 0
        }
        if settle.to == index { window.settle() }
    }

    private func spring(_ velocity: Double = 0) -> Animation {
        reduceMotion
            ? .smooth(duration: 0.2)
            : .interpolatingSpring(Spring(response: 0.45, dampingRatio: 0.86), initialVelocity: velocity)
    }

    // MARK: The drag

    /// The room a swipe goes towards.
    private func neighbour(_ places: [TidePlace], _ index: Int) -> TidePlace? {
        let next = index + (side > 0 ? 1 : -1)
        return side != 0 && places.indices.contains(next) ? places[next] : nil
    }

    private func pan(_ places: [TidePlace], _ index: Int) -> SeaPan {
        SeaPan { start, way in
            let onText = window.room?.draft.isEmpty == false && field.contains(start)
            // A long text scrolls in its field.
            if onText, field.height > 130 { return false }
            guard let goes = SeaDrag(
                x: way.x, y: way.y, onText: onText, drawerOpen: pull > 0.5, approval: swell > 0)
            else { return false }
            drag = Drag(way: goes, top: SeaShape(pull: pull, swell: 0, in: space).top(in: space))
            return true
        } moved: { way in
            switch drag?.way {
            case .rooms?:
                side = roomOffset(way.x, index: index, count: places.count, width: size.width)
                if let next = neighbour(places, index), window.rooms[next.id]?.observed == nil,
                    let client = model.session(for: next.id.account)?.client
                {
                    window.peek(next.id, client: client)
                }
            case .drawer?:
                // Pulled down from the keyboard, the keyboard goes, and the drag with it: the surface
                // is far lower then, so the finger would seem to pull it up.
                if writing, pull < 0.5, way.y > 30 {
                    writing = false
                    drag = nil
                    openDrawer(false)
                    return
                }
                if let drag { pull = seaPull(top: drag.top - way.y, in: space) }
            case nil: break
            }
        } ended: { way, speed in
            let ending = drag
            drag = nil
            switch ending?.way {
            case .rooms?:
                land(
                    settleRoom(x: way.x, speed: speed.x, index: index, count: places.count, width: size.width),
                    places, index)
            case .drawer?:
                let settle = settleSea(pull: pull, speed: speed.y, in: space)
                openDrawer(settle.to, velocity: settle.velocity)
            case nil: break
            }
        }
    }
}
#endif
