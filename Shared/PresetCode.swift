import Foundation

enum PresetCode {
    private static let fields: Set<String> = ["v", "effect", "pitch", "speed", "check"]

    static func encode(_ settings: Settings) -> String {
        let object: [String: Any] = [
            "v": 1, "effect": settings.effect.id, "pitch": settings.semitones,
            "speed": settings.speedPercent, "check": checksum(settings)
        ]
        guard settings.valid, settings.style == nil,
              let bytes = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else {
            return ""
        }
        return "VC1:" + bytes.base64EncodedString()
    }

    static func decode(_ input: String) -> Settings? {
        guard input.utf8.count <= 256 else { return nil }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("VC1:"),
              let bytes = Data(base64Encoded: String(value.dropFirst(4))),
              let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              Set(object.keys) == fields,
              let payload = try? JSONDecoder().decode(Payload.self, from: bytes),
              payload.v == 1 else { return nil }
        let settings = Settings(effect: payload.effect, semitones: payload.pitch, speedPercent: payload.speed)
        guard settings.valid, payload.check == checksum(settings), encode(settings) == value else { return nil }
        return settings
    }

    private struct Payload: Decodable {
        let v: Int
        let effect: Effect
        let pitch: Int
        let speed: Int
        let check: String
    }

    private static func checksum(_ value: Settings) -> String {
        let canonical = "1|\(value.effect.id)|\(value.semitones)|\(value.speedPercent)"
        let hash = canonical.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return String(format: "%08x", hash)
    }
}
