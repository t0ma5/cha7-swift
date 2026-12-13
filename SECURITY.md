# Security

cha7 is an end-to-end encrypted messenger, and this app holds the keys
and the messages of the account. A security bug here can expose people's
messages or keys. Please report it privately, not in an issue or a
discussion.

## How to report

Use GitHub's private report:
**[Report a vulnerability](https://github.com/t0ma5/cha7-swift/security/advisories/new)**
(the repository's Security tab › Report a vulnerability). Only the
maintainers see it.

Helpful to include:

- what an attacker can do, and who the attacker is (a member, a
  stranger, the server operator, someone with a stolen device, someone
  with the Mac in their hands…);
- the steps or the code to reproduce it, and the commit you tested;
- whether you think it is being used.

Please give a reasonable time to fix it before you publish anything.
There is no bug bounty; reporters are credited in the fix's notes if
they wish.

## What counts

The code in this repository: the core, the app and the share extension,
as on `main`. The protocol itself is shared with the web client and
the server ([t0ma5/cha7](https://github.com/t0ma5/cha7)); a problem that
is in the protocol is reported there, and it is fixed in both.

Especially welcome: anything that lets someone read or change messages,
files or keys they shouldn't, pretend to be someone else, get around
the app lock, the panic PIN or the biometrics, or makes the server learn
more than it should (the white paper of the web repository says what it
learns).

The Mac deserves its own attention: this app keeps the account's seed in
the system's Keychain, and it uses the data protection keychain (the
one the fingerprint opens) when the provisioning profile that authorises
the group is there. A bug in that path is a bug in everyone's messages.

## Known limits

These are documented and are not vulnerabilities by themselves (but a
way to make them worse than described is):

- the server sees who writes to whom, when, the sizes and the IP
  addresses;
- the keys rotate daily (about 40 days of history), and there is no
  recovery after a theft of the seed;
- the app is signed ad-hoc unless a Developer ID is used, and the
  Keychain asks the user for permission once per change of signature;
- the passkey backup (opt-in) is as strong as the account that holds the
  passkey: whoever gets into it can restore the cha7 account. The server
  keeps only ciphertext;
- a shared group of the app (the share extension) needs a provisioning
  profile of your own; without it, the app is signed ad-hoc and the
  group is not shared.

Details: the [white paper](https://github.com/t0ma5/cha7/blob/main/WHITEPAPER.md)
and [`docs/PARITY.md`](docs/PARITY.md) of the web repository.
