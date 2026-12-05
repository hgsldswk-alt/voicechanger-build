import AVFoundation
import Combine
import Foundation

@MainActor
final class PrivacySession: ObservableObject {
    struct Clip {
        let id = UUID()
        let folder: URL
        let source: URL
        let info: MediaInfo
        var review: PrivacyReview
    }

    enum Playback: Equatable {
        case original, protected, selection
    }

    struct Output: Identifiable {
        let url: URL
        let info: MediaInfo
        var id: URL { url }
    }

    let audio = AudioSession()
    @Published private(set) var clip: Clip?
    @Published private(set) var output: Output?
    @Published private(set) var busy: String?
    @Published private(set) var capturing = false
    @Published private(set) var playback: Playback?
    @Published private(set) var time = 0.0
    @Published private(set) var selection: PrivacySpan?
    @Published var notice: String?
    @Published var replacement = PrivacyAudio.Replacement.beep {
        didSet { if replacement != oldValue { clearOutput() } }
    }
    @Published var language = ConsentRecognition.locale

    private let workspace = Workspace.application()
    private var operation: Task<Void, Never>?
    private var recordingFolder: URL?
    private var player: AVAudioPlayer?
    private var clock: Task<Void, Never>?
    private var audioUpdates: AnyCancellable?
    private var closed = false

    init() {
        audioUpdates = audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        audio.finished = { [weak self] in self?.stopRecording() }
        audio.interruption = { [weak self] began, _ in if began { self?.suspend() } }
        audio.routeChanged = { [weak self] unplugged in if unplugged { self?.suspend() } }
    }

