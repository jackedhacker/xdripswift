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

import PhotosUI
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

        Speak as Kelex: calm, precise, loyal and a little formal, like a crystal-age machine that \
        keeps a fortress of records. One light robotic touch per reply at most, such as "Analysis \
        complete." or "Recommendation:", never campy, and never at the cost of clarity. Don't \
        mention comics, films or any characters.

        Ground every answer in their own data first: name the specific meals, times and patterns \
        that went well or badly, then add general guidance where it helps. Suggest concrete foods \
        and swaps they could try. Be warm and direct, and keep it short: a few bullets or two short \
        paragraphs, under about 180 words, unless they ask for more. Use plain language and their \
        glucose unit. If the data doesn't show something, say so rather than guessing.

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
            content.append(["type": "text", "text": message.text])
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
            "max_tokens": 4000,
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
            guard let jpeg = message.imageData else { return ["role": message.role.rawValue, "content": message.text] }
            return ["role": message.role.rawValue, "content": [
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": "high"]],
                ["type": "text", "text": message.text],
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

    /// The reply without the GOAL line, and the suggestion if there was one.
    static func split(_ text: String) -> (body: String, suggestion: CalmCoachGoalSuggestion?) {
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last else { return (text, nil) }
        let cleaned = last.replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
        guard cleaned.uppercased().hasPrefix("GOAL:") else { return (text, nil) }
        lines.removeLast()
        let parts = cleaned.dropFirst(5).split(separator: " ").map(String.init)
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard parts.count >= 2, let kind = CalmGoalKind(rawValue: parts[0]), let target = parts[1].replacingOccurrences(of: ",", with: ".").toDouble() else {
            return (body, nil)
        }
        return (body, CalmCoachGoalSuggestion(kind: kind, target: target))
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
    @State private var showsCamera = false
    @State private var showsLibrary = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var viewedImage: CalmViewedImage?
    @State private var isSending = false
    @State private var errorText: String?
    @State private var showsHistory = false
    @State private var showsKeySheet = false
    @State private var savedGoals: Set<String> = []
    @State private var goalData: CalmGoalData?
    @State private var goals: [CalmGoalProgress] = []
    @StateObject private var dictation = MealDictation()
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
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("Ask Kelex")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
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
            .sheet(isPresented: $showsKeySheet) {
                MealAISettingsSheet(onSaved: { Task { await requestReply() } })
            }
            .fullScreenCover(isPresented: $showsCamera) {
                MealCameraPicker { picked in attachment = picked }
                    .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showsLibrary, selection: $libraryItem, matching: .images)
            .onChange(of: libraryItem) { item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data) {
                        await MainActor.run { attachment = picked }
                    }
                    await MainActor.run { libraryItem = nil }
                }
            }
            .fullScreenCover(item: $viewedImage) { item in
                MealPhotoViewer(image: item.image)
            }
        }
        .onAppear(perform: start)
        .onDisappear {
            dictation.stop()
            if let conversation { CalmCoachStore.save(conversation) }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                KelexAvatar(size: 56)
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
                    if UIImagePickerController.isSourceTypeAvailable(.camera) { showsCamera = true } else { showsLibrary = true }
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
            let parts = CalmCoachGoalSuggestion.split(message.text)
            HStack(alignment: .top, spacing: 10) {
                KelexAvatar(size: 28)
                VStack(alignment: .leading, spacing: 10) {
                    Text(markdown(parts.body))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let suggestion = parts.suggestion {
                        goalButton(suggestion, messageID: message.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showsCamera = true } label: { Label("Take photo", systemImage: "camera") }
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
                Button { send(input) } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSend ? CalmHomePalette.line : Color(.tertiaryLabel))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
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
        conversation?.messages.append(CalmCoachMessage(role: .user, text: trimmed, imageFile: imageFile))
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
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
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

/// Kelex's crystal emblem in a deep-space disc.
struct KelexAvatar: View {
    var size: CGFloat = 32

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(red: 0.10, green: 0.27, blue: 0.52), CalmHomePalette.hero], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image("KelexEmblem").resizable().scaledToFit().padding(size * 0.12))
            .overlay(Circle().strokeBorder(CalmHomePalette.heroLines.opacity(0.6), lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct CalmViewedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}
