import AppKit
import FrameDiffCore
import SwiftUI

// Use the property wrapper directly so SwiftUI macro plugins are optional.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct FrameDiffApp: App {
    @NSApplicationDelegateAdaptor(ReviewAppDelegate.self) private var delegate
    @AppStorage("reviewAppearance") private var appearance: ReviewAppearance = .system
    @StateObject private var updates = UpdateChecker()

    var body: some Scene {
        Window("FrameDiff", id: "review") {
            ReviewWorkspace(model: delegate.model, appearance: $appearance)
                .frame(minWidth: 1020, minHeight: 700)
                .preferredColorScheme(appearance.colorScheme)
                .alert("FrameDiff 更新", isPresented: Binding(
                    get: { updates.notice != nil },
                    set: { if !$0 { updates.notice = nil } }
                ), presenting: updates.notice) { notice in
                    if let download = notice.download {
                        Button("下载新版") { NSWorkspace.shared.open(download) }
                    }
                    Button("打开发布页") { NSWorkspace.shared.open(UpdateChecker.releasePage) }
                    Button("关闭", role: .cancel) {}
                } message: { notice in
                    Text(notice.message)
                }
        }
        .defaultSize(width: 1240, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { ReviewCommands(model: delegate.model, updates: updates) }
    }
}

@MainActor
final class ReviewAppDelegate: NSObject, NSApplicationDelegate {
    let model = ReviewModel()

    func application(_ application: NSApplication, open urls: [URL]) {
        model.load(urls)
    }
}

private struct ReviewCommands: Commands {
    @ObservedObject var model: ReviewModel
    @ObservedObject var updates: UpdateChecker

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(updates.checking ? "正在检查更新…" : "检查更新…") {
                Task { await updates.check() }
            }
            .disabled(updates.checking)
        }
        CommandGroup(replacing: .newItem) {
            Button("导入视频…") { model.choose() }
                .keyboardShortcut("o")
        }
        CommandMenu("审查") {
            Button("播放 / 暂停") { model.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.ready)
            Button("上一帧") { model.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!model.ready)
            Button("下一帧") { model.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!model.ready)
            Divider()
            Button("上一个差异") { model.jumpChange(-1) }
                .keyboardShortcut("[", modifiers: [])
                .disabled(model.spans.isEmpty)
            Button("下一个差异") { model.jumpChange(1) }
                .keyboardShortcut("]", modifiers: [])
                .disabled(model.spans.isEmpty)
            Button("切换 A/B 画面") {
                model.mode = .ab
                model.abSide = model.abSide == .a ? .b : .a
            }
            .keyboardShortcut("v", modifiers: [])
            .disabled(!model.ready)
        }
    }
}

enum ReviewAppearance: String, CaseIterable, Identifiable {
    case system, day, night

    var id: Self { self }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .day: .light
        case .night: .dark
        }
    }
    var title: String {
        switch self {
        case .system: "跟随 macOS"
        case .day: "日间模式"
        case .night: "夜间模式"
        }
    }
    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .day: "sun.max"
        case .night: "moon.stars"
        }
    }
}

struct Palette {
    let background, panel, raised, line: Color
    let ink, secondary, dim, accent, viewport: Color
    let a, b, visual, added, removed, subtitle: Color

    init(_ scheme: ColorScheme) {
        self = scheme == .dark ? Self.night : Self.day
    }

    private init(
        background: UInt32, panel: UInt32, raised: UInt32, line: UInt32,
        ink: UInt32, secondary: UInt32, dim: UInt32, accent: UInt32, viewport: UInt32,
        a: UInt32, b: UInt32, visual: UInt32, added: UInt32, removed: UInt32, subtitle: UInt32
    ) {
        self.background = Self.color(background)
        self.panel = Self.color(panel)
        self.raised = Self.color(raised)
        self.line = Self.color(line)
        self.ink = Self.color(ink)
        self.secondary = Self.color(secondary)
        self.dim = Self.color(dim)
        self.accent = Self.color(accent)
        self.viewport = Self.color(viewport)
        self.a = Self.color(a)
        self.b = Self.color(b)
        self.visual = Self.color(visual)
        self.added = Self.color(added)
        self.removed = Self.color(removed)
        self.subtitle = Self.color(subtitle)
    }

    static let night = Palette(
        background: 0x111318, panel: 0x171a22, raised: 0x1f232c, line: 0x2c303b,
        ink: 0xebeff7, secondary: 0xa7b3ca, dim: 0x8492ab, accent: 0x9ba9ff, viewport: 0x0b0d11,
        a: 0x6cc4f9, b: 0xb7a0ff, visual: 0xff6d6d, added: 0x4dcba7, removed: 0xfaab58, subtitle: 0xcf9cff
    )

    private static let day = Palette(
        background: 0xf0f2f7, panel: 0xfafbfd, raised: 0xe6eaf3, line: 0xcfd6e3,
        ink: 0x20283b, secondary: 0x4f5c73, dim: 0x626e83, accent: 0x4356bc, viewport: 0xe9edf5,
        a: 0x176995, b: 0x6345ad, visual: 0xb6323f, added: 0x1a775e, removed: 0x9e510b, subtitle: 0x7d43b0
    )

    private static func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    func change(_ kind: ChangeKind) -> Color {
        switch kind {
        case .visual: visual
        case .added: added
        case .removed: removed
        case .subtitle: subtitle
        }
    }
}

struct ToolButtonStyle: ButtonStyle {
    var active = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme
    private var palette: Palette { Palette(colorScheme) }
    @ViewState private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: active ? .semibold : .medium))
            .foregroundStyle(enabled ? (active ? palette.accent : palette.ink) : palette.dim.opacity(0.55))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(active ? palette.accent.opacity(0.14) : (hovering ? palette.raised : .clear))
            }
            .opacity(configuration.isPressed ? 0.55 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
