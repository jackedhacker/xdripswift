//
//  CalmGlucoseLineChart.swift
//  xdrip
//
//  Fork: the calm glucose line shared by the Live Activity, the Home Screen widgets, the Watch app
//  and the Watch complication, plus the colours that go with it.
//

import Charts
import SwiftUI

#if os(watchOS)
import WatchKit
#endif

/// Colours and wording for the calm layout.
enum CalmPalette {
    static let background = Color(red: 0.05, green: 0.19, blue: 0.14)
    static let steadyPill = Color(red: 0.85, green: 0.95, blue: 0.62)
    static let highPill = Color(red: 0.98, green: 0.80, blue: 0.45)
    static let lowPill = Color(red: 0.98, green: 0.66, blue: 0.58)
    static let pillInk = Color(red: 0.07, green: 0.17, blue: 0.13)

    static let lineInRange = Color(red: 0.62, green: 0.86, blue: 0.48)
    static let lineOutOfRange = Color(red: 0.96, green: 0.72, blue: 0.20)
    static let lineUrgent = Color(red: 0.95, green: 0.30, blue: 0.25)

    static func pillColor(valueInMgDl: Double?, lowLimitInMgDl: Double, highLimitInMgDl: Double, isFresh: Bool) -> Color {
        guard isFresh, let value = valueInMgDl else { return Color.white.opacity(0.55) }
        if value <= lowLimitInMgDl { return lowPill }
        if value >= highLimitInMgDl { return highPill }
        return steadyPill
    }

    static func trendDescription(slopeOrdinal: Int, isFresh: Bool) -> (arrow: String, word: String) {
        guard isFresh else { return ("", "No recent data") }
        switch slopeOrdinal {
        case 7: return ("\u{2193}\u{2193}", "Falling fast")
        case 6: return ("\u{2193}", "Falling")
        case 5: return ("\u{2198}", "Falling slowly")
        case 4: return ("\u{2192}", "Steady")
        case 3: return ("\u{2197}", "Rising slowly")
        case 2: return ("\u{2191}", "Rising")
        case 1: return ("\u{2191}\u{2191}", "Rising fast")
        default: return ("", "Unknown")
        }
    }
}

/// One time point of the typical-day (AGP) percentile bands.
struct CalmAGPBand: Identifiable {
    let date: Date
    let p5MgDl: Double
    let p25MgDl: Double
    let p75MgDl: Double
    let p95MgDl: Double
    var id: Date { date }
}

/// Range-coloured glucose line. Readings are grouped into runs of the same colour band (sharing the
/// boundary point so the line stays continuous), and a gap of more than 15 minutes starts a new run
/// so missing data shows as a break rather than a straight line.
struct CalmGlucoseLineChart: View {
    let bgReadingValues: [Double]
    let bgReadingDates: [Date]
    let isMgDl: Bool
    let urgentLowLimitInMgDl: Double
    let lowLimitInMgDl: Double
    let highLimitInMgDl: Double
    let urgentHighLimitInMgDl: Double
    var hoursToShow: Double = 6
    var lineWidth: CGFloat = 3
    /// Dashed vertical gridline every this many hours; 0 hides them.
    var gridStrideHours: Int = 2
    /// Right edge of the chart; nil means now.
    var endDate: Date? = nil
    /// Optional AGP percentile bands drawn behind the line.
    var agpPoints: [CalmAGPBand]? = nil
    /// Touch-and-drag shows the value and time under the finger.
    var scrubbable: Bool = false
    var lastPointSize: CGFloat = 36
    /// Called for a quick tap (no drag) on the chart, for example to change the time range.
    var onTap: (() -> Void)? = nil

    @State private var selectedIndex: Int?
    @State private var isScrubbing = false

    /// How far a touch has to move before it counts as a drag rather than a tap.
    private static let tapSlop: CGFloat = 8

    private static let maximumGap: TimeInterval = 15 * 60

    private struct Run: Identifiable {
        let id: Int
        let color: Color
        var points: [(date: Date, value: Double)]
    }

    private var chartEnd: Date { endDate ?? Date() }
    private var chartStart: Date { chartEnd.addingTimeInterval(-hoursToShow * 3600) }

    private var points: [(date: Date, value: Double)] {
        let start = chartStart
        let end = chartEnd.addingTimeInterval(60)
        return zip(bgReadingDates, bgReadingValues)
            .filter { $0.0 >= start && $0.0 <= end && $0.1 >= 40 }
            .map { (date: $0.0, value: $0.1) }
            .sorted { $0.date < $1.date }
    }

    private var visibleAGPPoints: [CalmAGPBand] {
        guard let agpPoints else { return [] }
        let start = chartStart
        let end = chartEnd.addingTimeInterval(5 * 60)
        return agpPoints.filter { point in
            guard point.date >= start, point.date <= end else { return false }
            guard point.p5MgDl <= point.p25MgDl, point.p25MgDl <= point.p75MgDl else { return false }
            return point.p75MgDl <= point.p95MgDl
        }
    }

    func color(for value: Double) -> Color {
        if value >= urgentHighLimitInMgDl || value <= urgentLowLimitInMgDl { return CalmPalette.lineUrgent }
        if value >= highLimitInMgDl || value <= lowLimitInMgDl { return CalmPalette.lineOutOfRange }
        return CalmPalette.lineInRange
    }

