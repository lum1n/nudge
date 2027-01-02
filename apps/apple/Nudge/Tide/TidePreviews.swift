#if DEBUG && os(iOS)
import Nudge
import SwiftUI

// The forms the surface takes, with a made-up room: nothing here reaches a server.

/// The surface over a conversation, without the app around it.
private struct TidePreview: View {
    var pull = 0.0
    var swell = 0.0
    var side = 0.0
    var line: StatusLine<RoomRef> = .next(Sample.coming[0].nudges[0])
    var drops: [(Drop<RoomRef>.State, String)] = []
    @State var room: RoomModel
    @State private var row = 68.0
    @State private var ask = 260.0
    @State private var field = CGRect.zero
    @State private var actions = RoomActions()
    @FocusState private var writing: Bool
    @Environment(\.colorScheme) private var scheme

    private var still: SeaPan { SeaPan(begins: { _, _ in false }, moved: { _ in }, ended: { _, _ in }) }

    var body: some View {
        GeometryReader { proxy in
            let space = SeaSpace(
                height: proxy.size.height, bottom: proxy.safeAreaInsets.bottom, keyboard: proxy.safeAreaInsets.bottom > 120,
                row: row, ask: ask, strip: RoomDots.height)
            ZStack {
                RibbonPlace(pull: pull, swell: swell, space: space) { RibbonView(mood: room.mood, look: .nudge) }
                RoomTimeline(
                    room: room, me: Sample.me.id, assistant: "Robin", look: .nudge,
                    title: RoomTitle(text: "Robin", below: "") {}
                ) { EmptyView() }
                    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 140) }
                    .modifier(TideStyle(look: .nudge))
                    .modifier(PageFade(pull: pull, swell: swell, space: space, line: 44))
                    .opacity(pull > 0.5 ? 0.35 : 1)
                Sea(pull: pull, swell: swell, space: space, look: .nudge, secret: room.secret) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            ForEach(drops, id: \.1) { state, name in
                                DropView(state: state, room: name, look: .nudge, go: {}, dismiss: {})
                            }
                        }
                        StatusLineView(
                            line: line, mood: room.mood, look: .nudge, tap: { _ in })
                    }
                } strip: {
                    RoomDots(dots: Sample.dots, index: 0, side: side, open: {}, step: { _ in })
                } grip: {
                    SeaGrip(open: pull > 0.5, pan: still) {}
                } row: {
                    TideComposer(
                        room: room, name: "Robin", neighbour: side == 0 ? nil : "Cabin", side: side, finding: pull > 0.5, focused: $writing,
                        field: $field, pan: still
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { row = $0 }
                } drawer: {
                    DrawerView(
                        coming: Sample.coming, homes: [], selected: nil, actions: actions, hasRoom: true, go: { _ in },
                        activity: {}, info: {})
                } ask: {
                    PendingApprovalCard(approval: Sample.approval, wants: { ask = $0 + 34 }) { _, _, _ in }
                        .padding(.top, 20)
                        .padding([.horizontal, .bottom], 14)
                }
            }
            .background { TidePalette(look: .nudge, dark: scheme == .dark).page.ignoresSafeArea() }
        }
        .environment(\.privateValues, ["4711"])
        .environment(AppModel())
        .environment(WindowState())
    }
}

@MainActor private enum Sample {
    static let me = Player(id: "me", displayName: "Kari", address: nil)
    static let cabin = RoomRef(account: "preview", room: "cabin")

    static let dots: [RoomDots.Dot] = [
        .init(id: RoomRef(account: "preview", room: "mine"), name: "My room", running: false, waiting: false),
        .init(id: cabin, name: "Cabin", running: true, waiting: false),
        .init(id: RoomRef(account: "preview", room: "lobby"), name: "Lobby", running: false, waiting: true),
    ]

    static let coming: [ComingDay<RoomRef>] = {
        @MainActor func nudge(_ id: String, _ message: String, _ hours: Double, every: Double? = nil, to: Player? = nil) -> ComingNudge<RoomRef> {
            ComingNudge(
                RoomListNudge(
                    id: id, roomId: cabin.room, message: message,
                    fireAt: Date.now.addingTimeInterval(hours * 3600).timeIntervalSince1970 * 1000, every: every, privateTo: to),
                at: cabin, room: "Cabin")
        }
        return comingUp([
            nudge("1", "Take the bread out", 0.5), nudge("2", "Water the plants", 6, every: 86_400_000),
            nudge("3", "The door code is 4711", 26, to: me), nudge("4", "Order firewood", 50),
            nudge("5", "Call the plumber", 75),
        ])
    }()

    static let approval = Approval(
        id: "approval", summary: "Send the packing list to everyone in Cabin", status: .pending,
        requestedAt: Date.now.timeIntervalSince1970 * 1000, decidedBy: nil, decidedAt: nil, result: nil)

    /// A room with a question and its answer, and more if asked for.
    static func room(running: Bool = false, draft: String = "", asks: Bool = false, waits: Bool = false, secret: Bool = false) -> RoomModel {
        let now = Date.now.timeIntervalSince1970 * 1000
        let state = RoomState(
            room: Room(id: "mine", kind: .shared, name: "My room", members: [me]),
            live: Live(running: running, status: nil), approvals: asks ? [approval] : [],
            timeline: [
                .user(
                    id: "u", text: "What was the door code again?", author: me, sentAt: now - 60_000, clientId: nil,
                    requestId: nil, privateTo: nil, attachments: []),
                .answer(
                    id: "a", status: .done, error: nil,
                    parts: [.text(text: "It is 4711. The spare key is with ⟦PHONE1⟧, two doors down.")],
                    startedAt: now - 50_000, promptedBy: nil, privateTo: nil),
            ],
            pending: waits ? [PendingMessage(requestId: "p", text: "And the wifi?", whenBusy: nil, state: .sending)] : [])
        // It never connects.
        let client = try! NudgeClient(
            config: ClientConfig(
                server: "https://nudge.example", assistant: "robin", clientName: "preview", clientVersion: "0",
                platform: "ios", cachePath: nil),
            tokens: MemoryTokens())
        let model = RoomModel(
            ref: RoomRef(account: "preview", room: "mine"), client: client, observed: ObservedRoom(showing: state))
        model.draft = draft
        model.secret = secret
        return model
    }
}

#Preview("At rest") { TidePreview(room: Sample.room()) }

#Preview("Between two rooms") { TidePreview(side: 0.45, room: Sample.room()) }

#Preview("Working, with a message waiting") {
    TidePreview(line: .working("Searching the web"), room: Sample.room(running: true, draft: "Also bring wood", waits: true))
}

#Preview("Pulled up") { TidePreview(pull: 1, room: Sample.room()) }

#Preview("Half way up") { TidePreview(pull: 0.5, room: Sample.room()) }

#Preview("An approval") { TidePreview(swell: 1, line: .approvalHere(1), room: Sample.room(asks: true)) }

#Preview("A private message") { TidePreview(room: Sample.room(secret: true)) }

#Preview("Drops") {
    TidePreview(line: .quiet, drops: [(.working, "Cabin"), (.needsApproval, "Lobby"), (.done, "Trip")], room: Sample.room())
}

#Preview("Largest text") {
    TidePreview(room: Sample.room()).environment(\.dynamicTypeSize, .accessibility5)
}

#Preview("Dark") {
    TidePreview(room: Sample.room()).preferredColorScheme(.dark)
}
#endif
