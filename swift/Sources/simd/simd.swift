// What the code uses of Apple's simd module, for where there is none (Windows): functions of vectors, and 3 × 3 matrices.
import Foundation

public func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
public func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
public func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }
public func dot(_ a: SIMD4<Double>, _ b: SIMD4<Double>) -> Double { (a * b).sum() }

public func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
public func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }

public func length(_ a: SIMD3<Double>) -> Double { dot(a, a).squareRoot() }
public func length(_ a: SIMD3<Float>) -> Float { dot(a, a).squareRoot() }
public func length(_ a: SIMD2<Double>) -> Double { dot(a, a).squareRoot() }
public func length(_ a: SIMD4<Double>) -> Double { dot(a, a).squareRoot() }

public func normalize(_ a: SIMD3<Double>) -> SIMD3<Double> { a / length(a) }
public func normalize(_ a: SIMD3<Float>) -> SIMD3<Float> { a / length(a) }

public func abs(_ a: SIMD3<Double>) -> SIMD3<Double> { SIMD3(Swift.abs(a.x), Swift.abs(a.y), Swift.abs(a.z)) }

// (the same, by their longer names)
public func simd_dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { dot(a, b) }
public func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { dot(a, b) }
public func simd_cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { cross(a, b) }
public func simd_cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { cross(a, b) }
public func simd_length(_ a: SIMD3<Double>) -> Double { length(a) }
public func simd_length(_ a: SIMD3<Float>) -> Float { length(a) }
public func simd_normalize(_ a: SIMD3<Double>) -> SIMD3<Double> { normalize(a) }
public func simd_normalize(_ a: SIMD3<Float>) -> SIMD3<Float> { normalize(a) }
public func simd_max(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(Swift.max(a.x, b.x), Swift.max(a.y, b.y), Swift.max(a.z, b.z)) }

/// A 3 × 3 matrix, by its columns
public struct simd_double3x3: Equatable {
    public var columns: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)

    public init(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) { columns = (a, b, c) }
    public init(_ x: Double) { self.init(diagonal: SIMD3(repeating: x)) }
    public init(diagonal d: SIMD3<Double>) { self.init(SIMD3(d.x, 0, 0), SIMD3(0, d.y, 0), SIMD3(0, 0, d.z)) }
    public init(rows r: [SIMD3<Double>]) { self.init(SIMD3(r[0].x, r[1].x, r[2].x), SIMD3(r[0].y, r[1].y, r[2].y), SIMD3(r[0].z, r[1].z, r[2].z)) }

    public subscript(column: Int) -> SIMD3<Double> {
        get { column == 0 ? columns.0 : column == 1 ? columns.1 : columns.2 }
        set { if column == 0 { columns.0 = newValue } else if column == 1 { columns.1 = newValue } else { columns.2 = newValue } }
    }

    public var transpose: Self { Self(rows: [columns.0, columns.1, columns.2]) }
    public var inverse: Self {
        let (a, b, c) = columns, u = cross(b, c), v = cross(c, a), w = cross(a, b), d = dot(a, u)
        return Self(rows: [u / d, v / d, w / d])
    }

    public static func == (a: Self, b: Self) -> Bool { a.columns == b.columns }
    public static func + (a: Self, b: Self) -> Self { Self(a.columns.0 + b.columns.0, a.columns.1 + b.columns.1, a.columns.2 + b.columns.2) }
    public static func - (a: Self, b: Self) -> Self { Self(a.columns.0 - b.columns.0, a.columns.1 - b.columns.1, a.columns.2 - b.columns.2) }
    public static func += (a: inout Self, b: Self) { a = a + b }
    public static func * (s: Double, m: Self) -> Self { Self(s * m.columns.0, s * m.columns.1, s * m.columns.2) }
    public static func * (m: Self, v: SIMD3<Double>) -> SIMD3<Double> { m.columns.0 * v.x + m.columns.1 * v.y + m.columns.2 * v.z }
    public static func * (a: Self, b: Self) -> Self { Self(a * b.columns.0, a * b.columns.1, a * b.columns.2) }
}

public typealias double3x3 = simd_double3x3
public let matrix_identity_double3x3 = simd_double3x3(1)
