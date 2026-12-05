//
//  MealPhoto.swift
//  xdrip
//
//  Fork: photograph a meal and let Claude estimate what it is, its carbs, protein, fat and
//  calories. The estimate only fills in the meal form; nothing is saved until the person saves.
//

import CoreData
import CryptoKit
import Foundation
import ImageIO
import PhotosUI
import Security
import SwiftUI
import UIKit

// MARK: - API key

/// The person's own Anthropic API key, kept in the Keychain on this phone.
enum ClaudeAPIKey {
    private static let service = "xdrip.claude.api"
    private static let account = "apiKey"

    static var value: String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static var isSet: Bool { value != nil }

    static func save(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Estimate

struct MealEstimate: Codable, Equatable {
    struct Item: Codable, Equatable, Hashable {
        let food: String
        let portion: String
        let carbs_g: Double
    }

    let is_food: Bool
    let name: String
    let items: [Item]
    let carbs_g: Double
    let protein_g: Double
    let fat_g: Double
    let calories_kcal: Double
    let confidence: String
    let notes: String
}

enum MealPhotoError: LocalizedError {
    case noKey, badKey, busy, refused, notFood, network(String), unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your Anthropic API key to estimate meals from photos."
        case .badKey: return "Your Anthropic API key was not accepted. Check it and try again."
        case .busy: return "Claude is busy right now. Try again in a moment."
        case .refused: return "Claude couldn't estimate this photo."
        case .notFood: return "That doesn't look like food. Try another photo."
        case .network(let message): return message
        case .unreadable: return "The estimate came back in an unexpected form. Try again."
        }
    }
}

/// Sends one meal photo to Claude and reads back a structured estimate.
enum MealPhotoAnalyzer {
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let model = "claude-opus-5-5"

    private static let systemPrompt = """
    You estimate the nutrition of a meal from a photo, for someone who tracks their glucose and \
    logs meals to see how food affects it. Carbohydrates matter most.

    Identify each food you can see. Judge portions from visual cues such as plate and bowl size, \
    utensils, hands and packaging; when a portion is unclear, assume a typical home or restaurant \
    serving and say so. Give total carbohydrate in grams (not net carbs), protein, fat and calories \
    for everything in the photo, rounding carbs to the nearest 5 g. Use notes for anything that \
    changes the estimate a lot but can't be seen, such as sauces, sugar in drinks, or food hidden \
    under other food. Keep notes to one or two short sentences.

    The name is a short title someone would write in a food log, like "Chicken burrito bowl" or \
    "Oatmeal with berries". Confidence is high when the foods and portions are clear, medium when \
    one of them is uncertain, low when both are. If the photo is not of food or drink, set is_food \
    to false and every number to 0.
    """

    private static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["is_food", "name", "items", "carbs_g", "protein_g", "fat_g", "calories_kcal", "confidence", "notes"],
        "properties": [
            "is_food": ["type": "boolean"],
            "name": ["type": "string"],
            "items": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["food", "portion", "carbs_g"],
                    "properties": [
                        "food": ["type": "string"],
                        "portion": ["type": "string"],
                        "carbs_g": ["type": "number"],
                    ],
                ],
            ],
            "carbs_g": ["type": "number"],
            "protein_g": ["type": "number"],
            "fat_g": ["type": "number"],
            "calories_kcal": ["type": "number"],
            "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
            "notes": ["type": "string"],
        ],
    ]

    static func analyze(jpeg: Data, hint: String?) async throws -> MealEstimate {
        guard let key = ClaudeAPIKey.value else { throw MealPhotoError.noKey }

        var text = "Estimate this meal."
        if let hint, !hint.isEmpty { text += " The person called it \"\(hint)\"." }

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": systemPrompt,
            "output_config": [
                "effort": "medium",
                "format": ["type": "json_schema", "schema": schema],
            ],
            // if Claude declines the photo, let the API retry it on its recommended fallback model
            "fallbacks": "default",
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]],
                    ["type": "text", "text": text],
                ],
            ]],
        ]

        var request = URLRequest(url: endpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw MealPhotoError.network("Couldn't reach Claude. Check your connection and try again.")
        }

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            switch status {
            case 401, 403: throw MealPhotoError.badKey
            case 429, 500...599: throw MealPhotoError.busy
            default:
                let message = ((json?["error"] as? [String: Any])?["message"] as? String) ?? "Claude returned an error (\(status))."
                throw MealPhotoError.network(message)
            }
        }

        guard let json else { throw MealPhotoError.unreadable }
        if json["stop_reason"] as? String == "refusal" { throw MealPhotoError.refused }

        // structured output arrives as one text block holding the JSON
        let blocks = json["content"] as? [[String: Any]] ?? []
        guard let text = blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let estimate = try? JSONDecoder().decode(MealEstimate.self, from: Data(text.utf8)) else {
            throw MealPhotoError.unreadable
        }
        guard estimate.is_food else { throw MealPhotoError.notFood }
        return estimate
    }

    /// Shrinks a photo to a size that is plenty for recognising food and quick to upload.
    static func preparedJPEG(from image: UIImage, maxDimension: CGFloat = 1280) -> Data? {
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.75)
    }

    /// When the photo was taken, from its EXIF data (library photos keep this).
    static func captureDate(of data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: original)
    }
}

