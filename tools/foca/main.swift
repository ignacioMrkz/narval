import AppKit
import Metal
// foca icono <salida.png>  |  foca <carpeta> <ancho> <alto> <fotogramas>: escribe <accion>_<n>.png
let a = CommandLine.arguments, icon = a[1] == "icono"
let W = icon ? 1024 : Int(a[2])!, H = icon ? 1024 : Int(a[3])!, N = icon ? 1 : Int(a[4])!
let dev = MTLCreateSystemDefaultDevice()!, q = dev.makeCommandQueue()!
let src = try String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().path + "/foca.metal", encoding: .utf8)
let pipe = try dev.makeComputePipelineState(function: dev.makeLibrary(source: src, options: nil).makeFunction(name: "foca")!)
struct U { var t: Float; var action: Int32; var size: SIMD2<Float> }
for (k, name) in icon ? [(2, "")] : [(0, "escucha"), (1, "pesca")] { for i in 0..<N {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: W, height: H, mipmapped: false)
    d.usage = [.shaderWrite]; d.storageMode = .shared
    let t = dev.makeTexture(descriptor: d)!, cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
    var u = U(t: icon ? 0.07 : Float(i) / Float(N), action: Int32(k), size: SIMD2(Float(W), Float(H)))
    e.setComputePipelineState(pipe); e.setTexture(t, index: 0); e.setBytes(&u, length: MemoryLayout<U>.stride, index: 0)
    e.dispatchThreads(MTLSize(width: W, height: H, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    if let err = cb.error { print(err); exit(1) }
    var px = [UInt8](repeating: 0, count: W * H * 4)
    t.getBytes(&px, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
    let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if icon {
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(srgbRed: 0.05, green: 0.2, blue: 0.3, alpha: 0.35))
        c.draw(ctx.makeImage()!, in: CGRect(x: 0, y: 0, width: W, height: H))
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2])); exit(0)
    }
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(a[1])/\(name)_\(i).png"))
} }
