// The passkey backup, in the app.
//
// The web client's lib/passkey.ts is the authority: a passkey is a secret
// that a password manager keeps and gives back when the person asks (the web
// asks the browser's passkey for it, with the PRF extension). On this Mac the
// password manager is the system's Keychain: the secret lives there, behind
// the finger, and only this Mac has it unless the iCloud Keychain can carry
// it (the app measures that, it does not assume it: a passkey that stays on
// this device is not a backup, and the app says so).
//
// The flows are the web's, one for one:
//   savePasskeyBackup()    a passkey is made and the account's data goes up
//   passkeyRows()          the saved passkeys, as the server has them
//   checkPasskey(_:)       the whole restore, tried, writing nothing
//   removePasskey(_:)      the passkey goes away, here and at the server
//   restoreWithPasskey()   the account comes back on a device with nothing
//   refreshPasskeyBackup() the data is kept fresh (at most once a day)
//
// What this device remembers is the web's PasskeyState, in the store's
// "passkeyBackup" row. The server only ever holds ciphertext.

import Foundation
import Cha7Core

/// A saved passkey, as the settings screen shows it: the id of the wrap,
/// when the server stored it, and the label it opens with (nil when it does
/// not open: it was sealed by another account).
struct PasskeyRow: Identifiable, Sendable, Equatable {
    var id: String
    var at: Double
    var meta: PkMeta?
}

extension AppModel {
    // MARK: - The vault

    /// Where this device keeps its passkeys: the system's Keychain, behind
    /// the same finger the seed has.
    static func passkeyVault() -> PasskeyVault {
        KeychainPasskeyVault(gate: BiometricGate())
    }

    /// The server's host: the address a passkey belongs to (the web's
    /// location.hostname).
    private var passkeyHost: String {
        URL(string: origin)?.host ?? origin
    }

    // MARK: - The state this device remembers

    /// The passkey backup's state, as this device remembers it. nil when
    /// there is no passkey backup here.
    func passkeyState() async -> PasskeyState? {
        guard let store else { return nil }
        return PasskeyState.load(await store.get("passkeyBackup"))
    }

    private func savePasskeyState(_ state: PasskeyState) async {
        guard let store else { return }
        await store.set("passkeyBackup", state.json())
    }

    /// The account's keys changed: the data at the server is refreshed at
    /// the next chance (the web's `passkeyStale`).
    func passkeyStale() async {
        guard let state = await passkeyState() else { return }
        await savePasskeyState(PasskeyState.stale(state) ?? state)
    }

    // MARK: - The data blob

    /// The account's data blob: the account (without its seed), its chain,
    /// the chats, the open invites and the members' names. Never the
    /// messages.
    private func passkeyData() async throws -> (json: String, hash: String) {
        guard let store else { throw PasskeyFailure(status: 0, message: "The app is not ready yet.") }
        let row = await store.get("identity") ?? .object([])
        guard let fs = await store.get("fs"), let chain = PasskeyPayload.unpackChain(fs) else {
            throw PasskeyFailure(status: 0,
                                 message: "This device has no keys yet. Open cha7 on your other device once, then try again.")
        }
        let identity = PasskeyIdentity(
            name: row["name"]?.stringValue ?? myName,
            cert: row["cert"]?.stringValue ?? "",
            admin: row["admin"]?.boolValue == true,
            created: row["created"]?.numberValue ?? Date().millisSinceEpoch)
        let chats = (try? store.chatList()) ?? []
        let json = PasskeyPayload.makeJSON(identity: identity, chain: chain, contacts: chats,
                                           invites: await backupInvites(), labels: await passkeyLabels())
        return (json, PasskeyBackup.dataHash(json: json))
    }

    /// The names the admin gave the members (the web's MEMBER_LABELS_KEY):
    /// they are on the admin's devices only.
    private func passkeyLabels() async -> [String: String] {
        guard let store else { return [:] }
        guard let pairs = await store.get("memberLabels")?.object else { return [:] }
        var out: [String: String] = [:]
        for (key, value) in pairs {
            if let name = value.stringValue { out[key] = name }
        }
        return out
    }

    // MARK: - Saving

