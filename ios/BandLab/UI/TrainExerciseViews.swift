import SwiftUI

// Exercise cards for the Train tab: drawing, target, set rows with effort buttons, swap / add sheet.

extension MuscleGroup {
    var color: Color {
        switch self {
        case .chest: return Theme.accent
        case .biceps: return Color(red: 0.66, green: 0.48, blue: 0.98)
        case .abs: return .teal
        case .back: return Color(red: 0.42, green: 0.52, blue: 0.98)
        case .shoulders: return .orange
        case .triceps: return .pink
        case .legs: return .gray
        }
    }
}

extension Effort {
    var color: Color {
        switch self {
        case .easy: return Theme.green
        case .med: return Theme.yellow
        case .hard: return .orange
        case .fail: return Theme.red
        }
    }
    var short: String { self == .med ? "Med" : self == .fail ? "Fail" : label }
}

// MARK: - Drawing

/// Stick figure for an exercise: faded start pose, solid finish pose, red arrow for the direction.
struct ExerciseDrawingView: View {
    let name: String
    var figure: Color = .white.opacity(0.92)

    var body: some View {
        if let pose = TrainDrawing.pose(for: name) {
            Canvas { ctx, size in
                let k = min(size.width / 120, size.height / 100)
                let ox = (size.width - 120 * k) / 2, oy = (size.height - 100 * k) / 2
                func p(_ q: CGPoint) -> CGPoint { CGPoint(x: ox + q.x * k, y: oy + q.y * k) }
                func line(_ pts: [CGPoint]) -> Path {
                    var path = Path()
                    if let f = pts.first { path.move(to: p(f)); for q in pts.dropFirst() { path.addLine(to: p(q)) } }
                    return path
                }
                let mute = Theme.secondaryText.opacity(0.8), rail = Theme.line

                for s in TrainDrawing.segments(pose.props) {
                    let v = s.points
                    switch s.kind {
                    case "F":
                        ctx.stroke(line([CGPoint(x: 2, y: 94), CGPoint(x: 118, y: 94)]), with: .color(rail), lineWidth: 2 * k)
                    case "C" where v.count >= 1:
                        ctx.fill(Path(roundedRect: CGRect(x: ox + (v[0].x - 4) * k, y: oy + 4 * k, width: 8 * k, height: 90 * k), cornerRadius: 2 * k), with: .color(rail))
                    case "P" where v.count >= 1:
                        let c = p(v[0]); ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5 * k, y: c.y - 3.5 * k, width: 7 * k, height: 7 * k)), with: .color(mute))
                    case "R" where v.count >= 2:
                        ctx.fill(Path(roundedRect: CGRect(x: ox + v[0].x * k, y: oy + v[0].y * k, width: v[1].x * k, height: v[1].y * k), cornerRadius: 2 * k), with: .color(rail))
                    case "B" where v.count >= 2:
                        ctx.stroke(line(v), with: .color(mute), style: StrokeStyle(lineWidth: 3 * k, lineCap: .round))
                    default: break
                    }
                }

