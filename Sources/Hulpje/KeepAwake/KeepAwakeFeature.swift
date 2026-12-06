import AppKit
import IOKit
import IOKit.pwr_mgt

/// Keeps the Mac awake, all the way: no idle sleep, no display sleep, and no sleep when
/// the lid closes. No duration. On stays on, across restarts, until it is switched off
/// in the menu.
///
/// Two layers do the work.
///
/// Power assertions, the ones `caffeinate -dis` takes, stop idle sleep and keep the
/// display, the screen saver and the lock that follows it away. They do nothing against
/// the lid: closing it is a forced sleep that no assertion holds back. That gap is why
/// the Mac kept sleeping in the bag.
///
/// The lid takes the kernel's own off switch, `pmset -a disablesleep 1`. With it on, the
/// kernel refuses every sleep: lid, Apple menu, power button. The log then says
/// "System sleep prevented by kPMUserDisabledAllSleep". It needs root, which comes from a
/// sudoers rule that allows exactly this command and nothing else. Amphetamine's
/// PowerProtect installed one; when that is gone, Hulpje asks for the password once and
/// installs its own as `/etc/sudoers.d/hulpje`.
///
/// The switch is a system setting that anything can flip back (Amphetamine turns it off
/// when it quits), so a guard reads the kernel's actual state every few seconds and puts
/// it back. Quitting Hulpje leaves the switch on; only the menu toggle turns it off.
///
/// The state is visible without opening anything: while the Mac is held awake a cup
/// stands next to Hulpje's icon in the menu bar, and a warning sign when the lid would
/// still put it to sleep.
@MainActor
final class KeepAwakeFeature: NSObject, Feature {
    let name = "KeepAwake"

    enum Status {
        /// Switched off in the menu: the Mac sleeps as usual.
        case off
        /// Switched on, and the kernel refuses every sleep, lid included.
        case awake
        /// Switched on, but the kernel's switch is not set (yet): the lid still sleeps.
        case lidSleeps
    }

    private static let assertionTypes = [
        kIOPMAssertionTypePreventUserIdleDisplaySleep,
        kIOPMAssertionTypePreventUserIdleSystemSleep,
        kIOPMAssertionTypePreventSystemSleep,
    ]

    /// How often the guard checks the kernel. Reading it is one registry lookup, so this
    /// can be short: it is the longest the lid stays unguarded after something resets it.
    private static let guardInterval: TimeInterval = 2

    private var assertionIDs: [IOPMAssertionID] = []
    private var guardTimer: Timer?
    private var isSwitching = false
    private var isAskingForPassword = false
    private var hasAskedForPassword = false

    /// Redraws the menu bar icon. Called only when `status` changes.
    private let refresh: () -> Void
    private var publishedStatus: Status?

    init(refresh: @escaping () -> Void) {
        self.refresh = refresh
        super.init()
    }

    var isEnabled: Bool {
        get { isEnabledByDefault }
        set {
            setEnabled(newValue)
            // Only an explicit switch-off gives the lid back. stop() alone (Quit Hulpje)
            // leaves the Mac awake.
            if !newValue { setSleepDisabled(false) }
            publish()
        }
    }

    var status: Status {
        guard isEnabled else { return .off }
        return Self.isSleepDisabledInKernel ? .awake : .lidSleeps
    }

    /// The symbol next to Hulpje's own in the menu bar; nil while switched off.
    var menuBarSymbol: String? {
        switch status {
        case .off: return nil
        case .awake: return "cup.and.saucer.fill"
        case .lidSleeps: return "exclamationmark.triangle.fill"
        }
    }

    private func publish() {
        let current = status
        guard current != publishedStatus else { return }
        publishedStatus = current
        refresh()
    }

