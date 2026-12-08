# Go Quiet: handoff

For the new owner and for the agent working for them. Written 8 December 2026, when the idea moved from Ray Svitla to SeeHearFeel ([shf.club](https://shf.club)).

If you are an agent, read this file top to bottom, then go to [First steps](#first-steps-for-the-new-owners-agent).

## What Go Quiet is

One big button that switches the internet off for a time you choose.

- Press it, pick how long (25 min, 50 min, 90 min, until 08:00), and the device is offline until the timer ends.
- **Hard mode.** Quitting the app, rebooting or toggling Wi-Fi does not end it.
- **One way out early:** type the sentence "I am choosing to go back online now", wait 60 seconds, confirm. It's friction, not a lock: the point is to stop the impulse, not the person.
- When you come back, it shows how long you were away and how many notifications waited. None of them needed you more.

It fits SHF's practice: when the noise is gone, only see, hear and feel are left.

## What exists today

| Part | State | Where |
| --- | --- | --- |
| Phone web demo | Live. Shows the idea; switches nothing off. | https://raysvitla.github.io/go-quiet/ ([`index.html`](index.html)) |
| Desktop web demo | Live. Same, on a fake noisy desktop. | https://raysvitla.github.io/go-quiet/desktop.html ([`desktop.html`](desktop.html)) |
| Mac app | Working code with 38 unit tests and two independent security reviews. The full real-machine test has not been run (see [What is NOT CHECKED](#what-is-not-checked)). | [`mac/`](mac/README.md) |
| iPhone, Android, Windows, browser | Not started. See [Roadmap](#platform-roadmap). | — |

The demos are single HTML files with no build step. GitHub Pages serves them from the root of `main` in the `raysvitla/go-quiet` repo. If the repo is transferred or forked, the Pages URLs change with it.

**Rights.** Ray is giving the idea to SHF. The repo has no LICENSE file yet. Before shipping anything public, ask Ray to transfer the repo to your GitHub account (or add a license). The two fonts in `mac/Resources/Fonts` are under the SIL Open Font License, and their license files are included.

## The Mac app in one screen

```
 Go Quiet.app (SwiftUI, menu bar)               root LaunchDaemon: <prefix>.helper
 ┌──────────────────────────────┐   XPC       ┌──────────────────────────────────────────┐
 │ big button, timer, escape    │ ──────────▶ │ checks the caller's code signature       │
 │ hatch, history and streak    │  status /   │ (your team, your app ID) and that it is  │
 │ (~/Library/Application       │  start /    │ the user at the screen                   │
 │  Support/GoQuiet)            │  escape     │                                          │
 └──────────────────────────────┘             │ every 2 s: make pf match the state file  │
                                              │   session valid  → block rules loaded    │
                                              │   over / invalid → rules removed,        │
                                              │                    read back, verified   │
                                              └───────────────┬──────────────────────────┘
                                                              │
               /Library/Application Support/GoQuiet/session.json (root-owned, start + end)
               pf anchor com.apple/000.goquiet (no system file edited, other tools untouched)
```

- **Blocking:** pf rules in the anchor `com.apple/000.goquiet`. Loopback, DHCP and IPv6 neighbour discovery pass. Everything else is blocked in both directions, local network included.
- **The source of truth** is one root-owned state file with the end time. No session can be longer than 24 hours. pf rules don't survive a reboot unless the helper puts them back, and it does that only while the state file is valid and unexpired.
- **Honest status:** the helper reads pf back every 2 seconds and reports *enforced*, *unverified* (our rules are loaded but something else could bypass them, such as a VPN anchor) or *off*. The app only says "offline" when the status is *enforced*.
- **Code layout:** `mac/Sources/GoQuietShared` holds the session engine, pf rules and the verdict, and is unit-tested. `GoQuietHelper` is the root daemon. `GoQuiet` is the app.

Full design, threat model and the "what survives what" table: [mac/README.md](mac/README.md).

## Sign with your own team

The helper runs as root and trusts only one signer, fixed when you build. Every Apple ID and team value lives in one file.

1. You need a paid Apple Developer account and a **Developer ID Application** certificate for it in the login keychain (Xcode > Settings > Accounts > Manage Certificates, or developer.apple.com).
2. Edit [`mac/Sources/GoQuietShared/Owner.swift`](mac/Sources/GoQuietShared/Owner.swift):
   ```swift
   public static let teamID = "SET_TEAM_ID"              // your 10-character team ID
   public static let bundleIDPrefix = "com.example.goquiet"  // a reverse-DNS ID you own, e.g. club.shf.goquiet
   ```
   The app gets `<prefix>`. The helper, its launchd job and its files get `<prefix>.helper`.
3. Build:
   ```sh
   cd mac && ./scripts/build.sh
   ```
   The script reads both values from `Owner.swift`. It refuses to run while they are placeholders, finds your certificate by team ID, writes the app ID into `Info.plist`, signs with the hardened runtime and then checks the result against the same requirement the helper will enforce. If you have several certificates for the team, pick one with `SIGN_ID="Developer ID Application: … (TEAMID)" ./scripts/build.sh`.

Without a certificate, `SIGN_ID=- ./scripts/build.sh` compiles and signs ad hoc. It then stops at the requirement check on purpose: an ad-hoc app can never talk to the helper.

## Install, use, recover

- **Install:** `open "mac/build/Go Quiet.app"` (or move it to `/Applications` first). The first press asks to install the helper, and macOS asks for the admin password once. To read the exact root command before you type the password, run `"build/Go Quiet.app/Contents/MacOS/GoQuiet" --print-install-command`.
- **Stuck offline:** `sudo /Library/PrivilegedHelperTools/<prefix>.helper --panic` ends any session, removes the rules and reports whether pf is really clean. If the helper itself is gone, the manual four-line fallback is in [mac/README.md](mac/README.md#if-the-mac-is-stuck-offline). If all else fails, reboot: after the state file is gone, nothing puts the rules back.
- **Remove:** `sudo /Library/PrivilegedHelperTools/<prefix>.helper --uninstall`. It refuses while a session runs.
- **Test safely:** use a Debug build and a 60 to 120 second session (`./scripts/build.sh debug`, then `open "build/Go Quiet.app" --args --debug-start 90`). Never test with a long session. See [mac/docs/rules/TESTING.md](mac/docs/rules/TESTING.md).
- **Changing the IDs later:** a helper installed under the old prefix stays. Remove it with the old helper's own `--uninstall` first.

## Safety

The Mac app runs a root helper that can take a machine offline. Two independent reviews by a second model (OpenAI's GPT "Astra") shaped it:

- [Review of v1](mac/docs/REVIEW-astra-v1.txt), verdict "fix first". Fixed after it:
  - The helper only accepts the signed Go Quiet app, run by the user at the screen. The escape hatch belongs to the session owner.
  - Cleanup at the end is verified by reading pf back, and retried until it holds. `--panic` and `--uninstall` report real results.
  - The install runs no user-writable file as root.
  - Bad durations are rejected at the service boundary instead of crashing the daemon.
  - Enforcement is judged from exact rule sets, with an explicit *unverified* state.
  - Debug-only start flags don't work in Release builds.
- [Review of v2](mac/docs/REVIEW-astra-v2.txt), verdict "fix first". Fixed after it:
  - Upgrade and uninstall stage everything first, take a lock against new sessions, refuse while a session runs, verify pf again and roll back on failure. The recovery binary is removed last.
  - Trust is fixed at build time (team and IDs compiled in), not taken from the approving app.
  - The pending flush of open connections is kept on disk across daemon restarts.
  - Rules are compared in order, and earlier anchors count as *unverified*.
  - Releasing the pf reference is retried on its own.
  - A recovery screen is shown while cleanup is pending.
- After that, one more fix: every `pfctl` call has a 10 second deadline, so a hung pfctl can't hold up the end of a session. Tested against a fake stalled pfctl.

The fixes after the second review have **not** had a third independent review.

### What is NOT CHECKED

Be honest with yourself about these before anyone else installs it:

- **The root install end to end** with the current helper (version 3). The last install on a real Mac was an earlier version.
- **A live session** on a real Mac with this version: block on, `curl` fails, timer ends, network back.
- **The pf read-back on a real machine.** If a correct block shows as *unverified* on a clean Mac, the read-back parser is the first suspect.
- **Reboot in the middle of a session** (designed to re-apply the block a few seconds after boot).
- **VPN and other firewall tools** side by side (designed to report *unverified* rather than fight them).
- **Signing under a new team.** The ID plumbing was checked with an ad-hoc build and a fake team ID. A real Developer ID build under a new team has not been made yet.
- **Notarization.** It isn't done. A downloaded copy would be stopped by Gatekeeper.

Run the "full" checklist in [TESTING.md](mac/docs/rules/TESTING.md) on a spare Mac before you hand it to anyone.

## Platform roadmap

Short, in order of value:

1. **Mac first.** The pf helper works today. For distribution, move the install to `SMAppService.daemon` (macOS checks the helper's signature itself, approval lives in System Settings, and there's no app-shown password prompt), then notarize and staple. Then add an uninstall button.
2. **iPhone:** Screen Time through the FamilyControls / ManagedSettings frameworks. Needs the Family Controls entitlement, which you request from Apple. It can shield apps and websites, but it doesn't switch the radio off.
3. **Android:** a local `VpnService` that routes everything into a black hole. Good enough, and familiar to users. The system lets the user turn it off.
4. **Windows:** Windows Filtering Platform or firewall rules applied by a small service, the same shape as the Mac helper.
5. **Browser extension:** the weakest option. It blocks sites in one browser only and is easy to switch off. Fine as a campaign toy, not as the product.

## Campaign starting point for SHF

Five angles. Plain words, in SHF's voice: calm, light, practice is fun.

1. **"one button. the world goes quiet."** The demo's own line. Show the press and nothing else.
2. **"41 notifications waited. none of them needed you more."** The coming-back screen is the hook. People share it because it is true for them.
3. **"what's left is see, hear, feel."** Go Quiet as the door into an SHF sit: switch off, then practise for 10 minutes.
4. **"to come back early, you have to say so."** The escape sentence, "I am choosing to go back online now". It's honest friction, and nobody is locked in.
5. **"no account. no server. offline means offline."** For the privacy-minded: nothing is collected.

**The demos as landing pages.** They already work as campaign pages: one screen, one button, and a payoff at the end.

- Use the phone demo for Stories, Reels and link-in-bio, and the desktop demo for LinkedIn and the web.
- The "you were offline" screen is the natural place for the one next step: "sit with SHF", or a waitlist for the app.
- Add UTM parameters to each link, and add a share image (Open Graph) so links preview well.
- Edit `index.html` and `desktop.html` in your own copy of the repo. On the current repo, those two files are live on Pages.

## First steps for the new owner's agent

1. Read this file, [mac/README.md](mac/README.md), [mac/docs/rules/TESTING.md](mac/docs/rules/TESTING.md) and both reviews in `mac/docs/`.
2. Ask your human two things: campaign, product, or both? And will the repo be transferred to them or forked? The Pages URLs depend on the answer.
3. Run `cd mac && swift test`. Expect 38 passing tests in about 7 seconds, with no root needed.
4. Set `teamID` and `bundleIDPrefix` in `mac/Sources/GoQuietShared/Owner.swift`, make sure a Developer ID Application certificate is in the keychain, and run `./scripts/build.sh`.
5. On a spare Mac, not someone's main machine, run the "full" checklist in TESTING.md with a 90 second Debug session. Turn every NOT CHECKED item above into PASS or FAIL.
6. Before anyone outside the team installs it, get one more independent review of the helper, then do `SMAppService` and notarization (roadmap step 1).
7. For the campaign, start from the two demos. Keep one button and one payoff, and add one next step on the "back" screen.
8. Keep `mac/docs/rules/TESTING.md` and this file up to date as things change.
