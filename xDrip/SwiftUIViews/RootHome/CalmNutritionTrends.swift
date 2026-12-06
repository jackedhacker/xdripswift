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

/// Daily targets for each nutrient. A food goal from the Goals card wins; otherwise the person's own
/// target, or the US label daily value (50 g for sugars, the added-sugar value).
enum CalmNutritionTargets {
    private static let key = "calmNutritionTargets"
    static let didChangeNotification = Notification.Name("CalmNutritionTargets.didChange")

    /// Rows in the order they're shown.
    static let order: [CalmNutrient] = [.calories, .carbs, .sugar, .fiber, .protein, .fat, .saturatedFat, .sodium, .cholesterol]

    static func defaultTarget(_ nutrient: CalmNutrient) -> Double { nutrient.dailyValue ?? 50 }

    private static var stored: [String: Double] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
    }

    static func goal(_ nutrient: CalmNutrient) -> CalmGoal? {
        guard let kind = CalmGoalKind(rawValue: nutrient.rawValue) else { return nil }
        return CalmGoalStore.goals.first { $0.kind == kind }
    }

    static func target(_ nutrient: CalmNutrient) -> Double {
        goal(nutrient)?.target ?? stored[nutrient.rawValue] ?? defaultTarget(nutrient)
    }

    static func set(_ value: Double?, for nutrient: CalmNutrient) {
        var all = stored
        all[nutrient.rawValue] = value
        UserDefaults.standard.set(all, forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

/// Home screen card: every nutrient against its daily target, for today or as a daily average.
/// Tapping a nutrient shows its days as bars.
struct CalmNutritionCard: View {
    let history: CalmNutritionHistory

    /// 1 means today.
    @AppStorage("calmNutritionPeriod") private var days = 1
    @State private var expanded: CalmNutrient?
    @State private var showsTargets = false
    @State private var targetsRevision = 0

    private var today: CalmNutritionDay? { history.days.last }

    /// Today's total, or the average over the days that have data.
    private func amount(_ nutrient: CalmNutrient) -> Double? {
        if days == 1 { return today.flatMap { nutrient.value($0) } }
        let values = history.days.suffix(days).compactMap { nutrient.value($0) }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private var daysWithData: Int { history.days.suffix(days).filter { $0.meals > 0 }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nutrition")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Spacer()
                Button { showsTargets = true } label: {
                    Label("Targets", systemImage: "target")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.line)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 2) {
                ForEach([1, 7, 14, 30], id: \.self) { option in
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { days = option }
                    } label: {
                        Text(option == 1 ? "Today" : "\(option)d")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(days == option ? Color.white : CalmHomePalette.secondaryInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(days == option ? CalmHomePalette.hero : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(CalmHomePalette.segmentTrack))

            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(CalmHomePalette.secondaryInk)

            VStack(spacing: 12) {
                ForEach(CalmNutritionTargets.order) { nutrient in
                    row(nutrient)
                }
            }
            .id(targetsRevision)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(CalmHomePalette.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
        )
        .sheet(isPresented: $showsTargets) { CalmNutritionTargetsView() }
        .onReceive(NotificationCenter.default.publisher(for: CalmNutritionTargets.didChangeNotification)) { _ in targetsRevision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: CalmGoalStore.didChangeNotification)) { _ in targetsRevision += 1 }
    }

    private var subtitle: String {
        if days == 1 {
            let meals = today?.meals ?? 0
            return meals == 0 ? "Nothing logged yet today" : "So far today · \(meals) \(meals == 1 ? "entry" : "entries")"
        }
        return "Daily average · \(daysWithData) of \(days) days logged"
    }

    private func row(_ nutrient: CalmNutrient) -> some View {
        let target = CalmNutritionTargets.target(nutrient)
        let value = amount(nutrient)
        let fraction = value.map { $0 / max(target, 1) } ?? 0
        let isOpen = expanded == nutrient
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { expanded = isOpen ? nil : nutrient }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(nutrient.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(CalmHomePalette.ink)
                        Spacer(minLength: 6)
                        Text(value.map { Self.number($0) } ?? "–")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(CalmHomePalette.ink)
                            .monospacedDigit()
                        Text("/ \(Self.number(target)) \(nutrient.unit)")
                            .font(.system(size: 13))
                            .foregroundStyle(CalmHomePalette.secondaryInk)
                            .monospacedDigit()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(CalmHomePalette.secondaryInk)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(CalmHomePalette.segmentTrack)
                            Capsule()
                                .fill(color(nutrient, fraction: fraction))
                                .frame(width: geometry.size.width * min(max(fraction, 0), 1))
                        }
                    }
                    .frame(height: 7)
                    Text(status(nutrient, value: value, target: target))
                        .font(.system(size: 11))
                        .foregroundStyle(statusColor(nutrient, fraction: fraction, hasValue: value != nil))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                chart(nutrient, target: target)
                    .transition(.opacity)
            }
        }
    }

    private static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    /// Fiber and protein fill toward a goal; the rest are limits that turn amber past the target.
    private func color(_ nutrient: CalmNutrient, fraction: Double) -> Color {
        if nutrient.isGoal { return fraction >= 1 ? CalmHomePalette.steadyPill : CalmHomePalette.line }
        return fraction > 1 ? CalmHomePalette.high : CalmHomePalette.line
    }

    private func statusColor(_ nutrient: CalmNutrient, fraction: Double, hasValue: Bool) -> Color {
        guard hasValue, !nutrient.isGoal, fraction > 1 else { return CalmHomePalette.secondaryInk }
        return CalmHomePalette.high
    }

    private func status(_ nutrient: CalmNutrient, value: Double?, target: Double) -> String {
        let source = CalmNutritionTargets.goal(nutrient) != nil ? " · your goal" : ""
        guard let value else { return "No estimate yet\(source)" }
        let gap = target - value
        let unit = nutrient.unit
        if nutrient.isGoal {
            return (gap <= 0 ? "Target reached" : "\(Self.number(gap)) \(unit) to go") + source
        }
        return (gap >= 0 ? "\(Self.number(gap)) \(unit) left" : "\(Self.number(-gap)) \(unit) over") + source
    }

    /// The nutrient per day, with the target as a dashed line. Today shows the last 7 days.
    private func chart(_ nutrient: CalmNutrient, target: Double) -> some View {
        let span = days == 1 ? 7 : days
        let shown = Array(history.days.suffix(span))
        let values = shown.compactMap { day in nutrient.value(day).map { (date: day.date, value: $0) } }
        return Chart {
            ForEach(values, id: \.date) { item in
                BarMark(x: .value("Day", item.date, unit: .day), y: .value(nutrient.title, item.value))
                    .foregroundStyle(color(nutrient, fraction: item.value / max(target, 1)))
                    .cornerRadius(4)
            }
            RuleMark(y: .value("Target", target))
                .foregroundStyle(CalmHomePalette.high.opacity(0.8))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
        }
        .chartXScale(domain: (shown.first?.date ?? Date()) ... (shown.last.map { Calendar.current.date(byAdding: .day, value: 1, to: $0.date) ?? $0.date } ?? Date()))
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: span <= 7 ? 1 : (span <= 14 ? 2 : 5))) { _ in
                AxisValueLabel(format: span <= 7 ? .dateTime.weekday(.narrow) : .dateTime.day(), centered: true)
                    .font(.system(size: 11))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(CalmHomePalette.guide.opacity(0.4))
                AxisValueLabel().font(.system(size: 11)).foregroundStyle(CalmHomePalette.secondaryInk)
            }
        }
        .frame(height: 120)
        .padding(.top, 4)
        .overlay {
            if values.isEmpty {
                Text("No \(nutrient.title.lowercased()) estimates in this period")
                    .font(.system(size: 12))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
        }
    }
}

