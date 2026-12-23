import Foundation

/// Local predictions for the Swedish keyboard. Both languages remain available on every stroke.
/// The only personal input is the same word counts used by autocorrect, never stored sentences.
struct WordPredictions {
    private let personal: [String: Int]
    private var swipes = SwipeIndex()
    // Short prefixes are the busiest ones. Personal-only words have no language
    // weighting, so their best three can be selected once as the list loads.
    private var short: [String: Candidates] = [:]
    private var byPair: [String: [String]] = [:]

    init(personal: [String: Int]) {
        self.personal = personal
        for (word, count) in personal where count >= AutoCorrect.knownCount && Lexicon.entry(word) == nil {
            guard let first = word.first, word.utf8.count <= 48, swipes.add(word) else { continue }
            let score = Self.personalWeight(count)
            if word.count > 1 { short[String(first), default: Candidates()].add(word, score: score) }
            if word.count > 2 {
                let pair = String(word.prefix(2))
                short[pair, default: Candidates()].add(word, score: score)
                byPair[pair, default: []].append(word)
            }
        }
    }

    /// Reads the word lists before the first key press needs them.
    static func warmUp() {
        _ = Lexicon.byInitial
        _ = SwipeIndex.lexicon
    }

    private static func personalWeight(_ count: Int) -> Double {
        min(5, log(Double(count)) * 0.8)
    }

    /// The latest unambiguous word can switch language in the middle of a sentence.
    /// A shared spelling (e.g. "i", "men", "in") is never a reason to block the other language.
    static func preferredLanguage(before: String) -> String? {
        let words = recentWords(before)
        return language(of: words)
    }

    private static func language(of words: [String]) -> String? {
        for word in words.reversed() {
            if let lang = Lexicon.words[word]?.language { return lang }
            if word.contains(where: { "åäö".contains($0) }) { return "sv" }
        }
        return nil
    }

    private static func recentWords(_ text: String) -> [String] {
        text.suffix(100).lowercased().split(whereSeparator: { !$0.isLetter }).suffix(5).map(String.init)
    }

    private struct Context {
        let language: String?
        let likely: [String]
        init(_ text: String) {
            let recent = recentWords(text)
            language = WordPredictions.language(of: recent)
            let pair = recent.suffix(2).joined(separator: " ")
            let previous = recent.last ?? ""
            let starters = language == "en" ? ["i", "the", "we"] : ["jag", "det", "vi"]
            if text.last(where: { !$0.isWhitespace }).map({ ".!?".contains($0) }) == true {
                likely = starters
            } else if previous == "i" && language == "sv" && text.last(where: { !$0.isWhitespace }) != "I" {
                likely = ["dag", "morgon", "kväll"]
            } else {
                likely = phrases[pair] ?? phrases[previous] ?? (language == nil ? ["jag", "hej", "i"] : starters)
            }
        }
    }

    private func weight(_ word: String, context: Context) -> Double {
        let entry = Lexicon.words[word]
        var score = entry?.frequency ?? 0
        if let lang = context.language, let candidate = entry?.language {
            score += lang == candidate ? 2 : -1
        }
        if let rank = context.likely.firstIndex(of: word) { score += 6 - Double(rank) }
        if let count = personal[word], count >= AutoCorrect.knownCount {
            score += Self.personalWeight(count)
        }
        return score
    }

    /// Complete a partial word, or predict the next word at a boundary.
    func suggestions(before: String) -> [String] {
        let tail = before.suffix(100)
        let typed = String(tail.reversed().prefix(while: { $0.isLetter }).reversed())
        let prefix = typed.lowercased()
        let left = tail.dropLast(typed.count)
        if let previous = left.last, !previous.isWhitespace && !"([«“‘\"".contains(previous) { return [] }
        let context = Context(String(left))
        guard let first = prefix.first else {
            let startsSentence = left.last(where: { !$0.isWhitespace }).map { ".!?".contains($0) } ?? true
            return context.likely.prefix(3).map {
                startsSentence || ($0 == "i" && context.language != "sv") ? $0.capitalized : $0
            }
        }
        var best = short[prefix] ?? Candidates()
        if prefix.count > 2 {
            for word in byPair[String(prefix.prefix(2))] ?? [] where word != prefix && word.hasPrefix(prefix) {
                best.add(word, score: weight(word, context: context))
            }
        }
        for word in Lexicon.byInitial[first] ?? [] where word != prefix && word.hasPrefix(prefix) && !Lexicon.neverOffered.contains(word) {
            best.add(word, score: weight(word, context: context))
        }
        return best.words.map { AutoCorrect.matchCase($0, like: typed) }
    }

    /// The words a stroke across the letters most likely means. `points` are in key widths from
    /// the top left corner of the letters, rows counted as 1.
    func swipe(points: [CGPoint], before: String) -> [String] {
        guard let stroke = SwipeStroke(points) else { return [] }
        let context = Context(before)
        var best = Candidates()
        for index in [SwipeIndex.lexicon, swipes] {
            index.matches(stroke) { word, distance in
                if Lexicon.neverOffered.contains(word) { return }
                best.add(word, score: weight(word, context: context) * 1.1 - distance * 9)
            }
        }
        return best.words
    }

