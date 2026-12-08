import SwiftUI
import UIKit

struct ActiveVoiceBadge: View {
    let name: String

    var body: some View {
        Label(name, systemImage: "waveform")
            .font(.subheadline.bold()).padding(.horizontal, 11).padding(.vertical, 8)
            .foregroundStyle(Palette.dark).background(Palette.pale, in: Capsule())
    }
}

@MainActor
struct VoiceLibraryPanel: View {
    @ObservedObject var model: AppModel
    @State private var name = ""
    @State private var details: UUID?

    var body: some View {
        SheetBody(key: "voice.library", close: { model.panel = nil }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 9) {
                    IconChip(system: "person.wave.2", fill: Palette.lemonSoft)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.t("voice.create")).font(.headline)
                        Text(L.t("voice.guide")).font(.footnote).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 0)
                }
                if !model.purchases.hasPro {
                    Text(L.t(model.canCreateVoice ? "voice.trial" : "voice.trialUsed"))
                        .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Palette.lemonSoft, in: Capsule()).accessibilityIdentifier("voice.trialState")
                }
                if model.canCreateVoice {
                    if model.consentVerified {
                        Text(L.t("voice.consent.verified")).font(.footnote.bold())
                        TextField(L.t("voice.name"), text: Binding(get: { name }, set: { name = String($0.prefix(32)) }))
                            .textFieldStyle(.roundedBorder).accessibilityIdentifier("voice.name")
                            .disabled(model.audio.recording)
                        ActionButton(title: L.t(model.audio.recording ? "voice.analyze" : "voice.record"),
                                     symbol: model.audio.recording ? "stop.fill" : "mic.fill", id: "voice.record") {
                            if model.audio.recording { model.stopReference() }
                            else { Task { await model.startCapture(.reference, name: name) } }
                        }
                        .disabled(model.recordingPermissionPending || model.working)
                    } else {
                        Text(L.t("voice.consent.statement"))
                            .font(.body.bold()).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("voice.consent.statement")
                        ActionButton(title: L.t(model.recordingConsent ? "voice.consent.check" : "voice.consent.record"),
                                     symbol: model.recordingConsent ? "stop.fill" : "mic.fill", id: "voice.consent.record") {
                            if model.recordingConsent { model.stopConsent() }
                            else { Task { await model.startCapture(.consent) } }
                        }
                        .disabled(model.recordingPermissionPending || model.working)
                    }
                    if model.audio.recording {
                        Text(L.time(model.audio.elapsed)).font(.system(.title2, design: .rounded, weight: .bold))
                            .monospacedDigit()
                        ProgressView(value: model.audio.elapsed, total: model.recordingConsent
                                     ? ConsentRecognition.recordingLimit : VoiceMatch.referenceRecordingLimit)
                    } else if !model.working {
                        StudioVoiceDownloadRow(download: model.studioVoiceDownload, management: false,
                                               canDownload: !model.recordingPermissionPending)
                    }
                } else {
                    ActionButton(title: L.t("voice.unlock"), symbol: "lock.open", id: "voice.unlock") { model.panel = .paywall }
                }
            }.padding(14).background(Palette.hero, in: RoundedRectangle(cornerRadius: 20))

            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
            SectionHeading(key: "voice.savedTitle")
            if model.availableVoices.isEmpty {
                HStack(spacing: 10) {
                    Image("chipmunk").resizable().scaledToFit().frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    Text(L.t("voice.empty")).font(.footnote).foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                }.padding(10).card()
            }
            ForEach(model.availableVoices) { style in
                VStack(alignment: .leading, spacing: 8) {
                    styleRow(style)
                    if model.selected.style?.id == style.id {
                        ActionButton(title: L.t("voice.newLine"), symbol: "mic.fill", id: "voice.newLine",
                                     prominent: false) { model.recordWithVoice(style) }
                    }
                    if details == style.id, let proof = style.consent {
                        VoiceConsentDetails(proof: proof) { model.playConsent(style) }
                    }
                }
            }
            .disabled(model.audio.recording || model.working || model.recordingPermissionPending)
        }
        .interactiveDismissDisabled(model.audio.recording || model.working)
        .onDisappear { model.leaveMode(.voices) }
    }

    private func styleRow(_ style: VoiceStyle) -> some View {
        HStack(spacing: 4) {
            Button {
                model.panel = nil
                model.selectVoice(Settings(style: style))
            } label: {
                HStack(spacing: 8) {
                    IconChip(system: "person.wave.2", fill: Palette.coralSoft)
                    Text(verbatim: style.name).font(.subheadline.bold()).lineLimit(2)
                    Spacer(minLength: 0)
                    if model.selected.style?.id == style.id {
                        Image(systemName: "checkmark").foregroundStyle(Palette.dark)
                    }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("voice.use." + style.id.uuidString)
            IconAction(key: "voice.listen", system: "play.fill", id: "voice.listen." + style.id.uuidString) {
                model.playVoice(style)
            }
            IconAction(key: "voice.share", system: "square.and.arrow.up", id: "voice.share." + style.id.uuidString) {
                model.shareVoice(style)
            }
            IconAction(key: "voice.consent.details", system: "info.circle", id: "voice.details." + style.id.uuidString) {
                details = details == style.id ? nil : style.id
            }
        }.padding(7).card(radius: 16)
    }
}

struct VoiceConsentDetails: View {
    let proof: VoiceConsent
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L.t("voice.consent.details")).font(.subheadline.bold())
            Text(proof.date.formatted(date: .abbreviated, time: .standard))
                .font(.caption).foregroundStyle(Palette.muted).accessibilityIdentifier("voice.consent.date")
            ActionButton(title: L.t("voice.consent.play"), symbol: "playpause",
                         id: "voice.consent.play", prominent: false, action: play)
        }.padding(10).card(radius: 16)
    }
}

