//
//  CalmHomeView.swift
//  xdrip
//
//  Fork: a calmer, card-based iPhone home layout. It reuses the classic home screen's state
//  (glucose, chart data, statistics, sensor) and only changes presentation. The classic layout
//  stays available via Settings > Home Screen > "Calm Home Layout".
//

import Charts
import SwiftUI

// MARK: - Palette

enum CalmHomePalette {
    // Kelex: icy crystal and deep space blue, with the yellow sun as the warm accent.
    // Page surfaces and text follow light or dark appearance (see CalmAppearance).
    static let background = dynamic(light: (0.955, 0.968, 0.985), dark: (0.035, 0.055, 0.11))
    static let card = dynamic(light: (1, 1, 1), dark: (0.07, 0.10, 0.18))
    static let ink = dynamic(light: (0.06, 0.11, 0.22), dark: (0.90, 0.94, 0.99))
    static let secondaryInk = dynamic(light: (0.36, 0.42, 0.53), dark: (0.60, 0.67, 0.78))
    static let line = dynamic(light: (0.13, 0.42, 0.78), dark: (0.45, 0.72, 0.98))
    static let band = dynamic(light: (0.89, 0.93, 0.98), dark: (0.09, 0.15, 0.26))
    static let guide = dynamic(light: (0.70, 0.76, 0.85), dark: (0.30, 0.38, 0.50))
    /// Icy tile (named for the original sage).
    static let sageTile = dynamic(light: (0.90, 0.94, 0.99), dark: (0.10, 0.16, 0.27))
    /// Pale sun-gold tile.
    static let sandTile = dynamic(light: (0.98, 0.95, 0.87), dark: (0.20, 0.17, 0.10))
    static let segmentTrack = dynamic(light: (0.92, 0.94, 0.97), dark: (0.10, 0.14, 0.22))
    static let border = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.08) : UIColor(red: 0.06, green: 0.11, blue: 0.22, alpha: 0.09) })
    /// Red sun.
    static let low = dynamic(light: (0.80, 0.24, 0.24), dark: (0.95, 0.45, 0.42))
    /// Yellow sun.
    static let high = dynamic(light: (0.85, 0.58, 0.08), dark: (0.98, 0.74, 0.30))
    static let workout = dynamic(light: (0.45, 0.33, 0.82), dark: (0.66, 0.56, 0.98))

    // The hero cards look the same in both appearances: deep space blue with crystal light.
    static let hero = Color(red: 0.05, green: 0.13, blue: 0.30)
    static let heroSecondary = Color(red: 0.78, green: 0.89, blue: 0.99)
    static let heroLines = Color(red: 0.40, green: 0.62, blue: 0.90)
    static let steadyPill = Color(red: 0.72, green: 0.91, blue: 0.99)
    static let lowPill = Color(red: 0.99, green: 0.70, blue: 0.68)
    static let highPill = Color(red: 1.0, green: 0.85, blue: 0.48)

    private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

private struct CalmWindowColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme = .light
}

extension EnvironmentValues {
    /// The window's appearance, passed down past views that force dark, so the calm screens can
    /// follow the Appearance setting.
    var calmWindowColorScheme: ColorScheme {
        get { self[CalmWindowColorSchemeKey.self] }
        set { self[CalmWindowColorSchemeKey.self] = newValue }
    }
}

/// Fork: light, dark, or following the iPhone. Applied to each window; Automatic leaves the
/// window unspecified so iOS's own setting comes through. The classic layout stays light, as the
/// app always was.
enum CalmAppearance: String, CaseIterable {
    case automatic, light, dark

    static let defaultsKey = "calmAppearance"

    static var current: CalmAppearance {
        CalmAppearance(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .automatic
    }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    static var windowStyle: UIUserInterfaceStyle {
        if UserDefaults.standard.useClassicHomeLayout { return .light }
        switch current {
        case .light: return .light
        case .dark: return .dark
        case .automatic: return .unspecified
        }
    }

    static func apply() {
        let style = windowStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

// MARK: - Activity items

/// One row in the meals & workouts card, built from a treatment entry.
struct CalmHomeActivityItem: Identifiable {
    let id: String
    let date: Date
    let title: String
    let subtitle: String
    let systemImage: String
    let snapshot: TreatmentSnapshot
    let response: LogGlucoseResponse?

    /// Loads the most recent meals and workouts from the last 48 hours, with how glucose moved
    /// after each one.
    static func load(coreDataManager: CoreDataManager, limit: Int = 5) -> [CalmHomeActivityItem] {
        let accessor = TreatmentEntryAccessor(coreDataManager: coreDataManager)
        let entries = accessor.getLatestTreatments(limit: 200, howOld: 60 * 60 * 48)
            .filter { !$0.treatmentdeleted && $0.treatmentType.isMealOrWorkout }
            .prefix(limit)

        guard let first = entries.map(\.date).min(), let last = entries.map(\.date).max() else { return [] }
        let range = LogGlucoseResponse.readingsRange(forEntriesFrom: first, to: last)
        let readings = LogGlucoseResponse.readings(coreDataManager: coreDataManager, from: range.from, to: range.to)

        return entries.map { entry in
            CalmHomeActivityItem(
                id: entry.id + "\(entry.date.timeIntervalSince1970)",
                date: entry.date,
                title: LogEntryText.title(type: entry.treatmentType, notes: entry.notes),
                subtitle: LogEntryText.amount(type: entry.treatmentType, value: entry.value) ?? "",
                systemImage: entry.treatmentType == .Carbs && MealNutritionStore.isDrink(entry.objectID) ? LogEntryKind.drink.systemImage : makeSystemImage(for: entry.treatmentType),
                snapshot: TreatmentSnapshot(treatmentEntry: entry),
                response: LogGlucoseResponse.compute(type: entry.treatmentType, date: entry.date, value: entry.value, readings: readings)
            )
        }
    }

    private static func makeSystemImage(for type: TreatmentType) -> String {
        switch type {
        case .Insulin, .BasalInjection:
            return "syringe"
        case .Carbs:
            return "fork.knife"
        case .Exercise:
            return "figure.run"
        case .BgCheck:
            return "drop"
        case .SiteChange:
            return "bandage"
        case .SensorStart:
            return "sensor.tag.radiowaves.forward"
        case .PumpBatteryChange:
            return "battery.100"
        case .Note:
            return "note.text"
        case .Basal, .AutomaticBasal:
            return "waveform.path"
        }
    }
}

// MARK: - Week summary

/// A meal or workout shown as a small icon on the home trend chart.
struct CalmChartMarker: Identifiable {
    let id: String
    let date: Date
    let isMeal: Bool
    let title: String
    let amount: String?
    let response: LogGlucoseResponse?
    /// Workouts only: how long it lasted, so the chart can show the whole stretch.
    var durationMinutes: Double? = nil
    /// For opening the entry when its dot is tapped.
    var snapshot: TreatmentSnapshot? = nil
    var isDrink = false

    var symbol: String { isMeal ? (isDrink ? LogEntryKind.drink.systemImage : "fork.knife") : "figure.run" }

    var endDate: Date? {
        guard let durationMinutes, durationMinutes > 0 else { return nil }
        return date.addingTimeInterval(durationMinutes * 60)
    }

    static func load(coreDataManager: CoreDataManager) -> [CalmChartMarker] {
        let entries = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 500, howOld: 60 * 60 * 24 * 7)
            .filter { !$0.treatmentdeleted && $0.treatmentType.isMealOrWorkout }
        guard let first = entries.map(\.date).min(), let last = entries.map(\.date).max() else { return [] }
        let range = LogGlucoseResponse.readingsRange(forEntriesFrom: first, to: last)
        let readings = LogGlucoseResponse.readings(coreDataManager: coreDataManager, from: range.from, to: range.to)

        return entries.map {
            CalmChartMarker(
                id: $0.id + "\($0.date.timeIntervalSince1970)",
                date: $0.date,
                isMeal: $0.treatmentType == .Carbs,
                title: LogEntryText.title(type: $0.treatmentType, notes: $0.notes),
                amount: LogEntryText.amount(type: $0.treatmentType, value: $0.value),
                response: LogGlucoseResponse.compute(type: $0.treatmentType, date: $0.date, value: $0.value, readings: readings),
                durationMinutes: $0.treatmentType == .Exercise ? $0.value : nil,
                snapshot: TreatmentSnapshot(treatmentEntry: $0),
                isDrink: $0.treatmentType == .Carbs && MealNutritionStore.isDrink($0.objectID)
            )
        }
    }
}

/// A clear rise in the last day with no meal or workout logged near it, so the home screen can
/// ask what happened.
struct CalmSpikePrompt: Equatable {
    /// Where the rise began (the low point before it).
    let riseStart: Date
    let peakDate: Date
    let riseMgDl: Double

    static let minimumRiseMgDl: Double = 40
    private static let lookBack: TimeInterval = 90 * 60
    private static let dismissedKey = "calmSpikePromptDismissed"

    static func find(coreDataManager: CoreDataManager, markers: [CalmChartMarker], now: Date = Date()) -> CalmSpikePrompt? {
        let readings = LogGlucoseResponse.readings(coreDataManager: coreDataManager, from: now.addingTimeInterval(-24 * 3600), to: now)
        let dismissed = (UserDefaults.standard.array(forKey: dismissedKey) as? [Double] ?? []).map { Date(timeIntervalSince1970: $0) }

        var spikes: [CalmSpikePrompt] = []
        var floorDate = Date.distantPast
        var i = 0
        while i < readings.count {
            let reading = readings[i]
            let windowStart = max(reading.date.addingTimeInterval(-lookBack), floorDate)
            let low = readings[..<i].filter { $0.date >= windowStart }.min { $0.value < $1.value }
            guard let low, reading.value - low.value >= minimumRiseMgDl else {
                i += 1
                continue
            }
            // follow the rise up to its highest point in the next 90 minutes
            var peakIndex = i
            var j = i + 1
            while j < readings.count, readings[j].date.timeIntervalSince(reading.date) <= lookBack {
                if readings[j].value > readings[peakIndex].value { peakIndex = j }
                j += 1
            }
            let peak = readings[peakIndex]
            spikes.append(CalmSpikePrompt(riseStart: low.date, peakDate: peak.date, riseMgDl: peak.value - low.value))
            floorDate = peak.date
            // move past this spike before looking for the next one
            i = peakIndex + 1
            while i < readings.count, readings[i].date.timeIntervalSince(peak.date) < 45 * 60 { i += 1 }
        }

        return spikes.reversed().first { spike in
            let explained = markers.contains { marker in
                if marker.date >= spike.riseStart.addingTimeInterval(-lookBack) && marker.date <= spike.peakDate { return true }
                if let end = marker.endDate, spike.riseStart >= marker.date, spike.riseStart <= end.addingTimeInterval(30 * 60) { return true }
                return false
            }
            let wasDismissed = dismissed.contains { abs($0.timeIntervalSince(spike.riseStart)) < 45 * 60 }
            return !explained && !wasDismissed
        }
    }

    /// "Nothing" was the answer: don't ask about this spike again.
    static func dismiss(_ spike: CalmSpikePrompt) {
        let cutoff = Date().addingTimeInterval(-3 * 24 * 3600).timeIntervalSince1970
        var stored = (UserDefaults.standard.array(forKey: dismissedKey) as? [Double] ?? []).filter { $0 > cutoff }
        stored.append(spike.riseStart.timeIntervalSince1970)
        UserDefaults.standard.set(stored, forKey: dismissedKey)
    }
}

/// What was eaten today, summed from the Log: carbs from every meal, and calories, protein and
/// fat where a meal has them (from a photo estimate or typed in).
struct CalmTodayNutrition: Equatable {
    var meals = 0
    var carbs = 0.0
    var calories: Double?
    var protein: Double?
    var fat: Double?

    static func load(coreDataManager: CoreDataManager, now: Date = Date()) -> CalmTodayNutrition {
        let startOfDay = Calendar.current.startOfDay(for: now)
        let meals = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 200, howOld: now.timeIntervalSince(startOfDay) + 60)
            .filter { !$0.treatmentdeleted && $0.treatmentType == .Carbs && $0.date >= startOfDay && $0.date <= now }
        var result = CalmTodayNutrition(meals: meals.count)
        for meal in meals {
            result.carbs += meal.value
            guard let nutrition = MealNutritionStore.nutrition(for: meal.objectID) else { continue }
            if let calories = nutrition.calories { result.calories = (result.calories ?? 0) + calories }
            if let protein = nutrition.protein { result.protein = (result.protein ?? 0) + protein }
            if let fat = nutrition.fat { result.fat = (result.fat ?? 0) + fat }
        }
        return result
    }
}

/// Time in range for one calendar day, for the home screen's "Last 7 days" strip.
struct CalmDaySummary: Identifiable {
    let date: Date
    let inRangePercentage: Double
    let sampleCount: Int

