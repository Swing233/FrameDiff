import AVFoundation
import CoreImage

struct Signature {
    let samples: [UInt8]

    func cost(to other: Signature) -> Int32 {
        var sum = 0
        for index in samples.indices {
            sum += abs(Int(samples[index]) - Int(other.samples[index]))
        }
        return Int32(min(37, max(0, (sum * 3) / samples.count - 1)))
    }
}

final class VideoReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let transform: CGAffineTransform
    private let context: CIContext
    private let width: Int
    private let height: Int
    private let nativeScaling: Bool
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let sourceBounds: CGRect
    let duration: Double
    let frameDuration: Double

    init(url: URL, context: CIContext, width: Int, height: Int) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw AnalysisError.noVideo
        }
        let (size, transform, rate, timeRange) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange
        )
        self.transform = transform
        self.sourceBounds = CGRect(origin: .zero, size: size).applying(transform).standardized
        self.duration = timeRange.end.seconds
        self.frameDuration = rate > 0 ? 1 / Double(rate) : 1 / 30
        self.context = context
        self.width = width
        self.height = height
        self.nativeScaling = transform.isIdentity
        guard sourceBounds.width > 0, sourceBounds.height > 0 else { throw AnalysisError.decode }

        reader = try AVAssetReader(asset: asset)
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        if nativeScaling {
            settings[kCVPixelBufferWidthKey as String] = width
            settings[kCVPixelBufferHeightKey as String] = height
        }
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AnalysisError.decode }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AnalysisError.decode }
    }

    deinit { reader.cancelReading() }

    func next(into pixels: inout [UInt8]) throws -> FrameStamp? {
        try Task.checkCancellation()
        return try autoreleasepool {
            guard let sample = output.copyNextSampleBuffer() else {
                if reader.status == .failed { throw reader.error ?? AnalysisError.decode }
                return nil
            }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw AnalysisError.decode }
            let stamp = FrameStamp(time: sample.presentationTimeStamp.seconds, duration: sample.duration.seconds)
            if nativeScaling, CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
               copyPixels(buffer, into: &pixels) {
                return stamp
            }
            let source = CIImage(cvPixelBuffer: buffer).transformed(by: transform)
            let rect = source.extent
            let normalized = source.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            let sy = Double(height) / rect.height
            let sx = Double(width) / rect.width
            let resized = normalized.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy
            ])
            pixels.withUnsafeMutableBytes { bytes in
                context.render(resized, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                               bounds: CGRect(x: 0, y: 0, width: width, height: height),
                               format: .BGRA8, colorSpace: colorSpace)
            }
            return stamp
        }
    }

    private func copyPixels(_ buffer: CVPixelBuffer, into pixels: inout [UInt8]) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let sourceStride = CVPixelBufferGetBytesPerRow(buffer)
        let destinationStride = width * 4
        pixels.withUnsafeMutableBytes { data in
            guard let destination = data.baseAddress else { return }
            if sourceStride == destinationStride {
                destination.copyMemory(from: source, byteCount: destinationStride * height)
            } else {
                for row in 0..<height {
                    destination.advanced(by: row * destinationStride)
                        .copyMemory(from: source.advanced(by: row * sourceStride), byteCount: destinationStride)
                }
            }
        }
        return true
    }

}

final class VideoScan {
    private let reader: VideoReader
    private(set) var frames: [FrameStamp] = []
    private(set) var signatures: [Signature] = []
    private(set) var black: [Bool] = []
    private var prefix: [[UInt8]] = []
    private var prefixCursor = 0
    private var ended = false

    static let width = DiffResult.gridWidth * 6
    static let height = DiffResult.gridHeight * 6
    static let byteCount = width * height * 4

    init(url: URL, context: CIContext) async throws {
        reader = try await VideoReader(url: url, context: context, width: Self.width, height: Self.height)
    }

    var fraction: Double {
        min(1, (frames.last?.time ?? 0) / max(0.01, reader.duration))
    }

    func prefetch() throws {
        var pixels = [UInt8](repeating: 0, count: Self.byteCount)
        for _ in 0..<64 {
            guard try read(into: &pixels) else { break }
            prefix.append(pixels)
        }
    }

    func next(into pixels: inout [UInt8]) throws -> Bool {
        if prefixCursor < prefix.count {
            pixels = prefix[prefixCursor]
            prefixCursor += 1
            if prefixCursor == prefix.count { prefix.removeAll() }
            return true
        }
        return try read(into: &pixels)
    }

    private func read(into pixels: inout [UInt8]) throws -> Bool {
        guard !ended else { return false }
        guard let stamp = try reader.next(into: &pixels) else {
            ended = true
            return false
        }
        guard stamp.time.isFinite, frames.last.map({ $0.time < stamp.time }) ?? true else {
            throw AnalysisError.invalidFrameTimes
        }
        frames.append(stamp)
        signatures.append(Self.signature(pixels))
        black.append(Self.isBlack(pixels))
        return true
    }

    func videoInfo() throws -> VideoInfo {
        guard !frames.isEmpty else { throw AnalysisError.noFrames }
        let stamps = frames.indices.map { index in
            let stamp = frames[index]
            let duration: Double
            if index + 1 < frames.count {
                duration = frames[index + 1].time - stamp.time
            } else if stamp.duration.isFinite, stamp.duration > 0 {
                duration = stamp.duration
            } else {
                duration = reader.frameDuration
            }
            return FrameStamp(time: stamp.time, duration: duration)
        }
        return VideoInfo(width: reader.sourceBounds.width, height: reader.sourceBounds.height, frames: stamps)
    }

    private static func signature(_ pixels: [UInt8]) -> Signature {
        Signature(samples: pixels.withUnsafeBufferPointer { buffer in
            var rgb: [UInt8] = []
            rgb.reserveCapacity(120)
            for y in 0..<5 {
                for x in 0..<8 {
                    var blue = 0
                    var green = 0
                    var red = 0
                    for dy in 0..<6 {
                        let row = ((2 * (y * 6 + dy) + 1) * height / 60) * width
                        for dx in 0..<6 {
                            let column = (2 * (x * 6 + dx) + 1) * width / 96
                            let p = (row + column) * 4
                            blue += Int(buffer[p])
                            green += Int(buffer[p + 1])
                            red += Int(buffer[p + 2])
                        }
                    }
                    rgb.append(UInt8(blue / 36))
                    rgb.append(UInt8(green / 36))
                    rgb.append(UInt8(red / 36))
                }
            }
            return rgb
        })
    }

    private static func isBlack(_ pixels: [UInt8]) -> Bool {
        pixels.withUnsafeBufferPointer { buffer in
            for index in stride(from: 0, to: buffer.count, by: 4) {
                if max(buffer[index], buffer[index + 1], buffer[index + 2]) > 12 { return false }
            }
            return true
        }
    }
}
