import XCTest

final class FlowUITests: XCTestCase {
    private enum StoreLanguage: String, CaseIterable {
        case english = "en", simplified = "zh-Hans", traditional = "zh-Hant", japanese = "ja"

        var locale: String {
            switch self {
            case .english: return "en_US"
            case .simplified: return "zh_CN"
            case .traditional: return "zh_TW"
            case .japanese: return "ja_JP"
            }
        }

        var sampleRecording: String {
            switch self {
            case .english: return "Sample Recording"
            case .simplified: return "样例录音"
            case .traditional: return "樣例錄音"
            case .japanese: return "サンプル録音"
            }
        }

        var typingExample: String {
            switch self {
            case .english: return "Happy birthday, Mia! I saved you the last slice of cake."
            case .simplified: return "米娅，生日快乐！最后一块蛋糕我给你留着呢。"
            case .traditional: return "米婭，生日快樂！最後一塊蛋糕我幫你留著喔。"
            case .japanese: return "ミア、お誕生日おめでとう！最後のケーキ、取っておいたよ。"
            }
        }

        var portraitCaption: String {
            switch self {
            case .english: return "The last slice of cake is yours, Mia!"
            case .simplified: return "最后一块蛋糕归你啦，米娅！"
            case .traditional: return "最後一塊蛋糕留給你啦，米婭！"
            case .japanese: return "最後のケーキはミアの分だよ！"
            }
        }
    }

