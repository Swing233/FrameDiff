import Foundation
import FrameDiffCore

guard CommandLine.arguments.count >= 3 else {
    print("FrameDiffCheck A.mov B.mov [cache-directory] [--cancel] [--ignore-bottom=15] [--ignore-black-tail] [--track=picture|subtitles|audio] [--subtitle-bottom=13] [--ignore-rect=x,y,w,h] [--profile]")
    print("FrameDiffCheck --detect-flashes SOURCE.mov [--preview]")
    exit(2)
}
let args = CommandLine.arguments
if args[1] == "--detect-flashes" {
    do {
        let source = URL(fileURLWithPath: args[2])
        let result = try await FlashDetector.scanVideo(source)
        if args.contains("--preview") {
            for candidate in result.candidates {
                let first = max(0, candidate.frames[0].number - 2)
                let last = min(result.frames.count - 1, candidate.frames[candidate.frames.count - 1].number)
                for frame in result.frames[first...last] { _ = try await FlashDetector.preview(frame, in: source) }
            }
        }
        print(String(decoding: try JSONEncoder().encode(result.candidates), as: UTF8.self))
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}
let a = URL(fileURLWithPath: args[1])
let b = URL(fileURLWithPath: args[2])
let cache = args.dropFirst(3).first { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
let cancel = args.contains("--cancel")
let cropSetting = args.first { $0.hasPrefix("--ignore-bottom=") }
let crop = cropSetting.flatMap { Int($0.split(separator: "=").last ?? "") }.flatMap(BottomCrop.init) ?? .none
let ignoreBlackTail = args.contains("--ignore-black-tail")
let trackNames: [String: DifferenceTrack] = [
    "picture": .picture, "subtitles": .subtitles, "audio": .audio
]
let track = args.first { $0.hasPrefix("--track=") }.flatMap { trackNames[String($0.dropFirst("--track=".count))] }
let ignored = args.filter { $0.hasPrefix("--ignore-rect=") }.compactMap { argument -> IgnoreRegion? in
    let rect = argument.dropFirst("--ignore-rect=".count).split(separator: ",").compactMap { Double($0) }
    guard rect.count == 4, rect.allSatisfy(\.isFinite) else { return nil }
    return IgnoreRegion(normalized: CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]))
}
let zone = args.first { $0.hasPrefix("--subtitle-bottom=") }
    .flatMap { Int($0.split(separator: "=").last ?? "") }.flatMap(SubtitleZone.init) ?? .standard
let mask = track.map { DifferenceMask(track: $0, subtitleZone: zone, ignoring: ignored) } ??
    DifferenceMask(bottomCrop: crop, ignoring: ignored)
private let profile = args.contains("--profile") ? Profile() : nil

do {
    let outcome: AnalysisOutcome
    if cancel {
        let (stream, continuation) = AsyncStream<AnalysisProgress>.makeStream()
        let worker = Task.detached {
            defer { continuation.finish() }
            return try await Analyzer.compare(a, b, cacheDirectory: cache) { continuation.yield($0) }
        }
        for await progress in stream where progress.fraction >= 0.58 {
            worker.cancel()
            break
        }
        outcome = try await worker.value
        throw CheckError.expectedCancellation
    } else {
        outcome = try await Analyzer.compare(a, b, cacheDirectory: cache) { profile?.record($0.title) }
    }
    let result = outcome.result
    let threshold = Sensitivity.standard.threshold
    let spans = result.changes(threshold: threshold, mask: mask, track: track ?? .picture, ignoreBlackTail: ignoreBlackTail)
    let segments: [[String: Any]] = spans.map { span in
        let first = result.frames[span.first]
        let cells = first.heat.map { mask.visibleHeat($0).enumerated().filter { $0.element >= threshold }.map { $0.offset } }
        return ["kind": span.kind.rawValue, "first": span.first, "end": span.end, "time": first.start,
                "a": first.a as Any? ?? NSNull(), "b": first.b as Any? ?? NSNull(),
                "peak": first.peak, "cells": cells ?? []]
    }
    let summary: [String: Any] = ["a": result.a.frames.count, "b": result.b.frames.count,
        "count": result.frames.count, "cached": outcome.cached,
        "blackTailFrames": result.unmatchedBlackTailCount, "audioStatus": result.audioStatus.rawValue, "changes": segments]
    print(String(decoding: try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]), as: UTF8.self))
} catch is CancellationError where cancel {
    print("cancelled")
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}

enum CheckError: LocalizedError {
    case expectedCancellation
    var errorDescription: String? { "预期取消分析，分析却已完成。" }
}


private final class Profile: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ProcessInfo.processInfo.systemUptime
    private var stage: String?

    func record(_ title: String) {
        lock.lock()
        defer { lock.unlock() }
        guard stage != title else { return }
        stage = title
        let duration = ProcessInfo.processInfo.systemUptime - start
        FileHandle.standardError.write(Data(String(format: "%6.2fs %@\n", duration, title).utf8))
    }
}
