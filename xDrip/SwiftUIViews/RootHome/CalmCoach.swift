//
//  CalmCoach.swift
//  xdrip
//
//  Fork: a chat about food, habits and goals, answered by Claude or OpenAI from a compact summary
//  of the person's own data. To keep token use low:
//  - the summary (not raw readings) is built once when a conversation starts and kept unchanged,
//    so the instructions, summary and earlier turns are a stable prefix that the provider caches;
//  - the transcript is append-only and sent as plain text (Claude runs with thinking off);
//  - replies are asked to be short, and long conversations are nudged to start fresh.
//

import AVFoundation
import PhotosUI
import Speech
import SwiftUI

// MARK: - Data summary

enum CalmCoachContext {
    /// A few thousand tokens describing the last two weeks, goals and measurements.
    static func build(coreDataManager: CoreDataManager, data: CalmGoalData, goals: [CalmGoalProgress], foodImpact: String? = nil) -> String {
        let now = data.now
        let day: TimeInterval = 24 * 3600
        let isMgDl = UserDefaults.standard.bloodGlucoseUnitIsMgDl
        let unit = isMgDl ? "mg/dL" : "mmol/L"
        let low = UserDefaults.standard.lowMarkValue
        let high = UserDefaults.standard.highMarkValue
        func g(_ mgDl: Double) -> String { LogGlucoseResponse.format(mgDl) }
        func whole(_ value: Double) -> String { Int(value.rounded()).formatted() }
        func percent(_ part: Int, of total: Int) -> String { total == 0 ? "–" : "\(Int((Double(part) / Double(total) * 100).rounded()))%" }

        var lines: [String] = []
        lines.append("Data summary as of \(now.formatted(date: .complete, time: .shortened)). Glucose unit: \(unit). Low line \(g(low)), high line \(g(high)).")

        // Glucose, this fortnight and the one before
        func period(_ from: Date, _ to: Date) -> String? {
            let readings = data.readings(from: from, to: to)
            guard readings.count >= 100, let mean = data.mean(readings) else { return nil }
            let inRange = readings.filter { $0.value >= low && $0.value <= high }.count
            let above = readings.filter { $0.value > high }.count
            let below = readings.filter { $0.value < low }.count
            return "average \(g(mean)), estimated A1c (GMI) \(CalmGoalData.gmi(meanMgDl: mean).formatted(.number.precision(.fractionLength(1))))%, time in range \(percent(inRange, of: readings.count)), above \(percent(above, of: readings.count)), below \(percent(below, of: readings.count)), \(readings.count) readings"
        }
        if let current = period(now - 14 * day, now) { lines.append("Last 14 days: \(current).") }
        if let previous = period(now - 28 * day, now - 14 * day) { lines.append("The 14 days before: \(previous).") }

        let recent = data.readings(from: now - 14 * day, to: now)
        let episodes = CalmExcursionSummary.find(in: recent, lowMgDl: low, highMgDl: high)
        let highs = episodes.filter { $0.kind == .high }
        let lows = episodes.filter { $0.kind == .low }
        if !episodes.isEmpty {
            var byHour: [Int: Int] = [:]
            for episode in highs { byHour[Calendar.current.component(.hour, from: episode.start), default: 0] += 1 }
            let busiest = byHour.sorted { $0.value > $1.value }.prefix(3).map { "\(hourText($0.key)) (\($0.value))" }
            lines.append("Highs lasting 15+ min in the last 14 days: \(highs.count)\(busiest.isEmpty ? "" : ", most often starting around \(busiest.joined(separator: ", "))"); longest \(highs.map(\.duration).max().map { $0.calmDurationText } ?? "–"), highest \(highs.map(\.extremeMgDl).max().map(g) ?? "–"). Lows: \(lows.count)\(lows.isEmpty ? "" : ", lowest \(g(lows.map(\.extremeMgDl).min() ?? 0))").")
        }

        // By day
        let calendar = Calendar.current
        var dayLines: [String] = []
        for offset in 0..<14 {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now)) else { continue }
            let readings = data.readings(from: date, to: date + day)
            let meals = data.days[date]
            guard !readings.isEmpty || meals != nil else { continue }
            var parts = [date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())]
            if let mean = data.mean(readings) {
                parts.append("avg \(g(mean)), in range \(percent(readings.filter { $0.value >= low && $0.value <= high }.count, of: readings.count))")
            }
            if let meals {
                parts.append("\(meals.meals) meals, \(whole(meals.carbs)) g carbs" + (meals.calories.map { ", \(whole($0)) kcal" } ?? ""))
            }
            dayLines.append(parts.joined(separator: ": "))
        }
        if !dayLines.isEmpty { lines.append("By day, newest first:\n" + dayLines.joined(separator: "\n")) }

        // Meals and workouts with how glucose answered
        let entries = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 400, howOld: 14 * day)
            .filter { !$0.treatmentdeleted && $0.treatmentType.isMealOrWorkout && $0.date <= now }
        var mealLines: [String] = []
        var rated: [(name: String, rise: Double)] = []
        for entry in entries.prefix(60) {
            let name = LogEntryText.title(type: entry.treatmentType, notes: entry.notes)
            var parts = ["\(entry.date.formatted(.dateTime.weekday(.abbreviated).day().hour().minute())) \(entry.treatmentType == .Carbs ? "Meal" : "Workout"): \(name)"]
            if let amount = LogEntryText.amount(type: entry.treatmentType, value: entry.value) { parts.append(amount) }
            if entry.treatmentType == .Carbs, let nutrition = MealNutritionStore.nutrition(for: entry.objectID) {
                var facts: [String] = []
                if let kcal = nutrition.calories { facts.append("\(whole(kcal)) kcal") }
                if let protein = nutrition.protein { facts.append("protein \(whole(protein)) g") }
                if let fat = nutrition.fat { facts.append("fat \(whole(fat)) g") }
                if let fiber = nutrition.fiber { facts.append("fiber \(whole(fiber)) g") }
                if let sugar = nutrition.sugar { facts.append("sugar \(whole(sugar)) g") }
                if !facts.isEmpty { parts.append(facts.joined(separator: ", ")) }
                if let details = nutrition.details, !details.isEmpty { parts.append("note: \(details.prefix(80))") }
            }
            let window = data.readings(from: entry.date - 30 * 60, to: entry.date + 5 * 3600)
            if let response = LogGlucoseResponse.compute(type: entry.treatmentType, date: entry.date, value: entry.value, readings: window, now: now) {
                parts.append("glucose: \(response.text)")
                if entry.treatmentType == .Carbs, let baseline = window.min(by: { abs($0.date.timeIntervalSince(entry.date)) < abs($1.date.timeIntervalSince(entry.date)) }),
                   let peak = window.filter({ $0.date > entry.date && $0.date <= entry.date + 3 * 3600 }).map(\.value).max() {
                    rated.append((name, peak - baseline.value))
                }
            }
            mealLines.append(parts.joined(separator: "; "))
        }
        if !mealLines.isEmpty { lines.append("Meals and workouts in the last 14 days, newest first:\n" + mealLines.joined(separator: "\n")) }
        if rated.count >= 4 {
            let sorted = rated.sorted { $0.rise < $1.rise }
            lines.append("Gentlest meals (smallest rise): " + sorted.prefix(5).map { "\($0.name) +\(LogGlucoseResponse.formatDelta(max($0.rise, 0)))" }.joined(separator: ", ") + ".")
            lines.append("Biggest risers: " + sorted.suffix(5).reversed().map { "\($0.name) +\(LogGlucoseResponse.formatDelta(max($0.rise, 0)))" }.joined(separator: ", ") + ".")
        }

        // Nutrition averages
        let nutrients: [(CalmNutrient, String)] = [(.calories, "kcal"), (.carbs, "g"), (.protein, "g"), (.fat, "g"), (.saturatedFat, "g"), (.fiber, "g"), (.sugar, "g"), (.cholesterol, "mg"), (.sodium, "mg")]
        let weekDays = data.days.values.filter { $0.date >= now - 7 * day }
        let averages = nutrients.compactMap { nutrient, unit -> String? in
            let values = weekDays.compactMap { nutrient.value($0) }
            guard !values.isEmpty else { return nil }
            let mean = values.reduce(0, +) / Double(values.count)
            let reference = nutrient.dailyValue.map { " (daily value \(whole($0)))" } ?? ""
            return "\(nutrient.title.lowercased()) \(whole(mean)) \(unit)\(reference)"
        }
        if let foodImpact { lines.append(foodImpact) }
        if !averages.isEmpty { lines.append("Average per day over the last 7 days with logged meals: " + averages.joined(separator: ", ") + ". Only meals with estimates count toward nutrients other than carbs.") }

        // Goals and measurements
        if !goals.isEmpty {
            lines.append("Their goals:\n" + goals.map { item in
                let kind = item.goal.kind
                var text = "\(kind.title) \(item.goal.targetText): now \(item.current.map { kind.format($0) } ?? "unknown")"
                if let start = item.goal.startValue { text += ", started at \(kind.format(start)) on \(item.goal.createdAt.formatted(date: .abbreviated, time: .omitted))" }
                if let deadline = item.goal.deadline { text += ", by \(deadline.formatted(date: .abbreviated, time: .omitted))" }
                if item.history.count >= 2 { text += "; trend: " + item.history.suffix(8).map { kind.format($0.value, withUnit: false) }.joined(separator: " → ") }
                return text + (item.isMet ? " (reached)" : "")
            }.joined(separator: "\n"))
        } else {
            lines.append("They haven't set any goals yet.")
        }
        for kind in [CalmGoalKind.weight, .labA1c] {
            let values = CalmGoalStore.measurements(kind).suffix(6)
            if !values.isEmpty {
                lines.append("\(kind.title) entries: " + values.map { "\($0.date.formatted(date: .abbreviated, time: .omitted)) \(kind.format($0.value))" }.joined(separator: ", ") + ".")
            }
        }
        return lines.joined(separator: "\n\n")
    }

    private static func hourText(_ hour: Int) -> String {
        var components = DateComponents()
        components.hour = hour
        let date = Calendar.current.date(from: components) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

// MARK: - Conversations

struct CalmCoachMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    let role: Role
    /// Exactly what was sent or received, so the transcript replays unchanged (and stays cached).
    let text: String
    var date = Date()
    /// A photo sent with the question, stored beside the conversations.
    var imageFile: String? = nil
    /// Set once a suggested entry from this reply has been logged.
    var logged: Bool? = nil
    /// Asked out loud in voice mode, so the answer should be short and speakable.
    var spoken: Bool? = nil

    /// The text sent to the model. Derived only from stored fields, so replays stay identical.
    var apiText: String {
        spoken == true ? text + "\n\n[Spoken aloud: answer in 1 or 2 short sentences, no lists or symbols.]" : text
    }

    var image: UIImage? { imageFile.flatMap(CalmCoachStore.image(named:)) }
    /// The JPEG as sent, read back for each turn so the transcript stays identical.
    var imageData: Data? { imageFile.flatMap(CalmCoachStore.imageData(named:)) }
}

