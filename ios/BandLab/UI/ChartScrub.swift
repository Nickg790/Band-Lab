import Charts
import SwiftUI

/// Thumb scrubbing for Swift Charts: drag a finger sideways across a chart to read the exact value and time at
/// that point. Shared by every chart so it looks and behaves the same everywhere.
///
/// How to use it in a chart:
/// 1. Keep the raw x under the finger in state: `@State private var scrubX: Date?` (or `Double?` for seconds).
/// 2. Attach `.chartScrub($scrubX)` to the `Chart`.
/// 3. Snap to a data point with `ChartScrub.nearest(points, to: scrubX) { $0.date }` and, inside the `Chart`
///    builder (outside any `ForEach`), add `ScrubMarker(x:y:text:color:)` for it.
///
/// The selection is cleared automatically when the finger lifts (or the touch is taken over by the scroll view).
enum ChartScrub {
    /// The element whose x is closest to `x` (nil when there is no selection or no data).
    static func nearest<T, X: Comparable & Strideable>(_ items: [T], to x: X?, by key: (T) -> X) -> T?
    where X.Stride: SignedNumeric & Comparable {
        guard let x else { return nil }
        return items.min { a, b in distance(key(a), x) < distance(key(b), x) }
    }

    private static func distance<X: Strideable>(_ a: X, _ b: X) -> X.Stride where X.Stride: SignedNumeric & Comparable {
        let d = a.distance(to: b)
        return d < 0 ? -d : d
    }

    private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE MMM d"; return f }()
    private static let dayYearFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE MMM d yyyy"; return f }()

    /// "Tue Dec 2" (with the year added when it isn't this year).
    static func day(_ d: Date) -> String {
        Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? dayFormat.string(from: d) : dayYearFormat.string(from: d)
    }

    /// Clock time in the phone's 12/24-hour style, e.g. "03:14".
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// Elapsed seconds as m:ss, e.g. "2:05".
    static func elapsed(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The small value bubble shown above the scrub line.
struct ChartScrubBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.15), lineWidth: 0.5))
    }
}

/// Thin vertical line + dot at the selected point, with the value bubble above the plot.
/// `y` nil draws just the line and bubble.
struct ScrubMarker<X: Plottable, Y: Plottable>: ChartContent {
    let x: X
    let y: Y?
    let text: String
    var color: Color = Theme.accent

    var body: some ChartContent {
        RuleMark(x: .value("Selected", x))
            .foregroundStyle(Color.white.opacity(0.4))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .top, spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                ChartScrubBubble(text: text)
            }
        if let y {
            // A dark ring under the coloured dot keeps it visible on top of the line.
            PointMark(x: .value("Selected", x), y: .value("Selected value", y))
                .symbolSize(110)
                .foregroundStyle(Color.black.opacity(0.7))
            PointMark(x: .value("Selected", x), y: .value("Selected value", y))
                .symbolSize(50)
                .foregroundStyle(color)
        }
    }
}

extension View {
    /// Sets `selection` to the chart's x value under the finger while it is dragged sideways over the chart,
    /// and back to nil when the finger lifts. Works like `chartXSelection(value:)`, but only starts on a mostly
    /// horizontal drag, so vertical swipes that start on the chart still scroll the page.
    func chartScrub<X: Plottable>(_ selection: Binding<X?>) -> some View {
        modifier(ChartScrubModifier(selection: selection))
    }
}

private struct ChartScrubModifier<X: Plottable>: ViewModifier {
    @Binding var selection: X?

    /// Per-touch state. `@GestureState` resets itself when the drag ends or is cancelled (e.g. the scroll view
    /// takes the touch), so the bubble can never get stuck on screen.
    private struct Drag: Equatable {
        var horizontal: Bool
        var x: CGFloat
    }
    @GestureState private var drag: Drag?

    func body(content: Content) -> some View {
        content.chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    // Simultaneous so the surrounding ScrollView / List keeps receiving the touch and can scroll.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8)
                            .updating($drag) { value, state, _ in
                                // The direction is decided once, from the first movement of this touch.
                                let horizontal = state?.horizontal
                                    ?? (abs(value.translation.width) > abs(value.translation.height))
                                state = Drag(horizontal: horizontal, x: value.location.x)
                            }
                    )
                    .onChange(of: drag) { _, d in
                        guard let d, d.horizontal, let anchor = proxy.plotFrame else {
                            if selection != nil { selection = nil }
                            return
                        }
                        let plot = geo[anchor]
                        let x = min(max(d.x, plot.minX), plot.maxX) - plot.minX
                        selection = proxy.value(atX: x, as: X.self)
                    }
            }
        }
    }
}
