import Foundation
import NaturalLanguage

struct PrivacySpan: Equatable, Sendable {
    let start: Double
    let end: Double

    var valid: Bool { start.isFinite && end.isFinite && start < end }
    func contains(_ time: Double) -> Bool { start <= time && time < end }

    func clamped(to duration: Double) -> Self? {
        guard valid, duration.isFinite, duration > 0 else { return nil }
        let span = Self(start: max(0, start), end: min(end, duration))
        return span.valid ? span : nil
    }

    func frames(sampleRate: Double, length: Int64) -> Range<Int64>? {
        guard sampleRate.isFinite, sampleRate > 0, length > 0,
              let span = clamped(to: Double(length) / sampleRate) else { return nil }
        let lower = max(0, Int64((span.start * sampleRate).rounded(.down)))
        let upper = min(length, Int64((span.end * sampleRate).rounded(.up)))
        return lower < upper ? lower..<upper : nil
    }

    static func merged(_ spans: [Self], duration: Double, gap: Double = 0.08) -> [Self] {
        var result: [Self] = []
        for span in spans.compactMap({ $0.clamped(to: duration) }).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end + gap {
                result[result.count - 1] = Self(start: last.start, end: max(last.end, span.end))
            } else {
                result.append(span)
            }
        }
        return result
    }
}

enum PrivacyKind: String, Sendable {
    case name, phone, address, email

    var title: String {
        switch self {
        case .name: return L.t("privacy.kind.name")
        case .phone: return L.t("privacy.kind.phone")
        case .address: return L.t("privacy.kind.address")
        case .email: return L.t("privacy.kind.email")
        }
    }
}

struct PrivacyWord: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let span: PrivacySpan
    let kind: PrivacyKind?
}

struct PrivacyTranscript {
    struct Segment: Sendable {
        let text: String
        let characters: NSRange
        let timestamp: Double
        let duration: Double
    }

    static func words(_ segments: [Segment], text: String, locale: Locale,
                      offset: Double = 0, duration: Double) -> [PrivacyWord] {
        guard !segments.isEmpty, !text.isEmpty else { return [] }
        let matches = candidates(in: text, locale: locale)
        return segments.enumerated().compactMap { index, segment in
            guard segment.timestamp.isFinite, segment.timestamp >= 0, segment.duration.isFinite,
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let start = segment.timestamp + offset
            let next = index + 1 < segments.count ? segments[index + 1].timestamp + offset : duration
            let end = segment.duration > 0 ? start + segment.duration : min(start + 0.4, max(start + 0.12, next))
            guard let span = PrivacySpan(start: start, end: end).clamped(to: duration) else { return nil }
            let kind = matches.first { NSIntersectionRange($0.0, segment.characters).length > 0 }?.1
            return PrivacyWord(text: segment.text, span: span, kind: kind)
        }
    }

    private static func candidates(in text: String, locale: Locale) -> [(NSRange, PrivacyKind)] {
        let mask = NSTextCheckingResult.CheckingType.phoneNumber.rawValue |
            NSTextCheckingResult.CheckingType.address.rawValue | NSTextCheckingResult.CheckingType.link.rawValue
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        let detected: [(NSRange, PrivacyKind)] = (try? NSDataDetector(types: mask))?
            .matches(in: text, range: full).compactMap { match in
                switch match.resultType {
                case .phoneNumber: return (match.range, .phone)
                case .address: return (match.range, .address)
                case .link where match.url?.scheme == "mailto": return (match.range, .email)
                default: return nil
                }
            } ?? []
        let patterns: [(String, PrivacyKind)] = [
            (#"(?<!\d)\+?\d(?:[\p{Zs}().\-]*\d){6,14}(?!\d)"#, .phone),
            (#"[\p{L}\p{N}._%+\-]+\s*@\s*[\p{L}\p{N}.\-]+\.[\p{L}]{2,}"#, .email)
        ]
        let fallback = patterns.flatMap { pattern, kind -> [(NSRange, PrivacyKind)] in
            (try? NSRegularExpression(pattern: pattern))?.matches(in: text, range: full).map { ($0.range, kind) } ?? []
        }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let language = locale.language.languageCode?.identifier
        let tagLanguage: NLLanguage = switch language {
        case "zh": locale.identifier.contains("TW") ? .traditionalChinese : .simplifiedChinese
        case "ja": .japanese
        default: .english
        }
        tagger.setLanguage(tagLanguage, range: text.startIndex..<text.endIndex)
        var names: [(NSRange, PrivacyKind)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName { names.append((NSRange(range, in: text), .name)) }
            return true
        }
        return detected + fallback + names
    }
}

struct PrivacyReview {
    let duration: Double
    let words: [PrivacyWord]
    let recognitionFailed: Bool
    private(set) var marked: Set<UUID>
    private(set) var manual: [Manual] = []

    struct Manual: Identifiable {
        let id = UUID()
        let span: PrivacySpan
    }

    init(duration: Double, recognized: [PrivacyWord]?) {
        self.duration = duration
        words = recognized ?? []
        recognitionFailed = words.isEmpty
        marked = Set(words.filter { $0.kind != nil }.map(\.id))
    }

    var intervals: [PrivacySpan] {
        PrivacySpan.merged(words.filter { marked.contains($0.id) }.map(\.span) + manual.map(\.span), duration: duration)
    }

    mutating func toggle(_ word: PrivacyWord) {
        guard words.contains(where: { $0.id == word.id }) else { return }
        if !marked.insert(word.id).inserted { marked.remove(word.id) }
    }

    mutating func mark(_ span: PrivacySpan) {
        if let span = span.clamped(to: duration) { manual.append(Manual(span: span)) }
    }

    mutating func remove(_ id: UUID) { manual.removeAll { $0.id == id } }
}
