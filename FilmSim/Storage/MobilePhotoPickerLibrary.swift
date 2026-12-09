import Foundation
#if canImport(UIKit)
import Observation
import Photos
import UIKit
#endif

struct MobilePhotoPickerItem: Identifiable, Equatable, Sendable {
    let id: String
    let filename: String
    let isRAW: Bool
}

struct MobilePhotoPickerIndexEntry: Sendable {
    let item: MobilePhotoPickerItem
    /// When the asset entered the photo library — the order the system Photos
    /// app's library shows. iOS 26 exposes it; absent on older systems.
    let addedDate: Date?
    let modificationDate: Date?
    let creationDate: Date?
    /// Retain the PHFetchResult slot even when equal timestamps are stabilized.
    let fetchedPosition: Int
}

enum MobilePhotoPickerOrdering {
    /// Newest addition first, exactly like the system Photos app's library:
    /// what matters to someone importing is when a photo arrived in their
    /// library, not when it was shot or last edited.
    ///
    /// Assets that share an addition second are ordered newest-shot first, and
    /// an asset that reports no addition date falls back to its last
    /// modification, then to its shooting date, so no photo is buried at the
    /// end merely because one date field is empty. The identifier is only the
    /// last resort, after the fetch slot, so the grid never reshuffles between
    /// loads.
    static func ordered(_ entries: [MobilePhotoPickerIndexEntry]) -> [MobilePhotoPickerIndexEntry] {
        entries.sorted(by: precedes)
    }

    /// The asset's position on the "added to the library" axis.
    static func effectiveAddedDate(_ entry: MobilePhotoPickerIndexEntry) -> Date {
        entry.addedDate ?? entry.modificationDate ?? entry.creationDate ?? .distantPast
    }

    private static func precedes(_ lhs: MobilePhotoPickerIndexEntry,
                                 _ rhs: MobilePhotoPickerIndexEntry) -> Bool {
        let left = effectiveAddedDate(lhs), right = effectiveAddedDate(rhs)
        if left != right { return left > right }
        // A missing shooting date takes the same last-place value as a missing
        // addition date: comparing it as "less than everything" keeps this a
        // total order, which a sorted(by:) comparator must be.
        let leftShot = lhs.creationDate ?? .distantPast, rightShot = rhs.creationDate ?? .distantPast
        if leftShot != rightShot { return leftShot > rightShot }
        if lhs.fetchedPosition != rhs.fetchedPosition { return lhs.fetchedPosition < rhs.fetchedPosition }
        return lhs.item.id < rhs.item.id
    }

    /// The picker and the library both show newest addition first, but the
    /// library grows in pick order. Adding a batch back-to-front gives the
    /// first pick the newest addition time, so the imported photos keep the
    /// order the picker displayed instead of appearing reversed.
    static func importOrder(_ identifiers: [String]) -> [String] {
        identifiers.reversed()
    }
}

#if canImport(UIKit)
enum MobilePhotoPickerAccessState: Equatable, Sendable {
    case loading, ready, limited, denied, restricted
    case error(String)
}

struct PhotoPickerThumbnailVersion: Equatable, Sendable {
    let library: Int
    let asset: Int
}

/// Browsing publishes dates and IDs first. Resource details are resolved only
/// for visible photos or while the user is filtering for RAW.
@MainActor @Observable
final class MobilePhotoPickerLibrary {
    private(set) var items: [MobilePhotoPickerItem] = []
    private(set) var rawItems: [MobilePhotoPickerItem] = []
    private(set) var accessState: MobilePhotoPickerAccessState = .loading
    private(set) var thumbnailRevision = 0
    private(set) var isResolvingRAW = false
    private var resolvedMetadata: [String: MobilePhotoPickerItem] = [:]
    private var assetRevisions: [String: Int] = [:]