                func drawPose(_ text: String, in g: GraphicsContext) {
                    for s in TrainDrawing.segments(text) {
                        let v = s.points
                        switch s.kind {
                        case "h" where v.count >= 1:
                            let c = p(v[0]); g.fill(Path(ellipseIn: CGRect(x: c.x - 7 * k, y: c.y - 7 * k, width: 14 * k, height: 14 * k)), with: .color(figure))
                        case "d":
                            for q in v {
                                var path = Path()
                                path.move(to: p(CGPoint(x: q.x - 6, y: q.y))); path.addLine(to: p(CGPoint(x: q.x + 6, y: q.y)))
                                path.move(to: p(CGPoint(x: q.x - 6, y: q.y - 4))); path.addLine(to: p(CGPoint(x: q.x - 6, y: q.y + 4)))
                                path.move(to: p(CGPoint(x: q.x + 6, y: q.y - 4))); path.addLine(to: p(CGPoint(x: q.x + 6, y: q.y + 4)))
                                g.stroke(path, with: .color(figure), lineWidth: 3 * k)
                            }
                        case "c":
                            g.stroke(line(v), with: .color(mute), style: StrokeStyle(lineWidth: 1.5 * k, dash: [3 * k, 2 * k]))
                        case "b":
                            g.stroke(line(v), with: .color(mute), style: StrokeStyle(lineWidth: 4 * k, lineCap: .round))
                        default:
                            let w: CGFloat = s.kind == "T" ? 18 : s.kind == "t" ? 11 : s.kind == "l" ? 7 : 6
                            g.stroke(line(v), with: .color(figure), style: StrokeStyle(lineWidth: w * k, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
                if !pose.start.isEmpty {
                    var faded = ctx
                    faded.opacity = 0.28
                    drawPose(pose.start, in: faded)
                }
                drawPose(pose.end, in: ctx)

                let a = TrainDrawing.points(pose.arrow)
                if a.count == 2 {
                    let p1 = p(a[0]), p2 = p(a[1])
                    let g = atan2(p2.y - p1.y, p2.x - p1.x), L = 7 * k
                    ctx.stroke(line(a), with: .color(Theme.red), style: StrokeStyle(lineWidth: 2.5 * k, lineCap: .round))
                    var head = Path()
                    head.move(to: p2)
                    head.addLine(to: CGPoint(x: p2.x - L * cos(g - 0.5), y: p2.y - L * sin(g - 0.5)))
                    head.addLine(to: CGPoint(x: p2.x - L * cos(g + 0.5), y: p2.y - L * sin(g + 0.5)))
                    head.closeSubpath()
                    ctx.fill(head, with: .color(Theme.red))
                }
            }
            .aspectRatio(1.2, contentMode: .fit)
            .accessibilityLabel("Drawing of \(name): faded is the start, solid is the finish")
        } else {
            Image(systemName: "figure.strengthtraining.traditional")
                .font(.system(size: 28)).foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .aspectRatio(1.2, contentMode: .fit)
        }
    }
}

// MARK: - Exercise card

struct ExerciseCard: View {
    @ObservedObject private var coach = TrainCoach.shared
    let e: TExercise
    let index: Int
    let count: Int
    var focus: FocusState<SetField?>.Binding
    @State private var swapping = false
    @State private var bigDrawing = false

    private var isOpen: Bool { coach.open == e.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if isOpen { content.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .cardStyle(padding: 12, tint: e.allDone ? Theme.green : nil)
        .sheet(isPresented: $swapping) {
            ExercisePickerSheet(title: "Swap \(e.name)", current: e) { coach.swap(e.id, to: $0) }
        }
    }

    private var targetText: String {
        if e.allDone { return "Done" }
        let a = coach.advice(e, coach.currentSet(e) ?? 0)
        if a.bodyweight { return a.r.map { "\($0)\(e.range?.seconds == true ? " s" : " reps")" } ?? "max reps" }
        return (a.w > 0 ? "\(TrainMath.fmt(a.w)) \(TrainPlan.unit(e.name))" : "pick a weight") + (a.r.map { " × \($0)" } ?? "")
    }

    private var header: some View {
        Button {
            withAnimation(.snappy) { coach.open = isOpen ? nil : e.id }
        } label: {
            HStack(spacing: 12) {
                ExerciseDrawingView(name: e.name)
                    .frame(width: 58, height: 48)
                    .padding(4)
                    .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        PillLabel(e.group.name, color: e.group.color)
                        if e.extra { PillLabel("Extra", color: Theme.secondaryText) }
                        if e.trimmed == true { PillLabel("−1 set", color: Theme.red) }
                    }
                    Text(e.name).font(.headline).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                    Text("\(e.sets.count) × \(e.reps) · \(targetText)")
                        .font(.subheadline).foregroundStyle(e.allDone ? Theme.green : Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    if e.allDone {
                        Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Theme.green)
                    } else {
                        HStack(spacing: 3) {
                            ForEach(e.sets.indices, id: \.self) { j in
                                Circle().fill(e.sets[j].done ? (e.sets[j].effort?.color ?? Theme.green) : Theme.track).frame(width: 7, height: 7)
                            }
                        }
                    }
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Theme.secondaryText)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isOpen ? "Collapse" : "Expand")
    }

    @ViewBuilder private var content: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { bigDrawing.toggle() } label: {
                ExerciseDrawingView(name: e.name)
                    .frame(width: bigDrawing ? nil : CGFloat(120), height: bigDrawing ? 200 : 100)
                    .frame(maxWidth: bigDrawing ? CGFloat.infinity : nil)
                    .padding(6)
                    .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            if !bigDrawing {
                VStack(alignment: .leading, spacing: 6) {
                    if !e.note.isEmpty { Text(e.note).font(.footnote).fixedSize(horizontal: false, vertical: true) }
                    Text("Faded = start, solid = finish. Rest \(TrainPlan.restSeconds(e.name) >= 120 ? "2 min" : "75 s").")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        if let j = coach.currentSet(e) { targetBox(coach.advice(e, j), set: j) }
        VStack(spacing: 8) {
            ForEach(e.sets.indices, id: \.self) { j in
                SetRow(e: e, j: j, focus: focus)
                if j < e.sets.count - 1 { Divider().overlay(Theme.line) }
            }
        }
        toolRow
    }

    private func targetBox(_ a: SetAdvice, set j: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SET \(j + 1) TARGET").font(.system(size: 9, weight: .heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if a.bodyweight {
                        Text(a.r.map(String.init) ?? "Max").font(Theme.number(26, .heavy)).foregroundStyle(Theme.accent)
                        Text(e.range?.seconds == true ? "sec" : "reps").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    } else {
                        Text(a.w > 0 ? TrainMath.fmt(a.w) : "?").font(Theme.number(26, .heavy)).foregroundStyle(Theme.accent)
                        Text(TrainPlan.unit(e.name)).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        if let r = a.r {
                            Text("× \(r)").font(Theme.number(22, .bold)).foregroundStyle(Theme.accent)
                        }
                    }
                    if a.up { Image(systemName: "arrow.up").font(.caption.weight(.heavy)).foregroundStyle(Theme.green) }
                    if a.down { Image(systemName: "arrow.down").font(.caption.weight(.heavy)).foregroundStyle(.orange) }
                }
            }
            .fixedSize()
            Text(a.why).font(.caption).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(Theme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.accent.opacity(0.25)))
    }

