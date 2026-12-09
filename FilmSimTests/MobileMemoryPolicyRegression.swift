// Standalone admission-policy regression for high-resolution RAW. From the
// repository root:
//
// xcrun swiftc -swift-version 5 -D MOBILE_MEMORY_POLICY_REGRESSION \
//   -parse-as-library -target arm64-apple-macos15.0 -warnings-as-errors \
//   -strict-concurrency=complete -module-cache-path /tmp/SpektraPolicyCache \
//   'FilmSim/Model/MobileEdit.swift' \
//   'FilmSim/Rendering/MobileMemoryPolicy.swift' \
//   'FilmSimTests/MobileMemoryPolicyRegression.swift' -o /tmp/filmsim-memory-policy
// /tmp/filmsim-memory-policy
//
// Tools/check-memory-policy.py builds the production policy, then proves the
// same regression fails when the previous whole-frame RAW estimate is restored.
// The measured iPhone 12 decoder peaks are 176 MB at 1536 px and 208 MB at full
// resolution for a 6048x8064 ProRAW; the plan must admit the reduced decode on
// a 4 GB device while keeping the unreduced export on the smaller-size path.
#if MOBILE_MEMORY_POLICY_REGRESSION
import Foundation

private enum RegressionFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let text): text } }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw RegressionFailure.failed(message) }
}

