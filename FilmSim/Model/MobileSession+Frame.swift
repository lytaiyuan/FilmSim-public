import CoreGraphics
import Foundation

// MARK: - Frame editor API

/// Main-actor facade the picture-frame panel, caption sheet and signature
/// sheet use. Every mutation goes through MobileSession.updateEdit, so undo,
/// persistence and preview invalidation share the existing path.
@MainActor
extension MobileSession {
    // MARK: Reads

    var frameSettings: MobileFrameSettings? { currentPhoto?.edit.pictureFrame }

    var framePreset: MobileFramePreset? {
        guard let id = frameSettings?.presetID else {
            return MobileFrameCatalog.preset(id: MobileFrameSettings.defaultPresetID)
        }
        return MobileFrameCatalog.preset(id: id)
    }

    var framePresetID: String? { frameSettings?.presetID }

    var isPictureFrameEnabled: Bool { frameSettings?.enabled == true }

    var hasUnknownFramePreset: Bool {
        guard let settings = frameSettings else { return false }
        return MobileFrameCatalog.preset(id: settings.presetID) == nil
    }

    var isFrameCompareBypassed: Bool { isPictureFrameBypassed }

    func frameMargin(for presetID: String) -> Int {
        frameSettings?.margin(for: presetID) ?? MobileFrameSettings.defaultMargin
    }

    func frameSwitch(_ key: MobileFrameSwitchKey) -> Bool {
        guard let id = framePreset?.id else { return key.defaultEnabled }
        return frameSettings?.isSwitchOn(key, presetID: id) ?? key.defaultEnabled
    }

    func frameTextOverride(_ field: MobileFrameTextField) -> MobileFrameTextOverride {
        guard let id = framePreset?.id else { return MobileFrameTextOverride(mode: .inherit, value: "") }
        return frameSettings?.textOverride(field, presetID: id)
            ?? MobileFrameTextOverride(mode: .inherit, value: "")
    }

