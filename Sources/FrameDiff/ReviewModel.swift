import AppKit
import AVFoundation
import Combine
import FrameDiffCore
import SwiftUI
import UniformTypeIdentifiers

enum Side: CaseIterable, Hashable {
    case a, b

    var title: String { self == .a ? "修改前" : "修改后" }
}

enum CompareMode: String, CaseIterable, Identifiable {
    case boxes = "红框", heat = "热图"
    var id: Self { self }
    var icon: String {
        switch self {
        case .boxes: "viewfinder"
        case .heat: "flame"
        }
    }
}

enum AudioSource: CaseIterable, Identifiable {
    case a, muted, b
    var id: Self { self }

    var title: String {
        switch self {
        case .muted: "静音"
        case .a: Side.a.title
        case .b: Side.b.title
        }
    }
}

@MainActor
final class ReviewModel: ObservableObject {
    @Published private(set) var a: URL?
    @Published private(set) var b: URL?
    @Published private(set) var result: DiffResult?
    @Published private(set) var pictureSpans: [ChangeSpan] = []
    @Published private(set) var subtitleSpans: [ChangeSpan] = []
    @Published private(set) var audioSpans: [ChangeSpan] = []
    @Published private(set) var ignoredRegions: [IgnoreRegion] = []
    @Published private(set) var drawingIgnoreRegion = false
    @Published var track: DifferenceTrack = .picture
    @Published var subtitleZone: SubtitleZone = .standard {
        didSet { if subtitleZone != oldValue { updateMasks() } }
    }
    private var pictureMask = DifferenceMask(track: .picture)
    private var subtitleMask = DifferenceMask(track: .subtitles)
    private(set) var gaps: [ChangeSpan] = []
    @Published private(set) var selected = 0
    @Published private(set) var progress: AnalysisProgress?
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var playing = false
    @Published private(set) var soloSide: Side?
    @Published private(set) var soloPlaying = false
    @Published private(set) var expandedSide: Side?
    @Published private(set) var positioning = false
    @Published private(set) var mode: CompareMode = .boxes
    @Published var sensitivity: Sensitivity = .standard {
        didSet { updateSpans() }
    }
    @Published var audio: AudioSource = .b {
        didSet { updateAudioMonitoring() }
    }

    let playerA = AVPlayer()
    let playerB = AVPlayer()
    let soloPlayer = AVPlayer()
    private let flashA = FlashScan()
    private let flashB = FlashScan()
    private var analysis: Task<AnalysisOutcome, Error>?
    private var analysisID = UUID()
    private var seek: Task<Void, Never>?
    private var playback: Task<Void, Never>?
    private var soloSeek: Task<Void, Never>?
    private var soloEnd: AnyCancellable?
    private var runEnds: [Int] = []
    private var firstMatchedFrame = 0
    private let playbackClock = CMClockGetHostTimeClock()

    init() {
        for player in [playerA, playerB] {
            player.sourceClock = playbackClock
            player.automaticallyWaitsToMinimizeStalling = false
        }
        updateAudioMonitoring()
    }

    private func updateAudioMonitoring() {
        playerA.isMuted = audio != .a
        playerB.isMuted = audio != .b
    }

    var frame: DiffFrame? { result?.frames[selected] }
    var spans: [ChangeSpan] {
        switch track {
        case .picture: pictureSpans
        case .subtitles: subtitleSpans
        case .audio: audioSpans
        }
    }
    var currentGap: ChangeKind? {
        guard track == .picture, let frame, frame.a == nil || frame.b == nil else { return nil }
        return frame.change(threshold: sensitivity.threshold, mask: pictureMask)
    }
    var highlightMasks: [DifferenceMask] {
        guard track != .audio, let frame else { return [] }
        var masks: [DifferenceMask] = []
        if track == .picture, frame.change(threshold: sensitivity.threshold, mask: pictureMask) == .visual {
            masks.append(pictureMask)
        }
        if frame.change(threshold: sensitivity.threshold, mask: subtitleMask, track: .subtitles) == .subtitle {
            masks.append(subtitleMask)
        }
        return masks
    }
    var frameOffset: Int? {
        guard let a = frame?.a, let b = frame?.b, a != b else { return nil }
        return a - b
    }

    var ready: Bool { result != nil }
    var canAnalyze: Bool { a != nil && b != nil && progress == nil }

