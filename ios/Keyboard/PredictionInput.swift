import Foundation

/// Each delete crosses the host boundary. Keep the matching characters in place.
struct KeyboardEdit {
    let deletes: Int
    let insertion: String

    init(replacing old: String, with new: String) {
        let kept = zip(old, new).prefix(while: { $0 == $1 }).count
        deletes = old.count - kept
        insertion = String(new.dropFirst(kept))
    }
}

/// A proposal is valid only in the exact field and surrounding text where it was computed.
struct PredictionInput {
    let context: KeyboardContext
    let replacing: String
    let words: [String]
    var started: KeyboardContext?
    var removedCount = 0

    func matches(_ current: KeyboardContext) -> Bool {
        context.matches(current) && current.before.hasSuffix(replacing)
    }

    /// A slow host can report partial deletions before it acknowledges a replacement.
    /// Only the final matches(_:) state authorizes another edit.
    func pending(_ current: KeyboardContext) -> Bool {
        guard let started, current.following == context.following else { return false }
        return context.acceptsUpdate(document: current.document, before: current.before,
                                     started: started.before, removedCount: removedCount)
    }

    func inserting(_ word: String, swipe: Bool) -> String {
        let left = context.before.dropLast(replacing.count)
        let leading = swipe && left.last.map { $0.isLetter || $0.isNumber } == true ? " " : ""
        let trailing = context.following.first.map { $0.isWhitespace || $0.isPunctuation } == true ? "" : " "
        return leading + word + trailing
    }

    func afterInserting(_ insertion: String, choices: [String]) -> PredictionInput {
        let after = KeyboardContext(document: context.document,
                                    before: String(context.before.dropLast(replacing.count)) + insertion,
                                    following: context.following)
        return PredictionInput(context: after, replacing: insertion, words: choices, started: context,
                               removedCount: replacing.count)
    }

    static func prefix(in text: String) -> String? {
        guard let last = text.last, !last.isWhitespace else { return "" }
        guard last.isLetter else { return nil }
        let word = String(text.reversed().prefix(40).prefix(while: { $0.isLetter }).reversed())
        guard word.count < 40 else { return nil }
        if let previous = text.dropLast(word.count).last, !previous.isWhitespace, !"(\"“‘[".contains(previous) { return nil }
        return word
    }
}