/// Set a daily target for each nutrient.
struct CalmNutritionTargetsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var texts: [CalmNutrient: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(CalmNutritionTargets.order) { nutrient in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(nutrient.title)
                                Text(nutrient.isGoal ? "Aim to reach" : "Aim to stay under")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let goal = CalmNutritionTargets.goal(nutrient) {
                                Text("\(goal.target.formatted(.number.precision(.fractionLength(0)))) \(nutrient.unit)")
                                    .foregroundStyle(.secondary)
                                Text("Goal").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            } else {
                                TextField("\(Int(CalmNutritionTargets.defaultTarget(nutrient)))", text: binding(nutrient))
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 80)
                                Text(nutrient.unit).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                            }
                        }
                    }
                } footer: {
                    Text("Starting values are the daily values on US nutrition labels, with 50 g for sugars. A food goal on the Goals card sets that target instead.")
                }
                Section {
                    Button("Reset to label values") {
                        for nutrient in CalmNutritionTargets.order { texts[nutrient] = "" }
                    }
                }
            }
            .navigationTitle("Daily targets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        for nutrient in CalmNutritionTargets.order where CalmNutritionTargets.goal(nutrient) == nil {
                            let value = Double((texts[nutrient] ?? "").trimmingCharacters(in: .whitespaces))
                            CalmNutritionTargets.set(value.flatMap { $0 > 0 ? $0 : nil }, for: nutrient)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                for nutrient in CalmNutritionTargets.order {
                    let target = CalmNutritionTargets.target(nutrient)
                    texts[nutrient] = target == CalmNutritionTargets.defaultTarget(nutrient) ? "" : String(Int(target.rounded()))
                }
            }
        }
    }

    private func binding(_ nutrient: CalmNutrient) -> Binding<String> {
        Binding(get: { texts[nutrient] ?? "" }, set: { texts[nutrient] = $0.filter(\.isNumber) })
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
