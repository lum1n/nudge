import Nudge
import SwiftUI

/// The player's rooms and the open one: Tide on the iPhone, where everything is behind the
/// composer, and a sidebar beside the room on the iPad, the Mac and the open iPhone Duo.
struct RoomsView: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    /// The window's room, kept when the system closes the window and brings it back.
    @SceneStorage("selectedRoom") private var storedRoom: RoomRef?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    let session: Session
    @State private var actions = RoomActions()

    var body: some View {
        layout
            .modifier(RoomDialogs(actions: actions, home: session))
            .onAppear {
                if window.selectedRoom == nil { window.selectedRoom = storedRoom }
            }
            .onChange(of: window.selectedRoom) { _, room in storedRoom = room }
            .onChange(of: shown, initial: true) { _, shown in
                window.show(shown.room, client: shown.room.flatMap { model.session(for: $0.account) }?.client)
            }
            .onChange(of: work, initial: true) { _, work in window.drops.update(work) }
            // A token that stopped working at a joined assistant: join it again from home.
            .onChange(of: model.places.map(\.signedOut)) { _, signedOut in
                if signedOut.contains(true) { Task { await model.rejoinSignedOut() } }
            }
    }

    @ViewBuilder private var layout: some View {
        #if os(iOS)
        if sizeClass == .compact {
            TideView(home: session, actions: actions)
        } else {
            SplitRooms(session: session, actions: actions)
        }
        #else
        SplitRooms(session: session, actions: actions)
        #endif
    }

    private struct Shown: Equatable {
        var room: RoomRef?
        /// A new one after joining an assistant again: the room is then followed anew.
        var client: ObjectIdentifier?
    }

    private var shown: Shown {
        let at = window.selectedRoom.flatMap { model.session(for: $0.account) }
        return Shown(room: window.selectedRoom, client: at.map { ObjectIdentifier($0.client) })
    }

    /// What goes on in every room, for the drops of those the player left at work.
    private var work: [RoomRef: RoomWork] {
        var work: [RoomRef: RoomWork] = [:]
        for at in model.sessions {
            for entry in at.rooms { work[at.ref(entry.room)] = RoomWork(entry) }
        }
        return work
    }
}

extension Session {
    var rooms: [RoomListEntry] { roomList.value?.view?.rooms ?? [] }

    func ref(_ room: Room) -> RoomRef { RoomRef(account: account.keychainAccount, room: room.id) }

    /// Why there is no connection, in words; nil while there is one, or the first is being made.
    var connectionProblem: String? {
        if signedOut { return String(localized: "Signed out here. Joining again from home…") }
        return switch connection.value {
        case .waiting?: String(localized: "Offline. Reconnecting…")
        case .connecting(let attempt)? where attempt > 0: String(localized: "Reconnecting…")
        case .closed(let code, let reason)? where code != 1000 && code != 4401:
            reason.isEmpty ? String(localized: "Disconnected (\(String(code)))") : reason
        default: nil
        }
    }
}

/// What the player does to the list of rooms, from the sidebar or the drawer: each opens a sheet or
/// asks first (`RoomDialogs`).
@MainActor @Observable
final class RoomActions {
    struct Target: Identifiable {
        let session: Session
        let room: Room
        let id: RoomRef

        @MainActor init(session: Session, room: Room) {
            self.session = session
            self.room = room
            id = session.ref(room)
        }
    }

    /// Where a new shared room is being made.
    var creating: Session?
    var renaming: Target?
    var deleting: Target?
    var settings = false
    var problem: String?
    var deleteProblem: String?

    func openPersonalRoom(_ at: Session, in window: WindowState) async {
        do {
            window.selectedRoom = at.ref(try await at.client.personalRoom())
        } catch {
            problem = explain(error)
        }
    }

    func delete(_ target: Target, _ model: AppModel) async {
        do {
            try await model.deleteRoom(target.room.id, at: target.session)
        } catch {
            deleteProblem = explain(error)
        }
    }
}

struct RoomDialogs: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    @Bindable var actions: RoomActions
    let home: Session

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.creating) { at in
                NewRoomView(client: at.client) { window.selectedRoom = RoomRef(account: at.account.keychainAccount, room: $0) }
            }
            .sheet(item: $actions.renaming) { RenameRoomView(client: $0.session.client, room: $0.room) }
            .sheet(isPresented: $actions.settings) {
                SettingsView(client: home.client, account: home.account)
            }
            .alert(
                "Couldn't open the room",
                isPresented: Binding(get: { actions.problem != nil }, set: { if !$0 { actions.problem = nil } })
            ) {
                Button("OK") { actions.problem = nil }
            } message: {
                Text(actions.problem ?? "")
            }
            .confirmationDialog(
                "Delete “\(actions.deleting?.room.name ?? "")”?",
                isPresented: Binding(get: { actions.deleting != nil }, set: { if !$0 { actions.deleting = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let target = actions.deleting { Task { await actions.delete(target, model) } }
                }
            } message: {
                Text("The room, its messages, memory and attachments are deleted for everyone. This can't be undone.")
            }
            .alert(
                "Couldn't delete the room",
                isPresented: Binding(get: { actions.deleteProblem != nil }, set: { if !$0 { actions.deleteProblem = nil } })
            ) {
                Button("OK") { actions.deleteProblem = nil }
            } message: {
                Text(actions.deleteProblem ?? "")
            }
    }
}

/// A new room at home or at an assistant joined from there: the player's own, or a shared one.
struct NewRoomMenu<Label: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    let actions: RoomActions
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            // At home, then at each assistant joined from there.
            ForEach(model.sessions, id: \.account.keychainAccount) { at in
                Section {
                    Button("My room", systemImage: "person") { Task { await actions.openPersonalRoom(at, in: window) } }
                    Button("New shared room…", systemImage: "person.2") { actions.creating = at }
                } header: {
                    if !model.places.isEmpty { Text(at.account.assistantName) }
                }
            }
        } label: {
            label
        }
    }
}

