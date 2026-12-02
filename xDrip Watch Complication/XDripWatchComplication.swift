//
//  xDripWatchComplication.swift
//  xDrip Watch Complication
//
//  Created by Paul Plant on 23/2/24.
//  Copyright © 2024 Johan Degraeve. All rights reserved.
//

import WidgetKit
import SwiftUI

@main
struct XDripWatchComplicationBundle: WidgetBundle {
    var body: some Widget {
        XDripWatchComplication()
        XDripWatchComplicationLarge()
    }
}

struct XDripWatchComplication: Widget {
    let kind: String = "xDripWatchComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            XDripWatchComplication.EntryView(entry: entry)
        }
        .configurationDisplayName(ConstantsHomeView.applicationName)
        .description("Show the current blood glucose level")
    }
}

/// fork: rectangular-only complication with a large glucose value instead of the chart
struct XDripWatchComplicationLarge: Widget {
    let kind: String = "xDripWatchComplicationLarge"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: XDripWatchComplication.Provider()) { entry in
            XDripWatchComplication.EntryView(entry: entry, largeValueStyle: true)
        }
        .configurationDisplayName(ConstantsHomeView.applicationName + " Large")
        .description("Show the current blood glucose level in large digits")
        .supportedFamilies([.accessoryRectangular])
    }
}

#Preview(as: .accessoryRectangular) {
    XDripWatchComplication()
} timeline: {
    XDripWatchComplication.Entry.placeholder
}
