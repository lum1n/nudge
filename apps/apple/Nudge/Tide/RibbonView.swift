import Nudge
import SwiftUI

/// The ribbon of light behind the composer, in the robot's colours: strong under its glass and faint
/// above it, where text is. It rises and flows with what
/// the robot does, and with the voice while the player dictates. Still for Reduce Motion, and not
/// there at all in Low Power Mode.
struct RibbonView: View {
    let mood: Mood
    let look: RobotLook
    var level: (@MainActor () -> Double)?
    /// Without a connection it sinks and loses its colour.
    var offline = false
    /// How high the composer's upper edge is above the bottom of the ribbon.
    var surface = 100.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var motion = RibbonMotion()

    var body: some View {
        if !PowerState.shared.low {
            Group {
                if reduceMotion {
                    ribbon(RibbonFlow(rise: water.rise, speed: 0))
                } else {
                    TimelineView(.animation(paused: scenePhase != .active)) { timeline in
                        ribbon(motion.flow(at: timeline.date, rise: water.rise, speed: water.speed, level: level?() ?? 0))
                    }
                }
            }
            .opacity(contrast == .increased ? 0.4 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func ribbon(_ flow: RibbonFlow) -> some View {
        let dark = scheme == .dark
        return Rectangle()
            .fill(.black)
            .colorEffect(ShaderLibrary.tideRibbon(
                .boundingRect,
                .color(start(of: look, dark: dark)), .color(Color(hex: look.body.1)),
                .float(flow.rise), .float(flow.flow), .float(flow.level), .float(offline ? 1 : 0), .float(dark ? 1 : 0), .float(surface)))
    }

    /// How high it stands, and how fast it flows.
    private var water: (rise: Double, speed: Double) {
        if offline { return (0.04, 0.12) }
        return switch mood {
        case .idle: (0.5, 0.35)
        case .listening: (0.55, 0.9)
        case .thinking: (0.75, 2.1)
        case .working: (0.62, 1.6)
        case .speaking: (0.85, 1.3)
        case .waiting: (0.5, 0.5)
        case .happy: (1.25, 1.1)
        case .puzzled: (0.5, 1.2)
        case .sad: (0.1, 0.2)
        case .asleep: (0.1, 0.12)
        }
    }
}

/// The ribbon's flow from one frame to the next. Not observed: each frame asks for it.
@MainActor private final class RibbonMotion {
    private var flow = RibbonFlow(rise: 0.1, speed: 0.35)
    private var last: Date?

    func flow(at date: Date, rise: Double, speed: Double, level: Double) -> RibbonFlow {
        flow.advance(last.map(date.timeIntervalSince) ?? 0, rise: rise, speed: speed, level: level)
        last = date
        return flow
    }
}

/// The ribbon's first colour, a little lighter on a light page. Here, as `tint` within a view is SwiftUI's.
private func start(of look: RobotLook, dark: Bool) -> Color {
    Color(hex: dark ? look.body.0 : tint(look.body.0, "#ffffff", 0.1))
}