    @ObservationIgnored private let worker = DispatchQueue(label: "filmsim.photo-picker.index", qos: .userInitiated)
    @ObservationIgnored private let metadataWorker = DispatchQueue(label: "filmsim.photo-picker.resources", qos: .userInitiated)
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var loadToken: PhotoPickerLoadToken?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var index: PhotoPickerIndex?
    @ObservationIgnored private var indexedAuthorization: PHAuthorizationStatus?
    @ObservationIgnored private var observer: PhotoPickerChangeObserver?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var presented = false
    @ObservationIgnored private var presentation = 0
    @ObservationIgnored private var authorizationTask: Task<PHAuthorizationStatus, Never>?
    @ObservationIgnored private var removedIdentifiers: Set<String> = []
    @ObservationIgnored private var changedIdentifiers: Set<String> = []
    @ObservationIgnored private var resetImagesAfterRefresh = false
    @ObservationIgnored private var visibleMetadata: [String] = []
    @ObservationIgnored private var pendingMetadata: Set<String> = []
    @ObservationIgnored private var metadataToken: PhotoPickerLoadToken?
    @ObservationIgnored private var rawFilterEnabled = false
    @ObservationIgnored private var rawCandidateToken: PhotoPickerLoadToken?
    @ObservationIgnored private var rawScanIDs: [String]?
    @ObservationIgnored private var rawScanPosition = 0
    @ObservationIgnored private var manager = MobilePhotoPickerLibrary.makeImageManager()
    @ObservationIgnored private var requests: [PHImageRequestID: PhotoPickerThumbnailRequest] = [:]
    @ObservationIgnored private var tickets: [UUID: PHImageRequestID] = [:]
    @ObservationIgnored private var requestOrder: [PHImageRequestID] = []
    @ObservationIgnored private var requestsSinceCacheReset = 0
    @ObservationIgnored private var preheat: PhotoPickerPreheat?

    init() {
        observer = PhotoPickerChangeObserver { [weak self] change in
            DispatchQueue.main.async { [weak self] in self?.libraryDidChange(change) }
        }
    }

    deinit {
        loadToken?.cancel()
        metadataToken?.cancel()
        rawCandidateToken?.cancel()
        authorizationTask?.cancel()
        if observing, let observer { PHPhotoLibrary.shared().unregisterChangeObserver(observer) }
        for (id, request) in requests { request.manager.cancelImageRequest(id) }
        manager.stopCachingImagesForAllAssets()
    }

