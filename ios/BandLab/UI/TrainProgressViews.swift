import SwiftUI
import Charts
import PhotosUI
import UIKit

// Train tab: workout summary, Progress page, Food page and plan settings.

// MARK: - Workout summary

/// Sheet shown after Finish (and from a "Done today" card).
struct TrainSummaryView: View {
    let workout: TWorkout
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TrainSummaryContent(workout: workout)
                .navigationTitle("Workout done")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct TrainSummaryContent: View {
    let workout: TWorkout
    var deletable = false
    @ObservedObject private var coach = TrainCoach.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    private var w: TWorkout { workout }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                head
                if let prs = w.prs, !prs.isEmpty { bests(prs) }
                if let s = w.hrSeries, s.count > 6 { heart(s) }
                exercises
                if deletable {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete this workout", systemImage: "trash").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .confirmationDialog("Delete this workout?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { coach.delete(w); dismiss() }
        } message: { Text("Its sets stop counting toward targets and bests.") }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PillLabel("Day \(w.day)", color: Theme.accent)
                Text(w.startedAt.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            Text(w.title).font(Theme.number(22, .heavy))
            DetailStatRow(stats: [
                DetailStat(label: "Sets", value: "\(w.sets)"),
                DetailStat(label: "Minutes", value: "\(Int(w.minutes.rounded()))", color: w.minutes > 50 ? Theme.yellow : .primary),
                DetailStat(label: "Strain", value: w.strain.map { String(format: "%.1f", $0) } ?? "–", color: Theme.strain),
                DetailStat(label: "kcal", value: w.calories.map { "\(Int($0.rounded()))" } ?? "–"),
            ])
            if w.avgHR != nil || w.recovery != nil {
                HStack(spacing: 14) {
                    if let a = w.avgHR { Label("avg \(Int(a.rounded()))", systemImage: "heart") }
                    if let m = w.maxHR { Label("max \(Int(m.rounded()))", systemImage: "heart.fill") }
                    if let r = w.recovery {
                        Label("\(Int(r.rounded()))% recovery", systemImage: "bolt.heart").foregroundStyle(Theme.recovery(r))
                    }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
            if w.hrSeries == nil {
                Text("No heart rate for this workout: wear the band with Band Lab connected to get strain, calories and zones.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private func bests(_ prs: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(prs.count == 1 ? "New best" : "\(prs.count) new bests", systemImage: "trophy.fill")
                .font(.headline).foregroundStyle(Theme.yellow)
            ForEach(prs, id: \.self) { Text($0).font(.subheadline) }
        }
        .cardStyle(tint: Theme.yellow)
    }

    private func heart(_ s: [Int]) -> some View {
        let lo = Double((s.min() ?? 60) - 8), hi = Double((s.max() ?? 180) + 6)
        let marks = w.ex.flatMap(\.sets).compactMap(\.doneAt).map { $0.timeIntervalSince(w.startedAt) / 60 }
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Heart rate", trailing: "dashes = sets")
            Chart {
                ForEach(marks.indices, id: \.self) { i in
                    RuleMark(x: .value("Set", marks[i]))
                        .foregroundStyle(Theme.accent.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
                ForEach(s.indices, id: \.self) { i in
                    AreaMark(x: .value("Minute", Double(i) / 6), yStart: .value("Low", lo), yEnd: .value("HR", Double(s[i])))
                        .foregroundStyle(LinearGradient(colors: [Theme.red.opacity(0.35), Theme.red.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Minute", Double(i) / 6), y: .value("HR", Double(s[i])))
                        .foregroundStyle(Theme.red)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.monotone)
                }
            }
            .chartYScale(domain: lo...hi)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { v in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel { if let m = v.as(Double.self) { Text("\(Int(m))m") } }
                }
            }
            .frame(height: 150)
            if let z = w.zoneMinutes { ZoneBar(minutes: z) }
            let drops = w.ex.flatMap(\.sets).compactMap(\.drop60)
            if !drops.isEmpty {
                let avg = Double(drops.reduce(0, +)) / Double(drops.count)
                Text("Heart rate fell \(Int(avg.rounded())) bpm on average in the first minute of rest. 20+ is good; it rises as you get fitter.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private var exercises: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Sets")
            ForEach(w.ex) { e in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(e.group.color).frame(width: 6, height: 6)
                        Text(e.name).font(.subheadline.weight(.semibold))
                    }
                    Text(e.sets.map { TrainMath.setText($0) + ($0.peakHR.map { " ♥\($0)" } ?? "") }.joined(separator: "  ·  "))
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .cardStyle()
    }
}

/// Minutes in heart-rate zones 1-5 as one stacked bar with a legend.
struct ZoneBar: View {
    let minutes: [Double]

    var body: some View {
        let z = Array(minutes.dropFirst().prefix(5))
        let total = max(0.01, z.reduce(0, +))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(z.indices, id: \.self) { i in
                        if z[i] > 0 {
                            RoundedRectangle(cornerRadius: 3).fill(HeartZones.color(i + 1))
                                .frame(width: max(3, (g.size.width - 8) * z[i] / total))
                        }
                    }
                }
            }
            .frame(height: 10)
            HStack(spacing: 10) {
                ForEach(z.indices, id: \.self) { i in
                    HStack(spacing: 3) {
                        Circle().fill(HeartZones.color(i + 1)).frame(width: 6, height: 6)
                        Text("Z\(i + 1) \(Int(z[i].rounded()))m").font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Progress page

struct TrainProgressPage: View {
    @ObservedObject private var coach = TrainCoach.shared
    @State private var showAll = false

    var body: some View {
        VStack(spacing: 12) {
            SectionHeader("This week", trailing: "\(coach.weekDone) of 4 workouts")
            weekCard
            SectionHeader("Body weight", trailing: "aim: −0.5 to −1 lb a week")
            WeightCard()
            SectionHeader("Best lifts", trailing: "first → best")
            bestCard
            SectionHeader("History", trailing: coach.history.isEmpty ? nil : "\(coach.history.count) workouts")
            historyCard
            SectionHeader("How it works")
            TrainRulesCard()
        }
    }

    private var weekCard: some View {
        let from = TrainMath.weekStart(start: coach.prefs.blockStart, today: coach.today)
        let done = TrainMath.setsByGroup(coach.history, draft: coach.draft, from: from)
        let targets = TrainMath.weekTargets(week: max(1, min(3, coach.block.week)))
        let groups = MuscleGroup.allCases.filter { (targets[$0] ?? 0) > 0 || (done[$0] ?? 0) > 0 }
        let week = coach.history.filter { $0.date >= from }
        let strains = week.compactMap(\.strain)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(groups) { g in
                let d = done[g] ?? 0, t = targets[g] ?? 0
                HStack(spacing: 10) {
                    Text(g.name).font(.subheadline.weight(.semibold)).frame(width: 78, alignment: .leading)
                    ProgressView(value: Double(min(d, max(t, 1))), total: Double(max(t, 1))).tint(g.color)
                    Text(t > 0 ? "\(d)/\(t)" : "\(d)").font(.caption.monospacedDigit()).foregroundStyle(d >= t && t > 0 ? Theme.green : Theme.secondaryText)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            Text("Hard sets per muscle this week vs the plan. Chest gets the most on purpose.")
                .font(.footnote).foregroundStyle(.secondary)
            if !week.isEmpty {
                Divider().overlay(Theme.line)
                HStack(spacing: 14) {
                    Label("\(Int(week.reduce(0) { $0 + $1.minutes }.rounded())) min", systemImage: "timer")
                    if !strains.isEmpty { Label(String(format: "strain %.1f avg", strains.reduce(0, +) / Double(strains.count)), systemImage: "flame") }
                    Label("\(week.reduce(0) { $0 + ($1.prs?.count ?? 0) }) bests", systemImage: "trophy")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
        }
        .cardStyle()
    }

    private var bestCard: some View {
        let bests = TrainMath.bestLifts(coach.history)
        return VStack(alignment: .leading, spacing: 10) {
            if bests.isEmpty {
                Text("Finish a workout and your best set on each exercise shows up here, with how far it has come.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(bests) { b in
                HStack(spacing: 10) {
                    Circle().fill(b.group.color).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(b.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(b.bodyweight ? "\(b.first.reps) → \(b.best.reps) reps" : "\(TrainMath.setText(strip(b.first))) → \(TrainMath.setText(strip(b.best)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    let gain = gainPct(b)
                    if gain > 0.5 {
                        Text("+\(Int(gain.rounded()))%").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(Theme.green)
                    }
                }
            }
        }
        .cardStyle()
    }

    private func strip(_ s: TSet) -> TSet { var x = s; x.effort = nil; return x }

    private func gainPct(_ b: TrainMath.BestLift) -> Double {
        let f = b.bodyweight ? Double(b.first.reps) : TrainMath.e1rm(b.first)
        let n = b.bodyweight ? Double(b.best.reps) : TrainMath.e1rm(b.best)
        return f > 0 ? (n / f - 1) * 100 : 0
    }

    private var historyCard: some View {
        let list = showAll ? coach.history : Array(coach.history.prefix(8))
        return VStack(alignment: .leading, spacing: 0) {
            if list.isEmpty {
                Text("Workouts you finish land here with their heart rate, strain and bests.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(list) { w in
                NavigationLink {
                    TrainSummaryContent(workout: w, deletable: true)
                        .navigationTitle(w.title)
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    HStack(spacing: 12) {
                        VStack(spacing: 0) {
                            Text(TrainMath.date(w.date).formatted(.dateTime.weekday(.abbreviated))).font(.caption2.weight(.bold)).foregroundStyle(Theme.secondaryText)
                            Text(TrainMath.date(w.date).formatted(.dateTime.day())).font(Theme.number(20, .heavy))
                        }
                        .frame(width: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text(line(w)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let n = w.prs?.count, n > 0 { Image(systemName: "trophy.fill").font(.caption).foregroundStyle(Theme.yellow) }
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if w.id != list.last?.id { Divider().overlay(Theme.line) }
            }
            if coach.history.count > 8 {
                Button(showAll ? "Show fewer" : "Show all \(coach.history.count)") { withAnimation { showAll.toggle() } }
                    .font(.footnote.weight(.semibold)).padding(.top, 8)
            }
        }
        .cardStyle()
    }

    private func line(_ w: TWorkout) -> String {
        var parts = ["\(w.sets) sets", "\(Int(w.minutes.rounded())) min"]
        if let s = w.strain { parts.append(String(format: "strain %.1f", s)) }
        if let c = w.calories { parts.append("\(Int(c.rounded())) kcal") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Body weight

struct WeightCard: View {
    @ObservedObject private var coach = TrainCoach.shared
    @State private var lb = ""
    @State private var waist = ""
    @FocusState private var typing: Bool

    var body: some View {
        let e = coach.weighIns
        let today = coach.today
        let avg = TrainMath.avgWeight(e, at: today)
        let trend = TrainMath.weightTrend(e, today: today, week: coach.block.week)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                stat("Latest", e.last.map { String(format: "%.1f", $0.lb) } ?? "–", unit: "lb")
                stat("7-day avg", avg.map { String(format: "%.1f", $0) } ?? "–", unit: "lb")
                if let a = avg {
                    let c = a - coach.prefs.startLb
                    stat("Since start", String(format: "%@%.1f", c > 0 ? "+" : c < 0 ? "−" : "", abs(c)), unit: "lb",
                         color: c > 0.3 ? Theme.yellow : Theme.green)
                }
            }
            if e.count >= 2 { chart(e) }
            Text(trend?.advice ?? "Weigh in every morning after the bathroom, before food or water. Two weeks of weigh-ins give the trend; single days swing 1–3 lb with water.")
                .font(.footnote).foregroundStyle(trend == nil ? Color.secondary : Color.primary)
            HStack(spacing: 8) {
                TextField("", text: $lb, prompt: Text("Today, lb"))
                    .keyboardType(.decimalPad).focused($typing)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                TextField("", text: $waist, prompt: Text("Waist, in"))
                    .keyboardType(.decimalPad).focused($typing)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(width: 100)
                Button("Save") {
                    if let v = Double(lb.replacingOccurrences(of: ",", with: ".")) {
                        coach.logWeight(v, waist: Double(waist.replacingOccurrences(of: ",", with: ".")))
                        lb = ""; waist = ""; typing = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(Double(lb.replacingOccurrences(of: ",", with: ".")) == nil)
            }
            if !e.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(e.suffix(4).reversed())) { x in
                        HStack {
                            Text(TrainMath.date(x.day).formatted(.dateTime.weekday(.abbreviated).month().day())).font(.caption)
                            Spacer()
                            if let w = x.waist { Text(String(format: "%.1f in", w)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText) }
                            Text(String(format: "%.1f lb", x.lb)).font(.caption.weight(.semibold).monospacedDigit())
                        }
                        .contextMenu {
                            Button(role: .destructive) { coach.deleteWeight(x) } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .cardStyle()
    }

    private func stat(_ label: String, _ value: String, unit: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased()).font(.system(size: 9, weight: .heavy)).tracking(0.8).foregroundStyle(Theme.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(Theme.number(22, .heavy)).monospacedDigit().foregroundStyle(color)
                Text(unit).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
        }
    }

    private func chart(_ e: [BodyEntry]) -> some View {
        let recent = Array(e.suffix(42))
        let lo = (recent.map(\.lb).min() ?? 170) - 1, hi = (recent.map(\.lb).max() ?? 180) + 1
        let avgs: [Double] = recent.map { TrainMath.avgWeight(e, at: $0.day) ?? $0.lb }
        return Chart {
            ForEach(recent.indices, id: \.self) { i in
                PointMark(x: .value("Day", TrainMath.date(recent[i].day)), y: .value("lb", recent[i].lb))
                    .foregroundStyle(Theme.secondaryText.opacity(0.7))
                    .symbolSize(18)
            }
            ForEach(recent.indices, id: \.self) { i in
                LineMark(x: .value("Day", TrainMath.date(recent[i].day)), y: .value("7-day avg", avgs[i]))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    .interpolationMethod(.monotone)
            }
        }
        .chartYScale(domain: lo...hi)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            }
        }
        .frame(height: 120)
    }
}

// MARK: - Rules

struct TrainRulesCard: View {
    private let rules: [(String, String)] = [
        ("scalemass", "Blue numbers are the target for each set. Lift that, type what you really did if it was different, then rate it: Easy = 3+ reps left, Medium = 1–2, Hard = none, Failed = missed."),
        ("arrow.up.arrow.down", "Easy at the target or at the top of the range: the next set goes up. Failed or short: it comes down. Next workout: every set at the top, or mostly easy, means up 5 lb (dumbbells, cables) or 10 lb (machines)."),
        ("calendar", "4 days a week, 45 minutes or less. The plan rotates A → B → C → D. Week 1 has one set fewer everywhere; weeks 2–3 run as written."),
        ("bolt.heart", "Recovery from your band sets the day: green, push the last chest set to Hard; yellow, stop presses at Medium; red, one set fewer and nothing to failure."),
        ("timer", "Rest 2 min on presses, rows and pulldowns, 75 s on the rest. The band buzzes when rest is over. Your heart rate dropping 20+ bpm in the first minute is a good sign."),
        ("figure.walk", "Nothing heavy on the lower back. Sharp pain or pain down the leg: stop that exercise and get it checked."),
        ("fork.knife", "2,300–2,400 calories, 180–190 g protein, 16:8 eating window, 8–10k steps. Never below about 1,700. No multi-day fasts, water cutting or diuretics."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rules, id: \.1) { r in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: r.0).font(.subheadline).foregroundStyle(Theme.accent).frame(width: 22)
                    Text(r.1).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .cardStyle()
    }
}

// MARK: - Food page

struct TrainFoodPage: View {
    @ObservedObject private var coach = TrainCoach.shared
    @ObservedObject private var tracker = DayTracker.shared
    @ObservedObject private var ped = Pedometer.shared
    @State private var entry = ""
    @State private var estimating = false
    @State private var aiError: String?
    @State private var usedGemini = false
    @State private var showEstimate = false
    @State private var gName = ""
    @State private var gKcal = ""
    @State private var gProtein = ""
    @State private var gCarbs = ""
    @State private var gFat = ""
    @State private var mKcal = ""
    @State private var mProtein = ""
    @State private var confirmReset = false
    @State private var showScanner = false
    @State private var scanning = false
    @State private var scanError: String?
    @State private var scanned: ScannedFood?
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotoChoice = false
    @State private var showLibrary = false
    @State private var showCamera = false
    @FocusState private var entryFocused: Bool

    var body: some View {
        let f = coach.foodToday
        let p = coach.prefs
        VStack(spacing: 12) {
            TimelineView(.everyMinute) { t in windowCard(t.date) }
            SectionHeader("Today", trailing: "\(p.calories) kcal · \(p.protein) g protein")
            VStack(alignment: .leading, spacing: 12) {
                meter("Calories", value: f.kcal, target: p.calories, unit: "kcal", color: Theme.strain)
                meter("Protein", value: f.protein, target: p.protein, unit: "g", color: Theme.green)
                HStack(spacing: 16) {
                    macroPill("Carbs", f.carbs)
                    macroPill("Fat", f.fat)
                    Spacer()
                }
                entryField
                HStack(spacing: 8) { scanButton; photoButton }
                if CoachKeychain.get()?.isEmpty != false && FoodAI.available {
                    Text("Tip: add a free Gemini key in More ▸ AI coach to estimate food straight from a photo.")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
                if scanning {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Looking up the barcode…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if estimating && !showEstimate {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Estimating…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if showEstimate { estimatePreview }
                if let e = aiError { Text(e).font(.caption).foregroundStyle(Theme.secondaryText) }
                if let e = scanError { Text(e).font(.caption).foregroundStyle(Theme.secondaryText) }
                if !coach.frequentFoods.isEmpty { frequentRow }
                manualRow
                if !todayItems.isEmpty { loggedList }
                HStack {
                    Text(advice(f, p)).font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Reset") { confirmReset = true }.font(.footnote)
                        .disabled(f.kcal == 0 && f.protein == 0 && f.carbs == 0 && f.fat == 0)
                }
            }
            .cardStyle()
            SectionHeader("Movement")
            movementCard
        }
        .confirmationDialog("Clear today's food?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { coach.resetFoodToday() }
        }
        .sheet(isPresented: $showScanner) {
            BarcodeScannerSheet { code in
                showScanner = false
                lookUp(code)
            }
        }
        .sheet(item: $scanned) { f in
            ScannedFoodEditor(food: f) { name, kcal, protein, carbs, fat in
                coach.logFood(name: name, kcal: kcal, protein: protein, carbs: carbs, fat: fat)
            }
        }
        .confirmationDialog("Add a food photo", isPresented: $showPhotoChoice, titleVisibility: .visible) {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take a photo") { showCamera = true }
            }
            Button("Choose from library") { showLibrary = true }
        }
        .photosPicker(isPresented: $showLibrary, selection: $photoItem, matching: .images)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in showCamera = false; handlePhoto(img) }
                .ignoresSafeArea()
        }
        .onChange(of: photoItem) { _, item in loadLibraryPhoto(item) }
        .onAppear { ped.start() }
    }

    private var scanButton: some View {
        Button { startScan() } label: {
            Label("Scan a barcode", systemImage: "barcode.viewfinder")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(scanning)
    }

    private func startScan() {
        scanError = nil
        entryFocused = false
        showScanner = true
    }

    private var photoButton: some View {
        Button { startPhoto() } label: {
            Label("Food photo", systemImage: "camera")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(estimating || CoachKeychain.get()?.isEmpty != false)
    }

    private func startPhoto() {
        aiError = nil
        entryFocused = false
        showPhotoChoice = true
    }

    /// Load the library pick (a PhotosPickerItem) into a UIImage, then estimate from it.
    private func loadLibraryPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            photoItem = nil
            if let data, let img = UIImage(data: data) {
                handlePhoto(img)
            } else {
                aiError = "Couldn’t read that photo. Try another one."
            }
        }
    }

    private func handlePhoto(_ image: UIImage) {
        guard let key = CoachKeychain.get(), !key.isEmpty else {
            aiError = "Food photos use Gemini — add a free key in More ▸ AI coach first."
            return
        }
        guard let jpeg = image.foodUploadJPEG() else {
            aiError = "Couldn’t read that photo. Try another one."
            return
        }
        aiError = nil
        clearEstimate()
        estimating = true
        Task {
            do {
                let g = try await GeminiClient.estimateFood(photo: jpeg, key: key)
                gName = g.name.isEmpty ? "Meal photo" : g.name
                gKcal = String(g.kcal); gProtein = String(g.protein); gCarbs = String(g.carbs); gFat = String(g.fat)
                usedGemini = true
                showEstimate = true
            } catch let e as CoachError {
                aiError = e.errorDescription
            } catch {
                aiError = "Couldn’t estimate that photo. Try again, or type it above."
            }
            estimating = false
        }
    }

    private func lookUp(_ code: String) {
        scanError = nil
        scanning = true
        Task {
            do {
                let f = try await FoodLookup.lookup(code)
                scanning = false
                scanned = f
            } catch let e as FoodLookupError {
                scanning = false
                switch e {
                case .notFound:
                    scanError = "That barcode isn’t in the food database (or has no nutrition listed). Type the food above, or add the numbers by hand."
                case .network:
                    scanError = "Couldn’t reach the food database. Check your connection and try again, or enter it manually."
                }
            } catch {
                scanning = false
                scanError = "Something went wrong with that scan. Enter the food manually."
            }
        }
    }

    private var todayItems: [FoodItem] {
        coach.foodLog.filter { $0.day == coach.today }.sorted { $0.at > $1.at }
    }

    private var entryField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("", text: $entry, prompt: Text("What did you eat? e.g. plate of pasta bolognese"), axis: .vertical)
                    .lineLimit(1...3)
                    .focused($entryFocused)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button { entryFocused = false; runEstimate() } label: {
                    if estimating { ProgressView() } else { Text("Estimate").font(.subheadline.weight(.semibold)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(estimating || entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || !(FoodAI.available || CoachKeychain.get()?.isEmpty == false))
            }
            if !FoodAI.available && CoachKeychain.get()?.isEmpty != false {
                Text(FoodAI.unavailableReason + " Or add a free Gemini key in More ▸ AI coach.")
                    .font(.caption2).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func runEstimate() {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        aiError = nil
        estimating = true
        let key = CoachKeychain.get()
        Task {
            do {
                let g: MacroGuess
                if let key, !key.isEmpty {
                    do { g = try await GeminiClient.estimateFood(text, key: key); usedGemini = true }
                    catch {
                        guard FoodAI.available else { throw error }
                        g = try await FoodAI.estimate(text); usedGemini = false
                    }
                } else {
                    g = try await FoodAI.estimate(text); usedGemini = false
                }
                gName = g.name.isEmpty ? text : g.name
                gKcal = String(g.kcal); gProtein = String(g.protein); gCarbs = String(g.carbs); gFat = String(g.fat)
                showEstimate = true
            } catch let e as FoodAIError {
                if case let .unavailable(m) = e { aiError = m }
            } catch let e as CoachError {
                aiError = e.errorDescription
            } catch {
                aiError = "Couldn’t estimate that. Try rewording, or type the numbers below."
            }
            estimating = false
        }
    }

    private var estimatePreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $gName, prompt: Text("name"))
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                field($gKcal, "kcal")
                field($gProtein, "protein g")
                field($gCarbs, "carbs g")
                field($gFat, "fat g")
            }
            HStack {
                Text((usedGemini ? "Gemini estimate" : "On-device estimate") + " — tweak if needed.").font(.caption2).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button("Cancel") { clearEstimate() }.font(.footnote)
                Button("Log it") {
                    coach.logFood(name: gName, kcal: Int(gKcal) ?? 0, protein: Int(gProtein) ?? 0,
                                  carbs: Int(gCarbs) ?? 0, fat: Int(gFat) ?? 0)
                    entry = ""
                    clearEstimate()
                }
                .buttonStyle(.borderedProminent).font(.footnote)
            }
        }
        .padding(10)
        .background(Theme.cardHigh.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func clearEstimate() {
        showEstimate = false
        gName = ""; gKcal = ""; gProtein = ""; gCarbs = ""; gFat = ""
    }

    private var frequentRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FREQUENT").font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(coach.frequentFoods) { q in
                    Button { coach.logFood(name: q.name, kcal: q.kcal, protein: q.protein, carbs: q.carbs, fat: q.fat) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(q.name).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text("\(q.protein) g P · \(q.kcal) kcal").font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(q.name): \(q.protein) grams protein, \(q.kcal) calories")
                }
            }
        }
    }

    private var manualRow: some View {
        HStack(spacing: 8) {
            field($mKcal, "kcal")
            field($mProtein, "protein g")
            Button("Add") {
                coach.logFood(name: "", kcal: Int(mKcal) ?? 0, protein: Int(mProtein) ?? 0, carbs: 0, fat: 0)
                mKcal = ""; mProtein = ""
            }
            .buttonStyle(.bordered)
            .disabled((Int(mKcal) ?? 0) == 0 && (Int(mProtein) ?? 0) == 0)
        }
    }

    private var loggedList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("LOGGED TODAY").font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
            ForEach(todayItems) { it in
                HStack {
                    Text(it.name.isEmpty ? "Manual entry" : it.name).font(.caption).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(it.kcal) kcal · \(it.protein)P \(it.carbs)C \(it.fat)F")
                        .font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    Button { coach.deleteFood(it) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Remove \(it.name.isEmpty ? "entry" : it.name)")
                }
            }
        }
    }

    private func macroPill(_ label: String, _ v: Int) -> some View {
        HStack(spacing: 4) {
            Text(label.uppercased()).font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
            Text("\(v) g").font(.caption.monospacedDigit().weight(.semibold))
        }
    }

    private func windowCard(_ now: Date) -> some View {
        let p = coach.prefs
        let cal = Calendar.current
        let h = Double(cal.component(.hour, from: now)) + Double(cal.component(.minute, from: now)) / 60
        let a = Double(p.windowStart), b = Double(p.windowEnd)
        let open = a <= b ? (h >= a && h < b) : (h >= a || h < b)
        let until = open ? (b - h + 24).truncatingRemainder(dividingBy: 24) : (a - h + 24).truncatingRemainder(dividingBy: 24)
        let color = open ? Theme.green : Theme.sleep
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(open ? "Eating window open" : "Fasting", systemImage: open ? "fork.knife" : "moon.stars.fill")
                    .font(.headline).foregroundStyle(color)
                Spacer()
                Text(String(format: "%dh %02dm %@", Int(until), Int((until * 60).truncatingRemainder(dividingBy: 60)), open ? "left" : "to go"))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    let x0 = g.size.width * a / 24, x1 = g.size.width * (b >= a ? b : b + 24) / 24
                    Capsule().fill(Theme.green.opacity(0.45)).frame(width: max(4, min(g.size.width, x1) - x0)).offset(x: x0)
                    Circle().fill(.white).frame(width: 10, height: 10).offset(x: g.size.width * h / 24 - 5)
                }
            }
            .frame(height: 10)
            Text("\(hour(p.windowStart))–\(hour(p.windowEnd)). Get most of your protein in 3 meals of 50–60 g. Black coffee, water and electrolytes are fine while fasting.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private var movementCard: some View {
        let t = tracker.today
        // DayTracker already merges iPhone steps into today's total (band when it reports them, else iPhone).
        // Fall back to the raw pedometer reading when there's no live day at all (band fully disconnected).
        let steps = t?.steps ?? ped.stepsToday
        let fromPhone = t?.stepsFromPhone ?? (ped.stepsToday != nil)
        return VStack(alignment: .leading, spacing: 10) {
            meter("Steps", value: steps ?? 0, target: 9000, unit: "", color: Theme.accent,
                  label: steps == nil ? "no step data yet" : (fromPhone ? "iPhone · goal 8–10k" : "goal 8–10k"))
            if let s = t?.strain {
                HStack {
                    Label(String(format: "Day strain so far %.1f", s), systemImage: "flame")
                    Spacer()
                    if let c = t?.calories { Text("\(Int(c.rounded())) kcal burned").monospacedDigit() }
                }
                .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .cardStyle()
    }

    private func meter(_ title: String, value: Int, target: Int, unit: String, color: Color, label: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased()).font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
                Spacer()
                Text(value.formatted()).font(Theme.number(20, .heavy)).monospacedDigit()
                Text(label ?? "/ \(target.formatted()) \(unit)").font(.caption).foregroundStyle(.secondary)
            }
            ProgressView(value: Double(min(value, target)), total: Double(max(1, target)))
                .tint(value > target + target / 10 ? Theme.yellow : color)
        }
    }

    private func field(_ text: Binding<String>, _ prompt: String) -> some View {
        TextField("", text: text, prompt: Text(prompt))
            .keyboardType(.numberPad)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func advice(_ f: FoodDay, _ p: TrainPrefs) -> String {
        let left = p.protein - f.protein
        if f.kcal == 0 && f.protein == 0 { return "Describe a meal above, tap a frequent food, or type numbers." }
        if f.kcal > p.calories + 150 { return "Over today's calories. Keep tomorrow on target; one day doesn't undo the week." }
        if left > 0 { return "\(left) g protein to go\(f.kcal < p.calories ? ", \(p.calories - f.kcal) kcal left" : "")." }
        return "Protein done. \(max(0, p.calories - f.kcal)) kcal left."
    }

    private func hour(_ h: Int) -> String {
        let d = Calendar.current.date(from: DateComponents(hour: h % 24)) ?? Date()
        return d.formatted(.dateTime.hour())
    }
}

// MARK: - Settings

struct TrainSettingsSheet: View {
    @ObservedObject private var coach = TrainCoach.shared
    @Environment(\.dismiss) private var dismiss
    @State private var startLb = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Block starts", selection: Binding(get: { TrainMath.date(coach.prefs.blockStart) },
                                                                  set: { coach.prefs.blockStart = TrainMath.day($0) }),
                               displayedComponents: .date)
                    Button("Restart the 3 weeks today") { coach.prefs.blockStart = TrainMath.day() }
                } header: { Text("Plan") } footer: { Text("Week 1 eases in with one set fewer. After week 3 the plan keeps rotating A → D.") }
                Section("Food") {
                    Stepper("Calories: \(coach.prefs.calories)", value: $coach.prefs.calories, in: 1700...4000, step: 50)
                    Stepper("Protein: \(coach.prefs.protein) g", value: $coach.prefs.protein, in: 100...300, step: 5)
                    Stepper("Window opens: \(coach.prefs.windowStart):00", value: $coach.prefs.windowStart, in: 0...23)
                    Stepper("Window closes: \(coach.prefs.windowEnd):00", value: $coach.prefs.windowEnd, in: 0...23)
                }
                Section {
                    HStack {
                        Text("Starting weight")
                        Spacer()
                        TextField("lb", text: $startLb).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                            .onChange(of: startLb) { _, v in if let x = Double(v), x > 50 { coach.prefs.startLb = x } }
                        Text("lb").foregroundStyle(.secondary)
                    }
                } header: { Text("Body") } footer: { Text("Used for \"since start\" and for workout calories until you log a weigh-in.") }
                Section {
                    Toggle("Buzz the band when rest is over", isOn: $coach.prefs.buzzAfterRest)
                } header: { Text("Band") } footer: {
                    Text("Workouts, weigh-ins and food are saved on this phone with the rest of your band data, and go into backups.")
                }
            }
            .screenBackground()
            .navigationTitle("Plan settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { startLb = TrainMath.fmt(coach.prefs.startLb) }
        }
    }
}
