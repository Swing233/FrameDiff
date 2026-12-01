import AVFoundation
import FrameDiffCore
import SwiftUI

struct ComparisonViewer: View {
    @Environment(\.colorScheme) private var colorScheme
    private var palette: Palette { Palette(colorScheme) }
    @ObservedObject var model: ReviewModel

    var body: some View {
        GeometryReader { geometry in
            if let result = model.result, let frame = model.frame {
                let width = max(20, geometry.size.width - 32)
                let height = max(20, geometry.size.height - 32)
                let aspect = result.b.aspect
                switch model.mode {
                case .boxes:
                    let size = fitted(width: (width - 12) / 2, height: height - 23, aspect: aspect)
                    HStack(spacing: 12) {
                        sidePane(.a, available: frame.a != nil, size: size, comparison: frame)
                        sidePane(.b, available: frame.b != nil, size: size, comparison: frame)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .heat:
                    let size = fitted(width: width, height: height, aspect: aspect)
                    let side: Side = frame.b == nil ? .a : .b
                    ZStack(alignment: .topLeading) {
                        pane(side, available: true, size: size)
                        if let heat = frame.heat, let kind = model.currentChange, kind == .visual || kind == .subtitle {
                            DifferenceOverlay(heat: heat, threshold: model.sensitivity.threshold, mask: model.activeMask, tone: Palette.night.change(kind), heatmap: true)
                                .frame(width: size.width, height: size.height)
                                .allowsHitTesting(false)
                        }
                        if let kind = model.currentChange, kind == .added || kind == .removed {
                            badge(kind.title, tone: Palette.night.change(kind)).padding(8)
                        }
                    }
                    .overlay { ignoreOverlay(size, available: true) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .wipe:
                    let size = fitted(width: width, height: height, aspect: aspect)
                    wipePane(frame, size: size).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ab:
                    let size = fitted(width: width, height: height, aspect: aspect)
                    let side = model.abSide
                    ZStack(alignment: .topLeading) {
                        pane(side, available: side == .a ? frame.a != nil : frame.b != nil, size: size)
                        badge("版本 \(side.rawValue)", tone: side == .a ? Palette.night.a : Palette.night.b).padding(8)
                    }
                    .overlay { ignoreOverlay(size, available: side == .a ? frame.a != nil : frame.b != nil) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(palette.viewport)
        .overlay {
            if model.positioning {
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

    private func sidePane(_ side: Side, available: Bool, size: CGSize, comparison: DiffFrame) -> some View {
        let kind = model.currentChange
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("版本 \(side.rawValue)").foregroundStyle(side == .a ? palette.a : palette.b)
                Spacer()
                if kind == .flash, side == .a ? comparison.flashA : comparison.flashB {
                    Text(ChangeKind.flash.title).foregroundStyle(palette.flash)
                } else if let kind, kind == .added || kind == .removed, available {
                    Text(kind.title).foregroundStyle(palette.change(kind))
                }
            }
            .font(.system(size: 11, weight: .semibold))
            ZStack {
                pane(side, available: available, size: size)
                if available, let heat = comparison.heat, let kind, kind == .visual || kind == .subtitle {
                    DifferenceOverlay(heat: heat, threshold: model.sensitivity.threshold, mask: model.activeMask, tone: Palette.night.change(kind), heatmap: false)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay { ignoreOverlay(size, available: available) }
        }
        .frame(width: size.width)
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
                    Text("版本 \(side.rawValue) 无对应画面").font(.system(size: 11))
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

    private func wipePane(_ frame: DiffFrame, size: CGSize) -> some View {
        let x = size.width * model.wipe
        return ZStack(alignment: .topLeading) {
            pane(.b, available: frame.b != nil, size: size)
            pane(.a, available: frame.a != nil, size: size)
                .mask(alignment: .leading) { Rectangle().frame(width: x) }
            HStack {
                badge("A", tone: Palette.night.a)
                Spacer()
                badge("B", tone: Palette.night.b)
            }.padding(8)
            Rectangle().fill(.white.opacity(0.91)).frame(width: 1, height: size.height)
                .offset(x: x)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.night.background)
                .frame(width: 30, height: 24)
                .background(.white, in: Capsule())
                .position(x: x, y: size.height / 2)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged {
            model.wipe = min(1, max(0, $0.location.x / size.width))
        }, including: model.drawingIgnoreRegion ? .none : .all)
        .overlay { ignoreOverlay(size, available: true) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("分屏位置")
        .accessibilityValue("\(Int(model.wipe * 100))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.wipe = min(1, model.wipe + 0.05)
            case .decrement: model.wipe = max(0, model.wipe - 0.05)
            @unknown default: break
            }
        }
    }

    private func ignoreOverlay(_ size: CGSize, available: Bool) -> some View {
        IgnoreRegionOverlay(size: size, regions: model.ignoredRegions,
                            drawing: model.drawingIgnoreRegion && available,
                            onAdd: model.addIgnoredRegion)
    }

}

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.video.player = player
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {
        if view.video.player !== player { view.video.player = player }
    }

    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.video.player = nil
    }
}

private final class PlayerView: NSView {
    let video = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        video.videoGravity = .resize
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
    let mask: DifferenceMask
    let tone: Color
    let heatmap: Bool
    private let columns = DiffResult.gridWidth
    private let rows = DiffResult.gridHeight

    var body: some View {
        Canvas { context, size in
            let width = size.width / CGFloat(columns)
            let height = size.height / CGFloat(rows)
            let cells = mask.visibleHeat(heat)
            if heatmap {
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.32)))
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
                    context.stroke(path, with: .color(tone), lineWidth: 2)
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
