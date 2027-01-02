// The numbers behind the app's one surface on the iPhone (Tide): what shape it has for how far it
// is pulled up, where a drag leaves it, and what its round button does. Lengths are in points, and
// up is negative in drags, as in SwiftUI.
import Foundation

func clamp(_ x: Double, _ low: Double = 0, _ high: Double = 1) -> Double { min(high, max(low, x)) }
func mix(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }
/// From 0 to 1 with a soft start and end.
func smooth(_ x: Double) -> Double {
    let t = clamp(x)
    return t * t * (3 - 2 * t)
}

/// Past an edge the finger pulls less and less, never further than `room`, as a scroll view does.
public func rubber(_ x: Double, room: Double = 120) -> Double {
    guard room > 0 else { return 0 }
    return (x < 0 ? -1 : 1) * (1 - 1 / (abs(x) * 0.55 / room + 1)) * room
}

/// What the surface has to fit in and hold.
public struct SeaSpace: Equatable, Sendable {
    /// Height between the top safe area and the bottom one, the keyboard counted as the bottom.
    public var height: Double
    /// From the bottom of the screen to where `height` starts: the keyboard, or the home indicator.
    public var bottom: Double
    public var keyboard: Bool
    /// The composer's height.
    public var row: Double
    /// The height the approval would like.
    public var ask: Double
    /// The height of the strip under the surface at rest, with the rooms' dots; 0 without one.
    public var strip: Double

    public init(height: Double, bottom: Double, keyboard: Bool, row: Double, ask: Double, strip: Double = 0) {
        self.height = height
        self.bottom = bottom
        self.keyboard = keyboard
        self.row = row
        self.ask = ask
        self.strip = strip
    }

    /// The tallest the drawer gets.
    var drawer: Double { max(row, min(height - 96, 640)) }
    /// The tallest an approval gets, some of the conversation still above it.
    var tallestAsk: Double { max(row, height - 150) }
}

/// The surface at one moment.
public struct SeaShape: Equatable, Sendable {
    /// Its lower edge, from the bottom safe area; negative reaches into it.
    public var lift: Double
    public var height: Double
    /// Its distance from the sides.
    public var inset: Double
    public var radius: Double
    /// How much each of the things it holds shows, from 0 to 1.
    public var row: Double
    public var drawer: Double
    public var ask: Double
    /// And the line above it, and the strip under it.
    public var line: Double
    public var strip: Double

    /// The shape `pull` of the way to the drawer (0 at rest, 1 open, a little over when pulled past
    /// it) and `swell` of the way to an approval.
    public init(pull: Double, swell: Double, in space: SeaSpace) {
        let open = clamp(pull)
        // The strip takes the place of the gap of 8 there would be without it.
        let resting = (space.keyboard ? 8 : max(8 - space.bottom, -6)) + max(0, space.strip - 8)
        let opened = space.keyboard ? 8 : 8 - space.bottom
        let low = mix(space.row, min(max(space.ask, 120), space.tallestAsk), swell)
        lift = mix(resting, opened, open)
        height = max(0, mix(low, space.drawer, pull))
        inset = mix(12, 8, open)
        // Round as a pill when low, and round as the screen when it fills the bottom of it.
        let grown = clamp(max(open, space.keyboard ? 0 : swell))
        radius = min(height / 2, mix(28, 47, grown))
        row = 1 - smooth(swell * 1.6)
        drawer = smooth((pull - 0.12) * 1.6)
        ask = smooth((swell - 0.35) * 1.8)
        line = 1 - smooth((pull - 0.55) * 2.6)
        // Gone before the surface comes down over it.
        strip = 1 - smooth(pull * 4)
    }

    /// How high its upper edge is above the bottom of the screen.
    public func top(in space: SeaSpace) -> Double { space.bottom + lift + height }
}

/// How far to pull the surface so its upper edge is `top` above the bottom of the screen, where the
/// finger wants it. Past the open drawer it follows less and less.
public func seaPull(top: Double, in space: SeaSpace) -> Double {
    let open = SeaShape(pull: 1, swell: 0, in: space).top(in: space)
    if top > open { return 1 + rubber(top - open, room: 60) / 640 }
    var (low, high) = (0.0, 1.0)
    for _ in 0..<18 {
        let middle = (low + high) / 2
        if SeaShape(pull: middle, swell: 0, in: space).top(in: space) < top { low = middle } else { high = middle }
    }
    return low
}

/// Where a drag leaves something: its new place, and the speed it goes there with, in distances to
/// go a second, as a SwiftUI spring wants it.
public struct Settle<Value: Equatable & Sendable>: Equatable, Sendable {
    public var to: Value
    public var velocity: Double

