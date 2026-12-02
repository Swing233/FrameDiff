import SwiftUI

struct AudioMonitorSwitch: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Binding var source: AudioSource

    private let segmentWidth: CGFloat = 28
    private let segmentHeight: CGFloat = 23
    private let inset: CGFloat = 2

    var body: some View {
        let options = AudioSource.allCases
        let selectedIndex = options.firstIndex(of: source) ?? 0
        let palette = Palette(colorScheme)
        HStack(spacing: 0) {
            ForEach(options) { option in
                Button { source = option } label: {
                    Image(systemName: option == .muted ? "speaker.slash" : "speaker.wave.2")
                        .scaleEffect(x: option == .a ? -1 : 1, y: 1)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(source == option ? palette.accent : palette.secondary)
                        .frame(width: segmentWidth, height: segmentHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(source == option ? .isSelected : [])
                .help(option == .muted ? option.title : "监听\(option.title)音频")
            }
        }
        .background(alignment: .leading) {
            Capsule().fill(palette.accent.opacity(0.19))
                .frame(width: segmentWidth, height: segmentHeight)
                .offset(x: CGFloat(selectedIndex) * segmentWidth)
                .animation(.easeOut(duration: 0.14), value: selectedIndex)
        }
        .padding(inset)
        .background(palette.raised, in: Capsule())
        .overlay { Capsule().strokeBorder(palette.line).allowsHitTesting(false) }
        .contentShape(Capsule())
        .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { value in
            guard isEnabled else { return }
            let index = min(options.count - 1, max(0, Int((value.location.x - inset) / segmentWidth)))
            if source != options[index] { source = options[index] }
        })
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.55)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("监听音频")
    }
}
