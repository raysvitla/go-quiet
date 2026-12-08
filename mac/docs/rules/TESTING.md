# Testing Go Quiet for Mac

Never run a long session to test. Never leave the Mac offline.

## smoke (seconds)

```sh
cd mac && swift test
```

Unit tests for the session engine with a fake firewall and a fake clock: start and end, reboot mid-session, reboot after the end, corrupt or insane state, rules flushed mid-session, recovery by deleting the state file, the escape hatch and its 60 second wait, streak and "until 08:00" maths. Run before every commit. Logic belongs here, not in UI runs.

## full: the real block (about 3 minutes, by hand, needs the helper installed)

```sh
./scripts/build.sh
curl -s -o /dev/null -m 5 -w "%{http_code}\n" https://example.com      # expect 200
open "build/Go Quiet.app" --args --debug-start 90                        # starts a 90 s session at launch
curl -s -o /dev/null -m 5 -w "%{http_code}\n" https://example.com      # expect 000, fails at once
curl -s -o /dev/null -m 5 -w "%{http_code}\n" http://127.0.0.1:PORT    # a local server still answers
# wait for the end
curl -s -o /dev/null -m 5 -w "%{http_code}\n" https://example.com      # expect 200 again
```

Debug flags (launch arguments of the app):

- `--debug-seconds N` adds an "N s · debug" choice next to the real durations.
- `--debug-start N` also starts an N second session as soon as the app is up.
- `--preview idle|choosing|quiet|escape|back` shows one screen with made-up data, for screenshots. No helper call, nothing saved.

Keep N at 60 to 120. If anything goes wrong: `sudo /Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper --panic`.

Things worth checking by hand during a debug session: quit the app (still blocked), toggle Wi-Fi (still blocked), `sudo pfctl -a com.apple/goquiet -F all` (rules are back within 2 seconds).

## tour (screenshots, only before showing Ray)

Capture the window idle, choosing, in session and on the "you're back" screen into `docs/screenshots/`. Replace the old set, do not add runs.
