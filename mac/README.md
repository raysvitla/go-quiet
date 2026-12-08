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

Move the app to `/Applications` if you like. The first time you press the button, the app asks to install its helper, and macOS asks for your password once. That is the only admin prompt.

The same install from a terminal:

```sh
sudo "build/Go Quiet.app/Contents/Resources/install-helper.sh" "build/Go Quiet.app/Contents/MacOS/GoQuietHelper"
```

After rebuilding a version with a changed helper, the app asks to install it again.

## If the Mac is stuck offline

This ends any session and restores the network at once:

```sh
sudo /Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper --panic
```

If the helper binary is gone or broken, the same by hand:

```sh
sudo rm -f "/Library/Application Support/GoQuiet/session.json"; sudo pfctl -a com.apple/goquiet -F all
```

A reboot also clears the block if the helper is not there to put it back: pf rules live in memory only.

To remove everything (helper, launchd job, pf rules, state):

```sh
sudo "build/Go Quiet.app/Contents/Resources/uninstall-helper.sh"
```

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
  - over, missing, unreadable, longer than 24 hours, or starting in the future: remove the rules and delete the file.
- **The rules** go into the pf anchor `com.apple/goquiet`. The stock `/etc/pf.conf` already evaluates `anchor "com.apple/*"`, so no system file is edited, and other tools' rules are left alone. pf is enabled with its reference counter (`pfctl -E`, released with `pfctl -X`), so the helper never switches off a firewall somebody else turned on.
- **What passes:** loopback, DHCP and IPv6 neighbour discovery (so the Mac keeps its address and is online the moment the session ends). Everything else is blocked, in and out, local network included. Outgoing connections are refused at once instead of timing out.
- **The app** talks to the helper over XPC. It can ask for four things: status, start, open the escape hatch, confirm the early end. The helper enforces the rules itself: it refuses a second start, a session longer than 24 hours, and an early end before the 60 seconds are over.

Why this cannot leave the Mac offline for good: the block exists only while a sane, unexpired state file exists; no session can be longer than 24 hours; pf rules do not survive a reboot unless the helper re-applies them; and the recovery command above works without the app.

What survives what:

| Event | Result |
| --- | --- |
| Quit the app | Session continues. The helper does not need the app. |
| Reboot mid-session | launchd starts the helper at boot, it reads the end time and re-applies the block. |
| Reboot after the end time | The helper finds the session over, deletes the file, the Mac is online. |
| Wi-Fi off and on, new network, VPN | Rules are not tied to an interface. Still blocked. |
| Someone flushes the rules | Re-applied within 2 seconds. |

## Known limits

- **It stops impulses, not root.** Anyone with the admin password can end a session with the recovery command. That is on purpose: a root-proof block could also lock you out for real.
- **The clock is trusted.** Setting the system clock past the end time ends the session. Setting it backwards far enough makes the state invalid, which also ends it (fail open).
- **A few seconds at boot.** After a reboot mid-session the network is up for a moment before the helper re-applies the block.
- **Other firewall tools.** A VPN or firewall app that replaces the whole pf ruleset can drop the `com.apple/*` anchor. The helper notices, and the app says "the block is not active" on the session screen, but it does not fight the other tool.
- **Any local program can start a session.** The helper does not yet check who is calling. The worst case is an unwanted session of at most 24 hours, ended with the recovery command.
- **Local network is off too:** AirDrop, AirPlay, printers, a NAS.
- **Built for one user.** History is per user; the session is for the whole Mac.

## What a signed release would need

- A paid Apple Developer account: sign app and helper with Developer ID, hardened runtime, notarize and staple.
- Register the daemon with `SMAppService.daemon` from inside the app bundle instead of the install script (approval in System Settings, Login Items).
- Have the helper check the caller's code signature (`NSXPCConnection.setCodeSigningRequirement`) so only the real app can talk to it.
- An update path for the helper, and an uninstall button in the app.
- Optional, later: a NetworkExtension content filter to allow chosen apps or sites. That needs the entitlement from Apple.

## Development

Layout:

- `Sources/GoQuietShared`: session rules, state file, pf rules, history and streak. No root, no UI.
- `Sources/GoQuietHelper`: the root daemon. pf and XPC only.
- `Sources/GoQuiet`: the SwiftUI app and menu-bar icon.
- `Resources`: Info.plist, icon, fonts (Bricolage Grotesque and Instrument Serif, both under the SIL Open Font License), install and uninstall scripts.

Tests and the debug flags for short sessions are described in [docs/rules/TESTING.md](docs/rules/TESTING.md).

## Screenshots

In [docs/screenshots](docs/screenshots): `idle`, `setup`, `choosing`, `quiet`, `escape`, `back`. All but `setup` are taken from the real app window with `--preview <screen>`, which shows a screen with made-up data and no real session.
