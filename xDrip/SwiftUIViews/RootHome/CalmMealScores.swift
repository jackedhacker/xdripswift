//
//  CalmMealScores.swift
//  xdrip
//
//  Fork: grades each meal by how glucose answered it, ranks repeated meals from gentlest to
//  biggest spike, and lets a past meal be logged again in one tap (name, carbs, nutrition and
//  photo copied).
//

import CoreData
import SwiftUI

// MARK: - Score

enum CalmMealGrade: Int, Comparable {
    case gentle, moderate, spiky

    static func < (lhs: CalmMealGrade, rhs: CalmMealGrade) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .gentle: return "Gentle"
        case .moderate: return "Moderate"
        case .spiky: return "Spike"
        }
    }

    var color: Color {
        switch self {
        case .gentle: return CalmHomePalette.line
        case .moderate: return CalmHomePalette.high
        case .spiky: return CalmHomePalette.low
        }
    }

    /// Under 30 mg/dL and never above the high line is gentle; under 60 with less than half an
    /// hour above is moderate; anything more is a spike.
    static func grade(rise: Double, minutesAboveHigh: Double) -> CalmMealGrade {
        if rise < 30 && minutesAboveHigh == 0 { return .gentle }
        if rise < 60 && minutesAboveHigh < 30 { return .moderate }
        return .spiky
    }
}

struct CalmMealScore: Equatable {
    /// Highest reading in the 3 hours after eating minus the reading when eating (mg/dL).
    let rise: Double
    let peak: Double
    let minutesAboveHigh: Double

    var grade: CalmMealGrade { .grade(rise: rise, minutesAboveHigh: minutesAboveHigh) }

    /// Needs a reading at the meal and most of the following 3 hours (at least 2 hours have passed).
    static func compute(date: Date, readings: [LogGlucoseResponse.Reading], high: Double, now: Date = Date()) -> CalmMealScore? {
        guard now.timeIntervalSince(date) >= 2 * 3600 else { return nil }
        let baseline = readings
            .filter { $0.date >= date - 20 * 60 && $0.date <= date + 5 * 60 }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        let window = readings.filter { $0.date > date && $0.date <= date + 3 * 3600 }.sorted { $0.date < $1.date }
        guard let baseline, window.count >= 12, let peak = window.map(\.value).max() else { return nil }
        var above: TimeInterval = 0
        for (index, reading) in window.enumerated() where reading.value > high {
            let next = index + 1 < window.count ? window[index + 1].date : reading.date + 5 * 60
            above += min(next.timeIntervalSince(reading.date), 15 * 60)
        }
        return CalmMealScore(rise: max(peak - baseline.value, 0), peak: peak, minutesAboveHigh: above / 60)
    }
}

// MARK: - Library of past meals

struct CalmPastMeal: Identifiable {
    let snapshot: TreatmentSnapshot
    let name: String
    let carbs: Double
    let nutrition: MealNutrition?
    let score: CalmMealScore?

    var isDrink: Bool { nutrition?.isDrink == true }

    var id: NSManagedObjectID { snapshot.objectID }
    var date: Date { snapshot.date }
}

enum CalmMealtime: String, CaseIterable, Identifiable {
    case all, breakfast, lunch, dinner, snack

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .breakfast: return "Breakfast"
        case .lunch: return "Lunch"
        case .dinner: return "Dinner"
        case .snack: return "Snacks"
        }
    }

    static func of(_ date: Date) -> CalmMealtime {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = Double(components.hour ?? 0) + Double(components.minute ?? 0) / 60
        switch hour {
        case 4..<10.5: return .breakfast
        case 11..<14.5: return .lunch
        case 17..<21.5: return .dinner
        default: return .snack
        }
    }
}

/// Every logged meal with the same name, newest first.
struct CalmMealGroup: Identifiable {
    let meals: [CalmPastMeal]

    var id: String { meals.first?.name.lowercased() ?? "" }
    var name: String { meals.first?.name ?? "Meal" }
    var latest: CalmPastMeal { meals[0] }
    var count: Int { meals.count }
    var isDrink: Bool { latest.isDrink }

    /// The newest one that has nutrition, else the newest; it's what "log again" copies.
    var template: CalmPastMeal { meals.first { $0.nutrition != nil } ?? latest }

