import AVFoundation
import CoreImage
import Foundation

public struct FlashFrame: Codable, Sendable, Identifiable {
    public var id: Int { number }
    public let number: Int
    public let time: Double
}

public struct FlashCandidate: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case flash, opening, closing }

    public var id: Int { frames[0].number }
    public let kind: Kind
    public let frames: [FlashFrame]
    public let previewStart: Double
    public let previewEnd: Double
}

public struct FlashScanResult: Sendable {
    public let candidates: [FlashCandidate]
    public let frames: [FlashFrame]
}

public enum FlashDetector {
    private static let maxFrames = 3
    private static let maxDuration = 0.14
    private static let repetitionWindow = 5.0
    private static let repetitionCount = 3

    public static func scan(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [FlashCandidate] {
        try await scanVideo(url, progress: progress).candidates
    }

    public static func scanVideo(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> FlashScanResult {
        guard url.isFileURL else { throw AnalysisError.invalidSource }
        try Task.checkCancellation()
        let context = CIContext(options: [.cacheIntermediates: false])
        let scan = try await VideoScan(url: url, context: context)
        var pixels = [UInt8](repeating: 0, count: VideoScan.byteCount)
        while try scan.next(into: &pixels) {
            if scan.frames.count.isMultiple(of: 32) { progress(min(0.98, scan.fraction)) }
        }
        let frames = try scan.videoInfo().frames
        let signatures = scan.signatures
        let videoStart = max(0, frames[0].time)
        let last = frames.count - 1
        let videoEnd = frames[last].time + frames[last].duration
        var candidates: [FlashCandidate] = []

        func candidate(_ kind: FlashCandidate.Kind, _ range: Range<Int>) -> FlashCandidate {
            let firstFrame = frames[range.lowerBound]
            let lastFrame = frames[range.upperBound - 1]
            return FlashCandidate(
                kind: kind, frames: range.map { FlashFrame(number: $0 + 1, time: frames[$0].time) },
                previewStart: max(videoStart, firstFrame.time - 2),
                previewEnd: min(videoEnd, lastFrame.time + lastFrame.duration + 2)
            )
        }

        func isolatedEdge(_ index: Int, neighbor: Int, remaining: [Int]) -> Bool {
            !scan.black[index] && frames[index].duration <= maxDuration &&
                signatures[index].cost(to: signatures[neighbor]) >= 24 &&
                remaining.allSatisfy { signatures[$0].cost(to: signatures[neighbor]) <= 7 }
        }

        if frames.count >= 4, isolatedEdge(0, neighbor: 1, remaining: [2, 3]) {
            candidates.append(candidate(.opening, 0..<1))
        }
        var start = 1
        while start + 1 < frames.count {
            try Task.checkCancellation()
            let before = signatures[start - 1]
            for count in 1...min(maxFrames, frames.count - start - 1) {
                let end = start + count
                let after = signatures[end]
                if frames[end].time - frames[start].time > maxDuration { break }
                guard before.cost(to: after) <= 7 else { continue }
                if (start..<end).allSatisfy({ isExcursion(signatures[$0], before: before, after: after) }) {
                    candidates.append(candidate(.flash, start..<end))
                    start = end - 1
                    break
                }
            }
            start += 1
        }
        if frames.count >= 4, isolatedEdge(last, neighbor: last - 1, remaining: [last - 2, last - 3]) {
            candidates.append(candidate(.closing, last..<(last + 1)))
        }
        return FlashScanResult(
            candidates: removingFrequentCandidates(candidates),
            frames: frames.enumerated().map { FlashFrame(number: $0.offset + 1, time: $0.element.time) }
        )
    }

    private static func removingFrequentCandidates(_ candidates: [FlashCandidate]) -> [FlashCandidate] {
        guard candidates.count >= repetitionCount else { return candidates }
        var frequent = [Bool](repeating: false, count: candidates.count)
        // Any qualifying window contains a consecutive group of three candidates.
        for first in 0...(candidates.count - repetitionCount) {
            let last = first + repetitionCount - 1
            if candidates[last].frames[0].time - candidates[first].frames[0].time <= repetitionWindow + 1e-9 {
                for index in first...last { frequent[index] = true }
            }
        }
        return candidates.enumerated().compactMap { frequent[$0.offset] ? nil : $0.element }
    }

    public static func preview(_ frame: FlashFrame, in url: URL) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AnalysisError.noVideo }
        let timescale = try await track.load(.naturalTimeScale)
        guard timescale > 0 else { throw AnalysisError.invalidFrameTimes }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // Using the video track's time units avoids rounding across a frame boundary.
        let time = CMTime(seconds: frame.time, preferredTimescale: timescale)
        let (image, actualTime) = try await generator.image(at: time)
        guard abs(actualTime.seconds - frame.time) <= 0.000_001 else { throw AnalysisError.decode }
        return image
    }

    private static func isExcursion(_ sample: Signature, before: Signature, after: Signature) -> Bool {
        if min(sample.cost(to: before), sample.cost(to: after)) >= 14 { return true }
        // A localized graphic or flash may only affect one or two feature tiles.
        for index in stride(from: 0, to: sample.samples.count, by: 3) {
            var baseline = 0
            var deltaBefore = 0
            var deltaAfter = 0
            for channel in index..<(index + 3) {
                let left = Int(before.samples[channel])
                let right = Int(after.samples[channel])
                let current = Int(sample.samples[channel])
                baseline += abs(left - right)
                deltaBefore += abs(current - left)
                deltaAfter += abs(current - right)
            }
            if baseline <= 27 && min(deltaBefore, deltaAfter) >= 114 { return true }
        }
        return false
    }
}
