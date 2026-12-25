import AVFoundation
import Combine
import Foundation
import Photos
import UIKit

@MainActor
final class AppModel: ObservableObject {
    enum Page: Equatable { case home, editor, result, privacy }
    enum Panel: String, Identifiable {
        case paywall, more, code, presets, tune, merge, video, deleteDraft, exports, text
        case voices, live, walkie, social, challenge
        var id: String { rawValue }
    }

    let audio = AudioSession()
    let live = LivePreview()
    let purchases = Purchases()
    let studioVoiceDownload = StudioVoiceDownload()
    private let microphone = MicrophoneMonitor()
    private let workspace = Workspace.application()
    @Published var page = Page.home
    @Published var panel: Panel?
    @Published private(set) var drafts: [Draft] = []
    @Published private(set) var draft: Draft?
    @Published private(set) var result: ExportRecord?
    @Published private(set) var mergeOrder: [UUID] = []
    @Published private(set) var presets: [SavedPreset] = []
    @Published private(set) var ledger = ProgressLedger()
    @Published private(set) var progress: Double?
    @Published private(set) var player: AVPlayer?
    @Published private(set) var videoFraction: Double = 0
    @Published private(set) var videoPlaying = false
    @Published private(set) var original = false
    @Published private(set) var milestone: Int?
    @Published private(set) var micDenied = false
    @Published private(set) var recordingPermissionPending = false
    @Published var notice: String?
    @Published var cover = false
    @Published var confirmDraft: Draft?
    @Published var completedAudio: AVPlayer?
    @Published private(set) var voices = VoiceLibrary()
    @Published private(set) var monitoring = false
    @Published private(set) var walkiePlaying = false
    @Published var quickShare: SharePayload?
    private(set) var settings = Settings()
    private var capture: URL?
    private var mounted = false
    private var validWorkspace = false
    private var operation: Task<Void, Never>?
    private var token: UUID?
    private var videoClock: Task<Void, Never>?
    private var videoEnd: AnyCancellable?
    private var interruptedPreview = false
    private var interruptedResult = false
    private var subscriptions: Set<AnyCancellable> = []
    private var previewStage: URL?
    private var previewSettings: Settings?
    private var transient: (folder: URL, mode: CaptureMode)?
    private var requestedCapture: UUID?
    private var walkieEnd: AnyCancellable?
    private var walkieStage: URL?
    private var voiceRecordingName = ""
    private var consentPlayer: AVAudioPlayer?
    private var pendingConsent: (folder: URL, proof: VoiceConsent)?
    private var consentGeneration = UUID()
    private var processingVoiceCapture = false
    @Published private(set) var consentVerified = false

    enum CaptureMode: Equatable {
        case consent, reference, walkie
        var panel: Panel { self == .walkie ? .walkie : .voices }
    }
    enum ShareMode: Equatable { case wechat, portrait(String) }

    init() {
        audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        live.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        purchases.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        audio.finished = { [weak self] in
            guard let self else { return }
            if transient != nil { finishCapture() }
            else { stopRecording() }
        }
        audio.interruption = { [weak self] began, resume in self?.interruption(began: began, resume: resume) }
        audio.routeChanged = { [weak self] unplugged in self?.routeChanged(unplugged: unplugged) }
        live.failed = { [weak self] error in self?.pausePreview(); self?.display(error) }
    }

    var working: Bool { token != nil }
    var selected: Settings { draft?.settings ?? settings }
    var sound: Sound { original ? Sound() : selected.sound }
    var previewing: Bool { player == nil ? live.playing : videoPlaying }
    var position: Double { player == nil ? live.fraction : videoFraction }
    var pendingVideoAudio: Bool { draft?.video == true && (selected.style != nil || selected.sound.rate != 1) }
    var hasConvertedVoicePreview: Bool { previewStage != nil && selected.style != nil && previewSettings == selected }
    var canCreateVoice: Bool { purchases.hasPro || !voices.trialUsed }
    var recordingConsent: Bool { transient?.mode == .consent && audio.recording }
    var availableVoices: [VoiceStyle] { voices.styles.filter(hasConsent) }
    var recentVoices: [Settings] { voices.recent.filter { $0.style.map(hasConsent) ?? true } }

    func openPrivacy() {
        guard validWorkspace, !working, !audio.recording, !recordingPermissionPending else { return }
        clearPlayback()
        page = .privacy
    }

    func canProtect(_ clip: UUID) -> Bool {
        ledger.canProtect(clip, hasPro: purchases.hasPro)
    }

    func savePrivateExport(_ clip: UUID, from staged: URL, info: MediaInfo) throws -> URL {
        var next = ledger
        guard next.commitPrivateClip(clip, hasPro: purchases.hasPro) else { throw MediaFailure.invalid }
        let record = ExportRecord(id: UUID(), draftID: clip, title: L.t("privacy.filename"),
                                  settings: Settings(effect: .robot), duration: info.duration,
                                  video: false, cover: false, usedPreview: false, date: Date(),
                                  wave: info.wave, privateAudio: true)
        _ = next.commit(record, playable: true)
        guard next.exports.last?.id == record.id else { throw MediaFailure.render }
        try workspace.putResult(from: staged, record: record, ledger: next)
        ledger = next
        return workspace.result(record)
    }

    func recordWithVoice(_ style: VoiceStyle) {
        guard hasConsent(style), !working, !audio.recording else { return }
        home()
        selectVoice(Settings(style: style))
        Task { await startRecording() }
    }

    func hasConsent(_ style: VoiceStyle) -> Bool {
        style.consent != nil && FileManager.default.fileExists(atPath: workspace.voiceConsent(style).path)
    }

