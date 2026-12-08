# Go Quiet for Mac

One big button. Press it, choose how long, and the Mac is offline until the timer ends.

- Durations: 25 min, 50 min, 90 min, until 08:00.
- While a session runs, nothing reaches the network. Localhost keeps working.
- Quitting the app, rebooting or toggling Wi-Fi does not end the session.
- The only way out early: type a sentence, wait 60 seconds, confirm.
- History and streak are kept locally in `~/Library/Application Support/GoQuiet/history.json`. No account, no server.

Needs macOS 15 or later on Apple silicon, and Xcode (the Swift toolchain) to build.

## Build and install

```sh
cd mac
./scripts/build.sh            # builds "build/Go Quiet.app", ad-hoc signed
open "build/Go Quiet.app"
```

Move the app to `/Applications` if you like. The first time you press the button, the app asks to install its helper, and macOS asks for your password once.

What that password approves, exactly:

- No script and no file from the build folder is run as root. The app sends macOS one fixed command made of system tools. To read it before typing a password: `"build/Go Quiet.app/Contents/MacOS/GoQuiet" --print-install-command`.
- The command copies the helper into a folder only root can touch, checks that copy against the SHA-256 the build pinned into the app's signed Info.plist, and only then runs it. A helper swapped at any point fails the check and nothing is installed.
- The root-owned copy installs itself to `/Library/PrivilegedHelperTools`, and records which app is allowed to talk to it.

**When the password is needed again.** The helper only accepts the app it was installed from. An ad-hoc build has no identity beyond its own bytes, so every rebuild is a new app and needs a new install. To avoid that, sign with a free Apple ID certificate; then the helper trusts anything signed by your team:

```sh
security find-identity -v -p codesigning          # find "Apple Development: you@example.com (…)"
SIGN_ID="Apple Development: you@example.com (XXXXXXXXXX)" ./scripts/build.sh
```

## If the Mac is stuck offline

This ends any session and takes the block down. It reads pf back afterwards and tells you whether the rules are really gone (exit status 0 only if they are):

```sh
sudo /Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper --panic
```

If the helper binary is gone or broken, the same by hand. Run the lines in this order:

```sh
sudo rm -f "/Library/Application Support/GoQuiet/session.json"     # 1. forget the session, so nothing re-applies the block
sudo pfctl -a com.apple/000.goquiet -F all                          # 2. remove the block rules
sudo pfctl -a com.apple/000.goquiet -sr                             # 3. check: this must print nothing
# 4. give back Go Quiet's "keep pf on" reference, and only that one:
sudo sh -c 'T=/var/run/com.raysvitla.goquiet.pftoken; [ -f $T ] && pfctl -X "$(cat $T)" && rm -f $T'
```

Step 4 does not affect connectivity. It only stops Go Quiet from holding pf enabled; other tools' references are untouched. (A helper installed before 8 Dec 2026 used the anchor `com.apple/goquiet`; flush that one too if you had it.)

If even that fails, reboot. pf rules live in memory only, and after step 1 nothing puts them back.

When a session ends and the rules cannot be removed, the helper does not pretend otherwise: it retries every 2 seconds, and the app shows a notice instead of the normal idle screen.

To remove everything:

```sh
sudo /Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper --uninstall
```

It first ends the session and verifies the block is gone. If that fails it stops there and removes nothing, so the helper keeps retrying and the recovery command stays available.

## How blocking works

Three ways were on the table.

| Option | Verdict |
| --- | --- |
| **pf rules applied by a root helper** | Chosen. Blocks every app and every interface, needs no paid entitlement, works with an ad-hoc build, one admin prompt. |
| NetworkExtension content filter | Needs a Developer ID, a provisioned entitlement, a system extension and user approval in System Settings. Too heavy for v1. |
| Turning Wi-Fi off | One click in the menu bar undoes it, and it does nothing for Ethernet or a tethered phone. |

The pieces:

- **The helper** is a small root LaunchDaemon (`/Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper`, started by `/Library/LaunchDaemons/com.raysvitla.goquiet.helper.plist`, `RunAtLoad` and `KeepAlive`). It is a copy outside the app, so moving or deleting the app cannot strand a session.
- **The state file** `/Library/Application Support/GoQuiet/session.json` (root-owned) holds the start and end time. It is the single source of truth. Every 2 seconds, and at every start, the helper brings pf in line with it:
  - valid and not over: make sure the block rules are loaded and pf is on;
  - over, missing, unreadable, longer than 24 hours, or starting in the future: delete the file, remove the rules, and read pf back to confirm they are gone.
- **The rules** go into the pf anchor `com.apple/000.goquiet`. The stock `/etc/pf.conf` already evaluates `anchor "com.apple/*"`, so no system file is edited, and other tools' rules are left alone. The `000.` puts it ahead of the other children of that anchor. pf is enabled with its reference counter (`pfctl -E`, released with `pfctl -X`), so the helper never switches off a firewall somebody else turned on. The token is checked against pf's live reference list on every apply; a stale one is dropped and a new reference taken.
- **What passes:** loopback, DHCP and IPv6 neighbour discovery (so the Mac keeps its address and is online the moment the session ends). Everything else is blocked, in and out, local network included. Outgoing connections are refused at once instead of timing out.
- **Checking, not assuming.** Every pfctl call's exit status is checked. Every 2 seconds the helper reads pf back and reports one of three things:
  - *enforced*: the loaded rules are exactly ours (both block directions), pf is on, the main ruleset still evaluates `com.apple/*` unconditionally, and no `quick` pass rule or other anchor is evaluated first;
  - *unverified*: our rules are loaded but one of those checks failed or could not be made. The session screen says so and gives the reason;
  - *off*: the rules are missing. The helper loads them again.
