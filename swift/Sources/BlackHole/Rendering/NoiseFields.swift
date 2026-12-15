// The two turbulence fields the gas is made of: Gaussian random fields with turbulent spectra, made once with FFTs.
import Foundation
#if !VULKAN
import Accelerate
#endif
import simd

/// Zeroed memory mapped for one piece of work, so that it goes straight back once done (Windows' calloc does that itself for big ones)
private func scratchMemory(_ bytes: Int) -> UnsafeMutableRawPointer {
    #if VULKAN
    return calloc(1, bytes)!
    #else
    return mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)!
    #endif
}

private func releaseScratch(_ p: UnsafeMutableRawPointer, _ bytes: Int) {
    #if VULKAN
    free(p)
    #else
    munmap(p, bytes)
    #endif
}

#if VULKAN
/// A forward FFT of a power of two, for where Accelerate isn't (radix 2, decimation in time)
private struct LineFFT {
    let n: Int, bits: Int, turn: [SIMD2<Float>]

    init(_ n: Int) {
        self.n = n
        bits = n.trailingZeroBitCount
        turn = (0..<n / 2).map { (k: Int) -> SIMD2<Float> in
            let t = 2 * Double.pi * Double(k) / Double(n)
            return SIMD2(Float(cos(t)), Float(-sin(t)))
        }
    }

    /// In place, along a line whose points are `step` apart. room: 2n numbers to work in
    func run(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>, _ step: Int, _ room: UnsafeMutablePointer<Float>) {
        let a = room, b = room + n

        for i in 0..<n {
            let j = Int(UInt32(i).bitReversed >> UInt32(32 - bits))

            a[j] = re[i * step]
            b[j] = im[i * step]
        }

        turn.withUnsafeBufferPointer { w in
            var half = 1

            while half < n {
                for s in stride(from: 0, to: n, by: 2 * half) {
                    for k in 0..<half {
                        let t = w[k * (n / (2 * half))], p = s + k, q = p + half
                        let x = a[q] * t.x - b[q] * t.y, y = a[q] * t.y + b[q] * t.x

                        a[q] = a[p] - x
                        b[q] = b[p] - y
                        a[p] += x
                        b[p] += y
                    }
                }

                half *= 2
            }
        }

        for i in 0..<n {
            re[i * step] = a[i]
            im[i * step] = b[i]
        }
    }
}

private extension UInt32 {
    var bitReversed: UInt32 {
        var x = self

        for (shift, mask) in [(UInt32(1), UInt32(0x55555555)), (2, 0x33333333), (4, 0x0F0F0F0F)] {
            let high = (x >> shift) & mask, low = (x & mask) << shift
            x = high | low
        }

        return x.byteSwapped
    }
}
#endif

/// whole orbit round, 8 H out and 2 H up. Made by filtering white noise in k-space, with Accelerate's FFTs.
enum FineField {
    static let NX = 512, NY = 256, NZ = 128, CORR = 4.0

    /// Writes the field into `out` as bytes (±4σ), and returns how much of its variance is left at each mip level. Works in memory
    /// mapped for the purpose (2 × 64 MB), handed straight back once done: freed the usual way, it would stay on hand for good.
    static func make(into out: UnsafeMutablePointer<Int8>) -> [Double] {
        let n = NX * NY * NZ, bytes = n * MemoryLayout<Float>.size
        let re = scratchMemory(bytes).assumingMemoryBound(to: Float.self), im = scratchMemory(bytes).assumingMemoryBound(to: Float.self)

        defer {
            releaseScratch(re, bytes)
            releaseScratch(im, bytes)
        }

        fill(re, im)
        transform(re, im)

        #if VULKAN
        var ss = 0.0
        for i in 0..<n { ss += Double(re[i] * re[i]) }

        let sd = Float(1 / sqrt(ss / Double(n)))
        for i in 0..<n { re[i] *= sd }
        #else
        var ss: Float = 0
        vDSP_svesq(re, 1, &ss, vDSP_Length(n))
        var sd: Float = 1 / sqrt(ss / Float(n))
        vDSP_vsmul(re, 1, &sd, re, 1, vDSP_Length(n))
        #endif

        for i in 0..<n { out[i] = Int8(max(-127, min(127, (re[i] * 127 / 4).rounded()))) }   // (±4σ)

        return variance(UnsafeBufferPointer(start: re, count: n))
    }
    private static func k(_ i: Int, _ m: Int) -> Double { Double(i < m / 2 ? i : i - m) * 2 * Double.pi / Double(m) }

