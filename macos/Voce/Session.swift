import Foundation

/// What Claude is doing in the session that has the voice, as the voice server tells it. A server from before says
/// nothing about it, and the app shows what it always did.
struct Session: Equatable {
    struct Other: Equatable { let pid: Int; let name: String }
    var name = ""
    var working = false
    var silent = false            // the session is still and nobody listens there: a phrase would wait in the queue
    var follows = false
    var phrase = ""               // what it is working on, when that was said and not typed
    var seconds = 0
    var others: [Other] = []      // sessions the voice can move to at once

    init(_ reply: [String: Any]? = nil) {
        guard let reply, let state = reply["stato"] as? String else { return }
        name = reply["sessione"] as? String ?? ""
        working = state == "lavora"
        silent = state == "muta"
        follows = reply["segue"] as? Bool == true
        phrase = reply["frase"] as? String ?? ""
        seconds = reply["da"] as? Int ?? 0
        others = (reply["sessioni"] as? [[String: Any]] ?? []).compactMap {
            guard let pid = $0["pid"] as? Int else { return nil }
            return Other(pid: pid, name: $0["nome"] as? String ?? "")
        }
    }

    /// For the capsule, with the microphone open and nobody talking. Nil: the ordinary caption.
    var caption: String? {
        working ? "Claude lavora" : silent ? "Claude non ascolta" : follows ? "Ti seguo" : nil
    }
    /// One line of the menu: what it is doing, on what, for how long.
    var detail: String {
        if working {
            return "Lavora" + (seconds >= 5 ? " da " + Self.time(seconds) : "")
                + (phrase.isEmpty ? "" : ": «" + Self.short(phrase, 46) + "»")
        }
        if silent { return "Ferma: scrivi «voce» in quella finestra per riprendere" }
        return follows ? "Ti segue passo passo: di’ «basta» per finire" : "Aspetta che parli"
    }

    static func time(_ seconds: Int) -> String { seconds < 90 ? "\(seconds) s" : "\((seconds + 30) / 60) min" }
    static func short(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? line.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}
