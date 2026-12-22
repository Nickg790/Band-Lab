import SwiftUI
import UIKit

@main
struct BandLabApp: App {
    @StateObject private var link = BandLink.shared
    @StateObject private var engine = Engine.shared
    @StateObject private var tracker = DayTracker.shared
    @Environment(\.scenePhase) private var phase

    init() {
        // Background services: each hooks into .bandTick / .bandSynced / .bandEvent itself.
        Notifier.requestPermission()
        BedtimeCheck.shared.start()
        BandAlerts.shared.start()
        WidgetBridge.shared.start()
        CloudBackup.shared.start()
        BatteryWatch.shared.start()
        _ = SexSession.shared      // created on the main thread before heart rate arrives
        WeeklyReportNotifier.refresh()
        Theme.applyBarAppearance()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(link)
                .environmentObject(engine)
                .environmentObject(tracker)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: phase) { _, now in
            if now == .active { link.syncNow(); engine.recompute(); tracker.start(); Pedometer.shared.start() } else { tracker.stop() }
        }
    }
}

struct ContentView: View {
    @ObservedObject private var wake = WakeGuard.shared
    var body: some View {
        TabView {
            TodayView().tabItem { Label("Today", systemImage: "circle.circle") }
            LiveView().tabItem { Label("Live", systemImage: "waveform.path.ecg") }
            TrainView().tabItem { Label("Train", systemImage: "dumbbell.fill") }
            TrendsView().tabItem { Label("Trends", systemImage: "chart.xyaxis.line") }
            SettingsView().tabItem { Label("More", systemImage: "gearshape") }   // the morning check-in is in More
        }
        .background(Theme.bg.ignoresSafeArea())
        .fullScreenCover(isPresented: Binding(get: { wake.ringing && AlarmConfig.current.antiSnooze }, set: { _ in })) {
            WakeUpView()
        }
    }
}

enum Theme {
    // Brand / metric colours
    static let accent = Color(red: 0.24, green: 0.53, blue: 0.90)
    static let sleep = Color(red: 0.45, green: 0.56, blue: 0.95)
    static let strain = Color(red: 0.23, green: 0.62, blue: 0.95)

    // Surfaces: pure black screen, slightly lifted cards with a hairline edge for depth.
    static let bg = Color.black
    static let card = Color(red: 0.075, green: 0.082, blue: 0.094)
    static let cardHigh = Color(red: 0.115, green: 0.125, blue: 0.14)      // nested tiles / pressed state
    static let cardEdge = Color.white.opacity(0.07)                          // card hairline stroke
    static let line = Color(white: 0.2)
    static let track = Color.white.opacity(0.08)                             // empty part of rings and bars
    static let secondaryText = Color(white: 0.62)
    static let cornerRadius: CGFloat = 18

    // Traffic-light colours (tuned to read well on the dark background)
    static let green = Color(red: 0.16, green: 0.78, blue: 0.35)
    static let yellow = Color(red: 0.99, green: 0.76, blue: 0.13)
    static let red = Color(red: 0.95, green: 0.30, blue: 0.30)

    /// Recovery: red < 34 %, yellow 34–66 %, green ≥ 67 %.
    static func recovery(_ v: Double?) -> Color {
        guard let v else { return .gray }
        return v >= 67 ? green : v >= 34 ? yellow : red
    }

    /// Sleep performance: red < 70 % (poor), yellow 70–84 % (sufficient), green ≥ 85 % (optimal).
    static func sleepPerformance(_ v: Double?) -> Color {
        guard let v else { return .gray }
        return v >= 85 ? green : v >= 70 ? yellow : red
    }

    /// A metric vs your usual value: green = at or better than usual, yellow = a bit worse, red = clearly worse.
    static func versusUsual(_ value: Double?, usual: Double?, higherIsBetter: Bool?) -> Color {
        guard let v = value, let b = usual, let good = higherIsBetter, b != 0 else { return .primary }
        let change = (v - b) / abs(b) * (good ? 1 : -1)
        return change >= -0.03 ? green : change > -0.10 ? yellow : red
    }

    /// Big rounded numbers used for scores and stat values.
    static func number(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    /// Black, opaque tab and navigation bars with rounded bold titles (called once at app start).
    static func applyBarAppearance() {
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = .black
        tab.shadowColor = UIColor(white: 1, alpha: 0.08)
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = .black
        nav.shadowColor = .clear
        nav.largeTitleTextAttributes = [.font: rounded(32, .heavy), .foregroundColor: UIColor.white]
        nav.titleTextAttributes = [.font: rounded(17, .bold), .foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
    }

    private static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let d = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: d, size: size)
    }
}
