//
//  CalmQuickLog.swift
//  xdrip
//
//  Fork: one screen for logging. Say, type or snap what you had or did ("chicken salad and a
//  latte 20 min ago, then a 30 min walk") and it becomes ready-to-log entries; or tap a recent
//  meal, drink or workout to log it again at once, with Undo. The detailed forms stay one tap away.
//

import PhotosUI
import SwiftUI

// MARK: - Draft and saving

/// One entry waiting to be logged.
struct CalmLogDraft: Identifiable, Equatable {
    var id = UUID()
    var kind: LogEntryKind
    var name: String
    var date: Date
    /// Meals and drinks: carbs in grams. Workouts: minutes.
    var amount: Double
    var calories: Double?
    var protein: Double?
    var fat: Double?
    var saturatedFat: Double?
    var cholesterol: Double?
    var sodium: Double?
    var fiber: Double?
    var sugar: Double?
    var items: [String] = []
    var details: String?
    /// Filled by the current estimate, so re-analysis can skip it.
    var isFullEstimate = false

    var summary: String {
        var parts: [String] = []
        if kind == .workout {
            parts.append(LogGlucoseResponse.durationText(minutes: Int(amount.rounded())))
        } else if calories == nil {
            // with an estimate, the nutrition grid under the card shows the numbers
            if amount > 0 { parts.append("\(Int(amount.rounded())) g carbs") }
        }
        let ago = Date().timeIntervalSince(date)
        parts.append(ago < 5 * 60 ? "now" : "\(ago.calmDurationText) ago")
        return parts.joined(separator: " · ")
    }

    /// A copy of a past meal or drink, at the time given.
    init(copying meal: CalmPastMeal, at date: Date = Date()) {
        let nutrition = meal.nutrition
        self.kind = meal.isDrink ? .drink : .meal
        self.name = meal.name
        self.date = date
        self.amount = meal.carbs
        self.calories = nutrition?.calories
        self.protein = nutrition?.protein
        self.fat = nutrition?.fat
        self.saturatedFat = nutrition?.saturatedFat
        self.cholesterol = nutrition?.cholesterol
        self.sodium = nutrition?.sodium
        self.fiber = nutrition?.fiber
        self.sugar = nutrition?.sugar
        self.items = nutrition?.items ?? []
        self.details = nutrition?.details
        self.isFullEstimate = (nutrition?.estimateVersion ?? 0) >= MealPhotoAnalyzer.estimateVersion
    }

    init(kind: LogEntryKind, name: String, date: Date = Date(), amount: Double) {
        self.kind = kind
        self.name = name
        self.date = date
        self.amount = amount
    }
}

/// Saves entries the same way the log form does.
enum CalmLogWriter {
    @discardableResult
    static func save(_ draft: CalmLogDraft, photo: Data?, coreDataManager: CoreDataManager) -> TreatmentEntry? {
        let value = draft.kind == .workout ? max(1, min(draft.amount, 24 * 60)) : max(0, draft.amount)
        let entry = TreatmentEntry(
            date: min(draft.date, Date()),
            value: value,
            treatmentType: draft.kind.treatmentType,
            nightscoutEventType: nil,
            enteredBy: ConstantsHomeView.applicationName,
            notes: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            nsManagedObjectContext: coreDataManager.mainManagedObjectContext
        )
        guard coreDataManager.saveChanges() else { return nil }
        if draft.kind.isFood {
            var nutrition = MealNutrition()
            nutrition.calories = draft.calories
            nutrition.protein = draft.protein
            nutrition.fat = draft.fat
            nutrition.saturatedFat = draft.saturatedFat
            nutrition.cholesterol = draft.cholesterol
            nutrition.sodium = draft.sodium
            nutrition.fiber = draft.fiber
            nutrition.sugar = draft.sugar
            nutrition.items = draft.items
            nutrition.details = draft.details
            nutrition.isDrink = draft.kind == .drink ? true : nil
            nutrition.estimateVersion = draft.isFullEstimate ? MealPhotoAnalyzer.estimateVersion : nil
            MealNutritionStore.save(nutrition, photo: photo, for: entry.objectID)
        }
        LogEntryEditorView.requestNightscoutSync()
        NotificationCenter.default.post(name: CalmCoachStore.didLogNotification, object: nil)
        return entry
    }

