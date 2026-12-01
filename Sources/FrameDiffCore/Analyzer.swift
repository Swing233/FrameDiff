import CoreImage
import CryptoKit
import Foundation

public enum Analyzer {
    public static func compare(
        _ a: URL, _ b: URL, cacheDirectory: URL? = nil,
        progress: @escaping @Sendable (AnalysisProgress) -> Void = { _ in }
    ) async throws -> AnalysisOutcome {
        func report(_ title: String, _ fraction: Double) {
            progress(AnalysisProgress(title: title, fraction: fraction))
        }
        try Task.checkCancellation()
        report("检查本地缓存", 0)
        let cache = try cacheDirectory.map { directory in
            let first = try identity(a)
            let second = try identity(b)
            let key = SHA256.hash(data: Data("framediff-9\n\(first)\n\(second)".utf8))
                .map { String(format: "%02x", $0) }.joined()
            return (directory.appendingPathComponent(key).appendingPathExtension("plist"), first, second)
        }
        if let (url, _, _) = cache,
           let data = try? Data(contentsOf: url),
           let result = try? PropertyListDecoder().decode(DiffResult.self, from: data) {
            try Task.checkCancellation()
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return AnalysisOutcome(result: result, cached: true)
        }

        let context = CIContext(options: [.cacheIntermediates: false])
        async let audioReadA = AudioAnalysis.read(a)
        async let audioReadB = AudioAnalysis.read(b)
        report("读取并逐帧比较", 0.02)
        async let firstReader = VideoScan(url: a, context: context)
        async let secondReader = VideoScan(url: b, context: context)
        let (first, second) = try await (firstReader, secondReader)
        let provisional = try compareWhileReading(first, second) {
            report("读取并逐帧比较", 0.02 + $0 * 0.81)
        }
        let infoA = try first.videoInfo()
        let infoB = try second.videoInfo()
        report("按画面内容核对对齐", 0.84)
        let pairs = try Alignment.align(first.signatures, second.signatures) {
            report("按画面内容核对对齐", 0.84 + $0 * 0.06)
        }

        var details = [VisualDiff?](repeating: nil, count: pairs.count)
        var missing: [Int] = []
        for (index, pair) in pairs.enumerated() {
            guard let x = pair.a, let y = pair.b, !(first.black[x] && second.black[y]) else { continue }
            if let detail = provisional.detail(a: x, b: y) {
                details[index] = detail
            } else {
                missing.append(index)
            }
        }
        if !missing.isEmpty {
            report("复核剪辑变动处", 0.90)
            try await fillMissing(a, b, infoA, infoB, pairs, missing: missing, details: &details, context: context) {
                report("复核剪辑变动处", 0.90 + $0 * 0.08)
            }
        }
        report("检测短暂夹帧", 0.99)
        var flashA = FlashDetector.detect(first.signatures, infoA.frames)
        var flashB = FlashDetector.detect(second.signatures, infoB.frames)
        if let firstMatch = pairs.firstIndex(where: { $0.a != nil && $0.b != nil }),
           let lastMatch = pairs.lastIndex(where: { $0.a != nil && $0.b != nil }) {
            let edges = [(pairs[..<firstMatch], pairs[firstMatch]), (pairs[(lastMatch + 1)...], pairs[lastMatch])]
            for (edge, neighbor) in edges {
                FlashDetector.markBoundary(edge.prefix(4).compactMap(\.a), beside: neighbor.a,
                                           signatures: first.signatures, frames: infoA.frames, black: first.black, into: &flashA)
                FlashDetector.markBoundary(edge.prefix(4).compactMap(\.b), beside: neighbor.b,
                                           signatures: second.signatures, frames: infoB.frames, black: second.black, into: &flashB)
            }
        }
        report("检测音频差异", 0.99)
        let (audioA, audioB) = try await (audioReadA, audioReadB)
        let (audioStatus, audioFlags) = try AudioAnalysis.compare(audioA, audioB, infoA: infoA, infoB: infoB, pairs: pairs)
        var seconds = 0.0
        let frames = pairs.enumerated().map { index, pair in
            let duration = pair.b.map { infoB.frames[$0].duration } ?? infoA.frames[pair.a!].duration
            let black = (pair.a.map { first.black[$0] } ?? true) && (pair.b.map { second.black[$0] } ?? true)
            let frame = DiffFrame(a: pair.a, b: pair.b, start: seconds, duration: duration,
                                  heat: details[index]?.heat, peak: details[index]?.peak ?? 0, isBlack: black,
                                  flashA: pair.a.map { flashA[$0] } ?? false,
                                  flashB: pair.b.map { flashB[$0] } ?? false,
                                  audioChanged: audioFlags[index])
            seconds += duration
            return frame
        }
        let result = DiffResult(a: infoA, b: infoB, frames: frames, audioStatus: audioStatus)
        try Task.checkCancellation()
        if let (url, first, second) = cache {
            guard try identity(a) == first, try identity(b) == second else { throw AnalysisError.sourceChanged }
            report("保存分析缓存", 0.99)
            writeCache(result, to: url)
        }
        try Task.checkCancellation()
        return AnalysisOutcome(result: result, cached: false)
    }

    private struct VisualDiff {
        let heat: Data?
        let peak: UInt8
    }

    private struct ProvisionalComparison {
        let offset: Int
        let details: [VisualDiff]

        func detail(a: Int, b: Int) -> VisualDiff? {
            let index = a - max(0, -offset)
            return a + offset == b && details.indices.contains(index) ? details[index] : nil
        }
    }

