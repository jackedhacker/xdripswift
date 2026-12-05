//
//  CalmGoals.swift
//  xdrip
//
//  Fork: personal goals on the home screen (time in range, A1c, weight, nutrition, activity),
//  each with its current value, a trend and progress toward the target. Goals and hand-entered
//  measurements live in a small JSON file on the phone; weight can also come from Apple Health.
//

import Charts
import HealthKit
import SwiftUI

// MARK: - Model

enum CalmGoalKind: String, Codable, CaseIterable, Identifiable {
    case timeInRange, estimatedA1c, labA1c, averageGlucose, highsPerWeek
    case weight
    case calories, carbs, fiber, protein, cholesterol, sodium
    case workoutsPerWeek, activeMinutesPerWeek

    var id: String { rawValue }

    enum Group: String, CaseIterable { case glucose = "Glucose", body = "Body", food = "Food", activity = "Activity" }

    var group: Group {
        switch self {
        case .timeInRange, .estimatedA1c, .labA1c, .averageGlucose, .highsPerWeek: return .glucose
        case .weight: return .body
        case .calories, .carbs, .fiber, .protein, .cholesterol, .sodium: return .food
        case .workoutsPerWeek, .activeMinutesPerWeek: return .activity
        }
    }

    var title: String {
        switch self {
        case .timeInRange: return "Time in range"
        case .estimatedA1c: return "Estimated A1c"
        case .labA1c: return "Lab A1c"
        case .averageGlucose: return "Average glucose"
        case .highsPerWeek: return "Highs per week"
        case .weight: return "Weight"
        case .calories: return "Calories a day"
        case .carbs: return "Carbs a day"
        case .fiber: return "Fiber a day"
        case .protein: return "Protein a day"
        case .cholesterol: return "Cholesterol a day"
        case .sodium: return "Sodium a day"
        case .workoutsPerWeek: return "Workouts per week"
        case .activeMinutesPerWeek: return "Active minutes per week"
        }
    }

    var symbol: String {
        switch self {
        case .timeInRange: return "target"
        case .estimatedA1c, .labA1c: return "drop.fill"
        case .averageGlucose: return "chart.line.flattrend.xyaxis"
        case .highsPerWeek: return "arrow.up.right"
        case .weight: return "scalemass"
        case .calories: return "flame"
        case .carbs: return "fork.knife"
        case .fiber: return "leaf"
        case .protein: return "fish"
        case .cholesterol: return "heart"
        case .sodium: return "takeoutbag.and.cup.and.straw"
        case .workoutsPerWeek: return "figure.run"
        case .activeMinutesPerWeek: return "stopwatch"
        }
    }

    /// True when more is better, false when less is better, nil when either way (weight goes
    /// toward the target from wherever it started).
    var higherIsBetter: Bool? {
        switch self {
        case .timeInRange, .fiber, .protein, .workoutsPerWeek, .activeMinutesPerWeek: return true
        case .weight: return nil
        default: return false
        }
    }

    /// Entered by hand (or from Apple Health) rather than worked out from readings and logs.
    var isMeasured: Bool { self == .labA1c || self == .weight }

    /// Suggested target, in storage units.
    var defaultTarget: Double {
        switch self {
        case .timeInRange: return 85
        case .estimatedA1c, .labA1c: return 5.7
        case .averageGlucose: return 110
        case .highsPerWeek: return 3
        case .weight: return 75
        case .calories: return 2000
        case .carbs: return 150
        case .fiber: return 28
        case .protein: return 100
        case .cholesterol: return 300
        case .sodium: return 2300
        case .workoutsPerWeek: return 4
        case .activeMinutesPerWeek: return 150
        }
    }

    var explanation: String {
        switch self {
        case .timeInRange: return "Share of readings between your low and high lines over the last 14 days. 70% is the usual target for diabetes; people without diabetes are typically above 95%."
        case .estimatedA1c: return "Glucose management indicator (GMI): the A1c your average glucose over 14 days points to. It can differ from a lab A1c by half a point or more."
        case .labA1c: return "Your A1c from a lab or finger-prick test. Add each result as you get it. Under 5.7% is the normal range."
        case .averageGlucose: return "Mean of your readings over the last 14 days."
        case .highsPerWeek: return "Times you went above your high line for 15 minutes or more in the last 7 days."
        case .weight: return "From Apple Health when allowed, plus any weight you enter here."
        case .calories, .carbs, .fiber, .protein, .cholesterol, .sodium:
            return "Average per day over the last 7 days with logged meals. Carbs count every meal; the rest come from photo or description estimates and numbers you typed."
        case .workoutsPerWeek: return "Workouts logged or imported from Apple Health in the last 7 days."
        case .activeMinutesPerWeek: return "Minutes of logged workouts in the last 7 days. 150 a week is the common guideline."
        }
    }