    /// Saves a passkey backup.
    ///
    /// The secret is made here, the account's data goes to the server, and
    /// then the whole restore is tried once (fetch, open the wrap, open the
    /// data). Only if that works does the backup count. If anything fails
    /// after the passkey was made, the wrap is removed again and the passkey
    /// with it.
    @discardableResult
    func savePasskeyBackup() async throws -> PasskeyState {
        guard let identity, let net else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        let vault = Self.passkeyVault()
        // A passkey that stays on this Mac is not a backup: the web refuses
        // those, and says so.
        guard vault.canSyncToICloud else {
            throw PasskeyFailure(status: 0, message: PasskeyStore.deviceOnly)
        }
        let record = try vault.save(label: "Saved on this Mac", host: passkeyHost)
        let prf = try await vault.secret(for: record)
        var made: (id: String, wrap: String)?
        do {
            let wrap = try PasskeyBackup.makeWrap(prf: prf, seed: identity.seed)
            made = (wrap.id, wrap.wrap)
            let meta = try PasskeyBackup.sealMeta(seed: identity.seed, id: wrap.id,
                                                   meta: PkMeta(label: record.label, host: record.host,
                                                                cred: record.cred, created: record.created))
            let data = try await passkeyData()
            var known = 0
            var mine = data.hash
            do {
                known = try await uploadPasskeyData(seed: identity.seed, json: data.json, first: true)
            } catch let failure as PasskeyFailure where failure.status == 409 {
                // Another device of mine uploaded a moment ago: its copy is
                // there and does as well.
                mine = ""
            }
            try await putPasskey(id: wrap.id, wrap: wrap.wrap, meta: meta)
            guard let got = try await getPasskey(id: wrap.id) else {
                throw PasskeyFailure(status: 0, message: "The server did not keep the backup.")
            }
            try openPasskeyBackup(prf: prf, got: got, pub: identity.publicKeyB64)
            let now = Date().millisSinceEpoch
            let state = PasskeyState(n: known + 1, hash: mine, at: now, seen: now)
            await savePasskeyState(state)
            return state
        } catch {
            // Nothing was saved: the wrap goes, and the passkey with it.
            if let id = made?.id { _ = try? await deletePasskey(id: id) }
            try? vault.delete(record)
            let line = (error as? PasskeyFailure)?.message ?? PasskeyStore.pkLine(error)
            throw PasskeyFailure(status: (error as? PasskeyFailure)?.status ?? 0,
                                 message: line + " Nothing was saved. Delete the cha7 backup item in the Keychain.")
        }
    }

    // MARK: - The list

    /// The saved passkeys, as the server has them, and the state this
    /// device remembers (a passkey saved or removed on another device shows
    /// up here).
    func passkeyRows() async throws -> (rows: [PasskeyRow], state: PasskeyState?) {
        guard let identity, let net else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        let ts = Int64(DeviceClock.now())
        let answer: PkListAnswer
        switch await net.pkList(ApiRequest.pkList(me: identity, ts: ts)) {
        case .success(let got): answer = got
        case .failure(let failure): throw failure
        }
        var rows: [PasskeyRow] = []
        for key in answer.keys {
            rows.append(PasskeyRow(id: key.id, at: key.at,
                                   meta: PasskeyBackup.openMeta(seed: identity.seed, id: key.id, meta: key.meta)))
        }
        guard !rows.isEmpty else {
            await store?.del("passkeyBackup")
            return (rows, nil)
        }
        let old = await passkeyState()
        let state = PasskeyState(n: rows.count, hash: old?.hash ?? "", at: old?.at ?? 0,
                                  seen: old?.seen ?? 0, stale: old?.stale, tried: old?.tried,
                                  error: old?.error)
        await savePasskeyState(state)
        return (rows, state)
    }

    // MARK: - Checking

    /// "Check passkey": the whole restore, tried with this passkey, and
    /// nothing written anywhere. It catches a passkey that was deleted from
    /// the Keychain.
    func checkPasskey(_ row: PasskeyRow) async throws {
        guard let identity else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        let vault = Self.passkeyVault()
        let records = (try? vault.records()) ?? []
        guard let record = records.first(where: { $0.id == row.id }) else {
            throw PasskeyFailure(status: 0, message: PasskeyStore.noOpen)
        }
        let prf = try await vault.secret(for: record)
        guard (try? PasskeyBackup.id(prf: prf)) == row.id else {
            throw PasskeyFailure(status: 0, message: "That is a different passkey. Pick the one this line is for.")
        }
        guard let got = try await getPasskey(id: row.id) else {
            throw PasskeyFailure(status: 0, message: "The server has no backup for this passkey any more.")
        }
        try openPasskeyBackup(prf: prf, got: got, pub: identity.publicKeyB64)
    }

    // MARK: - Removing

