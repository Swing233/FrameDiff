import AVFoundation
import Foundation

public enum AudioAnalysisStatus: String, Codable, Sendable {
    case analyzed, noAudio, unavailable

    public var title: String {
        switch self {
        case .analyzed: "未发现音频差异"
        case .noAudio: "两版均无音轨"
        case .unavailable: "音轨暂无法分析"
        }
    }
}

enum AudioAnalysis {
    private static let sampleRate = 12_000
    private static let samplesPerBin = 120

    struct Reading {
        let grid: Grid?
        let failed: Bool
    }

    struct Grid {
        let firstBin: Int
        let bins: [Bin]

        func sample(at seconds: Double) -> Bin {
            let middle = Int(floor(seconds * 100)) - firstBin
            var average = Bin()
            for index in (middle - 1)...(middle + 1) where bins.indices.contains(index) {
                average.left += bins[index].left
                average.right += bins[index].right
                average.low += bins[index].low
                average.high += bins[index].high
                average.count += bins[index].count
            }
            return average
        }
    }

    struct Bin {
        var left: Float = 0
        var right: Float = 0
        var low: Float = 0
        var high: Float = 0
        var count = 0
    }

    static func read(_ url: URL) async throws -> Reading {
        do {
            return Reading(grid: try await decode(url), failed: false)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Reading(grid: nil, failed: true)
        }
    }

    private static func decode(_ url: URL) async throws -> Grid? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AnalysisError.decode }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AnalysisError.decode }
        defer { reader.cancelReading() }

        var firstBin: Int?
        var bins: [Bin] = []
        var buffer: [Float] = []
        var low: Float = 0
        var mid: Float = 0
        while true {
            try Task.checkCancellation()
            let more = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let block = CMSampleBufferGetDataBuffer(sample),
                      let desc = CMSampleBufferGetFormatDescription(sample),
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
                      format.mSampleRate == Double(sampleRate), format.mChannelsPerFrame == 2,
                      format.mBytesPerFrame == 8 else { throw AnalysisError.decode }
                let time = sample.presentationTimeStamp.seconds
                guard time.isFinite, abs(time) < 86400 else { throw AnalysisError.invalidFrameTimes }
                let start = Int((time * Double(sampleRate)).rounded())
                let sampleCount = CMSampleBufferGetNumSamples(sample)
                let length = sampleCount * 2
                if buffer.count != length { buffer = [Float](repeating: 0, count: length) }
                let status = buffer.withUnsafeMutableBytes { bytes in
                    guard let base = bytes.baseAddress else { return kCMBlockBufferNoErr }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: base)
                }
                guard status == kCMBlockBufferNoErr else { throw AnalysisError.decode }

                for i in 0..<sampleCount where start + i >= 0 {
                    let absoluteBin = (start + i) / samplesPerBin
                    if firstBin == nil { firstBin = absoluteBin }
                    let index = absoluteBin - firstBin!
                    guard index >= 0 else { continue }
                    if index >= bins.count {
                        bins.append(contentsOf: repeatElement(Bin(), count: index + 1 - bins.count))
                    }
                    let left = buffer[i * 2], right = buffer[i * 2 + 1]
                    guard left.isFinite, right.isFinite else { continue }
                    let middle = (left + right) * 0.5
                    low += 0.15 * (middle - low)
                    mid += 0.60 * (middle - mid)
                    let high = middle - mid
                    bins[index].left += left * left
                    bins[index].right += right * right
                    bins[index].low += low * low
                    bins[index].high += high * high
                    bins[index].count += 1
                }
                return true
            }
            if !more { break }
        }
        if reader.status == .failed { throw reader.error ?? AnalysisError.decode }
        guard let firstBin else { return nil }
        return Grid(firstBin: firstBin, bins: bins)
    }

    static func compare(
        _ first: Reading, _ second: Reading, infoA: VideoInfo, infoB: VideoInfo, pairs: [FramePair]
    ) throws -> (AudioAnalysisStatus, [Bool]) {
        var flags = [Bool](repeating: false, count: pairs.count)
        if first.failed || second.failed { return (.unavailable, flags) }
        guard first.grid != nil || second.grid != nil else { return (.noAudio, flags) }
        var start = 0
        var duration = 0.0
        for (index, pair) in pairs.enumerated() {
            if index % 512 == 0 { try Task.checkCancellation() }
            let a = pair.a.map { infoA.frames[$0] }
            let b = pair.b.map { infoB.frames[$0] }
            let frameDuration = b?.duration ?? a!.duration
            let votes = [0.2, 0.5, 0.8].filter { phase in
                let left = a.flatMap { frame in first.grid?.sample(at: frame.time + frame.duration * phase) } ?? Bin()
                let right = b.flatMap { frame in second.grid?.sample(at: frame.time + frame.duration * phase) } ?? Bin()
                return differs(left, right)
            }.count
            if votes >= 2 {
                if duration == 0 { start = index }
                duration += frameDuration
            } else if duration > 0 {
                if duration >= 0.08 {
                    for flag in start..<index { flags[flag] = true }
                }
                duration = 0
            }
        }
        if duration >= 0.08 {
            for flag in start..<pairs.count { flags[flag] = true }
        }
        return (.analyzed, flags)
    }

    private static func differs(_ a: Bin, _ b: Bin) -> Bool {
        let aCount = Float(max(1, a.count)), bCount = Float(max(1, b.count))
        let powerA = (a.left + a.right) / (2 * aCount)
        let powerB = (b.left + b.right) / (2 * bCount)
        let audible = max(powerA, powerB)
        guard audible >= 0.000063 else { return false }  // approximately -42 dBFS
        let quiet = min(powerA, powerB)
        if audible >= 3.5 * max(quiet, 0.000004) { return true }
        if quiet < 0.000025 { return false }

        let balanceA = (a.left - a.right) / max(a.left + a.right, 0.000001)
        let balanceB = (b.left - b.right) / max(b.left + b.right, 0.000001)
        if abs(balanceA - balanceB) >= 0.55 { return true }
        let lowA = a.low / (aCount * powerA), lowB = b.low / (bCount * powerB)
        let highA = a.high / (aCount * powerA), highB = b.high / (bCount * powerB)
        return abs(lowA - lowB) + abs(highA - highB) >= 0.39
    }
}
