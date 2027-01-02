// The one line above the composer: which of all that goes on is worth saying now.
import Foundation

public enum StatusLine<Place: Hashable & Sendable>: Equatable, Sendable {
    /// No connection; what is sent waits.
    case offline
    /// This many actions wait for a yes in the room on screen.
    case approvalHere(Int)
    /// And this many in another room.
    case approvalElsewhere(Int, room: String, place: Place)
    /// What the assistant does in the room on screen, in words.
    case working(String)
    /// The next nudge, within a day.
    case next(ComingNudge<Place>)
    case quiet

    /// What a tap on the line does.
    public enum Tap: Equatable, Sendable {
        /// Brings up the approval in the room on screen.
        case approval
        case room(Place)
        /// Shows the tool calls and thinking behind the answer.
        case activity
        case drawer
    }

    public var tap: Tap? {
        switch self {
        case .offline: nil
        case .approvalHere: .approval
        case .approvalElsewhere(_, _, let place): .room(place)
        case .working: .activity
        case .next, .quiet: .drawer
        }
    }

    /// The first that holds, in the order they matter: what stops everything, what waits for the
    /// player, what goes on, what comes next. `elsewhere` are the other rooms in the order shown.
    public init(
        online: Bool, approvalsHere: Int, elsewhere: [(place: Place, room: String, approvals: Int)],
        working: String?, next: ComingNudge<Place>?, now: Date = .now
    ) {
        if !online {
            self = .offline
        } else if approvalsHere > 0 {
            self = .approvalHere(approvalsHere)
        } else if let waiting = elsewhere.first(where: { $0.approvals > 0 }) {
            self = .approvalElsewhere(waiting.approvals, room: waiting.room, place: waiting.place)
        } else if let working, !working.isEmpty {
            self = .working(working)
        } else if let next, next.at.timeIntervalSince(now) < 24 * 60 * 60 {
            self = .next(next)
        } else {
            self = .quiet
        }
    }
}
