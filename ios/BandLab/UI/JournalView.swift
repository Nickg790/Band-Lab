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
                Section {
                    feelPicker
                } header: { SectionHeader("How do you feel this morning?") }
                .listRowBackground(Theme.card)
                Section {
                    ForEach(JournalQuestion.allCases) { q in
                        Toggle(q.text, isOn: Binding(get: { answers[q.rawValue] ?? false },
                                                     set: { answers[q.rawValue] = $0 }))
                            .tint(Theme.green)
                    }
                } header: { SectionHeader("Yesterday") }
                .listRowBackground(Theme.card)
                Section {
                    Button {
                        Store.shared.saveCheckIn(CheckIn(day: today, feel: Int(feel), answers: answers))
                        withAnimation(.snappy) { saved = true }
                    } label: {
                        Text(saved ? "Saved ✓" : "Save check-in")
                            .font(.headline.weight(.heavy))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(saved ? Theme.green : Theme.accent)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            .screenBackground()
            .navigationTitle("Check-in")
            .onAppear {
                if let c = Store.shared.checkIns().last(where: { $0.day == today }) {
                    feel = Double(c.feel); answers = c.answers; saved = true
                }
            }
            .onChange(of: feel) { _, _ in saved = false }
        }
    }

    /// Colour of today's feeling: red 1-3, yellow 4-6, green 7-10.
    private var feelColor: Color { feel >= 7 ? Theme.green : feel >= 4 ? Theme.yellow : Theme.red }

    private var feelPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(Int(feel))")
                    .font(Theme.number(54, .heavy)).monospacedDigit()
                    .foregroundStyle(feelColor)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: feel)
                Text("/ 10").font(.title3.weight(.bold)).foregroundStyle(.secondary)
            }
            Slider(value: $feel, in: 1...10, step: 1).tint(feelColor)
            HStack { Text("wrecked"); Spacer(); Text("great") }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