    private static func fill(_ rp: UnsafeMutablePointer<Float>, _ ip: UnsafeMutablePointer<Float>) {
        let L: Double = CORR / 0.747
        DispatchQueue.concurrentPerform(iterations: NZ) { (z: Int) -> Void in
            var seed: UInt64 = (UInt64(z + 1) &* 0x9E3779B97F4A7C15) ^ 0xD1B54A32D192ED03
            func rnd() -> Double {
                seed ^= seed << 13
                seed ^= seed >> 7
                seed ^= seed << 17
                return (Double(seed >> 11) + 0.5) / 9007199254740992
            }

            let kz = k(z, NZ)

            for y in 0..<NY {
                let ky = k(y, NY)

                for x in 0..<NX {
                    let kx = k(x, NX), k2: Double = kx * kx + ky * ky + kz * kz, i = (z * NY + y) * NX + x
                    let u1 = rnd(), u2 = rnd()
                    if k2 == 0 { continue }

                    let big: Double = 4 * L * L * k2, kol: Double = pow(1 + k2 * L * L, -11.0 / 12), pass: Double = big / (1 + big)   // (the high-pass leaves the big eddies to the map)
                    let a: Double = kol * pass * sqrt(-2 * log(u1)), t: Double = 2 * Double.pi * u2

                    rp[i] = Float(a * cos(t))
                    ip[i] = Float(a * sin(t))
                }
            }
        }
    }

    private static func transform(_ rp: UnsafeMutablePointer<Float>, _ ip: UnsafeMutablePointer<Float>) {   // 1D transforms along each axis
        let axes: [(Int, Int, Int)] = [(NX, 1, NY * NZ), (NY, NX, NX * NZ), (NZ, NX * NY, NX * NY)]

        for (len, step, lines) in axes {
            #if VULKAN
            let fft = LineFFT(len)
            #else
            let log2n = vDSP_Length(log2(Double(len)))
            #endif

            DispatchQueue.concurrentPerform(iterations: 16) { (part: Int) -> Void in
                #if VULKAN
                let room = UnsafeMutablePointer<Float>.allocate(capacity: 2 * len)
                defer { room.deallocate() }
                #else
                let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
                defer { vDSP_destroy_fftsetup(setup) }
                #endif

                var line = part

                while line < lines {
                    let start: Int
                    if step == 1 { start = line * len } else if step == NX { start = (line / NX) * NX * NY + line % NX } else { start = line }

                    #if VULKAN
                    fft.run(rp + start, ip + start, step, room)
                    #else
                    var sc = DSPSplitComplex(realp: rp + start, imagp: ip + start)

                    vDSP_fft_zip(setup, &sc, vDSP_Stride(step), log2n, FFTDirection(FFT_FORWARD))
                    #endif

                    line += 16
                }
            }
        }
    }

    /// how much of the variance is left at each mip level
    static func variance(_ f0: UnsafeBufferPointer<Float>) -> [Double] {
        var f: [Float] = [], (nx, ny, nz) = (NX, NY, NZ), out: [Double] = []

        do {   // (the first level straight from the field, not a copy of it)
            out.append(f0.reduce(0.0) { $0 + Double($1 * $1) } / Double(f0.count))

            let (hx, hy, hz) = (max(nx / 2, 1), max(ny / 2, 1), max(nz / 2, 1))
            var g = [Float](repeating: 0, count: hx * hy * hz)
            let w = Float(hx * hy * hz) / Float(nx * ny * nz)
            for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { g[((z * hz / nz) * hy + y * hy / ny) * hx + x * hx / nx] += f0[(z * ny + y) * nx + x] * w } } }

            f = g
            (nx, ny, nz) = (hx, hy, hz)
        }

        while out.count < 8 {
            out.append(f.reduce(0.0) { $0 + Double($1 * $1) } / Double(f.count))

            let (hx, hy, hz) = (max(nx / 2, 1), max(ny / 2, 1), max(nz / 2, 1))
            var g = [Float](repeating: 0, count: hx * hy * hz)
            let w = Float(hx * hy * hz) / Float(nx * ny * nz)
            for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { g[((z * hz / nz) * hy + y * hy / ny) * hx + x * hx / nx] += f[(z * ny + y) * nx + x] * w } } }

            f = g
            (nx, ny, nz) = (hx, hy, hz)
        }

        return out
    }
}