@MainActor
struct StudioVoiceDownloadRow: View {
    @ObservedObject var download: StudioVoiceDownload
    let management: Bool
    var canDownload = true
    @State private var confirming = false

    var body: some View {
        if download.state != .unavailable {
            controls
                .font(.footnote)
                .onAppear { download.refresh() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch download.state {
            case .unavailable:
                EmptyView()
            case .ready, .failed:
                if canDownload && download.state == .failed {
                    Text(L.t("voice.model.failed")).foregroundStyle(Palette.muted)
                }
                if canDownload && (!management || confirming) {
                    Text(L.f("voice.model.wifi", download.megabytes))
                        .foregroundStyle(Palette.muted)
                        .accessibilityIdentifier("voice.model.wifi")
                    ActionButton(title: L.t(download.state == .failed ? "voice.model.retry" : "voice.model.download"),
                                 symbol: "arrow.down.circle", id: "voice.model.download", prominent: false) {
                        confirming = false
                        download.start()
                    }
                } else if canDownload {
                    ActionButton(title: L.t("voice.model.manage"), symbol: "externaldrive", id: "voice.model.manage",
                                 prominent: false) { confirming = true }
                }
            case .downloading(let fraction):
                ProgressView(value: fraction) {
                    Text(L.f("voice.model.progress", Int(fraction * 100), download.megabytes))
                }.accessibilityIdentifier("voice.model.progress")
                cancel
            case .installing:
                ProgressView(L.t("voice.model.installing"))
                cancel
            case .cancelling:
                ProgressView(L.t("voice.model.cancelling"))
            case .installed, .removalFailed:
                Label(L.f("voice.model.installed", download.megabytes), systemImage: "checkmark.circle")
                    .accessibilityIdentifier("voice.model.installed")
                if management {
                    if download.state == .removalFailed {
                        Text(L.t("voice.model.removeFailed")).foregroundStyle(Palette.muted)
                    }
                    ActionButton(title: L.t("voice.model.remove"), symbol: "trash", id: "voice.model.remove",
                                 prominent: false) { download.remove() }
                }
            }
        }
    }

    private var cancel: some View {
        ActionButton(title: L.t("action.cancel"), symbol: "xmark", id: "voice.model.cancel", prominent: false) {
            download.cancel()
        }
    }
}

@MainActor
struct LiveModePanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SheetBody(key: "live.title", close: { model.leaveMode(.live); model.panel = nil }) {
            ModeHero(symbol: "headphones", detail: L.t("live.guide"), voice: model.selected.name)
            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
            if model.selected.style != nil {
                Text(L.t("live.styleGuide")).font(.footnote).foregroundStyle(Palette.muted)
            }
            ActionButton(title: L.t(model.monitoring ? "live.stop" : "live.start"),
                         symbol: model.monitoring ? "stop.fill" : "mic.fill", id: "live.toggle") {
                Task { await model.toggleMonitoring() }
            }.disabled(model.recordingPermissionPending)
            if model.monitoring {
                Label(L.t("live.on"), systemImage: "waveform").font(.footnote.bold())
                    .foregroundStyle(Palette.dark).accessibilityIdentifier("live.active")
            }
        }
        .onDisappear { model.leaveMode(.live) }
    }
}

@MainActor
struct WalkiePanel: View {
    @ObservedObject var model: AppModel
    @State private var held = false

