import FrameDiffCore
import SwiftUI

struct TimelineView: View {
    @Environment(\.colorScheme) private var colorScheme
    private var palette: Palette { Palette(colorScheme) }
    @ObservedObject var model: ReviewModel
    @ViewState private var zoom = 1.0
    @ViewState private var windowStart = 0.0

    var body: some View {
        VStack(spacing: 2) {
            toolbar
            if let result = model.result {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 20)
                        trackLabel("A", color: palette.a)
                        trackLabel("B", color: palette.b)
                        trackButton(.picture, color: palette.visual)
                        trackButton(.subtitles, color: palette.subtitle)
                        trackButton(.flashes, color: palette.flash)
                        trackButton(.audio, color: palette.audio)
                    }.frame(width: 54, alignment: .leading)
                    timeline(result)
                }
                overview(result)
                    .padding(.leading, 64)
            } else {
                RoundedRectangle(cornerRadius: 5)
                    .fill(palette.background)
                    .overlay(alignment: .leading) {
                        Text("分析后可点击时间线定位画面")
                            .foregroundStyle(palette.dim).font(.system(size: 11)).padding(.leading, 11)
                    }
                    .frame(height: 129)
                Color.clear.frame(height: 15)
            }
        }
        .padding(.horizontal, 15)
        .padding(.bottom, 4)
        .background(palette.panel)
        .onChange(of: model.ready) { _, ready in
            if !ready { zoom = 1; windowStart = 0 }
        }
        .onChange(of: model.selected) { _, _ in
            if let result = model.result { followPlayhead(result) }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("审查时间线").font(.system(size: 13, weight: .semibold))
            Spacer()
            legend(.added)
            legend(.removed)
            legend(.visual)
            legend(.subtitle)
            legend(.flash)
            legend(.audio)
            Rectangle().fill(palette.line).frame(width: 1, height: 15).padding(.horizontal, 5)
            Image(systemName: "minus.magnifyingglass").foregroundStyle(palette.secondary)
            Slider(value: zoomSlider, in: 1...6, step: 0.1) { Text("时间线缩放") }
                .labelsHidden().controlSize(.small).frame(width: 86)
                .disabled(!model.ready)
            Image(systemName: "plus.magnifyingglass").foregroundStyle(palette.secondary)
            Button {
                zoom = 1
                windowStart = 0
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(ToolButtonStyle()).disabled(!model.ready || zoom == 1)
            .help("适配完整时间线")
        }
        .font(.system(size: 11))
        .frame(height: 34)
    }

    private func legend(_ kind: ChangeKind) -> some View {
        HStack(spacing: 4) {
            Circle().fill(palette.change(kind)).frame(width: 6, height: 6)
            Text(kind.title).foregroundStyle(palette.secondary)
        }
        .font(.system(size: 10))
    }

    private func trackLabel(_ title: String, color: Color) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
            .frame(height: 17)
    }

    private func trackButton(_ track: DifferenceTrack, color: Color) -> some View {
        Button { model.track = track } label: {
            Text(track.title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(model.track == track ? color : palette.secondary)
                .frame(height: 17)
        }
        .buttonStyle(.plain)
        .help("查看\(track.title)列表和高亮")
    }

    private func timeline(_ result: DiffResult) -> some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let length = visibleLength(result)
            let end = windowStart + length
            Canvas { context, size in
                func x(_ seconds: Double) -> CGFloat { (seconds - windowStart) / length * size.width }
                for (y, color) in [(22.0, palette.a), (39.0, palette.b), (56.0, palette.visual), (73.0, palette.subtitle), (90.0, palette.flash), (107.0, palette.audio)] {
                    let rect = CGRect(x: 0, y: y, width: size.width, height: 13)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(0.14)))
                }
                let ticks = tickInterval(length)
                var time = ceil(windowStart / ticks) * ticks
                while time <= end + 0.000001 {
                    let point = x(time)
                    var mark = Path()
                    mark.move(to: CGPoint(x: point, y: 17))
                    mark.addLine(to: CGPoint(x: point, y: 123))
                    context.stroke(mark, with: .color(palette.line), lineWidth: 1)
                    if point + 63 < size.width {
                        let stamp = Text(timeLabel(time)).font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.secondary)
                        context.draw(stamp, at: CGPoint(x: point + 3, y: 7), anchor: .leading)
                    }
                    time += ticks
                }
                for gap in model.gaps {
                    let startTime = result.frames[gap.first].start
                    let endTime = result.end(of: gap)
                    guard endTime >= windowStart, startTime <= end else { continue }
                    let left = max(0, x(startTime))
                    let right = min(size.width, x(endTime))
                    let y = gap.kind == .added ? 22.0 : 39.0
                    let rect = CGRect(x: left, y: y, width: max(2, right - left), height: 13)
                    context.fill(Path(rect), with: .color(palette.background))
                }
                for (spans, row) in [(model.pictureSpans, 56.0), (model.subtitleSpans, 73.0), (model.flashSpans, 90.0), (model.audioSpans, 107.0)] {
                    for span in spans {
                        let startTime = result.frames[span.first].start
                        let endTime = result.end(of: span)
                        guard endTime >= windowStart, startTime <= end else { continue }
                        let left = max(0, x(startTime))
                        let right = min(size.width, x(endTime))
                        let rect = CGRect(x: left, y: row, width: max(3, right - left), height: 13)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(palette.change(span.kind)))
                    }
                }
                let playhead = result.frames[model.selected].start
                if playhead >= windowStart && playhead <= end {
                    let position = min(size.width - 1, max(1, x(playhead)))
                    var cursor = Path()
                    cursor.move(to: CGPoint(x: position, y: 14))
                    cursor.addLine(to: CGPoint(x: position, y: 124))
                    context.stroke(cursor, with: .color(palette.ink), lineWidth: 1.2)
                    var cap = Path()
                    cap.move(to: CGPoint(x: position - 4, y: 13))
                    cap.addLine(to: CGPoint(x: position + 4, y: 13))
                    cap.addLine(to: CGPoint(x: position, y: 19))
                    cap.closeSubpath()
                    context.fill(cap, with: .color(palette.ink))
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let fraction = min(1, max(0, value.location.x / width))
                let seconds = windowStart + fraction * length
                var index = result.index(at: seconds)
                if value.startLocation.y >= 54 {
                    let track: DifferenceTrack
                    switch value.startLocation.y {
                    case 105...: track = .audio
                    case 88..<105: track = .flashes
                    case 71..<88: track = .subtitles
                    default: track = .picture
                    }
                    if model.track != track { model.track = track }
                    // One-frame clips are drawn at least three points wide.
                    if let span = model.spans.first(where: {
                        let start = result.frames[$0.first].start
                        let end = max(result.end(of: $0), start + 3 * length / width)
                        return start <= seconds && seconds < end
                    }), index >= span.end { index = span.first }
                }
                if index != model.selected || model.playing { model.locate(index) }
            })
            .background {
                TimelineWheel { action in handleWheel(action, result: result) }
                    .accessibilityHidden(true)
            }
            .help("滚轮缩放 · Shift 滚轮平移 · Option 滚轮逐帧 · 触控板横滑平移")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("审查时间线")
            .accessibilityValue(timeLabel(result.frames[model.selected].start))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.step(1)
                case .decrement: model.step(-1)
                @unknown default: break
                }
            }
        }
        .frame(height: 125)
    }

    private func overview(_ result: DiffResult) -> some View {
        GeometryReader { geometry in
            let duration = max(result.duration, 0.001)
            let width = max(1, geometry.size.width)
            Canvas { context, size in
                let bounds = CGRect(x: 0, y: 1, width: size.width, height: 11)
                context.fill(Path(roundedRect: bounds, cornerRadius: 3), with: .color(palette.background))
                for (spans, row) in [(model.pictureSpans, 1.5), (model.subtitleSpans, 4.0), (model.flashSpans, 6.5), (model.audioSpans, 9.0)] {
                    for span in spans {
                        let start = result.frames[span.first].start / duration * size.width
                        let end = result.end(of: span) / duration * size.width
                        let rect = CGRect(x: start, y: row, width: max(1, end - start), height: 2)
                        context.fill(Path(rect), with: .color(palette.change(span.kind)))
                    }
                }
                let view = CGRect(x: windowStart / duration * size.width, y: 1.5,
                                  width: visibleLength(result) / duration * size.width, height: 10)
                context.fill(Path(roundedRect: view, cornerRadius: 3), with: .color(palette.accent.opacity(0.13)))
                context.stroke(Path(roundedRect: view.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3),
                               with: .color(palette.accent.opacity(0.75)), lineWidth: 1)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let time = value.location.x / width * duration
                windowStart = boundedStart(time - visibleLength(result) / 2, result)
            })
            .help("拖动以查看时间线的其他位置")
        }
        .frame(height: 15)
    }

    private func visibleLength(_ result: DiffResult) -> Double {
        max(0.000001, result.duration / pow(2, zoom - 1))
    }

    private func boundedStart(_ position: Double, _ result: DiffResult) -> Double {
        max(0, min(position, result.duration - visibleLength(result)))
    }

    private func tickInterval(_ length: Double) -> Double {
        let target = max(0.002, length / 10)
        let base = pow(10, floor(log10(target)))
        return ([1.0, 2, 5, 10].first { $0 * base >= target } ?? 10) * base
    }

    private var zoomSlider: Binding<Double> {
        Binding(get: { zoom }, set: { value in
            guard let result = model.result else { return }
            zoom = value
            let time = result.frames[model.selected].start
            windowStart = boundedStart(time - visibleLength(result) / 2, result)
        })
    }

    private func handleWheel(_ action: TimelineWheelAction, result: DiffResult) {
        switch action {
        case let .zoom(amount, anchor):
            let time = windowStart + anchor * visibleLength(result)
            zoom = min(6, max(1, zoom + amount))
            windowStart = boundedStart(time - anchor * visibleLength(result), result)
        case let .pan(fraction):
            windowStart = boundedStart(windowStart + fraction * visibleLength(result), result)
        case let .step(frames):
            let target = min(result.frames.count - 1, max(0, model.selected + frames))
            if target != model.selected || model.playing { model.locate(target) }
        }
    }

    private func followPlayhead(_ result: DiffResult) {
        let time = result.frames[model.selected].start
        let length = visibleLength(result)
        if time < windowStart || time >= windowStart + length {
            windowStart = boundedStart(time - length * (model.playing ? 0.15 : 0.5), result)
        }
    }
}
