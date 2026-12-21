import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A macro estimate for a described food.
struct MacroGuess: Equatable {
    var name: String
    var kcal: Int
    var protein: Int
    var carbs: Int
    var fat: Int
}

enum FoodAIError: Error {
    case unavailable(String)
}

/// On-device macro estimation using Apple's Foundation Models: free, no network, no API key.
/// Needs iOS 26 with Apple Intelligence; when `available` is false the Food page falls back to the
/// learned quick-adds and typed numbers.
enum FoodAI {
    /// Whether an on-device estimate can run right now.
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// A short, human explanation to show when `available` is false.
    static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return "" }
            return "On-device estimates need Apple Intelligence turned on (Settings › Apple Intelligence). Until then, tap a frequent food or type the numbers."
        }
        #endif
        return "On-device estimates need iOS 26 with Apple Intelligence. Tap a frequent food or type the numbers."
    }

    /// Estimate macros for a free-text meal such as "plate of pasta bolognese".
    static func estimate(_ text: String) async throws -> MacroGuess {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                throw FoodAIError.unavailable(unavailableReason)
            }
            // A string literal satisfies `instructions:` whether it takes String or Instructions.
            let session = LanguageModelSession(instructions: """
            You estimate the nutrition of a described meal or food for an adult.
            Given a short description such as "plate of pasta bolognese" or "2 eggs and toast",
            give your single best estimate for the whole described amount: a short food name, total
            calories (kcal), and whole grams of protein, carbohydrates and fat. Assume a typical home
            or restaurant portion when no amount is given. Give realistic numbers, never ranges or zero.
            """)
            // A string interpolation satisfies `to:` whether it takes String or Prompt.
            let response = try await session.respond(to: "Estimate the nutrition of: \(text)",
                                                     generating: MacroEstimate.self)
            let e = response.content
            return MacroGuess(name: e.name, kcal: max(0, e.kcal), protein: max(0, e.protein),
                              carbs: max(0, e.carbs), fat: max(0, e.fat))
        }
        #endif
        throw FoodAIError.unavailable(unavailableReason)
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct MacroEstimate {
    @Guide(description: "A short name for the food, e.g. Pasta bolognese")
    var name: String
    @Guide(description: "Total calories in kcal for the whole described amount")
    var kcal: Int
    @Guide(description: "Grams of protein")
    var protein: Int
    @Guide(description: "Grams of carbohydrates")
    var carbs: Int
    @Guide(description: "Grams of fat")
    var fat: Int
}
#endif
