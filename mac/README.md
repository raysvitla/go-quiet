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
./scripts/build.sh            # builds "build/Go Quiet.app"
open "build/Go Quiet.app"
```

Before the first build, set your Apple team ID and a bundle ID prefix in [`Sources/GoQuietShared/Owner.swift`](Sources/GoQuietShared/Owner.swift). The build refuses to run while they are placeholders. The build is signed with that team's Developer ID certificate, with the hardened runtime on and no entitlements, so library validation is on too. The build script finds the certificate in the keychain and fails if it is not there.

Below, `<prefix>` stands for your `bundleIDPrefix`: the app is `<prefix>`, the helper is `<prefix>.helper`.

Move the app to `/Applications` if you like. The first time you press the button, the app asks to install its helper, and macOS asks for your password once. After that there is no further prompt: rebuilding the app does not need a reinstall, because the helper trusts a signer, not a particular build. Only a new helper version does (the app says "The helper needs an update").

What that password approves, exactly:

- No script and no file from the build folder is run as root. The app sends macOS one fixed command made of system tools. To read it before typing a password: `"build/Go Quiet.app/Contents/MacOS/GoQuiet" --print-install-command`.
- The command copies the helper into a folder only root can touch, has `/usr/bin/codesign` check that copy against a fixed identity (Developer ID, your team, identifier `<prefix>.helper`), and only then runs it. A helper that was swapped, re-signed by someone else or altered fails the check and nothing is installed.
- The root-owned copy checks its own signature once more, then installs itself to `/Library/PrivilegedHelperTools`.

Who the helper trusts is not negotiated at install. Team ID and bundle IDs come from `Sources/GoQuietShared/Owner.swift` and are compiled into both the app and the helper.

**Updating or removing the helper is refused while a session runs.** The install stages the new binary and launchd file first, takes a lock that stops new sessions, stops the old helper, checks again that nothing is blocked, and only then swaps. If the new helper does not start, the previous one is put back and restarted.

**Building under your own team.** Set `teamID` and `bundleIDPrefix` in `Owner.swift` and have a "Developer ID Application" certificate for that team in your keychain. Without a paid Apple Developer account this build cannot be signed in a way the helper accepts. Step by step: [HANDOFF.md](../HANDOFF.md#sign-with-your-own-team).

## If the Mac is stuck offline

This ends any session and takes the block down. It reads pf back afterwards and tells you, separately, whether the rules are really gone and whether pf was handed back (exit status 0 only if both):

```sh
sudo /Library/PrivilegedHelperTools/<prefix>.helper --panic
```

If the helper binary is gone or broken, the same by hand. Run the lines in this order:

```sh
sudo rm -f "/Library/Application Support/GoQuiet/session.json"     # 1. forget the session, so nothing re-applies the block
sudo pfctl -a com.apple/000.goquiet -F all                          # 2. remove the block rules
sudo pfctl -a com.apple/000.goquiet -sr                             # 3. check: this must print nothing
# 4. give back Go Quiet's "keep pf on" reference, and only that one:
sudo sh -c 'T=/var/run/<prefix>.pftoken; [ -f $T ] && pfctl -X "$(cat $T)" && rm -f $T'
```

Step 4 does not affect connectivity. It only stops Go Quiet from holding pf enabled; other tools' references are untouched. (The first helper version used the anchor `com.apple/goquiet`; flush that one too if you had it.)

If even that fails, reboot. pf rules live in memory only, and after step 1 nothing puts them back.

When a session ends and the rules cannot be removed, the helper does not pretend otherwise: it retries every 2 seconds, and the app shows a "the block is stuck" screen with the command above until the helper confirms the rules are gone. Handing pf back (step 4) is retried on its own, also every 2 seconds, and does not hold the network up.

To remove everything:

```sh
sudo /Library/PrivilegedHelperTools/<prefix>.helper --uninstall
```

It refuses while a session is running (wait, or use `--panic` first). Otherwise it verifies that pf is clean, stops the helper, checks that launchd really stopped it, verifies pf again, and only then removes files, the helper binary last. If any step fails it removes nothing and restarts the helper, so the retries and the recovery command stay available.

## How blocking works

Three ways were on the table.

| Option | Verdict |
| --- | --- |
| **pf rules applied by a root helper** | Chosen. Blocks every app and every interface, needs no entitlement from Apple, one admin prompt. |
| NetworkExtension content filter | Needs a Developer ID, a provisioned entitlement, a system extension and user approval in System Settings. Too heavy for v1. |
| Turning Wi-Fi off | One click in the menu bar undoes it, and it does nothing for Ethernet or a tethered phone. |

The pieces:

- **The helper** is a small root LaunchDaemon (`/Library/PrivilegedHelperTools/<prefix>.helper`, started by `/Library/LaunchDaemons/<prefix>.helper.plist`, `RunAtLoad` and `KeepAlive`). It is a copy outside the app, so moving or deleting the app cannot strand a session.
- **The state file** `/Library/Application Support/GoQuiet/session.json` (root-owned) holds the start and end time. It is the single source of truth. Every 2 seconds, and at every start, the helper brings pf in line with it:
  - valid and not over: make sure the block rules are loaded and pf is on;
  - over, missing, unreadable, longer than 24 hours, or starting in the future: delete the file, remove the rules, and read pf back to confirm they are gone.
- **The rules** go into the pf anchor `com.apple/000.goquiet`. The stock `/etc/pf.conf` already evaluates `anchor "com.apple/*"`, so no system file is edited, and other tools' rules are left alone. The `000.` puts it ahead of the other children of that anchor. pf is enabled with its reference counter (`pfctl -E`, released with `pfctl -X`), so the helper never switches off a firewall somebody else turned on. The token is checked against pf's live reference list on every apply; a stale one is dropped and a new reference taken.
- **What passes:** loopback, DHCP and IPv6 neighbour discovery (so the Mac keeps its address and is online the moment the session ends). Everything else is blocked, in and out, local network included. Outgoing connections are refused at once instead of timing out.
- **Checking, not assuming.** Every pfctl call's exit status is checked, and every call has a 10 second deadline: a pfctl that hangs is killed, counted as failed, and the step is tried again on the next tick. A stuck command cannot hold up the end of a session. Every 2 seconds the helper reads pf back and reports one of three things:
  - *enforced*: the loaded rules are exactly ours in exactly our order (both block directions), pf is on, Go Quiet holds its own enable reference, the main ruleset still evaluates `com.apple/*` unconditionally, no `quick` pass rule and no other anchor is evaluated first, and pf is not told to skip any interface but loopback;
  - *unverified*: our rules are loaded but one of those checks failed or could not be made. Other tools' anchors are not read, so an anchor that runs before ours always counts as unverified. The app then stops saying "offline": the session screen reads "session runs until…" with the reason, and the menu bar shows a question mark;
  - *off*: the rules are missing. The helper loads them again.
- **Connections that are already open.** Go Quiet's own rules keep no state. But a connection opened earlier under another tool's stateful rule (a VPN, Internet Sharing) would slip past new rules, and this pfctl cannot remove state per anchor. So at session start, if pf's state table is not empty, the helper flushes it. On a Mac with the stock pf configuration the table is empty and nothing is flushed. That this still has to happen is recorded on disk before the rules are loaded, so a helper restart in between cannot forget it. Until it has happened, the session is reported as unverified.
- **The app** talks to the helper over XPC. It can ask for four things: status, start, open the escape hatch, confirm the early end. The helper decides who may ask:
  - the caller must be Go Quiet signed by the pinned Developer ID team. macOS checks its code signature on every message, and the hardened runtime keeps foreign code out of that app;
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
- **With a VPN or another firewall tool, expect "unverified".** If such a tool adds its own anchor ahead of `com.apple/*` or replaces the main ruleset, Go Quiet cannot vouch for the block and says so. It does not fight the other tool.
- **The clock is trusted.** Setting the system clock past the end time ends the session. Setting it backwards far enough makes the state invalid, which also ends it (fail open).
- **A few seconds at boot.** After a reboot mid-session the network is up for a moment before the helper re-applies the block.
- **The password prompt is still shown by the app.** Root checks the helper's signature against a fixed identity, so a fake helper is not installed. But a program already running as you could put a look-alike app in front of you that asks for your password for something else entirely. No app-shown prompt can rule that out; an install through System Settings does (next section).
- **A Debug build is a trusted client too.** It is signed the same way and accepts `--debug-start`. Build it for testing, then rebuild Release; do not leave it around.
- **Not notarized.** Fine for a build made on the Mac that runs it. A copy downloaded elsewhere would be stopped by Gatekeeper.
- **Local network is off too:** AirDrop, AirPlay, printers, a NAS.
- **One session for the whole Mac.** History is per user.
- **Not yet run on a real machine:** the new install path as root, and the pf read-back. If a correct block is reported as unverified on a clean Mac, the read-back format is the first suspect.

## What a release for other people would need

Signing is done (Developer ID, hardened runtime). Still missing:

- **Notarization and stapling**, so Gatekeeper accepts a downloaded copy.
- **Install through `SMAppService.daemon`** instead of the password prompt. What that adds:
  - macOS itself verifies the signature of the helper it launches, every time, straight from the signed app bundle. No copy step, no app-shown password prompt to imitate.
  - The daemon's launchd plist can demand the client's and the helper's signing identity (`AssociatedBundleIdentifiers`, `SpawnConstraint`), enforced by the system.
  - Approval and removal live in System Settings > Login Items.
  - Updating the app updates the helper.
- An uninstall button in the app.
- Optional, later: a NetworkExtension content filter to allow chosen apps or sites. That needs the entitlement from Apple.

## Development

Layout:

- `Sources/GoQuietShared`: session rules, state file, pf rules, history and streak. No root, no UI.
- `Sources/GoQuietHelper`: the root daemon. pf and XPC only.
- `Sources/GoQuiet`: the SwiftUI app and menu-bar icon.
- `Resources`: Info.plist, icon, fonts (Bricolage Grotesque and Instrument Serif, both under the SIL Open Font License).
- `docs/REVIEW-astra-v1.txt`, `docs/REVIEW-astra-v2.txt`: the two independent reviews that the current design answers.

Tests and the debug flags for short sessions are described in [docs/rules/TESTING.md](docs/rules/TESTING.md).

## Screenshots

In [docs/screenshots](docs/screenshots): `idle`, `setup`, `choosing`, `quiet`, `escape`, `back`, `recovery`, `unverified`. All but `setup` are taken from the real app window with `--preview <screen>`, which shows a screen with made-up data and no real session.
