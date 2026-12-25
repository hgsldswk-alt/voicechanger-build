import AVFoundation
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
        XCTAssertEqual(s.commentKey, "challenge.comment.legend"); XCTAssertTrue(s.counts)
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
        XCTAssertEqual(s.score, 0); XCTAssertEqual(s.commentKey, "challenge.comment.silent"); XCTAssertFalse(s.counts)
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

    func testVideoExportKeepsBothClipsAndEndCard() async throws {
        let seed = try XCTUnwrap(Bundle.main.url(forResource: "SeedVideo", withExtension: "mp4"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("a.wav"), rev = dir.appendingPathComponent("rev.mp4"), out = dir.appendingPathComponent("out.mp4")
        try VoiceMatch.write(melody([262, 294, 330, 392]), to: wav)
        try await ChallengeVideo.reverseVideo(seed, to: rev)
        let a = try await AVURLAsset(url: seed).load(.duration).seconds, b = try await AVURLAsset(url: rev).load(.duration).seconds
        XCTAssertEqual(a, b, accuracy: 0.3)
        let shapeA = try await AVURLAsset(url: seed).loadTracks(withMediaType: .video)[0].load(.naturalSize)
        let shapeB = try await AVURLAsset(url: rev).loadTracks(withMediaType: .video)[0].load(.naturalSize)
        XCTAssertEqual(shapeB.width / shapeB.height, shapeA.width / shapeA.height, accuracy: 0.02)
        try await ChallengeVideo.compose(original: seed, originalAudio: wav, attemptReversed: rev, attemptBackAudio: wav,
                                         score: 87, comment: "Great", appName: "Voice Changer", watermark: true, to: out)
        let asset = AVURLAsset(url: out)
        let total = try await asset.load(.duration).seconds
        XCTAssertEqual(total, a + b + 2, accuracy: 0.3)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertFalse(audio.isEmpty)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        for (name, t) in [("first", a / 2), ("second", a + b / 2), ("card", a + b + 1)] {
            let img = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            XCTAssertEqual(img.width, 1080); XCTAssertEqual(img.height, 1920)
            let shot = XCTAttachment(image: UIImage(cgImage: img)); shot.name = "challenge_video_" + name; shot.lifetime = .keepAlways
            add(shot)
            if name == "card" {                        // plain card colour where a clip would otherwise show
                var px = [UInt8](repeating: 0, count: 4)
                let dot = try XCTUnwrap(img.cropping(to: CGRect(x: 540, y: 480, width: 1, height: 1)))
                let ctx = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                XCTAssertEqual(Double(px[0]), 8, accuracy: 30); XCTAssertEqual(Double(px[1]), 112, accuracy: 30); XCTAssertEqual(Double(px[2]), 101, accuracy: 30)
            }
        }
    }
}