    /// The system prompt is shared across concurrent callers and appears only
    /// while authorization is undetermined. Limited access remains usable.
    func requestAuthorization() async {
        presented = true
        let currentPresentation = presentation
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            let task: Task<PHAuthorizationStatus, Never>
            if let authorizationTask { task = authorizationTask }
            else {
                task = Task {
                    await withCheckedContinuation { continuation in
                        PHPhotoLibrary.requestAuthorization(for: .readWrite) { continuation.resume(returning: $0) }
                    }
                }
                authorizationTask = task
            }
            _ = await task.value
            authorizationTask = nil
        }
        guard !Task.isCancelled, presentation == currentPresentation else { return }
        await load(recheckLimited: true)
    }

    /// Recheck the grant on return from Settings or the limited-access manager.
    func load() async {
        await load(recheckLimited: true)
    }

    private func load(recheckLimited: Bool) async {
        guard presented, !Task.isCancelled else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            if status == .notDetermined, authorizationTask != nil { return }
            clearIndex()
            accessState = Self.state(for: status)
            return
        }
        if let indexedAuthorization, indexedAuthorization != status { clearIndex() }
        ensureObserving()
        if status == .limited, recheckLimited, index != nil {
            // Membership can change while the enum remains .limited.
            clearIndex()
        }
        if let refreshTask {
            await refreshTask.value
        } else if index == nil || refreshPending {
            await startRefresh(status: status).value
        } else {
            PhotoPickerDiagnostics.write("load reused items=\(items.count)")
        }
        while status == .limited, presented, accessState == .loading,
              let refreshTask, !Task.isCancelled {
            await refreshTask.value
        }
    }

    @discardableResult
    private func startRefresh(status: PHAuthorizationStatus, input: PhotoPickerIndexInput = .init()) -> Task<Void, Never> {
        precondition(refreshTask == nil)
        generation &+= 1
        let currentGeneration = generation
        refreshPending = false
        indexedAuthorization = status
        PhotoPickerDiagnostics.write("load begin generation=\(currentGeneration) auth=\(status.rawValue) oldIndex=\(index != nil) items=\(items.count)")
        if index == nil {
            accessState = .loading
        }
        let token = PhotoPickerLoadToken()
        loadToken = token
        let task = Task { [weak self, worker] in
            let snapshot = await withCheckedContinuation { continuation in
                worker.async {
                    continuation.resume(returning: Self.fetchIndex(input, cancelled: token))
                }
            }
            self?.finishRefresh(snapshot, generation: currentGeneration, status: status, token: token)
        }
        refreshTask = task
        return task
    }

    private func finishRefresh(_ snapshot: PhotoPickerIndex?, generation currentGeneration: UInt64,
                               status: PHAuthorizationStatus, token: PhotoPickerLoadToken) {
        guard generation == currentGeneration, loadToken === token else { return }
        loadToken = nil
        refreshTask = nil
        let latest = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if latest != status {
            clearIndex()
            accessState = Self.state(for: latest)
            if presented, latest == .authorized || latest == .limited { startRefresh(status: latest) }
            return
        }
        guard !token.isCancelled, let snapshot else {
            if index == nil { accessState = .error("暂时无法读取照片图库。") }
            return
        }
        if status == .limited, refreshPending {
            // A membership change can race the fetch. Never publish its stale scope.
            startRefresh(status: status)
            return
        }
        index = snapshot
        if !refreshPending {
            if resetImagesAfterRefresh {
                resolvedMetadata.removeAll()
                cancelMetadata()
                cancelAllThumbnails()
                resetImagesAfterRefresh = false
            } else {
                invalidateAssets(changedIdentifiers)
            }
            removedIdentifiers.removeAll()
            changedIdentifiers.removeAll()
        }
        resolvedMetadata = resolvedMetadata.filter { snapshot.positions[$0.key] != nil }
        assetRevisions = assetRevisions.filter { snapshot.positions[$0.key] != nil }
        let updated = removedIdentifiers.isEmpty ? snapshot.items : snapshot.items.filter { !removedIdentifiers.contains($0.id) }
        if items != updated { items = updated }
        accessState = Self.state(for: status)
        PhotoPickerDiagnostics.write("load ready generation=\(currentGeneration) items=\(items.count) revision=\(thumbnailRevision)")
        if rawFilterEnabled { restartRAWScan() }
        if refreshPending { startRefresh(status: status) }
    }

    func metadata(for id: String) -> MobilePhotoPickerItem? { resolvedMetadata[id] }

    func thumbnailVersion(for id: String) -> PhotoPickerThumbnailVersion {
        .init(library: thumbnailRevision, asset: assetRevisions[id, default: 0])
    }

    func requestMetadata(for id: String) {
        guard presented, index?.positions[id] != nil, !removedIdentifiers.contains(id),
              resolvedMetadata[id] == nil, pendingMetadata.insert(id).inserted else { return }
        visibleMetadata.append(id)
        // Bound queued scroll work. A cell that returns to view can ask again.
        if visibleMetadata.count > 64 { pendingMetadata.remove(visibleMetadata.removeFirst()) }
        pumpMetadata()
    }

    func setRAWFilter(_ enabled: Bool) {
        guard enabled != rawFilterEnabled else { return }
        rawFilterEnabled = enabled
        if enabled { stopPreheating() }
        restartRAWScan()
    }

    private func restartRAWScan() {
        rawCandidateToken?.cancel(); rawCandidateToken = nil
        rawScanIDs = nil
        rawScanPosition = 0
        guard rawFilterEnabled, presented else { isResolvingRAW = false; return }
        rebuildRAWItems()
        let unresolved = items.compactMap { resolvedMetadata[$0.id] == nil ? $0.id : nil }
        guard !unresolved.isEmpty else { isResolvingRAW = false; return }
        isResolvingRAW = true
        let token = PhotoPickerLoadToken()
        rawCandidateToken = token
        metadataWorker.async { [weak self] in
            let candidates = Self.rawCandidateIdentifiers(cancelled: token)
            guard !token.isCancelled else { return }
            // PhotoKit's RAW album accelerates the useful results. Check the
            // remainder too, including grants without a usable smart album.
            let prioritized = unresolved.filter { candidates.contains($0) }
                + unresolved.filter { !candidates.contains($0) }
            DispatchQueue.main.async { [weak self] in
                guard let self, rawCandidateToken === token, !token.isCancelled else { return }
                rawCandidateToken = nil
                rawScanIDs = prioritized
                pumpMetadata()
            }
        }
    }

    nonisolated private static func rawCandidateIdentifiers(cancelled token: PhotoPickerLoadToken) -> Set<String> {
        let albums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil)
        guard !token.isCancelled, let album = albums.firstObject else { return [] }
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let assets = PHAsset.fetchAssets(in: album, options: options)
        var identifiers: Set<String> = []
        for position in 0..<assets.count {
            guard !token.isCancelled else { return [] }
            autoreleasepool { _ = identifiers.insert(assets.object(at: position).localIdentifier) }
        }
        return identifiers
    }

    private func pumpMetadata() {
        guard presented, let index, metadataToken == nil else { return }
        var identifiers = Array(visibleMetadata.prefix(12))
        visibleMetadata.removeFirst(identifiers.count)
        if rawFilterEnabled, let rawScanIDs {
            while identifiers.count < 12, rawScanPosition < rawScanIDs.count {
                let id = rawScanIDs[rawScanPosition]
                rawScanPosition += 1
                if resolvedMetadata[id] == nil, pendingMetadata.insert(id).inserted { identifiers.append(id) }
            }
        }
        let work = identifiers.compactMap { id -> PhotoPickerMetadataWork? in
            guard resolvedMetadata[id] == nil, !removedIdentifiers.contains(id),
                  let position = index.positions[id] else { return nil }
            return .init(id: id, asset: index.assets.object(at: position), revision: thumbnailVersion(for: id))
        }
        guard !work.isEmpty else {
            pendingMetadata.subtract(identifiers)
            if !visibleMetadata.isEmpty { pumpMetadata() }
            else if rawCandidateToken == nil { isResolvingRAW = false }
            return
        }
        let batchIdentifiers = identifiers
        let token = PhotoPickerLoadToken()
        metadataToken = token
        metadataWorker.async { [weak self] in
            let results = work.compactMap { job -> PhotoPickerMetadataResult? in
                guard !token.isCancelled else { return nil }
                return autoreleasepool {
                    let value = MobilePhotoAssetImporter.pickerMetadata(job.asset)
                    let item = MobilePhotoPickerItem(id: job.id, filename: value.filename ?? "照片", isRAW: value.isRAW)
                    return .init(item: item, revision: job.revision)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.finishMetadata(results, identifiers: batchIdentifiers, token: token)
            }
        }
    }

    private func finishMetadata(_ results: [PhotoPickerMetadataResult], identifiers: [String], token: PhotoPickerLoadToken) {
        guard metadataToken === token else { return }
        metadataToken = nil
        pendingMetadata.subtract(identifiers)
        var hasNewRAW = false
        if !token.isCancelled {
            for result in results {
                let id = result.item.id
                guard index?.positions[id] != nil, !removedIdentifiers.contains(id) else { continue }
                guard thumbnailVersion(for: id) == result.revision else {
                    requestMetadata(for: id)
                    continue
                }
                resolvedMetadata[result.item.id] = result.item
                hasNewRAW = hasNewRAW || result.item.isRAW
            }
        }
        if rawFilterEnabled, hasNewRAW { rebuildRAWItems() }
        pumpMetadata()
    }

    private func rebuildRAWItems() {
        let confirmed = items.compactMap { item -> MobilePhotoPickerItem? in
            guard let metadata = resolvedMetadata[item.id], metadata.isRAW else { return nil }
            return metadata
        }
        if rawItems != confirmed { rawItems = confirmed }
    }

    /// targetSize is in pixels. Bound visible and nearby requests to thumbnails.
    @discardableResult
    func requestThumbnail(id: String, targetSize: CGSize,
                          callback: @escaping @MainActor (UIImage?) -> Void) -> PHImageRequestID {
        guard presented, !removedIdentifiers.contains(id), let index, let position = index.positions[id] else {
            PhotoPickerDiagnostics.write("request index-miss id=\(id) index=\(index != nil) items=\(items.count) revision=\(thumbnailRevision)")
            callback(nil)
            return PHInvalidImageRequestID
        }
        let width = targetSize.width.isFinite ? min(512, max(1, targetSize.width)) : 256
        let height = targetSize.height.isFinite ? min(512, max(1, targetSize.height)) : 256
        let target = CGSize(width: width, height: height)
        while requests.count >= 64, let oldest = requestOrder.first {
            let evicted = requests[oldest]
            cancelThumbnail(oldest)
            if evicted?.didDeliverImage == false { evicted?.callback(nil) }
        }
        resetCacheIfIdle()
        let asset = index.assets.object(at: position)
        let options = Self.thumbnailOptions()
        let ticket = UUID()
        PhotoPickerDiagnostics.write("request begin ticket=\(ticket) id=\(id) target=\(target) asset=\(asset.pixelWidth)x\(asset.pixelHeight)")
        let requestedManager = manager
        let request = requestedManager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill,
                                                   options: options) { [weak self] image, info in
            PhotoPickerDiagnostics.write("callback ticket=\(ticket) image=\(String(describing: image?.size)) cancelled=\(String(describing: info?[PHImageCancelledKey])) degraded=\(String(describing: info?[PHImageResultIsDegradedKey])) cloud=\(String(describing: info?[PHImageResultIsInCloudKey])) error=\(String(describing: info?[PHImageErrorKey]))")
            let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
            let delivery = PhotoPickerThumbnailDelivery(image: image, cancelled: cancelled,
                isFinal: cancelled || info?[PHImageErrorKey] != nil ||
                    (info?[PHImageResultIsDegradedKey] as? Bool) != true)
            // PhotoKit may call synchronously before returning its request ID.
            // The actor hop ensures ticket registration has completed first.
            Task { @MainActor [weak self] in self?.deliver(delivery, ticket: ticket) }
        }
        guard request != PHInvalidImageRequestID else {
            PhotoPickerDiagnostics.write("request invalid ticket=\(ticket)")
            callback(nil)
            return PHInvalidImageRequestID
        }
        requests[request] = PhotoPickerThumbnailRequest(ticket: ticket, manager: requestedManager,
                                                       identifier: id, callback: callback)
        tickets[ticket] = request
        requestOrder.append(request)
        requestsSinceCacheReset += 1
        preheatNear(id: id, target: target, options: options, index: index)
        PhotoPickerDiagnostics.write("request registered ticket=\(ticket) request=\(request) active=\(requests.count)")
        return request
    }

    private static func thumbnailOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        // Fast-only delivery can fail with MissingResource for newly imported
        // assets that do not yet have a cached derivative. Opportunistic delivery
        // can generate a bounded thumbnail and show an early cloud preview.
        options.deliveryMode = .opportunistic
        options.resizeMode = .exact
        // Show the picture as the system library shows it, edits included
        // (Apple Intelligence clean-up, crops, filters). The original version
        // would hide the edit and make the photo hard to recognise; import
        // resolves the same rendered copy for an adjusted asset.
        options.version = .current
        options.isNetworkAccessAllowed = true
        return options
    }

    private func preheatNear(id: String, target: CGSize, options: PHImageRequestOptions, index: PhotoPickerIndex) {
        guard !rawFilterEnabled, let rank = index.ranks[id] else { return }
        if let preheat, preheat.target == target, abs(preheat.center - rank) < 8 { return }
        stopPreheating()
        let range = max(0, rank - 8)..<min(index.items.count, rank + 17)
        let assets = index.items[range].compactMap { item -> PHAsset? in
            guard !removedIdentifiers.contains(item.id), let position = index.positions[item.id] else { return nil }
            return index.assets.object(at: position)
        }
        preheat = PhotoPickerPreheat(center: rank, assets: assets, target: target, options: options)
        manager.startCachingImages(for: assets, targetSize: target, contentMode: .aspectFill, options: options)
    }

    private func stopPreheating() {
        guard let preheat else { return }
        manager.stopCachingImages(for: preheat.assets, targetSize: preheat.target,
                                  contentMode: .aspectFill, options: preheat.options)
        self.preheat = nil
    }

    func cancelThumbnail(_ id: PHImageRequestID) {
        guard let request = requests.removeValue(forKey: id) else { return }
        PhotoPickerDiagnostics.write("cancel request=\(id) ticket=\(request.ticket)")
        tickets.removeValue(forKey: request.ticket)
        requestOrder.removeAll { $0 == id }
        request.manager.cancelImageRequest(id)
        resetCacheIfIdle()
    }

    func cancelAllThumbnails() {
        PhotoPickerDiagnostics.write("cancelAll active=\(requests.count) revision=\(thumbnailRevision)")
        for (id, request) in requests { request.manager.cancelImageRequest(id) }
        requests.removeAll(); tickets.removeAll(); requestOrder.removeAll()
        manager.stopCachingImagesForAllAssets()
        preheat = nil
        manager = Self.makeImageManager()
        requestsSinceCacheReset = 0
        thumbnailRevision &+= 1
    }

    /// Keep the authorized catalog across presentations in the same scene.
    func stop() {
        PhotoPickerDiagnostics.write("stop items=\(items.count) active=\(requests.count)")
        presentation &+= 1
        presented = false
        setRAWFilter(false)
        cancelMetadata()
        if indexedAuthorization == .limited {
            clearIndex()
        } else {
            stopPreheating()
            for id in requestOrder { cancelThumbnail(id) }
        }
    }

    private func cancelMetadata() {
        metadataToken?.cancel(); metadataToken = nil
        visibleMetadata.removeAll(); pendingMetadata.removeAll()
    }

    private func clearIndex() {
        generation &+= 1
        loadToken?.cancel(); loadToken = nil
        refreshTask = nil; refreshPending = false
        cancelMetadata()
        rawCandidateToken?.cancel(); rawCandidateToken = nil
        rawScanIDs = nil; rawScanPosition = 0; isResolvingRAW = false
        resolvedMetadata.removeAll(); removedIdentifiers.removeAll(); changedIdentifiers.removeAll(); assetRevisions.removeAll()
        resetImagesAfterRefresh = false
        if !items.isEmpty { items = [] }
        if !rawItems.isEmpty { rawItems = [] }
        cancelAllThumbnails()
        index = nil; indexedAuthorization = nil
    }

    private func ensureObserving() {
        guard !observing, let observer else { return }
        PHPhotoLibrary.shared().register(observer)
        observing = true
    }

    private func libraryDidChange(_ change: PHChange) {
        guard observing else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == indexedAuthorization else {
            if indexedAuthorization != nil { clearIndex() }
            if presented, status == .authorized || status == .limited { startRefresh(status: status) }
            else if status != .notDetermined { accessState = Self.state(for: status) }
            return
        }
        guard let index else {
            // Once a first full-access snapshot has published, catch up with
            // any changes received before its fetch result was available.
            if refreshTask != nil { refreshPending = true }
            return
        }
        guard let delta = change.changeDetails(for: index.assets) else {
            if refreshTask != nil {
                refreshPending = true
                resetImagesAfterRefresh = true
            }
            return
        }
        let input: PhotoPickerIndexInput
        if delta.hasIncrementalChanges {
            let removed = Set(delta.removedObjects.map(\.localIdentifier))
            let changed = Set(delta.changedObjects.map(\.localIdentifier))
            removedIdentifiers.formUnion(removed)
            changedIdentifiers.formUnion(changed)
            invalidateAssets(removed)
            if !removed.isEmpty { items.removeAll { removed.contains($0.id) } }
            if rawFilterEnabled { rebuildRAWItems() }
            input = .init(assets: delta.fetchResultAfterChanges, previous: index.entries, changed: changed)
        } else {
            if status == .limited {
                clearIndex()
            } else {
                resetImagesAfterRefresh = true
            }
            input = .init(assets: delta.fetchResultAfterChanges)
        }
        if refreshTask != nil {
            refreshPending = true
        } else {
            startRefresh(status: status, input: input)
        }
    }

    private func invalidateAssets(_ identifiers: Set<String>) {
        guard !identifiers.isEmpty else { return }
        stopPreheating()
        for id in identifiers {
            resolvedMetadata[id] = nil
            assetRevisions[id, default: 0] &+= 1
        }
        let stale = requests.compactMap { identifiers.contains($0.value.identifier) ? $0.key : nil }
        for id in stale { cancelThumbnail(id) }
    }

    private func deliver(_ delivery: PhotoPickerThumbnailDelivery, ticket: UUID) {
        guard let id = tickets[ticket], var request = requests[id] else {
            PhotoPickerDiagnostics.write("deliver stale ticket=\(ticket)")
            return
        }
        PhotoPickerDiagnostics.write("deliver accepted ticket=\(ticket) image=\(String(describing: delivery.image?.size)) cancelled=\(delivery.cancelled) final=\(delivery.isFinal)")
        if delivery.isFinal {
            tickets.removeValue(forKey: ticket)
            requests.removeValue(forKey: id)
            requestOrder.removeAll { $0 == id }
        } else if delivery.image != nil {
            request.didDeliverImage = true
            requests[id] = request
        }
        // A degraded callback is not completion. Keep its ticket for the final
        // image, and retain a useful preview if the final download later fails.
        if !delivery.cancelled, delivery.image != nil || (delivery.isFinal && !request.didDeliverImage) {
            request.callback(delivery.image)
        }
        if delivery.isFinal { resetCacheIfIdle() }
    }

    private func resetCacheIfIdle() {
        // PhotoKit owns its cache policy. Rotate our manager at an idle request
        // boundary rather than keeping a long-scrolling grid's cache forever.
        guard requests.isEmpty, requestsSinceCacheReset >= 96 else { return }
        manager.stopCachingImagesForAllAssets()
        preheat = nil
        manager = Self.makeImageManager()
        requestsSinceCacheReset = 0
    }

    private static func makeImageManager() -> PHCachingImageManager {
        let manager = PHCachingImageManager()
        // On iOS 26+ this property is unused/deprecated. Exact bounded requests
        // and no full-library preheating remain the cache policy on those OSes.
        if #unavailable(iOS 26) { manager.allowsCachingHighQualityImages = false }
        return manager
    }

    private static func state(for status: PHAuthorizationStatus) -> MobilePhotoPickerAccessState {
        switch status {
        case .authorized: .ready
        case .limited: .limited
        case .notDetermined, .denied: .denied
        case .restricted: .restricted
        @unknown default: .error("暂时无法读取照片图库。")
        }
    }

    nonisolated private static func fetchIndex(_ input: PhotoPickerIndexInput, cancelled token: PhotoPickerLoadToken) -> PhotoPickerIndex? {
        guard !token.isCancelled else { return nil }
        // No sort descriptors: PhotoKit returns the library's own order, and
        // the index is ordered in memory by when each asset entered the
        // library. A modification-date sort put recently added photos wherever
        // their last edit fell, which is not the order Photos shows.
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.wantsIncrementalChangeDetails = true
        let assets = input.assets ?? PHAsset.fetchAssets(with: .image, options: options)
        var entries: [MobilePhotoPickerIndexEntry] = []
        var positions: [String: Int] = [:]
        entries.reserveCapacity(assets.count)
        positions.reserveCapacity(assets.count)
        for position in 0..<assets.count {
            guard !token.isCancelled else { return nil }
            autoreleasepool {
                let asset = assets.object(at: position)
                let id = asset.localIdentifier
                if let previous = input.previous[id], !input.changed.contains(id) {
                    entries.append(.init(item: previous.item, addedDate: previous.addedDate,
                                         modificationDate: previous.modificationDate, creationDate: previous.creationDate,
                                         fetchedPosition: position))
                } else {
                    var addedDate: Date?
                    if #available(iOS 26.0, *) { addedDate = asset.addedDate }
                    entries.append(.init(item: .init(id: id, filename: "照片", isRAW: false), addedDate: addedDate,
                                         modificationDate: asset.modificationDate, creationDate: asset.creationDate,
                                         fetchedPosition: position))
                }
                positions[id] = position
            }
        }
        guard !token.isCancelled else { return nil }
        let ordered = MobilePhotoPickerOrdering.ordered(entries)
        guard !token.isCancelled else { return nil }
        return PhotoPickerIndex(assets: assets, items: ordered.map(\.item), positions: positions,
                                ranks: Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.item.id, $0.offset) }),
                                entries: Dictionary(uniqueKeysWithValues: entries.map { ($0.item.id, $0) }))
    }
}

