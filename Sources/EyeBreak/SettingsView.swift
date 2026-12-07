import AppKit
import SwiftUI
import EyeBreakCore

/// SwiftUI also has a `Settings` type, so the app target uses this name.
typealias AppSettings = EyeBreakCore.Settings

enum SettingsStore {
    static let key = "settings"

    static func load() -> AppSettings {
        UserDefaults.standard.data(forKey: key).map(AppSettings.decode) ?? AppSettings()
    }

    static func save(_ s: AppSettings) {
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: key) }
    }
}

final class SettingsModel: ObservableObject {
    @Published var s: AppSettings {
        didSet { if s != oldValue { onChange(s) } }
    }
    let onChange: (AppSettings) -> Void

    init(_ s: AppSettings, onChange: @escaping (AppSettings) -> Void) {
        self.s = s
        self.onChange = onChange
    }
}

struct SettingsView: View {
    @ObservedObject var m: SettingsModel

    var body: some View {
        Form {
            Section("Breaks") {
                Toggle("Allow skipping breaks", isOn: $m.s.allowSkipping)
                Text(m.s.allowSkipping
                     ? "Breaks show Skip and Snooze buttons, and Esc twice ends a break."
                     : "Breaks can't be skipped or ended early. You can still postpone from the heads-up or pause EyeBreak.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper(value: minutes(\.workInterval), in: 1...120) {
                    Text("Break every **\(Int(m.s.workInterval / 60)) min** of screen time")
                }
                Stepper(value: $m.s.shortBreakDuration, in: 5...300, step: 5) {
                    Text("Short break: **\(Int(m.s.shortBreakDuration)) s**")
                }
                Stepper(value: $m.s.longBreakEvery, in: 0...10) {
                    Text(m.s.longBreakEvery == 0 ? "Long breaks: **off**" : "Every **\(ordinal(m.s.longBreakEvery))** break is long")
                }
                Stepper(value: minutes(\.longBreakDuration), in: 1...30) {
                    Text("Long break: **\(Int(m.s.longBreakDuration / 60)) min**")
                }
                .disabled(m.s.longBreakEvery == 0)
                Stepper(value: $m.s.headsUpLead, in: 0...60, step: 5) {
                    Text(m.s.headsUpLead == 0 ? "No heads-up" : "Heads-up **\(Int(m.s.headsUpLead)) s** before")
                }
            }

            Section("Snooze") {
                Stepper(value: minutes(\.snoozeDuration), in: 1...30) {
                    Text("Snooze for **\(Int(m.s.snoozeDuration / 60)) min**")
                }
                Stepper(value: $m.s.maxSnoozesPerBreak, in: 0...5) {
                    Text("Up to **\(m.s.maxSnoozesPerBreak)** snoozes per break")
                }
            }

            Section {
                Toggle("Calls and meetings", isOn: $m.s.pauseDuringCalls)
                Toggle("Camera on", isOn: $m.s.pauseWhenCameraOn)
                Toggle("Presenting (Keynote, PowerPoint in full screen)", isOn: $m.s.pauseForPresentations)
                Toggle("Watching a video in full screen", isOn: $m.s.pauseForFullscreenMedia)
                Stepper(value: $m.s.resumeDelay, in: 0...300, step: 15) {
                    Text("Afterwards, wait **\(Int(m.s.resumeDelay)) s** before the break")
                }
            } header: {
                Text("Smart Pause: hold breaks during")
            } footer: {
                Text("A call is any app using the microphone, or a meeting app (Zoom, Teams, FaceTime, Tencent Meeting, Slack huddles, …) with audio open, so muted calls count too. The held break comes after the call ends.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                AppList(ids: $m.s.ignoredCameraApps)
            } header: {
                Text("Ignore the camera while these apps are running")
            } footer: {
                Text("For apps that keep the camera on all the time, like Posture. Calls are still caught by the microphone.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Typing and time away") {
                Toggle("Wait for a pause in typing", isOn: $m.s.waitWhileTyping)
                Toggle("Time away counts as a break", isOn: $m.s.creditAwayTime)
                Stepper(value: minutes(\.awayThreshold), in: 1...15) {
                    Text("Away after **\(Int(m.s.awayThreshold / 60)) min** without keyboard or mouse")
                }
            }

            Section("Focus apps: hold breaks while these are in front") {
                AppList(ids: $m.s.focusApps)
            }

            Section("Don't treat microphone use by these apps as a call") {
                AppList(ids: $m.s.ignoredMicApps)
            }

            Section("Privacy") {
                Toggle("Hide breaks from screen sharing and recordings", isOn: $m.s.hideFromScreenRecordings)
            }

            Section {
                Button("Restore Defaults") { m.s = AppSettings() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 680)
    }

    private func minutes(_ kp: WritableKeyPath<AppSettings, TimeInterval>) -> Binding<Int> {
        Binding(get: { Int((m.s[keyPath: kp] / 60).rounded()) },
                set: { m.s[keyPath: kp] = TimeInterval($0 * 60) })
    }

    private func ordinal(_ n: Int) -> String {
        switch n {
        case 1: return "1st"
        case 2: return "2nd"
        case 3: return "3rd"
        default: return "\(n)th"
        }
    }
}

struct AppList: View {
    @Binding var ids: [String]

    var body: some View {
        ForEach(ids, id: \.self) { id in
            HStack {
                Text(Self.name(for: id))
                Spacer()
                Text(id).font(.caption).foregroundStyle(.secondary)
                Button {
                    ids.removeAll { $0 == id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
            }
        }
        Menu("Add a running app…") {
            ForEach(Self.runningApps().filter { !ids.contains($0.id) }, id: \.id) { app in
                Button(app.name) { ids.append(app.id) }
            }
        }
    }

    static func runningApps() -> [(id: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy != .prohibited && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func name(for id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return id
    }
}