    func start() async {
        guard !mounted else { return }
        mounted = true
        do {
            try workspace.prepare()
            drafts = try workspace.listDrafts()
            ledger = try workspace.loadLedger()
            presets = try workspace.loadPresets()
            voices = try workspace.loadVoices()
            settings = recentVoices.first ?? Settings()
            let storedOrder = try workspace.loadMerge()
            var seen: Set<UUID> = []
            mergeOrder = storedOrder.filter { id in drafts.contains { $0.id == id && !$0.video } && seen.insert(id).inserted }
            try workspace.removeUnregisteredExports(ledger)
            validWorkspace = true
            recordDay()
        } catch { display(error) }
        let seen = workspace.root.appendingPathComponent("seen-offer")
        if validWorkspace, !FileManager.default.fileExists(atPath: seen.path) {
            do {
                try Data().write(to: seen, options: .atomic)
                if !Launch.skipFirstPaywall, !Launch.freePeriod { panel = .paywall }
            } catch { display(error) }
        }
        await purchases.start()
        if purchases.hasPro, panel == .paywall { panel = nil }
        if !Launch.seed, let takes = try? workspace.pendingTakes(), !takes.isEmpty {
            for stage in takes {
                do {
                    let info = try workspace.recoverTake(in: stage)
                    try addDraft(stage, title: L.f("home.recording", drafts.count + 1), info: info,
                                 picture: nil, open: false)
                    notice = L.t("record.interrupted")
                } catch { display(error) }
            }
        }
        if Launch.shotHome, drafts.isEmpty { importSample(showEditor: false) }
        if Launch.shotEditor {
            if let audio = drafts.first(where: { !$0.video }) { open(audio) }
            else { importSample() }
        }
        if Launch.shotVideo { importSample(video: true) }
    }

    func recordDay() {
        guard validWorkspace else { return }
        var next = ledger
        next.recordDay(Date())
        guard next.days != ledger.days else { return }
        do { try workspace.saveLedger(next); ledger = next } catch { display(error) }
    }

