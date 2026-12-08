import AVKit
import SwiftUI

@MainActor
struct EditorScreen: View {
    @ObservedObject var model: AppModel
    let draft: Draft
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var category: Effect.Category?
    @State private var seeking: Double?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let player = model.player {
                    VideoPlayer(player: player)
                        .allowsHitTesting(false)
                        .frame(height: 168).clipShape(RoundedRectangle(cornerRadius: 17))
                        .accessibilityLabel(Text(L.t("video.preview")))
                }
                playerCard
                if let style = draft.settings.style {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L.t("voice.savedTitle")).font(.caption.bold()).foregroundStyle(Palette.muted)
                            ActiveVoiceBadge(name: style.name)
                            if !model.original, model.hasConvertedVoicePreview {
                                Text(L.t("voice.converted")).font(.footnote).foregroundStyle(Palette.muted)
                                    .accessibilityIdentifier("editor.voiceConverted")
                            }
                        }
                        Spacer(minLength: 0)
                    }.padding(10).card(radius: 16)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("editor.voiceCard")
                }
                HStack(spacing: 8) {
                    ActionButton(title: L.t("voice.library"), symbol: "waveform.badge.plus", id: "editor.voices", prominent: false) {
                        model.pausePreview()
                        model.panel = .voices
                    }
                    ActionButton(title: L.t("home.text"), symbol: "text.bubble", id: "editor.text", prominent: false) { model.panel = .text }
                }
                if let joins = draft.joins, !joins.isEmpty { joinMarkers(joins) }
                if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
                tune
                SectionHeading(key: "editor.basic")
                tiles(Array(Effect.allCases.prefix(6)))
                SectionHeading(key: "editor.premium", detail: model.purchases.hasPro ? nil : L.t("editor.oneEach"))
                    .padding(.top, 3)
                categoryTabs
                tiles(premium)
                if category == nil {
                    Button { category = .all } label: {
                        Label(L.f("editor.all", advancedEffects.count), systemImage: "chevron.down")
                            .font(.footnote.bold()).frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                            .foregroundStyle(Palette.dark).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("editor.all")
                }
                if draft.video {
                    Toggle(L.t("video.endCard"), isOn: $model.cover)
                        .font(.subheadline.bold()).padding(11).card(radius: 13)
                        .accessibilityIdentifier("video.endCard")
                    if model.pendingVideoAudio {
                        Text(L.t("video.syncInfo")).font(.footnote).foregroundStyle(Palette.muted)
                    }
                }
            }.padding(.horizontal, 17).padding(.top, 6).padding(.bottom, 12)
        }
        .accessibilityIdentifier("editor.scroll")
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private var advancedEffects: [Effect] { Effect.allCases.filter(\.premium) }

    private var premium: [Effect] {
        if let category {
            return category == .all ? advancedEffects : advancedEffects.filter { $0.category == category }
        }
        let visible = Array(advancedEffects.prefix(4))
        let selected = draft.settings.effect
        return selected.premium && !visible.contains(selected) ? visible + [selected] : visible
    }

    private var categoryTabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Effect.Category.allCases) { group in
                    let selected = (category ?? .all) == group
                    Button { category = group } label: {
                        Text(group.title)
                            .font(.footnote.bold()).fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(selected ? Color.white : Palette.dark)
                            .background(selected ? Palette.dark : Palette.pale, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("editor.category.\(group.id)")
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var header: some View {
        HStack {
            IconAction(key: "action.home", system: "chevron.left", id: "editor.home") { model.home() }
            VStack(spacing: 2) {
                Text(L.t(draft.video ? "video.title" : "editor.title"))
                    .font(.headline).accessibilityAddTraits(.isHeader).accessibilityIdentifier("editor.title")
                Text("\(draft.title) · \(L.time(draft.duration))").font(.caption).foregroundStyle(Palette.muted).lineLimit(2)
            }.frame(maxWidth: .infinity)
            IconAction(key: "more.title", system: "ellipsis", id: "editor.more") {
                model.pausePreview()
                model.panel = .more
            }
        }
    }

    private var playerCard: some View {
        let label = model.previewing ? "editor.pause" : "editor.play"
        let position = seeking ?? model.position
        return VStack(spacing: 5) {
            HStack(spacing: 7) {
                Button { model.togglePlayback() } label: {
                    Image(systemName: model.previewing ? "pause.fill" : "play.fill")
                        .frame(width: 44, height: 44).foregroundStyle(.white)
                        .background(Palette.dark, in: Circle())
                }.buttonStyle(.plain).accessibilityLabel(Text(L.t(label))).accessibilityIdentifier("editor.play")
                Text(model.original ? L.t("editor.original") : draft.settings.name)
                    .font(.headline).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).accessibilityIdentifier("editor.current")
                Button { model.compare() } label: {
                    Text(L.t(model.original ? "editor.effectOn" : "editor.original"))
                        .font(.footnote.bold()).padding(.horizontal, 9).frame(minHeight: 44)
                        .foregroundStyle(Palette.dark)
                        .background(Palette.pale, in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain).accessibilityIdentifier("editor.compare")
            }
            Slider(value: Binding(get: { position }, set: { seeking = $0 }), in: 0...1, onEditingChanged: { active in
                if !active, let value = seeking { seeking = nil; model.seek(value) }
            })
            .accessibilityLabel(Text(L.t("editor.position"))).accessibilityIdentifier("editor.position")
            .overlay(alignment: .center) {
                WaveBars(values: model.sound.reversed ? Array(draft.wave.reversed()) : draft.wave, progress: position)
                    .frame(height: 31).allowsHitTesting(false)
            }
            HStack {
                Text(L.time(position * (draft.video ? draft.duration : draft.duration / Double(model.sound.rate))))
                Spacer()
                Text(L.time(draft.video ? draft.duration : draft.duration / Double(model.sound.rate)))
            }.font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
        }.padding(10).card(radius: 20)
    }

    private func joinMarkers(_ joins: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L.t("merge.boundary")).font(.caption.bold())
            ScrollView(.horizontal) {
                HStack {
                    ForEach(Array(joins.enumerated()), id: \.offset) { item in
                        Button { model.jumpToJoin(item.element) } label: {
                            Label(L.time(item.element), systemImage: "play.fill").font(.caption.bold())
                                .padding(.horizontal, 10).frame(minHeight: 44)
                                .background(Palette.pale, in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).accessibilityIdentifier("merge.join.\(item.offset)")
                    }
                }
            }
        }
    }

    private func tiles(_ effects: [Effect]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(effects) { effect in
                let selected = !model.original && draft.settings.style == nil && draft.settings.effect == effect
                EffectTile(effect: effect, selected: selected, playing: selected && model.previewing,
                           locked: effect.premium && !model.purchases.hasPro) { model.select(effect) }
            }
        }
    }

    private var tune: some View {
        Button {
            model.pausePreview()
            model.panel = model.purchases.hasPro ? .tune : .paywall
        } label: {
            HStack(spacing: 7) {
                IconChip(system: "slider.horizontal.3")
                Text(L.t("tune.title")).font(.subheadline.bold())
                Spacer(minLength: 3)
                Text(L.f("tune.summary", draft.settings.semitones, Double(draft.settings.speedPercent) / 100))
                    .font(.caption).foregroundStyle(Palette.muted)
                Image(systemName: model.purchases.hasPro ? "chevron.right" : "lock.fill").font(.caption)
            }.padding(8).card(radius: 13).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("editor.tune")
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if draft.settings.premium && !model.purchases.hasPro {
                Text(L.t(model.ledger.remaining(draft.settings.effect) == 1 ? "editor.remaining" : "editor.used"))
                    .font(.caption.bold()).foregroundStyle(Palette.muted).accessibilityIdentifier("editor.remaining")
            }
            ActionButton(title: L.t(draft.video ? "editor.exportVideo" : "editor.exportAudio"),
                         symbol: "arrow.down.to.line", id: "editor.export", badge: draft.video ? "MP4" : "M4A") {
                model.export()
            }
            HStack(spacing: 8) {
                ActionButton(title: L.t("social.wechat"), symbol: "message", id: "editor.wechat", prominent: false) {
                    model.export(share: .wechat)
                }
                .accessibilityHint(Text(L.t("social.wechatHint")))
                ActionButton(title: L.t("social.portrait"), symbol: "rectangle.portrait", id: "editor.social", prominent: false) {
                    model.pausePreview()
                    model.panel = .social
                }
            }
        }.padding(.horizontal, 17).padding(.vertical, 7)
            .background(Palette.base.ignoresSafeArea(edges: .bottom))
    }
}

