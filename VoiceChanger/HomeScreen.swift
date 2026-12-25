import SwiftUI
import UIKit

@MainActor
struct HomeScreen: View {
    @ObservedObject var model: AppModel
    let importAudio: () -> Void
    let importVideo: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                header
                recordHero
                challengeCard
                privacyCard
                if !model.recentVoices.isEmpty { recentVoices }
                if model.micDenied { microphoneHelp }
                if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
                shortcuts
                SectionHeading(key: "home.effects", detail: L.t("home.basicFree")).padding(.top, 5)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(Effect.allCases.prefix(6)) { effect in
                        EffectTile(effect: effect, selected: false, playing: false, locked: false, prefix: "home.effect.") {
                            model.useOnHome(effect)
                        }
                    }
                }
                .disabled(model.audio.recording || model.working || model.recordingPermissionPending)
                SectionHeading(key: "home.recent").padding(.top, 5)
                if model.drafts.isEmpty { empty }
                else { ForEach(model.drafts) { draft in draftRow(draft) } }
            }.padding(.horizontal, 17).padding(.top, 6).padding(.bottom, 20)
        }
        .accessibilityIdentifier("home.scroll")
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    private var challengeCard: some View {
        Button { model.panel = .challenge } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.uturn.backward.circle.fill").font(.system(size: 34)).foregroundStyle(Palette.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.t("challenge.title")).font(.headline).foregroundStyle(Palette.ink)
                    Text(L.t("challenge.tagline")).font(.footnote).foregroundStyle(Palette.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Palette.muted)
            }
            .padding(14).frame(maxWidth: .infinity)
            .background(Palette.coralSoft, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(model.audio.recording || model.working)
        .accessibilityIdentifier("home.challenge")
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L.t("app.name")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(L.t("home.tagline")).font(.caption.bold()).foregroundStyle(Palette.muted)
            }
            Spacer()
            IconAction(key: "more.title", system: "ellipsis", id: "home.more") { model.panel = .more }
                .disabled(model.audio.recording || model.working || model.recordingPermissionPending)
        }
    }

    private var recordHero: some View {
        let recording = model.audio.recording
        let level = model.audio.level
        let limit = MediaIO.recordingLimit
        return VStack(spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Label(recording ? model.audio.inputName : L.t("home.mic"), systemImage: "mic.fill")
                    .lineLimit(2).accessibilityIdentifier("record.route")
                Spacer(minLength: 6)
                Text(L.f("record.limit", Int(limit / 60)))
            }.font(.caption.bold()).foregroundStyle(Palette.dark)
            WaveBars(values: WaveBars.idle.map { recording ? min(1, max(0.10, $0 * (level * 1.4 + 0.11))) : $0 * 0.64 })
                .frame(height: 42).padding(.top, 3)
            ProgressView(value: level).frame(maxWidth: 128).tint(Palette.dark)
                .accessibilityLabel(Text(L.t("record.level"))).accessibilityIdentifier("record.level")
            Text(L.time(model.audio.elapsed))
                .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                .accessibilityIdentifier("record.timer")
            Button {
                if recording { model.stopRecording() }
                else { Task { await model.startRecording() } }
            } label: {
                Image(systemName: recording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 61, height: 61)
                    .background(Palette.red, in: Circle())
                    .padding(5).background(Palette.coralSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.working || model.recordingPermissionPending)
            .accessibilityLabel(Text(L.t(recording ? "record.stop" : "record.start")))
            .accessibilityIdentifier(recording ? "record.stop" : "home.record")
            Text(L.t(recording ? "record.stop" : "record.start")).font(.subheadline.bold()).accessibilityHidden(true)
            if recording && limit - model.audio.elapsed <= 60 {
                Text(L.t("record.near")).font(.caption.bold()).foregroundStyle(Palette.ink)
                    .accessibilityIdentifier("record.near")
            }
        }
        .padding(13).background(Palette.hero, in: RoundedRectangle(cornerRadius: 21))
        .overlay { RoundedRectangle(cornerRadius: 21).strokeBorder(Palette.mint.opacity(0.2)).allowsHitTesting(false) }
    }

    private var microphoneHelp: some View {
        VStack(spacing: 6) {
            Text(L.t("error.permission")).font(.footnote)
            ActionButton(title: L.t("record.settings"), symbol: "gear", id: "record.settings", prominent: false) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        }.padding(10).card()
    }

    private var privacyCard: some View {
        Button { model.openPrivacy() } label: {
            HStack(spacing: 10) {
                IconChip(system: "lock.shield.fill")
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("privacy.title")).font(.headline)
                    Text(L.t("privacy.homeDetail")).font(.caption).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 5)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Palette.dark)
                    .accessibilityHidden(true)
            }
            .padding(10).frame(minHeight: 56).card(radius: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("home.privacy")
        .disabled(model.audio.recording || model.working || model.recordingPermissionPending)
    }

    private var shortcuts: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            shortcut("home.import", symbol: "square.and.arrow.down", fill: Palette.pale, action: importAudio)
            shortcut("home.video", symbol: "video.fill", fill: Palette.lemonSoft, action: importVideo)
            shortcut("home.text", symbol: "text.bubble", fill: Palette.coralSoft) { model.panel = .text }
            shortcut("voice.library", symbol: "waveform.badge.plus", fill: Palette.pale) { model.panel = .voices }
            shortcut("live.title", symbol: "headphones", fill: Palette.lemonSoft) {
                model.panel = model.purchases.hasPro ? .live : .paywall
            }
            shortcut("walkie.title", symbol: "mic.and.signal.meter", fill: Palette.coralSoft) { model.panel = .walkie }
            if Launch.seed && !Launch.screenshots {
                shortcut("seed.audio", symbol: "waveform", fill: Palette.coralSoft) { model.importSample() }
            }
        }
        .disabled(model.audio.recording || model.working || model.recordingPermissionPending)
    }

    private var recentVoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(key: "voice.recent")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) { recentVoiceButtons }
                VStack(spacing: 7) { recentVoiceButtons }
            }
        }.disabled(model.audio.recording || model.working || model.recordingPermissionPending)
    }

    @ViewBuilder private var recentVoiceButtons: some View {
        ForEach(model.recentVoices, id: \.voiceID) { value in
            Button { model.useOnHome(value) } label: {
                HStack(spacing: 5) {
                    IconChip(system: value.style == nil ? "waveform" : "person.wave.2", side: 34)
                    Text(verbatim: value.name).font(.caption.bold()).lineLimit(1)
                }.padding(.horizontal, 6).frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
                    .card(radius: 14)
            }.buttonStyle(.plain).accessibilityIdentifier("home.recentVoice." + value.voiceID)
        }
    }

    private func shortcut(_ key: String, symbol: String, fill: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                IconChip(system: symbol, fill: fill)
                Text(L.t(key)).font(.subheadline.bold()).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(7).frame(minHeight: 54).card(radius: 16).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(key)
    }

    private var empty: some View {
        HStack(spacing: 10) {
            Image("chipmunk").resizable().scaledToFit().frame(width: 47, height: 47)
                .background(Palette.lemonSoft, in: RoundedRectangle(cornerRadius: 13)).accessibilityHidden(true)
            Text(L.t("home.empty")).font(.footnote).foregroundStyle(Palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(10).card(radius: 16)
    }

    private func draftRow(_ draft: Draft) -> some View {
        HStack(spacing: 3) {
            Button { model.open(draft) } label: {
                HStack(spacing: 9) {
                    IconChip(system: draft.video ? "film" : "waveform", fill: draft.video ? Palette.lemonSoft : Palette.pale)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(draft.title).font(.subheadline.bold()).lineLimit(2)
                        Text("\(L.time(draft.duration)) · \(draft.settings.name)")
                            .font(.caption).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("draft.open." + draft.id.uuidString)
            Button {
                model.confirmDraft = draft
                model.panel = .deleteDraft
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }.buttonStyle(.plain).accessibilityLabel(Text(L.t("draft.delete")))
                .accessibilityIdentifier("draft.delete." + draft.id.uuidString)
        }
        .padding(.horizontal, 8).padding(.vertical, 5).card(radius: 16)
        .disabled(model.audio.recording || model.working || model.recordingPermissionPending)
    }
}
