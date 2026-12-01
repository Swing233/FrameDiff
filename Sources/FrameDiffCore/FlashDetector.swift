import Foundation

enum FlashDetector {
    private static let maxFrames = 3
    private static let maxDuration = 0.14

    static func detect(_ signatures: [Signature], _ frames: [FrameStamp]) -> [Bool] {
        var found = [Bool](repeating: false, count: frames.count)
        var start = 1
        while start + 1 < frames.count {
            let before = signatures[start - 1]
            for count in 1...min(maxFrames, frames.count - start - 1) {
                let end = start + count
                let after = signatures[end]
                if frames[end].time - frames[start].time > maxDuration { break }
                guard before.cost(to: after) <= 7 else { continue }
                if (start..<end).allSatisfy({ isExcursion(signatures[$0], before: before, after: after) }) {
                    for index in start..<end { found[index] = true }
                    start = end - 1
                    break
                }
            }
            start += 1
        }
        return found
    }

    static func markBoundary(
        _ indices: [Int], beside adjacent: Int?, signatures: [Signature], frames: [FrameStamp],
        black: [Bool], into found: inout [Bool]
    ) {
        guard let adjacent, !indices.isEmpty, indices.count <= maxFrames,
              indices.reduce(0.0, { $0 + frames[$1].duration }) <= maxDuration,
              indices.allSatisfy({ !black[$0] && signatures[$0].cost(to: signatures[adjacent]) >= 16 })
        else { return }
        for index in indices { found[index] = true }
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
