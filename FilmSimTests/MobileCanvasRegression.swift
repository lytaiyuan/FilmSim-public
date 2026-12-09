// Small real-Metal display gate; no engine or photo fixtures are needed.
// Test-only runtime compilation reads the actual production shader path supplied
// on the command line. It never generates or replaces a product metallib.
// From the repository root:
// xcrun swiftc -D MOBILE_CANVAS_REGRESSION -parse-as-library \
//   -strict-concurrency=complete -warnings-as-errors \
//   -module-cache-path /tmp/filmsim-canvas-regression-module-cache \
//   'FilmSim/Model/MobilePreviewViewport.swift' \
//   'FilmSimTests/MobileCanvasRegression.swift' \
//   -o /tmp/filmsim-mobile-canvas-check
// /tmp/filmsim-mobile-canvas-check 'FilmSim/Rendering/MobileCanvas.metal'
// Red control: append --broken-triangle; this must exit 1 because an oversized
// triangle samples beyond the fitted image and incorrectly fills letterboxes.
#if MOBILE_CANVAS_REGRESSION
import Foundation
import Metal
import simd

@main enum CanvasQuadCheck {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { fatalError("Metal unavailable") }
        guard CommandLine.arguments.count > 1 else {
            print("Usage: mobile-canvas-check /path/to/MobileCanvas.metal [--broken-triangle]")
            exit(2)
        }
        let sourcePath = CommandLine.arguments[1]
        var source = try String(contentsOfFile: sourcePath, encoding: .utf8)
        if CommandLine.arguments.contains("--broken-triangle") {
            source = source.replacingOccurrences(of: "float2 p = float2((id & 1u) == 0u ? -1.0f : 1.0f,\n                      (id & 2u) == 0u ? -1.0f : 1.0f);", with: "float2 p = id == 0 ? float2(-1,-1) : (id == 1 ? float2(3,-1) : float2(-1,3));")
        }
        let library = try device.makeLibrary(source: source, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "mobileCanvasVertex")
        desc.fragmentFunction = library.makeFunction(name: "mobileCanvasFragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: desc)
        let iw = 64, ih = 48, ow = 128, oh = 192
        let inDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: iw, height: ih, mipmapped: false)
        inDesc.storageMode = .shared; inDesc.usage = .shaderRead
        let input = device.makeTexture(descriptor: inDesc)!
        var pixels = [UInt8](repeating: 0, count: iw*ih*4)
        for y in 0..<ih { for x in 0..<iw {
            let i=(y*iw+x)*4
            pixels[i]=UInt8((x*3+y)%256); pixels[i+1]=UInt8((x+y*4)%256)
            pixels[i+2]=UInt8(((x^y)*2)%256); pixels[i+3]=255
        } }
        pixels.withUnsafeBytes { input.replace(region: MTLRegionMake2D(0,0,iw,ih), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: iw*4) }
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: ow, height: oh, mipmapped: false)
        outDesc.storageMode = .shared; outDesc.usage = .renderTarget
        let output = device.makeTexture(descriptor: outDesc)!
        let imageSize=CGSize(width:iw,height:ih), viewportSize=CGSize(width:ow,height:oh)
        let fit=MobilePreviewViewport.fittedSize(imageSize:imageSize,viewportSize:viewportSize)
        func sample(_ u:Double,_ v:Double,_ channel:Int)->Double {
            let sx=u*Double(iw)-0.5,sy=v*Double(ih)-0.5
            let ix=Int(floor(sx)),iy=Int(floor(sy)),fx=sx-Double(ix),fy=sy-Double(iy)
            func p(_ x:Int,_ y:Int)->Double { Double(pixels[(min(ih-1,max(0,y))*iw+min(iw-1,max(0,x)))*4+channel]) }
            return (p(ix,iy)*(1-fx)+p(ix+1,iy)*fx)*(1-fy)+(p(ix,iy+1)*(1-fx)+p(ix+1,iy+1)*fx)*fy
        }
        var checked = 0, worst = 0, mismatches = 0
        for (scale,dx,dy) in [(1.0,0.0,0.0),(2.5,25.0,-15.0),(8.0,10000.0,-10000.0),(1.1,-17.0,25.0)] {
            var viewport=MobilePreviewViewport()
            viewport.setScale(scale,anchor:CGPoint(x:44,y:93),imageSize:imageSize,viewportSize:viewportSize)
            viewport.pan(by:CGPoint(x:dx,y:dy),imageSize:imageSize,viewportSize:viewportSize)
            let width=Double(fit.width*viewport.scale),height=Double(fit.height*viewport.scale)
            let x0=(Double(ow)-width)/2+Double(viewport.offset.x),y0=(Double(oh)-height)/2+Double(viewport.offset.y)
            var transform=SIMD4<Float>(Float(width/Double(ow)),Float(height/Double(oh)),Float(2*viewport.offset.x/CGFloat(ow)),Float(-2*viewport.offset.y/CGFloat(oh)))
            let pass=MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture=output; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor=MTLClearColorMake(0.035,0.037,0.038,1)
            let command=queue.makeCommandBuffer()!,encoder=command.makeRenderCommandEncoder(descriptor:pass)!
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&transform,length:MemoryLayout<SIMD4<Float>>.stride,index:0)
            encoder.setFragmentTexture(input,index:0)
            encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:CommandLine.arguments.contains("--broken-triangle") ? 3 : 4)
            encoder.endEncoding(); command.commit();command.waitUntilCompleted()
            guard command.status == .completed else { fatalError("GPU error \(String(describing:command.error))") }
            var bytes=[UInt8](repeating:0,count:ow*oh*4)
            bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:ow*4,from:MTLRegionMake2D(0,0,ow,oh),mipmapLevel:0) }
            for y in 0..<oh { for x in 0..<ow {
                let u=(Double(x)+0.5-x0)/width,v=(Double(y)+0.5-y0)/height
                // Ignore a pixel lying exactly on a triangle edge's raster rule.
                if min(abs(u),abs(u-1),abs(v),abs(v-1)) < 0.00001 { continue }
                let inside=u>0 && u<1 && v>0 && v<1
                let expected = inside ? [sample(u,v,2),sample(u,v,1),sample(u,v,0),255.0] : [0.038*255,0.037*255,0.035*255,255]
                for c in 0..<4 {
                    let error=abs(Int(bytes[(y*ow+x)*4+c])-Int(expected[c].rounded()))
                    worst=max(worst,error);if error>2 { mismatches += 1 }
                    checked += 1
                }
            } }
        }
        print("Canvas quad GPU: \(checked) channel samples, worst byte error \(worst), mismatches>2 \(mismatches)")
        if mismatches != 0 { exit(1) }
    }
}

#endif
