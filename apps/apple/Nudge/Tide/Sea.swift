#if os(iOS)
import Nudge
import SwiftUI
import UIKit

/// The one glass surface at the bottom of the iPhone, and the line above it. It holds the composer;
/// pulled up it is the drawer, and it grows into what waits for a yes. `SeaShape` says what it
/// looks like on the way, so the finger and a spring move it alike.
struct Sea<Line: View, Grip: View, Row: View, Drawer: View, Ask: View>: View, Animatable {
    /// How far it is pulled up to the drawer, and how far it has grown into an approval.
    var pull: Double
    var swell: Double
    var space: SeaSpace
    /// Mixed into the glass, for a yes or a private message.
    let tint: Color?
    @ViewBuilder let line: Line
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
                .padding(.horizontal, 16)
                .offset(y: -(shape.lift + shape.height + 4))
                .opacity(shape.line)
                .allowsHitTesting(shape.line > 0.5)
                .accessibilityHidden(shape.line < 0.5)
            surface(shape)
                .padding(.horizontal, shape.inset)
                .offset(y: -shape.lift)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var backing: Color {
        let page = Color(uiColor: .systemBackground)
        return tint.map { page.mix(with: $0, by: 0.35) } ?? page
    }

    private func surface(_ shape: SeaShape) -> some View {
        let outline = RoundedRectangle(cornerRadius: shape.radius, style: .continuous)
        return Color.clear
            .frame(height: shape.height)
            // Laid out at its full height and uncovered from the top, so nothing in it moves about.
            .overlay(alignment: .top) {
                if pull > 0.001 {
                    let full = max(0, SeaShape(pull: 1, swell: 0, in: space).height - space.row)
                    drawer
                        .frame(height: full)
                        .frame(height: max(0, min(full, shape.height - space.row)), alignment: .top)
                        .clipped()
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
            .overlay(alignment: .bottom) {
                row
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
            .clipShape(outline)
            .contentShape(outline)
            // The page's colour in the glass keeps the text on it readable over the ribbon.
            .glassEffect(.regular.tint(backing.opacity(0.5)), in: outline)
    }
}

/// The grabber: it says the composer opens, and a tap opens or closes it.
struct SeaGrip: View {
    let open: Bool
    let pan: SeaPan
    let toggle: () -> Void

    /// What the composer leaves free for it.
    static let height = 14.0

    var body: some View {
        Button(action: toggle) {
            Capsule()
                .fill(.secondary)
                .frame(width: 36, height: 5)
                .padding(.top, 6)
                .frame(maxWidth: .infinity, minHeight: open ? 32 : Self.height, alignment: .top)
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
