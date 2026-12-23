import Foundation

/// Fixes words typed with a slip of the finger: a neighbouring key, a missed key, an extra key,
/// or two keys swapped. It knows the keyboard's layout, the user's own words (learned from what
/// they write, and seeded from their messages) and a dictionary, so it fixes "jg" to "jag" but
/// leaves the user's own slang and names alone.
struct AutoCorrect {
    /// The user's words, lowercased, with how often they wrote them.
    var personal: [String: Int] = [:]
    /// Typos the user makes often, and what they meant.
    var fixes: [String: String] = [:]
    /// The system dictionary (Swedish and English); gets a lowercased word.
    var isWord: (String) -> Bool

    /// How common a word is (0 to 3) in the keyboard's own word list, or nil when it isn't there.
    var frequency: ((String) -> Double?)?
    /// The language of the sentence so far, "sv" or "en".
    var language: String?

    /// Prefer the sentence language when ranking candidates, while accepting either language.
    var fitsLanguage: ((String) -> Bool)?

    /// Fetch suggestions once per dictionary, only when the typed word is unknown.
    /// Keep language membership here so scoring never needs to call the checker again.
    struct Guesses {
        private(set) var words: Set<String> = []
        private(set) var preferred: Set<String> = []

        mutating func add(_ suggestions: [String], preferredLanguage: Bool) {
            for suggestion in suggestions.prefix(8) {
                let word = suggestion.lowercased()
                words.insert(word)
                if preferredLanguage { preferred.insert(word) }
            }
        }
    }

    init(personal: [String: Int] = [:], fixes: [String: String] = [:], isWord: @escaping (String) -> Bool) {
        self.personal = personal
        self.fixes = fixes
        self.isWord = isWord
    }

    // MARK: - Correcting

    /// What `typed` should become, or nil when it should stay as typed.
    func correction(for typed: String, guesses: ((String) -> Guesses)? = nil) -> String? {
        let word = typed.lowercased()
        if word == "i", typed == "i", language == "en" { return fixes["i"] == nil ? "I" : nil }
        // Long words cost many dictionary lookups and are rarely slips worth guessing at.
        guard (2...Self.longest).contains(word.count), word.allSatisfy({ Self.position[$0] != nil }) else { return nil }
        // A fix to itself marks a word the user undid a correction of: theirs, never changed.
        if let fix = fixes[word] { return fix == word ? nil : Self.matchCase(fix, like: typed) }
        if let full = Self.contractions[word], (personal[word] ?? 0) < Self.slipCeiling { return Self.matchCase(full, like: typed) }
        if isKnown(word) { return nil }
        guard let best = bestCandidate(for: word, guesses: guesses?(word)) else { return nil }
        return Self.matchCase(best, like: typed)
    }

    /// A word the user means: in the dictionary, or one they write often that isn't just a
    /// slip of a much more common word of theirs.
    func isKnown(_ word: String) -> Bool {
        if frequency?(word) != nil || isWord(word) { return true }
        guard let count = personal[word], count >= Self.knownCount else { return false }
        return dominatingVariant(of: word) == nil
    }

    /// A one-slip variant of `word` the user writes far more often, if any. "dn" written 5
    /// times next to "den" written 3 000 times is a slip, not a word. A word written many
    /// times is meant ("braa", "oxå"), however common its neighbour.
    func dominatingVariant(of word: String) -> String? {
        let count = personal[word] ?? 0
        guard count < Self.slipCeiling else { return nil }
        var best: (word: String, count: Int)?
        for (candidate, _) in Self.variants(of: word) {
            guard let other = personal[candidate], other >= max(Self.knownCount, count * Self.dominance) else { continue }
            if other > (best?.count ?? 0) { best = (candidate, other) }
        }
        return best?.word
    }

