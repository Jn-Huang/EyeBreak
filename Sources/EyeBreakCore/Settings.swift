import Foundation

/// Everything the user can change. All durations are in seconds.
public struct Settings: Codable, Equatable {
    // Breaks: by default a 20-second eye rest every 20 minutes (the 20-20-20 rule), no long breaks.
    public var workInterval: TimeInterval = 20 * 60
    public var shortBreakDuration: TimeInterval = 20
    /// Every Nth break is a long one. 0 turns long breaks off.
    public var longBreakEvery: Int = 0
    public var longBreakDuration: TimeInterval = 5 * 60
    /// How long before a break the heads-up appears. 0 = no heads-up.
    public var headsUpLead: TimeInterval = 10
    /// Off by default: once a break starts it can't be skipped, ended early or snoozed, and the
    /// next break can't be skipped. It can still be postponed from the heads-up (up to the snooze
    /// limit), and EyeBreak can still be paused.
    public var allowSkipping = false

    // Snooze
    public var snoozeDuration: TimeInterval = 5 * 60
    public var maxSnoozesPerBreak: Int = 2

    // Smart Pause
    /// Microphone in use by any app, or a meeting app with audio open (covers muted calls).
    public var pauseDuringCalls = true
    public var pauseWhenCameraOn = true
    /// Keynote / PowerPoint in full screen.
    public var pauseForPresentations = true
    /// Front app is full screen and playing sound (a video).
    public var pauseForFullscreenMedia = true
    /// Bundle IDs that always hold breaks while they are the front app.
    public var focusApps: [String] = []
    /// Bundle IDs whose microphone use should not count as a call (e.g. dictation tools).
    public var ignoredMicApps: [String] = []
    /// Bundle IDs of apps that keep the camera on all the time (e.g. Posture). While one is
    /// running, the camera being on does not hold breaks.
    public var ignoredCameraApps: [String] = ["local.posture"]
    /// After a Smart Pause ends, wait this long before the heads-up (lets you wrap up, ignores flicker).
    public var resumeDelay: TimeInterval = 30

    // Typing
    public var waitWhileTyping = true
    /// A break starts once no key has been pressed for this long...
    public var typingQuietPeriod: TimeInterval = 2
    /// ...but never waits longer than this.
    public var typingMaxWait: TimeInterval = 30

    // Away
    /// Time away from the computer counts as a break.
    public var creditAwayTime = true
    /// No keyboard or mouse input for this long means you are away.
    public var awayThreshold: TimeInterval = 3 * 60
    /// A gap between ticks longer than this (sleep) is treated as time away.
    public var sleepGapThreshold: TimeInterval = 60

    // Privacy
    public var hideFromScreenRecordings = true

    public init() {}

    /// Apps whose open audio (input or output) means "in a call".
    public static let meetingApps = [
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.tencent.meeting",
        "com.apple.FaceTime",
        "com.tinyspeck.slackmacgap",
        "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager",
        "com.larksuite.macos.lark",
        "com.hnc.Discord",
        "com.skype.skype",
        "com.tencent.xinWeChat",
    ]

    public static let presentationApps = [
        "com.apple.iWork.Keynote",
        "com.microsoft.Powerpoint",
    ]

    /// Decodes saved settings, filling any keys missing from older saves with defaults.
    public static func decode(_ data: Data) -> Settings {
        guard
            let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let defaultsData = try? JSONEncoder().encode(Settings()),
            var merged = try? JSONSerialization.jsonObject(with: defaultsData) as? [String: Any]
        else { return Settings() }
        for (key, value) in saved where merged[key] != nil { merged[key] = value }
        guard
            let mergedData = try? JSONSerialization.data(withJSONObject: merged),
            let settings = try? JSONDecoder().decode(Settings.self, from: mergedData)
        else { return Settings() }
        return settings
    }
}

/// True if `bundleID` is `app` or one of its helpers (e.g. "com.google.Chrome.helper" for "com.google.Chrome").
public func bundle(_ bundleID: String, belongsTo app: String) -> Bool {
    bundleID == app || bundleID.hasPrefix(app + ".")
}
