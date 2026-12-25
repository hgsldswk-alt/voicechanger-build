import AVKit
import Combine
import CoreTransferable
import PhotosUI
import StoreKit
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
struct VoiceChangerApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}

struct IntakeVideo: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in SentTransferredFile(video.file) } importing: { incoming in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceChangerPhotos", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let local = directory.appendingPathComponent(incoming.file.lastPathComponent)
            do { try FileManager.default.copyItem(at: incoming.file, to: local) }
            catch { try? FileManager.default.removeItem(at: directory); throw error }
            return IntakeVideo(file: local)
        }
    }
}

struct SharePayload {
    let items: [Any]
    var cleanup: (() -> Void)?
}

struct ActivitySheet: UIViewControllerRepresentable {
    let payload: SharePayload
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: payload.items, applicationActivities: nil)
        if Launch.seed { controller.view.accessibilityIdentifier = "system.share" }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct FileSaveSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

@MainActor
struct RootView: View {
    @StateObject private var model = AppModel()
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scene
    @State private var importKind: Intake = .audio
    @State private var importing = false
    @State private var photo: PhotosPickerItem?
    @State private var photoLoading = false
    @State private var photoTask: Task<Void, Never>?
    @State private var share: SharePayload?
    @State private var savingFile: URL?
    @State private var temporarySave: URL?
    @State private var choosingAudioFormat = false
    @State private var preparingAudioFile = false
    @State private var showingCard = false
    @State private var sheetVisible = false
    @State private var pendingImporter: Intake?
    @State private var pendingArtwork: (ExportRecord, Bool)?
    @State private var pendingShare: SharePayload?
    @State private var shareCleanup: (() -> Void)?

    private enum Intake {
        case audio, video

        var types: [UTType] {
            switch self {
            case .audio: return MediaIO.audioTypes
            case .video: return MediaIO.videoTypes
            }
        }
    }