    func rating() -> Bool {
        guard validWorkspace, page == .home, panel == nil, !working, !audio.recording,
              !recordingPermissionPending, notice == nil, !Launch.seed,
              let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return false }
        var next = ledger
        guard next.requestRating(version: version, now: Date()) else { return false }
        do { try workspace.saveLedger(next); ledger = next; return true }
        catch { display(error); return false }
    }

    func startRecording() async {
        guard validWorkspace, !working, !audio.recording, !recordingPermissionPending else { return }
        micDenied = false
        notice = nil
        recordingPermissionPending = true
        defer { recordingPermissionPending = false }
        if !Launch.seed, !(await AVAudioApplication.requestRecordPermission()) {
            micDenied = true
            return
        }
        do {
            let stage = try workspace.stage(recording: true)
            do {
                let target = stage.appendingPathComponent("take.caf")
                if Launch.seed {
                    if try !ReviewFixture.copySpeech("new-line", to: target) { try Fixture.audio(target) }
                } else {
                    try MediaIO.space(at: workspace.work, required: 170_000_000)
                    try audio.start(target)
                }
                capture = stage
                if Launch.seed { stopRecording() }
            } catch { workspace.discard(stage); throw error }
        } catch { display(error); audio.deactivate() }
    }

    func stopRecording(interrupted: Bool = false) {
        guard let stage = capture else { return }
        capture = nil
        audio.stop()
        audio.deactivate()
        run { [self] update in
            let info = try workspace.recoverTake(in: stage)
            update(1)
            try addDraft(stage, title: L.f("home.recording", drafts.count + 1), info: info, picture: nil)
            if interrupted { notice = L.t("record.interrupted") }
        }
    }

    func importOne(_ source: URL, video: Bool, removeOriginal: Bool = false) {
        guard validWorkspace, !working, !audio.recording, !recordingPermissionPending else {
            if removeOriginal { workspace.discard(source.deletingLastPathComponent()) }
            return
        }
        if video && !purchases.hasPro {
            if removeOriginal { workspace.discard(source.deletingLastPathComponent()) }
            panel = .paywall
            return
        }
        let name = source.deletingPathExtension().lastPathComponent
        run { [self] update in
            defer { if removeOriginal { workspace.discard(source.deletingLastPathComponent()) } }
            let stage = try workspace.stage()
            defer { workspace.discard(stage) }
            let output = stage.appendingPathComponent("audio.caf")
            var picture: String?
            let info: MediaInfo
            if video {
                let file = "picture." + (source.pathExtension.isEmpty ? "mov" : source.pathExtension)
                picture = file
                let videoURL = stage.appendingPathComponent(file)
                let scratch = stage.appendingPathComponent("decode.m4a")
                info = try await background {
                    try await MediaIO.importVideo(source, picture: videoURL, audio: output, scratch: scratch, progress: update)
                }
                workspace.discard(scratch)
            } else {
                info = try await background { try MediaIO.importAudio(source, to: output, progress: update) }
            }
            try addDraft(stage, title: name.isEmpty ? L.t("editor.title") : name, info: info, picture: picture)
        }
    }

    func importText(_ text: String, share: Bool) {
        guard validWorkspace, !working, !audio.recording else { return }
        let value = selected
        if share && !allowsExport(value, video: false) { panel = .paywall; return }
        pausePreview(stopEngine: true)
        run { [self] update in
            let folder = try workspace.stage()
            defer { workspace.discard(folder) }
            let url = folder.appendingPathComponent("audio.caf")
            do {
                if Launch.seed { try Fixture.audio(url) }
                else { try await Speech.synthesize(text, to: url) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                notice = L.t("text.failed")
                return
            }
            try Task.checkCancellation()
            let info = try await background { try MediaIO.inspect(url) }
            let item = try addDraft(folder, title: L.t("text.fileName"), info: info, picture: nil,
                                    open: false, initial: value, caption: text)
            if share {
                let record = try await renderExport(item, endCard: false, progress: update)
                draft = item
                showResult(record)
                quickShare = mediaShare(record)
            } else { open(item) }
        }
    }

    func importSample(video: Bool = false, showEditor: Bool = true) {
        guard Launch.seed, validWorkspace, !working else { return }
        run { [self] update in
            let stage = try workspace.stage()
            defer { workspace.discard(stage) }
            let info = try await background {
                if video { return try await Fixture.video(stage) }
                let url = stage.appendingPathComponent("audio.caf")
                try Fixture.audio(url)
                return try MediaIO.inspect(url)
            }
            update(1)
            try addDraft(stage, title: L.t(video ? "seed.video" : "seed.recording"), info: info,
                         picture: video ? "picture.mp4" : nil, open: showEditor)
        }
    }

    func previewMerge(_ item: Draft) {
        do {
            try audio.playCategory()
            completedAudio?.pause()
            let clip = AVPlayer(url: workspace.audio(item))
            completedAudio = clip
            clip.play()
        } catch { display(error) }
    }

    func saveMergeOrder(_ ids: [UUID]) {
        do { try workspace.saveMerge(ids); mergeOrder = ids }
        catch { display(error) }
    }

    func appendMergeDraft(_ draft: Draft) {
        guard !mergeOrder.contains(draft.id) else { return }
        saveMergeOrder(mergeOrder + [draft.id])
    }

    func importMergeFiles(_ urls: [URL]) {
        guard purchases.hasPro, !working, !urls.isEmpty else { return }
        run { [self] update in
            for (index, url) in urls.enumerated() {
                let stage = try workspace.stage()
                defer { workspace.discard(stage) }
                let output = stage.appendingPathComponent("audio.caf")
                let info = try await background {
                    try MediaIO.importAudio(url, to: output) { update((Double(index) + $0) / Double(urls.count)) }
                }
                let item = try addDraft(stage, title: url.deletingPathExtension().lastPathComponent,
                                        info: info, picture: nil, open: false)
                appendMergeDraft(item)
            }
        }
    }

    func merge(_ items: [Draft]) {
        guard purchases.hasPro else { panel = .paywall; return }
        guard items.count >= 2, !working else { return }
        let copies = items.map(workspace.audio)
        completedAudio?.pause()
        run { [self] update in
            let stage = try workspace.stage()
            defer { workspace.discard(stage) }
            let output = stage.appendingPathComponent("audio.caf")
            let info = try await background { try MediaIO.join(copies, to: output, progress: update) }
            var elapsed = 0.0
            let joins = items.dropLast().map { item in
                elapsed += item.duration
                return elapsed
            }
            try addDraft(stage, title: L.t("merge.title"), info: info, picture: nil, joins: joins)
        }
    }

    @discardableResult
    private func addDraft(_ folder: URL, title: String, info: MediaInfo, picture: String?, open shouldOpen: Bool = true,
                          joins: [Double]? = nil, initial value: Settings? = nil, caption: String? = nil) throws -> Draft {
        try Task.checkCancellation()
        let initial = value ?? (shouldOpen ? settings : Settings())
        let item = Draft(id: UUID(), title: title, duration: info.duration, wave: info.wave,
                         picture: picture, date: Date(), settings: initial, joins: joins, caption: caption)
        try workspace.add(item, stage: folder)
        drafts.insert(item, at: 0)
        if shouldOpen { open(item) }
        return item
    }

    func open(_ item: Draft) {
        var item = item
        let needsConsent = item.settings.style.map { !hasConsent($0) } ?? false
        if needsConsent { item.settings.style = nil }
        clearPlayback()
        panel = nil
        notice = needsConsent ? L.t("voice.consent.required") : nil
        cover = false
        original = false
        draft = item
        settings = item.settings
        page = .editor
        if let picture = workspace.picture(item) {
            let video = AVPlayer(url: picture)
            video.isMuted = true
            video.automaticallyWaitsToMinimizeStalling = false
            player = video
            videoEnd = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: video.currentItem)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in
                    self?.pausePreview()
                    self?.videoFraction = 1
                }
        }
        do {
            try audio.playCategory()
            try live.prepare(workspace.audio(item), sound: item.settings.style == nil ? item.settings.sound : Sound())
            try live.warm()
        } catch { display(error) }
    }

    func home() {
        clearPlayback()
        notice = nil
        page = .home
        draft = nil
        result = nil
        milestone = nil
        panel = nil
        audio.deactivate()
    }

    func useOnHome(_ effect: Effect) {
        useOnHome(Settings(effect: effect))
    }

    func useOnHome(_ value: Settings) {
        guard value.style.map(hasConsent) ?? true else { return }
        if let latest = drafts.first(where: { !$0.video }) {
            open(latest)
            selectVoice(value)
        } else {
            settings = value
            remember(value)
            Task { await startRecording() }
        }
    }

    func remove(_ item: Draft) {
        do {
            try workspace.delete(item)
            drafts.removeAll { $0.id == item.id }
            if mergeOrder.contains(item.id) { saveMergeOrder(mergeOrder.filter { $0 != item.id }) }
            panel = nil
        } catch { display(error) }
    }

    func select(_ effect: Effect) {
        if selected.style == nil, selected.effect == effect, !original, previewing {
            pausePreview()
            return
        }
        original = false
        var new = selected
        new.effect = effect
        new.style = nil
        selectVoice(new)
    }

    func compare() {
        guard draft != nil else { return }
        original.toggle()
        play()
    }

    func togglePlayback() {
        if previewing { pausePreview() } else { play() }
    }

    func seek(_ position: Double) {
        if previewing { play(at: position) }
        else {
            if let player, let draft {
                videoFraction = position
                player.seek(to: CMTime(seconds: position * draft.duration, preferredTimescale: 600))
            } else { live.seek(position) }
        }
    }

    func play(at position: Double? = nil) {
        guard let draft else { return }
        if !original, let style = draft.settings.style, previewSettings != draft.settings {
            prepareStylePreview(draft, style: style, position: position ?? self.position)
            return
        }
        do {
            try audio.playCategory()
            let target = position ?? self.position
            let restoreSource = (original || draft.settings.style == nil) && previewSettings != nil
            if restoreSource {
                let stage = previewStage
                try live.prepare(workspace.audio(draft), sound: Sound())
                previewStage = nil
                previewSettings = nil
                if let stage { workspace.discard(stage) }
            }
            if let player { playVideo(player, item: draft, at: target) }
            else { try live.play(soundForPreview, at: restoreSource ? target : position) }
            if !original { remember(draft.settings) }
        } catch { display(error) }
    }

    private var soundForPreview: Sound { previewSettings != nil ? Sound() : sound }

    private func playVideo(_ player: AVPlayer, item: Draft, at fraction: Double) {
        pausePreview()
        let start = fraction >= 0.997 ? 0 : fraction
        let elapsed = start * item.duration
        let time = CMTime(seconds: elapsed, preferredTimescale: 600)
        let sound = self.soundForPreview
        videoFraction = start
        videoPlaying = true
        videoClock = Task { [weak self] in
            let success = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            guard let self, !Task.isCancelled else { return }
            guard success else { self.pausePreview(); return }
            let host = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(value: 45, timescale: 1000)
            let audioFraction = elapsed * Double(sound.rate) / max(0.001, self.live.sourceDuration)
            do {
                if audioFraction < 0.997 {
                    try self.live.play(sound, at: audioFraction, hostTime: AVAudioTime.hostTime(forSeconds: host.seconds))
                }
                player.setRate(1, time: time, atHostTime: host)
            } catch {
                self.pausePreview()
                self.display(error)
                return
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                let current = player.currentTime().seconds
                if current.isFinite { self.videoFraction = min(1, max(0, current / item.duration)) }
            }
        }
    }

    func update(_ settings: Settings, audition: Bool = false) {
        guard settings.valid, var item = draft, item.settings != settings else { return }
        guard settings.style.map(hasConsent) ?? true else { return }
        item.settings = settings
        do {
            try workspace.save(item)
            draft = item
            self.settings = settings
            if let index = drafts.firstIndex(where: { $0.id == item.id }) { drafts[index] = item }
            if audition {
                remember(settings)
                original = false
                play()
            }
        } catch { display(error) }
    }

    func loadPreset(_ value: Settings) {
        guard value.style.map(hasConsent) ?? true else { display(ConsentFailure.required); return }
        guard !value.customized || purchases.hasPro else { panel = .paywall; return }
        panel = nil
        if draft != nil {
            update(value)
            original = false
            play()
        }
        else { settings = value; notice = L.t("code.ready") }
        remember(value)
    }

    func savePreset() {
        guard purchases.hasPro else { panel = .paywall; return }
        guard selected.style == nil else { notice = L.t("voice.useFile"); return }
        guard !presets.contains(where: { $0.settings == selected }) else { return }
        var next = presets
        next.insert(SavedPreset(id: UUID(), settings: selected), at: 0)
        do { try workspace.savePresets(next); presets = next; notice = L.t("code.saved") }
        catch { display(error) }
    }

    func copyPreset(_ value: Settings) {
        guard purchases.hasPro else { panel = .paywall; return }
        guard value.style == nil else { notice = L.t("voice.useFile"); return }
        UIPasteboard.general.string = PresetCode.encode(value)
        notice = L.t("code.copied")
    }

    func export(share mode: ShareMode? = nil) {
        guard let draft, !working else { return }
        let artwork = cover
        let existing = ledger.exports.last {
            $0.draftID == draft.id && $0.settings == draft.settings && $0.cover == artwork
                && (draft.settings.style == nil || $0.voiceEngineVersion == VoiceEmbedding.currentVersion)
                && ($0.settings.style == nil || $0.aiVoiceMarked == true)
                && FileManager.default.fileExists(atPath: workspace.result($0).path)
        }
        guard allowsExport(draft.settings, video: draft.video) || (mode != nil && existing != nil) else {
            panel = .paywall
            return
        }
        if let existing, mode == nil {
            showResult(existing)
            return
        }
        pausePreview(stopEngine: true)
        run { [self] update in
            let record: ExportRecord
            if let existing { record = existing }
            else {
                record = try await renderExport(draft, endCard: artwork) { update($0 * (mode == nil ? 1 : 0.55)) }
            }
            if let mode {
                let rendered = try await makeShare(record, mode: mode) { update(0.55 + $0 * 0.45) }
                showResult(record, milestone: milestone)
                quickShare = rendered
            } else { showResult(record, milestone: milestone) }
        }
    }

    private func allowsExport(_ value: Settings, video: Bool) -> Bool {
        purchases.hasPro || (!video && !value.customized && (!value.premium || ledger.remaining(value.effect) == 1))
    }

    private func renderExport(_ draft: Draft, endCard artwork: Bool,
                              progress update: @escaping @Sendable (Double) -> Void) async throws -> ExportRecord {
        let stage = try workspace.stage()
        defer { workspace.discard(stage) }
        let settings = draft.settings
        let aiVoice = settings.style != nil
        let renderSettings = try await settingsForOfflineRender(settings)
        let usesPreview = settings.premium && !purchases.hasPro
        let source = workspace.audio(draft)
        let picture = workspace.picture(draft)
        let cardImage = draft.video && artwork ? try makeArtwork(for: draft).raster().cgImage : nil
        let final = stage.appendingPathComponent(draft.video ? "output.mp4" : "output.m4a")
        let duration = try await background {
            try MediaIO.space(at: stage, required: Int64(draft.duration * (draft.video ? 3_000_000 : 650_000)) + 8_000_000)
            let m4a = draft.video ? stage.appendingPathComponent("output.m4a") : final
            let expectedAudio = try AudioDSP.render(source, into: m4a, settings: renderSettings) {
                update(0.12 + $0 * (draft.video ? 0.38 : 0.82))
            }
            if aiVoice, picture == nil { try await AIVoiceExport.markM4A(m4a) }
            var expected = expectedAudio
            if let picture {
                var card: URL?
                if let cardImage {
                    let url = stage.appendingPathComponent("end-card.mp4")
                    try await StillVideo.write(cardImage, to: url, seconds: 1.8,
                                               width: cardImage.width / 2 * 2, height: cardImage.height / 2 * 2)
                    card = url
                }
                expected = try await MediaIO.exportVideo(source: picture, audio: m4a, card: card, output: final, aiVoice: aiVoice) {
                    update(0.52 + $0 * 0.43)
                }
            }
            return try await MediaIO.validate(final, expected: expected, video: draft.video)
        }
        try Task.checkCancellation()
        let record = ExportRecord(id: UUID(), draftID: draft.id, title: draft.title, settings: settings, duration: duration,
                                  video: draft.video, cover: artwork, usedPreview: usesPreview, date: Date(),
                                  wave: draft.wave, caption: draft.caption,
                                  voiceEngineVersion: aiVoice ? VoiceEmbedding.currentVersion : nil,
                                  aiVoiceMarked: aiVoice ? true : nil)
        var next = ledger
        let award = next.commit(record, playable: true)
        guard next.exports.last?.id == record.id else { throw MediaFailure.render }
        try workspace.putResult(from: final, record: record, ledger: next)
        ledger = next
        milestone = award
        remember(settings)
        return record
    }

    private func showResult(_ record: ExportRecord, milestone award: Int? = nil) {
        pausePreview(stopEngine: true)
        completedAudio?.pause()
        completedAudio = nil
        result = record
        milestone = award
        page = .result
    }

    var savedOutputs: [ExportRecord] {
        ledger.exports.reversed().filter {
            ($0.settings.style == nil || $0.aiVoiceMarked == true)
                && FileManager.default.fileExists(atPath: workspace.result($0).path)
        }
    }

    func openSavedResult(_ record: ExportRecord) {
        guard record.settings.style == nil || record.aiVoiceMarked == true else { return }
        clearPlayback()
        draft = drafts.first { $0.id == record.draftID }
        notice = nil
        panel = nil
        showResult(record)
    }

    func dismissMilestone() { milestone = nil }
    func resultURL(_ record: ExportRecord) -> URL { workspace.result(record) }

    func mediaShare(_ record: ExportRecord) -> SharePayload {
        var items: [Any] = [resultURL(record)]
        if let label = record.shareLabel { items.append(label) }
        return SharePayload(items: items)
    }

    func preparePCM(_ record: ExportRecord, format: AIVoiceExport.PCMFormat) async throws -> URL {
        guard !record.video, record.aiVoiceMarked == true else { throw MediaFailure.invalid }
        let folder = try workspace.stage()
        let output = folder.appendingPathComponent("VoiceChanger").appendingPathExtension(format.rawValue)
        let source = resultURL(record)
        do {
            try await background {
                try AIVoiceExport.writePCM(source, to: output, format: format)
                _ = try await MediaIO.validate(output, expected: record.duration, video: false)
            }
            try Task.checkCancellation()
            return output
        } catch {
            workspace.discard(folder)
            throw error
        }
    }

    func playResult(_ record: ExportRecord) {
        consentPlayer?.stop()
        do {
            try audio.playCategory()
            if let player = completedAudio {
                if player.rate != 0 { player.pause(); return }
                if let duration = player.currentItem?.duration.seconds,
                   duration.isFinite, player.currentTime().seconds >= duration - 0.1 { player.seek(to: .zero) }
                player.play()
            } else {
                let player = AVPlayer(url: resultURL(record))
                completedAudio = player
                player.play()
            }
        } catch { display(error) }
    }

    func saveToPhotos(_ record: ExportRecord) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { display(MediaFailure.photos); return }
        let url = resultURL(record)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            notice = L.t("result.photosSaved")
        } catch { display(error) }
    }

    func makeArtwork(for draft: Draft) -> ShareArtwork {
        ShareArtwork(title: draft.title, detail: artworkDetail(draft.settings, duration: draft.duration),
                     image: draft.settings.image, wave: draft.wave)
    }

    func makeArtwork(for record: ExportRecord) -> ShareArtwork {
        ShareArtwork(title: record.title, detail: artworkDetail(record.settings, duration: record.duration),
                     image: record.settings.image, wave: record.wave ?? draft?.wave ?? [])
    }

    private func artworkDetail(_ settings: Settings, duration: Double) -> String {
        let detail = "\(settings.name) · \(L.time(duration))"
        return settings.style == nil ? detail : "\(L.t("voice.aiLabel"))\n\(detail)"
    }

    func shareImage(_ artwork: ShareArtwork) throws -> URL {
        let stage = try workspace.stage()
        let url = stage.appendingPathComponent("VoiceChanger.png")
        do {
            guard let bytes = try artwork.raster().pngData() else { throw MediaFailure.render }
            try bytes.write(to: url, options: .atomic)
            return url
        } catch { workspace.discard(stage); throw error }
    }

    func cleanupShare(_ file: URL) { workspace.discard(file.deletingLastPathComponent()) }

    func cancel() { operation?.cancel() }

    private func run(_ task: @escaping (@escaping @Sendable (Double) -> Void) async throws -> Void) {
        guard !working else { return }
        let current = UUID()
        token = current
        progress = 0
        notice = nil
        operation = Task { [self] in
            let update: @Sendable (Double) -> Void = { [weak self] amount in
                Task { @MainActor [weak self] in
                    guard let self, token == current, let progress, amount - progress >= 0.012 || amount == 1 else { return }
                    self.progress = min(1, max(progress, amount))
                }
            }
            defer { token = nil; progress = nil; operation = nil }
            do { try await task(update) }
            catch is CancellationError {}
            catch { display(error) }
        }
    }

    private func background<T: Sendable>(_ block: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated, operation: block)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func jumpToJoin(_ time: Double) {
        guard let draft else { return }
        let source = max(0, time - 0.5) / draft.duration
        play(at: sound.reversed ? max(0, 1 - (time + 0.5) / draft.duration) : source)
    }

    func pausePreview(stopEngine: Bool = false) {
        videoClock?.cancel()
        videoClock = nil
        videoPlaying = false
        live.pause(stopEngine: stopEngine)
        player?.pause()
    }

    private func clearPlayback() {
        consentPlayer?.stop()
        pausePreview()
        videoEnd?.cancel()
        videoEnd = nil
        videoFraction = 0
        live.clear()
        if let previewStage { workspace.discard(previewStage) }
        previewStage = nil
        previewSettings = nil
        player?.pause()
        player = nil
        completedAudio?.pause()
        completedAudio = nil
    }

    private func routeChanged(unplugged: Bool) {
        if unplugged { consentPlayer?.stop() }
        if monitoring {
            if unplugged || !microphone.hasHeadphones { stopMonitoring(); notice = L.t("live.headphones") }
            return
        }
        if audio.recording {
            if unplugged {
                if transient != nil {
                    cancelCapture()
                    cancelVoiceCapture()
                    notice = L.t("record.interrupted")
                }
                else { stopRecording(interrupted: true) }
            }
            return
        } else if unplugged, consentVerified || processingVoiceCapture {
            cancelVoiceCapture()
            notice = L.t("record.interrupted")
        }
        let resume = previewing && !unplugged
        completedAudio?.pause()
        pausePreview(stopEngine: true)
        if resume { play() }
    }

    private func interruption(began: Bool, resume: Bool) {
        if began {
            consentPlayer?.stop()
            stopMonitoring()
            stopWalkiePlayback()
            interruptedPreview = page == .editor && previewing
            interruptedResult = page == .result && (completedAudio?.rate ?? 0) > 0
            completedAudio?.pause()
            pausePreview(stopEngine: true)
            if transient != nil || consentVerified || processingVoiceCapture {
                cancelCapture()
                cancelVoiceCapture()
                notice = L.t("record.interrupted")
            }
            else if audio.recording { stopRecording(interrupted: true) }
        } else {
            if resume, interruptedPreview, page == .editor, panel == nil { play() }
            if resume, interruptedResult, page == .result, let result { playResult(result) }
            interruptedPreview = false
            interruptedResult = false
        }
    }

    func display(_ failure: Error) {
        let detail = failure as NSError
        if detail.domain == NSCocoaErrorDomain && detail.code == NSFileWriteOutOfSpaceError {
            notice = L.t("error.space")
        } else {
            notice = (failure as? MediaFailure)?.localizedDescription ?? (failure as? VoiceFailure)?.localizedDescription
                ?? (failure as? ConsentFailure)?.localizedDescription
                ?? L.t("error.operation")
        }
    }
}

