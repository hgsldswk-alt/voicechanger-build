import AVFoundation
import XCTest
@testable import VoiceChanger

final class Version11Tests: XCTestCase {
    func testLegacySettingsAndRecentVoiceOrder() throws {
        let old = Data(#"{"effect":"robot","semitones":0,"speedPercent":100}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: old), Settings(effect: .robot))
        var library = VoiceLibrary()
        let style = VoiceStyle(id: UUID(), name: "Example", features: features(pitch: 150, speed: 3))
        XCTAssertTrue(library.add(style, usingTrial: true))
        library.use(Settings(style: style))
        for effect in [Effect.robot, .deep, .echo, .robot] { library.use(Settings(effect: effect)) }
        XCTAssertEqual(library.recent.map(\.voiceID), ["robot", "echo", "deep"])
        library.use(Settings(style: style))
        XCTAssertEqual(library.recent.map(\.voiceID), [style.id.uuidString, "robot", "echo"])
        let saved = try JSONDecoder().decode(VoiceLibrary.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(saved.recent, library.recent)
        XCTAssertEqual(saved.styles, [style])
        XCTAssertTrue(saved.trialUsed)
    }

    func testTrialAndLocalConsentRoundTrip() throws {
        let proof = VoiceConsent(date: Date(timeIntervalSince1970: 123), locale: "en-US")
        let style = VoiceStyle(id: UUID(), name: "Example", features: features(pitch: 190, speed: 3), consent: proof)
        let next = VoiceStyle(id: UUID(), name: "Next", features: style.features, consent: proof)
        let encoded = try JSONEncoder().encode(style)
        let decoded = try JSONDecoder().decode(VoiceStyle.self, from: encoded)
        XCTAssertTrue(decoded.valid)
        XCTAssertEqual(decoded, style)
        XCTAssertEqual(decoded.consent, proof)
        XCTAssertFalse(VoiceStyle(id: UUID(), name: "", features: style.features).valid)
        XCTAssertEqual(PresetCode.encode(Settings(style: style)), "")
        var library = VoiceLibrary()
        XCTAssertTrue(library.add(decoded, usingTrial: false))
        XCTAssertFalse(library.trialUsed)
        XCTAssertFalse(library.add(decoded, usingTrial: true))
        XCTAssertFalse(library.trialUsed)
        XCTAssertTrue(library.add(next, usingTrial: true))
        let third = VoiceStyle(id: UUID(), name: "Third", features: style.features)
        XCTAssertFalse(library.add(third, usingTrial: true))
        XCTAssertTrue(library.add(third, usingTrial: false))
    }

    func testConsentMatchingRequiresAffirmativeStatement() {
        let statement = "I agree to let this app create an AI voice effect from my voice on this device."
        XCTAssertTrue(ConsentRecognition.matches(statement.uppercased(), statement: statement, locale: "en-US"))
        XCTAssertFalse(ConsentRecognition.matches("I agree", statement: statement, locale: "en-US"))
        XCTAssertFalse(ConsentRecognition.matches("", statement: statement, locale: "en-US"))
        let negative = statement.replacingOccurrences(of: "I agree", with: "I do not agree")
        XCTAssertFalse(ConsentRecognition.matches(negative, statement: statement, locale: "en-US"))
        XCTAssertTrue(ConsentRecognition.matches("I agree 1000", statement: "I agree 1234", locale: "en-US"))
        XCTAssertFalse(ConsentRecognition.matches("I agree 0000", statement: "I agree 1234", locale: "en-US"))
        XCTAssertTrue(ConsentRecognition.matches("我同意用我的聲音在本機生成 AI 變聲效果。",
                                                 statement: "我同意用我的声音在本机生成 AI 变声效果。", locale: "zh-TW"))
        XCTAssertFalse(ConsentRecognition.matches("我不同意用我的声音在本机生成 AI 变声效果。",
                                                  statement: "我同意用我的声音在本机生成 AI 变声效果。", locale: "zh-CN"))
    }

    func testV4PitchFormantAndSpeedBoundsAndSilence() throws {
        let matcher = try VoiceMatch()
        XCTAssertThrowsError(try matcher.profile(Array(repeating: 0, count: 44_100)))
        let source = features(pitch: 110, speed: 2)
        let target = features(pitch: 220, speed: 7)
        let result = VoiceMatch.parameters(source: source, target: target, tuning: Settings())
        XCTAssertEqual(result.cents, 1200, accuracy: 0.01)
        XCTAssertEqual(result.speed, 1.35, accuracy: 0.0001)
        XCTAssertEqual(result.beta, 0.75, accuracy: 0.0001)
        let lower = VoiceMatch.parameters(source: target, target: source, tuning: Settings())
        XCTAssertEqual(lower.cents, -1200, accuracy: 0.01)
        XCTAssertEqual(lower.speed, 0.75, accuracy: 0.0001)
        XCTAssertEqual(lower.beta, 1.35, accuracy: 0.0001)
        let gains = VoiceMatch.tidy([26, -40, 18, 2, -16, 12, -4, 11])
        XCTAssertTrue(gains.allSatisfy { (-12...6).contains($0) })
        for (a, b) in zip(gains, gains.dropFirst()) { XCTAssertLessThanOrEqual(abs(a - b), 6) }
    }

    func testVoiceMatchAndPortraitVideoProducePlayableMedia() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.caf")
        let audio = folder.appendingPathComponent("match.m4a")
        let video = folder.appendingPathComponent("match.mp4")
        try Fixture.audio(source, seconds: 2.4)
        let measured = try VoiceMatch().profile(VoiceMatch.read(source))
        XCTAssertTrue(measured.valid)
        let style = VoiceStyle(id: UUID(), name: "Example", features: VoiceFeatures(
            pitch: min(500, measured.pitch * 1.28), syllables: measured.syllables,
            bands: measured.bands, envelope: measured.envelope
        ))
        let duration = try AudioDSP.render(source, into: audio, settings: Settings(style: style))
        let decoded = try await MediaIO.validate(audio, expected: duration, video: false)
        XCTAssertEqual(decoded, 2.4, accuracy: 0.19)
        try await AIVoiceExport.markM4A(audio)
        let taggedDuration = try await MediaIO.validate(audio, expected: duration, video: false)
        XCTAssertEqual(taggedDuration, decoded, accuracy: 0.06)
        for format in AIVoiceExport.PCMFormat.allCases {
            let output = folder.appendingPathComponent("match." + format.rawValue)
            try AIVoiceExport.writePCM(audio, to: output, format: format)
            let pcmDuration = try await MediaIO.validate(output, expected: duration, video: false)
            XCTAssertEqual(pcmDuration, taggedDuration, accuracy: 0.06)
            let data = try Data(contentsOf: output)
            let marker = AIVoiceExport.marker
            if format == .wav {
                let list = try XCTUnwrap(data.range(of: Data("LIST".utf8), options: .backwards))
                XCTAssertEqual(data[(list.lowerBound + 8)..<(list.lowerBound + 16)], Data("INFOICMT".utf8))
                XCTAssertEqual(data.suffix(marker.utf8.count + 2), Data((marker + "\0\0").utf8))
            } else {
                XCTAssertEqual(data[52..<56], Data("info".utf8))
                XCTAssertNotNil(data.range(of: Data(("comments\0" + marker + "\0").utf8)))
            }
        }
        let waveform = try MediaIO.inspect(audio).wave
        XCTAssertTrue(waveform.contains { $0 > 0.1 })
        let longCaption = String(repeating: "Caption from typed speech. ", count: 5)
        let captions = SocialVideo.captions(longCaption)
        XCTAssertGreaterThan(captions.count, 1)
        XCTAssertEqual(captions.joined(separator: " "), longCaption.trimmingCharacters(in: .whitespaces))
        let artwork = await SocialVideo.artwork(title: style.name, caption: longCaption, portrait: true)
        try await SocialVideo.write(source: audio, folder: folder, output: video, artwork: artwork, portrait: true) { _ in }
        let asset = AVURLAsset(url: video)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size.width, 1080)
        XCTAssertEqual(size.height, 1920)
        XCTAssertEqual(try Data(contentsOf: video).dropFirst(4).prefix(4), Data("ftyp".utf8))
        let square = folder.appendingPathComponent("wechat.mp4")
        let squareWork = folder.appendingPathComponent("square", isDirectory: true)
        try FileManager.default.createDirectory(at: squareWork, withIntermediateDirectories: true)
        let squareArt = await SocialVideo.artwork(title: style.name, caption: "", portrait: false)
        try await SocialVideo.write(source: audio, folder: squareWork, output: square, artwork: squareArt, portrait: false) { _ in }
        let squareTracks = try await AVURLAsset(url: square).loadTracks(withMediaType: .video)
        let squareTrack = try XCTUnwrap(squareTracks.first)
        let squareSize = try await squareTrack.load(.naturalSize)
        XCTAssertEqual(squareSize, CGSize(width: 720, height: 720))
    }

    private func features(pitch: Float, speed: Float) -> VoiceFeatures {
        let envelope = (0...512).map { bin in
            -Float(abs(bin - 48)) / 20
        }
        return VoiceFeatures(pitch: pitch, syllables: speed,
                             bands: Array(repeating: -16, count: 8), envelope: envelope)
    }
}