    var body: some View {
        ZStack {
            Palette.base.ignoresSafeArea()
            screen
            if let progress = model.progress { progressOverlay(progress) }
        }
        .foregroundStyle(Palette.ink)
        .tint(Palette.dark)
        .preferredColorScheme(.light)
        .task { await model.start() }
        .onChange(of: scene) { _, phase in
            if phase == .active {
                model.recordDay()
                Task { await model.purchases.refresh() }
            } else if phase == .background { model.leaveForeground() }
        }
        .task(id: canCheckRating) {
            guard canCheckRating else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled, scene == .active, model.rating() { requestReview() }
        }
        .fullScreenCover(isPresented: paywallBinding) {
            Paywall(purchases: model.purchases) { model.panel = nil }
        }
        .sheet(item: otherPanelBinding, onDismiss: finishPanel) { panel in
            ZStack {
                panelContent(panel)
                if let progress = model.progress, panel == .voices || panel == .walkie || panel == .social || panel == .text {
                    progressOverlay(progress)
                }
            }.onAppear { sheetVisible = true }
        }
        .sheet(isPresented: $showingCard, onDismiss: finishCard) { cardSheet }
        .sheet(isPresented: Binding(get: { share != nil }, set: { if !$0 { share = nil } }), onDismiss: finishShare) {
            if let share { ActivitySheet(payload: share).ignoresSafeArea().accessibilityIdentifier("system.share") }
        }
        .sheet(isPresented: Binding(get: { savingFile != nil }, set: { if !$0 { savingFile = nil } }), onDismiss: {
            if let temporarySave { model.cleanupShare(temporarySave) }
            temporarySave = nil
        }) {
            if let savingFile { FileSaveSheet(url: savingFile).ignoresSafeArea() }
        }
        .confirmationDialog(L.t("result.audioFormat"), isPresented: $choosingAudioFormat, titleVisibility: .visible) {
            if let record = model.result {
                Button("M4A") { savingFile = model.resultURL(record) }
                ForEach(AIVoiceExport.PCMFormat.allCases, id: \.rawValue) { format in
                    Button(format.rawValue.uppercased()) { prepareSave(record, format: format) }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importKind.types) { result in
            switch result {
            case .success(let url):
                switch importKind {
                case .audio: model.importOne(url, video: false)
                case .video: model.importOne(url, video: true)
                }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.display(error) }
            }
        }
        .onReceive(model.$quickShare.compactMap { $0 }) { payload in
            if sheetVisible {
                pendingShare = payload
                model.panel = nil
            } else { presentShare(payload) }
            Task { @MainActor in model.quickShare = nil }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photoTask = Task { await loadPhoto(item) }
        }
    }

    private var canCheckRating: Bool {
        scene == .active && model.page == .home && model.panel == nil && !model.working && model.notice == nil
            && !importing && share == nil && savingFile == nil && !showingCard && !photoLoading
    }

    private var paywallBinding: Binding<Bool> {
        Binding(get: { model.panel == .paywall && !sheetVisible },
                set: { if !$0, !sheetVisible, model.panel == .paywall { model.panel = nil } })
    }

    private var otherPanelBinding: Binding<AppModel.Panel?> {
        Binding(get: { model.panel == .paywall ? nil : model.panel },
                set: { if model.panel != .paywall { model.panel = $0 } })
    }

    @ViewBuilder private var screen: some View {
        switch model.page {
        case .home:
            HomeScreen(model: model, importAudio: { choose(.audio) }, importVideo: { model.panel = model.purchases.hasPro ? .video : .paywall })
        case .editor:
            if let draft = model.draft { EditorScreen(model: model, draft: draft) }
        case .privacy:
            PrivacyScreen(app: model)
        case .result:
            if let record = model.result {
                ResultScreen(model: model, record: record, shareMedia: { presentShare(model.mediaShare(record)) },
                             shareCard: { showingCard = true }, saveFile: {
                    guard !preparingAudioFile else { return }
                    if !record.video, record.aiVoiceMarked == true { choosingAudioFormat = true }
                    else { savingFile = model.resultURL(record) }
                },
                             shareMilestone: { count in
                    let detail = [record.shareLabel, L.t("milestone.detail")].compactMap { $0 }.joined(separator: "\n")
                    let artwork = ShareArtwork(title: L.f("milestone.title", count), detail: detail,
                                               image: "milestone", wave: model.draft?.wave ?? [])
                    shareArtwork(artwork, label: record.shareLabel)
                })
            }
        }
    }

    @ViewBuilder private func panelContent(_ panel: AppModel.Panel) -> some View {
        switch panel {
        case .paywall: EmptyView()
        case .more:
            MorePanel(model: model)
        case .code:
            CodePanel(model: model)
        case .presets:
            PresetsPanel(model: model)
        case .exports:
            ExportLibraryPanel(model: model)
        case .tune:
            TunePanel(model: model)
        case .merge:
            MergePanel(model: model)
        case .video:
            SheetBody(key: "home.video", close: { photoTask?.cancel(); model.panel = nil }) {
                Text(L.t("video.importLimit")).font(.footnote).foregroundStyle(Palette.muted)
                PhotosPicker(selection: $photo, matching: .videos) {
                    Label(L.t("video.photos"), systemImage: "photo.on.rectangle")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                        .background(Palette.pale, in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).accessibilityIdentifier("video.photos")
                    .disabled(photoLoading)
                ActionButton(title: L.t("video.files"), symbol: "folder", id: "video.files") {
                    pendingImporter = .video
                    model.panel = nil
                }.disabled(photoLoading)
                if Launch.seed && !Launch.screenshots {
                    ActionButton(title: L.t("seed.video"), symbol: "film", id: "seed.video", prominent: false) {
                        model.panel = nil
                        model.importSample(video: true)
                    }
                }
                if photoLoading {
                    ProgressView(L.t("work.photos")).accessibilityIdentifier("work.photos")
                    ActionButton(title: L.t("action.cancel"), symbol: "xmark", id: "video.cancelLoad", prominent: false) {
                        photoTask?.cancel()
                    }
                }
                if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
            }
            .interactiveDismissDisabled(photoLoading)
        case .text:
            TextSpeechPanel(model: model)
        case .voices:
            VoiceLibraryPanel(model: model)
        case .live: LiveModePanel(model: model)
        case .walkie: WalkiePanel(model: model)
        case .challenge: ChallengePanel(model: model)
        case .social:
            SocialPanel(model: model, caption: (model.page == .result ? model.result?.caption : model.draft?.caption) ?? "")
        case .deleteDraft:
            SheetBody(key: "draft.delete", close: { model.panel = nil }) {
                Text(L.t("draft.confirm")).font(.body)
                if let item = model.confirmDraft {
                    ActionButton(title: L.t("action.delete"), symbol: "trash", id: "draft.confirmDelete") { model.remove(item) }
                }
            }.presentationDetents([.medium])
        }
    }

    @ViewBuilder private var cardSheet: some View {
        if let record = model.result {
            SheetBody(key: "share.card", close: { showingCard = false }) {
                ViewThatFits(in: .horizontal) {
                    model.makeArtwork(for: record)
                    model.makeArtwork(for: record).scaleEffect(0.8).frame(width: 264, height: 215)
                }.accessibilityIdentifier("share.artwork")
                if !record.video {
                    ActionButton(title: L.t("share.withAudio"), symbol: "square.and.arrow.up", id: "share.withAudio") {
                        dismissCardAndShare(record, attachAudio: true)
                    }
                }
                ActionButton(title: L.t("share.sendCard"), symbol: "photo", id: "share.sendCard", prominent: record.video) {
                    dismissCardAndShare(record, attachAudio: false)
                }
                ActionButton(title: L.t("share.copyTags"), symbol: "number", id: "share.tags", prominent: false) {
                    UIPasteboard.general.string = [record.shareLabel, ShareLink.tags].compactMap { $0 }.joined(separator: "\n")
                    model.notice = L.t("share.tagsCopied")
                }
                if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
            }
        }
    }

    private func finishPanel() {
        sheetVisible = false
        if let pendingImporter {
            self.pendingImporter = nil
            choose(pendingImporter)
        }
        if let pendingShare {
            self.pendingShare = nil
            presentShare(pendingShare)
        }
    }

    private func choose(_ kind: Intake) {
        importKind = kind
        importing = true
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        photoLoading = true
        defer { photoLoading = false; photo = nil; photoTask = nil }
        do {
            guard let clip = try await item.loadTransferable(type: IntakeVideo.self) else { throw MediaFailure.unsupported }
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: clip.file.deletingLastPathComponent())
                return
            }
            model.panel = nil
            model.importOne(clip.file, video: true, removeOriginal: true)
        } catch { if !Task.isCancelled { model.display(error) } }
    }

