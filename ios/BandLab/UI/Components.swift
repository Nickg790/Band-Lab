import SwiftUI

// MARK: - Shared look (read me before styling a screen)
//
// The app's visual language: pure black screens, lifted dark cards with a hairline edge, big bold rounded
// numbers, glowing gradient rings, and green / yellow / red only for "vs your usual" judgements.
// Reuse these instead of hand-rolling cards so every screen looks the same:
//
// • `.cardStyle()` / `.cardStyle(padding: 12, tint: Theme.red)`
//       Card background (Theme.card + soft top highlight + hairline edge, 18 pt corners). `tint` adds a coloured
//       edge and faint wash for warnings.
// • `.screenBackground()`
//       Pure black behind a ScrollView / Form / List (hides the grouped Form background too).
// • `ScoreRing(value: 72, max: 100, label: "Recovery", unit: "%", color: Theme.recovery(72))`
//       Big circular gauge: gradient stroke with glow, animated fill, big rounded value, caps label underneath.
//       `size`, `lineWidth`, `decimals`, `caption` (small line under the label) are optional.
//       Shows "–" with an empty track while the value is nil, so the layout never jumps.
// • `StatTile(icon: "heart", label: "Resting HR", value: 52, unit: "bpm", usual: 55, higherIsBetter: false)`
//       Compact tile for a 2-column grid: icon + caps label, big value, and a `UsualChip` underneath.
//       `info: .hrv` adds an ⓘ button; `deltaUnit: "°"` shows "+0.3° vs usual" instead of a percentage.
//       `progress: true` turns the chip into "x % of usual day" (for totals that are still building today).
// • `UsualChip(value:usual:higherIsBetter:)`
//       Capsule with ▲/▼ and the % difference vs your usual, coloured with `Theme.versusUsual`
//       (neutral grey when there's no judgement, "–" when there's no usual yet).
// • `SectionHeader("Key stats", info: .recovery, trailing: "vs 30-day avg")`
//       Small-caps secondary header with an optional MetricInfoButton and a trailing note.
// • `PillLabel("LIVE", color: Theme.red)` — small coloured capsule tag.

// MARK: - Card

struct CardStyle: ViewModifier {
    var padding: CGFloat = 14
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
        return content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    shape.fill(Theme.card)
                    // soft highlight at the top for a bit of depth
                    shape.fill(LinearGradient(colors: [Color.white.opacity(0.045), .clear],
                                              startPoint: .top, endPoint: .center))
                    if let tint { shape.fill(tint.opacity(0.07)) }
                }
            }
            .overlay(shape.strokeBorder(tint.map { $0.opacity(0.55) } ?? Theme.cardEdge, lineWidth: 1))
    }
}

extension View {
    /// Standard dark card (see the top of Components.swift).
    func cardStyle(padding: CGFloat = 14, tint: Color? = nil) -> some View {
        modifier(CardStyle(padding: padding, tint: tint))
    }

    /// Pure black behind scrolling content, including Forms and Lists.
    func screenBackground() -> some View {
        self.scrollContentBackground(.hidden)
            .background(Theme.bg.ignoresSafeArea())
    }
}

// MARK: - Section header

struct SectionHeader: View {
    let title: String
    var info: MetricInfo? = nil
    var trailing: String? = nil

    init(_ title: String, info: MetricInfo? = nil, trailing: String? = nil) {
        self.title = title
        self.info = info
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(.caption.weight(.heavy)).tracking(1.4)
                .foregroundStyle(Theme.secondaryText)
            if let info { MetricInfoButton(info).font(.caption) }
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
    }
}

// MARK: - Pill

struct PillLabel: View {
    let text: String
    var color: Color = Theme.accent

    init(_ text: String, color: Color = Theme.accent) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .heavy, design: .rounded)).tracking(0.8)
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
    }
}

// MARK: - Score ring

struct ScoreRing: View {
    let value: Double?
    let max: Double
    let label: String
    var unit: String = ""
    var color: Color = Theme.accent
    var decimals: Int = 0
    var size: CGFloat = 104
    var lineWidth: CGFloat = 10
    var caption: String? = nil

    /// Starts at 0 and animates to the real fill once the ring is on screen.
    @State private var shown = false

    private var fraction: Double {
        guard let v = value, max > 0 else { return 0 }
        return Swift.min(1, Swift.max(0, v / max))
    }

    private var valueText: String {
        guard let v = value else { return "–" }
        return String(format: "%.\(decimals)f", v)
    }