@MainActor
struct ResultScreen: View {
    @ObservedObject var model: AppModel
    let record: ExportRecord
    let shareMedia: () -> Void
    let shareCard: () -> Void
    let saveFile: () -> Void
    let shareMilestone: (Int) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    IconAction(key: "action.home", system: "chevron.left", id: "result.home") { model.home() }
                    Spacer()
                    Text(L.t("result.title")).font(.headline).accessibilityIdentifier("result.saved")
                    Spacer()
                    Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                }
                HStack(spacing: 12) {
                    Image(record.settings.image).resizable().scaledToFit()
                        .frame(width: 65, height: 65).padding(7)
                        .background(Palette.lemonSoft, in: RoundedRectangle(cornerRadius: 17)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.title).font(.title3.bold()).lineLimit(2)
                        Text("\(record.effectName) · \(L.time(record.duration))").font(.subheadline)
                        Text(specification).font(.caption).foregroundStyle(Palette.muted)
                        if let label = record.shareLabel { Text(label).font(.caption.bold()) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(13).background(Palette.hero, in: RoundedRectangle(cornerRadius: 20))
                if record.video, let player = model.completedAudio {
                    VideoPlayer(player: player).frame(height: 190).accessibilityIdentifier("result.video")
                }
                if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
                ActionButton(title: L.t("result.play"), symbol: "playpause", id: "result.play", prominent: false) { model.playResult(record) }
                ActionButton(title: L.t("result.share"), symbol: "square.and.arrow.up", id: "result.share", action: shareMedia)
                HStack(spacing: 8) {
                    ActionButton(title: L.t("social.wechat"), symbol: "message", id: "result.wechat", prominent: false) {
                        model.shareResult(record, mode: .wechat)
                    }
                    .accessibilityHint(Text(L.t("social.wechatHint")))
                    ActionButton(title: L.t("social.portrait"), symbol: "rectangle.portrait", id: "result.social", prominent: false) {
                        model.panel = .social
                    }
                }
                ActionButton(title: L.t("share.card"), symbol: "photo", id: "result.card", prominent: false, action: shareCard)
                ActionButton(title: L.t("result.files"), symbol: "folder", id: "result.files", prominent: false, action: saveFile)
                if record.video {
                    ActionButton(title: L.t("result.photos"), symbol: "photo.on.rectangle", id: "result.photos", prominent: false) {
                        Task { await model.saveToPhotos(record) }
                    }
                }
                if let style = record.settings.style, let proof = style.consent, model.hasConsent(style) {
                    VoiceConsentDetails(proof: proof) { model.playConsent(style) }
                }
                if let award = model.milestone { milestone(award) }
                if let draft = model.draft {
                    ActionButton(title: L.t("result.edit"), symbol: "waveform", id: "result.edit", prominent: false) {
                        model.open(draft)
                    }
                }
            }.padding(17)
        }
    }

    private var specification: String {
        let url = model.resultURL(record)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let format = record.privateAudio == true ? "WAV · PCM · 44.1 kHz" : (record.video ? "MP4" : "M4A · AAC · 44.1 kHz")
        return "\(format) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }

    private func milestone(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image("milestone").resizable().scaledToFit().frame(width: 46, height: 46).accessibilityHidden(true)
                Text(L.f("milestone.title", count)).font(.headline)
                Spacer()
                IconAction(key: "action.close", system: "xmark", id: "milestone.close") { model.dismissMilestone() }
            }
            ActionButton(title: L.t("milestone.share"), symbol: "square.and.arrow.up",
                         id: "milestone.share", prominent: false) { shareMilestone(count) }
        }.padding(10).card()
    }
}
