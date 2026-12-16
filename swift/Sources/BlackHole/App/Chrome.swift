// The window round the picture: where the panel sits, the toolbar, the menus, the readout and the list of shortcuts.
import SwiftUI
import AppKit

/// What can be done from the toolbar, the Simulation menu and a key alike
enum Action: String, CaseIterable {
    case pause, fall, sling, apple, reset
    var label: String { ["pause": "Pause Disc", "fall": "Fall In", "sling": "Slingshot", "apple": "Drop Apple", "reset": "Reset View"][rawValue]! }
    var symbol: String { ["pause": "pause.fill", "fall": "arrow.down.to.line", "sling": "arrow.uturn.up", "apple": "", "reset": "arrow.counterclockwise"][rawValue]! }
    var image: NSImage? { self == .apple ? Action.fruit : NSImage(systemSymbolName: symbol, accessibilityDescription: label) }

    /// (the system has no picture of one)
    private static let fruit: NSImage = {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let b = NSBezierPath()
            b.lineWidth = 1.4
            b.lineCapStyle = .round
            b.lineJoinStyle = .round
            b.move(to: NSPoint(x: 9, y: 11.6))
            b.curve(to: NSPoint(x: 2.6, y: 8), controlPoint1: NSPoint(x: 6.2, y: 13.6), controlPoint2: NSPoint(x: 2.6, y: 12.2))
            b.curve(to: NSPoint(x: 9, y: 2), controlPoint1: NSPoint(x: 2.6, y: 3.6), controlPoint2: NSPoint(x: 6.2, y: 0.4))
            b.curve(to: NSPoint(x: 15.4, y: 8), controlPoint1: NSPoint(x: 11.8, y: 0.4), controlPoint2: NSPoint(x: 15.4, y: 3.6))
            b.curve(to: NSPoint(x: 9, y: 11.6), controlPoint1: NSPoint(x: 15.4, y: 12.2), controlPoint2: NSPoint(x: 11.8, y: 13.6))
            b.close()
            b.move(to: NSPoint(x: 9, y: 11.6))
            b.curve(to: NSPoint(x: 11.6, y: 16.4), controlPoint1: NSPoint(x: 9, y: 14), controlPoint2: NSPoint(x: 9.8, y: 15.8))
            NSColor.black.setStroke()
            b.stroke()
            return true
        }

        i.isTemplate = true
        i.accessibilityDescription = "Drop Apple"
        return i
    }()

    var key: String { ["pause": "Space", "fall": "F", "sling": "G", "apple": "Q", "reset": "R"][rawValue]! }
    var code: UInt16 { ["pause": 49, "fall": 3, "sling": 5, "apple": 12, "reset": 15][rawValue]! }
    var help: String {
        ["pause": "Freezes the gas; you can still move around it", "fall": "Lets go: a free fall from here, through the horizon",
         "sling": "The manoeuvre from Interstellar, as a real free fall past the hole", "reset": "Goes back to the starting view",
         "apple": "Lets go of an apple from where you are. Its fall, and how its light reaches you, are exact. Its size is not: it is drawn vastly bigger than an apple. Tides tear it apart near holes of up to a few hundred Suns; nothing heats or slows it"][rawValue]!
    }
}

/// The picture, with the panel beside it rather than over it
final class RootView: NSView {
    static let width = 336.0
    let view: NSView, side: NSView, model: AppModel

    init(_ v: NSView, _ c: AppModel) {
        view = v
        model = c

        let h = NSHostingView(rootView: InspectorView(m: c))

        h.sizingOptions = []
        side = h

        super.init(frame: v.frame)
        addSubview(v)
        addSubview(h)
        arrange()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resizeSubviews(withOldSize s: NSSize) { arrange() }

    func arrange() {
        let w = model.inspector ? RootView.width : 0

        side.isHidden = w == 0
        side.frame = NSRect(x: bounds.maxX - RootView.width, y: 0, width: RootView.width, height: bounds.height)
        view.frame = NSRect(x: 0, y: 0, width: bounds.width - w, height: bounds.height)
    }
}

/// A small table over the picture, bottom left: names dim, values bright
final class Readout: NSView {
    private let label = NSTextField(labelWithString: "")
    private var shown: ([Fact], Bool) = ([], false)

