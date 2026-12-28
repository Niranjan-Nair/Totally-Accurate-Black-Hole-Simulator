// .blackhole files: one black hole, its disc and how it is seen, in CBOR (RFC 8949). The README says what is in them.
import Foundation
import simd
import KerrPhysics

struct HoleFile {
    static let version: Int64 = 1
    var name: String, look: Settings, view: Flight?   // (no view: one made during a fall)

    struct Unreadable: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    /// How the program works things out, rather than what the hole is like: not in the file
    private static let ours: Set<String> = ["solver", "epicycles", "fargo"]

    /// A setting's value, whichever kind it is
    private enum Plain: Decodable {
        case bool(Bool), number(Double), list([Plain])

        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()

            if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let x = try? c.decode(Double.self) { self = .number(x) }
            else { self = .list(try c.decode([Plain].self)) }
        }

        var cbor: CBOR {
            switch self {
            case .bool(let b): return .bool(b)
            case .number(let x): return .double(x)
            case .list(let a): return .array(a.map(\.cbor))
            }
        }
    }

    func data() throws -> Data {
        var p = try JSONDecoder().decode([String: Plain].self, from: JSONEncoder().encode(look))
        for k in HoleFile.ours { p[k] = nil }

        var m: [String: CBOR] = ["format": .text("blackhole"), "version": .int(HoleFile.version), "name": .text(name), "parameters": .map(p.mapValues(\.cbor))]
        if let v = view { m["view"] = .map(["position": .array([v.P.x, v.P.y, v.P.z].map(CBOR.double)), "yaw": .double(v.yaw), "pitch": .double(v.pitch)]) }

        return Data(CBOR.magic + CBOR.map(m).bytes)
    }

    init(name: String, look: Settings, view: Flight?) {
        self.name = name
        self.look = look
        self.view = view?.mode == .free ? view : nil
    }

    init(_ url: URL) throws {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1 << 20 else { throw Unreadable(why: "It is far too big to be a black hole file.") }

        try self.init(Data(contentsOf: url))
    }

    init(_ d: Data) throws {
        let c: CBOR

        do { c = try CBOR([UInt8](d)) } catch let e as CBOR.Malformed { throw Unreadable(why: "It isn't a black hole file, or is damaged: \(e.why).") }
        guard case .map(let m) = c, m["format"] == .text("blackhole"), case .map(let p)? = m["parameters"] else { throw Unreadable(why: "It isn't a black hole file.") }
        guard case .int(let v)? = m["version"], v >= 1 else { throw Unreadable(why: "It doesn't say which version of the format it is in.") }
        guard v <= HoleFile.version else { throw Unreadable(why: "It was made by a newer version of Totally Accurate Black Hole Simulator.") }
        if case .text(let n)? = m["name"] { name = n } else { name = "Black Hole" }

        // over the defaults: what the file leaves out is as the app starts with, what this version doesn't know is passed over
        func plain(_ x: CBOR) throws -> Any {
            switch x {
            case .double(let v):
                guard v.isFinite else { throw Unreadable(why: "It has a number that isn't finite.") }
                return v
            case .int(let v): return Double(v)
            case .bool(let b): return b
            case .array(let a): return try a.map(plain)
            default: throw Unreadable(why: "It has a parameter that isn't a number.")
            }
        }

        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())) as! [String: Any]
        var all = base
        for (k, x) in p where base[k] != nil && !HoleFile.ours.contains(k) { all[k] = try plain(x) }
        do { look = try JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: all)).limited.sane }
        catch is DecodingError { throw Unreadable(why: "One of its parameters is of the wrong kind.") }

        view = nil

        if case .map(let w)? = m["view"] {
            func number(_ x: CBOR?) -> Double? {
                switch x {
                    case .double(let v)? where v.isFinite: return v
                    case .int(let v)?: return Double(v)
                    default: return nil
                }
            }
            guard case .array(let a)? = w["position"], a.count == 3, let x = number(a[0]), let y = number(a[1]), let z = number(a[2]), let yaw = number(w["yaw"]), let pitch = number(w["pitch"]) else { throw Unreadable(why: "The view in it is incomplete.") }

            var f = Flight()

            f.P = D3(x, y, z)
            f.yaw = remainder(yaw, 2 * .pi)
            f.pitch = min(max(pitch, -1.45), 1.45)

            let l = length(f.P), least = Kerr.horizon(a: look.spin, q: look.charge) + 0.6
            guard l > 1e-6, l < 1e7 else { throw Unreadable(why: "The view in it is from nowhere near the hole.") }
            if l < least { f.P *= least / l }   // (outside the horizon, as far in as one can fly)

            view = f
        }
    }
}

extension Settings {
    /// With everything within what the physics and the pictures can take: the panel's sliders keep to it, a file may not
    var limited: Settings {
        var s = self
        func keep(_ k: WritableKeyPath<Settings, Double>, _ lo: Double, _ hi: Double) { s[keyPath: k] = min(max(s[keyPath: k], lo), hi) }
        keep(\.mass, 1, 1e12)
        keep(\.light, 1e-15, 100)
        if supply != 0 { keep(\.supply, 1e-12, 1e4) }

        keep(\.flux, 0, 1e5)
        keep(\.depth, 0, 40)
        keep(\.contrast, 0, 1.5)
        keep(\.grain, 0, 1)
        keep(\.fray, 0, 1)
        keep(\.swell, 0, 0.5)
        keep(\.ragged, 0, 2.5)
        keep(\.shadows, 0, 1)
        keep(\.speed, 0, 60)
        keep(\.flow, 0, 1.5)
        keep(\.stir, 0, 3)
        keep(\.alpha, 0.01, 0.3)
        keep(\.magnet, 0, 3)
        keep(\.resist, 0, 0.1)
        keep(\.torque, 0, 0.5)
        keep(\.fcol, 0, 2.5)
        keep(\.band, 0.01, 100)
        keep(\.hotMass, 1, 1e12)
        keep(\.nu, 1e9, 1e14)
        keep(\.ne0, 0, 1e30)
        keep(\.simNe0, 0, 1e30)
        keep(\.hotH, 0.05, 1)
        keep(\.beta0, 0.01, 1e4)
        keep(\.rHigh, 1, 1000)
        keep(\.simRHigh, 1, 1000)
        keep(\.simRLow, 1, 1000)
        keep(\.jet, 0, 10)
        keep(\.spot, 0, 10)
        keep(\.spotR, 2, 100)
        keep(\.pitch, 0, 90)
        keep(\.vert, 0, 1)
        keep(\.hotTurb, 0, 2)
        keep(\.tbRef, 1e6, 1e15)
        keep(\.beam, 0, 100)
        keep(\.tint, 0, 1)
        keep(\.flare, 0, 3)
        keep(\.grain35, 0, 1)
        keep(\.exposure, 0.01, 1000)
        keep(\.glare, 0, 0.5)
        keep(\.sky, 0, 10)
        keep(\.roll, -.pi, .pi)
        if fed.count != 3 || fed.contains(where: { $0 < 0 }) { s.fed = [] }

        return s
    }
}
