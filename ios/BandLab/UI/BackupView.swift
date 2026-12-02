import SwiftUI
import UniformTypeIdentifiers

/// Cloud backup settings: pick a folder in the Files app (iCloud Drive, OneDrive, ...) and Band Lab copies the
/// database there once a day. The cloud app then syncs that folder to your computer.
struct BackupView: View {
    @ObservedObject private var backup = CloudBackup.shared
    @State private var picking = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder", value: backup.folderName ?? "Not chosen")
                Button(backup.folderName == nil ? "Choose folder" : "Change folder") { picking = true }
            } header: { Text("Destination") } footer: {
                Text("Pick a folder in iCloud Drive or OneDrive (or any Files location). Its cloud app syncs the backups to your PC automatically.")
            }

            Section {
                LabeledContent("Last backup", value: backup.lastBackup.map {
                    $0.formatted(date: .abbreviated, time: .shortened)
                } ?? "Never")
                if let size = backup.lastSize {
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
                Button {
                    backup.backUpNow()
                } label: {
                    HStack {
                        Text("Back up now")
                        if backup.running { Spacer(); ProgressView() }
                    }
                }
                .disabled(backup.folderName == nil || backup.running)
                if let error = backup.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.red)
                    if backup.accessLost {
                        Button("Choose the folder again") { picking = true }
                    }
                }
            } header: { Text("Status") } footer: {
                Text("Once a day Band Lab saves bandlab-YYYY-MM-DD.sqlite (the whole database) and nights.csv (one row per night, for spreadsheets). The newest \(CloudBackup.keepCopies) copies are kept, older ones are deleted. Backups run when the app opens or in the background while the band is connected.")
            }
        }
        .navigationTitle("Backup")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { backup.setFolder(url) }
        }
    }
}
