// What drawing needs of the system, the same for Metal (macOS) and for Vulkan (Windows, VULKAN): the GPU's names, the compiled
// shaders, picture files, and what the live picture is drawn on.
import KerrPhysics
#if VULKAN
@_exported import MetalOnVulkan
import GPU
#else
import AppKit
@_exported import Metal
import MetalKit
@_exported import QuartzCore
#endif

/// The GPU the app runs on. Without one there is nothing to run
func systemGPU() -> MTLDevice {
    if let d = MTLCreateSystemDefaultDevice() { return d }

    #if VULKAN
    failed("The graphics couldn't start.", MTLDeviceProblem)
    exit(1)
    #else
    fail("This Mac has no GPU that supports Metal.")
    #endif
}

/// The 3-D gas's kernels (Resources/Gas3D), from `source`; on Vulkan, compiled ahead of time with the rest
func gasLibrary(_ dev: MTLDevice, source: @autoclosure () throws -> String) throws -> MTLLibrary {
    #if VULKAN
    return try dev.makeLibrary(URL: resource("Vulkan"))
    #else
    return try dev.makeLibrary(source: source(), options: nil)
    #endif
}

/// A picture file as a texture, sRGB, with its mip levels
func pictureTexture(_ dev: MTLDevice, _ queue: MTLCommandQueue, _ url: URL) throws -> MTLTexture {
    #if VULKAN
    var w: Int32 = 0, h: Int32 = 0
    guard let px = image_load(url.path, &w, &h) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path]) }
    defer { image_free(px) }

    let t = dev.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: Int(w), height: Int(h), mipmapped: true))!
    t.replace(region: MTLRegionMake2D(0, 0, Int(w), Int(h)), mipmapLevel: 0, withBytes: px, bytesPerRow: Int(w) * 4)

    let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
    b.generateMipmaps(for: t)
    b.endEncoding()
    cb.commit()
    return t
    #else
    return try MTKTextureLoader(device: dev).newTexture(URL: url,
        options: [.SRGB: true, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue, .textureUsage: MTLTextureUsage.shaderRead.rawValue])
    #endif
}

#if VULKAN
/// Saves sRGB pixels (BGRA, 8 bits a channel), scaled down to `size`, as a PNG. Each pixel is the mean of those it covers
func savePNG(_ bgra: UnsafeMutableRawPointer, width: Int, height: Int, size: [Int], to path: String) throws {
    let from = bgra.assumingMemoryBound(to: UInt8.self), (w, h) = (size[0], size[1])
    var out = [UInt8](repeating: 255, count: w * h * 4)

    /// what each new pixel covers of the old ones: the first, and each one's share
    func cover(_ old: Int, _ new: Int) -> [(Int, [Double])] {
        let k = Double(old) / Double(new)
        return (0..<new).map { i in
            let a = Double(i) * k, b = min(a + k, Double(old)), first = Int(a), last = max(min(Int(b.rounded(.up)), old), first + 1)
            return (first, (first..<last).map { (min(b, Double($0 + 1)) - max(a, Double($0))) / (b - a) })
        }
    }

    let across = cover(width, w), down = cover(height, h)

    for y in 0..<h { for x in 0..<w {
        var sum = SIMD3<Double>()

        for (j, v) in down[y].1.enumerated() {
            for (i, u) in across[x].1.enumerated() {
                let p = ((down[y].0 + j) * width + across[x].0 + i) * 4
                sum += u * v * SIMD3(Double(from[p + 2]), Double(from[p + 1]), Double(from[p]))
            }
        }

        for c in 0..<3 { out[(y * w + x) * 4 + c] = UInt8(min(max(sum[c].rounded(), 0), 255)) }
    } }

    guard image_save_png(path, out, Int32(w), Int32(h)) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path]) }
}
#else
/// Saves sRGB pixels (BGRA, 8 bits a channel), scaled down to `size`, as a PNG
func savePNG(_ bgra: UnsafeMutableRawPointer, width: Int, height: Int, size: [Int], to path: String) throws {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let big = CGContext(data: bgra, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: srgb, bitmapInfo: info)!
    let out = CGContext(data: nil, width: size[0], height: size[1], bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info)!

    out.interpolationQuality = .high
    out.draw(big.makeImage()!, in: CGRect(x: 0, y: 0, width: size[0], height: size[1]))

    try NSBitmapImageRep(cgImage: out.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
#endif

/// What the live picture is drawn on: the app's view, or the window
protocol Canvas: AnyObject {
    var pixels: (Int, Int) { get }                    // its size
    var points: Double { get }                        // its width, in the interface's units
    var seen: Bool { get }                            // whether any of it shows
    var preferredFramesPerSecond: Int { get set }

    /// The next frame's picture, or nil if there is none to be had now
    func next() -> (MTLRenderPassDescriptor, MTLDrawable)?
}

#if VULKAN
/// Seconds, by a clock that only goes forwards
func CACurrentMediaTime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
#else
extension MTKView: Canvas {
    var pixels: (Int, Int) { (Int(drawableSize.width), Int(drawableSize.height)) }
    var points: Double { Double(bounds.width) }
    var seen: Bool { window?.occlusionState.contains(.visible) == true }

    func next() -> (MTLRenderPassDescriptor, MTLDrawable)? {
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable else { return nil }

        return (pass, drawable)
    }
}

extension Viewport: MTKViewDelegate {
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) { restart() }
    func draw(in view: MTKView) { draw(on: view) }
}
#endif
