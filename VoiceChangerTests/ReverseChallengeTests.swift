import XCTest
@testable import VoiceChanger

final class ReverseChallengeTests: XCTestCase {
    let r = ReverseChallenge.rate

    func melody(_ notes: [Double], dur: Double = 0.3, gain: Float = 0.5) -> [Float] {
        var out: [Float] = []
        for f in notes {
            let n = Int(dur * r)
            for i in 0..<n {
                let env = Float(min(1, Double(i) / (0.03 * r), Double(n - i) / (0.03 * r)))
                let t = Double(i) / r
                out.append(gain * env * Float(sin(2 * .pi * f * t) + 0.3 * sin(4 * .pi * f * t)))
            }
            out += [Float](repeating: 0, count: Int(0.05 * r))
        }
        return out
    }

    func testPitchDetection() {
        let w = Array(melody([220], dur: 0.2)[1000..<(1000 + ReverseChallenge.window)])
        let st = ReverseChallenge.pitch(w)!
        XCTAssertEqual(st, -12, accuracy: 0.5)
    }

    func testPerfectReverseRoundTripScoresHigh() {
        let a = melody([262, 294, 330, 392, 330, 262])
        let b = ReverseChallenge.reversed(a)
        let s = ReverseChallenge.score(original: a, attemptReversedBack: ReverseChallenge.reversed(b))
        XCTAssertGreaterThanOrEqual(s.score, 90, "\(s)")
        XCTAssertEqual(s.commentKey, "challenge.comment.legend")
    }

    func testTransposedAndSlowerStillGood() {
        let a = melody([262, 294, 330, 392, 330, 262])
        let b = melody([392, 440, 494, 587, 494, 392], dur: 0.36, gain: 0.35)
        let s = ReverseChallenge.score(original: a, attemptReversedBack: b)
        XCTAssertGreaterThanOrEqual(s.score, 60, "\(s)")
    }

    func testDifferentMelodyScoresLower() {
        let a = melody([262, 294, 330, 392, 330, 262])
        let good = ReverseChallenge.score(original: a, attemptReversedBack: a).score
        let bad = ReverseChallenge.score(original: a, attemptReversedBack: melody([392, 262, 440, 220, 494, 196], dur: 0.15)).score
        XCTAssertLessThan(bad, good - 20, "good \(good) bad \(bad)")
    }

    func testSilenceScoresZero() {
        let a = melody([262, 330, 392])
        let s = ReverseChallenge.score(original: a, attemptReversedBack: [Float](repeating: 0, count: a.count))
        XCTAssertEqual(s.score, 0); XCTAssertEqual(s.commentKey, "challenge.comment.silent")
    }

    func testQuotaDailyAndClockBack() {
        var q = ChallengeQuota()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<3 { q.consume(now: t) }
        XCTAssertEqual(q.remaining(now: t), 0)
        XCTAssertEqual(q.remaining(now: t.addingTimeInterval(-86_400)), 0)
        XCTAssertEqual(q.remaining(now: t.addingTimeInterval(86_400)), 3)
    }

    func testPartyBoardKeepsBestPerPlayer() {
        var p = PartyBoard()
        p.add("Ana", 40); p.add("Ben", 70); p.add("Ana", 85); p.add("", 10)
        XCTAssertEqual(p.ranked.map(\.name), ["Ana", "Ben", "P3"])
        XCTAssertEqual(p.ranked.first?.score, 85)
    }
}