    private func runs(_ points: [(date: Date, value: Double)]) -> [Run] {
        var result: [Run] = []
        var previous: (date: Date, value: Double)?
        for point in points {
            let pointColor = color(for: point.value)
            if let last = previous, point.date.timeIntervalSince(last.date) <= Self.maximumGap, var current = result.last {
                if current.color == pointColor {
                    current.points.append(point)
                    result[result.count - 1] = current
                } else {
                    result.append(Run(id: result.count, color: pointColor, points: [last, point]))
                }
            } else {
                result.append(Run(id: result.count, color: pointColor, points: [point]))
            }
            previous = point
        }
        return result
    }

    private func converted(_ mgDl: Double) -> Double {
        isMgDl ? mgDl : mgDl * ConstantsBloodGlucose.mgDlToMmoll
    }

    var body: some View {
        let points = self.points
        let agp = visibleAGPPoints
        let values = points.map(\.value) + agp.flatMap { [$0.p5MgDl, $0.p95MgDl] }
        let lower = min(lowLimitInMgDl - 20, (values.min() ?? 100) - 10)
        let upper = max(highLimitInMgDl + 30, (values.max() ?? 100) + 10)
        let selected = selectedIndex.flatMap { $0 < points.count ? points[$0] : nil }

        Chart {
            ForEach(agp) { point in
                AreaMark(
                    x: .value("Time", point.date),
                    yStart: .value("P5", converted(point.p5MgDl)),
                    yEnd: .value("P95", converted(point.p95MgDl)),
                    series: .value("Band", "outer")
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(Color.white.opacity(0.08))
            }
            ForEach(agp) { point in
                AreaMark(
                    x: .value("Time", point.date),
                    yStart: .value("P25", converted(point.p25MgDl)),
                    yEnd: .value("P75", converted(point.p75MgDl)),
                    series: .value("Band", "inner")
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(Color.white.opacity(0.14))
            }

            RuleMark(y: .value("Low", converted(lowLimitInMgDl)))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                .foregroundStyle(Color.white.opacity(0.28))
            RuleMark(y: .value("High", converted(highLimitInMgDl)))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                .foregroundStyle(Color.white.opacity(0.28))

            ForEach(runs(points)) { run in
                ForEach(Array(run.points.enumerated()), id: \.offset) { _, point in
                    LineMark(
                        x: .value("Time", point.date),
                        y: .value("Glucose", converted(point.value)),
                        series: .value("Run", run.id)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(run.color)
                }
            }

            if let selected {
                RuleMark(x: .value("Selected", selected.date))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(Color.white.opacity(0.5))
                PointMark(x: .value("Time", selected.date), y: .value("Glucose", converted(selected.value)))
                    .symbolSize(lastPointSize * 1.6)
                    .foregroundStyle(Color.white)
            } else if let last = points.last {
                PointMark(x: .value("Time", last.date), y: .value("Glucose", converted(last.value)))
                    .symbolSize(lastPointSize)
                    .foregroundStyle(Color.white)
            }
        }
        .chartXScale(domain: chartStart ... chartEnd)
        .chartYScale(domain: converted(lower) ... converted(upper))
        .chartYAxis(.hidden)
        .chartXAxis {
            if gridStrideHours > 0 {
                AxisMarks(values: .stride(by: .hour, count: gridStrideHours)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                        .foregroundStyle(Color.white.opacity(0.22))
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            if scrubbable || onTap != nil {
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    guard scrubbable else { return }
                                    // with a tap action, wait for real movement so a tap doesn't flash the callout
                                    if onTap != nil, !isScrubbing {
                                        guard abs(value.translation.width) > Self.tapSlop, abs(value.translation.width) > abs(value.translation.height) else { return }
                                    }
                                    isScrubbing = true
                                    let originX = geometry[proxy.plotAreaFrame].origin.x
                                    guard let date: Date = proxy.value(atX: value.location.x - originX) else { return }
                                    let index = points.indices.min { abs(points[$0].date.timeIntervalSince(date)) < abs(points[$1].date.timeIntervalSince(date)) }
                                    if index != selectedIndex {
                                        selectedIndex = index
                                        Self.tick()
                                    }
                                }
                                .onEnded { value in
                                    let wasScrubbing = isScrubbing
                                    isScrubbing = false
                                    selectedIndex = nil
                                    if !wasScrubbing, hypot(value.translation.width, value.translation.height) <= Self.tapSlop, let onTap {
                                        Self.tick()
                                        onTap()
                                    }
                                }
                        )
                }
            }
        }
        .overlay(alignment: .top) {
            if let selected {
                HStack(spacing: 5) {
                    Text(converted(selected.value).formatted(.number.precision(.fractionLength(isMgDl ? 0 : 1))))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(CalmPalette.pillInk)
                    Text(selected.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CalmPalette.pillInk.opacity(0.75))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(CalmPalette.pillColor(valueInMgDl: selected.value, lowLimitInMgDl: lowLimitInMgDl, highLimitInMgDl: highLimitInMgDl, isFresh: true)))
                .allowsHitTesting(false)
            }
        }
    }

    private static func tick() {
        #if os(watchOS)
        WKInterfaceDevice.current().play(.click)
        #endif
    }
}
