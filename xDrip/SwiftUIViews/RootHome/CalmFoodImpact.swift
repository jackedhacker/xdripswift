//
//  CalmFoodImpact.swift
//  xdrip
//
//  Fork: works out which foods and drinks move this person's glucose the most, and a few plain
//  patterns (carbs, fiber, protein, time of day, moving after eating, month over month). It's
//  computed from stored readings and logs every time, so it always covers all past entries.
//  Re-analysis brings older meals' AI estimates up to the current version (more nutrients,
//  ingredient lists, drinks) without touching carbs or names.
//

import CoreData
import SwiftUI

// MARK: - Report

struct CalmFoodImpactItem: Identifiable {
    let name: String
    let isDrink: Bool
    let count: Int
    /// Average rise of meals or drinks containing it (mg/dL).
    let averageRise: Double
    /// Compared with the average rise of everything scored.
    let difference: Double

    var id: String { (isDrink ? "drink-" : "food-") + name }
}

struct CalmFoodInsight: Identifiable {
    enum Tone { case good, watch, neutral }
    let symbol: String
    let text: String
    let tone: Tone
    var id: String { text }
}

struct CalmFoodImpactReport {
    let scoredCount: Int
    /// Average rise of everything scored (mg/dL).
    let usualRise: Double
    let raisers: [CalmFoodImpactItem]
    let gentle: [CalmFoodImpactItem]
    let drinks: [CalmFoodImpactItem]
    let insights: [CalmFoodInsight]

    static let empty = CalmFoodImpactReport(scoredCount: 0, usualRise: 0, raisers: [], gentle: [], drinks: [], insights: [])

    var hasContent: Bool { scoredCount >= 3 }

    static func build(library: CalmMealLibrary, workouts: [(date: Date, minutes: Double)], now: Date = Date()) -> CalmFoodImpactReport {
        let meals = library.groups.flatMap(\.meals).filter { $0.score != nil }
        guard meals.count >= 3 else { return .empty }
        let rise: (CalmPastMeal) -> Double = { $0.score?.rise ?? 0 }
        let usual = meals.map(rise).reduce(0, +) / Double(meals.count)

        // foods: each ingredient the estimate listed, else the meal's own name
        var byTerm: [String: (display: String, isDrink: Bool, rises: [Double])] = [:]
        for meal in meals {
            var terms = Set<String>()
            var displays: [String: String] = [:]
            let items = meal.nutrition?.items ?? []
            let sources = items.isEmpty ? [meal.name] : items
            for source in sources {
                let display = cleanFoodName(source)
                let key = foodKey(display)
                guard !key.isEmpty else { continue }
                terms.insert(key)
                displays[key] = display
            }
            for term in terms {
                var entry = byTerm[term] ?? (displays[term] ?? term, meal.isDrink, [])
                entry.rises.append(rise(meal))
                byTerm[term] = entry
            }
        }
        let items = byTerm.compactMap { _, value -> CalmFoodImpactItem? in
            guard value.rises.count >= 2 else { return nil }
            let average = value.rises.reduce(0, +) / Double(value.rises.count)
            return CalmFoodImpactItem(name: value.display, isDrink: value.isDrink, count: value.rises.count, averageRise: average, difference: average - usual)
        }
        let foods = items.filter { !$0.isDrink }
        let raisers = Array(foods.filter { $0.difference > 5 }.sorted { $0.difference > $1.difference }.prefix(6))
        let gentle = Array(foods.filter { $0.difference < -5 }.sorted { $0.difference < $1.difference }.prefix(6))
        // drinks: every drink with a score, by name, even if had once
        let drinkGroups = library.groups.filter(\.isDrink).compactMap { group -> CalmFoodImpactItem? in
            let rises = group.meals.compactMap { $0.score?.rise }
            guard !rises.isEmpty else { return nil }
            let average = rises.reduce(0, +) / Double(rises.count)
            return CalmFoodImpactItem(name: group.name, isDrink: true, count: rises.count, averageRise: average, difference: average - usual)
        }
        .sorted { $0.averageRise > $1.averageRise }

        return CalmFoodImpactReport(
            scoredCount: meals.count,
            usualRise: usual,
            raisers: raisers,
            gentle: gentle,
            drinks: drinkGroups,
            insights: insights(meals: meals, usual: usual, workouts: workouts, now: now)
        )
    }

