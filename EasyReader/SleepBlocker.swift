import Foundation

@MainActor
final class SleepBlocker {
    private var activity: NSObjectProtocol?
    private(set) var options: ProcessInfo.ActivityOptions?

    func update(reading: Bool, keepDisplayAwake: Bool) {
        var wanted: ProcessInfo.ActivityOptions? = reading ? [.idleSystemSleepDisabled, .userInitiated] : nil
        if reading, keepDisplayAwake { wanted?.insert(.idleDisplaySleepDisabled) }
        guard wanted != options else { return }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = wanted.map { ProcessInfo.processInfo.beginActivity(options: $0, reason: "Reading aloud") }
        options = wanted
    }
}
