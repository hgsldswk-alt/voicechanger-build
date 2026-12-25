import Combine
import Foundation

@MainActor
final class StudioVoiceDownload: ObservableObject {
    static let resourceTag = "voiceclone"

    enum State: Equatable {
        case unavailable, ready, downloading(Double), installing, cancelling, failed, installed, removalFailed
    }

    struct Manifest: Decodable {
        let bytes: Int64
        let revision: String

        var valid: Bool {
            bytes > 0 && bytes <= 4_000_000_000 && !revision.isEmpty && revision.utf8.count <= 64
                && revision.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
                }
        }
    }

    @Published private(set) var state: State
    let megabytes: Int
    private let destination: URL?
    private let simulation: Bool
    private var failNextSimulation = false
    private var task: Task<Void, Never>?
    private var request: NSBundleResourceRequest?
    private var token: UUID?

    convenience init(bundle: Bundle = .main) {
        #if DEBUG
        if Launch.seed {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-studiovoice-installed") {
                self.init(simulated: .installed)
                return
            }
            if arguments.contains("-studiovoice-not-installed") {
                self.init(simulated: .ready)
                return
            }
        }
        #endif
        let manifest = bundle.url(forResource: "StudioVoiceManifest", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
        self.init(manifest: manifest, cache: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
    }

    init(manifest: Manifest?, cache: URL?) {
        simulation = false
        guard let manifest, manifest.valid, let cache else {
            megabytes = 0
            destination = nil
            state = .unavailable
            return
        }
        let path = cache.appendingPathComponent("StudioVoice-" + manifest.revision, isDirectory: true)
        destination = path
        megabytes = max(1, Int((manifest.bytes + 500_000) / 1_000_000))
        state = Self.isInstalled(path) ? .installed : .ready
    }

    #if DEBUG
    init(simulated state: State, failNext: Bool = false) {
        simulation = true
        destination = nil
        megabytes = 180
        self.state = state
        failNextSimulation = failNext
    }
    #endif

    func start() {
        guard state == .ready || state == .failed else { return }
        let id = UUID()
        token = id
        state = .downloading(0)
        if simulation {
            task = Task { await simulate(id) }
        } else if let destination {
            let request = NSBundleResourceRequest(tags: [Self.resourceTag])
            self.request = request
            task = Task { await download(request, to: destination, id: id) }
        }
    }

    func cancel() {
        switch state {
        case .downloading, .installing:
            state = .cancelling
            task?.cancel()
            request?.progress.cancel()
        default:
            break
        }
    }

    func remove() {
        guard state == .installed || state == .removalFailed else { return }
        do {
            if let destination, FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            state = .ready
        } catch {
            state = .removalFailed
        }
    }

    func refresh() {
        guard state == .installed, let destination, !Self.isInstalled(destination) else { return }
        state = .ready
    }

    private func update(_ fraction: Double, id: UUID) {
        guard token == id, case let .downloading(previous) = state, fraction.isFinite else { return }
        state = .downloading(max(previous, min(1, fraction)))
    }

    private func finish(_ result: State, id: UUID) {
        guard token == id else { return }
        state = result
        token = nil
        task = nil
        request = nil
    }

    private func simulate(_ id: UUID) async {
        do {
            if failNextSimulation {
                failNextSimulation = false
                try await Task.sleep(for: .milliseconds(20))
                finish(.failed, id: id)
                return
            }
            for step in 1...20 {
                try await Task.sleep(for: .milliseconds(125))
                update(Double(step) / 20, id: id)
            }
            finish(.installed, id: id)
        } catch {
            finish(.ready, id: id)
        }
    }

    private func download(_ request: NSBundleResourceRequest, to destination: URL, id: UUID) async {
        let observation = request.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor [weak self] in self?.update(fraction, id: id) }
        }
        defer { observation.invalidate() }
        do {
            try Task.checkCancellation()
            try await request.beginAccessingResources()
            defer { request.endAccessingResources() }
            try Task.checkCancellation()
            guard let pack = request.bundle.url(forResource: "StudioVoiceModels", withExtension: nil) else {
                throw CocoaError(.fileNoSuchFile)
            }
            state = .installing
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("StudioVoice-" + id.uuidString,
                                                                                        isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try await Task.detached(priority: .utility) {
                try FileManager.default.copyItem(at: pack, to: staging)
                guard Self.isInstalled(staging) else { throw CocoaError(.fileReadCorruptFile) }
            }.value
            try Task.checkCancellation()
            let files = FileManager.default
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            try files.moveItem(at: staging, to: destination)
            finish(.installed, id: id)
        } catch {
            finish(Task.isCancelled ? .ready : .failed, id: id)
        }
    }

    nonisolated private static func isInstalled(_ path: URL) -> Bool {
        ["Condition", "Velocity", "Waveform", "Speaker", "SpeechCodes"].allSatisfy {
            var directory: ObjCBool = false
            let model = path.appendingPathComponent($0).appendingPathExtension("mlmodelc")
            return FileManager.default.fileExists(atPath: model.path, isDirectory: &directory) && directory.boolValue
        }
    }
}
