//
//  LogEntryViews.swift
//  xdrip
//
//  Fork: meal and workout logging for people who don't use insulin. Meals are stored as Carbs
//  entries (value = grams, 0 when not counted, notes = meal name) and workouts as Exercise
//  entries (value = minutes, notes = workout type), so Nightscout sync and the existing
//  Treatments model keep working unchanged.
//

import Foundation
import SwiftUI
import OSLog

// MARK: - Display names

extension TreatmentType {
    /// Meals and workouts read as what they are, not as "Carbs" and "Exercise".
    var logDisplayName: String {
        switch self {
        case .Carbs: return "Meal"
        case .Exercise: return "Workout"
        default: return asString()
        }
    }

    var isMealOrWorkout: Bool {
        self == .Carbs || self == .Exercise
    }
}

enum LogEntryText {
    /// Title for a meal or workout row: the name the user typed, falling back to Meal / Workout.
    static func title(type: TreatmentType, notes: String?) -> String {
        let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if type.isMealOrWorkout, !trimmed.isEmpty { return trimmed }
        return type.logDisplayName
    }

    /// "45 g carbs" / "30 min", or nil when there's nothing to show.
    static func amount(type: TreatmentType, value: Double) -> String? {
        switch type {
        case .Carbs:
            return value > 0 ? "\(value.formatted(.number.precision(.fractionLength(0...1)))) g carbs" : nil
        case .Exercise:
            return value > 0 ? LogGlucoseResponse.durationText(minutes: Int(value.rounded())) : nil
        default:
            return nil
        }
    }
}

// MARK: - Glucose response

/// How glucose moved after a meal or workout, worked out from the readings already stored.
struct LogGlucoseResponse: Hashable {
    enum Tone: Hashable { case good, high, low, neutral }

    let summary: String
    let detail: String?
    let tone: Tone

    var text: String {
        [summary, detail].compactMap { $0 }.joined(separator: " · ")
    }

    typealias Reading = (date: Date, value: Double)

    /// Meals are followed for 3 hours; workouts for their length plus an hour.
    static let mealWindow: TimeInterval = 3 * 3600

    /// Readings in mg/dL between two dates, oldest first, ignoring sensor error values.
    static func readings(coreDataManager: CoreDataManager, from: Date, to: Date) -> [Reading] {
        BgReadingsAccessor(coreDataManager: coreDataManager)
            .getBgReadings(from: from, to: to, on: coreDataManager.mainManagedObjectContext)
            .filter { $0.calculatedValue >= 40 }
            .map { (date: $0.timeStamp, value: $0.calculatedValue) }
    }

    /// Fetch window that covers every response for entries between these dates.
    static func readingsRange(forEntriesFrom first: Date, to last: Date) -> (from: Date, to: Date) {
        (first.addingTimeInterval(-30 * 60), last.addingTimeInterval(5 * 3600))
    }