    private var app: XCUIApplication!
    private var sandbox = UUID()

    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 900
        app = XCUIApplication()
        sandbox = UUID()
    }

    func testReverseSingingChallengeFlowAndParty() throws {
        app.resetAuthorizationStatus(for: .microphone)
        launch()
        require("paywall.close")
        tap("paywall.close")
        tap("home.challenge")
        requireText("challenge.left")
        try shot("flow-challenge-01-start")
        let party = app.switches["challenge.party"].firstMatch
        XCTAssertTrue(party.waitForExistence(timeout: 15))
        party.tap()
        let grant = NSPredicate(format: "label IN %@", ["Allow", "OK", "允许", "允許", "好"])
        let monitor = addUIInterruptionMonitor(withDescription: "Microphone permission") { alert in
            guard ["microphone", "麦克风", "麥克風"].contains(where: { alert.label.localizedCaseInsensitiveContains($0) }) else { return false }
            let allow = alert.buttons.matching(grant).firstMatch
            guard allow.exists else { return false }
            allow.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        tap("challenge.recordA")
        let systemUI = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(systemUI.buttons.matching(grant).firstMatch.waitForExistence(timeout: 15), "First-use microphone prompt")
        app.staticTexts["challenge.left"].firstMatch.tap()
        require("challenge.stopA")
        try shot("flow-challenge-02-recording")
        sleep(2)
        tap("challenge.stopA")
        require("challenge.recordB")
        tap("challenge.recordB")
        require("challenge.stopB")
        sleep(2)
        tap("challenge.stopB")
        requireText("challenge.score", timeout: 60)
        require("challenge.play.original")
        require("challenge.play.yours")
        require("challenge.share")
        try shot("flow-challenge-03-score")
        let listed = app.descendants(matching: .any)["challenge.board"].firstMatch.waitForExistence(timeout: 5)
        XCTAssertTrue(app.staticTexts["challenge.left"].firstMatch.label.contains(listed ? "2" : "3"))
        tap("challenge.next")
        require("challenge.recordB")
        try shot("flow-challenge-04-next")
    }

    func testFreeFlowAndPremiumExport() throws {
        launch()
        require("paywall.close")
        tap("paywall.close")
        tap("seed.audio")
        requireText("editor.title")
        tap("effect.chipmunk")
        let preview = button("editor.play")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertEqual(preview.label, "Pause")
        tap("editor.export")
        requireText("result.saved")
        tap("result.card")
        require("share.sendCard")
        tap("share.tags")
        tap("panel.close")

        tap("result.edit")
        tap("effect.phone")
        requireText("editor.remaining")
        XCTAssertEqual(app.staticTexts["editor.remaining"].firstMatch.label, "1 free export left for this effect")
        tap("editor.export")
        requireText("result.saved")
        tap("result.edit")
        XCTAssertEqual(app.staticTexts["editor.remaining"].firstMatch.label, "Free export used for this effect")
        tap("editor.export")
        require("paywall.continue")
        tap("paywall.continue")
        tap("editor.more")
        tap("more.code")
        tap("seed.code")
        tap("code.preview")
        requireText("code.previewEffect")
        XCTAssertEqual(app.staticTexts["code.previewEffect"].firstMatch.label, "Robot")
        tap("code.apply")
        XCTAssertEqual(app.staticTexts["editor.current"].firstMatch.label, "Robot")

        app.terminate()
        launch()
        require("home.record")
        XCTAssertFalse(button("paywall.close").exists)
        let draft = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "draft.open.")).firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        if !draft.isHittable { app.scrollViews["home.scroll"].firstMatch.swipeUp() }
        draft.tap()
        XCTAssertEqual(app.staticTexts["editor.current"].firstMatch.label, "Robot")
    }

    func testVideoFixtureAndExport() throws {
        launch(["-skip-first-paywall", "-seed-pro"])
        tap("home.video")
        tap("seed.video")
        requireText("editor.title")
        tap("effect.alien")
        tap("editor.export")
        requireText("result.saved")
        require("result.photos")
    }

    func testVoiceStyleTrialLibraryShareAndRecent() throws {
        launch(["-skip-first-paywall"])
        tap("voice.library")
        XCTAssertEqual(app.staticTexts["voice.trialState"].label, "1 free creation")
        requireText("voice.consent.statement")
        XCTAssertEqual(app.staticTexts["voice.consent.statement"].label,
                       "I agree to let this app create an AI voice effect from my voice on this device.")
        XCTAssertFalse(button("voice.record").exists)
        XCTAssertFalse(button("voice.reference").exists)
        XCTAssertFalse(button("voice.import").exists)
        try shot("paid-02-consent")
        tap("voice.consent.record")
        tap("voice.record")
        let use = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "voice.use.")).firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 60))
        XCTAssertEqual(app.staticTexts["voice.trialState"].label, "Free creation used")
        try shot("store-en-06-my-voices")
        if !use.isHittable { app.scrollViews.allElementsBoundByIndex.last?.swipeUp() }
        use.tap()
        tap("seed.audio")
        XCTAssertEqual(app.staticTexts["editor.current"].firstMatch.label, "My Voice 1")
        tap("editor.export")
        requireText("result.saved")
        requireText("AI Voice Effect")
        tap("result.home")
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.recentVoice.")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 12))
        XCTAssertTrue(recent.label.contains("My Voice 1"))
        app.terminate()
        launch(["-skip-first-paywall"])
        tap("voice.library")
        require("voice.unlock")
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "voice.use.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30))
        let savedID = saved.identifier.dropFirst("voice.use.".count)
        tap("voice.details.\(savedID)")
        requireText("voice.consent.date")
        tap("voice.consent.play")
        tap("voice.share.\(savedID)")
        requireShare()
    }

    func testVoiceModelNotDownloadedStillAllowsExistingVoiceCreation() {
        launch(["-skip-first-paywall", "-seed-pro", "-studiovoice-not-installed"])
        tap("voice.library")
        requireText("voice.model.wifi")
        require("voice.model.download")
        tap("voice.consent.record")
        tap("voice.record")
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "voice.use.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 60))
    }

    func testVoiceModelAlreadyDownloadedCanBeRemoved() {
        launch(["-skip-first-paywall", "-seed-pro", "-studiovoice-installed"])
        tap("voice.library")
        requireText("voice.model.installed")
        XCTAssertFalse(button("voice.model.download").exists)
        tap("panel.close")
        tap("home.more")
        tap("voice.model.remove")
        require("voice.model.manage")
    }

    func testLivePaywallAndPushToTalk() throws {
        launch(["-skip-first-paywall"])
        tap("live.title")
        require("paywall.close")
        tap("paywall.close")
        tap("walkie.title")
        try shot("store-en-08-walkie")
        let hold = button("walkie.hold")
        XCTAssertTrue(hold.waitForExistence(timeout: 15))
        hold.press(forDuration: 0.9)
        let playing = app.descendants(matching: .any)["walkie.playing"].firstMatch
        XCTAssertTrue(playing.waitForExistence(timeout: 12))
        app.terminate()
        launch(["-skip-first-paywall", "-seed-pro"])
        tap("live.title")
        tap("live.toggle")
        let active = app.descendants(matching: .any)["live.active"].firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 12))
        try shot("store-en-07-live")
        tap("live.toggle")
        XCTAssertFalse(active.exists)
    }

    func testTypingUsesSelectedVoiceAndShares() {
        launch(["-skip-first-paywall"])
        tap("seed.audio")
        tap("effect.robot")
        tap("editor.text")
        fillEditor("text.input", with: StoreLanguage.english.typingExample)
        tap("text.share")
        requireShare()
    }

    func testFreeWeChatAndPortraitShare() {
        launch(["-skip-first-paywall"])
        tap("seed.audio")
        tap("editor.wechat")
        requireShare()
        app.terminate()
        sandbox = UUID()
        launch(["-skip-first-paywall"])
        tap("seed.audio")
        tap("editor.social")
        fillEditor("social.caption", with: StoreLanguage.english.portraitCaption)
        tap("social.make")
        requireShare()
    }

    func testTuneQuickPresetsApplyAndReset() {
        launch(["-skip-first-paywall", "-seed-pro"])
        tap("seed.audio")
        tap("editor.tune")
        requireText("tune.pitch.value")
        let pitch = app.staticTexts["tune.pitch.value"].firstMatch
        let speed = app.staticTexts["tune.speed.value"].firstMatch

        tap("tune.higher")
        XCTAssertEqual(pitch.label, "+4 semitones")
        tap("tune.faster")
        XCTAssertEqual(speed.label, "1.25×")
        XCTAssertEqual(pitch.label, "+4 semitones")
        tap("tune.lower")
        XCTAssertEqual(pitch.label, "-4 semitones")
        XCTAssertEqual(speed.label, "1.25×")
        tap("tune.slower")
        XCTAssertEqual(speed.label, "0.80×")
        tap("tune.reset")
        XCTAssertEqual(pitch.label, "+0 semitones")
        XCTAssertEqual(speed.label, "1.00×")
    }

    func testStoreScreenshots() throws {
        for language in StoreLanguage.allCases {
            sandbox = UUID()
            try runReviewDemo(language: language, store: true)
            app.terminate()
            sandbox = UUID()
            launch(["-skip-first-paywall", "-seed-pro", "-store-shots", "-shot-home"], language: language)
            require("home.record")
            let draft = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "draft.open.")).firstMatch
            XCTAssertTrue(draft.waitForExistence(timeout: 35))
            XCTAssertTrue(draft.label.contains(language.sampleRecording) || draft.staticTexts[language.sampleRecording].exists)
            try shot("store-\(language.rawValue)-04-record")
            app.terminate()

            launch(["-skip-first-paywall", "-seed-pro", "-store-shots", "-shot-editor"], language: language)
            requireText("editor.title")
            try captureFilledScreens(language)
            tap("effect.chipmunk")
            tap("editor.category.people")
            require("effect.girl")
            XCTAssertTrue(button("editor.category.all").isHittable)
            XCTAssertTrue(button("editor.category.people").isHittable)
            try shot("store-\(language.rawValue)-05-effects")
            tap("editor.export")
            requireText("result.saved")
            requireText(language.sampleRecording)
            try shot("store-\(language.rawValue)-08-share")
            tap("result.edit")
            tap("editor.tune")
            require("tune.save")
            for preset in ["tune.higher", "tune.lower", "tune.faster", "tune.slower", "tune.reset"] {
                XCTAssertTrue(button(preset).isHittable, "\(language.rawValue): \(preset)")
            }
            try shot("store-\(language.rawValue)-07-tune")
            app.terminate()

            launch(["-skip-first-paywall", "-seed-pro", "-store-shots", "-shot-video"], language: language)
            requireText("editor.title")
            require("editor.export")
            try shot("store-\(language.rawValue)-06-video")
            app.terminate()
        }
        sandbox = UUID()
        launch(["-store-shots"], language: .english)
        require("paywall.close")
        try shot("paid-01-paywall")
    }

    private func captureFilledScreens(_ language: StoreLanguage) throws {
        tap("effect.robot")
        tap("editor.text")
        let text = fillEditor("text.input", with: language.typingExample)
        let makeText = button("text.make")
        let shareText = button("text.share")
        requireReady(makeText)
        requireReady(shareText)
        requireVisibleInPanel(text, makeText, shareText)
        try shot("store-\(language.rawValue)-09-text")
        tap("panel.close")

        tap("editor.social")
        let caption = fillEditor("social.caption", with: language.portraitCaption)
        let preview = app.images["social.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15), "social.preview")
        XCTAssertEqual(preview.value as? String, language.portraitCaption, "social.preview")
        let makeVideo = button("social.make")
        requireReady(makeVideo)
        requireVisibleInPanel(preview, caption, makeVideo)
        try shot("store-\(language.rawValue)-10-portrait")
        tap("panel.close")
    }

    func testReviewDemo() throws {
        try runReviewDemo(language: .english, store: false)
    }

    private func runReviewDemo(language: StoreLanguage, store: Bool) throws {
        let bundle = Bundle(for: Self.self)
        var environment: [String: String] = [:]
        var fixtures = ["reference", "new-line", "interview", "words"]
        if language == .english { fixtures.append("consent") }
        for item in fixtures {
            let filename = item == "words" ? "interview" : item
            let ext = item == "words" ? "json" : "wav"
            let url = try XCTUnwrap(bundle.url(forResource: filename, withExtension: ext, subdirectory: "ReviewSamples"))
            let key = "VC_REVIEW_" + item.uppercased().replacingOccurrences(of: "-", with: "_")
            environment[key] = try Data(contentsOf: url).base64EncodedString()
        }
        var flags = ["-skip-first-paywall", "-review-fixture"]
        if store { flags += ["-seed-pro", "-store-shots"] }
        launch(flags, language: language, environment: environment)
        require("home.record")
        try reviewStep("01-home", store: store)

        tap("voice.library")
        requireText("voice.consent.statement")
        try reviewStep("02-my-voices", store: store)
        tap("voice.consent.record")
        require("voice.record")
        try reviewStep("03-consent", store: store)
        tap("voice.record")
        require("voice.newLine", timeout: 90)
        try reviewStep("04-voice-generated", store: store)

        tap("voice.newLine")
        requireText("editor.title")
        XCTAssertTrue(app.descendants(matching: .any)["editor.voiceCard"].firstMatch.waitForExistence(timeout: 20))
        tap("editor.play")
        requireText("editor.voiceConverted", timeout: 90)
        if store { try shot("store-\(language.rawValue)-1") }
        try reviewStep("05-new-line-converted", store: store)

        tap("editor.home")
        tap("home.privacy")
        requireText("privacy.title")
        try reviewStep("06-privacy", store: store)
        tap("privacy.sample")
        require("privacy.export")
        let name = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Alex Morgan")).firstMatch
        let phone = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "415-555-0136")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 35))
        XCTAssertTrue(phone.waitForExistence(timeout: 35))
        XCTAssertTrue(name.isSelected && phone.isSelected)
        name.tap()
        XCTAssertFalse(name.isSelected)
        name.tap()
        XCTAssertTrue(name.isSelected)
        if store { try shot("store-\(language.rawValue)-2") }
        try reviewStep("07-marks-reviewed", store: store)

        tap("privacy.export")
        require("privacy.save")
        requireText("privacy.before.label")
        requireText("privacy.after.label")
        if store { try shot("store-\(language.rawValue)-3") }
        try reviewStep("08-export-compared", store: store)
        if !store {
            tap("privacy.before")
            tap("privacy.after")
            try reviewStep("09-protected-playback", store: store)
        }
    }

    private func reviewStep(_ step: String, store: Bool) throws {
        guard !store else { return }
        Thread.sleep(forTimeInterval: 2)
        try shot("review-" + step)
    }

    private func launch(_ flags: [String] = [], language: StoreLanguage = .english,
                        environment: [String: String] = [:]) {
        app.launchArguments = ["-seed", "-AppleLanguages", "(\(language.rawValue))",
                               "-AppleLocale", language.locale] + flags
        app.launchEnvironment = environment.merging(["VOICECHANGER_SANDBOX": sandbox.uuidString]) { _, sandbox in sandbox }
        app.launch()
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
    private func require(_ id: String, timeout: TimeInterval = 35) {
        XCTAssertTrue(button(id).waitForExistence(timeout: timeout), id)
    }
    private func requireText(_ id: String, timeout: TimeInterval = 45) {
        XCTAssertTrue(app.staticTexts[id].firstMatch.waitForExistence(timeout: timeout), id)
    }

    private func requireShare() {
        let share = app.descendants(matching: .any)["system.share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 90))
    }

    @discardableResult
    private func fillEditor(_ id: String, with text: String) -> XCUIElement {
        let input = app.textViews[id].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15), id)
        input.tap()
        input.typeText(text)
        XCTAssertEqual(input.value as? String, text, id)

        let done = button("panel.keyboard.done")
        requireReady(done)
        done.tap()
        let keyboard = app.keyboards.firstMatch
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !done.exists && !keyboard.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 10), .completed, "\(id): keyboard still open")
        XCTAssertTrue(input.exists, "\(id): the sheet closed when editing ended")
        XCTAssertEqual(input.value as? String, text, "\(id): text changed when editing ended")
        return input
    }

    private func requireReady(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.isEnabled && element.isHittable
        }, object: nil)
        if XCTWaiter.wait(for: [ready], timeout: 20) != .completed {
            let state = element.exists
                ? "enabled=\(element.isEnabled), hittable=\(element.isHittable), frame=\(element.frame)"
                : "missing"
            XCTFail("\(element): \(state)")
        }
    }

    private func requireVisibleInPanel(_ elements: XCUIElement...) {
        let scroll = app.scrollViews["panel.scroll"].firstMatch
        XCTAssertTrue(scroll.exists, "panel.scroll")
        let viewport = scroll.frame.insetBy(dx: -1, dy: -1)
        for element in elements {
            let frame = element.frame
            XCTAssertTrue(!frame.isEmpty && viewport.contains(frame), "\(element): \(frame) outside \(viewport)")
        }
    }

    private func tap(_ id: String) {
        let element = button(id)
        for _ in 0..<7 {
            if element.exists && element.isHittable { element.tap(); return }
            let panel = app.scrollViews["panel.scroll"].firstMatch
            let editor = app.scrollViews["editor.scroll"].firstMatch
            if panel.exists && panel.isHittable {
                panel.swipeUp()
            } else if editor.exists {
                editor.swipeUp()
            } else if let scroll = app.scrollViews.allElementsBoundByIndex.last, scroll.exists {
                scroll.swipeUp()
            } else {
                _ = element.waitForExistence(timeout: 5)
            }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 15) && element.isHittable, id)
        if element.isHittable { element.tap() }
    }

    private func shot(_ name: String) throws {
        let screen = app.screenshot()
        let attachment = XCTAttachment(screenshot: screen)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["SHOTS_DIR"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SHOTS_DIR"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try screen.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }
}
