//
//  SharedReceiptPhotos.swift
//  ledger
//

import ImageIO
import os
import UIKit
import Vision

enum SharedReceiptPhotos {
    private static let appGroup = "group.work.spyglee.ledger"
    private static let maxPhotoDimension: CGFloat = 1600

    private static var directoryURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "shared-receipt", directoryHint: .isDirectory)
    }

    static func photoData(from image: UIImage) -> Data? {
        let scale = min(1, maxPhotoDimension / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.6)
    }

    /// Downsamples encoded image data without decoding it at full size first. A full-resolution
    /// camera photo decoded through `UIImage(data:)` alone exceeds the share extension's memory limit.
    static func photoData(fromEncoded data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPhotoDimension
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.6)
    }

    static func save(_ pages: [Data]) {
        guard let directoryURL else { return }
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directoryURL)
        guard !pages.isEmpty,
              (try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)) != nil else { return }
        for (index, page) in pages.enumerated() {
            try? page.write(to: directoryURL.appending(path: "page-\(index).jpg"))
        }
    }

    static func take() -> [Data] {
        guard let directoryURL else { return [] }
        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: directoryURL) }
        var pages: [Data] = []
        var index = 0
        while let page = try? Data(contentsOf: directoryURL.appending(path: "page-\(index).jpg")) {
            pages.append(page)
            index += 1
        }
        return pages
    }
}

/// One recognized line of text and where it sits on the page, in Vision's
/// normalized coordinates (origin at the lower left).
struct ReceiptTextFragment: Sendable {
    let text: String
    let frame: CGRect
}

/// Rebuilds receipt rows from text positions. A document transcript can put the
/// right-aligned price column into its own block, which separates a product name
/// from its price; joining fragments that share a baseline keeps each row together.
enum ReceiptTextLayout {
    /// Recognized text of one page, one printed row per line.
    static func text(of document: DocumentObservation) -> String {
        let fragments = document.document.text.lines.compactMap { line -> ReceiptTextFragment? in
            guard let text = line.topCandidates(1).first?.string else { return nil }
            return ReceiptTextFragment(text: text, frame: line.boundingBox.cgRect)
        }
        guard !fragments.isEmpty else { return document.document.text.transcript }
        return rows(from: fragments).joined(separator: "\n")
    }

    /// Groups fragments whose vertical centers are within half a line height of each
    /// other, top to bottom, and joins each row left to right.
    static func rows(from fragments: [ReceiptTextFragment]) -> [String] {
        let sorted = fragments
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.frame.midY > $1.frame.midY }
        var rows: [[ReceiptTextFragment]] = []
        for fragment in sorted {
            if let row = rows.last, belongs(fragment, to: row) {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
            }
        }
        return rows.map { row in
            row.sorted { $0.frame.minX < $1.frame.minX }
                .map { $0.text.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "   ")
        }
    }

    private static func belongs(_ fragment: ReceiptTextFragment, to row: [ReceiptTextFragment]) -> Bool {
        let rowMidY = row.map(\.frame.midY).reduce(0, +) / CGFloat(row.count)
        let height = min(row.map(\.frame.height).min() ?? 0, fragment.frame.height)
        return abs(fragment.frame.midY - rowMidY) < height / 2
    }
}

/// Logs each receipt-reading stage in debug builds only; receipt contents are
/// never logged in release builds.
enum ReceiptDebugLog {
    #if DEBUG
    private static let logger = Logger(subsystem: "work.spyglee.ledger", category: "Receipt")
    #endif

    static func log(_ stage: String, _ message: @autoclosure () -> String) {
        #if DEBUG
        let message = message()
        logger.debug("\(stage, privacy: .public):\n\(message, privacy: .private)")
        #endif
    }
}
