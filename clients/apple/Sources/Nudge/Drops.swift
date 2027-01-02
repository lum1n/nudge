// Long work the player walked away from: each room that was working when they left it, shown as a
// drop beside the composer until they go back.
import Foundation

public struct Drop<Place: Hashable & Sendable>: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case working, needsApproval, done
    }

    public let place: Place
    public var state: State
    public var id: Place { place }
}

/// What the room list says about a room.
public struct RoomWork: Equatable, Sendable {
    public var running: Bool
    public var pendingApprovals: Int

    public init(running: Bool, pendingApprovals: Int) {
        self.running = running
        self.pendingApprovals = pendingApprovals
    }

    public init(_ entry: RoomListEntry) {
        self.init(running: entry.running, pendingApprovals: Int(entry.pendingApprovals))
    }
}

/// The drops of one window.
public struct Drops<Place: Hashable & Sendable>: Equatable, Sendable {
    /// In the order the rooms were left.
    public private(set) var all: [Drop<Place>] = []

    public init() {}

    /// The player went from `left` to `entered`. `working` is whether `left` was at work, as the
    /// room itself said: the room list may not have heard of a message sent just now.
    public mutating func move(from left: Place?, to entered: Place?, working: Bool) {
        if let left, left != entered, working, !all.contains(where: { $0.place == left }) {
            all.append(Drop(place: left, state: .working))
        }
        if let entered { remove(entered) }
    }

    /// The room list changed. A room no longer on it, deleted or left, loses its drop.
    public mutating func update(_ rooms: [Place: RoomWork]) {
        all = all.compactMap { drop in
            guard let work = rooms[drop.place] else { return nil }
            var drop = drop
            drop.state = work.pendingApprovals > 0 ? .needsApproval : work.running ? .working : .done
            return drop
        }
    }

    /// Takes a drop away: its room is on screen, or the player is done with it.
    public mutating func remove(_ place: Place) {
        all.removeAll { $0.place == place }
    }
}
