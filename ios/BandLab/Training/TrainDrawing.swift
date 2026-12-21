import Foundation

/// Stick-figure exercise drawings (from the chest-push coach): a faded start pose, a solid finish pose, the equipment
/// and a red arrow for the direction of the movement. The poses live in TrainDrawingData.swift; TrainViews draws them.
enum TrainDrawing {
    struct Pose: Equatable {
        let props: String
        let start: String
        let end: String
        let arrow: String
    }

    /// One drawn piece: a kind letter (see TrainDrawingData.swift) and its points in the 120 × 100 box.
    struct Segment: Equatable {
        let kind: Character
        let points: [CGPoint]
    }

    /// Drawing key for an exercise name (exact name first, then keywords for ones typed in by hand).
    static func key(for name: String) -> String? {
        if let k = byName[name] { return k }
        let n = name.lowercased()
        for (pattern, k) in patterns where n.range(of: pattern, options: .regularExpression) != nil { return k }
        return nil
    }

    static func pose(for name: String) -> Pose? { key(for: name).flatMap { poses[$0] } }

    /// "h18,84|t28,86 62,86" → [h (18,84)], [t (28,86) (62,86)]
    static func segments(_ s: String) -> [Segment] {
        s.split(separator: "|").compactMap { part in
            guard let kind = part.first else { return nil }
            return Segment(kind: kind, points: points(String(part.dropFirst())))
        }
    }

    static func points(_ s: String) -> [CGPoint] {
        s.split(separator: " ").compactMap { p in
            let v = p.split(separator: ",").compactMap { Double($0) }
            return v.count == 2 ? CGPoint(x: v[0], y: v[1]) : nil
        }
    }
}
