// Recording work for the GPU, and hearing when it is done. Each command waits for those before it, as in Metal's encoders.
import GPU

public final class MTLCommandQueue {
    public let device: MTLDevice

    init(_ d: MTLDevice) { device = d }
    public func makeCommandBuffer() -> MTLCommandBuffer? { MTLCommandBuffer(device) }
}

/// What a picture is drawn into, and what happens to it as it is handed over: the window's, for the app
public protocol MTLDrawable: AnyObject {
    /// In place of submitting the commands
    func present(_ commands: OpaquePointer)
}

public final class MTLCommandBuffer {
    public let device: MTLDevice
    public private(set) var gpuStartTime = 0.0, gpuEndTime = 0.0   // seconds, by the GPU's clock
    public var error: Error? { nil }   // (a failure ends the program, with a message: GPU/gpu.cpp)
    let gpu: OpaquePointer
    private var handlers: [(MTLCommandBuffer) -> Void] = [], held: [AnyObject] = [], drawable: MTLDrawable?, committed = false
    private let done = DispatchGroup()

    /// Where finished commands are waited for, one after another
    private static let finishing = DispatchQueue(label: "GPU work finishing", qos: .userInteractive)

    init(_ d: MTLDevice) {
        device = d
        gpu = gpu_commands()
    }
    deinit { if !committed { drop() } }

    /// Never submitted: run as it is, as Vulkan's recording has to be ended
    private func drop() {
        gpu_submit(gpu)
        gpu_wait(gpu, &gpuStartTime, &gpuEndTime)
        gpu_commands_free(gpu)
    }

    /// Keeps what the commands use until they are done
    func hold(_ x: AnyObject) { held.append(x) }

    public func makeComputeCommandEncoder() -> MTLComputeCommandEncoder? { MTLComputeCommandEncoder(self) }
    public func makeBlitCommandEncoder() -> MTLBlitCommandEncoder? { MTLBlitCommandEncoder(self) }
    public func makeRenderCommandEncoder(descriptor: MTLRenderPassDescriptor) -> MTLRenderCommandEncoder? { MTLRenderCommandEncoder(self, descriptor) }

    public func addCompletedHandler(_ f: @escaping (MTLCommandBuffer) -> Void) { handlers.append(f) }
    public func present(_ d: MTLDrawable) { drawable = d }

    public func commit() {
        committed = true
        if let d = drawable { d.present(gpu) } else { gpu_submit(gpu) }

        done.enter()
        MTLCommandBuffer.finishing.async { [self] in
            gpu_wait(gpu, &gpuStartTime, &gpuEndTime)
            gpu_commands_free(gpu)
            held = []
            for f in handlers { f(self) }

            handlers = []
            done.leave()
        }
    }

    public func waitUntilCompleted() { done.wait() }
}

public final class MTLComputeCommandEncoder {
    private let commands: MTLCommandBuffer
    private var bound = GpuBound(), state: MTLComputePipelineState?

    init(_ c: MTLCommandBuffer) { commands = c }

    public func setComputePipelineState(_ p: MTLComputePipelineState) {
        state = p
        commands.hold(p)
    }

    public func setBuffer(_ b: MTLBuffer?, offset: Int, index: Int) {
        if let b { commands.hold(b) }

        bound.set(buffer: b?.gpu, offset, at: index)
    }

    public func setBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int) { bound.set(bytes, length, at: index, commands.gpu) }

    public func setTexture(_ t: MTLTexture?, index: Int) {
        if let t { commands.hold(t) }

        bound.set(texture: t?.gpu, at: index)
    }

    /// As many groups as cover the grid: the kernels leave the threads past its edges idle. (A group's size is compiled into a kernel;
    /// what it computes doesn't depend on it, so the one asked for here is only Metal's)
    public func dispatchThreads(_ n: MTLSize, threadsPerThreadgroup: MTLSize) {
        let v = state!.variants[0], g = v.group
        run(v, MTLSizeMake((n.width + g.0 - 1) / g.0, (n.height + g.1 - 1) / g.1, (n.depth + g.2 - 1) / g.2), threads: n)
    }

    /// Whole groups, of a size the kernel was compiled for
    public func dispatchThreadgroups(_ n: MTLSize, threadsPerThreadgroup t: MTLSize) {
        guard let v = state!.variants.first(where: { $0.group == (t.width, t.height, t.depth) }) else { fatalError("no kernel for groups of \(t)") }

        run(v, n, threads: MTLSizeMake(n.width * t.width, n.height * t.height, n.depth * t.depth))
    }

    private func run(_ v: MTLComputePipelineState.Variant, _ groups: MTLSize, threads: MTLSize) {
        guard groups.width > 0, groups.height > 0, groups.depth > 0 else { return }

        let g = [UInt32(groups.width), UInt32(groups.height), UInt32(groups.depth)], t = [UInt32(threads.width), UInt32(threads.height), UInt32(threads.depth)]
        gpu_dispatch(commands.gpu, v.gpu, &bound, g, t)
    }

    public func endEncoding() {}
}

public final class MTLBlitCommandEncoder {
    private let commands: MTLCommandBuffer

    init(_ c: MTLCommandBuffer) { commands = c }

    public func fill(buffer: MTLBuffer, range: Range<Int>, value: UInt8) {
        commands.hold(buffer)
        gpu_fill(commands.gpu, buffer.gpu, range.lowerBound, range.count, UInt32(value) * 0x01010101)
    }

