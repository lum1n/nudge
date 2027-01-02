#if os(iOS)
import Nudge
import SwiftUI

/// What the composer pulled up shows: what is coming in order of time, then the rooms of each
/// assistant, and the way to everything else.
struct DrawerView: View {
    let coming: [ComingDay<RoomRef>]
    let homes: [Session]
    let selected: RoomRef?
    let actions: RoomActions
    /// The room on screen has an activity and a page about it.
    let hasRoom: Bool
    let go: (RoomRef) -> Void
    let activity: () -> Void
    let info: () -> Void
    /// All of what is coming, rather than the next few.
    @State private var all = false
    private static let few = 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ComingList(days: shown, go: go)
                if !all, count > Self.few {
                    Button("Show all \(count)") { withAnimation(.smooth) { all = true } }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .frame(minHeight: 44)
                }
                ForEach(homes, id: \.account.keychainAccount) { home in
                    VStack(alignment: .leading, spacing: 0) {
                        // With one assistant there is nothing to tell apart.
                        if homes.count > 1 {
                            PlaceHeader(place: home).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                        } else {
                            DrawerTitle("Rooms")
                        }
                        ForEach(home.rooms.inPlace, id: \.room.id) { entry in
                            let ref = home.ref(entry.room)
                            Button { go(ref) } label: {
                                RoomRow(room: entry, me: home.me?.player.id)
                                    .overlay(alignment: .leading) {
                                        if ref == selected {
                                            Capsule().fill(.tint).frame(width: 3, height: 22).offset(x: -10)
                                        }
                                    }
                                    .frame(minHeight: 52)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { RoomMenu(session: home, room: entry.room, actions: actions) }
                            .accessibilityAddTraits(ref == selected ? .isSelected : [])
                        }
                        if home.rooms.isEmpty, home.roomList.value?.status == .live {
                            Text("No rooms yet.").foregroundStyle(.secondary).frame(minHeight: 44)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    NewRoomMenu(actions: actions) { DrawerRow("New room", "square.and.pencil") }
                        .buttonStyle(.plain)
                    if hasRoom {
                        Button(action: activity) { DrawerRow("Activity", "list.bullet.rectangle") }
                        Button(action: info) { DrawerRow("About this room", "info.circle") }
                    }
                    Button { actions.settings = true } label: { DrawerRow("Settings", "gearshape") }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    private var count: Int { coming.reduce(0) { $0 + $1.nudges.count } }

    /// The first few, still by day.
    private var shown: [ComingDay<RoomRef>] {
        if all { return coming }
        let few = Set(coming.flatMap(\.nudges).prefix(Self.few).map(\.id))
        return coming.compactMap { day in
            let nudges = day.nudges.filter { few.contains($0.id) }
            return nudges.isEmpty ? nil : ComingDay(start: day.start, nudges: nudges)
        }
    }
}

/// The nudges ahead, under the day they fire on.
struct ComingList: View {
    let days: [ComingDay<RoomRef>]
    let go: (RoomRef) -> Void

    var body: some View {
        if days.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                DrawerTitle("What's coming")
                Text("Nothing planned. Ask to be reminded of something.").foregroundStyle(.secondary)
            }
        }
        ForEach(days) { day in
            VStack(alignment: .leading, spacing: 0) {
                DrawerTitle(LocalizedStringKey(title(day.start)))
                ForEach(day.nudges) { nudge in
                    Button { go(nudge.place) } label: { row(nudge) }.buttonStyle(.plain)
                }
            }
        }
    }

    private func row(_ nudge: ComingNudge<RoomRef>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(nudge.at, format: .dateTime.hour().minute())
                .monospacedDigit()
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                InkText(nudge.message, holds: false).lineLimit(2)
                HStack(spacing: 6) {
                    Text(nudge.room)
                    if nudge.repeats { Image(systemName: "repeat").accessibilityLabel("Repeats") }
                    if nudge.isPrivate { Image(systemName: "lock.fill").accessibilityLabel("Only you") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func title(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return String(localized: "Today") }
        if Calendar.current.isDateInTomorrow(day) { return String(localized: "Tomorrow") }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

struct DrawerTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

private struct DrawerRow: View {
    let text: LocalizedStringKey
    let symbol: String
    init(_ text: LocalizedStringKey, _ symbol: String) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 24)
            Text(text)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
    }
}
#endif
