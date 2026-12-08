import Foundation

struct Entitlement: Equatable {
    var purchasedPro = false
    var hasPro: Bool { Launch.freePeriod || purchasedPro }
}

struct ExportRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let draftID: UUID
    let title: String
    let settings: Settings
    let duration: Double
    let video: Bool
    let cover: Bool
    let usedPreview: Bool
    let date: Date
    var wave: [Double]? = nil
    var caption: String? = nil
    var voiceEngineVersion: Int? = nil
    var aiVoiceMarked: Bool? = nil
    var privateAudio: Bool? = nil

    var fileName: String {
        if privateAudio == true { return id.uuidString + ".wav" }
        return id.uuidString + (video ? ".mp4" : ".m4a")
    }
    var effectName: String { privateAudio == true ? L.t("privacy.title") : settings.name }
    var shareLabel: String? { settings.style == nil ? nil : L.t("voice.aiLabel") }
}

struct ProgressLedger: Codable {
    private(set) var exports: [ExportRecord] = []
    private(set) var milestones: Set<Int> = []
    private(set) var days: Set<String> = []
    private(set) var ratedVersions: Set<String> = []
    private(set) var lastRating: Date?
    private var firstPrivateClip: UUID?

    func canProtect(_ clip: UUID, hasPro: Bool) -> Bool {
        hasPro || firstPrivateClip == nil || firstPrivateClip == clip
    }

    mutating func commitPrivateClip(_ clip: UUID, hasPro: Bool) -> Bool {
        guard canProtect(clip, hasPro: hasPro) else { return false }
        if !hasPro { firstPrivateClip = clip }
        return true
    }

    func remaining(_ effect: Effect) -> Int {
        exports.contains { $0.settings.effect == effect && $0.usedPreview } ? 0 : 1
    }

    mutating func commit(_ record: ExportRecord, playable: Bool) -> Int? {
        guard playable, !exports.contains(where: { $0.id == record.id }),
              (!record.usedPreview || remaining(record.settings.effect) == 1) else { return nil }
        exports.append(record)
        guard [10, 50].contains(exports.count), milestones.insert(exports.count).inserted else { return nil }
        return exports.count
    }

    mutating func recordDay(_ date: Date, calendar: Calendar = .current) {
        let value = calendar.dateComponents([.year, .month, .day], from: date)
        if let year = value.year, let month = value.month, let day = value.day {
            days.insert("\(year)-\(month)-\(day)")
        }
    }

    mutating func requestRating(version: String, now: Date) -> Bool {
        guard days.count >= 3, exports.count >= 5, !ratedVersions.contains(version),
              lastRating.map({ now.timeIntervalSince($0) >= 90 * 86_400 }) ?? true else { return false }
        ratedVersions.insert(version)
        lastRating = now
        return true
    }
}