    var body: some View {
        VStack(spacing: 8) {
            ring
            VStack(spacing: 2) {
                Text(label.uppercased())
                    .font(.caption2.weight(.heavy)).tracking(1.2)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(caption ?? " ")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onAppear { withAnimation(.easeOut(duration: 0.9)) { shown = true } }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: lineWidth)
            arc
            center
        }
        .frame(width: size, height: size)
        .padding(lineWidth / 2)
    }

    private var arc: some View {
        let f = shown ? fraction : 0
        let gradient = AngularGradient(colors: [color.opacity(0.45), color, color],
                                       center: .center, startAngle: .degrees(0), endAngle: .degrees(360))
        return Circle()
            .trim(from: 0, to: CGFloat(f))
            .stroke(gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .shadow(color: color.opacity(value == nil ? 0 : 0.6), radius: 8)
            .animation(.easeOut(duration: 0.9), value: value)
    }

    private var center: some View {
        VStack(spacing: -2) {
            Text(valueText)
                .font(Theme.number(size * 0.3, .heavy))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy, value: value)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(unit.isEmpty ? " " : unit)
                .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                .opacity(value == nil ? 0 : 1)
        }
        .padding(.horizontal, lineWidth)
    }
}

// MARK: - vs-usual chip

struct UsualChip: View {
    let value: Double?
    let usual: Double?
    var higherIsBetter: Bool?
    /// Today's total is still building: show "x % of usual" instead of a verdict.
    var progress = false
    /// Show the absolute difference with this unit ("+0.3 °C") instead of a percentage (temperatures, SpO₂).
    var deltaUnit: String? = nil

    private var color: Color {
        if progress {
            guard let v = value, let u = usual, u > 0 else { return .secondary }
            return v >= u ? Theme.green : Theme.accent
        }
        guard higherIsBetter != nil else { return .secondary }
        let c = Theme.versusUsual(value, usual: usual, higherIsBetter: higherIsBetter)
        return c == .primary ? .secondary : c
    }

    private var text: String {
        guard let v = value, let u = usual, u != 0 else { return usual == nil ? "no usual yet" : "–" }
        if progress { return String(format: "%.0f%% of usual day", v / u * 100) }
        if let deltaUnit {
            let d = v - u
            if abs(d) < 0.05 { return "at usual" }
            return String(format: "%+.1f", d) + deltaUnit + " vs usual"
        }
        let pct = (v - u) / abs(u) * 100
        if abs(pct) < 1 { return "at usual" }
        return String(format: "%.0f%% vs usual", abs(pct))
    }

    private var arrow: String? {
        guard !progress, let v = value, let u = usual, u != 0, abs(v - u) / abs(u) >= 0.01 else { return nil }
        return v > u ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill"
    }

    var body: some View {
        HStack(spacing: 3) {
            if let arrow { Image(systemName: arrow).font(.system(size: 7, weight: .bold)) }
            Text(text).font(.caption2.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}

// MARK: - Stat tile

struct StatTile: View {
    let icon: String
    let label: String
    let value: Double?
    var unit: String = ""
    var decimals: Int = 0
    var usual: Double? = nil
    var higherIsBetter: Bool? = nil
    var progress = false
    /// Replaces the chip when there is nothing to compare with (e.g. "estimate").
    var note: String? = nil
    var tint: Color = Theme.accent
    var deltaUnit: String? = nil
    /// Adds an ⓘ button explaining the metric.
    var info: MetricInfo? = nil

    private var valueText: String {
        guard let v = value else { return "–" }
        if v >= 1000 { return v.formatted(.number.precision(.fractionLength(0))) }
        return String(format: "%.\(decimals)f", v)
    }

    private var valueColor: Color {
        guard !progress, higherIsBetter != nil else { return .primary }
        return Theme.versusUsual(value, usual: usual, higherIsBetter: higherIsBetter)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.caption.weight(.bold)).foregroundStyle(tint)
                Text(label.uppercased())
                    .font(.caption2.weight(.heavy)).tracking(0.9)
                    .foregroundStyle(Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if let info { MetricInfoButton(info).font(.caption) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(valueText)
                    .font(Theme.number(28, .heavy)).monospacedDigit()
                    .foregroundStyle(valueColor)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: value)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        .opacity(value == nil ? 0 : 1)
                }
            }
            chip
        }
        .cardStyle(padding: 12)
    }

    @ViewBuilder private var chip: some View {
        if usual == nil, let note {
            Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .padding(.vertical, 3)
        } else {
            UsualChip(value: value, usual: usual, higherIsBetter: higherIsBetter, progress: progress,
                      deltaUnit: deltaUnit)
        }
    }
}