struct CalmCoachConversation: Codable, Identifiable, Equatable {
    var id = UUID()
    var createdAt = Date()
    /// Frozen when the conversation starts so the cached prefix doesn't change.
    let context: String
    var messages: [CalmCoachMessage] = []
    var provider: String

    var title: String {
        messages.first(where: { $0.role == .user })?.text.prefix(60).description ?? "New conversation"
    }

    /// Past this, a fresh conversation is cheaper and gets a current summary.
    var isLong: Bool { messages.count >= 24 }
}

enum CalmCoachStore {
    /// Posted after something is logged from the chat, so the home screen refreshes.
    static let didLogNotification = Notification.Name("CalmCoachDidLog")

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Coach", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("conversations.json")
    }

    /// Newest first.
    static func all() -> [CalmCoachConversation] {
        ((try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([CalmCoachConversation].self, from: $0) } ?? [])
            .sorted { ($0.messages.last?.date ?? $0.createdAt) > ($1.messages.last?.date ?? $1.createdAt) }
    }

    static func save(_ conversation: CalmCoachConversation) {
        guard !conversation.messages.isEmpty else { return }
        var conversations = all().filter { $0.id != conversation.id }
        conversations.insert(conversation, at: 0)
        if let data = try? JSONEncoder().encode(Array(conversations.prefix(40))) { try? data.write(to: url, options: .atomic) }
    }

    private static var imageDirectory: URL { url.deletingLastPathComponent() }

    /// Saves a photo for a question and returns its file name.
    static func saveImage(_ jpeg: Data) -> String? {
        let name = UUID().uuidString + ".jpg"
        do {
            try jpeg.write(to: imageDirectory.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func imageData(named name: String) -> Data? {
        try? Data(contentsOf: imageDirectory.appendingPathComponent(name))
    }

    static func image(named name: String) -> UIImage? {
        imageData(named: name).flatMap(UIImage.init(data:))
    }

    static func delete(_ conversation: CalmCoachConversation) {
        for file in conversation.messages.compactMap(\.imageFile) {
            try? FileManager.default.removeItem(at: imageDirectory.appendingPathComponent(file))
        }
        let conversations = all().filter { $0.id != conversation.id }
        if let data = try? JSONEncoder().encode(conversations) { try? data.write(to: url, options: .atomic) }
    }
}

/// Tokens used this month, from what each reply reports.
enum CalmCoachUsage {
    struct Month: Codable { var input = 0, output = 0, cached = 0, replies = 0 }

    private static let key = "calmCoachUsage"

    private static var monthKey: String {
        let components = Calendar.current.dateComponents([.year, .month], from: Date())
        return "\(components.year ?? 0)-\(components.month ?? 0)"
    }

    static var thisMonth: Month {
        let all = (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([String: Month].self, from: $0) } ?? [:]
        return all[monthKey] ?? Month()
    }

    static func add(input: Int, output: Int, cached: Int) {
        var all = (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([String: Month].self, from: $0) } ?? [:]
        var month = all[monthKey] ?? Month()
        month.input += input
        month.output += output
        month.cached += cached
        month.replies += 1
        all[monthKey] = month
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: key) }
    }

    static var summaryText: String {
        let month = thisMonth
        let total = month.input + month.output
        guard month.replies > 0 else { return "No questions asked this month yet." }
        let cachedShare = month.input > 0 ? Int((Double(month.cached) / Double(month.input) * 100).rounded()) : 0
        return "This month: \(month.replies) answers, \(total.formatted()) tokens (\(month.output.formatted()) written). \(cachedShare)% of the input came from the cache, which is billed at a fraction of the normal rate."
    }
}

