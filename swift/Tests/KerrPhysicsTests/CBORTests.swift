import XCTest
@testable import KerrPhysics

final class CBORTests: XCTestCase {
    private func hex(_ s: String) -> [UInt8] { stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! } }

    /// RFC 8949, appendix A
    func testExamplesFromTheStandard() throws {
        let cases: [(CBOR, String)] = [(.int(0), "00"), (.int(23), "17"), (.int(24), "1818"), (.int(1000), "1903e8"), (.int(1000000000000), "1b000000e8d4a51000"), (.int(-1), "20"), (.int(-1000), "3903e7"),
            (.double(0), "f90000"), (.double(-0.0), "f98000"), (.double(1), "f93c00"), (.double(1.1), "fb3ff199999999999a"), (.double(1.5), "f93e00"), (.double(65504), "f97bff"), (.double(100000), "fa47c35000"),
            (.double(3.4028234663852886e+38), "fa7f7fffff"), (.double(1e300), "fb7e37e43c8800759c"), (.double(5.960464477539063e-8), "f90001"), (.double(0.00006103515625), "f90400"), (.double(-4), "f9c400"), (.double(-4.1), "fbc010666666666666"),
            (.bool(false), "f4"), (.bool(true), "f5"), (.null, "f6"), (.text(""), "60"), (.text("IETF"), "6449455446"), (.text("\u{6c34}"), "63e6b0b4"),
            (.array([.int(1), .array([.int(2), .int(3)])]), "8201820203"), (.map(["a": .int(1), "b": .array([.int(2), .int(3)])]), "a26161016162820203")]

        for (v, h) in cases {
            XCTAssertEqual(v.bytes, hex(h), h)
            XCTAssertEqual(try CBOR(hex(h)), v, h)
        }
    }

    func testEveryHalfSurvives() throws {
        for h in UInt16.min...UInt16.max where h & 0x7C00 != 0x7C00 { XCTAssertEqual(CBOR.half(Float(CBOR.wide(h))), h) }
    }

    func testDoublesComeBackExactly() throws {
        var g = SystemRandomNumberGenerator()

        for _ in 0..<20000 {
            let x = Double(bitPattern: g.next())
            if x.isFinite { XCTAssertEqual(try CBOR(CBOR.double(x).bytes), .double(x)) }
        }
    }

    /// Cut short, or with bytes changed: an error or another value, never a crash
    func testDamagedFiles() {
        let good = CBOR.map(["name": .text("Gargantua"), "a": .array([.double(0.998), .bool(true)]), "n": .int(70000)]).bytes
        for n in 0..<good.count { XCTAssertThrowsError(try CBOR(Array(good.prefix(n)))) }

        XCTAssertThrowsError(try CBOR(good + [0]))

        for i in good.indices {
            for v in UInt8.min...UInt8.max {
                var b = good

                b[i] = v
                _ = try? CBOR(b)
            }
        }
        for s in ["9bffffffffffffffff", "7b7fffffffffffffff61", "bbffffffffffffffff", "5f", "ff", String(repeating: "81", count: 5000)] { XCTAssertThrowsError(try CBOR(hex(s))) }
    }
}
