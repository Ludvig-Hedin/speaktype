import Foundation

/// Say a word, then spell it: "her name is Patty, P-A-T-I" should be written "her name is Pati".
/// The letters are an instruction about the spelling, never text the speaker wants.
///
/// Pure text rules, no language model and no network, so it works for every transcription
/// engine, with writing polish off, and always the same way. When it is not clear which word
/// the letters belong to ("options A, B, C", "the U-S-A"), the text is left alone.
///
/// The Mac app has the same file in `speaktype/Services/Transcription`. Change both.
enum SpelledWords {
    nonisolated static func apply(to transcript: String, dictionary: [String] = []) -> String {
        guard letterRun.firstMatch(in: transcript, range: full(transcript)) != nil else { return transcript }
        var text = transcript
        var position = 0
        var corrections: [(heard: String, spelled: String)] = []
        while position < text.utf16.count,
              let match = letterRun.firstMatch(
                in: text, options: [.withTransparentBounds, .withoutAnchoringBounds],
                range: NSRange(location: position, length: text.utf16.count - position)) {
            if let edit = bestEdit(for: match.range, in: text, dictionary: dictionary) {
                text = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
                position = max(position, edit.range.location + edit.replacement.utf16.count)
                if let correction = edit.correction { corrections.append(correction) }
            } else {
                position = match.range.upperBound
            }
        }
        for correction in corrections { text = replaceOthers(correction, in: text) }
        return text
    }

    // MARK: - Finding the letters

