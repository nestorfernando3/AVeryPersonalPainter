import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Observation
import SwiftUI

// MARK: - Reference Value Study Mode & Cached 5×5 Display P3 Bitmap

public enum ReferenceToneMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case grayscale
    case posterize3
    case posterize5

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .original: StudioL10n.string("Color")
        case .grayscale: StudioL10n.string("Grises")
        case .posterize3: StudioL10n.string("3 tonos")
        case .posterize5: StudioL10n.string("5 tonos")
        }
    }
}

/// Pre-decoded, resized (max edge 2048 px) Display P3 RGBA8 bitmap for zero-latency 5×5 eyedropper sampling.
public struct ReferenceSamplingBitmap: Equatable, Sendable {
    public static let maxEdge: Int = 2048

    public let width: Int
    public let height: Int
    public let rgba8: [UInt8]

    public init?(width: Int, height: Int, rgba8: [UInt8]) {
        guard width > 0, height > 0, rgba8.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.rgba8 = rgba8
    }

    /// Averages a 5×5 pixel neighborhood in linear Display P3 light around normalized `(u, v) in [0, 1]²`.
    public func sampleAverage5x5DisplayP3(
        normalizedX u: Double,
        normalizedY v: Double
    ) -> (r: Float, g: Float, b: Float)? {
        guard width > 0, height > 0, u.isFinite, v.isFinite,
              u >= 0.0, u <= 1.0, v >= 0.0, v <= 1.0 else {
            return nil
        }
        let cx = min(max(Int((u * Double(width)).rounded(.down)), 0), width - 1)
        let cy = min(max(Int((v * Double(height)).rounded(.down)), 0), height - 1)

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var count = 0

        for dy in -2...2 {
            let py = min(max(cy + dy, 0), height - 1)
            let rowOffset = py * width * 4
            for dx in -2...2 {
                let px = min(max(cx + dx, 0), width - 1)
                let idx = rowOffset + px * 4
                let r = Double(rgba8[idx]) / 255.0
                let g = Double(rgba8[idx + 1]) / 255.0
                let b = Double(rgba8[idx + 2]) / 255.0
                sumR += ReferenceImageModel.displayP3ToLinear(r)
                sumG += ReferenceImageModel.displayP3ToLinear(g)
                sumB += ReferenceImageModel.displayP3ToLinear(b)
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let inv = 1.0 / Double(count)
        return (
            Float(ReferenceImageModel.linearToDisplayP3(sumR * inv)),
            Float(ReferenceImageModel.linearToDisplayP3(sumG * inv)),
            Float(ReferenceImageModel.linearToDisplayP3(sumB * inv))
        )
    }
}

// MARK: - ReferenceImageModel

/// Dedicated `@MainActor @Observable` store owning the floating Reference Image panel:
/// image decoding & security-scoped bookmark persistence, zoom/pan/flip/opacity/tone-study cache,
/// 5×5 Display P3 eyedropper sampling, and linearized Beer-Lambert pigment recipe matching.
@MainActor
@Observable
public final class ReferenceImageModel {
    private static let referenceBookmarkDefaultsKey = "avpp.referenceImageBookmark"

    /// Thread-safe shared Display P3 `CIContext` (`CIContext` is documented immutable and
    /// thread-safe for concurrent `createCGImage` calls off `@MainActor`).
    private final class ThreadSafeCIContext: @unchecked Sendable {
        static let shared = ThreadSafeCIContext()
        let context: CIContext

        private init() {
            let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            self.context = CIContext(options: [
                .workingColorSpace: p3,
                .outputColorSpace: p3,
            ])
        }
    }

    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private var activeSecurityScopedReferenceURL: URL?

    @ObservationIgnored
    private var referenceDisplayCGImage: CGImage?

    @ObservationIgnored
    private var referenceToneCache: [ReferenceToneMode: CGImage] = [:]

    @ObservationIgnored
    private var imageLoadTask: Task<Void, Never>?

    @ObservationIgnored
    private var toneRenderTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeLoadGeneration: UInt64 = 0

    @ObservationIgnored
    private var didEvictActiveReferenceForClosedPanel: Bool = false

    @ObservationIgnored
    public private(set) var referenceSamplingBitmap: ReferenceSamplingBitmap?

    @ObservationIgnored
    public var onToast: ((_ message: String, _ detail: String?) -> Void)?

    public var isReferenceWindowOpen: Bool = false
    public var referenceImage: NSImage? = nil
    public var referenceImageURL: URL? = nil
    /// Bumped whenever an off-main-actor CoreImage tone render populates `referenceToneCache`.
    public private(set) var toneCacheRevision: UInt64 = 0
    public var referenceOpacity: Double = 1.0 {
        didSet {
            let clamped = referenceOpacity.isFinite ? min(max(referenceOpacity, 0.15), 1.0) : 1.0
            if clamped != referenceOpacity {
                referenceOpacity = clamped
            }
        }
    }
    public var referenceGrayscale: Bool = false {
        didSet {
            guard oldValue != referenceGrayscale else { return }
            if referenceGrayscale && referenceToneMode == .original {
                referenceToneMode = .grayscale
            } else if !referenceGrayscale && referenceToneMode != .original {
                referenceToneMode = .original
            }
        }
    }
    public var referenceToneMode: ReferenceToneMode = .original {
        didSet {
            guard oldValue != referenceToneMode else { return }
            let shouldBeGrayscale = referenceToneMode != .original
            if referenceGrayscale != shouldBeGrayscale {
                referenceGrayscale = shouldBeGrayscale
            }
        }
    }
    public var referenceFlipHorizontal: Bool = false
    public var referenceZoom: Double = 1.0 {
        didSet {
            let clamped = referenceZoom.isFinite ? min(max(referenceZoom, 1.0), 4.0) : 1.0
            if clamped != referenceZoom {
                referenceZoom = clamped
            }
        }
    }
    public var referencePanOffset: CGSize = .zero
    public var referenceAlwaysOnTop: Bool = true
    public var isReferenceEyedropperActive: Bool = false
    public var lastReferenceSampledColor: Color? = nil
    public var lastReferenceAchievedColor: Color? = nil
    public var lastReferenceDeltaE: Double? = nil
    public var referenceDragStartOffset: CGSize? = nil
    public var referenceZoomAtGestureStart: Double? = nil
    public var referenceLastViewportSize: CGSize = .zero
    public var referenceLastFittedSize: CGSize = .zero
    public var isReferenceDropTargeted: Bool = false
    public var onOpenReferencePanelRequested: (() -> Void)? = nil

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    public func openReferencePanel() {
        isReferenceWindowOpen = true
        onOpenReferencePanelRequested?()
    }

    public func resetReferenceView() {
        referenceZoom = 1.0
        referencePanOffset = .zero
    }

    public func stopAccessingSecurityScopedResource() {
        imageLoadTask?.cancel()
        imageLoadTask = nil
        toneRenderTask?.cancel()
        toneRenderTask = nil
        if let scopedURL = activeSecurityScopedReferenceURL {
            scopedURL.stopAccessingSecurityScopedResource()
            activeSecurityScopedReferenceURL = nil
        }
    }

    /// Number of cached value-study tone textures currently retained in memory (primarily for tests/telemetry).
    public var cachedToneImageCount: Int {
        referenceToneCache.count
    }

    /// `true` when the panel has either a disk URL or a saved bookmark from which its downsampled
    /// pixel buffers can be lazily reloaded on next open.
    public var canReloadReferenceFromDisk: Bool {
        referenceImageURL != nil || userDefaults.data(forKey: Self.referenceBookmarkDefaultsKey) != nil
    }

    /// Evicts CoreImage tone caches (and full pixel buffers when reloadable from disk/bookmark)
    /// when the Reference Panel closes so closed panels hold ~0 MB instead of 80–250+ MB.
    public func evictDisplayCachesOnPanelClose() {
        activeLoadGeneration &+= 1
        imageLoadTask?.cancel()
        imageLoadTask = nil
        toneRenderTask?.cancel()
        toneRenderTask = nil
        referenceToneCache.removeAll()
        if canReloadFromDiskSafe() {
            if referenceImage != nil || referenceDisplayCGImage != nil {
                didEvictActiveReferenceForClosedPanel = true
            }
            referenceDisplayCGImage = nil
            referenceSamplingBitmap = nil
            referenceImage = nil
            if let scopedURL = activeSecurityScopedReferenceURL {
                scopedURL.stopAccessingSecurityScopedResource()
                activeSecurityScopedReferenceURL = nil
            }
        }
    }

    private func canReloadFromDiskSafe() -> Bool {
        if referenceImageURL != nil {
            return true
        }
        return userDefaults.data(forKey: Self.referenceBookmarkDefaultsKey) != nil
    }

    /// Clamps reference image pan offset so at least 25% of the image (or 100% of the viewport when
    /// zoomed >= 4x) ALWAYS remains visible inside the viewport.
    public static func clampedReferencePanOffset(
        _ offset: CGSize,
        fittedSize: CGSize,
        zoom: Double,
        viewportSize: CGSize
    ) -> CGSize {
        guard fittedSize.width > 0, fittedSize.height > 0,
              viewportSize.width > 0, viewportSize.height > 0 else {
            return .zero
        }
        let z = CGFloat(min(max(zoom.isFinite ? zoom : 1.0, 1.0), 4.0))
        let scaledW = fittedSize.width * z
        let scaledH = fittedSize.height * z
        let minVisibleW = min(scaledW * 0.25, viewportSize.width)
        let minVisibleH = min(scaledH * 0.25, viewportSize.height)
        let maxOffsetX = max((viewportSize.width + scaledW) * 0.5 - minVisibleW, 0.0)
        let maxOffsetY = max((viewportSize.height + scaledH) * 0.5 - minVisibleH, 0.0)
        let ox = offset.width.isFinite ? min(max(offset.width, -maxOffsetX), maxOffsetX) : 0.0
        let oy = offset.height.isFinite ? min(max(offset.height, -maxOffsetY), maxOffsetY) : 0.0
        return CGSize(width: ox, height: oy)
    }

    @discardableResult
    public func loadReferenceImage(from url: URL, persistBookmark: Bool = true) -> Bool {
        activeLoadGeneration &+= 1
        imageLoadTask?.cancel()
        imageLoadTask = nil
        toneRenderTask?.cancel()
        toneRenderTask = nil

        guard let decoded = Self.decodeSubsampledDisplayP3Bitmap(from: url) else {
            onToast?(StudioL10n.string("No se pudo cargar la imagen"), url.lastPathComponent)
            return false
        }
        applyDecodedReference(decoded, sourceURL: url, persistBookmark: persistBookmark)
        return true
    }

    /// Decodes and resamples the reference image to <=2048 px Display P3 off `@MainActor` via
    /// ImageIO thumbnail subsampling, avoiding full-resolution RAM spikes and main-thread stalls.
    public func loadReferenceImageAsync(
        from url: URL,
        persistBookmark: Bool = true,
        preserveViewport: Bool = false
    ) {
        activeLoadGeneration &+= 1
        let generation = activeLoadGeneration
        if !preserveViewport {
            didEvictActiveReferenceForClosedPanel = false
        }
        imageLoadTask?.cancel()
        toneRenderTask?.cancel()
        toneRenderTask = nil

        imageLoadTask = Task { @MainActor [weak self] in
            let decoded = await Self.decodeSubsampledDisplayP3BitmapOffMain(from: url)
            guard let self else { return }
            if self.activeLoadGeneration == generation {
                self.imageLoadTask = nil
            }
            guard !Task.isCancelled, self.activeLoadGeneration == generation else { return }
            guard let decoded else {
                self.onToast?(StudioL10n.string("No se pudo cargar la imagen"), url.lastPathComponent)
                return
            }
            self.applyDecodedReference(
                decoded,
                sourceURL: url,
                persistBookmark: persistBookmark,
                preserveViewport: preserveViewport
            )
            if self.referenceToneMode != .original {
                self.prepareDisplayReferenceCGImageAsync(for: self.referenceToneMode)
            }
        }
    }

    public func loadReferenceImage(
        _ image: NSImage,
        sourceURL: URL? = nil,
        persistBookmark: Bool = false
    ) {
        activeLoadGeneration &+= 1
        didEvictActiveReferenceForClosedPanel = false
        imageLoadTask?.cancel()
        imageLoadTask = nil
        toneRenderTask?.cancel()
        toneRenderTask = nil

        referenceImageURL = sourceURL
        referenceToneCache.removeAll()
        referenceDisplayCGImage = nil
        referenceSamplingBitmap = nil

        if let decoded = Self.buildCachedDisplayP3SamplingBitmap(from: image) {
            // Retain ONLY the <=2048 px downsampled CGImage-backed NSImage so the full-resolution
            // source NSImage (48–192 MB) is dropped immediately after resampling.
            referenceSamplingBitmap = decoded.bitmap
            referenceDisplayCGImage = decoded.cgImage
            referenceToneCache[.original] = decoded.cgImage
            referenceImage = NSImage(
                cgImage: decoded.cgImage,
                size: NSSize(width: decoded.bitmap.width, height: decoded.bitmap.height)
            )
            toneCacheRevision &+= 1
        } else {
            referenceImage = image
        }

        if persistBookmark, let url = sourceURL {
            saveReferenceImageBookmark(for: url)
        }
        resetReferenceView()
    }

    private func applyDecodedReference(
        _ decoded: (bitmap: ReferenceSamplingBitmap, cgImage: CGImage),
        sourceURL: URL,
        persistBookmark: Bool,
        preserveViewport: Bool = false
    ) {
        didEvictActiveReferenceForClosedPanel = false
        referenceImageURL = sourceURL
        referenceToneCache.removeAll()
        referenceSamplingBitmap = decoded.bitmap
        referenceDisplayCGImage = decoded.cgImage
        referenceToneCache[.original] = decoded.cgImage
        // Share the 2048 px CGImage directly instead of retaining a separate full-res NSImage.
        referenceImage = NSImage(
            cgImage: decoded.cgImage,
            size: NSSize(width: decoded.bitmap.width, height: decoded.bitmap.height)
        )
        toneCacheRevision &+= 1
        if persistBookmark {
            saveReferenceImageBookmark(for: sourceURL)
        }
        if !preserveViewport {
            resetReferenceView()
        }
    }

    public func setReferenceSamplingBitmapForTesting(_ bitmap: ReferenceSamplingBitmap) {
        referenceSamplingBitmap = bitmap
        referenceToneCache.removeAll()
        referenceDisplayCGImage = nil
    }

    private func saveReferenceImageBookmark(for url: URL) {
        let bookmark = (try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )) ?? (try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ))
        if let bookmark {
            userDefaults.set(bookmark, forKey: Self.referenceBookmarkDefaultsKey)
        }
    }