    /// "white rice (1 cup)" → "White rice".
    static func cleanFoodName(_ text: String) -> String {
        var name = text
        if let paren = name.firstIndex(of: "(") { name = String(name[..<paren]) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Lowercased and singular-ish, so "Berries" and "berry", "eggs" and "egg" match.
    static func foodKey(_ name: String) -> String {
        var key = name.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["a ", "an ", "some ", "half ", "1 ", "2 ", "3 "] where key.hasPrefix(prefix) {
            key = String(key.dropFirst(prefix.count))
        }
        if key.hasSuffix("ies") && key.count > 4 { key = String(key.dropLast(3)) + "y" }
        else if key.hasSuffix("es") && (key.hasSuffix("oes") || key.hasSuffix("ches") || key.hasSuffix("shes")) { key = String(key.dropLast(2)) }
        else if key.hasSuffix("s") && !key.hasSuffix("ss") && key.count > 3 { key = String(key.dropLast()) }
        return key
    }

    private static func delta(_ mgDl: Double) -> String {
        "\(LogGlucoseResponse.formatDelta(abs(mgDl))) \(UserDefaults.standard.bloodGlucoseUnitIsMgDl ? "mg/dL" : "mmol/L")"
    }

    private static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Compares two groups of meals and words the difference, when both have enough and it's
    /// big enough to mention.
    private static func compare(_ a: [CalmPastMeal], _ b: [CalmPastMeal], minimum: Int = 3, threshold: Double = 8, text: (Double) -> String, symbol: String, lowerIsGood: Bool = true) -> CalmFoodInsight? {
        guard a.count >= minimum, b.count >= minimum,
              let first = average(a.compactMap { $0.score?.rise }), let second = average(b.compactMap { $0.score?.rise }) else { return nil }
        let difference = first - second
        guard abs(difference) >= threshold else { return nil }
        return CalmFoodInsight(symbol: symbol, text: text(difference), tone: (difference < 0) == lowerIsGood ? .good : .watch)
    }

    private static func insights(meals: [CalmPastMeal], usual: Double, workouts: [(date: Date, minutes: Double)], now: Date) -> [CalmFoodInsight] {
        var result: [CalmFoodInsight] = []
        let food = meals.filter { !$0.isDrink }

        // carbs: slope of rise per 10 g
        let withCarbs = food.filter { $0.carbs > 0 }
        if withCarbs.count >= 8 {
            let xs = withCarbs.map(\.carbs), ys = withCarbs.map { $0.score?.rise ?? 0 }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            let covariance = zip(xs, ys).map { ($0 - mx) * ($1 - my) }.reduce(0, +)
            let variance = xs.map { ($0 - mx) * ($0 - mx) }.reduce(0, +)
            if variance > 0 {
                let per10 = covariance / variance * 10
                if per10 > 1 {
                    result.append(CalmFoodInsight(symbol: "chart.line.uptrend.xyaxis", text: "Each 10 g of carbs adds about \(delta(per10)) to your rise.", tone: .neutral))
                }
            }
        }

        let fiberKnown = food.filter { $0.nutrition?.fiber != nil }
        if let insight = compare(fiberKnown.filter { ($0.nutrition?.fiber ?? 0) >= 6 }, fiberKnown.filter { ($0.nutrition?.fiber ?? 0) < 6 },
                                 text: { "Meals with 6 g or more fiber rose \(delta($0)) \($0 < 0 ? "less" : "more") than lower-fiber ones." }, symbol: "leaf") {
            result.append(insight)
        }
        let proteinKnown = meals.filter { $0.nutrition?.protein != nil }
        if let insight = compare(proteinKnown.filter { ($0.nutrition?.protein ?? 0) >= 25 }, proteinKnown.filter { ($0.nutrition?.protein ?? 0) < 25 },
                                 text: { "Meals and shakes with 25 g or more protein rose \(delta($0)) \($0 < 0 ? "less" : "more") than the rest." }, symbol: "fish") {
            result.append(insight)
        }
        if let insight = compare(food.filter { CalmMealtime.of($0.date) == .breakfast }, food.filter { CalmMealtime.of($0.date) == .dinner },
                                 text: { "Breakfasts rise \(delta($0)) \($0 > 0 ? "more" : "less") than dinners for you." }, symbol: "sunrise", lowerIsGood: true) {
            result.append(CalmFoodInsight(symbol: insight.symbol, text: insight.text, tone: .neutral))
        }
        let hour: (Date) -> Int = { Calendar.current.component(.hour, from: $0) }
        if let insight = compare(food.filter { hour($0.date) >= 20 || hour($0.date) < 3 }, food.filter { hour($0.date) >= 6 && hour($0.date) < 20 },
                                 text: { "Eating after 8 PM rose \(delta($0)) \($0 > 0 ? "more" : "less") than earlier meals." }, symbol: "moon") {
            result.append(insight)
        }
        // a workout starting within 90 minutes after eating
        let moved: (CalmPastMeal) -> Bool = { meal in
            workouts.contains { $0.date > meal.date && $0.date.timeIntervalSince(meal.date) <= 90 * 60 }
        }
        if let insight = compare(food.filter(moved), food.filter { !moved($0) }, minimum: 2,
                                 text: { "When you moved within 90 minutes after eating, the rise was \(delta($0)) \($0 < 0 ? "lower" : "higher")." }, symbol: "figure.walk") {
            result.append(insight)
        }
        // trend: last 4 weeks against the 4 before
        let fourWeeks: TimeInterval = 28 * 24 * 3600
        if let insight = compare(meals.filter { $0.date >= now - fourWeeks }, meals.filter { $0.date < now - fourWeeks && $0.date >= now - 2 * fourWeeks },
                                 minimum: 5, threshold: 5,
                                 text: { "Your average rise over the last 4 weeks is \(delta($0)) \($0 < 0 ? "lower" : "higher") than the 4 weeks before." }, symbol: "calendar") {
            result.append(insight)
        }
        return result
    }

    /// A few lines for the chat's data summary.
    var coachSummary: String? {
        guard hasContent else { return nil }
        var lines = ["Food and drink impact (from \(scoredCount) scored meals and drinks, usual rise +\(LogGlucoseResponse.formatDelta(usualRise))):"]
        if !raisers.isEmpty { lines.append("Raise them most: " + raisers.map { "\($0.name) +\(LogGlucoseResponse.formatDelta($0.averageRise)) (\($0.count)×)" }.joined(separator: ", ")) }
        if !gentle.isEmpty { lines.append("Easiest on them: " + gentle.map { "\($0.name) +\(LogGlucoseResponse.formatDelta($0.averageRise)) (\($0.count)×)" }.joined(separator: ", ")) }
        if !drinks.isEmpty { lines.append("Drinks: " + drinks.prefix(8).map { "\($0.name) +\(LogGlucoseResponse.formatDelta($0.averageRise)) (\($0.count)×)" }.joined(separator: ", ")) }
        lines += insights.map(\.text)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Re-analysis of older meals

@MainActor final class CalmMealReanalyzer: ObservableObject {
    @Published private(set) var pending: [TreatmentSnapshot] = []
    @Published private(set) var isRunning = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var errorText: String?
    private var task: Task<Void, Never>?

    /// Meals and drinks from the last 90 days with a name or photo whose estimate is older than
    /// the current version.
    func refresh(coreDataManager: CoreDataManager) {
        pending = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 1500, howOld: 90 * 24 * 3600)
            .filter { entry in
                guard !entry.treatmentdeleted, entry.treatmentType == .Carbs else { return false }
                let nutrition = MealNutritionStore.nutrition(for: entry.objectID)
                guard (nutrition?.estimateVersion ?? 0) < MealPhotoAnalyzer.estimateVersion else { return false }
                let hasName = !(entry.notes?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
                return hasName || nutrition?.photoFile != nil
            }
            .map { TreatmentSnapshot(treatmentEntry: $0) }
    }

    func start(coreDataManager: CoreDataManager) {
        guard !isRunning, !pending.isEmpty else { return }
        isRunning = true
        errorText = nil
        done = 0
        total = pending.count
        let work = pending
        task = Task {
            for snapshot in work {
                if Task.isCancelled { break }
                do {
                    try await reanalyze(snapshot)
                } catch MealPhotoError.notFood {
                    // remember it was checked so it isn't asked again
                    var nutrition = MealNutritionStore.nutrition(for: snapshot.objectID) ?? MealNutrition()
                    nutrition.estimateVersion = MealPhotoAnalyzer.estimateVersion
                    MealNutritionStore.save(nutrition, photo: nil, for: snapshot.objectID)
                } catch {
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    break
                }
                done += 1
            }
            isRunning = false
            refresh(coreDataManager: coreDataManager)
            NotificationCenter.default.post(name: CalmGoalStore.didChangeNotification, object: nil)
        }
    }

    func cancel() { task?.cancel() }

    /// Fills only what's missing; carbs, the name and anything already entered stay as they are.
    private func reanalyze(_ snapshot: TreatmentSnapshot) async throws {
        var nutrition = MealNutritionStore.nutrition(for: snapshot.objectID) ?? MealNutrition()
        let jpeg = MealNutritionStore.photo(for: snapshot.objectID).flatMap { MealPhotoAnalyzer.preparedJPEG(from: $0) }
        var details = nutrition.details ?? ""
        if snapshot.rawValue > 0 { details += (details.isEmpty ? "" : " ") + "They logged \(Int(snapshot.rawValue.rounded())) g of carbs." }
        let estimate = try await MealPhotoAnalyzer.analyze(jpeg: jpeg, hint: snapshot.notes, details: details)

        func fill(_ value: inout Double?, _ estimated: Double) { if value == nil { value = estimated.rounded() } }
        fill(&nutrition.calories, estimate.calories_kcal)
        fill(&nutrition.protein, estimate.protein_g)
        fill(&nutrition.fat, estimate.fat_g)
        fill(&nutrition.saturatedFat, estimate.saturated_fat_g)
        fill(&nutrition.cholesterol, estimate.cholesterol_mg)
        fill(&nutrition.sodium, estimate.sodium_mg)
        fill(&nutrition.fiber, estimate.fiber_g)
        fill(&nutrition.sugar, estimate.sugar_g)
        if nutrition.items.isEmpty { nutrition.items = estimate.items.map { "\($0.food) (\($0.portion))" } }
        if nutrition.glucoseImpact == nil {
            nutrition.glucoseImpact = estimate.glucose_impact
            nutrition.glucoseImpactReason = estimate.glucose_impact_reason
        }
        if nutrition.confidence == nil { nutrition.confidence = estimate.confidence }
        if nutrition.isDrink == nil && estimate.is_drink { nutrition.isDrink = true }
        nutrition.estimateVersion = MealPhotoAnalyzer.estimateVersion
        MealNutritionStore.save(nutrition, photo: nil, for: snapshot.objectID)
    }
}

// MARK: - Screen

struct CalmFoodImpactView: View {
    let report: CalmFoodImpactReport
    let coreDataManager: CoreDataManager
    let askCoach: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var reanalyzer = CalmMealReanalyzer()
    @State private var confirmsReanalysis = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        KelexAvatar(size: 44)
                        Text(report.hasContent ? "Analysis complete. Here is what moves your glucose." : "Kelex is still gathering records.")
                            .font(.headline)
                    }
                    Text(report.hasContent
                         ? "From \(report.scoredCount) meals and drinks in the last 8 weeks that have readings around them. Your usual rise is +\(LogGlucoseResponse.formatDelta(report.usualRise)). This updates as you log, and always covers everything logged so far."
                         : "Log a few more named meals and drinks. Each one is scored once 2 hours of readings follow it, and patterns appear after a handful.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if !report.insights.isEmpty {
                    Section("Patterns") {
                        ForEach(report.insights) { insight in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: insight.symbol)
                                    .foregroundStyle(color(insight.tone))
                                    .frame(width: 24)
                                Text(insight.text).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                if !report.raisers.isEmpty {
                    Section {
                        ForEach(report.raisers) { row($0) }
                    } header: {
                        Text("Raise you the most")
                    } footer: {
                        Text("Average rise of meals that included it, compared with your usual.")
                    }
                }
                if !report.gentle.isEmpty {
                    Section("Easiest on you") {
                        ForEach(report.gentle) { row($0) }
                    }
                }
                if !report.drinks.isEmpty {
                    Section {
                        ForEach(report.drinks) { row($0) }
                    } header: {
                        Text("Drinks")
                    } footer: {
                        Text("Coffee and protein shakes can still move glucose through what's in them, caffeine or a meal eaten alongside.")
                    }
                }

                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            askCoach("Which foods and drinks affect me the most, and what swaps would help?")
                        }
                    } label: {
                        Label("Ask Kelex what to swap", systemImage: "sparkles")
                    }
                }

                reanalysisSection
            }
            .navigationTitle("What affects you most")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { reanalyzer.refresh(coreDataManager: coreDataManager) }
            .confirmationDialog(
                "Re-analyze \(reanalyzer.pending.count) meals?",
                isPresented: $confirmsReanalysis,
                titleVisibility: .visible
            ) {
                Button("Re-analyze \(reanalyzer.pending.count)") { reanalyzer.start(coreDataManager: coreDataManager) }
            } message: {
                Text("Sends each one (its photo, name and description) to \(MealAIProvider.selected.name), one at a time: \(reanalyzer.pending.count) requests on your key. Only missing details are filled in; carbs and names stay as you logged them.")
            }
        }
    }

    @ViewBuilder
    private var reanalysisSection: some View {
        if reanalyzer.isRunning || !reanalyzer.pending.isEmpty || reanalyzer.errorText != nil {
            Section {
                if reanalyzer.isRunning {
                    HStack {
                        ProgressView(value: Double(reanalyzer.done), total: Double(max(reanalyzer.total, 1)))
                        Text("\(reanalyzer.done) of \(reanalyzer.total)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button("Stop", role: .destructive) { reanalyzer.cancel() }
                } else if !reanalyzer.pending.isEmpty {
                    Button {
                        confirmsReanalysis = true
                    } label: {
                        Label("Re-analyze \(reanalyzer.pending.count) older meals", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(!AIKeyStore.isSet(MealAIProvider.selected))
                }
                if let error = reanalyzer.errorText {
                    Text(error).font(.footnote).foregroundStyle(Color(.systemOrange))
                }
            } header: {
                Text("Bring older meals up to date")
            } footer: {
                Text(AIKeyStore.isSet(MealAIProvider.selected)
                     ? "\(reanalyzer.pending.count) meals and drinks from the last 90 days were logged before the current estimate (full nutrition, ingredients, drinks). Re-analyzing fills in what's missing so they count in this analysis."
                     : "Add a Claude or OpenAI key under Log > Meal photos to re-analyze older meals.")
            }
        }
    }

    private func row(_ item: CalmFoodImpactItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.isDrink ? LogEntryKind.drink.systemImage : "fork.knife")
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text("\(item.count) time\(item.count == 1 ? "" : "s") · avg rise +\(LogGlucoseResponse.formatDelta(item.averageRise))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(item.difference >= 0 ? "+" : "−")\(LogGlucoseResponse.formatDelta(abs(item.difference)))")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(item.difference > 8 ? CalmHomePalette.low : (item.difference < -8 ? CalmHomePalette.line : .secondary))
        }
    }

    private func color(_ tone: CalmFoodInsight.Tone) -> Color {
        switch tone {
        case .good: return CalmHomePalette.line
        case .watch: return CalmHomePalette.high
        case .neutral: return .secondary
        }
    }
}
