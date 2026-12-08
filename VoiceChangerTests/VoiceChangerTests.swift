import AVFoundation
import XCTest
@testable import VoiceChanger

final class VoiceChangerTests: XCTestCase {
    func testCatalogAndCustomizationBounds() {
        XCTAssertEqual(Effect.allCases.count, 52)
        XCTAssertEqual(Effect.allCases.filter { !$0.premium }, [.chipmunk, .robot, .deep, .alien, .echo, .reverse])
        XCTAssertEqual(Set(Effect.allCases.map(\.id)).count, 52)
        XCTAssertTrue(Effect.allCases.prefix(24).allSatisfy { !$0.preset.isModulated })
        for effect in Effect.allCases {
            XCTAssertTrue(effect.preset.valid, effect.id)
            let first = Settings(effect: effect, semitones: -12, speedPercent: 50)
            let last = Settings(effect: effect, semitones: 12, speedPercent: 200)
            XCTAssertTrue(first.sound.valid, effect.id)
            XCTAssertTrue(last.sound.valid, effect.id)
        }
    }

    func testPresetCodeRoundTripAndWhitelist() throws {
        let settings = Settings(effect: .echo, semitones: 3, speedPercent: 110)
        let token = PresetCode.encode(settings)
        XCTAssertEqual(PresetCode.decode("  " + token + "\n"), settings)
        XCTAssertNil(PresetCode.decode("VC2:" + String(token.dropFirst(4))))
        XCTAssertNil(PresetCode.decode("VC1:%%%"))
        XCTAssertNil(PresetCode.decode(String(repeating: "A", count: 257)))
        XCTAssertTrue(PresetCode.encode(Settings(effect: .echo, semitones: 13, speedPercent: 100)).isEmpty)
        XCTAssertTrue(PresetCode.encode(Settings(effect: .echo, semitones: 0, speedPercent: 201)).isEmpty)
        let bytes = try XCTUnwrap(Data(base64Encoded: String(token.dropFirst(4))))
        let payload = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        for modified in [
            payload.replacingOccurrences(of: "\"pitch\":3", with: "\"pitch\":13"),
            payload.replacingOccurrences(of: "\"speed\":110", with: "\"speed\":49"),
            payload.replacingOccurrences(of: "echo", with: "unknown"),
            payload.replacingOccurrences(of: "\"v\":1", with: "\"v\":2,\"path\":\"source.caf\""),
            payload.replacingOccurrences(of: "\"v\":1", with: "\"v\":true")
        ] {
            XCTAssertNotEqual(modified, payload)
            XCTAssertNil(PresetCode.decode("VC1:" + Data(modified.utf8).base64EncodedString()))
        }
    }

