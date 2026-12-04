import SwiftUI

/// Morning check-in: how you feel (1-10) + yesterday's habits. Your answers train a recovery score that
/// predicts how YOU feel, and power the "what moves your recovery" insights.
struct JournalView: View {
    @State private var feel = 6.0
    @State private var answers: [String: Bool] = [:]
    @State private var saved = false
    @State private var drive = 0               // 0 = not answered, 1-5

    private var today: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }

    private var yesterday: String {
        SexSession.dayString(Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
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
                } header: { SectionHeader("Yesterday") } footer: {
                    Text("“Sex yesterday?” is ticked for you when a session was recorded (More › Sex).")
                }
                .listRowBackground(Theme.card)
                Section {
                    Picker("Sex drive", selection: $drive) {
                        Text("–").tag(0)
                        ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: { SectionHeader("Sex drive this morning") } footer: {
                    Text("1 = none, 5 = very high. Optional. After a week or so, More › Sex shows what goes with it.")
                }
                .listRowBackground(Theme.card)
                Section {
                    Button {
                        Store.shared.saveCheckIn(CheckIn(day: today, feel: Int(feel), answers: answers, drive: drive > 0 ? drive : nil))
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
                    feel = Double(c.feel); answers = c.answers; drive = c.drive ?? 0; saved = true
                } else if SexSession.shared.hadSession(on: yesterday) {
                    answers[JournalQuestion.sex.rawValue] = true
                }
            }
            .onChange(of: feel) { _, _ in saved = false }
            .onChange(of: drive) { _, _ in saved = false }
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
