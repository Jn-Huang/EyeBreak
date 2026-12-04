import AppKit
import SwiftUI

final class HeadsUpModel: ObservableObject {
    @Published var seconds: TimeInterval = 10
    @Published var isLong = false
    @Published var canSnooze = true
    @Published var canSkip = true
    @Published var snoozeMinutes = 5
}

struct HeadsUpView: View {
    @ObservedObject var model: HeadsUpModel
    var onStart: () -> Void
    var onSnooze: () -> Void
    var onSkip: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye").font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.isLong ? "Long break" : "Eye break").font(.headline)
                Text("in \(formatClock(model.seconds)) s").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Start", action: onStart)
            if model.canSnooze { Button("\(model.snoozeMinutes) min", action: onSnooze) }
            if model.canSkip { Button("Skip", action: onSkip) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// SwiftUI hosting view that reacts to the first click even though the panel never becomes active.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A small floating notice at the top of the active display. Never takes focus, so typing continues.
final class HeadsUpPanel {
    private let model = HeadsUpModel()
    private var panel: NSPanel?
    var onStart: () -> Void = {}
    var onSnooze: () -> Void = {}
    var onSkip: () -> Void = {}

    var isVisible: Bool { panel != nil }

    func show(seconds: TimeInterval, isLong: Bool, canSnooze: Bool, canSkip: Bool, snoozeMinutes: Int, hideFromCapture: Bool) {
        model.seconds = seconds
        model.isLong = isLong
        model.canSnooze = canSnooze
        model.canSkip = canSkip
        model.snoozeMinutes = snoozeMinutes
        if panel != nil { return }

        let view = FirstClickHostingView(rootView: HeadsUpView(
            model: model,
            onStart: { [weak self] in self?.onStart() },
            onSnooze: { [weak self] in self?.onSnooze() },
            onSkip: { [weak self] in self?.onSkip() }))
        let size = view.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.sharingType = hideFromCapture ? .none : .readOnly
        p.contentView = view

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 12))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            p.animator().alphaValue = 1
        }
        panel = p
    }

    func update(seconds: TimeInterval, canSnooze: Bool, canSkip: Bool) {
        model.seconds = seconds
        model.canSnooze = canSnooze
        model.canSkip = canSkip
    }

    func hide() {
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }
}
