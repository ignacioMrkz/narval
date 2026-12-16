import AppKit
import Metal
// foca icono <salida.png> [oscuro]  |  foca cuerpo <salida.png> <ancho> <alto>  |  foca <carpeta> <ancho> <alto> <fotogramas>: escribe <accion>_<n>.png
let a = CommandLine.arguments, icon = a[1] == "icono", body = a[1] == "cuerpo"
let W = icon ? 1024 : Int(a[body ? 3 : 2])!, H = icon ? 1024 : Int(a[body ? 4 : 3])!, N = icon || body ? 1 : Int(a[4])!
let dev = MTLCreateSystemDefaultDevice()!, q = dev.makeCommandQueue()!
let src = try String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().path + "/foca.metal", encoding: .utf8)
let pipe = try dev.makeComputePipelineState(function: dev.makeLibrary(source: src, options: nil).makeFunction(name: "foca")!)
struct U { var t: Float; var action: Int32; var size: SIMD2<Float> }
for (k, name) in icon ? [(3, "")] : body ? [(2, "")] : [(0, "escucha"), (1, "pesca")] { for i in 0..<N {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: W, height: H, mipmapped: false)
    d.usage = [.shaderWrite]; d.storageMode = .shared
    let t = dev.makeTexture(descriptor: d)!, cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
    var u = U(t: icon || body ? 0.07 : Float(i) / Float(N), action: Int32(k), size: SIMD2(Float(W), Float(H)))
    e.setComputePipelineState(pipe); e.setTexture(t, index: 0); e.setBytes(&u, length: MemoryLayout<U>.stride, index: 0)
    e.dispatchThreads(MTLSize(width: W, height: H, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    if let err = cb.error { print(err); exit(1) }
    var px = [UInt8](repeating: 0, count: W * H * 4)
    t.getBytes(&px, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
    let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if icon {
        let dark = a.count > 3 && a[3] == "oscuro", space = CGColorSpace(name: CGColorSpace.sRGB)!
        func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha) }
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let back = CGGradient(colorsSpace: space, colors: (dark ? [rgb(0x0F6E86), rgb(0x0B2A45), rgb(0x081527)] : [rgb(0xFFFFFF), rgb(0xE9F8FA), rgb(0xC4ECEF)]) as CFArray, locations: [0, 0.6, 1])!
        c.drawRadialGradient(back, startCenter: CGPoint(x: 560, y: 640), startRadius: 0, endCenter: CGPoint(x: 560, y: 640), endRadius: 860, options: .drawsAfterEndLocation)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -10), blur: 44, color: rgb(0x04121F, dark ? 0.55 : 0.30))
        c.draw(ctx.makeImage()!, in: CGRect(x: 0, y: 0, width: W, height: H))
        c.restoreGState()
        // El rayo sale del anillo y se va por la esquina: ancho al salir, en punta al final.
        let path: [(CGFloat, CGFloat, CGFloat)] = [(672, 752, 34), (742, 664, 46), (792, 806, 44), (880, 706, 38), (922, 838, 30), (1050, 770, 10)]
        func bolt(_ k: CGFloat) -> CGPath {
            let v = path.map { CGPoint(x: $0.0, y: $0.1) }
            func normal(_ p: CGPoint, _ q: CGPoint) -> CGPoint { let l = hypot(q.x - p.x, q.y - p.y); return CGPoint(x: -(q.y - p.y) / l, y: (q.x - p.x) / l) }
            var one: [CGPoint] = [], two: [CGPoint] = []
            for i in v.indices {  // esquinas en pico
                let m = i > 0 ? normal(v[i - 1], v[i]) : normal(v[0], v[1]), n = i + 1 < v.count ? normal(v[i], v[i + 1]) : m
                let d = 1 + m.x * n.x + m.y * n.y, r = path[i].2 * k / 2
                let o = CGPoint(x: (m.x + n.x) / d * r, y: (m.y + n.y) / d * r)
                one.append(CGPoint(x: v[i].x + o.x, y: v[i].y + o.y)); two.append(CGPoint(x: v[i].x - o.x, y: v[i].y - o.y))
            }
            let b = CGMutablePath(); b.addLines(between: one + two.reversed()); b.closeSubpath(); return b
        }
        func paint(_ k: CGFloat, _ color: CGColor, glow: CGFloat = 0) {
            c.saveGState()
            if glow > 0 { c.setShadow(offset: .zero, blur: glow, color: rgb(0x22E6E0, 0.95)) }
            c.setFillColor(color); c.addPath(bolt(k)); c.fillPath(using: .winding); c.restoreGState()
        }
        paint(1.25, rgb(dark ? 0x19D3CF : 0x10B5B8), glow: 90); paint(1.25, rgb(dark ? 0x19D3CF : 0x10B5B8), glow: 30); paint(0.45, rgb(0xFFFFFF))
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2])); exit(0)
    }
    if body {
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setShadow(offset: CGSize(width: 0, height: -7), blur: 20, color: CGColor(srgbRed: 0.05, green: 0.2, blue: 0.3, alpha: 0.35))
        c.draw(ctx.makeImage()!, in: CGRect(x: 0, y: 0, width: W, height: H))
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2])); exit(0)
    }
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(a[1])/\(name)_\(i).png"))
} }
