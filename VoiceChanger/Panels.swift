import SwiftUI
import UIKit

struct SheetBody<Content: View>: View {
    let key: String
    let close: () -> Void
    var finishEditing: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L.t(key)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let finishEditing {
                    Button(action: finishEditing) {
                        Text(L.t("action.done")).font(.subheadline.bold())
                            .frame(minWidth: 44, minHeight: 44)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(Palette.dark)
                        .accessibilityIdentifier("panel.keyboard.done")
                }
                IconAction(key: "action.close", system: "xmark", id: "panel.close", action: close)
            }.padding(.horizontal, 17).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 11, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 17).padding(.bottom, 15)
            }.scrollDismissesKeyboard(.interactively).accessibilityIdentifier("panel.scroll")
        }
        .background(Palette.base.ignoresSafeArea())
        .foregroundStyle(Palette.ink)
        .tint(Palette.dark)
    }
}

@MainActor
struct Paywall: View {
    @ObservedObject var purchases: Purchases
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                IconAction(key: "action.close", system: "xmark", id: "paywall.close", action: close)
            }.padding(.horizontal, 17).padding(.vertical, 3)
            ViewThatFits(in: .vertical) {
                details(expandHero: true)
                ScrollView { details(expandHero: false) }.accessibilityIdentifier("paywall.scroll")
            }
            buttons
        }
        .background(Palette.base.ignoresSafeArea())
        .foregroundStyle(Palette.ink)
        .task { await purchases.load() }
        .onChange(of: purchases.hasPro) { _, unlocked in if unlocked { close() } }
    }

    private func details(expandHero: Bool) -> some View {
        VStack(spacing: 9) {
            hero(expanded: expandHero)
            benefits
            Text(L.t("paywall.free")).font(.footnote.bold()).frame(maxWidth: .infinity, alignment: .leading)
                .padding(9).background(Palette.lemonSoft, in: RoundedRectangle(cornerRadius: 13))
            price
            if let notice = purchases.notice { NoticeBar(text: notice) { purchases.notice = nil } }
        }.padding(.horizontal, 17).padding(.bottom, 5)
    }

    private func hero(expanded: Bool) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                avatar("robot", size: 56, fill: Palette.lemonSoft).rotationEffect(.degrees(-9))
                avatar("chipmunk", size: 74, fill: Color.white.opacity(0.8))
                avatar("monster", size: 56, fill: Palette.coralSoft).rotationEffect(.degrees(9))
            }.padding(.vertical, 2).accessibilityHidden(true)
            Text(L.t("paywall.title")).font(.title.bold()).accessibilityIdentifier("paywall.title")
            Text(L.t("paywall.promise")).font(.footnote.bold()).foregroundStyle(Palette.muted)
        }
        .multilineTextAlignment(.center).padding(10)
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil)
        .background(Palette.hero, in: RoundedRectangle(cornerRadius: 21))
    }

    private func avatar(_ id: String, size: CGFloat, fill: Color) -> some View {
        Image(id).resizable().scaledToFit().padding(7).frame(width: size, height: size)
            .background(fill, in: RoundedRectangle(cornerRadius: 17))
    }

    private var benefits: some View {
        VStack(spacing: 0) {
            benefit("paywall.effects", "music.note", Palette.lemonSoft)
            Divider()
            benefit("tune.title", "slider.horizontal.3", Palette.pale)
            Divider()
            benefit("home.video", "video", Palette.coralSoft)
            Divider()
            benefit("merge.title", "rectangle.stack", Palette.pale)
            Divider()
            benefit("code.presets", "number", Palette.lemonSoft)
            Divider()
            benefit("voice.library", "waveform.badge.plus", Palette.coralSoft)
            Divider()
            benefit("live.title", "headphones", Palette.pale)
            Divider()
            benefit("privacy.title", "lock.shield", Palette.lemonSoft)
        }.padding(.horizontal, 9).card()
    }

    private func benefit(_ key: String, _ symbol: String, _ fill: Color) -> some View {
        HStack(spacing: 9) {
            IconChip(system: symbol, fill: fill, side: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(L.t(key)).font(.subheadline.bold())
                Text(L.t(key + ".benefit")).font(.caption2).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4).frame(minHeight: 47)
    }

    private var price: some View {
        HStack(spacing: 7) {
            if let price = purchases.price {
                Text(price).font(.title2.bold()).accessibilityIdentifier("paywall.price")
                Text(L.t("paywall.once")).font(.footnote).foregroundStyle(Palette.muted)
            } else if purchases.loading {
                ProgressView().accessibilityLabel(Text(L.t("purchase.loading")))
            } else if !Launch.seed {
                Button(L.t("purchase.retry")) { Task { await purchases.load() } }
                    .font(.footnote.bold()).tint(Palette.dark).frame(minHeight: 44)
                    .accessibilityIdentifier("paywall.retry")
            }
        }.frame(maxWidth: .infinity)
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            ActionButton(title: L.t("paywall.title"), symbol: "lock.open", id: "paywall.buy") {
                Task { await purchases.buy() }
            }
            .disabled(purchases.product == nil || purchases.busy)
            .opacity(purchases.product == nil && !Launch.screenshots ? 0.58 : 1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 19) { restore; continueFree }
                VStack(spacing: 0) { restore; continueFree }
            }
        }.padding(.horizontal, 17).padding(.vertical, 3)
            .background(Palette.base.ignoresSafeArea(edges: .bottom))
    }

    private var restore: some View {
        Button(L.t("purchase.restore")) { Task { await purchases.restore() } }
            .font(.footnote.bold()).foregroundStyle(Palette.dark).frame(minHeight: 44)
            .accessibilityIdentifier("paywall.restore").disabled(purchases.busy)
    }

    private var continueFree: some View {
        Button(L.t("paywall.freeContinue"), action: close)
            .font(.footnote.bold()).foregroundStyle(Palette.dark).frame(minHeight: 44)
            .accessibilityIdentifier("paywall.continue")
    }
}

