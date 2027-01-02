import Foundation
import Nudge
import XCTest

final class TideTests: XCTestCase {
    private let resting = SeaSpace(height: 750, bottom: 34, keyboard: false, row: 56, ask: 260)
    private let typing = SeaSpace(height: 450, bottom: 336, keyboard: true, row: 56, ask: 260)

    // MARK: The surface

    func testShapeGoesFromTheComposerToTheDrawer() {
        let low = SeaShape(pull: 0, swell: 0, in: resting)
        XCTAssertEqual(low.height, 56)
        XCTAssertEqual(low.lift, -6)
        XCTAssertEqual([low.row, low.drawer, low.ask, low.line], [1, 0, 0, 1])
        let open = SeaShape(pull: 1, swell: 0, in: resting)
        XCTAssertEqual(open.height, 640)
        XCTAssertEqual(open.top(in: resting), 648)
        XCTAssertEqual([open.row, open.drawer, open.line], [1, 1, 0])
    }

    func testShapeStandsOnTheKeyboardAndClearOfAScreenWithoutHomeIndicator() {
        XCTAssertEqual(SeaShape(pull: 0, swell: 0, in: typing).lift, 8)
        let button = SeaSpace(height: 600, bottom: 0, keyboard: false, row: 56, ask: 0)
        XCTAssertEqual(SeaShape(pull: 0, swell: 0, in: button).lift, 8)
        XCTAssertEqual(SeaShape(pull: 1, swell: 0, in: button).lift, 8)
    }

    func testApprovalTakesTheComposersPlaceAndLeavesRoomAbove() {
        let ask = SeaShape(pull: 0, swell: 1, in: resting)
        XCTAssertEqual(ask.height, 260)
        XCTAssertEqual([ask.row, ask.ask], [0, 1])
        var long = resting
        long.ask = 4000
        XCTAssertEqual(SeaShape(pull: 0, swell: 1, in: long).height, 600)
    }

    func testShapeSurvivesAScreenWithNoRoom() {
        let none = SeaSpace(height: 60, bottom: 0, keyboard: true, row: 56, ask: 900)
        for (pull, swell) in [(0.0, 0.0), (1, 0), (0, 1), (-0.2, 0), (1.1, 0)] {
            let shape = SeaShape(pull: pull, swell: swell, in: none)
            XCTAssertGreaterThanOrEqual(shape.height, 0)
            XCTAssertGreaterThanOrEqual(shape.radius, 0)
        }
    }

    func testPullKeepsTheEdgeUnderTheFinger() {
        for space in [resting, typing] {
            for wanted in [0.1, 0.35, 0.8] {
                let top = SeaShape(pull: wanted, swell: 0, in: space).top(in: space)
                XCTAssertEqual(seaPull(top: top, in: space), wanted, accuracy: 0.001)
            }
        }
        XCTAssertEqual(seaPull(top: 0, in: resting), 0, accuracy: 0.001)
        let past = seaPull(top: 900, in: resting)
        XCTAssertGreaterThan(past, 1)
        XCTAssertLessThan(past, 1.1)
    }

    func testADragBetweenTheLevelsSettlesByPlaceAndSpeed() {
        XCTAssertFalse(settleSea(pull: 0.3, speed: 0, in: resting).to)
        XCTAssertTrue(settleSea(pull: 0.6, speed: 0, in: resting).to)
        // A flick up opens it from low down, and one down closes it from high up.
        let up = settleSea(pull: 0.15, speed: -900, in: resting)
        XCTAssertTrue(up.to)
        XCTAssertGreaterThan(up.velocity, 0)
        let down = settleSea(pull: 0.85, speed: 1200, in: resting)
        XCTAssertFalse(down.to)
        // Towards where it goes, so positive too.
        XCTAssertGreaterThan(down.velocity, 0)
        XCTAssertEqual(settleSea(pull: 1, speed: -400, in: resting).velocity, 0)
    }

    func testRubberGivesLessAndLess() {
        XCTAssertEqual(rubber(0), 0)
        XCTAssertEqual(rubber(-50), -rubber(50))
        XCTAssertGreaterThan(rubber(50), rubber(100) - rubber(50))
        XCTAssertLessThan(rubber(100_000), 120)
    }

    // MARK: Rooms

