// Text with its private values under ink. The reader's own open while they are held, from where
// they are touched; the ones someone else hid never open, since they never came to this device.
import Nudge
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

extension EnvironmentValues {
    /// The values only the reader sees, at the assistant whose text is shown.
    @Entry var privateValues: [String] = []
}

struct InkText: View {
    @Environment(\.privateValues) private var values
    private let source: AttributedString
    /// Whether the ink can be held; not where the whole text is a button.
    var holds = true

    init(_ text: String, holds: Bool = true) {
        self.init(AttributedString(text), holds: holds)
    }

    init(_ text: AttributedString, holds: Bool = true) {
        source = text
        self.holds = holds
    }

    var body: some View {
        let pieces = InkPiece.all(in: source, values: values)
        if pieces.contains(where: { $0.kind != nil }) {
            CoveredText(pieces: pieces, holds: holds)
        } else {
            Text(source)
        }
    }
}

/// A stretch of a text, under ink when it has a `kind`.
struct InkPiece: Equatable {
    enum Kind: Hashable { case yours, hidden }

    var text: AttributedString
    var kind: Kind?

    static func all(in source: AttributedString, values: [String]) -> [InkPiece] {
        let runs = privateRuns(String(source.characters), values: values)
        var start = source.startIndex
        return runs.map { run in
            let end = source.characters.index(start, offsetBy: run.text.count)
            defer { start = end }
            switch run {
            case .plain: return InkPiece(text: AttributedString(source[start..<end]))
            case .yours: return InkPiece(text: AttributedString(source[start..<end]), kind: .yours)
            // Only as wide as the word; the ink over it stays.
            case .hidden: return InkPiece(text: AttributedString(String(localized: "hidden")), kind: .hidden)
            }
        }
    }

    /// What a screen reader says, and what is copied with the values covered.
    static func spoken(_ pieces: [InkPiece], open: Bool = false) -> String {
        pieces.map { piece in
            switch piece.kind {
            case .yours where !open: String(localized: "Private value")
            default: String(piece.text.characters)
            }
        }.joined()
    }
}

/// Marks the glyphs of a piece for the renderer.
private struct InkMark: TextAttribute {
    let id: Int
    let kind: InkPiece.Kind
}

private struct CoveredText: View {
    let pieces: [InkPiece]
    let holds: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    /// The value being held, or the last one that was, while it closes.
    @State private var held: Int?
    @State private var touch = CGPoint.zero
    @State private var seen = 0.0
    /// All of them, by the action for those who can't hold.
    @State private var showsAll = false
    @State private var onScreen = false

    private var hasYours: Bool { pieces.contains { $0.kind == .yours } }
    /// Plain covers instead of drifting ink.
    private var solid: Bool { reduceTransparency || contrast == .increased }
    private var still: Bool {
        solid || reduceMotion || !hasYours || !onScreen || scenePhase != .active || PowerState.shared.low
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: still)) { timeline in
            text
                .textRenderer(InkRenderer(
                    seen: seen, held: showsAll ? nil : held, touch: touch,
                    // A small number, for the shader's floats.
                    time: still ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600),
                    solid: solid))
        }
        .onScrollVisibilityChange(threshold: 0.01) { onScreen = $0 }
        // Selecting would copy what the ink covers; `CopyButton` asks first.
        .textSelection(.disabled)
        .coordinateSpace(.named(Self.space))
        .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            if holds, hasYours, let text = layouts.first {
                GeometryReader { proxy in holdAreas(text.layout, at: proxy[text.origin]) }
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: seen) { _, now in now == 1 && !showsAll }
        .accessibilityLabel(Text(verbatim: InkPiece.spoken(pieces, open: showsAll)))
        .accessibilityActions {
            if hasYours, holds {
                Button(showsAll ? "Cover private values" : "Show private values") { showAll(!showsAll) }
            }
        }
        .task(id: showsAll) {
            // Nobody lets go of an action, so it covers them again by itself.
            guard showsAll else { return }
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { showAll(false) }
        }
        .onChange(of: scenePhase) { _, phase in
            // Never open in the app switcher.
            if phase != .active { close(animated: false) }
        }
    }

    private static let space = "ink"

    /// One text of all the pieces, so it wraps as one, with the private ones marked.
    private var text: Text {
        var all = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: pieces.count)
        for (id, piece) in pieces.enumerated() {
            let text = Text(piece.text)
            all.appendInterpolation(piece.kind.map { text.customAttribute(InkMark(id: id, kind: $0)) } ?? text)
        }
        return Text(LocalizedStringKey(stringInterpolation: all))
    }

    private struct Area: Identifiable {
        let id: Int
        let mark: Int
        let box: CGRect
    }

    /// Something to hold over each of the reader's values, a finger's size at least.
    private func holdAreas(_ layout: Text.Layout, at origin: CGPoint) -> some View {
        var areas: [Area] = []
        for line in layout {
            for run in line {
                guard let mark = run[InkMark.self], mark.kind == .yours else { continue }
                areas.append(Area(id: areas.count, mark: mark.id, box: run.typographicBounds.rect))
            }
        }
        return ForEach(areas) { area in
            Color.clear
                .contentShape(.rect)
                .modifier(Hold(space: Self.space) { point in
                    showsAll = false
                    held = area.mark
                    touch = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.55, dampingFraction: 1)) { seen = 1 }
                } ended: {
                    close(animated: true)
                })
                .frame(width: max(44, area.box.width + 8), height: max(36, area.box.height + 6))
                .position(x: origin.x + area.box.midX, y: origin.y + area.box.midY)
        }
    }

    private func close(animated: Bool) {
        showsAll = false
        if animated {
            withAnimation(.easeOut(duration: reduceMotion ? 0.15 : 0.35)) { seen = 0 }
        } else {
            seen = 0
            held = nil
        }
    }

    private func showAll(_ show: Bool) {
        held = nil
        showsAll = show
        withAnimation(.easeOut(duration: 0.2)) { seen = show ? 1 : 0 }
    }
}

