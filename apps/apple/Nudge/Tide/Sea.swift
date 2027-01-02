#if os(iOS)
import Nudge
import SwiftUI
import UIKit

/// The one glass surface at the bottom of the iPhone, and the line above it. It holds the composer;
/// pulled up it is the drawer, and it grows into what waits for a yes. `SeaShape` says what it
/// looks like on the way, so the finger and a spring move it alike.
struct Sea<Line: View, Strip: View, Grip: View, Row: View, Drawer: View, Ask: View>: View, Animatable {
    /// How far it is pulled up to the drawer, and how far it has grown into an approval.
    var pull: Double
    var swell: Double
    var space: SeaSpace
    let look: RobotLook
    /// Dark on a light page and light on a dark one, while what is written stays private.
    let secret: Bool
    @ViewBuilder let line: Line
    /// Under it at rest, `SeaSpace.strip` high.
    @ViewBuilder let strip: Strip
    /// The grabber along its upper edge, which says it can be pulled up.
    @ViewBuilder let grip: Grip
    @ViewBuilder let row: Row
    @ViewBuilder let drawer: Drawer
    @ViewBuilder let ask: Ask

    /// The approval's height too: it is known only once its text is laid out.
    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(pull, AnimatablePair(swell, space.ask)) }
        set {
            pull = newValue.first
            swell = newValue.second.first
            space.ask = newValue.second.second
        }
    }

    var body: some View {
        let shape = SeaShape(pull: pull, swell: swell, in: space)
        ZStack(alignment: .bottom) {
            line
                .padding(.horizontal, 18)
                .modifier(TideStyle(look: look))
                .offset(y: -(shape.lift + shape.height + 4))
                .opacity(shape.line)
                .allowsHitTesting(shape.line > 0.5)
                .accessibilityHidden(shape.line < 0.5)
            strip
                .frame(height: space.strip)
                .modifier(TideStyle(look: look))
                .offset(y: space.strip - shape.lift)
                .opacity(shape.strip)
                .allowsHitTesting(shape.strip > 0.5)
                .accessibilityHidden(shape.strip < 0.5)
            SeaSurface(shape: shape, secret: secret) { held(shape) }
                .modifier(TideStyle(look: look, flipped: secret))
                .animation(.smooth, value: secret)
                .padding(.horizontal, shape.inset)
                .offset(y: -shape.lift)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// What it holds: the composer along its upper edge, and under it the drawer it uncovers.
    private func held(_ shape: SeaShape) -> some View {
        Color.clear
            .frame(height: shape.height)
            // Laid out at its full height and uncovered from the top, so nothing in it moves about.
            .overlay(alignment: .top) {
                if pull > 0.001 {
                    let full = max(0, SeaShape(pull: 1, swell: 0, in: space).height - space.row)
                    drawer
                        .frame(height: full)
                        .frame(height: max(0, min(full, shape.height - space.row)), alignment: .top)
                        .clipped()
                        .padding(.top, space.row)
                        .opacity(shape.drawer)
                        .allowsHitTesting(pull > 0.5)
                        .accessibilityHidden(pull < 0.5)
                }
            }
            .overlay(alignment: .top) {
                if swell > 0.001 {
                    ask
                        .frame(height: SeaShape(pull: 0, swell: 1, in: space).height, alignment: .top)
                        .opacity(shape.ask)
                        .allowsHitTesting(swell > 0.5)
                        .accessibilityHidden(swell < 0.5)
                }
            }
            .overlay(alignment: .top) {
                row
                    // As high as its text and files want, not as high as the surface is: the surface
                    // takes its height from here, and would otherwise hold it at one line.
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(shape.row)
                    .allowsHitTesting(shape.row > 0.5)
                    .accessibilityHidden(shape.row < 0.5)
            }
            .overlay(alignment: .top) {
                grip
                    .opacity(shape.row)
                    .allowsHitTesting(shape.row > 0.5)
                    .accessibilityHidden(shape.row < 0.5)
            }
    }
}

/// The glass itself, in the colours around it.
private struct SeaSurface<Held: View>: View {
    @Environment(\.tide) private var tide
    let shape: SeaShape
    let secret: Bool
    @ViewBuilder let held: Held

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: shape.radius, style: .continuous)
        // More where there is more to read.
        let veil = secret ? 0.87 : (tide?.dark == true ? 0.65 : 0.6) + 0.2 * max(shape.drawer, shape.ask)
        held
            .background((tide?.glass ?? .clear).opacity(veil))
            .clipShape(outline)
            .contentShape(outline)
            .glassEffect(.regular, in: outline)
            .overlay { outline.strokeBorder(tide?.hairline ?? .clear).allowsHitTesting(false) }
    }
}

