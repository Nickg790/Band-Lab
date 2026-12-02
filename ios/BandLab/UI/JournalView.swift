import SwiftUI

/// Morning check-in: how you feel (1-10) + yesterday's habits. Your answers train a recovery score that
/// predicts how YOU feel, and power the "what moves your recovery" insights.
struct JournalView: View {
    @State private var feel = 6.0
    @State private var answers: [String: Bool] = [:]
    @State private var saved = false

    private var today: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("How do you feel this morning?") {
                    VStack(alignment: .leading) {
                        Text("\(Int(feel)) / 10").font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                        Slider(value: $feel, in: 1...10, step: 1)
                        HStack { Text("wrecked"); Spacer(); Text("great") }.font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Yesterday") {
                    ForEach(JournalQuestion.allCases) { q in
                        Toggle(q.text, isOn: Binding(get: { answers[q.rawValue] ?? false },
                                                     set: { answers[q.rawValue] = $0 }))
                    }
                }
                Section {
                    Button(saved ? "Saved ✓" : "Save check-in") {
                        Store.shared.saveCheckIn(CheckIn(day: today, feel: Int(feel), answers: answers))
                        saved = true
                    }
                }
            }
            .navigationTitle("Check-in")
            .onAppear {
                if let c = Store.shared.checkIns().last(where: { $0.day == today }) {
                    feel = Double(c.feel); answers = c.answers; saved = true
                }
            }
            .onChange(of: feel) { _, _ in saved = false }
        }
    }
}
