# Testing Go Quiet for Mac

Never run a long session to test. Never leave the Mac offline.

## smoke (seconds)

```sh
cd mac && swift test
```

29 unit tests, no root, no pf:

- the session engine with a fake firewall and clock: start and end, reboot mid-session, reboot after the end, corrupt or insane state, rules flushed mid-session, recovery by deleting the state file, cleanup that fails and is retried until verified, the escape hatch and its 60 second wait;
- the service boundary: NaN, infinite, negative and huge durations, callers who are not the console user, escape-hatch calls from someone who is not the session owner, an oversized phrase, a status from an older helper;
- the pf verdict (`PFRules.judge`) on texts in pfctl's output format: enforced, off (one direction only, partial rule, pf disabled, command failed) and unverified (extra rule, replaced or conditional main ruleset, earlier quick pass, anchor evaluated first);
- streak and "until 08:00" maths.

Run before every commit. Logic belongs here, not in UI runs.

Checks that need no root and no session, after a build:

```sh
"build/Go Quiet.app/Contents/MacOS/GoQuiet" --print-install-command    # the exact text that would run as root
codesign --verify --strict "build/Go Quiet.app"
```

## full: the real block (about 3 minutes, by hand, needs Ray's password once)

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

Any build: `--preview idle|choosing|quiet|escape|back` shows one screen with made-up data, for screenshots. No helper call, nothing saved.

Keep N at 60 to 120. If anything goes wrong: `sudo /Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper --panic`.

With an ad-hoc build, the Debug app and the Release app are different apps to the helper, so going back to Release needs one more install. Build both with `SIGN_ID="Apple Development: …"` to install once.

Things worth checking by hand during a debug session:

- the session screen shows no "unverified" notice (if it does, note the reason: the pf read-back has not been run on a real machine yet);
- quit the app (still blocked), toggle Wi-Fi (still blocked);
- `sudo pfctl -a com.apple/000.goquiet -F all` (rules are back within 2 seconds);
- from another user account or `sudo -u nobody`, the helper refuses the connection.

## tour (screenshots, only before showing Ray)

Capture the window idle, choosing, in session and on the "you're back" screen into `docs/screenshots/`. Replace the old set, do not add runs.
