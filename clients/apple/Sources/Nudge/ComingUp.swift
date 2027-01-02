// What is coming: the nudges of every assistant the player uses, in one list by time.
import Foundation

/// A nudge that will fire, and where.
public struct ComingNudge<Place: Hashable & Sendable>: Identifiable, Equatable, Sendable {
    public struct ID: Hashable, Sendable {
        public let place: Place
        public let nudge: String
    }

    public let id: ID
    public let message: String
    /// The name of the room it fires in.
    public let room: String
    public let at: Date
    /// It comes again after it fired.
    public let repeats: Bool
    /// Only the player sees it.
    public let isPrivate: Bool

    public var place: Place { id.place }

    public init(_ nudge: RoomListNudge, at place: Place, room: String) {
        id = ID(place: place, nudge: nudge.id)
        message = nudge.message
        self.room = room
        at = Date(timeIntervalSince1970: nudge.fireAt / 1000)
        repeats = nudge.every != nil
        isPrivate = nudge.privateTo != nil
    }
}

/// The nudges of one day.
public struct ComingDay<Place: Hashable & Sendable>: Identifiable, Equatable, Sendable {
    /// When the day starts, in the calendar it was made with.
    public let start: Date
    public let nudges: [ComingNudge<Place>]
    public var id: Date { start }

    public init(start: Date, nudges: [ComingNudge<Place>]) {
        self.start = start
        self.nudges = nudges
    }
}

/// `nudges` from `now` on, soonest first, a group for each day in `calendar`. One that should have
/// fired is left out: it has, and the list hasn't heard, as when the device was offline. So is
/// someone else's private one, which comes without its text.
public func comingUp<Place>(
    _ nudges: [ComingNudge<Place>], now: Date = .now, calendar: Calendar = .current
) -> [ComingDay<Place>] {
    let ahead = nudges
        .filter { $0.at >= now && !$0.message.isEmpty }
        // The id settles those at the same moment, so the list keeps still.
        .sorted { ($0.at, $0.id.nudge) < ($1.at, $1.id.nudge) }
    var days: [ComingDay<Place>] = []
    var day: [ComingNudge<Place>] = []
    for nudge in ahead {
        if let first = day.first, !calendar.isDate(first.at, inSameDayAs: nudge.at) {
            days.append(ComingDay(start: calendar.startOfDay(for: first.at), nudges: day))
            day = []
        }
        day.append(nudge)
    }
    if let first = day.first {
        days.append(ComingDay(start: calendar.startOfDay(for: first.at), nudges: day))
    }
    return days
}