// MARK: - Provider calls

enum CalmCoachError: LocalizedError {
    case noKey, badKey, busy, refused, network(String), unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add an API key to ask questions."
        case .badKey: return "Your \(MealAIProvider.selected.company) API key was not accepted."
        case .busy: return "\(MealAIProvider.selected.name) is busy right now. Try again in a moment."
        case .refused: return "\(MealAIProvider.selected.name) declined to answer that. Try asking another way."
        case .network(let message): return message
        case .unreadable: return "The answer came back in an unexpected form. Try again."
        }
    }
}

enum CalmCoachClient {
    static let claudeModel = "claude-sonnet-5-5"

    static func instructions(goalUnits: String) -> String {
        """
        You are Kelex, the steward robot inside the Kelex app, for someone who wears a continuous \
        glucose monitor and logs meals, drinks and workouts. You keep their records and help with \
        food choices, habits and goals. A summary of their recent data follows these instructions.

        Speak as Kelex: calm, precise, loyal, a little formal. Never campy; no mentions of comics, \
        films or characters.

        Be brief. Answer first, in the first sentence. Default to 2 to 4 short sentences or up to 4 \
        terse bullets, under about 80 words. No preamble, no restating the question, no recap, no \
        closing offers or follow-up questions unless something is truly unclear. Skip headings. \
        Go longer only when they ask for detail, a plan or a list.

        Ground answers in their own data: name the specific meal, time or pattern, then one concrete \
        suggestion or swap. Use their glucose unit. If the data doesn't show something, say so in a \
        few words.

        They may attach a photo: a meal, a menu, a nutrition label, a drink, a grocery shelf, or a \
        lab report. Look at it carefully and answer with their data in mind, for example which menu \
        items are likely gentlest for them, or how a label's carbs and fiber compare with meals that \
        suited them. For lab reports, explain the numbers in plain words and how they relate to \
        their goals, without diagnosing.

        Don't give insulin or medication dosing advice, don't diagnose, and suggest their clinician \
        for anything medical, for symptoms, or for lows that worry them.

        When a specific, measurable goal would clearly help, you may end the reply with one line \
        exactly like `GOAL: kind target`, with kind and units from this list: \(goalUnits). \
        Example: `GOAL: fiber 28`. At most one per reply, and only if they don't already have that goal.

        You can log things for them. When they tell you they ate, drank or did a workout, or ask you \
        to log something (including what's in a photo they sent), end the reply with one line exactly \
        like `LOG: {"kind":"meal","name":"Chicken burrito bowl","carbs_g":55,"calories_kcal":650,"protein_g":35,"fat_g":22,"fiber_g":9,"sugar_g":6,"minutes_ago":20}`. \
        kind is meal, drink or workout; for a workout use "minutes" for how long it lasted and leave \
        out the nutrition. Estimate the numbers as you would for a food log, rounding carbs to 5 g, \
        and use minutes_ago for when it happened (0 if now). The app shows a button to confirm, so \
        say in a few words that you've prepared it, never that it is already logged. One LOG line per reply at most; if \
        they mention several items eaten together, log them as one meal.
        """
    }

    static var goalUnits: String {
        CalmGoalKind.allCases.map { kind in "\(kind.rawValue) (\(kind.title.lowercased())\(kind.unit.isEmpty ? "" : ", in \(kind.unit)"))" }.joined(separator: "; ")
    }

    static func reply(to conversation: CalmCoachConversation) async throws -> String {
        let provider = MealAIProvider(rawValue: conversation.provider) ?? MealAIProvider.selected
        guard let key = AIKeyStore.value(provider) else { throw CalmCoachError.noKey }
        switch provider {
        case .anthropic: return try await claude(conversation, key: key)
        case .openai: return try await openAI(conversation, key: key)
        }
    }

    private static func post(_ url: URL, body: [String: Any], headers: [String: String], service: String) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw CalmCoachError.network("Couldn't reach \(service). Check your connection and try again.")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let error = json?["error"] as? [String: Any]
            if error?["code"] as? String == "insufficient_quota" {
                throw CalmCoachError.network("Your OpenAI account is out of credit. Add billing at platform.openai.com.")
            }
            switch status {
            case 401, 403: throw CalmCoachError.badKey
            case 429, 500...599: throw CalmCoachError.busy
            default: throw CalmCoachError.network((error?["message"] as? String) ?? "\(service) returned an error (\(status)).")
            }
        }
        guard let json else { throw CalmCoachError.unreadable }
        return json
    }

    private static func claude(_ conversation: CalmCoachConversation, key: String) async throws -> String {
        var messages: [[String: Any]] = conversation.messages.map { message in
            var content: [[String: Any]] = []
            if let jpeg = message.imageData {
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
            }
            content.append(["type": "text", "text": message.apiText])
            return ["role": message.role.rawValue, "content": content]
        }
        // cache everything up to and including the newest question; the next turn reads it back
        if var last = messages.last, var content = last["content"] as? [[String: Any]], !content.isEmpty {
            content[content.count - 1]["cache_control"] = ["type": "ephemeral"]
            last["content"] = content
            messages[messages.count - 1] = last
        }
        let body: [String: Any] = [
            "model": claudeModel,
            "max_tokens": 1500,
            // no thinking: quicker, cheaper, and keeps the replayed transcript plain text
            "thinking": ["type": "between_tools"],
            "output_config": ["effort": "medium"],
            "system": [
                ["type": "text", "text": instructions(goalUnits: goalUnits)],
                ["type": "text", "text": conversation.context, "cache_control": ["type": "ephemeral"]],
            ],
            "messages": messages,
        ]
        let json = try await post(
            URL(string: "https://api.anthropic.com/v1/messages")!,
            body: body,
            headers: ["x-api-key": key, "anthropic-version": "2026-10-21"],
            service: "Claude"
        )
        if json["stop_reason"] as? String == "refusal" { throw CalmCoachError.refused }
        if let usage = json["usage"] as? [String: Any] {
            let read = usage["cache_read_input_tokens"] as? Int ?? 0
            let written = usage["cache_creation_input_tokens"] as? Int ?? 0
            let fresh = usage["input_tokens"] as? Int ?? 0
            CalmCoachUsage.add(input: fresh + read + written, output: usage["output_tokens"] as? Int ?? 0, cached: read)
        }
        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.isEmpty else { throw CalmCoachError.unreadable }
        return text
    }

    private static func openAI(_ conversation: CalmCoachConversation, key: String) async throws -> String {
        // OpenAI caches a repeated prompt prefix on its own
        var messages: [[String: Any]] = [["role": "system", "content": instructions(goalUnits: goalUnits) + "\n\n" + conversation.context]]
        messages += conversation.messages.map { message -> [String: Any] in
            guard let jpeg = message.imageData else { return ["role": message.role.rawValue, "content": message.apiText] }
            return ["role": message.role.rawValue, "content": [
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": "high"]],
                ["type": "text", "text": message.apiText],
            ]]
        }
        let body: [String: Any] = [
            "model": MealPhotoAnalyzer.openAIModel,
            "max_completion_tokens": 8000,
            "messages": messages,
        ]
        let json = try await post(
            URL(string: "https://api.openai.com/v1/chat/completions")!,
            body: body,
            headers: ["Authorization": "Bearer \(key)"],
            service: "OpenAI"
        )
        if let usage = json["usage"] as? [String: Any] {
            let cached = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
            CalmCoachUsage.add(input: usage["prompt_tokens"] as? Int ?? 0, output: usage["completion_tokens"] as? Int ?? 0, cached: cached)
        }
        let message = ((json["choices"] as? [[String: Any]])?.first?["message"]) as? [String: Any]
        if message?["refusal"] as? String != nil { throw CalmCoachError.refused }
        guard let text = message?["content"] as? String, !text.isEmpty else { throw CalmCoachError.unreadable }
        return text
    }
}