    init(in v: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.55).cgColor
        layer?.cornerRadius = 8
        isHidden = true
        label.maximumNumberOfLines = 0
        for x in [self, label] { x.translatesAutoresizingMaskIntoConstraints = false }

        addSubview(label)
        v.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14), bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 9), label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 256)])   // (so that it doesn't change size as the numbers do)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }   // (dragging over it still turns the camera)

    func show(_ f: [Fact], hint: Bool) {
        if f == shown.0 && hint == shown.1 { return }

        shown = (f, hint)
        isHidden = f.isEmpty

        let p = NSMutableParagraphStyle()

        p.tabStops = [NSTextTab(textAlignment: .left, location: 96)]
        p.lineSpacing = 3

        let t = NSMutableAttributedString(), font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        func add(_ s: String, _ white: Double, _ f: NSFont) { t.append(NSAttributedString(string: s, attributes: [.foregroundColor: NSColor(white: 1, alpha: white), .font: f, .paragraphStyle: p])) }

        for (i, x) in f.enumerated() {
            add((i > 0 ? "\n" : "") + x.name + "\t", 0.6, font)
            add(x.value, 0.95, font)
        }

        if hint {
            add("\n\n", 0, .systemFont(ofSize: 4))
            add("H  hide      ?  shortcuts", 0.45, .systemFont(ofSize: 11))
        }

        label.attributedStringValue = t
    }
}

/// Every key, over the picture
struct Shortcuts: View {
    let close: () -> Void
    private static let groups: [(String, [(String, String)])] = [
        ("Move", [("W A S D", "Fly"), ("Arrows", "Look around"), ("Drag", "Look around"), ("Shift", "Fly faster")]),
        ("Simulation", Action.allCases.map { ($0.key, $0.label) }),
        ("Window", [("I", "Show or hide the inspector"), ("H", "Show or hide the readout"), ("?", "Show or hide this list"), ("⌘O  ⌘E", "Open or export a black hole"), ("⌃⌘F", "Full screen")])]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Keyboard Shortcuts").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("Close")
            }

            ForEach(Shortcuts.groups, id: \.0) { g in
                VStack(alignment: .leading, spacing: 6) {
                    Text(g.0).font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                    ForEach(g.1.indices, id: \.self) { i in
                        HStack(spacing: 12) {
                            Text(g.1[i].0).font(.system(size: 11, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.12))).frame(width: 76, alignment: .leading)
                            Text(g.1[i].1)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }.font(.system(size: 12)).padding(18).frame(width: 320).background(Color(white: 0.1).opacity(0.96)).clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.12)))
    }
}

/// The toolbar and the menus, and the keys that do the same
final class Chrome: NSObject, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {
    private let model: AppModel, viewport: Viewport, window: NSWindow, root: RootView
    private var list: NSView?, pauseItem: NSToolbarItem?, wasPaused = false

    init(_ c: AppModel, _ v: Viewport, _ w: NSWindow, _ r: RootView) {
        model = c
        viewport = v
        window = w
        root = r
        super.init()

        let t = NSToolbar(identifier: "Main")

        t.delegate = self
        t.displayMode = .iconAndLabel
        t.allowsUserCustomization = false

        w.toolbar = t
        w.toolbarStyle = .unified
        w.titleVisibility = .hidden
        menus()
    }

    // ── what they do ──
    func run(_ a: Action) {
        switch a {
        case .pause: viewport.paused.toggle()
        case .apple: if !settings.hot { viewport.dropApple() }
        default: model.press(a.code)   // (the camera takes these with its own keys, at the next frame)
        }
    }

