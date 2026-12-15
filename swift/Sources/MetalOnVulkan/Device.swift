// The part of Metal that the app uses, over Vulkan (the GPU target), under Metal's own names: so the renderer and the gas simulations
// are the same code on macOS and Windows. What Metal can do and the app doesn't use is left out. This file: the device, and its memory.
@_exported import Foundation
import GPU

public struct MTLFailure: LocalizedError {
    let why: String
    public var errorDescription: String? { why }
}

public struct MTLSize {
    public var width: Int, height: Int, depth: Int

    public init(width: Int, height: Int, depth: Int) {
        self.width = width
        self.height = height
        self.depth = depth
    }
}

public struct MTLOrigin {
    public var x: Int, y: Int, z: Int
}

public struct MTLRegion {
    public var origin: MTLOrigin, size: MTLSize
}

public func MTLSizeMake(_ w: Int, _ h: Int, _ d: Int) -> MTLSize { MTLSize(width: w, height: h, depth: d) }
public func MTLOriginMake(_ x: Int, _ y: Int, _ z: Int) -> MTLOrigin { MTLOrigin(x: x, y: y, z: z) }
public func MTLRegionMake2D(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> MTLRegion { MTLRegion(origin: MTLOriginMake(x, y, 0), size: MTLSizeMake(w, h, 1)) }
public func MTLRegionMake3D(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ h: Int, _ d: Int) -> MTLRegion { MTLRegion(origin: MTLOriginMake(x, y, z), size: MTLSizeMake(w, h, d)) }

public enum MTLPixelFormat {
    case r8Snorm, rg8Unorm, rgba8Unorm_srgb, bgra8Unorm, r16Float, rg16Float, rgba16Float, rgba32Float, bc4_rSnorm

    var gpu: GpuFormat {
        switch self {
        case .r8Snorm: return GPU_R8_SNORM
        case .rg8Unorm: return GPU_RG8_UNORM
        case .rgba8Unorm_srgb: return GPU_RGBA8_SRGB
        case .bgra8Unorm: return GPU_BGRA8_UNORM
        case .r16Float: return GPU_R16_FLOAT
        case .rg16Float: return GPU_RG16_FLOAT
        case .rgba16Float: return GPU_RGBA16_FLOAT
        case .rgba32Float: return GPU_RGBA32_FLOAT
        case .bc4_rSnorm: return GPU_BC4_SNORM
        }
    }

    /// Bytes a texel; of bc4_rSnorm, bytes a block of 4 × 4
    var bytes: Int {
        switch self {
        case .r8Snorm: return 1
        case .rg8Unorm, .r16Float: return 2
        case .rgba8Unorm_srgb, .bgra8Unorm, .rg16Float: return 4
        case .rgba16Float, .bc4_rSnorm: return 8
        case .rgba32Float: return 16
        }
    }

    /// Texels across what `bytes` counts
    var block: Int { self == .bc4_rSnorm ? 4 : 1 }
}

public enum MTLTextureType { case type2D, type3D }
public enum MTLStorageMode { case shared, `private` }

public struct MTLTextureUsage: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shaderRead = MTLTextureUsage(rawValue: 1), shaderWrite = MTLTextureUsage(rawValue: 2), renderTarget = MTLTextureUsage(rawValue: 4)
}

public struct MTLResourceOptions: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let storageModeShared: MTLResourceOptions = [], storageModePrivate = MTLResourceOptions(rawValue: 1)
}

public final class MTLTextureDescriptor {
    public var textureType = MTLTextureType.type2D, pixelFormat = MTLPixelFormat.rgba16Float
    public var width = 1, height = 1, depth = 1, mipmapLevelCount = 1
    public var storageMode = MTLStorageMode.shared, usage: MTLTextureUsage = .shaderRead

    public init() {}

    public static func texture2DDescriptor(pixelFormat: MTLPixelFormat, width: Int, height: Int, mipmapped: Bool) -> MTLTextureDescriptor {
        let d = MTLTextureDescriptor()

        d.pixelFormat = pixelFormat
        d.width = width
        d.height = height
        d.mipmapLevelCount = mipmapped ? Int(log2(Double(max(width, height)))) + 1 : 1
        return d
    }
}

public final class MTLBuffer {
    let gpu: OpaquePointer
    public let length: Int
    public var allocatedSize: Int { length }

    init(_ length: Int, shared: Bool) {
        self.length = length
        gpu = gpu_buffer(length, shared)
    }
    deinit { gpu_buffer_free(gpu) }

    public func contents() -> UnsafeMutableRawPointer { gpu_buffer_contents(gpu) }   // (shared ones only)
}

public final class MTLTexture {
    let gpu: OpaquePointer
    public let width: Int, height: Int, depth: Int, mipmapLevelCount: Int, pixelFormat: MTLPixelFormat
    let volume: Bool, writable: Bool

    init(_ d: MTLTextureDescriptor) {
        width = d.width
        height = d.height
        depth = d.depth
        mipmapLevelCount = d.mipmapLevelCount
        pixelFormat = d.pixelFormat
        volume = d.textureType == .type3D
        writable = d.usage.contains(.shaderWrite)
        gpu = gpu_texture(d.pixelFormat.gpu, Int32(width), Int32(height), volume ? Int32(depth) : 0, Int32(mipmapLevelCount), d.usage.contains(.shaderWrite), d.usage.contains(.renderTarget))
    }
    deinit { gpu_texture_free(gpu) }