/// A goal the coach suggested with a trailing `GOAL: kind target` line.
struct CalmCoachGoalSuggestion: Equatable {
    let kind: CalmGoalKind
    /// Display units.
    let target: Double

    init?(_ line: String) {
        let parts = line.dropFirst(5).split(separator: " ").map(String.init)
        guard parts.count >= 2, let kind = CalmGoalKind(rawValue: parts[0]),
              let target = parts[1].replacingOccurrences(of: ",", with: ".").toDouble() else { return nil }
        self.kind = kind
        self.target = target
    }
}

/// Something to log, from a trailing `LOG: {json}` line.
struct CalmCoachLogSuggestion: Decodable, Equatable {
    let kind: String
    let name: String
    var carbs_g: Double?
    var calories_kcal: Double?
    var protein_g: Double?
    var fat_g: Double?
    var fiber_g: Double?
    var sugar_g: Double?
    /// Workouts: how long.
    var minutes: Double?
    /// How long before the message it happened.
    var minutes_ago: Double?

    var logKind: LogEntryKind {
        switch kind.lowercased() {
        case "drink": return .drink
        case "workout", "exercise": return .workout
        default: return .meal
        }
    }

    init?(_ line: String) {
        guard let start = line.firstIndex(of: "{"), let end = line.lastIndex(of: "}"),
              let decoded = try? JSONDecoder().decode(CalmCoachLogSuggestion.self, from: Data(line[start...end].utf8)),
              !decoded.name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self = decoded
    }

    var summary: String {
        var parts: [String] = []
        if logKind == .workout {
            parts.append("\(Int((minutes ?? 30).rounded())) min")
        } else {
            if let carbs_g { parts.append("\(Int(carbs_g.rounded())) g carbs") }
            if let sugar_g { parts.append("\(Int(sugar_g.rounded())) g sugar") }
            if let calories_kcal { parts.append("\(Int(calories_kcal.rounded())) kcal") }
            if let protein_g { parts.append("\(Int(protein_g.rounded())) g protein") }
        }
        let ago = minutes_ago ?? 0
        parts.append(ago < 5 ? "now" : "\(TimeInterval(ago * 60).calmDurationText) ago")
        return parts.joined(separator: " · ")
    }
}

/// A reply split into what to show and the actions at its end.
struct CalmCoachReply {
    let body: String
    let goal: CalmCoachGoalSuggestion?
    let log: CalmCoachLogSuggestion?

    init(_ text: String) {
        var lines = text.components(separatedBy: "\n")
        var goal: CalmCoachGoalSuggestion?
        var log: CalmCoachLogSuggestion?
        while let last = lines.last {
            let cleaned = last.replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
            if cleaned.isEmpty {
                lines.removeLast()
            } else if cleaned.uppercased().hasPrefix("GOAL:") {
                goal = goal ?? CalmCoachGoalSuggestion(cleaned)
                lines.removeLast()
            } else if cleaned.uppercased().hasPrefix("LOG:") {
                log = log ?? CalmCoachLogSuggestion(cleaned)
                lines.removeLast()
            } else {
                break
            }
        }
        self.body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.goal = goal
        self.log = log
    }
}

// MARK: - Chat screen

struct CalmCoachRequest: Identifiable {
    let id = UUID()
    var question: String?
}

struct CalmCoachView: View {
    let coreDataManager: CoreDataManager
    var initialQuestion: String?

    @Environment(\.dismiss) private var dismiss
    @State private var conversation: CalmCoachConversation?
    @State private var input = ""
    @State private var attachment: UIImage?
    @State private var showsLibrary = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var viewedImage: CalmViewedImage?
    @State private var isSending = false
    @State private var errorText: String?
    @State private var showsHistory = false
    @State private var showsKeySheet = false
    @State private var showsVoiceSettings = false
    @State private var isLoadingPhoto = false
    @State private var savedGoals: Set<String> = []
    @State private var goalData: CalmGoalData?
    @State private var goals: [CalmGoalProgress] = []
    @StateObject private var dictation = MealDictation()
    @StateObject private var voice = KelexVoice()
    @State private var isVoiceMode = false
    @FocusState private var inputFocused: Bool

    private static let photoStarters = [
        "Snap a menu: what should I order?",
        "Snap a nutrition label: is this a good choice for me?",
    ]