    func key(_ code: UInt16) {
        switch code {
        case 49: run(.pause)
        case 12: run(.apple)
        case 4: readout()
        case 34: inspector()
        case 44: shortcuts()
        case 53: if list != nil { shortcuts() }
        default: break   // (F, G, R and the flying keys: SpaceView.input)
        }
    }

    @objc func inspector() {
        model.inspector.toggle()
        root.arrange()
        model.focus()
    }
    @objc func readout() { model.readout.toggle() }
    @objc func lookForUpdate() {
        model.tab = .render
        showSettings()
        model.updates.look()
    }
    @objc func showSettings() { if !model.inspector { inspector() } }

    @objc func shortcuts() {
        if let l = list {
            l.removeFromSuperview()
            list = nil
            model.focus()
            return
        }

        let h = NSHostingView(rootView: Shortcuts { [unowned self] in shortcuts() })

        h.translatesAutoresizingMaskIntoConstraints = false

        root.view.addSubview(h)
        list = h
        NSLayoutConstraint.activate([h.centerXAnchor.constraint(equalTo: root.view.centerXAnchor), h.centerYAnchor.constraint(equalTo: root.view.centerYAnchor)])
    }
    @objc func open() { model.askOpen() }
    @objc func export() { model.askExport() }

    @objc func save() {
        model.add()
        model.tab = .wallpaper
        showSettings()
    }

    @objc func act(_ s: Any) {
        let id = (s as? NSToolbarItem)?.itemIdentifier.rawValue ?? (s as? NSMenuItem)?.representedObject as? String
        if let a = id.flatMap(Action.init) { run(a) }
    }
    @objc func load(_ m: NSMenuItem) { (m.representedObject as? AppModel.Preset)?.run(model) }

    /// every frame: the pause button says what it would do
    func follow() {
        guard viewport.paused != wasPaused, let p = pauseItem else { return }

        wasPaused = viewport.paused
        p.label = wasPaused ? "Resume Disc" : Action.pause.label
        p.image = NSImage(systemSymbolName: wasPaused ? "play.fill" : Action.pause.symbol, accessibilityDescription: p.label)
    }

    // ── what is available ──
    private func can(_ s: Selector?, _ id: String?) -> Bool {
        if s == #selector(save) { return viewport.flight.mode == .free && model.editing == nil }

        return id == Action.apple.rawValue ? !settings.hot : true
    }
    func validateToolbarItem(_ i: NSToolbarItem) -> Bool { can(i.action, i.itemIdentifier.rawValue) }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(inspector) { i.title = model.inspector ? "Hide Inspector" : "Show Inspector" }
        if i.action == #selector(readout) { i.title = model.readout ? "Hide Readout" : "Show Readout" }
        if i.representedObject as? String == Action.pause.rawValue { i.title = viewport.paused ? "Resume Disc" : Action.pause.label }

