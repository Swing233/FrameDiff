import FrameDiffCore
import SwiftUI

struct ReviewWorkspace: View {
    @Environment(\.colorScheme) private var colorScheme
    private var palette: Palette { Palette(colorScheme) }
    @ObservedObject var model: ReviewModel
    @Binding var appearance: ReviewAppearance
    let updateActivity: String?
    let checkForUpdates: () -> Void
    @ViewState private var dropTarget = false
    @ViewState private var flashSource: FlashReviewSource?
    @ViewState private var subtitleDraft: SubtitleZone?

    var body: some View {
        VStack(spacing: 0) {
            header
            sources
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    viewerTools
                    Divider().overlay(palette.line)
                    if model.ready {
                        ComparisonViewer(model: model, subtitlePreview: subtitleDraft)
                    } else {
                        emptyViewer
                    }
                    Divider().overlay(palette.line)
                    transport
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(palette.line).frame(width: 1)
                findings.frame(width: 270)
            }
            .frame(maxHeight: .infinity)
            Divider().overlay(palette.line)
            TimelineView(model: model)
            footer
        }
        .background(palette.background)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .sheet(item: $flashSource) { source in
            FlashReviewSheet(source: source, scan: model.flashScan(for: source.side))
        }
        .onChange(of: model.a) { _, _ in
            if flashSource?.side == .a { flashSource = nil }
        }
        .onChange(of: model.b) { _, _ in
            if flashSource?.side == .b { flashSource = nil }
        }
        .onDisappear { model.stopSoloPlayback() }
        .onChange(of: model.ready) { _, ready in
            if !ready { subtitleDraft = nil }
        }
        .alert("无法分析这组视频", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.dismissError() } }
        )) {
            Button("确定") { model.dismissError() }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 29, height: 29)
                .background(palette.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            Text("FrameDiff").font(.system(size: 17, weight: .semibold))
            Spacer()
            if let updateActivity {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(updateActivity).font(.system(size: 11)).foregroundStyle(palette.secondary)
                }
                .accessibilityElement(children: .combine)
                .fixedSize()
            } else {
                Button(action: checkForUpdates) {
                    Label("检查更新", systemImage: "arrow.down.circle")
                }
                .buttonStyle(ToolButtonStyle())
                .fixedSize()
                .help("检查并在应用内安装新版本")
            }
            Menu {
                Picker("界面外观", selection: $appearance) {
                    ForEach(ReviewAppearance.allCases) { style in
                        Label(style.title, systemImage: style.icon).tag(style)
                    }
                }
            } label: {
                Label(appearance.title, systemImage: appearance.icon)
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("切换日间、夜间或跟随 macOS 外观")
            Button { model.choose() } label: {
                Label("导入视频", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? palette.background : .white)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("导入一个或两个视频（⌘O）")
        }
        .padding(.leading, 82)
        .padding(.trailing, 17)
        .frame(height: 50)
        .background(palette.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.line).frame(height: 1) }
    }

    private var sources: some View {
        HStack(spacing: 8) {
            SourceCard(side: .a, url: model.a, info: model.result?.a,
                       select: { model.choose(.a) }, remove: { model.remove(.a) },
                       detectFlashes: { showFlashReview(.a, url: $0) }) { model.load($0, into: .a) }
            Button { model.swapVersions() } label: { Image(systemName: "arrow.left.arrow.right") }
                .buttonStyle(ToolButtonStyle())
                .disabled(model.a == nil || model.b == nil)
                .help("交换修改前和修改后的视频")
            SourceCard(side: .b, url: model.b, info: model.result?.b,
                       select: { model.choose(.b) }, remove: { model.remove(.b) },
                       detectFlashes: { showFlashReview(.b, url: $0) }) { model.load($0, into: .b) }
        }
        .padding(.horizontal, 15).padding(.vertical, 9)
        .background(palette.background)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.line).frame(height: 1) }
    }

    private func showFlashReview(_ side: Side, url: URL) {
        model.stopSoloPlayback()
        if model.playing { model.togglePlayback() }
        model.flashScan(for: side).startIfIdle(url)
        flashSource = FlashReviewSource(side: side, url: url)
    }

    private var viewerTools: some View {
        HStack(spacing: 3) {
            ForEach(CompareMode.allCases) { mode in
                Button {
                    model.selectMode(mode)
                } label: { Label(mode.rawValue, systemImage: mode.icon) }
                    .buttonStyle(ToolButtonStyle(active: model.mode == mode))
            }
            Spacer()
            Button { model.toggleRegionDrawing() } label: {
                Label(model.drawingIgnoreRegion ? "取消框选" : "忽略选区", systemImage: "rectangle.dashed")
            }
            .buttonStyle(ToolButtonStyle(active: model.drawingIgnoreRegion))
            .help("在画面上拖动框选，对整组视频生效")
            .disabled(!model.ready || model.soloSide != nil)
            if !model.ignoredRegions.isEmpty {
                Menu {
                    ForEach(Array(model.ignoredRegions.enumerated()), id: \.element) { index, region in
                        Button("移除选区 \(index + 1)") { model.removeIgnoredRegion(region) }
                    }
                    Divider()
                    Button("清除全部选区") { model.clearIgnoredRegions() }
                } label: {
                    Text("\(model.ignoredRegions.count) 个选区")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("管理已忽略的选区")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(palette.panel)
    }

    private var emptyViewer: some View {
        ZStack {
            palette.viewport
            if let progress = model.progress {
                VStack(spacing: 13) {
                    Image(systemName: "waveform.path")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(palette.accent)
                    Text(progress.title).font(.system(size: 17, weight: .semibold))
                    HStack(spacing: 11) {
                        ProgressView(value: progress.fraction).frame(width: 228)
                        Text("\(Int(progress.fraction * 100))%").monospacedDigit()
                            .frame(width: 42, alignment: .trailing)
                    }.font(.system(size: 12)).foregroundStyle(palette.secondary)
                    Button("取消分析") { model.cancel() }.buttonStyle(ToolButtonStyle())
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 31, weight: .light))
                        .foregroundStyle(palette.accent)
                        .frame(width: 65, height: 62)
                        .background(palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                    Text(model.status ?? "导入两个版本，开始审查")
                        .font(.system(size: 18, weight: .semibold))
                    Text("将视频拖到此处，或分别拖到上方的「修改前」和「修改后」。")
                        .font(.system(size: 12)).foregroundStyle(palette.secondary)
                    Button(model.canAnalyze ? "重新分析" : "选择视频…") {
                        if model.canAnalyze { model.analyze() } else { model.choose() }
                    }.buttonStyle(ToolButtonStyle(active: true))
                }
                .padding(28)
                .background(palette.background.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(dropTarget ? palette.accent : palette.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                }
            }
        }
        .dropDestination(for: URL.self, action: { urls, _ in
            guard !urls.isEmpty else { return false }
            model.load(urls)
            return true
        }, isTargeted: { dropTarget = $0 })
    }

    private var transport: some View {
        HStack(spacing: 6) {
            Group {
                Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .help("上一帧（←）")
                Button { model.togglePlayback() } label: {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill")
                        .frame(width: 17)
                }.help("播放或暂停（空格）")
                    .accessibilityLabel(model.playing ? "暂停" : "播放")
                Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .help("下一帧（→）")
            }
            .buttonStyle(ToolButtonStyle())
            .disabled(!model.ready)
            Rectangle().fill(palette.line).frame(width: 1, height: 20).padding(.horizontal, 5)
            if let frame = model.frame, let result = model.result {
                Text(timeLabel(frame.start)).foregroundStyle(palette.ink)
                Text("/ " + timeLabel(result.duration)).foregroundStyle(palette.dim)
            } else {
                Text("00:00.000").foregroundStyle(palette.dim)
            }
            Spacer()
            if let frame = model.frame, let result = model.result {
                sourceTime(.a, frame.a.map { result.a.frames[$0].time })
                sourceTime(.b, frame.b.map { result.b.frames[$0].time }).padding(.leading, 6)
            }
            if let offset = model.frameOffset {
                Label("已对齐 · \(offset > 0 ? Side.a.title : Side.b.title) +\(abs(offset)) 帧",
                      systemImage: "link")
                    .foregroundStyle(palette.accent)
                    .help("两侧显示同一对画面，各自保留源时间")
                    .padding(.leading, 7)
            }
            AudioMonitorSwitch(source: $model.audio)
                .disabled(!model.ready || model.soloSide != nil)
                .padding(.leading, 6)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 11)
        .frame(height: 42)
        .background(palette.panel)
    }

    private func sourceTime(_ side: Side, _ time: Double?) -> some View {
        HStack(spacing: 5) {
            Text(side.title).foregroundStyle(side == .a ? palette.a : palette.b)
            Text(time.map(timeLabel) ?? "—").foregroundStyle(palette.secondary)
        }
        .help("\(side.title)视频的源时间")
    }

    private var findings: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.track.title).font(.system(size: 14, weight: .semibold))
                Spacer()
                if model.ready {
                    Text("\(model.spans.count) 段").foregroundStyle(palette.secondary)
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                }
            }
            .padding(.horizontal, 13).frame(height: 44)
            Divider().overlay(palette.line)
            HStack {
                Text("灵敏度").font(.system(size: 11)).foregroundStyle(palette.secondary)
                Spacer()
                Picker("灵敏度", selection: $model.sensitivity) {
                    ForEach(Sensitivity.allCases) { value in Text(value.rawValue).tag(value) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 137)
            }
            .padding(.horizontal, 13).frame(height: 38)
            HStack {
                Text("查看差异").font(.system(size: 11)).foregroundStyle(palette.secondary)
                Spacer()
                Picker("查看差异", selection: $model.track) {
                    ForEach(DifferenceTrack.allCases) { track in Text(track.rawValue).tag(track) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 137)
                .help("切换画面、字幕和音频轨道")
            }
            .padding(.horizontal, 13).frame(height: 31)
            HStack {
                Text("字幕范围").font(.system(size: 11)).foregroundStyle(palette.secondary)
                Spacer()
                subtitleSlider
            }
            .padding(.horizontal, 13).frame(height: 39)
            .disabled(!model.ready)
            Divider().overlay(palette.line)
            if model.spans.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: model.ready ? "checkmark.circle" : "list.bullet")
                        .font(.system(size: 23, weight: .light))
                        .foregroundStyle(model.ready ? palette.added : palette.dim)
                    Text(emptyFindingsTitle)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(model.spans) { span in
                                if let result = model.result { finding(span, result: result) }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: model.selected) { _, value in
                        guard !model.playing,
                              let span = model.spans.first(where: { $0.first <= value && value < $0.end }) else { return }
                        proxy.scrollTo(span.id)
                    }
                }
            }
            Divider().overlay(palette.line)
            HStack {
                Button { model.jumpChange(-1) } label: {
                    Label("上一处", systemImage: "chevron.up")
                }.disabled(!model.spans.contains { $0.first < model.selected })
                Spacer()
                Button { model.jumpChange(1) } label: {
                    Label("下一处", systemImage: "chevron.down")
                }.disabled(!model.spans.contains { $0.first > model.selected })
            }
            .buttonStyle(ToolButtonStyle())
            .padding(.horizontal, 5).frame(height: 42)
        }
        .background(palette.panel)
    }

    private var subtitleSlider: some View {
        let zone = subtitleDraft ?? model.subtitleZone
        let range = SubtitleZone.allowedRange
        let value = Binding(get: { Double((subtitleDraft ?? model.subtitleZone).rawValue) }, set: { value in
            guard let zone = SubtitleZone(rawValue: Int(value.rounded())) else { return }
            if subtitleDraft != nil {
                subtitleDraft = zone
            } else {
                model.subtitleZone = zone
            }
        })
        return HStack(spacing: 6) {
            Slider(value: value, in: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                Text("字幕范围")
            } onEditingChanged: { editing in
                if editing {
                    model.stopSoloPlayback()
                    subtitleDraft = model.subtitleZone
                } else if let subtitleDraft {
                    model.subtitleZone = subtitleDraft
                    self.subtitleDraft = nil
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityValue(zone.title)
            .help("拖动时会在画面上预览字幕范围")
            Text("\(zone.rawValue)%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.secondary)
                .accessibilityHidden(true)
        }
        .frame(width: 137)
    }

    private func finding(_ span: ChangeSpan, result: DiffResult) -> some View {
        let color = palette.change(span.kind)
        let active = (span.first..<span.end).contains(model.selected)
        return Button { model.locate(span.first) } label: {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3, height: 30)
                VStack(alignment: .leading, spacing: 5) {
                    Text(span.kind.title).font(.system(size: 12, weight: .semibold))
                    Text(timeLabel(result.frames[span.first].start) + " – " + timeLabel(result.end(of: span)))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.secondary)
                }
                Spacer()
                Text("\(span.end - span.first) 帧").font(.system(size: 10)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 8).frame(height: 48)
            .background(active ? palette.accent.opacity(0.14) : palette.raised.opacity(0.56),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(span.id)
    }

    private var emptyFindingsTitle: String {
        guard let result = model.result else { return "分析后显示差异片段" }
        return model.track == .audio ? result.audioStatus.title : "未发现差异"
    }

    private var footer: some View {
        HStack {
            Label(model.progress?.title ?? model.status ?? "等待导入", systemImage: model.ready ? "checkmark.circle" : "circle.dotted")
                .foregroundStyle(model.ready ? palette.added : palette.secondary)
            Spacer()
            if let result = model.result {
                Text("审查帧 \(model.selected + 1) / \(result.frames.count)")
                    .monospacedDigit().foregroundStyle(palette.secondary)
                Rectangle().fill(palette.line).frame(width: 1, height: 10).padding(.horizontal, 4)
            }
            Label("本地离线", systemImage: "lock")
                .foregroundStyle(palette.secondary)
        }
        .font(.system(size: 10, weight: .medium))
        .padding(.horizontal, 15)
        .frame(height: 23)
        .background(palette.panel)
        .overlay(alignment: .top) { Rectangle().fill(palette.line).frame(height: 1) }
    }
}

struct SourceCard: View {
    @Environment(\.colorScheme) private var colorScheme
    private var palette: Palette { Palette(colorScheme) }
    let side: Side
    let url: URL?
    let info: VideoInfo?
    let select: () -> Void
    let remove: () -> Void
    let detectFlashes: (URL) -> Void
    let drop: ([URL]) -> Void
    @ViewState private var hovered = false
    private var tone: Color { side == .a ? palette.a : palette.b }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Text(side.title).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tone).padding(.horizontal, 8).frame(height: 29)
                        .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 4) {
                        if let url {
                            Text(url.lastPathComponent)
                                .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            if let info {
                                Text("\(Int(info.width)) × \(Int(info.height))   ·   \(info.frames.count) 帧")
                                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.secondary)
                            }
                        } else {
                            Text("拖入或选择本地视频")
                                .font(.system(size: 10)).foregroundStyle(palette.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if url == nil {
                        Image(systemName: "plus").font(.system(size: 12)).foregroundStyle(palette.dim)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(url?.path ?? "选择「\(side.title)」视频")
            if let url {
                Button { detectFlashes(url) } label: {
                    Label("检测夹帧", systemImage: "bolt.rectangle")
                }
                .buttonStyle(ToolButtonStyle())
                .fixedSize()
                .accessibilityLabel("检测「\(side.title)」视频的夹帧")
                .help("逐帧检测「\(side.title)」视频")
                Button(action: remove) { Image(systemName: "xmark") }.buttonStyle(ToolButtonStyle())
                    .help("移除「\(side.title)」视频")
            }
        }
        .padding(.horizontal, 9).frame(height: 48)
        .background(hovered ? tone.opacity(0.13) : palette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).stroke(hovered ? tone : palette.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self, action: { urls, _ in
            guard !urls.isEmpty else { return false }
            drop(urls)
            return true
        }, isTargeted: { hovered = $0 })
    }
}
