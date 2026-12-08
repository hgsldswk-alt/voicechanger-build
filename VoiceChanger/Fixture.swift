import AVFoundation
import Foundation

enum Fixture {
    static let duration = 6.0

    static func audio(_ url: URL, seconds: Double = duration) throws {
        try autoreleasepool {
        let format = try MediaIO.pcm(1)
        let output = try AVAudioFile(forWriting: url, settings: format.settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AudioDSP.block),
              let samples = buffer.floatChannelData else { throw MediaFailure.invalid }
        let frames = Int(seconds * format.sampleRate)
        for start in stride(from: 0, to: frames, by: Int(AudioDSP.block)) {
            let count = min(Int(AudioDSP.block), frames - start)
            buffer.frameLength = AVAudioFrameCount(count)
            for offset in 0..<count {
                let t = Double(start + offset) / format.sampleRate
                let base = 160 + 22 * sin(6 * t)
                let phrase = pow(abs(sin(t * 6)), 2.0) * min(1, t * 5, (seconds - t) * 5)
                samples[0][offset] = Float(phrase * (0.47 * sin(2 * .pi * base * t) + 0.23 * sin(4 * .pi * base * t)))
            }
            try output.write(from: buffer)
        }
        if #available(iOS 18.0, *) { output.close() }
        }
    }

    static func video(_ stage: URL) async throws -> MediaInfo {
        guard let picture = Bundle.main.url(forResource: "SeedVideo", withExtension: "mp4") else {
            throw MediaFailure.render
        }
        let audioURL = stage.appendingPathComponent("audio.caf")
        let m4a = stage.appendingPathComponent("sample-audio.m4a")
        try audio(audioURL)
        _ = try AudioDSP.render(audioURL, into: m4a, sound: Sound())
        try await MediaIO.muxShareVideo(picture, audio: m4a, into: stage.appendingPathComponent("picture.mp4"),
                                        duration: duration)
        try FileManager.default.removeItem(at: m4a)
        return try MediaIO.inspect(audioURL)
    }
}

@MainActor
enum ReviewFixture {
    static var enabled: Bool {
        #if DEBUG
        return Launch.seed && ProcessInfo.processInfo.arguments.contains("-review-fixture")
        #else
        return false
        #endif
    }

    static func copySpeech(_ name: String, to destination: URL) throws -> Bool {
        #if DEBUG
        guard enabled else { return false }
        let key = "VC_REVIEW_" + name.uppercased().replacingOccurrences(of: "-", with: "_")
        guard let encoded = ProcessInfo.processInfo.environment[key],
              let data = Data(base64Encoded: encoded) else { throw MediaFailure.invalid }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        _ = try MediaIO.importAudio(temporary, to: destination) { _ in }
        return true
        #else
        return false
        #endif
    }

    #if DEBUG
    static func interviewWords() -> [PrivacyWord]? {
        struct Word: Decodable {
            let text: String
            let start: Double
            let end: Double
            let kind: String?
        }
        let encoded = ProcessInfo.processInfo.environment["VC_REVIEW_WORDS"]
        guard let encoded, let data = Data(base64Encoded: encoded),
              let words = try? JSONDecoder().decode([Word].self, from: data) else { return nil }
        return words.map {
            PrivacyWord(text: $0.text, span: PrivacySpan(start: $0.start, end: $0.end),
                        kind: $0.kind.flatMap(PrivacyKind.init(rawValue:)))
        }
    }
    #endif
}
