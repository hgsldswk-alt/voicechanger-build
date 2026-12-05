import UIKit
import XCTest
import UniformTypeIdentifiers

struct EffectRow: Encodable {
    let sample: String
    let effect: String
    let sourceWAV: String
    let language: String
    let voice: String
    let noiseRelativeDB: Double?
    let target: String
    var originalBytes: Int64?
    var outputBytes: Int64?
    var sourceSeconds: Double?
    var expectedSeconds: Double?
    var renderedSeconds: Double?
    var outputSeconds: Double?
    var durationErrorSeconds: Double?
    var sourceRMSDBFS: Double?
    var outputRMSDBFS: Double?
    var rmsDeltaDB: Double?
    var outputPeakDBFS: Double?
    var longestFullScaleRun: Int?
    var hasClipping: Bool?
    var isAAC: Bool?
    var pitchCents: Float?
    var sourcePitch: SpeechPitch?
    var outputPitch: SpeechPitch?
    var expectedPitchHz: Double?
    var pitchRelativeError: Double?
    var passed = false
    var failures: [String] = []

    var name: String { "effect-\(sample)-\(effect)" }
}

enum EffectEvidence {
    static func size(_ url: URL) throws -> Int64 {
        Int64(try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
    }

    static func audio(_ url: URL, name: String, test: XCTestCase) throws {
        attach(try Data(contentsOf: url), type: .mpeg4Audio, name: name, test: test)
    }

    static func finish(_ rows: [EffectRow], test: XCTestCase) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        attach(try encoder.encode(rows), type: .json, name: "effect-summary", test: test)
    }

    @MainActor
    static func comparison(_ row: EffectRow, before: [Float], after: [Float], test: XCTestCase) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 900, height: 350)
        let png = UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor(white: 0.10, alpha: 1).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            let status = row.passed ? "PASS" : "FAIL"
            let lines = [
                "\(row.sample) / \(row.effect)  ·  \(status)  ·  \(row.voice)",
                "Duration error \(number(row.durationErrorSeconds, "s"))  ·  ΔRMS \(number(row.rmsDeltaDB, "dB"))"
                    + "  ·  Peak \(number(row.outputPeakDBFS, "dBFS"))  ·  \(row.outputBytes.map { "\($0) B" } ?? "—")",
                row.target
            ]
            for (index, line) in lines.enumerated() {
                label(line, x: 16, y: CGFloat(12 + index * 22))
            }
            let span = max(before.count, after.count)
            for (index, wave) in [before, after].enumerated() {
                let y = CGFloat(88 + index * 121)
                label(index == 0 ? "SOURCE" : "AAC OUTPUT", x: 16, y: y)
                let rect = CGRect(x: 16, y: y + 20, width: size.width - 32, height: 89)
                let color: UIColor = index == 0 ? .systemTeal : .systemOrange
                waveform(wave, span: span, in: rect, context: context, color: color)
            }
        }
        attach(png, type: .png, name: row.name, test: test)
    }

    @MainActor
    private static func waveform(_ samples: [Float], span: Int, in rect: CGRect,
                                 context: CGContext, color: UIColor) {
        context.setFillColor(UIColor(white: 0.16, alpha: 1).cgColor)
        context.fill(rect)
        context.setStrokeColor(UIColor(white: 0.32, alpha: 1).cgColor)
        context.move(to: CGPoint(x: rect.minX, y: rect.midY))
        context.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        context.strokePath()
        guard !samples.isEmpty else { return }

        let columns = Int(rect.width)
        context.setStrokeColor(color.cgColor)
        for column in 0..<columns {
            let start = column * span / columns
            guard start < samples.count else { break }
            let end = min(samples.count, max(start + 1, (column + 1) * span / columns))
            let bucket = samples[start..<end]
            let low = CGFloat(max(-1, min(1, bucket.min() ?? 0)))
            let high = CGFloat(max(-1, min(1, bucket.max() ?? 0)))
            let x = rect.minX + CGFloat(column) + 0.5
            context.move(to: CGPoint(x: x, y: rect.midY - high * rect.height / 2))
            context.addLine(to: CGPoint(x: x, y: rect.midY - low * rect.height / 2))
        }
        context.strokePath()
    }

    private static func number(_ value: Double?, _ unit: String) -> String {
        value.map { String(format: "%+.3f %@", $0, unit) } ?? "—"
    }

    @MainActor
    private static func label(_ value: String, x: CGFloat, y: CGFloat) {
        (value as NSString).draw(at: CGPoint(x: x, y: y),
                                withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .medium),
                                                 .foregroundColor: UIColor.white])
    }

    private static func attach(_ data: Data, type: UTType, name: String, test: XCTestCase) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type.identifier)
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}