    /// Removes an entry just logged (Undo).
    static func undo(_ entry: TreatmentEntry, coreDataManager: CoreDataManager) {
        guard !entry.isDeleted, !entry.treatmentdeleted else { return }
        entry.treatmentdeleted = true
        entry.uploaded = false
        _ = coreDataManager.saveChanges()
        LogEntryEditorView.requestNightscoutSync()
        NotificationCenter.default.post(name: CalmCoachStore.didLogNotification, object: nil)
    }
}

// MARK: - Turning words or a photo into entries

enum CalmQuickLogParser {
    private struct Response: Decodable {
        struct Entry: Decodable {
            let kind: String
            let name: String
            let minutes_ago: Double
            let duration_minutes: Double
            let carbs_g: Double
            let calories_kcal: Double
            let protein_g: Double
            let fat_g: Double
            let saturated_fat_g: Double
            let fiber_g: Double
            let sugar_g: Double
            let cholesterol_mg: Double
            let sodium_mg: Double
            let items: [String]
        }
        let entries: [Entry]
        let note: String
    }

    private static let instructions = """
    You turn a quick note (and maybe a photo) into log entries for a glucose-tracking app: meals, \
    drinks and workouts. Split it into separate entries: one per meal or snack eaten together \
    (a drink had with that meal belongs to it), one per drink had on its own, one per workout. \
    Use the current time given to work out minutes_ago for each (0 if now or not said). \
    Names are short food-log titles like "Chicken salad" or "Protein shake" or "Walk".

    For meals and drinks, estimate nutrition as a nutrition label would: total carbs rounded to \
    5 g, calories, protein, fat, saturated fat, fiber, sugars, cholesterol (mg), sodium (mg), and \
    list the foods with portions in items, like "whey protein (1 scoop)". For a protein shake, \
    count the powder and what it was mixed with (water unless said). Set duration_minutes to 0.

    For workouts, set duration_minutes (30 if not said) and every nutrition number to 0, with \
    empty items. If nothing can be logged, return no entries and say why in note; otherwise note \
    is empty.
    """

