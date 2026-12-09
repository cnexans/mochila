import ImageIO
import LienzoCore
import SwiftUI

/// Loads images for cards (asset files, link previews, YouTube thumbnails) off the main thread,
/// downsampled to the size they are drawn at, with an in-memory cache and request coalescing.
///
/// Remote images (a card's `imageURL` when no stored copy exists: legacy cards, cards written by agents with
/// `--no-fetch`, imports; the standard YouTube thumbnail) go through LienzoCore's `HTTPTransport` with the link
/// previewer's rules (docs/SPEC.md "Link previews"): an ephemeral session without cookies or cache, redirects
/// followed by hand (at most `LinkPreviewer.maxRedirects`), `LinkPreviewer.timeout` per request and
/// `LinkPreviewer.totalTimeout` per image, at most `LinkPreviewer.maxImageBytes` (a larger body is dropped, never
/// read into memory whole), and NEVER a private network address (loopback, LAN, link-local, also behind a public
/// name or a redirect). A card's `imageURL` comes from whoever wrote the card (an imported `.lienzo`, an agent's
/// plan), so drawing a board must not send requests to the user's router or NAS: a preview the user fetched from
/// an intranet page has its image in the asset store, which is drawn instead.
final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline()

    /// Pixel sizes images are downsampled to (the smallest bucket ≥ the requested size is used, so
    /// zooming does not re-decode on every step).
    static let buckets = [256, 512, 1024, 2048]

    private let cache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()
    private let lock = NSLock()
    private var inFlight: [String: Task<PlatformImage?, Never>] = [:]
    private var failed: Set<String> = []
    /// Transport of remote images (`URLSessionTransport` outside tests).
    private let transport: HTTPTransport
    /// Remote images may be loaded (nil = `NetworkPolicy.isEnabled`, read at each load).
    private let networkEnabled: Bool?

    /// - `transport`: how remote images are fetched (tests pass a fixture transport).
    /// - `networkEnabled`: nil = `NetworkPolicy.isEnabled` (`LIENZO_NO_NETWORK=1` turns remote images off).
    init(transport: HTTPTransport = URLSessionTransport(), networkEnabled: Bool? = nil) {
        self.transport = transport
        self.networkEnabled = networkEnabled
    }

    /// The link previewer's default timeouts (an explicit transport: nothing is read from the environment).
    static let previewerDefaults = LinkPreviewer(isEnabled: false, transport: URLSessionTransport())

    /// Smallest bucket that covers `points` on screen at `scale` (Retina = 2 pixels per point).
    static func pixelSize(forPoints points: CGFloat, displayScale: CGFloat = 2) -> Int {
        let wanted = Int((points * displayScale).rounded(.up))
        return buckets.first { $0 >= wanted } ?? buckets[buckets.count - 1]
    }

    private static func key(_ url: URL, _ maxPixel: Int) -> String { "\(maxPixel)|\(url.absoluteString)" }

    /// Image already decoded at `maxPixel` (or larger), if any. Never blocks.
    func cachedImage(_ url: URL, maxPixel: Int) -> PlatformImage? {
        for bucket in Self.buckets where bucket >= maxPixel {
            if let image = cache.object(forKey: Self.key(url, bucket) as NSString) { return image }
        }
        return cache.object(forKey: Self.key(url, maxPixel) as NSString)
    }

    /// True when loading `url` failed earlier (broken og:image, missing asset).
    func hasFailed(_ url: URL) -> Bool {
        lock.withLock { failed.contains(url.absoluteString) }
    }

    /// Loads, downsamples and caches the image at `url` (file or http/https). Concurrent requests for
    /// the same image share one load. Returns nil on failure.
    func image(for url: URL, maxPixel: Int) async -> PlatformImage? {
        if let cached = cachedImage(url, maxPixel: maxPixel) { return cached }
        let key = Self.key(url, maxPixel)
        let task: Task<PlatformImage?, Never> = lock.withLock {
            if let existing = inFlight[key] { return existing }
            let enabled = networkEnabled ?? NetworkPolicy.isEnabled
            let task = Task.detached(priority: .userInitiated) { [transport] () -> PlatformImage? in
                guard let data = await Self.data(for: url, transport: transport, networkEnabled: enabled) else { return nil }
                return Self.downsample(data, maxPixel: maxPixel)
            }
            inFlight[key] = task
            return task
        }
        let image = await task.value
        lock.withLock {
            inFlight[key] = nil
            if image == nil { failed.insert(url.absoluteString) } else { failed.remove(url.absoluteString) }
        }
        if let image {
            let cost = Int(image.size.width * image.size.height * 4)
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    private static func data(for url: URL, transport: HTTPTransport, networkEnabled: Bool) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url, options: .mappedIfSafe) }
        // `LIENZO_NO_NETWORK=1` (tests): remote images fail at once instead of reaching the network, so
        // no card sits on a loading spinner (which redraws every frame and keeps the app from idling).
        guard networkEnabled else { return nil }
        return await remoteData(url.absoluteString, transport: transport)
    }

    /// Bytes of the remote image at `url` under the link previewer's transport rules (`RemoteFetch`), never from a
    /// private network address (the transport also refuses a public name that resolves to one); nil for a body over
    /// `LinkPreviewer.maxImageBytes`, a status outside 2xx, too many redirects or the budget spent.
    static func remoteData(_ url: String, transport: HTTPTransport, timeout: TimeInterval = previewerDefaults.timeout,
                           totalTimeout: TimeInterval = previewerDefaults.totalTimeout) async -> Data? {
        let result = await RemoteFetch.get(url, transport: transport, accept: LinkPreviewer.acceptImage,
                                           maxBytes: LinkPreviewer.maxImageBytes, allowPrivateNetwork: false,
                                           timeout: timeout, totalTimeout: totalTimeout)
        guard case .success(let fetched) = result else { return nil }
        return fetched.response.body
    }

    /// Decodes `data` into an image whose longest side is at most `maxPixel` pixels (EXIF
    /// orientation applied). Falls back to `NSImage(data:)` / `UIImage(data:)` for formats ImageIO cannot thumbnail (SVG).
    static func downsample(_ data: Data, maxPixel: Int) -> PlatformImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions), CGImageSourceGetCount(source) > 0 {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) {
                #if os(macOS)
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                #else
                return UIImage(cgImage: cgImage)
                #endif
            }
        }
        return PlatformImage(data: data)
    }
}