extension AppModel {
    func selectVoice(_ value: Settings) {
        guard value.valid, !working, !audio.recording else { return }
        guard value.style.map(hasConsent) ?? true else { return }
        original = false
        if draft != nil {
            update(value)
            if selected == value { play() }
        } else {
            settings = value
        }
        remember(value)
    }

    private func remember(_ value: Settings) {
        guard validWorkspace else { return }
        var next = voices
        var current = value
        if let id = value.style?.id, let stored = voices.styles.first(where: { $0.id == id }) {
            current.style = stored
        }
        next.use(current)
        guard next.recent != voices.recent else { return }
        do { try workspace.saveVoices(next); voices = next }
        catch { display(error) }
    }

    private func styleForOfflineUse(_ style: VoiceStyle) async throws -> VoiceStyle {
        var current = voices.styles.first(where: { $0.id == style.id }) ?? style
        guard hasConsent(current) else { throw ConsentFailure.required }
        guard current.embedding == nil else { return current }
        let preview = workspace.voicePreview(current)
        current.embedding = try await background {
            let embedding = try? VoiceEngine.shared.enroll(VoiceEngine.read(preview, limit: VoiceMatch.referenceLimit))
            try Task.checkCancellation()
            return embedding
        }
        try Task.checkCancellation()
        var next = voices
        if next.storeEmbedding(from: current), (try? workspace.saveVoices(next)) != nil { voices = next }
        return current
    }

