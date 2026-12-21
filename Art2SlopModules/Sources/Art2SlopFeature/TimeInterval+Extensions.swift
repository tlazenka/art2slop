//
//  Utility.swift
//  AVPlayer-SwiftUI
//
//  Created by Chris Mash on 11/09/2019.
//  Copyright © 2019 Chris Mash. All rights reserved.
//

import Foundation

extension TimeInterval {
    private static var timeHMSFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .positional
        formatter.allowedUnits = [.minute, .second]
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()

    var asHMS: String {
        let seconds = self
        guard seconds.isFinite && !seconds.isNaN else { return "00:00" }
        return Self.timeHMSFormatter.string(from: seconds) ?? "00:00"
    }

}
