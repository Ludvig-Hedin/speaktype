import Foundation

/// How a transcript joins the text already in the field: one space between words, none at
/// the start, after an opening bracket, or before punctuation.
enum TextJoin {
    static func insertion(for transcript: String, before context: String?) -> String {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        guard let last = context?.last, !last.isWhitespace,
              !["(", "[", "{", "\"", "“", "/", "@", "#"].contains(last),
              let first = text.first, !",.;:!?)]}”".contains(first) else { return text }
        return " " + text
    }
}
