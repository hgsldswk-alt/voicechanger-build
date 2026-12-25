import Foundation

struct Draft: Codable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let duration: Double
    let wave: [Double]
    let picture: String?
    let date: Date
    var settings: Settings
    var joins: [Double]? = nil
    var caption: String? = nil

    var video: Bool { picture != nil }
}

struct SavedPreset: Codable, Identifiable, Sendable {
    let id: UUID
    let settings: Settings
}

struct Workspace: Sendable {
    let root: URL
    private var fm: FileManager { .default }
    var work: URL { root.appendingPathComponent("Work", isDirectory: true) }
    private var takes: URL { root.appendingPathComponent("Takes", isDirectory: true) }
    private var drafts: URL { root.appendingPathComponent("Drafts", isDirectory: true) }
    private var exports: URL { root.appendingPathComponent("Exports", isDirectory: true) }

    @MainActor
    static func application() -> Workspace {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        if Launch.seed, let seed = ProcessInfo.processInfo.environment["VOICECHANGER_SANDBOX"], let id = UUID(uuidString: seed) {
            return Workspace(root: base.appendingPathComponent("VoiceChangerTests/\(id.uuidString)", isDirectory: true))
        }
        #endif
        return Workspace(root: base.appendingPathComponent("VoiceChanger", isDirectory: true))
    }

    func prepare() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if fm.fileExists(atPath: work.path) { try fm.removeItem(at: work) }
        for folder in [work, takes, drafts, exports] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    func stage(recording: Bool = false) throws -> URL {
        let url = (recording ? takes : work).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func discard(_ url: URL) { try? fm.removeItem(at: url) }
    func pendingTakes() throws -> [URL] {
        try fm.contentsOfDirectory(at: takes, includingPropertiesForKeys: nil).filter {
            UUID(uuidString: $0.lastPathComponent) != nil
        }
    }

    func recoverTake(in stage: URL) throws -> MediaInfo {
        let raw = stage.appendingPathComponent("take.caf")
        let audio = stage.appendingPathComponent("audio.caf")
        if fm.fileExists(atPath: raw.path) { try fm.moveItem(at: raw, to: audio) }
        return try MediaIO.inspect(audio)
    }

    func audio(_ draft: Draft) -> URL { folder(draft).appendingPathComponent("audio.caf") }
    func picture(_ draft: Draft) -> URL? { draft.picture.map { folder(draft).appendingPathComponent($0) } }
    func result(_ record: ExportRecord) -> URL { exports.appendingPathComponent(record.fileName) }
    private func folder(_ draft: Draft) -> URL { drafts.appendingPathComponent(draft.id.uuidString, isDirectory: true) }

    func listDrafts() throws -> [Draft] {
        let folders = try fm.contentsOfDirectory(at: drafts, includingPropertiesForKeys: nil)
        return folders.compactMap { directory in
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let draft: Draft = try? read(directory.appendingPathComponent("draft.json")),
                  draft.id.uuidString == directory.lastPathComponent,
                  fm.fileExists(atPath: audio(draft).path),
                  picture(draft).map({ fm.fileExists(atPath: $0.path) }) ?? true else { return nil }
            return draft
        }.sorted { $0.date > $1.date }
    }

    func add(_ draft: Draft, stage: URL) throws {
        try write(draft, to: stage.appendingPathComponent("draft.json"))
        try fm.moveItem(at: stage, to: folder(draft))
    }

    func save(_ draft: Draft) throws { try write(draft, to: folder(draft).appendingPathComponent("draft.json")) }
    func delete(_ draft: Draft) throws { try fm.removeItem(at: folder(draft)) }

    func loadLedger() throws -> ProgressLedger { try load("progress", fallback: ProgressLedger()) }
    func saveLedger(_ ledger: ProgressLedger) throws { try write(ledger, to: manifest("progress")) }
    func loadPresets() throws -> [SavedPreset] { try load("presets", fallback: []) }
    func loadVoices() throws -> VoiceLibrary { try load("voices", fallback: VoiceLibrary()) }
    func saveVoices(_ library: VoiceLibrary) throws { try write(library, to: manifest("voices")) }
    func voicePreview(_ style: VoiceStyle) -> URL {
        root.appendingPathComponent("voice-" + style.id.uuidString + ".m4a")
    }

    func voiceConsent(_ style: VoiceStyle) -> URL {
        root.appendingPathComponent("voice-" + style.id.uuidString + "-consent.caf")
    }

    func putVoice(_ style: VoiceStyle, preview: Data, consent: URL, library: VoiceLibrary) throws {
        let file = voicePreview(style)
        let evidence = voiceConsent(style)
        do {
            try preview.write(to: file, options: .atomic)
            try fm.copyItem(at: consent, to: evidence)
            try saveVoices(library)
        } catch {
            discard(file)
            discard(evidence)
            throw error
        }
    }
    func loadMerge() throws -> [UUID] { try load("merge", fallback: []) }
    func saveMerge(_ ids: [UUID]) throws { try write(ids, to: manifest("merge")) }
    func savePresets(_ presets: [SavedPreset]) throws { try write(presets, to: manifest("presets")) }

    func removeUnregisteredExports(_ ledger: ProgressLedger) throws {
        let registered = Set(ledger.exports.map(\.fileName))
        for url in try fm.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
            where UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil && !registered.contains(url.lastPathComponent) {
            try fm.removeItem(at: url)
        }
    }

    func putResult(from staged: URL, record: ExportRecord, ledger: ProgressLedger) throws {
        let file = result(record)
        try fm.moveItem(at: staged, to: file)
        do { try saveLedger(ledger) }
        catch {
            discard(file)
            throw error
        }
    }

    private func manifest(_ name: String) -> URL { root.appendingPathComponent(name + ".json") }

    private func load<T: Decodable>(_ name: String, fallback: T) throws -> T {
        let url = manifest(name)
        return fm.fileExists(atPath: url.path) ? try read(url) : fallback
    }
    private func read<T: Decodable>(_ url: URL) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }
    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