    private var toolRow: some View {
        HStack(spacing: 8) {
            if let url = URL(string: "https://www.youtube.com/results?search_query=" + (e.name + " form").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!) {
                Link(destination: url) { Label("How to", systemImage: "play.rectangle.fill") }
            }
            Button { swapping = true } label: { Label("Swap", systemImage: "arrow.left.arrow.right") }
                .disabled(e.doneCount > 0)
            Spacer(minLength: 0)
            Menu {
                Button { coach.addSet(e.id) } label: { Label("Add a set", systemImage: "plus") }
                Button { coach.removeSet(e.id) } label: { Label("Remove a set", systemImage: "minus") }
                    .disabled(e.sets.count <= 1 || e.allDone)
                Divider()
                Button { withAnimation { coach.move(e.id, by: -1) } } label: { Label("Move up", systemImage: "arrow.up") }
                    .disabled(index == 0)
                Button { withAnimation { coach.move(e.id, by: 1) } } label: { Label("Move down", systemImage: "arrow.down") }
                    .disabled(index >= count - 1)
                Divider()
                Button(role: .destructive) { withAnimation { coach.remove(e.id) } } label: { Label("Skip this exercise", systemImage: "xmark") }
            } label: {
                Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly).font(.title3)
            }
            .accessibilityLabel("More for \(e.name)")
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .tint(Theme.secondaryText)
    }
}

// MARK: - Set row

struct SetRow: View {
    @ObservedObject private var coach = TrainCoach.shared
    let e: TExercise
    let j: Int
    var focus: FocusState<SetField?>.Binding

