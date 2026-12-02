import Foundation

/// Daily backup of the database to a folder the user picks (iCloud Drive / OneDrive). Owned by helper D.
final class CloudBackup {
    static let shared = CloudBackup()
    func start() {}
}