    /// The inherited string for a field. Year slots use the photo's EXIF date,
    /// then its library-added date, instead of the catalogue's sample year.
    func frameTemplateText(_ field: MobileFrameTextField) -> String {
        if field == .year, let photo = currentPhoto {
            return MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt)
        }
        return framePreset?.templateDefaultTexts[field] ?? ""
    }

    /// The literal string this field currently prints, after inherit/custom/
    /// hidden resolution. An empty result means nothing is printed.
    func frameText(_ field: MobileFrameTextField) -> String {
        let override = frameTextOverride(field)
        switch override.mode {
        case .hidden: return ""
        case .custom: return override.value
        case .inherit:
            if field == .sealText, frameSettings?.sealPreset == nil { return "影" }
            return frameTemplateText(field)
        }
    }

    func frameSignature() -> SignaturePlacement {
        frameSettings?.signature ?? SignaturePlacement()
    }

    var frameCapturedYearText: String? {
        guard let photo = currentPhoto else { return nil }
        return MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt)
    }

    /// Overflow and missing-signature warnings for the current settings.
    func frameWarnings() -> [MobileFrameTextWarning] {
        guard let photo = currentPhoto else { return [] }
        return frameWarnings(for: photo)
    }

    func frameWarnings(for photo: MobilePhoto) -> [MobileFrameTextWarning] {
        guard var settings = photo.edit.pictureFrame, settings.enabled else { return [] }
        settings.clamp()
        guard let plan = mobileFramePlan(settings: settings, photo: photo,
                                         signatureAvailable: !frameSignatureUnavailable) else { return [] }
        return plan.warnings
    }

    /// Resolution-independent plan for the current mount. Used by the panel for
    /// live warnings and by tests; drawing paths build the same plan.
    func framePlan(for photo: MobilePhoto, signatureAvailable: Bool? = nil) -> MobileFrameCompositionPlan? {
        guard let settings = photo.edit.pictureFrame else { return nil }
        let available = signatureAvailable ?? !frameSignatureUnavailable
        return mobileFramePlan(settings: settings, photo: photo, signatureAvailable: available)
    }

    private func mobileFramePlan(settings: MobileFrameSettings, photo: MobilePhoto,
                                 signatureAvailable: Bool) -> MobileFrameCompositionPlan? {
        let geometry = MobileGeometry.plan(width: photo.width, height: photo.height,
                                           edit: photo.edit, longEdge: 2048)
        return MobileFramePlanBuilder.plan(settings: settings, photoPixelWidth: geometry.width,
                                           photoPixelHeight: geometry.height,
                                           signatureAvailable: signatureAvailable,
                                           defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt))
    }

    // MARK: Mutations

    /// Applies one frame-settings change through the normal edit pipeline. A
    /// slider drag that already called beginGesture records a single undo step.
    private func mutateFrameSettings(_ change: (inout MobileFrameSettings) -> Void) {
        guard currentPhoto != nil else { return }
        updateEdit { edit in
            var settings = edit.pictureFrame ?? MobileFrameSettings()
            change(&settings)
            settings.clamp()
            edit.pictureFrame = settings
        }
    }

    func setPictureFrameEnabled(_ enabled: Bool) {
        mutateFrameSettings { $0.enabled = enabled }
    }

    /// Choosing a preset enables the mount. The stable preset identity is
    /// stored; array order and localized names are never identities.
    func selectFramePreset(_ presetID: String) {
        guard let preset = MobileFrameCatalog.preset(id: presetID) else { return }
        mutateFrameSettings { $0.presetID = preset.id; $0.enabled = true }
    }

    func setFrameMargin(_ value: Int) {
        guard let id = framePreset?.id else { return }
        mutateFrameSettings { $0.setMargin(value, for: id) }
    }

    func resetFrameMargin() {
        guard let id = framePreset?.id else { return }
        mutateFrameSettings { $0.resetMargin(for: id) }
    }

    func commitFrameText(_ field: MobileFrameTextField, text: String, sealPreset: SealDesign.Style = .long) {
        guard let id = framePreset?.id else { return }
        mutateFrameSettings {
            if field == .sealText { $0.sealPreset = sealPreset }
            $0.setText(MobileFrameTextOverride(mode: .custom, value: text), for: field, presetID: id)
        }
    }

    func setFrameTextMode(_ field: MobileFrameTextField, mode: MobileFrameTextMode) {
        guard let id = framePreset?.id else { return }
        let current = frameTextOverride(field)
        mutateFrameSettings {
            $0.setText(MobileFrameTextOverride(mode: mode, value: current.value),
                       for: field, presetID: id)
        }
    }

    func resetFrameText(_ field: MobileFrameTextField) {
        guard let id = framePreset?.id else { return }
        mutateFrameSettings { $0.resetText(for: field, presetID: id) }
    }

    /// The user asked to print the capture year. The literal year is stored, so
    /// a later capture-time change never rewrites it.
    func insertFrameCapturedYear(into field: MobileFrameTextField) {
        guard let year = frameCapturedYearText else { return }
        commitFrameText(field, text: year)
    }

    func setFrameSwitch(_ key: MobileFrameSwitchKey, on: Bool) {
        guard let id = framePreset?.id else { return }
        mutateFrameSettings { $0.setSwitch(key, on: on, presetID: id) }
    }

    func setAcrylicBacking(_ backing: MobileAcrylicBacking) {
        mutateFrameSettings { $0.acrylicBacking = backing }
    }

    // MARK: Seal appearance (08 朱印小品)

    var frameSealScale: Double { frameSettings?.sealScale ?? MobileFrameSettings.defaultSealScale }

    func setFrameSealScale(_ value: Double) {
        mutateFrameSettings { $0.setSealScale(value) }
    }

    func resetFrameSealAppearance() {
        guard let id = framePreset?.id else { return }
        mutateFrameSettings {
            $0.resetSealAppearance()
            $0.resetText(for: .sealText, presetID: id)
        }
    }

    func updateFrameSignature(_ change: (inout SignaturePlacement) -> Void) {
        // A reselected or removed mark retries the decode on the next render.
        frameSignatureUnavailable = false
        mutateFrameSettings { change(&$0.signature); $0.signature.clamp() }
    }

    func setFrameSignatureKind(_ kind: MobileSignatureKind) {
        updateFrameSignature { $0.kind = kind }
    }

    func resetFrameSignature() {
        updateFrameSignature { $0 = SignaturePlacement() }
    }

    /// Clears this photo's mount only. The filmed edge and the local signature
    /// library are untouched.
    func resetPictureFrame() {
        guard currentPhoto != nil else { return }
        updateEdit { $0.pictureFrame = nil }
    }

    /// Momentary no-frame comparison; hides the mount and signature, keeps the
    /// filmed edge and grading. Not an undo step.
    func setPictureFrameBypassed(_ bypassed: Bool) {
        guard isPictureFrameBypassed != bypassed else { return }
        isPictureFrameBypassed = bypassed
        if bypassed { setComparing(false) } else { endCompare() }
        renderPreview()
    }

    func resetPictureFrameBypass() {
        if isPictureFrameBypassed {
            isPictureFrameBypassed = false
            renderPreview()
        }
    }

    // MARK: Signature library

    func signatureLibraryEntries() async -> [MobileSignatureLibraryEntry] {
        do { return try await signatureStore.library() }
        catch {
            self.error = "签名库读取失败：\(error.localizedDescription)"
            return []
        }
    }

    func importSignaturePNG(data: Data, name: String) async throws -> MobileSignatureLibraryEntry {
        try await signatureStore.importPNG(data: data, name: name)
    }

    func importSignaturePNG(fileURL: URL, name: String? = nil) async throws -> MobileSignatureLibraryEntry {
        try await signatureStore.importPNG(fileURL: fileURL, name: name)
    }

    func stageSignaturePNG(data: Data, name: String) async throws -> MobileSignatureStagedImport {
        try await signatureStore.stagePNG(data: data, name: name)
    }

    func commitStagedSignature(_ staged: MobileSignatureStagedImport) async throws -> MobileSignatureLibraryEntry {
        try await signatureStore.commitStagedImport(staged)
    }

    func discardStagedSignature(_ staged: MobileSignatureStagedImport) async {
        await signatureStore.discardStagedImport(staged)
    }

    func saveTextSignature(name: String, text: String, font: MobileSignatureFont,
                           weight: MobileSignatureWeight, color: MobileSignatureColor)
        async throws -> MobileSignatureLibraryEntry {
        try await signatureStore.saveTextSignature(name: name, text: text, font: font,
                                                   weight: weight, color: color)
    }

    func renameSignature(id: UUID, to name: String) async throws -> MobileSignatureLibraryEntry {
        try await signatureStore.rename(id: id, to: name)
    }

    func removeSignatureFromLibrary(id: UUID) async throws {
        try await signatureStore.removeFromLibrary(id: id)
    }

    func signatureLibraryPreview(for asset: MobileFrameSignatureAsset,
                                 background: MobileSignaturePreviewBackground = .checkerboard,
                                 tint: MobileSignatureTint = .original) async -> CGImage? {
        do {
            return try await signatureStore.previewImage(for: asset, background: background, tint: tint)
        } catch {
            self.error = "签名预览失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// Decoded signature for preview composition. Cached per digest; the
    /// renderer receives an immutable decoded image per render.
    func decodedSignatureImage(for placement: SignaturePlacement,
                               maximumPixelSize: Int = 1024) async -> CGImage? {
        guard placement.kind == .png, let asset = placement.png else { return nil }
        if let cached = frameSignatureImageCache[asset.sha256] { return cached }
        do {
            let decoded = try await signatureStore.decodedImage(for: asset,
                                                                maximumPixelSize: maximumPixelSize)
            if frameSignatureImageCache.count >= 8 { frameSignatureImageCache.removeAll() }
            frameSignatureImageCache[asset.sha256] = decoded.image
            return decoded.image
        } catch {
            frameSignatureUnavailable = true
            return nil
        }
    }

    /// Clears the unavailable marker after the user reselects or removes a
    /// signature, so the editor does not keep showing a stale error.
    func clearFrameSignatureUnavailable() {
        frameSignatureUnavailable = false
    }
}