#if WINDOW_OUTPUT_REGRESSION
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Metal

private struct FramingFailure: Error { let message: String }
enum SourceFramingCases {
    static func run(device: MTLDevice) throws {
        try MobileLibrary.prepare()
        let decoder = try MobileImageDecoder(device: device)
        let w = 300, h = 200
        var pixels = [UInt8](repeating:255,count:w*h*4)
        for y in 0..<h { for x in 0..<w { for c in 0..<3 {
            pixels[(y*w+x)*4+c] = UInt8((x*3+y*5+c*37)%251)
        } } }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func cgImage(_ data: [UInt8], _ width: Int, _ height: Int) -> CGImage {
            CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                provider:CGDataProvider(data:Data(data) as CFData)!,decode:nil,shouldInterpolate:false,intent:.relativeColorimetric)!
        }
        let id = UUID(), relative = "Originals/geometry-\(UUID().uuidString).png"
        let photo = MobilePhoto(id:id,filename:"geometry.png",relativeSource:relative,width:w,height:h,isRAW:false)
        defer { try? FileManager.default.removeItem(at:photo.sourceURL) }
        let destination = CGImageDestinationCreateWithURL(photo.sourceURL as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(destination,cgImage(pixels,w,h),nil)
        guard CGImageDestinationFinalize(destination) else { throw FramingFailure(message:"Cannot write isolated source fixture") }
        func render(_ image: CIImage) -> [UInt8] {
            let width = Int(image.extent.width), height = Int(image.extent.height)
            var data = [UInt8](repeating:0,count:width*height*4)
            data.withUnsafeMutableBytes { output in
                decoder.context.render(image,toBitmap:output.baseAddress!,rowBytes:width*4,bounds:image.extent,format:.RGBA8,colorSpace:space)
            }
            return data
        }
        for turns in 0..<4 { for flags in 0..<4 {
            var edit = MobileEdit(); edit.edgeEnabled = true
            edit.edgeCropX = 0.2; edit.edgeCropY = 0.1; edit.edgeCropWidth = 0.6; edit.edgeCropHeight = 0.6
            edit.edgeQuarterTurns = turns; edit.edgeFlipHorizontal = flags&1 != 0; edit.edgeFlipVertical = flags&2 != 0
            let plan = MobileGeometry.plan(width:w,height:h,edit:edit.gateFramingEdit,longEdge:nil)
            let actual = try decoder.image(photo,edit:edit,limit:nil)
            guard Int(actual.extent.width) == plan.width && Int(actual.extent.height) == plan.height else {
                throw FramingFailure(message:"Source geometry/gate orientation dimensions disagree")
            }
            var reference = [UInt8](repeating:255,count:plan.width*plan.height*4)
            for y in 0..<plan.height { for x in 0..<plan.width {
                let p = plan.sourcePoint(x:Double(x),y:Double(y))
                let sx = min(w-1,max(0,Int(p.x.rounded()))), sy = min(h-1,max(0,Int(p.y.rounded())))
                for c in 0..<4 { reference[(y*plan.width+x)*4+c] = pixels[(sy*w+sx)*4+c] }
            } }
            let a = render(actual), b = render(CIImage(cgImage:cgImage(reference,plan.width,plan.height)))
            guard zip(a,b).allSatisfy({ abs(Int($0.0)-Int($0.1)) <= 1 }) else {
                throw FramingFailure(message:"CI source framing selected wrong pixels/Y axis/flip")
            }
        } }
        for orientation in ["landscape","portrait"] {
            var edit = MobileEdit(); edit.edgeEnabled = true; edit.edgeQuarterTurns = 1; edit.edgeGateOrientation = orientation
            let image = try decoder.image(photo,edit:edit,limit:nil)
            let ratio = image.extent.width/image.extent.height
            let expected = orientation == "landscape" ? 1.5 : 1/1.5
            guard abs(ratio-expected) < 0.01 else { throw FramingFailure(message:"Explicit gate orientation ignored") }
        }
        print("Source framing PASS: 16 off-center crop/quarter/flip CI pixel references and explicit gate orientations")
    }
}
#endif
