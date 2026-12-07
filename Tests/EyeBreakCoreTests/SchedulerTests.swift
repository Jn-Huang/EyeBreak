import XCTest
@testable import EyeBreakCore

/// Drives a scheduler one simulated second at a time.
final class Harness {
    let s: BreakScheduler
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var signals = Signals()
    var log: [(t: Int, e: SchedulerEvent)] = []
    var t = 0

    init(_ cfg: Settings) {
        s = BreakScheduler(settings: cfg, ownBundleID: "local.eyebreak")
        s.tick(now: now, signals: signals)
    }

    /// Advance `seconds` one second at a time; user is active (idle 0) unless signals say otherwise.
    @discardableResult
    func run(_ seconds: Int, idleGrows: Bool = false) -> [SchedulerEvent] {
        var out: [SchedulerEvent] = []
        for _ in 0..<seconds {
            now += 1
            t += 1
            if idleGrows { signals.idleSeconds += 1 }
            let ev = s.tick(now: now, signals: signals)
            out += ev
            log += ev.map { (t, $0) }
        }
        return out
    }

    func time(of event: SchedulerEvent) -> Int? { log.first { $0.e == event }?.t }
    func count(of event: SchedulerEvent) -> Int { log.filter { $0.e == event }.count }
    /// How many times time away was counted as a break.
    var awayCredits: Int { count(of: .awayCredited(.short)) + count(of: .awayCredited(.long)) }
}

func cfg(_ change: (inout Settings) -> Void = { _ in }) -> Settings {
    var c = Settings()
    c.workInterval = 60
    c.shortBreakDuration = 20
    c.longBreakDuration = 100
    c.longBreakEvery = 3
    c.headsUpLead = 10
    c.snoozeDuration = 30
    c.maxSnoozesPerBreak = 2
    c.resumeDelay = 5
    c.awayThreshold = 40
    c.typingQuietPeriod = 2
    c.typingMaxWait = 8
    c.allowSkipping = true // most tests exercise skip/snooze; the strict default has its own tests
    change(&c)
    return c
}

let zoomMic = AudioClient(bundleID: "us.zoom.xos", name: "zoom.us", input: true, output: true)
let zoomMuted = AudioClient(bundleID: "us.zoom.xos", name: "zoom.us", input: false, output: true)

final class SchedulerTests: XCTestCase {

    func testFullBreakCycle() {
        let h = Harness(cfg())
        h.run(100)
        XCTAssertEqual(h.time(of: .headsUpShown), 50, "heads-up 10 s before the 60 s mark")
        XCTAssertEqual(h.time(of: .breakStarted(.short, duration: 20)), 60)
        XCTAssertEqual(h.time(of: .breakEnded(completed: true)), 80)
        XCTAssertEqual(h.s.phase, .working)
        XCTAssertEqual(h.s.accrued, 20, accuracy: 0.001, "counting restarts after the break")
    }

    func testEveryThirdBreakIsLong() {
        let h = Harness(cfg())
        h.run(80)   // break 1 short
        h.run(80)   // break 2 short
        h.run(60)   // break 3 due
        XCTAssertEqual(h.s.phase, .onBreak)
        XCTAssertEqual(h.s.currentBreak?.kind, .long)
        h.run(100)
        XCTAssertEqual(h.count(of: .breakEnded(completed: true)), 3)
        XCTAssertEqual(h.s.nextKind, .short, "cycle restarts after the long break")
    }

    func testLongBreaksOff() {
        let h = Harness(cfg { $0.longBreakEvery = 0 })
        for _ in 0..<5 { h.run(80) }
        XCTAssertFalse(h.log.contains { if case .breakStarted(.long, _) = $0.e { return true }; return false })
    }

    func testSnoozeFromHeadsUpAndLimit() {
        let h = Harness(cfg())
        h.run(52)
        XCTAssertEqual(h.s.phase, .headsUp)
        XCTAssertEqual(h.s.snooze(now: h.now), [.headsUpHidden])
        XCTAssertEqual(h.s.phase, .working)
        XCTAssertEqual(h.s.secondsToBreak, 30, accuracy: 0.001)
        XCTAssertEqual(h.s.snoozesLeft, 1)
        h.run(30)
        XCTAssertEqual(h.s.phase, .onBreak, "break comes after the snooze")
        XCTAssertEqual(h.s.snooze(now: h.now), [.breakEnded(completed: false)], "snooze from the overlay")
        XCTAssertEqual(h.s.snoozesLeft, 0)
        h.run(30)
        XCTAssertEqual(h.s.phase, .onBreak)
        XCTAssertEqual(h.s.snooze(now: h.now), [], "no snoozes left")
        XCTAssertEqual(h.s.phase, .onBreak)
        h.run(20)
        XCTAssertEqual(h.s.snoozesLeft, 2, "snoozes refill after a real break")
    }