        return can(i.action, i.representedObject as? String)
    }

    // ── the toolbar ──
    private static let presets = NSToolbarItem.Identifier("presets"), saving = NSToolbarItem.Identifier("save"), keys = NSToolbarItem.Identifier("keys"), side = NSToolbarItem.Identifier("inspector")

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Chrome.presets, .flexibleSpace] + Action.allCases.map { NSToolbarItem.Identifier($0.rawValue) } + [.flexibleSpace, Chrome.saving, Chrome.keys, Chrome.side]
    }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }

    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        func make(_ i: NSToolbarItem, _ label: String, _ symbol: String, _ help: String, _ s: Selector?) -> NSToolbarItem {
            i.label = label
            i.paletteLabel = label
            i.toolTip = help
            i.target = self
            i.action = s
            i.isBordered = true
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            return i
        }

        if id == Chrome.presets {
            let i = NSMenuToolbarItem(itemIdentifier: id)

            i.menu = presetMenu()
            i.showsIndicator = true
            return make(i, "Black Holes", "scope", "Real black holes as measured, template quasars, and Interstellar's Gargantua", nil)
        }

        let i = NSToolbarItem(itemIdentifier: id)
        if id == Chrome.saving { return make(i, "Save View", "photo.badge.plus", "Saves this view and its settings as a wallpaper, and selects it", #selector(save)) }
        if id == Chrome.keys { return make(i, "Shortcuts", "keyboard", "Every key (?)", #selector(shortcuts)) }
        if id == Chrome.side { return make(i, "Inspector", "sidebar.right", "Shows or hides the settings (I)", #selector(inspector)) }
        guard let a = Action(rawValue: id.rawValue) else { return nil }
        if a == .pause { pauseItem = i }

        _ = make(i, a.label, a.symbol, "\(a.help) (\(a.key))", #selector(act))
        i.image = a.image
        return i
    }

    // ── the menus ──
    private func presetMenu() -> NSMenu {
        let m = NSMenu(title: "Black Holes")
        m.autoenablesItems = false

        for (n, group) in AppModel.presets.enumerated() {
            if n > 0 { m.addItem(.separator()) }

            m.addItem(.sectionHeader(title: group.title))

            for p in group.items {
                let i = m.addItem(withTitle: p.name, action: #selector(load), keyEquivalent: "")

                i.target = self
                i.representedObject = p
                i.toolTip = p.help
            }
        }

        return m
    }

    private func menus() {
        let bar = NSMenu()

        func menu(_ title: String, _ m: NSMenu? = nil) -> NSMenu {
            let m = m ?? NSMenu(title: title), i = NSMenuItem(title: title, action: nil, keyEquivalent: "")

            i.submenu = m
            bar.addItem(i)
            return m
        }

        @discardableResult func add(_ m: NSMenu, _ title: String, _ s: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, mine: Bool = false, badge: String? = nil) -> NSMenuItem {
            let i = m.addItem(withTitle: title, action: s, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            if mine { i.target = self }
            if let badge { i.badge = NSMenuItemBadge(string: badge) }   // (a plain key as the shortcut itself would be taken from the text fields)

            return i
        }

        let a = menu("Totally Accurate Black Hole Simulator")

        add(a, "About Totally Accurate Black Hole Simulator", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        add(a, "Check for Updates…", #selector(lookForUpdate), mine: true)
        a.addItem(.separator())
        add(a, "Settings…", #selector(showSettings), ",", mine: true)
        a.addItem(.separator())
        add(a, "Hide Totally Accurate Black Hole Simulator", #selector(NSApplication.hide(_:)), "h")
        add(a, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(a, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        a.addItem(.separator())
        add(a, "Quit Totally Accurate Black Hole Simulator", #selector(NSApplication.terminate(_:)), "q")

        let f = menu("File")

        add(f, "Open Black Hole…", #selector(open), "o", mine: true)
        add(f, "Export Black Hole…", #selector(export), "e", mine: true)
        f.addItem(.separator())
        add(f, "Save View as Wallpaper", #selector(save), "s", mine: true)
        f.addItem(.separator())
        add(f, "Close Window", #selector(NSWindow.performClose(_:)), "w")

        let e = menu("Edit")

        add(e, "Cut", #selector(NSText.cut(_:)), "x")
        add(e, "Copy", #selector(NSText.copy(_:)), "c")
        add(e, "Paste", #selector(NSText.paste(_:)), "v")
        add(e, "Select All", #selector(NSText.selectAll(_:)), "a")
        _ = menu("Black Holes", presetMenu())

        let s = menu("Simulation")

        for x in Action.allCases {
            let i = add(s, x.label, #selector(act), mine: true, badge: x.key)

            i.representedObject = x.rawValue
            i.toolTip = x.help
        }

        let v = menu("View")

        add(v, "Hide Inspector", #selector(inspector), "i", [.command, .option], mine: true)
        add(v, "Hide Readout", #selector(readout), mine: true, badge: "H")
        v.addItem(.separator())
        add(v, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let w = menu("Window")

        add(w, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(w, "Zoom", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = w

        let h = menu("Help")

        add(h, "Keyboard Shortcuts", #selector(shortcuts), mine: true, badge: "?")
        NSApp.helpMenu = h
        NSApp.mainMenu = bar
    }
}
