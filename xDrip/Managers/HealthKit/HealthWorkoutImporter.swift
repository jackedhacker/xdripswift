//
//  HealthWorkoutImporter.swift
//  xdrip
//
//  Fork: adds workouts recorded in Apple Health (for example on Apple Watch) to the Log as
//  Exercise entries, so their glucose response shows without typing anything.
//

import Foundation
import HealthKit
import OSLog
import UIKit

@MainActor final class HealthWorkoutImporter {
    static let shared = HealthWorkoutImporter()

    private enum Key {
        static let enabled = "importWorkoutsFromHealth"
        static let enabledAt = "importWorkoutsFromHealthEnabledAt"
        static let lastImport = "importWorkoutsFromHealthLastImport"
        static let importedIDs = "importWorkoutsFromHealthImportedIDs"
    }

    /// Imported workouts are tagged with this so they can be told apart from ones typed in.
    static let enteredBy = "Apple Health"

    private let healthStore = HKHealthStore()
    private var coreDataManager: CoreDataManager?
    private var isImporting = false
    private var observerQuery: HKObserverQuery?
    private var pollTimer: Timer?
    private let log = OSLog(subsystem: ConstantsLog.subSystem, category: ConstantsLog.categoryApplicationDataTreatments)

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Key.enabled) }
        set { UserDefaults.standard.set(newValue, forKey: Key.enabled) }
    }

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in HealthWorkoutImporter.shared.importNewWorkouts() }
        }
    }

    func configure(coreDataManager: CoreDataManager) {
        self.coreDataManager = coreDataManager
        startWatching()
        importNewWorkouts()
    }

    /// Workouts recorded on the Watch reach the phone's Health store whenever the Watch syncs,
    /// usually while xDrip is in the background. Listen for new workouts as they land, and also
    /// check every few minutes, because xDrip wakes for each glucose reading.
    private func startWatching() {
        guard isEnabled, Self.isAvailable else { return }
        if observerQuery == nil {
            let query = HKObserverQuery(sampleType: HKObjectType.workoutType(), predicate: nil) { _, completionHandler, error in
                completionHandler()
                guard error == nil else { return }
                Task { @MainActor in HealthWorkoutImporter.shared.importNewWorkouts() }
            }
            healthStore.execute(query)
            observerQuery = query
        }
        if pollTimer == nil {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { _ in
                Task { @MainActor in HealthWorkoutImporter.shared.importNewWorkouts() }
            }
        }
    }

    private func stopWatching() {
        if let observerQuery { healthStore.stop(observerQuery) }
        observerQuery = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Turns the import on or off. Turning it on asks for permission to read workouts and
    /// brings in the last week straight away.
    func setEnabled(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        guard enabled else {
            isEnabled = false
            stopWatching()
            completion(false)
            return
        }
        guard Self.isAvailable else {
            completion(false)
            return
        }
        healthStore.requestAuthorization(toShare: nil, read: [HKObjectType.workoutType()]) { success, _ in
            Task { @MainActor in
                let importer = HealthWorkoutImporter.shared
                importer.isEnabled = success
                if success {
                    if UserDefaults.standard.object(forKey: Key.enabledAt) == nil {
                        UserDefaults.standard.set(Date(), forKey: Key.enabledAt)
                    }
                    importer.startWatching()
                    importer.importNewWorkouts()
                }
                completion(success)
            }
        }
    }

    /// Reads workouts that ended since the last import (with a day of overlap, in case the
    /// watch synced late) and adds any that aren't in the Log yet.
    func importNewWorkouts(completion: (() -> Void)? = nil) {
        guard isEnabled, Self.isAvailable, coreDataManager != nil, !isImporting else {
            completion?()
            return
        }
        isImporting = true

        let lastImport = UserDefaults.standard.object(forKey: Key.lastImport) as? Date
        let firstWeek = Date().addingTimeInterval(-7 * 24 * 3600)
        let from = lastImport.map { $0.addingTimeInterval(-24 * 3600) } ?? firstWeek
        let predicate = HKQuery.predicateForSamples(withStart: from, end: Date(), options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        let query = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: predicate, limit: 200, sortDescriptors: [sort]) { _, samples, error in
            let workouts = (samples as? [HKWorkout]) ?? []
            let failed = error != nil
            Task { @MainActor in
                let importer = HealthWorkoutImporter.shared
                if !failed { importer.save(workouts) }
                importer.isImporting = false
                completion?()
            }
        }
        healthStore.execute(query)
    }

    private func save(_ workouts: [HKWorkout]) {
        guard let coreDataManager else { return }

        var importedIDs = Set(UserDefaults.standard.stringArray(forKey: Key.importedIDs) ?? [])
        let existing = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 500, howOld: 9 * 24 * 3600)
            .filter { !$0.treatmentdeleted && $0.treatmentType == .Exercise }

        var added = 0
        for workout in workouts {
            let id = workout.uuid.uuidString
            guard !importedIDs.contains(id) else { continue }
            importedIDs.insert(id)

            let minutes = (workout.duration / 60).rounded()
            guard minutes >= 1 else { continue }

            // Skip one already typed in by hand for the same time.
            if existing.contains(where: { abs($0.date.timeIntervalSince(workout.startDate)) < 10 * 60 }) { continue }

            _ = TreatmentEntry(
                date: workout.startDate,
                value: minutes,
                treatmentType: .Exercise,
                nightscoutEventType: nil,
                enteredBy: Self.enteredBy,
                notes: Self.name(for: workout),
                nsManagedObjectContext: coreDataManager.mainManagedObjectContext
            )
            added += 1
        }

        if added > 0 {
            guard coreDataManager.saveChanges() else {
                trace("failed to save workouts imported from Apple Health", log: log, category: ConstantsLog.categoryApplicationDataTreatments, type: .error)
                return
            }
            trace("imported %{public}@ workouts from Apple Health", log: log, category: ConstantsLog.categoryApplicationDataTreatments, type: .info, "\(added)")
            let latest = UserDefaults.standard.timeStampLatestNightscoutSyncRequest ?? Date.distantPast
            if latest.timeIntervalSinceNow < -ConstantsNightscout.minimiumTimeBetweenTwoTreatmentSyncsInSeconds {
                UserDefaults.standard.timeStampLatestNightscoutSyncRequest = .now
                UserDefaults.standard.nightscoutSyncRequired = true
            }
            NotificationCenter.default.post(name: Self.didImportNotification, object: nil)
        }

        // Keep the remembered IDs bounded; the overlap window is only a day.
        UserDefaults.standard.set(Array(importedIDs.suffix(500)), forKey: Key.importedIDs)
        UserDefaults.standard.set(Date(), forKey: Key.lastImport)
    }

    static let didImportNotification = Notification.Name("HealthWorkoutImporterDidImport")

    /// Short, friendly names that match the Workout chips.
    static func name(for workout: HKWorkout) -> String {
        if let brand = workout.metadata?[HKMetadataKeyWorkoutBrandName] as? String, !brand.isEmpty {
            return brand
        }
        switch workout.workoutActivityType {
        case .highIntensityIntervalTraining: return "HIIT"
        case .running: return "Run"
        case .walking: return "Walk"
        case .hiking: return "Hike"
        case .cycling: return "Cycle"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength"
        case .coreTraining: return "Core"
        case .yoga: return "Yoga"
        case .pilates: return "Pilates"
        case .swimming: return "Swim"
        case .rowing: return "Row"
        case .elliptical: return "Elliptical"
        case .stairClimbing, .stairs, .stepTraining: return "Stairs"
        case .mixedCardio: return "Cardio"
        case .crossTraining: return "Cross training"
        case .dance, .cardioDance, .socialDance: return "Dance"
        case .boxing, .kickboxing: return "Boxing"
        case .tennis: return "Tennis"
        case .pickleball: return "Pickleball"
        case .soccer: return "Soccer"
        case .basketball: return "Basketball"
        case .golf: return "Golf"
        case .cooldown: return "Cooldown"
        case .flexibility: return "Stretch"
        default: return "Workout"
        }
    }
}
