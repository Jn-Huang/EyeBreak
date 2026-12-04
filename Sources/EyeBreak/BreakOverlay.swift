import AppKit
import SwiftUI
import EyeBreakCore

final class OverlayModel: ObservableObject {
    @Published var kind: BreakKind = .short
    @Published var remaining: TimeInterval = 0
    @Published var duration: TimeInterval = 1
    @Published var canSnooze = true
    @Published var canSkip = true
    @Published var snoozeMinutes = 5
    @Published var message = BreakMessages.short[0]

    var progress: Double { duration > 0 ? max(0, min(1, remaining / duration)) : 0 }
    var remainingText: String { formatClock(remaining) }
}

enum BreakMessages {
    static let short: [(String, String)] = [
        ("Look away", "Focus on something at least 20 feet away."),
        ("Rest your eyes", "Look out a window, or close your eyes for a moment."),
        ("Blink and look far", "Let your eyes relax on something distant."),
    ]
    static let long: [(String, String)] = [
        ("Time for a real break", "Stand up, stretch, and get some water."),
        ("Step away for a bit", "Walk around and roll your shoulders."),
        ("Move a little", "Stretch your neck and back, then come back fresh."),
    ]
}

func formatClock(_ t: TimeInterval) -> String {
    let s = Int(t.rounded(.up))
    return s >= 60 ? String(format: "%d:%02d", s / 60, s % 60) : "\(s)"
}

struct BreakView: View {
    @ObservedObject var model: OverlayModel
    var onSkip: () -> Void
    var onSnooze: () -> Void

    var body: some View {
        ZStack {
            VisualEffect().ignoresSafeArea()
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 28) {
                Image(systemName: model.kind == .long ? "figure.walk" : "eye")
                    .font(.system(size: 40, weight: .light))
                Text(model.message.0)
                    .font(.system(size: 46, weight: .semibold, design: .rounded))
                Text(model.message.1)
                    .font(.title2)
                    .opacity(0.8)
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 8)
                    Circle()
                        .trim(from: 0, to: model.progress)
                        .stroke(.white, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: model.progress)
                    Text(model.remainingText)
                        .font(.system(size: 44, weight: .medium, design: .rounded).monospacedDigit())
                }
                .frame(width: 170, height: 170)
                if model.canSkip {
                    HStack(spacing: 14) {
                        if model.canSnooze {
                            Button("Snooze \(model.snoozeMinutes) min", action: onSnooze)
                        }
                        Button("Skip", action: onSkip)
                    }
                    .controlSize(.large)
                    Text("Press Esc twice to skip")
                        .font(.callout)
                        .opacity(0.55)
                }
            }
            .foregroundStyle(.white)
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A borderless window that can take keyboard focus (for Esc).
final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// One full-screen window per display, above everything including full-screen apps.
final class BreakOverlay {
    private let model = OverlayModel()
    private var windows: [NSWindow] = []
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?
    private var lastEsc: Date?
    var onSkip: () -> Void = {}
    var onSnooze: () -> Void = {}

    var isVisible: Bool { !windows.isEmpty }

    func show(kind: BreakKind, duration: TimeInterval, canSnooze: Bool, canSkip: Bool, snoozeMinutes: Int, hideFromCapture: Bool) {
        hide(restoreFocus: false)
        model.kind = kind
        model.duration = duration
        model.remaining = duration
        model.canSnooze = canSnooze
        model.canSkip = canSkip
        model.snoozeMinutes = snoozeMinutes
        model.message = (kind == .long ? BreakMessages.long : BreakMessages.short).randomElement()!

        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }

        for screen in NSScreen.screens {
            let w = KeyWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.sharingType = hideFromCapture ? .none : .readOnly
            w.contentView = NSHostingView(rootView: BreakView(model: model, onSkip: { [weak self] in self?.onSkip() },
                                                              onSnooze: { [weak self] in self?.onSnooze() }))
            w.setFrame(screen.frame, display: true)
            w.alphaValue = 0
            w.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.6
                w.animator().alphaValue = 1
            }
            windows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()

        lastEsc = nil
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Esc
                guard self.model.canSkip else { return nil }
                if let last = self.lastEsc, Date().timeIntervalSince(last) < 1.5 {
                    self.onSkip()
                } else {
                    self.lastEsc = Date()
                }
                return nil
            }
            return event
        }
    }

    func update(remaining: TimeInterval, canSnooze: Bool, canSkip: Bool) {
        model.remaining = remaining
        model.canSnooze = canSnooze
        model.canSkip = canSkip
    }

    func hide(restoreFocus: Bool = true) {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        let closing = windows
        windows = []
        for w in closing {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                w.animator().alphaValue = 0
            }, completionHandler: { w.orderOut(nil) })
        }
        if restoreFocus, !closing.isEmpty {
            previousApp?.activate(options: [])
        }
        previousApp = nil
    }
}