    public func copy(from: MTLBuffer, sourceOffset: Int, to: MTLBuffer, destinationOffset: Int, size: Int) {
        commands.hold(from)
        commands.hold(to)
        gpu_copy_buffer(commands.gpu, from.gpu, sourceOffset, to.gpu, destinationOffset, size)
    }

    public func copy(from: MTLBuffer, sourceOffset: Int, sourceBytesPerRow: Int, sourceBytesPerImage: Int, sourceSize n: MTLSize,
                     to: MTLTexture, destinationSlice: Int, destinationLevel: Int, destinationOrigin: MTLOrigin) {
        commands.hold(from)
        commands.hold(to)

        let f = to.pixelFormat
        gpu_copy_to_texture(commands.gpu, from.gpu, sourceOffset, Int32(sourceBytesPerRow / f.bytes * f.block), Int32(sourceBytesPerImage / sourceBytesPerRow * f.block), to.gpu,
                            Int32(destinationLevel), Int32(n.width), Int32(n.height), Int32(n.depth))
    }

    public func copy(from: MTLTexture, sourceSlice: Int, sourceLevel: Int, sourceOrigin: MTLOrigin, sourceSize n: MTLSize,
                     to: MTLBuffer, destinationOffset: Int, destinationBytesPerRow: Int, destinationBytesPerImage: Int) {
        commands.hold(from)
        commands.hold(to)
        gpu_copy_from_texture(commands.gpu, from.gpu, Int32(sourceLevel), Int32(n.width), Int32(n.height), Int32(n.depth), to.gpu, destinationOffset)
    }

    public func copy(from: MTLTexture, to: MTLTexture) {
        commands.hold(from)
        commands.hold(to)
        gpu_copy_texture(commands.gpu, from.gpu, to.gpu)
    }

    public func generateMipmaps(for t: MTLTexture) {
        commands.hold(t)

        if t.volume {
            let halve = commands.device.halveVolume!   // (a volume the shaders write; others are filled by replaceVolume)
            precondition(t.writable)
            gpu_volume_levels(commands.gpu, t.gpu, halve.variants[0].gpu)
        } else { gpu_mipmaps(commands.gpu, t.gpu) }
    }

    public func endEncoding() {}
}

public enum MTLLoadAction { case clear, dontCare }
public enum MTLStoreAction { case store }
public struct MTLClearColor { public var red, green, blue, alpha: Double; public init(red: Double, green: Double, blue: Double, alpha: Double) { (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha) } }

public final class MTLRenderPassDescriptor {
    /// texture: nil for the window's own picture
    public struct Attachment { public var texture: MTLTexture?, loadAction = MTLLoadAction.clear, storeAction = MTLStoreAction.store, clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0) }
    public var colorAttachments = [Attachment()]

    public init() {}
}

public enum MTLPrimitiveType { case triangle }

public final class MTLRenderCommandEncoder {
    private let commands: MTLCommandBuffer, target: MTLTexture?, clear: MTLClearColor?
    private var bound = GpuBound(), state: MTLRenderPipelineState?, drawn = false

    init(_ c: MTLCommandBuffer, _ d: MTLRenderPassDescriptor) {
        commands = c
        target = d.colorAttachments[0].texture
        clear = d.colorAttachments[0].loadAction == .clear ? d.colorAttachments[0].clearColor : nil
        if let t = target { c.hold(t) } else { window_prepare(c.gpu) }
    }

    public func setRenderPipelineState(_ p: MTLRenderPipelineState) {
        state = p
        commands.hold(p)
    }

    public func setFragmentTexture(_ t: MTLTexture?, index: Int) {
        if let t { commands.hold(t) }

        bound.set(texture: t?.gpu, at: index)
    }

    public func setFragmentBytes(_ bytes: UnsafeRawPointer, length: Int, index: Int) { bound.set(bytes, length, at: index, commands.gpu) }
    public func drawPrimitives(type: MTLPrimitiveType, vertexStart: Int, vertexCount: Int) {
        gpu_present_pass(commands.gpu, state!.gpu, &bound, target?.gpu)
        drawn = true
    }

    public func endEncoding() {   // (nothing drawn: the target is cleared all the same)
        if !drawn, let c = clear { gpu_clear_pass(commands.gpu, target?.gpu, Float(c.red), Float(c.green), Float(c.blue), Float(c.alpha)) }
    }
}

extension GpuBound {
    // (C's arrays are tuples in Swift: reached as memory)
    mutating func set(buffer: OpaquePointer?, _ offset: Int, at i: Int) {
        precondition(i < 16)
        withUnsafeMutableBytes(of: &buffers) { $0.bindMemory(to: OpaquePointer?.self)[i] = buffer }
        withUnsafeMutableBytes(of: &offsets) { $0.bindMemory(to: Int.self)[i] = offset }
    }

    mutating func set(texture: OpaquePointer?, at i: Int) {
        precondition(i < 16)
        withUnsafeMutableBytes(of: &textures) { $0.bindMemory(to: OpaquePointer?.self)[i] = texture }
    }

    mutating func set(_ bytes: UnsafeRawPointer, _ length: Int, at i: Int, _ commands: OpaquePointer) {
        var b: OpaquePointer?, offset = 0
        gpu_upload(commands, bytes, length, &b, &offset)
        set(buffer: b, offset, at: i)
    }
}