    /// Lazily resolves a saved bookmark (or `referenceImageURL` after cache eviction) and decodes
    /// the downsampled 2048 px Display P3 bitmap off `@MainActor`. Deduplicates overlapping opens
    /// (`showOrFront` + `.onAppear`), preserves zoom/pan when reloading an evicted image, and
    /// honors `referenceImageURL` if it differs from an older saved bookmark.
    public func restoreSavedReferenceImageAsync() {
        if referenceImage != nil && referenceDisplayCGImage != nil {
            return
        }
        guard imageLoadTask == nil else {
            return
        }

        let preserveViewport = didEvictActiveReferenceForClosedPanel
        let knownStandardizedURL = referenceImageURL?.standardizedFileURL

        if let bookmark = userDefaults.data(forKey: Self.referenceBookmarkDefaultsKey) {
            var isStale = false
            var resolvedURL: URL?
            var isSecurityScoped = false

            if let scoped = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                resolvedURL = scoped
                isSecurityScoped = true
            } else if let plain = try? URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                resolvedURL = plain
            }

            // If an explicit `referenceImageURL` was loaded without persisting a bookmark and
            // differs from an older stored bookmark, prefer `referenceImageURL` instead of
            // reverting to the stale bookmark.
            if let knownURL = knownStandardizedURL,
               resolvedURL?.standardizedFileURL != knownURL {
                loadReferenceImageAsync(
                    from: knownURL,
                    persistBookmark: false,
                    preserveViewport: preserveViewport
                )
                return
            }

