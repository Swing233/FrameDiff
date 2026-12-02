import Foundation

public enum DifferenceTrack: String, CaseIterable, Identifiable, Sendable {
    case picture = "画面"
    case subtitles = "字幕"
    case audio = "音频"

    public var id: Self { self }
    public var title: String {
        switch self {
        case .picture: "画面差异"
        case .subtitles: "字幕修改"
        case .audio: "音频差异"
        }
    }
}

public struct SubtitleZone: RawRepresentable, Equatable, Sendable {
    public static let allowedRange = 10...20
    public static let standard = Self(rawValue: 13)!
    public let rawValue: Int
    public var title: String { "底部 \(rawValue)%" }

    public init?(rawValue: Int) {
        guard Self.allowedRange.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    var firstRow: Int {
        let height = Double(DiffResult.gridHeight)
        let boundary = height * (1 - Double(rawValue) / 100)
        // The heat grid assigns each whole row by its center.
        return Int(ceil(boundary - 0.5))
    }
}

public struct IgnoreRegion: Hashable, Sendable {
    public let columns: Range<Int>
    public let rows: Range<Int>

    public init?(normalized rectangle: CGRect) {
        let bounded = rectangle.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !bounded.isNull, !bounded.isEmpty, bounded.width.isFinite, bounded.height.isFinite else { return nil }
        let width = Double(DiffResult.gridWidth)
        let height = Double(DiffResult.gridHeight)
        columns = Int(floor(bounded.minX * width))..<min(DiffResult.gridWidth, Int(ceil(bounded.maxX * width)))
        rows = Int(floor(bounded.minY * height))..<min(DiffResult.gridHeight, Int(ceil(bounded.maxY * height)))
    }

    public var normalizedRect: CGRect {
        let width = Double(DiffResult.gridWidth)
        let height = Double(DiffResult.gridHeight)
        return CGRect(x: Double(columns.lowerBound) / width, y: Double(rows.lowerBound) / height,
                      width: Double(columns.count) / width, height: Double(rows.count) / height)
    }
}

public struct DifferenceMask: Sendable {
    private let spans: [Range<Int>]
    private static let cellCount = DiffResult.gridWidth * DiffResult.gridHeight

    public init(bottomCrop: BottomCrop = .none, ignoring: [IgnoreRegion] = []) {
        self.init(cells: 0..<bottomCrop.includedCellCount, ignoring: ignoring)
    }

    public init(track: DifferenceTrack, subtitleZone: SubtitleZone = .standard, ignoring: [IgnoreRegion] = []) {
        let split = subtitleZone.firstRow * DiffResult.gridWidth
        let cells = track == .picture ? 0..<split : split..<Self.cellCount
        self.init(cells: cells, ignoring: ignoring)
    }

    private init(cells: Range<Int>, ignoring: [IgnoreRegion]) {
        guard !ignoring.isEmpty else {
            spans = [cells]
            return
        }
        let width = DiffResult.gridWidth
        var included = [Bool](repeating: true, count: Self.cellCount)
        for region in ignoring {
            for y in region.rows {
                for x in region.columns { included[y * width + x] = false }
            }
        }
        var ranges: [Range<Int>] = []
        var start: Int?
        for index in cells {
            if included[index] {
                if start == nil { start = index }
            } else if let first = start {
                ranges.append(first..<index)
                start = nil
            }
        }
        if let start { ranges.append(start..<cells.upperBound) }
        spans = ranges
    }

    func containsChange(_ heat: Data, threshold: UInt8) -> Bool {
        guard heat.count == Self.cellCount else { return false }
        return heat.withUnsafeBytes { buffer in
            let values = buffer.bindMemory(to: UInt8.self)
            for span in spans {
                for index in span where values[index] >= threshold { return true }
            }
            return false
        }
    }

    public func visibleHeat(_ heat: Data) -> [UInt8] {
        var selected = [UInt8](repeating: 0, count: Self.cellCount)
        guard heat.count == Self.cellCount else { return selected }
        selected.withUnsafeMutableBytes { destination in
            heat.withUnsafeBytes { source in
                guard let output = destination.baseAddress, let input = source.baseAddress else { return }
                for span in spans {
                    output.advanced(by: span.lowerBound)
                        .copyMemory(from: input.advanced(by: span.lowerBound), byteCount: span.count)
                }
            }
        }
        return selected
    }
}
