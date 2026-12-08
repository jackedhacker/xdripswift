//
//  MealPhoto.swift
//  xdrip
//
//  Fork: photograph a meal and let Claude or OpenAI estimate what it is, its carbs, protein, fat and
//  calories. The estimate only fills in the meal form; nothing is saved until the person saves.
//

import AVFoundation
import CoreData
import CryptoKit
import Foundation
import ImageIO
import PhotosUI
import Security
import Speech
import SwiftUI
import UIKit

// MARK: - Providers and keys

/// Which AI service estimates meals from photos. Each uses the person's own API key.
enum MealAIProvider: String, CaseIterable, Identifiable {
    case anthropic, openai

    var id: String { rawValue }

    /// Name in sentences and buttons.
    var name: String { self == .anthropic ? "Claude" : "OpenAI" }
    var company: String { self == .anthropic ? "Anthropic" : "OpenAI" }

    var keysURL: URL {
        self == .anthropic
            ? URL(string: "https://console.anthropic.com/settings/keys")!
            : URL(string: "https://platform.openai.com/api-keys")!
    }

    var keyPlaceholder: String { self == .anthropic ? "sk-ant-…" : "sk-…" }

    /// `xdripswift://<linkHost>?key=…`
    var linkHost: String { self == .anthropic ? "claude-key" : "openai-key" }

    private static let selectedKey = "mealPhotoProvider"

    /// The provider meal photos go to: the one chosen, or else whichever has a key.
    static var selected: MealAIProvider {
        get {
            if let raw = UserDefaults.standard.string(forKey: selectedKey), let chosen = MealAIProvider(rawValue: raw) { return chosen }
            return allCases.first { AIKeyStore.isSet($0) } ?? .anthropic
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: selectedKey) }
    }
}

/// API keys, kept in this phone's Keychain (never synced, never in backups).
enum AIKeyStore {
    private static func service(_ provider: MealAIProvider) -> String {
        // the Claude key keeps the service name it was first saved under
        provider == .anthropic ? "xdrip.claude.api" : "xdrip.openai.api"
    }

    private static let account = "apiKey"

    static func value(_ provider: MealAIProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(provider),
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func isSet(_ provider: MealAIProvider) -> Bool { value(provider) != nil }

    /// Saves the key; an empty string removes it.
    static func save(_ key: String, for provider: MealAIProvider) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(provider),
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Rough shape check so a stray clipboard or link value isn't saved as a key.
    static func looksValid(_ key: String, for provider: MealAIProvider) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 20, !trimmed.contains(" ") else { return false }
        switch provider {
        case .anthropic: return trimmed.hasPrefix("sk-ant-")
        case .openai: return trimmed.hasPrefix("sk-") && !trimmed.hasPrefix("sk-ant-")
        }
    }

    /// "sk-ant-…a1b2", for confirming a key without showing it.
    static func masked(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.hasPrefix("sk-ant-") ? "sk-ant-" : (trimmed.hasPrefix("sk-proj-") ? "sk-proj-" : "sk-")
        return prefix + "…" + trimmed.suffix(4)
    }

