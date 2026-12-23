import Foundation
import Security

// The in-app AI coach: ask training / nutrition / recovery questions and get answers from Google's Gemini,
// which also powers the Food page's macro estimates. The key is yours, pasted once in More ▸ AI coach and
// kept in the iOS Keychain — never in the app's code, its database, or a backup. Your questions and the chat
// are sent to Google; with "Let the coach see my data" on (More ▸ AI coach), a short summary of your recovery,
// sleep, food and training goes too, so answers fit you — never your name or anything identifying.

/// The Gemini API key, stored in the iOS Keychain (not UserDefaults or the SQLite store, so it never
/// lands in an export or iCloud backup of the database).
enum CoachKeychain {
    private static let service = "dev.bandlab.coach"
    private static let account = "gemini.apiKey"

    /// Save a key (trimmed). Passing nil/empty removes it. Returns whether the store succeeded.
    @discardableResult
    static func set(_ value: String?) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
              let data = v.data(using: .utf8) else { return true }   // removing is success
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// The saved key, or nil if none.
    static func get() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }
}

enum CoachError: LocalizedError {
    case noKey
    case network
    case modelNotFound
    case blocked(String)
    case empty
    case api(Int, String)   // Google's status code + message — the only debug channel on-device

    var errorDescription: String? {
        switch self {
        case .noKey:         return "Add your free Gemini key in More ▸ AI coach first."
        case .network:       return "Couldn't reach Google. Check your connection and try again."
        case .modelNotFound: return "No available Gemini model for this key yet — the free tier may still be enabling. Try again in a minute."
        case .blocked(let r): return "Google blocked that request (\(r)). Try rephrasing it."
        case .empty:         return "No answer came back. Try again."
        case .api(let code, let msg): return code == 0 ? msg : "Gemini error \(code): \(msg)"
        }
    }
}

/// A thin client for Gemini's v1beta generateContent REST API.
/// Endpoint: POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent
/// Auth: the key goes in the `x-goog-api-key` header, never in the URL.
enum GeminiClient {
    private static let base = "https://generativelanguage.googleapis.com/v1beta"
    private static let defaultModel = "gemini-flash-lite-latest"
    private static let modelKey = "coach.model.v2"

    /// The model to use. Defaults to the fast flash-lite alias; replaced by a discovered one if that 404s.
    static var model: String {
        get { UserDefaults.standard.string(forKey: modelKey) ?? defaultModel }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    /// One coach turn. `history` is the whole conversation (oldest first), ending with the new question.
    /// `imageJPEG`, when set, is attached to that last turn (used by the Food page's photo estimates).
    static func reply(system: String, history: [(role: CoachChat.Role, text: String)],
                      key: String, imageJPEG: Data? = nil) async throws -> String {
        do {
            return try await call(model: model, system: system, history: history, key: key, imageJPEG: imageJPEG)
        } catch CoachError.modelNotFound {
            // The stored/default model name is gone (Google renamed it). Discover a current one, once.
            guard let found = try await discoverModel(key: key) else { throw CoachError.modelNotFound }
            model = found
            return try await call(model: found, system: system, history: history, key: key, imageJPEG: imageJPEG)
        }
    }

    private static let foodSystem = """
    You estimate the nutrition of a meal or food for an adult, from a short description or a photo. Give your \
    single best estimate for the WHOLE portion described or shown; assume a typical portion when no amount is \
    given. Reply with ONLY a compact JSON object and nothing else, exactly: \
    {"name":"short food name","kcal":int,"protein":int,"carbs":int,"fat":int}. Use realistic, non-zero whole \
    numbers; macros in grams. If there is no food at all, reply {"name":"none","kcal":0,"protein":0,"carbs":0,"fat":0}.
    """

    /// A free-text food/meal → macro estimate, using the same key. Returns whole-gram macros.
    static func estimateFood(_ description: String, key: String) async throws -> MacroGuess {
        let text = try await reply(system: foodSystem,
                                   history: [(role: .user, text: "Estimate the nutrition of: \(description)")],
                                   key: key)
        return try parseMacros(from: text, fallback: description)
    }

    /// A food photo → macro estimate. `jpeg` is a re-encoded (EXIF-free) image; no personal context is sent.
    static func estimateFood(photo jpeg: Data, key: String) async throws -> MacroGuess {
        let text = try await reply(system: foodSystem,
                                   history: [(role: .user, text: "Estimate the nutrition of the food in this photo.")],
                                   key: key, imageJPEG: jpeg)
        let g = try parseMacros(from: text, fallback: "Meal photo")
        guard g.name.lowercased() != "none", g.kcal > 0 else {
            throw CoachError.api(0, "No food found in that photo. Try another shot, or type it above.")
        }
        return g
    }

    private static func parseMacros(from text: String, fallback: String) throws -> MacroGuess {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else {
            throw CoachError.empty
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8))) as? [String: Any] else {
            throw CoachError.empty
        }
        func int(_ key: String) -> Int {
            if let n = obj[key] as? NSNumber { return n.intValue }
            if let s = obj[key] as? String, let d = Double(s) { return Int(d.rounded()) }
            return 0
        }
        let name = (obj["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return MacroGuess(name: name.isEmpty ? fallback : name,
                          kcal: max(0, int("kcal")), protein: max(0, int("protein")),
                          carbs: max(0, int("carbs")), fat: max(0, int("fat")))
    }