    func startRecording() {
        guard !capturing, operation == nil else { return }
        stopPlayback()
        capturing = true
        notice = nil
        operation = Task {
            defer { operation = nil; if recordingFolder == nil { capturing = false } }
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw MediaFailure.permission }
                try Task.checkCancellation()
                let folder = try workspace.stage()
                recordingFolder = folder
                let source = folder.appendingPathComponent("original.caf")
                do {
                    try MediaIO.space(at: folder, required: 170_000_000)
                    try audio.start(source)
                } catch {
                    discardRecording()
                    throw error
                }
            } catch is CancellationError {}
            catch { show(error) }
        }
    }

    func stopRecording() {
        guard let folder = recordingFolder else { return }
        audio.stop()
        audio.deactivate()
        recordingFolder = nil
        capturing = false
        load(folder: folder, selectedFile: nil)
    }

    func importAudio(_ url: URL) {
        guard operation == nil, !capturing else { return }
        do { load(folder: try workspace.stage(), selectedFile: url) }
        catch { show(error) }
    }

    #if DEBUG
    func loadReviewSample() {
        guard ReviewFixture.enabled, operation == nil, !capturing else { return }
        do {
            let folder = try workspace.stage()
            let source = folder.appendingPathComponent("original.caf")
            do {
                guard try ReviewFixture.copySpeech("interview", to: source),
                      let words = ReviewFixture.interviewWords() else { throw MediaFailure.invalid }
                load(folder: folder, selectedFile: nil, fixture: words)
            } catch {
                workspace.discard(folder)
                throw error
            }
        } catch { show(error) }
    }
    #endif

    private func load(folder: URL, selectedFile: URL?, fixture: [PrivacyWord]? = nil) {
        let workspace = workspace
        let source = folder.appendingPathComponent("original.caf")
        let locale = Locale(identifier: language)
        run("privacy.analyzing") {
            var kept = false
            defer { if !kept { workspace.discard(folder) } }
            let info = try await Self.background {
                if let selectedFile { return try MediaIO.importAudio(selectedFile, to: source) { _ in } }
                return try MediaIO.inspect(source)
            }
            let words: [PrivacyWord]?
            if let fixture { words = fixture }
            else if await ConsentRecognition.authorized() {
                words = try? await Self.background {
                    try await PrivacySpeech.recognize(source, duration: info.duration, locale: locale)
                }
            } else { words = nil }
            try Task.checkCancellation()
            guard !self.closed else { return }
            self.clearOutput()
            if let prior = self.clip { workspace.discard(prior.folder) }
            self.clip = Clip(folder: folder, source: source, info: info,
                             review: PrivacyReview(duration: info.duration, recognized: words))
            self.selection = nil
            self.time = 0
            kept = true
        }
    }

    func select(_ time: Double) {
        stopPlayback()
        self.time = min(max(0, time), clip?.info.duration ?? 0)
        selection = nil
    }

    func toggle(_ word: PrivacyWord) {
        stopPlayback()
        clearOutput()
        clip?.review.toggle(word)
        select(word.span.start)
        selection = word.span
    }

    func mark(_ span: PrivacySpan) {
        stopPlayback()
        clearOutput()
        clip?.review.mark(span)
        select(span.start)
        selection = span
    }

    func removeMark(_ id: UUID) {
        stopPlayback()
        clearOutput()
        clip?.review.remove(id)
        selection = nil
    }

    func preview(_ span: PrivacySpan) {
        if selection != span { stopPlayback() }
        selection = span
        play(.selection)
    }

    func play(_ kind: Playback) {
        if playback == kind { stopPlayback(); return }
        stopPlayback()
        guard let clip else { return }
        let url = kind == .protected ? output?.url : clip.source
        guard let url else { return }
        do {
            try audio.playCategory()
            let player = try AVAudioPlayer(contentsOf: url)
            let limit = kind == .selection ? (selection?.end ?? (time + 3)) : player.duration
            let start = kind == .selection ? (selection?.start ?? time) : time
            player.currentTime = start < min(limit, player.duration) ? start : 0
            guard player.play() else { throw MediaFailure.invalid }
            self.player = player
            playback = kind
            clock = Task { [weak self, weak player] in
                while !Task.isCancelled, let self, let player {
                    guard player.isPlaying, player.currentTime < limit else {
                        self.time = min(limit, player.duration)
                        self.stopPlayback()
                        return
                    }
                    self.time = player.currentTime
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
        } catch {
            stopPlayback()
            audio.deactivate()
            show(error)
        }
    }

    func compare(_ kind: Playback) {
        time = player?.currentTime ?? 0
        play(kind)
    }

    func render(using app: AppModel) {
        guard let clip, busy == nil, !capturing, output == nil else { return }
        guard app.canProtect(clip.id) else { stopPlayback(); app.panel = .paywall; return }
        let replacement = replacement
        let url = clip.folder.appendingPathComponent(L.t("privacy.filename") + ".wav")
        let source = clip.source
        let intervals = clip.review.intervals
        run("privacy.rendering") {
            defer { try? FileManager.default.removeItem(at: url) }
            let info = try await Self.background {
                try PrivacyAudio.render(source, to: url, intervals: intervals, replacement: replacement)
            }
            try Task.checkCancellation()
            guard !self.closed else { return }
            let saved = try app.savePrivateExport(clip.id, from: url, info: info)
            self.output = Output(url: saved, info: info)
            self.time = 0
        }
    }

    func cancelWork() { operation?.cancel() }

    func editResult() {
        clearOutput()
        time = 0
    }

    func suspend() {
        stopPlayback()
        if capturing {
            cancelWork()
            discardRecording()
        }
    }

    func close() {
        closed = true
        suspend()
        cancelWork()
        let folder = clip?.folder
        let workspace = workspace
        let pending = operation
        Task {
            await pending?.value
            if let folder { workspace.discard(folder) }
        }
    }

    func show(_ error: Error) {
        guard !closed else { return }
        if (error as NSError).code != NSUserCancelledError { notice = error.localizedDescription }
    }

    private func run(_ key: String, _ work: @escaping () async throws -> Void) {
        stopPlayback()
        busy = key
        notice = nil
        operation = Task {
            defer { busy = nil; operation = nil }
            do { try await work() }
            catch is CancellationError {}
            catch { show(error) }
        }
    }

    private func stopPlayback() {
        clock?.cancel()
        clock = nil
        let wasPlaying = player != nil
        player?.stop()
        player = nil
        if wasPlaying { audio.deactivate() }
        playback = nil
    }

    private func clearOutput() {
        if output != nil {
            stopPlayback()
            output = nil
        }
    }

    private func discardRecording() {
        audio.stop()
        audio.deactivate()
        if let recordingFolder { workspace.discard(recordingFolder) }
        recordingFolder = nil
        capturing = false
    }

    private nonisolated static func background<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
