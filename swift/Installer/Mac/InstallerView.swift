// The installer's one window: what it found, what to install, how it is going, and what came of it.
import SwiftUI

@MainActor final class InstallerModel: ObservableObject {
    enum Stage {
        case looking, ready
        case working(String)
        case done(version: String, removal: String?)
        case failed(String)
    }

    /// What there is to do, from the version in place and the newest to be had
    enum Offer: Equatable {
        case install, update(from: String), same, older(than: String)
    }

    @Published var stage = Stage.looking
    @Published var wallpaper = true
    @Published var removeInstaller = true

    let version: String        // what this installer carries
    let folder: URL
    let unattended: Bool       // started by the app to update it: it asks nothing, and opens the app again
    private(set) var there: [App: String] = [:]
    private(set) var elsewhere: [URL] = []
    private(set) var latest: Release?
    private(set) var removed: Remover?

    init(version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0", arguments: [String] = CommandLine.arguments) {
        self.version = version

        // --update FOLDER: the app in that folder, and its wallpaper if it is there too
        if let i = arguments.firstIndex(of: "--update"), i + 1 < arguments.count {
            folder = URL(fileURLWithPath: arguments[i + 1])
            unattended = true
        } else {
            folder = Install.usualFolder()
            unattended = false
        }
    }

    /// the newest version to be had: GitHub's, or the one carried
    var newest: String { latest.map { Release.isNewer($0.version, than: version) ? $0.version : version } ?? version }

    var offer: Offer {
        guard let mine = there[.simulator] else { return .install }
        if Release.isNewer(mine, than: newest) { return .older(than: mine) }

        return there.values.first { Release.isNewer(newest, than: $0) }.map { .update(from: $0) } ?? .same
    }

    /// Sees what is there already
    func prepare() {
        for app in App.allCases { there[app] = app.version(in: folder) }
        elsewhere = unattended ? [] : Install.elsewhere(than: folder)
        wallpaper = there[.wallpaper] != nil || there[.simulator] == nil   // (as it was, if the simulator is there)
    }

    func look() async {
        prepare()
        latest = try? await Release.latest(URL(string: ProcessInfo.processInfo.environment["BH_FEED"] ?? Release.feed)!)
        stage = .ready
        if unattended { install() }
    }

    func install() {
        guard let carried = Bundle.main.url(forResource: "Apps", withExtension: "zip") else {
            stage = .failed("This installer is damaged. Download it again.")
            return
        }

        stage = .working("Starting…")

        Task {
            do {
                let job = Install(folder: folder, carried: carried, version: version)
                let version = try await job.run(wallpaper ? [.simulator, .wallpaper] : [.simulator], latest: latest) { stage = .working($0) }

                // (no longer working, or it would refuse to quit)
                stage = .done(version: version, removal: removeInstaller && !unattended ? remove() : nil)

                if unattended {
                    Remover.deleteCopy()
                    open()
                }
            } catch { stage = .failed(error.localizedDescription) }
        }
    }

    private func remove() -> String {
        guard let found = Remover.find() else { return "The installer couldn't be found. You can delete it yourself." }

        do {
            try found.trash()
            removed = found
            return "The installer is in the Trash."
        } catch { return "The installer couldn't be moved to the Trash. You can delete it yourself." }
    }

    func open() {
        NSWorkspace.shared.openApplication(at: folder.appendingPathComponent(App.simulator.file), configuration: .init()) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

struct InstallerView: View {
    @ObservedObject var model: InstallerModel

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Totally Accurate Black Hole Simulator").font(.title2.bold())
            VStack(spacing: 14) { content }.frame(maxWidth: .infinity, minHeight: 210, alignment: .top)
        }
        .padding(EdgeInsets(top: 12, leading: 32, bottom: 24, trailing: 32))
        .frame(width: 480)
    }

    private var place: String { (model.folder.path as NSString).abbreviatingWithTildeInPath }

    private var summary: String {
        switch model.offer {
        case .install: return "Installs version \(model.newest) in \(place)."
        case .update(let from): return "Updates version \(from) in \(place) to \(model.newest). Your settings stay."
        case .same: return model.latest == nil ? "Version \(model.newest) is already in \(place)." : "The latest version, \(model.newest), is already in \(place)."
        case .older(let mine): return "Version \(mine) in \(place) is newer than this one, \(model.newest)."
        }
    }

    private var button: String {
        switch model.offer {
        case .install: return "Install"
        case .update: return "Update"
        case .same: return model.wallpaper && model.there[.wallpaper] == nil ? "Add Wallpaper" : "Reinstall"
        case .older: return "Replace with \(model.newest)"
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .looking: progress("Looking for the latest version…")
        case .working(let what): progress(what)

        case .ready:
            Text(summary).multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 10) {
                option("Live wallpaper", "The black hole as your desktop. Turn it on from the simulator.", $model.wallpaper)
                    .disabled(model.there[.wallpaper] != nil)   // (the two are kept at the same version)
                option("Move this installer to the Trash when done", nil, $model.removeInstaller)
            }

            VStack(spacing: 4) {
                if model.latest == nil { Text("The latest version couldn't be looked up, so this is the one in the installer.") }
                if let other = model.elsewhere.first { Text("There is another copy in \((other.path as NSString).abbreviatingWithTildeInPath). It is left as it is.") }
            }
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

            HStack {
                switch model.offer {
                case .install, .update:
                    Button(button) { model.install() }.keyboardShortcut(.defaultAction)
                case .same, .older:
                    Button(button) { model.install() }
                    Button("Open Simulator") { model.open() }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)

        case .done(let version, let removal):
            Label("Version \(version) is installed", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            if let removal { Text(removal).font(.callout).foregroundStyle(.secondary) }

            HStack {
                Button("Close") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                Button("Open Simulator") { model.open() }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large).padding(.top, 8)

        case .failed(let why):
            Label("It couldn't be installed", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Text(why).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { model.stage = .ready }.keyboardShortcut(.defaultAction).controlSize(.large)
        }
    }

    private func progress(_ what: String) -> some View {
        VStack(spacing: 14) {
            ProgressView().progressViewStyle(.linear)
            Text(what).foregroundStyle(.secondary)
        }
        .padding(.top, 36)
    }

    private func option(_ title: String, _ detail: String?, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            Text(title)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
        }
    }
}