    /// "P-A-T-I", or at least three single capitals: "P A T I", "P, A, T, I", "P. A. T. I".
    /// Whisper also writes small letters, "p, a, t, i"; those need at least four.
    /// Not part of a longer word, address or code: "A-B-test", "G-P-T-4", "e-v.se".
    private nonisolated static let letterRun = regex(
        #"(?<![\p{L}\p{M}\p{N}@._/\\+#'’-])(?:\p{L}(?:-\p{L})+|\p{L}(?:[‐‑–]\p{L})+|\p{L}(?: [-–] \p{L})+"#
            + #"|\p{Lu}(?: \p{Lu}){2,}|\p{Lu}(?:, \p{Lu}){2,}|\p{Lu}(?:\. ?\p{Lu}){2,}|\p{Ll}(?:, \p{Ll}){3,}|\p{Ll}(?: \p{Ll}){3,})"#
            + #"(?![\p{L}\p{M}\p{N}@_/\\+#]|[-‐‑–][\p{L}\p{N}]|\.[\p{L}\p{N}])"#)

    private nonisolated static let word = regex(#"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{M}]+)?"#)

    /// Words people say between the word and its letters. Removed together with the letters.
    private nonisolated static let fillers: Set<String> = [
        "that", "that's", "thats", "it's", "its", "it", "is", "which", "as", "so", "and", "um", "uh", "like",
        "det", "den", "som", "är", "alltså", "eh", "öh", "och", "så", "med", "with",
    ]
    private nonisolated static let spellingCues: Set<String> = [
        "spelled", "spelt", "spelling", "stavas", "stavat", "stavad", "stavning", "bokstaveras", "bokstaverat",
    ]
    /// "It is called P-A-T-I": a name follows, so the letters can be joined on their own.
    private nonisolated static let namingWords: Set<String> = [
        "called", "named", "heter", "hette", "kallas", "kallad", "kallat",
    ]

    /// Two different things are being compared, so both have to stay: "not Catherine, it's K-A-T-H-R-Y-N".
    private nonisolated static let contrasts: Set<String> = [
        "not", "or", "but", "and", "versus", "vs", "than", "instead", "without",
        "inte", "ej", "eller", "utan", "men", "och", "än", "istället",
    ]
    private nonisolated static let negations: Set<String> = ["not", "isn't", "isnt", "wasn't", "wasnt", "aren't", "don't", "inte", "ej"]
    /// Names that are also ordinary words. Other places in the text may mean the ordinary word.
    private nonisolated static let commonWords: Set<String> = [
        "will", "may", "mark", "april", "june", "august", "rose", "grace", "hope", "faith", "joy", "art", "bill",
        "sue", "pat", "jack", "frank", "nick", "rob", "drew", "chase", "grant", "guy", "miles", "sky", "dawn",
        "summer", "autumn", "right", "white", "brown", "green", "black", "young", "stone", "wood", "price",
        "short", "long", "hall", "page", "banks", "rivers", "baker", "cook", "fields", "brooks", "west", "north",
        "china", "turkey", "paris", "maj", "mars", "sten", "björn", "lena", "stig", "berg", "ros", "lilja",
    ]

    // MARK: - Deciding

    private struct Edit {
        var range: NSRange
        var replacement: String
        var score: Double
        var correction: (heard: String, spelled: String)?
    }

    private struct Token {
        var text: String
        var range: NSRange
        /// Part of an e-mail address, a link, a number or a hyphenated code. Never a heard word.
        var isPlain: Bool
        var plainText: String { text.lowercased().replacingOccurrences(of: "’", with: "'") }
    }

    private struct Candidate {
        /// `instead`: the letters become the word, and the word that was heard stays.
        enum Place { case before, further, after, instead }
        var range: NSRange
        var score: Double
        var place: Place
    }

    /// "P A T I I think", "f, a, r, o, i morgon": the last letter is the next word, not part of the name.
    private nonisolated static func bestEdit(for run: NSRange, in text: String, dictionary: [String]) -> Edit? {
        let whole = edit(for: run, in: text, dictionary: dictionary)
        let letters = (text as NSString).substring(with: run)
        let last = letters.last ?? " ", doubled = letters.lowercased().filter(\.isLetter).suffix(2) == String([last, last]).lowercased()
        // Only when the sentence goes on, and "a" only after another a: "Karin, c, a, r, i, n, a" is Carina.
        guard letters.dropLast().last == " ", "Iiå".contains(last) || (last == "a" && doubled),
              character(at: run.upperBound, in: text as NSString) == " ",
              character(at: run.upperBound + 1, in: text as NSString)?.isLetter == true,
              !letters.contains(where: { "-‐‑–".contains($0) }),
              letters.filter(\.isLetter).count >= 4 else { return whole }
        let shorter = letters.dropLast().reversed().drop { !$0.isLetter }.count
        guard let trimmed = edit(for: NSRange(location: run.location, length: shorter), in: text, dictionary: dictionary)
        else { return whole }
        return trimmed.score >= (whole?.score ?? 0) ? trimmed : whole
    }

    private nonisolated static func edit(for run: NSRange, in text: String, dictionary: [String]) -> Edit? {
        let source = text as NSString
        let written = source.substring(with: run)
        let letters = written.filter(\.isLetter)
        let isHyphenated = written.contains { "-‐‑–".contains($0) }
        let before = tokens(before: run.location, in: text)
        let after = tokens(after: run.upperBound, in: text)

        // Step over "it's spelled" between the word and its letters.
        var anchorEnd = before.count
        var hasCue = false
        while anchorEnd > 0 {
            let token = before[anchorEnd - 1].plainText
            // "Spelled as P-A-T-I", but not "misspell receive as R-E-C-I-E-V-E".
            if token == "as", anchorEnd < 2 || !spellingCues.contains(before[anchorEnd - 2].plainText) { break }
            if spellingCues.contains(token) { hasCue = true } else if !fillers.contains(token) { break }
            anchorEnd -= 1
        }
        if !hasCue, anchorEnd < before.count, anchorEnd > 0 {
            let first = before[anchorEnd], last = before[before.count - 1]
            // "Patty, it's P-A-T-I" and "Patty is P-A-T-I" are about spelling. In "what Patty is, P-A-T-I"
            // the little word belongs to the sentence.
            let isAside = hasPause(from: before[anchorEnd - 1].range.upperBound, to: first.range.location, in: source)
                || !hasPause(from: last.range.upperBound, to: run.location, in: source)
            // "Anna and E-V-A" are two people.
            if !isAside || before[anchorEnd...].contains(where: { contrasts.contains($0.plainText) }) {
                anchorEnd = before.count
            }
        }
        // "Spelled with P-H" is about a part of the word, not the whole word.
        if let last = before.last?.text.lowercased(), last == "with" || last == "med" { return nil }

        var candidates: [Candidate] = []
        for end in Set([before.count, anchorEnd]) where end > 0 {
            for count in 1...3 where end - count >= 0 {
                let words = Array(before[(end - count)..<end])
                guard isOnePhrase(words, in: source),
                      !crossesLine(from: words.last!.range.upperBound, to: run.location, in: source) else { break }
                let isStart = startsSentence(words[0].range.location, in: source)
                if let score = accept(words, letters: letters, isHyphenated: isHyphenated, isStart: isStart,
                                      paused: hasPause(from: words.last!.range.upperBound, to: run.location, in: source),
                                      hasCue: hasCue && end == anchorEnd) {
                    // "It's not Catherine, it's K-A-T-H-R-Y-N."
                    let isNegated = end < before.count && !hasCue && end > count
                        && negations.contains(before[end - count - 1].plainText)
                    // "I like cats. C-A-T-S is the name": the letters start their own sentence.
                    let startsOwn = end == before.count && startsSentence(run.location, in: source)
                        && character(at: run.upperBound, in: source) == " "
                        && character(at: run.upperBound + 1, in: source)?.isLowercase == true
                        && after.first.map { !conjunctions.contains($0.plainText) } ?? false
                    candidates.append(Candidate(
                        range: union(words), score: score, place: isNegated || startsOwn ? .instead : .before))
                }
            }
        }
        if letters.count >= 3, isHyphenated {
            // "Like Bevel has, B-E-V-E-L": a few words in between, so it has to be close.
            for index in stride(from: before.count - 2, through: max(0, before.count - 7), by: -1) {
                let token = before[index]
                let gap = source.substring(with: between(token.range.upperBound, run.location))
                guard !gap.contains(where: { ".!?…\n".contains($0) }) else { break }
                let score = similarity(token.text, letters)
                if token.isPlain, score >= 0.75, isName(token.text) || score >= 0.99 {
                    let isContrast = before[(index + 1)...].contains { contrasts.contains($0.plainText) }
                    // "Change Catherine to K-A-T-H-R-Y-N": without a pause the letters have their own place.
                    let fillersStart = anchorEnd < before.count && anchorEnd > 0
                        && hasPause(from: before[anchorEnd - 1].range.upperBound, to: before[anchorEnd].range.location, in: source)
                    let isAside = fillersStart
                        || hasPause(from: before[before.count - 1].range.upperBound, to: run.location, in: source)
                    candidates.append(Candidate(
                        range: token.range, score: score, place: isContrast || !isAside ? .instead : .further))
                }
            }
        }
        // "It is P-A-T-I, Patty": the word comes after its letters.
        for count in 1...3 where after.count >= count {
            let words = Array(after[0..<count])
            guard isOnePhrase(words, in: source),
                  !source.substring(with: between(run.upperBound, words[0].range.location))
                    .contains(where: { ".!?…\n".contains($0) }) else { break }
            let score = similarity(joined(words), letters)
            // An ordinary word after an abbreviation is just the next word: "the I-O-S is better".
            if words.allSatisfy(\.isPlain), score >= 0.99 || (letters.count >= 3 && isName(words[0].text) && score >= 0.74) {
                candidates.append(Candidate(range: union(words), score: score, place: .after))
            }
        }

        // The closest match wins. When equal: the nearest word before the letters.
        var best: Candidate?
        for candidate in candidates where best == nil || candidate.score > best!.score + 0.001 { best = candidate }
        guard let best else {
            guard isHyphenated else { return nil }
            return joinedName(letters, run: run, before: before, hasCue: hasCue, in: source, dictionary: dictionary)
        }

        let heard = source.substring(with: best.range)
        let (stem, ending) = splitPossessive(heard)
        let spelled = spelling(letters, heard: stem, dictionary: dictionary)
        let changed = spelled != stem
        let correction = changed && isName(stem) && stem.count >= 3 && !startsSentence(best.range.location, in: source)
            ? (heard: stem, spelled: spelled) : nil

        switch best.place {
        case .before:
            let gap = source.substring(with: between(best.range.upperBound, run.location))
            // A quote right before the letters opens around them. Any other closes around the word.
            let opensLetters = gap.count > 1 && gap.last.map { "\"“”«'‘".contains($0) } == true
            let closing = String((opensLetters ? gap.dropLast() : gap[...]).prefix { !$0.isLetter }.filter { "\"”»'’".contains($0) })
            let aside = asideEnd(run: run, heard: stem, letters: letters, after: after, in: source)
            let start = best.range.location
            var replacement = spelled + ending + closing
            var end = aside
            if gap.contains("("), character(at: end, in: source) == ")" { end += 1 }
            if opensLetters, let quote = character(at: end, in: source), "\"”»'’".contains(quote) { end += 1 }
            let next = character(at: end, in: source)
            if let mark = gap.first(where: { "?!".contains($0) }) {
                replacement.append(mark)
                if let next, ".,?!".contains(next) { end += 1 }
            } else if gap.contains("."), next == nil || (next == " " && startsWithCapital(after: end, in: source)) {
                replacement.append(".")
            } else if next == ",", gap.contains(","), !keepsComma(before: start, after: end, in: source) {
                end += 1
            } else if let next, "–—".contains(gap.trimmingCharacters(in: .whitespaces).first ?? " "),
                      next == " ", let dash = character(at: end + 1, in: source), "–—".contains(dash) {
                end += 2
            }
            return Edit(range: between(start, end), replacement: replacement, score: best.score, correction: correction)

        case .instead:
            let capital = startsSentence(run.location, in: source)
            return Edit(range: run, replacement: capital ? capitalized(spelled) : spelled, score: best.score, correction: nil)

        case .further:
            // "Erik Jones, that's E-R-I-K": the little words go with the letters.
            let start = anchorEnd > 0 && before[anchorEnd - 1].range.location >= best.range.location
                ? trimBack(from: min(run.location, before[anchorEnd - 1].range.upperBound), in: source)
                : trimBack(from: run.location, in: source)
            let middle = source.substring(with: between(best.range.upperBound, start))
            return Edit(range: between(best.range.location, run.upperBound),
                        replacement: spelled + ending + middle, score: best.score, correction: correction)

        case .after:
            var start = run.location
            let gap = source.substring(with: between(run.upperBound, best.range.location))
            if gap.contains(","), character(at: start - 2, in: source) == "," {
                start = trimBack(from: start, in: source)
                return Edit(range: between(start, best.range.upperBound),
                            replacement: " " + spelled + ending, score: best.score, correction: correction)
            }
            let capital = startsSentence(start, in: source)
            return Edit(range: between(start, best.range.upperBound),
                        replacement: (capital ? capitalized(spelled) : spelled) + ending,
                        score: best.score, correction: correction)
        }
    }

    /// How well the words fit the letters, or nil when they are probably unrelated.
    /// Lowercase words need a closer match: an ordinary word before an abbreviation has to stay.
    private nonisolated static func accept(
        _ words: [Token], letters: String, isHyphenated: Bool, isStart: Bool, paused: Bool, hasCue: Bool
    ) -> Double? {
        guard words.allSatisfy(\.isPlain) else { return nil }
        let heard = joined(words)
        guard heard.count >= 2 else { return nil }
        let score = similarity(heard, letters)
        if score >= 0.99 { return score }
        guard letters.count >= 3, heard.count >= 3 else { return nil }
        if words.count > 1 { return score >= 0.7 && sameStart(heard, letters) ? score : nil }
        if !hasCue, !isName(heard) || isStart {
            // "Please call C-A-R-L" has no pause; "small, S, M, L" is a list. Four or more is spelling.
            if !paused || (!isHyphenated && letters.count < 4) { return score >= 0.8 ? score : nil }
            return score >= (letters.count == 3 ? 0.74 : 0.6) ? score : nil
        }
        if letters.count == 3 { return score >= 0.6 ? score : nil }
        if sameStart(heard, letters) { return score >= (hasCue ? 0.34 : 0.55) ? score : nil }
        return score >= (hasCue ? 0.5 : 0.6) ? score : nil
    }

    /// No word was heard first: "the company is called B-I-Z-C-A-P" becomes "called Bizcap".
    private nonisolated static func joinedName(
        _ letters: String, run: NSRange, before: [Token], hasCue: Bool, in source: NSString, dictionary: [String]
    ) -> Edit? {
        guard letters.count >= 3, let last = before.last else { return nil }
        let gap = source.substring(with: between(last.range.upperBound, run.location))
        guard !gap.contains(where: { ".!?…\n".contains($0) }) else { return nil }
        let words = before.suffix(2).map { $0.text.lowercased() }
        let isNaming = namingWords.contains(words.last!) || hasCue
            || ["name is", "namn är", "names is", "namnet är"].contains(words.joined(separator: " "))
        guard isNaming, !isAlphabet(letters) else { return nil }
        let isInitials = letters.count == 3 || !letters.lowercased().contains { "aeiouyåäöéèü".contains($0) }
        let name = dictionaryTerm(letters, dictionary) ?? (isInitials ? letters.uppercased() : capitalized(letters.lowercased()))
        return Edit(range: run, replacement: name, score: 0, correction: nil)
    }

    // MARK: - Spelling

    /// The spelled word, written with the capitals of the word that was heard.
    private nonisolated static func spelling(_ letters: String, heard: String, dictionary: [String]) -> String {
        if let term = dictionaryTerm(letters, dictionary) { return term }
        let lowercase = letters.lowercased()
        // Spelled in one go is one word: "Open AI, O-P-E-N-A-I" is "OpenAI".
        if heard.filter(\.isLetter).lowercased() == lowercase { return heard.filter { !$0.isWhitespace } }
        let heardLetters = heard.filter(\.isLetter)
        if heardLetters.count > 1, heardLetters == heardLetters.uppercased() { return letters.uppercased() }
        return heardLetters.first?.isUppercase == true ? capitalized(lowercase) : lowercase
    }

    private nonisolated static func dictionaryTerm(_ letters: String, _ dictionary: [String]) -> String? {
        let wanted = letters.lowercased()
        return dictionary.first { $0.filter { !$0.isWhitespace && $0 != "-" }.lowercased() == wanted }
    }

    /// The same misheard name elsewhere in the dictation gets the same spelling.
    private nonisolated static func replaceOthers(_ correction: (heard: String, spelled: String), in text: String) -> String {
        let heard = NSRegularExpression.escapedPattern(for: correction.heard)
        let others = regex(#"(?<![\p{L}\p{M}\p{N}@#._/\\-])"# + heard + #"(?![\p{L}\p{M}\p{N}@_/\\-]|\.[\p{L}\p{N}])"#)
        guard !commonWords.contains(correction.heard.lowercased()) else { return text }
        let result = NSMutableString(string: text)
        for match in others.matches(in: text, range: full(text)).reversed() {
            // Every word has a capital there, so a short one may be something else.
            if correction.heard.count < 5, startsSentence(match.range.location, in: text as NSString) { continue }
            result.replaceCharacters(in: match.range, with: correction.spelled)
        }
        return result as String
    }

    // MARK: - Similarity

    /// 1 is the same sound, 0 nothing in common. Letters that often sound alike count as equal.
    nonisolated static func similarity(_ first: String, _ second: String) -> Double {
        let a = sounds(splitPossessive(first).stem), b = sounds(second)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let cost = min(diagonal + (a[i - 1] == b[j - 1] ? 0 : 1), row[j] + 1, row[j - 1] + 1)
                diagonal = row[j]
                row[j] = cost
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }

    private nonisolated static func sounds(_ word: String) -> [Character] {
        var text = word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        for (from, to) in [("ph", "f"), ("ge", "je"), ("gi", "ji"), ("c", "k"), ("q", "k"), ("z", "s"), ("w", "v"), ("y", "i")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        var result: [Character] = []
        for letter in text where letter.isLetter || letter.isNumber {
            if result.last != letter { result.append(letter) }
        }
        return result
    }

    private nonisolated static func sameStart(_ first: String, _ second: String) -> Bool {
        func group(_ word: String) -> Character? {
            guard let letter = sounds(word).first else { return nil }
            switch letter {
            case "g", "j", "i": return "j"
            case "s", "x": return "s"
            case "f", "v": return "f"
            default: return letter
            }
        }
        return group(first) != nil && group(first) == group(second)
    }

    /// "A-B-C" or "L-M-N-O" is the alphabet, not a word.
    private nonisolated static func isAlphabet(_ letters: String) -> Bool {
        let values = letters.lowercased().unicodeScalars.map(\.value)
        return zip(values, values.dropFirst()).allSatisfy { $1 == $0 + 1 }
    }

    // MARK: - Reading the text around the letters

    private nonisolated static func tokens(before location: Int, in text: String) -> [Token] {
        let start = max(0, location - 240)
        return tokens(in: NSRange(location: start, length: location - start), of: text)
    }

    private nonisolated static func tokens(after location: Int, in text: String) -> [Token] {
        tokens(in: NSRange(location: location, length: min(120, text.utf16.count - location)), of: text)
    }

    private nonisolated static func tokens(in range: NSRange, of text: String) -> [Token] {
        let source = text as NSString
        return word.matches(in: text, options: [.withTransparentBounds], range: range).map { match in
            let value = source.substring(with: match.range)
            let previous = character(at: match.range.location - 1, in: source)
            let next = character(at: match.range.upperBound, in: source)
            let afterNext = character(at: match.range.upperBound + 1, in: source)
            let joinsBefore = previous.map { "@._/\\-‑#".contains($0) } ?? false
            let joinsAfter = next.map { "@_/\\-‑".contains($0) } ?? false
                || (next == "." && (afterNext?.isLetter == true || afterNext?.isNumber == true))
            return Token(text: value, range: match.range,
                         isPlain: !joinsBefore && !joinsAfter && value.contains(where: \.isLetter))
        }
    }

    /// Only spaces between the words, as in "Biz Cap".
    private nonisolated static func isOnePhrase(_ words: [Token], in source: NSString) -> Bool {
        zip(words, words.dropFirst()).allSatisfy {
            source.substring(with: between($0.range.upperBound, $1.range.location)) == " "
        }
    }

    /// Where the aside ends, including the word said once more: "Biscap, B-I-Z-C-A-P, Biscap, om".
    private nonisolated static func asideEnd(
        run: NSRange, heard: String, letters: String, after: [Token], in source: NSString
    ) -> Int {
        for count in 1...3 where after.count >= count {
            let words = Array(after[0..<count])
            let gap = source.substring(with: between(run.upperBound, words[0].range.location))
            guard isOnePhrase(words, in: source), words.allSatisfy(\.isPlain),
                  gap.allSatisfy({ $0 == " " || $0 == "," }) else { break }
            let again = joined(words)
            if similarity(again, letters) >= 0.99
                || again.lowercased() == heard.filter({ !$0.isWhitespace }).lowercased() {
                return union(words).upperBound
            }
        }
        return run.upperBound
    }

    private nonisolated static let conjunctions: Set<String> = ["and", "or", "but", "och", "eller", "men"]
    /// "Lauren Tan, hon som jobbar": the comma belongs to what follows.
    private nonisolated static let explanations: Set<String> = [
        "who", "which", "that", "the", "this", "a", "an", "he", "she", "they", "it", "i", "you", "we",
        "som", "hon", "han", "hen", "den", "det", "de", "dem", "en", "ett", "vilken", "jag", "du", "vi",
    ]

    /// "Anna, Pati, Johan" needs its comma. "My friend Pati called" does not.
    private nonisolated static func keepsComma(before start: Int, after comma: Int, in source: NSString) -> Bool {
        if character(at: start - 2, in: source) == "," { return true }
        guard character(at: comma + 1, in: source) == " ",
              character(at: comma + 2, in: source)?.isLowercase == true else { return true }
        let rest = source.substring(with: NSRange(location: comma + 1, length: min(60, source.length - comma - 1)))
        let following = rest.split(separator: " ").prefix(3)
        let next = following.first.map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() } ?? ""
        if conjunctions.contains(next) { return false }
        return explanations.contains(next) || following.contains { $0.hasSuffix(",") }
    }

    private nonisolated static func trimBack(from location: Int, in source: NSString) -> Int {
        var start = location
        while let previous = character(at: start - 1, in: source), " ,:;–—-(".contains(previous) { start -= 1 }
        return start
    }

    private nonisolated static func startsSentence(_ location: Int, in source: NSString) -> Bool {
        var index = location - 1
        while let previous = character(at: index, in: source) {
            if previous == "\n" { return true }
            if !" \"“”'’«»(".contains(previous) { return ".!?…".contains(previous) }
            index -= 1
        }
        return true
    }

    private nonisolated static func startsWithCapital(after location: Int, in source: NSString) -> Bool {
        character(at: location + 1, in: source)?.isUppercase == true
    }

    private nonisolated static func hasPause(from start: Int, to end: Int, in source: NSString) -> Bool {
        source.substring(with: between(start, end)).contains { !$0.isWhitespace }
    }

    private nonisolated static func crossesLine(from start: Int, to end: Int, in source: NSString) -> Bool {
        source.substring(with: between(start, end)).contains(where: \.isNewline)
    }

    private nonisolated static func splitPossessive(_ word: String) -> (stem: String, ending: String) {
        for ending in ["'s", "’s"] where word.lowercased().hasSuffix(ending) {
            return (String(word.dropLast(2)), String(word.suffix(2)))
        }
        return (word, "")
    }

    private nonisolated static func isName(_ word: String) -> Bool { word.first?.isUppercase == true }

    private nonisolated static func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst()
    }

    private nonisolated static func joined(_ words: [Token]) -> String { words.map(\.text).joined() }

    private nonisolated static func union(_ words: [Token]) -> NSRange {
        between(words[0].range.location, words[words.count - 1].range.upperBound)
    }

    private nonisolated static func between(_ start: Int, _ end: Int) -> NSRange {
        NSRange(location: start, length: max(0, end - start))
    }

    private nonisolated static func full(_ text: String) -> NSRange { NSRange(location: 0, length: text.utf16.count) }

    private nonisolated static func character(at index: Int, in source: NSString) -> Character? {
        guard index >= 0, index < source.length, let scalar = Unicode.Scalar(source.character(at: index)) else { return nil }
        return Character(scalar)
    }

    private nonisolated static func regex(_ pattern: String) -> NSRegularExpression {
        // Every pattern is fixed in this file or escaped, so it always compiles.
        try! NSRegularExpression(pattern: pattern)
    }
}