    var fractionDigits: Int {
        switch self {
        case .estimatedA1c, .labA1c, .weight: return 1
        case .averageGlucose: return UserDefaults.standard.bloodGlucoseUnitIsMgDl ? 0 : 1
        default: return 0
        }
    }

    // Storage units: %, mg/dL, kg, kcal, g, mg, count, minutes. Display converts glucose and weight.

    static var usesPounds: Bool { Locale.current.measurementSystem == .us }

    var unit: String {
        switch self {
        case .timeInRange, .estimatedA1c, .labA1c: return "%"
        case .averageGlucose: return UserDefaults.standard.bloodGlucoseUnitIsMgDl ? "mg/dL" : "mmol/L"
        case .highsPerWeek, .workoutsPerWeek: return ""
        case .weight: return Self.usesPounds ? "lb" : "kg"
        case .calories: return "kcal"
        case .carbs, .fiber, .protein: return "g"
        case .cholesterol, .sodium: return "mg"
        case .activeMinutesPerWeek: return "min"
        }
    }

    func toDisplay(_ value: Double) -> Double {
        switch self {
        case .averageGlucose: return UserDefaults.standard.bloodGlucoseUnitIsMgDl ? value : value / 18.0182
        case .weight: return Self.usesPounds ? value * 2.20462 : value
        default: return value
        }
    }

    func fromDisplay(_ value: Double) -> Double {
        switch self {
        case .averageGlucose: return UserDefaults.standard.bloodGlucoseUnitIsMgDl ? value : value * 18.0182
        case .weight: return Self.usesPounds ? value / 2.20462 : value
        default: return value
        }
    }

    /// "6.1%", "142 lb", "28 g".
    func format(_ storageValue: Double, withUnit: Bool = true) -> String {
        let number = toDisplay(storageValue).formatted(.number.precision(.fractionLength(fractionDigits)))
        guard withUnit, !unit.isEmpty else { return number }
        return unit == "%" ? number + "%" : number + " " + unit
    }
}

struct CalmGoal: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: CalmGoalKind
    /// In storage units.
    var target: Double
    /// Value when the goal was set, to show progress from there.
    var startValue: Double?
    var createdAt = Date()
    var deadline: Date?

    /// Which way counts as progress.
    var higherIsBetter: Bool {
        if let fixed = kind.higherIsBetter { return fixed }
        guard let startValue else { return false }
        return target > startValue
    }

    var targetText: String {
        let comparison = kind.higherIsBetter == nil ? "" : (higherIsBetter ? "≥ " : "≤ ")
        return comparison + kind.format(target)
    }
}

struct CalmMeasurement: Codable, Equatable, Identifiable, Hashable {
    var id = UUID()
    let date: Date
    /// Storage units (kg, %).
    let value: Double
    var fromHealth = false
}

/// Goals and measurements on disk.
enum CalmGoalStore {
    private struct File: Codable {
        var goals: [CalmGoal] = []
        var measurements: [String: [CalmMeasurement]] = [:]
        var healthWeights: [CalmMeasurement] = []
        var readsHealthWeight = false
    }

