import Foundation

enum DictationHints {
    nonisolated static let dictionaryKey = "dictationDictionary"
    nonisolated static let languageKey = "transcriptionLanguage"
    /// Old stored value from when "Swedish + English" was one menu item. Still read as sv + en.
    static let swedishEnglish = "sv-en"
    static let maximumTerms = 30
    static let maximumTermBytes = 64

    /// The languages the user speaks, first one first. Stored as "sv,en"; empty means auto-detect.
    nonisolated static func languages(for selection: String) -> [String] {
        if selection == swedishEnglish { return ["sv", "en"] }
        var seen: Set<String> = []
        return selection.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "auto" && seen.insert($0).inserted }
    }

    nonisolated static func selection(for languages: [String]) -> String {
        languages.isEmpty ? "auto" : languages.joined(separator: ",")
    }

    /// Set only when exactly one language is picked; engines that take one language get it.
    nonisolated static func singleLanguage(_ selection: String) -> String? {
        let picked = languages(for: selection)
        return picked.count == 1 ? picked[0] : nil
    }

    /// Several languages picked: the engine detected `detected`. Keep it when it is one of
    /// them; a near neighbour (Norwegian for Swedish) means the picked one was meant.
    /// Anything else stays auto-detect so real speech is never forced into a wrong language.
    nonisolated static func constrain(detected: String?, to selection: String) -> String? {
        let picked = languages(for: selection)
        if picked.count == 1 { return picked[0] }
        guard picked.count > 1, let detected else { return nil }
        if picked.contains(detected) { return detected }
        guard let family = languageFamilies.first(where: { $0.contains(detected) }) else { return nil }
        return picked.first(where: { family.contains($0) })
    }

    /// Languages Whisper often mixes up with each other.
    private nonisolated static let languageFamilies: [Set<String>] = [
        ["sv", "no", "nn", "da", "fo", "is"],
        ["es", "pt", "gl", "ca", "it", "oc"],
        ["nl", "af", "de", "lb"],
        ["ru", "uk", "be", "bg", "mk"],
        ["hr", "sr", "bs", "sl", "cs", "sk", "pl"],
        ["hi", "ur", "mr", "ne", "sa"],
        ["ms", "id", "jw", "su", "tl"],
        ["zh", "yue"],
        ["fi", "et"],
    ]

    /// Language names in English for prompts, e.g. "Swedish or English".
    nonisolated static func spokenList(_ codes: [String]) -> String {
        let names = codes.map { Locale(identifier: "en").localizedString(forLanguageCode: $0) ?? $0 }
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
    }

    /// Rewrites the old "sv-en" value once, so every screen reads the same list.
    static func migrateStoredLanguage(in defaults: UserDefaults = .standard) {
        if defaults.string(forKey: languageKey) == swedishEnglish {
            defaults.set(selection(for: ["sv", "en"]), forKey: languageKey)
        }
    }

    static func keywords(in dictionary: String) -> [String] {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "<>"))
        var seen: Set<String> = []
        var terms: [String] = []
        for line in dictionary.split(whereSeparator: \.isNewline) {
            let term = line.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty, term.utf8.count <= maximumTermBytes,
                  term.rangeOfCharacter(from: forbidden) == nil else { continue }
            let comparison = term.precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(comparison).inserted else { continue }
            terms.append(term)
            if terms.count == maximumTerms { break }
        }
        return terms
    }
}
