// The names of the devices of the account.
//
// Each device names itself ("cha7 for Mac"), and I can give any of my
// devices a name of my own. The names never reach the server in clear: they
// travel as a `sync` item (op 'devname') between my devices and are kept on
// each device, in the backups and in a device link.
//
// This is the app's half of the upstream's rule: `shared/src/devices.ts`
// ("Device names") keeps the record, and the web client's own half
// (`web/src/lib/chats.svelte.ts`) tells the name and shows it.

import Foundation
import Cha7Core

@MainActor
extension AppModel {
    /// The name this device gives itself.
    ///
    /// The web client reads it out of the browser ("Chrome on Windows"); this
    /// one knows what it is: a native app on a Mac. The name is short on
    /// purpose: no version, no model, nothing that tells one person from
    /// another.
    static let ownDeviceName = "cha7 for Mac"

    /// The names as this device keeps them.
    func keptDeviceNames() async -> DeviceNames {
        guard let store else { return [:] }
        return Cha7DeviceNames.cleanAll(await store.get(Cha7DeviceNames.namesKey))
    }

    /// At the start: the kept names, and this device's own name, noted when
    /// it is new or changed (another app version, say).
    func loadDeviceNames() async {
        var names = await keptDeviceNames()
        let had = names[deviceId]
        if had?.auto != Self.ownDeviceName {
            let at = max(DeviceClock.now(), (had?.autoAt ?? 0) + 1)
            let change = DeviceNameChange(dev: deviceId,
                                          name: Cha7DeviceNames.clean(Self.ownDeviceName),
                                          auto: true,
                                          at: at)
            if let next = Cha7DeviceNames.apply(names, change, now: at) {
                names = next
                await store?.set(Cha7DeviceNames.namesKey, Cha7DeviceNames.encode(next))
            }
        }
        cha7Devices.setNames(names)
    }

    /// The names as they are now, read again (a name arrived from another
    /// device of the account).
    func refreshDeviceNames() async {
        cha7Devices.setNames(await keptDeviceNames())
    }

    /// The name the app shows for a device of mine: the name I typed, else
    /// the name it gave itself, else "Device ab12".
    func deviceName(_ id: String) -> String {
        Cha7DeviceNames.label(id, cha7Devices.snapshot().names)
    }

    /// The server listed my devices: the names of devices that are long gone
    /// are dropped, and this device's own name is told where it is due (the
    /// web's `devicesListed`).
    func devicesListed() async {
        guard let store else { return }
        let ids = cha7Devices.snapshot().devices.map { $0.id }
        if !ids.isEmpty {
            let kept = await keptDeviceNames()
            if let cut = Cha7DeviceNames.prune(kept, ids: ids, now: DeviceClock.now()) {
                await store.set(Cha7DeviceNames.namesKey, Cha7DeviceNames.encode(cut))
                cha7Devices.setNames(cut)
            }
        }
        await tellDeviceName()
    }

    /// Tells my other devices this device's own name: once, and again only
    /// when the name changed or a device is listed that wasn't told (one
    /// sync item; a name I typed for this device rides behind it). Nothing
    /// with one device.
    ///
    /// The name goes to my own inbox, from my own key: the other devices of
    /// the account read it there. The server never sees it.
    func tellDeviceName() async {
        guard let store, !myPub.isEmpty, !deviceId.isEmpty else { return }
        let snap = cha7Devices.snapshot()
        let others = snap.devices.filter { $0.id != deviceId }.map { $0.id }
        guard Cha7DeviceNames.mustTell(await store.get(Cha7DeviceNames.toldKey),
                                       auto: Self.ownDeviceName,
                                       others: others) else { return }
        let names = await keptDeviceNames()
        guard let entry = names[deviceId], let auto = entry.auto,
              let autoAt = entry.autoAt, auto == Self.ownDeviceName else { return }
        await syncToSelf(.devName(peer: myPub, dev: deviceId, name: auto, auto: true, at: Int(autoAt)))
        await store.set(Cha7DeviceNames.toldKey,
                        Cha7DeviceNames.toldJSON(DeviceNameTold(name: Self.ownDeviceName, ids: others)))
    }
}
