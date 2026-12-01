import FrameDiffCore
import SwiftUI

struct FlashReviewSource: Identifiable {
    let side: Side
    let url: URL

    var id: Side { side }
}

struct FlashReviewSheet: View {
    private enum ScanState {
        case scanning(Double)
        case cancelled
        case failed(String)
        case finished([FlashCandidate])
    }

    private enum PreviewMode { case clip, frame }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var scanID: UUID? = UUID()
    @ViewState private var state: ScanState = .scanning(0)
    @ViewState private var selectedCandidate = 0
    @ViewState private var selectedFrame = 0
    @ViewState private var previewMode: PreviewMode = .frame
    @ViewState private var previewRequest = UUID()

    let source: FlashReviewSource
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
        .task(id: scanID) {
            if let scanID { await scan(id: scanID) }
        }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .scanning(let fraction):
            VStack(spacing: 13) {
                Text("正在逐帧检测").font(.headline)
                ProgressView(value: fraction).frame(width: 220)
                    .accessibilityLabel("夹帧检测进度")
                Button("取消检测") {
                    scanID = nil
                    state = .cancelled
                }
            }
        case .cancelled:
            status("已取消检测", icon: "stop.circle", retry: true)
        case .failed(let message):
            status(message, icon: "exclamationmark.circle", retry: true)
        case .finished(let candidates) where candidates.isEmpty:
            status("未发现夹帧候选", icon: "checkmark.circle")
        case .finished(let candidates):
            results(candidates)
        }
    }

    private func status(_ title: String, icon: String, retry: Bool = false) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(palette.accent)
            Text(title).font(.headline)
            if retry {
                Button("重新检测") {
                    state = .scanning(0)
                    scanID = UUID()
                }
            }
        }
        .padding(20)
    }

    private func results(_ candidates: [FlashCandidate]) -> some View {
        let candidate = candidates[selectedCandidate]
        let frame = candidate.frames[selectedFrame]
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
                        if candidate.frames.count > 1 {
                            Picker("候选中的帧", selection: $selectedFrame) {
                                ForEach(candidate.frames.indices, id: \.self) { index in
                                    Text("第 \(index + 1) 帧").tag(index)
                                }
                            }
                            .labelsHidden().pickerStyle(.segmented).fixedSize()
                        }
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
            selectedFrame = 0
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

    @MainActor private func scan(id: UUID) async {
        let url = source.url
        let worker = Task.detached(priority: .userInitiated) {
            try await FlashDetector.scan(url) { fraction in
                Task { @MainActor in
                    guard scanID == id, case .scanning(let previous) = state, fraction > previous else { return }
                    state = .scanning(fraction)
                }
            }
        }
        do {
            let candidates = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard scanID == id, !Task.isCancelled else { return }
            selectedFrame = 0
            selectedCandidate = 0
            previewMode = .frame
            state = .finished(candidates)
        } catch {
            guard scanID == id, !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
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
