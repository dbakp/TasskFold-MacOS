import Foundation

/// Live capture: a stream of timed transcript updates becomes a growing list of proposed tasks.
///
/// Pure and deterministic: no Speech framework, no UI, no clock of its own. The recogniser (or a test fixture)
/// feeds `receive(_:)`; the sheet shows `forming` (the volatile tail), `pending` (final words not yet closed
/// into a phrase) and `proposals`. Rules:
/// - Volatile text never creates or closes a proposal. It is only the "forming" tail.
/// - A phrase closes when the gap between consecutive FINAL segments is at least `gapThreshold` (1.2 s), or at
///   a cue word inside final text ("and also", "oh and", "next", "then"; the list is injectable and
///   localisable). The cue itself is dropped.
/// - Each closed phrase goes through the existing Quick Add parser (`BrainDump.parse`), so dates, projects and
///   priorities resolve exactly as if the person had typed the line.
/// - Nothing is saved here. The caller commits `committable` after the person confirms.
///
/// Cue choices, documented: "next" is not a cue when a date word follows ("next week", "next Monday",
/// "next month", "next morning"...), and "then" is not a cue inside an "if ... then" phrase. A cue at the very
/// end of a final segment cannot see what follows it, so it still counts as a cue. A leading or trailing
/// "and" / "also" / "then" and edge punctuation are removed from a closed phrase.
struct LiveCapture {
    enum Update: Equatable {
        case volatile(String)
        case final(String, start: TimeInterval, end: TimeInterval)
    }

    /// A recognised piece of the phrase, located in `Proposal.rawText` for underlining.
    struct Span: Equatable {
        var group: String
        var label: String
        var range: Range<String.Index>
    }

    struct Proposal: Identifiable {
        let id: Int
        private(set) var rawText: String
        private(set) var parsed: BrainDump.Parsed
        var dropped = false
        var isValid: Bool { parsed.isValid }
        /// Included in the commit list: not dropped and it has a title.
        var isIncluded: Bool { !dropped && isValid }
        /// Token ranges in `rawText`, in reading order. A token whose text cannot be located is left out.
        var spans: [Span] {
            var result: [Span] = [], searchFrom = rawText.startIndex
            for token in parsed.tokens {
                guard let found = rawText.range(of: token.text, options: [.caseInsensitive, .diacriticInsensitive], range: searchFrom..<rawText.endIndex)
                        ?? rawText.range(of: token.text, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                result.append(Span(group: token.group, label: token.label, range: found))
                if found.lowerBound >= searchFrom { searchFrom = found.upperBound }
            }
            return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
        }
        fileprivate mutating func reparse(_ text: String, _ parse: (String) -> BrainDump.Parsed) {
            rawText = text; parsed = parse(text)
        }
        fileprivate init(id: Int, rawText: String, parsed: BrainDump.Parsed) { self.id = id; self.rawText = rawText; self.parsed = parsed }
    }

    static let defaultGapThreshold: TimeInterval = 1.2
    /// English cue phrases. Longer phrases win. Replace for another language.
    static let defaultCues = ["and also", "oh and", "next", "then"]
    /// Words after "next" that keep it part of a date ("next week").
    static let dateWords: Set<String> = [
        "week", "weekend", "month", "year", "quarter", "day", "morning", "afternoon", "evening", "night", "hour", "minute", "few",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"
    ]
    /// Connector words trimmed from the edges of a closed phrase.
    static let connectors: Set<String> = ["and", "also", "then", "oh", "so", "um", "uh"]

    let account: String
    let project: String
    let context: QuickEntryContext
    let gapThreshold: TimeInterval
    let cues: [[String]]
    private let clock: () -> Date
    private let calendar: Calendar

    private(set) var proposals: [Proposal] = []
    /// The volatile tail: words still being recognised. Cleared whenever a final segment arrives.
    private(set) var forming = ""
    /// Final words not yet closed into a phrase.
    private(set) var pending = ""
    /// Phrases left out because of the task limit.
    private(set) var omitted = 0
    private(set) var isFinished = false
    private var lastFinalEnd: TimeInterval?
    private var nextID = 1

    init(account: String, project: String = "", context: QuickEntryContext = QuickEntryContext(), gapThreshold: TimeInterval = LiveCapture.defaultGapThreshold,
         cues: [String] = LiveCapture.defaultCues, now: @escaping () -> Date = { Date() }, calendar: Calendar = .current, locale: Locale? = nil) {
        self.account = account; self.project = project; self.context = context; self.gapThreshold = gapThreshold
        self.cues = cues.map { Self.words($0).map(\.word) }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        self.clock = now
        var calendar = calendar
        if let locale { calendar.locale = locale }
        self.calendar = calendar
    }

    // MARK: Feeding

    mutating func receive(_ update: Update) {
        guard !isFinished else { return }
        switch update {
        case .volatile(let text):
            forming = text
        case .final(let text, let start, let end):
            forming = ""
            if let last = lastFinalEnd, start - last >= gapThreshold { closePending() }
            lastFinalEnd = max(lastFinalEnd ?? end, end)
            consume(text)
        }
    }