    /// A key carried by `xdripswift://claude-key?key=…` or `xdripswift://openai-key?key=…`.
    static func link(from url: URL) -> IncomingAIKey? {
        guard url.scheme?.lowercased() == "xdripswift",
              let provider = MealAIProvider.allCases.first(where: { $0.linkHost == url.host?.lowercased() }),
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "key" })?.value,
              looksValid(value, for: provider) else { return nil }
        return IncomingAIKey(provider: provider, key: value.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A key that arrived by link, waiting for the person to confirm it.
struct IncomingAIKey: Identifiable {
    let provider: MealAIProvider
    let key: String
    var id: String { provider.rawValue + key }
}

// MARK: - Estimate

struct MealEstimate: Codable, Equatable {
    struct Item: Codable, Equatable, Hashable {
        let food: String
        let portion: String
        let carbs_g: Double
    }

    let is_food: Bool
    /// Mainly a beverage: coffee, shake, soda, juice, beer, wine…
    let is_drink: Bool
    let name: String
    let items: [Item]
    let calories_kcal: Double
    let carbs_g: Double
    let fiber_g: Double
    let sugar_g: Double
    let protein_g: Double
    let fat_g: Double
    let saturated_fat_g: Double
    let cholesterol_mg: Double
    let sodium_mg: Double
    /// How much and how fast this meal is likely to raise glucose: low, medium or high.
    let glucose_impact: String
    let glucose_impact_reason: String
    let confidence: String
    let notes: String
}

enum MealPhotoError: LocalizedError {
    case noKey, badKey, busy, refused, notFood, network(String), unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add an API key to estimate meals from photos."
        case .badKey: return "Your \(MealAIProvider.selected.company) API key was not accepted. Check it and try again."
        case .busy: return "\(MealAIProvider.selected.name) is busy right now. Try again in a moment."
        case .refused: return "\(MealAIProvider.selected.name) couldn't estimate this photo."
        case .notFood: return "That doesn't look like food. Try another photo."
        case .network(let message): return message
        case .unreadable: return "The estimate came back in an unexpected form. Try again."
        }
    }
}

/// Sends one meal photo to Claude and reads back a structured estimate.
enum MealPhotoAnalyzer {
    /// Raised whenever the estimate gains fields, so older meals can be re-analyzed.
    /// 1: carbs, calories, protein, fat. 2: full nutrition panel and items. 3: drinks.
    static let estimateVersion = 3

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

    Also estimate fiber, total sugars, saturated fat, cholesterol (mg) and sodium (mg), the way a \
    nutrition label would. Rate glucose_impact as low, medium or high for how much and how fast the \
    meal is likely to raise blood glucose, weighing carbs against fiber, protein and fat (which slow \
    it); glucose_impact_reason is one short phrase, like "white rice and juice, little fiber".

    The person may describe the meal in words. Trust the description over the photo for what a \
    photo can't show: how much they ate, ingredients, brands, cooking method, sides not pictured. \
    If there is no photo, estimate from the description alone.

