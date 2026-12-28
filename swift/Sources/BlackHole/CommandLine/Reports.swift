// Reports that need no picture: each prints what it found and ends the program.
import Foundation
import Metal
import KerrPhysics

/// Runs the report the command line asks for, if it asks for one: it ends the program.
func runReportIfAsked() {
    if arguments.contains("--qsed") { printQuasarSpectrum() }
    if arguments.contains("--presets") { printPresets() }
    if arguments.contains("--update") { updateNow() }

    runGasModelCheckIfAsked()
}

/// --update: installs the latest version over this one, if it is newer
private func updateNow() -> Never {
    guard let version = Updates.version else {
        print("This copy has no version, so it can't be updated.")
        exit(1)
    }

    let updates = Updates()
    var started = false

    func wait() { while updates.busy { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) } }

    updates.quit = { started = true }
    print("This is version \(version).")
    updates.look()
    wait()
    print(updates.text)
    guard updates.found else { exit(updates.state == .latest ? 0 : 1) }

    updates.update()
    print(updates.text)
    wait()
    print(started ? "Its installer has started." : updates.text)
    exit(started ? 0 : 1)
}

// --qsed [--kte keV]: the quasar's spectrum, disc and corona (KerrPhysics Corona), for the settings as a still would have them (--look,
// --preset; the supply sets the disc as `sane` does). With no supply, the one that gives the disc its brightness setting.
private func printQuasarSpectrum() -> Never {
    let sup = settings.supply > 0 ? settings.supply : Accretion.supply(forEddington: settings.light, mSun: settings.mass, a: settings.spin, q: settings.charge, j: settings.torque)
    let tq = Date()

    _ = Corona.sed(supply: sup, mSun: settings.mass, a: settings.spin, q: settings.charge, j: settings.torque, kTe: number("--kte", Corona.assumedKTe))
    if Renderer.verbose { print(String(format: "corona solve: %.0f ms", Date().timeIntervalSince(tq) * 1000)) }

    // --lamp h,R_s: a compact corona, a sphere of radius R_s at height h (r_g), instead of the slab
    let lampV = CommandLine.arguments.firstIndex(of: "--lamp").flatMap { i in i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1].split(separator: ",").compactMap { Double($0) } : nil }
    let lamp: (h: Double, rs: Double)? = lampV.flatMap { $0.count == 2 ? (h: $0[0], rs: $0[1]) : nil }

    guard let q = Corona.sed(supply: sup, mSun: settings.mass, a: settings.spin, q: settings.charge, j: settings.torque, kTe: number("--kte", Corona.assumedKTe), lamp: lamp, bending: !CommandLine.arguments.contains("--flatlamp")) else {
        print(String(format: "No thin disc reaches inside %.0f M at %.3g M☉/yr onto %.3g M☉: no disc–corona spectrum (a hot flow isn't modelled here)", Corona.size, sup, settings.mass))
        exit(0)
    }

    print(String(format: "Quasar SED: %.3g M☉, spin %.2f, fed %.3g M☉/yr: L = %.3g erg/s (rings), %.3g L_Edd", settings.mass, settings.spin, sup, q.lDisc, q.eddington))
    print("      ν (Hz)      E (keV)     λ (Å)     ν L_ν (erg/s)")

    var lnu = log10(1e14)

    while lnu <= log10(2.5e20) + 1e-9 {
        let nu = pow(10, lnu), v = nu * q.lnu(nu)

        print(String(format: "  %10.3e  %10.3e  %9.3g   %10.3e", nu, nu * 6.62607e-27 / 1.602176634e-9, 2.998e18 / nu, v))
        lnu += 0.25
    }

    print(String(format: "Corona: f = %.3f of the power (Duras et al. 2020), R_c = %.1f M, amplification A = %.3f", q.fraction, q.radius, q.amplification))
    print(String(format: "  kT_e = %.0f keV (assumed), τ = %.3f (derived), y = %.3f, Γ = %.3f (2–10 keV; ZJM96 formula %.3f), cutoff (1/e) %.0f keV", q.kTe, q.tau, q.y, q.gamma, q.gammaAnalytic, q.eCut))
    print(String(format: "  L_seed %.3g, L_corona %.3g (half seen), reflected %.3g erg/s", q.lSeed, q.lOut, q.lReflected))
    print(String(format: "  L_2keV %.3g erg/s/Hz, L_2500Å %.3g erg/s/Hz, α_ox = %.3f; L(2–10 keV) %.3g erg/s, L_bol/L(2–10) = %.1f", q.l2keV, q.l2500, q.alphaOx, q.l2to10, q.lDisc / q.l2to10))

    let lam = q.eddington, l25 = log10(q.l2500)

    print("Observed relations (not fitted to):")
    print(String(format: "  Γ: Shemmer et al. 2008  0.31 log λ + 2.11 = %.2f;  Brightman et al. 2013  0.32 log λ + 2.27 = %.2f  (slopes ~0.3 checked; intercepts not)", 0.31 * log10(lam) + 2.11, 0.32 * log10(lam) + 2.27))
    print(String(format: "  α_ox: Just et al. 2007  −0.140 log L_2500 + 2.705 = %.3f;  L_2keV: Lusso & Risaliti 2016 (coefficients unchecked: 0.642 is a 2025 fit)  10^(0.642 log L_2500 + 6.965) = %.3g", -0.140 * l25 + 2.705, pow(10, 0.642 * l25 + 6.965)))
    print(String(format: "  L_bol/L(2–10): Duras et al. 2020  %.1f;  cutoff: Ricci et al. 2017/2018 E_c ~ 100–300 keV (median ~200)", 7.51 * (1 + pow(lam / 0.05, 0.61))))
    exit(0)
}