    private static var schema: [String: Any] {
        let number: [String: Any] = ["type": "number"]
        let entry: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["kind", "name", "minutes_ago", "duration_minutes", "carbs_g", "calories_kcal", "protein_g", "fat_g", "saturated_fat_g", "fiber_g", "sugar_g", "cholesterol_mg", "sodium_mg", "items"],
            "properties": [
                "kind": ["type": "string", "enum": ["meal", "drink", "workout"]],
                "name": ["type": "string"],
                "minutes_ago": number, "duration_minutes": number,
                "carbs_g": number, "calories_kcal": number, "protein_g": number, "fat_g": number,
                "saturated_fat_g": number, "fiber_g": number, "sugar_g": number,
                "cholesterol_mg": number, "sodium_mg": number,
                "items": ["type": "array", "items": ["type": "string"]],
            ],
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["entries", "note"],
            "properties": ["entries": ["type": "array", "items": entry], "note": ["type": "string"]],
        ]
    }

    /// Returns the entries, or throws with the model's note when there was nothing to log.
    static func parse(text: String, jpeg: Data?) async throws -> [CalmLogDraft] {
        let provider = MealAIProvider.selected
        guard let key = AIKeyStore.value(provider) else { throw CalmCoachError.noKey }
        let now = Date()
        let prompt = "Current time: \(now.formatted(date: .complete, time: .shortened)).\n\n" + (text.isEmpty ? "Log what's in the photo." : text)
        let json: Data
        switch provider {
        case .anthropic: json = try await claude(prompt: prompt, jpeg: jpeg, key: key)
        case .openai: json = try await openAI(prompt: prompt, jpeg: jpeg, key: key)
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: json) else { throw CalmCoachError.unreadable }
        guard !response.entries.isEmpty else {
            throw CalmCoachError.network(response.note.isEmpty ? "Nothing to log there. Try saying what you had or did." : response.note)
        }
        return response.entries.map { item in
            let kind: LogEntryKind = item.kind == "workout" ? .workout : (item.kind == "drink" ? .drink : .meal)
            var draft = CalmLogDraft(
                kind: kind,
                name: item.name,
                date: now.addingTimeInterval(-max(0, item.minutes_ago) * 60),
                amount: kind == .workout ? max(1, item.duration_minutes) : (item.carbs_g / 5).rounded() * 5
            )
            if kind.isFood {
                draft.calories = item.calories_kcal.rounded()
                draft.protein = item.protein_g.rounded()
                draft.fat = item.fat_g.rounded()
                draft.saturatedFat = item.saturated_fat_g.rounded()
                draft.fiber = item.fiber_g.rounded()
                draft.sugar = item.sugar_g.rounded()
                draft.cholesterol = item.cholesterol_mg.rounded()
                draft.sodium = item.sodium_mg.rounded()
                draft.items = item.items
                draft.details = text.isEmpty ? nil : text
                draft.isFullEstimate = true
            }
            return draft
        }
    }

    private static func claude(prompt: String, jpeg: Data?, key: String) async throws -> Data {
        var content: [[String: Any]] = []
        if let jpeg {
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
        }
        content.append(["type": "text", "text": prompt])
        let body: [String: Any] = [
            "model": CalmCoachClient.claudeModel,
            "max_tokens": 4000,
            "thinking": ["type": "between_tools"],
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "system": instructions,
            "messages": [["role": "user", "content": content]],
        ]
        let json = try await post(URL(string: "https://api.anthropic.com/v1/messages")!, body: body, headers: ["x-api-key": key, "anthropic-version": "2026-10-21"], service: "Claude")
        if json["stop_reason"] as? String == "refusal" { throw CalmCoachError.refused }
        guard let text = (json["content"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "text" })?["text"] as? String else {
            throw CalmCoachError.unreadable
        }
        return Data(text.utf8)
    }

    private static func openAI(prompt: String, jpeg: Data?, key: String) async throws -> Data {
        var content: [[String: Any]] = [["type": "text", "text": prompt]]
        if let jpeg {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": "high"]])
        }
        let body: [String: Any] = [
            "model": MealPhotoAnalyzer.openAIModel,
            "max_completion_tokens": 8000,
            "messages": [["role": "system", "content": instructions], ["role": "user", "content": content]],
            "response_format": ["type": "json_schema", "json_schema": ["name": "log_entries", "strict": true, "schema": schema]],
        ]
        let json = try await post(URL(string: "https://api.openai.com/v1/chat/completions")!, body: body, headers: ["Authorization": "Bearer \(key)"], service: "OpenAI")
        let message = ((json["choices"] as? [[String: Any]])?.first?["message"]) as? [String: Any]
        if message?["refusal"] as? String != nil { throw CalmCoachError.refused }
        guard let text = message?["content"] as? String else { throw CalmCoachError.unreadable }
        return Data(text.utf8)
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
        guard status == 200, let json else {
            let error = json?["error"] as? [String: Any]
            switch status {
            case 401, 403: throw CalmCoachError.badKey
            case 429, 500...599: throw CalmCoachError.busy
            default: throw CalmCoachError.network((error?["message"] as? String) ?? "\(service) returned an error (\(status)).")
            }
        }
        return json
    }
}

// MARK: - Screen

struct CalmQuickLogView: View {
    let coreDataManager: CoreDataManager
    /// Closes the sheet after logging.
    let onSave: () -> Void
    let onCancel: () -> Void
    /// The detailed meal, drink, workout and other forms.
    let moreOptions: AnyView

    @State private var text = ""
    @State private var photo: UIImage?
    @State private var isParsing = false
    @State private var errorText: String?
    @State private var drafts: [CalmLogDraft] = []
    @State private var editing: CalmLogDraft?
    @State private var recents: [CalmMealGroup] = []
    @State private var loggedCount = 0
    @State private var toast: (text: String, entry: TreatmentEntry)?
    @State private var toastTask: Task<Void, Never>?
    @State private var showsLibrary = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var showsKeySheet = false
    @StateObject private var dictation = MealDictation()
    @FocusState private var textFocused: Bool

