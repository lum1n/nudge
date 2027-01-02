#if os(iOS)
import Nudge
import SwiftUI

/// What is written in the room on screen, on the surface: files, the text, the private switch, and
/// one round button that sends, stops or listens. While the rooms are swiped, their names pass by
/// in the text field.
struct TideComposer: View {
    @Environment(\.tide) private var tide
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var room: RoomModel
    let name: String
    /// The room a swipe goes to, and how far it has come, in rooms.
    var neighbour: String?
    var side = 0.0
    /// The drawer is open: what is written looks for something in it, until it is sent.
    var finding = false
    /// How many lines it grows to before the text scrolls.
    var lines = 6
    var focused: FocusState<Bool>.Binding
    /// Where the text is on the screen, for drags that start on it.
    @Binding var field: CGRect
    let pan: SeaPan
    /// After something was sent.
    var sent: () -> Void = {}

    private var action: ComposerAction {
        ComposerAction(dictating: room.dictation.phase != .idle, hasContent: room.hasContent, running: room.running)
    }

    private var isPrivate: Bool { room.secret && room.canBePrivate }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AttachmentChips(drafts: room.attachments, imagesToModel: room.state?.room?.imagesToModel == true)
                .padding(.horizontal, 12)
                .padding(.top, room.attachments.drafts.isEmpty ? 0 : 10)
            Group {
                // The largest text needs the whole width.
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 0) {
                        text.padding(.horizontal, 12)
                        HStack(spacing: 4) {
                            attach
                            lock
                            Spacer(minLength: 0)
                            mic
                            round
                        }
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 2) {
                        attach
                        text
                        mic
                        lock
                        round
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 12)
            .contentShape(.rect)
            .gesture(pan)
        }
        .animation(.smooth, value: action)
        .modifier(DictationUpkeep(room: room))
    }

    private var attach: some View { AttachButton(drafts: room.attachments, plain: true) }

    private var placeholder: String {
        finding
            ? String(localized: "Find, or ask")
            : isPrivate ? String(localized: "Private message") : String(localized: "Message \(name)")
    }

    private var text: some View {
        let moving = side != 0
        let way = 180.0
        return ZStack(alignment: .leading) {
            TextField("", text: $room.draft, prompt: Text(verbatim: moving ? "" : placeholder).foregroundStyle(tide?.dim ?? .secondary), axis: .vertical)
                .lineLimit(1...lines)
                .textFieldStyle(.plain)
                .focused(focused)
                .accessibilityLabel(Text(verbatim: placeholder))
                .opacity(moving ? max(0, 1 - 2 * abs(side)) : 1)
                .offset(x: -side * way)
            if moving {
                Group {
                    if room.draft.isEmpty {
                        Text(verbatim: name).opacity(max(0, 1 - abs(side))).offset(x: -side * way)
                    }
                    if let neighbour {
                        Text(verbatim: neighbour).opacity(min(1, abs(side))).offset(x: ((side > 0 ? 1 : -1) - side) * way)
                    }
                }
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .clipped()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { field = $0 }
    }

    /// The mic next to the round button, while that does something else.
    @ViewBuilder private var mic: some View {
        if action == .send || action == .stop {
            MicButton(room: room, size: 44).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var lock: some View {
        if room.canBePrivate {
            Button { room.secret.toggle() } label: {
                Image(systemName: room.secret ? "lock.fill" : "lock.open")
                    .frame(width: 44, height: 44)
                    .background(room.secret ? fill : .clear, in: .circle)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(room.secret ? "Private: only you see it and the answer" : "Send privately")
            .accessibilityAddTraits(room.secret ? [.isToggle, .isSelected] : .isToggle)
        }
    }

    @ViewBuilder private var round: some View {
        switch action {
        case .dictate, .finishDictating:
            MicButton(room: room, size: 44).background(fill, in: .capsule)
        case .send:
            Button {
                room.send()
                sent()
            } label: {
                circle("arrow.up", tide?.onAccent ?? .white, on: tide?.accent ?? .accentColor)
            }
                .buttonStyle(.plain)
                .disabled(room.nothingToSend)
                .opacity(room.nothingToSend ? 0.4 : 1)
                .accessibilityLabel("Send")
                .keyboardShortcut(.return, modifiers: .command)
        case .stop:
            Button(action: room.stop) { circle("stop.fill", tide?.ink ?? .primary, on: fill) }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
                .keyboardShortcut(".", modifiers: .command)
        }
    }

    private var fill: Color { tide?.fill ?? .primary.opacity(0.08) }

    private func circle(_ symbol: String, _ ink: Color, on color: Color) -> some View {
        Image(systemName: symbol)
            .fontWeight(.semibold)
            .foregroundStyle(ink)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .background(color, in: .circle)
            .contentShape(.circle)
    }
}
#endif