@MainActor
struct MorePanel: View {
    @ObservedObject var model: AppModel
    @State private var showPrivacy = false
    var body: some View {
        SheetBody(key: "more.title", close: { model.panel = nil }) {
            row("exports.title", "tray.full", "more.exports") { model.panel = .exports }
            row("code.presets", "waveform.path", "more.presets") { model.panel = .presets }
            row("code.title", "number", "more.code") { model.panel = .code }
            row("merge.title", "rectangle.stack", "more.merge") { model.panel = model.purchases.hasPro ? .merge : .paywall }
            if !model.purchases.hasPro {
                row("paywall.title", "lock.open", "more.paywall") { model.panel = .paywall }
            }
            row("purchase.restore", "arrow.clockwise", "more.restore") { Task { await model.purchases.restore() } }
                .disabled(model.purchases.busy)
            StudioVoiceDownloadRow(download: model.studioVoiceDownload, management: true,
                                   canDownload: model.canCreateVoice)
            row("more.privacy", "hand.raised", "more.privacy") { showPrivacy.toggle() }
            if showPrivacy { Text(L.t("more.local")).font(.footnote).foregroundStyle(Palette.muted) }
            ShareLinkButton()
            if let notice = model.purchases.notice { NoticeBar(text: notice) { model.purchases.notice = nil } }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            let feedbackAddress: URLComponents? = {
                var components = URLComponents(string: "mailto:2522855586@qq.com")
                components?.queryItems = [URLQueryItem(name: "subject", value: "Voice Changer \(version) Feedback")]
                return components
            }()
            if let feedbackAddress, let feedbackURL = feedbackAddress.url {
                let email = feedbackAddress.path
                Link(destination: feedbackURL) {
                    HStack(spacing: 10) {
                        Image(systemName: "envelope").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L.t("more.feedback")).font(.subheadline.weight(.semibold))
                            Text(L.f("more.feedbackNote", email)).font(.caption).foregroundStyle(Palette.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("more.feedback")
            }
        }
    }

    private func row(_ key: String, _ symbol: String, _ id: String, action: @escaping () -> Void) -> some View {
        ActionButton(title: L.t(key), symbol: symbol, id: id, prominent: false, action: action)
    }
}

@MainActor
struct ExportLibraryPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SheetBody(key: "exports.title", close: { model.panel = nil }) {
            if model.savedOutputs.isEmpty {
                Label(L.t("exports.empty"), systemImage: "tray").font(.footnote).foregroundStyle(Palette.muted)
            }
            ForEach(model.savedOutputs) { record in
                Button { model.openSavedResult(record) } label: {
                    HStack(spacing: 9) {
                        IconChip(system: record.privateAudio == true ? "lock.shield" : (record.video ? "film" : "waveform"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.title).font(.subheadline.bold())
                            Text("\(record.effectName) · \(L.time(record.duration))")
                                .font(.caption).foregroundStyle(Palette.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(8).frame(minHeight: 44).card().contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("exports.open." + record.id.uuidString)
            }
        }
    }
}

struct ShareLinkButton: View {
    var body: some View {
        Link(destination: URL(string: "https://hgsldswk-alt.github.io/voicechanger-support/")!) {
            Label(L.t("more.support"), systemImage: "envelope")
                .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(Palette.dark).background(Palette.pale, in: RoundedRectangle(cornerRadius: 14))
        }.accessibilityIdentifier("more.support")
    }
}

@MainActor
struct TunePanel: View {
    @ObservedObject var model: AppModel
    private var semitones: Int { model.selected.semitones }
    private var speed: Int { model.selected.speedPercent }

    var body: some View {
        SheetBody(key: "tune.title", close: { model.pausePreview(); model.panel = nil }) {
            VStack(alignment: .leading, spacing: 11) {
                valueRow("tune.pitch", value: L.f("tune.pitchValue", semitones))
                Slider(value: Binding(get: { Double(semitones) }, set: { apply(pitch: Int($0.rounded())) }),
                       in: -12...12, step: 1) { Text(L.t("tune.pitch")) }
                    .accessibilityIdentifier("tune.pitch")
                valueRow("tune.speed", value: String(format: "%.2f×", Double(speed) / 100))
                Slider(value: Binding(get: { Double(speed) }, set: { apply(rate: Int($0.rounded())) }),
                       in: 50...200, step: 5) { Text(L.t("tune.speed")) }
                    .accessibilityIdentifier("tune.speed")
            }
            .padding(12).card(radius: 16)
            ViewThatFits(in: .horizontal) {
                quickPresets
                ScrollView(.horizontal) { quickPresets }
                    .scrollIndicators(.hidden)
            }
            .padding(.vertical, 5)
            ActionButton(title: L.t(model.previewing ? "editor.pause" : "editor.play"),
                         symbol: "playpause", id: "tune.preview", prominent: false) {
                model.togglePlayback()
            }
            ActionButton(title: L.t("code.save"), symbol: "bookmark", id: "tune.save") { model.savePreset() }
            ActionButton(title: L.t("code.copy"), symbol: "number", id: "tune.copy", prominent: false) { model.copyPreset(model.selected) }
            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
        }.onDisappear { model.pausePreview() }
    }

    private var quickPresets: some View {
        HStack(spacing: 5) {
            preset("tune.higher", symbol: "arrow.up", value: "+4", fill: Palette.pale, selected: semitones == 4) {
                apply(pitch: 4)
            }
            preset("tune.lower", symbol: "arrow.down", value: "−4", fill: Palette.pale, selected: semitones == -4) {
                apply(pitch: -4)
            }
            preset("tune.faster", symbol: "forward.fill", value: "1.25×", fill: Palette.lemonSoft, selected: speed == 125) {
                apply(rate: 125)
            }
            preset("tune.slower", symbol: "backward.fill", value: "0.8×", fill: Palette.coralSoft, selected: speed == 80) {
                apply(rate: 80)
            }
            preset("tune.reset", symbol: "arrow.counterclockwise", value: nil, fill: Palette.pale,
                   selected: false) { apply(pitch: 0, rate: 100) }
        }
    }

    private func preset(_ key: String, symbol: String, value: String?, fill: Color, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        let title = L.t(key == "tune.reset" ? "tune.reset.short" : key)
        return Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
                Text(title).font(.caption.bold())
                if let value { Text(value).font(.caption2.monospacedDigit()) }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6).padding(.vertical, 8)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 65)
            .foregroundStyle(selected ? Color.white : Palette.dark)
            .background(selected ? Palette.dark : fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(key == "tune.reset" ? L.t("tune.reset") : title))
        .accessibilityValue(Text(value ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(key)
    }

    private func apply(pitch: Int? = nil, rate: Int? = nil) {
        var settings = model.selected
        settings.semitones = pitch ?? semitones
        settings.speedPercent = rate ?? speed
        model.update(settings, audition: model.previewing)
    }

    private func valueRow(_ key: String, value: String) -> some View {
        HStack {
            Text(L.t(key)).font(.headline)
            Spacer()
            Text(value).font(.subheadline.monospacedDigit()).accessibilityIdentifier(key + ".value")
        }
    }
}

@MainActor
struct CodePanel: View {
    @ObservedObject var model: AppModel
    @State private var text = ""
    @State private var attempted = false
    @State private var preview: Settings?
    @FocusState private var focused: Bool

    var body: some View {
        SheetBody(key: "code.title", close: { model.panel = nil }) {
            TextField(L.t("code.pasteHint"), text: $text, axis: .vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .lineLimit(2...4).padding(11).card()
                .focused($focused).accessibilityIdentifier("code.input")
                .onChange(of: text) { _, value in
                    if value.utf8.count > 256 { text = String(value.prefix(256)) }
                    preview = nil
                    attempted = false
                }
            if Launch.seed {
                ActionButton(title: L.t("seed.code"), symbol: "number", id: "seed.code", prominent: false) {
                    text = PresetCode.encode(Settings(effect: .robot))
                }
            }
            ActionButton(title: L.t("code.preview"), symbol: "eye", id: "code.preview") {
                focused = false
                preview = PresetCode.decode(text)
                attempted = true
            }
            if let preset = preview { detail(preset) }
            else if attempted {
                NoticeBar(text: L.t("code.invalid")) { attempted = false }.accessibilityIdentifier("code.invalid")
            }
        }
    }

    private func detail(_ preset: Settings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(preset.effect.name, systemImage: "waveform").font(.headline)
                .accessibilityIdentifier("code.previewEffect")
            Text(L.f("tune.summary", preset.semitones, Double(preset.speedPercent) / 100))
                .font(.footnote).foregroundStyle(Palette.muted)
            if preset.customized && !model.purchases.hasPro {
                Text(L.t("code.customLocked")).font(.footnote)
                ActionButton(title: L.t("code.basicApply"), symbol: "checkmark", id: "code.basicApply", prominent: false) {
                    model.loadPreset(Settings(effect: preset.effect))
                }
            }
            ActionButton(title: L.t("code.apply"), symbol: "checkmark", id: "code.apply") { model.loadPreset(preset) }
        }.padding(10).card()
    }
}

@MainActor
struct PresetsPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SheetBody(key: "code.presets", close: { model.panel = nil }) {
            if model.presets.isEmpty {
                Label(L.t("code.empty"), systemImage: "bookmark").font(.footnote).foregroundStyle(Palette.muted)
            }
            if model.draft != nil && model.purchases.hasPro {
                ActionButton(title: L.t("code.save"), symbol: "bookmark", id: "presets.save") { model.savePreset() }
            }
            ForEach(model.presets) { preset in
                HStack {
                    IconChip(system: "waveform")
                    Button { model.loadPreset(preset.settings) } label: {
                        VStack(alignment: .leading) {
                            Text(preset.settings.effect.name).font(.headline)
                            Text(L.f("tune.summary", preset.settings.semitones, Double(preset.settings.speedPercent) / 100))
                                .font(.caption)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("presets.load." + preset.id.uuidString)
                    IconAction(key: "code.copy", system: "doc.on.doc", id: "presets.copy." + preset.id.uuidString) {
                        model.copyPreset(preset.settings)
                    }
                }.padding(6).card()
            }
            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
        }
    }
}

@MainActor
struct MergePanel: View {
    @ObservedObject var model: AppModel
    @State private var importing = false
    @State private var editing = EditMode.active

    private var order: [Draft] {
        model.mergeOrder.compactMap { id in model.drafts.first { $0.id == id } }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L.t("merge.title")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                IconAction(key: "action.close", system: "xmark", id: "panel.close") { model.panel = nil }
            }.padding(.horizontal, 17)
            if let notice = model.notice {
                NoticeBar(text: notice) { model.notice = nil }.padding(.horizontal, 17)
            }
            List {
                Section(L.t("merge.order")) {
                    if order.isEmpty { Text(L.t("merge.hint")).font(.footnote).foregroundStyle(Palette.muted) }
                    ForEach(order) { entry in
                        HStack {
                            IconChip(system: "waveform")
                            Text(entry.title).lineLimit(2)
                            Spacer()
                            Button { model.previewMerge(entry) } label: {
                                Image(systemName: "play.fill").frame(width: 44, height: 44)
                            }.buttonStyle(.plain).accessibilityLabel(Text(L.t("editor.play")))
                                .accessibilityIdentifier("merge.play." + entry.id.uuidString)
                        }
                    }.onMove { source, destination in
                        var ids = model.mergeOrder
                        ids.move(fromOffsets: source, toOffset: destination)
                        model.saveMergeOrder(ids)
                    }.onDelete { offsets in
                        var ids = model.mergeOrder
                        ids.remove(atOffsets: offsets)
                        model.saveMergeOrder(ids)
                    }
                }
                Section(L.t("home.recent")) {
                    ForEach(model.drafts.filter { !$0.video }) { draft in
                        Button {
                            model.appendMergeDraft(draft)
                        } label: {
                            Label(draft.title, systemImage: model.mergeOrder.contains(draft.id) ? "checkmark.circle" : "plus.circle")
                                .frame(minHeight: 35)
                        }.accessibilityIdentifier("merge.add." + draft.id.uuidString)
                            .disabled(model.mergeOrder.contains(draft.id))
                    }
                }
            }.environment(\.editMode, $editing).scrollContentBackground(.hidden)
                .accessibilityIdentifier("merge.list")
            ActionButton(title: L.t("merge.files"), symbol: "folder", id: "merge.files", prominent: false) { importing = true }
                .padding(.horizontal, 17)
            ActionButton(title: L.t("merge.combine"), symbol: "rectangle.stack", id: "merge.combine") {
                let items = order
                model.panel = nil
                model.merge(items)
            }.disabled(order.count < 2).padding(.horizontal, 17).padding(.bottom, 8)
        }
        .background(Palette.base.ignoresSafeArea())
        .foregroundStyle(Palette.ink)
        .fileImporter(isPresented: $importing, allowedContentTypes: MediaIO.audioTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.importMergeFiles(urls)
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.display(error) }
            }
        }
        .overlay {
            if let progress = model.progress, model.panel == .merge {
                ZStack {
                    Color.black.opacity(0.16).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView(value: progress).accessibilityIdentifier("merge.progress")
                        ActionButton(title: L.t("action.cancel"), symbol: "xmark", id: "merge.cancel", prominent: false) {
                            model.cancel()
                        }
                    }.padding(16).frame(maxWidth: 280).card()
                }.accessibilityAddTraits(.isModal)
            }
        }
        .onDisappear { model.completedAudio?.pause() }
    }
}