    func testSwipingGoesOneRoomAtATimeAndStopsAtTheEnds() {
        XCTAssertEqual(settleRoom(x: -120, speed: 0, index: 1, count: 4, width: 400).to, 1)
        XCTAssertEqual(settleRoom(x: -220, speed: 0, index: 1, count: 4, width: 400).to, 2)
        XCTAssertEqual(settleRoom(x: 60, speed: 1200, index: 1, count: 4, width: 400).to, 0)
        XCTAssertEqual(settleRoom(x: -300, speed: -9000, index: 0, count: 4, width: 400).to, 1)
        XCTAssertEqual(settleRoom(x: 300, speed: 2000, index: 0, count: 4, width: 400).to, 0)
        XCTAssertEqual(settleRoom(x: -300, speed: -2000, index: 0, count: 1, width: 400).to, 0)
        XCTAssertEqual(settleRoom(x: -300, speed: 0, index: 0, count: 0, width: 400).to, 0)
        XCTAssertEqual(roomOffset(-200, index: 1, count: 4, width: 400), 0.5)
        XCTAssertGreaterThan(roomOffset(200, index: 0, count: 4, width: 400), -0.3)
    }

    func testRoomsKeepTheirPlace() {
        let entry = { (id: String, kind: RoomKind, name: String, at: Double) in
            RoomListEntry(room: Room(id: id, kind: kind, name: name, members: []), running: false, pendingApprovals: 0, lastItemAt: at)
        }
        let rooms = [
            entry("lobby", .lobby, "Lobby", 9), entry("b", .shared, "Trip 10", 8), entry("c", .shared, "Trip 9", 1),
            entry("a", .shared, "cabin", 2), entry("me", .personal, "Vegard", 0),
        ]
        XCTAssertEqual(rooms.inPlace.map(\.room.id), ["me", "a", "c", "b", "lobby"])
    }

    // MARK: Drags and the button

    func testDragsOnTextMoveTheCursor() {
        XCTAssertNil(SeaDrag(x: 30, y: 4, onText: true, drawerOpen: false, approval: false))
        XCTAssertEqual(SeaDrag(x: 30, y: 4, onText: false, drawerOpen: false, approval: false), .rooms)
        XCTAssertEqual(SeaDrag(x: 4, y: -30, onText: true, drawerOpen: false, approval: false), .drawer)
        XCTAssertNil(SeaDrag(x: 30, y: 4, onText: false, drawerOpen: true, approval: false))
        XCTAssertNil(SeaDrag(x: 4, y: -30, onText: false, drawerOpen: false, approval: true))
    }

    func testTheButtonDoesWhatIsNext() {
        XCTAssertEqual(ComposerAction(dictating: true, hasContent: true, running: true), .finishDictating)
        XCTAssertEqual(ComposerAction(dictating: false, hasContent: true, running: true), .send)
        XCTAssertEqual(ComposerAction(dictating: false, hasContent: false, running: true), .stop)
        XCTAssertEqual(ComposerAction(dictating: false, hasContent: false, running: false), .dictate)
    }

    func testRibbonFollowsAndIgnoresPauses() {
        var ribbon = RibbonFlow(rise: 0.5, speed: 0.35)
        ribbon.advance(3600, rise: 1, speed: 2, level: 1)
        XCTAssertLessThan(ribbon.flow, 3.1)
        XCTAssertLessThan(ribbon.rise, 0.6)
        for _ in 0..<600 { ribbon.advance(1.0 / 60, rise: 1, speed: 2, level: 1) }
        XCTAssertEqual(ribbon.rise, 1, accuracy: 0.01)
        XCTAssertEqual(ribbon.level, 1, accuracy: 0.01)
    }
}