/// Image loaded through `ImagePipeline`. Shows `placeholder` while loading and `failure` when the
/// image cannot be loaded. Cached images are drawn synchronously (no flicker while panning).
struct PipelineImage<Placeholder: View, Failure: View>: View {
    let url: URL?
    let maxPixel: Int
    var contentMode: ContentMode = .fill
    /// Accessibility identifier of the image once it is drawn (UI tests check that a preview really shows;
    /// nil = the image is decorative and hidden from accessibility).
    var loadedAccessibilityID: String? = nil
    var loadedAccessibilityLabel = "Vista previa"
    @ViewBuilder var placeholder: () -> Placeholder
    @ViewBuilder var failure: () -> Failure

    @State private var loaded: PlatformImage?
    @State private var loadedKey: String?
    @State private var didFail = false

    private var key: String { "\(maxPixel)|\(url?.absoluteString ?? "")" }

    var body: some View {
        let image = (loadedKey == key ? loaded : nil) ?? url.flatMap { ImagePipeline.shared.cachedImage($0, maxPixel: maxPixel) }
        Group {
            if let image {
                if let loadedAccessibilityID {
                    Image(platformImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: contentMode)
                        .accessibilityElement()
                        .accessibilityLabel(loadedAccessibilityLabel)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityIdentifier(loadedAccessibilityID)
                } else {
                    Image(platformImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: contentMode)
                }
            } else if url == nil || didFail {
                failure()
            } else {
                placeholder()
            }
        }
        .task(id: key) {
            guard let url else { return }
            if ImagePipeline.shared.cachedImage(url, maxPixel: maxPixel) != nil { return }
            let result = await ImagePipeline.shared.image(for: url, maxPixel: maxPixel)
            guard !Task.isCancelled else { return }
            loaded = result
            loadedKey = key
            didFail = result == nil
        }
    }
}

/// Small pure-SwiftUI activity indicator. Used inside cards and canvas overlays, where AppKit-backed
/// controls (`ProgressView` = NSProgressIndicator) do not belong: cards are scaled with
/// `scaleEffect`, and offscreen renders cannot draw AppKit views.
struct Spinner: View {
    var size: CGFloat = 14
    var lineWidth: CGFloat = 2
    var color: Color = Theme.secondaryText

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0.12, to: 0.82)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(angle))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Cargando")
    }
}
