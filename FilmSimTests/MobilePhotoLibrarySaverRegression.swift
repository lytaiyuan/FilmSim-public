// Standalone gate; no Photos authorization or asset creation is performed.
// xcrun swiftc -swift-version 5 -parse-as-library \
//   'FilmSim/Storage/MobilePhotoLibrarySaver.swift' \
//   'FilmSimTests/MobilePhotoLibrarySaverRegression.swift' \
//   -framework Photos -o /tmp/filmsim-photo-library-check
// /tmp/filmsim-photo-library-check
import Foundation

private enum SaverRegressionFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): return message } }
}

private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw SaverRegressionFailure.failed(message) }
}

private final class StubPhotoLibraryClient: MobilePhotoLibraryClient, @unchecked Sendable {
    private let lock = NSLock()
    private var status: MobilePhotoLibraryAuthorization
    private let requestResult: MobilePhotoLibraryAuthorization
    private let holdSave: Bool
    private var saveResult: Result<String?, Error>
    private var requestCount = 0
    private var urls: [URL] = []
    private var saveAttempts = 0
    private let transientFailures: Int
    private var pending: CheckedContinuation<String?, Error>?
    private var submittedWaiters: [CheckedContinuation<Void, Never>] = []

    init(status: MobilePhotoLibraryAuthorization = .authorized,
         requestResult: MobilePhotoLibraryAuthorization = .authorized,
         holdSave: Bool = false,
         saveResult: Result<String?, Error> = .success("asset-1"),
         transientFailures: Int = 0) {
        self.status = status
        self.requestResult = requestResult
        self.holdSave = holdSave
        self.saveResult = saveResult
        self.transientFailures = transientFailures
    }

    func authorizationStatus() -> MobilePhotoLibraryAuthorization {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    func requestAddAuthorization() async -> MobilePhotoLibraryAuthorization {
        requestedAuthorization()
    }

    private func requestedAuthorization() -> MobilePhotoLibraryAuthorization {
        lock.lock(); defer { lock.unlock() }
        requestCount += 1
        status = requestResult
        return requestResult
    }

    func addPhoto(at fileURL: URL) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            urls.append(fileURL)
            saveAttempts += 1
            let waiters = submittedWaiters
            submittedWaiters.removeAll()
            let result: Result<String?, Error> = saveAttempts <= transientFailures
                ? .failure(MobilePhotoLibraryNativeError(
                    domain: "PHPhotosErrorDomain", code: 3301, message: "未能完成操作"))
                : saveResult
            if holdSave { pending = continuation }
            lock.unlock()
            for waiter in waiters { waiter.resume() }
            if !holdSave { continuation.resume(with: result) }
        }
    }

    func waitUntilSubmitted() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            let submitted = !urls.isEmpty
            if !submitted { submittedWaiters.append(continuation) }
            lock.unlock()
            if submitted { continuation.resume() }
        }
    }

    func finishSave() {
        lock.lock()
        let continuation = pending
        pending = nil
        let result = saveResult
        lock.unlock()
        continuation?.resume(with: result)
    }

    func calls() -> (requests: Int, urls: [URL], attempts: Int) {
        lock.lock(); defer { lock.unlock() }
        return (requestCount, urls, saveAttempts)
    }
}

private func expectFailure(_ expected: MobilePhotoLibrarySaveError,
                           _ operation: () async throws -> Void) async throws {
    do {
        try await operation()
        throw SaverRegressionFailure.failed("Expected \(expected)")
    } catch let actual as MobilePhotoLibrarySaveError {
        try require(actual == expected, "Unexpected Photos error: \(actual)")
    }
}

@main
private enum MobilePhotoLibrarySaverRegression {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-photo-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data([1, 2, 3, 4])
        let image = directory.appendingPathComponent("export.jpg")
        try bytes.write(to: image)

        // Authorization is independently callable before rendering, and the
        // already-determined status never causes another system prompt.
        let first = StubPhotoLibraryClient(status: .notDetermined)
        let firstSaver = MobilePhotoLibrarySaver(client: first)
        try await firstSaver.authorize()
        try require(first.calls().requests == 1 && first.calls().urls.isEmpty,
                    "Authorization submitted an image or skipped the first prompt")
        let receipt = try await firstSaver.save(image)
        try require(first.calls().requests == 1, "Determined access requested permission again")
        try require(receipt == .init(sourceURL: image, assetLocalIdentifier: "asset-1"), "Receipt lost the committed asset")
        try require(try Data(contentsOf: image) == bytes, "Saving moved or changed the export file")

        let limited = StubPhotoLibraryClient(status: .limited)
        _ = try await MobilePhotoLibrarySaver(client: limited).save(image)
        try require(limited.calls().requests == 0 && limited.calls().urls == [image], "Limited access rejected a save")

