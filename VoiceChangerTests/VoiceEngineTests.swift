import AVFoundation
import XCTest
@testable import VoiceChanger

final class VoiceEngineTests: XCTestCase {
    func testBundledModelsAndTenSecondConversion() throws {
        let source = try clip("zh-male", frames: VoiceEngine.windowFrames)
        let reference = try clip("en-female")
        let engine = VoiceEngine.shared
        let embedding = try engine.enroll(reference)
        XCTAssertEqual(embedding.values.count, 256)
        XCTAssertEqual(embedding.spectrum.count, 513)
        XCTAssertTrue(embedding.valid)

        let output = try engine.convert(source, toward: embedding)
        XCTAssertLessThanOrEqual(abs(output.count - source.count), 1)
        XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) < 1 })
        let before = try XCTUnwrap(LoudnessMeter.mono(source, rate: VoiceEngine.sampleRate))
        let after = try XCTUnwrap(LoudnessMeter.mono(output, rate: VoiceEngine.sampleRate))
        XCTAssertEqual(before, after, accuracy: 1)

        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("input.caf")
        let result = folder.appendingPathComponent("converted.m4a")
        try VoiceMatch.write(source, to: input)
        let style = VoiceStyle(id: UUID(), name: "Reference", features: try VoiceMatch().profile(reference),
                               embedding: embedding)
        let duration = try AudioDSP.render(input, into: result, settings: Settings(style: style))
        XCTAssertEqual(duration, 10, accuracy: 1 / AudioDSP.sampleRate)
        let file = try AVAudioFile(forReading: result)
        XCTAssertLessThanOrEqual(abs(file.length - 441_000), 1)
        let decoded = try VoiceMatch.read(result)
        XCTAssertTrue(decoded.allSatisfy { $0.isFinite && abs($0) < 1 })
        let encoded = try XCTUnwrap(AudioDSP.measureLoudness(AVAudioFile(forReading: result)))
        XCTAssertEqual(before, encoded, accuracy: 1)
    }

    func testMultipleWindowsKeepSampleCount() throws {
        let source = try clip("zh-female", frames: 2 * VoiceEngine.windowFrames + 213)
        let embedding = try VoiceEngine.shared.enroll(clip("en-female"))
        let output = try VoiceEngine.shared.convert(source, toward: embedding)
        XCTAssertEqual(output.count, source.count)
        XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) < 1 })
    }

    func testThirtySecondReferenceAveragesSegments() throws {
        let short = try clip("en-female", frames: VoiceEngine.windowFrames)
        let long = short + (try clip("zh-male", frames: 2 * VoiceEngine.windowFrames))
        let one = try VoiceEngine.shared.enroll(short)
        let three = try VoiceEngine.shared.enroll(long)
        XCTAssertTrue(three.valid)
        XCTAssertNotEqual(one.values, three.values)
        let tail = try clip("en-female", frames: VoiceEngine.windowFrames + 22_050)
        XCTAssertEqual(try VoiceEngine.shared.enroll(tail).values, one.values)
    }

    func testLegacyStyleAndPersistedEmbedding() throws {
        let legacy = VoiceStyle(id: UUID(), name: "Legacy", features: try VoiceMatch().profile(clip("en-female")))
        let old = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(VoiceStyle.self, from: old)
        XCTAssertNil(decoded.embedding)
        XCTAssertNil(decoded.consent)
        XCTAssertTrue(decoded.valid)

        var library = VoiceLibrary()
        XCTAssertTrue(library.add(decoded, usingTrial: true))
        library.use(Settings(style: legacy))
        var migrated = decoded
        migrated.embedding = fixtureEmbedding
        XCTAssertTrue(library.storeEmbedding(from: migrated))
        XCTAssertFalse(library.storeEmbedding(from: migrated))
        XCTAssertTrue(library.trialUsed)
        XCTAssertEqual(library.recent.first?.style, migrated)
        let persisted = try JSONEncoder().encode(migrated)
        let saved = try JSONDecoder().decode(VoiceStyle.self, from: persisted)
        XCTAssertTrue(saved.valid)
        XCTAssertEqual(saved.embedding, fixtureEmbedding)
        migrated.embedding = VoiceEmbedding(values: [0.2], spectrum: fixtureEmbedding.spectrum)
        XCTAssertFalse(migrated.valid)
    }

    func testMissingModelsUseExistingDSP() throws {
        let engine = VoiceEngine(reference: nil, converter: nil)
        let source = try clip("zh-male")
        let reference = try clip("en-female")
        let features = try VoiceMatch().profile(reference)
        let style = VoiceStyle(id: UUID(), name: "Reference", features: features, embedding: fixtureEmbedding)
        let settings = Settings(style: style)
        let matched = try engine.convertOrFallback({ source }, toward: style.embedding) {
            try VoiceMatch().transform(source, toward: features, tuning: settings)
        }
        XCTAssertFalse(matched.usedEngine)
        XCTAssertFalse(matched.samples.isEmpty)
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("input.caf")
        let result = folder.appendingPathComponent("fallback.m4a")
        try VoiceMatch.write(source, to: input)
        _ = try AudioDSP.render(input, into: result, settings: settings, voiceEngine: engine)
        XCTAssertGreaterThan(try AVAudioFile(forReading: result).length, 0)
    }

    @MainActor
    func testOptionalModelUnavailableKeepsBundledNeuralConversion() throws {
        let download = StudioVoiceDownload(manifest: nil, cache: nil)
        XCTAssertEqual(download.state, .unavailable)
        let source = try clip("zh-male")
        let embedding = try VoiceEngine.shared.enroll(clip("en-female"))
        let result = try VoiceEngine.shared.convertOrFallback({ source }, toward: embedding) {
            XCTFail("The bundled model should be available without the optional download")
            return []
        }
        XCTAssertTrue(result.usedEngine)
        XCTAssertEqual(result.samples.count, source.count)
    }

    private var fixtureEmbedding: VoiceEmbedding {
        VoiceEmbedding(values: Array(repeating: 0.25, count: 256), spectrum: Array(repeating: 0.001, count: 513))
    }

    private func clip(_ name: String, frames: Int? = nil) throws -> [Float] {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "wav", subdirectory: "Samples"))
        let samples = try VoiceEngine.read(url)
        guard let frames else { return samples }
        var output: [Float] = []
        while output.count < frames { output += samples.prefix(frames - output.count) }
        return output
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
