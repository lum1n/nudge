#if os(iOS)
import Nudge
import SwiftUI

/// A room the composer can be swiped to.
struct TidePlace: Identifiable, Equatable {
    let id: RoomRef
    var name: String
    /// The player's own room, which goes by the assistant's name: there is no one else in it.
    var personal: Bool
    var assistant: String
    /// Whether to say whose room it is: there are several assistants.
    var named: Bool
    var me: String?
    var look: RobotLook

    var title: String { personal || name.isEmpty ? assistant : name }
}

/// The room on screen, and the ones beside it while a swipe goes there. Only those the window
/// follows are built.
struct RoomPager: View {
    @Environment(WindowState.self) private var window
    let places: [TidePlace]
    let index: Int
    /// How far a swipe has come, in rooms from `index`.
    let side: Double
    let width: Double
    /// What the surface and the line above it cover.
    let covered: Double

    var body: some View {
        ZStack {
            ForEach(shown, id: \.element.id) { at, place in
                Group {
                    if let room = window.rooms[place.id] {
                        RoomPage(room: room, place: place, covered: covered, current: at == index)
                            .equatable()
                            .id(ObjectIdentifier(room))
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .offset(x: (Double(at - index) - side) * width)
                .allowsHitTesting(at == index)
                .accessibilityHidden(at != index)
                .transition(.identity)
            }
        }
    }

    private var shown: [(offset: Int, element: TidePlace)] {
        Array(places.enumerated()).filter { at, place in
            at == index || (abs(at - index) == 1 && window.rooms[place.id]?.observed != nil)
        }
    }
}

/// One room in the pager. Compared by what it is given, so a drag moves it without building its
/// timeline again.
private struct RoomPage: View, Equatable {
    @Environment(WindowState.self) private var window
    let room: RoomModel
    let place: TidePlace
    let covered: Double
    /// It is the one on screen, whose panels may be open.
    let current: Bool

    nonisolated static func == (a: RoomPage, b: RoomPage) -> Bool {
        a.room === b.room && a.place == b.place && a.covered == b.covered && a.current == b.current
    }

    var body: some View {
        content
            .modifier(TideStyle(look: place.look))
            .sheet(isPresented: panel(\.info)) {
                RoomInfoView(client: room.client, roomId: room.roomId, observed: room.observed)
            }
            .sheet(isPresented: panel(\.activity)) {
                PanelSheet { ActivityView(observed: room.observed).navigationTitle("Activity") }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    // From the activity, over it.
                    .sheet(isPresented: Binding(get: { window.activity && window.browser }, set: { window.browser = $0 })) {
                        browser
                    }
            }
            .sheet(isPresented: Binding(
                get: { current && window.browser && !window.activity }, set: { window.browser = $0 })
            ) { browser }
            .modifier(RoomUpkeep(room: room))
    }

    private var browser: some View {
        PanelSheet { BrowserView(client: room.client, roomId: room.roomId) }
    }

    private func panel(_ open: ReferenceWritableKeyPath<WindowState, Bool>) -> Binding<Bool> {
        Binding(get: { current && window[keyPath: open] }, set: { window[keyPath: open] = $0 })
    }

    @ViewBuilder private var content: some View {
        if let state = room.state, state.status == .gone {
            RoomGone(reason: state.reason)
        } else {
            RoomTimeline(room: room, me: place.me, assistant: place.assistant, look: place.look, title: title) {
                VStack(spacing: 12) {
                    AvatarView(mood: room.mood, appearance: place.look, size: 160, level: room.level)
                    Text("Say hello to \(place.assistant).").foregroundStyle(.secondary)
                }
            }
            // The conversation fades out a little above what covers it (`PageFade`).
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: covered + 14).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    /// Whose room it is, over the conversation, and who told the assistant where they are.
    private var title: RoomTitle {
        let note = room.locationNote(me: place.me)
        let others = (room.state?.room?.members ?? []).filter { $0.id != place.me }.map(\.displayName).formatted(.list(type: .and))
        // With several assistants, whose room it is.
        let below = place.personal ? "" : place.named ? place.assistant : others
        var shown = place
        if let name = room.state?.room?.name { shown.name = name }
        return RoomTitle(text: shown.title, below: note.isEmpty ? below : note) { window.info = true }
    }
}
#endif
