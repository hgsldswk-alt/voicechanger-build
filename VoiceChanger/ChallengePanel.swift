import AVFoundation
import SwiftUI

@MainActor
final class ChallengeController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum Step: Equatable { case idle, recordingA, readyA, recordingB, scoring, result }
    enum Clip { case original, reversedA, attempt, attemptBack }

    @Published private(set) var step = Step.idle
    @Published private(set) var playing: Clip?
    @Published private(set) var result: ReverseChallenge.Result?
    @Published var party = false
    @Published var playerName = ""
    @Published private(set) var board = PartyBoard()
    @Published private(set) var remaining = ReverseChallenge.freeDaily
    @Published var failure: String?
    @Published var video = false
    @Published var share: SharePayload?
    @Published private(set) var exporting = false
    let camera = CameraRecorder()
    var movA: URL { dir.appendingPathComponent("a.mov") }
    var movB: URL { dir.appendingPathComponent("b.mov") }
    var movBrev: URL { dir.appendingPathComponent("b_rev.mp4") }
    var movOut: URL { dir.appendingPathComponent("ReverseChallenge.mp4") }

    private let dir: URL
    private var player: AVAudioPlayer?
    private var quota: ChallengeQuota
    private var autoStop: Task<Void, Never>?
    private(set) var startedAt = Date()
    private static let quotaKey = "challenge.quota"

    override init() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("challenge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        quota = (UserDefaults.standard.data(forKey: Self.quotaKey)).flatMap { try? JSONDecoder().decode(ChallengeQuota.self, from: $0) } ?? ChallengeQuota()
        super.init()
        remaining = quota.remaining()
    }

    func url(_ c: Clip) -> URL {
        dir.appendingPathComponent(["a.wav", "a_rev.wav", "b.wav", "b_rev.wav"][[Clip.original, .reversedA, .attempt, .attemptBack].firstIndex(of: c)!])
    }


    func recordOriginal(_ model: AppModel) {
        guard canStart(model) else { return }
        if AVAudioApplication.shared.recordPermission == .undetermined {
            Task { if await AVAudioApplication.requestRecordPermission() { self.recordOriginal(model) } else { self.failure = L.t("error.permission") } }
            return
        }
        guard AVAudioApplication.shared.recordPermission == .granted else { failure = L.t("error.permission"); return }
        stopPlayback(); result = nil
        if video {
            guard camera.record(to: movA, limit: 8.5) else { fail(); return }
            step = .recordingA; arm(8, .recordingA, model); return
        }
        do { try model.audio.start(url(.original), limit: 8.5); step = .recordingA; arm(8, .recordingA, model) } catch { fail() }
    }

    private func arm(_ seconds: Double, _ s: Step, _ model: AppModel) {
        autoStop?.cancel()
        startedAt = Date()
        autoStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.step == s else { return }
            s == .recordingA ? self.finishOriginal(model) : self.finishAttempt(model)
        }
    }

    func finishOriginal(_ model: AppModel) {
        autoStop?.cancel()
        guard step == .recordingA else { return }
        if video {
            step = .scoring
            Task {
                guard await camera.stop() != nil, let s = try? await ChallengeVideo.audioSamples(movA) else { fail(); return }
                do { try VoiceMatch.write(s, to: url(.original)); afterOriginal() } catch { fail() }
            }
            return
        }
        model.audio.stop()
        afterOriginal()
    }

    private func afterOriginal() {
        do {
            let a = try VoiceMatch.read(url(.original))
            guard a.count > Int(ReverseChallenge.rate * 0.6) else { step = .idle; failure = L.t("challenge.tooShort"); return }
            try VoiceMatch.write(ReverseChallenge.reversed(a), to: url(.reversedA))
            step = .readyA
            play(.reversedA)
        } catch { fail() }
    }

    func recordAttempt(_ model: AppModel) {
        guard canStart(model) else { return }
        stopPlayback()
        if video {
            guard camera.record(to: movB, limit: 10.5) else { fail(.readyA); return }
            step = .recordingB; arm(10, .recordingB, model); return
        }
        do { try model.audio.start(url(.attempt), limit: 10.5); step = .recordingB; arm(10, .recordingB, model) } catch { fail(.readyA) }
    }

    func finishAttempt(_ model: AppModel) {
        autoStop?.cancel()
        guard step == .recordingB else { return }
        step = .scoring
        if video {
            Task {
                guard await camera.stop() != nil, let s = try? await ChallengeVideo.audioSamples(movB) else { fail(.readyA); return }
                do { try VoiceMatch.write(s, to: url(.attempt)); scoreAttempt(model) } catch { fail(.readyA) }
            }
            return
        }
        model.audio.stop()
        scoreAttempt(model)
    }

    private func scoreAttempt(_ model: AppModel) {
        let a = url(.original), b = url(.attempt), back = url(.attemptBack)
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> ReverseChallenge.Result? in
                guard let sa = try? VoiceMatch.read(a), let sb = try? VoiceMatch.read(b) else { return nil }
                let rb = ReverseChallenge.reversed(sb)
                guard (try? VoiceMatch.write(rb, to: back)) != nil else { return nil }
                return ReverseChallenge.score(original: sa, attemptReversedBack: rb)
            }.value
            guard let r else { fail(.readyA); return }
            finish(r, model: model)
        }
    }

    private func finish(_ r: ReverseChallenge.Result, model: AppModel) {
        result = r
        step = .result
        if r.counts && !model.purchases.hasPro { quota.consume(); save() }
        if r.counts && party { board.add(playerName, r.score) }
        play(.attemptBack)
    }

    func nextPlayer() { stopPlayback(); result = nil; playerName = ""; step = .readyA }
    func restart() { stopPlayback(); result = nil; step = .idle; board.reset() }

    private func canStart(_ model: AppModel) -> Bool {
        if model.purchases.hasPro { return true }
        remaining = quota.remaining()
        if remaining > 0 { return true }
        model.panel = .paywall
        return false
    }

    private func save() {
        if let d = try? JSONEncoder().encode(quota) { UserDefaults.standard.set(d, forKey: Self.quotaKey) }
        remaining = quota.remaining()
    }

    private func fail(_ back: Step = .idle) { step = back; failure = L.t("challenge.failed") }


    func play(_ c: Clip) {
        stopPlayback()
        do {
            if video { try CameraRecorder.audioSession() }
            else { try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default) }
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: url(c))
            p.delegate = self
            p.play()
            player = p; playing = c
        } catch { playing = nil }
    }

    func stopPlayback() { player?.stop(); player = nil; playing = nil }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playing = nil }
    }


    func exportVideo(_ model: AppModel) {
        guard let r = result, video, !exporting else { return }
        exporting = true
        let hasPro = model.purchases.hasPro
        Task {
            defer { exporting = false }
            do {
                try await ChallengeVideo.reverseVideo(movB, to: movBrev)
                try await ChallengeVideo.compose(original: movA, originalAudio: url(.original), attemptReversed: movBrev,
                                                 attemptBackAudio: url(.attemptBack), score: r.score, comment: L.t(r.commentKey),
                                                 appName: L.t("app.name"), watermark: !hasPro, to: movOut)
                stopPlayback(); share = SharePayload(items: [movOut])
            } catch { failure = L.t("challenge.videoFailed") }
        }
    }

    func setVideo(_ on: Bool) async {
        guard on else { camera.stopRunning(); video = false; return }
        guard await CameraRecorder.authorized() else { video = false; failure = L.t("challenge.cameraDenied"); return }
        guard await AVAudioApplication.requestRecordPermission() else { video = false; failure = L.t("error.permission"); return }
        do { try CameraRecorder.audioSession(); try camera.configure(); camera.startRunning(); video = true } catch { video = false; failure = L.t("challenge.cameraDenied") }
    }

    func close(_ model: AppModel) {
        autoStop?.cancel()
        stopPlayback()
        if video { camera.stopRunning() }
        if step == .recordingA || step == .recordingB { if !video { model.audio.stop() }; step = .idle }
    }

    func scoreCard(hasPro: Bool) -> UIImage? {
        guard let r = result else { return nil }
        let renderer = ImageRenderer(content: ChallengeCard(result: r, watermark: !hasPro).frame(width: 1080 / 3, height: 1920 / 3))
        renderer.scale = 3
        return renderer.uiImage
    }
}

