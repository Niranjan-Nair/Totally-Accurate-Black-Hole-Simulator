// The installer's one window: what to install, how it is going, and what came of it.
import SwiftUI

@MainActor final class InstallerModel: ObservableObject {
    enum Stage {
        case ready
        case working(String)
        case done(version: String, checked: Bool, removal: String?)
        case failed(String)
    }

    @Published var stage = Stage.ready
    @Published var wallpaper = true
    @Published var removeInstaller = true

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    let folder = Install.usualFolder
    private(set) var removed: Remover?

    func install() {
        guard let carried = Bundle.main.url(forResource: "Apps", withExtension: "zip"),
              let feed = (Bundle.main.object(forInfoDictionaryKey: "TABHSFeed") as? String).flatMap(URL.init(string:)) else {
            stage = .failed("This installer is damaged. Download it again.")
            return
        }

        stage = .working("Starting…")

        Task {
            do {
                let job = Install(apps: wallpaper ? [.simulator, .wallpaper] : [.simulator], folder: folder, carried: carried, version: version, feed: feed)
                let (version, checked) = try await job.run { stage = .working($0) }
                stage = .done(version: version, checked: checked, removal: removeInstaller ? remove() : nil)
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
        let app = folder.appendingPathComponent(Install.App.simulator.file)
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, _ in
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
            VStack(spacing: 14) { content }.frame(maxWidth: .infinity, minHeight: 190, alignment: .top)
        }
        .padding(EdgeInsets(top: 12, leading: 32, bottom: 24, trailing: 32))
        .frame(width: 480)
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .ready:
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Simulator", isOn: .constant(true)).disabled(true)
                option("Live wallpaper", "The black hole as your desktop. Turn it on from the simulator.", $model.wallpaper)
                option("Move this installer to the Trash when done", nil, $model.removeInstaller)
                Text("Installs the latest version in \(model.folder.path).").font(.callout).foregroundStyle(.secondary)
            }

            Button("Install") { model.install() }.keyboardShortcut(.defaultAction).controlSize(.large)

        case .working(let what):
            ProgressView().progressViewStyle(.linear).padding(.top, 36)
            Text(what).foregroundStyle(.secondary)

        case .done(let version, let checked, let removal):
            Label("Version \(version) is installed", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)

            VStack(spacing: 6) {
                if !checked { Text("The latest version couldn't be looked up, so the one in this installer was used.") }
                if let removal { Text(removal) }
            }
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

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

    private func option(_ title: String, _ detail: String?, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            Text(title)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
        }
    }
}