    private static func compareWhileReading(
        _ first: VideoScan, _ second: VideoScan, progress: (Double) -> Void
    ) throws -> ProvisionalComparison {
        try first.prefetch()
        try second.prefetch()
        let pilot = try Alignment.align(first.signatures, second.signatures) { _ in }
        var counts: [Int: Int] = [:]
        for pair in pilot {
            if let x = pair.a, let y = pair.b { counts[y - x, default: 0] += 1 }
        }
        // This estimate only saves comparisons. The full alignment must confirm each reused pair.
        let offset = counts.keys.sorted {
            let countA = counts[$0, default: 0], countB = counts[$1, default: 0]
            if countA != countB { return countA > countB }
            if abs($0) != abs($1) { return abs($0) < abs($1) }
            return $0 < $1
        }.first ?? 0

        var pixelsA = [UInt8](repeating: 0, count: VideoScan.byteCount)
        var pixelsB = pixelsA
        for _ in 0..<max(0, -offset) { _ = try first.next(into: &pixelsA) }
        for _ in 0..<max(0, offset) { _ = try second.next(into: &pixelsB) }
        var details: [VisualDiff] = []
        while try first.next(into: &pixelsA), try second.next(into: &pixelsB) {
            details.append(difference(pixelsA, pixelsB))
            if details.count % 16 == 0 { progress((first.fraction + second.fraction) * 0.5) }
        }
        while try first.next(into: &pixelsA) {
            if first.frames.count % 16 == 0 { progress((first.fraction + 1) * 0.5) }
        }
        while try second.next(into: &pixelsB) {
            if second.frames.count % 16 == 0 { progress((1 + second.fraction) * 0.5) }
        }
        progress(1)
        return ProvisionalComparison(offset: offset, details: details)
    }

    private static func fillMissing(
        _ a: URL, _ b: URL, _ infoA: VideoInfo, _ infoB: VideoInfo, _ pairs: [FramePair],
        missing: [Int], details: inout [VisualDiff?], context: CIContext, progress: (Double) -> Void
    ) async throws {
        async let firstReader = VideoReader(url: a, context: context, width: VideoScan.width, height: VideoScan.height)
        async let secondReader = VideoReader(url: b, context: context, width: VideoScan.width, height: VideoScan.height)
        let (first, second) = try await (firstReader, secondReader)
        var pixelsA = [UInt8](repeating: 0, count: VideoScan.byteCount)
        var pixelsB = pixelsA
        var nextA = 0
        var nextB = 0

        func readThrough(_ target: Int, _ reader: VideoReader, _ video: VideoInfo,
                         _ next: inout Int, _ pixels: inout [UInt8]) throws {
            while next <= target {
                guard let stamp = try reader.next(into: &pixels),
                      stamp.time == video.frames[next].time else { throw AnalysisError.sourceChanged }
                next += 1
            }
        }

        for (position, index) in missing.enumerated() {
            let pair = pairs[index]
            try readThrough(pair.a!, first, infoA, &nextA, &pixelsA)
            try readThrough(pair.b!, second, infoB, &nextB, &pixelsB)
            details[index] = difference(pixelsA, pixelsB)
            if position % 8 == 0 { progress(Double(position + 1) / Double(missing.count)) }
        }
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> VisualDiff {
        let gridWidth = DiffResult.gridWidth
        let gridHeight = DiffResult.gridHeight
        let rowBytes = gridWidth * 6 * 4
        var heat = [UInt8](repeating: 0, count: gridWidth * gridHeight)
        var peak: UInt8 = 0
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for y in 0..<gridHeight {
                    for x in 0..<gridWidth {
                        var sum = 0
                        var strong = 0
                        for dy in 0..<6 {
                            let start = (y * 6 + dy) * rowBytes + x * 24
                            for dx in 0..<6 {
                                let p = start + dx * 4
                                let blue = abs(Int(a[p]) - Int(b[p]))
                                let green = abs(Int(a[p + 1]) - Int(b[p + 1]))
                                let red = abs(Int(a[p + 2]) - Int(b[p + 2]))
                                let distance = max(red, green, blue)
                                sum += max(0, distance - 8)
                                if distance >= 38 { strong += distance - 8 }
                            }
                        }
                        // Dense subtle changes and small, strong details both contribute.
                        let score = UInt8(clamping: max(sum / 36, strong / 22))
                        if score >= Sensitivity.high.threshold {
                            heat[y * gridWidth + x] = score
                            peak = max(peak, score)
                        }
                    }
                }
            }
        }
        return VisualDiff(heat: peak > 0 ? Data(heat) : nil, peak: peak)
    }

    private static func identity(_ url: URL) throws -> String {
        guard url.isFileURL else { throw AnalysisError.invalidSource }
        let resolved = url.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw AnalysisError.invalidSource }
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }
        let window = 65_536
        var hash = SHA256()
        for offset in [0, max(0, (size - window) / 2), max(0, size - window)] {
            try handle.seek(toOffset: UInt64(offset))
            hash.update(data: try handle.read(upToCount: window) ?? Data())
        }
        return "\(resolved.path)\n\(size)\n\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)\n\(hash.finalize())"
    }

    private static func writeCache(_ result: DiffResult, to url: URL) {
        let directory = url.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(result)
            try Task.checkCancellation()
            try data.write(to: url, options: .atomic)
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
                .filter { $0.pathExtension == "plist" }
                .compactMap { item -> (URL, Date, Int)? in
                    guard let values = try? item.resourceValues(forKeys: keys), let size = values.fileSize,
                          let date = values.contentModificationDate else { return nil }
                    return (item, date, size)
                }.sorted { $0.1 > $1.1 }
            var total = 0
            for (item, _, size) in entries {
                total += size
                if total > 512 * 1024 * 1024 { try? fm.removeItem(at: item) }
            }
        } catch {
            // Cache availability has no effect on the analysis result.
        }
    }
}