    static func compute(type: TreatmentType, date: Date, value: Double, readings: [Reading], now: Date = Date()) -> LogGlucoseResponse? {
        guard type.isMealOrWorkout, date <= now else { return nil }

        let baselineCandidates = readings.filter {
            $0.date >= date.addingTimeInterval(-20 * 60) && $0.date <= date.addingTimeInterval(5 * 60)
        }
        guard let baseline = baselineCandidates.min(by: {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        }) else { return nil }

        let windowLength = type == .Carbs ? mealWindow : max(value, 0) * 60 + 3600
        let end = date.addingTimeInterval(windowLength)
        let window = readings.filter { $0.date > baseline.date && $0.date <= end }.sorted { $0.date < $1.date }
        let complete = now >= end

        guard let peak = window.max(by: { $0.value < $1.value }),
              let nadir = window.min(by: { $0.value < $1.value }) else {
            return complete ? nil : LogGlucoseResponse(summary: "Watching your response…", detail: nil, tone: .neutral)
        }

        let prefix = complete ? "" : "So far: "
        let high = highLimit
        let low = lowLimit
        let threshold = 15.0

        if type == .Carbs {
            let rise = peak.value - baseline.value
            let summary: String
            if rise < threshold {
                summary = prefix + "Stayed steady (\(signedDelta(rise)))"
            } else {
                let minutes = Int(peak.date.timeIntervalSince(date) / 60)
                summary = prefix + "Peaked at \(format(peak.value)) (+\(formatDelta(rise))) after \(durationText(minutes: minutes))"
            }

            if nadir.value < low, nadir.date > peak.date {
                return LogGlucoseResponse(summary: summary, detail: "dipped to \(format(nadir.value)) after", tone: .low)
            }
            if peak.value > high {
                if let back = window.first(where: { $0.date > peak.date && $0.value <= high }) {
                    return LogGlucoseResponse(summary: summary, detail: "back in range by \(back.date.formatted(date: .omitted, time: .shortened))", tone: .high)
                }
                return LogGlucoseResponse(summary: summary, detail: complete ? "still above range after 3 hr" : nil, tone: .high)
            }
            return LogGlucoseResponse(summary: summary, detail: rise < threshold ? nil : "stayed in range", tone: .good)
        }

        // Workout: most drop, but hard efforts can push glucose up.
        let drop = baseline.value - nadir.value
        let rise = peak.value - baseline.value
        let summary: String
        if drop >= threshold, drop >= rise {
            summary = prefix + "Dropped \(formatDelta(drop)) to \(format(nadir.value))"
        } else if rise >= threshold {
            summary = prefix + "Rose \(formatDelta(rise)) to \(format(peak.value))"
        } else {
            summary = prefix + "Stayed steady"
        }

        if nadir.value < low {
            return LogGlucoseResponse(summary: summary, detail: "went below range", tone: .low)
        }
        if peak.value > high {
            return LogGlucoseResponse(summary: summary, detail: "went above range", tone: .high)
        }
        return LogGlucoseResponse(summary: summary, detail: nil, tone: .good)
    }

    // MARK: Formatting

    private static var isMgDl: Bool { UserDefaults.standard.bloodGlucoseUnitIsMgDl }

    private static var highLimit: Double {
        let value = UserDefaults.standard.highMarkValue
        return value > 0 ? value : ConstantsBGGraphBuilder.defaultHighMarkInMgdl
    }

    private static var lowLimit: Double {
        let value = UserDefaults.standard.lowMarkValue
        return value > 0 ? value : ConstantsBGGraphBuilder.defaultLowMarkInMgdl
    }

    static func format(_ mgDl: Double) -> String {
        isMgDl
            ? mgDl.formatted(.number.precision(.fractionLength(0)))
            : (mgDl * ConstantsBloodGlucose.mgDlToMmoll).formatted(.number.precision(.fractionLength(1)))
    }

    static func formatDelta(_ mgDl: Double) -> String {
        format(abs(mgDl))
    }

    static func signedDelta(_ mgDl: Double) -> String {
        (mgDl < 0 ? "−" : "+") + formatDelta(mgDl)
    }

    static func durationText(minutes: Int) -> String {
        let minutes = max(minutes, 0)
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }
}

extension LogGlucoseResponse.Tone {
    /// Colour used on the dark Log tab.
    var darkColor: Color {
        switch self {
        case .good: return Color(red: 0.62, green: 0.86, blue: 0.48)
        case .high: return Color(red: 0.96, green: 0.72, blue: 0.20)
        case .low: return Color(red: 0.98, green: 0.50, blue: 0.42)
        case .neutral: return Color(.colorTertiary)
        }
    }

    /// Colour used on the cream calm home.
    var calmColor: Color {
        switch self {
        case .good: return CalmHomePalette.line
        case .high: return CalmHomePalette.high
        case .low: return CalmHomePalette.low
        case .neutral: return CalmHomePalette.secondaryInk
        }
    }
}

// MARK: - Add chooser

/// First screen of the add flow: big Meal and Workout buttons, with everything else under More.
struct LogAddChooserView: View {
    let coreDataManager: CoreDataManager
    let onSave: () -> Void
    let onCancel: () -> Void
    let moreDestination: (TreatmentType) -> AnyView

    static let moreTypes: [TreatmentType] = TreatmentEditorViewModel.supportedTreatmentTypes.filter { !$0.isMealOrWorkout }

    /// "Claude", "OpenAI" or "Not set" for the Meal photos row.
    static var currentMealAIStatus: String {
        let provider = MealAIProvider.selected
        return AIKeyStore.isSet(provider) ? provider.name : "Not set"
    }