    func start() {
        guard isEnabled else { return }
        takeAssertions()
        if guardTimer == nil {
            let timer = Timer(timeInterval: Self.guardInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.enforce() }
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            guardTimer = timer
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
            )
        }
        enforce()
    }

    func stop() {
        guardTimer?.invalidate()
        guardTimer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        assertionIDs.forEach { IOPMAssertionRelease($0) }
        assertionIDs.removeAll()
    }

    func addMenuItems(to menu: NSMenu) {
        let current = status
        let view: KeepAwakeMenuView
        switch current {
        case .awake:
            view = KeepAwakeMenuView(
                isOn: true, symbol: "cup.and.saucer.fill", badge: .controlAccentColor, glyph: .white,
                lines: [.init(text: "On, also with the lid closed")] + Self.detailLines,
                onToggle: { [weak self] in self?.isEnabled.toggle() }
            )
        case .lidSleeps:
            view = KeepAwakeMenuView(
                isOn: true, symbol: "exclamationmark.triangle.fill", badge: .systemOrange, glyph: .white,
                lines: [.init(text: "On, but closing the lid still sleeps", isWarning: true)] + Self.detailLines,
                onToggle: { [weak self] in self?.isEnabled.toggle() }
            )
        case .off:
            view = KeepAwakeMenuView(
                isOn: false, symbol: "cup.and.saucer", badge: .quaternaryLabelColor, glyph: .secondaryLabelColor,
                lines: [.init(text: "Off, the Mac sleeps as usual")],
                onToggle: { [weak self] in self?.isEnabled.toggle() }
            )
        }
        let item = NSMenuItem()
        item.view = view
        menu.addItem(item)

        if current == .lidSleeps {
            menu.addItem("Fix Closing the Lid…", target: self, action: #selector(fixLid))
        }

        if isEnabled, isAmphetamineRunning {
            menu.addItem("Quit Amphetamine", target: self, action: #selector(quitAmphetamine))
        }
    }

    // MARK: - What the menu shows

    /// Since when the Mac has been awake without a break, and the battery.
    private static var detailLines: [KeepAwakeMenuView.Line] {
        let since = awakeSince
        var lines = [KeepAwakeMenuView.Line(text: "Awake since \(clockTime(since)), \(duration(Date().timeIntervalSince(since)))")]
        if let battery = Battery.current {
            if battery.isLow {
                lines.append(.init(text: "Battery \(battery.percent)%: plug in, at 0% the Mac shuts off", isWarning: true))
            } else if battery.isCharging {
                lines.append(.init(text: "Battery \(battery.percent)%, charging"))
            } else if battery.isOnPower {
                lines.append(.init(text: "Battery \(battery.percent)%, on power"))
            } else if let minutes = battery.minutesLeft {
                lines.append(.init(text: "Battery \(battery.percent)%, \(duration(TimeInterval(minutes * 60))) left"))
            } else {
                lines.append(.init(text: "Battery \(battery.percent)%"))
            }
        }
        return lines
    }

    /// The last time the Mac woke or booted, from the kernel. It moves only when the Mac
    /// actually slept, so it doubles as proof that nothing put it to sleep.
    private static var awakeSince: Date {
        func read(_ name: String) -> Date? {
            var value = timeval()
            var size = MemoryLayout<timeval>.size
            guard sysctlbyname(name, &value, &size, nil, 0) == 0, value.tv_sec > 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(value.tv_sec))
        }
        return [read("kern.boottime"), read("kern.waketime")].compactMap { $0 }.max() ?? Date()
    }

    private static func clockTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(date) ? "jmm" : "MMMdjmm")
        return formatter.string(from: date)
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds < 60 ? [.second] : [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? ""
    }

    // MARK: - Guard

    private func enforce() {
        defer { publish() }
        guard isEnabled else { return }
        takeAssertions()
        guard !Self.isSleepDisabledInKernel, !isSwitching, !isAskingForPassword else { return }
        NSLog("Hulpje: Keep Awake: the Mac could sleep again, switching sleep off")
        setSleepDisabled(true)
    }

    @objc private func didWake() {
        NSLog("Hulpje: Keep Awake: the Mac woke from sleep")
        enforce()
    }

    private func takeAssertions() {
        guard assertionIDs.isEmpty else { return }
        for type in Self.assertionTypes {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                type as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Hulpje: Keep Awake" as CFString,
                &id
            )
            if result == kIOReturnSuccess {
                assertionIDs.append(id)
            } else {
                NSLog("Hulpje: Keep Awake could not take \(type) (\(result))")
            }
        }
    }

    // MARK: - The kernel's sleep switch

    /// What the kernel enforces right now, not what a preferences file says.
    private static var isSleepDisabledInKernel: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    private func setSleepDisabled(_ disabled: Bool) {
        isSwitching = true
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        // Spelled exactly as the sudoers rule allows it; any other spelling asks for a password.
        process.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let succeeded = finished.terminationStatus == 0
            Task { @MainActor [weak self] in self?.didSetSleepDisabled(disabled, succeeded: succeeded) }
        }
        do {
            try process.run()
        } catch {
            didSetSleepDisabled(disabled, succeeded: false)
        }
    }

    private func didSetSleepDisabled(_ disabled: Bool, succeeded: Bool) {
        isSwitching = false
        defer { publish() }
        let state = disabled ? "off" : "back on"
        if succeeded {
            NSLog("Hulpje: Keep Awake: sleep switched \(state)")
            return
        }
        NSLog("Hulpje: Keep Awake: could not switch sleep \(state), the sudoers rule is missing")
        // Ask once per launch on our own; the menu item asks again on request.
        if disabled, !hasAskedForPassword { installSudoRule() }
    }

    /// Installs Hulpje's own sudoers rule behind the system password dialog, and switches
    /// sleep off in the same go. `visudo -c` checks the rule before it goes live, so a bad
    /// line can never lock sudo.
    private func installSudoRule() {
        guard !isAskingForPassword else { return }
        isAskingForPassword = true
        hasAskedForPassword = true

        let rule = "\(NSUserName()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
        let shell = [
            "f=$(/usr/bin/mktemp)",
            "&& printf '%s\\n' '\(rule)' > \"$f\"",
            "&& /usr/sbin/visudo -cqf \"$f\"",
            "&& /usr/bin/install -m 0440 -o root -g wheel \"$f\" /etc/sudoers.d/hulpje;",
            "/bin/rm -f \"$f\";",
            "/usr/bin/pmset -a disablesleep 1",
        ].joined(separator: " ")
        let escaped = shell
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges "
            + "with prompt \"Hulpje keeps your Mac awake, also with the lid closed. That takes your password once.\""

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            Task { @MainActor [weak self] in
                self?.isAskingForPassword = false
                NSLog("Hulpje: Keep Awake: password dialog finished (\(status))")
                self?.enforce()
            }
        }
        do {
            try process.run()
        } catch {
            isAskingForPassword = false
            NSLog("Hulpje: Keep Awake: could not open the password dialog (\(error))")
        }
    }

    @objc private func fixLid() {
        installSudoRule()
    }

    // MARK: - Amphetamine

    private static let amphetamineBundleID = "com.if.Amphetamine"

    private var isAmphetamineRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.amphetamineBundleID).isEmpty
    }

    @objc private func quitAmphetamine() {
        // Amphetamine switches the kernel's sleep switch off on its way out; the guard
        // puts it back within a few seconds.
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.amphetamineBundleID)
            .forEach { $0.terminate() }
    }
}