    /// Do not sort the entire personal vocabulary while typing.
    private struct Candidates {
        var values: [(word: String, score: Double)] = []
        var words: [String] { values.map(\.word) }
        mutating func add(_ word: String, score: Double) {
            let index = values.firstIndex { score > $0.score || (score == $0.score && word < $0.word) } ?? values.count
            guard index < 3 else { return }
            values.insert((word, score), at: index)
            if values.count > 3 { values.removeLast() }
        }
    }

    // Common conversational transitions, ordered by likelihood. Multiword matches take priority.
    private static let phrases: [String: [String]] = [
        "jag": ["är", "har", "kan"], "jag är": ["på", "så", "inte"], "jag har": ["en", "inte", "ett"],
        "jag kan": ["inte", "komma", "göra"], "jag vill": ["ha", "att", "gärna"], "jag ska": ["bara", "ta", "gå"],
        "det här": ["är", "var", "blir"], "jag hoppas": ["att", "du", "det"], "det var": ["så", "en", "kul"],
        "kommer": ["att", "du", "hem"], "jag kommer": ["hem", "snart", "att"], "jag vet": ["inte", "att", "hur"],
        "du": ["kan", "är", "har"], "är": ["det", "du", "på"], "är du": ["på", "hemma", "klar"],
        "kan": ["du", "vi", "jag"], "kan du": ["skicka", "ta", "kolla"], "kan vi": ["ses", "ta", "göra"],
        "ska": ["vi", "du", "jag"], "ska vi": ["ses", "ta", "gå"], "vi": ["ses", "kan", "är"],
        "vi ses": ["imorgon", "snart", "sen"], "det": ["är", "var", "blir"], "det är": ["bra", "så", "inte"],
        "har": ["du", "en", "jag"], "har du": ["tid", "sett", "en"], "hur": ["är", "går", "mår"],
        "hur är": ["det", "läget", "du"], "hur går": ["det", "den", "allt"], "hur mår": ["du", "ni", "han"],
        "vad": ["är", "gör", "ska"], "vad gör": ["du", "vi", "ni"], "vad är": ["det", "klockan", "din"],
        "vill": ["du", "ha", "jag"], "vill du": ["ha", "ses", "att"], "hej": ["på", "hur", "jag"],
        "tack": ["så", "för", "själv"], "tack så": ["mycket", "jättemycket", "klart"],
        "tack för": ["idag", "hjälpen", "att"], "på": ["väg", "det", "en"], "på väg": ["hem", "till", "nu"],
        "till": ["dig", "mig", "den"], "för": ["att", "mig", "dig"], "och": ["jag", "det", "så"],
        "en": ["bra", "liten", "ny"], "så": ["mycket", "är", "kan"], "ha en": ["bra", "fin", "trevlig"],
        "bra": ["att", "dag", "med"], "låter": ["bra", "som", "kul"], "älskar": ["dig", "det", "er"],
        "god": ["morgon", "natt", "jul"], "när": ["är", "ska", "kan"], "om": ["du", "det", "vi"],
        "i": ["am", "will", "can"], "i am": ["going", "so", "not"], "i will": ["be", "let", "send"],
        "i have": ["a", "to", "been"], "i can": ["see", "do", "send"], "i want": ["to", "a", "you"],
        "i would": ["love", "like", "have"], "i love": ["you", "it", "this"], "love": ["you", "it", "this"], "i think": ["it", "we", "you"],
        "you": ["are", "can", "have"], "are": ["you", "we", "the"], "are you": ["going", "sure", "ready"],
        "we": ["can", "are", "should"], "we can": ["do", "meet", "go"], "can": ["you", "i", "we"],
        "can you": ["please", "send", "help"], "could you": ["please", "send", "let"], "do": ["you", "we", "i"],
        "do you": ["want", "have", "know"], "have": ["a", "to", "you"], "have a": ["great", "good", "nice"],
        "to": ["the", "be", "you"], "the": ["same", "first", "other"], "and": ["i", "the", "you"],
        "it": ["is", "was", "will"], "this": ["is", "week", "morning"], "that": ["is", "you", "was"],
        "is": ["it", "the", "a"], "what": ["is", "do", "are"], "what do": ["you", "we", "i"],
        "how": ["are", "do", "is"], "how are": ["you", "things", "we"], "how do": ["you", "i", "we"],
        "hello": ["there", "how", "world"], "hey": ["how", "there", "you"], "thank": ["you", "god", "them"],
        "thank you": ["so", "for", "very"], "thanks": ["for", "so", "again"], "thanks for": ["the", "your", "help"],
        "good": ["morning", "night", "luck"], "see": ["you", "if", "the"], "see you": ["soon", "tomorrow", "later"],
        "on": ["the", "my", "a"], "on my": ["way", "phone", "own"], "for": ["the", "you", "a"],
        "let": ["me", "us", "it"], "let me": ["know", "see", "check"], "sounds": ["good", "great", "like"]
    ]
}
