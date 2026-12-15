// Reading the command line: `--name value` options and `--name` flags.
import Foundation

let arguments = CommandLine.arguments

/// The value after `name`, if it is there
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}

/// The number after `name`, or `fallback` if it isn't there or isn't a number
func number(_ name: String, _ fallback: Double) -> Double { option(name).flatMap(Double.init) ?? fallback }

/// Prints the message and ends the program with an error
func fail(_ message: String) -> Never {
    fputs(message + "\n", stderr)
    exit(1)
}
