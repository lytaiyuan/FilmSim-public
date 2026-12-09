import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct MobileSystemPhotoPicker: UIViewControllerRepresentable {
    let onSelection: ([NSItemProvider]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selection = .ordered
        configuration.selectionLimit = 100
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {
        context.coordinator.onSelection = onSelection
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var onSelection: ([NSItemProvider]) -> Void

        init(onSelection: @escaping ([NSItemProvider]) -> Void) { self.onSelection = onSelection }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onSelection(results.map(\.itemProvider))
        }
    }
}

enum MobileSystemPhotoImport {
    struct StagedPhoto: Sendable {
        let url: URL
        fileprivate let directory: URL

        func discard() { try? FileManager.default.removeItem(at: directory) }
    }

    @MainActor
    static func stage(_ provider: NSItemProvider,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> StagedPhoto {
        try Task.checkCancellation()
        // Request the provider's first supported representation in its own order.
        // A generic image offer needs inspection before it can be named.
        let offeredType = provider.registeredTypeIdentifiers.first { identifier in
            if identifier == UTType.image.identifier { return true }
            let offered = descriptor(type: identifier, filename: "照片")
            return MobilePhotoAssetResourcePolicy.isRAW(offered) ||
                (try? MobilePhotoAssetResourcePolicy.filename(offered)) != nil
        }
        guard let type = offeredType ?? (provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                ? UTType.image.identifier : nil) else {
            throw MobilePhotoAssetImportError.message("系统选片没有提供可导入的照片文件。")
        }
        let suggestedName = provider.suggestedName
        let transfer = MobileSystemPhotoTransfer()
        let photo = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard transfer.start(continuation) else { return }
                let request = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    guard transfer.isPending else { return }
                    let result = Result {
                        if let error { throw error }
                        guard let url else {
                            throw MobilePhotoAssetImportError.message("系统选片没有返回照片文件。")
                        }
                        // The provider deletes this URL when its callback returns.
                        return try stageFile(url, type: type, suggestedName: suggestedName)
                    }
                    transfer.finish(result)
                }
                transfer.install(request, progress: progress)
            }
        } onCancel: { transfer.cancel() }
        do { try Task.checkCancellation(); return photo }
        catch { photo.discard(); throw error }
    }

    private static func stageFile(_ source: URL, type: String, suggestedName: String?) throws -> StagedPhoto {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("filmsim-system-photo-\(UUID())", isDirectory: true)
        let partial = directory.appendingPathComponent("download.partial")
        let sourceSuffix = source.pathExtension
        let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        var filename = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? source.lastPathComponent
        if !sourceSuffix.isEmpty, (filename as NSString).pathExtension.isEmpty {
            filename += "." + sourceSuffix
        }
        let rawExtensions = MobilePhotoAssetResourcePolicy.rawExtensions
        if rawExtensions.contains(sourceSuffix.lowercased()),
           !rawExtensions.contains((filename as NSString).pathExtension.lowercased()),
           MobilePhotoAssetResourcePolicy.isRAW(descriptor(type: type, filename: filename)) {
            filename = (filename as NSString).deletingPathExtension + "." + sourceSuffix
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try files.copyItem(at: source, to: partial)
            let validated: (url: URL, filename: String)
            if type == UTType.image.identifier {
                validated = try validateGenericImage(partial, filename: filename, sourceSuffix: sourceSuffix)
            } else {
                validated = try MobilePhotoAssetResourcePolicy.validateDownload(partial,
                    resource: descriptor(type: type, filename: filename))
            }
            let destination = directory.appendingPathComponent(validated.filename)
            try files.moveItem(at: validated.url, to: destination)
            return StagedPhoto(url: destination, directory: directory)
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private static func validateGenericImage(_ file: URL, filename: String, sourceSuffix: String) throws
        -> (url: URL, filename: String) {
        guard let image = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let detected = CGImageSourceGetType(image) else {
            throw MobilePhotoAssetImportError.message("系统选片返回的照片文件无法读取。")
        }
        let actualType = detected as String
        let rawSuffix = MobilePhotoAssetResourcePolicy.rawExtensions.contains(sourceSuffix.lowercased())
            ? sourceSuffix : (filename as NSString).pathExtension
        if actualType == UTType.tiff.identifier, MobilePhotoAssetResourcePolicy.rawExtensions.contains(rawSuffix.lowercased()) {
            let candidate = (filename as NSString).deletingPathExtension + "." + rawSuffix
            return try MobilePhotoAssetResourcePolicy.validateDownload(file,
                resource: descriptor(type: UTType.rawImage.identifier, filename: candidate))
        }
        guard CGImageSourceGetCount(image) > 0 else {
            throw MobilePhotoAssetImportError.message("系统选片返回的照片文件无法读取。")
        }
        let resource = descriptor(type: actualType, filename: filename)
        return (file, try MobilePhotoAssetResourcePolicy.validatedFilename(resource, actualTypeIdentifier: actualType))
    }

    private static func descriptor(type: String, filename: String) -> MobilePhotoAssetResourceDescriptor {
        .init(index: 0, role: .photo, uniformTypeIdentifier: type, originalFilename: filename)
    }
}

private final class MobileSystemPhotoTransfer: @unchecked Sendable {
    private typealias StagedPhoto = MobileSystemPhotoImport.StagedPhoto
    private let lock = NSLock()
    private var continuation: CheckedContinuation<StagedPhoto, Error>?
    private var request: Progress?
    private var observation: NSKeyValueObservation?
    private var finished = false
    private var cancelled = false

    var isPending: Bool { lock.withLock { !finished } }

    func start(_ continuation: CheckedContinuation<MobileSystemPhotoImport.StagedPhoto, Error>) -> Bool {
        let pending = lock.withLock {
            guard !finished else { return false }
            self.continuation = continuation
            return true
        }
        if !pending { continuation.resume(throwing: CancellationError()) }
        return pending
    }

    func install(_ request: Progress, progress: @escaping @Sendable (Double) -> Void) {
        let observation = request.observe(\.fractionCompleted, options: [.new]) { _, change in
            if let fraction = change.newValue, fraction.isFinite, fraction > 0 {
                progress(min(fraction, 1))
            }
        }
        let shouldCancel = lock.withLock {
            if !finished {
                self.request = request
                self.observation = observation
            }
            return cancelled
        }
        if shouldCancel { request.cancel() }
    }

    func finish(_ result: Result<MobileSystemPhotoImport.StagedPhoto, Error>) {
        let waiting: CheckedContinuation<StagedPhoto, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let waiting = continuation
            continuation = nil
            request = nil
            observation = nil
            return waiting
        }
        if let waiting { waiting.resume(with: result) }
        else if case .success(let photo) = result { photo.discard() }
    }

    func cancel() {
        let pending: (continuation: CheckedContinuation<StagedPhoto, Error>?, request: Progress?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            cancelled = true
            let pending = (continuation, request)
            continuation = nil
            request = nil
            observation = nil
            return pending
        }
        pending?.continuation?.resume(throwing: CancellationError())
        pending?.request?.cancel()
    }
}