    static let didChangeNotification = Notification.Name("CalmGoalStoreDidChange")

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Goals", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("goals.json")
    }

    private static func read() -> File {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
    }

    private static func write(_ file: File) {
        if let data = try? JSONEncoder().encode(file) { try? data.write(to: url, options: .atomic) }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static var goals: [CalmGoal] { read().goals }

    static func save(_ goal: CalmGoal) {
        var file = read()
        if let index = file.goals.firstIndex(where: { $0.id == goal.id }) { file.goals[index] = goal } else { file.goals.append(goal) }
        write(file)
    }

    static func delete(_ goal: CalmGoal) {
        var file = read()
        file.goals.removeAll { $0.id == goal.id }
        write(file)
    }

    /// Hand-entered values plus, for weight, Apple Health's. Oldest first.
    static func measurements(_ kind: CalmGoalKind) -> [CalmMeasurement] {
        let file = read()
        var all = file.measurements[kind.rawValue] ?? []
        if kind == .weight { all += file.healthWeights }
        return all.sorted { $0.date < $1.date }
    }

    static func addMeasurement(_ measurement: CalmMeasurement, for kind: CalmGoalKind) {
        var file = read()
        file.measurements[kind.rawValue, default: []].append(measurement)
        write(file)
    }

    static func deleteMeasurement(_ measurement: CalmMeasurement, for kind: CalmGoalKind) {
        var file = read()
        file.measurements[kind.rawValue]?.removeAll { $0.id == measurement.id }
        write(file)
    }

    static var readsHealthWeight: Bool { read().readsHealthWeight }

    static func setHealthWeights(_ weights: [CalmMeasurement]) {
        var file = read()
        file.healthWeights = weights
        file.readsHealthWeight = true
        write(file)
    }
}

/// Reads body weight from Apple Health.
enum CalmHealthWeight {
    private static let store = HKHealthStore()

    /// Asks once (iOS shows the sheet only the first time), then reads the last year.
    static func sync(askingIfNeeded: Bool) {
        guard HKHealthStore.isHealthDataAvailable(), let type = HKQuantityType.quantityType(forIdentifier: .bodyMass) else { return }
        guard askingIfNeeded || CalmGoalStore.readsHealthWeight else { return }
        store.requestAuthorization(toShare: nil, read: [type]) { granted, _ in
            guard granted else { return }
            let start = Date().addingTimeInterval(-365 * 24 * 3600)
            let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 500, sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, samples, _ in
                let weights = (samples as? [HKQuantitySample] ?? []).map {
                    CalmMeasurement(date: $0.startDate, value: $0.quantity.doubleValue(for: .gramUnit(with: .kilo)), fromHealth: true)
                }
                DispatchQueue.main.async { CalmGoalStore.setHealthWeights(weights) }
            }
            store.execute(query)
        }
    }
}

// MARK: - Progress

struct CalmGoalProgress: Identifiable, Equatable {
    let goal: CalmGoal
    /// Storage units; nil when there isn't enough data yet.
    let current: Double?
    /// Weekly values (or each measurement), oldest first, for the trend.
    let history: [CalmMeasurement]

    var id: UUID { goal.id }

    var isMet: Bool {
        guard let current else { return false }
        return goal.higherIsBetter ? current >= goal.target : current <= goal.target
    }

    /// 0...1 from where it started to the target.
    var fraction: Double? {
        guard let current else { return nil }
        if isMet { return 1 }
        guard let start = goal.startValue, start != goal.target else { return nil }
        let done = (start - current) / (start - goal.target)
        return min(max(done, 0), 1)
    }

    var statusText: String {
        guard let current else { return goal.kind.isMeasured ? "Add a value to start tracking" : "Not enough data yet" }
        if isMet { return "Goal reached" }
        return "\(goal.kind.format(abs(goal.target - current))) to go"
    }
}

/// Glucose, meals and workouts over the last eight weeks, condensed for goals and the chat.
struct CalmGoalData {
    let readings: [LogGlucoseResponse.Reading]
    /// Per day: carbs plus whatever nutrition was estimated or entered.
    let days: [Date: CalmNutritionDay]
    let workouts: [(date: Date, minutes: Double)]
    let now: Date

    static let weeks = 8

    static func load(coreDataManager: CoreDataManager, now: Date = Date()) -> CalmGoalData {
        let start = now.addingTimeInterval(-Double(weeks) * 7 * 24 * 3600)
        let readings = LogGlucoseResponse.readings(coreDataManager: coreDataManager, from: start, to: now)
        let treatments = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 5000, howOld: now.timeIntervalSince(start))
            .filter { !$0.treatmentdeleted && $0.date >= start && $0.date <= now }

