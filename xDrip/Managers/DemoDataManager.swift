import Foundation

/// Generates realistic CGM demo data for UI testing and chart previews
enum DemoDataManager {

    // Accessed from several chart operation queues, so all cache access is guarded by `lock`.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedValues: [Double]?
    nonisolated(unsafe) private static var cachedDates: [Date]?
    nonisolated(unsafe) private static var cacheGeneratedAt: Date?

    /// Returns 90 days of realistic glucose readings at 5-minute intervals.
    /// Data is cached in memory and regenerated if >1 hour old.
    static func getDemoData() -> (values: [Double], dates: [Date]) {
        lock.lock()
        defer { lock.unlock() }

        if let values = cachedValues, let dates = cachedDates,
           let generated = cacheGeneratedAt, Date().timeIntervalSince(generated) < 3600 {
            return (values, dates)
        }
        let data = generate(days: 90)
        cachedValues = data.values
        cachedDates = data.dates
        cacheGeneratedAt = Date()
        return data
    }

    static func invalidateCache() {
        lock.lock()
        defer { lock.unlock() }

        cachedValues = nil
        cachedDates = nil
        cacheGeneratedAt = nil
    }

    private static func generate(days: Int) -> (values: [Double], dates: [Date]) {
        let interval: TimeInterval = 5 * 60
        let endDate = Date()
        let startDate = endDate.addingTimeInterval(-Double(days) * 86400)
        let totalReadings = Int((endDate.timeIntervalSince(startDate)) / interval)

        var values = [Double]()
        var dates = [Date]()
        values.reserveCapacity(totalReadings)
        dates.reserveCapacity(totalReadings)

        var glucose = 105.0
        var momentum = 0.0

        let mealTimes: [Double] = [450, 750, 1110] // minutes from midnight: 7:30, 12:30, 18:30

        for i in 0..<totalReadings {
            let date = startDate.addingTimeInterval(Double(i) * interval)
            let cal = Calendar.current
            let hour = cal.component(.hour, from: date)
            let minute = cal.component(.minute, from: date)
            let minutesInDay = Double(hour * 60 + minute)

            // Dawn phenomenon: gentle drift up 4–8am
            let dawnBias: Double = (minutesInDay >= 240 && minutesInDay < 480) ? 0.25 : 0.0

            // Meal spikes: rapid rise, slow fall
            var mealBias = 0.0
            for mealTime in mealTimes {
                let diff = minutesInDay - mealTime
                if diff >= 0 && diff < 120 {
                    mealBias += diff < 30 ? diff / 30.0 * 1.5 : (1.0 - (diff - 30) / 90.0) * 1.5
                }
            }

            // Overnight target lower, daytime slightly higher
            let basalTarget: Double = (hour >= 0 && hour < 6) ? 95 : 108
            let target = basalTarget + mealBias * 50 + (dawnBias > 0 ? 12 : 0)

            // Mean revert + noise
            momentum = momentum * 0.75 + (target - glucose) * 0.08
            let noise = Double.random(in: -2.5...2.5)
            glucose = max(54, min(280, glucose + momentum + noise))

            values.append(glucose)
            dates.append(date)
        }

        return (values, dates)
    }
}