/// What a long press on a room offers: a window of its own, another name, or no room at all.
struct RoomMenu: View {
    @Environment(\.openWindow) private var openWindow
    /// False on the iPhone Duo's outer display and on other iPhones; true on its inner display,
    /// the iPad and the Mac.
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    let session: Session
    let room: Room
    let actions: RoomActions

    var body: some View {
        if supportsMultipleWindows {
            Button("Open in New Window", systemImage: "macwindow.badge.plus") { openWindow(value: session.ref(room)) }
        }
        // Only admins rename the lobby.
        if room.kind != .lobby || session.me?.admin == true {
            Button("Rename…", systemImage: "pencil") { actions.renaming = .init(session: session, room: room) }
        }
        // Never the lobby or a personal room.
        if room.kind == .shared {
            Button("Delete…", systemImage: "trash", role: .destructive) { actions.deleting = .init(session: session, room: room) }
        }
    }
}

/// The rooms in a sidebar, beside the open one. The home's rooms come first, then those of each
/// assistant joined from it.
private struct SplitRooms: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    let session: Session
    let actions: RoomActions

    var body: some View {
        @Bindable var window = window
        NavigationSplitView {
            List(selection: $window.selectedRoom) {
                if let banner = session.connectionProblem {
                    Label(banner, systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                RoomRows(session: session, actions: actions)
                if session.roomList.value?.status == .live && model.sessions.allSatisfy(\.rooms.isEmpty) {
                    Text("No rooms yet.").foregroundStyle(.secondary)
                }
                ForEach(model.places, id: \.account.keychainAccount) { place in
                    Section {
                        RoomRows(session: place, actions: actions)
                    } header: {
                        PlaceHeader(place: place)
                    }
                }
            }
            .navigationTitle(session.account.assistantName)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NewRoomMenu(actions: actions) { Label("New room", systemImage: "square.and.pencil") }
                }
                ToolbarItem(placement: .navigation) {
                    Button("Settings", systemImage: "gearshape") { actions.settings = true }
                }
            }
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            #endif
        } detail: {
            if let ref = window.selectedRoom, let at = model.session(for: ref.account) {
                if let room = window.rooms[ref] {
                    RoomView(room: room, me: at.me?.player.id, assistant: at.account.assistantName, look: at.look)
                        .id(ObjectIdentifier(room))
                } else {
                    ProgressView()
                }
            } else {
                ContentUnavailableView("Pick a room", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }
}

/// An assistant joined from home, over its rooms: its name, and its server or what is wrong with it.
struct PlaceHeader: View {
    let place: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(place.account.assistantName)
            Text(place.connectionProblem ?? URL(string: place.account.server)?.host() ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// One signed-in assistant's rooms, newest news first, each tagged with where it is.
private struct RoomRows: View {
    let session: Session
    let actions: RoomActions

    var body: some View {
        ForEach(session.rooms.sorted { ($0.lastItemAt ?? 0) > ($1.lastItemAt ?? 0) }, id: \.room.id) { entry in
            RoomRow(room: entry, me: session.me?.player.id)
                .tag(session.ref(entry.room))
                .contextMenu { RoomMenu(session: session, room: entry.room, actions: actions) }
        }
    }
}

struct RoomRow: View {
    let room: RoomListEntry
    let me: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: room.room.kind.symbol).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(room.room.name).lineLimit(1)
                let others = room.others(than: me)
                if !others.isEmpty {
                    Text(others).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if room.pendingApprovals > 0 {
                Text("\(room.pendingApprovals)")
                    .font(.caption.bold())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.orange, in: .capsule)
                    .accessibilityLabel("\(room.pendingApprovals) to approve")
            }
            if room.running {
                ProgressView().controlSize(.small).accessibilityLabel("Answering")
            }
        }
        .padding(.vertical, 2)
    }
}

extension RoomKind {
    var symbol: String {
        switch self {
        case .personal: "person.crop.circle"
        case .shared: "person.2"
        case .lobby: "door.left.hand.open"
        }
    }
}

extension RoomListEntry {
    /// Who else is in it.
    func others(than me: String?) -> String {
        room.members.filter { $0.id != me }.map(\.displayName).formatted(.list(type: .and))
    }
}

struct NewRoomView: View {
    @Environment(\.dismiss) private var dismiss
    let client: NudgeClient
    let created: (String) -> Void
    @State private var name = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).onSubmit { Task { await create() } }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle("New shared room")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 160)
        #endif
    }

    private func create() async {
        do {
            let room = try await client.createRoom(name: name.trimmingCharacters(in: .whitespaces), members: [])
            created(room.id)
            dismiss()
        } catch {
            problem = explain(error)
        }
    }
}

/// The room keeps its id; the list shows the new name once the room list has it.
struct RenameRoomView: View {
    @Environment(\.dismiss) private var dismiss
    let client: NudgeClient
    let room: Room
    @State private var name: String
    @State private var problem: String?

    init(client: NudgeClient, room: Room) {
        self.client = client
        self.room = room
        _name = State(initialValue: room.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).onSubmit { Task { await rename() } }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle("Rename room")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Rename") { Task { await rename() } }
                        .disabled(trimmed.isEmpty || trimmed == room.name)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 160)
        #endif
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    private func rename() async {
        guard !trimmed.isEmpty, trimmed != room.name else { return }
        do {
            _ = try await client.renameRoom(room: room.id, name: trimmed)
            dismiss()
        } catch {
            problem = explain(error)
        }
    }
}
