//
//  AccessoryRectangularView.swift
//  xDrip Watch Complication Extension
//
//  Created by Paul Plant on 4/3/24.
//  Copyright © 2024 Johan Degraeve. All rights reserved.
//

import Foundation
import SwiftUI

extension XDripWatchComplication.EntryView {
    @ViewBuilder
    
    var accessoryRectangularView: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    HStack(alignment: .center, spacing: 4) {
                        Text("\(entry.widgetState.bgValueStringInUserChosenUnit())\(entry.widgetState.trendArrow()) ")
                            .font(.system(size: entry.widgetState.isSmallScreen() ? 20 : 24)).bold()
                            .strikethrough(entry.widgetState.isStale)
                            .foregroundStyle(entry.widgetState.bgTextColor())

                        Text(entry.widgetState.deltaChangeStringInUserChosenUnit())
                            .font(.system(size: entry.widgetState.isSmallScreen() ? 20 : 24)).fontWeight(.semibold)
                            .foregroundStyle(.colorPrimary)
                            .lineLimit(1)
                    }

                    Spacer()

                    // fork: reading age ("4m") instead of the reading's clock time; the face already shows the time
                    Text(entry.widgetState.readingAgeString())
                        .font(.system(size: entry.widgetState.isSmallScreen() ? 15 : 17))
                        .foregroundStyle(entry.widgetState.isStale ? .orange : .colorPrimary)
                        .minimumScaleFactor(0.2)
                }
                .padding(0)

                // fork: the calm range-coloured line used on the Lock Screen and in the Watch app
                CalmGlucoseLineChart(bgReadingValues: entry.widgetState.bgReadingValues ?? [], bgReadingDates: entry.widgetState.bgReadingDates ?? [], isMgDl: entry.widgetState.isMgDl, urgentLowLimitInMgDl: entry.widgetState.urgentLowLimitInMgDl, lowLimitInMgDl: entry.widgetState.lowLimitInMgDl, highLimitInMgDl: entry.widgetState.highLimitInMgDl, urgentHighLimitInMgDl: entry.widgetState.urgentHighLimitInMgDl, hoursToShow: ConstantsGlucoseChartSwiftUI.hoursToShowWatchAccessoryRectangular, lineWidth: 2, gridStrideHours: 1, lastPointSize: 16)
                    .frame(width: entry.widgetState.overrideChartWidth(), height: entry.widgetState.overrideChartHeight())
            }

            if entry.widgetState.keepAliveIsDisabled {
                Text(Texts_WatchComplication.keepAliveDisabled)
                    .font(.system(size: entry.widgetState.isSmallScreen() ? 11 : 12, weight: .semibold))
                    .foregroundStyle(.colorPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(white: 0.2).opacity(0.95), in: Capsule())
            }
        }
        .widgetBackground(backgroundView: Color.clear)
    }
}

// MARK: - fork: large-number rectangular complication

extension XDripWatchComplication.EntryView {
    /// big glucose value + trend arrow, with delta and reading age beside it. Meant for a glanceable
    /// slot (e.g. Modular Duo) next to the regular chart complication.
    @ViewBuilder
    var accessoryRectangularLargeView: some View {
        let state = entry.widgetState

        HStack(alignment: .center, spacing: 6) {
            Text(state.bgValueStringInUserChosenUnit())
                .font(.system(size: state.isSmallScreen() ? 40 : 48, weight: .bold, design: .rounded))
                .strikethrough(state.isStale)
                .foregroundStyle(state.bgTextColor())
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .widgetAccentable()

            VStack(alignment: .leading, spacing: 0) {
                Text(state.trendArrow())
                    .font(.system(size: state.isSmallScreen() ? 22 : 26, weight: .semibold))
                    .foregroundStyle(state.bgTextColor())

                Text(state.deltaChangeStringInUserChosenUnit())
                    .font(.system(size: state.isSmallScreen() ? 14 : 16, weight: .semibold))
                    .foregroundStyle(.colorPrimary)
                    .lineLimit(1)

                Text(state.keepAliveIsDisabled ? Texts_WatchComplication.keepAliveDisabled : state.readingAgeString())
                    .font(.system(size: state.isSmallScreen() ? 12 : 14))
                    .foregroundStyle(state.isStale || state.keepAliveIsDisabled ? .orange : .colorPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }

            Spacer(minLength: 0)
        }
        .widgetBackground(backgroundView: Color.clear)
    }
}