    /// Closes the trailing phrase. Later updates are ignored.
    mutating func finish() {
        guard !isFinished else { return }
        closePending()
        forming = ""
        isFinished = true
    }

    // MARK: Proposals

    var committable: [Proposal] { proposals.filter(\.isIncluded) }
    /// Tasks that would be added: "N tasks so far".
    var count: Int { committable.count }
    var summary: String { count == 1 ? "1 task so far" : "\(count) tasks so far" }

    /// Replaces a proposal's text and re-parses it with Quick Add. Returns false for an unknown id.
    @discardableResult mutating func edit(_ id: Int, text: String) -> Bool {
        guard let index = proposals.firstIndex(where: { $0.id == id }) else { return false }
        let parse = parser()
        proposals[index].reparse(text.trimmingCharacters(in: .whitespacesAndNewlines), parse)
        return true
    }
    @discardableResult mutating func drop(_ id: Int) -> Bool { setDropped(id, true) }
    @discardableResult mutating func restore(_ id: Int) -> Bool { setDropped(id, false) }
    private mutating func setDropped(_ id: Int, _ value: Bool) -> Bool {
        guard let index = proposals.firstIndex(where: { $0.id == id }) else { return false }
        proposals[index].dropped = value
        return true
    }

    // MARK: Splitting

    private func parser() -> (String) -> BrainDump.Parsed {
        let account = account, project = project, context = context, now = clock(), calendar = calendar
        return { BrainDump.parse($0, account: account, project: project, context: context, now: now, calendar: calendar) }
    }

    private mutating func closePending() {
        defer { pending = "" }
        let phrase = Self.clean(pending)
        guard !phrase.isEmpty else { return }
        guard proposals.count < BrainDump.maximumTasks else { omitted += 1; return }
        let text = BrainDump.sanitize([Self.spokenTimes(phrase)]).phrases.first ?? phrase
        proposals.append(Proposal(id: nextID, rawText: text, parsed: parser()(text)))
        nextID += 1
    }

    /// Adds a final segment word by word to the open phrase, closing it at each cue.
    private mutating func consume(_ text: String) {
        let items = Self.words(text)
        var index = 0, kept: [String] = []
        func flush(_ capture: inout LiveCapture) {
            let joined = kept.joined(separator: " ")
            capture.pending = capture.pending.isEmpty ? joined : (joined.isEmpty ? capture.pending : capture.pending + " " + joined)
            kept = []
        }
        while index < items.count {
            if let length = cueLength(items, at: index) {
                flush(&self); closePending()
                index += length
            } else {
                kept.append(items[index].original); index += 1
            }
        }
        flush(&self)
    }

    /// The number of words of the cue starting at `index`, or nil when the words there are not a cue.
    private func cueLength(_ items: [(word: String, original: String)], at index: Int) -> Int? {
        for cue in cues where index + cue.count <= items.count {
            guard (0..<cue.count).allSatisfy({ items[index + $0].word == cue[$0] }) else { continue }
            if cue == ["next"], index + 1 < items.count, Self.dateWords.contains(items[index + 1].word) { continue }
            if cue == ["then"], Self.ifPrecedes(items, before: index, pending: pending) { continue }
            return cue.count
        }
        return nil
    }
    private static func ifPrecedes(_ items: [(word: String, original: String)], before index: Int, pending: String) -> Bool {
        items[..<index].contains { $0.word == "if" } || words(pending).contains { $0.word == "if" }
    }

    /// Words with edge punctuation and case removed for matching, next to the original text.
    private static func words(_ text: String) -> [(word: String, original: String)] {
        text.split(whereSeparator: \.isWhitespace).map { piece in
            let original = String(piece)
            let word = original.trimmingCharacters(in: .punctuationCharacters.union(.symbols)).lowercased()
            return (word, original)
        }
    }

    private static let numberWords = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    /// Quick Add reads digits, a recogniser may write words: "at nine" becomes "at 9". Only a number word
    /// directly after "at" is changed ("at nine thirty" stays as words), so titles keep their meaning.
    static func spokenTimes(_ text: String) -> String {
        let pattern = #"(?<![\p{L}\p{N}])(at\s+)(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?![\p{L}\p{N}:])(?!\s+(?:thirty|fifteen|forty|oh|o))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(match.range, in: result), let prefix = Range(match.range(at: 1), in: result), let word = Range(match.range(at: 2), in: result),
                  let value = numberWords[result[word].lowercased()] else { continue }
            result.replaceSubrange(whole, with: result[prefix] + String(value))
        }
        return result
    }

    /// Edge connectors and punctuation removed; empty when nothing meaningful is left.
    static func clean(_ text: String) -> String {
        var items = words(text).map(\.original)
        let edge = CharacterSet.punctuationCharacters.union(.whitespaces)
        func isConnector(_ item: String) -> Bool { connectors.contains(item.trimmingCharacters(in: edge).lowercased()) }
        while let first = items.first, isConnector(first) { items.removeFirst() }
        while let last = items.last, isConnector(last) { items.removeLast() }
        var result = items.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:.!?").union(.whitespaces))
        if result.hasSuffix("…") { result = String(result.dropLast()) }
        return result
    }
}
