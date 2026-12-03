import AVFoundation
import CoreGraphics
import Foundation
import MaskoPlayer

/// Measures where a clip's visible body sits in its frame and caches the
/// result in memory and on disk, keyed by the clip's stable cache key.
actor MaskInsetsProvider {
    static let shared = MaskInsetsProvider()

    private struct DiskRecord: Codable {
        let top: Double
        let bottom: Double
        let left: Double
        let right: Double

        var insets: NormalizedMaskInsets {
            NormalizedMaskInsets(
                top: CGFloat(top),
                bottom: CGFloat(bottom),
                left: CGFloat(left),
                right: CGFloat(right)
            )
        }

        init(_ insets: NormalizedMaskInsets) {
            top = Double(insets.top)
            bottom = Double(insets.bottom)
            left = Double(insets.left)
            right = Double(insets.right)
        }
    }

    private var memoryCache: [String: NormalizedMaskInsets] = [:]
    private var inFlight: [String: Task<NormalizedMaskInsets, Never>] = [:]
    private let cacheDirectory: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDirectory = base.appendingPathComponent("masko-agent/mask-insets", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func cachedInsets(for url: URL) -> NormalizedMaskInsets? {
        let key = VideoCache.cacheKey(for: url)
        if let cached = memoryCache[key] {
            return cached
        }
        guard let record = readDiskRecord(for: key) else {
            return nil
        }
        memoryCache[key] = record.insets
        return record.insets
    }

    func requestInsets(for url: URL) async -> NormalizedMaskInsets {
        if let cached = cachedInsets(for: url) {
            return cached
        }
        let key = VideoCache.cacheKey(for: url)
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task.detached(priority: .utility) {
            await Self.detectInsets(url: url)
        }
        inFlight[key] = task
        let insets = await task.value
        inFlight[key] = nil
        memoryCache[key] = insets
        writeDiskRecord(DiskRecord(insets), for: key)
        return insets
    }

    private func readDiskRecord(for key: String) -> DiskRecord? {
        let url = diskURL(for: key)
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(DiskRecord.self, from: data)
    }

    private func writeDiskRecord(_ record: DiskRecord, for key: String) {
        let url = diskURL(for: key)
        guard let data = try? JSONEncoder().encode(record) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private func diskURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent(key).appendingPathExtension("json")
    }

    // MARK: - Detection

    /// Scans a few frames of a clip for the bounding box of its opaque
    /// pixels, as fractions of the frame so the result fits any panel size:
    /// a stacked AV1 clip with the player's decoder, else an HEVC+alpha clip
    /// with AVFoundation.
    private static func detectInsets(url: URL) async -> NormalizedMaskInsets {
        if url.pathExtension.lowercased() == "mp4" {
            guard let body = await MaskoClipBody.measure(url) else { return .zero }
            return NormalizedMaskInsets(
                top: body.minY,
                bottom: 1 - body.maxY,
                left: body.minX,
                right: 1 - body.maxX
            )
        }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
        } catch {
            return .zero
        }

        let durationSec = CMTimeGetSeconds(duration)
        guard durationSec > 0 else { return .zero }

        let sampleCount = 5
        let margin = durationSec * 0.05
        let start = margin
        let end = durationSec - margin
        let step = (end - start) / Double(max(sampleCount - 1, 1))

        var unionMinX = Int.max, unionMinY = Int.max
        var unionMaxX = 0, unionMaxY = 0
        var imageWidth = 0, imageHeight = 0

        for i in 0..<sampleCount {
            let timeSec = start + step * Double(i)
            let time = CMTime(seconds: timeSec, preferredTimescale: 600)

            guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else {
                continue
            }

            let w = cgImage.width
            let h = cgImage.height
            imageWidth = w
            imageHeight = h

            guard let bounds = findOpaqueBounds(image: cgImage) else { continue }

            unionMinX = min(unionMinX, bounds.minX)
            unionMinY = min(unionMinY, bounds.minY)
            unionMaxX = max(unionMaxX, bounds.maxX)
            unionMaxY = max(unionMaxY, bounds.maxY)
        }

        guard unionMaxX > unionMinX && unionMaxY > unionMinY else { return .zero }
        guard imageWidth > 0 && imageHeight > 0 else { return .zero }

        // Pixel buffer row 0 = top of image.
        let fw = CGFloat(imageWidth)
        let fh = CGFloat(imageHeight)
        return NormalizedMaskInsets(
            top: CGFloat(unionMinY) / fh,
            bottom: CGFloat(imageHeight - unionMaxY) / fh,
            left: CGFloat(unionMinX) / fw,
            right: CGFloat(imageWidth - unionMaxX) / fw
        )
    }

    // MARK: - Alpha scanning

    private struct OpaqueBounds {
        let minX: Int, minY: Int, maxX: Int, maxY: Int
    }

    private static func findOpaqueBounds(image: CGImage, threshold: UInt8 = 10) -> OpaqueBounds? {
        let w = image.width
        let h = image.height

        guard let context = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return nil }

        let pixels = data.bindMemory(to: UInt8.self, capacity: w * h * 4)

        var minX = w, minY = h, maxX = 0, maxY = 0

        // Scan from top to find first opaque row
        outerTop: for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w {
                if pixels[row + x * 4 + 3] > threshold {
                    minY = y
                    break outerTop
                }
            }
        }
        guard minY < h else { return nil }

        // Scan from bottom
        outerBottom: for y in stride(from: h - 1, through: minY, by: -1) {
            let row = y * w * 4
            for x in 0..<w {
                if pixels[row + x * 4 + 3] > threshold {
                    maxY = y
                    break outerBottom
                }
            }
        }

        // Scan left and right within active rows
        for y in minY...maxY {
            let row = y * w * 4
            for x in 0..<minX {
                if pixels[row + x * 4 + 3] > threshold {
                    minX = x
                    break
                }
            }
            for x in stride(from: w - 1, through: maxX + 1, by: -1) {
                if pixels[row + x * 4 + 3] > threshold {
                    maxX = x
                    break
                }
            }
        }

        guard maxX >= minX else { return nil }
        return OpaqueBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }
}
