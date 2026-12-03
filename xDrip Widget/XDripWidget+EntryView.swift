//
//  XDripWidget+EntryView.swift
//  xDrip Widget Extension
//
//  Created by Paul Plant on 4/3/24.
//  Copyright © 2024 Johan Degraeve. All rights reserved.
//

import SwiftUI
import Foundation
import WidgetKit

extension XDripWidget {
    // main complication view body
    struct EntryView : View {
        // get the widget's family so that we can show the correct view
        @Environment(\.widgetFamily) private var widgetFamily
        
        // check if the widget container background has been removed by iOS
        // this allows us to check if the widget is being displayed in StandBy mode
        @Environment(\.showsWidgetContainerBackground) var isNotBeingUsedInStandByMode
        
        // check if we should consider that we're during the night and use this
        // to display the widget in high-contrast mode
        // will only be used in conjunction with isNotInStandByMode
        func isAtNight() -> Bool {
            if let currentHour = Calendar.current.dateComponents([.hour], from: Date()).hour, currentHour > ConstantsWidgetExtension.nightModeFromHour || currentHour < ConstantsWidgetExtension.nightModeUntilHour {
                return entry.widgetState.allowStandByHighContrast
            } else {
                return false
            }
        }
        
        var entry: Entry
        
        var body: some View {
            ZStack {
                switch widgetFamily {
                case .systemSmall:
                    if isNotBeingUsedInStandByMode { calmSystemView(.small) } else { systemSmallView }
                case .systemMedium:
                    calmSystemView(.medium)
                case .systemLarge:
                    calmSystemView(.large)
                case .accessoryCircular:
                    accessoryCircularView
                case .accessoryRectangular:
                    accessoryRectangularView
                default:
                    Text("No Data Available")
                }

                if showsKeepAliveDisabledMessage,
                   let keepAliveDisabledMessage = entry.widgetState.keepAliveDisabledMessage {
                    Text(keepAliveDisabledMessage)
                        .font(.caption.bold())
                        .foregroundStyle(.colorPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(white: 0.2).opacity(0.95), in: Capsule())
                        .padding(.horizontal, 6)
                }
            }
        }

        private var showsKeepAliveDisabledMessage: Bool {
            guard entry.widgetState.keepAliveDisabledMessage != nil else { return false }

            switch widgetFamily {
            case .systemSmall, .systemMedium, .systemLarge:
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - Calm home screen widgets

/// Deep green home screen widgets matching the calm home hero card and the Calm Live Activity.
/// StandBy keeps the original high-contrast views, which are tuned for night mode.
extension XDripWidget.EntryView {
    enum CalmWidgetSize { case small, medium, large }

    private var calmIsFresh: Bool {
        guard let date = entry.widgetState.bgReadingDate else { return false }
        return date > Date().addingTimeInterval(-ConstantsWidgetExtension.bgReadingDateStaleInMinutes)
    }

    func calmSystemView(_ size: CalmWidgetSize) -> some View {
        let state = entry.widgetState
        let valueSize: CGFloat = size == .small ? 34 : (size == .medium ? 40 : 52)
        let unitSize: CGFloat = size == .small ? 13 : (size == .medium ? 17 : 20)
        let hours: Double = size == .small ? 3 : (size == .medium ? 6 : 12)

        return VStack(alignment: .leading, spacing: size == .large ? 10 : 6) {
            if size == .small {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    calmValue(size: valueSize)
                    Text(state.bgUnitString)
                        .font(.system(size: unitSize, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.8))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)

                HStack(spacing: 6) {
                    calmTrendPill(fontSize: 13, compact: true)
                    Spacer(minLength: 0)
                    calmDeviceStatus
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        calmValue(size: valueSize)
                        Text(state.bgUnitString)
                            .font(.system(size: unitSize, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.85))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                    Spacer(minLength: 6)

                    calmDeviceStatus
                    calmTrendPill(fontSize: size == .large ? 18 : 16, compact: false)
                }
            }

            CalmLiveActivityChart(
                bgReadingValues: state.bgReadingValues ?? [],
                bgReadingDates: state.bgReadingDates ?? [],
                isMgDl: state.isMgDl,
                urgentLowLimitInMgDl: state.urgentLowLimitInMgDl,
                lowLimitInMgDl: state.lowLimitInMgDl,
                highLimitInMgDl: state.highLimitInMgDl,
                urgentHighLimitInMgDl: state.urgentHighLimitInMgDl,
                hoursToShow: hours,
                lineWidth: size == .small ? 2.5 : 3,
                gridStrideHours: size == .large ? 3 : (size == .medium ? 2 : 1)
            )
            .frame(maxHeight: .infinity)

            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(calmIsFresh ? Color(red: 0.62, green: 0.86, blue: 0.48) : Color.white.opacity(0.4))
                    .frame(width: 8, height: 8)
                if size != .small {
                    Text(state.followerPatientName ?? state.dataSourceDescription)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                }
                Text(size == .small
                     ? (state.bgReadingDate?.formatted(date: .omitted, time: .shortened) ?? "--:--")
                     : "Last reading at \(state.bgReadingDate?.formatted(date: .omitted, time: .shortened) ?? "--:--")")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if size == .small { Spacer(minLength: 0) }
            }
        }
        .widgetBackground(backgroundView: CalmLiveActivityView.background)
    }

    private func calmValue(size: CGFloat) -> some View {
        Text(entry.widgetState.bgValueStringInUserChosenUnit())
            .font(.system(size: size, weight: .bold, design: .rounded))
            .foregroundStyle(calmIsFresh ? Color.white : Color.white.opacity(0.45))
    }

    private func calmTrendPill(fontSize: CGFloat, compact: Bool) -> some View {
        let state = entry.widgetState
        let (arrow, word) = CalmLiveActivityView.trendDescription(slopeOrdinal: state.slopeOrdinal, isFresh: calmIsFresh)
        return HStack(spacing: 5) {
            if !arrow.isEmpty { Text(arrow).fontWeight(.semibold) }
            Text(compact && !calmIsFresh ? "No data" : word)
        }
        .font(.system(size: fontSize, weight: .medium))
        .foregroundStyle(CalmLiveActivityView.pillInk)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, compact ? 10 : 13)
        .padding(.vertical, compact ? 5 : 6)
        .background(Capsule().fill(CalmLiveActivityView.pillColor(valueInMgDl: state.bgValueInMgDl, lowLimitInMgDl: state.lowLimitInMgDl, highLimitInMgDl: state.highLimitInMgDl, isFresh: calmIsFresh)))
    }

    @ViewBuilder
    private var calmDeviceStatus: some View {
        if let icon = entry.widgetState.deviceStatusIconImage(), let color = entry.widgetState.deviceStatusColor() {
            icon.font(.subheadline).bold().foregroundStyle(color)
        }
    }
}
