import Foundation

/// Foreground admission for GPU submissions.
///
/// Apple requires an app to stop submitting Metal work once it leaves the
/// foreground; a submission after that point fails with an IOGPU
/// `BackgroundExecutionNotPermitted` callback and the export dies with a
/// message that names the driver rather than the scene transition. The gate is
/// the app's own answer to that: the scene modifier closes it on `.inactive`
/// (earlier than `.background`, which is when the driver starts refusing), the
/// renderer and the post-processor consult it immediately before every commit,
/// and the engine's own gate refuses the next submission even while a render
/// is already running on the render thread.
///
/// It is deliberately a small locked value rather than actor state: the scene
/// phase arrives on the main actor while the renderer is inside a synchronous
/// render on its own actor, so an `await` to deliver it would be too late by
/// construction. `apply` is the engine hook the renderer installs; leaving it
/// out keeps the state machine usable in a Foundation-only regression.
final class MobileGPUSubmissionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var foreground = true
    private var engine: OpaquePointer?
    private let apply: @Sendable (OpaquePointer, Bool) -> Void

    init(apply: @escaping @Sendable (OpaquePointer, Bool) -> Void = { _, _ in }) {
        self.apply = apply
    }

    var isForeground: Bool {
        lock.lock(); defer { lock.unlock() }
        return foreground
    }

    /// Binds the engine whose own submit gate follows this state. Called by
    /// the renderer when it creates an engine and with nil before it destroys
    /// one, so the gate never holds a retired handle.
    func adopt(_ newEngine: OpaquePointer?) {
        lock.lock()
        engine = newEngine
        let allowed = foreground
        if let newEngine { apply(newEngine, allowed) }
        lock.unlock()
    }

    /// Publishes the scene phase. Idempotent: the repeated `.inactive` events
    /// an iOS app gets while a system panel is up cost one lock and no engine
    /// call beyond the first.
    func update(foreground next: Bool) {
        lock.lock()
        let changed = foreground != next
        foreground = next
        if changed, let engine { apply(engine, next) }
        lock.unlock()
    }

    /// Throws where the caller is about to start GPU work. `CancellationError`
    /// is the right shape: the work was not rejected, it was overtaken by the
    /// scene, and every caller of this gate already unwinds on cancellation.
    func requireForeground() throws {
        if !isForeground { throw CancellationError() }
    }
}
