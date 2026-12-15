// The kernels, as SPIR-V made ahead of time from the Metal files (scripts/vulkan-shaders.py), and the pipelines made of them.
import GPU

public enum MTLDataType { case float }

/// Values compiled into a kernel, by name
public final class MTLFunctionConstantValues {
    var values: [String: Float] = [:]

    public init() {}
    public func setConstantValue(_ value: UnsafeRawPointer, type: MTLDataType, withName name: String) { values[name] = value.load(as: Float.self) }
}

/// A folder of kernels, and kernels.txt, which says what each is given. A line a kernel: its file's name, its entry's, the threads a
/// group (0x0x0: not a compute kernel), then binding:kind for each resource. The last line: the constants, in the order of their numbers
public final class MTLLibrary {
    struct Kernel { let file: String, entry: String, group: (Int, Int, Int), bindings: String }

    public let device: MTLDevice
    private let folder: URL, common: [String: Float]
    private(set) var kernels: [Kernel] = [], constants: [String] = []

    init(_ device: MTLDevice, _ folder: URL, _ common: [String: Float]) throws {
        self.device = device
        self.folder = folder
        self.common = common

        for line in try String(contentsOf: folder.appendingPathComponent("kernels.txt"), encoding: .utf8).split(whereSeparator: \.isNewline) {
            let w = line.split(separator: " ").map(String.init)

            if w[0] == "constants" {
                constants = Array(w.dropFirst())
                continue
            }

            let g = w.count > 2 ? w[2].split(separator: "x").compactMap { Int($0) } : []
            guard g.count == 3 else { throw MTLFailure(why: "kernels.txt: \(line)") }

            kernels.append(Kernel(file: w[0], entry: w[1], group: (g[0], g[1], g[2]), bindings: w.dropFirst(3).joined(separator: " ")))
        }
    }

    public func makeFunction(name: String) -> MTLFunction? { try? makeFunction(name: name, constantValues: MTLFunctionConstantValues()) }
    public func makeFunction(name: String, constantValues: MTLFunctionConstantValues) throws -> MTLFunction {
        let mine = kernels.filter { $0.entry == name }
        guard !mine.isEmpty else { throw MTLFailure(why: "there is no kernel \(name)") }

        return MTLFunction(library: self, kernels: mine, constants: constants.map { constantValues.values[$0] ?? common[$0] ?? 0 })
    }

    func code(_ k: Kernel) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(k.file + ".spv")) }
}

public final class MTLFunction {
    let library: MTLLibrary, kernels: [MTLLibrary.Kernel], constants: [Float]   // (more than one: the same kernel, for groups of other sizes)

    init(library: MTLLibrary, kernels: [MTLLibrary.Kernel], constants: [Float]) {
        self.library = library
        self.kernels = kernels
        self.constants = constants
    }
}

public final class MTLComputePipelineState {
    struct Variant { let group: (Int, Int, Int), gpu: OpaquePointer }
    private(set) var variants: [Variant] = []

    public var maxTotalThreadsPerThreadgroup: Int { variants.map { $0.group.0 * $0.group.1 * $0.group.2 }.max() ?? 0 }
    public var threadExecutionWidth: Int { 1 }
    public var staticThreadgroupMemoryLength: Int { 0 }

    init(_ f: MTLFunction) throws {
        for k in f.kernels {
            let code = try f.library.code(k)
            let p = code.withUnsafeBytes { c in f.constants.withUnsafeBufferPointer { gpu_compute_pipeline(c.baseAddress, c.count, k.entry, k.bindings, $0.baseAddress, Int32($0.count)) } }
            guard let p else { throw MTLFailure(why: String(cString: gpu_error())) }

            variants.append(Variant(group: k.group, gpu: p))
        }
    }
    deinit { for v in variants { gpu_pipeline_free(v.gpu) } }
}

public final class MTLRenderPipelineDescriptor {
    public struct Attachment { public var pixelFormat = MTLPixelFormat.bgra8Unorm }
    public var vertexFunction: MTLFunction?, fragmentFunction: MTLFunction?, colorAttachments = [Attachment()]

    public init() {}
}

/// (the one there is: the picture's last step, over all of a BGRA8 target)
public final class MTLRenderPipelineState {
    let gpu: OpaquePointer

    init(_ d: MTLRenderPipelineDescriptor) throws {
        guard let v = d.vertexFunction, let f = d.fragmentFunction else { throw MTLFailure(why: "a render pipeline without its functions") }

        let vc = try v.library.code(v.kernels[0]), fc = try f.library.code(f.kernels[0])
        let p = vc.withUnsafeBytes { a in fc.withUnsafeBytes { b in gpu_present_pipeline(a.baseAddress, a.count, b.baseAddress, b.count, f.kernels[0].bindings) } }
        guard let p else { throw MTLFailure(why: String(cString: gpu_error())) }

        gpu = p
    }
    deinit { gpu_pipeline_free(gpu) }
}

extension MTLDevice {
    /// constants: those that are the same for every function made from it
    public func makeLibrary(URL: URL, constants: [String: Float] = [:]) throws -> MTLLibrary {
        let lib = try MTLLibrary(self, URL, constants)
        if halveVolume == nil { halveVolume = try makeComputePipelineState(function: lib.makeFunction(name: "halveVolume", constantValues: MTLFunctionConstantValues())) }

        return lib
    }
    public func makeComputePipelineState(function: MTLFunction) throws -> MTLComputePipelineState { try MTLComputePipelineState(function) }
    public func makeRenderPipelineState(descriptor: MTLRenderPipelineDescriptor) throws -> MTLRenderPipelineState { try MTLRenderPipelineState(descriptor) }
}
