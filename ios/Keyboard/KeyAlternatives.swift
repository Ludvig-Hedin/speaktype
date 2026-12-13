import Foundation

/// A hold starts on the base character, with the most common accents closest to it.
enum KeyAlternatives {
    private static let alternatives: [String: String] = [
        "a": "åäáàâãæā", "c": "çćč", "d": "ðđď", "e": "éèêëēęě",
        "g": "ğģ", "h": "ħ", "i": "íîïìīį", "k": "ķ", "l": "łľļ",
        "n": "ñńňņ", "o": "öóòôøõœō", "r": "řŕ", "s": "šśßş",
        "t": "þťț", "u": "üúùûūů", "w": "ŵ", "y": "ýÿŷ", "z": "žźż",
        "å": "äáàâãæā", "ä": "æåáàâãā", "ö": "øœóòôõō",
        "0": "°", "1": "¹½⅓¼", "2": "²⅔", "3": "³¾", "4": "⁴",
        "-": "–—•", ".": "…", "?": "¿", "!": "¡", "/": "\\",
        "'": "’‘‛", "\"": "“”„«»", "$": "€£¥₩₹", "%": "‰", "=": "≠≈",
    ]

    static func supportsHold(_ key: String) -> Bool { alternatives[key] != nil }

    static func choices(for key: String, uppercase: Bool) -> [String] {
        let options = [key] + (alternatives[key] ?? "").map(String.init)
        return uppercase ? options.map { $0 == "ß" ? "ẞ" : $0.uppercased() } : options
    }

    /// Keep a full row inside the keyboard even on narrow devices and edge keys.
    struct Row {
        let labels: [String]
        let origin: CGFloat
        let width: CGFloat
        let base: Int

        init(choices: [String], center: CGFloat, available: CGFloat, pitch: CGFloat) {
            let count = choices.count
            let span = max(1, available - 12)
            width = min(max(pitch, 35), span / CGFloat(count))
            let left = min(count - 1, max(0, Int((center - 6) / width)))
            let right = min(count - 1, max(0, Int((available - 6 - center) / width)))
            let forward = center < available / 2
            base = forward ? min(left, count - 1 - right) : max(count - 1 - right, left)
            let first = base
            let order = (0..<count).sorted { a, b in
                let da = abs(a - first), db = abs(b - first)
                return da == db ? (forward ? a > b : a < b) : da < db
            }
            var arranged = choices
            for (index, slot) in order.enumerated() { arranged[slot] = choices[index] }
            labels = arranged
            origin = max(6, min(center - (CGFloat(base) + 0.5) * width, available - 6 - width * CGFloat(count)))
        }

        func selection(at x: CGFloat, from start: CGFloat? = nil) -> Int {
            // An edge key can sit off-centre below its popup. Holding still must
            // keep the original glyph until a horizontal slide begins.
            if let start, abs(x - start) < 8 { return base }
            return max(0, min(labels.count - 1, Int(floor((x - origin) / width))))
        }
    }
}
