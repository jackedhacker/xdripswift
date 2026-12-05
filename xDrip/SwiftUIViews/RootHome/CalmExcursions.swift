//
//  CalmExcursions.swift
//  xdrip
//
//  Fork: counts the times glucose went above the high line or below the low line, how long each
//  lasted and when in the day they happen, for the home screen's "Highs & lows" card.
//

import Foundation

/// One stretch above the high line or below the low line.
struct CalmExcursion: Identifiable, Hashable {
    enum Kind: Hashable { case high, low }

    let kind: Kind
    let start: Date
    let end: Date
    /// Highest point of a high, lowest point of a low (mg/dL).
    let extremeMgDl: Double
    /// The meal or workout logged in the two hours before it started, if any.
    let likelyCause: String?

    var id: String { "\(kind)-\(start.timeIntervalSince1970)" }
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// Totals for one kind over the chosen period.
struct CalmExcursionTotals: Hashable {
    let count: Int
    let averageDuration: TimeInterval
    let longestDuration: TimeInterval
    /// Share of readings out of range on this side, 0–100.
    let percentOfTime: Double
    /// Count in the period before, for the "vs previous" comparison.
    let previousCount: Int
    /// Episodes starting in each hour of the day (24 entries).
    let byHour: [Int]
}

/// A single reading: the highest or lowest of a period.
struct CalmExtreme: Hashable {
    let date: Date
    let valueMgDl: Double
}

struct CalmExcursionSummary: Hashable {
    let days: Int
    /// Highest and lowest single readings in the period, and in the period before it.
    let highest: CalmExtreme?
    let lowest: CalmExtreme?
    let previousHighest: CalmExtreme?
    let previousLowest: CalmExtreme?
    let highs: CalmExcursionTotals
    let lows: CalmExcursionTotals
    /// Newest first.
    let episodes: [CalmExcursion]
    let hasEnoughData: Bool

    /// An episode has to last this long to count (international CGM consensus).
    static let minimumDuration: TimeInterval = 15 * 60
    /// It ends once glucose has been back in range for this long.
    static let backInRangeToEnd: TimeInterval = 15 * 60
    /// A gap in readings longer than this ends an episode.
    static let maximumGap: TimeInterval = 20 * 60

    static func load(coreDataManager: CoreDataManager, days: Int, lowMgDl: Double, highMgDl: Double, now: Date = Date()) -> CalmExcursionSummary {
        let periodStart = now.addingTimeInterval(-Double(days) * 24 * 3600)
        let previousStart = periodStart.addingTimeInterval(-Double(days) * 24 * 3600)
        let readings = LogGlucoseResponse.readings(coreDataManager: coreDataManager, from: previousStart, to: now)

        let current = readings.filter { $0.date >= periodStart }
        let previous = readings.filter { $0.date < periodStart }

        let treatments = TreatmentEntryAccessor(coreDataManager: coreDataManager)
            .getLatestTreatments(limit: 1000, howOld: Double(days) * 24 * 3600 + 3 * 3600)
            .filter { !$0.treatmentdeleted && $0.treatmentType.isMealOrWorkout }
            .map { (date: $0.date, title: LogEntryText.title(type: $0.treatmentType, notes: $0.notes)) }

        let episodes = find(in: current, lowMgDl: lowMgDl, highMgDl: highMgDl).map { episode -> CalmExcursion in
            let cause = treatments
                .filter { $0.date <= episode.start && episode.start.timeIntervalSince($0.date) <= 2 * 3600 }
                .max { $0.date < $1.date }
                .map { "\($0.title) at \($0.date.formatted(date: .omitted, time: .shortened))" }
            return CalmExcursion(kind: episode.kind, start: episode.start, end: episode.end, extremeMgDl: episode.extremeMgDl, likelyCause: cause)
        }
        let previousEpisodes = find(in: previous, lowMgDl: lowMgDl, highMgDl: highMgDl)

        func totals(_ kind: CalmExcursion.Kind) -> CalmExcursionTotals {
            let mine = episodes.filter { $0.kind == kind }
            let durations = mine.map(\.duration)
            let outCount = current.filter { kind == .high ? $0.value > highMgDl : $0.value < lowMgDl }.count
            var byHour = Array(repeating: 0, count: 24)
            for episode in mine {
                byHour[Calendar.current.component(.hour, from: episode.start)] += 1
            }
            return CalmExcursionTotals(
                count: mine.count,
                averageDuration: durations.isEmpty ? 0 : durations.reduce(0, +) / Double(durations.count),
                longestDuration: durations.max() ?? 0,
                percentOfTime: current.isEmpty ? 0 : Double(outCount) / Double(current.count) * 100,
                previousCount: previousEpisodes.filter { $0.kind == kind }.count,
                byHour: byHour
            )
        }

        func extreme(_ readings: [LogGlucoseResponse.Reading], highest: Bool) -> CalmExtreme? {
            let pick = highest ? readings.max { $0.value < $1.value } : readings.min { $0.value < $1.value }
            return pick.map { CalmExtreme(date: $0.date, valueMgDl: $0.value) }
        }

        return CalmExcursionSummary(
            days: days,
            highest: extreme(current, highest: true),
            lowest: extreme(current, highest: false),
            previousHighest: extreme(previous, highest: true),
            previousLowest: extreme(previous, highest: false),
            highs: totals(.high),
            lows: totals(.low),
            episodes: episodes.sorted { $0.start > $1.start },
            // about a day's worth of readings before showing anything
            hasEnoughData: current.count >= 200
        )
    }

    /// Walks the readings (oldest first) and returns each high or low that lasted long enough.
    static func find(in readings: [LogGlucoseResponse.Reading], lowMgDl: Double, highMgDl: Double) -> [CalmExcursion] {
        var result: [CalmExcursion] = []

        for kind in [CalmExcursion.Kind.high, .low] {
            let isOut: (Double) -> Bool = { kind == .high ? $0 > highMgDl : $0 < lowMgDl }
            var start: Date?
            var lastOut: Date?
            var extreme = 0.0
            var previousDate: Date?

            func close() {
                if let start, let lastOut, lastOut.timeIntervalSince(start) >= minimumDuration {
                    result.append(CalmExcursion(kind: kind, start: start, end: lastOut, extremeMgDl: extreme, likelyCause: nil))
                }
                start = nil
                lastOut = nil
            }

            for reading in readings {
                if let previousDate, reading.date.timeIntervalSince(previousDate) > maximumGap { close() }
                previousDate = reading.date

                if isOut(reading.value) {
                    if start == nil {
                        start = reading.date
                        extreme = reading.value
                    }
                    lastOut = reading.date
                    extreme = kind == .high ? max(extreme, reading.value) : min(extreme, reading.value)
                } else if let lastOut, reading.date.timeIntervalSince(lastOut) >= backInRangeToEnd {
                    close()
                }
            }
            close()
        }
        return result
    }
}

extension TimeInterval {
    /// "48 min", "2h 10m".
    var calmDurationText: String {
        let minutes = Int((self / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}
