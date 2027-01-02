#if os(iOS)
import Nudge
import SwiftUI

/// What the composer pulled up shows under it: what waits for the player, the rooms of each
/// assistant, what is coming, and the way to everything else. What is written above narrows it.
struct DrawerView: View {
    let coming: [ComingDay<RoomRef>]
    let homes: [Session]
    let selected: RoomRef?
    let actions: RoomActions
    /// The room on screen has an activity and a page about it.
    let hasRoom: Bool
    /// What to look for; everything shows when empty.
    var query = ""
    /// Who told the assistant where they are, in the room on screen.
    var note = ""
    let go: (RoomRef) -> Void
    let activity: () -> Void
    let info: () -> Void
    /// All of what is coming, rather than the next few.
    @State private var all = false
    private static let few = 4

    var body: some View {
        let waiting = waiting
        let nudges = nudges
        let rooms = homes.map { home in (home: home, rooms: home.rooms.inPlace.filter { finds($0.room.name) || finds($0.others(than: home.me?.player.id)) }) }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !waiting.isEmpty {
                    part("Waiting for you") {
                        ForEach(waiting, id: \.ref) { ref, entry in
                            Button { go(ref) } label: {
                                DrawerRow("hand.raised", Text(entry.room.name)) { Text("\(Int(entry.pendingApprovals)) to approve") }
                            }
                        }
                    }
                }
                ForEach(rooms, id: \.home.account.keychainAccount) { home, entries in
                    if query.isEmpty || !entries.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            // With one assistant there is nothing to tell apart.
                            if homes.count > 1 {
                                PlaceHeader(place: home).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                            } else {
                                DrawerTitle("Rooms")
                            }
                            ForEach(entries, id: \.room.id) { room(home, $0) }
                            if home.rooms.isEmpty, home.roomList.value?.status == .live {
                                Text("No rooms yet.").foregroundStyle(.secondary).frame(minHeight: 44)
                            }
                        }
                    }
                }
                if query.isEmpty || !nudges.isEmpty {
                    part("Coming up") {
                        ForEach(all || !query.isEmpty ? nudges : Array(nudges.prefix(Self.few))) { nudge in
                            Button { go(nudge.place) } label: { ComingRow(nudge: nudge) }
                        }
                        if nudges.isEmpty {
                            Text("Nothing planned. Ask to be reminded of something.").foregroundStyle(.secondary).padding(.vertical, 8)
                        }
                        if !all, query.isEmpty, nudges.count > Self.few {
                            Button("Show all \(nudges.count)") { withAnimation(.smooth) { all = true } }
                                .foregroundStyle(.tint)
                                .frame(minHeight: 44)
                        }
                    }
                }
                if query.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        NewRoomMenu(actions: actions) { DrawerRow("square.and.pencil", Text("New room")) }
                        if hasRoom {
                            Button(action: activity) { DrawerRow("list.bullet.rectangle", Text("Activity")) }
                            Button(action: info) {
                                DrawerRow("info.circle", Text("About this room")) {
                                    if !note.isEmpty { Text(note) }
                                }
                            }
                        }
                        Button { actions.settings = true } label: { DrawerRow("gearshape", Text("Settings")) }
                    }
                } else if waiting.isEmpty, nudges.isEmpty, rooms.allSatisfy(\.rooms.isEmpty) {
                    Text("Nothing found here. Send it to ask instead.").foregroundStyle(.secondary).padding(.vertical, 8)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    private func part(_ title: LocalizedStringKey, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DrawerTitle(title)
            rows()
        }
    }

    private func room(_ home: Session, _ entry: RoomListEntry) -> some View {
        let ref = home.ref(entry.room)
        let others = entry.others(than: home.me?.player.id)
        return Button { go(ref) } label: {
            HStack(spacing: 8) {
                DrawerRow(entry.room.kind.symbol, Text(entry.room.name)) {
                    if !others.isEmpty { Text(others) }
                }
                if entry.running { ProgressView().controlSize(.small).accessibilityLabel("Answering") }
                if ref == selected { HereDot() }
            }
        }
        .contextMenu { RoomMenu(session: home, room: entry.room, actions: actions) }
        .accessibilityAddTraits(ref == selected ? .isSelected : [])
    }

    // MARK: What it finds

    private func finds(_ text: String) -> Bool { query.isEmpty || text.localizedStandardContains(query) }

    private var nudges: [ComingNudge<RoomRef>] {
        coming.flatMap(\.nudges).filter { finds($0.message) || finds($0.room) }
    }

    private var waiting: [(ref: RoomRef, entry: RoomListEntry)] {
        homes.flatMap { home in
            home.rooms.inPlace.filter { $0.pendingApprovals > 0 && finds($0.room.name) }.map { (home.ref($0.room), $0) }
        }
    }
}

/// A nudge ahead: what it says, and when and where.
private struct ComingRow: View {
    let nudge: ComingNudge<RoomRef>

    var body: some View {
        DrawerRow("bell", InkText(nudge.message, holds: false)) {
            HStack(spacing: 6) {
                Text(verbatim: "\(when), \(nudge.room)")
                if nudge.repeats { Image(systemName: "repeat").accessibilityLabel("Repeats") }
                if nudge.isPrivate { Image(systemName: "lock.fill").accessibilityLabel("Only you") }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var when: String {
        let time = nudge.at.formatted(.dateTime.hour().minute())
        if Calendar.current.isDateInToday(nudge.at) { return time }
        if Calendar.current.isDateInTomorrow(nudge.at) { return "\(String(localized: "Tomorrow")) \(time)" }
        return nudge.at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}

private struct DrawerTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

private struct HereDot: View {
    @Environment(\.tide) private var tide

    var body: some View {
        Circle().fill(tide?.accentText ?? .accentColor).frame(width: 8, height: 8).padding(.trailing, 4).accessibilityHidden(true)
    }
}

/// One line of the drawer: an icon, a name, and a little about it.
private struct DrawerRow<Name: View, About: View>: View {
    @Environment(\.tide) private var tide
    let symbol: String
    let name: Name
    @ViewBuilder let about: About

    init(_ symbol: String, _ name: Name, @ViewBuilder about: () -> About = { EmptyView() }) {
        self.symbol = symbol
        self.name = name
        self.about = about()
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19))
                .foregroundStyle(tide?.accentText ?? .accentColor)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                name.fontWeight(.medium).lineLimit(2)
                about.font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .frame(minHeight: 56)
        .contentShape(.rect)
    }
}
#endif
