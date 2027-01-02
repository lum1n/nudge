// Which parts of a text are private: the reader's own values, which the app covers until they are
// held, and values someone else keeps to themselves, which the server sent as placeholders.
import Foundation

/// A stretch of a text. The runs of a text, put together, are that text.
public enum PrivateRun: Equatable, Sendable {
    case plain(String)
    /// A value only the reader sees: covered, and theirs to open.
    case yours(String)
    /// A placeholder (`⟦EMAIL1⟧`, `⟦PLACE:home⟧`): the value never came to this device.
    case hidden(String)

    public var text: String {
        switch self {
        case .plain(let text), .yours(let text), .hidden(let text): text
        }
    }
}

/// `text` split where private values are. A value counts as a whole word, whatever its case and
/// however wide its spaces, also with an `s` after it (`Anns`). Where two values overlap, all of
/// both is covered, so no part of either shows. A value of one character is left alone: covering
/// every `a` hides nothing and ruins the text.
public func privateRuns(_ text: String, values: [String]) -> [PrivateRun] {
    var runs: [PrivateRun] = []
    var rest = Substring(text)
    while let match = rest.firstMatch(of: /⟦[A-Z]+(?:\d+|:[a-z0-9\-]{1,24})⟧/) {
        runs += covering(rest[..<match.range.lowerBound], values)
        runs.append(.hidden(String(match.output)))
        rest = rest[match.range.upperBound...]
    }
    return runs + covering(rest, values)
}

/// One text without placeholders, split into the reader's values and the rest.
private func covering(_ text: Substring, _ values: [String]) -> [PrivateRun] {
    guard !text.isEmpty else { return [] }
    let characters = Array(text)
    let folded = characters.map { $0.lowercased() }
    var covered = [Bool](repeating: false, count: characters.count)
    for value in values {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines).map { $0.lowercased() }
        guard key.count > 1 else { continue }
        for start in characters.indices where folded[start] == key[0] {
            guard let end = matchEnd(key, in: folded, characters, from: start) else { continue }
            for index in start..<end { covered[index] = true }
        }
    }
    var runs: [PrivateRun] = []
    var start = 0
    while start < characters.count {
        var end = start
        while end < characters.count, covered[end] == covered[start] { end += 1 }
        let run = String(characters[start..<end])
        runs.append(covered[start] ? .yours(run) : .plain(run))
        start = end
    }
    return runs
}

/// Where `key` ends when it stands at `start` as a whole word; nil when it doesn't.
private func matchEnd(_ key: [String], in folded: [String], _ characters: [Character], from start: Int) -> Int? {
    func isWord(_ index: Int) -> Bool {
        characters.indices.contains(index) && (characters[index].isLetter || characters[index].isNumber)
    }
    if isWord(start), isWord(start - 1) { return nil }
    var at = start
    var next = 0
    while next < key.count {
        guard at < folded.count else { return nil }
        if key[next].allSatisfy(\.isWhitespace) {
            guard characters[at].isWhitespace else { return nil }
            while at < characters.count, characters[at].isWhitespace { at += 1 }
            while next < key.count, key[next].allSatisfy(\.isWhitespace) { next += 1 }
        } else {
            guard folded[at] == key[next] else { return nil }
            at += 1
            next += 1
        }
    }
    // A value that ends in a sign, such as `+47 (0)`, needs no word to end.
    guard isWord(at - 1), isWord(at) else { return at }
    return folded[at] == "s" && !isWord(at + 1) ? at : nil
}
