import AVFoundation
import Foundation
import Speech

enum PrivacyAudio {
    enum Replacement: String, CaseIterable, Identifiable, Sendable {
        case beep, silence
        var id: String { rawValue }
        var title: String { L.t(self == .beep ? "privacy.beep" : "privacy.silence") }
    }

    static let protection = Sound(pitch: -500, grit: 68, distortion: .electronic, low: 165, high: 5_100)
    static let safetyPadding = 0.15

    static func appliedSpans(_ intervals: [PrivacySpan], duration: Double) -> [PrivacySpan] {
        PrivacySpan.merged(intervals.map {
            PrivacySpan(start: $0.start - safetyPadding, end: $0.end + safetyPadding)
        }, duration: duration)
    }

    static func render(_ source: URL, to output: URL, intervals: [PrivacySpan],
                       replacement: Replacement) throws -> MediaInfo {
        let input = try AVAudioFile(forReading: source)
        let rate = input.processingFormat.sampleRate
        guard rate == AudioDSP.sampleRate, input.length > 0, input.length <= Int64(UInt32.max) else {
            throw MediaFailure.invalid
        }
        let duration = Double(input.length) / rate
        let spans = appliedSpans(intervals, duration: duration)
        let folder = output.deletingLastPathComponent()
        let masked = folder.appendingPathComponent(UUID().uuidString + ".caf")
        let protected = folder.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            try? FileManager.default.removeItem(at: masked)
            try? FileManager.default.removeItem(at: protected)
        }
        try MediaIO.space(at: folder, required: input.length * 20 + 8_000_000)
        try replace(input, to: masked, spans: spans, mode: .silence)
        let dry = try AVAudioFile(forReading: masked)
        _ = try AudioDSP.renderPCM(dry, into: protected, sound: protection, target: input.length) { _ in }
        let rendered = try AVAudioFile(forReading: protected)
        guard rendered.length == input.length, rendered.processingFormat.sampleRate == rate else {
            throw MediaFailure.invalid
        }
        try replace(rendered, to: output, spans: spans, mode: replacement, pcmWAV: true)
        let verified = try AVAudioFile(forReading: output)
        guard verified.length == input.length, verified.processingFormat.sampleRate == rate else {
            throw MediaFailure.invalid
        }
        return try MediaIO.inspect(output)
    }

    static func replace(_ input: AVAudioFile, to output: URL, spans: [PrivacySpan],
                        mode: Replacement, pcmWAV: Bool = false) throws {
        let format = input.processingFormat
        let rate = format.sampleRate
        let length = input.length
        let intervals = PrivacySpan.merged(spans, duration: Double(length) / rate, gap: 0)
            .compactMap { $0.frames(sampleRate: rate, length: length) }
        var disk = format.settings
        disk[AVLinearPCMIsNonInterleaved] = false
        if pcmWAV {
            disk[AVLinearPCMIsFloatKey] = false
            disk[AVLinearPCMBitDepthKey] = 16
        }
        try autoreleasepool {
        let file = try AVAudioFile(forWriting: output, settings: disk, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try AudioDSP.makeBuffer(format, capacity: AudioDSP.block)
        guard let samples = buffer.floatChannelData else { throw MediaFailure.invalid }
        var firstInterval = 0
        while input.framePosition < length {
            try Task.checkCancellation()
            let start = input.framePosition
            try AudioDSP.readPCM(input, into: buffer, until: length)
            let end = start + Int64(buffer.frameLength)
            while firstInterval < intervals.count, intervals[firstInterval].upperBound <= start { firstInterval += 1 }
            for index in firstInterval..<intervals.count {
                let interval = intervals[index]
                if interval.lowerBound >= end { break }
                for frame in max(start, interval.lowerBound)..<min(end, interval.upperBound) {
                    let sample: Float
                    if mode == .silence {
                        sample = 0
                    } else {
                        let elapsed = Double(frame - interval.lowerBound)
                        let edge = Double(interval.upperBound - frame - 1)
                        let ramp = min(1, min(elapsed, edge) / (rate * 0.006))
                        sample = Float(0.25 * ramp * sin(2 * .pi * 880 * elapsed / rate))
                    }
                    for channel in 0..<Int(format.channelCount) { samples[channel][Int(frame - start)] = sample }
                }
            }
            if pcmWAV {
                for channel in 0..<Int(format.channelCount) {
                    for frame in 0..<Int(buffer.frameLength) {
                        let value = samples[channel][frame]
                        samples[channel][frame] = value.isFinite ? max(-0.95, min(0.95, value)) : 0
                    }
                }
            }
            try AudioDSP.writePCM(buffer, to: file)
        }
        if #available(iOS 18.0, *) { file.close() }
        }
    }
}

enum PrivacySpeech {
    private struct Transcript: Sendable {
        let text: String
        let segments: [PrivacyTranscript.Segment]
    }

    static func recognize(_ source: URL, duration: Double, locale: Locale) async throws -> [PrivacyWord] {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw ConsentFailure.unavailable
        }
        let window = 45.0
        let overlap = 1.5
        var words: [PrivacyWord] = []
        var start = 0.0
        while start < duration {
            try Task.checkCancellation()
            let end = min(start + window, duration)
            let offset = max(0, start - overlap)
            let inputEnd = min(duration, end + overlap)
            let speech: Transcript
            if start == 0, end == duration {
                speech = try await transcribe(source, with: recognizer)
            } else {
                let clip = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
                defer { try? FileManager.default.removeItem(at: clip) }
                try slice(source, into: clip, span: PrivacySpan(start: offset, end: inputEnd))
                speech = try await transcribe(clip, with: recognizer)
            }
            let aligned = PrivacyTranscript.words(speech.segments, text: speech.text, locale: locale,
                                                  offset: offset, duration: duration)
            words += aligned.filter { word in
                let middle = (word.span.start + word.span.end) / 2
                return start <= middle && middle < end
            }
            start = end
        }
        return words
    }

    private static func transcribe(_ url: URL, with recognizer: SFSpeechRecognizer) async throws -> Transcript {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let (results, continuation) = AsyncThrowingStream<Transcript, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                let transcription = result.bestTranscription
                let segments = transcription.segments.map {
                    PrivacyTranscript.Segment(text: $0.substring, characters: $0.substringRange,
                                              timestamp: $0.timestamp, duration: $0.duration)
                }
                continuation.yield(Transcript(text: transcription.formattedString, segments: segments))
                continuation.finish()
            } else if error != nil { continuation.finish(throwing: ConsentFailure.unread) }
        }
        defer { task.cancel() }
        return try await withThrowingTaskGroup(of: Transcript.self) { group in
            group.addTask {
                for try await result in results { return result }
                throw ConsentFailure.unread
            }
            group.addTask {
                try await Task.sleep(for: .seconds(30))
                throw ConsentFailure.unavailable
            }
            defer { group.cancelAll() }
            guard let transcript = try await group.next() else { throw ConsentFailure.unread }
            return transcript
        }
    }

    private static func slice(_ source: URL, into output: URL, span: PrivacySpan) throws {
        let file = try AVAudioFile(forReading: source)
        let format = file.processingFormat
        guard let frames = span.frames(sampleRate: format.sampleRate, length: file.length) else { throw MediaFailure.invalid }
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let writer = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try AudioDSP.makeBuffer(format, capacity: AudioDSP.block)
        file.framePosition = frames.lowerBound
        while file.framePosition < frames.upperBound {
            try Task.checkCancellation()
            try AudioDSP.readPCM(file, into: buffer, until: frames.upperBound)
            try AudioDSP.writePCM(buffer, to: writer)
        }
    }
}
