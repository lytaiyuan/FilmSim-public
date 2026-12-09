// Foundation-only gate; no access to UserDefaults.standard:
// xcrun swiftc -D EXPORT_PREFERENCES_REGRESSION -parse-as-library \
//   -module-cache-path /tmp/filmsim-preferences-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Model/MobileExportPreferences.swift' \
//   'FilmSimTests/ExportPreferencesRegression.swift' \
//   -o /tmp/filmsim-preferences-check
// CFFIXED_USER_HOME=/tmp/filmsim-preferences-home /tmp/filmsim-preferences-check
import Foundation
#if !EXPORT_PREFERENCES_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct ExportPreferenceFailure: Error, CustomStringConvertible {
    let description: String
}

private enum ExportPreferenceCases {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ExportPreferenceFailure(description: message) }
    }

    static func run() throws {
        let suiteName = "FilmSimExportPreferencesTests.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suiteName) else {
            throw ExportPreferenceFailure(description: "Cannot make isolated preferences suite")
        }
        defer { store.removePersistentDomain(forName: suiteName) }
        let preferences = MobileExportPreferences(store: store)
        try require(preferences.jpegQuality == 0.92, "Missing quality did not use the product default")
        try require(preferences.limitsFullResolutionDuration,
                    "Missing export-duration limit did not default on")
        preferences.setLimitsFullResolutionDuration(false)
        try require(!preferences.limitsFullResolutionDuration,
                    "Disabled export-duration limit did not persist")
        store.set("not a boolean", forKey: MobileExportPreferences.limitFullResolutionDurationKey)
        try require(preferences.limitsFullResolutionDuration,
                    "Malformed export-duration limit did not default on")
        preferences.setLimitsFullResolutionDuration(false)
        let invalid: [Any] = [0.09, 1.01, Double.nan, Double.infinity, -Double.infinity, "0.8", true, Data(), ["quality": 0.8]]
        for value in invalid {
            store.set(value, forKey: MobileExportPreferences.jpegQualityKey)
            try require(preferences.jpegQuality == 0.92, "Malformed or out-of-range persisted quality was accepted")
        }
        for value in [0.1, 0.76, 1.0] {
            try require(preferences.confirmExport(format: .jpeg, quality: value), "Valid confirmed JPEG quality was rejected")
            try require(preferences.jpegQuality == value, "Confirmed JPEG quality was not restored")
        }
        try require(preferences.confirmExport(format: .jpeg, quality: 0.83), "Draft setup quality was rejected")
        var draft = MobileExportQualityDraft(preferences: preferences)
        try require(draft.quality(for: .jpeg) == 0.83, "Reopened sheet lost confirmed JPEG quality")
        draft.setQuality(0.67, for: .jpeg)
        draft.setQuality(0.24, for: .heif)
        try require(draft.quality(for: .jpeg) == 0.67 && draft.quality(for: .heif) == 0.24,
                    "Switching format mixed JPEG and HEIF drafts")
        draft.setQuality(0.12, for: .png)
        draft.setQuality(0.13, for: .tiff)
        try require(draft.quality(for: .jpeg) == 0.67, "Visiting a lossless format changed JPEG draft")
        try require(preferences.jpegQuality == 0.83, "Unconfirmed slider changes persisted")
        let cancelledSheet = MobileExportQualityDraft(preferences: preferences)
        try require(cancelledSheet.quality(for: .jpeg) == 0.83, "Cancelling a sheet changed next sheet's JPEG quality")
        for format in [MobileExportFormat.heif, .png, .tiff] {
            try require(!preferences.confirmExport(format: format, quality: 0.24), "Another format persisted JPEG quality")
        }
        try require(preferences.jpegQuality == 0.83, "Non-JPEG export polluted JPEG preference")
        for value in [-0.1, 0.09, 1.01, Double.nan, Double.infinity] {
            try require(!preferences.confirmExport(format: .jpeg, quality: value), "Invalid confirmed quality was persisted")
            draft.setQuality(value, for: .jpeg)
        }
        try require(preferences.jpegQuality == 0.83 && draft.quality(for: .jpeg) == 0.67,
                    "Invalid slider/confirm input changed a valid quality")
        try require(preferences.confirmExport(format: .jpeg, quality: draft.quality(for: .jpeg)), "Confirmed draft was rejected")
        guard let reopenedStore = UserDefaults(suiteName: suiteName) else {
            throw ExportPreferenceFailure(description: "Cannot reopen isolated preferences suite")
        }
        let reopened = MobileExportPreferences(store: reopenedStore)
        try require(reopened.jpegQuality == 0.67, "New preferences instance did not restore last confirmed JPEG quality")
        try require(!reopened.limitsFullResolutionDuration,
                    "New preferences instance did not restore the disabled export-duration limit")
        reopened.setLimitsFullResolutionDuration(true)
        try require(reopened.limitsFullResolutionDuration,
                    "Re-enabled export-duration limit did not persist")
        try require(MobileExportQualityDraft(preferences: reopened).quality(for: .heif) == 0.92,
                    "JPEG persistence changed the independent HEIF default")
    }
}

#if EXPORT_PREFERENCES_REGRESSION
@main enum ExportPreferencesRegression {
    static func main() {
        do {
            try ExportPreferenceCases.run()
            print("Export preferences PASS: isolated store, validation, format drafts, confirmed-only JPEG persistence and restore")
        } catch {
            print("Export preferences FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class ExportPreferencesRegression: XCTestCase {
    func testConfirmedJPEGQualityAndFormatIsolation() throws { try ExportPreferenceCases.run() }
}
#endif