        var days: [Date: CalmNutritionDay] = [:]
        func add(_ value: Double?, to total: inout Double?) {
            guard let value else { return }
            total = (total ?? 0) + value
        }
        for meal in treatments where meal.treatmentType == .Carbs {
            let day = Calendar.current.startOfDay(for: meal.date)
            var totals = days[day] ?? CalmNutritionDay(date: day)
            totals.meals += 1
            totals.carbs += meal.value
            if let nutrition = MealNutritionStore.nutrition(for: meal.objectID) {
                add(nutrition.calories, to: &totals.calories)
                add(nutrition.protein, to: &totals.protein)
                add(nutrition.fat, to: &totals.fat)
                add(nutrition.saturatedFat, to: &totals.saturatedFat)
                add(nutrition.cholesterol, to: &totals.cholesterol)
                add(nutrition.sodium, to: &totals.sodium)
                add(nutrition.fiber, to: &totals.fiber)
                add(nutrition.sugar, to: &totals.sugar)
            }
            days[day] = totals
        }
        let workouts = treatments.filter { $0.treatmentType == .Exercise }.map { (date: $0.date, minutes: $0.value) }
        return CalmGoalData(readings: readings, days: days, workouts: workouts, now: now)
    }

    private var low: Double { UserDefaults.standard.lowMarkValue }
    private var high: Double { UserDefaults.standard.highMarkValue }

    func readings(from: Date, to: Date) -> [LogGlucoseResponse.Reading] {
        readings.filter { $0.date >= from && $0.date < to }
    }

    func mean(_ values: [LogGlucoseResponse.Reading]) -> Double? {
        values.isEmpty ? nil : values.map(\.value).reduce(0, +) / Double(values.count)
    }

    static func gmi(meanMgDl: Double) -> Double { 3.31 + 0.02392 * meanMgDl }

    /// The value for a computed goal over the period ending at `end`.
    func value(_ kind: CalmGoalKind, endingAt end: Date) -> Double? {
        let day: TimeInterval = 24 * 3600
        switch kind {
        case .timeInRange:
            let window = readings(from: end - 14 * day, to: end)
            guard window.count >= 100 else { return nil }
            return Double(window.filter { $0.value >= low && $0.value <= high }.count) / Double(window.count) * 100
        case .estimatedA1c:
            let window = readings(from: end - 14 * day, to: end)
            guard window.count >= 100, let mean = mean(window) else { return nil }
            return Self.gmi(meanMgDl: mean)
        case .averageGlucose:
            let window = readings(from: end - 14 * day, to: end)
            guard window.count >= 100 else { return nil }
            return mean(window)
        case .highsPerWeek:
            let window = readings(from: end - 7 * day, to: end)
            guard window.count >= 100 else { return nil }
            return Double(CalmExcursionSummary.find(in: window, lowMgDl: low, highMgDl: high).filter { $0.kind == .high }.count)
        case .calories, .carbs, .fiber, .protein, .cholesterol, .sodium:
            let nutrient: CalmNutrient = {
                switch kind {
                case .calories: return .calories
                case .carbs: return .carbs
                case .fiber: return .fiber
                case .protein: return .protein
                case .cholesterol: return .cholesterol
                default: return .sodium
                }
            }()
            let values = days.values.filter { $0.date >= end - 7 * day && $0.date < end }.compactMap { nutrient.value($0) }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        case .workoutsPerWeek:
            return Double(workouts.filter { $0.date >= end - 7 * day && $0.date < end }.count)
        case .activeMinutesPerWeek:
            return workouts.filter { $0.date >= end - 7 * day && $0.date < end }.map(\.minutes).reduce(0, +)
        case .labA1c, .weight:
            return nil
        }
    }

    func progress(for goal: CalmGoal) -> CalmGoalProgress {
        if goal.kind.isMeasured {
            let all = CalmGoalStore.measurements(goal.kind)
            let recent = all.filter { $0.date >= now.addingTimeInterval(-365 * 24 * 3600) }
            return CalmGoalProgress(goal: goal, current: all.last?.value, history: Array(recent.suffix(60)))
        }
        let week: TimeInterval = 7 * 24 * 3600
        let history = (0..<Self.weeks).reversed().compactMap { index -> CalmMeasurement? in
            let end = now.addingTimeInterval(-Double(index) * week)
            return value(goal.kind, endingAt: end).map { CalmMeasurement(date: end, value: $0) }
        }
        return CalmGoalProgress(goal: goal, current: value(goal.kind, endingAt: now), history: history)
    }

    /// Current value of any kind, for a new goal's starting point.
    func currentValue(_ kind: CalmGoalKind) -> Double? {
        kind.isMeasured ? CalmGoalStore.measurements(kind).last?.value : value(kind, endingAt: now)
    }
}

// MARK: - Home card