struct ChallengeCard: View {
    let result: ReverseChallenge.Result
    let watermark: Bool
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text(L.t("challenge.cardTitle")).font(.title2.bold()).multilineTextAlignment(.center)
            Text("\(result.score)").font(.system(size: 120, weight: .black, design: .rounded))
            Text(L.t(result.commentKey)).font(.title3.bold()).multilineTextAlignment(.center).padding(.horizontal, 20)
            HStack(spacing: 18) {
                Label("\(result.pitch)", systemImage: "music.note")
                Label("\(result.rhythm)", systemImage: "metronome")
            }.font(.headline)
            Spacer()
            Text("#ReverseSingingChallenge").font(.subheadline.bold())
            Text(L.t("app.name") + (watermark ? " · " + L.t("challenge.watermark") : "")).font(.footnote.bold()).opacity(0.85)
                .padding(.bottom, 28)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [Palette.dark, Palette.mint], startPoint: .top, endPoint: .bottom))
    }
}

struct ChallengePanel: View {
    @ObservedObject var model: AppModel
    @StateObject private var c = ChallengeController()

    var body: some View {
        SheetBody(key: "challenge.title", close: { c.close(model); model.panel = nil }) {
            Text(L.t("challenge.howto")).font(.footnote).foregroundStyle(Palette.muted)
            Toggle(L.t("challenge.party"), isOn: $c.party).font(.subheadline.bold()).tint(Palette.mint)
                .accessibilityIdentifier("challenge.party")
            Toggle(L.t("challenge.video"), isOn: Binding(get: { c.video }, set: { v in Task { await c.setVideo(v) } }))
                .font(.subheadline.bold()).tint(Palette.mint).disabled(c.step != .idle)
                .accessibilityIdentifier("challenge.video")
            if c.video && (c.step == .idle || c.step == .recordingA || c.step == .readyA || c.step == .recordingB) {
                CameraPreview(session: c.camera.session).frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityIdentifier("challenge.preview")
            }
            if !model.purchases.hasPro {
                Text(L.f("challenge.left", c.remaining)).font(.caption.bold()).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("challenge.left")
            }
            stepView
            if let f = c.failure { NoticeBar(text: f) { c.failure = nil } }
            if c.party && !c.board.ranked.isEmpty { leaderboard }
        }
        .sheet(isPresented: Binding(get: { c.share != nil }, set: { if !$0 { c.share = nil } })) {
            if let s = c.share { ActivitySheet(payload: s) }
        }
        .onDisappear { c.close(model) }
    }

