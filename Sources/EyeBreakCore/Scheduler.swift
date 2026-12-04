import Foundation

public enum BreakKind {
    case short, long
}

public enum Phase {
    /// Counting screen time toward the next break.
    case working
    /// A break is about to start; the heads-up is showing.
    case headsUp
    /// A break is due but held by Smart Pause (call, presentation, ...).
    case deferred
    /// The break overlay is showing.
    case onBreak
    /// Nobody at the computer; screen time is not counted.
    case away
    /// Turned off by the user until resumed.
    case paused
}

public enum SchedulerEvent: Equatable {
    case headsUpShown
    case headsUpHidden
    case breakStarted(BreakKind, duration: TimeInterval)
    case breakEnded(completed: Bool)
    case deferred(PauseReason)
    case awayCredited(BreakKind)
    case pausedChanged(Bool)
}

/// The break timer. Pure logic: the app feeds it the time and a `Signals` snapshot once a second,
/// and acts on the events it returns. Screen time only accrues while someone is at the computer.
public final class BreakScheduler {
    public private(set) var settings: Settings
    public private(set) var phase: Phase = .working
    /// Screen time since the last break.
    public private(set) var accrued: TimeInterval = 0
    /// Screen time at which the next break is due (grows when snoozed).
    public private(set) var dueAt: TimeInterval
    public private(set) var breaksSinceLong = 0
    public private(set) var snoozesUsed = 0
    public private(set) var pauseReason: PauseReason?
    public private(set) var currentBreak: (kind: BreakKind, endsAt: Date)?

    private var lastTick: Date?
    private var clearSince: Date?
    private var typingWaitStart: Date?
    private var awaySince: Date?
    private var awayCredit: BreakKind?
    private let ownBundleID: String?

    public init(settings: Settings, ownBundleID: String? = nil) {
        self.settings = settings
        self.dueAt = settings.workInterval
        self.ownBundleID = ownBundleID
    }

    public var nextKind: BreakKind {
        settings.longBreakEvery > 0 && breaksSinceLong + 1 >= settings.longBreakEvery ? .long : .short
    }

    public var secondsToBreak: TimeInterval { max(0, dueAt - accrued) }

    public func breakRemaining(now: Date) -> TimeInterval? {
        currentBreak.map { max(0, $0.endsAt.timeIntervalSince(now)) }
    }

    public var snoozesLeft: Int { max(0, settings.maxSnoozesPerBreak - snoozesUsed) }
    /// Snoozing is offered right now (a running break can only be snoozed when skipping is allowed).
    public var canSnooze: Bool { snoozesLeft > 0 && (phase != .onBreak || settings.allowSkipping) }
    /// Skip and end-break controls are offered.
    public var canSkip: Bool { settings.allowSkipping }

    public func duration(of kind: BreakKind) -> TimeInterval {
        kind == .long ? settings.longBreakDuration : settings.shortBreakDuration
    }

    // MARK: Tick

    @discardableResult
    public func tick(now: Date, signals: Signals) -> [SchedulerEvent] {
        var events: [SchedulerEvent] = []
        let dt = lastTick.map { max(0, now.timeIntervalSince($0)) } ?? 0
        lastTick = now
        pauseReason = smartPauseReason(signals, settings, ownBundleID: ownBundleID)

        if phase == .paused { return events }

        if phase == .onBreak {
            if let b = currentBreak, now >= b.endsAt {
                finishBreak()
                events.append(.breakEnded(completed: true))
            }
            return events
        }

        // Sleep or a stalled app: the gap itself was time away.
        let slept = dt > settings.sleepGapThreshold
        if slept && settings.creditAwayTime {
            awayCredit = nil
            creditAway(for: dt, events: &events)
            awayCredit = nil
        }

        // Sitting still in a call or watching a video is not being away; only a locked screen is.
        let away = signals.screenLocked || (signals.idleSeconds >= settings.awayThreshold && pauseReason == nil)
        if away {
            if phase != .away {
                if phase == .headsUp { events.append(.headsUpHidden) }
                phase = .away
                awaySince = now.addingTimeInterval(-(signals.screenLocked ? 0 : signals.idleSeconds))
                // The quiet minutes before we could tell you'd left weren't screen time either.
                // (This tick's dt was never added, hence `- dt`.)
                accrued = max(0, accrued - max(0, signals.idleSeconds - dt))
                awayCredit = nil
                clearSince = nil
                typingWaitStart = nil
            }
            if settings.creditAwayTime, let since = awaySince {
                creditAway(for: now.timeIntervalSince(since), events: &events)
            }
            return events
        }
        if phase == .away {
            phase = .working
            awaySince = nil
            awayCredit = nil
        }

        if !slept { accrued += dt }
        advance(now: now, signals: signals, events: &events)
        return events
    }