    /// Removes a saved passkey at the server and in this Mac's Keychain.
    func removePasskey(_ row: PasskeyRow) async throws {
        try await deletePasskey(id: row.id)
        let vault = Self.passkeyVault()
        if let record = (try? vault.records())?.first(where: { $0.id == row.id }) {
            try? vault.delete(record)
        }
    }

    // MARK: - Restoring

    /// "Restore with passkey" on a device that has no account: the passkeys
    /// this Mac knows about are tried one by one, and the one whose wrap is
    /// at the server brings the account back.
    func restoreWithPasskey() async throws -> PasskeyPayload.Restored {
        let vault = Self.passkeyVault()
        let records = (try? vault.records()) ?? []
        return try await Self.restoreFrom(records: records,
                                          secret: { try await vault.secret(for: $0) },
                                          fetch: { try await self.getPasskey(id: $0) })
    }

    /// The passkey of this Mac whose wrap is at the server: the first one
    /// that opens.
    ///
    /// Pure, so the rules can be checked without a server: `secret` gives the
    /// secret of a passkey (the web's PRF) and `fetch` what the server holds
    /// for an id (the web's `pkGet`, which answers nothing when the id is not
    /// there).
    static func restoreFrom(records: [PasskeyRecord],
                            secret: @Sendable (PasskeyRecord) async throws -> Data,
                            fetch: @Sendable (String) async throws -> PkGetAnswer?) async throws -> PasskeyPayload.Restored {
        guard !records.isEmpty else {
            throw PasskeyFailure(status: 0,
                                 message: "No cha7 backup on this Mac. Use the Mac where you saved it, or a backup file.")
        }
        var last: PasskeyFailure?
        for record in records {
            do {
                let prf = try await secret(record)
                let id = try PasskeyBackup.id(prf: prf)
                guard let got = try await fetch(id) else { continue }
                let wrap = try PasskeyBackup.openWrap(prf: prf, wrap: got.wrap)
                let json = try PasskeyBackup.openData(seed: wrap.seed, pub: wrap.pub, data: got.data)
                return try PasskeyPayload.parse(json: json, seed: wrap.seed)
            } catch let failure as PasskeyFailure {
                last = failure
            } catch {
                last = PasskeyFailure(status: 0, message: PasskeyStore.pkLine(error))
            }
        }
        throw last ?? PasskeyFailure(status: 0,
                                     message: "No cha7 backup on this Mac. Use the Mac where you saved it, or a backup file.")
    }

    /// Puts a restored account onto this device: the account, its chain and
    /// its chats (the web's `applyRestored`).
    @discardableResult
    func applyRestoredPasskey(_ restored: PasskeyPayload.Restored) async throws -> String {
        guard let store else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        // The account goes away first: the passkey is the new account.
        let chats = (try? store.chatList()) ?? []
        let requests = (try? store.requestList()) ?? []
        for c in chats + requests {
            _ = try? store.deleteChat(peer: c.pub)
        }
        await store.del("identity")
        await store.del("pendingSeed")
        await store.del("fs")
        await store.del("fsAsk")
        await store.del("myInvites")
        await store.del("memberLabels")
        try store.db.run("DELETE FROM seen")

        // The chain: it never comes without its rotating keys.
        await store.set("fs", .object([
            ("e", .number(Double(restored.chain.epoch))),
            ("ck", .string(Base64URL.encode(restored.chain.chainKey))),
            ("ok", .bool(true)),
        ]))

        // The seed goes to the Keychain, where the app looks for it.
        await Account.adopt(store: store, seeds: AppModel.seeds, seed: restored.seed,
                            name: restored.identity.name, cert: restored.identity.cert,
                            admin: restored.identity.admin, created: restored.identity.created)

        for c in restored.contacts + restored.groups { _ = try? store.save(c) }
        if !restored.invites.isEmpty {
            let pairs = restored.invites.map { ($0.key, JSONValue.number($0.value)) }
            await store.set("myInvites", .object(pairs))
        }
        if !restored.labels.isEmpty {
            let pairs = restored.labels.map { ($0.key, JSONValue.string($0.value)) }
            await store.set("memberLabels", .object(pairs))
        }

        // This device was just restored from a passkey: it knows there is
        // one, and refreshes the data soon (the web's `passkeyRestored`).
        await savePasskeyState(PasskeyState.restored())
        needsWelcome = false
        await restart()
        await loadAccountFacts()
        let count = restored.contacts.count + restored.groups.count
        return "Restored (count) chats. Messages and photos do not come back this way."
    }

    // MARK: - Keeping the data fresh