// MARK: - Stored nutrition and photos

/// Calories, protein, fat and the photo for a meal, kept beside the Log entry (keyed by its
/// Core Data object ID), since the entry itself only has room for carbs and a name.
struct MealNutrition: Codable, Equatable {
    var calories: Double?
    var protein: Double?
    var fat: Double?
    var items: [String] = []
    var confidence: String?
    var photoFile: String?
}

enum MealNutritionStore {
    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("MealNutrition", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var indexURL: URL { directory.appendingPathComponent("index.json") }
    private static var cache: [String: MealNutrition]?

    static func key(for objectID: NSManagedObjectID) -> String {
        objectID.uriRepresentation().absoluteString
    }

    static func all() -> [String: MealNutrition] {
        if let cache { return cache }
        let loaded = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode([String: MealNutrition].self, from: $0) } ?? [:]
        cache = loaded
        return loaded
    }

    static func nutrition(for objectID: NSManagedObjectID) -> MealNutrition? {
        all()[key(for: objectID)]
    }

    static func save(_ nutrition: MealNutrition?, photo: Data?, for objectID: NSManagedObjectID) {
        var index = all()
        let key = key(for: objectID)
        var record = nutrition
        if let photo, record != nil {
            let file = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24) + ".jpg"
            try? photo.write(to: directory.appendingPathComponent(String(file)), options: .atomic)
            record?.photoFile = String(file)
        } else if record?.photoFile == nil {
            record?.photoFile = index[key]?.photoFile
        }
        index[key] = record
        cache = index
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    static func photo(for objectID: NSManagedObjectID) -> UIImage? {
        guard let file = nutrition(for: objectID)?.photoFile else { return nil }
        return UIImage(contentsOfFile: directory.appendingPathComponent(file).path)
    }
}

// MARK: - Camera

/// The system camera, for taking a photo of a meal.
struct MealCameraPicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: MealCameraPicker
        init(_ parent: MealCameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onPick(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - API key sheet

extension ClaudeAPIKey {
    /// Where keys are created in the Anthropic Console.
    static let consoleKeysURL = URL(string: "https://console.anthropic.com/settings/keys")!

    /// Rough shape check so a stray clipboard or link value isn't saved as a key.
    static func looksValid(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("sk-ant-") && trimmed.count > 20 && !trimmed.contains(" ")
    }

    /// "sk-ant-…a1b2", for confirming a key without showing it.
    static func masked(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return "sk-ant-…" + trimmed.suffix(4)
    }

    /// A key carried by `xdripswift://claude-key?key=sk-ant-…`, if this is such a link.
    static func key(fromLink url: URL) -> String? {
        guard url.scheme?.lowercased() == "xdripswift", url.host?.lowercased() == "claude-key",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "key" })?.value,
              looksValid(value) else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ClaudeAPIKeySheet: View {
    var onSaved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var key = ""

    private var canSave: Bool { ClaudeAPIKey.looksValid(key) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        openURL(ClaudeAPIKey.consoleKeysURL)
                    } label: {
                        Label("Get a key from Anthropic", systemImage: "arrow.up.right.square")
                    }
                } footer: {
                    Text("Opens the Anthropic Console. Sign in, choose Create Key, copy it, then come back here and tap Paste.")
                }

                Section {
                    HStack {
                        SecureField("sk-ant-…", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { strings in
                            if let pasted = strings.first { key = pasted.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        .labelStyle(.titleOnly)
                        .buttonBorderShape(.capsule)
                    }
                    if !key.isEmpty {
                        Text(canSave ? "Key \(ClaudeAPIKey.masked(key)) ready to save" : "That doesn't look like an Anthropic API key (they start with sk-ant-).")
                            .font(.footnote)
                            .foregroundStyle(canSave ? Color.secondary : Color(.systemOrange))
                    }
                } footer: {
                    Text("Meal photos are sent to Anthropic's Claude to estimate carbs and calories, billed to your own Anthropic account. The key is stored only in this phone's Keychain.")
                }

                if ClaudeAPIKey.isSet {
                    Section {
                        Button("Remove saved key", role: .destructive) {
                            ClaudeAPIKey.save("")
                            dismiss()
                        }
                    } footer: {
                        Text("A key is saved: \(ClaudeAPIKey.value.map(ClaudeAPIKey.masked) ?? "").")
                    }
                }
            }
            .navigationTitle("Claude API key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        ClaudeAPIKey.save(key)
                        dismiss()
                        onSaved()
                    }
                    .disabled(!canSave)
                }
            }
        }
        .colorScheme(.dark)
    }
}

