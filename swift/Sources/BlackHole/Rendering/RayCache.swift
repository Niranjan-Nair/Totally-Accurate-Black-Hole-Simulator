// Where the traced rays are kept between frames: one record a pixel, and a shared pool of the paths' pieces.
import Foundation
import simd

/// What the rays met, for a picture of w × h pixels. Tracing fills it; shading turns it into an image as often as you like.
final class RayCache {
    static let piecesPerPixel = 14   // (the most points of pieces a pixel can have room for, on average: about 13 pieces, as ray paths mostly go on unbroken)
    private(set) var recs: MTLBuffer, capacity: Int
    let used: MTLBuffer

    /// where the rays that got away went: needed only to draw the sky, once, after they are traced (made again by the next trace)
    var dirs: MTLBuffer?
    private(set) var pool: MTLBuffer, room: UInt32
    var w = 0, h = 0
    private let dev: MTLDevice

    /// room: pieces to make room for at first (by default about one a pixel; a view that has been traced before knows better)
    init(_ dev: MTLDevice, pixels: Int, room: UInt32? = nil) {
        self.dev = dev
        capacity = max(pixels, 1)
        recs = dev.makeBuffer(length: capacity * Renderer.recordSize, options: .storageModePrivate)!
        self.room = max(min(room ?? UInt32(capacity), UInt32(capacity * RayCache.piecesPerPixel)), 1)
        pool = dev.makeBuffer(length: Int(self.room) * Renderer.pieceSize, options: .storageModePrivate)!
        used = dev.makeBuffer(length: 4, options: .storageModePrivate)!
    }

    /// Records for a picture of this many pixels: made again (nothing in them is kept) if there are too few, or far too many.
    /// Only before tracing into it: the records are all written again then.
    func fit(_ pixels: Int) {
        guard pixels > capacity || pixels < capacity / 2 else { return }

        capacity = max(pixels, 1)
        recs = dev.makeBuffer(length: capacity * Renderer.recordSize, options: .storageModePrivate)!
        dirs = nil
    }

    /// How many overflow pieces the last trace asked for, room or not. Read only once the GPU is done with it.
    /// Makes room for this many, if there isn't: what didn't fit was lit then and there, in a frozen and coarser way,
    /// and shows as a patch with straight edges. Lets go of most of it if far less is needed. True if the rays have to be traced again.
    @discardableResult func grow(_ want: UInt32) -> Bool {
        let most = UInt32(capacity * RayCache.piecesPerPixel), least = UInt32(max(capacity / 2, 1))   // (at most 252 bytes a pixel)

        if want > room {
            guard room < most else { return false }   // (at the most already: tracing again would change nothing)

            room = UInt32(min(Double(want) * 1.25, Double(most)))
        } else if want < room / 4 && room > least {   // far more than needed (as after a fall through the disc): give it back
            room = max(UInt32(min(Double(want) * 1.25, Double(most))), least)
        } else { return false }

        pool = dev.makeBuffer(length: Int(room) * Renderer.pieceSize, options: .storageModePrivate)!
        return true
    }
}