    var body: some View {
        SheetBody(key: "walkie.title", close: { model.leaveMode(.walkie); model.panel = nil }) {
            ModeHero(symbol: "mic.and.signal.meter", detail: L.t("walkie.guide"), voice: model.selected.name)
            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
            let label = L.t(held ? "walkie.release" : "walkie.hold")
            ZStack {
                Label(label, systemImage: held ? "waveform" : "mic.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 68)
                    .foregroundStyle(.white)
                    .background(held ? Palette.ink : Palette.dark, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityHidden(true)
                HoldToTalk(label: label, enabled: !model.working, down: {
                    held = true
                    Task { if held { await model.startCapture(.walkie) } }
                }, up: {
                    held = false
                    model.releaseWalkie()
                }, cancel: {
                    held = false
                    model.leaveMode(.walkie)
                })
            }.frame(height: 68)
            if model.audio.recording {
                Text(L.time(model.audio.elapsed)).font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit()
            }
            if model.walkiePlaying {
                Label(L.t("walkie.playing"), systemImage: "speaker.wave.2").font(.footnote.bold())
                    .foregroundStyle(Palette.dark).accessibilityIdentifier("walkie.playing")
            }
        }
        .interactiveDismissDisabled(held || model.working)
        .onDisappear { model.leaveMode(.walkie) }
    }
}

@MainActor
private struct HoldToTalk: UIViewRepresentable {
    let label: String
    let enabled: Bool
    let down: () -> Void
    let up: () -> Void
    let cancel: () -> Void

    func makeUIView(context: Context) -> Control {
        let control = Control()
        control.isAccessibilityElement = true
        control.accessibilityTraits = .button
        control.accessibilityIdentifier = "walkie.hold"
        control.addTarget(control, action: #selector(Control.began), for: .touchDown)
        control.addTarget(control, action: #selector(Control.ended), for: [.touchUpInside, .touchUpOutside])
        control.addTarget(control, action: #selector(Control.cancelled), for: .touchCancel)
        return control
    }

    func updateUIView(_ control: Control, context: Context) {
        control.isEnabled = enabled
        control.accessibilityLabel = label
        control.down = down
        control.up = up
        control.cancel = cancel
    }

    final class Control: UIControl {
        var down: (() -> Void)?
        var up: (() -> Void)?
        var cancel: (() -> Void)?
        private var active = false

        @objc func began() { active = true; down?() }
        @objc func ended() { guard active else { return }; active = false; up?() }
        @objc func cancelled() { guard active else { return }; active = false; cancel?() }

        override func accessibilityActivate() -> Bool {
            guard isEnabled else { return false }
            if active { ended() } else { began() }
            return true
        }
    }
}

private struct ModeHero: View {
    let symbol: String
    let detail: String
    let voice: String

    var body: some View {
        VStack(spacing: 11) {
            IconChip(system: symbol, fill: Palette.lemonSoft, side: 52)
            ActiveVoiceBadge(name: voice)
            Text(detail).font(.footnote).multilineTextAlignment(.center).foregroundStyle(Palette.muted)
        }
        .padding(16).frame(maxWidth: .infinity)
        .background(Palette.hero, in: RoundedRectangle(cornerRadius: 20))
    }
}

@MainActor
struct SocialPanel: View {
    @ObservedObject var model: AppModel
    @State var caption: String
    @FocusState private var editing: Bool

    var body: some View {
        SheetBody(key: "social.portrait", close: { model.panel = nil },
                  finishEditing: editing ? { editing = false } : nil) {
            preview
            Text(L.t("social.caption")).font(.headline)
            TextEditor(text: Binding(get: { caption }, set: { caption = String($0.prefix(SocialVideo.maxCaption)) }))
                .focused($editing)
                .frame(minHeight: 100).padding(6).card(radius: 14)
                .accessibilityLabel(Text(L.t("social.caption"))).accessibilityIdentifier("social.caption")
            Text(ShareLink.tags).font(.footnote.bold()).foregroundStyle(Palette.dark)
            ActionButton(title: L.t("social.make"), symbol: "square.and.arrow.up", id: "social.make") {
                editing = false
                if model.page == .result, let record = model.result {
                    model.shareResult(record, mode: .portrait(caption))
                } else { model.export(share: .portrait(caption)) }
            }
            .disabled(model.working || caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
        }.interactiveDismissDisabled(editing || model.working)
    }

    @ViewBuilder private var preview: some View {
        let record = model.page == .result ? model.result : nil
        let settings = record?.settings ?? model.selected
        let wave = record?.wave ?? model.draft?.wave ?? []
        let page = SocialVideo.captions(caption).first ?? ""
        if let frame = SocialVideo.portraitPreview(title: record?.effectName ?? settings.name,
                                                   image: settings.image, caption: page, wave: wave,
                                                   aiLabel: settings.style == nil ? nil : L.t("voice.aiLabel")) {
            Image(frame, scale: 1, label: Text(L.t("social.portrait")))
                .resizable().scaledToFit().frame(height: 360)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityValue(Text(verbatim: page))
                .accessibilityIdentifier("social.preview")
                .frame(maxWidth: .infinity)
            Text(L.t("social.guide")).font(.footnote).foregroundStyle(Palette.muted)
        } else {
            ModeHero(symbol: "rectangle.portrait", detail: L.t("social.guide"), voice: settings.name)
        }
    }
}
