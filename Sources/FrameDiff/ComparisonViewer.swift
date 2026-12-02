import AVFoundation
import FrameDiffCore
import SwiftUI

struct ComparisonViewer: View {
    @Environment(\.colorScheme) private var colorScheme
    private var palette: Palette { Palette(colorScheme) }
    @ObservedObject var model: ReviewModel
    let subtitlePreview: SubtitleZone?
    @GestureState private var heatSplit: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let width = max(20, geometry.size.width - 32)
            let height = max(20, geometry.size.height - 32)
            if let result = model.result, let frame = model.frame {
                let aspect = result.b.aspect
                switch model.mode {
                case .boxes:
                    let paneWidth = model.expandedSide == nil ? (width - 12) / 2 : width
                    let size = fitted(width: paneWidth, height: max(20, height - 23), aspect: aspect)
                    let overlay = differenceOverlay(frame, heatmap: false)
                    HStack(spacing: 12) {
                        if model.expandedSide != .b {
                            sidePane(.a, available: frame.a != nil, size: size, overlay: overlay)
                        }
                        if model.expandedSide != .a {
                            sidePane(.b, available: frame.b != nil, size: size, overlay: overlay)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .heat:
                    let size = fitted(width: width, height: height, aspect: aspect)
                    heatPane(frame, size: size).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(palette.viewport)
        .overlay {
            if model.positioning && model.soloSide == nil {
                ZStack {
                    palette.viewport
                    Label("正在对齐画面", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondary)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func fitted(width: CGFloat, height: CGFloat, aspect: Double) -> CGSize {
        let w = min(width, height * aspect)
        return CGSize(width: w, height: w / aspect)
    }

    private func sidePane(_ side: Side, available: Bool, size: CGSize, overlay: some View) -> some View {
        let expanded = model.expandedSide == side
        let expandLabel = expanded ? "恢复双画面" : "全屏「\(side.title)」"
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(side.title).foregroundStyle(side == .a ? palette.a : palette.b)
                Spacer()
                if model.soloSide == side {
                    Text(model.soloPlaying ? "单独播放" : "已暂停").foregroundStyle(palette.secondary)
                } else if model.soloSide == nil, available, let kind = model.currentGap {
                    Text(kind.title).foregroundStyle(palette.change(kind))
                }
                Button {
                    model.toggleExpandedSide(side)
                } label: {
                    Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 24, height: 17)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
                .accessibilityLabel(expandLabel)
                .help(expandLabel)
                .disabled(model.drawingIgnoreRegion)
            }
            .font(.system(size: 11, weight: .semibold))
            ZStack {
                if model.soloSide == side {
                    PlayerSurface(player: model.soloPlayer)
                } else {
                    pane(side, available: available, size: size)
                    if model.soloSide == nil && available { overlay }
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay { subtitleRangeOverlay(size, available: available) }
            .overlay { sourceTapOverlay(side, available: available) }
            .overlay {
                if model.soloSide == nil { ignoreOverlay(size, available: available) }
            }
        }
        .frame(width: size.width)
    }

    @ViewBuilder
    private func sourceTapOverlay(_ side: Side, available: Bool) -> some View {
        if available, !model.drawingIgnoreRegion {
            let title = model.soloSide == side && model.soloPlaying ? "暂停「\(side.title)」" : "单独播放「\(side.title)」"
            Color.clear.contentShape(Rectangle())
                .onTapGesture { model.toggleSoloPlayback(side) }
                .accessibilityElement()
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.toggleSoloPlayback(side) }
                .help(title)
        }
    }

    @ViewBuilder
    private func subtitleRangeOverlay(_ size: CGSize, available: Bool) -> some View {
        if available, let subtitlePreview {
            let tone = Palette.night.subtitle
            Rectangle()
                .fill(tone.opacity(0.27))
                .frame(height: size.height * CGFloat(subtitlePreview.rawValue) / 100)
                .overlay(alignment: .top) {
                    Rectangle().fill(tone).frame(height: 2)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .accessibilityLabel("字幕预览范围")
                .accessibilityValue(subtitlePreview.title)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func differenceOverlay(_ frame: DiffFrame, heatmap: Bool) -> some View {
        if let heat = frame.heat {
            let masks = model.highlightMasks
            if !masks.isEmpty {
                DifferenceOverlay(heat: heat, threshold: model.sensitivity.threshold, masks: masks, heatmap: heatmap)
                    .allowsHitTesting(false)
            }
        }
    }

    private func pane(_ side: Side, available: Bool, size: CGSize) -> some View {
        ZStack {
            Color.black
            PlayerSurface(player: side == .a ? model.playerA : model.playerB)
                .opacity(available ? 1 : 0)
            if !available {
                VStack(spacing: 7) {
                    Image(systemName: "rectangle.slash")
                        .font(.system(size: 19, weight: .light))
                    Text("\(side.title)无对应画面").font(.system(size: 11))
                }
                .foregroundStyle(Palette.night.secondary)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay { Rectangle().strokeBorder(palette.line, lineWidth: 1).allowsHitTesting(false) }
    }

    private func badge(_ title: String, tone: Color) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(tone)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 5))
    }

    private func heatPane(_ frame: DiffFrame, size: CGSize) -> some View {
        let side: Side = frame.b == nil ? .a : .b
        let split = model.drawingIgnoreRegion ? nil : heatSplit
        let leftWidth = size.width * (split ?? (side == .a ? 1 : 0))
        return ZStack(alignment: .topLeading) {
            pane(.b, available: frame.b != nil, size: size)
            pane(.a, available: frame.a != nil, size: size)
                .mask(alignment: .leading) { Rectangle().frame(width: leftWidth) }
            if split != nil {
                wipeLabels(width: leftWidth, height: size.height)
            } else {
                differenceOverlay(frame, heatmap: true)
                    .frame(width: size.width, height: size.height)
                if let kind = model.currentGap {
                    badge(kind.title, tone: Palette.night.change(kind)).padding(8)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay { subtitleRangeOverlay(size, available: true) }
        .overlay {
            if !model.drawingIgnoreRegion {
                Color.clear.contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($heatSplit) { value, split, _ in
                                split = min(1, max(0, value.location.x / size.width))
                            }
                    )
                    .accessibilityElement()
                    .accessibilityLabel(split == nil ? "热图预览" : "滑屏对比")
                    .accessibilityValue(split.map { "\(Int($0 * 100))%" } ?? "")
            }
        }
        .overlay { ignoreOverlay(size, available: true) }
    }

    private func wipeLabels(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            HStack {
                badge(Side.a.title, tone: Palette.night.a)
                Spacer()
                badge(Side.b.title, tone: Palette.night.b)
            }.padding(8)
            Rectangle().fill(.white.opacity(0.91)).frame(width: 1, height: height)
                .offset(x: width)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.night.background)
                .frame(width: 30, height: 24)
                .background(.white, in: Capsule())
                .position(x: width, y: height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ignoreOverlay(_ size: CGSize, available: Bool) -> some View {
        IgnoreRegionOverlay(size: size, regions: model.ignoredRegions,
                            drawing: model.drawingIgnoreRegion && available,
                            onAdd: model.addIgnoredRegion)
    }

}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resize

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.video.player = player
        view.video.videoGravity = videoGravity
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {
        if view.video.player !== player { view.video.player = player }
        if view.video.videoGravity != videoGravity { view.video.videoGravity = videoGravity }
    }

    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.video.player = nil
    }
}

final class PlayerView: NSView {
    let video = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(video)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }
}

private struct DifferenceOverlay: View {
    let heat: Data
    let threshold: UInt8
    let masks: [DifferenceMask]
    let heatmap: Bool
    private let columns = DiffResult.gridWidth
    private let rows = DiffResult.gridHeight

    var body: some View {
        Canvas { context, size in
            let width = size.width / CGFloat(columns)
            let height = size.height / CGFloat(rows)
            if heatmap {
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.32)))
            }
            for mask in masks {
                let cells = mask.visibleHeat(heat)
                if heatmap {
                    for (index, value) in cells.enumerated() where value >= threshold {
                        let intensity = min(1, 0.22 + Double(value - threshold) / 153)
                        let color = Color(red: 1, green: 0.8 * (1 - intensity), blue: 0.04)
                        let rect = CGRect(x: CGFloat(index % columns) * width, y: CGFloat(index / columns) * height,
                                          width: width + 0.3, height: height + 0.3)
                        context.fill(Path(rect), with: .color(color.opacity(0.45 + intensity * 0.46)))
                    }
                } else {
                    for region in regions(cells) {
                        let rect = CGRect(x: region.minX * width, y: region.minY * height,
                                          width: region.width * width, height: region.height * height)
                        let path = Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 2)
                        context.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 4)
                        context.stroke(path, with: .color(Palette.night.visual), lineWidth: 2)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func regions(_ values: [UInt8]) -> [CGRect] {
        var cells = values
        var regions: [CGRect] = []
        for index in cells.indices where cells[index] >= threshold {
            cells[index] = 0
            var queue = [index]
            var head = 0
            var loX = index % columns
            var hiX = loX
            var loY = index / columns
            var hiY = loY
            while head < queue.count {
                let x = queue[head] % columns
                let y = queue[head] / columns
                head += 1
                loX = min(loX, x)
                hiX = max(hiX, x)
                loY = min(loY, y)
                hiY = max(hiY, y)
                for ny in max(0, y - 1)...min(rows - 1, y + 1) {
                    for nx in max(0, x - 2)...min(columns - 1, x + 2) {
                        let n = ny * columns + nx
                        if cells[n] >= threshold {
                            cells[n] = 0
                            queue.append(n)
                        }
                    }
                }
            }
            let x = max(0, loX - 1)
            let y = max(0, loY - 1)
            regions.append(CGRect(x: x, y: y, width: min(columns, hiX + 2) - x, height: min(rows, hiY + 2) - y))
        }
        return regions
    }
}


private struct IgnoreRegionOverlay: View {
    let size: CGSize
    let regions: [IgnoreRegion]
    let drawing: Bool
    let onAdd: (IgnoreRegion) -> Void
    @ViewState private var draft: CGRect?

    var body: some View {
        Canvas { context, canvas in
            for (index, region) in regions.enumerated() {
                let normalized = region.normalizedRect
                let rect = CGRect(x: normalized.minX * canvas.width, y: normalized.minY * canvas.height,
                                  width: normalized.width * canvas.width, height: normalized.height * canvas.height)
                let path = Path(rect)
                context.fill(path, with: .color(Palette.night.accent.opacity(drawing ? 0.14 : 0.05)))
                context.stroke(path, with: .color(Palette.night.accent.opacity(drawing ? 0.95 : 0.48)),
                               style: StrokeStyle(lineWidth: 1.1, dash: [4, 3]))
                let number = Text(String(index + 1)).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.night.ink)
                context.draw(number, at: CGPoint(x: rect.minX + 3, y: rect.minY + 3), anchor: .topLeading)
            }
            if let draft {
                context.fill(Path(draft), with: .color(Palette.night.accent.opacity(0.18)))
                context.stroke(Path(draft), with: .color(Palette.night.accent),
                               style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { draft = bounds(from: $0.startLocation, to: $0.location) }
            .onEnded { value in
                let rect = bounds(from: value.startLocation, to: value.location)
                draft = nil
                guard rect.width >= 3, rect.height >= 3,
                      let region = IgnoreRegion(normalized: CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                                                  width: rect.width / size.width, height: rect.height / size.height))
                else { return }
                onAdd(region)
            })
        .onChange(of: drawing) { _, active in if !active { draft = nil } }
        .allowsHitTesting(drawing)
        .accessibilityHidden(true)
    }

    private func bounds(from first: CGPoint, to last: CGPoint) -> CGRect {
        CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
               width: abs(first.x - last.x), height: abs(first.y - last.y))
            .intersection(CGRect(origin: .zero, size: size))
    }
}
