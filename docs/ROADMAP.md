# Roadmap

What is left to do, in the order it makes sense. The list of what is
already in is in the [README](../README.md) and the map of it, module by
module, is in [PARITY.md](PARITY.md).

## 1. A full session against a live server

The protocol is proven against the web client's own vectors and against
the harnesses that run its TypeScript side by side with this port. What
is missing is the round trip: an account created on a server, a message
sent from the web client and read here, and the other way round.

This is the first thing to do, and it is the reason the app is called
alpha. Two things are known to stand in the way:

- **The clock.** The app signs with the server's time, and a device
  whose clock is wrong has to learn the difference before it signs
  anything. The correction is in place, but the round trip that
  produces it has never been exercised against a real instance.
- **The 401s.** The server refuses a request whose signature is not
  fresh. The app's own requests wait a quarter of an hour after five
  refusals in a row, and a person coming back makes it try at once.
  Which of the three (the clock, the certificate, the account) makes a
  given refusal happen is not settled yet.

## 2. The pieces that need a signing identity

Two things work only with a provisioning profile that belongs to the
builder, and neither is in this repository:

- **The passkey backup.** The item in the Keychain is the macOS
  stand-in for the browser's passkey, and the one-tap restore comes
  back with it. Writing one needs the iCloud Keychain entitlement
  (`Resources/cha7.entitlements`), which a profile has to authorise.
- **The share extension's group.** The share works without it (the
  extension writes in the app's own folder), but a shared group is what
  lets the two write in a common container. `make-app.sh` uses the group
  only when `Resources/cha7.provisionprofile` is there.

## 3. The look: the "glass" proposal

The interface is the web client's, ported to SwiftUI by hand: the same
content, the same order, the same words, but with the web's own panels,
borders and buttons. The proposal for a more native macOS look (the
system's materials, the system's controls, the system's typography) is
written down in [UI-UX.md](UI-UX.md), with its steps and how each one
is checked.

Two steps are still open: the settings as a window of their own, and
the admin's panel and the devices as windows of their own.

## 4. The extra buttons the web does not have

The app carries a few things the web client does not, and they are
still to be decided: using an account without the admin's gate, an
editable server address, forgetting this device from the device list,
editing this device's own name, marking a chat as read by hand, and the
public key in plain text. Each one is either a tool for the person who
runs their own server or something the web does on purpose. They are
marked as adaptations in [PARITY.md](PARITY.md).

## 5. Keeping up with the web client

The protocol is shared, so this client has to follow the web client's
changes:

- the vectors (`Vectors/vectors.json`) are regenerated with the web
  client's `npm run vectors`, and the core's tests run against them;
- the harnesses in `scripts/` compare the web's own answers with this
  port's, rule by rule;
- a change to the protocol is a change in both repositories.