    The name is a short title someone would write in a food log, like "Chicken burrito bowl" or \
    "Oatmeal with berries". Confidence is high when the foods and portions are clear, medium when \
    one of them is uncertain, low when both are. If what you're given is not food or drink, set \
    is_food to false and every number to 0. Drinks count as food: set is_food true and is_drink \
    true for anything that is mainly a beverage, such as coffee, tea, a protein shake, smoothie, \
    soda, juice, beer, wine or a cocktail. For a protein shake, use the powder and the liquid it \
    was mixed with (water unless described).
    """

    private static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": [
            "is_food", "is_drink", "name", "items", "calories_kcal", "carbs_g", "fiber_g", "sugar_g", "protein_g", "fat_g",
            "saturated_fat_g", "cholesterol_mg", "sodium_mg", "glucose_impact", "glucose_impact_reason", "confidence", "notes",
        ],
        "properties": [
            "is_food": ["type": "boolean"],
            "is_drink": ["type": "boolean"],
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
            "calories_kcal": ["type": "number"],
            "carbs_g": ["type": "number"],
            "fiber_g": ["type": "number"],
            "sugar_g": ["type": "number"],
            "protein_g": ["type": "number"],
            "fat_g": ["type": "number"],
            "saturated_fat_g": ["type": "number"],
            "cholesterol_mg": ["type": "number"],
            "sodium_mg": ["type": "number"],
            "glucose_impact": ["type": "string", "enum": ["low", "medium", "high"]],
            "glucose_impact_reason": ["type": "string"],
            "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
            "notes": ["type": "string"],
        ],
    ]

    /// OpenAI model used for meal photos; changeable in the meal photo settings.
    static var openAIModel: String {
        get { UserDefaults.standard.string(forKey: "openAIMealModel").flatMap { $0.isEmpty ? nil : $0 } ?? "gpt-5" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "openAIMealModel") }
    }

    /// Estimates a meal from a photo, a description, or both (at least one is needed).
    static func analyze(jpeg: Data?, hint: String?, details: String?) async throws -> MealEstimate {
        let provider = MealAIProvider.selected
        guard let key = AIKeyStore.value(provider) else { throw MealPhotoError.noKey }

        var text = jpeg == nil ? "Estimate this meal. There is no photo." : "Estimate this meal."
        if let hint, !hint.isEmpty { text += " The person called it \"\(hint)\"." }
        if let details, !details.isEmpty { text += "\n\nTheir description: \(details)" }

        switch provider {
        case .anthropic: return try await analyzeWithClaude(jpeg: jpeg, text: text, key: key)
        case .openai: return try await analyzeWithOpenAI(jpeg: jpeg, text: text, key: key)
        }
    }

    private static func analyzeWithClaude(jpeg: Data?, text: String, key: String) async throws -> MealEstimate {
        var content: [[String: Any]] = []
        if let jpeg {
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
        }
        content.append(["type": "text", "text": text])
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
            "messages": [["role": "user", "content": content]],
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

    private static let openAIEndpoint = URL(string: "https://api.openai.com/v1/chat/completions")!

    private static func analyzeWithOpenAI(jpeg: Data?, text: String, key: String) async throws -> MealEstimate {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let jpeg {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": "high"]])
        }
        let body: [String: Any] = [
            "model": openAIModel,
            "max_completion_tokens": 16000,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": content],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "meal_estimate", "strict": true, "schema": schema],
            ],
        ]

        var request = URLRequest(url: openAIEndpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw MealPhotoError.network("Couldn't reach OpenAI. Check your connection and try again.")
        }

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let error = json?["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? "OpenAI returned an error (\(status))."
            switch status {
            case 401, 403: throw MealPhotoError.badKey
            // 429 is also how OpenAI reports an account with no credit, so pass its message on
            case 429 where (error?["code"] as? String) == "insufficient_quota": throw MealPhotoError.network(message)
            case 429, 500...599: throw MealPhotoError.busy
            default: throw MealPhotoError.network(message)
            }
        }

        guard let message = ((json?["choices"] as? [[String: Any]])?.first?["message"]) as? [String: Any] else {
            throw MealPhotoError.unreadable
        }
        if let refusal = message["refusal"] as? String, !refusal.isEmpty { throw MealPhotoError.refused }
        guard let content = message["content"] as? String,
              let estimate = try? JSONDecoder().decode(MealEstimate.self, from: Data(content.utf8)) else {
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
    var saturatedFat: Double?
    var cholesterol: Double?
    var sodium: Double?
    var fiber: Double?
    var sugar: Double?
    var glucoseImpact: String?
    var glucoseImpactReason: String?
    /// What the person wrote about the meal for the estimate.
    var details: String?
    var items: [String] = []
    var confidence: String?
    var photoFile: String?
    /// Logged as a drink rather than a meal.
    var isDrink: Bool? = nil
    /// Which version of the estimate filled this in (see `MealPhotoAnalyzer.estimateVersion`), so
    /// older meals can be brought up to date.
    var estimateVersion: Int? = nil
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

    static func isDrink(_ objectID: NSManagedObjectID) -> Bool {
        nutrition(for: objectID)?.isDrink == true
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
/// Opens the camera straight from UIKit, on top of whatever is showing. Presenting it from a
/// SwiftUI form row could tear the form down, and full-size photos (up to 48 MP) could run the
/// app out of memory, so the picture is shrunk as soon as it's taken.
final class MealCameraPresenter: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private static var current: MealCameraPresenter?
    private let onPick: (UIImage) -> Void

    private init(onPick: @escaping (UIImage) -> Void) {
        self.onPick = onPick
    }

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    static func present(onPick: @escaping (UIImage) -> Void, attempt: Int = 0) {
        guard isAvailable, let top = topViewController() else { return }
        // a menu or sheet still animating would make UIKit ignore the request, so wait for it
        if top.transitionCoordinator != nil || top.isBeingPresented || top.isBeingDismissed, attempt < 5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { present(onPick: onPick, attempt: attempt + 1) }
            return
        }
        let presenter = MealCameraPresenter(onPick: onPick)
        current = presenter
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = presenter
        picker.modalPresentationStyle = .fullScreen
        top.present(picker, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = autoreleasepool { (info[.originalImage] as? UIImage).map { $0.calmDownscaled(maxDimension: 2048) } }
        picker.dismiss(animated: true) {
            if let image { self.onPick(image) }
            Self.current = nil
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { Self.current = nil }
    }
}

/// Loads a photo picked from the library without ever decoding it at full size: a 48 MP photo
/// decoded whole needs about 200 MB, enough for iOS to close the app. ImageIO reads a small copy
/// straight from the file instead, off the main thread.
enum MealPhotoLoader {
    static let failureMessage = "Couldn't load that photo. If it's in iCloud, open it in Photos first, then try again."

    /// A photo that is still downloading from iCloud, or still being handed over by the picker,
    /// often fails the first request and works a moment later, so try a few times before giving up.
    static func load(_ item: PhotosPickerItem, maxDimension: CGFloat = 2048) async -> (image: UIImage, data: Data)? {
        for attempt in 0..<4 {
            if let data = await loadData(item),
               let image = await Task.detached(priority: .userInitiated, operation: { downsample(data, maxDimension: maxDimension) }).value {
                return (image, data)
            }
            try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
        }
        return nil
    }

    /// The original file first (no re-encoding, works for large and HEIC photos), then plain data.
    private static func loadData(_ item: PhotosPickerItem) async -> Data? {
        if let file = try? await item.loadTransferable(type: PickedPhotoFile.self), !file.data.isEmpty { return file.data }
        return try? await item.loadTransferable(type: Data.self)
    }

    static func downsample(_ data: Data, maxDimension: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// A picked photo received as a file; read before the picker removes its temporary copy.
struct PickedPhotoFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            PickedPhotoFile(data: try Data(contentsOf: received.file))
        }
    }
}

extension UIImage {
    /// A copy no larger than `maxDimension` on its long side, upright, at scale 1.
    func calmDownscaled(maxDimension: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        let factor = longest > maxDimension ? maxDimension / longest : 1
        let target = CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // HDR photos would otherwise get a 16-bit buffer, twice the memory, for no visible gain here
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}

// MARK: - Meal photo settings

/// Choose Claude or OpenAI and add its key: a button to the provider's key page, a Paste button,
/// and the model for OpenAI.
struct MealAISettingsSheet: View {
    var onSaved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var provider = MealAIProvider.selected
    @State private var key = ""
    @State private var openAIModel = MealPhotoAnalyzer.openAIModel
    @State private var savedProviders = Set(MealAIProvider.allCases.filter { AIKeyStore.isSet($0) })

    private var typedKeyIsValid: Bool { AIKeyStore.looksValid(key, for: provider) }
    /// Save works with a new key, or with none typed when this provider already has one.
    private var canSave: Bool { key.isEmpty ? savedProviders.contains(provider) : typedKeyIsValid }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Estimate meals with", selection: $provider) {
                        ForEach(MealAIProvider.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: provider) { _ in key = "" }
                } footer: {
                    Text("Meal photos are sent to \(provider.company) to estimate carbs and calories, billed to your own \(provider.company) account.")
                }

                Section {
                    Button {
                        openURL(provider.keysURL)
                    } label: {
                        Label("Get a key from \(provider.company)", systemImage: "arrow.up.right.square")
                    }
                    HStack {
                        SecureField(savedProviders.contains(provider) ? "Saved – paste to replace" : provider.keyPlaceholder, text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { strings in
                            if let pasted = strings.first { key = pasted.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        .labelStyle(.titleOnly)
                        .buttonBorderShape(.capsule)
                    }
                    if !key.isEmpty {
                        Text(typedKeyIsValid
                             ? "Key \(AIKeyStore.masked(key)) ready to save"
                             : "That doesn't look like \(provider == .anthropic ? "an Anthropic" : "an OpenAI") API key.")
                            .font(.footnote)
                            .foregroundStyle(typedKeyIsValid ? Color.secondary : Color(.systemOrange))
                    } else if let saved = AIKeyStore.value(provider), savedProviders.contains(provider) {
                        Text("Saved: \(AIKeyStore.masked(saved))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if provider == .openai {
                        LabeledContent("Model") {
                            TextField("gpt-5", text: $openAIModel)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } header: {
                    Text("\(provider.name) API key")
                } footer: {
                    Text("Sign in, create a key, copy it, then come back and tap Paste. Keys are stored only in this phone's Keychain.")
                }

                if !savedProviders.isEmpty {
                    Section("Saved keys") {
                        ForEach(MealAIProvider.allCases.filter { savedProviders.contains($0) }) { saved in
                            Button("Remove \(saved.name) key", role: .destructive) {
                                AIKeyStore.save("", for: saved)
                                savedProviders.remove(saved)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Meal photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if !key.isEmpty { AIKeyStore.save(key, for: provider) }
                        MealAIProvider.selected = provider
                        if provider == .openai { MealPhotoAnalyzer.openAIModel = openAIModel }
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

/// Shown when an `xdripswift://claude-key?key=…` or `openai-key` link is opened. Any web page or
/// message could open such a link, so the key is only saved after the person confirms it here.
struct AIKeyLinkConfirmView: View {
    let incoming: IncomingAIKey
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "key.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(ConstantsGlucoseChart.carbsTreatmentColor)
                    .padding(.top, 24)
                Text("Use this \(incoming.provider.name) API key?")
                    .font(.title3.weight(.semibold))
                Text(AIKeyStore.masked(incoming.key))
                    .font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                Text((AIKeyStore.isSet(incoming.provider) ? "It replaces the \(incoming.provider.name) key already saved. " : "")
                     + "Meal photos will go to \(incoming.provider.company). Only save it if you opened this link yourself.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
                Button {
                    AIKeyStore.save(incoming.key, for: incoming.provider)
                    MealAIProvider.selected = incoming.provider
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

// MARK: - Voice

/// Speech to text for the meal description, on the phone where supported.
@MainActor final class MealDictation: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var errorText: String?

    private let recognizer = SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Text already in the field when listening started; speech is added after it.
    private var prefix = ""

    func toggle(text: Binding<String>) {
        isListening ? stop() : start(text: text)
    }

    func start(text: Binding<String>) {
        errorText = nil
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.errorText = "Allow Speech Recognition for Kelex in Settings to describe meals by voice."
                    return
                }
                let handle: (Bool) -> Void = { granted in
                    Task { @MainActor in
                        guard granted else {
                            self.errorText = "Allow the microphone for Kelex in Settings to describe meals by voice."
                            return
                        }
                        self.begin(text: text)
                    }
                }
                if #available(iOS 17.0, *) {
                    AVAudioApplication.requestRecordPermission(completionHandler: handle)
                } else {
                    AVAudioSession.sharedInstance().requestRecordPermission(handle)
                }
            }
        }
    }

    private func begin(text: Binding<String>) {
        guard let recognizer, recognizer.isAvailable else {
            errorText = "Speech recognition isn't available right now."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request

            let current = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            prefix = current.isEmpty ? "" : current + " "

            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            isListening = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        text.wrappedValue = self.prefix + result.bestTranscription.formattedString
                        if result.isFinal { self.stop() }
                    }
                    if error != nil { self.stop() }
                }
            }
        } catch {
            errorText = "Couldn't start the microphone."
            stop()
        }
    }

    func stop() {
        guard isListening || task != nil else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isListening = false
        // hand the audio session back to the way xDrip plays alerts
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: .mixWithOthers)
    }
}

/// Full-screen view of a meal photo.
struct MealPhotoViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .white.opacity(0.25))
            }
            .padding()
            .accessibilityLabel("Close")
        }
        .onTapGesture { dismiss() }
    }
}

// MARK: - Meal form section

/// Top of the meal form: take or choose a photo, then show Claude's estimate.
struct MealPhotoSection: View {
    @Binding var image: UIImage?
    @Binding var estimate: MealEstimate?
    /// What the person wrote about the meal, sent along with the photo.
    @Binding var details: String
    /// Meal name typed so far, passed along as a hint.
    let hint: String
    /// Called with the estimate, and the photo's capture time when it came from the library.
    let onEstimate: (MealEstimate, Date?) -> Void

    @State private var isAnalyzing = false
    @State private var errorText: String?
    @State private var showsKeySheet = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var pendingJPEG: Data?
    @State private var pendingCaptureDate: Date?
    /// Description the current estimate was made with, to offer re-estimating after edits.
    @State private var estimatedDetails: String?
    @StateObject private var dictation = MealDictation()
    @State private var showsFullPhoto = false

    private var trimmedDetails: String { details.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canEstimate: Bool { (pendingJPEG != nil || image != nil || !trimmedDetails.isEmpty) && !isAnalyzing }
    private var detailsChangedSinceEstimate: Bool { estimate != nil && estimatedDetails != trimmedDetails }

    private var estimateButtonTitle: String {
        if errorText != nil { return "Try again" }
        if estimate != nil { return "Update estimate" }
        return image == nil ? "Estimate from description" : "Estimate"
    }

    var body: some View {
        Section {
            if image != nil || isAnalyzing || estimate != nil || errorText != nil {
                HStack(alignment: .top, spacing: 12) {
                    if let image {
                        Button { showsFullPhoto = true } label: {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 76, height: 76)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show photo")
                    }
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
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            }

            if let estimate, !isAnalyzing {
                MealNutritionGrid(
                    calories: estimate.calories_kcal, carbs: estimate.carbs_g, sugar: estimate.sugar_g,
                    fiber: estimate.fiber_g, protein: estimate.protein_g, fat: estimate.fat_g,
                    saturatedFat: estimate.saturated_fat_g, cholesterol: estimate.cholesterol_mg, sodium: estimate.sodium_mg
                )
                .padding(.vertical, 4)
                if !estimate.items.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What Kelex sees").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(Array(estimate.items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.food).font(.subheadline)
                                Text(item.portion).font(.caption).foregroundStyle(.secondary)
                                Spacer(minLength: 8)
                                Text("\(Int(item.carbs_g.rounded())) g carbs").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                if !estimate.notes.isEmpty || !estimate.confidence.isEmpty {
                    Text([estimate.confidence.isEmpty ? nil : "\(estimate.confidence.capitalized) confidence", estimate.notes.isEmpty ? nil : estimate.notes].compactMap { $0 }.joined(separator: ". "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                TextField("Describe it (optional): ate half, dressing on the side, oat milk…", text: $details, axis: .vertical)
                    .lineLimit(1...5)
                    .textInputAutocapitalization(.sentences)
                Button {
                    dictation.toggle(text: $details)
                } label: {
                    Image(systemName: dictation.isListening ? "stop.circle.fill" : "mic.fill")
                        .font(.system(size: dictation.isListening ? 24 : 18))
                        .foregroundStyle(dictation.isListening ? Color(.systemRed) : ConstantsGlucoseChart.carbsTreatmentColor)
                        .frame(width: 30, height: 26)
                        .symbolEffectIfAvailable(isActive: dictation.isListening)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dictation.isListening ? "Stop listening" : "Describe by voice")
            }
            if dictation.isListening {
                Text("Listening… tap stop when you're done.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let error = dictation.errorText {
                Text(error).font(.footnote).foregroundStyle(Color(.systemOrange))
            }

            HStack(spacing: 10) {
                if MealCameraPresenter.isAvailable {
                    Button { MealCameraPresenter.present { picked in use(picked, captureDate: nil) } } label: {
                        Label(image == nil ? "Take photo" : "Retake", systemImage: "camera.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                PhotosPicker(selection: $libraryItem, matching: .images, preferredItemEncoding: .current) {
                    Label(image == nil ? "Choose photo" : "Choose another", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .disabled(isAnalyzing)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            // estimate from words alone, or again after changing the description
            if canEstimate && (estimate == nil || detailsChangedSinceEstimate) {
                Button(action: analyzePending) {
                    Label(estimateButtonTitle, systemImage: "sparkles")
                }
            }
        } footer: {
            if let estimate {
                Text("Estimated by \(MealAIProvider.selected.name) (\(estimate.confidence) confidence). Check the carbs before saving.\(estimate.notes.isEmpty ? "" : " " + estimate.notes)")
            } else if image == nil {
                Text("Snap it or describe it, and \(MealAIProvider.selected.name) will estimate carbs, calories, protein and the rest.")
            }
        }
        .fullScreenCover(isPresented: $showsFullPhoto) {
            if let image { MealPhotoViewer(image: image) }
        }
        .onDisappear { dictation.stop() }
        .sheet(isPresented: $showsKeySheet) {
            MealAISettingsSheet(onSaved: analyzePending)
        }
        .onChange(of: libraryItem) { item in
            guard let item else { return }
            Task {
                if let loaded = await MealPhotoLoader.load(item) {
                    await MainActor.run { use(loaded.image, captureDate: MealPhotoAnalyzer.captureDate(of: loaded.data)) }
                } else {
                    await MainActor.run { errorText = MealPhotoLoader.failureMessage }
                }
                await MainActor.run { libraryItem = nil }
            }
        }
    }

    private func estimateSummary(_ estimate: MealEstimate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(estimate.name).font(.headline)
            Text("\(Int(estimate.carbs_g.rounded())) g carbs · \(Int(estimate.sugar_g.rounded())) g sugar · \(Int(estimate.calories_kcal.rounded())) kcal")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 5) {
                Circle()
                    .fill(estimate.glucose_impact == "high" ? Color(.systemRed) : (estimate.glucose_impact == "medium" ? Color(.systemOrange) : Color(.systemGreen)))
                    .frame(width: 7, height: 7)
                Text("\(estimate.glucose_impact.capitalized) glucose impact\(estimate.glucose_impact_reason.isEmpty ? "" : ": " + estimate.glucose_impact_reason)")
                    .font(.caption)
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
        dictation.stop()
        // a photo kept from an earlier save can be re-estimated too
        if pendingJPEG == nil, let image { pendingJPEG = MealPhotoAnalyzer.preparedJPEG(from: image) }
        let jpeg = pendingJPEG
        let details = trimmedDetails
        guard jpeg != nil || !details.isEmpty else { return }
        guard AIKeyStore.isSet(MealAIProvider.selected) else {
            errorText = MealPhotoError.noKey.errorDescription
            showsKeySheet = true
            return
        }
        isAnalyzing = true
        errorText = nil
        let hint = hint
        Task {
            do {
                let result = try await MealPhotoAnalyzer.analyze(jpeg: jpeg, hint: hint, details: details)
                await MainActor.run {
                    isAnalyzing = false
                    estimate = result
                    estimatedDetails = details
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


private extension View {
    /// Pulses the mic while listening (iOS 17+).
    @ViewBuilder
    func symbolEffectIfAvailable(isActive: Bool) -> some View {
        if #available(iOS 17.0, *) {
            self.symbolEffect(.pulse, isActive: isActive)
        } else {
            self
        }
    }
}


/// Every nutrient of an estimate at a glance, in small tiles. Missing values are left out.
struct MealNutritionGrid: View {
    var calories: Double?
    var carbs: Double?
    var sugar: Double?
    var fiber: Double?
    var protein: Double?
    var fat: Double?
    var saturatedFat: Double?
    var cholesterol: Double?
    var sodium: Double?

    private var tiles: [(label: String, value: Double, unit: String)] {
        let all: [(String, Double?, String)] = [
            ("Calories", calories, "kcal"), ("Carbs", carbs, "g"), ("Sugar", sugar, "g"),
            ("Fiber", fiber, "g"), ("Protein", protein, "g"), ("Fat", fat, "g"),
            ("Sat. fat", saturatedFat, "g"), ("Cholesterol", cholesterol, "mg"), ("Sodium", sodium, "mg"),
        ]
        return all.compactMap { label, value, unit in value.map { (label, $0, unit) } }
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(tiles, id: \.label) { tile in
                VStack(alignment: .leading, spacing: 1) {
                    Text(tile.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(Int(tile.value.rounded()))").font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(tile.unit).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
            }
        }
    }
}
