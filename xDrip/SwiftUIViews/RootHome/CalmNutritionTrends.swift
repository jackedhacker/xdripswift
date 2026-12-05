//
//  CalmNutritionTrends.swift
//  xdrip
//
//  Fork: daily totals of calories, cholesterol, carbs and the rest from logged meals, shown as a
//  bar chart on the home screen.
//

import Charts
import SwiftUI

/// What was logged on one day.
struct CalmNutritionDay: Identifiable, Hashable {
    let date: Date
    var meals = 0
    var carbs = 0.0
    var calories: Double?
    var protein: Double?
    var fat: Double?
    var saturatedFat: Double?
    var cholesterol: Double?
    var sodium: Double?
    var fiber: Double?
    var sugar: Double?

    var id: Date { date }
}

enum CalmNutrient: String, CaseIterable, Identifiable {
    case calories, carbs, cholesterol, protein, fat, saturatedFat, sodium, fiber, sugar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .calories: return "Calories"
        case .carbs: return "Carbs"
        case .cholesterol: return "Cholesterol"
        case .protein: return "Protein"
        case .fat: return "Fat"
        case .saturatedFat: return "Sat. fat"
        case .sodium: return "Sodium"
        case .fiber: return "Fiber"
        case .sugar: return "Sugars"
        }
    }

    var unit: String {
        switch self {
        case .calories: return "kcal"
        case .cholesterol, .sodium: return "mg"
        default: return "g"
        }
    }

    /// The daily value used on US nutrition labels (based on 2,000 kcal), for a reference line.
    /// Total sugars have none.
    var dailyValue: Double? {
        switch self {
        case .calories: return 2000
        case .carbs: return 275
        case .cholesterol: return 300
        case .protein: return 50
        case .fat: return 78
        case .saturatedFat: return 20
        case .sodium: return 2300
        case .fiber: return 28
        case .sugar: return nil
        }
    }

    /// Fiber and protein are goals to reach; the rest are limits to stay under.
    var isGoal: Bool { self == .fiber || self == .protein }

    func value(_ day: CalmNutritionDay) -> Double? {
        switch self {
        case .calories: return day.calories
        case .carbs: return day.meals > 0 ? day.carbs : nil
        case .cholesterol: return day.cholesterol
        case .protein: return day.protein
        case .fat: return day.fat
        case .saturatedFat: return day.saturatedFat
        case .sodium: return day.sodium
        case .fiber: return day.fiber
        case .sugar: return day.sugar
        }
    }
}

/// The last 30 days of logged meals, oldest first.
struct CalmNutritionHistory: Equatable {
    let days: [CalmNutritionDay]

    var hasMeals: Bool { days.contains { $0.meals > 0 } }

    static func load(coreDataManager: CoreDataManager, now: Date = Date()) -> CalmNutritionHistory {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -29, to: today) else { return CalmNutritionHistory(days: []) }

        var byDay: [Date: CalmNutritionDay] = [:]
        for offset in 0..<30 {
            if let date = calendar.date(byAdding: .day, value: offset, to: first) { byDay[date] = CalmNutritionDay(date: date) }
        }

        let meals = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 3000, howOld: now.timeIntervalSince(first) + 60)
            .filter { !$0.treatmentdeleted && $0.treatmentType == .Carbs && $0.date >= first && $0.date <= now }

        func add(_ value: Double?, to total: inout Double?) {
            guard let value else { return }
            total = (total ?? 0) + value
        }

        for meal in meals {
            let day = calendar.startOfDay(for: meal.date)
            guard var totals = byDay[day] else { continue }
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
            byDay[day] = totals
        }
        return CalmNutritionHistory(days: byDay.values.sorted { $0.date < $1.date })
    }
}

/// Home screen card: one nutrient per day over 7, 14 or 30 days, with the average and the label's
/// daily value.
struct CalmNutritionCard: View {
    let history: CalmNutritionHistory

    @AppStorage("calmNutritionMetric") private var metricRaw = CalmNutrient.calories.rawValue
    @AppStorage("calmNutritionDays") private var days = 14

    private var metric: CalmNutrient { CalmNutrient(rawValue: metricRaw) ?? .calories }

    private var shownDays: [CalmNutritionDay] { Array(history.days.suffix(days)) }

    private var values: [(date: Date, value: Double)] {
        shownDays.compactMap { day in metric.value(day).map { (day.date, $0) } }
    }