    private func bestCandidate(for word: String, guesses: Guesses?) -> String? {
        var best: (word: String, score: Double)?
        func consider(_ candidate: String, cost: Double) {
            let count = personal[candidate] ?? 0
            let common = frequency?(candidate)
            let inDictionary = common != nil || (guesses?.words.contains(candidate) ?? isWord(candidate))
            guard inDictionary || count >= Self.knownCount else { return }
            // The system dictionary knows many odd little words ("ugg"); nobody means those.
            if common == nil, frequency != nil, candidate.count <= 3, count < Self.knownCount { return }
            if count < Self.knownCount, Lexicon.neverOffered.contains(candidate) { return }
            let score = log(1 + Double(count)) + (inDictionary ? 1.5 : 0) + 2.2 * (common ?? 0) - 2.4 * cost
            let matchesLanguage = guesses?.preferred.contains(candidate) ?? (fitsLanguage?(candidate) == true)
            let ranked = score + (matchesLanguage ? 1.4 : 0)
            if let best, ranked < best.score || (ranked == best.score && candidate >= best.word) { return }
            best = (candidate, ranked)
        }
        for (candidate, cost) in Self.variants(of: word) where candidate.count >= 1 {
            consider(candidate, cost: cost)
        }
        // A personal word may be missing from both system dictionaries. Check each
        // pair of positions once, in place, without any further spell-check requests.
        if best == nil, word.count >= 5, !personal.isEmpty || frequency != nil {
            let original = Array(word)
            var letters = original
            for i in original.indices {
                for (first, d1) in Self.neighbours[original[i]] ?? [] {
                    letters[i] = first
                    for j in (i + 1)..<original.count {
                        for (second, d2) in Self.neighbours[original[j]] ?? [] {
                            letters[j] = second
                            let candidate = String(letters)
                            if (personal[candidate] ?? 0) >= Self.knownCount || frequency?(candidate) != nil {
                                consider(candidate, cost: 1 + 0.4 * (d1 + d2))
                            }
                        }
                        letters[j] = original[j]
                    }
                }
                letters[i] = original[i]
            }
        }
        return best?.word
    }

    // MARK: - Slips of the finger

    /// Every word one slip away, with how likely that slip is (lower is likelier).
    static func variants(of word: String) -> [(String, Double)] {
        let letters = Array(word)
        var out = substitutions(of: word)
        for index in letters.indices {
            // An extra key: cheap when it sits next to the key before or after, or repeats it.
            var shorter = letters
            let extra = shorter.remove(at: index)
            let around = [index > 0 ? letters[index - 1] : nil, index + 1 < letters.count ? letters[index + 1] : nil]
            let nearby = around.contains { $0 != nil && ($0 == extra || areNeighbours($0!, extra)) }
            out.append((String(shorter), nearby ? 0.7 : 1.1))
            // Two keys swapped.
            if index + 1 < letters.count, letters[index] != letters[index + 1] {
                var swapped = letters
                swapped.swapAt(index, index + 1)
                out.append((String(swapped), 1))
            }
        }
        // A missed key (short words only; each adds a lookup per letter of the alphabet).
        for index in 0...letters.count where letters.count <= 10 {
            for key in alphabet {
                var longer = letters
                longer.insert(key, at: index)
                out.append((String(longer), 1.2))
            }
        }
        return out
    }

    /// Every word with one key swapped for a neighbour, costed by how far apart they are.
    static func substitutions(of word: String) -> [(String, Double)] {
        let letters = Array(word)
        var out: [(String, Double)] = []
        for (index, letter) in letters.enumerated() {
            for (neighbour, distance) in neighbours[letter] ?? [] {
                var changed = letters
                changed[index] = neighbour
                out.append((String(changed), 0.5 + 0.4 * distance))
            }
            // Dots and accents left out.
            for accented in accents[letter] ?? [] where neighbours[letter]?.contains(where: { $0.0 == accented }) != true {
                var changed = letters
                changed[index] = accented
                out.append((String(changed), 0.9))
            }
        }
        return out
    }

    // MARK: - The keyboard

    /// Apple's Swedish layout; z sits under d.
    static let rows = ["qwertyuiopå", "asdfghjklöä", "zxcvbnm"]
    private static let rowStart: [Double] = [0, 0, 2]
    static let alphabet = Array(rows.joined())

    static let position: [Character: (x: Double, y: Double)] = {
        var map: [Character: (x: Double, y: Double)] = [:]
        for (row, keys) in rows.enumerated() {
            for (index, key) in keys.enumerated() {
                map[key] = (rowStart[row] + Double(index), Double(row))
            }
        }
        return map
    }()

