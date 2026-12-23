import Foundation

// The 3-week chest push: plan days, exercise library, swaps and starting weights.
// Foundation only (no SwiftUI) so the logic can be tested off the phone.

enum MuscleGroup: String, Codable, CaseIterable, Identifiable {
    case chest, biceps, abs, back, shoulders, triceps, legs
    var id: String { rawValue }
    var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// One exercise in the library: name, rep range and a short form cue.
struct LibExercise: Equatable {
    let name: String
    let reps: String
    let note: String
}

/// A plan day: letter, title and its exercises (name, sets, reps, note).
struct PlanDay {
    let letter: String
    let title: String
    let exercises: [(name: String, sets: Int, reps: String, note: String)]
}

enum TrainPlan {
    static let order = ["A", "B", "C", "D"]

    static let days: [String: PlanDay] = [
        "A": PlanDay(letter: "A", title: "Heavy chest", exercises: [
            ("Dumbbell floor press", 3, "6-10", "Lie on the floor, elbows about 45°. Heaviest chest lift of the week."),
            ("Low-to-high cable fly", 3, "10-15", "Pulleys low, bring your hands up to chin height. Upper chest."),
            ("Lat pulldown", 2, "8-12", "Holds your back. No machine: kneeling cable pulldown."),
            ("Bayesian cable curl", 3, "10-15", "Face away from the cable, arm behind you, for a big stretch."),
            ("Captain's chair leg raise", 3, "10-15", "Forearms on the pads, back flat. Raise your legs toward your chest, no swinging. Lower slow."),
        ]),
        "B": PlanDay(letter: "B", title: "Chest volume + arms", exercises: [
            ("Feet-elevated push-ups", 2, "max", "Feet on a step or box. Stop about 1 rep short of failure."),
            ("Cable fly (mid height)", 2, "12-15", "Full stretch, squeeze hard in the middle."),
            ("Cable lateral raise", 2, "12-20", "Side delts, for width."),
            ("Dumbbell hammer curl", 2, "10-12", "Thumbs up the whole time."),
            ("Rope pushdown", 2, "10-15", "Spread the rope at the bottom."),
            ("Captain's chair leg raise", 3, "10-15", "Forearms on the pads, back flat. Raise your legs toward your chest, no swinging. Lower slow."),
        ]),
        "C": PlanDay(letter: "C", title: "Heavy chest B", exercises: [
            ("Chest press machine", 3, "8-12", "No machine: standing cable chest press."),
            ("Incline cable press", 3, "10-12", "Pulleys low, press up and in at about 30°."),
            ("Seated cable row", 2, "8-12", "Chest up, no rocking."),
            ("Straight-bar cable curl", 3, "10-12", "Elbows pinned to your sides."),
            ("Captain's chair leg raise", 3, "10-15", "Forearms on the pads, back flat. Raise your legs toward your chest, no swinging. No station: hanging knee raise."),
            ("Cable lateral raise", 2, "12-20", "Lead with the elbow."),
        ]),
        "D": PlanDay(letter: "D", title: "Chest pump + arms", exercises: [
            ("Low-to-high cable fly", 2, "12-15", "Upper chest."),
            ("Push-ups on dumbbells", 2, "max", "Hands on dumbbells for a deeper stretch."),
            ("Dumbbell curl", 2, "10-12", "No swinging. Lower slowly."),
            ("Overhead cable triceps extension", 2, "10-15", "Big stretch overhead."),
            ("Face pull", 2, "15-20", "Rear delts and posture."),
            ("Captain's chair leg raise", 3, "10-15", "Forearms on the pads, back flat. Raise your legs toward your chest, no swinging. Lower slow."),
        ]),
    ]