    private func dismissCardAndShare(_ record: ExportRecord, attachAudio: Bool) {
        pendingArtwork = (record, attachAudio)
        showingCard = false
    }

    private func finishCard() {
        guard let (record, attachAudio) = pendingArtwork else { return }
        pendingArtwork = nil
        shareArtwork(model.makeArtwork(for: record), media: attachAudio ? model.resultURL(record) : nil,
                     label: record.shareLabel)
    }

    private func shareArtwork(_ artwork: ShareArtwork, media: URL? = nil, label: String? = nil) {
        do {
            let url = try model.shareImage(artwork)
            var items: [Any] = [media, url].compactMap { $0 }
            if let label { items.append(label) }
            presentShare(SharePayload(items: items, cleanup: { model.cleanupShare(url) }))
        } catch { model.display(error) }
    }

    private func prepareSave(_ record: ExportRecord, format: AIVoiceExport.PCMFormat) {
        preparingAudioFile = true
        Task {
            defer { preparingAudioFile = false }
            do {
                let file = try await model.preparePCM(record, format: format)
                guard model.result?.id == record.id else { model.cleanupShare(file); return }
                temporarySave = file
                savingFile = file
            } catch { model.display(error) }
        }
    }

    private func presentShare(_ payload: SharePayload) {
        shareCleanup = payload.cleanup
        share = payload
    }

    private func finishShare() {
        shareCleanup?()
        shareCleanup = nil
    }

    private func progressOverlay(_ progress: Double) -> some View {
        ZStack {
            Color.black.opacity(0.16).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(L.t("work.title")).font(.headline)
                ProgressView(value: progress).accessibilityIdentifier("work.progress")
                ActionButton(title: L.t("action.cancel"), symbol: "xmark", id: "work.cancel", prominent: false) { model.cancel() }
            }.padding(20).frame(maxWidth: 290).card()
        }
        .accessibilityAddTraits(.isModal)
    }
}
