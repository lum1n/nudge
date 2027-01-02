import Nudge
import SwiftUI

/// The line above the composer: the robot, and one sentence on what matters now. A tap goes to what
/// it says.
struct StatusLineView: View {
    @Environment(\.tide) private var tide
    @Environment(\.privateValues) private var privateValues
    let line: StatusLine<RoomRef>
    /// What is wrong with the connection, when the line says it is.
    var problem: String?
    let mood: Mood
    let look: RobotLook
    var level: (@MainActor () -> Double)?
    /// Stops the answer, when the composer's own button does something else.
    var stop: (() -> Void)?
    let tap: (StatusLine<RoomRef>.Tap) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button { if let goes = line.tap { tap(goes) } } label: {
                HStack(spacing: 9) {
                    AvatarView(mood: line == .offline ? .asleep : mood, appearance: look, size: 28, level: level)
                    sentence
                        .modifier(Sheen(on: working))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .contentTransition(.opacity)
                        // The ribbon passes behind; a soft patch of the page keeps the words readable on it.
                        .background {
                            if let tide {
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(tide.page.opacity(tide.dark ? 0.8 : 0.7))
                                    .padding(.horizontal, -12)
                                    .padding(.vertical, -6)
                                    .blur(radius: 7)
                            }
                        }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(line.tap != nil)
            .accessibilityHint(hint)
            // Read out as it changes, without taking the focus from what is being written.
            .accessibilityAddTraits(.updatesFrequently)
            if let stop {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
        }
        .animation(.smooth, value: line)
    }

    private var working: Bool { if case .working = line { true } else { false } }

    @ViewBuilder private var sentence: some View {
        switch line {
        case .offline: Text(problem ?? String(localized: "Offline. Reconnecting…"))
        case .approvalHere(let count): count == 1 ? Text("Waiting for your approval") : Text("\(count) approvals wait for you")
        case .approvalElsewhere(let count, let room, _): Text("\(count) to approve in \(room)")
        case .working(let what): Text(what)
        case .next(let nudge):
            HStack(spacing: 4) {
                if nudge.isPrivate { Image(systemName: "lock.fill").imageScale(.small).accessibilityLabel("Only you") }
                // Short enough that the time still shows.
                let message = shortened(nudge.message, to: 34, values: privateValues)
                InkText(String(localized: "Next: \(message), \(when(nudge.at))"), holds: false)
            }
        case .quiet: Text("Nothing is waiting").foregroundStyle(.secondary)
        }
    }

    private func when(_ at: Date) -> String {
        Calendar.current.isDateInToday(at)
            ? at.formatted(.dateTime.hour().minute())
            : at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private var hint: Text {
        switch line.tap {
        case .approval: Text("Shows the approval")
        case .room: Text("Opens the room")
        case .activity: Text("Shows what it is doing")
        case .drawer: Text("Opens rooms and what is coming")
        case nil: Text(verbatim: "")
        }
    }
}

/// A dot for each room, in a thin strip under the composer. Swiping it goes from room to room, as on
/// the composer, and a tap opens the drawer.
struct RoomDots: View {
    /// One room's dot.
    struct Dot: Identifiable, Equatable {
        let id: RoomRef
        var name: String
        var running: Bool
        var waiting: Bool
    }

    static let height = 18.0

    let dots: [Dot]
    let index: Int
    /// How far a swipe has moved the rooms, in rooms.
    var side = 0.0
    let open: () -> Void
    /// Goes to the room this many places on; for those who can't swipe.
    let step: (Int) -> Void

    /// The dots nearest the room on screen: with many rooms the drawer is the way.
    var body: some View {
        let first = max(0, min(index - 3, dots.count - 7))
        return Button { open() } label: {
            HStack(spacing: 5) {
                ForEach(Array(dots.enumerated().dropFirst(first).prefix(7)), id: \.element.id) { place, dot in
                    let near = max(0, 1 - abs(Double(place - index) - side))
                    Capsule()
                        .fill(dot.waiting ? AnyShapeStyle(.orange) : dot.running ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .frame(width: 6 + 12 * near, height: 6)
                        .opacity(dot.waiting || dot.running ? 1 : 0.3 + 0.7 * near)
                }
            }
            .padding(.horizontal, 24)
            .frame(minWidth: 140, minHeight: Self.height)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Rooms and actions"))
        .accessibilityValue(value)
        .accessibilityHint(Text("Opens rooms and what is coming"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private var value: Text {
        guard dots.indices.contains(index) else { return Text(verbatim: "") }
        let waiting = dots.count { $0.waiting }
        return waiting == 0
            ? Text("\(dots[index].name), \(index + 1) of \(dots.count)")
            : Text("\(dots[index].name), \(index + 1) of \(dots.count), approvals wait in \(waiting)")
    }
}

/// Light that passes over a text while something goes on.
private struct Sheen: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let on: Bool

    func body(content: Content) -> some View {
        let still = !on || reduceMotion || PowerState.shared.low || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { timeline in
            let way = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
            // From before the text's start to past its end.
            let at = still ? -1 : way * 2 - 0.5
            content.mask {
                LinearGradient(
                    colors: [.black, .black.opacity(0.4), .black],
                    startPoint: UnitPoint(x: at - 0.35, y: 0.5), endPoint: UnitPoint(x: at + 0.35, y: 0.5))
            }
        }
    }
}