    static let library: [MuscleGroup: [LibExercise]] = [
        .chest: [
            LibExercise(name: "Dumbbell floor press", reps: "6-10", note: "Lie on the floor, elbows about 45°. Press up, pause when elbows touch."),
            LibExercise(name: "Chest press machine", reps: "8-12", note: "Handles in line with mid-chest. Squeeze at the top."),
            LibExercise(name: "Standing cable chest press", reps: "8-12", note: "Staggered stance, press forward and slightly in."),
            LibExercise(name: "Incline cable press", reps: "10-12", note: "Pulleys low, press up and in at about 30°."),
            LibExercise(name: "Low-to-high cable fly", reps: "10-15", note: "Pulleys low, hands up to chin height. Upper chest."),
            LibExercise(name: "Cable fly (mid height)", reps: "12-15", note: "Full stretch, squeeze hard in the middle."),
            LibExercise(name: "Pec deck", reps: "10-15", note: "Slight bend in the elbows, big squeeze."),
            LibExercise(name: "Feet-elevated push-ups", reps: "max", note: "Feet on a step or box. Upper chest."),
            LibExercise(name: "Push-ups on dumbbells", reps: "max", note: "Hands on dumbbells for a deeper stretch."),
            LibExercise(name: "Single-arm cable press", reps: "10-12", note: "One arm at a time, brace your core."),
            LibExercise(name: "Dips (chest lean)", reps: "6-12", note: "Lean forward. Skip if your shoulders complain."),
        ],
        .biceps: [
            LibExercise(name: "Bayesian cable curl", reps: "10-15", note: "Face away from the cable, arm behind you, for a big stretch."),
            LibExercise(name: "Dumbbell curl", reps: "10-12", note: "No swinging. Lower slowly."),
            LibExercise(name: "Dumbbell hammer curl", reps: "10-12", note: "Thumbs up the whole time."),
            LibExercise(name: "Straight-bar cable curl", reps: "10-12", note: "Elbows pinned to your sides."),
            LibExercise(name: "Rope hammer curl", reps: "10-15", note: "Cable, thumbs up."),
            LibExercise(name: "Preacher curl machine", reps: "10-12", note: "Full stretch at the bottom."),
            LibExercise(name: "Single-arm cable curl", reps: "10-15", note: "Slow on the way down."),
        ],
        .abs: [
            LibExercise(name: "Captain's chair leg raise", reps: "10-15", note: "Forearms on the pads, back flat. Raise your legs toward your chest, no swinging."),
            LibExercise(name: "Cable crunch", reps: "10-15", note: "Kneeling. Curl your ribs toward your hips."),
            LibExercise(name: "Dead bug", reps: "8/side", note: "Slow, lower back pressed to the floor. Helps the rib flare."),
            LibExercise(name: "Hanging knee raise", reps: "10-15", note: "Curl your pelvis up, no swinging."),
            LibExercise(name: "Reverse crunch", reps: "10-15", note: "On the floor, roll your hips off the ground."),
            LibExercise(name: "Pallof press", reps: "10/side", note: "Resist the cable pulling you sideways."),
            LibExercise(name: "Ab crunch machine", reps: "10-15", note: "Slow, squeeze at the bottom."),
            LibExercise(name: "Plank", reps: "30-45 s", note: "Squeeze glutes, ribs down."),
        ],
        .back: [
            LibExercise(name: "Lat pulldown", reps: "8-12", note: "Pull your elbows down to your sides."),
            LibExercise(name: "Kneeling cable pulldown", reps: "10-12", note: "High pulley, kneel, pull to your upper chest."),
            LibExercise(name: "Single-arm cable pulldown", reps: "10-12", note: "Big stretch at the top."),
            LibExercise(name: "Seated cable row", reps: "8-12", note: "Chest up, no rocking."),
            LibExercise(name: "Machine row", reps: "8-12", note: "Chest on the pad, easy on the lower back."),
            LibExercise(name: "Straight-arm pulldown", reps: "12-15", note: "Arms straight, feel your lats."),
            LibExercise(name: "Face pull", reps: "15-20", note: "Rear delts and posture."),
        ],
        .shoulders: [
            LibExercise(name: "Cable lateral raise", reps: "12-20", note: "Side delts, for width. Lead with the elbow."),
            LibExercise(name: "Dumbbell lateral raise", reps: "12-20", note: "Light and controlled."),
            LibExercise(name: "Machine lateral raise", reps: "12-20", note: "Pause at the top."),
            LibExercise(name: "Reverse cable fly", reps: "15-20", note: "Rear delts."),
        ],
        .triceps: [
            LibExercise(name: "Rope pushdown", reps: "10-15", note: "Spread the rope at the bottom."),
            LibExercise(name: "Overhead cable triceps extension", reps: "10-15", note: "Big stretch overhead."),
            LibExercise(name: "Straight-bar pushdown", reps: "10-15", note: "Elbows pinned."),
            LibExercise(name: "Single-arm cable extension", reps: "12-15", note: "One arm at a time."),
        ],
        .legs: [
            LibExercise(name: "Leg curl", reps: "10-15", note: "Slow on the way down."),
            LibExercise(name: "Leg extension", reps: "12-15", note: "Pause at the top."),
            LibExercise(name: "Calf raise", reps: "12-20", note: "Pause at the bottom."),
            LibExercise(name: "Leg press", reps: "10-15", note: "Lower back flat on the pad."),
            LibExercise(name: "Glute bridge", reps: "12-15", note: "Dumbbell on your hips."),
        ],
    ]

    /// The best stand-in when an exercise is swapped out.
    static let suggestedSwap: [String: String] = [
        "Dumbbell floor press": "Chest press machine", "Chest press machine": "Dumbbell floor press",
        "Standing cable chest press": "Chest press machine", "Low-to-high cable fly": "Incline cable press",
        "Incline cable press": "Low-to-high cable fly", "Cable fly (mid height)": "Pec deck",
        "Pec deck": "Cable fly (mid height)", "Feet-elevated push-ups": "Push-ups on dumbbells",
        "Push-ups on dumbbells": "Feet-elevated push-ups", "Lat pulldown": "Kneeling cable pulldown",
        "Seated cable row": "Machine row", "Bayesian cable curl": "Single-arm cable curl",
        "Straight-bar cable curl": "Dumbbell curl", "Dumbbell curl": "Straight-bar cable curl",
        "Dumbbell hammer curl": "Rope hammer curl", "Cable crunch": "Ab crunch machine",
        "Captain's chair leg raise": "Hanging knee raise", "Hanging knee raise": "Reverse crunch", "Dead bug": "Pallof press",
        "Cable lateral raise": "Dumbbell lateral raise", "Rope pushdown": "Straight-bar pushdown",
        "Overhead cable triceps extension": "Single-arm cable extension", "Face pull": "Reverse cable fly",
    ]

