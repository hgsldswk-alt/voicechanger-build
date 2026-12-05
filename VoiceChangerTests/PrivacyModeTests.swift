import AVFoundation
import XCTest
@testable import VoiceChanger

final class PrivacyModeTests: XCTestCase {
    func testSpeechOffsetsAndUTF16RangesAlignToAudio() throws {
        let text = "🎙 Call +1 (415) 555-0136 or alex@example.org."
        let parts = ["Call", "+1 (415) 555-0136", "or", "alex@example.org"]
        let starts = [0.1, 0.6, 1.9, 2.2]
        let segments = zip(parts, starts).map { word, time in
            PrivacyTranscript.Segment(text: word, characters: (text as NSString).range(of: word),
                                      timestamp: time, duration: 0.4)
        }
        let words = PrivacyTranscript.words(segments, text: text, locale: Locale(identifier: "en-US"),
                                            offset: 45, duration: 47.5)
        XCTAssertEqual(words.map(\.text), parts)
        XCTAssertEqual(words[1].kind, .phone)
        XCTAssertEqual(words[3].kind, .email)
        XCTAssertEqual(words[1].span.start, 45.6, accuracy: 0.0001)
        XCTAssertEqual(words[3].span.end, 47.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(words[1].span.frames(sampleRate: 100, length: 4_750)), 4_560..<4_600)
    }

    func testAdjacentWordsMergeAndNonadjacentWordsStaySeparate() {
        let spans = [PrivacySpan(start: 2, end: 2.4), PrivacySpan(start: 0.4, end: 0.8),
                     PrivacySpan(start: 0.86, end: 1), PrivacySpan(start: -1, end: 0.43)]
        XCTAssertEqual(PrivacySpan.merged(spans, duration: 2.2), [
            PrivacySpan(start: 0, end: 1), PrivacySpan(start: 2, end: 2.2)
        ])
    }

    func testMarkedFramesAreReplacedWithBeepAcrossBufferBoundary() throws {
        try withFixture { url, folder in
            let output = folder.appendingPathComponent("beep.wav")
            let input = try AVAudioFile(forReading: url)
            let span = PrivacySpan(start: 0.1, end: 0.36)
            try PrivacyAudio.replace(input, to: output, spans: [span], mode: .beep, pcmWAV: true)
            let before = try samples(url)
            let after = try samples(output)
            let cut = try XCTUnwrap(span.frames(sampleRate: AudioDSP.sampleRate, length: input.length))
            let start = Int(cut.lowerBound)
            let end = Int(cut.upperBound)
            XCTAssertEqual(after.count, before.count)
            XCTAssertEqual(after[start - 1], before[start - 1], accuracy: 0.0001)
            XCTAssertEqual(after[end], before[end], accuracy: 0.0001)
            for offset in [38, 277, 4_032, 7_788] {
                let envelope = min(1.0, Double(offset) / (0.006 * AudioDSP.sampleRate))
                let tone = Float(0.25 * envelope * sin(2 * .pi * 880 * Double(offset) / AudioDSP.sampleRate))
                XCTAssertEqual(after[start + offset], tone, accuracy: 0.0001)
            }
        }
    }

    func testProtectedSilentExportKeepsLengthAndZerosMarkedFrames() throws {
        try withFixture { url, folder in
            let output = folder.appendingPathComponent("muted.wav")
            let span = PrivacySpan(start: 0.48, end: 0.57)
            let info = try PrivacyAudio.render(url, to: output, intervals: [span], replacement: .silence)
            let before = try samples(url)
            let after = try samples(output)
            let rate = AudioDSP.sampleRate
            let cut = try XCTUnwrap(PrivacySpan(start: span.start - PrivacyAudio.safetyPadding,
                                                end: span.end + PrivacyAudio.safetyPadding)
                .frames(sampleRate: rate, length: Int64(before.count)))
            XCTAssertEqual(try AVAudioFile(forReading: output).fileFormat.sampleRate, rate)
            XCTAssertEqual(after.count, before.count)
            XCTAssertEqual(info.duration, 1, accuracy: 1 / rate)
            XCTAssertTrue(after[Int(cut.lowerBound)..<Int(cut.upperBound)].allSatisfy { $0 == 0 })
            let unaffected = 9_000..<12_000
            XCTAssertTrue(after[unaffected].contains { abs($0) > 0.001 })
            XCTAssertGreaterThan(zip(before[unaffected], after[unaffected]).map { abs($0 - $1) }.max() ?? 0, 0.05)
        }
    }

    func testFailedRecognitionAllowsManualMarkAndRemoval() throws {
        var review = PrivacyReview(duration: 6, recognized: nil)
        XCTAssertTrue(review.recognitionFailed)
        XCTAssertTrue(review.words.isEmpty)
        review.mark(PrivacySpan(start: 1.2, end: 2.6))
        XCTAssertEqual(review.intervals, [PrivacySpan(start: 1.2, end: 2.6)])
        review.remove(try XCTUnwrap(review.manual.first).id)
        XCTAssertTrue(review.intervals.isEmpty)
    }

    func testMarkSuggestionsAreEditableAndTrialSurvivesDecoding() throws {
        let word = PrivacyWord(text: "Alex Morgan", span: PrivacySpan(start: 1, end: 2), kind: .name)
        var review = PrivacyReview(duration: 5, recognized: [word])
        XCTAssertEqual(review.intervals, [word.span])
        review.toggle(word)
        XCTAssertTrue(review.intervals.isEmpty)
        review.toggle(word)
        XCTAssertEqual(review.intervals, [word.span])

        var ledger = try JSONDecoder().decode(ProgressLedger.self, from: Data(
            #"{"exports":[],"milestones":[],"days":[],"ratedVersions":[]}"#.utf8
        ))
        let first = UUID(), second = UUID()
        XCTAssertTrue(ledger.canProtect(first, hasPro: false))
        XCTAssertTrue(ledger.commitPrivateClip(first, hasPro: false))
        ledger = try JSONDecoder().decode(ProgressLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertTrue(ledger.canProtect(first, hasPro: false))
        XCTAssertFalse(ledger.commitPrivateClip(second, hasPro: false))
        XCTAssertTrue(ledger.commitPrivateClip(second, hasPro: true))
        XCTAssertFalse(ledger.canProtect(second, hasPro: false))
    }

    private func withFixture(_ test: (URL, URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("fixture.caf")
        try Fixture.audio(source, seconds: 1)
        try test(source, folder)
    }

    private func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
        var out: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(4096, file.length - file.framePosition)))
            if buffer.frameLength == 0 { break }
            let data = try XCTUnwrap(buffer.floatChannelData)
            out += UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        }
        return out
    }
}