struct TextSpeechPanel: View {
    @ObservedObject var model: AppModel
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        SheetBody(key: "home.text", close: { model.panel = nil },
                  finishEditing: editing ? { editing = false } : nil) {
            ActiveVoiceBadge(name: model.selected.name)
            TextEditor(text: Binding(get: { text }, set: { text = String($0.prefix(Speech.maxCharacters)) }))
                .focused($editing)
                .frame(minHeight: 140)
                .padding(8)
                .background(Palette.pale, in: RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(L.t("text.placeholder")).foregroundStyle(Palette.muted).padding(14).allowsHitTesting(false)
                    }
                }
                .accessibilityIdentifier("text.input")
            Text(L.f("text.count", text.count, Speech.maxCharacters)).font(.caption).foregroundStyle(Palette.muted)
            ActionButton(title: L.t("text.share"), symbol: "square.and.arrow.up", id: "text.share") {
                editing = false
                model.importText(text, share: true)
            }
            .disabled(empty || model.working)
            ActionButton(title: L.t("text.make"), symbol: "waveform", id: "text.make", prominent: false) {
                editing = false
                model.importText(text, share: false)
            }.disabled(empty || model.working)
            if let notice = model.notice { NoticeBar(text: notice) { model.notice = nil } }
        }.interactiveDismissDisabled(editing)
    }

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
