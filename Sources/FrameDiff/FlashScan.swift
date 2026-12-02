import Combine
import Foundation
import FrameDiffCore

@MainActor
final class FlashScan: ObservableObject {
    enum State {
        case idle
        case scanning(Double)
        case cancelled
        case failed(String)
        case finished(FlashScanResult)
    }

    @Published private(set) var state: State = .idle
    private(set) var runID = UUID()
    private var worker: Task<FlashScanResult, Error>?

    func startIfIdle(_ url: URL) {
        if case .idle = state { start(url, priority: .userInitiated) }
    }

    func start(_ url: URL, priority: TaskPriority) {
        worker?.cancel()
        let id = UUID()
        runID = id
        state = .scanning(0)
        let worker = Task.detached(priority: priority) { [weak self] in
            try await FlashDetector.scanVideo(url) { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.runID == id, case .scanning(let previous) = self.state,
                          fraction - previous >= 0.01 else { return }
                    self.state = .scanning(fraction)
                }
            }
        }
        self.worker = worker
        Task(priority: priority) { [weak self] in
            let outcome = await worker.result
            guard let self, self.runID == id else { return }
            self.worker = nil
            switch outcome {
            case .success(let result): self.state = .finished(result)
            case .failure(let error): self.state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        reset()
        state = .cancelled
    }

    func reset() {
        worker?.cancel()
        worker = nil
        runID = UUID()
        state = .idle
    }

    deinit { worker?.cancel() }
}
