import AppKit
import SwiftUI
import ServiceManagement
import EyeBreakCore

/// Wires the scheduler to the system: ticks once a second, shows the heads-up and the overlay,
/// keeps the menu bar item current, and handles eyebreak:// commands.
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var settings: AppSettings
    private let scheduler: BreakScheduler
    private let overlay = BreakOverlay()
    private let headsUp = HeadsUpPanel()
    private var statusItem: NSStatusItem!
    private var shownSymbol = ""
    private var settingsWindow: NSWindow?

    override init() {
        settings = SettingsStore.load()
        scheduler = BreakScheduler(settings: settings, ownBundleID: Bundle.main.bundleIdentifier)
        super.init()
        overlay.onSkip = { [weak self] in self?.perform { $0.skip(now: $1) } }
        overlay.onSnooze = { [weak self] in self?.perform { $0.snooze(now: $1) } }
        headsUp.onStart = { [weak self] in self?.perform { $0.takeBreakNow(now: $1) } }
        headsUp.onSnooze = { [weak self] in self?.perform { $0.snooze(now: $1) } }
        headsUp.onSkip = { [weak self] in self?.perform { $0.skip(now: $1) } }
    }

    // MARK: Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common) // keep ticking while the menu is open
        tick()
    }

    // MARK: Tick

    private func tick() {
        let now = Date()
        handle(scheduler.tick(now: now, signals: SystemSignals.read()), now: now)
    }

    /// Runs a user action against the scheduler and applies its events.
    private func perform(_ action: (BreakScheduler, Date) -> [SchedulerEvent]) {
        let now = Date()
        handle(action(scheduler, now), now: now)
    }

    private func handle(_ events: [SchedulerEvent], now: Date) {
        for e in events {
            switch e {
            case .headsUpShown:
                headsUp.show(seconds: scheduler.secondsToBreak, isLong: scheduler.nextKind == .long,
                             canSnooze: scheduler.canSnooze, canSkip: scheduler.canSkip, snoozeMinutes: snoozeMinutes,
                             hideFromCapture: settings.hideFromScreenRecordings)
            case .headsUpHidden:
                headsUp.hide()
            case let .breakStarted(kind, duration):
                headsUp.hide()
                overlay.show(kind: kind, duration: duration, canSnooze: scheduler.canSnooze, canSkip: scheduler.canSkip,
                             snoozeMinutes: snoozeMinutes, hideFromCapture: settings.hideFromScreenRecordings)
            case .breakEnded:
                overlay.hide()
            case .deferred, .awayCredited, .pausedChanged:
                break
            }
        }
        refresh(now: now)
    }

    private func refresh(now: Date) {
        let phase = scheduler.phase
        // Keep windows in step with the phase, whatever happened.
        if phase != .onBreak && overlay.isVisible { overlay.hide() }
        if phase != .headsUp && headsUp.isVisible { headsUp.hide() }
        if overlay.isVisible, let r = scheduler.breakRemaining(now: now) {
            overlay.update(remaining: r, canSnooze: scheduler.canSnooze, canSkip: scheduler.canSkip)
        }
        if headsUp.isVisible {
            headsUp.update(seconds: scheduler.secondsToBreak, canSnooze: scheduler.canSnooze, canSkip: scheduler.canSkip)
        }
        updateStatusButton(now: now)
    }

    private var snoozeMinutes: Int { max(1, Int((settings.snoozeDuration / 60).rounded())) }

    // MARK: Menu bar

    private func updateStatusButton(now: Date) {
        guard let button = statusItem?.button else { return }
        let symbol: String
        var title = ""
        switch scheduler.phase {
        case .working:
            symbol = scheduler.pauseReason == nil ? "eye" : "eye.trianglebadge.exclamationmark"
            title = short(scheduler.secondsToBreak)
        case .headsUp:
            symbol = "eye"
            title = short(scheduler.secondsToBreak)
        case .onBreak:
            symbol = "eye.slash"
            title = formatClock(scheduler.breakRemaining(now: now) ?? 0)
        case .deferred:
            symbol = "pause.circle"
        case .away:
            symbol = "moon.zzz"
        case .paused:
            symbol = "pause.circle.fill"
        }
        // Redrawing the menu bar item is the costliest thing this app does, so only touch what changed.
        let text = title.isEmpty ? "" : " " + title
        guard symbol != shownSymbol || text != button.title else { return }
        if symbol != shownSymbol {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "EyeBreak")
            image?.isTemplate = true
            button.image = image
            shownSymbol = symbol
        }
        button.title = text
        button.toolTip = statusLine(now: now)
    }

    private func short(_ t: TimeInterval) -> String {
        t >= 60 ? "\(Int((t / 60).rounded(.up)))m" : "\(Int(t.rounded(.up)))s"
    }

    private func statusLine(now: Date) -> String {
        switch scheduler.phase {
        case .working, .headsUp:
            return "\(scheduler.nextKind == .long ? "Long break" : "Break") in \(formatClock(scheduler.secondsToBreak))"
        case .onBreak:
            return "On a break, \(formatClock(scheduler.breakRemaining(now: now) ?? 0)) left"
        case .deferred:
            return "Break waiting: \(scheduler.pauseReason?.summary ?? "busy")"
        case .away:
            return "Away from the computer"
        case .paused:
            return "Paused"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(disabled(statusLine(now: Date())))
        if let r = scheduler.pauseReason, scheduler.phase != .deferred {
            menu.addItem(disabled("Smart Pause: \(r.summary)"))
        }
        menu.addItem(.separator())
        if scheduler.phase == .paused {
            menu.addItem(item("Resume", #selector(resumeAction)))
        } else {
            menu.addItem(item("Pause", #selector(pauseAction)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        let login = item("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(item("Quit EyeBreak", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc private func pauseAction() { perform { s, _ in s.pause() } }
    @objc private func resumeAction() { perform { $0.resume(now: $1) } }
    @objc private func toggleLogin() { setOpenAtLogin(SMAppService.mainApp.status != .enabled) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    // MARK: Settings window

    @objc private func openSettings() {
        if settingsWindow == nil {
            let model = SettingsModel(settings) { [weak self] new in self?.apply(settings: new) }
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(m: model)))
            w.title = "EyeBreak Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func apply(settings new: AppSettings) {
        settings = new
        scheduler.update(settings: new)
        SettingsStore.save(new)
        refresh(now: Date())
    }

    // MARK: eyebreak:// commands

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URLComponents(string: s) else { return }
        switch url.host ?? "" {
        case "break": perform { $0.takeBreakNow(now: $1) }
        case "long-break": perform { $0.takeBreakNow(.long, now: $1) }
        case "snooze": perform { $0.snooze(now: $1) }
        case "skip": perform { $0.skip(now: $1) }
        case "pause": pauseAction()
        case "resume": resumeAction()
        case "settings": openSettings()
        case "open-at-login":
            let enabled = url.queryItems?.first(where: { $0.name == "enabled" })?.value ?? "true"
            setOpenAtLogin(enabled != "false" && enabled != "0")
        default: break
        }
    }
}
