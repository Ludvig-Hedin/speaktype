import Foundation

/// Local predictions for the Swedish keyboard. Both languages remain available on every stroke.
/// The only personal input is the same word counts used by autocorrect, never stored sentences.
struct WordPredictions {
    private let personal: [String: Int]
    private struct Endpoints: Hashable {
        let first: Character
        let last: Character
    }

    // Swipe completion is synchronous. Index each path once, grouped by its two
    // endpoints. One shared byte buffer avoids a heap allocation for every word.
    // The two 30k personal word lists contribute at most 48 bytes per entry.
    private struct SwipeWord {
        let word: String
        let offset: Int32
        let count: UInt8
        let distance: Double
    }
    private static let keyIDs = Dictionary(uniqueKeysWithValues:
        AutoCorrect.alphabet.enumerated().map { ($1, UInt8($0)) })
    private var swipeKeys: [UInt8] = []
    private var swipeWords: [Endpoints: [SwipeWord]] = [:]
    // Short prefixes are the busiest ones. Personal-only words have no language
    // weighting, so their best three can be selected once as the list loads.
    private var short: [String: Candidates] = [:]
    private var byPair: [String: [String]] = [:]
    private var common: [Character: [String]] = [:]
    private static let phraseWords = Set(phrases.values.joined())

    init(personal: [String: Int]) {
        self.personal = personal
        for word in Self.vocabulary.keys {
            if let first = word.first {
                indexSwipe(word, first: first)
                common[first, default: []].append(word)
            }
        }
        for (word, count) in personal where count >= AutoCorrect.knownCount && Self.vocabulary[word] == nil {
            guard let first = word.first, word.utf8.count <= 48,
                  indexSwipe(word, first: first) else { continue }
            if Self.phraseWords.contains(word) {
                common[first, default: []].append(word)
                continue
            }
            let score = Self.personalWeight(count)
            if word.count > 1 { short[String(first), default: Candidates()].add(word, score: score) }
            if word.count > 2 {
                let pair = String(word.prefix(2))
                short[pair, default: Candidates()].add(word, score: score)
                byPair[pair, default: []].append(word)
            }
        }
    }

    @discardableResult
    private mutating func indexSwipe(_ word: String, first: Character) -> Bool {
        let start = swipeKeys.count
        var last: Character?
        var distance = 0.0
        for key in word where last != key {
            guard let id = Self.keyIDs[key] else {
                swipeKeys.removeLast(swipeKeys.count - start)
                return false
            }
            if let last { distance += Self.distance(from: last, to: key) }
            swipeKeys.append(id)
            last = key
        }
        let ends = Endpoints(first: first, last: last ?? first)
        let entry = SwipeWord(word: word, offset: Int32(start), count: UInt8(swipeKeys.count - start),
                              distance: distance)
        swipeWords[ends, default: []].append(entry)
        return true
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
            if let lang = vocabulary[word]?.language { return lang }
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
        let entry = Self.vocabulary[word]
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
        for word in common[first] ?? [] where word != prefix && word.hasPrefix(prefix) {
            best.add(word, score: weight(word, context: context))
        }
        return best.words.map { AutoCorrect.matchCase($0, like: typed) }
    }

    /// A stroke includes the keys crossed between letters. Keep its endpoints, match letters in
    /// order, and prefer candidates whose path accounts for the turns the finger actually took.
    func swipe(keys: String, before: String) -> [String] {
        guard keys.utf8.count <= 192 else { return [] }
        let path = Self.collapsed(keys.lowercased())
        guard path.count >= 2, let first = path.first, let last = path.last else { return [] }
        let ends = Endpoints(first: first, last: last)
        guard let words = swipeWords[ends] else { return [] }
        // next[position, key] is the position just after the next occurrence of that key.
        // The stroke is bounded to 192 bytes, leaving 255 as the missing-key sentinel.
        let width = Self.keyIDs.count
        var next = Array(repeating: UInt8.max, count: (path.count + 1) * width)
        for i in path.indices.reversed() {
            guard let key = Self.keyIDs[path[i]] else { return [] }
            for j in 0..<width { next[i * width + j] = next[(i + 1) * width + j] }
            next[i * width + Int(key)] = UInt8(i + 1)
        }
        let context = Context(before)
        let length = Self.pathLength(path)
        var best = Candidates()
        candidates: for candidate in words {
            guard candidate.count >= 2, candidate.count <= path.count else { continue }
            let detour = 1 - candidate.distance / length
            guard detour <= 0.52 else { continue }
            // The first and last keys are already matched by the index.
            let start = Int(candidate.offset)
            var cursor = 1
            for index in (start + 1)..<(start + Int(candidate.count) - 1) {
                let key = swipeKeys[index]
                cursor = Int(next[cursor * width + Int(key)])
                if cursor >= path.count { continue candidates }
            }
            let word = candidate.word
            let extraKeys = path.count - Int(candidate.count)
            let score = weight(word, context: context) * 0.34 - detour * 15 - Double(extraKeys) * 0.2
            best.add(word, score: score + (extraKeys == 0 ? 5 : 0))
        }
        return best.words
    }