    func testSkipDuringBreakAndUpcoming() {
        let h = Harness(cfg())
        h.run(61)
        XCTAssertEqual(h.s.skip(now: h.now), [.breakEnded(completed: false)])
        XCTAssertEqual(h.s.phase, .working)
        XCTAssertEqual(h.s.accrued, 0)
        h.run(20)
        h.s.skip(now: h.now) // skip upcoming, from working
        XCTAssertEqual(h.s.accrued, 0)
    }

    func testTakeBreakNow() {
        let h = Harness(cfg())
        h.run(5)
        XCTAssertEqual(h.s.takeBreakNow(now: h.now), [.breakStarted(.short, duration: 20)])
        XCTAssertEqual(h.s.takeBreakNow(.long, now: h.now), [], "already on a break")
        h.run(20)
        XCTAssertEqual(h.s.phase, .working)
        XCTAssertEqual(h.s.takeBreakNow(.long, now: h.now), [.breakStarted(.long, duration: 100)])
    }

    // MARK: Smart Pause

    func testCallHoldsBreakUntilItEnds() {
        let h = Harness(cfg())
        h.run(30)
        h.signals.audioClients = [zoomMic]
        h.run(60) // break was due at 60
        XCTAssertNil(h.time(of: .headsUpShown), "no heads-up during the call")
        XCTAssertEqual(h.s.phase, .deferred)
        XCTAssertEqual(h.s.pauseReason, PauseReason(.call, "zoom.us"))
        XCTAssertEqual(h.time(of: .deferred(PauseReason(.call, "zoom.us"))), 60)
        // First tick without the call is t=91: wait resumeDelay (5), then heads-up (10), then break.
        h.signals.audioClients = []
        h.run(30)
        XCTAssertEqual(h.time(of: .headsUpShown), 96)
        XCTAssertEqual(h.time(of: .breakStarted(.short, duration: 20)), 106)
    }