    private var average: Double? {
        values.isEmpty ? nil : values.map(\.value).reduce(0, +) / Double(values.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nutrition")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Spacer()
                HStack(spacing: 2) {
                    ForEach([7, 14, 30], id: \.self) { option in
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) { days = option }
                        } label: {
                            Text("\(option)d")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(days == option ? Color.white : CalmHomePalette.secondaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(days == option ? CalmHomePalette.hero : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(CalmHomePalette.segmentTrack))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(CalmNutrient.allCases) { nutrient in
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) { metricRaw = nutrient.rawValue }
                        } label: {
                            Text(nutrient.title)
                                .font(.system(size: 14, weight: metric == nutrient ? .semibold : .regular))
                                .foregroundStyle(metric == nutrient ? CalmHomePalette.ink : CalmHomePalette.secondaryInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(metric == nutrient ? CalmHomePalette.steadyPill : CalmHomePalette.segmentTrack))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            headline

            Chart {
                ForEach(values, id: \.date) { item in
                    BarMark(
                        x: .value("Day", item.date, unit: .day),
                        y: .value(metric.title, item.value)
                    )
                    .foregroundStyle(barColor(item.value))
                    .cornerRadius(4)
                }
                if let average {
                    RuleMark(y: .value("Average", average))
                        .foregroundStyle(CalmHomePalette.ink.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                if let dailyValue = metric.dailyValue {
                    RuleMark(y: .value("Daily value", dailyValue))
                        .foregroundStyle(CalmHomePalette.high.opacity(0.8))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        .annotation(position: .top, alignment: .trailing, spacing: 2) {
                            Text("Daily value")
                                .font(.system(size: 10))
                                .foregroundStyle(CalmHomePalette.high)
                        }
                }
            }
            .chartXScale(domain: (shownDays.first?.date ?? Date()) ... (shownDays.last.map { Calendar.current.date(byAdding: .day, value: 1, to: $0.date) ?? $0.date } ?? Date()))
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: days <= 7 ? 1 : (days <= 14 ? 2 : 5))) { _ in
                    AxisValueLabel(format: days <= 7 ? .dateTime.weekday(.narrow) : .dateTime.day(), centered: true)
                        .font(.system(size: 11))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(CalmHomePalette.guide.opacity(0.4))
                    AxisValueLabel()
                        .font(.system(size: 11))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                }
            }
            .frame(height: 150)
            .overlay {
                if values.isEmpty {
                    Text(metric == .carbs ? "No meals logged in this period" : "No \(metric.title.lowercased()) estimates yet. Add a meal photo or description to see them.")
                        .font(.system(size: 13))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(CalmHomePalette.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
        )
    }

    @ViewBuilder
    private var headline: some View {
        if let average {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(average.formatted(.number.precision(.fractionLength(0))))
                        .font(.system(size: 30, weight: .regular, design: .serif))
                        .foregroundStyle(CalmHomePalette.ink)
                    Text("\(metric.unit) a day on average")
                        .font(.system(size: 14))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                }
                Text(summaryLine(average: average))
                    .font(.system(size: 12))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
        }
    }

    private func summaryLine(average: Double) -> String {
        var parts = ["\(values.count) of \(days) days with data"]
        if let dailyValue = metric.dailyValue {
            let percent = Int((average / dailyValue * 100).rounded())
            parts.append("\(percent)% of the daily value")
        }
        return parts.joined(separator: " · ")
    }

    /// Over the daily value is amber for limits; under it is amber for goals.
    private func barColor(_ value: Double) -> Color {
        guard let dailyValue = metric.dailyValue else { return CalmHomePalette.line }
        let concerning = metric.isGoal ? value < dailyValue * 0.5 : value > dailyValue
        return concerning ? CalmHomePalette.high : CalmHomePalette.line
    }
}

// MARK: - Last meal strip

/// The most recent meal and how glucose answered it, shown in place of IOB / COB for people who
/// don't log insulin.
struct CalmLastMeal: Equatable {
    struct Meal: Equatable {
        let snapshot: TreatmentSnapshot
        let title: String
        let carbs: Double
        let response: LogGlucoseResponse?

        static func == (lhs: Meal, rhs: Meal) -> Bool {
            lhs.snapshot.objectID == rhs.snapshot.objectID && lhs.title == rhs.title && lhs.carbs == rhs.carbs && lhs.response == rhs.response
        }
    }

    /// Latest meal in the last 24 hours.
    var meal: Meal?
    /// Insulin was logged in the last week, so the IOB / COB row stays.
    var usesInsulin = false

    static func load(coreDataManager: CoreDataManager, now: Date = Date()) -> CalmLastMeal {
        let treatments = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 1000, howOld: 7 * 24 * 3600)
            .filter { !$0.treatmentdeleted && $0.date <= now }

        var result = CalmLastMeal()
        result.usesInsulin = treatments.contains {
            [.Insulin, .BasalInjection, .Basal, .AutomaticBasal].contains($0.treatmentType)
        }

        guard let latest = treatments
            .filter({ $0.treatmentType == .Carbs && now.timeIntervalSince($0.date) <= 24 * 3600 && !MealNutritionStore.isDrink($0.objectID) })
            .max(by: { $0.date < $1.date }) else { return result }

        let readings = LogGlucoseResponse.readings(
            coreDataManager: coreDataManager,
            from: latest.date.addingTimeInterval(-30 * 60),
            to: min(now, latest.date.addingTimeInterval(LogGlucoseResponse.mealWindow))
        )
        result.meal = Meal(
            snapshot: TreatmentSnapshot(treatmentEntry: latest),
            title: LogEntryText.title(type: .Carbs, notes: latest.notes),
            carbs: latest.value,
            response: LogGlucoseResponse.compute(type: .Carbs, date: latest.date, value: latest.value, readings: readings, now: now)
        )
        return result
    }
}

struct CalmLastMealStrip: View {
    let lastMeal: CalmLastMeal
    let today: CalmTodayNutrition
    let openLog: (TreatmentEditorState) -> Void

    @State private var showsExplainer = false

    private func openMeal() {
        if let meal = lastMeal.meal { openLog(.edit(meal.snapshot)) } else { openLog(.addMeal) }
    }

    var body: some View {
        Button {
            showsExplainer = true
        } label: {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    if let meal = lastMeal.meal {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            label("LAST MEAL · \(agoText(meal.snapshot.date, now: context.date))")
                        }
                        Text(meal.carbs > 0 ? "\(meal.title) · \(Int(meal.carbs.rounded())) g" : meal.title)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let response = meal.response {
                            Text(response.text)
                                .font(.system(size: 13))
                                .foregroundStyle(color(response.tone))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        label("LAST MEAL")
                        Text("Nothing logged in the last day")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Tap for what goes here")
                            .font(.system(size: 13))
                            .foregroundStyle(CalmHomePalette.heroSecondary)
                    }
                }
                Spacer(minLength: 0)
                if today.meals > 0 {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("TODAY")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(1.2)
                            .foregroundStyle(CalmHomePalette.heroSecondary.opacity(0.75))
                        Text("\(Int(today.carbs.rounded())) g carbs")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                        if let calories = today.calories {
                            Text("\(Int(calories.rounded()).formatted()) kcal")
                                .font(.system(size: 13))
                                .foregroundStyle(CalmHomePalette.heroSecondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Explains this summary")
        .sheet(isPresented: $showsExplainer) {
            CalmLastMealExplainer(lastMeal: lastMeal, today: today) {
                showsExplainer = false
                // let the sheet finish closing before the editor opens
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openMeal() }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func label(_ text: String) -> some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(CalmHomePalette.heroSecondary.opacity(0.75))
    }

    private func agoText(_ date: Date, now: Date) -> String {
        let interval = now.timeIntervalSince(date)
        return interval < 60 ? "JUST NOW" : "\(interval.calmDurationText.uppercased()) AGO"
    }

    private func color(_ tone: LogGlucoseResponse.Tone) -> Color {
        switch tone {
        case .good: return CalmHomePalette.steadyPill
        case .high: return CalmHomePalette.highPill
        case .low: return CalmHomePalette.lowPill
        case .neutral: return CalmHomePalette.heroSecondary
        }
    }
}

/// What the last meal strip shows and why it replaced IOB / COB.
struct CalmLastMealExplainer: View {
    let lastMeal: CalmLastMeal
    let today: CalmTodayNutrition
    let openMeal: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let meal = lastMeal.meal {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(meal.title).font(.title3.weight(.semibold))
                            Text("\(meal.snapshot.date.formatted(date: .omitted, time: .shortened))\(meal.carbs > 0 ? " · \(Int(meal.carbs.rounded())) g carbs" : "")")
                                .foregroundStyle(.secondary)
                            if let response = meal.response {
                                Text(response.text).padding(.top, 2)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemBackground)))
                    }

                    item("fork.knife", "Last meal",
                         "Your most recent meal from the past 24 hours, and how long ago you ate it.")
                    item("chart.line.uptrend.xyaxis", "How your glucose answered",
                         "Compares your reading when you ate with the highest one in the 3 hours after. Green means you stayed in range, amber means you went above your high line, and red means you dipped below your low line afterwards. Until 3 hours have passed it reads \"So far\".")
                    item("sum", "Today",
                         "Carbs and calories from meals logged since midnight. Calories come from photo or description estimates, or numbers you typed in.")
                    item("syringe", "Why not IOB and COB?",
                         "Insulin on board and carbs on board help people who dose insulin. With no insulin logged in the past week, IOB stays at zero and COB is only a model of digestion, so this space shows your meals instead. It switches back on its own if you log insulin or connect a pump or loop.")
                }
                .padding(20)
            }
            .navigationTitle("About this summary")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button(action: openMeal) {
                    Text(lastMeal.meal.map { "Open \($0.title)" } ?? "Log a meal")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(CalmHomePalette.line)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(CalmHomePalette.line)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