/// Keeps the ribbon at the surface's upper edge as that moves.
struct RibbonPlace<Ribbon: View>: View, Animatable {
    var pull: Double
    var swell: Double
    var space: SeaSpace
    @ViewBuilder let ribbon: Ribbon

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(pull, AnimatablePair(swell, space.ask)) }
        set {
            pull = newValue.first
            swell = newValue.second.first
            space.ask = newValue.second.second
        }
    }

    var body: some View {
        let shape = SeaShape(pull: pull, swell: swell, in: space)
        // An overlay, as it is taller than what the keyboard leaves: in the layout it would push the
        // composer down behind the keyboard.
        Color.clear.overlay(alignment: .bottom) {
            ribbon
                .frame(height: 560)
                // Its sheets start 170 above its lower edge, which is well below the composer's.
                .offset(y: 122 - (shape.lift + shape.height - space.row))
        }
    }
}

/// Fades the conversation out under the clock and above the surface and its line, so nothing said
/// crosses the ribbon.
struct PageFade: ViewModifier, Animatable {
    var pull: Double
    var swell: Double
    var space: SeaSpace
    /// The height of the line above the surface.
    let line: Double

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(pull, AnimatablePair(swell, space.ask)) }
        set {
            pull = newValue.first
            swell = newValue.second.first
            space.ask = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        let shape = SeaShape(pull: pull, swell: swell, in: space)
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 36)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 32)
                Color.clear.frame(height: max(0, shape.lift + shape.height + 4 + line))
            }
            .padding(.top, -22)
        }
    }
}

/// The grabber: it says the composer opens, and a tap opens or closes it.
struct SeaGrip: View {
    let open: Bool
    let pan: SeaPan
    let toggle: () -> Void

    private static var height: Double { 16 }

    var body: some View {
        Button(action: toggle) {
            Capsule()
                .fill(.primary.opacity(0.25))
                .frame(width: 36, height: 4)
                .padding(.top, 5)
                .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .top)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .gesture(pan)
        .accessibilityLabel(open ? "Close" : "Open rooms and actions")
    }
}

/// A drag on the surface. UIKit's, as it can decline before it begins: the text field then keeps
/// the touch, and once it does begin, the button under the finger lets go of it.
struct SeaPan: UIGestureRecognizerRepresentable {
    /// Whether the drag is the surface's: where it started, on the screen, and which way it goes.
    let begins: @MainActor (_ start: CGPoint, _ way: CGPoint) -> Bool
    let moved: @MainActor (CGPoint) -> Void
    /// Let go of, or taken by the system; then with no speed.
    let ended: @MainActor (_ way: CGPoint, _ speed: CGPoint) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var begins: @MainActor (CGPoint, CGPoint) -> Bool

        init(begins: @escaping @MainActor (CGPoint, CGPoint) -> Bool) { self.begins = begins }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let way = pan.translation(in: pan.view?.window)
            let at = pan.location(in: pan.view?.window)
            return begins(CGPoint(x: at.x - way.x, y: at.y - way.y), way)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(begins: begins) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.begins = begins
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // In the window, as the surface itself moves with the finger.
        let way = pan.translation(in: pan.view?.window)
        switch pan.state {
        case .changed: moved(way)
        case .ended: ended(way, pan.velocity(in: pan.view?.window))
        case .cancelled, .failed: ended(way, .zero)
        default: break
        }
    }
}
#endif
