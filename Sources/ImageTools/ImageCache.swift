import Cocoa

/// Thumbnails by URL and size bucket. Entries carry their pixel cost so the
/// memory limit actually bounds the cache.
public class ImageCache {
    private let cache = NSCache<NSString, NSImage>()
    typealias Completion = (NSImage?) -> Void
    private let generate: (URL, CGSize, @escaping Completion) -> Void
    private let lock = NSLock()
    private var pending: [NSString: [Completion]] = [:]

    private let sizeThresholds: [CGFloat] = [32, 64, 128, 256, 512, 1024]

    public static let shared = ImageCache()

    public convenience init() {
        self.init(generate: ThumbnailGenerator().generateThumbnail)
    }

    init(generate: @escaping (URL, CGSize, @escaping Completion) -> Void) {
        self.generate = generate
        cache.countLimit = 4000
        cache.totalCostLimit = 300 * 1024 * 1024
    }

    public func image(for url: URL, maxDimension: CGFloat) async -> NSImage? {
        await withCheckedContinuation { continuation in
            image(for: url, maxDimension: maxDimension) { image in
                continuation.resume(returning: image)
            }
        }
    }

    public func image(for url: URL, maxDimension: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let dimension = roundedThreshold(forSize: maxDimension)
        let key = Self.key(url, dimension)
        // Register atomically with the lookup. A completion may immediately request the same key.
        lock.lock()
        if let cached = cache.object(forKey: key) {
            lock.unlock()
            completion(cached)
            return
        }
        let first = pending[key] == nil
        pending[key, default: []].append(completion)
        lock.unlock()
        guard first else { return }

        generate(url, CGSize(width: dimension, height: dimension)) { [self] image in
            if let image { cache.setObject(image, forKey: key, cost: Self.cost(of: image)) }
            let callbacks = lock.withLock { pending.removeValue(forKey: key) ?? [] }
            for callback in callbacks {
                callback(image)
            }
        }
    }

    public func thumbnail(for url: URL, maxDimension: CGFloat, completion: @escaping (NSImage?) -> Void) {
        image(for: url, maxDimension: maxDimension, completion: completion)
    }

    /// Synchronous cache-only lookup. Returns nil on cache miss (no generation triggered).
    public func cachedImage(for url: URL, maxDimension: CGFloat) -> NSImage? {
        cache.object(forKey: Self.key(url, roundedThreshold(forSize: maxDimension)))
    }

    private static func key(_ url: URL, _ dimension: CGFloat) -> NSString {
        "\(url.path)|\(Int(dimension))" as NSString
    }

    /// Bytes of the largest representation; the point size would under-count Retina bitmaps.
    static func cost(of image: NSImage) -> Int {
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        return max(pixels, Int(image.size.width * image.size.height)) * 4
    }

    private func roundedThreshold(forSize size: CGFloat) -> CGFloat {
        sizeThresholds.first { $0 >= size } ?? sizeThresholds.last ?? size
    }
}

public extension ImageCache {
    func preloadThumbnails(for url: URL) {
        for dimension in sizeThresholds {
            image(for: url, maxDimension: dimension) { _ in }
        }
    }
}