    private func settingsForOfflineRender(_ settings: Settings) async throws -> Settings {
        guard let style = settings.style else { return settings }
        var prepared = settings
        prepared.style = try await styleForOfflineUse(style)
        return prepared
    }

    private func prepareStylePreview(_ item: Draft, style: VoiceStyle, position: Double) {
        pausePreview(stopEngine: true)
        run { [self] update in
            let stage = try workspace.stage()
            var retained = false
            defer { if !retained { workspace.discard(stage) } }
            let source = workspace.audio(item)
            let file = stage.appendingPathComponent("preview.m4a")
            let settings = item.settings
            let renderSettings = try await settingsForOfflineRender(settings)
            _ = try await background { try AudioDSP.render(source, into: file, settings: renderSettings, progress: update) }
            try Task.checkCancellation()
            guard draft?.id == item.id, selected.style == style, selected == settings, !original else { return }
            try audio.playCategory()
            let previous = previewStage
            try live.prepare(file, sound: Sound())
            previewStage = stage
            previewSettings = settings
            retained = true
            if let previous { workspace.discard(previous) }
            if let player { playVideo(player, item: item, at: position) }
            else { try live.play(Sound(), at: position) }
            remember(settings)
        }
    }

    func startCapture(_ mode: CaptureMode, name: String = "") async {
        guard validWorkspace, !working, !audio.recording, !recordingPermissionPending,
              transient == nil, panel == mode.panel else { return }
        if mode != .walkie, !canCreateVoice { panel = .paywall; return }
        if mode == .reference, pendingConsent == nil { display(ConsentFailure.required); return }
        if mode == .consent { cancelVoiceCapture() }
        let id = UUID()
        requestedCapture = id
        recordingPermissionPending = true
        defer {
            if requestedCapture == id { requestedCapture = nil }
            recordingPermissionPending = false
        }
        let allowed = Launch.seed ? true : await AVAudioApplication.requestRecordPermission()
        guard requestedCapture == id, panel == mode.panel else { return }
        guard allowed else { display(MediaFailure.permission); return }
        if mode == .consent, !Launch.seed {
            let authorized = await ConsentRecognition.authorized()
            guard requestedCapture == id, panel == mode.panel else { return }
            guard authorized else { display(ConsentFailure.permission); return }
        }
        notice = nil
        pausePreview(stopEngine: true)
        stopWalkiePlayback()
        consentPlayer?.stop()
        completedAudio?.pause()
        do {
            let folder: URL
            if mode == .reference {
                guard let pendingConsent else { throw ConsentFailure.required }
                folder = pendingConsent.folder
            } else { folder = try workspace.stage() }
            let file = folder.appendingPathComponent(mode == .consent ? "consent.caf" : "take.caf")
            do {
                if Launch.seed {
                    let hasSpeech: Bool
                    switch mode {
                    case .consent where ConsentRecognition.locale == "en-US":
                        hasSpeech = try ReviewFixture.copySpeech("consent", to: file)
                    case .reference:
                        hasSpeech = try ReviewFixture.copySpeech("reference", to: file)
                    default:
                        hasSpeech = false
                    }
                    if !hasSpeech { try Fixture.audio(file, seconds: 2) }
                }
                else {
                    let limit: Double
                    switch mode {
                    case .consent: limit = ConsentRecognition.recordingLimit
                    case .reference: limit = VoiceMatch.referenceRecordingLimit
                    case .walkie: limit = 20
                    }
                    try audio.start(file, limit: limit)
                }
                transient = (folder, mode)
                voiceRecordingName = name
                if Launch.seed && mode != .walkie { finishCapture() }
            } catch {
                workspace.discard(folder)
                if mode == .reference { cancelVoiceCapture() }
                audio.deactivate()
                throw error
            }
        } catch { display(error) }
    }

