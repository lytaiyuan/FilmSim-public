import Foundation

/// Foreground system panels make a scene inactive without backgrounding it.
/// Keep the displayed frame and in-flight preview across that interruption.
struct MobileSceneLifecycle {
    enum Phase: String { case active, inactive, background }
    enum Action: Equatable { case flushEdits, releasePreview, restorePreview }
    private(set) var phase: Phase = .active
    private var releasedForBackground = false

    mutating func transition(to next: Phase, needsPreview: Bool) -> [Action] {
        let previous = phase
        phase = next
        switch next {
        case .inactive:
            return []
        case .background:
            guard !releasedForBackground else { return [] }
            releasedForBackground = true
            return [.flushEdits, .releasePreview]
        case .active:
            releasedForBackground = false
            guard previous != .active, needsPreview else { return [] }
            return [.restorePreview]
        }
    }
}
