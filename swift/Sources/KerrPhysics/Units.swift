// Shared numeric helpers for the physics ports. Geometric units throughout: G = c = M = 1 unless a name says otherwise.
import Foundation

#if os(Windows)   // (its C library leaves these out of <math.h>)
let M_E = 2.71828182845904523536, M_LN10 = 2.30258509299404568402
#endif

@inline(__always) func sq(_ x: Double) -> Double { x * x }