    var id: Date { date }

    /// Builds one summary per calendar day for the last `days` days (today included), using the
    /// same time-in-range limits as the home statistics tile. Days without readings keep a zero
    /// sample count so the strip can show them as empty rather than as 0%.
    static func load(coreDataManager: CoreDataManager, days: Int = 7) -> [CalmDaySummary] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let firstDay = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [] }

        let readings = BgReadingsAccessor(coreDataManager: coreDataManager).getLatestBgReadings(
            limit: nil,
            fromDate: firstDay,
            forSensor: nil,
            ignoreRawData: true,
            ignoreCalculatedValue: false
        )

        let rangeType = UserDefaults.standard.timeInRangeType
        let low = rangeType.lowerLimitInMgDl
        let high = rangeType.higherLimitInMgDl

        var totals: [Date: (inRange: Int, count: Int)] = [:]
        for reading in readings where reading.calculatedValue > 0 {
            let day = calendar.startOfDay(for: reading.timeStamp)
            var entry = totals[day] ?? (0, 0)
            entry.count += 1
            if reading.calculatedValue >= low && reading.calculatedValue <= high { entry.inRange += 1 }
            totals[day] = entry
        }

        return (0..<days).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: firstDay) else { return nil }
            let entry = totals[day] ?? (0, 0)
            let percentage = entry.count > 0 ? Double(entry.inRange) / Double(entry.count) * 100 : 0
            return CalmDaySummary(date: day, inRangePercentage: percentage, sampleCount: entry.count)
        }
    }
}

// MARK: - Home view

struct CalmHomeView<Banner: View, Therapy: View>: View {

    let glucose: RootHomeGlucoseState
    let chartState: GlucoseChartState
    @Binding var selectedRange: RootHomeChartRange
    let statistics: RootHomeStatisticsState
    let statisticsDays: Int
    let showsStatistics: Bool
    let sensor: RootHomeSensorState
    let showsSensor: Bool
    let dataSourceTitle: String
    let activity: [CalmHomeActivityItem]
    let markers: [CalmChartMarker]
    let week: [CalmDaySummary]
    let isScreenLocked: Bool
    let snoozeSystemImage: String
    let actions: RootHomeActions
    let openLog: (TreatmentEditorState) -> Void
    var spike: CalmSpikePrompt? = nil
    var dismissSpike: () -> Void = {}
    /// Moving through time on the chart (see `GlucoseChartScrollCoordinator`).
    var panChart: (CGFloat, Date, CGFloat) -> Void = { _, _, _ in }
    var endPanChart: (CGFloat, CGFloat, CGFloat) -> Void = { _, _, _ in }
    var jumpToNow: () -> Void = {}
    /// Scrolls the chart so this time is in view.
    var showChartAt: (Date) -> Void = { _ in }
    var excursions: CalmExcursionSummary? = nil
    var today = CalmTodayNutrition()
    var nutrition: CalmNutritionHistory? = nil
    var goals: [CalmGoalProgress] = []
    var mealLibrary = CalmMealLibrary.empty
    var foodImpact = CalmFoodImpactReport.empty
    var openFoodImpact: () -> Void = {}
    var goalValues: [CalmGoalKind: Double] = [:]
    /// Opens the chat, optionally with a question to ask straight away.
    var openCoach: (String?) -> Void = { _ in }
    @Binding var excursionDays: Int
    @ViewBuilder let banner: () -> Banner
    @ViewBuilder let therapy: () -> Therapy