// --presets: what each preset sets, and what its physics then gives (the disc's thickness and opacity, the jets' power)
private func printPresets() -> Never {
    var all = Sources.all.map { ($0.name, Settings().preset($0).0) }

    all.append(("3C 273", Settings().quasar3C273().0))
    all.append(("J0529−4351", Settings().quasarJ0529().0))
    all.append(("Template quasar", Settings().quasarTemplate().0))
    all.append(("Gargantua", Settings().gargantua().0))

    for (n, s) in all {
        print(String(format: "%@: M %.3g, a %.3f, supply %.3g M☉/yr, L/L_Edd %.3g, H/R %.3f, opacity %.1f, edge %.0f M, torque %.2f, flux %.1f (on the hole %.1f)", n, s.mass, s.spin, s.supply, s.light, s.height, s.depth, s.edge, s.torque, s.flux, s.holeFlux))
        if s.supply > 0 { print(String(format: "   jets %.3g erg/s", Jet.power(supply: s.supply, a: s.spin, q: s.charge, flux: s.holeFlux))) }
        if s.hot { print(String(format: "   radio: n_e0 %.3g, β %.1f, R_high %.0f, fed %@ Eddington", s.ne0, s.beta0, s.rHigh, s.fed.first.map { String(format: "%.2g", $0) } ?? "-")) }
    }

    exit(0)
}

/// The 3-D gas models' own checks and benchmarks (MHD3D.swift, MHDDisc.swift)
private func runGasModelCheckIfAsked() {
    if arguments.contains("--mriturb") {
        MHDBox.turbulence(dev: MTLCreateSystemDefaultDevice()!, orbits: number("--orbits", 30))
        exit(0)
    }

    if arguments.contains("--mribench") {
        MHDBox.bench(dev: MTLCreateSystemDefaultDevice()!)
        exit(0)
    }

    if arguments.contains("--mriticks") {
        MHDDisc.ticks(dev: MTLCreateSystemDefaultDevice()!)
        exit(0)
    }

    if arguments.contains("--grtest") {
        GRMHDTests.run()
        exit(0)
    }

    if let path = option("--grpack"), let to = option("--to"), let g = GRMHD.load(URL(fileURLWithPath: path), dev: MTLCreateSystemDefaultDevice()!) {   // a saved gas, packed to ship
        try? g.packed().write(to: URL(fileURLWithPath: to))
        exit(0)
    }

    if let path = option("--grpackcheck") {
        GRMHDTests.packing(path)
        exit(0)
    }

    if let path = option("--grgrain") {
        GRMHDTests.grain(path)
        exit(0)
    }

    if let path = option("--grrun") {
        GRMHDTests.long(path)
        exit(0)
    }

    if arguments.contains("--mridiscbench") {
        MHDDisc.bench(dev: MTLCreateSystemDefaultDevice()!)
        exit(0)
    }

    if arguments.contains("--mridiscturb") {
        MHDDisc.turbulence(dev: MTLCreateSystemDefaultDevice()!, orbits: number("--orbits", 8))
        exit(0)
    }

    if arguments.contains("--mridisc") {
        MHDDisc.test(dev: MTLCreateSystemDefaultDevice()!)
        exit(0)
    }

    if arguments.contains("--mritest") {   // (the 3-D gas's check: MHD3D.swift)
        MHDBox.test(dev: MTLCreateSystemDefaultDevice()!)
        exit(0)
    }

    if arguments.contains("--statecheck"), let dev = MTLCreateSystemDefaultDevice() {   // (the 3-D gas's saved state: written and read back the same)
        let a = MHDDisc.forApp(dev: dev)!

        a.advance(by: (MHDDisc.warmOrbits + 0.1) * 2 * Double.pi / MHDDisc.omega(10))
        a.saveState()

        let b = MHDDisc.forApp(dev: dev)!, ok = b.loadState(), N = a.n.0 * a.n.1 * a.n.2
        var diff: Float = 0

        for i in 0..<N {
            let d = a.cells[i] - b.cells[i]
            diff = max(diff, (d * d).sum())
        }

        print("statecheck: saved \(a.saved), loaded \(ok), t \(a.t) vs \(b.t), warm \(b.warm), max cell difference² \(diff), file \(a.stateURL?.lastPathComponent ?? "-")")
        exit(0)
    }
}
