// The view the picture is drawn in: it takes the keys and the mouse for the camera.
import AppKit
import MetalKit

final class SceneView: MTKView {
    var keys = Set<UInt16>(), drag = D2(), tapped = Set<UInt16>(), shift = false
    var onKey: (UInt16) -> Void = { _ in }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with e: NSEvent) {
        guard !e.isARepeat, !e.modifierFlags.contains(.command) else { return }

        keys.insert(e.keyCode)
        tapped.insert(e.keyCode)
        onKey(e.keyCode)
    }
    override func keyUp(with e: NSEvent) { keys.remove(e.keyCode) }
    override func flagsChanged(with e: NSEvent) { shift = e.modifierFlags.contains(.shift) }
    override func mouseDragged(with e: NSEvent) { drag += D2(e.deltaX, e.deltaY) * 0.003 }

    func input() -> Input {
        // (a tap shorter than a frame still counts)
        func k(_ c: UInt16) -> Double { keys.contains(c) || tapped.contains(c) ? 1 : 0 }
        defer {
            tapped = []
            drag = D2()
        }

        return Input(fwd: k(13) - k(1), side: k(2) - k(0), yaw: k(123) - k(124), pitch: k(126) - k(125), drag: drag,
                     boost: shift, fall: k(3) > 0, reset: k(15) > 0, sling: k(5) > 0)
    }

    override func resignFirstResponder() -> Bool {   // (typing a name mustn't leave a key held down)
        releaseAll()
        return true
    }

    func releaseAll() {
        keys = []
        tapped = []
        shift = false
    }
}
