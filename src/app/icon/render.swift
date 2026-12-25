import AppKit
import Metal
// render SHADER SCENE SIZE PASSES OUT.png [camx camy]
struct P { var scene: UInt32, size: UInt32, spp: UInt32, pass: UInt32; var k: SIMD4<Float> }
let a = CommandLine.arguments, scene = UInt32(a[2])!, size = Int(a[3])!, passes = Int(a[4])!
let dev = MTLCreateSystemDefaultDevice()!, q = dev.makeCommandQueue()!
let lib = try! dev.makeLibrary(source: String(contentsOfFile: a[1], encoding: .utf8), options: nil)
let pso = try! dev.makeComputePipelineState(function: lib.makeFunction(name: "render")!)
let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size, height: size, mipmapped: false); td.usage = [.shaderRead, .shaderWrite]; td.storageMode = .shared
let tex = dev.makeTexture(descriptor: td)!
for i in 0..<passes { autoreleasepool {
  var p = P(scene: scene, size: UInt32(size), spp: 4, pass: UInt32(i), k: SIMD4(a.count > 6 ? Float(a[6])! : 0, a.count > 7 ? Float(a[7])! : 0, 0, 0))
  let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(pso); e.setTexture(tex, index: 0); e.setBytes(&p, length: MemoryLayout<P>.stride, index: 0)
  e.dispatchThreads(MTLSize(width: size, height: size, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)); e.endEncoding(); cb.commit(); cb.waitUntilCompleted(); if let x = cb.error { print(x); exit(1) } } }
var f = [Float](repeating: 0, count: size*size*4); tex.getBytes(&f, bytesPerRow: size*16, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
func aces(_ x: Float) -> Float { let y = max(0, x); return min(1, (y*(2.51*y+0.03))/(y*(2.43*y+0.59)+0.14)) }
func srgb(_ x: Float) -> UInt8 { UInt8(max(0, min(255, (x <= 0.0031308 ? 12.92*x : 1.055*pow(x, 1/2.4)-0.055)*255 + Float.random(in: 0..<1)))) }
var out = [UInt8](repeating: 255, count: size*size*4)
for i in 0..<size*size { let w = f[i*4+3]; for c in 0..<3 { out[i*4+c] = srgb(aces(f[i*4+c]/w*0.95)) } }
let ctx = CGContext(data: &out, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size*4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let plate = ctx.makeImage()!
// Apple's template: a plate of 824 on a canvas of 1024, continuous corners, soft shadow.
let S = CGFloat(size)*1024/824, u = S/1024; let c2 = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c2.interpolationQuality = .high
let r = CGRect(x: 100*u, y: 100*u, width: 824*u, height: 824*u)
let path = CGMutablePath(); let n = 5.0; let steps = 720
for i in 0..<steps { let t = Double(i)/Double(steps)*2 * .pi; let cx = cos(t), sy = sin(t); let x = copysign(pow(abs(cx), 2/n), cx), y = copysign(pow(abs(sy), 2/n), sy); let pt = CGPoint(x: r.midX+CGFloat(x)*r.width/2, y: r.midY+CGFloat(y)*r.height/2); if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) } }; path.closeSubpath()
c2.saveGState(); c2.setShadow(offset: CGSize(width: 0, height: -12*u), blur: 28*u, color: CGColor(gray: 0, alpha: 0.38)); c2.addPath(path); c2.setFillColor(CGColor(gray: 0, alpha: 1)); c2.fillPath(); c2.restoreGState()
c2.saveGState(); c2.addPath(path); c2.clip(); c2.draw(plate, in: r)
c2.addPath(path); c2.setLineWidth(5*u); c2.replacePathWithStrokedPath(); c2.clip()
let g = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 0.42), CGColor(gray: 1, alpha: 0.05), CGColor(gray: 1, alpha: 0.12)] as CFArray, locations: [0, 0.55, 1])!
c2.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: []); c2.restoreGState()
let rep = NSBitmapImageRep(cgImage: c2.makeImage()!); try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[5]))
