import Foundation

struct VoiceFeatures: Codable, Equatable, Sendable {
    let pitch: Float
    let syllables: Float
    let bands: [Float]
    let envelope: [Float]

    var valid: Bool {
        (60...500).contains(pitch) && (0...12).contains(syllables)
            && bands.count == 8 && bands.allSatisfy { (-160...0).contains($0) }
            && envelope.count == 513 && envelope.allSatisfy { (-30...20).contains($0) }
    }
}

struct VoiceStyle: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let features: VoiceFeatures
    var embedding: VoiceEmbedding? = nil
    var consent: VoiceConsent? = nil

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= 32 && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && features.valid && (embedding?.valid ?? true)
    }
}

struct VoiceConsent: Codable, Equatable, Sendable {
    let date: Date
    let locale: String
}

struct VoiceLibrary: Codable {
    private(set) var styles: [VoiceStyle] = []
    private(set) var trialUsed = false
    private(set) var recent: [Settings] = []

    mutating func add(_ style: VoiceStyle, usingTrial: Bool) -> Bool {
        guard style.valid, !styles.contains(where: { $0.id == style.id }),
              !usingTrial || !trialUsed else { return false }
        styles.insert(style, at: 0)
        if usingTrial { trialUsed = true }
        return true
    }

    mutating func use(_ settings: Settings) {
        guard settings.valid else { return }
        recent.removeAll {
            if let style = settings.style { return $0.style?.id == style.id }
            return $0.style == nil && $0.effect == settings.effect
        }
        recent.insert(settings, at: 0)
        recent = Array(recent.prefix(3))
    }

    mutating func storeEmbedding(from style: VoiceStyle) -> Bool {
        guard style.valid, let embedding = style.embedding,
              let index = styles.firstIndex(where: { $0.id == style.id && $0.embedding == nil }) else { return false }
        styles[index].embedding = embedding
        for index in recent.indices where recent[index].style?.id == style.id {
            recent[index].style?.embedding = embedding
        }
        return true
    }
}