    @ViewBuilder private var stepView: some View {
        switch c.step {
        case .idle:
            ActionButton(title: L.t("challenge.recordA"), symbol: "mic.fill", id: "challenge.recordA") { c.recordOriginal(model) }
        case .recordingA:
            recordingRow
            ActionButton(title: L.t("challenge.stop"), symbol: "stop.fill", id: "challenge.stopA") { c.finishOriginal(model) }
        case .readyA:
            playRow(.reversedA, "challenge.playReversed", "challenge.play.reversedA")
            if c.party {
                TextField(L.t("challenge.player"), text: $c.playerName).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("challenge.player")
            }
            ActionButton(title: L.t("challenge.recordB"), symbol: "mic.fill", id: "challenge.recordB") { c.recordAttempt(model) }
        case .recordingB:
            recordingRow
            ActionButton(title: L.t("challenge.stop"), symbol: "stop.fill", id: "challenge.stopB") { c.finishAttempt(model) }
        case .scoring:
            ProgressView(L.t("challenge.scoring")).frame(maxWidth: .infinity).accessibilityIdentifier("challenge.scoring")
        case .result:
            if let r = c.result { resultView(r) }
        }
    }

    private var recordingRow: some View {
        HStack {
            Image(systemName: "record.circle").foregroundStyle(Palette.red)
            TimelineView(.periodic(from: c.startedAt, by: 0.2)) { t in
                Text(L.time(max(0, t.date.timeIntervalSince(c.startedAt)))).monospacedDigit().font(.title3.bold())
            }
            Spacer()
        }.accessibilityIdentifier("challenge.recording")
    }

    private func playRow(_ clip: ChallengeController.Clip, _ key: String, _ id: String) -> some View {
        ActionButton(title: L.t(key), symbol: c.playing == clip ? "stop.fill" : "play.fill", id: id, prominent: false) {
            c.playing == clip ? c.stopPlayback() : c.play(clip)
        }
    }

    private func resultView(_ r: ReverseChallenge.Result) -> some View {
        VStack(spacing: 10) {
            Text("\(r.score)").font(.system(size: 72, weight: .black, design: .rounded)).foregroundStyle(Palette.dark)
                .accessibilityIdentifier("challenge.score")
            Text(L.t(r.commentKey)).font(.headline).multilineTextAlignment(.center)
            HStack {
                Label(L.f("challenge.pitch", r.pitch), systemImage: "music.note")
                Spacer()
                Label(L.f("challenge.rhythm", r.rhythm), systemImage: "metronome")
            }.font(.subheadline.bold()).foregroundStyle(Palette.muted)
            HStack(spacing: 8) {
                playRow(.original, "challenge.playOriginal", "challenge.play.original")
                playRow(.attemptBack, "challenge.playYours", "challenge.play.yours")
            }
            if c.video {
                ActionButton(title: L.t(c.exporting ? "challenge.exporting" : "challenge.exportVideo"), symbol: "film", id: "challenge.exportVideo") {
                    c.exportVideo(model)
                }.disabled(c.exporting)
            }
            ActionButton(title: L.t("challenge.share"), symbol: "square.and.arrow.up", id: "challenge.share") {
                if let img = c.scoreCard(hasPro: model.purchases.hasPro) { c.stopPlayback(); c.share = SharePayload(items: [img]) }
            }
            if c.party {
                ActionButton(title: L.t("challenge.next"), symbol: "person.badge.plus", id: "challenge.next", prominent: false) { c.nextPlayer() }
            }
            ActionButton(title: L.t("challenge.again"), symbol: "arrow.counterclockwise", id: "challenge.again", prominent: false) { c.restart() }
        }
    }

    private var leaderboard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t("challenge.board")).font(.headline)
            ForEach(Array(c.board.ranked.enumerated()), id: \.element.id) { i, e in
                HStack {
                    Text("\(i + 1)").font(.headline).frame(width: 24)
                    Text(e.name).font(.subheadline.bold())
                    Spacer()
                    Text("\(e.score)").font(.headline).monospacedDigit()
                }.padding(10).background(i == 0 ? Palette.lemonSoft : Palette.pale, in: RoundedRectangle(cornerRadius: 12))
            }
        }.accessibilityIdentifier("challenge.board")
    }
}