    func releaseWalkie() {
        if transient?.mode == .walkie { finishCapture() }
        else { requestedCapture = nil }
    }

    func stopReference() {
        if transient?.mode == .reference { finishCapture() }
    }

    func stopConsent() {
        if transient?.mode == .consent { finishCapture() }
    }

    private func cancelVoiceCapture() {
        consentGeneration = UUID()
        if requestedCapture != nil, panel == .voices { requestedCapture = nil }
        if let pendingConsent { workspace.discard(pendingConsent.folder) }
        pendingConsent = nil
        consentVerified = false
        if processingVoiceCapture { cancel() }
    }

    private func finishCapture() {
        guard let take = transient else { return }
        transient = nil
        audio.stop()
        audio.deactivate()
        guard !working else { workspace.discard(take.folder); return }
        let input = take.folder.appendingPathComponent("take.caf")
        let name = voiceRecordingName
        let value = selected
        let generation = consentGeneration
        let proof = pendingConsent?.proof
        let capturedAt = Date()
        if take.mode == .reference {
            pendingConsent = nil
            consentVerified = false
        }
        processingVoiceCapture = take.mode != .walkie
        run { [self] update in
            var retained = false
            defer {
                processingVoiceCapture = false
                if !retained { workspace.discard(take.folder) }
            }
            switch take.mode {
            case .consent:
                let locale = ConsentRecognition.locale
                if !Launch.seed {
                    try await ConsentRecognition.verify(take.folder.appendingPathComponent("consent.caf"),
                                                        statement: L.t("voice.consent.statement"), locale: locale)
                }
                try Task.checkCancellation()
                guard generation == consentGeneration, panel == .voices else { return }
                pendingConsent = (take.folder, VoiceConsent(date: capturedAt, locale: locale))
                consentVerified = true
                retained = true
            case .reference:
                guard let proof, generation == consentGeneration, panel == .voices else { return }
                try await createVoice(input, name: name, folder: take.folder, proof: proof, progress: update)
            case .walkie:
                let output = take.folder.appendingPathComponent("walkie.m4a")
                let duration = try await background {
                    try AudioDSP.render(input, into: output, settings: value, allowVoiceEngine: false, progress: update)
                }
                _ = try await MediaIO.validate(output, expected: duration, video: false)
                try Task.checkCancellation()
                guard panel == .walkie else { return }
                try audio.playCategory()
                let clip = AVPlayer(url: output)
                completedAudio = clip
                walkieStage = take.folder
                retained = true
                walkiePlaying = true
                walkieEnd = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: clip.currentItem)
                    .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.stopWalkiePlayback() }
                clip.play()
                remember(value)
            }
        }
    }

    private func cancelCapture() {
        requestedCapture = nil
        guard let take = transient else { return }
        transient = nil
        audio.stop()
        audio.deactivate()
        workspace.discard(take.folder)
    }

    private func createVoice(_ source: URL, name: String, folder: URL,
                             proof: VoiceConsent, progress: @escaping @Sendable (Double) -> Void) async throws {
        let enteredName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultName = L.f("voice.defaultName", voices.styles.count + 1)
        let finalName = String((enteredName.isEmpty ? defaultName : enteredName).prefix(32))
        let style = try await background {
            let features = try VoiceMatch().profile(VoiceMatch.read(source, limit: VoiceMatch.referenceLimit))
            let embedding = try? VoiceEngine.shared.enroll(VoiceEngine.read(source, limit: VoiceMatch.referenceLimit))
            try Task.checkCancellation()
            return VoiceStyle(id: UUID(), name: finalName, features: features, embedding: embedding, consent: proof)
        }
        guard style.valid else { throw MediaFailure.invalid }
        progress(0.2)
        let sample = folder.appendingPathComponent("sample.caf")
        let preview = folder.appendingPathComponent("preview.m4a")
        if Launch.seed { try Fixture.audio(sample, seconds: 2) }
        else { try await Speech.synthesize(L.t("voice.sample"), to: sample) }
        try Task.checkCancellation()
        let duration = try await background {
            try AudioDSP.render(sample, into: preview, settings: Settings(style: style)) { progress(0.2 + $0 * 0.8) }
        }
        try await AIVoiceExport.markM4A(preview)
        _ = try await MediaIO.validate(preview, expected: duration, video: false)
        try Task.checkCancellation()
        let bytes = try Data(contentsOf: preview)
        var next = voices
        guard next.add(style, usingTrial: !purchases.hasPro) else { throw MediaFailure.invalid }
        try workspace.putVoice(style, preview: bytes, consent: folder.appendingPathComponent("consent.caf"), library: next)
        voices = next
        settings = Settings(style: style)
        notice = L.t("voice.saved")
    }

    func playVoice(_ style: VoiceStyle) {
        guard hasConsent(style) else { return }
        pausePreview(stopEngine: true)
        consentPlayer?.stop()
        do {
            try audio.playCategory()
            completedAudio?.pause()
            let clip = AVPlayer(url: workspace.voicePreview(style))
            completedAudio = clip
            clip.play()
        } catch { display(error) }
    }

    func shareVoice(_ style: VoiceStyle) {
        guard !working, hasConsent(style) else { return }
        consentPlayer?.stop()
        completedAudio?.pause()
        quickShare = SharePayload(items: [workspace.voicePreview(style), ShareLink.url,
                                          L.t("voice.aiLabel") + "\n" + ShareLink.tags])
    }

    func playConsent(_ style: VoiceStyle) {
        guard hasConsent(style), !audio.recording else { return }
        if consentPlayer?.isPlaying == true, consentPlayer?.url == workspace.voiceConsent(style) {
            consentPlayer?.stop()
            return
        }
        completedAudio?.pause()
        pausePreview(stopEngine: true)
        consentPlayer?.stop()
        do {
            try audio.playCategory()
            let player = try AVAudioPlayer(contentsOf: workspace.voiceConsent(style))
            guard player.play() else { throw MediaFailure.invalid }
            consentPlayer = player
        } catch { display(error) }
    }

    func toggleMonitoring() async {
        if monitoring { stopMonitoring(); return }
        guard purchases.hasPro else { panel = .paywall; return }
        guard panel == .live, !working, !audio.recording, !recordingPermissionPending else { return }
        let value = selected
        guard MicrophoneMonitor.supported(value) else { display(VoiceFailure.liveUnsupported); return }
        recordingPermissionPending = true
        defer { recordingPermissionPending = false }
        let allowed = Launch.seed ? true : await AVAudioApplication.requestRecordPermission()
        guard panel == .live else { return }
        guard allowed else { display(MediaFailure.permission); return }
        pausePreview(stopEngine: true)
        completedAudio?.pause()
        do {
            if !Launch.seed { try microphone.start(value) }
            monitoring = true
            notice = nil
            remember(value)
        } catch { display(error) }
    }

    func stopMonitoring() {
        guard monitoring else { return }
        if !Launch.seed { microphone.stop() }
        monitoring = false
    }

    private func stopWalkiePlayback() {
        walkieEnd?.cancel()
        walkieEnd = nil
        guard let stage = walkieStage else { return }
        completedAudio?.pause()
        completedAudio = nil
        workspace.discard(stage)
        walkieStage = nil
        walkiePlaying = false
    }

    func leaveMode(_ mode: Panel) {
        switch mode {
        case .voices:
            if let transient, transient.mode != .walkie { cancelCapture() }
            requestedCapture = nil
            cancelVoiceCapture()
            consentPlayer?.stop()
            completedAudio?.pause()
        case .live: stopMonitoring()
        case .walkie:
            cancelCapture()
            stopWalkiePlayback()
        default: break
        }
    }

    func leaveForeground() {
        stopMonitoring()
        stopWalkiePlayback()
        cancelCapture()
        cancelVoiceCapture()
        consentPlayer?.stop()
    }

    func shareResult(_ record: ExportRecord, mode: ShareMode) {
        guard !working else { return }
        completedAudio?.pause()
        run { [self] update in
            quickShare = try await makeShare(record, mode: mode, progress: update)
        }
    }

    private func makeShare(_ record: ExportRecord, mode: ShareMode,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> SharePayload {
        let source = resultURL(record)
        let caption: String
        let portrait: Bool
        switch mode {
        case .wechat:
            caption = ""
            portrait = false
        case .portrait(let text):
            caption = text
            portrait = true
        }
        let folder = try workspace.stage()
        do {
            let output = folder.appendingPathComponent("VoiceChanger.mp4")
            let art = SocialVideo.artwork(title: record.effectName, image: record.settings.image,
                                          caption: caption, portrait: portrait, aiLabel: record.shareLabel)
            try await background {
                try await SocialVideo.write(source: source, folder: folder, output: output, artwork: art,
                                            portrait: portrait, progress: progress)
            }
            try Task.checkCancellation()
            var items: [Any] = [output]
            let text = [record.shareLabel, portrait ? ShareLink.tags : nil].compactMap { $0 }.joined(separator: "\n")
            if !text.isEmpty { items.append(text) }
            return SharePayload(items: items, cleanup: { [workspace] in workspace.discard(folder) })
        } catch { workspace.discard(folder); throw error }
    }
}