    private let isMgDl = UserDefaults.standard.bloodGlucoseUnitIsMgDl
    @State private var appeared = false
    /// Reading tapped on the chart.
    @State private var selectedChartDate: Date?
    @State private var showsExcursionList = false
    /// Time double-tapped on the chart, waiting for "meal or workout?".
    @State private var logAtDate: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header.calmEntrance(0, appeared)
                titleBlock.calmEntrance(1, appeared)
                banner()
                heroCard.calmEntrance(2, appeared)
                therapy()
                trendCard.calmEntrance(3, appeared).id(Self.trendCardID)
                if let spike { spikeCard(spike).transition(.opacity.combined(with: .move(edge: .top))) }
                if showsStatistics { statTiles.calmEntrance(4, appeared) }
                if week.contains(where: { $0.sampleCount > 0 }) { weekStrip.calmEntrance(4, appeared) }
                CalmGoalsCard(progress: goals, currentValues: goalValues, askCoach: { openCoach($0) }).calmEntrance(4, appeared)
                if let excursions, excursions.hasEnoughData {
                    excursionCard(excursions, showOnChart: { date in
                        showChartAt(date)
                        withAnimation(.easeInOut(duration: 0.35)) { scroller.scrollTo(Self.trendCardID, anchor: .top) }
                    })
                    .calmEntrance(4, appeared)
                }
                if let nutrition, nutrition.hasMeals { CalmNutritionCard(history: nutrition).calmEntrance(5, appeared) }
                if !mealLibrary.groups.isEmpty { CalmMealScoresCard(library: mealLibrary, impact: foodImpact, openLog: openLog, openImpact: openFoodImpact).calmEntrance(5, appeared) }
                if showsSensor && !sensor.title.isEmpty { sensorCard.calmEntrance(5, appeared) }
                activityLog.calmEntrance(6, appeared)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            // room for the floating Log button
            .padding(.bottom, 96)
        }
        .scrollIndicators(.hidden)
        .background(CalmHomePalette.background.ignoresSafeArea())
        .overlay(alignment: .bottomTrailing) {
            // Quick Log from anywhere on the page
            Button { openLog(.add) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(Circle().fill(CalmHomePalette.hero))
                    .overlay(Circle().strokeBorder(CalmHomePalette.heroLines.opacity(0.6), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 20)
            .padding(.bottom, 16)
            .accessibilityLabel("Log a meal, drink or workout")
        }
        .onAppear { appeared = true }
        }
    }

    private static var trendCardID: String { "calmTrendCard" }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            // tapping Kelex opens Ask Kelex
            Button { openCoach(nil) } label: {
                KelexAvatar(size: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ask Kelex")
            Text("Kelex")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(CalmHomePalette.ink)

            Spacer()

            pillButton(systemImage: "sparkles", label: "Ask Kelex", action: { openCoach(nil) })
            pillButton(systemImage: snoozeSystemImage, label: Texts_HomeView.snoozeButton, action: actions.showSnooze)
            pillButton(systemImage: isScreenLocked ? "lock.fill" : "lock", label: isScreenLocked ? Texts_HomeView.unlockButton : Texts_HomeView.lockButton, action: actions.toggleScreenLock)

            Menu {
                Button { actions.showBgReadings() } label: { Label("BG Readings", systemImage: "drop") }
                Button { actions.showSensorManagement() } label: { Label("Sensor", systemImage: "sensor.tag.radiowaves.forward") }
                Button { actions.showCalibration() } label: { Label(Texts_HomeView.calibrationButton, systemImage: "scope") }
                Button { actions.showBgAdjustments() } label: { Label("BG Adjustments", systemImage: "dial.medium") }
                Button { actions.keepScreenAwake() } label: { Label("Keep Screen Awake", systemImage: "sun.max") }
                Button { actions.showHideItems() } label: { Label(Texts_HomeView.showHideItemsTitle, systemImage: "slider.horizontal.3") }
            } label: {
                pillLabel(systemImage: "ellipsis")
            }
            .accessibilityLabel("More")
        }
    }

    private func pillButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(systemImage: systemImage) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func pillLabel(systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(CalmHomePalette.ink)
            .frame(width: 38, height: 38)
            .background(Circle().strokeBorder(CalmHomePalette.border, lineWidth: 1))
            .contentShape(Circle())
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                .font(.system(size: 13, weight: .semibold))
                .kerning(1.6)
                .foregroundStyle(CalmHomePalette.secondaryInk)
            Text("Your glucose")
                .font(.system(size: 38, weight: .regular, design: .serif))
                .foregroundStyle(CalmHomePalette.ink)
        }
    }

    // MARK: Hero

    private var reading: CalmReading {
        CalmReading(valueText: glucose.valueText, isMgDl: isMgDl)
    }

    private var heroCard: some View {
        let reading = reading
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(heroGradient(for: reading))
                .animation(.easeInOut(duration: 0.8), value: rangeState(for: reading))

            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: reduceMotion)) { context in
                CalmCrystalField(shimmer: reduceMotion ? 0.35 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 7) / 7)
            }
                .frame(width: 170)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                Text("LATEST READING")
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(1.6)
                    .foregroundStyle(CalmHomePalette.heroSecondary)

                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text(reading.number)
                        .calmNumericTransition()
                        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: reading.number)
                        .font(.system(size: 84, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .strikethrough(glucose.valueHasStrikethrough, color: .white.opacity(0.7))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(isMgDl ? Texts_Common.mgdl : Texts_Common.mmol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(CalmHomePalette.heroSecondary)
                }

                HStack(spacing: 10) {
                    if let trend = reading.trend {
                        HStack(spacing: 6) {
                            Text(trend.arrow).font(.system(size: 16, weight: .bold))
                            Text(trend.word).font(.system(size: 16, weight: .semibold))
                        }
                        .foregroundStyle(CalmHomePalette.hero)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(pillColor(for: reading)))
                    }

                    Text(ageAndDelta)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(CalmHomePalette.steadyPill)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(24)
        }
        .frame(minHeight: 200)
        .accessibilityElement(children: .combine)
    }

    private enum RangeState { case low, inRange, high }

    private func rangeState(for reading: CalmReading) -> RangeState {
        guard let mgdl = reading.valueInMgDl else { return .inRange }
        if mgdl < UserDefaults.standard.lowMarkValue { return .low }
        if mgdl > UserDefaults.standard.highMarkValue { return .high }
        return .inRange
    }

    /// The hero card shifts from deep green toward warm tones when out of range.
    private func heroGradient(for reading: CalmReading) -> LinearGradient {
        let colors: [Color]
        switch rangeState(for: reading) {
        case .inRange:
            colors = [Color(red: 0.10, green: 0.27, blue: 0.52), CalmHomePalette.hero]
        case .high:
            // the yellow sun
            colors = [Color(red: 0.50, green: 0.36, blue: 0.10), Color(red: 0.16, green: 0.14, blue: 0.20)]
        case .low:
            // the red sun
            colors = [Color(red: 0.55, green: 0.16, blue: 0.18), Color(red: 0.18, green: 0.08, blue: 0.16)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func pillColor(for reading: CalmReading) -> Color {
        guard let mgdl = reading.valueInMgDl else { return CalmHomePalette.steadyPill }
        if mgdl < UserDefaults.standard.lowMarkValue { return CalmHomePalette.lowPill }
        if mgdl > UserDefaults.standard.highMarkValue { return CalmHomePalette.highPill }
        return CalmHomePalette.steadyPill
    }

    private var ageAndDelta: String {
        var parts: [String] = []
        let age = [glucose.minutesText, glucose.minutesAgoText].filter { !$0.isEmpty }.joined(separator: " ")
        if !age.isEmpty { parts.append(age) }
        if !glucose.deltaText.isEmpty { parts.append(glucose.deltaText) }
        return parts.joined(separator: " · ")
    }

    // MARK: Trend card

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Glucose trend")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Spacer()
                Text(isMgDl ? Texts_Common.mgdl : Texts_Common.mmol)
                    .font(.system(size: 15))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }

            rangePicker

            CalmTrendChart(
                chartState: chartState,
                isMgDl: isMgDl,
                markers: markers,
                selectedDate: $selectedChartDate,
                onPan: panChart,
                onPanEnded: endPanChart,
                onOpenMarker: { marker in
                    if let snapshot = marker.snapshot { openLog(.edit(snapshot)) }
                },
                onDoubleTap: { date in
                    // snap to 5 minutes, never in the future
                    logAtDate = min(Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 300).rounded() * 300), Date())
                }
            )
                .frame(height: 200)
                .confirmationDialog(
                    logAtDate.map { "Log at \($0.formatted(date: .omitted, time: .shortened))" } ?? "",
                    isPresented: Binding(get: { logAtDate != nil }, set: { if !$0 { logAtDate = nil } }),
                    titleVisibility: .visible,
                    presenting: logAtDate
                ) { date in
                    Button("Meal") { openLog(.addMealAt(date)) }
                    Button("Drink") { openLog(.addDrinkAt(date)) }
                    Button("Workout") { openLog(.addWorkoutAt(date)) }
                    Button("Cancel", role: .cancel) {}
                }
                .overlay(alignment: .topLeading) {
                    if !isChartLive {
                        Button {
                            selectedChartDate = nil
                            jumpToNow()
                        } label: {
                            HStack(spacing: 4) {
                                Text("Now")
                                Image(systemName: "arrow.right.to.line")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(CalmHomePalette.hero))
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: isChartLive)

            if let selectedChartDate {
                chartSelectionRow(selectedChartDate)
            } else {
                HStack {
                    Button(action: actions.showStatistics) {
                        HStack(spacing: 4) {
                            Text("See trends")
                            Image(systemName: "arrow.right")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.line)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text(isChartLive ? "Double-tap to log" : chartWindowText)
                        .font(.system(size: 13))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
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

    // MARK: Highs & lows

    private func excursionCard(_ summary: CalmExcursionSummary, showOnChart: @escaping (Date) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Highs & lows")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Spacer()
                HStack(spacing: 2) {
                    ForEach([7, 14], id: \.self) { days in
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) { excursionDays = days }
                        } label: {
                            Text("\(days)d")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(excursionDays == days ? Color.white : CalmHomePalette.secondaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(excursionDays == days ? CalmHomePalette.hero : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(CalmHomePalette.segmentTrack))
            }

            if let lowest = summary.lowest, let highest = summary.highest {
                extremesRange(lowest: lowest, highest: highest, summary: summary, showOnChart: showOnChart)
            }

            HStack(alignment: .top, spacing: 12) {
                excursionColumn(title: "Highs", totals: summary.highs, color: CalmHomePalette.high, tile: CalmHomePalette.sandTile, days: summary.days)
                excursionColumn(title: "Lows", totals: summary.lows, color: CalmHomePalette.low, tile: CalmHomePalette.lowPill.opacity(0.35), days: summary.days)
            }
            // both tiles take the height of the taller one
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("When they happen")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                hourStrip(summary.highs.byHour, color: CalmHomePalette.high)
                hourStrip(summary.lows.byHour, color: CalmHomePalette.low)
                HStack {
                    ForEach(["12a", "6a", "12p", "6p"], id: \.self) { label in
                        Text(label)
                            .font(.system(size: 11))
                            .foregroundStyle(CalmHomePalette.secondaryInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            if !summary.episodes.isEmpty {
                Button { showsExcursionList = true } label: {
                    HStack(spacing: 4) {
                        Text("See each one")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.line)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(CalmHomePalette.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
        )
        .sheet(isPresented: $showsExcursionList) {
            CalmExcursionListView(summary: summary, isMgDl: isMgDl)
        }
    }

    private func excursionColumn(title: String, totals: CalmExcursionTotals, color: Color, tile: Color, days: Int) -> some View {
        let change = totals.count - totals.previousCount
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.ink)
            }
            Text("\(totals.count)")
                .font(.system(size: 34, weight: .regular, design: .serif))
                .foregroundStyle(CalmHomePalette.ink)
                .calmNumericTransition()
            if totals.count > 0 {
                Text("avg \(totals.averageDuration.calmDurationText)")
                    .font(.system(size: 13))
                    .foregroundStyle(CalmHomePalette.ink)
                Text("longest \(totals.longestDuration.calmDurationText)")
                    .font(.system(size: 13))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            } else {
                Text("none in \(days) days")
                    .font(.system(size: 13))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
            Text("\(totals.percentOfTime.formatted(.number.precision(.fractionLength(1))))% of time")
                .font(.system(size: 13))
                .foregroundStyle(CalmHomePalette.secondaryInk)
            if totals.previousCount > 0 || totals.count > 0 {
                // fewer is better for both
                Text(change == 0 ? "same as previous \(days)d" : "\(change < 0 ? "↓" : "↑") \(abs(change)) vs previous \(days)d")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(change <= 0 ? CalmHomePalette.line : CalmHomePalette.high)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tile))
    }

    /// Like a stock's 52-week range: the lowest and highest reading of the period on one bar, with
    /// the target range shaded and a mark for the latest reading. Tapping an end shows it on the chart.
    private func extremesRange(lowest: CalmExtreme, highest: CalmExtreme, summary: CalmExcursionSummary, showOnChart: @escaping (Date) -> Void) -> some View {
        let lowMgDl = UserDefaults.standard.lowMarkValue
        let highMgDl = UserDefaults.standard.highMarkValue
        let span = max(highest.valueMgDl - lowest.valueMgDl, 1)
        let fraction: (Double) -> CGFloat = { CGFloat(min(max(($0 - lowest.valueMgDl) / span, 0), 1)) }
        let latest = chartState.bgReadingValues.last

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(summary.days)-day range")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                Spacer()
            }

            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(CalmHomePalette.segmentTrack).frame(height: 8)
                    // target range
                    Capsule()
                        .fill(CalmHomePalette.band)
                        .overlay(Capsule().strokeBorder(CalmHomePalette.line.opacity(0.35), lineWidth: 1))
                        .frame(width: max((fraction(highMgDl) - fraction(lowMgDl)) * width, 4), height: 8)
                        .offset(x: fraction(lowMgDl) * width)
                    Circle().fill(CalmHomePalette.low).frame(width: 10, height: 10).offset(x: -1)
                    Circle().fill(CalmHomePalette.high).frame(width: 10, height: 10).offset(x: width - 9)
                    if let latest {
                        Capsule()
                            .fill(CalmHomePalette.hero)
                            .frame(width: 3, height: 16)
                            .offset(x: fraction(latest) * width - 1.5)
                    }
                }
                .frame(height: 16)
            }
            .frame(height: 16)

            HStack(alignment: .top) {
                extremeLabel(title: "Lowest", extreme: lowest, previous: summary.previousLowest, lowerIsBetter: false, alignment: .leading, showOnChart: showOnChart)
                Spacer()
                extremeLabel(title: "Highest", extreme: highest, previous: summary.previousHighest, lowerIsBetter: true, alignment: .trailing, showOnChart: showOnChart)
            }
        }
    }

    private func extremeLabel(title: String, extreme: CalmExtreme, previous: CalmExtreme?, lowerIsBetter: Bool, alignment: HorizontalAlignment, showOnChart: @escaping (Date) -> Void) -> some View {
        let value = isMgDl ? extreme.valueMgDl : extreme.valueMgDl * ConstantsBloodGlucose.mgDlToMmoll
        let digits = isMgDl ? 0 : 1
        return Button { showOnChart(extreme.date) } label: {
            VStack(alignment: alignment, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                Text(value.formatted(.number.precision(.fractionLength(digits))))
                    .font(.system(size: 22, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                Text(extreme.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .font(.system(size: 12))
                    .foregroundStyle(CalmHomePalette.line)
                if let previous {
                    let change = extreme.valueMgDl - previous.valueMgDl
                    let changeShown = abs(isMgDl ? change : change * ConstantsBloodGlucose.mgDlToMmoll)
                    let better = lowerIsBetter ? change < 0 : change > 0
                    Text(abs(change) < 1 ? "same as before" : "\(change < 0 ? "↓" : "↑") \(changeShown.formatted(.number.precision(.fractionLength(digits)))) vs previous")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(abs(change) < 1 ? CalmHomePalette.secondaryInk : (better ? CalmHomePalette.line : CalmHomePalette.high))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this reading on the chart")
    }

    /// 24 cells, one per hour, darker where more episodes started.
    private func hourStrip(_ counts: [Int], color: Color) -> some View {
        let maximum = max(counts.max() ?? 0, 1)
        return HStack(spacing: 2) {
            ForEach(0..<24, id: \.self) { hour in
                let count = counts.indices.contains(hour) ? counts[hour] : 0
                RoundedRectangle(cornerRadius: 2)
                    .fill(count == 0 ? CalmHomePalette.segmentTrack : color.opacity(0.25 + 0.75 * Double(count) / Double(maximum)))
                    .frame(height: 14)
            }
        }
    }

    private var isChartLive: Bool { chartState.endDate.timeIntervalSinceNow > -90 }

    /// "Yesterday 2:00 – 5:00 PM" while scrolled back.
    private var chartWindowText: String {
        let start = chartState.startDate
        let end = chartState.endDate
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(end) {
            day = "Today"
        } else if calendar.isDateInYesterday(end) {
            day = "Yesterday"
        } else {
            day = end.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return "\(day) \(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }

    /// Under the chart once a reading is tapped: its value and time, and log buttons for that time.
    private func chartSelectionRow(_ date: Date) -> some View {
        let reading = zip(chartState.bgReadingDates, chartState.bgReadingValues)
            .min { abs($0.0.timeIntervalSince(date)) < abs($1.0.timeIntervalSince(date)) }
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if let reading {
                    let value = isMgDl ? reading.1 : reading.1 * ConstantsBloodGlucose.mgDlToMmoll
                    Text(value.formatted(.number.precision(.fractionLength(isMgDl ? 0 : 1))))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.ink)
                }
                Text(Calendar.current.isDateInToday(date)
                     ? date.formatted(date: .omitted, time: .shortened)
                     : date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .font(.system(size: 12))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
            Spacer(minLength: 4)
            Text("Double-tap to log here")
                .font(.system(size: 13))
                .foregroundStyle(CalmHomePalette.secondaryInk)
            Button {
                withAnimation(.easeOut(duration: 0.15)) { selectedChartDate = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear selection")
        }
    }

    private func spikeCard(_ spike: CalmSpikePrompt) -> some View {
        let rise = isMgDl ? spike.riseMgDl : spike.riseMgDl * ConstantsBloodGlucose.mgDlToMmoll
        let riseText = rise.formatted(.number.precision(.fractionLength(isMgDl ? 0 : 1)))
        let day = Calendar.current.isDateInToday(spike.riseStart) ? "" : "yesterday "
        let time = spike.riseStart.formatted(date: .omitted, time: .shortened)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(CalmHomePalette.ink)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(CalmHomePalette.highPill))
                Text("Looks like there was a spike")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.ink)
            }
            Text("Glucose rose \(riseText) \(isMgDl ? Texts_Common.mgdl : Texts_Common.mmol) from about \(day)\(time). Was there a meal or activity?")
                .font(.system(size: 15))
                .foregroundStyle(CalmHomePalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                spikeButton("Meal", systemImage: "fork.knife") { openLog(.addMealAt(spike.riseStart)) }
                spikeButton("Drink", systemImage: LogEntryKind.drink.systemImage) { openLog(.addDrinkAt(spike.riseStart)) }
                spikeButton("Workout", systemImage: "figure.run") { openLog(.addWorkoutAt(spike.riseStart)) }
            }
            Button("Nothing to log") { withAnimation(.easeOut(duration: 0.2)) { dismissSpike() } }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(CalmHomePalette.secondaryInk)
                .buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(CalmHomePalette.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
        )
    }

    private func spikeButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(CalmHomePalette.ink)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Capsule().fill(CalmHomePalette.sageTile))
        }
        .buttonStyle(.plain)
    }

    private var rangePicker: some View {
        HStack(spacing: 4) {
            ForEach(RootHomeChartRange.allCases, id: \.self) { range in
                let isSelected = range == selectedRange
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { selectedRange = range }
                } label: {
                    Text("\(Int(range.rawValue)) hr")
                        .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(CalmHomePalette.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? CalmHomePalette.card : Color.clear)
                                .shadow(color: .black.opacity(isSelected ? 0.08 : 0), radius: 3, y: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(CalmHomePalette.segmentTrack))
    }

    // MARK: Stats

    private var statTiles: some View {
        HStack(spacing: 12) {
            statTile(title: "Average glucose", value: stripUnit(statistics.average.value), suffix: isMgDl ? Texts_Common.mgdl : Texts_Common.mmol, fill: CalmHomePalette.sageTile, action: actions.showStatistics)
            statTile(title: timeInRangeTitle, value: statistics.inRange.value, suffix: rangeSuffix, fill: CalmHomePalette.sandTile, action: cycleTimeInRange)
                .accessibilityHint("Switches between standard, tight and your own range")
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                ForEach(RootHomeStatisticsPeriod.options, id: \.self) { days in
                    Button(RootHomeStatisticsPeriod.title(for: days)) { actions.statisticsDaysChanged(days) }
                }
            } label: {
                Text(RootHomeStatisticsPeriod.title(for: statisticsDays))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(CalmHomePalette.card.opacity(0.85)))
            }
            .offset(y: -12)
            .padding(.trailing, 8)
        }
    }

    /// Tapping the tile cycles standard (70–180), tight (70–140) and the user's alert range, so
    /// the title names the active one; otherwise the percentage appears to change by itself.
    private var timeInRangeTitle: String {
        switch UserDefaults.standard.timeInRangeType {
        case .standardRange: return "Time in range"
        case .tightRange: return "Time in tight range"
        case .userDefinedRange: return "Time in your range"
        }
    }

    private func cycleTimeInRange() {
        UISelectionFeedbackGenerator().selectionChanged()
        actions.cycleStatisticsType()
    }

    private var rangeSuffix: String {
        let low = statistics.lowLimitText
        let high = statistics.highLimitText
        guard !low.isEmpty, !high.isEmpty else { return "" }
        return "· \(stripUnit(low))–\(stripUnit(high))"
    }

    /// Statistics values may carry the unit already; the tile shows it separately.
    private func stripUnit(_ text: String) -> String {
        text.replacingOccurrences(of: Texts_Common.mgdl, with: "")
            .replacingOccurrences(of: Texts_Common.mmol, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private func statTile(title: String, value: String, suffix: String, fill: Color, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(CalmHomePalette.ink.opacity(0.85))
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(CalmHomePalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(suffix)
                    .font(.system(size: 14))
                    .foregroundStyle(CalmHomePalette.ink.opacity(0.8))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(fill))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    // MARK: Week

    private var weekStrip: some View {
        Button(action: actions.showStatistics) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Last 7 days")
                        .font(.system(size: 22, weight: .regular, design: .serif))
                        .foregroundStyle(CalmHomePalette.ink)
                    Spacer()
                    HStack(spacing: 4) {
                        Text("Time in range")
                        Image(systemName: "chevron.right")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(week) { day in
                        weekBar(day)
                    }
                }
            }
            .padding(20)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(CalmHomePalette.card)
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Last 7 days time in range. Opens statistics.")
    }

    private func weekBar(_ day: CalmDaySummary) -> some View {
        let hasData = day.sampleCount > 0
        let fraction = hasData ? max(day.inRangePercentage / 100, 0.04) : 0
        let isToday = Calendar.current.isDateInToday(day.date)

        return VStack(spacing: 6) {
            Text(hasData ? "\(Int(day.inRangePercentage.rounded()))" : "–")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(CalmHomePalette.ink.opacity(hasData ? 0.9 : 0.4))
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CalmHomePalette.segmentTrack)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(weekBarColor(day.inRangePercentage))
                        .frame(height: geometry.size.height * fraction)
                }
            }
            .frame(height: 64)

            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                .font(.system(size: 12, weight: isToday ? .bold : .regular))
                .foregroundStyle(isToday ? CalmHomePalette.ink : CalmHomePalette.secondaryInk)
        }
        .frame(maxWidth: .infinity)
    }

    /// Green at or above the common 70% daily target, amber between 50 and 70, coral below.
    private func weekBarColor(_ percentage: Double) -> Color {
        if percentage >= 70 { return CalmHomePalette.line }
        if percentage >= 50 { return CalmHomePalette.highPill }
        return CalmHomePalette.lowPill
    }

    // MARK: Sensor

    private var sensorCard: some View {
        Button(action: actions.showSensorManagement) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "sensor.tag.radiowaves.forward")
                        .foregroundStyle(CalmHomePalette.line)
                    Text(sensor.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.ink)
                        .lineLimit(1)
                    Spacer()
                    Text([sensor.currentAge, sensor.maxAge].filter { !$0.isEmpty }.joined(separator: " / "))
                        .font(.system(size: 14))
                        .monospacedDigit()
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(CalmHomePalette.segmentTrack)
                        Capsule().fill(CalmHomePalette.line)
                            .frame(width: proxy.size.width * min(max(sensor.progress, 0), 1))
                    }
                }
                .frame(height: 6)
                if !dataSourceTitle.isEmpty {
                    Text(dataSourceTitle)
                        .font(.system(size: 13))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                        .lineLimit(1)
                }
            }
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(CalmHomePalette.card)
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(CalmHomePalette.border, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Activity

    /// Today's totals: carbs from every meal, plus calories, protein and fat where known.
    private var todayTotals: some View {
        var tiles: [(String, String, String)] = [("Carbs", today.carbs.formatted(.number.precision(.fractionLength(0))), "g")]
        if let calories = today.calories { tiles.append(("Calories", calories.formatted(.number.precision(.fractionLength(0))), "kcal")) }
        if let protein = today.protein { tiles.append(("Protein", protein.formatted(.number.precision(.fractionLength(0))), "g")) }
        if let fat = today.fat { tiles.append(("Fat", fat.formatted(.number.precision(.fractionLength(0))), "g")) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Today · \(today.meals) \(today.meals == 1 ? "meal" : "meals")")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CalmHomePalette.secondaryInk)
            HStack(spacing: 8) {
                ForEach(tiles, id: \.0) { tile in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tile.0)
                            .font(.system(size: 12))
                            .foregroundStyle(CalmHomePalette.secondaryInk)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(tile.1)
                                .font(.system(size: 20, weight: .regular, design: .serif))
                                .foregroundStyle(CalmHomePalette.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(tile.2)
                                .font(.system(size: 11))
                                .foregroundStyle(CalmHomePalette.secondaryInk)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(CalmHomePalette.sandTile))
                }
            }
        }
    }

    private var activityLog: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Meals & workouts")
                    .font(.system(size: 28, weight: .regular, design: .serif))
                    .foregroundStyle(CalmHomePalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Button { openLog(.add) } label: {
                    Label("Log", systemImage: "plus")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(CalmHomePalette.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().strokeBorder(CalmHomePalette.border, lineWidth: 1))
                }
            }
            .padding(.bottom, 8)

            if today.meals > 0 {
                todayTotals.padding(.bottom, 10)
            }

            if activity.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Log a meal, drink or workout to see how it moves your glucose.")
                        .font(.system(size: 15))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                    HStack(spacing: 10) {
                        quickLogButton("Meal", systemImage: "fork.knife") { openLog(.addMeal) }
                        quickLogButton("Drink", systemImage: LogEntryKind.drink.systemImage) { openLog(.addDrink) }
                        quickLogButton("Workout", systemImage: "figure.run") { openLog(.addWorkout) }
                    }
                }
                .padding(.vertical, 8)
            } else {
                ForEach(activity) { item in
                    Button { openLog(.edit(item.snapshot)) } label: { activityRow(item) }
                        .buttonStyle(.plain)
                    if item.id != activity.last?.id {
                        Divider().overlay(CalmHomePalette.border)
                    }
                }
                Button(action: actions.showTreatments) {
                    HStack(spacing: 4) {
                        Text("See full log")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CalmHomePalette.line)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
        }
        .padding(.top, 6)
    }

    private func quickLogButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CalmHomePalette.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CalmHomePalette.sageTile))
        }
        .buttonStyle(.plain)
    }

    private func activityRow(_ item: CalmHomeActivityItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(item.snapshot.treatmentType == .Carbs ? CalmHomePalette.sandTile : CalmHomePalette.sageTile)
                .frame(width: 50, height: 50)
                .overlay(Image(systemName: item.systemImage).font(.system(size: 19)).foregroundStyle(CalmHomePalette.ink))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(activityTime(item.date))
                        .font(.system(size: 15))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                }
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(CalmHomePalette.secondaryInk)
                        .lineLimit(1)
                }
                if let response = item.response {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(response.tone.calmColor).frame(width: 7, height: 7)
                        Text(response.text)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(CalmHomePalette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func activityTime(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

// MARK: - Reading parsing

/// Splits the home screen's formatted value ("112 →") into number and trend.
struct CalmReading {
    struct Trend {
        let arrow: String
        let word: String
    }

    let number: String
    let trend: Trend?
    let valueInMgDl: Double?

    init(valueText: String, isMgDl: Bool) {
        let parts = valueText.split(separator: " ", maxSplits: 1).map(String.init)
        number = parts.first ?? valueText

        if parts.count > 1 {
            let arrow = parts[1].trimmingCharacters(in: .whitespaces)
            trend = Trend(arrow: arrow, word: Self.word(for: arrow))
        } else {
            trend = nil
        }

        if let value = Double(number.replacingOccurrences(of: ",", with: ".")) {
            valueInMgDl = isMgDl ? value : value * ConstantsBloodGlucose.mmollToMgdl
        } else {
            valueInMgDl = nil
        }
    }

    private static func word(for arrow: String) -> String {
        switch arrow {
        case "\u{2191}\u{2191}": return "Rising fast"
        case "\u{2191}": return "Rising"
        case "\u{2197}": return "Rising slowly"
        case "\u{2192}": return "Steady"
        case "\u{2198}": return "Falling slowly"
        case "\u{2193}": return "Falling"
        case "\u{2193}\u{2193}": return "Falling fast"
        default: return ""
        }
    }
}

// MARK: - Decoration

/// Kryptonian crystals rising from the bottom edge of the hero card, with a slow band of light
/// passing across them.
struct CalmCrystalField: View {
    /// 0...1, position of the light sweeping across.
    var shimmer: Double

    private struct Shard {
        let x: CGFloat, width: CGFloat, height: CGFloat, lean: CGFloat
    }

    private static let shards: [Shard] = [
        Shard(x: 0.16, width: 0.16, height: 0.42, lean: -0.05),
        Shard(x: 0.34, width: 0.20, height: 0.78, lean: 0.02),
        Shard(x: 0.52, width: 0.17, height: 0.58, lean: 0.06),
        Shard(x: 0.68, width: 0.22, height: 0.96, lean: -0.03),
        Shard(x: 0.86, width: 0.18, height: 0.70, lean: 0.05),
        Shard(x: 1.00, width: 0.16, height: 0.50, lean: -0.04),
    ]

    var body: some View {
        Canvas { context, size in
            let light = CalmHomePalette.heroSecondary
            for (index, shard) in Self.shards.enumerated() {
                let w = shard.width * size.width
                let h = shard.height * size.height
                let baseX = shard.x * size.width
                let topX = baseX + shard.lean * size.width
                let bottom = size.height + 4
                var path = Path()
                path.move(to: CGPoint(x: topX, y: bottom - h))
                path.addLine(to: CGPoint(x: topX + w * 0.5, y: bottom - h + w * 0.7))
                path.addLine(to: CGPoint(x: baseX + w * 0.42, y: bottom))
                path.addLine(to: CGPoint(x: baseX - w * 0.42, y: bottom))
                path.addLine(to: CGPoint(x: topX - w * 0.5, y: bottom - h + w * 0.7))
                path.closeSubpath()

                // light passes over each crystal in turn
                let position = Double(index) / Double(Self.shards.count - 1)
                let distance = abs(position - (shimmer * 1.6 - 0.3))
                let glow = max(0, 1 - distance * 3.2)

                context.fill(path, with: .linearGradient(
                    Gradient(colors: [light.opacity(0.20 + 0.25 * glow), light.opacity(0.03)]),
                    startPoint: CGPoint(x: topX, y: bottom - h),
                    endPoint: CGPoint(x: baseX, y: bottom)
                ))
                context.stroke(path, with: .color(CalmHomePalette.heroLines.opacity(0.55 + 0.35 * glow)), lineWidth: 1)
                // the centre ridge
                var ridge = Path()
                ridge.move(to: CGPoint(x: topX, y: bottom - h))
                ridge.addLine(to: CGPoint(x: baseX, y: bottom))
                context.stroke(ridge, with: .color(light.opacity(0.18 + 0.3 * glow)), lineWidth: 0.8)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Stacked wavy lines used as the hero card's texture.
struct CalmWaves: Shape {
    /// 0...1, scrolls the waves vertically by one full period for a slow drift.
    var phase: Double = 0

    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = 14
        let spacing = rect.width / CGFloat(count)
        let amplitude = spacing * 1.6
        for i in 0..<count {
            let x = CGFloat(i) * spacing + spacing / 2
            let period = rect.height / 2
            let start = rect.minY - period - 10 + CGFloat(phase) * period
            path.move(to: CGPoint(x: x, y: start))
            var y = start
            var flip = false
            let step = rect.height / 4
            while y < rect.maxY + 10 {
                let next = y + step
                let control = CGPoint(x: x + (flip ? -amplitude : amplitude), y: y + step / 2)
                path.addQuadCurve(to: CGPoint(x: x, y: next), control: control)
                y = next
                flip.toggle()
            }
        }
        return path
    }
}

// MARK: - Trend chart

/// Smooth glucose line inside a shaded target band, with touch-to-explore.
struct CalmTrendChart: View {
    let chartState: GlucoseChartState
    let isMgDl: Bool
    var markers: [CalmChartMarker] = []
    /// Tapped point, kept after the finger lifts so the card can offer to log there.
    @Binding var selectedDate: Date?
    /// Sideways drag moves through time: translation, time of the update, plot width.
    var onPan: ((CGFloat, Date, CGFloat) -> Void)? = nil
    /// Drag released: translation, velocity, plot width.
    var onPanEnded: ((CGFloat, CGFloat, CGFloat) -> Void)? = nil
    /// Tap on a meal or workout dot: open that entry.
    var onOpenMarker: ((CalmChartMarker) -> Void)? = nil
    /// Double tap: the time under the finger, to log a meal or workout there.
    var onDoubleTap: ((Date) -> Void)? = nil

    @State private var selectedMarkerID: String?
    /// Set when a drag starts: on the line it moves the focus dot, elsewhere it moves the chart.
    @State private var dragMovesDot = false

    /// How close to the line (in points) a drag has to start to move the dot instead of the chart.
    private static let lineGrabDistance: CGFloat = 30

    /// The right edge is now (not scrolled back).
    private var isLive: Bool { chartState.endDate.timeIntervalSinceNow > -90 }

    private struct Point: Identifiable {
        let id: Int
        let date: Date
        let value: Double
    }

    private var lowMgDl: Double { UserDefaults.standard.lowMarkValue }
    private var highMgDl: Double { UserDefaults.standard.highMarkValue }

    private func display(_ mgdl: Double) -> Double {
        isMgDl ? mgdl : mgdl * ConstantsBloodGlucose.mgDlToMmoll
    }

    private var points: [Point] {
        zip(chartState.bgReadingDates, chartState.bgReadingValues)
            .filter { $0.0 >= chartState.startDate && $0.0 <= chartState.endDate && $0.1 > 0 }
            .sorted { $0.0 < $1.0 }
            .enumerated()
            .map { Point(id: $0.offset, date: $0.element.0, value: display($0.element.1)) }
    }

    var body: some View {
        let points = points
        let low = display(lowMgDl)
        let high = display(highMgDl)
        let mid = (low + high) / 2
        let values = points.map(\.value)
        let padding = isMgDl ? 15.0 : 0.8
        let yMin = min(low, values.min() ?? low) - padding
        let yMax = max(high, values.max() ?? high) + padding
        let selected = selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }.flatMap { point in abs(point.date.timeIntervalSince(selectedDate ?? point.date)) < 20 * 60 ? point : nil }

        Chart {
            RectangleMark(
                xStart: .value("Start", chartState.startDate),
                xEnd: .value("End", chartState.endDate),
                yStart: .value("Low", low),
                yEnd: .value("High", high)
            )
            .foregroundStyle(CalmHomePalette.band)

            ForEach([low, mid, high], id: \.self) { value in
                RuleMark(y: .value("Guide", value))
                    .foregroundStyle(CalmHomePalette.guide)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }

            ForEach(points) { point in
                AreaMark(
                    x: .value("Time", point.date),
                    yStart: .value("Base", yMin),
                    yEnd: .value("Glucose", point.value)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(
                    LinearGradient(
                        colors: [CalmHomePalette.line.opacity(0.28), CalmHomePalette.line.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }

            // fork: each workout shades the time it lasted, labelled with its length
            ForEach(visibleWorkouts) { workout in
                RectangleMark(
                    xStart: .value("Workout start", workout.start),
                    xEnd: .value("Workout end", workout.end),
                    yStart: .value("Bottom", yMin),
                    yEnd: .value("Top", yMax)
                )
                .foregroundStyle(CalmHomePalette.workout.opacity(0.10))
                .annotation(position: .overlay, alignment: .topLeading, spacing: 0) {
                    Text(workout.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CalmHomePalette.workout)
                        .padding(.leading, 3)
                        .padding(.top, 2)
                        .fixedSize()
                }
            }

            ForEach(points) { point in
                LineMark(x: .value("Time", point.date), y: .value("Glucose", point.value), series: .value("Series", "glucose"))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(CalmHomePalette.line)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }

            // fork: the line turns blue while the workout was going on
            ForEach(visibleWorkouts) { workout in
                ForEach(points.filter { $0.date >= workout.start.addingTimeInterval(-150) && $0.date <= workout.end.addingTimeInterval(150) }) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Glucose", point.value), series: .value("Series", workout.id))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(CalmHomePalette.workout)
                        .lineStyle(StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }

            ForEach(visibleMarkers(points: points)) { marker in
                PointMark(x: .value("Time", marker.date), y: .value("Glucose", marker.value))
                    .symbol {
                        ZStack {
                            Circle().fill(CalmHomePalette.card)
                            Circle().strokeBorder(marker.isMeal ? CalmHomePalette.high : CalmHomePalette.workout, lineWidth: 1.5)
                            Image(systemName: marker.symbol)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(CalmHomePalette.ink)
                        }
                        .frame(width: 20, height: 20)
                    }
            }

            if let last = points.last, selected == nil, isLive {
                PointMark(x: .value("Time", last.date), y: .value("Glucose", last.value))
                    .symbolSize(90)
                    .foregroundStyle(CalmHomePalette.hero)
                    .annotation(position: .overlay) { CalmPulse() }
            }

            if let selected {
                RuleMark(x: .value("Selected", selected.date))
                    .foregroundStyle(CalmHomePalette.ink.opacity(0.25))
                PointMark(x: .value("Time", selected.date), y: .value("Glucose", selected.value))
                    .symbolSize(110)
                    .foregroundStyle(color(for: selected.value, low: low, high: high))
                    .annotation(position: annotationPosition(for: selected.value, yMin: yMin, yMax: yMax),
                                alignment: annotationAlignment(for: selected.date),
                                spacing: 8) {
                        if let marker = markers.first(where: { $0.id == selectedMarkerID }) {
                            markerCallout(marker, value: selected.value)
                        } else {
                            VStack(spacing: 1) {
                                Text(formatted(selected.value))
                                    .font(.system(size: 15, weight: .semibold))
                                Text(selected.date.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 11))
                                    .foregroundStyle(CalmHomePalette.secondaryInk)
                            }
                            .foregroundStyle(CalmHomePalette.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 9).fill(CalmHomePalette.card).shadow(color: .black.opacity(0.12), radius: 4, y: 1))
                        }
                    }
            }
        }
        .chartXScale(domain: chartState.startDate...chartState.endDate)
        .chartYScale(domain: yMin...yMax)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [low, mid, high]) { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(formatted(v)).font(.system(size: 13)).foregroundStyle(CalmHomePalette.secondaryInk)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.hour(), collisionResolution: .greedy)
                    .font(.system(size: 13))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                // A sideways drag moves through time; a vertical one is left to the page so it
                // keeps scrolling. A tap picks the reading under the finger.
                let plot = geometry[proxy.plotAreaFrame]
                CalmChartTouchView(
                    onPan: { phase, location, translation, velocity in
                        switch phase {
                        case .began:
                            // where the finger first went down, before the drag got going
                            let start = CGPoint(x: location.x - translation.x - plot.origin.x, y: location.y - translation.y - plot.origin.y)
                            dragMovesDot = isNearLine(start, proxy: proxy, points: points)
                            if dragMovesDot {
                                scrub(toX: location.x - plot.origin.x, proxy: proxy, points: points)
                            } else {
                                selectedMarkerID = nil
                                selectedDate = nil
                                onPan?(translation.x, Date(), plot.width)
                            }
                        case .changed:
                            if dragMovesDot {
                                scrub(toX: location.x - plot.origin.x, proxy: proxy, points: points)
                            } else {
                                onPan?(translation.x, Date(), plot.width)
                            }
                        case .ended:
                            // the dot stays where it was let go, so the log buttons can use it
                            if !dragMovesDot {
                                onPanEnded?(translation.x, velocity, plot.width)
                            }
                            dragMovesDot = false
                        }
                    },
                    onTap: { location in
                        let point = CGPoint(x: location.x - plot.origin.x, y: location.y - plot.origin.y)
                        if let marker = tappedMarker(at: point, proxy: proxy, points: points), let onOpenMarker {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedDate = nil
                            selectedMarkerID = nil
                            onOpenMarker(marker)
                        } else {
                            select(atX: point.x, proxy: proxy, points: points)
                        }
                    },
                    onDoubleTap: { location in
                        guard let onDoubleTap, let date: Date = proxy.value(atX: location.x - plot.origin.x) else { return }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onDoubleTap(min(max(date, chartState.startDate), chartState.endDate))
                    }
                )
            }
        }
        .overlay {
            if points.isEmpty {
                Text("No readings in this period")
                    .font(.system(size: 14))
                    .foregroundStyle(CalmHomePalette.secondaryInk)
            }
        }
    }

    /// Details card for a meal or workout under the finger.
    private func markerCallout(_ marker: CalmChartMarker, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: marker.symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(marker.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            Text([marker.date.formatted(date: .omitted, time: .shortened), marker.amount, "\(formatted(value)) at the time"]
                    .compactMap { $0 }
                    .joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(CalmHomePalette.secondaryInk)
                .lineLimit(1)
            if let response = marker.response {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Circle().fill(response.tone.calmColor).frame(width: 6, height: 6)
                    Text(response.text)
                        .font(.system(size: 12, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .foregroundStyle(CalmHomePalette.ink)
        .frame(width: 210, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(CalmHomePalette.card).shadow(color: .black.opacity(0.14), radius: 6, y: 2))
    }

    /// Keep callouts inside the card: anchor them to the edge when the point is near one.
    private func annotationAlignment(for date: Date) -> Alignment {
        let span = chartState.endDate.timeIntervalSince(chartState.startDate)
        guard span > 0 else { return .center }
        let fraction = date.timeIntervalSince(chartState.startDate) / span
        if fraction < 0.3 { return .leading }
        if fraction > 0.7 { return .trailing }
        return .center
    }

    private func annotationPosition(for value: Double, yMin: Double, yMax: Double) -> AnnotationPosition {
        let fraction = (value - yMin) / max(yMax - yMin, 0.001)
        return fraction > 0.6 ? .bottom : .top
    }

    private struct PlacedMarker: Identifiable {
        let id: String
        let date: Date
        let value: Double
        let isMeal: Bool
        let symbol: String
    }

    private struct WorkoutSpan: Identifiable {
        let id: String
        let start: Date
        let end: Date
        let label: String
    }

    /// Workouts that overlap the visible range, clipped to it.
    private var visibleWorkouts: [WorkoutSpan] {
        markers.compactMap { marker in
            guard !marker.isMeal, let end = marker.endDate, let minutes = marker.durationMinutes,
                  end > chartState.startDate, marker.date < chartState.endDate else { return nil }
            let total = Int(minutes.rounded())
            let label = total >= 60 ? "\(total / 60)h\(total % 60 == 0 ? "" : " \(total % 60)m")" : "\(total) min"
            return WorkoutSpan(
                id: "workout-" + marker.id,
                start: max(marker.date, chartState.startDate),
                end: min(end, chartState.endDate),
                label: label
            )
        }
    }

    /// Markers inside the visible range, placed on the glucose line at their time.
    private func visibleMarkers(points: [Point]) -> [PlacedMarker] {
        markers.compactMap { marker in
            guard marker.date >= chartState.startDate, marker.date <= chartState.endDate,
                  let nearest = points.min(by: { abs($0.date.timeIntervalSince(marker.date)) < abs($1.date.timeIntervalSince(marker.date)) }),
                  abs(nearest.date.timeIntervalSince(marker.date)) < 20 * 60 else { return nil }
            return PlacedMarker(id: marker.id, date: marker.date, value: nearest.value, isMeal: marker.isMeal, symbol: marker.symbol)
        }
    }

    /// Whether a point (in plot coordinates) is on or close to the glucose line.
    private func isNearLine(_ point: CGPoint, proxy: ChartProxy, points: [Point]) -> Bool {
        guard let date: Date = proxy.value(atX: point.x) else { return false }
        // check the readings either side of the finger, so a steep stretch still counts
        let nearby = points.filter { abs($0.date.timeIntervalSince(date)) <= 10 * 60 }
        return nearby.contains { reading in
            guard let x = proxy.position(forX: reading.date), let y = proxy.position(forY: reading.value) else { return false }
            return hypot(x - point.x, y - point.y) <= Self.lineGrabDistance
        }
    }

    /// Drag along the line: the focus dot follows the finger, snapping onto meals and workouts.
    private func scrub(toX x: CGFloat, proxy: ChartProxy, points: [Point]) {
        guard let date: Date = proxy.value(atX: x) else { return }
        let snapDistance = chartState.endDate.timeIntervalSince(chartState.startDate) * 0.03
        let marker = visibleMarkers(points: points)
            .filter { abs($0.date.timeIntervalSince(date)) <= snapDistance }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        guard let index = closestIndex(to: marker?.date ?? date, in: points) else { return }
        let picked = points[index].date

        if marker?.id != selectedMarkerID {
            selectedMarkerID = marker?.id
            if marker != nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        }
        if picked != selectedDate {
            selectedDate = picked
            if marker == nil { UISelectionFeedbackGenerator().selectionChanged() }
        }
    }

    /// The meal or workout whose dot is under the finger (within a fingertip of it).
    private func tappedMarker(at point: CGPoint, proxy: ChartProxy, points: [Point]) -> CalmChartMarker? {
        let hits = visibleMarkers(points: points).compactMap { placed -> (String, CGFloat)? in
            guard let x = proxy.position(forX: placed.date), let y = proxy.position(forY: placed.value) else { return nil }
            let distance = hypot(x - point.x, y - point.y)
            return distance <= 26 ? (placed.id, distance) : nil
        }
        guard let nearest = hits.min(by: { $0.1 < $1.1 }) else { return nil }
        return markers.first { $0.id == nearest.0 }
    }

    /// Tap: pick the reading (or the meal or workout) under the finger; tapping it again clears it.
    private func select(atX x: CGFloat, proxy: ChartProxy, points: [Point]) {
        guard let date: Date = proxy.value(atX: x) else { return }

        let snapDistance = chartState.endDate.timeIntervalSince(chartState.startDate) * 0.04
        let marker = visibleMarkers(points: points)
            .filter { abs($0.date.timeIntervalSince(date)) <= snapDistance }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        guard let index = closestIndex(to: marker?.date ?? date, in: points) else { return }
        let picked = points[index].date

        withAnimation(.easeOut(duration: 0.15)) {
            if let current = selectedDate, abs(current.timeIntervalSince(picked)) < 60 {
                selectedDate = nil
                selectedMarkerID = nil
            } else {
                selectedDate = picked
                selectedMarkerID = marker?.id
            }
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func closestIndex(to date: Date, in points: [Point]) -> Int? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.id
    }

    private func color(for value: Double, low: Double, high: Double) -> Color {
        if value < low { return CalmHomePalette.low }
        if value > high { return CalmHomePalette.high }
        return CalmHomePalette.hero
    }

    private func formatted(_ value: Double) -> String {
        isMgDl
            ? value.formatted(.number.precision(.fractionLength(0)))
            : value.formatted(.number.precision(.fractionLength(1)))
    }
}

// MARK: - Motion helpers

/// Soft expanding ring behind the latest reading.
struct CalmPulse: View {
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(CalmHomePalette.line, lineWidth: 2)
            .frame(width: 12, height: 12)
            .scaleEffect(animate ? 2.6 : 1)
            .opacity(animate ? 0 : 0.7)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { animate = true }
            }
            .allowsHitTesting(false)
    }
}

private extension View {
    /// Fades and lifts a section into place, staggered by index.
    func calmEntrance(_ index: Int, _ appeared: Bool) -> some View {
        self
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 14)
            .animation(.spring(response: 0.55, dampingFraction: 0.85).delay(Double(index) * 0.05), value: appeared)
    }

    @ViewBuilder
    func calmNumericTransition() -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.numericText())
        } else {
            self
        }
    }
}

/// Pan recognizer that only starts when the finger moves sideways, so vertical swipes over the
/// chart still scroll the page, plus a tap recognizer.
private struct CalmChartTouchView: UIViewRepresentable {
    enum Phase { case began, changed, ended }

    /// Phase, finger location, translation since the start, horizontal velocity.
    var onPan: (Phase, CGPoint, CGPoint, CGFloat) -> Void
    var onTap: (CGPoint) -> Void
    var onDoubleTap: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        // a single tap waits to make sure it isn't the first half of a double tap
        tap.require(toFail: doubleTap)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onPan = onPan
        context.coordinator.onTap = onTap
        context.coordinator.onDoubleTap = onDoubleTap
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onPan: (Phase, CGPoint, CGPoint, CGFloat) -> Void = { _, _, _, _ in }
        var onTap: (CGPoint) -> Void = { _ in }
        var onDoubleTap: (CGPoint) -> Void = { _ in }

        @objc func handleDoubleTap(_ tap: UITapGestureRecognizer) {
            onDoubleTap(tap.location(in: tap.view))
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            let location = pan.location(in: pan.view)
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view).x
            switch pan.state {
            case .began: onPan(.began, location, translation, velocity)
            case .changed: onPan(.changed, location, translation, velocity)
            case .ended, .cancelled, .failed: onPan(.ended, location, translation, pan.state == .ended ? velocity : 0)
            default: break
            }
        }

        @objc func handleTap(_ tap: UITapGestureRecognizer) {
            onTap(tap.location(in: tap.view))
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}


/// Every high and low in the period, newest first, with what was logged before it.
struct CalmExcursionListView: View {
    let summary: CalmExcursionSummary
    let isMgDl: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(summary.episodes) { episode in
                HStack(alignment: .top, spacing: 12) {
                    Circle()
                        .fill(episode.kind == .high ? CalmHomePalette.high : CalmHomePalette.low)
                        .frame(width: 10, height: 10)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(episode.kind == .high ? "High" : "Low") · \(episode.duration.calmDurationText)")
                            .font(.system(size: 16, weight: .semibold))
                        Text("\(episode.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())) · \(episode.kind == .high ? "peak" : "lowest") \(value(episode.extremeMgDl))")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        if let cause = episode.likelyCause {
                            Text("After \(cause)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .navigationTitle("Last \(summary.days) days")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func value(_ mgDl: Double) -> String {
        let converted = isMgDl ? mgDl : mgDl * ConstantsBloodGlucose.mgDlToMmoll
        return converted.formatted(.number.precision(.fractionLength(isMgDl ? 0 : 1)))
    }
}
