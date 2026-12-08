import AVFoundation
import SwiftUI
import UIKit

@MainActor
final class CameraRecorder: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    private var done: CheckedContinuation<URL?, Never>?
    @Published private(set) var ready = false

    static func authorized() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func configure() throws {
        guard !ready else { return }
        session.beginConfiguration()
        session.sessionPreset = .high
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let mic = AVCaptureDevice.default(for: .audio) else { session.commitConfiguration(); throw MediaFailure.permission }
        let vi = try AVCaptureDeviceInput(device: cam), ai = try AVCaptureDeviceInput(device: mic)
        if session.canAddInput(vi) { session.addInput(vi) }
        if session.canAddInput(ai) { session.addInput(ai) }
        if session.canAddOutput(output) { session.addOutput(output) }
        if let c = output.connection(with: .video) {
            if c.isVideoMirroringSupported { c.isVideoMirrored = true }
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        }
        session.commitConfiguration()
        ready = true
    }

    func startRunning() { let s = session; DispatchQueue.global(qos: .userInitiated).async { s.startRunning() } }
    func stopRunning() { let s = session; DispatchQueue.global(qos: .utility).async { s.stopRunning() } }

    func record(to url: URL, limit: Double) {
        try? FileManager.default.removeItem(at: url)
        output.maxRecordedDuration = CMTime(seconds: limit, preferredTimescale: 600)
        output.startRecording(to: url, recordingDelegate: self)
    }

    func stop() async -> URL? {
        guard output.isRecording else { return nil }
        return await withCheckedContinuation { c in done = c; output.stopRecording() }
    }

    nonisolated func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo url: URL, from: [AVCaptureConnection], error: Error?) {
        let ok = FileManager.default.fileExists(atPath: url.path)
        Task { @MainActor in
            if let c = self.done { self.done = nil; c.resume(returning: ok ? url : nil) }
            else { self.finishedByLimit?(ok ? url : nil) }
        }
    }

    var finishedByLimit: ((URL?) -> Void)?
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView { let v = PreviewView(); v.layer0.session = session; v.layer0.videoGravity = .resizeAspectFill; return v }
    func updateUIView(_ uiView: PreviewView, context: Context) {}
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var layer0: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