    func testMutedCallStillCounts() {
        var s = Signals()
        s.audioClients = [zoomMuted]
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .call)
        s.audioClients = [AudioClient(bundleID: "com.spotify.client", name: "Spotify", input: false, output: true)]
        XCTAssertNil(smartPauseReason(s, cfg()), "music is not a call")
    }

    func testMeetingAppHelperProcessesMatch() {
        var s = Signals()
        s.audioClients = [AudioClient(bundleID: "com.microsoft.teams2.helper", name: "Teams Helper", input: false, output: true)]
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .call)
        s.audioClients = [AudioClient(bundleID: "com.google.Chrome.helper", name: "Chrome Helper", input: true, output: true)]
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .call, "browser meeting (Meet) uses the mic")
    }

    func testIgnoredMicAppAndOwnApp() {
        var s = Signals()
        s.audioClients = [AudioClient(bundleID: "com.example.dictate", name: "Dictate", input: true, output: false)]
        XCTAssertNil(smartPauseReason(s, cfg { $0.ignoredMicApps = ["com.example.dictate"] }))
        s.audioClients = [AudioClient(bundleID: "local.eyebreak", name: "EyeBreak", input: false, output: true)]
        XCTAssertNil(smartPauseReason(s, cfg(), ownBundleID: "local.eyebreak"))
    }

    func testDeviceLevelMicFallback() {
        var s = Signals()
        s.micInUse = true
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .call)
        XCTAssertNil(smartPauseReason(s, cfg { $0.pauseDuringCalls = false }))
    }

    func testCameraFocusPresentationFullscreenMedia() {
        var s = Signals()
        s.cameraInUse = true
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .camera)
        XCTAssertNil(smartPauseReason(s, cfg { $0.pauseWhenCameraOn = false }))

        s = Signals()
        s.frontmostBundleID = "com.apple.dt.Xcode"
        XCTAssertEqual(smartPauseReason(s, cfg { $0.focusApps = ["com.apple.dt.Xcode"] })?.kind, .focusApp)

        s = Signals()
        s.frontmostBundleID = "com.apple.iWork.Keynote"
        XCTAssertNil(smartPauseReason(s, cfg()), "editing slides is not presenting")
        s.frontmostFullscreen = true
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .presentation)

        s = Signals()
        s.frontmostBundleID = "com.google.Chrome"
        s.frontmostFullscreen = true
        XCTAssertNil(smartPauseReason(s, cfg()), "full screen but silent: work, not a video")
        s.audioClients = [AudioClient(bundleID: "com.google.Chrome.helper", name: "Chrome Helper", input: false, output: true)]
        XCTAssertEqual(smartPauseReason(s, cfg())?.kind, .fullscreenMedia)
        s.frontmostFullscreen = false
        XCTAssertNil(smartPauseReason(s, cfg()), "a video in a window does not hold breaks")
    }

    func testCallStartingDuringHeadsUpHidesIt() {
        let h = Harness(cfg())
        h.run(55)
        XCTAssertEqual(h.s.phase, .headsUp)
        h.signals.audioClients = [zoomMic]
        XCTAssertEqual(h.run(1), [.headsUpHidden])
        XCTAssertEqual(h.s.phase, .working)
        h.run(10)
        XCTAssertEqual(h.s.phase, .deferred)
    }

    func testFlickeringSignalDoesNotReleaseBreak() {
        let h = Harness(cfg())
        h.signals.audioClients = [zoomMic]
        h.run(70)
        XCTAssertEqual(h.s.phase, .deferred)
        h.signals.audioClients = []
        h.run(3) // shorter than resumeDelay
        h.signals.audioClients = [zoomMic]
        h.run(10)
        XCTAssertEqual(h.s.phase, .deferred)
        XCTAssertNil(h.time(of: .headsUpShown))
    }

    func testSittingStillInACallIsNotAway() {
        let h = Harness(cfg())
        h.signals.audioClients = [zoomMic]
        h.run(200, idleGrows: true) // listening, hands off the keyboard
        XCTAssertEqual(h.s.phase, .deferred)
        XCTAssertEqual(h.awayCredits, 0)
    }

    // MARK: Apps that keep the camera on (Posture)

    func testPostureCameraDoesNotHoldBreaks() {
        let h = Harness(Settings())
        h.signals.cameraInUse = true
        h.signals.runningApps = ["local.posture"]
        h.run(20 * 60)
        XCTAssertNil(h.s.pauseReason)
        XCTAssertEqual(h.time(of: .breakStarted(.short, duration: 20)), 20 * 60, "a break after 20 min of screen time")
    }

    func testIdleIsAwayWhilePostureHasTheCamera() {
        let h = Harness(cfg { $0.awayThreshold = 15 })
        h.signals.cameraInUse = true
        h.signals.runningApps = ["local.posture"]
        h.run(30)
        h.run(25, idleGrows: true) // hands off from t=31; away from t=45
        XCTAssertEqual(h.s.phase, .away)
        XCTAssertEqual(h.time(of: .awayCredited(.short)), 50)
        XCTAssertEqual(h.s.accrued, 0, "time away is not screen time")
    }

    func testCameraWithoutAnAlwaysOnAppStillHoldsBreaks() {
        let h = Harness(cfg())
        h.signals.cameraInUse = true
        h.signals.runningApps = ["com.example.notes"]
        h.run(70)
        XCTAssertEqual(h.s.phase, .deferred)
        XCTAssertEqual(h.s.pauseReason?.kind, .camera)

        var s = Signals()
        s.cameraInUse = true
        s.runningApps = ["local.posture"]
        XCTAssertEqual(smartPauseReason(s, cfg { $0.ignoredCameraApps = [] })?.kind, .camera, "the list is a setting")
    }

    func testCallWithPostureRunningStillHoldsBreaks() {
        let h = Harness(cfg())
        h.signals.cameraInUse = true
        h.signals.runningApps = ["local.posture", "us.zoom.xos"]
        h.signals.audioClients = [zoomMic]
        h.run(70)
        XCTAssertEqual(h.s.phase, .deferred)
        XCTAssertEqual(h.s.pauseReason, PauseReason(.call, "zoom.us"))

        h.signals.audioClients = [zoomMuted]
        XCTAssertEqual(smartPauseReason(h.signals, cfg())?.kind, .call, "muted call")
        h.signals.audioClients = [AudioClient(bundleID: "com.google.Chrome.helper", name: "Chrome Helper", input: true, output: true)]
        XCTAssertEqual(smartPauseReason(h.signals, cfg())?.kind, .call, "browser call")
    }

    // MARK: Typing

    func testWaitsForTypingPauseThenBreaks() {
        let h = Harness(cfg())
        h.signals.keyIdleSeconds = 0.3 // typing
        h.run(63)
        XCTAssertEqual(h.s.phase, .headsUp, "holds while typing")
        h.signals.keyIdleSeconds = 3
        h.run(1)
        XCTAssertEqual(h.s.phase, .onBreak)
        XCTAssertEqual(h.time(of: .breakStarted(.short, duration: 20)), 64)
    }

    func testTypingWaitIsCapped() {
        let h = Harness(cfg())
        h.signals.keyIdleSeconds = 0.3
        h.run(75)
        XCTAssertEqual(h.time(of: .breakStarted(.short, duration: 20)), 68, "max wait is 8 s past due")
    }

    func testTypingWaitOff() {
        let h = Harness(cfg { $0.waitWhileTyping = false })
        h.signals.keyIdleSeconds = 0.3
        h.run(61)
        XCTAssertEqual(h.time(of: .breakStarted(.short, duration: 20)), 60)
    }

    // MARK: Away

    func testAwayCountsAsShortBreak() {
        let h = Harness(cfg { $0.awayThreshold = 15 })
        h.run(30)
        h.run(25, idleGrows: true) // hands off from t=31; away from t=45
        XCTAssertEqual(h.s.phase, .away)
        XCTAssertNil(h.time(of: .headsUpShown), "no heads-up for someone who is away")
        XCTAssertEqual(h.time(of: .awayCredited(.short)), 50, "idle 20 s = one short break")
        XCTAssertEqual(h.s.accrued, 0)
        h.signals.idleSeconds = 0
        h.run(1)
        XCTAssertEqual(h.s.phase, .working)
        XCTAssertEqual(h.awayCredits, 1)
    }

    // MARK: Skipping

    func testBreaksCannotBeSkippedByDefault() {
        XCTAssertFalse(Settings().allowSkipping)
        let h = Harness(cfg { $0.allowSkipping = false })
        h.run(50)
        XCTAssertEqual(h.s.phase, .headsUp)
        XCTAssertEqual(h.s.skip(now: h.now), [], "can't skip the coming break")
        XCTAssertEqual(h.s.phase, .headsUp)
        XCTAssertFalse(h.s.canSkip)
        h.run(10)
        XCTAssertEqual(h.s.phase, .onBreak)
        XCTAssertEqual(h.s.skip(now: h.now), [], "can't end a break early")
        XCTAssertFalse(h.s.canSnooze, "can't snooze a running break either")
        XCTAssertEqual(h.s.snooze(now: h.now), [])
        h.run(19)
        XCTAssertEqual(h.s.phase, .onBreak)
        h.run(1)
        XCTAssertEqual(h.s.phase, .working, "the break runs its full 20 s")
        XCTAssertEqual(h.time(of: .breakEnded(completed: true)), 80)
    }

    func testStrictBreaksCanStillBePostponedFromTheHeadsUp() {
        let h = Harness(cfg { $0.allowSkipping = false })
        h.run(50)
        XCTAssertTrue(h.s.canSnooze)
        XCTAssertEqual(h.s.snooze(now: h.now), [.headsUpHidden])
        XCTAssertEqual(h.s.phase, .working)
    }

    func testAllowSkippingTurnsSkipBackOn() {
        let h = Harness(cfg { $0.allowSkipping = false })
        h.run(60)
        XCTAssertEqual(h.s.phase, .onBreak)
        var c = h.s.settings
        c.allowSkipping = true
        h.s.update(settings: c)
        XCTAssertTrue(h.s.canSkip)
        XCTAssertEqual(h.s.skip(now: h.now), [.breakEnded(completed: false)])
        XCTAssertEqual(h.s.phase, .working)
    }

    func testTimeAwayIsNeverScreenTime() {
        let h = Harness(cfg { $0.awayThreshold = 15; $0.creditAwayTime = false })
        h.run(30)
        h.run(25, idleGrows: true) // last input at t=30; away from t=45
        XCTAssertEqual(h.s.phase, .away)
        XCTAssertEqual(h.s.accrued, 30, accuracy: 0.001, "the quiet seconds before 'away' are taken back")
        h.signals.idleSeconds = 0
        h.run(5)
        XCTAssertEqual(h.s.phase, .working)
        XCTAssertEqual(h.s.accrued, 35, accuracy: 0.001, "counting resumes where you left off")
        XCTAssertEqual(h.awayCredits, 0)
        h.run(25)
        XCTAssertEqual(h.time(of: .headsUpShown), 75, "break 60 s of use later, not counting the 25 s away")
    }

    func testLongAwayCountsAsLongBreak() {
        let h = Harness(cfg())
        h.run(120, idleGrows: true)
        XCTAssertNotNil(h.time(of: .awayCredited(.short)))
        XCTAssertNotNil(h.time(of: .awayCredited(.long)))
        XCTAssertEqual(h.s.breaksSinceLong, 0)
        XCTAssertEqual(h.awayCredits, 2)
    }

    func testLockedScreenIsAway() {
        let h = Harness(cfg())
        h.run(50)
        XCTAssertEqual(h.s.phase, .headsUp)
        h.signals.screenLocked = true
        XCTAssertEqual(h.run(1), [.headsUpHidden])
        h.run(25)
        XCTAssertEqual(h.awayCredits, 1)
        XCTAssertNil(h.time(of: .breakStarted(.short, duration: 20)), "no break on a locked screen")
    }

    func testSleepGapIsCredited() {
        let h = Harness(cfg())
        h.run(40)
        h.now += 600 // laptop asleep for 10 min
        let ev = h.s.tick(now: h.now, signals: h.signals)
        XCTAssertEqual(ev, [.awayCredited(.long)])
        XCTAssertEqual(h.s.accrued, 0, "sleep time is not screen time")
    }

    func testReadingWithoutInputBelowThresholdStillCountsAsScreenTime() {
        let h = Harness(cfg { $0.awayThreshold = 180 })
        h.run(61, idleGrows: true)
        XCTAssertEqual(h.s.phase, .onBreak)
    }

    // MARK: Pause / settings

    func testManualPauseAndResume() {
        let h = Harness(cfg())
        h.run(20)
        XCTAssertEqual(h.s.pause(), [.pausedChanged(true)])
        h.run(500)
        XCTAssertEqual(h.s.phase, .paused, "stays paused until resumed")
        XCTAssertEqual(h.s.accrued, 20, accuracy: 0.001, "no screen time while paused")
        XCTAssertEqual(h.s.resume(now: h.now), [.pausedChanged(false)])
        h.run(40)
        XCTAssertEqual(h.s.phase, .onBreak)
    }

    func testPauseDuringBreakEndsIt() {
        let h = Harness(cfg())
        h.run(61)
        XCTAssertEqual(h.s.pause(), [.breakEnded(completed: false), .pausedChanged(true)])
    }

    func testUpdateSettingsMovesDueTime() {
        let h = Harness(cfg())
        h.run(10)
        var c = h.s.settings
        c.workInterval = 30
        h.s.update(settings: c)
        h.run(20)
        XCTAssertEqual(h.s.phase, .onBreak)
    }

    func testDefaultIsTwentySecondsEveryTwentyMinutes() {
        let d = Settings()
        XCTAssertEqual(d.workInterval, 20 * 60)
        XCTAssertEqual(d.shortBreakDuration, 20)
        XCTAssertEqual(d.longBreakEvery, 0, "no long breaks unless turned on")
        let s = BreakScheduler(settings: d)
        var now = Date()
        var events: [SchedulerEvent] = []
        s.tick(now: now, signals: Signals())
        for _ in 0..<(20 * 60) {
            now += 1
            events += s.tick(now: now, signals: Signals())
        }
        XCTAssertEqual(events.last, .breakStarted(.short, duration: 20))
    }

    func testSettingsDecodeFillsMissingKeys() {
        let data = #"{"workInterval": 600, "bogus": 1}"#.data(using: .utf8)!
        let s = Settings.decode(data)
        XCTAssertEqual(s.workInterval, 600)
        XCTAssertEqual(s.shortBreakDuration, Settings().shortBreakDuration)
        XCTAssertEqual(s.ignoredCameraApps, ["local.posture"], "older saves get the new default")
        XCTAssertEqual(Settings.decode(Data("garbage".utf8)), Settings())
        let round = Settings.decode(try! JSONEncoder().encode(cfg()))
        XCTAssertEqual(round, cfg())
    }
}