    func choose(_ side: Side? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = side == nil
        panel.canChooseDirectories = false
        panel.prompt = "导入"
        panel.message = side.map { "选择「\($0.title)」视频" } ?? "选择一个或两个本地视频"
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.load(panel.urls, into: side)
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    func load(_ urls: [URL], into side: Side? = nil) {
        guard let first = urls.first else { return }
        guard urls.allSatisfy(\.isFileURL) else {
            error = "请选择本地视频文件。"
            return
        }
        invalidate()
        if let side {
            set(first, side)
        } else if urls.count > 1 {
            set(first, .a)
            set(urls[1], .b)
        } else {
            set(first, a == nil || b != nil ? .a : .b)
        }
        if canAnalyze { analyze() }
    }

    func remove(_ side: Side) {
        invalidate()
        set(nil, side)
    }

    func swapVersions() {
        guard let a, let b else { return }
        invalidate()
        set(b, .a)
        set(a, .b)
        analyze()
    }

    func analyze() {
        guard let a, let b, canAnalyze else { return }
        invalidate()
        let id = analysisID
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FrameDiff", isDirectory: true)
            .appendingPathComponent("Analysis", isDirectory: true)
        status = "开始分析"
        progress = AnalysisProgress(title: "准备分析", fraction: 0)
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            try await Analyzer.compare(a, b, cacheDirectory: cache) { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.analysisID == id, self.analysis != nil else { return }
                    if let current = self.progress, current.title == progress.title,
                       progress.fraction - current.fraction < 0.008 { return }
                    if progress.fraction >= (self.progress?.fraction ?? 0) { self.progress = progress }
                }
            }
        }
        analysis = task
        Task { [weak self] in
            do {
                let outcome = try await task.value
                guard let self, self.analysisID == id else { return }
                self.gaps = outcome.result.changes(threshold: .max).filter { $0.kind != .visual }
                self.result = outcome.result
                self.buildPlaybackRuns(outcome.result)
                self.updateSpans()
                self.status = outcome.cached ? "已载入本地缓存" : "分析完成"
                self.progress = nil
                self.analysis = nil
                self.firstMatchedFrame = outcome.result.frames.firstIndex { $0.a != nil && $0.b != nil } ?? 0
                self.seekComparison(to: self.firstMatchedFrame)
            } catch {
                guard let self, self.analysisID == id else { return }
                self.progress = nil
                self.analysis = nil
                self.status = nil
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        analysis?.cancel()
        analysis = nil
        analysisID = UUID()
        progress = nil
        status = "已取消分析"
    }

    func dismissError() { error = nil }

    func locate(_ index: Int) {
        stopSoloPlayback()
        seekComparison(to: index)
    }

    private func seekComparison(to index: Int) {
        guard let result else { return }
        stop()
        selected = min(max(index, 0), result.frames.count - 1)
        let frame = result.frames[selected]
        positioning = true
        seek = Task { [weak self] in
            guard let self else { return }
            _ = await self.prepare(frame, result: result)
            if !Task.isCancelled { self.positioning = false }
        }
    }

    func step(_ direction: Int) {
        locate(selected + direction)
    }

    func jumpChange(_ direction: Int) {
        if direction > 0 {
            if let next = spans.first(where: { $0.first > selected }) { locate(next.first) }
        } else if let previous = spans.last(where: { $0.first < selected }) {
            locate(previous.first)
        }
    }

    func togglePlayback() {
        stopSoloPlayback()
        drawingIgnoreRegion = false
        if playing { locate(selected) } else { play() }
    }

    func selectMode(_ mode: CompareMode) {
        stopSoloPlayback()
        if mode != .boxes { expandedSide = nil }
        self.mode = mode
    }

    func toggleExpandedSide(_ side: Side) {
        guard mode == .boxes, !drawingIgnoreRegion else { return }
        if expandedSide == side {
            expandedSide = nil
        } else {
            if let soloSide, soloSide != side { stopSoloPlayback() }
            expandedSide = side
        }
    }

    func toggleSoloPlayback(_ side: Side) {
        guard mode == .boxes, !drawingIgnoreRegion, let frame else { return }
        if soloSide == side {
            if soloPlaying {
                soloPlaying = false
                soloPlayer.pause()
            } else {
                soloPlaying = true
                if soloSeek == nil, let item = soloPlayer.currentItem {
                    if item.duration.isNumeric, soloPlayer.currentTime() >= item.duration {
                        startSoloPlayer(item, at: .zero)
                    } else {
                        soloPlayer.play()
                    }
                }
            }
            return
        }
        guard let result, let url = side == .a ? a : b,
              let index = side == .a ? frame.a : frame.b else { return }
        if playing { seekComparison(to: selected) }
        stopSoloPlayback()
        let stamp = side == .a ? result.a.frames[index] : result.b.frames[index]
        let item = AVPlayerItem(url: url)
        soloPlayer.replaceCurrentItem(with: item)
        soloSide = side
        soloPlaying = true
        soloEnd = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.soloPlayer.currentItem === item else { return }
                self.soloPlaying = false
            }
        startSoloPlayer(item, at: PlaybackOrigin.frameTime(stamp))
    }

