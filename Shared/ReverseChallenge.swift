import Accelerate
import Foundation

enum ReverseChallenge {
    static let rate = VoiceMatch.sampleRate
    static let hop = 256
    static let window = 1024
    static let freeDaily = 3

    static func reversed(_ s: [Float]) -> [Float] { Array(s.reversed()) }

    struct Frame: Equatable { var semitone: Float?; var level: Float }

    struct Result: Equatable {
        var score: Int
        var pitch: Int
        var rhythm: Int
        var commentKey: String
        var counts: Bool { commentKey != "challenge.comment.silent" }
    }


    static func frames(_ s: [Float]) -> [Frame] {
        guard s.count >= window else { return [] }
        var out: [Frame] = []
        var i = 0
        while i + window <= s.count {
            let w = Array(s[i..<(i + window)])
            var rms: Float = 0
            vDSP_rmsqv(w, 1, &rms, vDSP_Length(window))
            let db = 20 * log10(max(rms, 1e-5))
            let level = min(1, max(0, (db + 50) / 50))
            out.append(Frame(semitone: level > 0.25 ? pitch(w) : nil, level: level))
            i += hop
        }
        let voiced = out.compactMap(\.semitone).sorted()
        if !voiced.isEmpty {
            let med = voiced[voiced.count / 2]
            for k in out.indices { out[k].semitone = out[k].semitone.map { $0 - med } }
        }
        return out
    }

    static func pitch(_ w: [Float]) -> Float? {
        let minLag = Int(rate / 1000), maxLag = min(Int(rate / 70), w.count / 2)
        guard maxLag > minLag + 2 else { return nil }
        var d = [Float](repeating: 0, count: maxLag + 1)
        let n = w.count - maxLag
        for lag in 1...maxLag {
            var sum: Float = 0
            for j in 0..<n { let x = w[j] - w[j + lag]; sum += x * x }
            d[lag] = sum
        }
        var running: Float = 0
        var cmnd = [Float](repeating: 1, count: maxLag + 1)
        for lag in 1...maxLag {
            running += d[lag]
            cmnd[lag] = running > 0 ? d[lag] * Float(lag) / running : 1
        }
        var best: Int?
        var lag = minLag
        while lag < maxLag {
            if cmnd[lag] < 0.15 {
                while lag + 1 < maxLag && cmnd[lag + 1] < cmnd[lag] { lag += 1 }
                best = lag; break
            }
            lag += 1
        }
        guard let b = best else { return nil }
        let f = Float(rate) / Float(b)
        return 12 * log2(f / 440)
    }


    static func score(original a: [Float], attemptReversedBack b: [Float]) -> Result {
        let fa = frames(a), fb = frames(b)
        guard fa.count >= 8, fb.count >= 8,
              fb.filter({ $0.level > 0.25 }).count >= 4 else {
            return Result(score: 0, pitch: 0, rhythm: 0, commentKey: "challenge.comment.silent")
        }
        let n = fa.count, m = fb.count
        let band = max(abs(n - m) + 4, Int(Double(max(n, m)) * 0.35))
        let inf = Float.greatestFiniteMagnitude / 4
        var prev = [Float](repeating: inf, count: m + 1), cur = prev
        prev[0] = 0
        var pitchCost: Float = 0, pitchPairs: Float = 0, levelCost: Float = 0
        for i in 1...n {
            cur = [Float](repeating: inf, count: m + 1)
            let lo = max(1, i * m / n - band), hi = min(m, i * m / n + band)
            if lo > hi { prev = cur; continue }
            for j in lo...hi {
                let c = cost(fa[i - 1], fb[j - 1])
                cur[j] = c + min(prev[j], cur[j - 1], prev[j - 1])
            }
            prev = cur
        }
        let total = prev[m] / Float(n + m)
        for i in 0..<n {
            let x = fa[i], y = fb[min(m - 1, i * m / n)]
            levelCost += abs(x.level - y.level)
            if let p = x.semitone, let q = y.semitone { pitchCost += min(abs(p - q), 6); pitchPairs += 1 }
        }
        let pitchScore = pitchPairs < 3 ? 0 : clamp(100 - Double(pitchCost / pitchPairs) * 16)
        let lenPenalty = Double(abs(n - m)) / Double(max(n, m)) * 60
        let rhythmScore = clamp(100 - Double(levelCost / Float(n)) * 180 - lenPenalty)
        let dtwScore = clamp(100 * exp(-Double(total) / 1.6))
        let s = Int((0.45 * dtwScore + 0.4 * pitchScore + 0.15 * rhythmScore).rounded())
        return Result(score: s, pitch: Int(pitchScore.rounded()), rhythm: Int(rhythmScore.rounded()), commentKey: comment(s))
    }

    static func cost(_ x: Frame, _ y: Frame) -> Float {
        var c = abs(x.level - y.level) * 2
        switch (x.semitone, y.semitone) {
        case let (p?, q?): c += min(abs(p - q), 6) / 2
        case (nil, nil): break
        default: c += 1
        }
        return c
    }

    static func clamp(_ v: Double) -> Double { min(100, max(0, v)) }

    static func comment(_ s: Int) -> String {
        switch s {
        case 90...: return "challenge.comment.legend"
        case 75..<90: return "challenge.comment.great"
        case 55..<75: return "challenge.comment.good"
        case 30..<55: return "challenge.comment.funny"
        default: return "challenge.comment.chaos"
        }
    }
}

struct ChallengeQuota: Codable, Equatable {
    var day = ""
    var used = 0
    var maxSeen = Date.distantPast

    mutating func remaining(now: Date = Date(), cal: Calendar = .current) -> Int {
        roll(now, cal)
        return max(0, ReverseChallenge.freeDaily - used)
    }
    mutating func consume(now: Date = Date(), cal: Calendar = .current) { roll(now, cal); used += 1 }

    private mutating func roll(_ now: Date, _ cal: Calendar) {
        guard now >= maxSeen else { return }
        maxSeen = now
        let c = cal.dateComponents([.year, .month, .day], from: now)
        let k = String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        if k != day { day = k; used = 0 }
    }
}

struct PartyBoard: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable { var id = UUID(); var name: String; var score: Int }
    private(set) var entries: [Entry] = []

    mutating func add(_ name: String, _ score: Int) {
        let n = name.trimmingCharacters(in: .whitespaces)
        let key = n.isEmpty ? "P\(entries.count + 1)" : String(n.prefix(16))
        if let i = entries.firstIndex(where: { $0.name == key }) { entries[i].score = max(entries[i].score, score) }
        else { entries.append(Entry(name: key, score: score)) }
    }
    var ranked: [Entry] { entries.sorted { $0.score == $1.score ? $0.name < $1.name : $0.score > $1.score } }
    mutating func reset() { entries = [] }
}