enum ChallengeVideo {
    static func audioSamples(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw MediaFailure.permission }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: ReverseChallenge.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(out)
        reader.startReading()
        var s: [Float] = []
        while let buf = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buf) {
            let n = CMBlockBufferGetDataLength(block) / 4
            var chunk = [Float](repeating: 0, count: n)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
            s += chunk
        }
        return s
    }

    static func reverseVideo(_ src: URL, to dst: URL) async throws {
        try? FileManager.default.removeItem(at: dst)
        let asset = AVURLAsset(url: src)
        let duration = try await asset.load(.duration).seconds
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        gen.maximumSize = CGSize(width: 540, height: 960)
        let size = CGSize(width: 540, height: 960), fps = 15.0
        let writer = try AVAssetWriter(outputURL: dst, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
        writer.add(input)
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        let count = max(1, Int(duration * fps))
        for i in 0..<count {
            let t = CMTime(seconds: max(0, duration - (Double(i) + 0.5) / fps), preferredTimescale: 600)
            guard let img = try? await gen.image(at: t).image, let pb = pixelBuffer(img, size: size, pool: adaptor.pixelBufferPool) else { continue }
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? MediaFailure.permission }
    }

    private static func pixelBuffer(_ img: CGImage, size: CGSize, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) }
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        let s = max(size.width / CGFloat(img.width), size.height / CGFloat(img.height))
        let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
        ctx.draw(img, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        return pb
    }

    static func compose(original a: URL, originalAudio aw: URL, attemptReversed b: URL, attemptBackAudio bw: URL,
                        score: Int, comment: String, appName: String, watermark: Bool, to dst: URL) async throws {
        try? FileManager.default.removeItem(at: dst)
        let comp = AVMutableComposition()
        let A = AVURLAsset(url: a), B = AVURLAsset(url: b), AW = AVURLAsset(url: aw), BW = AVURLAsset(url: bw)
        guard let av = try await A.loadTracks(withMediaType: .video).first, let bv = try await B.loadTracks(withMediaType: .video).first,
              let aa = try await AW.loadTracks(withMediaType: .audio).first, let ba = try await BW.loadTracks(withMediaType: .audio).first,
              let tv1 = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let tv2 = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ta = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MediaFailure.permission }
        let da = try await A.load(.duration), db = try await B.load(.duration)
        let daw = try await AW.load(.duration), dbw = try await BW.load(.duration)
        try tv1.insertTimeRange(CMTimeRange(start: .zero, duration: da), of: av, at: .zero)
        try tv2.insertTimeRange(CMTimeRange(start: .zero, duration: db), of: bv, at: da)
        try ta.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(da, daw)), of: aa, at: .zero)
        try ta.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(db, dbw)), of: ba, at: da)
        let card = CMTime(seconds: 2, preferredTimescale: 600)
        let total = CMTimeAdd(CMTimeAdd(da, db), card)
        let render = CGSize(width: 1080, height: 1920), half = CGSize(width: 1080, height: 960)

        func fit(_ track: AVAssetTrack, top: Bool) async throws -> CGAffineTransform {
            let nat = try await track.load(.naturalSize), pt = try await track.load(.preferredTransform)
            let r = CGRect(origin: .zero, size: nat).applying(pt)
            let s = min(half.width / abs(r.width), half.height / abs(r.height))
            let w = abs(r.width) * s, h = abs(r.height) * s
            return pt.concatenating(CGAffineTransform(translationX: -r.minX, y: -r.minY))
                .concatenating(CGAffineTransform(scaleX: s, y: s))
                .concatenating(CGAffineTransform(translationX: (half.width - w) / 2, y: (top ? 0 : half.height) + (half.height - h) / 2))
        }
        let l1 = AVMutableVideoCompositionLayerInstruction(assetTrack: tv1)
        l1.setTransform(try await fit(av, top: true), at: .zero)
        let l2 = AVMutableVideoCompositionLayerInstruction(assetTrack: tv2)
        l2.setTransform(try await fit(bv, top: false), at: .zero)
        let ins = AVMutableVideoCompositionInstruction()
        ins.timeRange = CMTimeRange(start: .zero, duration: total)
        ins.backgroundColor = UIColor(red: 8/255, green: 112/255, blue: 101/255, alpha: 1).cgColor
        ins.layerInstructions = [l1, l2]
        let vc = AVMutableVideoComposition()
        vc.renderSize = render
        vc.frameDuration = CMTime(value: 1, timescale: 30)
        vc.instructions = [ins]

        let parent = CALayer(), video = CALayer(), overlay = CALayer()
        parent.frame = CGRect(origin: .zero, size: render); video.frame = parent.frame; overlay.frame = parent.frame
        parent.addSublayer(video); parent.addSublayer(overlay)
        overlay.addSublayer(text(L.t("challenge.playOriginal"), y: 1920 - 90, size: 44))
        overlay.addSublayer(text(L.t("challenge.playYours"), y: 960 - 90, size: 44))
        overlay.addSublayer(text(appName + (watermark ? " · " + L.t("challenge.watermark") : ""), y: 30, size: 36))
        let end = CALayer()
        end.frame = parent.frame
        end.backgroundColor = UIColor(red: 8/255, green: 112/255, blue: 101/255, alpha: 1).cgColor
        end.opacity = 0
        end.addSublayer(text("\(score)", y: 900, size: 260))
        end.addSublayer(text(comment, y: 760, size: 52))
        end.addSublayer(text("#ReverseSingingChallenge", y: 300, size: 46))
        end.addSublayer(text(appName, y: 220, size: 46))
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 1
        fade.beginTime = AVCoreAnimationBeginTimeAtZero + CMTimeAdd(da, db).seconds
        fade.duration = card.seconds
        fade.isRemovedOnCompletion = false; fade.fillMode = .forwards
        end.add(fade, forKey: "show")
        overlay.addSublayer(end)
        vc.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)

        guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { throw MediaFailure.permission }
        ex.videoComposition = vc
        ex.outputURL = dst
        ex.outputFileType = .mp4
        await ex.export()
        if ex.status != .completed { throw ex.error ?? MediaFailure.permission }
    }

    private static func text(_ s: String, y: CGFloat, size: CGFloat) -> CATextLayer {
        let t = CATextLayer()
        t.string = s
        t.font = UIFont.systemFont(ofSize: size, weight: .heavy)
        t.fontSize = size
        t.foregroundColor = UIColor.white.cgColor
        t.alignmentMode = .center
        t.contentsScale = 2
        t.isWrapped = true
        t.frame = CGRect(x: 40, y: y, width: 1000, height: size * 2.6)
        return t
    }
}
