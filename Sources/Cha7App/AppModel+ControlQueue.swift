// The controls that did not go out: a reaction, an edit, a delete.
//
// The web client keeps them in its outbox beside the messages
// (`web/src/lib/outbox.ts`, the `ctrl` entries): each one has its own key
// (`ctrl:<id>`) and its own envelope, and `queueControl` and `flushOutbox`
// (`chats.svelte.ts`) put them on the wire. Three rules come from there and
// are kept here:
//
//   - a control that did not go stays queued, with its state, and the ladder
//     that brings the messages back brings it back too;
//   - a new control of the same kind about the same message replaces the one
//     that is waiting (`replacesQueued`): one reaction goes out, with the
//     last choice;
//   - it travels with its own envelope — its own id and its own clock — so a
//     retry is the same envelope and the other side drops the copy it has.
//
// The queue is a row in the kv table, like the group's payloads
// (`AppModel+Groups`): it survives a quit the way the web's does. The rows
// of the messages are the queue of the messages (`AppModel+Outbox`); a
// control has no row of its own, and it does not touch the row of the
// message it speaks about: the web does not change a message's status for a
// control either.

import Foundation
import ObjectiveC
import Cha7Core

/// One control waiting to go out.
struct QueuedControl: Sendable, Equatable {
    /// Where it stands: `sending` while it waits for its turn, `failed`
    /// when it stopped. The same two the rows of the messages have.
    enum State: String, Sendable, Equatable {
        case sending, failed
    }
    /// The chat it goes to.
    var peer: String
    /// The envelope's own id (the web's `ctrl:<id>`): a retry is the same
    /// envelope, and the other side drops the copy it already has.
    var id: String
    /// The envelope's clock: when the control was made, not when it goes out.
    var ts: Double
    /// What it says.
    var payload: Payload
    /// Where it stands.
    var state: State
    /// The message it waits for, when it waits for one: the control goes out
    /// right behind that message (the web's `after`).
    var after: String?
}

/// What is waiting, and the bookkeeping of the flushes.
@MainActor
final class ControlQueueState {
    /// The controls of this model, oldest first: the order they go out in.
    var controls: [QueuedControl] = []
    /// Whether the queue has been read from the disk yet.
    var loaded = false
    /// The read of the disk that is running: one at a time, or two of them
    /// would fight over the same list.
    var reading: Task<Void, Never>?
    /// The writes of the queue, one after the other (the web's `pendingSave`
    /// has the same shape).
    var save: Task<Void, Never>?
    /// The chats with a flush running.
    var flushing: Set<String> = []
    /// Chats someone asked to flush while that chat's flush was running.
    var again: Set<String> = []
}

