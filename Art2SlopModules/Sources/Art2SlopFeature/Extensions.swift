//
//  Extensions.swift
//  art2slop
//
//  Created by Francis Lazenka on 6/7/20.
//  Copyright © 2020 Ware St. All rights reserved.
//

import Foundation

extension NSTextCheckingResult {
    func text(forComponent component: String, inString string: String) -> String? {
        let nsRange = range(withName: component)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: string) else { return nil }
        return String(string[range])
    }
}

extension URL: Identifiable {
    public var id: String {
        self.absoluteString
    }
}
