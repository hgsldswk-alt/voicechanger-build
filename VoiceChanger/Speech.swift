import AVFoundation

enum Speech {
    static let maxCharacters = 500

    @MainActor
    static func synthesize(_ text: String, to url: URL) async throws {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxCharacters))
        guard !clean.isEmpty else { throw MediaFailure.invalid }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: Self.language(for: clean))
        let synthesizer = AVSpeechSynthesizer()
        let writer = SpeechWriter(url: url)
        let timeout = Task {
            try await Task.sleep(for: .seconds(60))
            try Task.checkCancellation()
            writer.finish(throwing: MediaFailure.render)
        }
        defer {
            timeout.cancel()
            if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                if writer.begin(done) { synthesizer.write(utterance, toBufferCallback: writer.receive) }
            }
        } onCancel: {
            writer.finish(throwing: CancellationError())
        }
    }

    static func language(for text: String) -> String {
        let scalars = text.unicodeScalars
        if scalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) { return "ja-JP" }
        if scalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            let preferred = Locale.preferredLanguages.first ?? ""
            return preferred.hasPrefix("zh-Hant") || preferred.hasPrefix("zh-TW") || preferred.hasPrefix("zh-HK") ? "zh-TW" : "zh-CN"
        }
        return AVSpeechSynthesisVoice.currentLanguageCode()
    }
}

private final class SpeechWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var finished = false
    private var file: AVAudioFile?

    init(url: URL) { self.url = url }

    func begin(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else {
            continuation.resume(throwing: failure ?? MediaFailure.render)
            return false
        }
        self.continuation = continuation
        return true
    }

    func receive(_ buffer: AVAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let pcm = buffer as? AVAudioPCMBuffer else { return }
        guard pcm.frameLength > 0 else {
            complete(file == nil ? MediaFailure.invalid : nil)
            return
        }
        do {
            if file == nil {
                file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                       commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
            }
            try file?.write(from: pcm)
        } catch { complete(error) }
    }

    func finish(throwing error: Error) {
        lock.lock()
        defer { lock.unlock() }
        complete(error)
    }

    private func complete(_ error: Error?) {
        guard !finished else { return }
        finished = true
        failure = error
        file = nil
        if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
        continuation = nil
    }
}