    var body: some View {
        let s = e.sets[j]
        let a = coach.advice(e, j)
        let current = coach.currentSet(e) == j
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(j + 1)")
                    .font(.caption.weight(.heavy)).monospacedDigit()
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(s.done ? (s.effort?.color ?? Theme.green).opacity(0.25) : current ? Theme.accent.opacity(0.25) : Theme.cardHigh))
                    .foregroundStyle(s.done ? (s.effort?.color ?? Theme.green) : current ? Theme.accent : Theme.secondaryText)
                if !e.bodyweight {
                    numberField(s.w, prompt: a.w > 0 ? TrainMath.fmt(a.w) : "lb", reps: false, width: 66)
                    Text("×").foregroundStyle(Theme.secondaryText)
                }
                numberField(s.r, prompt: a.r.map(String.init) ?? (e.bodyweight ? "max" : "reps"), reps: true, width: 54)
                Text(e.bodyweight ? (e.range?.seconds == true ? "sec" : "reps") : TrainPlan.isDumbbell(e.name) ? "lb each" : "lb")
                    .font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                Button { coach.toggle(e.id, j) } label: {
                    Image(systemName: s.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 28)).foregroundStyle(s.done ? Theme.green : current ? Theme.accent : Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.done ? "Set \(j + 1) done, tap to undo" : "Mark set \(j + 1) done")
            }
            if s.done {
                doneLine(s)
            } else if current {
                HStack(spacing: 6) {
                    ForEach(Effort.allCases) { ef in
                        Button { coach.rate(e.id, j, ef) } label: {
                            VStack(spacing: 1) {
                                Text(ef.short).font(.caption.weight(.bold))
                                Text(ef.detail).font(.system(size: 9)).foregroundStyle(Theme.secondaryText)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(ef.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .foregroundStyle(ef.color)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(ef.label), \(ef.detail). Checks off set \(j + 1).")
                    }
                }
            }
        }
    }

    private func numberField(_ text: String, prompt: String, reps: Bool, width: CGFloat) -> some View {
        TextField("", text: coach.field(e.id, j, reps: reps), prompt: Text(prompt).foregroundStyle(Theme.accent.opacity(0.85)))
            .keyboardType(reps ? .numberPad : .decimalPad)
            .focused(focus, equals: SetField(id: e.id, j: j, reps: reps))
            .font(Theme.number(19, .bold)).monospacedDigit()
            .multilineTextAlignment(.center)
            .frame(width: width)
            .padding(.vertical, 7)
            .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(focus.wrappedValue == SetField(id: e.id, j: j, reps: reps) ? Theme.accent : Theme.cardEdge))
            .accessibilityLabel(reps ? "Reps, set \(j + 1)" : "Weight, set \(j + 1)")
    }

    private func doneLine(_ s: TSet) -> some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(Effort.allCases) { ef in
                    Button { coach.rate(e.id, j, ef) } label: { Text("\(ef.label) (\(ef.detail))") }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(s.effort?.label ?? "Rate it").font(.caption.weight(.bold))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(s.effort?.color ?? Theme.secondaryText)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background((s.effort?.color ?? Theme.secondaryText).opacity(0.14), in: Capsule())
            }
            if let p = s.peakHR {
                Label("\(p)", systemImage: "heart.fill").font(.caption.monospacedDigit()).foregroundStyle(HeartZones.color(hr: Double(p)))
                    .accessibilityLabel("Peak heart rate \(p)")
            }
            if let d = s.drop60 {
                Text("↓\(d) in 1 min").font(.caption.monospacedDigit()).foregroundStyle(d >= 20 ? Theme.green : Theme.secondaryText)
                    .accessibilityLabel("Heart rate dropped \(d) beats in the first minute of rest")
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 32)
    }
}

// MARK: - Swap / add sheet

struct ExercisePickerSheet: View {
    let title: String
    let current: TExercise?
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var group: MuscleGroup = .chest
    @State private var custom = ""

    var body: some View {
        NavigationStack {
            List {
                if let c = current, let s = TrainPlan.suggestedSwap[c.name] {
                    Section("Suggested") { row(s, suggested: true) }
                }
                Section {
                    Picker("Muscle", selection: $group) {
                        ForEach(MuscleGroup.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.menu)
                    ForEach(TrainPlan.library[group] ?? [], id: \.name) { x in
                        if x.name != current?.name { row(x.name, suggested: false) }
                    }
                }
                Section("Something else") {
                    HStack {
                        TextField("Exercise name", text: $custom).submitLabel(.done).onSubmit(pickCustom)
                        Button("Use", action: pickCustom).disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .screenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { if let c = current { group = c.group } }
        }
        .presentationDetents([.medium, .large])
    }

    private func pickCustom() {
        let n = custom.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        onPick(n); dismiss()
    }

    private func row(_ name: String, suggested: Bool) -> some View {
        let lib = TrainPlan.lookup(name)?.ex
        return Button {
            onPick(name); dismiss()
        } label: {
            HStack(spacing: 12) {
                ExerciseDrawingView(name: name).frame(width: 48, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if suggested { PillLabel("Best match", color: Theme.green) }
                    }
                    if let lib { Text("\(lib.reps) · \(lib.note)").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
        }
        .listRowBackground(Theme.card)
    }
}