    /// Uploads the data blob again if a passkey backup is on and it is due:
    /// at most once a day, and only when something in it changed (a chat, a
    /// group, the chain of rotating keys). `force`: now. Never throws.
    func refreshPasskeyBackup(force: Bool = false) async -> PasskeyState? {
        guard let identity, let state = await passkeyState() else { return nil }
        let now = Date().millisSinceEpoch
        let hour = 3_600_000.0
        let day = 24 * 3_600_000.0
        if !force {
            // After a failed upload the next try waits an hour.
            if let tried = state.tried, tried <= now, now - tried < hour { return state }
            let last = max(state.at, state.seen)
            // (A clock that was set back counts as due.)
            if state.stale != true, last <= now + hour, now - last < day { return state }
        }
        do {
            let data = try await passkeyData()
            if data.hash == state.hash, !force {
                var next = state
                next.seen = now
                next.stale = nil
                next.tried = nil
                await savePasskeyState(next)
                return next
            }
            let n = try await uploadPasskeyData(seed: identity.seed, json: data.json, first: false)
            let next = PasskeyState(n: max(1, n), hash: data.hash, at: now, seen: now)
            await savePasskeyState(next)
            return next
        } catch let failure as PasskeyFailure {
            // Every passkey was removed on another device: nothing to keep
            // fresh any more.
            if failure.status == 410 {
                await store?.del("passkeyBackup")
                return nil
            }
            // Another device of mine uploaded a newer copy a moment ago.
            if failure.status == 409 {
                var next = state
                next.at = now
                next.seen = now
                next.stale = nil
                next.error = nil
                await savePasskeyState(next)
                return next
            }
            // Offline, a busy server, a wrong clock: these pass by themselves.
            let passes = failure.status == 0 || failure.status == 401 || failure.status == 429
                || failure.status >= 500
            var next = state
            next.tried = now
            if !passes || (state.at > 0 && now - state.at > 7 * day) {
                next.error = failure.message
            }
            await savePasskeyState(next)
            return next
        } catch {
            var next = state
            next.tried = now
            next.error = PasskeyStore.pkLine(error)
            await savePasskeyState(next)
            return next
        }
    }

    // MARK: - The calls

    /// Saves a passkey's wrap and its sealed label.
    private func putPasskey(id: String, wrap: String, meta: String) async throws {
        guard let identity, let net else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        let ts = Int64(DeviceClock.now())
        switch await net.pkPut(ApiRequest.pkPut(id: id, wrap: wrap, meta: meta, me: identity, ts: ts)) {
        case .success: return
        case .failure(let failure): throw failure
        }
    }

    /// Removes one of my wraps.
    private func deletePasskey(id: String) async throws {
        guard let identity, let net else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        let ts = Int64(DeviceClock.now())
        switch await net.pkDel(ApiRequest.pkDel(id: id, me: identity, ts: ts)) {
        case .success: return
        case .failure(let failure): throw failure
        }
    }

    /// Replaces the account's sealed data blob. The answer says how many
    /// passkeys the account has saved.
    private func uploadPasskeyData(seed: Data, json: String, first: Bool) async throws -> Int {
        guard let identity, let net else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        let sealed = try PasskeyBackup.sealData(seed: seed, json: json)
        let ts = Int64(DeviceClock.now())
        switch await net.pkData(ApiRequest.pkData(data: sealed, first: first, me: identity, ts: ts)) {
        case .success(let keys): return keys
        case .failure(let failure): throw failure
        }
    }

    /// Fetches a wrap and its account's data blob. nil: the server holds
    /// nothing under this id.
    private func getPasskey(id: String) async throws -> PkGetAnswer? {
        guard let net else {
            throw PasskeyFailure(status: 0, message: "The app is not ready yet.")
        }
        switch await net.pkGet(id: id) {
        case .success(let answer): return answer
        case .failure(let failure): throw failure
        }
    }

    /// Opens what the server holds for a passkey: the wrap (with the secret)
    /// and the data blob (with the seed the wrap gave).
    private func openPasskeyBackup(prf: Data, got: PkGetAnswer, pub: String?) throws -> PasskeyPayload.Restored {
        let wrap = try PasskeyBackup.openWrap(prf: prf, wrap: got.wrap)
        if let pub, wrap.pub != pub { throw PasskeyBackup.Fail.account }
        let json = try PasskeyBackup.openData(seed: wrap.seed, pub: wrap.pub, data: got.data)
        return try PasskeyPayload.parse(json: json, seed: wrap.seed)
    }
}