/// Draws the text, and ink in place of the private pieces. A covered value isn't drawn at all, so
/// it stays covered whatever becomes of the ink.
private struct InkRenderer: TextRenderer {
    /// How far the ink has opened, from 0 to 1.
    var seen: Double
    /// The value it opens over; all of the reader's when nil.
    var held: Int?
    var touch: CGPoint
    let time: Double
    let solid: Bool

    var animatableData: Double {
        get { seen }
        set { seen = newValue }
    }

    var displayPadding: EdgeInsets { EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let mark = run[InkMark.self] else {
                    context.draw(run)
                    continue
                }
                let open = mark.kind == .yours && (held == nil || held == mark.id) ? min(1, max(0, seen)) : 0
                if open > 0 {
                    var text = context
                    text.opacity = min(1, open * 1.6)
                    text.draw(run)
                }
                if open < 1 { cover(run.typographicBounds.rect, mark, open, in: context) }
            }
        }
    }

    private func cover(_ glyphs: CGRect, _ mark: InkMark, _ open: Double, in context: GraphicsContext) {
        let box = glyphs.insetBy(dx: -2, dy: -1)
        var ink = context
        // What someone else hid is a lighter, still stroke: there is nothing to open.
        ink.opacity = mark.kind == .yours ? 1 : 0.45
        let shape = Path(roundedRect: box, cornerRadius: min(7, box.height / 3))
        if solid || mark.kind == .hidden {
            ink.opacity *= 1 - open
            ink.fill(shape, with: .foreground)
        } else {
            ink.fill(shape, with: .shader(
                ShaderLibrary.tideInk(
                    .float4(box.minX, box.minY, box.width, box.height), .float2(touch.x, touch.y),
                    .float(open), .float(time + Double(mark.id) * 7), .color(.primary)),
                bounds: box))
        }
    }
}

/// Follows a finger or the pointer from a short hold until it lets go, wherever it moves meanwhile.
/// Moving before that scrolls, as anywhere.
private struct Hold: ViewModifier {
    let space: String
    let began: (CGPoint) -> Void
    let ended: () -> Void

    init(space: String, began: @escaping (CGPoint) -> Void, ended: @escaping () -> Void) {
        self.space = space
        self.began = began
        self.ended = ended
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content.gesture(TouchHold(space: space, began: began, ended: ended))
        #else
        content.gesture(PointerHold(space: space, began: began, ended: ended).gesture)
        #endif
    }
}

#if os(iOS)
private struct TouchHold: UIGestureRecognizerRepresentable {
    let space: String
    let began: (CGPoint) -> Void
    let ended: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.12
        return hold
    }

    func handleUIGestureRecognizerAction(_ hold: UILongPressGestureRecognizer, context: Context) {
        switch hold.state {
        case .began: began(context.converter.location(in: .named(space)))
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }
}
#else
@MainActor private struct PointerHold {
    let space: String
    let began: (CGPoint) -> Void
    let ended: () -> Void

    var gesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .onChanged { if $0.translation == .zero { began($0.startLocation) } }
            .onEnded { _ in ended() }
    }
}
#endif

/// Copies a message with the reader's private values in it, asking first; nothing for one without,
/// whose text can be selected.
struct CopyButton: View {
    @Environment(\.privateValues) private var values
    let text: String
    @State private var asking = false

    var body: some View {
        let pieces = InkPiece.all(in: AttributedString(text), values: values)
        if pieces.contains(where: { $0.kind == .yours }) {
            Button("Copy", systemImage: "doc.on.doc") { asking = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 32)
                .contentShape(.rect)
                .confirmationDialog("Copy your private values too?", isPresented: $asking, titleVisibility: .visible) {
                    Button("Copy without them") { copy(InkPiece.spoken(pieces)) }
                    Button("Copy everything") { copy(InkPiece.spoken(pieces, open: true)) }
                } message: {
                    Text("This message has values only you see. Copied, other apps can read them.")
                }
        }
    }

    private func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

/// Whether the device saves power: then nothing moves for show.
@MainActor @Observable
final class PowerState {
    static let shared = PowerState()
    private(set) var low = ProcessInfo.processInfo.isLowPowerModeEnabled

    private init() {
        // It lives as long as the app, and so does this.
        _ = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in PowerState.shared.low = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }
}
