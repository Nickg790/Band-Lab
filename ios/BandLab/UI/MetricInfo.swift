import SwiftUI

/// Plain-language explanations for every metric: what it is, why it matters, what's good, how to improve it.
/// Use `MetricInfoButton(.hrv)` next to a title, or `MetricInfoSection(.hrv)` inside a List / detail screen.
enum MetricInfo: String, CaseIterable, Identifiable {
    case recovery, strain, sleepPerformance, hrv, restingHR, respiratoryRate, bloodOxygen, skinTemp, stress
    case vo2max, fitnessAge, calories, steps, sleepStages, deepSleep, remSleep, sleepDebt, sleepEfficiency
    case heartRhythm, heartRate, heartZones, sleepConsistency

    var id: String { rawValue }

    struct Text4 {
        let title: String
        let what: String
        let why: String
        let good: String
        let improve: String
        var live: String? = nil     // how often it's measured / whether it's live
    }

    var info: Text4 {
        switch self {
        case .recovery:
            return Text4(title: "Recovery",
                what: "A 0–100 % score each morning of how ready your body is for strain, from last night's HRV, resting heart rate, breathing rate and sleep.",
                why: "It tells you whether to push hard or go easy. Training hard on low-recovery days raises injury and illness risk and slows progress.",
                good: "Green 67–100 %: ready to push. Yellow 34–66 %: moderate day. Red 0–33 %: prioritise rest.",
                improve: "Sleep more and on a regular schedule, avoid alcohol and late meals, hydrate, and balance hard days with easy ones.",
                live: "Calculated once, after you wake up.")
        case .strain:
            return Text4(title: "Strain",
                what: "How much load your heart has been under today on a 0–21 scale, built from time spent at elevated heart rate. It keeps rising until you fall asleep.",
                why: "Matching strain to recovery is how you get fitter without burning out.",
                good: "Light 0–9, moderate 10–13, strenuous 14–17, all-out 18–21. Aim higher on green-recovery days, lower on red days.",
                improve: "To build fitness, add steady zone-2 cardio and a couple of harder sessions a week; on red days keep it light.",
                live: "Live — updates every minute through the day, resets when you fall asleep.")
        case .sleepPerformance:
            return Text4(title: "Sleep performance",
                what: "How much you slept compared with how much your body needed (base need + extra for today's strain + any sleep debt).",
                why: "Sleep is when your body repairs. Short sleep lowers recovery, mood, focus and reaction time.",
                good: "Green 85 %+ optimal, yellow 70–84 % sufficient, red under 70 % poor.",
                improve: "Go to bed earlier rather than sleeping in, keep the same bedtime every night, cool dark room, no screens or caffeine late.")
        case .hrv:
            return Text4(title: "Heart-rate variability (HRV)",
                what: "The tiny variation in time between heartbeats (RMSSD, in milliseconds). Higher means your nervous system is relaxed and recovered.",
                why: "It's the most sensitive early signal of stress, fatigue, illness and alcohol — often days before you feel it.",
                good: "Very personal: compare with your own usual, not other people. Above your usual = well recovered; well below = stressed or run down.",
                improve: "Consistent sleep, regular aerobic exercise, less alcohol, managing stress, and breathing exercises (slow breathing ~6 per minute).",
                live: "Live while you're still; most reliable overnight.")
        case .restingHR:
            return Text4(title: "Resting heart rate",
                what: "Your lowest steady heart rate during sleep.",
                why: "A lower resting heart rate usually means a fitter heart. A rise of 3+ bpm above your usual often signals stress, illness, alcohol or overtraining.",
                good: "Adults usually 50–80 bpm; fit young people often 40s–50s. What matters most is the trend vs your usual.",
                improve: "Regular cardio lowers it over weeks. Alcohol, late meals, dehydration and illness raise it.")
        case .respiratoryRate:
            return Text4(title: "Breathing rate",
                what: "Breaths per minute, read from how your heartbeat speeds up and slows down as you breathe.",
                why: "It's very stable night to night, so a rise of about 1 breath/min is one of the earliest signs of getting sick.",
                good: "Typically 12–20 per minute asleep. Watch for changes vs your own usual.",
                improve: "Not something to train directly; a jump usually means illness, a hard workout or poor sleep.",
                live: "Needs about a minute of heartbeats to read; shown live while the band is connected.")
        case .bloodOxygen:
            return Text4(title: "Blood oxygen (SpO₂)",
                what: "The percentage of your red blood cells carrying oxygen.",
                why: "Repeated drops during sleep can point to breathing problems such as sleep apnea; low values can also come with illness or altitude.",
                good: "95–100 % is normal. Occasional readings of 92–94 % happen; frequent dips below 90 % are worth mentioning to a doctor.",
                improve: "Healthy weight, avoiding alcohol before bed, sleeping on your side, and treating congestion can help. Not a diagnosis.",
                live: "Not live: the band measures it for about 30 s roughly every 20 minutes while you sleep, so you see last night's readings.")
        case .skinTemp:
            return Text4(title: "Skin temperature",
                what: "Temperature at your wrist overnight, compared with your usual.",
                why: "A rise of 0.5 °C or more (with a normal room) can be an early sign of illness; it also shows warm rooms and heavy bedding.",
                good: "Within ±0.5 °C of your usual is normal.",
                improve: "Keep the bedroom cool (about 16–19 °C / 60–67 °F). A rise together with higher resting HR and breathing rate = take it easy.",
                live: "Live, but most meaningful overnight.")
        case .stress:
            return Text4(title: "Stress",
                what: "A 0–100 score of how hard your body is working while you're NOT exercising, from heart rate and HRV vs your usual daytime levels.",
                why: "Long stretches of high stress without activity drain recovery and sleep quality.",
                good: "Green 0–33 calm, yellow 34–66 moderate, red 67–100 high.",
                improve: "A few minutes of slow breathing (Breathing coach), a walk, daylight, and limiting caffeine bring it down.",
                live: "Live, every minute.")
        case .vo2max:
            return Text4(title: "VO₂ max",
                what: "The most oxygen your body can use per minute per kg — the standard measure of aerobic fitness. Estimated from resting HR, max HR, activity and body size.",
                why: "One of the strongest predictors of long-term health and lifespan.",
                good: "For men around 20: about 42–46 good, 46–52 excellent, 52+ superior.",
                improve: "Zone-2 cardio 3+ hours a week, 1–2 interval sessions, and losing body fat raise it.")
        case .fitnessAge:
            return Text4(title: "Fitness age",
                what: "The age of an average person with your VO₂ max, nudged by resting HR and HRV.",
                why: "An easy way to see whether you're fitter than average for your age and how that changes over months.",
                good: "Below your real age = fitter than average.",
                improve: "Same as VO₂ max: regular cardio, intervals, sleep, and a lower resting heart rate.")
        case .calories:
            return Text4(title: "Calories",
                what: "Energy burned today: your resting burn plus activity, estimated from heart rate and body size.",
                why: "Useful for matching food to activity.",
                good: "Compare with your usual day; hard training days run higher.",
                improve: "More movement and training raise it.",
                live: "Live, accumulates through the day.")
        case .steps:
            return Text4(title: "Steps",
                what: "Steps counted by the band (and iPhone when it's with you).",
                why: "General daily movement matters for health on top of workouts.",
                good: "7,000–10,000+ a day is a common healthy target.",
                improve: "Walk after meals, take calls on foot, short walks between study sessions.",
                live: "Live.")
        case .sleepStages:
            return Text4(title: "Sleep stages",
                what: "Light, deep and REM sleep, estimated every 30 seconds from heart rate and movement using a model trained on real sleep-lab nights.",
                why: "Deep sleep restores the body; REM supports memory and mood.",
                good: "Typical: light 45–55 %, deep 15–25 %, REM 20–25 %. Deep comes mostly early, REM mostly late.",
                improve: "Enough total sleep is the biggest lever; alcohol cuts REM, late caffeine cuts deep. An estimate — about 59 % of 30-second slices match the lab exactly.")
        case .deepSleep:
            return Text4(title: "Deep sleep",
                what: "Slow-wave sleep, when the body repairs muscle and the immune system does most of its work.",
                why: "Missing deep sleep leaves you physically unrecovered.",
                good: "Usually 15–25 % of sleep (often more for young athletes), mostly in the first half of the night.",
                improve: "Regular exercise, cool room, no alcohol or late caffeine, consistent bedtime.")
        case .remSleep:
            return Text4(title: "REM sleep",
                what: "Dreaming sleep, when the brain consolidates memory and processes emotions.",
                why: "Supports learning, focus and mood.",
                good: "Usually 20–25 % of sleep, concentrated toward morning — cutting sleep short cuts REM most.",
                improve: "Sleep longer (REM is at the end), avoid alcohol, keep wake time steady.")
        case .sleepDebt:
            return Text4(title: "Sleep debt",
                what: "Sleep you needed but didn't get recently.",
                why: "Debt adds to tonight's sleep need and drags recovery down until it's repaid.",
                good: "Under 30 minutes.",
                improve: "Go to bed 30–60 min earlier for a few nights rather than one long lie-in.")
        case .sleepEfficiency:
            return Text4(title: "Sleep efficiency",
                what: "The share of your time in bed that you were actually asleep.",
                why: "Low efficiency means lots of tossing and turning or wake-ups.",
                good: "85 %+ is good, 90 %+ excellent.",
                improve: "Only go to bed when sleepy, keep the room dark and cool, avoid screens in bed.")
        case .heartRhythm:
            return Text4(title: "Heart rhythm",
                what: "A check of the beat-to-beat pattern while you sleep and lie still, looking for sustained irregular rhythm.",
                why: "Persistent irregular rhythm (like atrial fibrillation) is worth a doctor's check; most people never see a flag.",
                good: "\"None found\" every night.",
                improve: "A heads-up, not a diagnosis. If it flags several nights or you feel palpitations, dizziness or breathlessness, see a doctor.")
        case .heartRate:
            return Text4(title: "Heart rate",
                what: "Beats per minute, measured optically at your wrist.",
                why: "The base signal for strain, calories, stress, sleep and recovery.",
                good: "At rest awake usually 55–85 bpm; it should drop at night.",
                improve: "Fitness lowers it at rest; caffeine, stress, heat and dehydration raise it.",
                live: "Live, every second while connected.")
        case .heartZones:
            return Text4(title: "Heart-rate zones",
                what: "Zones 1–5 based on % of your heart-rate reserve (between resting and max HR).",
                why: "Zone 2 builds aerobic base; zones 4–5 build top-end fitness.",
                good: "Most training in zone 2, some in 4–5.",
                improve: "Use zone buzzes to stay in the right zone during workouts.")
        case .sleepConsistency:
            return Text4(title: "Sleep consistency",
                what: "How similar your bed and wake times are from day to day.",
                why: "A regular schedule improves sleep quality and recovery even at the same total hours.",
                good: "Within ±30 minutes most nights.",
                improve: "Same wake time every day, including weekends.")
        }
    }
}

/// ⓘ button that opens the explanation sheet.
struct MetricInfoButton: View {
    let metric: MetricInfo
    @State private var show = false
    init(_ metric: MetricInfo) { self.metric = metric }

    var body: some View {
        Button { show = true } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $show) {
            NavigationStack {
                List { MetricInfoSection(metric) }
                    .navigationTitle(metric.info.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { show = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// The explanation as list rows (for detail screens and the sheet).
struct MetricInfoSection: View {
    let metric: MetricInfo
    init(_ metric: MetricInfo) { self.metric = metric }

    var body: some View {
        let i = metric.info
        Section("About \(i.title.lowercased())") {
            row("What it is", i.what, "questionmark.circle")
            row("Why it matters", i.why, "heart.text.square")
            row("What's good", i.good, "checkmark.seal")
            row("How to improve", i.improve, "arrow.up.right.circle")
            if let l = i.live { row("When it's measured", l, "clock") }
        }
    }

    private func row(_ title: String, _ text: String, _ icon: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}
