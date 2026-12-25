import AVFoundation

@MainActor
final class MicrophoneMonitor {
    private var graph: AudioGraph?
    private var modulation: Task<Void, Never>?
    private let session = AVAudioSession.sharedInstance()

    var hasHeadphones: Bool {
        session.currentRoute.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }
    }

    static func supported(_ settings: Settings) -> Bool { !settings.sound.reversed }

    func start(_ settings: Settings) throws {
        guard Self.supported(settings) else { throw VoiceFailure.liveUnsupported }
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetooth, .allowBluetoothA2DP])
            try session.setPreferredIOBufferDuration(0.01)
            try session.setActive(true)
            guard hasHeadphones else { throw VoiceFailure.headphones }
            let engine = AVAudioEngine()
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw MediaFailure.permission }
            var sound = settings.sound
            sound.rate = 1
            let reference = settings.style?.features
            let sourcePitch: Float = 160
            if let reference {
                sound.pitch = min(1200, max(-1200, 1200 * log2(reference.pitch / sourcePitch) + sound.pitch))
            }
            let gains = reference.map { VoiceMatch.tidy(zip($0.bands, [-22, -10, -7, -8, -12, -18, -27, -35]).map { $0 - $1 }) }
            let next = try AudioGraph(format: format, microphone: engine, liveBands: gains)
            next.apply(sound, usesStyleEQ: gains != nil)
            engine.mainMixerNode.outputVolume = 0
            engine.prepare()
            try engine.start()
            guard hasHeadphones else { engine.stop(); throw VoiceFailure.headphones }
            graph = next
            engine.mainMixerNode.outputVolume = 0.58
            if sound.isModulated {
                modulation = Task { [weak self] in
                    let start = Date()
                    while !Task.isCancelled, self?.graph != nil {
                        next.modulate(sound, at: Date().timeIntervalSince(start))
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                }
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        modulation?.cancel()
        modulation = nil
        graph?.engine.mainMixerNode.outputVolume = 0
        graph?.engine.stop()
        graph = nil
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}