    private static let starters = [
        "What should I eat for lunch?",
        "Which of my meals spike me the most?",
        "Why do I go high when I do?",
        "Suggest a goal for this week",
        "Log my lunch: chicken salad and an iced latte",
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if conversation?.messages.isEmpty ?? true {
                            intro
                        }
                        ForEach(conversation?.messages ?? []) { message in
                            bubble(message).id(message.id)
                        }
                        if isSending {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Kelex is analyzing your data…").foregroundStyle(.secondary).font(.subheadline)
                            }
                            .id("sending")
                        }
                        if let errorText {
                            Text(errorText).font(.subheadline).foregroundStyle(Color(.systemOrange))
                            if !(conversation?.messages.isEmpty ?? true), conversation?.messages.last?.role == .user {
                                Button("Try again") { Task { await requestReply() } }.font(.subheadline.weight(.semibold))
                            }
                        }
                        if conversation?.isLong == true {
                            Button { startNew() } label: {
                                Label("Start a fresh conversation to keep answers quick and cheap", systemImage: "arrow.counterclockwise")
                                    .font(.footnote)
                            }
                        }
                    }
                    .padding(16)
                }
                .onChange(of: conversation?.messages.count) { _ in
                    withAnimation { scroller.scrollTo(conversation?.messages.last?.id, anchor: .bottom) }
                }
                .onChange(of: isSending) { sending in
                    if sending { withAnimation { scroller.scrollTo("sending", anchor: .bottom) } }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .safeAreaInset(edge: .bottom) {
                if isVoiceMode {
                    KelexVoicePanel(voice: voice, end: endVoice)
                } else {
                    inputBar
                }
            }
            .navigationTitle("Ask Kelex")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        if isVoiceMode { endVoice() }
                        showsVoiceSettings = true
                    } label: { Image(systemName: "speaker.wave.2") }
                        .accessibilityLabel("Kelex's voice")
                    Button { showsHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("Past conversations")
                    Button { startNew() } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New conversation")
                }
            }
            .sheet(isPresented: $showsHistory) {
                CalmCoachHistoryView { picked in
                    conversation = picked
                    errorText = nil
                }
            }
            .sheet(isPresented: $showsVoiceSettings) {
                KelexVoiceSettingsView()
            }
            .sheet(isPresented: $showsKeySheet) {
                MealAISettingsSheet(onSaved: { Task { await requestReply() } })
            }
            .photosPicker(isPresented: $showsLibrary, selection: $libraryItem, matching: .images, preferredItemEncoding: .current)
            .onChange(of: libraryItem) { item in
                guard let item else { return }
                isLoadingPhoto = true
                Task {
                    if let loaded = await MealPhotoLoader.load(item) {
                        await MainActor.run { attachment = loaded.image }
                    } else {
                        await MainActor.run { errorText = MealPhotoLoader.failureMessage }
                    }
                    await MainActor.run {
                        isLoadingPhoto = false
                        libraryItem = nil
                    }
                }
            }
            .fullScreenCover(item: $viewedImage) { item in
                MealPhotoViewer(image: item.image)
            }
        }
        .onAppear(perform: start)
        .onDisappear {
            dictation.stop()
            voice.end()
            if let conversation { CalmCoachStore.save(conversation) }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                KelexPortrait(size: 92)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Kelex, at your service.").font(.headline)
                    Text("I keep your records: readings, meals, drinks, workouts and goals.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)
            Text("Ask about your food, patterns and goals. Answers come from \(MealAIProvider.selected.name) using a summary of your last two weeks.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(Self.starters, id: \.self) { starter in
                Button { send(starter) } label: {
                    HStack {
                        Text(starter).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.circle.fill").foregroundStyle(CalmHomePalette.line)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(.plain)
            }
            ForEach(Self.photoStarters, id: \.self) { starter in
                Button {
                    // the question goes in the box; the camera (or library) opens for the photo
                    input = starter.components(separatedBy: ": ").last ?? ""
                    if MealCameraPresenter.isAvailable { MealCameraPresenter.present { attachment = $0 } } else { showsLibrary = true }
                } label: {
                    HStack {
                        Image(systemName: "camera").foregroundStyle(CalmHomePalette.line)
                        Text(starter).foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(.plain)
            }
            Text("Not medical advice. Ask your clinician about medication and symptoms.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func bubble(_ message: CalmCoachMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if let image = message.image {
                        Button { viewedImage = CalmViewedImage(image: image) } label: {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 180, height: 180)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show photo")
                    }
                    Text(message.text)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CalmHomePalette.hero))
                }
            }
        } else {
            let parts = CalmCoachReply(message.text)
            HStack(alignment: .top, spacing: 10) {
                KelexAvatar(size: 28)
                VStack(alignment: .leading, spacing: 10) {
                    Text(markdown(parts.body))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let item = parts.log {
                        logButton(item, message: message)
                    }
                    if let suggestion = parts.goal {
                        goalButton(suggestion, messageID: message.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func logButton(_ item: CalmCoachLogSuggestion, message: CalmCoachMessage) -> some View {
        let logged = message.logged == true
        return Button {
            log(item, from: message)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: logged ? "checkmark.circle.fill" : item.logKind.systemImage)
                VStack(alignment: .leading, spacing: 1) {
                    Text(logged ? "Logged: \(item.name)" : "Log \(item.logKind.title.lowercased()): \(item.name)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(item.summary).font(.footnote)
                }
                Spacer()
                if !logged { Text("Log it").font(.subheadline.weight(.semibold)) }
            }
            .foregroundStyle(logged ? CalmHomePalette.line : Color.white)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(logged ? CalmHomePalette.sageTile : CalmHomePalette.hero))
        }
        .buttonStyle(.plain)
        .disabled(logged)
    }

    /// Saves the suggested entry like the log form would, with the photo from the question before
    /// it, if any.
    private func log(_ item: CalmCoachLogSuggestion, from message: CalmCoachMessage) {
        guard let index = conversation?.messages.firstIndex(where: { $0.id == message.id }) else { return }
        let kind = item.logKind
        var draft = CalmLogDraft(
            kind: kind,
            name: item.name,
            date: min(Date(), message.date.addingTimeInterval(-(item.minutes_ago ?? 0) * 60)),
            amount: kind == .workout ? (item.minutes ?? 30) : (item.carbs_g ?? 0)
        )
        draft.calories = item.calories_kcal
        draft.protein = item.protein_g
        draft.fat = item.fat_g
        draft.fiber = item.fiber_g
        draft.sugar = item.sugar_g
        draft.details = "Logged with Kelex"
        let photo = index > 0 ? conversation?.messages[index - 1].imageData : nil
        guard CalmLogWriter.save(draft, photo: kind.isFood ? photo : nil, coreDataManager: coreDataManager) != nil else {
            errorText = "Couldn't save that entry. Try again."
            return
        }
        conversation?.messages[index].logged = true
        if let conversation { CalmCoachStore.save(conversation) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func goalButton(_ suggestion: CalmCoachGoalSuggestion, messageID: UUID) -> some View {
        let kind = suggestion.kind
        let target = kind.fromDisplay(suggestion.target)
        let preview = CalmGoal(kind: kind, target: target, startValue: goalData?.currentValue(kind))
        let saved = savedGoals.contains(messageID.uuidString) || goals.contains { $0.goal.kind == kind && abs($0.goal.target - target) < 0.001 }
        return Button {
            CalmGoalStore.save(preview)
            savedGoals.insert(messageID.uuidString)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: saved ? "checkmark.circle.fill" : kind.symbol)
                VStack(alignment: .leading, spacing: 1) {
                    Text(saved ? "Goal saved" : "Track this goal").font(.subheadline.weight(.semibold))
                    Text("\(kind.title) \(preview.targetText)").font(.footnote)
                }
                Spacer()
                if !saved { Text("Save").font(.subheadline.weight(.semibold)) }
            }
            .foregroundStyle(saved ? CalmHomePalette.line : Color.white)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(saved ? CalmHomePalette.sageTile : CalmHomePalette.line))
        }
        .buttonStyle(.plain)
        .disabled(saved)
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    private var inputBar: some View {
        VStack(spacing: 6) {
            if dictation.isListening {
                Text("Listening… tap stop when you're done.").font(.footnote).foregroundStyle(.secondary)
            } else if let error = dictation.errorText {
                Text(error).font(.footnote).foregroundStyle(Color(.systemOrange))
            }
            if isLoadingPhoto {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading photo…").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }
            if let attachment {
                HStack(spacing: 10) {
                    Image(uiImage: attachment)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text("Photo attached").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button { self.attachment = nil } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Remove photo")
                }
                .padding(.horizontal, 4)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    if MealCameraPresenter.isAvailable {
                        Button { MealCameraPresenter.present { attachment = $0 } } label: { Label("Take photo", systemImage: "camera") }
                    }
                    Button { showsLibrary = true } label: { Label("Choose photo", systemImage: "photo.on.rectangle") }
                } label: {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 20))
                        .foregroundStyle(CalmHomePalette.line)
                        .frame(width: 36, height: 40)
                }
                .accessibilityLabel("Add a photo")
                TextField(attachment == nil ? "Ask Kelex about food, patterns or goals" : "Ask about this photo", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemBackground)))
                Button { dictation.toggle(text: $input) } label: {
                    Image(systemName: dictation.isListening ? "stop.circle.fill" : "mic.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(dictation.isListening ? Color(.systemRed) : CalmHomePalette.line)
                        .frame(width: 36, height: 40)
                }
                .accessibilityLabel(dictation.isListening ? "Stop listening" : "Ask by voice")
                if input.isEmpty && attachment == nil && !dictation.isListening {
                    Button(action: startVoice) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(CalmHomePalette.line)
                    }
                    .accessibilityLabel("Talk with Kelex")
                }
                if !(input.isEmpty && attachment == nil && !dictation.isListening) {
                Button { send(input) } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSend ? CalmHomePalette.line : Color(.tertiaryLabel))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canSend: Bool { (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachment != nil) && !isSending }

    private func start() {
        guard conversation == nil else { return }
        let data = CalmGoalData.load(coreDataManager: coreDataManager)
        goalData = data
        goals = CalmGoalStore.goals.map { data.progress(for: $0) }
        // pick up a recent conversation unless a new question was asked
        if initialQuestion == nil, let recent = CalmCoachStore.all().first,
           let last = recent.messages.last?.date, Date().timeIntervalSince(last) < 6 * 3600, !recent.isLong {
            conversation = recent
            return
        }
        startNew()
        if let initialQuestion { send(initialQuestion) }
    }

    private func startVoice() {
        dictation.stop()
        inputFocused = false
        if conversation == nil { startNew() }
        voice.onUtterance = { text in send(text) }
        withAnimation(.easeOut(duration: 0.2)) { isVoiceMode = true }
        voice.start()
    }

    private func endVoice() {
        voice.end()
        withAnimation(.easeOut(duration: 0.2)) { isVoiceMode = false }
    }

    private func startNew() {
        if let conversation { CalmCoachStore.save(conversation) }
        let data = goalData ?? CalmGoalData.load(coreDataManager: coreDataManager)
        goalData = data
        goals = CalmGoalStore.goals.map { data.progress(for: $0) }
        conversation = CalmCoachConversation(
            context: CalmCoachContext.build(
                coreDataManager: coreDataManager,
                data: data,
                goals: goals,
                foodImpact: CalmFoodImpactReport.build(library: CalmMealLibrary.load(coreDataManager: coreDataManager, readings: data.readings), workouts: data.workouts).coachSummary
            ),
            provider: MealAIProvider.selected.rawValue
        )
        errorText = nil
    }

    private func send(_ text: String) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || attachment != nil, !isSending else { return }
        dictation.stop()
        if conversation == nil { startNew() }
        var imageFile: String?
        if let attachment, let jpeg = MealPhotoAnalyzer.preparedJPEG(from: attachment, maxDimension: 1024) {
            imageFile = CalmCoachStore.saveImage(jpeg)
            if trimmed.isEmpty { trimmed = "What can you tell me about this, for me?" }
        }
        conversation?.messages.append(CalmCoachMessage(role: .user, text: trimmed, imageFile: imageFile, spoken: isVoiceMode ? true : nil))
        attachment = nil
        input = ""
        inputFocused = false
        Task { await requestReply() }
    }

    @MainActor
    private func requestReply() async {
        guard let current = conversation, current.messages.last?.role == .user else { return }
        errorText = nil
        isSending = true
        do {
            let reply = try await CalmCoachClient.reply(to: current)
            conversation?.messages.append(CalmCoachMessage(role: .assistant, text: reply))
            if let conversation { CalmCoachStore.save(conversation) }
            if isVoiceMode { voice.speak(reply) }
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if isVoiceMode, let errorText { voice.failed(errorText) }
            if case CalmCoachError.noKey = error { showsKeySheet = true }
            if case CalmCoachError.badKey = error { showsKeySheet = true }
        }
        isSending = false
    }
}

struct CalmCoachHistoryView: View {
    let pick: (CalmCoachConversation) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var conversations = CalmCoachStore.all()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(conversations) { conversation in
                        Button {
                            pick(conversation)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(conversation.title).foregroundStyle(.primary).lineLimit(2)
                                Text("\((conversation.messages.last?.date ?? conversation.createdAt).formatted(date: .abbreviated, time: .shortened)) · \(conversation.messages.count) messages")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { conversations[$0] }.forEach(CalmCoachStore.delete)
                        conversations = CalmCoachStore.all()
                    }
                } footer: {
                    Text(CalmCoachUsage.summaryText)
                }
            }
            .overlay {
                if conversations.isEmpty {
                    Text("No conversations yet").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Kelex's face in a crystal-rimmed disc.
struct KelexAvatar: View {
    var size: CGFloat = 32

    var body: some View {
        Image("KelexFace")
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(
                LinearGradient(colors: [Color(red: 0.75, green: 0.92, blue: 1.0), CalmHomePalette.heroLines], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: max(1, size * 0.04)
            ))
            .shadow(color: Color(red: 0.35, green: 0.75, blue: 1.0).opacity(0.35), radius: size * 0.12)
            .accessibilityHidden(true)
    }
}

/// The full Kelex portrait in its crystal hexagon.
struct KelexPortrait: View {
    var size: CGFloat = 96

    var body: some View {
        Image("KelexHex")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .shadow(color: Color(red: 0.35, green: 0.75, blue: 1.0).opacity(0.4), radius: size * 0.08)
            .accessibilityHidden(true)
    }
}

struct CalmViewedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

// MARK: - Voice conversation

/// Back-and-forth by voice: listens until a pause, hands the words over, speaks the answer, then
/// listens again. Speech is recognized on the phone when it can be.
///
/// It keeps going with the screen locked: the microphone stays running for the whole conversation
/// (iOS won't restart it from the background), and the app's audio background mode keeps it alive.
@MainActor final class KelexVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    enum Phase: Equatable { case idle, listening, thinking, speaking }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var errorText: String?
    /// Why the last answer used the iPhone voice instead of the chosen natural one.
    @Published private(set) var fallbackNote: String?
    /// 0...1, how loud the microphone is, for the orb.
    @Published private(set) var level: Double = 0

    /// Called with what was said once they pause.
    var onUtterance: ((String) -> Void)?

    /// True while a voice conversation is open, so the app stays in portrait.
    static let activeDidChangeNotification = Notification.Name("KelexVoice.activeDidChange")
    nonisolated(unsafe) private(set) static var isConversationActive = false {
        didSet { NotificationCenter.default.post(name: activeDidChangeNotification, object: nil) }
    }

    private let recognizer = SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var speechTask: Task<Void, Never>?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var lastChange = Date()
    private var isActive = false
    /// The recognition request microphone buffers go to; nil while Kelex thinks or talks.
    private let sink = KelexAudioSink()

    /// How long a pause ends what they're saying.
    private static let pause: TimeInterval = 1.4

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func start() {
        errorText = nil
        isActive = true
        Self.isConversationActive = true
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.errorText = "Allow Speech Recognition for Kelex in Settings to talk with Kelex."
                    self.phase = .idle
                    return
                }
                let handle: (Bool) -> Void = { granted in
                    Task { @MainActor in
                        guard granted else {
                            self.errorText = "Allow the microphone for Kelex in Settings to talk with Kelex."
                            self.phase = .idle
                            return
                        }
                        guard self.isActive else { return }
                        self.configureSession()
                        guard self.startMicrophone() else { return }
                        self.listen()
                    }
                }
                if #available(iOS 17.0, *) {
                    AVAudioApplication.requestRecordPermission(completionHandler: handle)
                } else {
                    AVAudioSession.sharedInstance().requestRecordPermission(handle)
                }
            }
        }
    }

    func end() {
        guard isActive || phase != .idle else { return }
        isActive = false
        Self.isConversationActive = false
        stopRecognition()
        stopSpeaking()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        phase = .idle
        transcript = ""
        // hand the audio session back to the way the app plays alerts
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
    }

    /// Tap while Kelex talks to cut in; tap while listening to send now.
    func tap() {
        switch phase {
        case .speaking:
            stopSpeaking()
            listen()
        case .listening:
            finishUtterance()
        default:
            break
        }
    }

    /// The answer arrived: read it out, then listen again.
    func speak(_ text: String) {
        guard isActive else { return }
        let spoken = Self.speakable(text)
        guard !spoken.isEmpty else { listen(); return }
        phase = .speaking
        speechTask = Task { @MainActor [weak self] in
            // the chosen natural voice when it can be reached; this iPhone's voice otherwise, saying why
            if let name = KelexVoiceChoice.naturalVoice {
                var reason = "No OpenAI key saved"
                if let key = AIKeyStore.value(.openai) {
                    do {
                        let audio = try await KelexNaturalVoice.audio(for: spoken, key: key, voice: name)
                        guard let self, !Task.isCancelled, self.phase == .speaking else { return }
                        let player = try AVAudioPlayer(data: audio)
                        player.delegate = self
                        self.player = player
                        if player.play() {
                            self.fallbackNote = nil
                            KelexVoiceChoice.lastFallback = nil
                            return
                        }
                        reason = "The natural voice couldn't play"
                    } catch {
                        reason = KelexNaturalVoice.message(for: error)
                    }
                }
                KelexVoiceChoice.lastFallback = reason
                self?.fallbackNote = "Using iPhone voice: \(reason)"
            }
            guard let self, !Task.isCancelled, self.phase == .speaking else { return }
            let utterance = AVSpeechUtterance(string: spoken)
            utterance.voice = KelexVoiceChoice.appleVoice
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
            self.synthesizer.speak(utterance)
        }
    }

    func failed(_ message: String) {
        errorText = message
        if isActive { listen() }
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    /// Starts the microphone once for the whole conversation.
    private func startMicrophone() -> Bool {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let sink = self.sink
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            guard let request = sink.request else { return }
            request.append(buffer)
            guard let data = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            var sum: Float = 0
            for index in stride(from: 0, to: count, by: 8) { sum += data[index] * data[index] }
            let rms = sqrt(sum / Float(max(count / 8, 1)))
            let level = min(1, Double(rms) * 12)
            Task { @MainActor in self?.level = level }
        }
        engine.prepare()
        do {
            try engine.start()
            return true
        } catch {
            errorText = "Couldn't start the microphone."
            phase = .idle
            return false
        }
    }

    private func listen() {
        guard isActive else { return }
        guard let recognizer, recognizer.isAvailable else {
            errorText = "Speech recognition isn't available right now."
            phase = .idle
            return
        }
        stopRecognition()
        if !engine.isRunning {
            configureSession()
            try? engine.start()
        }
        transcript = ""
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        sink.request = request

        phase = .listening
        lastChange = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.phase == .listening else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if text != self.transcript {
                        self.transcript = text
                        self.lastChange = Date()
                    }
                    if result.isFinal { self.finishUtterance() }
                }
                if error != nil, !self.transcript.isEmpty { self.finishUtterance() }
            }
        }
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .listening, !self.transcript.isEmpty,
                      Date().timeIntervalSince(self.lastChange) >= Self.pause else { return }
                self.finishUtterance()
            }
        }
    }

    private func finishUtterance() {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .listening, !text.isEmpty else { return }
        stopRecognition()
        phase = .thinking
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onUtterance?(text)
    }

    /// Stops recognizing; the microphone itself keeps running.
    private func stopRecognition() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        sink.request?.endAudio()
        sink.request = nil
        task?.cancel()
        task = nil
        level = 0
    }

    private func stopSpeaking() {
        speechTask?.cancel()
        speechTask = nil
        player?.stop()
        player = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.phase == .speaking { self.listen() }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.phase == .speaking, self.player === player {
                self.player = nil
                self.listen()
            }
        }
    }

    /// The reply without its action lines and markdown, ready to read aloud.
    static func speakable(_ text: String) -> String {
        var body = CalmCoachReply(text).body
        for mark in ["**", "__", "`", "#"] { body = body.replacingOccurrences(of: mark, with: "") }
        body = body.replacingOccurrences(of: "\n- ", with: "\n").replacingOccurrences(of: "\n* ", with: "\n")
        body = body.replacingOccurrences(of: "mg/dL", with: "milligrams per deciliter")
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Where the always-on microphone sends its audio. Read on the audio thread, set on the main one.
final class KelexAudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SFSpeechAudioBufferRecognitionRequest?

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

/// A human-sounding voice for Kelex from OpenAI's text-to-speech, used when an OpenAI key is set.
enum KelexNaturalVoice {
    static let model = "gpt-4o-mini-tts"
    static let style = """
        Calm, warm and steady, like a thoughtful friend who knows the data. Natural conversational \
        pace with small pauses, clear and unhurried. Not robotic, not salesy, not overly cheerful.
        """

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func message(for error: Error) -> String {
        if let failure = error as? Failure { return failure.message }
        if (error as? URLError) != nil { return "No internet connection" }
        return "The natural voice couldn't play"
    }

    static func audio(for text: String, key: String, voice: String) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "voice": voice,
            "input": String(text.prefix(4000)),
            "instructions": style,
            "response_format": "mp3",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200 where !data.isEmpty: return data
        case 401, 403: throw Failure(message: "OpenAI didn't accept the saved key")
        case 429: throw Failure(message: "OpenAI account is out of credit or busy")
        default: throw Failure(message: "OpenAI voice unavailable (\(status))")
        }
    }
}