struct CalmGoalsCard: View {
    let progress: [CalmGoalProgress]
    /// Current values by kind, used as the starting point and suggestion when adding a goal.
    let currentValues: [CalmGoalKind: Double]
    let askCoach: (String) -> Void

    @State private var showsAdd = false
    @State private var openGoal: CalmGoalProgress?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Goals")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Spacer()
                Button { quickKind = nil; showsAdd = true } label: {
                    Label("Add", systemImage: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(CalmHomePalette.hero))
                }
                .buttonStyle(.plain)
            }

            if progress.isEmpty {
                HStack(alignment: .center, spacing: 12) {
                    KelexPortrait(size: 58)
                    Text("Kelex is standing by. Set a goal and I'll track it here: A1c, weight, time in range, fiber, workouts and more.")
                        .font(.system(size: 14))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach([CalmGoalKind.timeInRange, .labA1c, .weight, .fiber, .activeMinutesPerWeek]) { kind in
                            Button { quickAdd(kind) } label: {
                                Label(kind.title, systemImage: kind.symbol)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(CalmHomePalette.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(CalmHomePalette.sageTile))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(progress) { item in
                        Button { openGoal = item } label: { row(item) }
                            .buttonStyle(.plain)
                    }
                }
            }

            Button {
                askCoach(progress.isEmpty ? "What goals would make sense for me, based on my data?" : "How am I doing on my goals, and what could help me reach them?")
            } label: {
                Label(progress.isEmpty ? "Ask Kelex what to aim for" : "Ask Kelex how to get there", systemImage: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.line)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(CalmHomePalette.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
        )
        .sheet(isPresented: $showsAdd) {
            CalmGoalEditor(goal: nil, currentValues: currentValues, initialKind: quickKind)
        }
        .sheet(item: $openGoal) { item in
            CalmGoalDetail(progress: progress.first { $0.id == item.id } ?? item, currentValues: currentValues)
        }
    }

    @State private var quickKind: CalmGoalKind?

    private func quickAdd(_ kind: CalmGoalKind) {
        quickKind = kind
        showsAdd = true
    }

    private func row(_ item: CalmGoalProgress) -> some View {
        let kind = item.goal.kind
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(item.isMet ? Color.white : CalmHomePalette.line)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(item.isMet ? CalmHomePalette.line : CalmHomePalette.sageTile))
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.ink)
                    Text("Goal \(item.goal.targetText)")
                        .font(.system(size: 12))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                        .lineLimit(1)
                    Text(item.statusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(item.isMet ? CalmHomePalette.line : CalmHomePalette.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if item.history.count >= 2 {
                    CalmGoalSparkline(progress: item)
                        .frame(width: 58, height: 26)
                }
                Text(item.current.map { kind.format($0) } ?? "–")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(CalmHomePalette.ink)
                    .frame(minWidth: 52, alignment: .trailing)
            }
            if let fraction = item.fraction {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(CalmHomePalette.segmentTrack)
                        Capsule().fill(item.isMet ? CalmHomePalette.line : CalmHomePalette.line.opacity(0.7))
                            .frame(width: max(6, proxy.size.width * fraction))
                    }
                }
                .frame(height: 5)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CalmHomePalette.background.opacity(0.6)))
        .contentShape(Rectangle())
    }
}

/// Small trend line with the target as a dashed rule.
struct CalmGoalSparkline: View {
    let progress: CalmGoalProgress

    var body: some View {
        let kind = progress.goal.kind
        let values = progress.history.map { kind.toDisplay($0.value) }
        let target = kind.toDisplay(progress.goal.target)
        let low = min(values.min() ?? target, target)
        let high = max(values.max() ?? target, target)
        let pad = max((high - low) * 0.15, 0.01)
        Chart {
            ForEach(progress.history) { point in
                LineMark(x: .value("Date", point.date), y: .value("Value", kind.toDisplay(point.value)))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(CalmHomePalette.line)
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
            }
            RuleMark(y: .value("Goal", target))
                .foregroundStyle(CalmHomePalette.high.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: (low - pad)...(high + pad))
        .accessibilityHidden(true)
    }
}

// MARK: - Add / edit

struct CalmGoalEditor: View {
    let goal: CalmGoal?
    let currentValues: [CalmGoalKind: Double]
    var initialKind: CalmGoalKind? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var kind: CalmGoalKind?
    @State private var targetText = ""
    @State private var hasDeadline = false
    @State private var deadline = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
    /// For weight and lab A1c: today's value, when there's none yet.
    @State private var startText = ""

