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
