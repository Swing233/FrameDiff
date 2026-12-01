import AVFoundation
import Combine
import FrameDiffCore
import SwiftUI

struct FlashContextPreview: View {
    private enum Phase { case loading, playing, paused, finished, failed }

    private struct Run: Equatable {
        let selection: UUID
        let replay: UUID
    }

    @StateObject private var playback = FlashContextPlayer()
    @ViewState private var phase = Phase.loading
    @ViewState private var replay = UUID()

    let url: URL
    let candidate: FlashCandidate
    let request: UUID

    var body: some View {
        VStack(spacing: 10) {
            PlayerSurface(player: playback.player, videoGravity: .resizeAspect)
                .accessibilityLabel("夹帧前后片段画面")
                .overlay {
                    if phase == .loading || phase == .failed {
                        ZStack {
                            Color.black
                            if phase == .loading {
                                ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                            } else {
                                Label("无法预览这段视频", systemImage: "exclamationmark.circle")
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 6))
            HStack(spacing: 8) {
                Button(action: toggle) {
                    Image(systemName: phase == .playing ? "pause.fill" : "play.fill")
                        .frame(width: 14)
                }
                .disabled(phase == .loading)
                .accessibilityLabel(phase == .playing ? "暂停片段" : "播放片段")
                Button {
                    replay = UUID()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .help("从片段开头重播")
                .accessibilityLabel("重播片段")
                Text("\(timeLabel(candidate.previewStart)) – \(timeLabel(candidate.previewEnd))")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .accessibilityLabel("预览范围")
                    .accessibilityValue("\(timeLabel(candidate.previewStart)) 至 \(timeLabel(candidate.previewEnd))")
                Spacer()
                if phase == .finished {
                    Text("片段已播完").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(ToolButtonStyle())
            .frame(height: 26)
        }
        .task(id: Run(selection: request, replay: replay)) {
            phase = .loading
            let started = await playback.play(url: url, start: candidate.previewStart, end: candidate.previewEnd)
            if !Task.isCancelled { phase = started ? .playing : .failed }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)) { note in
            if playback.isCurrent(note) { phase = .finished }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .receive(on: DispatchQueue.main)) { note in
            if playback.isCurrent(note) { phase = .failed }
        }
        .onDisappear { playback.stop() }
    }

    private func toggle() {
        switch phase {
        case .playing:
            playback.player.pause()
            phase = .paused
        case .paused:
            playback.player.play()
            phase = .playing
        case .finished, .failed:
            replay = UUID()
        case .loading:
            break
        }
    }
}

@MainActor private final class FlashContextPlayer: ObservableObject {
    let player = AVPlayer()

    func play(url: URL, start: Double, end: Double) async -> Bool {
        guard !Task.isCancelled, start < end else { return false }
        let asset = player.currentItem?.asset ?? AVURLAsset(url: url)
        stop()
        let item = AVPlayerItem(asset: asset)
        let timescale: CMTimeScale = 600_000
        item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: timescale)
        player.replaceCurrentItem(with: item)
        let startTime = CMTime(seconds: start, preferredTimescale: timescale)
        let positioned = await player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero)
        guard positioned, !Task.isCancelled, player.currentItem === item else { return false }
        player.play()
        return true
    }

    func isCurrent(_ note: Notification) -> Bool {
        guard let item = note.object as? AVPlayerItem else { return false }
        return player.currentItem === item
    }

    func stop() {
        player.pause()
        player.currentItem?.cancelPendingSeeks()
    }
}
