//
//  MainViewHeaderView.swift
//  xDrip Watch App
//
//  Created by Paul Plant on 21/2/24.
//  Copyright © 2024 Johan Degraeve. All rights reserved.
//

import Foundation
import SwiftUI

struct MainViewHeaderView: View {
    @EnvironmentObject var watchState: WatchStateModel
    
    let isSmallScreen = ConstantsAppleWatch.isSmallScreen()
    
    let originalTextScaleValue = 1.0
    let animatedTextScaleValue = 1.1
    @State private var textScaleValue = 1.0
    
    /// fork: readings older than this are shown faded, like the calm Lock Screen card.
    private var isFresh: Bool {
        guard let date = watchState.bgReadingDate() else { return false }
        return date > Date().addingTimeInterval(-11 * 60)
    }

    var body: some View {
        // fork: calm layout. Big white value with its unit, and a coloured pill for trend and change.
        HStack(alignment: .center, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(watchState.bgValueStringInUserChosenUnit())
                    .font(.system(size: isSmallScreen ? 40 : 48, weight: .bold, design: .rounded))
                    .foregroundStyle(isFresh ? Color.white : Color.white.opacity(0.45))
                    .minimumScaleFactor(0.5)
                    .allowsTightening(true)
                    .lineLimit(1)
                    .scaleEffect(textScaleValue, anchor: .leading)

                Text(watchState.bgUnitString())
                    .font(.system(size: isSmallScreen ? 11 : 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .lineLimit(1)
                    .fixedSize()
            }
            .layoutPriority(1)

            Spacer(minLength: 2)

            trendPill
        }
        .padding(.trailing, 6)
        .animation(.easeOut(duration: 0.3), value: textScaleValue)
        .onChange(of: watchState.bgValueStringInUserChosenUnit()) { oldState, newState in
            animateTextScale()
        }
        .onChange(of: watchState.updateMainViewDate) { oldState, newState in
            animateTextScale()
        }
    }
    
    private var trendPill: some View {
        let (arrow, _) = CalmPalette.trendDescription(slopeOrdinal: watchState.slopeOrdinal, isFresh: isFresh)
        return HStack(spacing: 3) {
            if !arrow.isEmpty {
                Text(arrow).fontWeight(.bold)
            }
            Text(isFresh ? watchState.deltaChangeStringInUserChosenUnit() : "--")
        }
        .font(.system(size: isSmallScreen ? 14 : 16, weight: .semibold, design: .rounded))
        .foregroundStyle(CalmPalette.pillInk)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(CalmPalette.pillColor(valueInMgDl: watchState.bgValueInMgDl(), lowLimitInMgDl: watchState.lowLimitInMgDl, highLimitInMgDl: watchState.highLimitInMgDl, isFresh: isFresh)))
    }

    func animateTextScale(){
        textScaleValue = animatedTextScaleValue
        DispatchQueue.main.asyncAfter(deadline: DispatchTime.now() + 0.3){
            textScaleValue = originalTextScaleValue
        }
    }
}

struct MainViewHeaderView_Previews: PreviewProvider {
    static func bgDateArray() -> [Date] {
        let endDate = Date()
        let startDate = endDate.addingTimeInterval(-3600 * 12)
        var currentDate = startDate
        
        var dateArray: [Date] = []
        
        while currentDate < endDate {
            dateArray.append(currentDate)
            currentDate = currentDate.addingTimeInterval(60 * 5)
        }
        
        return dateArray
    }
    
    static func bgValueArray() -> [Double] {
        var bgValueArray:[Double] = Array(repeating: 0, count: 144)
        var currentValue: Double = 120
        var increaseValues: Bool = true
        
        for index in bgValueArray.indices {
            let randomValue = Double(Int.random(in: -10..<30))
            
            if currentValue < 70 {
                increaseValues = true
                bgValueArray[index] = currentValue + abs(randomValue)
            } else if currentValue > 180 {
                increaseValues = false
                bgValueArray[index] = currentValue - abs(randomValue)
            } else {
                bgValueArray[index] = currentValue + (increaseValues ? randomValue : -randomValue)
            }
            currentValue = bgValueArray[index]
        }
        return bgValueArray
    }
    
    static var previews: some View {
        let watchState = WatchStateModel()
        
        watchState.bgReadingValues = bgValueArray()
        watchState.bgReadingDates = bgDateArray()
        watchState.isMgDl = true
        watchState.slopeOrdinal = 5
        watchState.deltaValueInUserUnit = -2
        watchState.urgentLowLimitInMgDl = 60
        watchState.lowLimitInMgDl = 80
        watchState.highLimitInMgDl = 140
        watchState.urgentHighLimitInMgDl = 180
        watchState.updatedDate = Date().addingTimeInterval(-120)
        watchState.activeSensorDescription = "Data Source"
        watchState.sensorAgeInMinutes = Double(Int.random(in: 1..<14400))
        watchState.sensorMaxAgeInMinutes = 14400
        
        return Group {
            MainViewHeaderView()
        }.environmentObject(watchState)
    }
}
