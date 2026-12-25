import Foundation
import XCTest
@testable import VoiceChanger

final class StudioVoiceDownloadTests: XCTestCase {
    @MainActor
    func testMissingOrInvalidManifestDoesNotOfferDownload() {
        let manifests: [StudioVoiceDownload.Manifest?] = [
            nil, .init(bytes: 0, revision: "v1"), .init(bytes: 1, revision: "../other")
        ]
        for manifest in manifests {
            let download = StudioVoiceDownload(manifest: manifest, cache: FileManager.default.temporaryDirectory)
            download.start()
            XCTAssertEqual(download.state, .unavailable)
        }
    }

    @MainActor
    func testExistingCompleteInstallIsRemovedWithoutDeletingOtherFiles() throws {
        let files = FileManager.default
        let cache = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: cache) }
        let directory = cache.appendingPathComponent("StudioVoice-v1")
        let manifest = StudioVoiceDownload.Manifest(bytes: 179_800_000, revision: "v1")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let unrelated = cache.appendingPathComponent("existing-recording.wav")
        try Data([1]).write(to: unrelated)
        XCTAssertEqual(StudioVoiceDownload(manifest: manifest, cache: cache).state, .ready)
        for name in ["Condition", "Velocity", "Waveform", "Speaker", "SpeechCodes"] {
            try files.createDirectory(at: directory.appendingPathComponent(name + ".mlmodelc"),
                                      withIntermediateDirectories: false)
        }
        let download = StudioVoiceDownload(manifest: manifest, cache: cache)
        XCTAssertEqual(download.megabytes, 180)
        XCTAssertEqual(download.state, .installed)
        download.remove()
        XCTAssertEqual(download.state, .ready)
        XCTAssertFalse(files.fileExists(atPath: directory.path))
        XCTAssertTrue(files.fileExists(atPath: unrelated.path))
    }

    #if DEBUG
    @MainActor
    func testFailureRetryCancellationAndCompletion() async throws {
        let download = StudioVoiceDownload(simulated: .ready, failNext: true)
        download.start()
        XCTAssertEqual(download.state, .downloading(0))
        try await expect(.failed, on: download)

        download.start()
        download.start()
        download.cancel()
        XCTAssertEqual(download.state, .cancelling)
        try await expect(.ready, on: download)

        download.start()
        try await expect(.installed, on: download)
        download.remove()
        XCTAssertEqual(download.state, .ready)
    }

    @MainActor
    private func expect(_ state: StudioVoiceDownload.State, on download: StudioVoiceDownload) async throws {
        for _ in 0..<200 {
            if download.state == state { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(download.state, state)
    }
    #endif
}