    private static func collapsed(_ text: String) -> [Character] {
        var letters: [Character] = []
        for key in text where key != letters.last { letters.append(key) }
        return letters
    }

    private static func pathLength(_ letters: [Character]) -> Double {
        var distance = 0.0
        for (a, b) in zip(letters, letters.dropFirst()) {
            distance += Self.distance(from: a, to: b)
        }
        return distance
    }

    private static func distance(from a: Character, to b: Character) -> Double {
        guard let start = AutoCorrect.position[a], let end = AutoCorrect.position[b] else { return 0 }
        return hypot(end.x - start.x, (end.y - start.y) * 1.5)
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

    private struct Entry {
        let language: String?
        let frequency: Double
    }

    private static let vocabulary: [String: Entry] = {
        var lexicon: [String: Entry] = [:]
        func add(_ words: String, _ language: String) {
            for (index, token) in words.split(whereSeparator: \.isWhitespace).enumerated() {
                let word = String(token)
                let frequency = 3 / (1 + Double(index) / 85)
                if let old = lexicon[word] {
                    lexicon[word] = Entry(language: old.language == language ? language : nil,
                                          frequency: max(frequency, old.frequency))
                } else {
                    lexicon[word] = Entry(language: language, frequency: frequency)
                }
            }
        }
        add("""
            jag det är att och du i en har på vi för som inte med den kan till av ett om så men var mig dig
            hej tack kommer ska bara bra hur vad när nu ja nej vill göra här då de han hon ha vara bli får
            från eller dom också vet min man din detta idag imorgon ses allt mycket skulle tänker hemma ni
            går händer blir snart helt redan behöver låter gärna varför kväll efter finns upp sen tid igen
            verkligen jobb jobbar alla själv under lite känns kul in oss kanske via ut klart absolut samma
            där vägen väg hem hos innan utan jo hoppas fint gång skriva nog fram varje runt dessa tillsammans
            honom henne låt läget visst tag dem mer väl flera någon sina sånt rätt prata träffas ringa skicka
            kolla möte vecka dag dagar glad roligt gott god morgon natt helg helgen morgondagens toppen super
            perfekt jättemycket precis lätt svårt senare alltid aldrig ibland kom gjort gör ta gå säg säga
            ring hjälper hjälp hjälpa hjälpen skickar åka åker älskar saknar puss kram tackar hallå tja
            förlåt grattis lycka kör funkar fungerar fråga frågor svenska engelska stockholm göteborg kaffe
            lunch middag fredag lördag söndag måndag tisdag onsdag torsdag ikväll eftermiddag igår minuter
            klockan förmiddag tidigt sent först andra sista börja börjar slutar sluta hitta hittat stor liten
            nytt ny nya mår bättre bäst okej fin trevlig resten testa bokar boka åkte kunde tänkte verkar
            byta nästa håller sedan måste fortfarande plats varit berättar säker hinner vänta väntar nämligen
            köpa ord skriver skickade testar världen värld halloj tänkt haft oxå jättebra grymt kl timme
            timmar faktiskt älskling mysigt köper bästa litet skönt jobbet inne ute välkommen meddelande
            telefon tangentbord läsa förstås förbättra svara berätta höra hörs komma efteråt början typ
            bilder bild namn första tala grym riktigt varmt antingen tagit tiden just klar tillbaks tillhör
            hälsningar vän er japp drar välkomna mail halva sekunder svensk två tre fyra fem gilla gillar
            alltså menar tycker frågar ringde lägga sett jul jagar bildar barn duktig rolig vädret
            hans hennes deras vår våra minns mitt mina dina ditt självklart väljer välja pengar jobbat noga
            """, "sv")
        add("""
            the i you to and a is it that for in are of have on can we this was with be do my your at so will
            not me what how all thanks would just know if about like no yes up good now there go as but get
            from see want when day one time then out think here an am really hello thank hey love more some
            into after been who could should need great did today tomorrow home soon going well right nice
            back also work send let please still much us take sure meeting them too come where free make
            looks happy new only long got fine god men via super later anything next something than people
            world things down over other why first again way doing check last best help better tonight most
            everyone wait already getting tell never same always both awesome actually cool hope okay perfect
            amazing ready hi morning night afternoon evening weekend lunch dinner coffee friday monday
            tuesday wednesday thursday saturday sunday week month year yesterday moment looking forward sorry
            welcome birthday congratulations call text coming message working office friends fun family team
            together english swedish sent writing keyboard swipe test maybe minute minutes off few before
            talk around very feel exactly makes sense because use own start place phone thing look find
            thought absolutely works everything any another meet life easy sounds waiting earlier talking
            made say play were by every luck apple beautiful hours days feeling read company project regards
            date follow remember might keep friend he she him her its their our his does they even senders
            until must without during different enough once seems such
            someone bit
            """, "en")
        return lexicon
    }()
}
