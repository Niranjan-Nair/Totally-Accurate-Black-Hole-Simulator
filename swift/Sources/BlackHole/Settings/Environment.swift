// Switches read from the environment (BH_…): for measuring and for research, never needed to run the app.
// The common ones are listed in docs/command-line.md; each is explained where it is read.
import Foundation

enum Env {
    private static let values = ProcessInfo.processInfo.environment

    /// Whether the variable is set at all
    static func isSet(_ name: String) -> Bool { values[name] != nil }
    static func string(_ name: String) -> String? { values[name] }
    static func double(_ name: String) -> Double? { values[name].flatMap(Double.init) }
    static func int(_ name: String) -> Int? { values[name].flatMap(Int.init) }
}
