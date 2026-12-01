import AppKit
import SwiftUI

enum TimelineWheelAction {
    case zoom(amount: Double, anchor: Double)
    case pan(fraction: Double)
    case step(frames: Int)
}

struct TimelineWheel: NSViewRepresentable {
    let onAction: (TimelineWheelAction) -> Void

    func makeNSView(context: Context) -> TimelineWheelView {
        let view = TimelineWheelView()
        view.onAction = onAction
        return view
    }

    func updateNSView(_ view: TimelineWheelView, context: Context) {
        view.onAction = onAction
    }
}

final class TimelineWheelView: NSView {
    var onAction: ((TimelineWheelAction) -> Void)?
    private var monitor: Any?
    private var stepRemainder = 0.0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, bounds.width > 0,
              event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else {
            stepRemainder = 0
            return false
        }
        let precise = event.hasPreciseScrollingDeltas
        let horizontal = precise ? event.scrollingDeltaX : event.deltaX
        let vertical = precise ? event.scrollingDeltaY : event.deltaY
        let momentum = !event.momentumPhase.isEmpty

        if event.modifierFlags.contains(.option) {
            guard !momentum else { return true }
            if event.phase.contains(.began) { stepRemainder = 0 }
            let delta = abs(vertical) >= abs(horizontal) ? vertical : horizontal
            if precise {
                stepRemainder -= delta / 12
                let frames = Int(stepRemainder.rounded(.towardZero))
                stepRemainder -= Double(frames)
                if frames != 0 { onAction?(.step(frames: frames)) }
            } else if delta != 0 {
                let frames = max(1, Int(abs(delta).rounded()))
                onAction?(.step(frames: delta > 0 ? -frames : frames))
            }
            if !event.phase.intersection([.ended, .cancelled]).isEmpty { stepRemainder = 0 }
            return true
        }

        stepRemainder = 0
        if event.modifierFlags.contains(.shift) || abs(horizontal) > abs(vertical) {
            let delta = abs(horizontal) > abs(vertical) ? horizontal : vertical
            onAction?(.pan(fraction: precise ? -delta / bounds.width : -delta * 0.10))
        } else if !momentum && vertical != 0 {
            let anchor = (location.x - bounds.minX) / bounds.width
            onAction?(.zoom(amount: vertical * (precise ? 0.012 : 0.25), anchor: anchor))
        }
        return true
    }
}
