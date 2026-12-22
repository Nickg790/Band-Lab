import Foundation
import CoreMotion

/// Steps counted by the iPhone's own motion chip (CMPedometer), used as the source for the day's step total
/// when the band's step data isn't available — e.g. after the WHOOP firmware data lock, which stops the band
/// from reporting motion and history. Counts from the start of the current day and keeps itself live.
///
/// The permission string is `NSMotionUsageDescription` in project.yml; the first query prompts for Motion &
/// Fitness access. If the device has no step counting (or access is denied), `stepsToday` simply stays nil.
final class Pedometer: ObservableObject {
    static let shared = Pedometer()

    @Published private(set) var stepsToday: Int?

    private let pedometer = CMPedometer()
    private var updating = false
    private var nudged = false       // did we kick DayTracker once after the first reading of the day?
    private var dayStart = Calendar.current.startOfDay(for: Date())

    private init() {}

    /// Start (or refresh) counting from the start of today. Safe to call repeatedly (e.g. from `.onAppear`);
    /// handles the day rolling over while the app is open.
    func start() {
        guard CMPedometer.isStepCountingAvailable() else { return }
        let today = Calendar.current.startOfDay(for: Date())
        if today != dayStart {
            dayStart = today
            pedometer.stopUpdates()
            updating = false
            nudged = false
            DispatchQueue.main.async { self.stepsToday = nil }
        }
        // Immediate backfill for the figure, then live updates to keep it current.
        pedometer.queryPedometerData(from: dayStart, to: Date()) { [weak self] data, _ in
            guard let n = data?.numberOfSteps.intValue else { return }
            self?.publish(n)
        }
        guard !updating else { return }
        updating = true
        pedometer.startUpdates(from: dayStart) { [weak self] data, _ in
            guard let n = data?.numberOfSteps.intValue else { return }
            self?.publish(n)
        }
    }

    private func publish(_ n: Int) {
        DispatchQueue.main.async {
            // numberOfSteps is cumulative from dayStart; keep the max seen to avoid any transient dip.
            self.stepsToday = max(self.stepsToday ?? 0, n)
            // The minute timer picks up later changes; nudge once so the first reading shows without the wait.
            if !self.nudged { self.nudged = true; DayTracker.shared.refresh() }
        }
    }
}
