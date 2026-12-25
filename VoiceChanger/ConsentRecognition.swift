import Foundation
import Speech

enum ConsentRecognition {
    static let recordingLimit = 18.0
    static let threshold = 0.7

    static var locale: String {
        switch Bundle.main.preferredLocalizations.first {
        case "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        case "ja": return "ja-JP"
        default: return "en-US"
        }
    }

    @MainActor
    static func authorized() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    @MainActor
    static func verify(_ recording: URL, statement: String, locale: String) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw ConsentFailure.unavailable
        }
        let request = SFSpeechURLRecognitionRequest(url: recording)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let (results, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                continuation.yield(result.bestTranscription.formattedString)
                continuation.finish()
            } else if error != nil {
                continuation.finish(throwing: ConsentFailure.unread)
            }
        }
        defer { task.cancel() }
        let transcript = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                for try await text in results { return text }
                throw ConsentFailure.unread
            }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw ConsentFailure.unavailable
            }
            defer { group.cancelAll() }
            guard let text = try await group.next() else { throw ConsentFailure.unread }
            return text
        }
        try Task.checkCancellation()
        guard matches(transcript, statement: statement, locale: locale) else { throw ConsentFailure.unread }
    }

    static func matches(_ transcript: String, statement: String, locale: String) -> Bool {
        let spoken = normalized(transcript, locale: locale)
        let expected = normalized(statement, locale: locale)
        let affirmation: String
        switch locale {
        case "zh-CN", "zh-TW": affirmation = "我同意"
        case "ja-JP": affirmation = "同意します"
        default: affirmation = "iagree"
        }
        let negatives = ["iagreenot", "idontagree", "idonotagree", "idisagree", "icannotagree", "idontconsent",
                         "不同意", "不允許", "不允许", "同意しません", "同意しない", "同意できません"]
        guard spoken.contains(affirmation), !expected.isEmpty,
              !negatives.contains(where: { spoken.contains($0) }) else { return false }
        let target = Array(expected)
        var previous = Array(0...target.count)
        for (index, letter) in spoken.enumerated() {
            var row = [index + 1]
            for (column, targetLetter) in target.enumerated() {
                row.append(min(previous[column + 1] + 1, row[column] + 1,
                               previous[column] + (letter == targetLetter ? 0 : 1)))
            }
            previous = row
        }
        let similarity = 1 - Double(previous[target.count]) / Double(max(spoken.count, target.count))
        return similarity >= threshold
    }

    private static func normalized(_ text: String, locale: String) -> String {
        var value = text.folding(options: [.widthInsensitive], locale: nil).lowercased()
        if locale.hasPrefix("zh") {
            value = value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
        }
        if locale == "ja-JP" { value = value.replacingOccurrences(of: "エーアイ", with: "ai") }
        let letters = value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(letters))
    }
}

enum ConsentFailure: LocalizedError {
    case permission, unavailable, unread, required

    var errorDescription: String? {
        switch self {
        case .permission: return L.t("voice.consent.permission")
        case .unavailable: return L.t("voice.consent.unavailable")
        case .unread: return L.t("voice.consent.unread")
        case .required: return L.t("voice.consent.required")
        }
    }
}