    private static let workouts: [(String, Double)] = [("Walk", 30), ("Run", 30), ("Strength", 45), ("Cycle", 45), ("Yoga", 30)]

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                composer
                if !drafts.isEmpty { readyToLog }
                if !recents.isEmpty { againSection }
                workoutSection
                NavigationLink {
                    moreOptions
                } label: {
                    HStack {
                        Label("More options", systemImage: "slider.horizontal.3")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .bottom) { toastView }
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(loggedCount > 0 ? "Done" : "Cancel") { loggedCount > 0 ? onSave() : onCancel() }
            }
        }
        .photosPicker(isPresented: $showsLibrary, selection: $libraryItem, matching: .images, preferredItemEncoding: .current)
        .onChange(of: libraryItem) { item in
            guard let item else { return }
            Task {
                if let loaded = await MealPhotoLoader.load(item) {
                    await MainActor.run { photo = loaded.image }
                } else {
                    await MainActor.run { errorText = MealPhotoLoader.failureMessage }
                }
                await MainActor.run { libraryItem = nil }
            }
        }
        .sheet(item: $editing) { draft in
            NavigationStack {
                LogEntryEditorView(coreDataManager: coreDataManager, kind: draft.kind, entry: nil, draft: draft, draftPhoto: drafts.first?.id == draft.id ? photo : nil, onSave: {
                    drafts.removeAll { $0.id == draft.id }
                    loggedCount += 1
                    editing = nil
                    if drafts.isEmpty { onSave() }
                }, onCancel: { editing = nil })
            }
            .colorScheme(.dark)
        }
        .sheet(isPresented: $showsKeySheet) {
            MealAISettingsSheet(onSaved: parse)
        }
        .onAppear {
            recents = Array(CalmMealLibrary.load(coreDataManager: coreDataManager, readings: nil, days: 30).groups.prefix(10))
            if recents.isEmpty { textFocused = true }
        }
        .onDisappear { dictation.stop() }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What did you have or do?")
                .font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                TextField("Chicken salad and a latte 20 min ago, then a 30 min walk", text: $text, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($textFocused)
                    .submitLabel(.done)
                if let photo {
                    HStack(spacing: 10) {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Text("Photo added").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button { self.photo = nil } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Remove photo")
                    }
                }
                HStack(spacing: 18) {
                    if MealCameraPresenter.isAvailable {
                        Button { MealCameraPresenter.present { photo = $0 } } label: { Image(systemName: "camera.fill") }
                            .accessibilityLabel("Take a photo")
                    }
                    Button { showsLibrary = true } label: { Image(systemName: "photo.on.rectangle") }
                        .accessibilityLabel("Choose a photo")
                    Button { dictation.toggle(text: $text) } label: {
                        Image(systemName: dictation.isListening ? "stop.circle.fill" : "mic.fill")
                            .foregroundStyle(dictation.isListening ? Color(.systemRed) : CalmHomePalette.line)
                    }
                    .accessibilityLabel(dictation.isListening ? "Stop listening" : "Say it")
                    Spacer()
                    Button(action: parse) {
                        HStack(spacing: 6) {
                            if isParsing { ProgressView().tint(.white) }
                            Text(isParsing ? "Kelex is reading…" : "Log it").font(.headline)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(canParse ? CalmHomePalette.line : Color(.tertiaryLabel)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canParse)
                }
                .font(.system(size: 20))
                .foregroundStyle(CalmHomePalette.line)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemBackground)))

            if dictation.isListening {
                Text("Listening… tap stop when you're done.").font(.footnote).foregroundStyle(.secondary)
            }
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(Color(.systemOrange))
            }
        }
    }

    private var canParse: Bool { (!trimmed.isEmpty || photo != nil) && !isParsing }

    private func parse() {
        guard canParse else { return }
        dictation.stop()
        textFocused = false
        errorText = nil
        // without a key, words alone still log as a named meal
        guard AIKeyStore.isSet(MealAIProvider.selected) else {
            if photo == nil, !trimmed.isEmpty {
                drafts.append(CalmLogDraft(kind: .meal, name: trimmed, amount: 0))
                text = ""
                errorText = "Add a Claude or OpenAI key to have carbs, nutrition and times filled in for you."
            } else {
                showsKeySheet = true
            }
            return
        }
        isParsing = true
        let words = trimmed
        let jpeg = photo.flatMap { MealPhotoAnalyzer.preparedJPEG(from: $0) }
        Task {
            do {
                let parsed = try await CalmQuickLogParser.parse(text: words, jpeg: jpeg)
                await MainActor.run {
                    drafts = parsed
                    text = ""
                    isParsing = false
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } catch {
                await MainActor.run {
                    isParsing = false
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    if case CalmCoachError.badKey = error { showsKeySheet = true }
                }
            }
        }
    }

    // MARK: Ready to log

    private var readyToLog: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                KelexAvatar(size: 24)
                Text("Kelex prepared these").font(.headline)
            }
            ForEach(drafts) { draft in
              VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: draft.kind.systemImage)
                        .font(.system(size: 18))
                        .foregroundStyle(draft.kind.tint)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.name).font(.body.weight(.semibold)).lineLimit(2)
                        Text(draft.summary).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("Edit") { editing = draft }
                        .font(.subheadline.weight(.semibold))
                    Button {
                        withAnimation { drafts.removeAll { $0.id == draft.id } }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Remove \(draft.name)")
                }
                if draft.kind.isFood {
                    MealNutritionGrid(
                        calories: draft.calories, carbs: draft.amount, sugar: draft.sugar,
                        fiber: draft.fiber, protein: draft.protein, fat: draft.fat,
                        saturatedFat: draft.saturatedFat, cholesterol: draft.cholesterol, sodium: draft.sodium
                    )
                }
              }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemBackground)))
            }
            Button(action: logAll) {
                Text(drafts.count == 1 ? "Log it" : "Log all \(drafts.count)")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(CalmHomePalette.line))
            }
            .buttonStyle(.plain)
        }
    }

    private func logAll() {
        let jpeg = photo.flatMap { MealPhotoAnalyzer.preparedJPEG(from: $0, maxDimension: 640) }
        // the photo goes with the first meal or drink
        let photoDraftID = drafts.first(where: { $0.kind.isFood })?.id
        var saved = 0
        for draft in drafts {
            if CalmLogWriter.save(draft, photo: draft.id == photoDraftID ? jpeg : nil, coreDataManager: coreDataManager) != nil { saved += 1 }
        }
        guard saved > 0 else {
            errorText = "Couldn't save. Try again."
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onSave()
    }

    // MARK: One-tap

    private var againSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Have it again").font(.headline)
            FlowChips(items: recents.map { group in
                (id: group.id, title: group.name, symbol: group.isDrink ? LogEntryKind.drink.systemImage : "fork.knife", tint: group.isDrink ? LogEntryKind.drink.tint : LogEntryKind.meal.tint)
            }) { id in
                guard let group = recents.first(where: { $0.id == id }) else { return }
                let template = group.template
                let photoData = MealNutritionStore.photo(for: template.snapshot.objectID).flatMap { $0.jpegData(compressionQuality: 0.8) }
                logNow(CalmLogDraft(copying: template), photo: photoData)
            }
            Text("Logs it now with the same carbs and nutrition. Edit it later from the log if needed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var workoutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Workout").font(.headline)
            FlowChips(items: Self.workouts.map { (id: $0.0, title: "\($0.0) \(Int($0.1)) min", symbol: "figure.run", tint: LogEntryKind.workout.tint) }) { id in
                guard let workout = Self.workouts.first(where: { $0.0 == id }) else { return }
                logNow(CalmLogDraft(kind: .workout, name: workout.0, date: Date().addingTimeInterval(-workout.1 * 60), amount: workout.1), photo: nil)
            }
        }
    }

    private func logNow(_ draft: CalmLogDraft, photo: Data?) {
        guard let entry = CalmLogWriter.save(draft, photo: photo, coreDataManager: coreDataManager) else {
            errorText = "Couldn't save. Try again."
            return
        }
        loggedCount += 1
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.spring(response: 0.3)) { toast = ("Logged \(draft.name)", entry) }
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await MainActor.run { withAnimation { toast = nil } }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 12) {
                KelexAvatar(size: 26)
                Text(toast.text).lineLimit(1)
                Spacer()
                Button("Undo") {
                    CalmLogWriter.undo(toast.entry, coreDataManager: coreDataManager)
                    loggedCount = max(0, loggedCount - 1)
                    withAnimation { self.toast = nil }
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(CalmHomePalette.steadyPill)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Capsule().fill(CalmHomePalette.hero))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Chips that wrap onto new lines.
private struct FlowChips: View {
    let items: [(id: String, title: String, symbol: String, tint: Color)]
    let tap: (String) -> Void

    var body: some View {
        CalmFlowLayout(spacing: 8) {
            ForEach(items, id: \.id) { item in
                Button { tap(item.id) } label: {
                    Label(item.title, systemImage: item.symbol)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Lays children out left to right, wrapping to new rows.
struct CalmFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
