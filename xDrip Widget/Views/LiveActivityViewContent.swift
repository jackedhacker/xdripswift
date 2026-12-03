//
//  LiveActivityViewContent.swift
//  xdrip
//
//  Created by Paul Plant on 30/7/25.
//  Copyright © 2025 Johan Degraeve. All rights reserved.
//

import Charts
import SwiftUI
import WidgetKit

// Standard Lock Screen Live Activity view.
struct LiveActivityViewContent: View {
    @State var context: ActivityViewContext<XDripWidgetAttributes>

    var body: some View {
        LiveActivityViewContentState(state: context.state)
    }
}

/// The production Live Activity layout, separated from `ActivityViewContext` so the main app can
/// show the exact selected presentation in Settings.
struct LiveActivityViewContentState: View {
    let state: XDripWidgetAttributes.ContentState

    var body: some View {
        if state.liveActivityType != .disabled, state.showsSensorWarmupStatus, let endDate = state.sensorWarmupEndDate {
            LiveActivitySensorWarmupView(endDate: endDate, waitingForReading: state.isWaitingForSensorReading)
                .padding(.vertical, 16)
                .activityBackgroundTint(.black)
        } else {
            normalContent
        }
    }

    @ViewBuilder
    private var normalContent: some View {
        switch state.liveActivityType {
        case .minimal:
            // Minimal presentation with no chart.
            ZStack {
                HStack(alignment: .center) {
                    Text("\(state.bgValueStringInUserChosenUnit()) \(state.trendArrow())")
                        .font(.largeTitle).bold()
                        .foregroundStyle(state.bgTextColor())
                        .lineLimit(1)
                        .minimumScaleFactor(0.2)

                    Spacer()

                    HStack(alignment: .center, spacing: 12) {
                        deltaAndUnitText(font: .title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.2)

                        if let deviceStatusIconImage = state.deviceStatusIconImage(), let deviceStatusColor = state.deviceStatusColor() {
                            deviceStatusIconImage
                                .font(.title2).bold()
                                .foregroundStyle(deviceStatusColor)
                        }
                    }
                }

                if state.warnUserToOpenApp {
                    openAppWarning("Open app...")
                }
            }
            .activityBackgroundTint(.black)
            .padding([.leading, .trailing], 20)

        case .normal:
            // Normal presentation with compact chart.
            HStack(spacing: 12) {
                VStack(spacing: 0) {
                    Text("\(state.bgValueStringInUserChosenUnit())\(state.trendArrow())")
                        .font(.largeTitle).bold()
                        .foregroundStyle(state.bgTextColor())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if let deviceStatusIconImage = state.deviceStatusIconImage(), let deviceStatusColor = state.deviceStatusColor() {
                        HStack(alignment: .center, spacing: 12) {
                            deltaText(font: .title2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.2)

                            deviceStatusIconImage
                                .font(.body).bold()
                                .foregroundStyle(deviceStatusColor)
                        }
                    } else {
                        deltaAndUnitText(font: .title2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.2)
                    }
                }
                .layoutPriority(1)

                GeometryReader { chartGeometry in
                    ZStack {
                        GlucoseChartView(glucoseChartType: .liveActivity, bgReadingValues: state.bgReadingValues, bgReadingDates: state.bgReadingDates, isMgDl: state.isMgDl, urgentLowLimitInMgDl: state.urgentLowLimitInMgDl, lowLimitInMgDl: state.lowLimitInMgDl, highLimitInMgDl: state.highLimitInMgDl, urgentHighLimitInMgDl: state.urgentHighLimitInMgDl, liveActivityType: .normal, hoursToShowScalingHours: nil, glucoseCircleDiameterScalingHours: nil, overrideChartHeight: nil, overrideChartWidth: max(chartGeometry.size.width, 0), highContrast: nil)

                        if state.warnUserToOpenApp {
                            VStack(alignment: .center) {
                                Spacer()
                                openAppWarning("Open \(ConstantsHomeView.applicationName)")
                                Spacer()
                            }
                            .padding(8)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 15)
            .frame(maxWidth: .infinity)
            .activityBackgroundTint(.black)
            .padding(.top, 10)
            .padding(.bottom, 10)

        case .large:
            // Detailed presentation with full chart and metadata.
            ZStack {
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 10) {
                        Text("\(state.bgValueStringInUserChosenUnit()) \(state.trendArrow())")
                            .font(.largeTitle).fontWeight(.bold)
                            .foregroundStyle(state.bgTextColor())
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)

                        if let deviceStatusIconImage = state.deviceStatusIconImage(), let deviceStatusColor = state.deviceStatusColor() {
                            deltaText(font: .title)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)

                            Spacer(minLength: 6)

                            if state.showsTherapyMetrics {
                                aidMetrics()
                            }

                            deviceStatusIconImage
                                .font(.title3).bold()
                                .foregroundStyle(deviceStatusColor)
                        } else {
                            Spacer()

                            if state.showsTherapyMetrics {
                                deltaText(font: .title)
                                aidMetrics()
                            } else {
                                deltaAndUnitText(font: .title)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                            }
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    .padding(.leading, 15)
                    .padding(.trailing, 15)

                    GeometryReader { chartGeometry in
                        GlucoseChartView(glucoseChartType: .liveActivity, bgReadingValues: state.bgReadingValues, bgReadingDates: state.bgReadingDates, isMgDl: state.isMgDl, urgentLowLimitInMgDl: state.urgentLowLimitInMgDl, lowLimitInMgDl: state.lowLimitInMgDl, highLimitInMgDl: state.highLimitInMgDl, urgentHighLimitInMgDl: state.urgentHighLimitInMgDl, liveActivityType: .large, hoursToShowScalingHours: nil, glucoseCircleDiameterScalingHours: nil, overrideChartHeight: nil, overrideChartWidth: max(chartGeometry.size.width, 0), highContrast: nil)
                    }
                    .frame(height: ConstantsGlucoseChartSwiftUI.viewHeightLiveActivityLarge)
                    .padding(.horizontal, 15)

                    HStack(alignment: .center, spacing: 8) {
                        if let sensorNoiseIndicatorColor = state.sensorNoiseIndicatorColor() {
                            SensorNoiseIndicatorView(
                                color: sensorNoiseIndicatorColor,
                                size: 18
                            )
                        }

                        // Prefer the follower patient name when one is available.
                        Text(state.followerPatientName ?? state.dataSourceDescription)
                            .font(.caption).bold()
                            .foregroundStyle(Color("colorSecondary"))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 8)

                        Text("Last reading at \(state.bgReadingDate?.formatted(date: .omitted, time: .shortened) ?? "--:--")")
                            .font(.caption)
                            .foregroundStyle(Color("colorSecondary"))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .padding(.horizontal, 20)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if state.warnUserToOpenApp {
                    VStack(alignment: .center) {
                        openAppWarning("Please open \(ConstantsHomeView.applicationName)")
                    }
                }
            }
            .activityBackgroundTint(.black)

        case .calm:
            CalmLiveActivityView(state: state)

        case .disabled:
            EmptyView()
        }
    }

    private func deltaText(font: Font) -> Text {
        Text(state.deltaChangeStringInUserChosenUnit())
            .font(font).fontWeight(.semibold)
            .foregroundColor(state.deltaChangeTextColor())
    }

    private func deltaAndUnitText(font: Font) -> Text {
        deltaText(font: font)
            + Text(" \(state.bgUnitString)")
            .font(font)
            .foregroundColor(Color("colorTertiary"))
    }

    private func aidMetrics() -> some View {
        // Match the delta size, with room to adapt on narrower screens.
        ViewThatFits(in: .horizontal) {
            aidMetricsRow(font: .title)
            aidMetricsRow(font: .system(size: 26))
            aidMetricsRow(font: .system(size: 24))
        }
    }

    private func aidMetricsRow(font: Font) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let metrics = state.resolvedTherapyMetrics
            HStack(alignment: .center, spacing: 12) {
                if metrics.iob.isVisible(at: context.date) {
                    let iobValue = metrics.iob.value(at: context.date)?.formatted(.number.precision(.fractionLength(1))) ?? "-"
                    aidMetric(value: iobValue, unit: "U", font: font)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(metrics.iob.accessibilityName(isIOB: true))
                        .accessibilityValue("\(iobValue) U")
                }
                if metrics.cob.isVisible(at: context.date) {
                    aidMetric(value: metrics.cob.number(isIOB: false, at: context.date), unit: "g", font: font)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(metrics.cob.accessibilityName(isIOB: false))
                        .accessibilityValue(metrics.cob.formatted(isIOB: false, at: context.date))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .lineLimit(1)
        }
    }

    private func aidMetric(value: String, unit: String, font: Font) -> some View {
        HStack(alignment: .center, spacing: 2) {
            Text(value)
                .fontWeight(.regular)

            Text(unit)
        }
        .font(font)
        .foregroundColor(Color("colorSecondary"))
    }

    private func openAppWarning(_ text: String) -> some View {
        Text(text)
            .font(.footnote).bold()
            .foregroundStyle(.black)
            .multilineTextAlignment(.center)
            .padding(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
            .background(.cyan).opacity(0.9)
            .cornerRadius(10)
    }
}

/// shared warm-up view for the Lock Screen, Dynamic Island, CarPlay and Smart Stack
struct LiveActivitySensorWarmupView: View {
    let endDate: Date
    var waitingForReading = false
    var compactWidth: CGFloat? = nil

    var body: some View {
        if let compactWidth {
            compactContent(width: compactWidth)
        } else {
            phoneContent
        }
    }

    private var phoneContent: some View {
        HStack(spacing: 40) {
            Image("AppIconPreview")
                .resizable()
                .scaledToFit()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .accessibilityLabel(ConstantsHomeView.applicationName)

            HStack(spacing: 8) {
                Image(systemName: "hourglass")
                    .font(.title2)
                    .foregroundStyle(.orange)
                    .fixedSize()
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(waitingForReading ? Texts_Common.sensorWarmupComplete : Texts_Common.sensorWarmingUp)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(waitingForReading ? Texts_Common.sensorWaitingForReading : String(format: Texts_Common.sensorWarmupUntilFormat, endDate.formatted(date: .omitted, time: .shortened)))
                        .font(.subheadline)
                        .foregroundStyle(Color("colorSecondary"))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // keep the horizontal padding here to avoid adding it again in the containing view
        .padding(.leading, 24)
        .padding(.trailing, 8)
        .accessibilityElement(children: .combine)
    }

    private func compactContent(width: CGFloat) -> some View {
        let roomy = width >= 280
        let iconSize: CGFloat = roomy ? 40 : 32

        return HStack(spacing: roomy ? 20 : 12) {
            Image("AppIconPreview")
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .clipShape(RoundedRectangle(cornerRadius: roomy ? 9 : 7))
                .accessibilityLabel(ConstantsHomeView.applicationName)

            HStack(spacing: roomy ? 8 : 6) {
                Image(systemName: "hourglass")
                    .font(.system(size: roomy ? 18 : 16))
                    .foregroundStyle(.orange)
                    .fixedSize()
                    .accessibilityHidden(true)

                // fit both lines together so "Until" doesn't become larger than the title
                ViewThatFits(in: .horizontal) {
                    compactText(titleSize: roomy ? 16 : 14, timeSize: roomy ? 14 : 12)
                    compactText(titleSize: 12, timeSize: 10)
                    compactText(titleSize: 10, timeSize: 9, scalesToFit: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, roomy ? 12 : 10)
        .accessibilityElement(children: .combine)
    }

    private func compactText(titleSize: CGFloat, timeSize: CGFloat, scalesToFit: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(waitingForReading ? Texts_Common.sensorWarmupComplete : Texts_Common.sensorWarmingUp)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(.white)
            Text(waitingForReading ? Texts_Common.sensorWaitingForReading : String(format: Texts_Common.sensorWarmupUntilFormat, endDate.formatted(date: .omitted, time: .shortened)))
                .font(.system(size: timeSize))
                .foregroundStyle(Color("colorSecondary"))
        }
        .lineLimit(1)
        .minimumScaleFactor(scalesToFit ? 0.5 : 1)
        .fixedSize(horizontal: !scalesToFit, vertical: false)
    }
}

// MARK: - Calm style (fork)

/// Fork: Lock Screen Live Activity that matches the calm home layout's deep green hero card.
/// Reading and trend share one row, a range-coloured chart sits below, and the footer shows the
/// data source and when the last reading arrived. Missing data is left as a visible gap.
struct CalmLiveActivityView: View {
    let state: XDripWidgetAttributes.ContentState

    static let background = Color(red: 0.05, green: 0.19, blue: 0.14)
    static let steadyPill = Color(red: 0.85, green: 0.95, blue: 0.62)
    static let highPill = Color(red: 0.98, green: 0.80, blue: 0.45)
    static let lowPill = Color(red: 0.98, green: 0.66, blue: 0.58)
    static let pillInk = Color(red: 0.07, green: 0.17, blue: 0.13)

    private var isFresh: Bool {
        guard let date = state.bgReadingDate else { return false }
        return date > Date().addingTimeInterval(-ConstantsWidgetExtension.bgReadingDateStaleInMinutes)
    }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(state.bgValueStringInUserChosenUnit())
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .foregroundStyle(isFresh ? Color.white : Color.white.opacity(0.45))
                        Text(state.bgUnitString)
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.85))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                    Spacer(minLength: 6)

                    trendPill
                }

                CalmLiveActivityChart(state: state)
                    .frame(height: 62)

                HStack(alignment: .center, spacing: 8) {
                    Circle()
                        .fill(state.sensorNoiseIndicatorColor() ?? Color.green)
                        .frame(width: 10, height: 10)
                    Text(state.followerPatientName ?? state.dataSourceDescription)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text("Last reading at \(state.bgReadingDate?.formatted(date: .omitted, time: .shortened) ?? "--:--")")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            if state.warnUserToOpenApp {
                Text("Please open \(ConstantsHomeView.applicationName)")
                    .font(.footnote).bold()
                    .foregroundStyle(Self.pillInk)
                    .padding(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
                    .background(Capsule().fill(Self.steadyPill))
            }
        }
        .activityBackgroundTint(Self.background)
        .activitySystemActionForegroundColor(.white)
    }

    private var trendPill: some View {
        let (arrow, word) = trendDescription
        return HStack(spacing: 6) {
            if !arrow.isEmpty { Text(arrow).fontWeight(.semibold) }
            Text(word)
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(Self.pillInk)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Capsule().fill(pillColor))
    }

    private var pillColor: Color {
        Self.pillColor(valueInMgDl: state.bgValueInMgDl, lowLimitInMgDl: state.lowLimitInMgDl, highLimitInMgDl: state.highLimitInMgDl, isFresh: isFresh)
    }

    private var trendDescription: (String, String) {
        Self.trendDescription(slopeOrdinal: state.slopeOrdinal, isFresh: isFresh)
    }

    static func pillColor(valueInMgDl: Double?, lowLimitInMgDl: Double, highLimitInMgDl: Double, isFresh: Bool) -> Color {
        guard isFresh, let value = valueInMgDl else { return Color.white.opacity(0.55) }
        if value <= lowLimitInMgDl { return lowPill }
        if value >= highLimitInMgDl { return highPill }
        return steadyPill
    }

    static func trendDescription(slopeOrdinal: Int, isFresh: Bool) -> (String, String) {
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

/// Range-coloured glucose line for the calm Live Activity. Readings are grouped into runs of the
/// same colour band (sharing the boundary point so the line stays continuous), and a gap of more
/// than 15 minutes starts a new run so missing data shows as a break rather than a straight line.
struct CalmLiveActivityChart: View {
    let bgReadingValues: [Double]
    let bgReadingDates: [Date]
    let isMgDl: Bool
    let urgentLowLimitInMgDl: Double
    let lowLimitInMgDl: Double
    let highLimitInMgDl: Double
    let urgentHighLimitInMgDl: Double
    var hoursToShow: Double = 6
    var lineWidth: CGFloat = 3
    var gridStrideHours: Int = 2

    private static let maximumGap: TimeInterval = 15 * 60

    init(bgReadingValues: [Double], bgReadingDates: [Date], isMgDl: Bool, urgentLowLimitInMgDl: Double, lowLimitInMgDl: Double, highLimitInMgDl: Double, urgentHighLimitInMgDl: Double, hoursToShow: Double = 6, lineWidth: CGFloat = 3, gridStrideHours: Int = 2) {
        self.bgReadingValues = bgReadingValues
        self.bgReadingDates = bgReadingDates
        self.isMgDl = isMgDl
        self.urgentLowLimitInMgDl = urgentLowLimitInMgDl
        self.lowLimitInMgDl = lowLimitInMgDl
        self.highLimitInMgDl = highLimitInMgDl
        self.urgentHighLimitInMgDl = urgentHighLimitInMgDl
        self.hoursToShow = hoursToShow
        self.lineWidth = lineWidth
        self.gridStrideHours = gridStrideHours
    }

    init(state: XDripWidgetAttributes.ContentState) {
        self.init(bgReadingValues: state.bgReadingValues, bgReadingDates: state.bgReadingDates, isMgDl: state.isMgDl, urgentLowLimitInMgDl: state.urgentLowLimitInMgDl, lowLimitInMgDl: state.lowLimitInMgDl, highLimitInMgDl: state.highLimitInMgDl, urgentHighLimitInMgDl: state.urgentHighLimitInMgDl)
    }

    private struct Run: Identifiable {
        let id: Int
        let color: Color
        var points: [(date: Date, value: Double)]
    }

    private var points: [(date: Date, value: Double)] {
        let start = Date().addingTimeInterval(-hoursToShow * 3600)
        return zip(bgReadingDates, bgReadingValues)
            .filter { $0.0 >= start && $0.1 >= 40 }
            .map { (date: $0.0, value: $0.1) }
            .sorted { $0.date < $1.date }
    }

    private func color(for value: Double) -> Color {
        if value >= urgentHighLimitInMgDl || value <= urgentLowLimitInMgDl {
            return Color(red: 0.95, green: 0.30, blue: 0.25)
        }
        if value >= highLimitInMgDl || value <= lowLimitInMgDl {
            return Color(red: 0.96, green: 0.72, blue: 0.20)
        }
        return Color(red: 0.62, green: 0.86, blue: 0.48)
    }

    private var runs: [Run] {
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
        let values = points.map(\.value)
        let lower = min(lowLimitInMgDl - 20, (values.min() ?? 100) - 10)
        let upper = max(highLimitInMgDl + 30, (values.max() ?? 100) + 10)
        let now = Date()

        Chart {
            RuleMark(y: .value("Low", converted(lowLimitInMgDl)))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                .foregroundStyle(Color.white.opacity(0.28))
            RuleMark(y: .value("High", converted(highLimitInMgDl)))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                .foregroundStyle(Color.white.opacity(0.28))

            ForEach(runs) { run in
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

            if let last = points.last {
                PointMark(x: .value("Time", last.date), y: .value("Glucose", converted(last.value)))
                    .symbolSize(36)
                    .foregroundStyle(Color.white)
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-hoursToShow * 3600) ... now)
        .chartYScale(domain: converted(lower) ... converted(upper))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: gridStrideHours)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .foregroundStyle(Color.white.opacity(0.22))
            }
        }
        .chartLegend(.hidden)
    }
}
