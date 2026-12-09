// Real RAW import/decode regression, using production source files.
// Build the iOS simulator App first, then from the repository root:
// python3 'Tools/check-raw-import.py' --device <booted-UDID> \
//   --derived-data /tmp/FilmSimBuildFix /path/to/sample.ARW /path/to/sample.NEF
// The runner accepts user-supplied fixtures; no photographs are bundled here.
// It keeps source files unchanged, checks native RAW dimensions rather than an
// embedded JPEG's metadata, renders real float32 RGB, and removes imported copies.
// It refuses to write to a regular macOS Documents directory.
#if RAW_IMPORT_REGRESSION
import Foundation
import CoreImage
import ImageIO
import Metal
import Darwin
import CryptoKit
import UniformTypeIdentifiers

/// Supplies original bytes through the same streaming interface as PhotoKit;
/// production selection, temporary-file validation and naming all still run.
private struct RawRegressionResourceClient: MobilePhotoAssetResourceClient {
 let source: URL
 func resources(for identifier: String) throws -> [MobilePhotoAssetResourceDescriptor] {
  [.init(index:0,role:.photo,uniformTypeIdentifier:UTType(filenameExtension:source.pathExtension)?.identifier ?? UTType.rawImage.identifier,
         originalFilename:source.lastPathComponent)]
 }
 func requestData(for identifier: String, resource: MobilePhotoAssetResourceDescriptor,
                  progress: @escaping @Sendable (Double) -> Void,
                  receive: @escaping @Sendable (Data) -> Void,
                  completion: @escaping @Sendable (Error?) -> Void) throws -> Int32 {
  let file = try FileHandle(forReadingFrom:source); defer { try? file.close() }
  while let data = try file.read(upToCount:64*1024),!data.isEmpty { receive(data) }
  progress(1); completion(nil); return 1
 }
 func cancelRequest(_ identifier: Int32) { }
}

@main enum RawImportRegression {
 static func main() async throws {
  let documents=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
  print("DOCUMENTS",documents.path)
  guard documents.path.contains("CoreSimulator") || documents.path.hasPrefix("/tmp/") || documents.path.hasPrefix("/private/tmp/") else { print("Refusing to write outside simulator/temp documents"); exit(2) }
  guard let device=MTLCreateSystemDefaultDevice() else { print("NO_METAL"); exit(3) }
  let decoder=try MobileImageDecoder(device:device)
  let transferRoot=FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-raw-stream-"+UUID().uuidString)
  try FileManager.default.createDirectory(at:transferRoot,withIntermediateDirectories:true)
  defer { try? FileManager.default.removeItem(at:transferRoot) }
  var failures=0
  for arg in CommandLine.arguments.dropFirst() {
   do {
    let source=URL(fileURLWithPath:arg)
    let transferred=try await MobilePhotoAssetImporter(client:RawRegressionResourceClient(source:source),temporaryDirectory:transferRoot)
      .importAsset(identifier:source.lastPathComponent)
    defer { MobilePhotoAssetImporter.discardTemporaryFile(transferred) }
    guard transferred.pathExtension.lowercased()==source.pathExtension.lowercased() else { throw MobileFailure.message("RAW extension changed during streaming import") }
    let originalHash=try hash(source)
    guard try hash(transferred)==originalHash else { throw MobileFailure.message("RAW streamed bytes changed") }
    let photo=try MobileLibrary.importFile(transferred)
    defer { try? FileManager.default.removeItem(at:photo.sourceURL); try? FileManager.default.removeItem(at:photo.thumbnailURL) }
    guard photo.isRAW else { throw MobileFailure.message("RAW classification missing") }
    guard let raw=CIRAWFilter(imageURL:source) else { throw MobileFailure.message("No RAW decoder") }
    let swap=raw.orientation.rawValue>=5 && raw.orientation.rawValue<=8
    let nativeW=Int(swap ? raw.nativeSize.height : raw.nativeSize.width)
    let nativeH=Int(swap ? raw.nativeSize.width : raw.nativeSize.height)
    guard photo.width==nativeW,photo.height==nativeH else { throw MobileFailure.message("stored dimensions \(photo.width)x\(photo.height) != RAW \(nativeW)x\(nativeH)") }
    let originalSize=try source.resourceValues(forKeys:[.fileSizeKey]).fileSize
    let copiedSize=try photo.sourceURL.resourceValues(forKeys:[.fileSizeKey]).fileSize
    guard originalSize==copiedSize else { throw MobileFailure.message("RAW copy truncated") }
    guard try hash(photo.sourceURL)==originalHash else { throw MobileFailure.message("RAW library copy changed bytes") }
    let image=try decoder.image(photo,edit:photo.edit,limit:1536)
    let result=try decoder.raster(image,linear:true,token:MobileCancellation())
    let count=result.width*result.height*4
    let pixels=result.raster.pointer.assumingMemoryBound(to:Float.self)
    var finite=0,nonzero=0
    for i in stride(from:0,to:count,by:4) {
     for c in 0..<3 { let value=pixels[i+c]; if value.isFinite { finite += 1 }; if value.isFinite && abs(value)>0.000001 { nonzero += 1 } }
    }
    guard finite==result.width*result.height*3,nonzero>0 else { throw MobileFailure.message("decoded raster has invalid or empty RGB pixels") }
    print("RAW_PASS",source.lastPathComponent,"source",photo.width,photo.height,"bytes",copiedSize ?? -1,"sha256",originalHash,"preview",result.width,result.height,"finiteRGB",finite,"nonzeroRGB",nonzero)
   } catch { failures += 1; print("RAW_FAIL",URL(fileURLWithPath:arg).lastPathComponent,error.localizedDescription) }
  }
  if failures>0 { exit(1) }
 }
 private static func hash(_ url: URL) throws -> String {
  let file=try FileHandle(forReadingFrom:url); defer { try? file.close() }
  var value=SHA256()
  while let data=try file.read(upToCount:1024*1024),!data.isEmpty { value.update(data:data) }
  return value.finalize().map { String(format:"%02x",$0) }.joined()
 }
}

#endif
