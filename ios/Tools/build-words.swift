import AppKit
// Keeps the words the Mac's own dictionary accepts, in order of how common they are.
// swiftc -O build-words.swift -o /tmp/build-words && /tmp/build-words sv sv_50k.txt > ../Shared/Words/words-sv.txt
let lang = CommandLine.arguments[1], input = CommandLine.arguments[2]
let checker = NSSpellChecker.shared
let letters = Set("abcdefghijklmnopqrstuvwxyzåäöéèüáàçñóøæ")
var out = 0
var seen = Set<String>()
for line in try! String(contentsOfFile: input, encoding: .utf8).split(separator: "\n") {
    let word = String(line.split(separator: " ")[0])
    guard word.count >= 1, word.count <= 24, word.allSatisfy({ letters.contains($0) }) else { continue }
    if word.count == 1, !(lang == "sv" ? "iåö" : "ia").contains(word) { continue }
    let range = checker.checkSpelling(of: word, startingAt: 0, language: lang, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
    if range.location == NSNotFound, seen.insert(word).inserted { print(word); out += 1 }
}
FileHandle.standardError.write("\(lang) \(out)\n".data(using: .utf8)!)
