import Foundation

/// How a transcript joins the text already in the field: one space between words, none at
/// the start, inside an opening bracket or quote, or before punctuation.
enum TextJoin {
    static func insertion(for transcript: String, before context: String?) -> String {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let context, let last = context.last, !last.isWhitespace,
              let first = text.first, !",.;:!?)]}”’".contains(first) else { return text }
        if "([{“‘/@#".contains(last) { return text }
        // " and ” open and close alike: an odd count means the last one opened a quote.
        if last == "”", context.contains("“") {
            // English curly quotes: ” after a “ closes the quote.
            return " " + text
        }
        if last == "\"" || last == "”" {
            let quotes = context.filter { $0 == last }.count
            if quotes % 2 == 1 { return text }
        }
        return " " + text
    }
}
