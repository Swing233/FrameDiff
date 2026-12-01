import Foundation

public enum AnalysisError: LocalizedError {
    case noVideo, noFrames, invalidFrameTimes, decode, tooComplex, sourceChanged, invalidSource

    public var errorDescription: String? {
        switch self {
        case .noVideo: "文件中没有可读取的视频轨道。"
        case .noFrames: "没有解码出可比较的视频帧。"
        case .invalidFrameTimes: "源视频包含非递增或无效的帧时间戳。"
        case .decode: "无法完成视频解码。"
        case .tooComplex: "这组视频的时间轴对齐超出当前版本的分析上限。"
        case .sourceChanged: "分析过程中源视频已变化，请重新导入。"
        case .invalidSource: "请选择本地视频文件。"
        }
    }
}

public struct FrameStamp: Codable, Sendable {
    public let time: Double
    public let duration: Double
}

public struct VideoInfo: Codable, Sendable {
    public let width: Double
    public let height: Double
    public let frames: [FrameStamp]

    public var aspect: Double { width / height }
}

public enum ChangeKind: String, Codable, Sendable {
    case added, removed, visual, subtitle, flash, audio

    public var title: String {
        switch self {
        case .added: "新增"
        case .removed: "删除"
        case .visual: "画面变化"
        case .subtitle: "字幕修改"
        case .flash: "夹帧候选"
        case .audio: "音频差异"
        }
    }
}

public struct DiffFrame: Codable, Sendable {
    public let a: Int?
    public let b: Int?
    public let start: Double
    public let duration: Double
    public let heat: Data?
    public let peak: UInt8

    public let isBlack: Bool
    public let flashA: Bool
    public let flashB: Bool
    public let audioChanged: Bool

    public func change(threshold: UInt8, mask: DifferenceMask, track: DifferenceTrack = .picture) -> ChangeKind? {
        if track == .flashes { return flashA || flashB ? .flash : nil }
        if track == .audio { return audioChanged ? .audio : nil }
        if a == nil { return track == .picture ? .added : nil }
        if b == nil { return track == .picture ? .removed : nil }
        guard peak >= threshold, let heat, mask.containsChange(heat, threshold: threshold) else { return nil }
        return track == .picture ? .visual : .subtitle
    }

}

public enum BottomCrop: Int, CaseIterable, Identifiable, Sendable {
    case none = 0, ten = 10, fifteen = 15, twenty = 20

    public var id: Self { self }
    public var title: String { self == .none ? "全画幅" : "忽略底部 \(rawValue)%" }
    public var includedRows: Int { DiffResult.gridHeight - DiffResult.gridHeight * rawValue / 100 }
    public var includedCellCount: Int { includedRows * DiffResult.gridWidth }
}

public struct ChangeSpan: Identifiable, Sendable {
    public var id: Int { first }
    public let first: Int
    public let end: Int
    public let kind: ChangeKind
}

public struct DiffResult: Codable, Sendable {
    public let a: VideoInfo
    public let b: VideoInfo
    public let frames: [DiffFrame]
    public let audioStatus: AudioAnalysisStatus
    public static let gridWidth = 64
    public static let gridHeight = 36

    public var duration: Double { frames.last.map { $0.start + $0.duration } ?? 0 }

    public func index(at seconds: Double) -> Int {
        var low = 0
        var high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].start <= seconds { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    public var ignoredBlackTailStart: Int {
        var index = frames.count
        while index > 0, frames[index - 1].isBlack { index -= 1 }
        return index
    }

    public var unmatchedBlackTailCount: Int {
        frames[ignoredBlackTailStart...].lazy.filter { $0.a == nil || $0.b == nil }.count
    }

    public func changes(
        threshold: UInt8, bottomCrop: BottomCrop = .none, ignoreBlackTail: Bool = false
    ) -> [ChangeSpan] {
        changes(threshold: threshold, mask: DifferenceMask(bottomCrop: bottomCrop), ignoreBlackTail: ignoreBlackTail)
    }

    public func changes(
        threshold: UInt8, mask: DifferenceMask, track: DifferenceTrack = .picture, ignoreBlackTail: Bool = false
    ) -> [ChangeSpan] {
        let end = ignoreBlackTail ? ignoredBlackTailStart : frames.count
        var spans: [ChangeSpan] = []
        var start = 0
        var active: ChangeKind?
        for index in 0..<end {
            let current = frames[index].change(threshold: threshold, mask: mask, track: track)
            if current != active {
                if let active { spans.append(ChangeSpan(first: start, end: index, kind: active)) }
                start = index
                active = current
            }
        }
        if let active { spans.append(ChangeSpan(first: start, end: end, kind: active)) }
        return spans
    }

    public func end(of span: ChangeSpan) -> Double {
        span.end < frames.count ? frames[span.end].start : duration
    }
}

public enum Sensitivity: String, CaseIterable, Identifiable {
    case low = "低", standard = "标准", high = "高"
    public var id: Self { self }
    public var threshold: UInt8 {
        switch self {
        case .low: 43
        case .standard: 27
        case .high: 16
        }
    }
}

public struct AnalysisProgress: Sendable {
    public let title: String
    public let fraction: Double

    public init(title: String, fraction: Double) {
        self.title = title
        self.fraction = fraction
    }
}

public struct AnalysisOutcome: Sendable {
    public let result: DiffResult
    public let cached: Bool
}
