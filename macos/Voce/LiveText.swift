import Foundation

// Dictation written while it is spoken: what to erase and what to type so that the field shows the wanted text.
// No keyboard and no Accessibility here, so every rule can be tested.
struct LiveText {
    private(set) var typed = ""     // ours, just before the cursor: the only text that may be erased
    private var left = 0            // words that stay where they are: the ones written here come after them
    private var closed = 0          // of those, the ones the user typed something after: never written a second time
    private var lead = ""           // the space before the next word, when it follows something the user typed

    private static func words(_ text: String) -> [Substring] { text.split(separator: " ") }

    // The part of the whole dictation that belongs here, at the cursor.
    func wanted(_ whole: String) -> String {
        let here = Self.words(whole).dropFirst(left).joined(separator: " ")
        return here.isEmpty ? "" : lead + here + (whole.last == " " ? " " : "")
    }

    func step(to whole: String) -> (erase: Int, type: String) {
        let now = Array(typed), goal = Array(wanted(whole))
        let same = zip(now, goal).prefix { $0 == $1 }.count
        return (now.count - same, String(goal[same...]))
    }

    // Nothing may be erased, because the field changed what was typed: only the words after the ones already there,
    // and the space after a finished sentence.
    func more(of whole: String) -> String {
        let missing = Self.words(wanted(whole)).dropFirst(Self.words(typed).count).joined(separator: " ")
        let end = whole.last == " " && (!missing.isEmpty || !typed.isEmpty && typed.last != " ") ? " " : ""
        return (missing.isEmpty ? "" : (typed.isEmpty ? lead : " ") + missing) + end
    }

    // Are the words already there the right ones? Capitals and punctuation are not worth a message.
    func says(_ whole: String) -> Bool {
        func plain(_ text: String) -> [String] { Self.words(text).map { $0.lowercased().filter { $0.isLetter || $0.isNumber } } }
        return plain(typed) == plain(wanted(whole))
    }

    mutating func wrote(_ text: String) { typed = text }
    var isHere: Bool { !typed.isEmpty || left > closed }        // something of this dictation is in the field

    // The cursor moved inside the field. What is written stays, the next words go to the new spot.
    mutating func move(space: Bool) {
        left += Self.words(typed).count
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
