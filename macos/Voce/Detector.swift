import Foundation

// 16 kHz, 20 ms frames. Keep the attack and vary the silence window for short commands and dictation.
struct Detector {
    enum Event {
        case begin(interrupting: Bool)
        case partial([Float])
        case pause([Float])     // a partial sent as a pause begins: a whole short command may already be there
        case end([Float])
    }
    private var head = [Float]()
    private var audio = [Float]()
    private var voiced = 0
    private var silence = 0
    private var noise: Float = 0.001
    private var next = 0
    private var sentPause = false
    var dictating = false
    var speaking: Bool { !audio.isEmpty }
    var level = 0.0

    // Forget the phrase in progress and keep what was learned about the room.
    mutating func reset() {
        head.removeAll(keepingCapacity: true)
        audio = []
        voiced = 0
        silence = 0
        sentPause = false
        dictating = false
        level = 0
    }

    // A tenth of a second of sound in all: a key held in silence is not a phrase to transcribe.
    static func voiced(_ samples: [Float]) -> Bool {
        stride(from: 0, to: samples.count - 319, by: 320).lazy.filter { start in
            let sum = samples[start..<start + 320].reduce(Float.zero) { $0 + $1 * $1 }
            return sqrt(sum / 320) > 0.0045
        }.prefix(5).count == 5
    }

    mutating func push(_ frame: [Float], output: Bool, floor: Float = 0) -> [Event] {
        let rms = sqrt(frame.reduce(Float.zero) { $0 + $1*$1 } / Float(frame.count))
        level = min(1, Double(rms) * 10)
        let threshold = max(output ? 0.018 : 0.0045, noise * (speaking ? 1.9 : 3.4), floor)
        if !speaking {
            head.append(contentsOf: frame)
            if head.count > 6400 { head.removeFirst(head.count - 6400) }
            if rms > threshold { voiced += 1 }
            else {
                voiced = max(0, voiced - 2)
                if !output { noise = min(0.012, noise * 0.97 + rms * 0.03) }
            }
            guard voiced >= (output ? 8 : 5) else { return [] }
            audio = head
            head.removeAll(keepingCapacity: true)
            next = 12288
            return [.begin(interrupting: output)]
        }
        audio.append(contentsOf: frame)
        if rms >= threshold { silence = 0; sentPause = false }
        else { silence += 1 }
        let wait = dictating ? 55 : (audio.count < 43000 ? 17 : 23)
        if silence >= wait || audio.count >= 16000 * 120 {
            let full = audio
            audio = []
            voiced = 0
            silence = 0
            sentPause = false
            dictating = false
            return [.end(full)]
        }
        if audio.count < (dictating ? 320000 : 48000) && !sentPause &&
            (audio.count >= next || (audio.count >= 10240 && silence >= 3)) {
            next = audio.count + 6400
            sentPause = silence >= 3
            return [sentPause ? .pause(audio) : .partial(audio)]
        }
        return []
    }
}

extension Detector {
    static func echo(_ text:String, _ reply:String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        if let first = words.first, ["no","non","ferma","fermati","aspetta","annulla","stop","basta","lascia"].contains(first) { return false }
        let prior = Set(reply.lowercased().split { !$0.isLetter && !$0.isNumber })
        let significant = words.filter { $0.count > 2 }
        return !significant.isEmpty && Double(significant.filter(prior.contains).count) / Double(significant.count) >= 0.6
    }
}
