import Nudge
import SwiftUI

/// Work the player left in another room, as a drop beside the composer: light drifts in it while
/// the work goes on, and it says when the work is done or waits for a yes. Tapping it goes there.
struct DropView: View {
    let state: Drop<RoomRef>.State
    let room: String
    let look: RobotLook
    let go: () -> Void
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date.now

    var body: some View {
        Button(action: go) {
            HStack(spacing: 8) {
                mark.frame(width: 28, height: 28)
                Text(room).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(state == .needsApproval ? .regular.tint(.orange.opacity(0.35)).interactive() : .regular.interactive(), in: .capsule)
        .contextMenu { Button("Dismiss", systemImage: "xmark", action: dismiss) }
        .accessibilityLabel(Text(label))
        .accessibilityHint(Text("Opens the room"))
        .accessibilityAction(named: Text("Dismiss"), dismiss)
        .sensoryFeedback(trigger: state) { _, now in
            switch now {
            case .done: .success
            case .needsApproval: .warning
            case .working: nil
            }
        }
    }

    @ViewBuilder private var mark: some View {
        switch state {
        case .working:
            let still = reduceMotion || PowerState.shared.low || scenePhase != .active
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { timeline in
                Circle()
                    .fill(.white)
                    .colorEffect(ShaderLibrary.tideDrop(
                        .boundingRect, .color(Color(hex: look.body.0)), .color(Color(hex: look.body.1)),
                        .float(still ? 0 : timeline.date.timeIntervalSince(start)), .float(0.8)))
            }
        case .needsApproval:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .done:
            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
        }
    }

    private var label: String {
        switch state {
        case .working: String(localized: "Working in \(room)")
        case .needsApproval: String(localized: "Needs approval in \(room)")
        case .done: String(localized: "Done in \(room)")
        }
    }
}