    private func startSoloPlayer(_ item: AVPlayerItem, at time: CMTime) {
        soloSeek = Task { [weak self] in
            guard let self else { return }
            let found = await self.soloPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, self.soloPlayer.currentItem === item else { return }
            self.soloSeek = nil
            if !found { self.soloPlaying = false }
            if self.soloPlaying { self.soloPlayer.play() }
        }
    }

    func stopSoloPlayback() {
        guard soloSide != nil else { return }
        soloSeek?.cancel()
        soloSeek = nil
        soloEnd = nil
        soloPlayer.pause()
        soloPlayer.currentItem?.cancelPendingSeeks()
        soloPlayer.replaceCurrentItem(with: nil)
        soloSide = nil
        soloPlaying = false
    }

    private func play() {
        guard let result, !playing else { return }
        stop()
        if selected >= result.frames.count - 1 { selected = firstMatchedFrame }
        playing = true
        playback = Task { [weak self] in
            guard let self else { return }
            await self.runPlayback(result)
        }
    }

    private func runPlayback(_ result: DiffResult) async {
        var cursor = selected
        while !Task.isCancelled, cursor < result.frames.count {
            selected = cursor
            let count = runEnds[cursor]
            let frame = result.frames[cursor]
            positioning = true
            guard await prepare(frame, result: result), !Task.isCancelled else { break }
            let sourceA = frame.a.map { PlaybackOrigin(result.a.frames[$0], reviewDuration: frame.duration) }
            let sourceB = frame.b.map { PlaybackOrigin(result.b.frames[$0], reviewDuration: frame.duration) }
            guard await waitForPlaybackReadiness(useA: sourceA != nil, useB: sourceB != nil),
                  !Task.isCancelled else {
                if !Task.isCancelled { status = "播放器尚未就绪，请重试播放" }
                break
            }
            positioning = false
            let host = CMClockGetTime(playbackClock) + CMTime(seconds: 0.06, preferredTimescale: 600_000)
            let end = count < result.frames.count ? result.frames[count].start : result.duration
            sourceA?.start(playerA, host: host)
            sourceB?.start(playerB, host: host)

            var nextSyncCheck = 0.25
            var driftedLastCheck = false
            var resyncIndex: Int?
            while !Task.isCancelled {
                let elapsed = (CMClockGetTime(playbackClock) - host).seconds
                let seconds = frame.start + max(0, elapsed)
                if seconds >= end { break }
                let index = min(count - 1, result.index(at: seconds + 0.000001))
                if selected != index { selected = index }

                if elapsed >= nextSyncCheck, let sourceA, let sourceB {
                    nextSyncCheck = elapsed + 0.12
                    let timeA = sourceA.reviewElapsed(playerA.currentTime())
                    let timeB = sourceB.reviewElapsed(playerB.currentTime())
                    let tolerance = max(0.012, result.frames[index].duration * 0.75)
                    let drifted = abs(timeA - timeB) >= tolerance
                    if drifted && driftedLastCheck {
                        resyncIndex = index
                        break
                    }
                    driftedLastCheck = drifted
                }
                try? await Task.sleep(for: .milliseconds(7))
            }
            if let resyncIndex {
                cursor = resyncIndex
            } else {
                if !Task.isCancelled { selected = count - 1 }
                cursor = count
            }
        }
        if !Task.isCancelled { locate(selected) }
    }

