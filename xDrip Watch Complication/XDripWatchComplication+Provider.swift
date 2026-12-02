//
//  XDripWatchComplication+Provider.swift
//  xDrip Watch Complication Extension
//
//  Created by Paul Plant on 28/2/24.
//  Copyright © 2024 Johan Degraeve. All rights reserved.
//

import SwiftUI
import WidgetKit
import Foundation

extension XDripWatchComplication {
    struct Provider: TimelineProvider {        
        
        func placeholder(in context: Context) -> Entry {
            .placeholder
        }
        
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> ()) {
            completion(.placeholder)
        }
        
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> ()) {
            let widgetState = getWidgetStateFromSharedUserDefaults() ?? sampleWidgetStateFromProvider
            completion(.init(entries: Self.agingEntries(for: widgetState), policy: .never))
        }

        /// fork: one entry now, then one per minute (aligned to the reading time) until the reading is too old to show.
        /// WidgetKit renders these locally, so the age label and stale styling keep updating between phone pushes
        /// without using any of the limited complication update budget.
        static func agingEntries(for widgetState: Entry.WidgetState, now: Date = .now) -> [Entry] {
            var state = widgetState
            state.referenceDate = now
            var entries = [Entry(date: now, widgetState: state)]

            guard let readingDate = widgetState.bgReadingDate else { return entries }

            for minute in 1...ConstantsWatchComplication.timelineMinutesAfterReading {
                let date = readingDate.addingTimeInterval(TimeInterval(minute * 60))
                guard date > now else { continue }

                var futureState = widgetState
                futureState.referenceDate = date
                entries.append(Entry(date: date, widgetState: futureState))
            }

            return entries
        }
    }
}


// MARK: - Helpers

extension XDripWatchComplication.Provider {
    func getWidgetStateFromSharedUserDefaults() -> XDripWatchComplication.Entry.WidgetState? {
        guard let sharedUserDefaults = UserDefaults(suiteName: Bundle.main.appGroupSuiteName) else {return nil}
        
        guard let encodedLatestReadings = sharedUserDefaults.data(forKey: "complicationSharedUserDefaults.\(Bundle.main.mainAppBundleIdentifier)") else {
            return nil
        }
        
        let decoder = JSONDecoder()

        do {
            let data = try decoder.decode(ComplicationSharedUserDefaultsModel.self, from: encodedLatestReadings)
            
            // because dates aren't Codable we stored them as doubles
            // we need to convert the bgReadingDatesAsDouble key values to an array of real dates
            let bgReadingDates: [Date] = data.bgReadingDatesAsDouble.map { date in
                Date(timeIntervalSince1970: date)
            }
            
            return Entry.WidgetState(bgReadingValues: data.bgReadingValues, bgReadingDates: bgReadingDates, isMgDl: data.isMgDl, slopeOrdinal: data.slopeOrdinal, deltaValueInUserUnit: data.deltaValueInUserUnit, urgentLowLimitInMgDl: data.urgentLowLimitInMgDl, lowLimitInMgDl: data.lowLimitInMgDl, highLimitInMgDl: data.highLimitInMgDl, urgentHighLimitInMgDl: data.urgentHighLimitInMgDl, keepAliveIsDisabled: data.keepAliveIsDisabled)
        } catch {
            print(error.localizedDescription)
        }
              
        return sampleWidgetStateFromProvider
    }
    
    private var sampleWidgetStateFromProvider: XDripWatchComplication.Entry.WidgetState {        
        return Entry.WidgetState(bgReadingValues: ConstantsWatchComplication.bgReadingValuesPlaceholderData, bgReadingDates: ConstantsWatchComplication.bgReadingDatesPlaceholderData(), isMgDl: true, slopeOrdinal: 4, deltaValueInUserUnit: 0, urgentLowLimitInMgDl: 70, lowLimitInMgDl: 90, highLimitInMgDl: 140, urgentHighLimitInMgDl: 180)
    }
}