    private static func call(model: String, system: String,
                             history: [(role: CoachChat.Role, text: String)],
                             key: String, imageJPEG: Data? = nil) async throws -> String {
        guard let url = URL(string: "\(base)/models/\(model):generateContent") else { throw CoachError.modelNotFound }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = imageJPEG == nil ? 30 : 45   // uploads need a little longer

        var contents: [[String: Any]] = history.suffix(19).map { turn in
            ["role": turn.role == .user ? "user" : "model", "parts": [["text": turn.text]]]
        }
        // Attach an image to the latest (user) turn for photo estimates. base64EncodedString() is single-line.
        if let imageJPEG, !contents.isEmpty,
           var parts = contents[contents.count - 1]["parts"] as? [[String: Any]] {
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": imageJPEG.base64EncodedString()]])
            contents[contents.count - 1]["parts"] = parts
        }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": contents
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { throw CoachError.network }

        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let err = root?["error"] as? [String: Any]
        if let code = (resp as? HTTPURLResponse)?.statusCode, code != 200 {
            let msg = (err?["message"] as? String) ?? "HTTP \(code)"
            let status = (err?["status"] as? String) ?? ""
            if code == 404 || status == "NOT_FOUND" { throw CoachError.modelNotFound }
            throw CoachError.api(code, msg)   // 400 (often a bad key), 403, 429, 5xx
        }
        guard let root else { throw CoachError.network }

        if let pf = root["promptFeedback"] as? [String: Any], let reason = pf["blockReason"] as? String {
            throw CoachError.blocked(reason)
        }
        guard let candidates = root["candidates"] as? [[String: Any]], let first = candidates.first else {
            throw CoachError.empty
        }
        let parts = ((first["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        let text = parts.compactMap { part -> String? in
            if (part["thought"] as? Bool) == true { return nil }   // skip any "thinking" parts
            return part["text"] as? String
        }.joined()

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch first["finishReason"] as? String {
            case "MAX_TOKENS": throw CoachError.api(0, "The answer was cut off. Try a shorter question.")
            case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST": throw CoachError.blocked(first["finishReason"] as? String ?? "safety")
            default: throw CoachError.empty
            }
        }
        return text
    }

    /// Ask the API which models this key can use, and pick a current text model (prefer stable Flash, newest).
    private static func discoverModel(key: String) async throws -> String? {
        var comps = URLComponents(string: "\(base)/models")!
        comps.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 30

        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { throw CoachError.network }

        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let code = (resp as? HTTPURLResponse)?.statusCode, code != 200 {
            let msg = ((root?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
            throw CoachError.api(code, msg)
        }
        let models = (root?["models"] as? [[String: Any]]) ?? []
        return pick(from: models)
    }

    private static func pick(from models: [[String: Any]]) -> String? {
        let exclude = ["embedding", "embed", "aqa", "vision", "imagen", "image", "tts", "audio", "-live", "veo", "robotics", "gemma"]
        struct Cand { let id: String; let flash: Bool; let lite: Bool; let stable: Bool; let ver: Double }
        var cands: [Cand] = []
        for m in models {
            guard let name = m["name"] as? String else { continue }
            let methods = (m["supportedGenerationMethods"] as? [String]) ?? (m["supportedActions"] as? [String]) ?? []
            guard methods.contains("generateContent") else { continue }
            let id = name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
            let low = id.lowercased()
            guard low.contains("gemini"), !exclude.contains(where: { low.contains($0) }) else { continue }
            cands.append(Cand(id: id,
                              flash: low.contains("flash"),
                              lite: low.contains("lite"),
                              stable: !(low.contains("preview") || low.contains("exp")),
                              ver: firstNumber(low) ?? 0))
        }
        // Prefer Flash, then the faster "lite" variant, then stable over preview, then the newest version.
        return cands.sorted {
            (bit($0.flash), bit($0.lite), bit($0.stable), $0.ver) > (bit($1.flash), bit($1.lite), bit($1.stable), $1.ver)
        }.first?.id
    }

    private static func bit(_ b: Bool) -> Int { b ? 1 : 0 }

    private static func firstNumber(_ s: String) -> Double? {
        guard let r = s.range(of: #"[0-9]+(\.[0-9]+)?"#, options: .regularExpression) else { return nil }
        return Double(String(s[r]))
    }
}

/// The coach conversation shown on the Ask screen. Main thread only.
@MainActor
final class CoachChat: ObservableObject {
    enum Role { case user, coach }
    struct Msg: Identifiable, Equatable { let id = UUID(); let role: Role; var text: String }

    static let shared = CoachChat()

    @Published var messages: [Msg] = []
    @Published var input = ""
    @Published var sending = false
    @Published var error: String?

    var hasKey: Bool { CoachKeychain.get()?.isEmpty == false }

    /// Whether to send a short, non-identifying summary of the person's data with each question.
    nonisolated static var shareData: Bool {
        get { UserDefaults.standard.object(forKey: "coach.shareData") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "coach.shareData") }
    }

    func send() {
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !sending else { return }
        guard let key = CoachKeychain.get(), !key.isEmpty else { error = CoachError.noKey.errorDescription; return }
        error = nil
        input = ""
        messages.append(Msg(role: .user, text: question))
        sending = true
        let convo = messages.map { (role: $0.role, text: $0.text) }
        let sys = Self.shareData ? Self.system + "\n\n" + CoachContext.summary() : Self.system
        Task {
            do {
                let answer = try await GeminiClient.reply(system: sys, history: convo, key: key)
                messages.append(Msg(role: .coach, text: answer))
            } catch {
                // Drop the unanswered question so a retry doesn't send two user turns in a row; put it back in the box.
                if messages.last?.role == .user { messages.removeLast() }
                input = question
                self.error = (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
            }
            sending = false
        }
    }

    func clear() {
        messages.removeAll()
        error = nil
    }

    static let system = """
    You are Band Lab's in-app coach — a knowledgeable, straight-talking strength, nutrition and recovery \
    coach for an adult who lifts weights.

    How to answer:
    - Lead with the direct answer, then a brief why. Be concise.
    - Ground advice in mainstream exercise-science and nutrition evidence. Be honest about what is \
    well-supported versus uncertain, and say plainly when something barely matters.
    - Give real numbers — doses, grams, reps, sets, timing — when asked.
    - You may use **bold** for key terms and simple "- " bullet lines. Keep answers short and skimmable.
    - If a question needs the person's specific numbers, ask for them.
    - You are not a doctor. For injuries, symptoms, medications or medical conditions, give general \
    information and suggest they see a professional; never give prescription-drug dosing.
    """
}

/// A short, non-identifying summary of the person's Band Lab data, sent with coach questions when
/// "Let the coach see my data" is on. Numbers only — never a name, birth date or anything identifying.
enum CoachContext {
    @MainActor
    static func summary() -> String {
        let p = Profile.current
        let c = TrainCoach.shared
        var lines: [String] = []
        lines.append("Age \(Int(p.age)), \(p.isMale ? "male" : "female"), \(Int(p.heightCm)) cm, about \(Int(c.currentLb.rounded())) lb.")

        let r = c.readiness
        var night: [String] = []
        if let rec = r.recovery { night.append("recovery \(Int(rec))%") }
        if let sh = r.sleepHours { night.append(String(format: "%.1f h sleep", sh)) }
        if let n = c.lastNight {
            if let hrv = n.hrv { night.append("HRV \(Int(hrv)) ms") }
            if let rhr = n.rhr { night.append("resting HR \(Int(rhr)) bpm") }
        }
        if !night.isEmpty { lines.append("Last night: \(night.joined(separator: ", ")) (readiness \(r.level.rawValue)).") }

        let f = c.foodToday
        lines.append("Today so far: \(f.kcal) kcal, \(f.protein) g protein, \(f.carbs) g carbs, \(f.fat) g fat.")

        lines.append("Training: 4-day chest-focused block, week \(c.block.week); \(c.weekDone) of 4 workouts done this week; next is Day \(c.nextDay).")
        if let last = c.history.first {
            lines.append("Last workout: Day \(last.day) \"\(last.title)\" on \(last.date).")
        }
        return "The person's current Band Lab data (use it when relevant; it reflects right now):\n- "
            + lines.joined(separator: "\n- ")
    }
}
