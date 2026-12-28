// What can be done from a button, a menu and a key alike, and the black holes that can be loaded: the same in every version of the app.
import Foundation
import KerrPhysics

enum Action: String, CaseIterable {
    case pause, fall, sling, apple, reset
    var label: String { ["pause": "Pause Disc", "fall": "Fall In", "sling": "Slingshot", "apple": "Drop Apple", "reset": "Reset View"][rawValue]! }
    var key: String { ["pause": "Space", "fall": "F", "sling": "G", "apple": "Q", "reset": "R"][rawValue]! }
    var help: String {
        ["pause": "Freezes the gas; you can still move around it", "fall": "Lets go: a free fall from here, through the horizon",
         "sling": "The manoeuvre from Interstellar, as a real free fall past the hole", "reset": "Goes back to the starting view",
         "apple": "Lets go of an apple from where you are. Its fall, and how its light reaches you, are exact. Its size is not: it is drawn vastly bigger than an apple. Tides tear it apart near holes of up to a few hundred Suns; nothing heats or slows it"][rawValue]!
    }
}

/// A black hole that comes with the app: the settings it takes, over those there are, and where it is seen from. (Real ones with what is
/// measured of them, the two the Event Horizon Telescope imaged as its radio picture: Settings/Presets.swift)
struct Preset {
    let name: String, help: String, make: (Settings) -> (Settings, Flight)

    static let all: [(title: String, items: [Preset])] = [
        ("As Measured", Sources.all.map { src in Preset(name: src.name, help: src.blurb) { $0.preset(src) } }
            + [Preset(name: "3C 273", help: "The first quasar found: 2.6×10⁸ Suns (GRAVITY 2018), fed as its measured light requires, seen 12° from its axis") { $0.quasar3C273() },
               Preset(name: "J0529−4351", help: "The most luminous quasar known, at z = 4: 7.9×10⁸ Suns (GRAVITY+ 2026), fed 361 Suns a year, far past its Eddington limit, seen 33° from its axis") { $0.quasarJ0529() }]),
        ("Models", [Preset(name: "Template Quasar", help: "A 10⁹-Sun hole spinning at 0.9, fed 5 Suns a year, gas out to 1000 M, with magnetic flux: its jets and its disc") { $0.quasarTemplate() },
                    Preset(name: "Gargantua (Interstellar)", help: "A real black hole with Gargantua's parameters: 10⁸ Suns, spinning near the limit, an anemic thin disc, 4500 K at its hottest, with the Doppler and gravitational shifts the film left out") { $0.gargantua() }])]
}