- **Connections that are already open.** Go Quiet's own rules keep no state. But a connection opened earlier under another tool's stateful rule (a VPN, Internet Sharing) would slip past new rules, and this pfctl cannot remove state per anchor. So at session start, if pf's state table is not empty, the helper flushes it. On a Mac with the stock pf configuration the table is empty and nothing is flushed. If the flush fails, the session is reported as unverified.
- **The app** talks to the helper over XPC. It can ask for four things: status, start, open the escape hatch, confirm the early end. The helper decides who may ask:
  - the caller must be the app recorded at install. macOS checks its code signature on every message;
  - the caller must be the user logged in at the screen. Background users and root at the login window are refused;
  - the escape hatch belongs to the user who started the session. Nobody else can open it, cancel it or walk through it;
  - it refuses a second start, a duration that is not a sane number between 5 seconds and 24 hours, and an early end before the 60 seconds are over.

Why this cannot leave the Mac offline for good: the block exists only while a sane, unexpired state file exists; no session can be longer than 24 hours; pf rules do not survive a reboot unless the helper re-applies them; and the recovery command above works without the app.

What survives what:

| Event | Result |
| --- | --- |
| Quit the app | Session continues. The helper does not need the app. |
| Reboot mid-session | launchd starts the helper at boot, it reads the end time and re-applies the block. |
| Reboot after the end time | The helper finds the session over, deletes the file, the Mac is online. |
| Wi-Fi off and on, new network, VPN | Rules are not tied to an interface. Still blocked. |
| Someone flushes the rules | Re-applied within 2 seconds. |
| Removing the rules fails at the end | Reported, and retried every 2 seconds until pf confirms they are gone. |

## Known limits

- **It stops impulses, not root.** Anyone with the admin password can end a session with the recovery command. That is on purpose: a root-proof block could also lock you out for real.
- **Starting a session can drop open connections and a VPN.** Everything is cut anyway, but a VPN or Internet Sharing may not reconnect by itself when the session ends. See "Connections that are already open" above.
- **The clock is trusted.** Setting the system clock past the end time ends the session. Setting it backwards far enough makes the state invalid, which also ends it (fail open).
- **A few seconds at boot.** After a reboot mid-session the network is up for a moment before the helper re-applies the block.
- **Other firewall tools.** A VPN or firewall app that replaces the whole pf ruleset can drop the `com.apple/*` anchor. The helper reports the block as unverified and the app shows it, but it does not fight the other tool.
- **Free signing has a ceiling.** With an ad-hoc build, "the genuine app" means "these exact bytes", and the install step trusts whatever app you built and approved with your password. A program already running as you could rebuild or replace the app before you install. Only Developer ID signing closes that (next section).
- **Rebuilding an ad-hoc build means reinstalling the helper** (one password prompt), as explained under Build and install.
- **Local network is off too:** AirDrop, AirPlay, printers, a NAS.
- **One session for the whole Mac.** History is per user.
- **Not yet checked on a real machine by the author:** the pf read-back format on other macOS versions. If a correct block is reported as unverified, that check is the first suspect.

## What a signed release would need

A paid Apple Developer account, and then:

- **Developer ID signing, hardened runtime, notarization.** The app and helper get an identity that Apple vouches for and that a local attacker cannot forge or re-sign.
- **Install through `SMAppService.daemon`** instead of the password prompt. What that adds over the current install:
  - macOS itself verifies the signature of the helper it launches, every time, straight from the signed app bundle. No copy step, no hash pin to maintain.
  - The daemon's launchd plist can demand the client's and the helper's signing identity (`AssociatedBundleIdentifiers`, `SpawnConstraint`), enforced by the system.
  - Approval and removal live in System Settings > Login Items, with no admin shell command at all.
  - Updating the app updates the helper. No reinstall prompt.
- **A team-based client requirement** in the helper, fixed at build time (`anchor apple generic and identifier … and certificate leaf[subject.OU] = TEAMID`) instead of recorded at install.
- An uninstall button in the app.
- Optional, later: a NetworkExtension content filter to allow chosen apps or sites. That needs the entitlement from Apple.

## Development

Layout:

- `Sources/GoQuietShared`: session rules, state file, pf rules, history and streak. No root, no UI.
- `Sources/GoQuietHelper`: the root daemon. pf and XPC only.
- `Sources/GoQuiet`: the SwiftUI app and menu-bar icon.
- `Resources`: Info.plist, icon, fonts (Bricolage Grotesque and Instrument Serif, both under the SIL Open Font License).
- `docs/REVIEW-astra-v1.txt`: the independent review of v1 that the current design answers.

Tests and the debug flags for short sessions are described in [docs/rules/TESTING.md](docs/rules/TESTING.md).

## Screenshots

In [docs/screenshots](docs/screenshots): `idle`, `setup`, `choosing`, `quiet`, `escape`, `back`. All but `setup` are taken from the real app window with `--preview <screen>`, which shows a screen with made-up data and no real session.