/// The bottom panel while talking with Kelex: the crystal pulses with your voice.
struct KelexVoicePanel: View {
    @ObservedObject var voice: KelexVoice
    let end: () -> Void

    private var status: String {
        switch voice.phase {
        case .idle: return "Starting…"
        case .listening: return voice.transcript.isEmpty ? "Listening…" : voice.transcript
        case .thinking: return "Kelex is analyzing…"
        case .speaking: return "Kelex is speaking. Tap to interrupt."
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Button(action: voice.tap) {
                ZStack {
                    Circle()
                        .fill(CalmHomePalette.heroLines.opacity(0.25))
                        .frame(width: 96, height: 96)
                        .scaleEffect(1 + (voice.phase == .listening ? voice.level * 0.45 : (voice.phase == .speaking ? 0.12 : 0)))
                        .animation(.easeOut(duration: 0.12), value: voice.level)
                    KelexAvatar(size: 84)
                        .opacity(voice.phase == .thinking ? 0.6 : 1)
                    if voice.phase == .thinking {
                        ProgressView().tint(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.phase == .speaking ? "Interrupt Kelex" : "Send now")

            Text(status)
                .font(.subheadline)
                .foregroundStyle(voice.phase == .listening && !voice.transcript.isEmpty ? .primary : .secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 24)
                .animation(.none, value: status)
            if let error = voice.errorText {
                Text(error).font(.footnote).foregroundStyle(Color(.systemOrange)).multilineTextAlignment(.center)
            } else if let note = voice.fallbackNote {
                Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
            }
            Button(role: .destructive, action: end) {
                Label("End conversation", systemImage: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(.systemRed))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(.bar)
    }
}

// MARK: - Choosing Kelex's voice

/// Which voice Kelex speaks with: one of OpenAI's natural voices, or a voice installed on this iPhone.
enum KelexVoiceChoice {
    private static let storeKey = "kelexVoiceChoice"
    private static let fallbackKey = "kelexVoiceLastFallback"

    struct NaturalVoice: Identifiable {
        let id: String
        let feel: String
        var name: String { id.prefix(1).uppercased() + id.dropFirst() }
        var choice: String { "openai:" + id }
    }

    static let naturalVoices: [NaturalVoice] = [
        .init(id: "marin", feel: "Warm and relaxed, the most lifelike"),
        .init(id: "cedar", feel: "Deeper, calm and lifelike"),
        .init(id: "ash", feel: "Clear, steady and friendly"),
        .init(id: "sage", feel: "Gentle and thoughtful"),
        .init(id: "ballad", feel: "Soft and expressive"),
        .init(id: "coral", feel: "Bright and upbeat"),
        .init(id: "verse", feel: "Lively and animated"),
        .init(id: "echo", feel: "Even and neutral"),
        .init(id: "onyx", feel: "Low and assured"),
        .init(id: "nova", feel: "Energetic"),
        .init(id: "shimmer", feel: "Light and airy"),
    ]

    /// "openai:<voice>" or "apple:<identifier>". Nothing chosen yet means the natural Ash voice.
    static var current: String {
        get { UserDefaults.standard.string(forKey: storeKey) ?? "openai:ash" }
        set { UserDefaults.standard.set(newValue, forKey: storeKey) }
    }

    static var naturalVoice: String? {
        current.hasPrefix("openai:") ? String(current.dropFirst("openai:".count)) : nil
    }

    /// The chosen iPhone voice, or the best one installed when a natural voice is chosen.
    static var appleVoice: AVSpeechSynthesisVoice? {
        if current.hasPrefix("apple:"), let voice = AVSpeechSynthesisVoice(identifier: String(current.dropFirst("apple:".count))) {
            return voice
        }
        return installedVoices.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    /// Why the last answer fell back to the iPhone voice; nil when the natural voice worked.
    static var lastFallback: String? {
        get { UserDefaults.standard.string(forKey: fallbackKey) }
        set { UserDefaults.standard.set(newValue, forKey: fallbackKey) }
    }

    /// English voices on this iPhone, best first, leaving out the novelty and robotic ones.
    static var installedVoices: [AVSpeechSynthesisVoice] {
        let region = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.identifier.contains("speech.synthesis") && !$0.identifier.contains("eloquence") }
            .sorted {
                if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
                if ($0.language == region) != ($1.language == region) { return $0.language == region }
                return $0.name < $1.name
            }
    }

    static func qualityName(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }
}

/// Plays a short sample of a voice so it can be heard before choosing it.
@MainActor final class KelexVoicePreview: ObservableObject {
    @Published private(set) var loading: String?
    @Published private(set) var errorText: String?
    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var task: Task<Void, Never>?

    static let sample = "Hi, I'm Kelex. You've stayed in range most of today, and lunch barely moved you. Nice work."

    func play(_ choice: String) {
        stop()
        errorText = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        if choice.hasPrefix("openai:") {
            guard let key = AIKeyStore.value(.openai) else {
                errorText = "Paste an OpenAI key above to hear the natural voices."
                return
            }
            loading = choice
            let voice = String(choice.dropFirst("openai:".count))
            task = Task { @MainActor [weak self] in
                do {
                    let audio = try await KelexNaturalVoice.audio(for: Self.sample, key: key, voice: voice)
                    guard let self, !Task.isCancelled else { return }
                    self.loading = nil
                    self.player = try AVAudioPlayer(data: audio)
                    self.player?.play()
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.loading = nil
                    self.errorText = KelexNaturalVoice.message(for: error)
                }
            }
        } else {
            let utterance = AVSpeechUtterance(string: Self.sample)
            utterance.voice = AVSpeechSynthesisVoice(identifier: String(choice.dropFirst("apple:".count)))
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        loading = nil
        player?.stop()
        player = nil
        synthesizer.stopSpeaking(at: .immediate)
    }
}

/// Tap a voice to hear it and make it Kelex's voice.
struct KelexVoiceSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var preview = KelexVoicePreview()
    @State private var selection = KelexVoiceChoice.current
    @State private var hasKey = AIKeyStore.isSet(.openai)
    @State private var keyMessage: String?
    private let installed = KelexVoiceChoice.installedVoices

    var body: some View {
        NavigationStack {
            List {
                if selection.hasPrefix("openai:"), let fallback = KelexVoiceChoice.lastFallback {
                    Section {
                        Label("Last answer used the iPhone voice: \(fallback).", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Color(.systemOrange))
                    }
                }

                Section {
                    if !hasKey {
                        PasteButton(payloadType: String.self) { strings in
                            Task { @MainActor in savePastedKey(strings.first ?? "") }
                        }
                        .labelStyle(.titleAndIcon)
                        Button { openURL(URL(string: "https://platform.openai.com/api-keys")!) } label: {
                            Label("Get an OpenAI key", systemImage: "arrow.up.right.square")
                        }
                    }
                    if let keyMessage {
                        Text(keyMessage).font(.footnote).foregroundStyle(hasKey ? Color.secondary : Color(.systemOrange))
                    }
                    ForEach(KelexVoiceChoice.naturalVoices) { voice in
                        row(choice: voice.choice, title: voice.name, detail: voice.feel)
                    }
                } header: {
                    Text("Natural voices")
                } footer: {
                    Text(hasKey
                         ? "Spoken by OpenAI and billed to your OpenAI account, about a cent for a few minutes of talking. Needs internet; without it Kelex uses the iPhone voice."
                         : "These need an OpenAI key. Copy one from OpenAI, then tap Paste.")
                }

                Section {
                    ForEach(installed, id: \.identifier) { voice in
                        row(choice: "apple:" + voice.identifier, title: voice.name, detail: "\(KelexVoiceChoice.qualityName(voice)) · \(voice.language)")
                    }
                } header: {
                    Text("On this iPhone")
                } footer: {
                    if !installed.contains(where: { $0.quality == .premium }) {
                        Text("Free and offline. iOS doesn't let apps download voices, but you can add a better one once: Settings › Accessibility › Spoken Content › Voices › English, then download one marked Premium. It appears here.")
                    } else {
                        Text("Free and works offline.")
                    }
                }
            }
            .navigationTitle("Kelex's voice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = preview.errorText {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color(.systemOrange))
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
        }
        .colorScheme(.dark)
        .onDisappear { preview.stop() }
    }

    private func row(choice: String, title: String, detail: String) -> some View {
        Button {
            selection = choice
            KelexVoiceChoice.current = choice
            if choice.hasPrefix("apple:") { KelexVoiceChoice.lastFallback = nil }
            preview.play(choice)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if preview.loading == choice {
                    ProgressView()
                } else if selection == choice {
                    Image(systemName: "checkmark").foregroundStyle(CalmHomePalette.line)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func savePastedKey(_ pasted: String) {
        guard AIKeyStore.looksValid(pasted, for: .openai) else {
            keyMessage = "That doesn't look like an OpenAI API key."
            return
        }
        AIKeyStore.save(pasted, for: .openai)
        hasKey = true
        keyMessage = "Saved \(AIKeyStore.masked(pasted)). Tap a voice to hear it."
    }
}
