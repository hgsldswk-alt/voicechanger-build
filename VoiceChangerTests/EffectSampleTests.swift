import AVFoundation
import AudioToolbox
import XCTest
@testable import VoiceChanger

final class EffectSampleTests: XCTestCase {
    @MainActor
    func testEffectSamples() async throws {
        let effects: [Effect] = [.chipmunk, .deep, .robot, .phone]
        let bundle = Bundle(for: EffectSampleTests.self)
        var rows: [EffectRow] = []
        for sample in SpeechSample.all {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,
                                                                                       isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }

            let clean = Result {
                let url = try AudioOperationFailure.check("SpeechSample.prepare", "bundle WAV=\(sample.fileName)") {
                    try sample.prepare(from: bundle, in: folder)
                }
                return try Source(url)
            }
            let noisy = Result {
                let samples = try clean.get().samples
                let url = try AudioOperationFailure.check("SpeechSample.writeNoisyCopy", "bundle WAV=\(sample.fileName)") {
                    try sample.writeNoisyCopy(of: samples, in: folder)
                }
                return try Source(url)
            }
            let variants: [(Result<Source, Error>, Double?)] = [(clean, nil), (noisy, SpeechSample.noiseRelativeDB)]
            for (source, noiseRelativeDB) in variants {
                for effect in effects {
                    rows.append(checkEffect(effect, sample: sample, source: source,
                                            noiseRelativeDB: noiseRelativeDB, in: folder))
                }
            }
        }
        try EffectEvidence.finish(rows, test: self)
    }

    func testOneSecondMonoInt16WAVRendersToAAC() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("sine-22050-mono.wav")
        let output = folder.appendingPathComponent("sine.m4a")
        let rate: UInt32 = 22_050
        let dataSize = rate * 2
        var wav = Data("RIFF".utf8)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var word = value.littleEndian
            withUnsafeBytes(of: &word) { wav.append(contentsOf: $0) }
        }
        appendLE(UInt32(36) + dataSize)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(rate)
        appendLE(rate * 2)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        for frame in 0..<rate {
            let phase = 2 * Double.pi * 440 * Double(frame) / Double(rate)
            appendLE(Int16((0.25 * Double(Int16.max) * sin(phase)).rounded()))
        }
        try wav.write(to: source)

        let sound = Sound(pitch: 690)
        let reported = try AudioDSP.render(source, into: output, sound: sound)
        let signal = try EffectAudio.Signal(output)
        let levels = try signal.levels()
        XCTAssertEqual(signal.file.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(signal.file.processingFormat.channelCount, 2)
        XCTAssertEqual(signal.rate, 44_100)
        XCTAssertEqual(reported, 1, accuracy: 1.0 / 44_100)
        XCTAssertEqual(signal.duration, 1, accuracy: 0.06)
        XCTAssertGreaterThan(levels.rmsDB, -30)
        XCTAssertLessThanOrEqual(levels.peakDB, -1)
        let expectedHz = 440 * pow(2, Double(sound.pitch) / 1_200)
        XCTAssertEqual(try signal.peak(at: 0.5), expectedHz, accuracy: expectedHz * 0.06)
    }

    @MainActor
    private func checkEffect(_ effect: Effect, sample: SpeechSample, source: Result<Source, Error>,
                             noiseRelativeDB: Double?, in folder: URL) -> EffectRow {
        let checksPitch = effect == .chipmunk || effect == .deep
        let sound = effect.preset
        let target = "Duration ±0.06 s · RMS ±2 dB · Peak ≤ −1 dBFS"
            + (checksPitch ? " · Median F0 error ≤ 6%" : "")
        let sampleID = noiseRelativeDB == nil ? sample.id : "\(sample.id)-noise"
        var row = EffectRow(sample: sampleID, effect: effect.id, sourceWAV: sample.fileName,
                            language: sample.language, voice: sample.voice,
                            noiseRelativeDB: noiseRelativeDB, target: target)
        var before: [Float] = []
        var after: [Float] = []
        do {
            let source = try source.get()
            before = source.samples
            let expected = source.duration / Double(sound.rate)
            row.originalBytes = source.size
            row.sourceSeconds = source.duration
            row.expectedSeconds = expected
            row.sourceRMSDBFS = source.rmsDB
            if checksPitch {
                row.pitchCents = sound.pitch
                row.sourcePitch = source.pitch
            }

            let output = folder.appendingPathComponent(row.name).appendingPathExtension("m4a")
            let reported = try AudioDSP.render(source.url, into: output, sound: sound)
            row.renderedSeconds = reported
            let outputSize = try EffectEvidence.size(output)
            try EffectEvidence.audio(output, name: row.name, test: self)
            row.outputBytes = outputSize

            let signal = try EffectAudio.Signal(output)
            let levels = try signal.levels()
            let delta = levels.rmsDB - source.rmsDB
            let durationError = signal.duration - expected
            let isAAC = signal.file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC
            row.isAAC = isAAC
            row.outputSeconds = signal.duration
            row.durationErrorSeconds = durationError
            row.outputRMSDBFS = levels.rmsDB
            row.rmsDeltaDB = delta
            row.outputPeakDBFS = levels.peakDB
            row.longestFullScaleRun = levels.longestFullScaleRun
            row.hasClipping = levels.longestFullScaleRun >= 2

            if !isAAC { row.failures.append("Decoded file is not MPEG-4 AAC") }
            if abs(durationError) > 0.06 || abs(reported - expected) > 0.06 {
                row.failures.append("Duration error exceeds 0.06 s")
            }
            if let s = try AudioDSP.measureLoudness(AVAudioFile(forReading: source.url)),
               let o = try AudioDSP.measureLoudness(AVAudioFile(forReading: output)), abs(o - s) > 1 {
                row.failures.append("Loudness error exceeds 1 LU")
            }
            if levels.peakDB > -1 { row.failures.append("Peak exceeds −1 dBFS") }

            after = try signal.monoSamples()
            if checksPitch {
                let pitch = SpeechPitch(after, rate: signal.rate, rmsDB: levels.rmsDB)
                row.outputPitch = pitch
                if let inputHz = source.pitch.medianHz, let outputHz = pitch.medianHz {
                    let expectedHz = inputHz * pow(2, Double(sound.pitch) / 1_200)
                    let error = abs(outputHz - expectedHz) / expectedHz
                    row.expectedPitchHz = expectedHz
                    row.pitchRelativeError = error
                    if error > 0.06 { row.failures.append("Median F0 error exceeds 6%") }
                } else {
                    row.failures.append("Too few voiced frames to measure median F0")
                }
            }
        } catch {
            row.failures.append(String(describing: error))
        }
        row.passed = row.failures.isEmpty
        EffectEvidence.comparison(row, before: before, after: after, test: self)
        XCTAssertTrue(row.passed, "\(sampleID)/\(effect.id): \(row.failures.joined(separator: "; "))")
        return row
    }

    private struct Source {
        let url: URL
        let size: Int64
        let duration: Double
        let rmsDB: Double
        let samples: [Float]
        let pitch: SpeechPitch

        init(_ url: URL) throws {
            self.url = url
            let signal = try AudioOperationFailure.check("AVAudioFile(forReading:) / EffectAudio.Signal",
                                                         "prepared file=\(url.lastPathComponent)") {
                try EffectAudio.Signal(url)
            }
            size = try AudioOperationFailure.check("URL.resourceValues(forKeys: [.fileSizeKey])",
                                                   "prepared file=\(url.lastPathComponent)") {
                try EffectEvidence.size(url)
            }
            duration = signal.duration
            rmsDB = try AudioOperationFailure.check("EffectAudio.Signal.levels", "prepared file=\(url.lastPathComponent)") {
                try signal.levels().rmsDB
            }
            samples = try AudioOperationFailure.check("EffectAudio.Signal.monoSamples", "prepared file=\(url.lastPathComponent)") {
                try signal.monoSamples()
            }
            pitch = SpeechPitch(samples, rate: signal.rate, rmsDB: rmsDB)
        }
    }

    func testSyntheticPitchRegression() throws {
        let samples: [(name: String, frequency: Double, noise: Double)] = [
            ("male-110hz", 110, 0), ("female-220hz", 220, 0), ("child-330hz", 330, 0),
            ("background-noise", 145, 0.11), ("silence-gap", 180, 0), ("rapid-pitch", 160, 0)
        ]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for sample in samples {
            let gap = sample.name == "silence-gap"
            let rapid = sample.name == "rapid-pitch"
            let source = folder.appendingPathComponent("\(sample.name).caf")
            let output = folder.appendingPathComponent("\(sample.name).m4a")
            let seconds = 4.0
            try EffectAudio.write(source, seconds: seconds, frequency: { time in
                rapid ? [160.0, 235.0, 310.0, 195.0][Int(time * 4) % 4] : sample.frequency
            }, gain: { gap && (1.35...2.55).contains($0) ? 0 : 1 }, noise: sample.noise)
            let reported = try AudioDSP.render(source, into: output, sound: Sound(pitch: 1200))
            let before = try EffectAudio.Signal(source)
            let after = try EffectAudio.Signal(output)
            let originalLevels = try before.levels()
            let outputLevels = try after.levels()
            let times = rapid ? [0.37, 0.62, 0.87, 1.12, 2.37, 2.62, 2.87, 3.12] : [0.8, 3.2]
            for time in times {
                let expected = try before.peak(at: time) * 2
                let actual = try after.peak(at: time)
                XCTAssertLessThanOrEqual(abs(expected - actual) / expected, 0.06, sample.name)
            }
            if gap {
                let quiet = try after.window(2.0)
                let rms = sqrt(quiet.reduce(0) { $0 + $1 * $1 } / Double(quiet.count))
                XCTAssertLessThan(rms, 0.015, sample.name)
            }
            let outputSize = try EffectEvidence.size(output)
            XCTAssertEqual(after.file.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC, sample.name)
            XCTAssertGreaterThanOrEqual(outputSize, 1_000, sample.name)
            XCTAssertLessThanOrEqual(outputSize, try EffectEvidence.size(source) / 4, sample.name)
            XCTAssertEqual(reported, seconds, accuracy: 0.001, sample.name)
            XCTAssertEqual(after.duration, seconds, accuracy: 0.06, sample.name)
            _ = originalLevels
            if let s = try AudioDSP.measureLoudness(AVAudioFile(forReading: source)),
               let o = try AudioDSP.measureLoudness(AVAudioFile(forReading: output)) {
                XCTAssertLessThanOrEqual(abs(o - s), 1, sample.name)
            }
            XCTAssertLessThanOrEqual(outputLevels.peakDB, -1, sample.name)
        }
    }
}
