import Foundation

// Dictation written while it is spoken: what to erase and what to type so that the field shows the wanted text.
// No keyboard and no Accessibility here, so every rule can be tested.
struct LiveText {
    private(set) var typed = ""     // ours, just before the cursor: the only text that may be erased
    private var left = Aside()      // words that stay where they are: the ones written here come after them
    private var closed = Aside()    // of those, the ones the user typed something after: never written a second time
    private var lead = ""           // the space before the next word, when it follows something the user typed

    private static func words(_ text: String) -> [Substring] { text.split(separator: " ") }

    // The part of the whole dictation that belongs here, at the cursor.
    func wanted(_ whole: String) -> String {
        let words = Self.words(whole), here = words.dropFirst(left.count(in: words)).joined(separator: " ")
        return here.isEmpty ? "" : lead + here + (whole.last == " " ? " " : "")
    }

    // Words said and written somewhere: how many, and what their last letters are.
    struct Aside {
        private(set) var words = 0
        private var letters = [Character]()
        init(_ words: [Substring] = []) { add(words) }
        private static func last(_ words: some Collection<Substring>) -> [Character] {
            Array(words.suffix(30).joined().lowercased().filter { $0.isLetter || $0.isNumber }.suffix(30))
        }
        mutating func add(_ more: [Substring]) {
            words += more.count
            letters = Array((letters + Self.last(more)).suffix(30))
        }
        // How many they are in a later reading: as many, unless the ears have joined two of them since, or parted one. Then
        // as many as spell the same.
        func count(in reading: [Substring]) -> Int {
            guard words > 0, words <= reading.count + 3 else { return words }
            func far(_ count: Int) -> Int { Self.distance(letters, Self.last(reading.prefix(count))) }
            var best = words, least = words <= reading.count ? far(words) : Int.max
            for by in [-1, 1, -2, 2, -3, 3] where (0...reading.count).contains(words + by) {
                let cost = far(words + by)
                if cost * 5 <= letters.count, cost + abs(by) < least { (best, least) = (words + by, cost + abs(by)) }
            }
            return best
        }
        private static func distance(_ a: [Character], _ b: [Character]) -> Int {
            var row = Array(0...b.count)
            for (i, one) in a.enumerated() {
                var corner = row[0]
                row[0] = i + 1
                for (j, other) in b.enumerated() {
                    (corner, row[j + 1]) = (row[j + 1], min(row[j] + 1, row[j + 1] + 1, corner + (one == other ? 0 : 1)))
                }
            }
            return row[b.count]
        }
    }

    func step(to whole: String) -> (erase: Int, type: String) {
        let now = Array(typed), goal = Array(wanted(whole))
        let same = zip(now, goal).prefix { $0 == $1 }.count
        return (now.count - same, String(goal[same...]))
    }

    // Nothing may be erased, because the field changed what was typed: only the words after the ones already there,
    // and the space after a finished sentence.
    func more(of whole: String) -> String {
        let here = Self.words(wanted(whole)), missing = here.dropFirst(Aside(Self.words(typed)).count(in: here)).joined(separator: " ")
        let end = whole.last == " " && (!missing.isEmpty || !typed.isEmpty && typed.last != " ") ? " " : ""
        return (missing.isEmpty ? "" : (typed.isEmpty ? lead : " ") + missing) + end
    }

    // Are the words already there the right ones? Capitals and punctuation are not worth a message.
    func says(_ whole: String) -> Bool {
        func plain(_ text: String) -> [String] { Self.words(text).map { $0.lowercased().filter { $0.isLetter || $0.isNumber } } }
        return plain(typed) == plain(wanted(whole))
    }

    mutating func wrote(_ text: String) { typed = text }
    var isHere: Bool { !typed.isEmpty || left.words > closed.words }        // something of this dictation is in the field

    // The cursor moved inside the field. What is written stays, the next words go to the new spot.
    mutating func move(space: Bool) {
        left.add(Self.words(typed))
        typed = ""
        lead = space ? " " : ""
    }

    // The user typed something after the words: a prompt was sent, a box filled in. That part is done.
    mutating func close() {
        move(space: false)
        closed = left
    }

    // Another field. It gets everything that is not done, also what could not be taken out of the first one.
    mutating func restart() {
        left = closed
        typed = ""
        lead = ""
    }

    // Does a word typed after this character need a space first?
    static func needsSpace(after character: Character) -> Bool {
        !character.isWhitespace && !"([{«“‘".contains(character)
    }

    // Letters sent outside a text field are shortcuts: in a mail client they archive and delete.
    static func editable(role: String, subrole: String, writable: Bool, ancestor: Bool) -> Bool {
        guard subrole != "AXSecureTextField" else { return false }
        return ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) || writable || ancestor
    }

    // A field may turn straight quotes into curly ones, or a space into a non-breaking one: still our text.
    static func same(_ field: String, _ ours: String) -> Bool {
        func plain(_ text: String) -> String {
            String(text.map { c -> Character in
                switch c {
                case "’", "‘": return "'"
                case "“", "”", "«", "»": return "\""
                case "\u{a0}": return " "
                default: return c
                }
            })
        }
        return plain(field) == plain(ours)
    }

    // One keyboard event carries at most 20 UTF-16 units: the system cuts the rest.
    static func chunks(_ text: String) -> [[UInt16]] {
        var parts = [[UInt16]](), part = [UInt16]()
        for character in text {
            let units = Array(String(character).utf16)
            if !part.isEmpty && part.count + units.count > 20 { parts.append(part); part = [] }
            part += units
        }
        return part.isEmpty ? parts : parts + [part]
    }
}
