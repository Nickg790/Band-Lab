import Foundation

/// Nightly readiness check (band connected, battery, alarm confirmed). Owned by the reliability helper (A).
final class BedtimeCheck {
    static let shared = BedtimeCheck()
    func start() {}
}