@main
enum MobileMemoryPolicyRegression {
    static func main() {
        do {
            try budgets()
            print("PASS memory policy: scaled and file-backed RAW budgets admitted, 102MP full gated at 4GB")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    private static func budgets() throws {
        // 4 GB iPhone 12 process budget while the app is running.
        let available = UInt64(2_036_000_000)

        // Scaled RAW paths (preview, caches, 4096 export): 12 B per source
        // pixel + delivered raster + 96 MiB, never above the old whole-frame
        // figure. Third-party RAW measured 7-13 B/px on iPhone 12.
        let preview48 = MobileMemoryPolicy.plan(width: 1152, height: 1536, raw: true, edge: false,
            format: .tiff, available: available, originalWidth: 6048, originalHeight: 8064,
            reducedDecode: true)
        try expect(preview48.isAdmitted, "48MP 1536 px preview was refused on a 4GB device budget")
        try expect(preview48.requiredBytes <= 1_050_000_000, "48MP scaled decode kept the whole-frame estimate")
        let thumbnail48 = MobileMemoryPolicy.plan(width: 1152, height: 1536, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 6048, originalHeight: 8064,
            reducedDecode: true)
        try expect(thumbnail48.isAdmitted, "48MP cache package was refused on a 4GB device budget")
        try expect(thumbnail48.requiredBytes == preview48.requiredBytes,
            "cache package and preview no longer share the same admission once encoded")
        let reducedExport48 = MobileMemoryPolicy.plan(width: 4096, height: 3072, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 6048, originalHeight: 8064,
            reducedDecode: true)
        try expect(reducedExport48.isAdmitted, "48MP 4096 px export was refused on a 4GB device budget")

        // Full-resolution file-backed exports use the decoder working set plus
        // the delivered raster; the old whole-frame estimate stays the ceiling.
        let full48 = MobileMemoryPolicy.plan(width: 6048, height: 8064, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 6048, originalHeight: 8064,
            fileBackedExport: true)
        try expect(full48.isAdmitted, "48MP full-resolution export was refused on a 4GB device budget")
        try expect(full48.requiredBytes <= 1_450_000_000, "48MP full export lost the file-backed budget")
        let full48Unreduced = MobileMemoryPolicy.plan(width: 6048, height: 8064, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 6048, originalHeight: 8064)
        try expect(!full48Unreduced.isAdmitted, "unreduced 48MP export lost its whole-frame budget")
        try expect(preview48.requiredBytes < full48.requiredBytes,
            "scaled decode did not stay below the full-resolution budget")

        // 60 MP full export fits the 4 GB device; 102 MP needs the larger
        // 3.28 GiB budget seen on iPhone 18 Pro Max.
        let full60 = MobileMemoryPolicy.plan(width: 9504, height: 6336, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 9504, originalHeight: 6336,
            fileBackedExport: true)
        try expect(full60.isAdmitted, "60MP full-resolution export was refused on a 4GB device budget")
        try expect(full60.requiredBytes <= 1_750_000_000, "60MP full export exceeded its budget")
        let full102 = MobileMemoryPolicy.plan(width: 11648, height: 8736, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 11648, originalHeight: 8736,
            fileBackedExport: true)
        try expect(!full102.isAdmitted, "102MP full export was admitted on a 4GB device budget")
        let full102Wide = MobileMemoryPolicy.plan(width: 11648, height: 8736, raw: true, edge: false,
            format: .jpeg, available: UInt64(3.28*1_073_741_824), originalWidth: 11648, originalHeight: 8736,
            fileBackedExport: true)
        try expect(full102Wide.isAdmitted, "102MP full export was refused on a 3.28 GiB budget")
        let preview102 = MobileMemoryPolicy.plan(width: 1536, height: 1153, raw: true, edge: false,
            format: .tiff, available: available, originalWidth: 11648, originalHeight: 8736,
            reducedDecode: true)
        try expect(preview102.isAdmitted, "102MP 1536 px preview was refused on a 4GB device budget")
        try expect(preview102.requiredBytes <= 1_650_000_000, "102MP scaled decode exceeded its budget")
        let export4096_102 = MobileMemoryPolicy.plan(width: 4096, height: 3072, raw: true, edge: false,
            format: .jpeg, available: available, originalWidth: 11648, originalHeight: 8736,
            reducedDecode: true)
        try expect(export4096_102.isAdmitted, "102MP 4096 px export was refused on a 4GB device budget")

        // A 12 MP ProRAW preview is cheaper still and must stay admitted.
        let preview12 = MobileMemoryPolicy.plan(width: 1536, height: 1152, raw: true, edge: false,
            format: .tiff, available: available, originalWidth: 4032, originalHeight: 3024,
            reducedDecode: true)
        try expect(preview12.isAdmitted, "12MP 1536 px preview was refused")
        try expect(preview12.requiredBytes <= 600_000_000, "12MP scaled decode kept the whole-frame estimate")

        // Unreduced 12 MP and the existing 48 MP edge export keep their old
        // budgets: this change may only lower a reduced or file-backed decode.
        let full12 = MobileMemoryPolicy.plan(width: 4032, height: 3024, raw: true, edge: false,
            format: .tiff, available: .max)
        try expect(full12.requiredBytes == UInt64(4032*3024)*48 + 256*1024*1024,
            "unreduced RAW decode budget changed")
        let edgeDNG = MobileMemoryPolicy.plan(width: 8064, height: 6048, raw: true, edge: true,
            format: .jpeg, available: UInt64(3.2*1_073_741_824))
        try expect(edgeDNG.isAdmitted, "48MP disk-backed edge export still uses the old 11GB estimate")

        // Invalid/overflow inputs still fail closed, and the full-resolution
        // refusal keeps its 4096 suggestion.
        let zero = MobileMemoryPolicy.plan(width: 0, height: 3000, raw: false, edge: false,
            format: .tiff, available: 1 << 30)
        try expect(!zero.isAdmitted, "zero-width plan was admitted")
        let overflow = MobileMemoryPolicy.plan(width: Int.max, height: Int.max, raw: true, edge: true,
            format: .jpeg, available: .max)
        try expect(!overflow.isAdmitted, "overflow plan was admitted")
        do {
            try MobileMemoryPolicy.require(full48Unreduced)
            throw RegressionFailure.failed("insufficient-memory gate did not throw")
        } catch is MobileFailure {}
        do {
            try MobileMemoryPolicy.require(full102, fullResolution: true)
            throw RegressionFailure.failed("102MP full-resolution gate did not throw")
        } catch is MobileFailure {}
    }
}
#endif
