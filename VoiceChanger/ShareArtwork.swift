import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

enum ShareLink {
    static var url: URL {
        let configured = Bundle.main.object(forInfoDictionaryKey: "APP_STORE_ID") as? String
        if let configured, !configured.isEmpty, configured.utf8.allSatisfy({ (48...57).contains($0) }),
           let url = URL(string: "https://apps.apple.com/app/id\(configured)") { return url }
        return URL(string: "https://apps.apple.com/search?term=Voice%20Changer%20Mint%20Effects")!
    }

    static let tags = "#变声器 #VoiceChanger #ボイスチェンジャー"

    static func qr() -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 7, y: 7)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct ShareArtwork: View {
    let title: String
    let detail: String
    let image: String
    let wave: [Double]
    private let code = ShareLink.qr()

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(L.t("app.name")).font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.dark)
            HStack(spacing: 14) {
                Image(image).resizable().scaledToFit().frame(width: 74, height: 74)
                    .padding(9).background(Palette.lemonSoft, in: RoundedRectangle(cornerRadius: 20))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 23, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                    Text(detail).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                }
            }
            WaveBars(values: wave, progress: 0.55).frame(height: 42)
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t("share.scan")).font(.system(size: 12, weight: .bold))
                    Text(ShareLink.tags).font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 3)
                if let code {
                    Image(uiImage: code).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 55, height: 55).padding(6).background(.white, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(Text(L.t("share.scan")))
                }
            }
        }
        .padding(19)
        .frame(width: 330)
        .foregroundStyle(Palette.ink)
        .background(LinearGradient(colors: [Palette.pale, Palette.base, Palette.lemonSoft],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay { Rectangle().strokeBorder(Palette.mint, lineWidth: 3) }
    }

    @MainActor func raster() throws -> UIImage {
        let renderer = ImageRenderer(content: self.environment(\.colorScheme, .light))
        renderer.scale = 3
        guard let image = renderer.uiImage else { throw MediaFailure.render }
        return image
    }
}

enum StillVideo {
    static func write(_ image: CGImage?, to url: URL, seconds: Double, width: Int, height: Int) async throws {
        try await writeFrames(to: url, seconds: seconds, width: width, height: height, animated: false) { context, _ in
            if let image { context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }
        }
    }

    static func writeFrames(to url: URL, seconds: Double, width: Int, height: Int, animated: Bool,
                            drawFrame: (CGContext, Double) -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw MediaFailure.render }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaFailure.render }
        writer.startSession(atSourceTime: .zero)
        do {
            guard let pool = adapter.pixelBufferPool else { throw MediaFailure.render }
            guard seconds.isFinite, seconds > 0 else { throw MediaFailure.render }
            let frames = max(1, Int(ceil(seconds * 30)))
            var still: CVPixelBuffer?
            for frame in 0..<frames {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? MediaFailure.render }
                    try await Task.sleep(for: .milliseconds(8))
                }
                let buffer: CVPixelBuffer
                if let still { buffer = still }
                else {
                    var next: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &next) == kCVReturnSuccess,
                          let next else { throw MediaFailure.render }
                    buffer = next
                    CVPixelBufferLockBaseAddress(buffer, [])
                    let drawn = draw(in: buffer, width: width, height: height) { context in
                        drawFrame(context, Double(frame) / Double(max(1, frames - 1)))
                    }
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    guard drawn else { throw MediaFailure.render }
                    if !animated { still = buffer }
                }
                guard adapter.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)) else {
                    throw writer.error ?? MediaFailure.render
                }
            }
            writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 30))
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? MediaFailure.render }
        } catch {
            writer.cancelWriting()
            throw error
        }
    }

    private static func draw(in buffer: CVPixelBuffer, width: Int, height: Int, artwork: (CGContext) -> Void) -> Bool {
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                          CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 0.74, green: 0.94, blue: 0.87, alpha: 1))
        context.fill(rect)
        artwork(context)
        return true
    }
}
