import Foundation
import agtermCore

/// NativeEvents is agterm-win's `events.read` history, the `ControlEventRing` a Mac app and agterm-server keep. A store's
/// events arrive through `sink(window:)`, stamped with that window and bursts of `tree.changed` folded into one. The
/// local sessions' agent status lives in the shell's runtime, not the store, so `sync` reports its changes.
@MainActor
public final class NativeEvents {
    // a local session's agent status lives in the shell's runtime, not the store; `sync` owns that kind there
    private static let runtimeKinds: Set<ControlEventKind> = [.status]

    public let ring: ControlEventRing
    private var treeDebouncers: [UUID: Debouncer] = [:]
    private var recording = false
    // each local window's sessions' last reported status
    private var indicators: [UUID: [UUID: AgentIndicator]] = [:]
    /// localWindows are the local windows' ids, whose status `sync` reports from the runtime rather than the store.
    public var localWindows: Set<UUID> = [LocalWindow.id]
    /// onEvent sees every event recorded, after the ring holds it: `hooks.conf`'s scheduler, as a Mac's
    /// `WindowLibrary.onControlEvent` feeds it.
    public var onEvent: ((ControlEvent) -> Void)?

    public init(ring: ControlEventRing = ControlEventRing()) {
        self.ring = ring
    }

    /// sink is the event sink of `window`'s store. Nothing is recorded before `launched`, so loading the saved tree
    /// reports nothing, as a Mac's bootstrap does not.
    public func sink(window: UUID) -> (ControlEventDraft) -> Void {
        { [weak self] draft in self?.receive(draft, window: window) }
    }

    func receive(_ draft: ControlEventDraft, window: UUID) {
        guard recording else { return }
        if localWindows.contains(window), Self.runtimeKinds.contains(draft.kind) { return }
        guard draft.kind != .treeChanged else {
            let debouncer = treeDebouncers[window] ?? Debouncer()
            treeDebouncers[window] = debouncer
            debouncer.schedule(after: 0.1) { [weak self] in
                self?.record(ControlEventDraft(kind: .treeChanged, window: window.uuidString))
            }
            return
        }
        record(ControlEventDraft(kind: draft.kind, window: window.uuidString, workspace: draft.workspace,
                                 session: draft.session, payload: draft.payload))
    }

    private func record(_ draft: ControlEventDraft) {
        let event = ring.append(draft)
        onEvent?(event)
    }

    /// launched records `app.launched` once the control socket answers, and starts recording.
    public func launched() {
        guard !recording else { return }
        recording = true
        record(ControlEventDraft(kind: .appLaunched))
    }

    /// sync compares each of `window`'s local sessions' agent status with the last call's and records `status` for one
    /// that changed. A session new to it or gone from it records nothing, nor does a restored completion, which a Mac
    /// announces only as the tree change its store already emitted, so its hooks do not run for that turn again.
    public func sync(_ sessions: [(id: UUID, name: String, indicator: AgentIndicator)], store: AppStore, window: UUID = LocalWindow.id) {
        let previous = indicators[window] ?? [:]
        indicators[window] = Dictionary(sessions.map { ($0.id, $0.indicator) }) { first, _ in first }
        guard recording else { return }
        for session in sessions {
            guard let before = previous[session.id], before != session.indicator,
                  store.session(withID: session.id)?.showsRestoredStatus != true else { continue }
            let indicator = session.indicator
            record(ControlEventDraft(kind: .status, window: window.uuidString,
                                     workspace: store.workspace(forSession: session.id)?.id.uuidString, session: session.id.uuidString,
                                     payload: ControlEventPayload(name: session.name, status: indicator.status.rawValue,
                                                                  pane: indicator.statusPane?.rawValue, blink: indicator.blink,
                                                                  color: indicator.color, shape: indicator.shape?.rawValue,
                                                                  previous: before.status.rawValue)))
        }
    }

    /// read answers `events.read`, a pending `tree.changed` recorded first so a reader never misses it.
    public func read(_ options: ControlEventReadOptions) -> ControlResponse {
        for debouncer in treeDebouncers.values { debouncer.flush() }
        return ring.readResponse(options)
    }
}
