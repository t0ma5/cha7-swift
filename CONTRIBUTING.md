# Contributing

Thank you for looking at this. The app is a port of a protocol that another
client already speaks, and most of the care goes into keeping the two
byte-exact. This is what a change should look like.

## Before you start

- **A bug or a feature?** Open an issue first. It is cheaper than a pull
  request that goes in the wrong direction.
- **A security problem?** Not an issue: see [SECURITY.md](SECURITY.md).
- **A change to the protocol?** It touches the web client too. Say so in
  the issue, and expect the change to land in both repositories.

## Build and test

```bash
swift build            # build
swift test             # the tests (1073, about four minutes)
./make-app.sh          # the app bundle: build/cha7.app
swift run Cha7App      # run it
```

Please run the tests before opening a pull request. A change that comes
with a failing test is a change that does not come.

The app also draws its own screens, which is how the look is checked:

```bash
swift run Cha7App --snapshot=.build-c/shots   # one picture per screen
```

## The rules of the code

**English.** The code, the comments and the commit messages are in
English. The prose of the interface is in English too, as the web
client's is.

**The core is the protocol.** Everything that has to be byte-exact with
the web client lives in `Cha7Core`, and `Cha7Core` has no user
interface: no SwiftUI, no AppKit beyond the system's clipboard, no
WebRTC. It links CryptoKit, URLSession and the system's SQLite. Nothing
else. A new dependency in the core is a big decision: it has to be
argued in an issue first.

**The screens are the web's, in SwiftUI.** When the web client shows
something, this one shows the same content, in the same order, with the
same words and the same rules. The pixels, the fonts and the colours are
this app's own. The rules are written down in
[`docs/PARITY.md`](docs/PARITY.md) and in
`Sources/Cha7App/WEB-UI-SPEC.md`.

**Comments say why, not what.** The code says what it does. A comment
explains the rule it follows and where it comes from, with the file of
the web client it is a port of.

**No secrets, no personal data.** Not in the code, not in the tests, not
in a screenshot. The tests use made-up keys and made-up people.

## How a change reaches the web client

The protocol is shared, so a change to it is two changes:

1. the web client (in [t0ma5/cha7](https://github.com/t0ma5/cha7)), and
2. this app.

When the two do not have to change together, the web client keeps the
compatibility and this app follows. The vectors are the contract:
`Vectors/vectors.json` comes from the web repository (`npm run
vectors`), and the harnesses in `scripts/` compare the web's own
answers with this port's, rule by rule. If you change a rule, run the
harness for it and write the new vectors.

## Commit messages

In English, one line for the subject, and the body explains what changed
and why. A commit that changes a rule says which rule, and points at the
web client's file it follows.

## Pull requests

One change per pull request, with the tests. Say what you tested and how.
If it changes what the app shows, a picture helps a lot (the `--snapshot`
harness writes them).

## Licence

By contributing you agree that your work is published under the GNU
Affero General Public License v3.0, like the rest of this repository.