/// A periodic Gaussian random field, unit variance, with the von Kármán spectrum of turbulence (Kolmogorov at small scales)
/// and a correlation length of CORR cells: the raw material of the gas's clumps. Made by filtering white noise in k-space.
enum Clouds {
    static let N = 128, CORR = 8.0

    /// The field as bytes (±4σ), and how much of its variance is left at each mip level. Works in memory mapped for the purpose,
    /// handed straight back once done: freed the usual way, it would stay on hand for good.
    static func make() -> (bytes: [Int8], variance: [Double]) {
        let n = N, L = CORR / 0.747, count = n * n * n, size = count * MemoryLayout<Double>.size
        func scratch() -> UnsafeMutableBufferPointer<Double> { UnsafeMutableBufferPointer(start: scratchMemory(size).assumingMemoryBound(to: Double.self), count: count) }
        var re = scratch(), im = scratch(), seed: UInt64 = 0x9E3779B97F4A7C15

        defer {
            releaseScratch(re.baseAddress!, size)
            releaseScratch(im.baseAddress!, size)
        }

        func rnd() -> Double {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return (Double(seed >> 11) + 0.5) / 9007199254740992
        }

        for z in 0..<n { for y in 0..<n { for x in 0..<n {
            func k(_ i: Int) -> Double { Double(i < n / 2 ? i : i - n) * 2 * .pi / Double(n) }
            let k2 = k(x) * k(x) + k(y) * k(y) + k(z) * k(z)
            if k2 == 0 { continue }

            let a = pow(1 + k2 * L * L, -11.0 / 12) * sqrt(-2 * log(rnd())), t = 2 * .pi * rnd(), i = (z * n + y) * n + x

            re[i] = a * cos(t)
            im[i] = a * sin(t)
        } } }
        for s in [1, n, n * n] { for i in 0..<count where (i / s) % n == 0 { fft(re.baseAddress! + i, im.baseAddress! + i, s) } }

        let sd = sqrt(re.reduce(0) { $0 + $1 * $1 } / Double(count))
        let f = UnsafeMutableBufferPointer(start: im.baseAddress!.withMemoryRebound(to: Float.self, capacity: count) { $0 }, count: count)   // (in the imaginary part's place: done with)
        for i in 0..<count { f[i] = Float(re[i] / sd) }

        return (f.map { Int8(max(-127, min(127, ($0 * 127 / 4).rounded()))) }, variance(UnsafeBufferPointer(f)))   // (±4σ)
    }

    private static let tw: [(Double, Double)] = (0..<N / 2).map { (cos(2 * .pi * Double($0) / Double(N)), sin(2 * .pi * Double($0) / Double(N))) }

    private static func fft(_ r: UnsafeMutablePointer<Double>, _ m: UnsafeMutablePointer<Double>, _ s: Int) {
        var j = 0

        for i in 1..<N {
            var b = N >> 1

            while j & b != 0 {
                j ^= b
                b >>= 1
            }

            j |= b

            if i < j {
                swap(&r[i * s], &r[j * s])
                swap(&m[i * s], &m[j * s])
            }
        }

        tw.withUnsafeBufferPointer { w in
            var len = 2
            while len <= N {
                for a in stride(from: 0, to: N, by: len) { for k in 0..<len / 2 {
                    let (c, d) = w[k * (N / len)], p = (a + k) * s, q = p + len / 2 * s
                    let x = r[q] * c - m[q] * d, y = r[q] * d + m[q] * c

                    r[q] = r[p] - x
                    m[q] = m[p] - y
                    r[p] += x
                    m[p] += y
                } }

                len *= 2
            }
        }
    }

    /// how much of the variance is left at each mip level
    static func variance(_ f0: UnsafeBufferPointer<Float>) -> [Double] {
        var f: [Float] = [], n = N, out: [Double] = []

        while true {
            let first = out.isEmpty, level = f   // (the first level is read straight from f0)
            func at(_ i: Int) -> Float { first ? f0[i] : level[i] }
            out.append((0..<n * n * n).reduce(0.0) { $0 + Double(at($1) * at($1)) } / Double(n * n * n))
            if n == 1 { return out }

            let h = n / 2
            var g = [Float](repeating: 0, count: h * h * h)
            for z in 0..<n { for y in 0..<n { for x in 0..<n { g[((z / 2) * h + y / 2) * h + x / 2] += at((z * n + y) * n + x) / 8 } } }

            f = g
            n = h
        }
    }
}
