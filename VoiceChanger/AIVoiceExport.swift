import AVFoundation
import Foundation

enum AIVoiceExport {
    static let marker = "AI-generated voice"

    enum PCMFormat: String, CaseIterable, Sendable {
        case caf, wav
    }

    static func markM4A(_ input: URL) async throws {
        let staged = input.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: staged) }
        let asset = AVURLAsset(url: input)
        let identifier = AVMetadataIdentifier.iTunesMetadataDescription
        let description = metadataItem(identifier)
        let passthrough = AVAssetExportPresetPassthrough
        var marked = false
        if AVAssetExportSession(asset: asset, presetName: passthrough)?.supportedFileTypes.contains(.m4a) == true {
            do {
                try await MediaIO.export(asset, preset: passthrough, output: staged, type: .m4a,
                                         metadata: [description], progress: { _ in })
                marked = try await hasMarker(staged, identifier: identifier)
            } catch {
                try Task.checkCancellation()
            }
        }
        if !marked {
            if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
            try await MediaIO.export(asset, preset: AVAssetExportPresetAppleM4A, output: staged, type: .m4a,
                                     metadata: [description], progress: { _ in })
            guard try await hasMarker(staged, identifier: identifier) else { throw MediaFailure.render }
        }
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(input, withItemAt: staged)
    }

    static func metadataItem(_ identifier: AVMetadataIdentifier) -> AVMetadataItem {
        let description = AVMutableMetadataItem()
        description.identifier = identifier
        description.value = marker as NSString
        description.dataType = kCMMetadataBaseDataType_UTF8 as String
        return description
    }

    private static func hasMarker(_ url: URL, identifier: AVMetadataIdentifier) async throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let metadata = try await AVURLAsset(url: url).load(.metadata)
        for item in metadata where item.identifier == identifier || item.commonKey == .commonKeyDescription {
            if try await item.load(.stringValue) == marker { return true }
        }
        return false
    }

    static func writePCM(_ input: URL, to output: URL, format: PCMFormat) throws {
        try copyPCM(input, to: output)
        var bytes = try Data(contentsOf: output)
        switch format {
        case .caf:
            guard bytes.count >= 52, bytes.prefix(4).elementsEqual("caff".utf8),
                  bytes[8..<12].elementsEqual("desc".utf8) else { throw MediaFailure.render }
            let value = Data("comments\0\(marker)\0".utf8)
            var chunk = Data("info".utf8)
            append(UInt64(4 + value.count).bigEndian, to: &chunk)
            append(UInt32(1).bigEndian, to: &chunk)
            chunk.append(value)
            bytes.insert(contentsOf: chunk, at: 52)
        case .wav:
            guard bytes.count >= 12, bytes.prefix(4).elementsEqual("RIFF".utf8),
                  bytes[8..<12].elementsEqual("WAVE".utf8) else { throw MediaFailure.render }
            let value = Data((marker + "\0").utf8)
            var info = Data("INFOICMT".utf8)
            append(UInt32(value.count).littleEndian, to: &info)
            info.append(value)
            if !value.count.isMultiple(of: 2) { info.append(0) }
            bytes.append(contentsOf: "LIST".utf8)
            append(UInt32(info.count).littleEndian, to: &bytes)
            bytes.append(info)
            guard let size = UInt32(exactly: bytes.count - 8) else { throw MediaFailure.render }
            var riffSize = Data()
            append(size.littleEndian, to: &riffSize)
            bytes.replaceSubrange(4..<8, with: riffSize)
        }
        try Task.checkCancellation()
        try bytes.write(to: output, options: .atomic)
    }

    private static func copyPCM(_ source: URL, to output: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let destination = try AVAudioFile(forWriting: output, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16
        ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        let frames = input.length
        guard frames > 0 else { throw MediaFailure.invalid }
        let buffer = try AudioDSP.makeBuffer(format, capacity: AudioDSP.block)
        while input.framePosition < frames {
            try Task.checkCancellation()
            try AudioDSP.readPCM(input, into: buffer, until: frames)
            try AudioDSP.writePCM(buffer, to: destination)
        }
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to bytes: inout Data) {
        withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) }
    }
}
