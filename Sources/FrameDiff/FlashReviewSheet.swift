import FrameDiffCore
import SwiftUI

struct FlashReviewSource: Identifiable {
    let side: Side
    let url: URL

    var id: Side { side }
}

struct FlashReviewSheet: View {
    private enum PreviewMode { case clip, frame }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let source: FlashReviewSource
    @ObservedObject var scan: FlashScan
    @ViewState private var selectedCandidate = 0
    @ViewState private var selectedFrameNumber: Int?
    @ViewState private var previewMode: PreviewMode = .frame
    @ViewState private var previewRequest = UUID()

    private var palette: Palette { Palette(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "bolt.rectangle")
                    .font(.system(size: 22))
                    .foregroundStyle(source.side == .a ? palette.a : palette.b)
                VStack(alignment: .leading, spacing: 4) {
                    Text("夹帧检测 · \(source.side.title)").font(.headline)
                    Text(source.url.lastPathComponent)
                        .font(.subheadline).foregroundStyle(palette.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 720, height: 488)
        .background(palette.panel)
        .foregroundStyle(palette.ink)
        .onChange(of: scan.runID) { _, _ in
            selectedCandidate = 0
            selectedFrameNumber = nil
            previewMode = .frame
        }
    }

    @ViewBuilder private var content: some View {
        switch scan.state {
        case .idle:
            status("等待检测", icon: "bolt.rectangle", retry: true)
        case .scanning(let fraction):
            VStack(spacing: 13) {
                Text("正在逐帧检测").font(.headline)
                ProgressView(value: fraction).frame(width: 220)
                    .accessibilityLabel("夹帧检测进度")
                Button("取消检测") { scan.cancel() }
            }
        case .cancelled:
            status("已取消检测", icon: "stop.circle", retry: true)
        case .failed(let message):
            status(message, icon: "exclamationmark.circle", retry: true)
        case .finished(let result) where result.candidates.isEmpty:
            status("未发现夹帧候选", icon: "checkmark.circle")
        case .finished(let result):
            results(result)
        }
    }

    private func status(_ title: String, icon: String, retry: Bool = false) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(palette.accent)
            Text(title).font(.headline)
            if retry {
                Button("重新检测") {
                    scan.start(source.url, priority: .userInitiated)
                }
            }
        }
        .padding(20)
    }

    private func results(_ result: FlashScanResult) -> some View {
        let candidates = result.candidates
        let candidate = candidates[min(selectedCandidate, candidates.count - 1)]
        let frameIndex = min(selectedFrameNumber ?? candidate.frames[0].number, result.frames.count) - 1
        let frame = result.frames[frameIndex]
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(candidates.count) 个候选").font(.headline).padding(.horizontal, 12)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(candidates.indices, id: \.self) { index in
                            candidateRow(candidates[index], index: index)
                        }
                    }.padding(.horizontal, 8)
                }
            }
            .padding(.top, 12)
            .frame(width: 185)
            Divider()
            VStack(spacing: 10) {
                HStack {
                    Picker("查看方式", selection: $previewMode) {
                        Text("前后片段").tag(PreviewMode.clip)
                        Text("逐帧原画").tag(PreviewMode.frame)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 165)
                    Spacer()
                }
                switch previewMode {
                case .clip:
                    FlashContextPreview(url: source.url, candidate: candidate, request: previewRequest)
                case .frame:
                    FlashFramePreview(frame: frame, url: source.url)
                        .id(frame.id)
                        .clipShape(.rect(cornerRadius: 6))
                    HStack {
                        Text("源第 \(frame.number) 帧 · \(timeLabel(frame.time))")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Spacer()
                        Button {
                            selectedFrameNumber = frame.number - 1
                        } label: {
                            Label("前一帧", systemImage: "backward.frame.fill")
                        }
                        .disabled(frame.number == 1)
                        Button {
                            selectedFrameNumber = frame.number + 1
                        } label: {
                            Label("后一帧", systemImage: "forward.frame.fill")
                        }
                        .disabled(frame.number == result.frames.count)
                    }
                    .frame(height: 26)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func candidateRow(_ candidate: FlashCandidate, index: Int) -> some View {
        let frame = candidate.frames[0]
        let title = switch candidate.kind {
        case .flash: "短暂闪现"
        case .opening: "片头孤立帧"
        case .closing: "片尾孤立帧"
        }
        return Button {
            selectedFrameNumber = frame.number
            selectedCandidate = index
            previewMode = .clip
            previewRequest = UUID()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text("\(timeLabel(frame.time)) · \(candidate.frames.count) 帧")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.secondary)
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(selectedCandidate == index ? palette.accent.opacity(0.17) : palette.raised,
                        in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("播放夹帧前后的原视频")
    }

}

private struct FlashFramePreview: View {
    let frame: FlashFrame
    let url: URL
    @ViewState private var image: CGImage?
    @ViewState private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(image, scale: 1, label: Text("源第 \(frame.number) 帧画面"))
                    .resizable().scaledToFit()
            } else if failed {
                Label("无法读取这一帧", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.white)
            } else {
                ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
            }
        }
        .task {
            do {
                let preview = try await FlashDetector.preview(frame, in: url)
                if !Task.isCancelled { image = preview }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
