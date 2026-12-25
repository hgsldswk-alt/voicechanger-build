import AVFoundation
import Combine
import Foundation

@MainActor
final class AudioSession: ObservableObject {
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var level: Double = 0
    @Published private(set) var inputName = ""
    @Published private(set) var recording = false

    private let session = AVAudioSession.sharedInstance()
    private var recorder: AVAudioRecorder?
    private var meter: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []
    var interruption: ((Bool, Bool) -> Void)?
    var routeChanged: ((Bool) -> Void)?
    var finished: (() -> Void)?

    init() {
        let notifications = NotificationCenter.default
        notifications.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if raw == AVAudioSession.InterruptionType.began.rawValue {
                    self?.interruption?(true, false)
                } else if raw == AVAudioSession.InterruptionType.ended.rawValue {
                    self?.interruption?(false, AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume))
                }
            }.store(in: &subscriptions)
        notifications.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] note in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
                if self.recording { self.updateRoute() }
                switch reason {
                case .oldDeviceUnavailable: self.routeChanged?(true)
                case .newDeviceAvailable, .routeConfigurationChange: self.routeChanged?(false)
                default: break
                }
            }.store(in: &subscriptions)
        notifications.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.routeChanged?(true) }
            .store(in: &subscriptions)
    }

    func playCategory() throws {
        if session.category != .playback { try session.setCategory(.playback, mode: .default) }
        try session.setActive(true)
    }

    func start(_ url: URL, limit: Double = MediaIO.recordingLimit) throws {
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        try session.setActive(true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioDSP.sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16
        ]
        let audio = try AVAudioRecorder(url: url, settings: settings)
        audio.isMeteringEnabled = true
        guard audio.prepareToRecord(), audio.record(forDuration: limit) else { throw MediaFailure.permission }
        recorder = audio
        recording = true
        elapsed = 0
        level = 0
        updateRoute()
        meter = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self, let recorder = self.recorder else { return }
                guard recorder.isRecording else { self.finished?(); return }
                recorder.updateMeters()
                self.elapsed = recorder.currentTime
                self.level = min(1, pow(10, Double(recorder.peakPower(forChannel: 0)) / 28))
            }
        }
    }

    func stop() {
        meter?.cancel()
        meter = nil
        recorder?.stop()
        recorder = nil
        recording = false
        level = 0
    }

    func deactivate() {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func updateRoute() { inputName = session.currentRoute.inputs.first?.portName ?? L.t("home.mic") }
}

@MainActor
final class LivePreview: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var fraction: Double = 0
    private var graph: AudioGraph?
    private var source: AVAudioFile?
    private var reverse: AVAudioFile?
    private var reverseEnd: AVAudioFramePosition = 0
    private var selected = Sound()
    private var active: AVAudioFile?
    private var initialFrame: AVAudioFramePosition = 0
    private var clock: Task<Void, Never>?
    private var ramp: Task<Void, Never>?
    private var modulation: Task<Void, Never>?
    private var generation = 0
    var failed: ((Error) -> Void)?
    var sourceDuration: Double {
        guard let source else { return 0 }
        return Double(source.length) / source.processingFormat.sampleRate
    }

    func prepare(_ url: URL, sound: Sound) throws {
        clear()
        let audio = try AVAudioFile(forReading: url)
        source = audio
        reverse = try AVAudioFile(forReading: url)
        let next = try AudioGraph(format: audio.processingFormat)
        next.applyPreview(sound)
        next.engine.prepare()
        graph = next
    }

    func warm() throws {
        if let graph, !graph.engine.isRunning { try graph.engine.start() }
    }

    func play(_ sound: Sound, at position: Double? = nil, hostTime: UInt64? = nil) throws {
        updatePosition()
        var target = position ?? fraction
        if position == nil, selected.reversed != sound.reversed { target = 1 - target }
        if target >= 0.997 { target = 0 }
        guard let graph, let file = source else { throw MediaFailure.invalid }
        pause()
        selected = sound
        active = file
        let start = min(file.length - 1, max(0, Int64(target * Double(file.length))))
        guard start >= 0, file.length - start <= Int64(UInt32.max) else { throw MediaFailure.invalid }
        initialFrame = start
        fraction = target
        graph.applyPreview(sound)
        try warm()
        generation += 1
        let current = generation
        let sourceOffset = Double(start) / file.processingFormat.sampleRate
        if sound.isModulated {
            graph.modulate(sound, at: sourceOffset / Double(sound.rate), preview: true)
        }
        if sound.reversed {
            reverseEnd = file.length - start
            for _ in 0..<3 where reverseEnd > 0 {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else {
                    throw MediaFailure.invalid
                }
                try queueReverse(buffer, generation: current)
            }
        } else {
            graph.player.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start),
                                         at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.complete(current) }
            }
        }
        graph.player.volume = 0
        if let hostTime { graph.player.play(at: AVAudioTime(hostTime: hostTime)) }
        else { graph.player.play() }
        ramp = Task { @MainActor [weak self] in
            for step in 1...4 {
                try? await Task.sleep(for: .milliseconds(3))
                guard !Task.isCancelled, self?.generation == current else { return }
                graph.player.volume = 0.82 * Float(step) / 4
            }
        }
        playing = true
        if sound.isModulated {
            modulation = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(8))
                    guard !Task.isCancelled, self?.generation == current else { return }
                    guard let renderTime = graph.player.lastRenderTime,
                          let time = graph.player.playerTime(forNodeTime: renderTime) else { continue }
                    let elapsed = Double(max(0, time.sampleTime)) / time.sampleRate
                    graph.modulate(sound, at: (sourceOffset + elapsed) / Double(sound.rate), preview: true)
                }
            }
        }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                self.updatePosition()
            }
        }
    }

    private func queueReverse(_ buffer: AVAudioPCMBuffer, generation current: Int) throws {
        guard current == generation, reverseEnd > 0, let graph, let reverse else { return }
        try MediaIO.reverseBlock(reverse, into: buffer, end: &reverseEnd)
        let last = reverseEnd == 0
        graph.player.scheduleBuffer(buffer, at: nil, options: [],
                                    completionCallbackType: last ? .dataPlayedBack : .dataConsumed) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if last { self.complete(current); return }
                do { try self.queueReverse(buffer, generation: current) }
                catch { self.pause(); self.failed?(error) }
            }
        }
    }

    func pause(stopEngine: Bool = false) {
        updatePosition()
        generation += 1
        clock?.cancel()
        clock = nil
        ramp?.cancel()
        ramp = nil
        modulation?.cancel()
        modulation = nil
        graph?.player.stop()
        if stopEngine { graph?.engine.stop() }
        playing = false
    }

    func seek(_ value: Double) { fraction = min(1, max(0, value)) }

    func clear() {
        pause(stopEngine: true)
        graph = nil
        source = nil
        reverse = nil
        active = nil
        selected = Sound()
        fraction = 0
    }

    private func complete(_ current: Int) {
        guard current == generation else { return }
        pause()
        fraction = 1
    }

    private func updatePosition() {
        guard playing, let node = graph?.player, let renderTime = node.lastRenderTime,
              let time = node.playerTime(forNodeTime: renderTime), let active else { return }
        fraction = min(1, Double(initialFrame + max(0, time.sampleTime)) / Double(active.length))
    }
}
