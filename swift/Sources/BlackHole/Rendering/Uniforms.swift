// What every shader stage is given each frame. The layout must match `struct Uniforms` in 00-common.metal.
import Foundation
import simd

struct Uniforms {
    var C = SIMD4<Float>(), K = SIMD4<Float>(), U0 = SIMD4<Float>(), E0 = SIMD4<Float>(), E1 = SIMD4<Float>(), E2 = SIMD4<Float>()
    var view = SIMD4<Float>(), film = SIMD4<Float>(), size = SIMD4<UInt32>(), pace = SIMD4<UInt32>()
    var fine = (SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>())
    var gen = (SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>(), SIMD16<Float>())   // 16 float4s
    var stale = SIMD4<Float>()
    var echo = (SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1))   // 64 moments
    var echoInfo = SIMD4<Float>()
    var jecho = (SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1), SIMD16<Float>(repeating: 1))
}