        for (status, expected) in [(MobilePhotoLibraryAuthorization.denied, MobilePhotoLibrarySaveError.accessDenied),
                                   (.restricted, .accessRestricted), (.unavailable, .authorizationUnavailable)] {
            let blocked = StubPhotoLibraryClient(status: status)
            try await expectFailure(expected) { _ = try await MobilePhotoLibrarySaver(client: blocked).save(image) }
            try require(blocked.calls().requests == 0 && blocked.calls().urls.isEmpty,
                        "Denied/restricted access reached the save transaction")
            try require(!(expected.errorDescription ?? "").isEmpty, "Permission failure has no user message")
        }
        let declined = StubPhotoLibraryClient(status: .notDetermined, requestResult: .denied)
        try await expectFailure(.accessDenied) { try await MobilePhotoLibrarySaver(client: declined).authorize() }
        try require(declined.calls().requests == 1 && declined.calls().urls.isEmpty, "First-time denial was ignored")

        // These are file hand-off checks, not claims about native codec support.
        for ext in ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "JPG"] {
            let url = directory.appendingPathComponent("export.\(ext)")
            try bytes.write(to: url)
            let client = StubPhotoLibraryClient()
            _ = try await MobilePhotoLibrarySaver(client: client).save(url)
            try require(client.calls().urls == [url], "Export format was converted or blocked: \(ext)")
            try require(try Data(contentsOf: url) == bytes, "Export file was not retained: \(ext)")
        }
        let bad = directory.appendingPathComponent("source.raw")
        try bytes.write(to: bad)
        let badClient = StubPhotoLibraryClient()
        try await expectFailure(.unsupportedFormat("RAW")) { _ = try await MobilePhotoLibrarySaver(client: badClient).save(bad) }
        let missing = directory.appendingPathComponent("missing.jpg")
        try await expectFailure(.invalidFile("missing.jpg")) { _ = try await MobilePhotoLibrarySaver(client: badClient).save(missing) }
        let empty = directory.appendingPathComponent("empty.jpg")
        try Data().write(to: empty)
        try await expectFailure(.invalidFile("empty.jpg")) { _ = try await MobilePhotoLibrarySaver(client: badClient).save(empty) }
        try require(badClient.calls().urls.isEmpty, "Invalid file reached PhotoKit")

        let cancelledClient = StubPhotoLibraryClient(status: .notDetermined)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MobilePhotoLibrarySaver(client: cancelledClient).save(image)
        }
        do {
            _ = try await cancelled.value
            throw SaverRegressionFailure.failed("Cancelled task authorized or saved an image")
        } catch is CancellationError {}
        try require(cancelledClient.calls().requests == 0 && cancelledClient.calls().urls.isEmpty,
                    "Pre-submit cancellation still prompted or saved")

        // A cancelled Swift task cannot undo a submitted PhotoKit transaction.
        // Wait for completion and report success so Session can count it.
        let inFlight = StubPhotoLibraryClient(holdSave: true)
        let task = Task { try await MobilePhotoLibrarySaver(client: inFlight).save(image) }
        await inFlight.waitUntilSubmitted()
        task.cancel()
        inFlight.finishSave()
        let committed = try await task.value
        try require(committed.assetLocalIdentifier == "asset-1", "Post-submit cancellation hid a saved asset")

        let nativeFailure = MobilePhotoLibrarySaveError.saveFailed("系统不支持此图像格式")
        let failing = StubPhotoLibraryClient(holdSave: true, saveResult: .failure(nativeFailure))
        let failedTask = Task { try await MobilePhotoLibrarySaver(client: failing).save(image) }
        await failing.waitUntilSubmitted()
        failedTask.cancel()
        failing.finishSave()
        try await expectFailure(nativeFailure) { _ = try await failedTask.value }
        try require(try Data(contentsOf: image) == bytes, "Native failure removed the retry file")

        // PhotoKit documents 3301 as transient; the same file is submitted again.
        let transient = StubPhotoLibraryClient(transientFailures: 2)
        let retried = try await MobilePhotoLibrarySaver(client: transient,
            retryDelays: [.milliseconds(1), .milliseconds(1), .milliseconds(1)]).save(image)
        try require(retried.assetLocalIdentifier == "asset-1", "Transient Photos interruption was not retried")
        try require(transient.calls().attempts == 3 && transient.calls().urls == [image, image, image],
                    "Transient retry changed the attempt count or the submitted file")

        let exhausted = StubPhotoLibraryClient(transientFailures: 99)
        do {
            _ = try await MobilePhotoLibrarySaver(client: exhausted, retryDelays: [.milliseconds(1)]).save(image)
            throw SaverRegressionFailure.failed("Exhausted retries still reported a saved asset")
        } catch let error as MobilePhotoLibrarySaveError {
            try require(error == .saveFailed("未能完成操作（PHPhotosErrorDomain 3301）"),
                        "Exhausted retries lost the native Photos detail")
        }
        try require(exhausted.calls().attempts == 2, "Retry budget was not bounded by the injected delays")

        let permanent = StubPhotoLibraryClient(saveResult: .failure(MobilePhotoLibraryNativeError(
            domain: "PHPhotosErrorDomain", code: 3302, message: "资源无效")))
        try await expectFailure(.saveFailed("资源无效（PHPhotosErrorDomain 3302）")) {
            _ = try await MobilePhotoLibrarySaver(client: permanent, retryDelays: [.milliseconds(1)]).save(image)
        }
        try require(permanent.calls().attempts == 1, "A permanent Photos rejection was retried")

        print("PASS Photos saver: authorization, formats, retained files, transient 3301 retries, permanent rejections, cancellation before/after submission")
    }
}
