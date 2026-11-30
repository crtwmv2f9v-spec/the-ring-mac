import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

// MARK: - Optional Live Window Thumbnail Cache (ScreenCaptureKit, Public API)

@MainActor
public final class ThumbnailService: ObservableObject {
    @Published public private(set) var thumbnails: [CGWindowID: NSImage] = [:]

    private var timestamps: [CGWindowID: Date] = [:]
    private var inFlight = Set<CGWindowID>()
    private let ttl: TimeInterval = 3.0

    public init() {}

    public func cachedThumbnail(for windowID: CGWindowID?) -> NSImage? {
        guard let windowID else { return nil }
        return thumbnails[windowID]
    }

    public func prefetch(windowIDs: [CGWindowID], enabled: Bool) {
        guard enabled, CGPreflightScreenCaptureAccess() else { return }
        let now = Date()
        let needed = windowIDs.filter { id in
            if inFlight.contains(id) { return false }
            if let ts = timestamps[id], now.timeIntervalSince(ts) < ttl { return false }
            return true
        }
        guard !needed.isEmpty else { return }

        for id in needed { inFlight.insert(id) }

        Task {
            defer {
                for id in needed { inFlight.remove(id) }
            }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
                return
            }
            let byID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })

            for id in needed {
                guard let scWindow = byID[id] else { continue }
                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                let config = SCStreamConfiguration()
                let aspect = max(0.3, min(3.0, scWindow.frame.width / max(scWindow.frame.height, 1)))
                config.width = 360
                config.height = max(120, Int(360.0 / aspect))
                config.scalesToFit = true
                config.showsCursor = false

                if let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                    let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    self.thumbnails[id] = nsImage
                    self.timestamps[id] = Date()
                }
            }
        }
    }

    public func clearCache() {
        thumbnails.removeAll()
        timestamps.removeAll()
    }
}
