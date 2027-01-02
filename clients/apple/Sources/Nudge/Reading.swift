// Small things that keep a room easy to read: a long text cut to fit one line, colours that stand
// out from the page, and where in the chat the time is worth saying.
import Foundation

/// `text` in about `length` characters, for a line that has something after it. It ends with its
/// first sentence or clause when that fits, or else with a whole word. Never inside a value of the
/// reader's (`values`): the part left would no longer be known as private.
public func shortened(_ text: String, to length: Int, values: [String] = []) -> String {
    let text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    guard text.count > length else { return text }
    let characters = Array(text)
    /// Where the text may be cut: between words outside private values.
    var cuts: [Int] = []
    var at = 0
    for run in privateRuns(text, values: values) {
        if case .plain(let plain) = run {
            for (offset, character) in plain.enumerated() where character.isWhitespace { cuts.append(at + offset) }
        }
        at += run.text.count
    }
    let fitting = cuts.filter { $0 <= length }
    if let clause = fitting.last(where: { $0 >= 10 && ".,;:!?".contains(characters[$0 - 1]) }) {
        return String(characters[..<(clause - 1)])
    }
    guard let end = fitting.last(where: { $0 > 0 }) else { return "…" }
    return String(characters[..<end]) + "…"
}

/// How well two `#rrggbb` colours stand apart, from 1 to 21, as WCAG counts it.
public func contrast(_ a: String, _ b: String) -> Double {
    let (x, y) = (luminance(a), luminance(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

/// `color` moved towards `ink` until text in it can be read on `page`.
public func readable(_ color: String, on page: String, towards ink: String, contrast least: Double = 4.5) -> String {
    for step in 0...20 {
        let mixed = blend(color, ink, Double(step) / 20)
        if contrast(mixed, page) >= least { return mixed }
    }
    return ink
}

/// `from` moved towards `to` by `k`, all `#rrggbb`.
public func blend(_ from: String, _ to: String, _ k: Double) -> String {
    let (a, b) = (channels(from), channels(to))
    return "#" + zip(a, b).map { String(format: "%02x", Int(mix($0, $1, clamp(k)).rounded())) }.joined()
}

private func channels(_ hex: String) -> [Double] {
    let value = Int(hex.drop { $0 == "#" }, radix: 16) ?? 0
    return [16, 8, 0].map { Double((value >> $0) & 0xff) }
}

private func luminance(_ hex: String) -> Double {
    let linear = channels(hex).map { channel -> Double in
        let c = channel / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
}

extension Array where Element == TimelineItem {
    /// The items to say the time over, by id, in ms since the epoch: those that start a day, or come
    /// an hour or more after the one before. In between, the chat goes without.
    public func timeBreaks(in calendar: Calendar = .current, after gap: TimeInterval = 3600) -> [String: Double] {
        var breaks: [String: Double] = [:]
        var last: Double?
        for item in self {
            guard let at = item.time else { continue }
            let sameDay = last.map {
                calendar.isDate(Date(timeIntervalSince1970: $0 / 1000), inSameDayAs: Date(timeIntervalSince1970: at / 1000))
            } ?? false
            if !sameDay || at - last! >= gap * 1000 { breaks[item.id] = at }
            last = at
        }
        return breaks
    }

    /// How many tools each finished answer used, by the answer's id.
    public var toolsUsed: [String: Int] {
        var used: [String: Int] = [:]
        for case .answer(let id, let status, _, let parts, _, _, _) in self where status != .running {
            let count = parts.count { if case .tool = $0 { true } else { false } }
            if count > 0 { used[id] = count }
        }
        return used
    }
}