    /// Starting guesses (lb) for a strong, detrained 175 lb ex-athlete. Dumbbells are per hand.
    static let startWeight: [String: Double] = [
        "Dumbbell floor press": 50, "Chest press machine": 110, "Standing cable chest press": 30,
        "Incline cable press": 25, "Low-to-high cable fly": 15, "Cable fly (mid height)": 20, "Pec deck": 90,
        "Single-arm cable press": 30, "Bayesian cable curl": 15, "Dumbbell curl": 30, "Dumbbell hammer curl": 30,
        "Straight-bar cable curl": 50, "Rope hammer curl": 40, "Preacher curl machine": 50,
        "Single-arm cable curl": 15, "Cable crunch": 70, "Pallof press": 25, "Ab crunch machine": 70,
        "Lat pulldown": 120, "Kneeling cable pulldown": 80, "Single-arm cable pulldown": 40, "Seated cable row": 120,
        "Machine row": 100, "Straight-arm pulldown": 40, "Face pull": 40, "Cable lateral raise": 10,
        "Dumbbell lateral raise": 15, "Machine lateral raise": 40, "Reverse cable fly": 10, "Rope pushdown": 50,
        "Overhead cable triceps extension": 40, "Straight-bar pushdown": 60, "Single-arm cable extension": 20,
        "Leg curl": 90, "Leg extension": 100, "Calf raise": 40, "Leg press": 270, "Glute bridge": 50,
    ]

    static var allNames: [String] { MuscleGroup.allCases.flatMap { library[$0] ?? [] }.map(\.name) }

    static func lookup(_ name: String) -> (group: MuscleGroup, ex: LibExercise)? {
        for g in MuscleGroup.allCases {
            if let x = library[g]?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return (g, x) }
        }
        return nil
    }

    /// Muscle group of any exercise name, including ones typed in by hand.
    static func group(of name: String) -> MuscleGroup {
        if let g = lookup(name)?.group { return g }
        let n = name.lowercased()
        let rules: [(MuscleGroup, [String])] = [
            (.legs, ["leg ", "leg-", "calf", "squat", "lunge", "glute", "hamstring", "quad"]),
            (.abs, ["crunch", "knee raise", "leg raise", "captain", "plank", "dead bug", "pallof", " abs", "sit-up", "situp"]),
            (.triceps, ["pushdown", "tricep", "skull"]),
            (.biceps, ["curl"]),
            (.shoulders, ["lateral", "delt", "shoulder", "reverse fly", "reverse cable fly"]),
            (.back, ["row", "pulldown", "pull-up", "pullup", "chin-up", "face pull", " lat"]),
        ]
        for (g, keys) in rules where keys.contains(where: { n.contains($0) || n.hasPrefix($0.trimmingCharacters(in: .whitespaces)) }) {
            // "leg curl" is legs, not biceps: the legs rule comes first.
            return g
        }
        return .chest
    }

    static func isBodyweight(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["push-up", "pushup", "push up", "dip", "dead bug", "knee raise", "leg raise", "reverse crunch", "plank",
                "pull-up", "pullup", "chin-up", "sit-up"].contains { n.contains($0) }
    }

    static func isDumbbell(_ name: String) -> Bool { name.lowercased().contains("dumbbell") }

    static func unit(_ name: String) -> String { isDumbbell(name) ? "lb each" : "lb" }

    /// Weight step: 10 lb on machine stacks, 5 lb for dumbbells and cables.
    static func increment(_ name: String) -> Double {
        let n = name.lowercased()
        if n.contains("single-arm") { return 5 }
        return ["machine", "pec deck", "pulldown", "seated cable row", "leg press", "leg curl", "leg extension"]
            .contains { n.contains($0) } ? 10 : 5
    }

    /// Presses, rows and pulldowns get 2 minutes of rest, everything else 75 s.
    static func restSeconds(_ name: String) -> Int {
        let n = name.lowercased()
        if n.contains("pushdown") || n.contains("pallof") { return 75 }
        return ["press", "pulldown", "row", "dip", "push-up", "pushup"].contains { n.contains($0) } ? 120 : 75
    }
}

/// A rep target parsed from "6-10", "8/side", "30-45 s" or "max".
struct RepRange: Equatable {
    var lo: Int
    var hi: Int
    var seconds: Bool

    init?(_ text: String) {
        let s = text.lowercased()
        let digits = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard let a = digits.first else { return nil }
        lo = a
        hi = digits.count > 1 && (s.contains("-") || s.contains("–")) ? max(a, digits[1]) : a
        seconds = s.range(of: #"\d\s*s\b"#, options: .regularExpression) != nil || s.contains("sec")
    }

    var mid: Int { Int((Double(lo + hi) / 2).rounded()) }
}
