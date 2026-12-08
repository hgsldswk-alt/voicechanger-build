import AVFoundation
import XCTest
@testable import VoiceChanger

struct SpeechSample {
    let id: String
    let language: String
    let voice: String

    static let all = [
        SpeechSample(id: "zh-male", language: "zh-CN", voice: "Windows TTS / Kangkang"),
        SpeechSample(id: "zh-female", language: "zh-CN", voice: "Windows TTS / female"),
        SpeechSample(id: "zh-child", language: "zh-CN", voice: "Windows TTS / high pitch"),
        SpeechSample(id: "zh-male-low", language: "en", voice: "Windows TTS / low male"),
        SpeechSample(id: "en-female", language: "en", voice: "Windows TTS / female")
    ]

    static let noiseRelativeDB = -20.0
    var fileName: String { "\(id).wav" }

    func prepare(from bundle: Bundle, in folder: URL) throws -> URL {
        let resource = try XCTUnwrap(bundle.url(forResource: id, withExtension: "wav", subdirectory: "Samples"),
                                     "Missing test bundle resource Samples/\(fileName)")
        let destination = folder.appendingPathComponent("source.caf")
        _ = try MediaIO.importAudio(resource, to: destination) { _ in }
        return destination
    }

    func writeNoisyCopy(of clean: [Float], in folder: URL) throws -> URL {
        var samples = clean
        mixWhiteNoise(into: &samples)
        let destination = folder.appendingPathComponent("source-noise.caf")
        let format = try MediaIO.pcm(1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: source.count) }
        }
        let file = try AVAudioFile(forWriting: destination, settings: format.settings)
        try file.write(from: buffer)
        return destination
    }

    private func mixWhiteNoise(into samples: inout [Float]) {
        var seed: UInt32 = 0x19253821
        let noise = samples.map { _ -> Float in
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return Float(seed >> 8) / 8_388_608 - 1
        }
        let speechEnergy = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        let noiseEnergy = noise.reduce(0.0) { $0 + Double($1) * Double($1) }
        let gain = Float(sqrt(speechEnergy / noiseEnergy) * pow(10, Self.noiseRelativeDB / 20))
        for i in samples.indices { samples[i] += gain * noise[i] }
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0.98 {
            let headroom = 0.98 / peak
            for i in samples.indices { samples[i] *= headroom }
        }
    }
}