    @State private var pushedKind: LogEntryKind?
    @State private var importsHealthWorkouts = HealthWorkoutImporter.shared.isEnabled
    @State private var showsClaudeKeySheet = false
    @State private var mealAIStatus = LogAddChooserView.currentMealAIStatus

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    bigButton(kind: .meal)
                    bigButton(kind: .drink)
                    bigButton(kind: .workout)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if HealthWorkoutImporter.isAvailable {
                Section {
                    Toggle(isOn: Binding(
                        get: { importsHealthWorkouts },
                        set: { newValue in
                            importsHealthWorkouts = newValue
                            HealthWorkoutImporter.shared.setEnabled(newValue) { enabled in
                                importsHealthWorkouts = enabled
                            }
                        }
                    )) {
                        Label {
                            Text("Add workouts from Apple Health")
                        } icon: {
                            Image(systemName: "heart.fill").foregroundStyle(.pink)
                        }
                    }
                    .tint(TreatmentType.Exercise.iconColor)
                } footer: {
                    Text("Workouts from your Apple Watch or fitness apps appear in your Log automatically.")
                }
            }

            Section {
                Button { showsClaudeKeySheet = true } label: {
                    LabeledContent {
                        Text(mealAIStatus).foregroundStyle(.secondary)
                    } label: {
                        Label {
                            Text("Meal photos").foregroundStyle(ConstantsAppColors.rowTitleText)
                        } icon: {
                            Image(systemName: "camera.fill").foregroundStyle(ConstantsGlucoseChart.carbsTreatmentColor)
                        }
                    }
                }
            } footer: {
                Text("Add a Claude or OpenAI API key to estimate carbs and calories from a meal photo.")
            }