    public init(to: Value, velocity: Double) {
        self.to = to
        self.velocity = velocity
    }
}

/// Whether the drawer ends open after a drag up or down let go at `pull`, `speed` points a second.
public func settleSea(pull: Double, speed: Double, in space: SeaSpace) -> Settle<Bool> {
    let open = pull - speed * 0.0006 > 0.42
    let way = SeaShape(pull: 1, swell: 0, in: space).top(in: space) - SeaShape(pull: 0, swell: 0, in: space).top(in: space)
    return Settle(to: open, velocity: springVelocity(-speed / max(way, 1), from: pull, to: open ? 1 : 0))
}

/// How far the rooms have moved for a sideways drag of `x`, in rooms from `index`: positive towards
/// the next one. There is nothing beyond the first and the last, so there it only gives a little.
public func roomOffset(_ x: Double, index: Int, count: Int, width: Double) -> Double {
    guard width > 0, count > 0 else { return 0 }
    let at = Double(index) - x / width
    let edge = clamp(at, 0, Double(count - 1))
    return edge + rubber((at - edge) * width) / width - Double(index)
}

/// The room a sideways drag ends in: this one, or one to a side, however fast it was.
public func settleRoom(x: Double, speed: Double, index: Int, count: Int, width: Double) -> Settle<Int> {
    guard width > 0, count > 0 else { return Settle(to: index, velocity: 0) }
    let thrown = (Double(index) - (x + speed * 0.18) / width).rounded()
    let to = Int(clamp(thrown, Double(max(0, index - 1)), Double(min(count - 1, index + 1))))
    let at = Double(index) + roomOffset(x, index: index, count: count, width: width)
    return Settle(to: to, velocity: springVelocity(-speed / width, from: at, to: Double(to)))
}

/// A speed as a share of the way left; none where there is no way to go, and never so much that
/// the spring throws the surface off the screen.
private func springVelocity(_ speed: Double, from: Double, to: Double) -> Double {
    let way = to - from
    return abs(way) < 0.001 ? 0 : clamp(speed / way, -30, 30)
}

/// Which way a drag on the composer goes, decided once, when it starts.
public enum SeaDrag: Equatable, Sendable {
    case rooms, drawer

    /// Nil for a drag that isn't the surface's: a sideways one on text being written moves the
    /// cursor, and nothing moves while an approval has the surface.
    public init?(x: Double, y: Double, onText: Bool, drawerOpen: Bool, approval: Bool) {
        if approval { return nil }
        if abs(x) > abs(y) {
            if onText || drawerOpen { return nil }
            self = .rooms
        } else {
            self = .drawer
        }
    }
}

/// What the composer's round button does.
public enum ComposerAction: Equatable, Sendable {
    case finishDictating, send, stop, dictate

    /// Sending comes before stopping: with something written, the player means to add it to the
    /// work that goes on.
    public init(dictating: Bool, hasContent: Bool, running: Bool) {
        self = dictating ? .finishDictating : hasContent ? .send : running ? .stop : .dictate
    }
}

/// The ribbon behind the composer: how high it stands, how far it has flowed and how much voice is
/// in it, each following what the robot does rather than jumping to it.
public struct RibbonFlow: Equatable, Sendable {
    public private(set) var rise: Double
    public private(set) var flow = 3.0
    public private(set) var level = 0.0
    private var speed: Double

    public init(rise: Double, speed: Double) {
        self.rise = rise
        self.speed = speed
    }

    /// Goes on by `seconds`; a long pause, as when the app was away, counts as one short frame.
    public mutating func advance(_ seconds: Double, rise: Double, speed: Double, level: Double) {
        let step = clamp(seconds, 0, 0.05)
        self.rise += (rise - self.rise) * min(1, step * 3)
        self.speed += (speed - self.speed) * min(1, step * 2.5)
        self.level += (level - self.level) * min(1, step * 9)
        flow += step * self.speed
    }
}

extension Array where Element == RoomListEntry {
    /// The rooms in an order that keeps still, for swiping from one to the next: the player's own,
    /// the shared ones by name, then the lobby.
    public var inPlace: [RoomListEntry] {
        func rank(_ kind: RoomKind) -> Int {
            switch kind {
            case .personal: 0
            case .shared: 1
            case .lobby: 2
            }
        }
        return sorted {
            let (a, b) = (rank($0.room.kind), rank($1.room.kind))
            if a != b { return a < b }
            let names = $0.room.name.localizedStandardCompare($1.room.name)
            return names == .orderedSame ? $0.room.id < $1.room.id : names == .orderedAscending
        }
    }
}
