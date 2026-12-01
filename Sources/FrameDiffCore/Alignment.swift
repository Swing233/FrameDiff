import Foundation

struct FramePair {
    let a: Int?
    let b: Int?
}

enum Alignment {
    private static let gapOpen: Int32 = 45
    private static let gapExtend: Int32 = 20
    private static let infinity: Int32 = .max / 2
    private static let maxCells = 90_000_000

    static func align(_ a: [Signature], _ b: [Signature], progress: (Double) -> Void) throws -> [FramePair] {
        // Find the broad alignment first, then refine around it at the original frame cadence.
        let strideSize = max(8, (max(a.count, b.count) + 1199) / 1200)
        let coarseA = stride(from: strideSize / 2, to: a.count, by: strideSize).map { a[$0] }
        let coarseB = stride(from: strideSize / 2, to: b.count, by: strideSize).map { b[$0] }
        let coarse = try solve(coarseA, coarseB,
                               ranges: Array(repeating: 0...coarseB.count, count: coarseA.count + 1)) {
            progress($0 * 0.25)
        }
        var ranges = Array(repeating: 0...0, count: a.count + 1)
        var previousX = 0
        var previousY = 0
        let margin = strideSize * 2 + 6

        func draw(to x: Int, _ y: Int) {
            for row in previousX...x {
                let horizontal = x - previousX
                let center = horizontal == 0 ? previousY : previousY + (y - previousY) * (row - previousX) / horizontal
                let lower = max(0, center - margin)
                let upper = min(b.count, (horizontal == 0 ? y : center) + margin)
                if row == previousX, row > 0 || ranges[row].upperBound > 0 {
                    ranges[row] = min(lower, ranges[row].lowerBound)...max(upper, ranges[row].upperBound)
                } else {
                    ranges[row] = lower...upper
                }
            }
            previousX = x
            previousY = y
        }

        var x = 0
        var y = 0
        for pair in coarse {
            if pair.a != nil { x += 1 }
            if pair.b != nil { y += 1 }
            draw(to: min(a.count, x * strideSize), min(b.count, y * strideSize))
        }
        draw(to: a.count, b.count)

        return try solve(a, b, ranges: ranges) { progress(0.25 + $0 * 0.75) }
    }

    private struct Scores {
        var match: Int32
        var remove: Int32
        var add: Int32

        var best: (Int32, UInt8) {
            if match <= min(remove, add) { return (match, 1) }
            return remove <= add ? (remove, 2) : (add, 3)
        }
    }

    private static func solve(
        _ a: [Signature], _ b: [Signature], ranges: [ClosedRange<Int>], progress: (Double) -> Void
    ) throws -> [FramePair] {
        var offsets = [0]
        for range in ranges {
            offsets.append(offsets.last! + range.count)
        }
        guard offsets.last! <= maxCells else { throw AnalysisError.tooComplex }

        // Each cell stores the predecessor for three states in six bits.
        var trace = [UInt8](repeating: 0, count: offsets.last!)
        let rowCapacity = ranges.lazy.map(\.count).max() ?? 1
        let unreachable = Scores(match: infinity, remove: infinity, add: infinity)
        var previous = [Scores](repeating: unreachable, count: rowCapacity)
        var current = previous
        for row in ranges.indices {
            try Task.checkCancellation()
            let columns = ranges[row]
            let prior = row > 0 ? ranges[row - 1] : 0...0
            var left = unreachable
            for column in columns {
                if column & 1023 == 0 { try Task.checkCancellation() }
                let local = column - columns.lowerBound
                if row == 0, column == 0 {
                    left = Scores(match: 0, remove: infinity, add: infinity)
                    current[local] = left
                    continue
                }
                var scores = unreachable
                var predecessors: UInt8 = 0
                if row > 0, column > 0, prior.contains(column - 1) {
                    let (score, predecessor) = previous[column - 1 - prior.lowerBound].best
                    scores.match = score + a[row - 1].cost(to: b[column - 1])
                    predecessors |= predecessor
                }
                if row > 0, prior.contains(column) {
                    let above = previous[column - prior.lowerBound]
                    let opened = min(above.match, above.add) + gapOpen
                    let extended = above.remove + gapExtend
                    scores.remove = min(opened, extended)
                    let direction: UInt8 = extended <= opened ? 2 : (above.match <= above.add ? 1 : 3)
                    predecessors |= direction << 2
                }
                let opened = min(left.match, left.remove) + gapOpen
                let extended = left.add + gapExtend
                scores.add = min(opened, extended)
                let direction: UInt8 = extended <= opened ? 3 : (left.match <= left.remove ? 1 : 2)
                predecessors |= direction << 4
                current[local] = scores
                trace[offsets[row] + local] = predecessors
                left = scores
            }
            swap(&previous, &current)
            if row % 24 == 0 { progress(Double(row) / Double(max(1, a.count))) }
        }
        progress(1)

        var x = a.count
        var y = b.count
        let (cost, lastState) = previous[y - ranges[x].lowerBound].best
        guard cost < infinity else { throw AnalysisError.tooComplex }
        var state = lastState
        var path: [FramePair] = []
        path.reserveCapacity(max(x, y))
        while x > 0 || y > 0 {
            guard ranges[x].contains(y) else { throw AnalysisError.tooComplex }
            let cell = trace[offsets[x] + y - ranges[x].lowerBound]
            let currentState = state
            guard currentState > 0 else { throw AnalysisError.tooComplex }
            state = cell >> ((currentState - 1) * 2) & 3
            switch currentState {
            case 1:
                x -= 1
                y -= 1
                path.append(FramePair(a: x, b: y))
            case 2:
                x -= 1
                path.append(FramePair(a: x, b: nil))
            case 3:
                y -= 1
                path.append(FramePair(a: nil, b: y))
            default:
                throw AnalysisError.tooComplex
            }
        }
        return path.reversed()
    }
}
