// Builds the Hum keyboard's personal word list from word counts (made by a script that reads
// only the user's own sent messages and never keeps message text). Words the user writes
// often stay as theirs; frequent slips of a much more common word become fixes.
//
// swiftc -parse-as-library -O -o build/build-lexicon Shared/AutoCorrect.swift Tools/build-lexicon.swift
// build/build-lexicon word-counts.json out/hum-words.txt
// Prints only totals: the words themselves stay in the output file.
import AppKit
import Foundation

@main
enum BuildLexicon {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3,
              let data = FileManager.default.contents(atPath: arguments[1]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let counts = json["counts"] as? [String: Int],
              let mixed = json["mixed"] as? [String: Int],
              let capital = json["capital"] as? [String: Int] else {
            print("usage: build-lexicon word-counts.json out.txt")
            exit(1)
        }

        let checker = NSSpellChecker.shared
        let languages = ["sv", "en"].filter { checker.availableLanguages.contains($0) }
        print("dictionaries:", languages)
        var cache: [String: Bool] = [:]
        func isWord(_ word: String) -> Bool {
            if let known = cache[word] { return known }
            let known = languages.contains { language in
                checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                      inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
            }
            cache[word] = known
            return known
        }

        let letters = Set(AutoCorrect.alphabet)
        let typed = counts.filter { $0.value >= 2 && $0.key.count <= 24 && $0.key.allSatisfy(letters.contains) }
        let engine = AutoCorrect(personal: typed, isWord: isWord)

        var personal: [String: Int] = [:]
        var fixes: [String: String] = [:]
        for (word, count) in typed {
            // Names (Calle, Åke, Ludvigs) and brands (iOS, GitHub) are meant, and so are short words.
            let isName = (mixed[word, default: 0] + capital[word, default: 0]) * 3 >= count
            if !isName, word.count >= 3, !isWord(word), let meant = engine.dominatingVariant(of: word),
               isWord(meant) || typed[meant, default: 0] >= 50,
               word != meant + "s", meant != word + "r" {  // "antons", "åke": an ending or a name, not a slip
                fixes[word] = meant
                continue
            }
            if isWord(word) || count >= AutoCorrect.knownCount { personal[word] = count }
        }
        let kept = Dictionary(uniqueKeysWithValues: personal.sorted { $0.value > $1.value }.prefix(25_000).map { ($0.key, $0.value) })
        let out = AutoCorrect.encode(personal: kept, fixes: fixes)
        FileManager.default.createFile(atPath: arguments[2], contents: out)
        print("words:", kept.count, "fixes:", fixes.count, "bytes:", out.count)
    }
}
