//
//  FeedbackLinks.swift
//  Ledger
//

import Foundation
import UIKit

/// The Settings links for rating Ledger and sending feedback. Both are shown to everyone.
enum FeedbackLinks {
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6841939056?action=write-review")!
    static let feedbackAddress = "hello@spyglee.work"

    /// A mailto link with app version, iOS version and device model in the visible body, so the
    /// person can read and delete them. Nothing else is included, and never financial data.
    static func feedbackEmail(appVersion: String, build: String, systemVersion: String, deviceModel: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = feedbackAddress
        let details = String(localized: "feedback_email_details \(appVersion) \(build) \(systemVersion) \(deviceModel)")
        components.queryItems = [
            URLQueryItem(name: "subject", value: String(localized: "feedback_email_subject")),
            URLQueryItem(name: "body", value: "\n\n\n" + details)
        ]
        return components.url
    }

    @MainActor
    static var currentFeedbackEmail: URL? {
        feedbackEmail(
            appVersion: Bundle.main.shortVersion,
            build: Bundle.main.buildNumber,
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: deviceModel
        )
    }

    /// The hardware identifier, e.g. "iPhone17,3"; `UIDevice.model` only says "iPhone".
    static var deviceModel: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
