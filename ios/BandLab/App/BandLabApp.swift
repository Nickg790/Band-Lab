import SwiftUI

@main
struct BandLabApp: App {
    @StateObject private var link = BandLink.shared
    @StateObject private var engine = Engine.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(link)
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: phase) { _, now in
            if now == .active { link.syncNow(); engine.recompute() }
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            TodayView().tabItem { Label("Today", systemImage: "circle.circle") }
            LiveView().tabItem { Label("Live", systemImage: "waveform.path.ecg") }
            TrendsView().tabItem { Label("Trends", systemImage: "chart.xyaxis.line") }
            JournalView().tabItem { Label("Check-in", systemImage: "checklist") }
            SettingsView().tabItem { Label("More", systemImage: "gearshape") }
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.24, green: 0.53, blue: 0.90)
    static let sleep = Color(red: 0.45, green: 0.56, blue: 0.95)
    static let strain = Color(red: 0.23, green: 0.62, blue: 0.95)
    static let card = Color(white: 0.11)
    static let line = Color(white: 0.2)

    /// Recovery colour bands, like a traffic light: low / medium / high.
    static func recovery(_ v: Double?) -> Color {
        guard let v else { return .gray }
        if v >= 67 { return Color(red: 0.05, green: 0.64, blue: 0.05) }
        if v >= 34 { return Color(red: 0.98, green: 0.70, blue: 0.10) }
        return Color(red: 0.82, green: 0.23, blue: 0.23)
    }
}
