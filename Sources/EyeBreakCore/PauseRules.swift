import Foundation

/// An app that currently has audio open, as reported by CoreAudio.
public struct AudioClient: Equatable {
    public var bundleID: String
    public var name: String
    public var input: Bool
    public var output: Bool

    public init(bundleID: String, name: String, input: Bool, output: Bool) {
        self.bundleID = bundleID
        self.name = name
        self.input = input
        self.output = output
    }
}

/// A snapshot of what the computer is doing, read once per tick.
public struct Signals: Equatable {
    /// Seconds since the last keyboard or mouse input.
    public var idleSeconds: TimeInterval = 0
    /// Seconds since the last key press.
    public var keyIdleSeconds: TimeInterval = 1_000_000
    public var screenLocked = false
    /// Apps with audio input or output running.
    public var audioClients: [AudioClient] = []
    /// Device-level fallback: some microphone is running (used if per-app info is unavailable).
    public var micInUse = false
    public var cameraInUse = false
    /// Bundle IDs of running apps. Only read while the camera is on.
    public var runningApps: [String] = []
    public var frontmostBundleID: String?
    public var frontmostName: String?
    public var frontmostFullscreen = false

    public init() {}
}

public struct PauseReason: Equatable {
    public enum Kind {
        case call, camera, presentation, fullscreenMedia, focusApp
    }

    public var kind: Kind
    /// The app involved, for display.
    public var detail: String

    public init(_ kind: Kind, _ detail: String) {
        self.kind = kind
        self.detail = detail
    }

    public var summary: String {
        switch kind {
        case .call: return "On a call (\(detail))"
        case .camera: return "Camera on"
        case .presentation: return "Presenting (\(detail))"
        case .fullscreenMedia: return "Watching in full screen (\(detail))"
        case .focusApp: return "Focus app (\(detail))"
        }
    }
}

/// Why breaks should be held right now, or nil if nothing is going on.
public func smartPauseReason(_ s: Signals, _ cfg: Settings, ownBundleID: String? = nil) -> PauseReason? {
    if cfg.pauseDuringCalls {
        let clients = s.audioClients.filter { c in
            c.bundleID != ownBundleID && !cfg.ignoredMicApps.contains { bundle(c.bundleID, belongsTo: $0) }
        }
        if let c = clients.first(where: { $0.input }) {
            return PauseReason(.call, c.name)
        }
        // A meeting app with audio open is in a call even when the mic is muted.
        if let c = clients.first(where: { c in c.output && Settings.meetingApps.contains { bundle(c.bundleID, belongsTo: $0) } }) {
            return PauseReason(.call, c.name)
        }
        // Per-app info unavailable: fall back to "some microphone is running".
        if s.micInUse && s.audioClients.isEmpty {
            return PauseReason(.call, "Microphone")
        }
    }
    // The camera API can't say which app has the camera, so while an app that keeps it on all
    // the time is running, the camera says nothing about a call. Calls still show up as audio.
    let cameraKeptOn = s.runningApps.contains { id in cfg.ignoredCameraApps.contains { bundle(id, belongsTo: $0) } }
    if cfg.pauseWhenCameraOn && s.cameraInUse && !cameraKeptOn {
        return PauseReason(.camera, "Camera")
    }
    if let front = s.frontmostBundleID {
        let name = s.frontmostName ?? front
        if cfg.focusApps.contains(where: { bundle(front, belongsTo: $0) }) {
            return PauseReason(.focusApp, name)
        }
        if s.frontmostFullscreen {
            if cfg.pauseForPresentations && Settings.presentationApps.contains(where: { bundle(front, belongsTo: $0) }) {
                return PauseReason(.presentation, name)
            }
            if cfg.pauseForFullscreenMedia && s.audioClients.contains(where: { $0.output && bundle($0.bundleID, belongsTo: front) }) {
                return PauseReason(.fullscreenMedia, name)
            }
        }
    }
    return nil
}
