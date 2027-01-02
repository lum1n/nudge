import XCTest

@testable import Nudge

final class ReadingTests: XCTestCase {
    func testShortensToAClauseOrAWord() {
        XCTAssertEqual(shortened("Water the plants", to: 34), "Water the plants")
        XCTAssertEqual(shortened("Morning update for everyone, shown as a graphic card with trains", to: 34), "Morning update for everyone")
        XCTAssertEqual(shortened("Remember to take the recycling out before the truck comes", to: 34), "Remember to take the recycling out…")
        XCTAssertEqual(shortened("Two\nlines", to: 34), "Two lines")
        XCTAssertEqual(shortened(String(repeating: "a", count: 60), to: 34), "…")
    }

    func testNeverCutsThroughAPrivateValue() {
        let home = "Storgata 5B, 0151 Oslo"
        let text = "Pick up the parcel at Storgata 5B, 0151 Oslo before five o'clock"
        for length in 1...text.count {
            let short = shortened(text, to: length, values: [home])
            XCTAssertTrue(short.contains(home) || !short.contains("Storgata"), short)
        }
    }

    func testFindsReadableColours() {
        XCTAssertEqual(contrast("#000000", "#ffffff"), 21, accuracy: 0.01)
        XCTAssertEqual(readable("#1438f5", on: "#fbfcfe", towards: "#0d1524"), "#1438f5")
        for page in ["#fbfcfe", "#05080f"] {
            let ink = page == "#fbfcfe" ? "#0d1524" : "#f1f5fb"
            for color in ["#ffff00", "#ffffff", "#000000", "#e8361c", "#8a94a6"] {
                XCTAssertGreaterThanOrEqual(contrast(readable(color, on: page, towards: ink), page), 4.5, color)
            }
        }
    }

    func testSaysTheTimeAfterAPause() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Double {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!.timeIntervalSince1970 * 1000
        }
        func said(_ id: String, _ at: Double?) -> TimelineItem {
            .user(id: id, text: "Hi", author: nil, sentAt: at, clientId: nil, requestId: nil, privateTo: nil, attachments: [])
        }
        let items = [
            said("a", at(18, 9)), said("b", at(18, 9, 59)), said("c", nil), said("d", at(18, 10, 59)),
            said("e", at(18, 23, 50)), said("f", at(19, 0, 5)),
        ]
        XCTAssertEqual(items.timeBreaks(in: calendar), ["a": at(18, 9), "d": at(18, 10, 59), "e": at(18, 23, 50), "f": at(19, 0, 5)])
    }
}