private enum PhotoPickerDiagnostics {
    private static let lock = NSLock()
    nonisolated static func write(_ message: @autoclosure () -> String) {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard environment["FILMSIM_PICKER_DIAGNOSTICS"] == "1" ||
              environment["FILMSIM_PHOTO_PICKER_DIAGNOSTICS"] == "1" else { return }
        lock.lock(); defer { lock.unlock() }
        let data = Data(("\(Date().timeIntervalSince1970) \(message())\n").utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-photo-picker.log")
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            do { try file.seekToEnd(); try file.write(contentsOf: data) } catch { }
        } else { try? data.write(to: url) }
        #endif
    }
}

private struct PhotoPickerIndex: @unchecked Sendable {
    let assets: PHFetchResult<PHAsset>
    let items: [MobilePhotoPickerItem]
    let positions: [String: Int]
    let ranks: [String: Int]
    let entries: [String: MobilePhotoPickerIndexEntry]
}

private struct PhotoPickerIndexInput: @unchecked Sendable {
    var assets: PHFetchResult<PHAsset>? = nil
    var previous: [String: MobilePhotoPickerIndexEntry] = [:]
    var changed: Set<String> = []
}

private struct PhotoPickerMetadataWork: @unchecked Sendable {
    let id: String
    let asset: PHAsset
    let revision: PhotoPickerThumbnailVersion
}

private struct PhotoPickerMetadataResult: Sendable {
    let item: MobilePhotoPickerItem
    let revision: PhotoPickerThumbnailVersion
}

private struct PhotoPickerPreheat {
    let center: Int
    let assets: [PHAsset]
    let target: CGSize
    let options: PHImageRequestOptions
}

private final class PhotoPickerLoadToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

private final class PhotoPickerChangeObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let changed: @Sendable (PHChange) -> Void
    init(changed: @escaping @Sendable (PHChange) -> Void) { self.changed = changed }
    func photoLibraryDidChange(_ changeInstance: PHChange) { changed(changeInstance) }
}

private struct PhotoPickerThumbnailDelivery: @unchecked Sendable {
    let image: UIImage?
    let cancelled: Bool
    let isFinal: Bool
}

private struct PhotoPickerThumbnailRequest: @unchecked Sendable {
    let ticket: UUID
    let manager: PHCachingImageManager
    let identifier: String
    let callback: @MainActor (UIImage?) -> Void
    var didDeliverImage = false
}
#endif