    var body: some View {
        NavigationStack {
            Group {
                if let kind { form(kind) } else { picker }
            }
            .navigationTitle(goal == nil ? "New goal" : "Edit goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if kind != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save).disabled(parsedTarget == nil)
                    }
                }
            }
        }
        .onAppear {
            if let goal {
                select(goal.kind)
                targetText = number(goal.kind.toDisplay(goal.target), goal.kind)
                if let deadline = goal.deadline { hasDeadline = true; self.deadline = deadline }
            } else if let initialKind {
                select(initialKind)
            }
        }
    }

    private var picker: some View {
        List {
            ForEach(CalmGoalKind.Group.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(CalmGoalKind.allCases.filter { $0.group == group }) { kind in
                        Button { select(kind) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: kind.symbol)
                                    .foregroundStyle(CalmHomePalette.line)
                                    .frame(width: 24)
                                Text(kind.title).foregroundStyle(.primary)
                                Spacer()
                                if let value = currentValues[kind] {
                                    Text(kind.format(value)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func select(_ kind: CalmGoalKind) {
        self.kind = kind
        if targetText.isEmpty { targetText = number(kind.toDisplay(suggestedTarget(kind)), kind) }
        if kind == .weight { CalmHealthWeight.sync(askingIfNeeded: true) }
    }

    /// The usual target, or for weight 5% below now.
    private func suggestedTarget(_ kind: CalmGoalKind) -> Double {
        if kind == .weight, let current = currentValues[.weight] { return (current * 0.95 * 2).rounded() / 2 }
        return kind.defaultTarget
    }

    private func number(_ value: Double, _ kind: CalmGoalKind) -> String {
        value.formatted(.number.precision(.fractionLength(0...kind.fractionDigits)).grouping(.never))
    }

    private var parsedTarget: Double? {
        guard let kind, let value = targetText.replacingOccurrences(of: ",", with: ".").toDouble(), value > 0 else { return nil }
        return kind.fromDisplay(value)
    }

    private func form(_ kind: CalmGoalKind) -> some View {
        Form {
            Section {
                HStack {
                    Image(systemName: kind.symbol).foregroundStyle(CalmHomePalette.line)
                    Text(kind.title).font(.headline)
                    Spacer()
                    if goal == nil {
                        Button("Change") { self.kind = nil; targetText = "" }.font(.subheadline)
                    }
                }
                if let current = currentValues[kind] {
                    LabeledContent("Now", value: kind.format(current))
                }
            } footer: {
                Text(kind.explanation)
            }

            Section {
                HStack {
                    Text(kind.higherIsBetter == nil ? "Target" : (kind.higherIsBetter! ? "At least" : "At most"))
                    Spacer()
                    TextField("Target", text: $targetText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 100)
                    Text(kind.unit).foregroundStyle(.secondary)
                }
                Toggle("By a date", isOn: $hasDeadline.animation())
                if hasDeadline {
                    DatePicker("Date", selection: $deadline, in: Date()..., displayedComponents: .date)
                }
            }

            if kind.isMeasured && currentValues[kind] == nil && goal == nil {
                Section {
                    HStack {
                        Text(kind == .weight ? "Today's weight" : "Latest result")
                        Spacer()
                        TextField("Optional", text: $startText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 100)
                        Text(kind.unit).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(kind == .weight ? "Weight from Apple Health is read automatically when you allow it." : "Add more results from the goal later.")
                }
            }
        }
    }

    private func save() {
        guard let kind, let target = parsedTarget else { return }
        if kind.isMeasured, let start = startText.replacingOccurrences(of: ",", with: ".").toDouble(), start > 0 {
            CalmGoalStore.addMeasurement(CalmMeasurement(date: Date(), value: kind.fromDisplay(start)), for: kind)
        }
        var saved = goal ?? CalmGoal(kind: kind, target: target)
        saved.target = target
        saved.deadline = hasDeadline ? deadline : nil
        if goal == nil {
            saved.startValue = CalmGoalStore.measurements(kind).last?.value ?? currentValues[kind]
        }
        CalmGoalStore.save(saved)
        dismiss()
    }
}

// MARK: - Detail

struct CalmGoalDetail: View {
    let progress: CalmGoalProgress
    let currentValues: [CalmGoalKind: Double]

    @Environment(\.dismiss) private var dismiss
    @State private var showsEdit = false
    @State private var entryText = ""
    @State private var entryDate = Date()
    @State private var confirmsDelete = false
    @State private var measurements: [CalmMeasurement] = []

    private var kind: CalmGoalKind { progress.goal.kind }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(progress.current.map { kind.format($0) } ?? "–")
                                .font(.system(size: 34, weight: .semibold, design: .rounded))
                            Text("now").foregroundStyle(.secondary)
                        }
                        Text("Goal \(progress.goal.targetText)\(progress.goal.deadline.map { " by \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "") · \(progress.statusText)")
                            .font(.subheadline)
                            .foregroundStyle(progress.isMet ? CalmHomePalette.line : .secondary)
                        if let start = progress.goal.startValue {
                            Text("Started at \(kind.format(start)) on \(progress.goal.createdAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if progress.history.count >= 2 {
                        trendChart.frame(height: 170).padding(.vertical, 6)
                    }
                } footer: {
                    Text(kind.isMeasured ? kind.explanation : kind.explanation + " The chart shows the value at the end of each of the last 8 weeks.")
                }

                if kind.isMeasured {
                    Section(kind == .weight ? "Log weight" : "Add a result") {
                        HStack {
                            TextField(kind == .weight ? "Weight" : "A1c", text: $entryText)
                                .keyboardType(.decimalPad)
                            Text(kind.unit).foregroundStyle(.secondary)
                        }
                        DatePicker("Date", selection: $entryDate, in: ...Date(), displayedComponents: .date)
                        Button("Add") {
                            guard let value = entryText.replacingOccurrences(of: ",", with: ".").toDouble(), value > 0 else { return }
                            CalmGoalStore.addMeasurement(CalmMeasurement(date: entryDate, value: kind.fromDisplay(value)), for: kind)
                            entryText = ""
                            measurements = CalmGoalStore.measurements(kind)
                        }
                        .disabled(entryText.replacingOccurrences(of: ",", with: ".").toDouble() == nil)
                    }
                    if !measurements.isEmpty {
                        Section("History") {
                            ForEach(measurements.reversed().prefix(30)) { item in
                                HStack {
                                    Text(item.date.formatted(date: .abbreviated, time: .omitted))
                                    if item.fromHealth {
                                        Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink)
                                    }
                                    Spacer()
                                    Text(kind.format(item.value)).foregroundStyle(.secondary)
                                }
                                .deleteDisabled(item.fromHealth)
                            }
                            .onDelete { offsets in
                                let shown = Array(measurements.reversed().prefix(30))
                                for index in offsets where !shown[index].fromHealth {
                                    CalmGoalStore.deleteMeasurement(shown[index], for: kind)
                                }
                                measurements = CalmGoalStore.measurements(kind)
                            }
                        }
                    }
                }

                Section {
                    Button("Change goal") { showsEdit = true }
                    Button("Delete goal", role: .destructive) { confirmsDelete = true }
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Delete this goal?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete goal", role: .destructive) {
                    CalmGoalStore.delete(progress.goal)
                    dismiss()
                }
            }
            .sheet(isPresented: $showsEdit) {
                CalmGoalEditor(goal: progress.goal, currentValues: currentValues)
            }
            .onAppear {
                measurements = CalmGoalStore.measurements(kind)
                if kind == .weight { CalmHealthWeight.sync(askingIfNeeded: false) }
            }
        }
    }

    private var trendChart: some View {
        let target = kind.toDisplay(progress.goal.target)
        return Chart {
            ForEach(progress.history) { point in
                LineMark(x: .value("Date", point.date), y: .value(kind.title, kind.toDisplay(point.value)))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(CalmHomePalette.line)
                PointMark(x: .value("Date", point.date), y: .value(kind.title, kind.toDisplay(point.value)))
                    .foregroundStyle(CalmHomePalette.line)
                    .symbolSize(18)
            }
            RuleMark(y: .value("Goal", target))
                .foregroundStyle(CalmHomePalette.high)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                .annotation(position: .top, alignment: .leading, spacing: 2) {
                    Text("Goal").font(.caption2).foregroundStyle(CalmHomePalette.high)
                }
        }
        .chartYScale(domain: .automatic(includesZero: false))
    }
}
