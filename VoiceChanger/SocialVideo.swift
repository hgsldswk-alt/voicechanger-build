import AVFoundation
import SwiftUI

enum SocialVideo {
    static let maxDuration = 60.0
    static let maxCaption = 500

    static func captions(_ text: String) -> [String] {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxCaption))
        guard !clean.isEmpty else { return [""] }
        var remaining = clean[...]
        var pages: [String] = []
        while remaining.count > 58 {
            let first = remaining.prefix(58)
            let space = first.lastIndex(where: { $0.isWhitespace })
            let end = space.flatMap { first.distance(from: first.startIndex, to: $0) >= 36 ? $0 : nil } ?? first.endIndex
            pages.append(String(remaining[..<end]))
            remaining = remaining[end...].drop(while: { $0.isWhitespace })
        }
        if !remaining.isEmpty { pages.append(String(remaining)) }
        return pages
    }

    @MainActor
    static func artwork(title: String, image: String = "chipmunk", caption: String, portrait: Bool,
                        aiLabel: String? = nil) -> [CGImage] {
        captions(caption).compactMap { page in
            renderArtwork(title: title, image: image, caption: page, portrait: portrait,
                          aiLabel: aiLabel, scale: portrait ? 3 : 2)
        }
    }

    @MainActor
    static func portraitPreview(title: String, image: String, caption: String, wave: [Double],
                                aiLabel: String?) -> CGImage? {
        guard !wave.isEmpty,
              let art = renderArtwork(title: title, image: image, caption: caption, portrait: true,
                                       aiLabel: aiLabel, scale: 2),
              let context = CGContext(data: nil, width: art.width, height: art.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        drawFrame(art, wave: wave, fraction: 0.5, context: context)
        return context.makeImage()
    }

    @MainActor
    private static func renderArtwork(title: String, image: String, caption: String, portrait: Bool,
                                      aiLabel: String?, scale: CGFloat) -> CGImage? {
        let content = SocialArtwork(title: title, image: image, caption: caption, portrait: portrait, aiLabel: aiLabel)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return renderer.cgImage
    }

    static func write(source: URL, folder: URL, output: URL, artwork: [CGImage], portrait: Bool,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        guard !artwork.isEmpty else { throw MediaFailure.render }
        let asset = AVURLAsset(url: source)
        let sourceDuration = try await asset.load(.duration).seconds
        guard sourceDuration.isFinite, sourceDuration > 0 else { throw MediaFailure.render }
        let duration = min(maxDuration, sourceDuration)
        try MediaIO.space(at: folder, required: Int64(duration * 2_000_000) + 8_000_000)
        let audio: URL
        if source.pathExtension.lowercased() == "m4a" {
            audio = source
        } else {
            audio = folder.appendingPathComponent("sound.m4a")
            try await MediaIO.extractShareAudio(asset, into: audio, duration: duration)
        }
        let wave = try MediaIO.inspect(audio, limit: duration).wave
        let picture = folder.appendingPathComponent("picture.mp4")
        let width = portrait ? 1080 : 720
        let height = portrait ? 1920 : 720
        try await StillVideo.writeFrames(to: picture, seconds: duration, width: width, height: height, animated: true) { context, fraction in
            let page = min(artwork.count - 1, Int(fraction * Double(artwork.count)))
            drawFrame(artwork[page], wave: wave, fraction: fraction, context: context)
            progress(fraction * 0.85)
        }
        try await MediaIO.muxShareVideo(picture, audio: audio, into: output, duration: duration)
        _ = try await MediaIO.validate(output, expected: duration, video: true)
        progress(1)
    }

    private static func drawFrame(_ artwork: CGImage, wave: [Double], fraction: Double, context: CGContext) {
        let width = CGFloat(context.width)
        let height = CGFloat(context.height)
        context.draw(artwork, in: CGRect(x: 0, y: 0, width: width, height: height))
        drawWave(wave, fraction: fraction, context: context, width: width, height: height)
    }

    private static func drawWave(_ wave: [Double], fraction: Double, context: CGContext, width: CGFloat, height: CGFloat) {
        let count = 44
        let spacing = width * 0.72 / CGFloat(count)
        for bar in 0..<count {
            let position = Double(bar) / Double(count - 1)
            let index = Int(position * Double(max(0, wave.count - 1)))
            let level = wave.isEmpty ? 0.08 : max(0.08, min(1, wave[index]))
            let amplitude = height * 0.108 * CGFloat(level)
            let rect = CGRect(x: width * 0.14 + CGFloat(bar) * spacing, y: height * 0.49 - amplitude / 2,
                              width: spacing * 0.58, height: amplitude)
            if position <= fraction {
                context.setFillColor(red: 0.03, green: 0.44, blue: 0.39, alpha: 1)
            } else {
                context.setFillColor(red: 0.09, green: 0.66, blue: 0.60, alpha: 0.40)
            }
            context.addPath(CGPath(roundedRect: rect, cornerWidth: rect.width / 2, cornerHeight: rect.width / 2, transform: nil))
            context.fillPath()
        }
    }
}

private struct SocialArtwork: View {
    let title: String
    let image: String
    let caption: String
    let portrait: Bool
    let aiLabel: String?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Palette.hero
                RoundedRectangle(cornerRadius: 35)
                    .fill(.white.opacity(0.64))
                    .padding(.horizontal, 25).padding(.vertical, portrait ? 68 : 28)
                VStack(spacing: 9) {
                    Image(image).resizable().scaledToFit()
                        .frame(width: portrait ? 108 : 65, height: portrait ? 108 : 65)
                        .padding(8).background(Palette.lemonSoft, in: RoundedRectangle(cornerRadius: 24))
                    Text(title).font(.system(size: 27, weight: .bold, design: .rounded))
                        .lineLimit(2).minimumScaleFactor(0.68).multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                }.position(x: size.width / 2, y: size.height * 0.30)
                if !caption.isEmpty {
                    Text(verbatim: caption).font(.system(size: 21, weight: .semibold))
                        .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.68)
                        .frame(width: 258).position(x: size.width / 2, y: size.height * 0.69)
                }
                VStack(spacing: 5) {
                    Text(aiLabel ?? L.t("app.name")).font(.subheadline.bold())
                    if portrait { Text(ShareLink.tags).font(.caption).lineLimit(2).multilineTextAlignment(.center) }
                }.foregroundStyle(Palette.dark).frame(width: 250)
                    .position(x: size.width / 2, y: size.height * 0.83)
            }
        }.frame(width: 360, height: portrait ? 640 : 360).foregroundStyle(Palette.ink)
    }
}
