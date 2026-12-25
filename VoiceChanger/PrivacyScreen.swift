import SwiftUI

@MainActor
struct PrivacyScreen: View {
    @ObservedObject var app: AppModel
    @StateObject private var session = PrivacySession()
    @Environment(\.scenePhase) private var phase
    @State private var importing = false
    @State private var saving: PrivacySession.Output?
    @State private var editingRange = false
    @State private var manualStart = 0.0
    @State private var manualEnd = 0.0
    @State private var focusedWord: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconAction(key: "action.home", system: "chevron.left", id: "privacy.home") {
                    session.close()
                    app.home()
                }
                Text(L.t("privacy.title")).font(.headline).frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("privacy.title")
                Image(systemName: "lock.shield").foregroundStyle(Palette.dark).frame(width: 44)
                    .accessibilityHidden(true)
            }.padding(.horizontal, 17)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let notice = session.notice { NoticeBar(text: notice) { session.notice = nil } }
                    if let busy = session.busy {
                        ProgressView(L.t(busy)).frame(maxWidth: .infinity).padding(10)
                        ActionButton(title: L.t("action.cancel"), symbol: "xmark", id: "privacy.cancel",
                                     prominent: false) { session.cancelWork() }
                    }
                    if let output = session.output, let clip = session.clip {
                        comparison(output, clip: clip)
                    } else if let clip = session.clip, !session.capturing {
                        review(clip)
                    }
                    if session.output == nil, session.busy == nil { intake }
                }.padding(.horizontal, 17).padding(.vertical, 9)
            }.accessibilityIdentifier("privacy.scroll")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let clip = session.clip, !session.capturing { footer(clip) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: MediaIO.audioTypes) { result in
            switch result {
            case .success(let url): session.importAudio(url)
            case .failure(let error): session.show(error)
            }
        }
        .sheet(item: $saving) { FileSaveSheet(url: $0.url).ignoresSafeArea() }
        .onChange(of: session.clip?.id) { _, _ in
            editingRange = false
            focusedWord = nil
        }
        .onChange(of: phase) { _, phase in if phase == .background { session.suspend() } }
    }

    private var intake: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("privacy.intakeDetail")).font(.subheadline).foregroundStyle(Palette.muted)
            Picker(L.t("privacy.language"), selection: $session.language) {
                Text(verbatim: "English").tag("en-US")
                Text(verbatim: "简体中文").tag("zh-CN")
                Text(verbatim: "繁體中文").tag("zh-TW")
                Text(verbatim: "日本語").tag("ja-JP")
            }.pickerStyle(.menu).disabled(session.capturing).accessibilityIdentifier("privacy.language")
            if session.capturing {
                Text(L.time(session.audio.elapsed)).monospacedDigit().font(.title2.bold())
                ActionButton(title: L.t("record.stop"), symbol: "stop.fill", id: "privacy.stop") {
                    session.stopRecording()
                }.disabled(!session.audio.recording)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { intakeButtons }
                    VStack { intakeButtons }
                }
                #if DEBUG
                if ReviewFixture.enabled, session.clip == nil {
                    ActionButton(title: L.t("privacy.sample"), symbol: "waveform", id: "privacy.sample",
                                 prominent: false) { session.loadReviewSample() }
                }
                #endif
            }
        }.padding(12).card(radius: 16)
    }

    @ViewBuilder private var intakeButtons: some View {
        ActionButton(title: L.t("privacy.record"), symbol: "mic.fill", id: "privacy.record") {
            session.startRecording()
        }
        ActionButton(title: L.t("home.import"), symbol: "square.and.arrow.down", id: "privacy.import",
                     prominent: false) { importing = true }
    }

    private func review(_ clip: PrivacySession.Clip) -> some View {
        let review = clip.review
        let marks = PrivacyAudio.appliedSpans(review.intervals, duration: clip.info.duration)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeading(key: "privacy.review")
                Text(L.t(review.recognitionFailed ? "privacy.recognitionFailed" : "privacy.reviewDetail"))
                    .font(.footnote).foregroundStyle(Palette.muted).accessibilityIdentifier("privacy.reviewDetail")
                PrivacyWave(info: clip.info, marks: marks, time: session.time) { time in
                    session.select(time)
                    focusWord(at: time)
                }
                    .accessibilityIdentifier("privacy.wave")
                HStack {
                    Text(L.time(session.time)).monospacedDigit()
                    Spacer()
                    Text(L.time(clip.info.duration)).monospacedDigit()
                }.font(.caption).foregroundStyle(Palette.muted)
                Slider(value: Binding(get: { session.time }, set: session.select), in: 0...clip.info.duration) { editing in
                    if !editing { focusWord(at: session.time) }
                }
                    .accessibilityLabel(Text(L.t("privacy.position"))).accessibilityIdentifier("privacy.position")
                ViewThatFits(in: .horizontal) {
                    HStack { previewButtons(clip) }
                    VStack { previewButtons(clip) }
                }
            }.padding(12).background(Palette.hero, in: RoundedRectangle(cornerRadius: 16))
            if !review.words.isEmpty { wordList(review) }
            if editingRange { manualEditor(clip.info.duration) }
            ForEach(Array(review.manual.enumerated()), id: \.element.id) { index, item in
                HStack {
                    Button {
                        session.preview(item.span)
                    } label: {
                        Label(L.time(item.span.start) + " – " + L.time(item.span.end), systemImage: "play.circle")
                            .frame(minHeight: 44)
                    }.buttonStyle(.plain)
                    Spacer()
                    IconAction(key: "privacy.remove", system: "trash", id: "privacy.manual.remove.\(index)") {
                        session.removeMark(item.id)
                    }
                }.padding(.horizontal, 10).card(radius: 14)
            }
            Picker(L.t("privacy.replacement"), selection: $session.replacement) {
                ForEach(PrivacyAudio.Replacement.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("privacy.replacement")
            Label(L.t("privacy.protectedVoice"), systemImage: "person.wave.2")
                .font(.footnote).foregroundStyle(Palette.muted)
        }.disabled(session.busy != nil)
    }

    @ViewBuilder private func previewButtons(_ clip: PrivacySession.Clip) -> some View {
        ActionButton(title: L.t(session.playback == .selection ? "editor.pause" : "privacy.listen"),
                     symbol: session.playback == .selection ? "pause.fill" : "play.fill", id: "privacy.listen",
                     prominent: false) { session.play(.selection) }
        ActionButton(title: L.t("privacy.manual"), symbol: "plus", id: "privacy.manual", prominent: false) {
            if !editingRange {
                manualStart = min(session.time, max(0, clip.info.duration - 0.5))
                manualEnd = min(clip.info.duration, manualStart + 1)
            }
            editingRange.toggle()
        }
    }

    private func wordList(_ review: PrivacyReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeading(key: "privacy.words")
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 7) {
                        ForEach(review.words) { word in
                            let marked = review.marked.contains(word.id)
                            Button { session.toggle(word) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: word.text).font(.subheadline.bold())
                                    if let kind = word.kind {
                                        Text(kind.title).font(.caption)
                                    }
                                }
                                .padding(.horizontal, 9).frame(minHeight: 49)
                                .foregroundStyle(Palette.ink)
                                .background(marked ? Palette.lemonSoft : Palette.pale, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .bottom) {
                                    if marked { Capsule().fill(Palette.ink).frame(height: 2).padding(.horizontal, 9) }
                                }
                            }.buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: word.text))
                                .accessibilityHint(Text(word.kind?.title ?? ""))
                                .accessibilityAddTraits(marked ? .isSelected : [])
                                .accessibilityIdentifier("privacy.word." + word.id.uuidString)
                                .id(word.id)
                        }
                    }.padding(.vertical, 2)
                }.scrollIndicators(.hidden)
                    .onChange(of: focusedWord) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
            }
        }
    }

    private func focusWord(at time: Double) {
        if let words = session.clip?.review.words {
            focusedWord = words.first { $0.span.end >= time }?.id ?? words.last?.id
        }
    }

    private func manualEditor(_ duration: Double) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Stepper(value: $manualStart, in: 0...duration, step: 0.1) {
                Text(L.f("privacy.manualStart", manualStart)).font(.footnote.bold()).monospacedDigit()
            }
            Slider(value: $manualStart, in: 0...duration)
                .accessibilityLabel(Text(L.f("privacy.manualStart", manualStart)))
                .accessibilityIdentifier("privacy.manual.start")
            Stepper(value: $manualEnd, in: 0...duration, step: 0.1) {
                Text(L.f("privacy.manualEnd", manualEnd)).font(.footnote.bold()).monospacedDigit()
            }
            Slider(value: $manualEnd, in: 0...duration)
                .accessibilityLabel(Text(L.f("privacy.manualEnd", manualEnd)))
                .accessibilityIdentifier("privacy.manual.end")
            let span = PrivacySpan(start: manualStart, end: manualEnd)
            ViewThatFits(in: .horizontal) {
                HStack { manualButtons(span) }
                VStack { manualButtons(span) }
            }.disabled(!span.valid)
        }.padding(10).card(radius: 16)
    }

    @ViewBuilder private func manualButtons(_ span: PrivacySpan) -> some View {
        ActionButton(title: L.t("privacy.listen"), symbol: "play.fill", id: "privacy.manual.play",
                     prominent: false) { session.preview(span) }
        ActionButton(title: L.t("privacy.mark"), symbol: "checkmark", id: "privacy.manual.add") {
            session.mark(span)
            editingRange = false
        }
    }

    private func comparison(_ output: PrivacySession.Output, clip: PrivacySession.Clip) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(key: "privacy.compare")
            Text(L.t("privacy.compareDetail")).font(.footnote).foregroundStyle(Palette.muted)
            comparisonCard("privacy.before", clip.info, .original,
                           marks: PrivacyAudio.appliedSpans(clip.review.intervals, duration: clip.info.duration))
            comparisonCard("privacy.after", output.info, .protected, marks: [])
        }.accessibilityElement(children: .contain).accessibilityIdentifier("privacy.comparison")
    }

    private func comparisonCard(_ key: String, _ info: MediaInfo, _ kind: PrivacySession.Playback,
                                marks: [PrivacySpan]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L.t(key)).font(.headline).accessibilityIdentifier(key + ".label")
                Spacer()
                Text(L.time(info.duration)).font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
            }
            PrivacyWave(info: info, marks: marks, time: session.playback == kind ? session.time : 0,
                        seek: nil).accessibilityHidden(true)
            ActionButton(title: L.t(session.playback == kind ? "editor.pause" : "editor.play"),
                         symbol: session.playback == kind ? "pause.fill" : "play.fill", id: key,
                         prominent: false) { session.compare(kind) }
                .accessibilityLabel(Text(L.t(key)))
                .accessibilityHint(Text(L.t(session.playback == kind ? "editor.pause" : "editor.play")))
        }.padding(12).card(radius: 16)
    }

    private func footer(_ clip: PrivacySession.Clip) -> some View {
        VStack(spacing: 5) {
            if let output = session.output {
                ActionButton(title: L.t("privacy.save"), symbol: "square.and.arrow.down", id: "privacy.save") {
                    session.suspend()
                    saving = output
                }
                ActionButton(title: L.t("privacy.edit"), symbol: "pencil", id: "privacy.edit",
                             prominent: false) { session.editResult() }
            } else {
                Text(L.t(trialMessage(for: clip)))
                    .font(.caption).foregroundStyle(Palette.muted)
                ActionButton(title: L.t("privacy.export"), symbol: "lock.shield", id: "privacy.export") {
                    editingRange = false
                    session.render(using: app)
                }.disabled(session.busy != nil)
            }
        }.padding(.horizontal, 17).padding(.vertical, 6).background(Palette.base)
    }

    private func trialMessage(for clip: PrivacySession.Clip) -> String {
        if app.purchases.hasPro { return "privacy.local" }
        return app.canProtect(clip.id) ? "privacy.trial" : "privacy.premium"
    }
}