    func scored(in mealtime: CalmMealtime, since: Date) -> [CalmMealScore] {
        meals.filter { $0.date >= since && (mealtime == .all || CalmMealtime.of($0.date) == mealtime) }.compactMap(\.score)
    }
}

struct CalmMealLibrary {
    let groups: [CalmMealGroup]

    static let empty = CalmMealLibrary(groups: [])

    /// Named meals from the last `days`; with readings, each gets a score.
    static func load(coreDataManager: CoreDataManager, readings: [LogGlucoseResponse.Reading]?, days: Int = 60, now: Date = Date()) -> CalmMealLibrary {
        let high = UserDefaults.standard.highMarkValue
        let entries = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 1500, howOld: Double(days) * 24 * 3600)
            .filter { !$0.treatmentdeleted && $0.treatmentType == .Carbs && $0.date <= now }
            .sorted { $0.date > $1.date }

        var order: [String] = []
        var byName: [String: [CalmPastMeal]] = [:]
        for entry in entries {
            guard let name = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            let key = name.lowercased()
            let window = readings.map { all in all.filter { $0.date >= entry.date - 30 * 60 && $0.date <= entry.date + 3 * 3600 } }
            let meal = CalmPastMeal(
                snapshot: TreatmentSnapshot(treatmentEntry: entry),
                name: name,
                carbs: entry.value,
                nutrition: MealNutritionStore.nutrition(for: entry.objectID),
                score: window.flatMap { CalmMealScore.compute(date: entry.date, readings: $0, high: high, now: now) }
            )
            if byName[key] == nil { order.append(key) }
            byName[key, default: []].append(meal)
        }
        return CalmMealLibrary(groups: order.compactMap { byName[$0].map(CalmMealGroup.init) })
    }

    /// Ranked groups for a mealtime over the last `days`, with their average score.
    func ranked(_ mealtime: CalmMealtime, days: Int = 30, now: Date = Date()) -> [(group: CalmMealGroup, rise: Double, grade: CalmMealGrade, count: Int)] {
        let since = now.addingTimeInterval(-Double(days) * 24 * 3600)
        return groups.compactMap { group in
            let scores = group.scored(in: mealtime, since: since)
            guard !scores.isEmpty else { return nil }
            let rise = scores.map(\.rise).reduce(0, +) / Double(scores.count)
            let above = scores.map(\.minutesAboveHigh).reduce(0, +) / Double(scores.count)
            return (group, rise, CalmMealGrade.grade(rise: rise, minutesAboveHigh: above), scores.count)
        }
        .sorted { $0.rise < $1.rise }
    }

    var scoredMealCount: Int { ranked(.all).map(\.count).reduce(0, +) }
}

// MARK: - Home card

struct CalmMealScoresCard: View {
    let library: CalmMealLibrary
    var impact = CalmFoodImpactReport.empty
    let openLog: (TreatmentEditorState) -> Void
    var openImpact: () -> Void = {}

    @AppStorage("calmMealScoresShowsSpikes") private var showsSpikes = false
    @AppStorage("calmMealScoresMealtime") private var mealtimeRaw = CalmMealtime.all.rawValue
    @State private var showsAbout = false

    private var mealtime: CalmMealtime { CalmMealtime(rawValue: mealtimeRaw) ?? .all }
    private var isMgDl: Bool { UserDefaults.standard.bloodGlucoseUnitIsMgDl }

    var body: some View {
        let ranked = library.ranked(mealtime)
        let rows = Array((showsSpikes ? ranked.reversed() : ranked).prefix(5))
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Meal scores")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Button { showsAbout = true } label: {
                    Image(systemName: "info.circle").font(.system(size: 15)).foregroundStyle(CalmHomePalette.secondaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("How meals are scored")
                Spacer()
            }

            HStack(spacing: 2) {
                segment("Gentlest", selected: !showsSpikes) { showsSpikes = false }
                segment("Biggest spikes", selected: showsSpikes) { showsSpikes = true }
            }
            .padding(2)
            .background(Capsule().fill(CalmHomePalette.segmentTrack))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(CalmMealtime.allCases) { option in
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) { mealtimeRaw = option.rawValue }
                        } label: {
                            Text(option.title)
                                .font(.system(size: 14, weight: mealtime == option ? .semibold : .regular))
                                .foregroundStyle(mealtime == option ? CalmHomePalette.hero : CalmHomePalette.secondaryInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(mealtime == option ? CalmHomePalette.steadyPill : CalmHomePalette.segmentTrack))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if rows.isEmpty {
                Text("No scored \(mealtime == .all ? "meals" : mealtime.title.lowercased()) in the last 30 days. Meals with a name get a score once 2 hours of readings follow them.")
                    .font(.system(size: 13))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 8) {
                    ForEach(rows, id: \.group.id) { row in
                        mealRow(row.group, rise: row.rise, grade: row.grade, count: row.count)
                    }
                }
            }
            Text("Last 30 days · average rise in the 3 hours after eating")
                .font(.system(size: 12))
                .foregroundStyle(CalmHomePalette.secondaryInk)