final class StatusLineTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func nudge(in seconds: Double) -> ComingNudge<String> {
        ComingNudge(
            RoomListNudge(id: "n", roomId: "r", message: "Bins", fireAt: (now.timeIntervalSince1970 + seconds) * 1000, every: nil),
            at: "r", room: "Home")
    }

    private func line(
        online: Bool = true, here: Int = 0, elsewhere: [(place: String, room: String, approvals: Int)] = [],
        working: String? = nil, next: ComingNudge<String>? = nil
    ) -> StatusLine<String> {
        StatusLine(online: online, approvalsHere: here, elsewhere: elsewhere, working: working, next: next, now: now)
    }

    func testWhatMattersMostWins() {
        let elsewhere = [(place: "a", room: "Family", approvals: 0), (place: "b", room: "Cabin", approvals: 1)]
        let next = nudge(in: 60)
        XCTAssertEqual(line(online: false, here: 1, elsewhere: elsewhere, working: "Thinking…", next: next), .offline)
        XCTAssertEqual(line(here: 2, elsewhere: elsewhere, working: "Thinking…", next: next), .approvalHere(2))
        XCTAssertEqual(
            line(elsewhere: elsewhere, working: "Thinking…", next: next), .approvalElsewhere(1, room: "Cabin", place: "b"))
        XCTAssertEqual(line(working: "Thinking…", next: next), .working("Thinking…"))
        XCTAssertEqual(line(working: "", next: next), .next(next))
        XCTAssertEqual(line(), .quiet)
    }

    func testOnlyANudgeWithinADayIsNext() {
        XCTAssertEqual(line(next: nudge(in: 23 * 3600)), .next(nudge(in: 23 * 3600)))
        XCTAssertEqual(line(next: nudge(in: 25 * 3600)), .quiet)
    }

    func testATapGoesToWhatTheLineSays() {
        XCTAssertNil(line(online: false).tap)
        XCTAssertEqual(line(here: 1).tap, .approval)
        XCTAssertEqual(line(elsewhere: [(place: "b", room: "Cabin", approvals: 1)]).tap, .room("b"))
        XCTAssertEqual(line(working: "Thinking…").tap, .activity)
        XCTAssertEqual(line().tap, .drawer)
    }
}

final class DropsTests: XCTestCase {
    private let working = RoomWork(running: true, pendingApprovals: 0)
    private let quiet = RoomWork(running: false, pendingApprovals: 0)

    func testARoomLeftAtWorkBecomesADropUntilItIsVisited() {
        var drops = Drops<String>()
        drops.move(from: nil, to: "a", working: false)
        drops.move(from: "a", to: "b", working: true)
        XCTAssertEqual(drops.all.map(\.place), ["a"])
        XCTAssertEqual(drops.all.first?.state, .working)
        drops.move(from: "b", to: "a", working: false)
        XCTAssertTrue(drops.all.isEmpty)
    }

    func testADropFinishesOrAsks() {
        var drops = Drops<String>()
        drops.move(from: "a", to: "b", working: true)
        drops.update(["a": working, "b": quiet])
        XCTAssertEqual(drops.all.first?.state, .working)
        drops.update(["a": RoomWork(running: true, pendingApprovals: 1), "b": quiet])
        XCTAssertEqual(drops.all.first?.state, .needsApproval)
        drops.update(["a": quiet, "b": quiet])
        XCTAssertEqual(drops.all.first?.state, .done)
        // It took up the work again, as after an approval.
        drops.update(["a": working, "b": quiet])
        XCTAssertEqual(drops.all.first?.state, .working)
    }

    func testLeavingTwiceMakesOneDropAndADeletedRoomNone() {
        var drops = Drops<String>()
        drops.move(from: "a", to: "b", working: true)
        drops.move(from: "a", to: "c", working: true)
        XCTAssertEqual(drops.all.count, 1)
        // The same room again, as when a window comes back.
        drops.move(from: "c", to: "c", working: true)
        XCTAssertEqual(drops.all.count, 1)
        drops.update(["b": quiet, "c": quiet])
        XCTAssertTrue(drops.all.isEmpty)
    }

    func testAQuietRoomLeavesNothing() {
        var drops = Drops<String>()
        drops.move(from: "a", to: "b", working: false)
        drops.update(["a": working, "b": quiet])
        XCTAssertTrue(drops.all.isEmpty)
    }
}