    private func advance(now: Date, signals: Signals, events: inout [SchedulerEvent]) {
        // At most a couple of transitions per tick (working -> headsUp -> onBreak).
        for _ in 0..<3 {
            let remaining = dueAt - accrued
            switch phase {
            case .working:
                guard remaining <= settings.headsUpLead else { return }
                if let reason = pauseReason {
                    guard remaining <= 0 else { return } // hold quietly until due
                    phase = .deferred
                    clearSince = nil
                    events.append(.deferred(reason))
                    return
                }
                phase = .headsUp
                events.append(.headsUpShown)

            case .headsUp:
                if let reason = pauseReason {
                    events.append(.headsUpHidden)
                    typingWaitStart = nil
                    if remaining <= 0 {
                        phase = .deferred
                        clearSince = nil
                        events.append(.deferred(reason))
                    } else {
                        phase = .working
                    }
                    return
                }
                guard remaining <= 0 else { return }
                if settings.waitWhileTyping && signals.keyIdleSeconds < settings.typingQuietPeriod {
                    let start = typingWaitStart ?? now
                    typingWaitStart = start
                    if now.timeIntervalSince(start) < settings.typingMaxWait { return }
                }
                events.append(.headsUpHidden)
                startBreak(nextKind, now: now, events: &events)
                return

            case .deferred:
                if pauseReason != nil {
                    clearSince = nil
                    return
                }
                let since = clearSince ?? now
                clearSince = since
                guard now.timeIntervalSince(since) >= settings.resumeDelay else { return }
                clearSince = nil
                // Give a fresh heads-up before the held break.
                dueAt = accrued + settings.headsUpLead
                phase = .working

            case .onBreak, .away, .paused:
                return
            }
        }
    }

    private func creditAway(for duration: TimeInterval, events: inout [SchedulerEvent]) {
        if duration >= settings.longBreakDuration && awayCredit != .long {
            awayCredit = .long
            resetCycle()
            breaksSinceLong = 0
            events.append(.awayCredited(.long))
        } else if duration >= settings.shortBreakDuration && awayCredit == nil {
            awayCredit = .short
            resetCycle()
            breaksSinceLong += 1
            events.append(.awayCredited(.short))
        }
    }

    // MARK: Actions

    /// Starts a break right away (from the menu, a shortcut or the heads-up).
    @discardableResult
    public func takeBreakNow(_ kind: BreakKind? = nil, now: Date) -> [SchedulerEvent] {
        var events: [SchedulerEvent] = []
        if phase == .onBreak { return events }
        if phase == .headsUp { events.append(.headsUpHidden) }
        if phase == .paused { events.append(.pausedChanged(false)) }
        startBreak(kind ?? nextKind, now: now, events: &events)
        return events
    }

    /// Pushes the next break back by the snooze length. Returns no events if no snoozes are left.
    @discardableResult
    public func snooze(now: Date) -> [SchedulerEvent] {
        guard canSnooze, [.working, .headsUp, .deferred, .onBreak].contains(phase) else { return [] }
        var events: [SchedulerEvent] = []
        if phase == .headsUp { events.append(.headsUpHidden) }
        if phase == .onBreak {
            currentBreak = nil
            events.append(.breakEnded(completed: false))
        }
        snoozesUsed += 1
        dueAt = accrued + settings.snoozeDuration
        phase = .working
        typingWaitStart = nil
        clearSince = nil
        return events
    }

    /// Skips the current break, or the upcoming one.
    @discardableResult
    public func skip(now: Date) -> [SchedulerEvent] {
        guard settings.allowSkipping else { return [] }
        var events: [SchedulerEvent] = []
        switch phase {
        case .onBreak:
            finishBreak()
            events.append(.breakEnded(completed: false))
        case .headsUp:
            events.append(.headsUpHidden)
            finishBreak(kind: nextKind)
        case .working, .deferred:
            finishBreak(kind: nextKind)
        case .away, .paused:
            break
        }
        return events
    }

    /// Turns breaks off until `resume`.
    @discardableResult
    public func pause() -> [SchedulerEvent] {
        var events: [SchedulerEvent] = []
        if phase == .headsUp { events.append(.headsUpHidden) }
        if phase == .onBreak {
            currentBreak = nil
            events.append(.breakEnded(completed: false))
        }
        phase = .paused
        events.append(.pausedChanged(true))
        return events
    }

    @discardableResult
    public func resume(now: Date) -> [SchedulerEvent] {
        guard phase == .paused else { return [] }
        phase = .working
        lastTick = now
        return [.pausedChanged(false)]
    }

    public func update(settings new: Settings) {
        let snoozed = dueAt != settings.workInterval
        settings = new
        if !snoozed { dueAt = new.workInterval }
    }

    // MARK: Internals

    private func startBreak(_ kind: BreakKind, now: Date, events: inout [SchedulerEvent]) {
        let length = duration(of: kind)
        currentBreak = (kind, now.addingTimeInterval(length))
        phase = .onBreak
        typingWaitStart = nil
        clearSince = nil
        events.append(.breakStarted(kind, duration: length))
    }

    private func finishBreak(kind: BreakKind? = nil) {
        let k = kind ?? currentBreak?.kind ?? nextKind
        if k == .long { breaksSinceLong = 0 } else { breaksSinceLong += 1 }
        currentBreak = nil
        resetCycle()
        phase = .working
    }

    private func resetCycle() {
        accrued = 0
        dueAt = settings.workInterval
        snoozesUsed = 0
        typingWaitStart = nil
        clearSince = nil
    }
}