            Button(action: openImpact) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lightbulb")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.line)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("What affects you most")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(CalmHomePalette.ink)
                        Text(impact.insights.first?.text ?? (impact.raisers.first.map { "\($0.name) raises you the most so far." } ?? "Foods, drinks and patterns from everything you've logged."))
                            .font(.system(size: 13))
                            .foregroundStyle(CalmHomePalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CalmHomePalette.sageTile))
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(CalmHomePalette.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
        )
        .alert("How meals are scored", isPresented: $showsAbout) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Each named meal is scored by its rise: the highest reading in the 3 hours after eating, compared with your reading when you ate.\n\nGentle: rose less than \(threshold(30)) and stayed under your high line.\nModerate: rose less than \(threshold(60)) with under 30 minutes above it.\nSpike: anything more.\n\nMeals with the same name are averaged. Tap one to open it, or ↻ to log it again.")
        }
    }

    private func threshold(_ mgDl: Double) -> String {
        "\(LogGlucoseResponse.formatDelta(mgDl)) \(isMgDl ? "mg/dL" : "mmol/L")"
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) { action() }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Color.white : CalmHomePalette.secondaryInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? CalmHomePalette.hero : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private func mealRow(_ group: CalmMealGroup, rise: Double, grade: CalmMealGrade, count: Int) -> some View {
        HStack(spacing: 12) {
            Button { openLog(.edit(group.latest.snapshot)) } label: {
                HStack(spacing: 12) {
                    VStack(spacing: 1) {
                        Text("+\(LogGlucoseResponse.formatDelta(rise))")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                        Text(grade.title)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(grade.color)
                    .frame(width: 62, height: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(grade.color.opacity(0.13)))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(CalmHomePalette.ink)
                            .lineLimit(1)
                        Text(detail(group, count: count))
                            .font(.system(size: 12))
                            .foregroundStyle(CalmHomePalette.secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { openLog(.addMealLike(group.template.snapshot)) } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.line)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(CalmHomePalette.sageTile))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Log \(group.name) again")
        }
    }

    private func detail(_ group: CalmMealGroup, count: Int) -> String {
        var parts: [String] = []
        if count > 1 { parts.append("\(count) times") }
        if group.template.carbs > 0 { parts.append("\(Int(group.template.carbs.rounded())) g carbs") }
        if let kcal = group.template.nutrition?.calories { parts.append("\(Int(kcal.rounded())) kcal") }
        parts.append("last \(group.latest.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))")
        return parts.joined(separator: " · ")
    }
}

// MARK: - "Have it again" in the meal form

struct CalmHaveItAgainSection: View {
    let groups: [CalmMealGroup]
    let pick: (CalmPastMeal) -> Void

    var body: some View {
        Section {
            ForEach(groups.prefix(5)) { group in
                Button { pick(group.template) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(group.isDrink ? LogEntryKind.drink.tint : LogEntryKind.meal.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name).foregroundStyle(.primary).lineLimit(1)
                            Text(detail(group)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let grade = group.meals.compactMap(\.score).first?.grade {
                            Text(grade.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(grade.color)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Have it again")
        } footer: {
            Text("Copies the name, carbs, nutrition and photo. The time is now unless you change it.")
        }
    }

    private func detail(_ group: CalmMealGroup) -> String {
        var parts: [String] = []
        if group.template.carbs > 0 { parts.append("\(Int(group.template.carbs.rounded())) g") }
        if let kcal = group.template.nutrition?.calories { parts.append("\(Int(kcal.rounded())) kcal") }
        if group.count > 1 { parts.append("\(group.count)×") }
        parts.append(group.latest.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
        return parts.joined(separator: " · ")
    }
}