final class ComingUpTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func nudge(_ id: String, _ at: Date, message: String? = nil, every: Double? = nil, privateTo: Player? = nil) -> ComingNudge<String> {
        ComingNudge(
            RoomListNudge(id: id, roomId: "r", message: message ?? id, fireAt: at.timeIntervalSince1970 * 1000, every: every, privateTo: privateTo),
            at: "r", room: "Home")
    }

    func testNudgesAreGroupedByDayAcrossMidnight() {
        let oslo = calendar("Europe/Oslo")
        let at = { (day: Int, hour: Int, minute: Int) in
            oslo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let nudges = [nudge("late", at(31, 23, 59)), nudge("new", at(32, 0, 0)), nudge("gone", at(31, 8, 0)), nudge("soon", at(31, 21, 0))]
        let days = comingUp(nudges, now: at(31, 20, 0), calendar: oslo)
        XCTAssertEqual(days.map { $0.nudges.map(\.message) }, [["soon", "late"], ["new"]])
        XCTAssertEqual(days.map(\.start), [at(31, 0, 0), at(32, 0, 0)])
    }

    func testTheDayIsTheReadersOwn() {
        let at = Date(timeIntervalSince1970: 1_798_740_000) // 2026-12-31 18:00 UTC
        let nudges = [nudge("a", at), nudge("b", at.addingTimeInterval(3 * 3600))]
        XCTAssertEqual(comingUp(nudges, now: at, calendar: calendar("UTC")).count, 1)
        // Midnight falls between them in Istanbul: 21:00 and 00:00.
        XCTAssertEqual(comingUp(nudges, now: at, calendar: calendar("Europe/Istanbul")).count, 2)
    }

    func testRepeatsAndPrivateOnesAreMarkedAndEmptyOnesLeftOut() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let bo = Player(id: "bo", displayName: "Bo", address: nil)
        let nudges = [
            nudge("daily", now + 60, every: 86_400_000), nudge("mine", now + 120, privateTo: bo),
            nudge("theirs", now + 30, message: "", privateTo: bo),
        ]
        let shown = comingUp(nudges, now: now, calendar: calendar("UTC")).flatMap(\.nudges)
        XCTAssertEqual(shown.map(\.message), ["daily", "mine"])
        XCTAssertEqual(shown.map(\.repeats), [true, false])
        XCTAssertEqual(shown.map(\.isPrivate), [false, true])
    }
}

final class PrivateTextTests: XCTestCase {
    func testValuesAreCoveredAsWholeWords() {
        XCTAssertEqual(
            privateRuns("Ask Ann, not Hannah or Annette.", values: ["Ann"]),
            [.plain("Ask "), .yours("Ann"), .plain(", not Hannah or Annette.")])
        XCTAssertEqual(privateRuns("(ANN)", values: ["ann"]), [.plain("("), .yours("ANN"), .plain(")")])
        XCTAssertEqual(privateRuns("Anns and Ann's", values: ["Ann"]), [
            .yours("Ann"), .plain("s and "), .yours("Ann"), .plain("'s"),
        ])
    }

    func testOverlappingValuesAreCoveredWhole() {
        XCTAssertEqual(
            privateRuns("To Ann Lee Berg today", values: ["Ann Lee", "Lee Berg", "Lee"]),
            [.plain("To "), .yours("Ann Lee Berg"), .plain(" today")])
    }

    func testSpacesSignsAndEmoji() {
        XCTAssertEqual(
            privateRuns("Storgata  12\nB 👩‍👩‍👧 +47 912 34 567.", values: ["Storgata 12 B", "+47 912 34 567"]),
            [.yours("Storgata  12\nB"), .plain(" 👩‍👩‍👧 "), .yours("+47 912 34 567"), .plain(".")])
        XCTAssertEqual(privateRuns("Blåbærveien", values: ["BLÅBÆRVEIEN"]), [.yours("Blåbærveien")])
    }

    func testOneCharacterValuesAreLeftAlone() {
        XCTAssertEqual(privateRuns("a b", values: ["a", " b ", "", "  "]), [.plain("a b")])
        XCTAssertEqual(privateRuns("", values: ["ann"]), [])
    }

    func testPlaceholdersAreHidden() {
        XCTAssertEqual(
            privateRuns("⟦EMAIL1⟧ at ⟦PLACE:home-2⟧, ⟦no⟧ EMAIL1", values: ["EMAIL1", "home"]),
            [.hidden("⟦EMAIL1⟧"), .plain(" at "), .hidden("⟦PLACE:home-2⟧"), .plain(", ⟦no⟧ "), .yours("EMAIL1")])
    }

    func testRunsMakeUpTheText() {
        let text = "Ann ⟦NAME3⟧ — Ann, Annes  ann\n⟦X"
        XCTAssertEqual(privateRuns(text, values: ["Ann", "Annes  ann"]).map(\.text).joined(), text)
    }

    func testTheStripLiftsTheSurfaceOnlyAtRest() {
        for (bottom, keyboard, lift) in [(34.0, false, 4.0), (0, false, 18), (330, true, 18)] {
            let space = SeaSpace(height: 700, bottom: bottom, keyboard: keyboard, row: 68, ask: 260, strip: 18)
            var plain = space
            plain.strip = 0
            let rest = SeaShape(pull: 0, swell: 0, in: space)
            XCTAssertEqual(rest.lift, lift)
            XCTAssertEqual(rest.strip, 1)
            let open = SeaShape(pull: 1, swell: 0, in: space)
            XCTAssertEqual(open.lift, SeaShape(pull: 1, swell: 0, in: plain).lift)
            XCTAssertEqual(open.strip, 0)
        }
    }
}
