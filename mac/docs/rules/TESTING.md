# Testing Go Quiet for Mac

Never run a long session to test. Never leave the Mac offline.

## smoke (about 7 seconds)

```sh
cd mac && swift test
```

38 unit tests, no root, no real pf, about 7 seconds:

- the session engine with a fake firewall and clock: start and end, reboot mid-session, reboot after the end, corrupt or insane state, rules flushed mid-session, recovery by deleting the state file, cleanup that fails and is retried until verified, the pf reference release retried on its own, the escape hatch and its 60 second wait;
- the service boundary: NaN, infinite, negative and huge durations, callers who are not the console user, escape-hatch calls from someone who is not the session owner, an oversized phrase, a status from an older helper, no start while an install or uninstall holds the lock;
- the pf verdict (`PFRules.judge`) on texts in pfctl's output format: enforced, off (one direction only, partial rule, pf disabled, command failed) and unverified (extra rule, rules in the wrong order, replaced or conditional main ruleset, earlier quick pass, earlier anchor, skipped interface);
- a stalled pfctl (`StallTests`): the real firewall code and engine run against a fake `pfctl` script whose rule flush hangs, once ignoring SIGTERM. The call is killed after its deadline, the session still ends, the stuck block is reported, and the next tick clears it. Also: both output pipes drained together, children reaped;
- streak and "until 08:00" maths.

Run before every commit. Logic belongs here, not in UI runs.

Without a Developer ID certificate, `SIGN_ID=- ./scripts/build.sh` builds and signs ad hoc; it stops at the pinned-requirement check by design, which proves the IDs from `Owner.swift` reached the bundle.

Checks that need no root and no session, after a build:

```sh
"build/Go Quiet.app/Contents/MacOS/GoQuiet" --print-install-command    # the exact text that would run as root
codesign --verify --strict "build/Go Quiet.app"
codesign -dvv "build/Go Quiet.app" 2>&1 | grep -E "flags|TeamIdentifier"   # flags=0x10000(runtime), your team from Owner.swift
```

The build script itself fails if the app or the helper does not meet the pinned requirements. To see the pin refuse things, copy the helper out of the app, re-sign the copy ad hoc (or append a byte), and run the `codesign --verify … -R=…` line from the install command on it:

```sh
"build/Go Quiet.app/Contents/MacOS/GoQuietHelper" --print-requirement helper     # the pinned helper identity
```

## full: the real block (about 3 minutes, by hand, needs the admin password once)

Short sessions exist only in a Debug build. A Release build ignores the debug flags.

```sh
./scripts/build.sh debug
open "build/Go Quiet.app"            # press the button, install the helper (password)
curl -s -o /dev/null -m 5 -w "%{http_code}\n" https://example.com      # expect 200
open "build/Go Quiet.app" --args --debug-start 90                        # starts a 90 s session at launch
curl -s -o /dev/null -m 5 -w "%{http_code}\n" https://example.com      # expect 000, fails at once
curl -s -o /dev/null -m 5 -w "%{http_code}\n" http://127.0.0.1:PORT    # a local server still answers
# wait for the end
curl -s -o /dev/null -m 5 -w "%{http_code}\n" https://example.com      # expect 200 again
tail -20 /Library/Logs/GoQuietHelper.log                                # "block rules loaded", "block cleared, verified"
```

Debug flags (launch arguments, Debug build only):

- `--debug-seconds N` adds an "N s · debug" choice next to the real durations.
- `--debug-start N` also starts an N second session as soon as the app is up.

Any build: `--preview idle|choosing|quiet|escape|back|recovery|unverified` shows one screen with made-up data, for screenshots. No helper call, nothing saved.

Keep N at 60 to 120. If anything goes wrong: `sudo /Library/PrivilegedHelperTools/<prefix>.helper --panic`.

The Debug and the Release app are signed by the same Developer ID, so one install serves both. When the tests are done, run `./scripts/build.sh` again so the Debug app (which accepts `--debug-start`) does not stay in `build/`.

Things worth checking by hand during a debug session:

- the session screen says OFFLINE UNTIL and shows no "unverified" notice (if it does, note the reason: the pf read-back has not been run on a real machine yet);
- `sudo …helper --install` and `--uninstall` during the session are refused;
- quit the app (still blocked), toggle Wi-Fi (still blocked);
- `sudo pfctl -a com.apple/000.goquiet -F all` (rules are back within 2 seconds);
- from another user account or `sudo -u nobody`, the helper refuses the connection.

## tour (screenshots, only before showing it to people)

Capture the window idle, choosing, in session and on the "you're back" screen into `docs/screenshots/`. Replace the old set, do not add runs.