/// Shown when an `xdripswift://claude-key?key=…` link is opened. Any web page or message could
/// open such a link, so the key is only saved after the person confirms it here.
struct ClaudeKeyLinkConfirmView: View {
    let key: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "key.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(ConstantsGlucoseChart.carbsTreatmentColor)
                    .padding(.top, 24)
                Text("Use this Claude API key?")
                    .font(.title3.weight(.semibold))
                Text(ClaudeAPIKey.masked(key))
                    .font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                Text(ClaudeAPIKey.isSet
                     ? "It replaces the key already saved. Only save it if you opened this link yourself."
                     : "xDrip will use it to estimate meals from photos. Only save it if you opened this link yourself.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
                Button {
                    ClaudeAPIKey.save(key)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dismiss()
                } label: {
                    Text("Save key").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 24)
                Button("Not now") { dismiss() }
                    .padding(.bottom, 16)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
        .colorScheme(.dark)
    }
}

/// Identifiable wrapper so the confirmation can be presented with `.sheet(item:)`.
struct ClaudeKeyLink: Identifiable {
    let key: String
    var id: String { key }
}

// MARK: - Meal form section

/// Top of the meal form: take or choose a photo, then show Claude's estimate.
struct MealPhotoSection: View {
    @Binding var image: UIImage?
    @Binding var estimate: MealEstimate?
    /// Meal name typed so far, passed to Claude as a hint.
    let hint: String
    /// Called with the estimate, and the photo's capture time when it came from the library.
    let onEstimate: (MealEstimate, Date?) -> Void

    @State private var isAnalyzing = false
    @State private var errorText: String?
    @State private var showsCamera = false
    @State private var showsKeySheet = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var pendingJPEG: Data?
    @State private var pendingCaptureDate: Date?

    var body: some View {
        Section {
            if let image {
                HStack(alignment: .top, spacing: 12) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        if isAnalyzing {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Estimating…").foregroundStyle(.secondary)
                            }
                        } else if let estimate {
                            estimateSummary(estimate)
                        } else if let errorText {
                            Text(errorText).font(.subheadline).foregroundStyle(Color(.systemOrange))
                            if pendingJPEG != nil {
                                Button("Try again") { analyzePending() }.font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            }

            HStack(spacing: 10) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { showsCamera = true } label: {
                        Label(image == nil ? "Take photo" : "Retake", systemImage: "camera.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                PhotosPicker(selection: $libraryItem, matching: .images) {
                    Label(image == nil ? "Choose photo" : "Choose another", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .disabled(isAnalyzing)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        } footer: {
            if let estimate {
                Text("Estimated by Claude from the photo (\(estimate.confidence) confidence). Check the carbs before saving.\(estimate.notes.isEmpty ? "" : " " + estimate.notes)")
            } else if image == nil {
                Text("Snap your meal and Claude will estimate its carbs and calories.")
            }
        }
        .fullScreenCover(isPresented: $showsCamera) {
            MealCameraPicker { picked in use(picked, captureDate: nil) }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showsKeySheet) {
            ClaudeAPIKeySheet(onSaved: analyzePending)
        }
        .onChange(of: libraryItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data) {
                    await MainActor.run { use(picked, captureDate: MealPhotoAnalyzer.captureDate(of: data)) }
                }
                await MainActor.run { libraryItem = nil }
            }
        }
    }

    private func estimateSummary(_ estimate: MealEstimate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(estimate.name).font(.headline)
            Text("\(Int(estimate.carbs_g.rounded())) g carbs · \(Int(estimate.calories_kcal.rounded())) kcal")
                .font(.subheadline.weight(.semibold))
            Text("\(Int(estimate.protein_g.rounded())) g protein · \(Int(estimate.fat_g.rounded())) g fat")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !estimate.items.isEmpty {
                Text(estimate.items.map { "\($0.food) (\($0.portion))" }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func use(_ picked: UIImage, captureDate: Date?) {
        image = picked
        estimate = nil
        errorText = nil
        pendingJPEG = MealPhotoAnalyzer.preparedJPEG(from: picked)
        pendingCaptureDate = captureDate
        analyzePending()
    }

    private func analyzePending() {
        guard let jpeg = pendingJPEG else { return }
        guard ClaudeAPIKey.isSet else {
            errorText = MealPhotoError.noKey.errorDescription
            showsKeySheet = true
            return
        }
        isAnalyzing = true
        errorText = nil
        let hint = hint
        Task {
            do {
                let result = try await MealPhotoAnalyzer.analyze(jpeg: jpeg, hint: hint)
                await MainActor.run {
                    isAnalyzing = false
                    estimate = result
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onEstimate(result, pendingCaptureDate)
                }
            } catch {
                await MainActor.run {
                    isAnalyzing = false
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    if case MealPhotoError.badKey = error { showsKeySheet = true }
                }
            }
        }
    }
}