@MainActor
extension AppModel {
    /// This model's control queue.
    var controlQueue: ControlQueueState {
        if let held = objc_getAssociatedObject(self, &controlQueueStateKey) as? ControlQueueState { return held }
        let fresh = ControlQueueState()
        objc_setAssociatedObject(self, &controlQueueStateKey, fresh, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return fresh
    }

    /// The kv row the queue lives in.
    static let controlQueueKey = "controlQueue"

    // MARK: - Putting one in the queue

    /// A control goes into the queue and is tried at once (the web's
    /// `queueControl`).
    ///
    /// `after`: the message the control waits for, when it has to go out
    /// right behind one (a reaction to a message of mine that has not gone
    /// out yet).
    ///
    /// true: it went out. false: it is queued, and the ladder will try it
    /// again. The caller has nothing to do about it either way, which is why
    /// the old `sendControl` answered the same way.
    @discardableResult
    func queueControl(to peer: String, payload: Payload, after: String? = nil) async -> Bool {
        guard driver != nil else { return false }
        await restoreControls()
        let control = QueuedControl(peer: peer,
                                    id: Base64URL.encode(cha7RandomBytes(16)),
                                    ts: DeviceClock.now(),
                                    payload: payload,
                                    state: .sending,
                                    after: after)
        // A new control of the same kind about the same message makes the
        // older one pointless: one reaction goes out, with the last choice
        // (the web's `replacesQueued`).
        controlQueue.controls.removeAll {
            $0.peer == peer && ControlQueue.replacesQueued(payload, $0.payload)
        }
        controlQueue.controls.append(control)
        saveControls()
        await flushControls(peer: peer)
        // It is not in the queue any more: it went out.
        return !controlQueue.controls.contains { $0.id == control.id }
    }

    // MARK: - The queue on the disk

    /// The queue that was on the disk when the app was closed comes back.
    ///
    /// The web's queue is a list in IndexedDB that outlives the page; here it
    /// is a row in the kv table, and this is where it is read back (the
    /// group's payloads are read back the same way).
    func restoreControls() async {
        let state = controlQueue
        guard !state.loaded else { return }
        guard let store else { return }
        // One read at a time: the second one waits for the first, so the
        // queue is not filled twice.
        if let reading = state.reading {
            await reading.value
            return
        }
        let task = Task { @MainActor in
            state.controls = await AppModel.controlsOnDisk(store: store)
            state.loaded = true
            state.reading = nil
        }
        state.reading = task
        await task.value
    }

    /// The queue, as it is on the disk.
    private static func controlsOnDisk(store: Store) async -> [QueuedControl] {
        guard let row = await store.get(AppModel.controlQueueKey),
              case .array(let items) = row else { return [] }
        return items.compactMap { item in
            guard let peer = item["peer"]?.stringValue,
                  let id = item["id"]?.stringValue,
                  let ts = item["ts"]?.numberValue,
                  let text = item["payload"]?.stringValue,
                  let payload = Payload.decode(json: text).payload else { return nil }
            let state = QueuedControl.State(rawValue: item["state"]?.stringValue ?? "sending") ?? .sending
            return QueuedControl(peer: peer, id: id, ts: ts, payload: payload,
                                 state: state, after: item["after"]?.stringValue)
        }
    }

    /// The queue, written back.
    ///
    /// The writes go one after the other, and each one writes what the queue
    /// is at that moment: two writes that finished out of order would leave
    /// a queue that is not the one (the web's `pendingSave`).
    private func saveControls() {
        guard let store else { return }
        let state = controlQueue
        let previous = state.save
        state.save = Task { @MainActor in
            _ = await previous?.value
            let controls = state.controls
            if controls.isEmpty {
                await store.del(AppModel.controlQueueKey)
                return
            }
            await store.set(AppModel.controlQueueKey, .array(controls.map { control in
                .object([("peer", .string(control.peer)),
                         ("id", .string(control.id)),
                         ("ts", .number(control.ts)),
                         ("payload", .string(control.payload.jsonString())),
                         ("state", .string(control.state.rawValue)),
                         ("after", control.after.map { JSONValue.string($0) } ?? .null)])
            }))
        }
    }

    // MARK: - Sending them

    /// One chat's controls go out, oldest first (the web's `flushOutbox` for
    /// the controls of one inbox).
    ///
    /// A control that waits for a message waits here too: it does not go out
    /// before the message it belongs to, and it goes right behind it (the
    /// web's `prepareOutbox`: the copy of a message that has not gone out
    /// yet keeps waiting).
    func flushControls(peer: String) async {
        guard driver != nil else { return }
        let state = controlQueue
        if state.flushing.contains(peer) {
            state.again.insert(peer)
            return
        }
        state.flushing.insert(peer)
        defer { state.flushing.remove(peer) }
        repeat {
            state.again.remove(peer)
            await flushControlsOnce(peer: peer)
        } while state.again.contains(peer)
    }

    /// The controls of one chat, one at a time.
    ///
    /// The ones that go are taken off the queue, the ones that may go away
    /// stay (the ladder comes back for them), and the ones that cannot go
    /// stay too, with their state: they wait for the chat's own retry.
    private func flushControlsOnce(peer: String) async {
        let waiting = controlQueue.controls.filter { $0.peer == peer }
        guard !waiting.isEmpty else { return }
        // What is left of this chat's controls. One that is not in here went
        // out.
        var left: [String: QueuedControl] = [:]
        for control in waiting { left[control.id] = control }
        var failed = false
        for control in waiting {
            // A control that waits for a message waits for it to go out.
            if let after = control.after {
                guard let store, let row = try? store.message(peer: peer, id: after) else {
                    left[control.id] = nil    // the message is gone: nothing to say about it
                    continue
                }
                if row.deleted {
                    left[control.id] = nil
                    continue
                }
                if AppModel.isQueued(row) { continue }    // it waits for its message
            }
            // Its own envelope: the id and the clock it was queued with, so a
            // retry is the same envelope (the web's `ctrl` entry).
            let error = await sendWithReceipts(to: peer, id: control.id, ts: control.ts,
                                                payload: control.payload)
            if let error {
                NSLog("cha7: control not sent (%d, retry %@): %@", error.status,
                      error.retry ? "yes" : "no", error.message)
                errorText = error.message
                if error.retry {
                    // It may go away: the control stays queued and the ladder
                    // tries it again.
                    failed = true
                    break    // the rest of this chat waits too
                }
                // It cannot go away: the control stops, with its state, and
                // the chat's own retry brings it back.
                var stopped = control
                stopped.state = .failed
                left[control.id] = stopped
                continue
            }
            // It went: it is not left, and the queue drops it.
            left[control.id] = nil
        }
        // The queue, rebuilt: the controls that wait keep their place, and
        // the ones that went are gone.
        controlQueue.controls = controlQueue.controls.compactMap { control -> QueuedControl? in
            guard control.peer == peer else { return control }
            return left[control.id]
        }
        saveControls()
        if failed { armOutboxRetry() }
    }
}

/// The associated object's key.
@MainActor private var controlQueueStateKey: UInt8 = 0