            Section("More") {
                ForEach(Self.moreTypes, id: \.rawValue) { type in
                    NavigationLink {
                        moreDestination(type)
                    } label: {
                        HStack(spacing: 12) {
                            type.iconView()
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            Text(type.asString())
                                .foregroundStyle(ConstantsAppColors.rowTitleText)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .ipadReadableContentWidth(720)
        .sheet(isPresented: $showsClaudeKeySheet, onDismiss: { mealAIStatus = Self.currentMealAIStatus }) {
            MealAISettingsSheet()
        }
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(get: { pushedKind != nil }, set: { if !$0 { pushedKind = nil } })) {
            if let pushedKind {
                LogEntryEditorView(coreDataManager: coreDataManager, kind: pushedKind, entry: nil, onSave: onSave, onCancel: nil)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(Texts_Common.Cancel, action: onCancel)
                    .foregroundStyle(ConstantsAppColors.toolbarNeutralAction)
            }
        }
    }

    private func bigButton(kind: LogEntryKind) -> some View {
        Button {
            pushedKind = kind
        } label: {
            VStack(spacing: 10) {
                Image(systemName: kind.systemImage)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(kind.tint)
                Text(kind.title)
                    .font(.headline)
                    .foregroundStyle(Color(.colorPrimary))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Meal / workout editor

enum LogEntryKind {
    case meal
    case drink
    case workout

    init?(type: TreatmentType) {
        switch type {
        case .Carbs: self = .meal
        case .Exercise: self = .workout
        default: return nil
        }
    }

    /// Drinks are stored as carbs entries, marked beside them in the nutrition store.
    init?(entry: TreatmentEntry) {
        guard let kind = LogEntryKind(type: entry.treatmentType) else { return nil }
        self = kind == .meal && MealNutritionStore.isDrink(entry.objectID) ? .drink : kind
    }

    /// Meals and drinks share the photo, nutrition and estimate.
    var isFood: Bool { self != .workout }
    var treatmentType: TreatmentType { self == .workout ? .Exercise : .Carbs }

    var title: String {
        switch self {
        case .meal: return "Meal"
        case .drink: return "Drink"
        case .workout: return "Workout"
        }
    }

    var systemImage: String {
        switch self {
        case .meal: return "fork.knife"
        case .drink: return "cup.and.saucer.fill"
        case .workout: return "figure.run"
        }
    }

    var tint: Color {
        switch self {
        case .meal: return ConstantsGlucoseChart.carbsTreatmentColor
        case .drink: return Color(red: 0.30, green: 0.62, blue: 0.76)
        case .workout: return TreatmentType.Exercise.iconColor
        }
    }
}

struct LogEntryEditorView: View {
    let coreDataManager: CoreDataManager
    let kind: LogEntryKind
    let entry: TreatmentEntry?
    let onSave: () -> Void
    let onCancel: (() -> Void)?

    @State private var name: String
    @State private var amountText: String
    @State private var date: Date
    @State private var recentNames: [String] = []
    /// Past meals by name, for "Have it again" and filling from a name chip.
    @State private var pastMeals: [CalmMealGroup] = []
    /// Nutrition copied from a past meal, kept for what the form doesn't show.
    @State private var templateNutrition: MealNutrition?
    @State private var copiedFrom: String?
    private let template: TreatmentSnapshot?
    /// Filled in from Quick Log, to adjust before saving.
    private let draft: CalmLogDraft?
    private let draftPhoto: UIImage?
    @State private var showsDeleteConfirmation = false
    @FocusState private var focusedField: Field?
    // fork: meal photo, Claude's estimate, and the extra nutrition kept beside the entry
    @State private var mealPhoto: UIImage?
    @State private var mealEstimate: MealEstimate?
    @State private var caloriesText: String
    @State private var proteinText: String
    @State private var fatText: String
    @State private var saturatedFatText: String
    @State private var cholesterolText: String
    @State private var sodiumText: String
    @State private var fiberText: String
    @State private var sugarText: String
    @State private var mealDetails: String
    /// Opened at a time picked on the chart or a spike card, so a photo's own time doesn't replace it.
    private let startedAtGivenTime: Bool

    private enum Field { case name, amount }

    private static let mealSuggestions = ["Breakfast", "Lunch", "Dinner", "Snack"]
    private static let drinkSuggestions = ["Protein shake", "Coffee", "Latte", "Tea", "Smoothie", "Juice", "Soda", "Diet soda", "Beer", "Wine", "Cocktail", "Kombucha"]
    private var nameSuggestions: [String] { kind == .drink ? Self.drinkSuggestions : Self.mealSuggestions }
    private static let workoutTypes = ["Walk", "Run", "HIIT", "Barry's", "Strength", "Cycle", "Yoga", "Swim", "Sport"]
    private static let workoutMinutes = [15, 30, 45, 60, 90]
    private let log = OSLog(subsystem: ConstantsLog.subSystem, category: ConstantsLog.categoryApplicationDataTreatments)

    init(coreDataManager: CoreDataManager, kind: LogEntryKind, entry: TreatmentEntry?, initialDate: Date? = nil, template: TreatmentSnapshot? = nil, draft: CalmLogDraft? = nil, draftPhoto: UIImage? = nil, onSave: @escaping () -> Void, onCancel: (() -> Void)?) {
        self.coreDataManager = coreDataManager
        self.template = template
        self.draft = draft
        self.draftPhoto = draftPhoto
        self.kind = kind
        self.entry = entry
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: entry?.notes ?? (kind == .workout ? "Walk" : ""))
        _amountText = State(initialValue: entry.map { $0.value > 0 ? $0.value.stringWithoutTrailingZeroes : "" } ?? (kind == .workout ? "30" : ""))
        _date = State(initialValue: entry?.date ?? initialDate ?? Date())
        startedAtGivenTime = initialDate != nil
        let stored = entry.flatMap { MealNutritionStore.nutrition(for: $0.objectID) }
        let format: (Double?) -> String = { $0.map { String(Int($0.rounded())) } ?? "" }
        _caloriesText = State(initialValue: format(stored?.calories))
        _proteinText = State(initialValue: format(stored?.protein))
        _fatText = State(initialValue: format(stored?.fat))
        _saturatedFatText = State(initialValue: format(stored?.saturatedFat))
        _cholesterolText = State(initialValue: format(stored?.cholesterol))
        _sodiumText = State(initialValue: format(stored?.sodium))
        _fiberText = State(initialValue: format(stored?.fiber))
        _sugarText = State(initialValue: format(stored?.sugar))
        _mealDetails = State(initialValue: stored?.details ?? "")
        _mealPhoto = State(initialValue: entry.flatMap { MealNutritionStore.photo(for: $0.objectID) })
        if let draft {
            let format: (Double?) -> String = { $0.map { String(Int($0.rounded())) } ?? "" }
            _name = State(initialValue: draft.name)
            _amountText = State(initialValue: draft.amount > 0 ? draft.amount.stringWithoutTrailingZeroes : "")
            _date = State(initialValue: draft.date)
            _caloriesText = State(initialValue: format(draft.calories))
            _proteinText = State(initialValue: format(draft.protein))
            _fatText = State(initialValue: format(draft.fat))
            _saturatedFatText = State(initialValue: format(draft.saturatedFat))
            _cholesterolText = State(initialValue: format(draft.cholesterol))
            _sodiumText = State(initialValue: format(draft.sodium))
            _fiberText = State(initialValue: format(draft.fiber))
            _sugarText = State(initialValue: format(draft.sugar))
            _mealDetails = State(initialValue: draft.details ?? "")
            _mealPhoto = State(initialValue: draftPhoto)
            var nutrition = MealNutrition()
            nutrition.items = draft.items
            nutrition.estimateVersion = draft.isFullEstimate ? MealPhotoAnalyzer.estimateVersion : nil
            _templateNutrition = State(initialValue: nutrition)
        }
    }

    private var isEditing: Bool { entry != nil }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var amount: Double? {
        let trimmed = amountText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        guard let value = trimmed.toDouble(), value.isFinite, value >= 0 else { return nil }
        return value
    }
    private var amountIsInvalid: Bool {
        !amountText.trimmingCharacters(in: .whitespaces).isEmpty && amount == nil
    }
    private var latestDate: Date { Date().addingTimeInterval(TreatmentEditorViewModel.maximumFutureTreatmentInterval) }

    private var canSave: Bool {
        guard !amountIsInvalid, date <= latestDate else { return false }
        switch kind {
        case .meal, .drink: return !trimmedName.isEmpty || (amount ?? 0) > 0
        case .workout: return (amount ?? 0) > 0 && (amount ?? 0) <= 24 * 60
        }
    }

    var body: some View {
        Form {
            if kind.isFood {
                if !isEditing && draft == nil && trimmedName.isEmpty && mealPhoto == nil && amountText.isEmpty && !pastMeals.isEmpty {
                    CalmHaveItAgainSection(groups: pastMeals, pick: applyPastMeal)
                }
                MealPhotoSection(image: $mealPhoto, estimate: $mealEstimate, details: $mealDetails, hint: trimmedName, onEstimate: applyEstimate)
                mealSection
                nutritionSection
            } else {
                workoutSection
            }

            Section {
                DatePicker("Time", selection: $date, in: ...latestDate, displayedComponents: [.date, .hourAndMinute])
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        timeChip("Now", minutesAgo: 0)
                        timeChip("15 min ago", minutesAgo: 15)
                        timeChip("30 min ago", minutesAgo: 30)
                        timeChip("1 hr ago", minutesAgo: 60)
                        timeChip("2 hr ago", minutesAgo: 120)
                    }
                    .padding(.vertical, 2)
                }
            }

            if isEditing {
                Section {
                    Button(role: .destructive) {
                        showsDeleteConfirmation = true
                    } label: {
                        Text("Delete \(kind.title.lowercased())")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .colorScheme(.dark)
        .ipadReadableContentWidth(720)
        .navigationTitle(isEditing ? "Edit \(kind.title.lowercased())" : kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(Texts_Common.Cancel, action: onCancel)
                        .foregroundStyle(ConstantsAppColors.toolbarNeutralAction)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Save") { if save() { onSave() } }
                    .tint(ConstantsAppColors.toolbarAction)
                    .fontWeight(.semibold)
                    .disabled(!canSave)
            }
        }
        .confirmationDialog("Delete this \(kind.title.lowercased())?", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if delete() { onSave() } }
        }
        .onAppear {
            if kind.isFood {
                recentNames = loadRecentMealNames()
                if !isEditing {
                    pastMeals = CalmMealLibrary.load(coreDataManager: coreDataManager, readings: nil).groups.filter { $0.isDrink == (kind == .drink) }
                    if let template, copiedFrom == nil {
                        if let past = pastMeals.flatMap(\.meals).first(where: { $0.snapshot.objectID == template.objectID }) {
                            applyPastMeal(past)
                        }
                    } else if template == nil && draft == nil && pastMeals.isEmpty {
                        // with past meals listed, keep the keyboard down so they stay in view
                        focusedField = .name
                    }
                }
            }
        }
    }

    // MARK: Sections

    private var mealSection: some View {
        Section {
            TextField(kind == .drink ? "What did you drink?" : "What did you eat?", text: $name)
                .focused($focusedField, equals: .name)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.done)

            let suggestions = (recentNames + nameSuggestions).reduce(into: [String]()) { result, item in
                if !result.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) { result.append(item) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(suggestions.prefix(10), id: \.self) { suggestion in
                        chip(suggestion, isSelected: trimmedName.caseInsensitiveCompare(suggestion) == .orderedSame) {
                            // a past meal's name also brings its carbs and nutrition, if none are entered yet
                            if !isEditing, amountText.isEmpty, caloriesText.isEmpty, mealPhoto == nil,
                               let past = pastMeals.first(where: { $0.name.caseInsensitiveCompare(suggestion) == .orderedSame }) {
                                applyPastMeal(past.template)
                            } else {
                                name = suggestion
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            LabeledContent("Carbs") {
                HStack(spacing: 6) {
                    TextField("Optional", text: $amountText)
                        .focused($focusedField, equals: .amount)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                    Text("g").foregroundStyle(Color(.colorTertiary))
                }
            }
        } footer: {
            if amountIsInvalid {
                Text(Texts_TreatmentsView.invalidValueMessage).foregroundStyle(Color(.systemRed))
            } else if let copiedFrom {
                Text("Copied from \(copiedFrom). Adjust anything that was different this time.")
            } else {
                Text("A name is enough. Add carbs only if you know them.")
            }
        }
    }

    /// Calories, protein and fat: filled in by a photo estimate, or typed.
    @ViewBuilder
    private var nutritionSection: some View {
        if mealPhoto != nil || mealEstimate != nil || ![caloriesText, proteinText, fatText, saturatedFatText, cholesterolText, sodiumText, fiberText, sugarText].allSatisfy(\.isEmpty) {
            Section {
                nutritionField("Calories", text: $caloriesText, unit: "kcal")
                nutritionField("Fiber", text: $fiberText, unit: "g")
                nutritionField("Sugars", text: $sugarText, unit: "g")
                nutritionField("Protein", text: $proteinText, unit: "g")
                nutritionField("Fat", text: $fatText, unit: "g")
                nutritionField("Saturated fat", text: $saturatedFatText, unit: "g")
                nutritionField("Cholesterol", text: $cholesterolText, unit: "mg")
                nutritionField("Sodium", text: $sodiumText, unit: "mg")
            } header: {
                Text("Nutrition")
            } footer: {
                if let impact = mealEstimate?.glucose_impact {
                    Text("Likely glucose impact: \(impact)\(mealEstimate.map { $0.glucose_impact_reason.isEmpty ? "" : " (\($0.glucose_impact_reason))" } ?? "").")
                }
            }
        }
    }

    private func nutritionField(_ title: String, text: Binding<String>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("Optional", text: text)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(Color(.colorTertiary))
            }
        }
    }

    private func applyEstimate(_ estimate: MealEstimate, captureDate: Date?) {
        let generic = nameSuggestions.contains { trimmedName.caseInsensitiveCompare($0) == .orderedSame }
        if trimmedName.isEmpty || generic { name = estimate.name }
        amountText = String(Int((estimate.carbs_g / 5).rounded() * 5))
        caloriesText = String(Int(estimate.calories_kcal.rounded()))
        proteinText = String(Int(estimate.protein_g.rounded()))
        fatText = String(Int(estimate.fat_g.rounded()))
        saturatedFatText = String(Int(estimate.saturated_fat_g.rounded()))
        cholesterolText = String(Int(estimate.cholesterol_mg.rounded()))
        sodiumText = String(Int(estimate.sodium_mg.rounded()))
        fiberText = String(Int(estimate.fiber_g.rounded()))
        sugarText = String(Int(estimate.sugar_g.rounded()))
        // a library photo knows when the meal was eaten
        if let captureDate, !isEditing, !startedAtGivenTime,
           captureDate <= Date(), Date().timeIntervalSince(captureDate) < 2 * 24 * 3600,
           Date().timeIntervalSince(captureDate) > 10 * 60 {
            date = captureDate
        }
        focusedField = nil
    }

    /// Fills the form from a past meal: name, carbs, nutrition, description and photo.
    private func applyPastMeal(_ meal: CalmPastMeal) {
        name = meal.name
        amountText = meal.carbs > 0 ? meal.carbs.stringWithoutTrailingZeroes : ""
        let nutrition = meal.nutrition
        let format: (Double?) -> String = { $0.map { String(Int($0.rounded())) } ?? "" }
        caloriesText = format(nutrition?.calories)
        proteinText = format(nutrition?.protein)
        fatText = format(nutrition?.fat)
        saturatedFatText = format(nutrition?.saturatedFat)
        cholesterolText = format(nutrition?.cholesterol)
        sodiumText = format(nutrition?.sodium)
        fiberText = format(nutrition?.fiber)
        sugarText = format(nutrition?.sugar)
        mealDetails = nutrition?.details ?? ""
        mealPhoto = MealNutritionStore.photo(for: meal.snapshot.objectID)
        templateNutrition = nutrition
        copiedFrom = meal.date.formatted(.dateTime.weekday(.wide).hour().minute())
        focusedField = nil
    }

    /// Keeps calories, protein, fat and the photo beside a saved meal.
    private func saveNutrition(for savedEntry: TreatmentEntry) {
        guard kind.isFood else { return }
        let number: (String) -> Double? = { $0.trimmingCharacters(in: .whitespaces).toDouble() }
        let calories = number(caloriesText), protein = number(proteinText), fat = number(fatText)
        let saturatedFat = number(saturatedFatText), cholesterol = number(cholesterolText), sodium = number(sodiumText)
        let fiber = number(fiberText), sugar = number(sugarText)
        let details = mealDetails.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAnything = [calories, protein, fat, saturatedFat, cholesterol, sodium, fiber, sugar].contains { $0 != nil }
            || mealPhoto != nil || !details.isEmpty || kind == .drink
        let existing = MealNutritionStore.nutrition(for: savedEntry.objectID)
        guard hasAnything || existing != nil else { return }
        let nutrition = hasAnything ? MealNutrition(
            calories: calories,
            protein: protein,
            fat: fat,
            saturatedFat: saturatedFat,
            cholesterol: cholesterol,
            sodium: sodium,
            fiber: fiber,
            sugar: sugar,
            glucoseImpact: mealEstimate?.glucose_impact ?? existing?.glucoseImpact ?? templateNutrition?.glucoseImpact,
            glucoseImpactReason: mealEstimate?.glucose_impact_reason ?? existing?.glucoseImpactReason ?? templateNutrition?.glucoseImpactReason,
            details: details.isEmpty ? nil : details,
            items: mealEstimate?.items.map { "\($0.food) (\($0.portion))" } ?? existing?.items ?? templateNutrition?.items ?? [],
            confidence: mealEstimate?.confidence ?? existing?.confidence ?? templateNutrition?.confidence,
            photoFile: existing?.photoFile,
            isDrink: kind == .drink ? true : nil,
            estimateVersion: mealEstimate != nil ? MealPhotoAnalyzer.estimateVersion : (existing?.estimateVersion ?? templateNutrition?.estimateVersion)
        ) : nil
        // only write the photo when it's new in this edit
        let newPhoto = mealEstimate != nil || existing?.photoFile == nil
        let jpeg = newPhoto ? mealPhoto.flatMap { MealPhotoAnalyzer.preparedJPEG(from: $0, maxDimension: 640) } : nil
        MealNutritionStore.save(nutrition, photo: jpeg, for: savedEntry.objectID)
    }

    private var workoutSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.workoutTypes, id: \.self) { type in
                        chip(type, isSelected: trimmedName.caseInsensitiveCompare(type) == .orderedSame) { name = type }
                    }
                }
                .padding(.vertical, 2)
            }

            TextField("Workout", text: $name)
                .textInputAutocapitalization(.sentences)

            LabeledContent("Duration") {
                HStack(spacing: 6) {
                    TextField("0", text: $amountText)
                        .focused($focusedField, equals: .amount)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                    Text("min").foregroundStyle(Color(.colorTertiary))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.workoutMinutes, id: \.self) { minutes in
                        chip(LogGlucoseResponse.durationText(minutes: minutes), isSelected: amount == Double(minutes)) {
                            amountText = "\(minutes)"
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } footer: {
            if amountIsInvalid {
                Text(Texts_TreatmentsView.invalidValueMessage).foregroundStyle(Color(.systemRed))
            }
        }
    }

    private func timeChip(_ title: String, minutesAgo: Int) -> some View {
        let target = Date().addingTimeInterval(-Double(minutesAgo) * 60)
        return chip(title, isSelected: abs(date.timeIntervalSince(target)) < 60) { date = target }
    }

    private func chip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.black : Color(.colorPrimary))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(isSelected ? kind.tint : Color(white: 0.2)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Data

    private func loadRecentMealNames() -> [String] {
        TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 300, howOld: 60 * 60 * 24 * 60)
            .filter { !$0.treatmentdeleted && $0.treatmentType == .Carbs && MealNutritionStore.isDrink($0.objectID) == (kind == .drink) }
            .compactMap { $0.notes?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { result, item in
                if !result.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) { result.append(item) }
            }
            .prefix(6)
            .map { $0 }
    }

    private func save() -> Bool {
        guard canSave else { return false }
        let value = amount ?? 0
        let notes = trimmedName.isEmpty ? nil : trimmedName
        let type = kind.treatmentType

        if let entry {
            guard entry.managedObjectContext === coreDataManager.mainManagedObjectContext,
                  !entry.isDeleted, !entry.treatmentdeleted else { return false }
            entry.value = value
            entry.date = date
            entry.notes = notes
            entry.uploaded = false
            guard coreDataManager.saveChanges() else {
                trace("failed to save an edited log entry", log: log, category: ConstantsLog.categoryApplicationDataTreatments, type: .error)
                return false
            }
            saveNutrition(for: entry)
            trace(
                "edited %{public}@ treatment at %{public}@",
                log: log,
                category: ConstantsLog.categoryApplicationDataTreatments,
                type: .info,
                troubleshooting: .standard(.treatment(.edited(kind: TroubleshootingTreatmentKind(type), treatmentAt: date))),
                type.asString(),
                date.description
            )
        } else {
            let created = TreatmentEntry(
                date: date,
                value: value,
                treatmentType: type,
                nightscoutEventType: nil,
                enteredBy: ConstantsHomeView.applicationName,
                notes: notes,
                nsManagedObjectContext: coreDataManager.mainManagedObjectContext
            )
            guard coreDataManager.saveChanges() else {
                trace("failed to save a new log entry", log: log, category: ConstantsLog.categoryApplicationDataTreatments, type: .error)
                return false
            }
            // saving gives the entry its permanent object ID, which the nutrition is keyed by
            saveNutrition(for: created)
            trace(
                "added %{public}@ treatment at %{public}@",
                log: log,
                category: ConstantsLog.categoryApplicationDataTreatments,
                type: .info,
                troubleshooting: .standard(.treatment(.added(kind: TroubleshootingTreatmentKind(type), treatmentAt: date))),
                type.asString(),
                date.description
            )
        }

        UISelectionFeedbackGenerator().selectionChanged()
        Self.requestNightscoutSync()
        return true
    }

    private func delete() -> Bool {
        guard let entry, entry.managedObjectContext === coreDataManager.mainManagedObjectContext,
              !entry.isDeleted, !entry.treatmentdeleted else { return false }
        entry.treatmentdeleted = true
        entry.uploaded = false
        guard coreDataManager.saveChanges() else {
            trace("failed to save a deleted log entry", log: log, category: ConstantsLog.categoryApplicationDataTreatments, type: .error)
            return false
        }
        trace(
            "deleted %{public}@ treatment at %{public}@",
            log: log,
            category: ConstantsLog.categoryApplicationDataTreatments,
            type: .info,
            troubleshooting: .standard(.treatment(.deleted(kind: TroubleshootingTreatmentKind(entry.treatmentType), treatmentAt: entry.date))),
            entry.treatmentType.asString(),
            entry.date.description
        )
        Self.requestNightscoutSync()
        return true
    }

    static func requestNightscoutSync() {
        let latest = UserDefaults.standard.timeStampLatestNightscoutSyncRequest ?? Date.distantPast
        if latest.timeIntervalSinceNow < -ConstantsNightscout.minimiumTimeBetweenTwoTreatmentSyncsInSeconds {
            UserDefaults.standard.timeStampLatestNightscoutSyncRequest = .now
            UserDefaults.standard.nightscoutSyncRequired = true
        }
    }
}