    private func waitForPlaybackReadiness(useA: Bool, useB: Bool) async -> Bool {
        // An exact seek can complete before AVPlayer is ready for a synchronized rate request.
        for _ in 0..<300 {
            if Task.isCancelled { return false }
            if (!useA || playerA.status == .readyToPlay) && (!useB || playerB.status == .readyToPlay) { return true }
            if (useA && playerA.status == .failed) || (useB && playerB.status == .failed) { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private struct PlaybackOrigin {
        let time: CMTime
        let rate: Float

        init(_ stamp: FrameStamp, reviewDuration: Double) {
            time = Self.frameTime(stamp)
            rate = Float(stamp.duration / reviewDuration)
        }

        @MainActor func start(_ player: AVPlayer, host: CMTime) {
            player.setRate(rate, time: time, atHostTime: host)
        }

        func reviewElapsed(_ current: CMTime) -> Double {
            (current - time).seconds / Double(rate)
        }

        static func frameTime(_ stamp: FrameStamp) -> CMTime {
            // Seek and playback use the same point just inside the actual source frame.
            CMTime(seconds: stamp.time + min(0.001, stamp.duration / 4), preferredTimescale: 600_000)
        }
    }

    private func prepare(_ frame: DiffFrame, result: DiffResult) async -> Bool {
        guard !Task.isCancelled else { return false }
        playerA.pause()
        playerB.pause()
        async let first = Self.seekPlayer(playerA, stamp: frame.a.map { result.a.frames[$0] })
        async let second = Self.seekPlayer(playerB, stamp: frame.b.map { result.b.frames[$0] })
        let (foundA, foundB) = await (first, second)
        return foundA && foundB && !Task.isCancelled
    }

    private static func seekPlayer(_ player: AVPlayer, stamp: FrameStamp?) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard let stamp else { return true }
        return await player.seek(to: PlaybackOrigin.frameTime(stamp), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func buildPlaybackRuns(_ result: DiffResult) {
        runEnds = Array(repeating: result.frames.count, count: result.frames.count)
        for index in result.frames.indices.reversed() where index + 1 < result.frames.count {
            let current = result.frames[index]
            let next = result.frames[index + 1]
            guard contiguous(current.a, next.a), contiguous(current.b, next.b),
                  stableRate(current, next, video: result.a) else {
                runEnds[index] = index + 1
                continue
            }
            runEnds[index] = runEnds[index + 1]
        }
    }

    private func stableRate(_ first: DiffFrame, _ second: DiffFrame, video: VideoInfo) -> Bool {
        guard let a = first.a, let b = second.a else { return true }
        let rateA = video.frames[a].duration / first.duration
        let rateB = video.frames[b].duration / second.duration
        return abs(rateA - rateB) < 0.002
    }

    private func contiguous(_ first: Int?, _ second: Int?) -> Bool {
        if let first, let second { return second == first + 1 }
        return first == nil && second == nil
    }

    private func stop() {
        seek?.cancel()
        seek = nil
        playback?.cancel()
        playback = nil
        playerA.currentItem?.cancelPendingSeeks()
        playerB.currentItem?.cancelPendingSeeks()
        playerA.pause()
        playerB.pause()
        playing = false
        positioning = false
    }

    private func invalidate() {
        stop()
        stopSoloPlayback()
        expandedSide = nil
        analysis?.cancel()
        analysis = nil
        analysisID = UUID()
        result = nil
        selected = 0
        runEnds = []
        firstMatchedFrame = 0
        pictureSpans = []
        subtitleSpans = []
        audioSpans = []
        ignoredRegions = []
        drawingIgnoreRegion = false
        pictureMask = DifferenceMask(track: .picture, subtitleZone: subtitleZone)
        subtitleMask = DifferenceMask(track: .subtitles, subtitleZone: subtitleZone)
        track = .picture
        gaps = []
        progress = nil
        status = nil
        error = nil
    }

    private func set(_ url: URL?, _ side: Side) {
        let scan = flashScan(for: side)
        scan.reset()
        switch side {
        case .a:
            a = url
            playerA.replaceCurrentItem(with: url.map { AVPlayerItem(url: $0) })
        case .b:
            b = url
            playerB.replaceCurrentItem(with: url.map { AVPlayerItem(url: $0) })
            if let url { scan.start(url, priority: .utility) }
        }
    }

    func flashScan(for side: Side) -> FlashScan {
        side == .a ? flashA : flashB
    }

    func toggleRegionDrawing() {
        guard ready else { return }
        if playing { locate(selected) }
        drawingIgnoreRegion.toggle()
    }

    func cancelRegionDrawing() {
        drawingIgnoreRegion = false
    }

    func addIgnoredRegion(_ region: IgnoreRegion) {
        drawingIgnoreRegion = false
        guard !ignoredRegions.contains(region) else { return }
        ignoredRegions.append(region)
        updateMasks()
    }

    func removeIgnoredRegion(_ region: IgnoreRegion) {
        ignoredRegions.removeAll { $0 == region }
        updateMasks()
    }

    func clearIgnoredRegions() {
        ignoredRegions = []
        updateMasks()
    }

    private func updateMasks() {
        pictureMask = DifferenceMask(track: .picture, subtitleZone: subtitleZone, ignoring: ignoredRegions)
        subtitleMask = DifferenceMask(track: .subtitles, subtitleZone: subtitleZone, ignoring: ignoredRegions)
        updateSpans()
    }

    private func updateSpans() {
        pictureSpans = result?.changes(threshold: sensitivity.threshold, mask: pictureMask) ?? []
        subtitleSpans = result?.changes(threshold: sensitivity.threshold, mask: subtitleMask,
                                        track: .subtitles) ?? []
        audioSpans = result?.changes(threshold: sensitivity.threshold, mask: pictureMask,
                                     track: .audio) ?? []
    }

}

func timeLabel(_ seconds: Double) -> String {
    let ms = max(0, Int((seconds * 1000).rounded()))
    return String(format: "%02d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
}