            guard let url = resolvedURL else {
                userDefaults.removeObject(forKey: Self.referenceBookmarkDefaultsKey)
                if let knownURL = knownStandardizedURL {
                    loadReferenceImageAsync(
                        from: knownURL,
                        persistBookmark: false,
                        preserveViewport: preserveViewport
                    )
                }
                return
            }

            var didStartAccess = false
            if isSecurityScoped {
                didStartAccess = url.startAccessingSecurityScopedResource()
            }

            activeLoadGeneration &+= 1
            let generation = activeLoadGeneration
            let needsBookmarkRefresh = isStale
            imageLoadTask = Task { @MainActor [weak self] in
                let decoded = await Self.decodeSubsampledDisplayP3BitmapOffMain(from: url)
                guard let self else {
                    if didStartAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                    return
                }
                if self.activeLoadGeneration == generation {
                    self.imageLoadTask = nil
                }
                guard !Task.isCancelled, self.activeLoadGeneration == generation else {
                    if didStartAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                    return
                }
                guard let decoded else {
                    if didStartAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                    self.userDefaults.removeObject(forKey: Self.referenceBookmarkDefaultsKey)
                    return
                }
                if let prev = self.activeSecurityScopedReferenceURL, prev != url {
                    prev.stopAccessingSecurityScopedResource()
                }
                self.activeSecurityScopedReferenceURL = didStartAccess ? url : nil
                self.applyDecodedReference(
                    decoded,
                    sourceURL: url,
                    persistBookmark: needsBookmarkRefresh,
                    preserveViewport: preserveViewport
                )
                if self.referenceToneMode != .original {
                    self.prepareDisplayReferenceCGImageAsync(for: self.referenceToneMode)
                }
            }
        } else if let knownURL = knownStandardizedURL {
            loadReferenceImageAsync(
                from: knownURL,
                persistBookmark: false,
                preserveViewport: preserveViewport
            )
        }
    }

    public func restoreSavedReferenceImageIfAvailable() {
        guard let bookmark = userDefaults.data(forKey: Self.referenceBookmarkDefaultsKey) else {
            return
        }
        var isStale = false
        var resolvedURL: URL?
        var isSecurityScoped = false

        if let scoped = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = scoped
            isSecurityScoped = true
        } else if let plain = try? URL(
            resolvingBookmarkData: bookmark,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = plain
        }

        guard let url = resolvedURL else {
            userDefaults.removeObject(forKey: Self.referenceBookmarkDefaultsKey)
            return
        }

        var didStartAccess = false
        if isSecurityScoped {
            didStartAccess = url.startAccessingSecurityScopedResource()
        }

        guard FileManager.default.fileExists(atPath: url.path),
              let decoded = Self.decodeSubsampledDisplayP3Bitmap(from: url) else {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
            userDefaults.removeObject(forKey: Self.referenceBookmarkDefaultsKey)
            return
        }

        if let prev = activeSecurityScopedReferenceURL, prev != url {
            prev.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedReferenceURL = didStartAccess ? url : nil
        applyDecodedReference(decoded, sourceURL: url, persistBookmark: isStale)
    }

    private nonisolated static func decodeSubsampledDisplayP3BitmapOffMain(
        from url: URL
    ) async -> (bitmap: ReferenceSamplingBitmap, cgImage: CGImage)? {
        decodeSubsampledDisplayP3Bitmap(from: url)
    }

    /// Decodes an image URL directly to <=2048 px using ImageIO thumbnail subsampling so huge
    /// photographs never allocate full-resolution decoded buffers in RAM.
    private nonisolated static func decodeSubsampledDisplayP3Bitmap(
        from url: URL
    ) -> (bitmap: ReferenceSamplingBitmap, cgImage: CGImage)? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: ReferenceSamplingBitmap.maxEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        let sourceCG: CGImage?
        if let subsampled = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            sourceCG = subsampled
        } else {
            let fallbackOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false,
            ]
            sourceCG = CGImageSourceCreateImageAtIndex(source, 0, fallbackOptions as CFDictionary)
        }
        guard let cg = sourceCG else { return nil }
        return buildCachedDisplayP3SamplingBitmap(fromCGImage: cg)
    }

    private static func buildCachedDisplayP3SamplingBitmap(
        from image: NSImage
    ) -> (bitmap: ReferenceSamplingBitmap, cgImage: CGImage)? {
        guard let sourceCG = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return buildCachedDisplayP3SamplingBitmap(fromCGImage: sourceCG)
    }

    private nonisolated static func buildCachedDisplayP3SamplingBitmap(
        fromCGImage sourceCG: CGImage
    ) -> (bitmap: ReferenceSamplingBitmap, cgImage: CGImage)? {
        let srcW = sourceCG.width
        let srcH = sourceCG.height
        guard srcW > 0, srcH > 0 else { return nil }

        let maxDim = max(srcW, srcH)
        let scale = maxDim > ReferenceSamplingBitmap.maxEdge
            ? Double(ReferenceSamplingBitmap.maxEdge) / Double(maxDim)
            : 1.0
        let dstW = max(Int((Double(srcW) * scale).rounded()), 1)
        let dstH = max(Int((Double(srcH) * scale).rounded()), 1)

        let bytesPerRow = dstW * 4
        var rgba = [UInt8](repeating: 255, count: bytesPerRow * dstH)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        let renderedCG: CGImage? = rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: dstW,
                    height: dstH,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: p3,
                    bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return nil
            }
            ctx.interpolationQuality = .high
            if let whiteP3 = CGColor(colorSpace: p3, components: [1.0, 1.0, 1.0, 1.0]) {
                ctx.setFillColor(whiteP3)
            } else {
                ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            }
            ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
            ctx.draw(sourceCG, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            return ctx.makeImage()
        }

        guard let cgImage = renderedCG,
              let bitmap = ReferenceSamplingBitmap(width: dstW, height: dstH, rgba8: rgba) else {
            return nil
        }
        return (bitmap, cgImage)
    }

    /// Pure non-blocking cache lookup for SwiftUI view bodies (falls back to `.original` while an
    /// asynchronous CoreImage tone render is in flight so `@MainActor` never stalls on CoreImage).
    public func cachedDisplayReferenceCGImage(for mode: ReferenceToneMode) -> CGImage? {
        if let cached = referenceToneCache[mode] {
            return cached
        }
        return referenceDisplayCGImage
    }

    /// Renders a value-study tone image (`Grises`, `3 tonos`, `5 tonos`) off `@MainActor` and
    /// caches it in `referenceToneCache`, bumping `toneCacheRevision` when ready.
    public func prepareDisplayReferenceCGImageAsync(for mode: ReferenceToneMode) {
        if referenceToneCache[mode] != nil {
            return
        }
        guard let baseCG = referenceDisplayCGImage else { return }
        if mode == .original {
            referenceToneCache[.original] = baseCG
            toneCacheRevision &+= 1
            return
        }
        let generation = activeLoadGeneration
        toneRenderTask?.cancel()
        toneRenderTask = Task { @MainActor [weak self] in
            let rendered = await Self.renderToneImageOffMain(baseCG: baseCG, mode: mode)
            guard !Task.isCancelled, let self, self.activeLoadGeneration == generation else { return }
            if let rendered {
                self.referenceToneCache[mode] = rendered
                self.toneCacheRevision &+= 1
            }
        }
    }

    /// Returns a cached Display P3 `CGImage` for the requested value-study mode
    /// (`Color`, `Grises`, `3 tonos`, `5 tonos`), rendering synchronously if not yet cached.
    public func displayReferenceCGImage(for mode: ReferenceToneMode) -> CGImage? {
        if let cached = referenceToneCache[mode] {
            return cached
        }
        guard let baseCG = referenceDisplayCGImage else {
            return nil
        }
        if mode == .original {
            referenceToneCache[.original] = baseCG
            return baseCG
        }
        let rendered = Self.renderToneImage(baseCG: baseCG, mode: mode) ?? baseCG
        referenceToneCache[mode] = rendered
        return rendered
    }

    private nonisolated static func renderToneImageOffMain(
        baseCG: CGImage,
        mode: ReferenceToneMode
    ) async -> CGImage? {
        renderToneImage(baseCG: baseCG, mode: mode)
    }

    private nonisolated static func renderToneImage(
        baseCG: CGImage,
        mode: ReferenceToneMode
    ) -> CGImage? {
        let inputCI = CIImage(cgImage: baseCG)
        guard let desatFilter = CIFilter(name: "CIColorControls") else {
            return baseCG
        }
        desatFilter.setValue(inputCI, forKey: kCIInputImageKey)
        desatFilter.setValue(0.0, forKey: kCIInputSaturationKey)
        guard var outputCI = desatFilter.outputImage else {
            return baseCG
        }

        if mode == .posterize3 || mode == .posterize5 {
            let levels: Double = mode == .posterize3 ? 3.0 : 5.0
            if let posterize = CIFilter(name: "CIColorPosterize") {
                posterize.setValue(outputCI, forKey: kCIInputImageKey)
                posterize.setValue(levels, forKey: "inputLevels")
                if let posterized = posterize.outputImage {
                    outputCI = posterized
                }
            }
        }

        let extent = inputCI.extent
        return ThreadSafeCIContext.shared.context.createCGImage(outputCI, from: extent)
    }

    /// Exact Display P3 / sRGB electro-optical transfer function (gamma-encoded -> linear light).
    public nonisolated static func displayP3ToLinear(_ c: Double) -> Double {
        let x = min(max(c.isFinite ? c : 0.0, 0.0), 1.0)
        if x <= 0.04045 {
            return x / 12.92
        }
        return pow((x + 0.055) / 1.055, 2.4)
    }

    /// Exact Display P3 / sRGB opto-electronic transfer function (linear light -> gamma-encoded).
    public nonisolated static func linearToDisplayP3(_ c: Double) -> Double {
        let x = min(max(c.isFinite ? c : 0.0, 0.0), 1.0)
        if x <= 0.0031308 {
            return x * 12.92
        }
        return 1.055 * pow(x, 1.0 / 2.4) - 0.055
    }

    /// CIE76 perceptual `ΔE` computed between two Display P3 colors via D65 CIE XYZ -> CIE L*a*b*.
    public nonisolated static func deltaECIE76DisplayP3(
        r1: Float,
        g1: Float,
        b1: Float,
        r2: Float,
        g2: Float,
        b2: Float
    ) -> Double {
        func p3ToLab(_ r: Float, _ g: Float, _ b: Float) -> (Double, Double, Double) {
            let lr = displayP3ToLinear(Double(r))
            let lg = displayP3ToLinear(Double(g))
            let lb = displayP3ToLinear(Double(b))

            let x = 0.4865709486482162 * lr + 0.26566769316909306 * lg + 0.1982172852343625 * lb
            let y = 0.2289745640697488 * lr + 0.6917385218365064 * lg + 0.079286914093745 * lb
            let z = 0.04511338185890264 * lg + 1.043944368900976 * lb

            func f(_ t: Double) -> Double {
                t > 0.008856 ? cbrt(t) : (7.787 * t + 16.0 / 116.0)
            }
            let fx = f(x / 0.95047)
            let fy = f(y / 1.00000)
            let fz = f(z / 1.08883)
            return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
        }

        let lab1 = p3ToLab(r1, g1, b1)
        let lab2 = p3ToLab(r2, g2, b2)
        let dL = lab1.0 - lab2.0
        let da = lab1.1 - lab2.1
        let db = lab1.2 - lab2.2
        return sqrt(dL * dL + da * da + db * db)
    }

    /// Computes a physically grounded 1- or 2-pigment recipe plus achieved Display P3 color and ΔE
    /// using linearized Beer-Lambert optical absorbance over the provided cotton paper reflectance.
    public nonisolated static func matchPhysicalRecipeDetailed(
        displayP3Red r: Float,
        green g: Float,
        blue b: Float,
        paperP3: (r: Double, g: Double, b: Double),
        factoryPigments: [PigmentMetadata],
        allowOpaqueWhite: Bool
    ) -> (recipe: PigmentRecipeModel, achievedP3: (Float, Float, Float), deltaE: Double) {
        let cr = Double(min(max(r.isFinite ? r : 0.5, 0.0), 1.0))
        let cg = Double(min(max(g.isFinite ? g : 0.5, 0.0), 1.0))
        let cb = Double(min(max(b.isFinite ? b : 0.5, 0.0), 1.0))

        let paperLin = (
            max(displayP3ToLinear(paperP3.r), 1e-4),
            max(displayP3ToLinear(paperP3.g), 1e-4),
            max(displayP3ToLinear(paperP3.b), 1e-4)
        )
        let targetLin = (
            max(displayP3ToLinear(cr), 1e-4),
            max(displayP3ToLinear(cg), 1e-4),
            max(displayP3ToLinear(cb), 1e-4)
        )
        let targetD = (
            max(-log(targetLin.0 / paperLin.0), 0.0),
            max(-log(targetLin.1 / paperLin.1), 0.0),
            max(-log(targetLin.2 / paperLin.2), 0.0)
        )
        let targetNormSq = targetD.0 * targetD.0 + targetD.1 * targetD.1 + targetD.2 * targetD.2

        if targetNormSq < 0.0015 {
            if allowOpaqueWhite, let pw6 = factoryPigments.first(where: { $0.id == 13 }) {
                let recipe = PigmentRecipeModel.single(slot: 13, water: 0.32, load: 0.90)
                let ach = (pw6.previewR, pw6.previewG, pw6.previewB)
                let dE = deltaECIE76DisplayP3(
                    r1: Float(cr), g1: Float(cg), b1: Float(cb),
                    r2: ach.0, g2: ach.1, b2: ach.2
                )
                return (recipe, ach, dE)
            }
            let clean = PigmentRecipeModel.cleanWater(water: 0.85)
            let ach = (Float(paperP3.r), Float(paperP3.g), Float(paperP3.b))
            let dE = deltaECIE76DisplayP3(
                r1: Float(cr), g1: Float(cg), b1: Float(cb),
                r2: ach.0, g2: ach.1, b2: ach.2
            )
            return (clean, ach, dE)
        }

        let candidates = factoryPigments.filter { allowOpaqueWhite || $0.id != 13 }
        guard !candidates.isEmpty else {
            let fallback = PigmentRecipeModel.single(slot: 0, water: 0.65, load: 0.72)
            return (fallback, (Float(cr), Float(cg), Float(cb)), 0.0)
        }

        let densities: [(Double, Double, Double)] = candidates.map { p in
            let pr = max(displayP3ToLinear(Double(p.previewR)), 1e-4)
            let pg = max(displayP3ToLinear(Double(p.previewG)), 1e-4)
            let pb = max(displayP3ToLinear(Double(p.previewB)), 1e-4)
            return (
                max(-log(pr / paperLin.0), 0.0),
                max(-log(pg / paperLin.1), 0.0),
                max(-log(pb / paperLin.2), 0.0)
            )
        }

        func dot3(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
            a.0 * b.0 + a.1 * b.1 + a.2 * b.2
        }

        func forwardP3(absorbance d: (Double, Double, Double)) -> (Float, Float, Float) {
            let rLin = paperLin.0 * exp(-max(d.0, 0.0))
            let gLin = paperLin.1 * exp(-max(d.1, 0.0))
            let bLin = paperLin.2 * exp(-max(d.2, 0.0))
            return (
                Float(linearToDisplayP3(rLin)),
                Float(linearToDisplayP3(gLin)),
                Float(linearToDisplayP3(bLin))
            )
        }

        var bestScore = Double.greatestFiniteMagnitude
        var bestSlotA = candidates[0].id
        var bestSlotB: Int? = nil
        var bestCoeffA = 1.0
        var bestCoeffB = 0.0
        var bestAchieved: (Float, Float, Float) = (
            candidates[0].previewR,
            candidates[0].previewG,
            candidates[0].previewB
        )
        var bestDeltaE = Double.greatestFiniteMagnitude

        for i in 0..<candidates.count {
            let di = densities[i]
            let aii = dot3(di, di)
            guard aii > 1e-6 else { continue }
            let ci = min(max(dot3(di, targetD) / aii, 0.02), 2.5)
            let ach = forwardP3(absorbance: (ci * di.0, ci * di.1, ci * di.2))
            let dE = deltaECIE76DisplayP3(
                r1: Float(cr), g1: Float(cg), b1: Float(cb),
                r2: ach.0, g2: ach.1, b2: ach.2
            )
            if dE < bestScore {
                bestScore = dE
                bestDeltaE = dE
                bestSlotA = candidates[i].id
                bestSlotB = nil
                bestCoeffA = ci
                bestCoeffB = 0.0
                bestAchieved = ach
            }
        }

        for i in 0..<candidates.count {
            let di = densities[i]
            let a11 = dot3(di, di)
            guard a11 > 1e-6 else { continue }
            let b1 = dot3(di, targetD)
            for j in (i + 1)..<candidates.count {
                let dj = densities[j]
                let a22 = dot3(dj, dj)
                guard a22 > 1e-6 else { continue }
                let a12 = dot3(di, dj)
                let b2 = dot3(dj, targetD)
                let det = a11 * a22 - a12 * a12
                guard det > 1e-6 else { continue }
                let ci = (b1 * a22 - b2 * a12) / det
                let cj = (a11 * b2 - a12 * b1) / det
                guard ci > 0.03 && cj > 0.03 && (ci + cj) <= 3.0 else { continue }

                let ach = forwardP3(
                    absorbance: (
                        ci * di.0 + cj * dj.0,
                        ci * di.1 + cj * dj.1,
                        ci * di.2 + cj * dj.2
                    )
                )
                let dE = deltaECIE76DisplayP3(
                    r1: Float(cr), g1: Float(cg), b1: Float(cb),
                    r2: ach.0, g2: ach.1, b2: ach.2
                )
                let score = dE + 0.45
                if score < bestScore {
                    bestScore = score
                    bestDeltaE = dE
                    bestSlotA = candidates[i].id
                    bestSlotB = candidates[j].id
                    bestCoeffA = ci
                    bestCoeffB = cj
                    bestAchieved = ach
                }
            }
        }

        let rawConcSum = max(bestCoeffA + bestCoeffB, 1e-6)
        let totalConc = max(rawConcSum, 0.05)
        var slots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        if bestSlotA >= 0 && bestSlotA < PigmentRecipeModel.slotCount {
            slots[bestSlotA] = Float(bestCoeffA / rawConcSum)
        }
        if let slotB = bestSlotB, slotB >= 0 && slotB < PigmentRecipeModel.slotCount {
            slots[slotB] = Float(bestCoeffB / rawConcSum)
        }

        let resolvedWater = Float(min(max(0.88 - totalConc * 0.28, 0.22), 0.92))
        let resolvedLoad = Float(min(max(0.28 + totalConc * 0.48, 0.20), 0.96))
        let recipe = PigmentRecipeModel(slots: slots, water: resolvedWater, load: resolvedLoad)
        return (recipe, bestAchieved, bestDeltaE)
    }

    public func sampleAverage5x5(atNormalized point: CGPoint) -> (r: Float, g: Float, b: Float)? {
        referenceSamplingBitmap?.sampleAverage5x5DisplayP3(
            normalizedX: Double(point.x),
            normalizedY: Double(point.y)
        )
    }
}