    /// Keys within one and a half key widths of each other.
    static let neighbours: [Character: [(Character, Double)]] = {
        var map: [Character: [(Character, Double)]] = [:]
        for (key, at) in position {
            map[key] = position.compactMap { other, there in
                guard other != key else { return nil }
                let distance = ((at.x - there.x) * (at.x - there.x) + (at.y - there.y) * (at.y - there.y)).squareRoot()
                return distance <= 1.5 ? (other, distance) : nil
            }
        }
        return map
    }()

    static let accents: [Character: [Character]] = ["a": ["å", "ä"], "o": ["ö"], "e": ["é"]]

    /// English words people type without the apostrophe. Only spellings that mean nothing else.
    static let contractions: [String: String] = [
        "dont": "don't", "didnt": "didn't", "doesnt": "doesn't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't",
        "couldnt": "couldn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't", "cant": "can't", "im": "I'm",
        "ive": "I've", "youre": "you're", "theyre": "they're", "youve": "you've", "weve": "we've",
        "theyve": "they've", "thats": "that's", "whats": "what's", "heres": "here's", "theres": "there's",
    ]

    static func areNeighbours(_ a: Character, _ b: Character) -> Bool {
        neighbours[a]?.contains { $0.0 == b } == true
    }

    /// How often the user must write a word before it counts as theirs.
    static let knownCount = 3
    /// How much more often a variant must be written to make a word a slip.
    static let dominance = 20
    /// Words written this often are never slips.
    static let slipCeiling = 10
    /// Longer words are left as typed.
    static let longest = 14

    static func matchCase(_ word: String, like typed: String) -> String {
        if typed.count > 1, typed == typed.uppercased() { return word.uppercased() }
        if let first = typed.first, first.isUppercase { return word.prefix(1).uppercased() + word.dropFirst() }
        return word
    }

    // MARK: - Saving

    /// One word per line, "word<TAB>count", then a blank line and "typo<TAB>fix" lines.
    static func encode(personal: [String: Int], fixes: [String: String]) -> Data {
        var text = personal.sorted { $0.value > $1.value }.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n")
        text += "\n\n" + fixes.sorted { $0.key < $1.key }.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n")
        return Data(text.utf8)
    }

    static func decode(_ data: Data) -> (personal: [String: Int], fixes: [String: String]) {
        let text = String(decoding: data, as: UTF8.self)
        let parts = text.components(separatedBy: "\n\n")
        var personal: [String: Int] = [:]
        var fixes: [String: String] = [:]
        for line in parts.first?.split(separator: "\n") ?? [] {
            let fields = line.split(separator: "\t")
            if fields.count == 2, let count = Int(fields[1]) { personal[String(fields[0])] = count }
        }
        for line in parts.dropFirst().joined(separator: "\n").split(separator: "\n") {
            let fields = line.split(separator: "\t")
            if fields.count == 2 { fixes[String(fields[0])] = String(fields[1]) }
        }
        return (personal, fixes)
    }
}

/// The cursor position after an edit. Two fields can have identical text on both sides.
struct KeyboardContext {
    let document: UUID
    let before: String
    let following: String

    /// iOS can trim the start of long text as the cursor advances.
    func matches(_ current: KeyboardContext) -> Bool {
        document == current.document && following == current.following &&
            Self.matchesBefore(current.before, expected: before)
    }

    private static func matchesBefore(_ actual: String, expected: String) -> Bool {
        actual == expected || (actual.count >= 20 && expected.hasSuffix(actual))
    }

    /// During replacement iOS may report the original word, any intermediate deletion,
    /// or the replacement without its separator. Only the final context authorizes undo.
    func acceptsUpdate(document: UUID, before text: String?, started: String, removedCount: Int) -> Bool {
        guard self.document == document else { return false }
        guard let text else { return true }
        if Self.matchesBefore(text, expected: before) ||
            Self.matchesBefore(text, expected: String(before.dropLast())) { return true }
        return (0...removedCount).contains { deleted in
            Self.matchesBefore(text, expected: String(started.dropLast(deleted)))
        }
    }
}