    func testPreviewOnlyChangesAfterPlayableCommitAndPersists() throws {
        var ledger = ProgressLedger()
        let output = record(effect: .phone, usesPreview: true)
        XCTAssertNil(ledger.commit(output, playable: false))
        XCTAssertEqual(ledger.remaining(.phone), 1)
        XCTAssertTrue(ledger.exports.isEmpty)
        XCTAssertNil(ledger.commit(output, playable: true))
        XCTAssertEqual(ledger.remaining(.phone), 0)
        XCTAssertNil(ledger.commit(output, playable: true))
        XCTAssertNil(ledger.commit(record(effect: .phone, usesPreview: true), playable: true))
        XCTAssertEqual(ledger.exports.count, 1)
        XCTAssertEqual(ledger.remaining(.radio), 1)
        let loaded = try JSONDecoder().decode(ProgressLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(loaded.remaining(.phone), 0)
    }

    func testMilestonesAndReviewGate() throws {
        var ledger = ProgressLedger()
        let origin = Date(timeIntervalSince1970: 1_775_000_000)
        let version = "1.0"
        XCTAssertFalse(ledger.requestRating(version: version, now: origin))
        var events: [Int] = []
        for index in 0..<52 {
            let item = record()
            if let award = ledger.commit(item, playable: true) { events.append(award) }
            XCTAssertNil(ledger.commit(item, playable: true))
            if index == 4 { XCTAssertFalse(ledger.requestRating(version: version, now: origin)) }
        }
        XCTAssertEqual(events, [10, 50])
        ledger.recordDay(origin)
        ledger.recordDay(origin)
        ledger.recordDay(origin.addingTimeInterval(86_400))
        XCTAssertFalse(ledger.requestRating(version: version, now: origin))
        ledger.recordDay(origin.addingTimeInterval(172_800))
        XCTAssertTrue(ledger.requestRating(version: version, now: origin))
        XCTAssertFalse(ledger.requestRating(version: version, now: origin.addingTimeInterval(100 * 86_400)))
        XCTAssertFalse(ledger.requestRating(version: "1.1", now: origin.addingTimeInterval(86_400)))
    }

    func testRenderedDurationMatchesSourceAndAccountsForSpeed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.caf")
        try Fixture.audio(source, seconds: 2.5)
        let input = try AVAudioFile(forReading: source)
        for (index, effect) in [Effect.chipmunk, .echo, .speed].enumerated() {
            let rendered = folder.appendingPathComponent("effect-\(index).m4a")
            let result = try AudioDSP.render(source, into: rendered, sound: effect.preset)
            let expected = Double(input.length) / input.processingFormat.sampleRate / Double(effect.preset.rate)
            let actual = try await MediaIO.validate(rendered, expected: expected, video: false)
            XCTAssertEqual(result, expected, accuracy: 1.0 / AudioDSP.sampleRate)
            XCTAssertEqual(actual, expected, accuracy: 0.045)
            let audio = try AVAudioFile(forReading: rendered)
            let chunk = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8192))
            audio.framePosition = 12_000
            try audio.read(into: chunk)
            let samples = try XCTUnwrap(chunk.floatChannelData)
            let peak = (0..<Int(chunk.frameLength)).map { abs(samples[0][$0]) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.01)
        }
    }

    func testReversePreservesSamplesAcrossBlockBoundary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.caf")
        let target = folder.appendingPathComponent("reversed.caf")
        let seconds = 0.42
        let expectedFrames = Int64(seconds * AudioDSP.sampleRate)
        try Fixture.audio(source, seconds: seconds)
        try MediaIO.reverse(source, to: target)
        let forward = try AVAudioFile(forReading: source)
        let backward = try AVAudioFile(forReading: target)
        XCTAssertEqual(forward.length, expectedFrames)
        XCTAssertEqual(backward.length, expectedFrames)
        XCTAssertEqual(forward.processingFormat.channelCount, 1)
        XCTAssertEqual(backward.processingFormat.channelCount, 1)
        XCTAssertEqual(backward.processingFormat.sampleRate, forward.processingFormat.sampleRate)

        let original = try readMonoFrames(forward)
        let reversed = try readMonoFrames(backward)
        XCTAssertEqual(original.count, Int(expectedFrames))
        XCTAssertEqual(reversed.count, Int(expectedFrames))
        guard original.count == Int(expectedFrames), reversed.count == original.count else { return }
        for (index, pair) in zip(original, reversed.reversed()).enumerated() where pair.0 != pair.1 {
            XCTFail("Source frame \(index): expected \(pair.0), got \(pair.1)")
            break
        }
    }

    private func readMonoFrames(_ file: AVAudioFile) throws -> [Float] {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AudioDSP.block))
        let length = file.length
        var frames: [Float] = []
        frames.reserveCapacity(Int(length))
        while file.framePosition < length {
            let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), length - file.framePosition))
            try file.read(into: buffer, frameCount: count)
            let read = try XCTUnwrap(buffer.frameLength > 0 ? Int(buffer.frameLength) : nil,
                                     "No PCM frames read before end of file")
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            frames.append(contentsOf: UnsafeBufferPointer(start: samples, count: read))
        }
        return frames
    }

    private func record(effect: Effect = .chipmunk, usesPreview: Bool = false) -> ExportRecord {
        ExportRecord(id: UUID(), draftID: UUID(), title: "Test", settings: Settings(effect: effect),
                     duration: 1, video: false, cover: false, usedPreview: usesPreview, date: Date())
    }
}
