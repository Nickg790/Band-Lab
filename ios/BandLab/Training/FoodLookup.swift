import Foundation

/// Calories and the three macros for one amount of food.
struct FoodMacros: Equatable {
    var kcal: Double
    var protein: Double
    var carbs: Double
    var fat: Double
}

/// A product looked up from its barcode on Open Food Facts.
/// `perServing` is the database's "one serving"; `per100g` is the fallback when no serving is listed.
struct ScannedFood: Identifiable, Equatable {
    var code: String
    var name: String
    var perServing: FoodMacros?
    var per100g: FoodMacros?
    var servingGrams: Double?

    var id: String { code }
}

enum FoodLookupError: Error {
    case notFound      // no such product, or it has no usable nutrition
    case network       // couldn't reach the database
}

/// Looks up a scanned barcode's nutrition on Open Food Facts — a free, open, community database.
/// It sends only the barcode number: no account, no API key, no personal data.
enum FoodLookup {
    static func lookup(_ barcode: String) async throws -> ScannedFood {
        let code = barcode.trimmingCharacters(in: .whitespaces)
        guard code.count >= 6, code.allSatisfy(\.isNumber) else { throw FoodLookupError.notFound }

        var comps = URLComponents(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json")!
        comps.queryItems = [URLQueryItem(name: "fields", value: "product_name,brands,serving_quantity,nutriments")]
        var req = URLRequest(url: comps.url!)
        // A generic client name — never anything that identifies the user.
        req.setValue("FoodBarcodeLookup/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch {
            throw FoodLookupError.network
        }

        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 { throw FoodLookupError.notFound }
            if http.statusCode != 200 { throw FoodLookupError.network }   // 429, 5xx, etc.
        }

        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw FoodLookupError.notFound
        }
        // status 0 means "product not found".
        if let status = number(root["status"]), status == 0 { throw FoodLookupError.notFound }
        guard let product = root["product"] as? [String: Any] else { throw FoodLookupError.notFound }

        let nutriments = product["nutriments"] as? [String: Any] ?? [:]
        let serving = macros(nutriments, suffix: "_serving")
        let per100 = macros(nutriments, suffix: "_100g")
        guard serving != nil || per100 != nil else { throw FoodLookupError.notFound }

        return ScannedFood(code: code,
                           name: productName(product),
                           perServing: serving,
                           per100g: per100,
                           servingGrams: number(product["serving_quantity"]))
    }

    private static func productName(_ p: [String: Any]) -> String {
        let n = (p["product_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let brand = (p["brands"] as? String ?? "")
            .split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if n.isEmpty { return brand.isEmpty ? "Scanned item" : brand }
        if !brand.isEmpty, !n.lowercased().contains(brand.lowercased()) { return "\(brand) \(n)" }
        return n
    }

    /// kcal / protein / carbs / fat for one suffix ("_serving" or "_100g"); nil when none of them are present.
    private static func macros(_ n: [String: Any], suffix: String) -> FoodMacros? {
        var kcal = number(n["energy-kcal\(suffix)"])
        if kcal == nil, let kj = number(n["energy\(suffix)"]) { kcal = kj / 4.184 }  // some products list only kJ
        let p = number(n["proteins\(suffix)"])
        let c = number(n["carbohydrates\(suffix)"])
        let f = number(n["fat\(suffix)"])
        if kcal == nil, p == nil, c == nil, f == nil { return nil }
        return FoodMacros(kcal: max(0, kcal ?? 0), protein: max(0, p ?? 0),
                          carbs: max(0, c ?? 0), fat: max(0, f ?? 0))
    }

    /// Open Food Facts values arrive as numbers most of the time, strings now and then.
    private static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.replacingOccurrences(of: ",", with: ".")) }
        return nil
    }
}