    private func whole(_ r: MTLRegion) {
        precondition(r.origin.x == 0 && r.origin.y == 0 && r.origin.z == 0, "only from a texture's corner")
    }

    /// Fills a level from memory, at once
    public func replace(region r: MTLRegion, mipmapLevel: Int, withBytes bytes: UnsafeRawPointer, bytesPerRow: Int) {
        replace(region: r, mipmapLevel: mipmapLevel, slice: 0, withBytes: bytes, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerRow * r.size.height)
    }
    public func replace(region r: MTLRegion, mipmapLevel: Int, slice: Int, withBytes bytes: UnsafeRawPointer, bytesPerRow: Int, bytesPerImage: Int) {
        whole(r)

        let staging = MTLBuffer(bytesPerImage * r.size.depth, shared: true)
        memcpy(staging.contents(), bytes, staging.length)
        atOnce {
            gpu_copy_to_texture($0, staging.gpu, 0, Int32(bytesPerRow / pixelFormat.bytes), Int32(bytesPerImage / bytesPerRow), gpu, Int32(mipmapLevel),
                                Int32(r.size.width), Int32(r.size.height), Int32(r.size.depth))
        }
    }

    /// Fills every level of a volume of signed bytes (its sides powers of two) from its finest, each the last one averaged 2 × 2 × 2.
    /// Not left to the GPU's image scaling, as for pictures: MoltenVK's takes one slice for the whole depth
    public func replaceVolume(withBytes bytes: UnsafeRawPointer) {
        precondition(volume && pixelFormat == .r8Snorm)

        func fill(_ level: Int, _ from: UnsafeRawPointer, _ w: Int, _ h: Int, _ d: Int) {
            replace(region: MTLRegionMake3D(0, 0, 0, w, h, d), mipmapLevel: level, slice: 0, withBytes: from, bytesPerRow: w, bytesPerImage: w * h)
        }

        fill(0, bytes, width, height, depth)

        var (w, h, d) = (width, height, depth)
        var last = [Int8](UnsafeRawBufferPointer(start: bytes, count: w * h * d).bindMemory(to: Int8.self))

        for level in 1..<mipmapLevelCount {
            let (hw, hh, hd) = (max(w / 2, 1), max(h / 2, 1), max(d / 2, 1)), (sx, sy, sz) = (w / hw, h / hh, d / hd), n = Float(sx * sy * sz)
            var next = [Int8](repeating: 0, count: hw * hh * hd)

            last.withUnsafeBufferPointer { f in
                for z in 0..<hd {
                    for y in 0..<hh {
                        for x in 0..<hw {
                            var sum = 0

                            for k in 0..<sz {
                                for j in 0..<sy {
                                    let row = ((z * sz + k) * h + y * sy + j) * w + x * sx
                                    for i in 0..<sx { sum += Int(f[row + i]) }
                                }
                            }

                            next[(z * hh + y) * hw + x] = Int8((Float(sum) / n).rounded())
                        }
                    }
                }
            }

            fill(level, next, hw, hh, hd)
            last = next
            (w, h, d) = (hw, hh, hd)
        }
    }

    /// Copies a level to memory, once the GPU is done with what it was given before
    public func getBytes(_ out: UnsafeMutableRawPointer, bytesPerRow: Int, from r: MTLRegion, mipmapLevel: Int) {
        whole(r)
        precondition(bytesPerRow == r.size.width * pixelFormat.bytes, "rows without gaps")

        let staging = MTLBuffer(bytesPerRow * r.size.height, shared: true)
        atOnce { gpu_copy_from_texture($0, gpu, Int32(mipmapLevel), Int32(r.size.width), Int32(r.size.height), 1, staging.gpu, 0) }
        memcpy(out, staging.contents(), staging.length)
    }

    private func atOnce(_ record: (OpaquePointer) -> Void) {
        let c = gpu_commands()!
        var start = 0.0, end = 0.0

        record(c)
        gpu_submit(c)
        gpu_wait(c, &start, &end)
        gpu_commands_free(c)
    }
}

public final class MTLDevice {
    var halveVolume: MTLComputePipelineState?   // (from the first library made)

    public var name: String { String(cString: gpu_name()) }
    public var supportsBCTextureCompression: Bool { gpu_has_bc4() }
    public var currentAllocatedSize: Int { Int(gpu_allocated()) }

    public func makeCommandQueue() -> MTLCommandQueue? { MTLCommandQueue(self) }

    public func makeBuffer(length: Int, options: MTLResourceOptions = []) -> MTLBuffer? { MTLBuffer(length, shared: !options.contains(.storageModePrivate)) }
    public func makeBuffer(bytes: UnsafeRawPointer, length: Int, options: MTLResourceOptions = []) -> MTLBuffer? {
        let b = MTLBuffer(length, shared: true)
        memcpy(b.contents(), bytes, length)
        return b
    }

    public func makeTexture(descriptor: MTLTextureDescriptor) -> MTLTexture? { MTLTexture(descriptor) }
}

private let device: MTLDevice? = gpu_start() ? MTLDevice() : nil

/// The fastest GPU that can run the app; nil if there is none (MTLDeviceProblem says why)
public func MTLCreateSystemDefaultDevice() -> MTLDevice? { device }
public var MTLDeviceProblem: String { String(cString: gpu_error()) }
