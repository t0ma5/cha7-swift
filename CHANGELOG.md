# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project uses [semantic versioning](https://semver.org/).

## [Unreleased]

The first public version of the native macOS client. It speaks the same
protocol as the web client (v5) and is checked against the web client's
own vectors, rule by rule.

### Added

- The whole protocol in `Cha7Core`: the payload codec, the envelope
  (X25519 + ML-KEM-768, XChaCha20-Poly1305), the signatures, the
  rotating keys, the safety numbers, the invites, the groups, the
  passkey backup, the names of the devices and the sync between the
  devices of an account.
- The padding of protocol v5: every payload is padded to one of six
  sizes before it is sealed, so the server cannot tell a receipt from a
  short message.
- The wait the server asks for: the `Retry-After` of the HTTP and the
  close of the socket with "wait N".
- The devices of the account, with their names, the one that is
  connected right now, the one that is away for days, and the name each
  one is given.
- The app: the chat list, the chats and their bubbles, the composer,
  the calls, the groups, the gallery, the photo editor, the import, the
  export, the backups, the app lock, the settings, the admin's panel
  and the share extension.
- The harnesses that compare this port with the web client's own
  TypeScript, and the vectors both are checked against.

### Known limits

- The app has not yet been verified end to end against a live server.
- The push notifications are not there: the app shows local
  notifications only.
- Writing a passkey backup needs a provisioning profile with the
  iCloud Keychain entitlement, which is not in this repository.
