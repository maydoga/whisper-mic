import Cocoa

/// Hulpje is a menu bar app that collects the small macOS conveniences worth having:
/// dictation, window tiling, a tidier menu bar, a Mac that stays awake. Each of those is a `Feature`; this
/// delegate owns the status item and hands the menu around.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!

    private lazy var dictation = DictationFeature(refresh: { [weak self] in self?.updateIcon() })
    private lazy var windows = WindowFeature()
    private lazy var menuBar = MenuBarFeature()
    private lazy var keepAwake = KeepAwakeFeature(refresh: { [weak self] in self?.updateIcon() })

    /// Order here is the order in the menu, after Keep Awake, which always comes first.
    private lazy var features: [Feature] = [keepAwake, dictation, windows, menuBar]

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Fires the system Accessibility prompt on first launch; no-op afterwards.
        Accessibility.request()
        setupStatusItem()
        features.forEach { $0.start() }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        // Items carry their own enabled state; AppKit would otherwise recompute it.
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
    }

    /// Hulpje's microphone, with Keep Awake's cup beside it while the Mac is held awake.
    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let parts = [dictation.statusSymbol, keepAwake.menuBarSymbol]
            .compactMap { $0 }
            .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(config) }
        button.image = Self.sideBySide(parts)
        button.setAccessibilityLabel(keepAwake.menuBarSymbol == nil ? "Hulpje" : "Hulpje, Keep Awake on")
    }

    /// One template image of several symbols in a row, so the menu bar tints them as one.
    private static func sideBySide(_ parts: [NSImage], gap: CGFloat = 5) -> NSImage? {
        guard parts.count > 1 else { return parts.first }
        let width = parts.map(\.size.width).reduce(0, +) + gap * CGFloat(parts.count - 1)
        let height = parts.map(\.size.height).max() ?? 0
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for part in parts {
                part.draw(in: NSRect(x: x, y: (height - part.size.height) / 2, width: part.size.width, height: part.size.height))
                x += part.size.width + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Fills the menu the moment it opens, so everything in it is live. Replacing the
    /// menu object here instead would only show up on the next open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        keepAwake.addMenuItems(to: menu)
        menu.addItem(NSMenuItem.separator())

        menu.addCaption(dictation.statusLine)

        if !Accessibility.isTrusted {
            menu.addItem(NSMenuItem.separator())
            menu.addItem("⚠ Grant Accessibility Access…", target: self, action: #selector(openAccessibilitySettings))
        }

        menu.addItem(NSMenuItem.separator())
        for feature in features where feature !== keepAwake {
            feature.addMenuItems(to: menu)
        }

        menu.addItem(NSMenuItem.separator())
        menu.addItem(
            "Launch at Login",
            target: self,
            action: #selector(toggleLaunchAtLogin),
            state: LaunchAtLoginHelper.isEnabled ? .on : .off
        )
        menu.addItem("Quit Hulpje", target: self, action: #selector(quitApp), keyEquivalent: "q", modifiers: [.command])

        updateIcon()
    }

    @objc private func openAccessibilitySettings() {
        Accessibility.openSettings()
    }

    @objc private func toggleLaunchAtLogin() {
        LaunchAtLoginHelper.toggle()
    }

    @objc private func quitApp() {
        features.forEach { $0.stop() }
        NSApplication.shared.terminate(nil)
    }
}

@main
enum HulpjeEntry {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