private struct PrivacyWave: View {
    let info: MediaInfo
    let marks: [PrivacySpan]
    let time: Double
    let seek: ((Double) -> Void)?

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let width = size.width
                let height = size.height
                let scale = width / CGFloat(info.duration)
                for mark in marks {
                    let rect = CGRect(x: CGFloat(mark.start) * scale, y: 0,
                                      width: CGFloat(mark.end - mark.start) * scale, height: height)
                    context.fill(Path(rect), with: .color(Palette.lemonSoft))
                }
                let bin = width / CGFloat(max(1, info.wave.count))
                for (index, peak) in info.wave.enumerated() {
                    let fraction = (Double(index) + 0.5) / Double(info.wave.count)
                    let marked = marks.contains { $0.contains(fraction * info.duration) }
                    let bar = max(2, CGFloat(min(1, peak)) * (height - 8))
                    let rect = CGRect(x: CGFloat(index) * bin, y: (height - bar) / 2,
                                      width: max(0.5, bin * 0.65), height: bar)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(marked ? Palette.ink : Palette.dark))
                }
                let cursor = min(max(0, CGFloat(time) * scale), max(0, width - 2))
                context.fill(Path(CGRect(x: cursor, y: 0, width: 2, height: height)), with: .color(Palette.ink))
            }
            .background(Palette.pale, in: RoundedRectangle(cornerRadius: 9))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                if geometry.size.width > 0 { seek?(Double(value.location.x / geometry.size.width) * info.duration) }
            }, including: seek == nil ? .none : .all)
        }.frame(height: 62)
        .accessibilityHidden(true)
    }
}
