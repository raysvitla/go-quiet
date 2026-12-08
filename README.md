# Go Quiet

One big button. Press it, and the internet goes away for a while. What is left is what you can see, hear and feel.

New owner, or an agent working for one? Start with **[HANDOFF.md](HANDOFF.md)**.

## Two parts

| Part | What it is | Where |
| --- | --- | --- |
| Web demos | Two single-file pages that show the idea. They switch nothing off. | [`index.html`](index.html) (phone), [`desktop.html`](desktop.html) (desktop) |
| Mac app | A real Go Quiet for macOS: the button, a timer, and a root helper that blocks the network with pf until the timer ends. | [`mac/`](mac/README.md) |

## Web demos

Live on GitHub Pages, served straight from the root of `main`:

- Phone: https://raysvitla.github.io/go-quiet/
- Desktop: https://raysvitla.github.io/go-quiet/desktop.html

Each page is one HTML file with no build step and no dependencies to install. Open it in a browser and press the button. The noise (chats, news, mail) goes quiet, a timer runs, and "see · hear · feel" is all that stays. Coming back shows how long you were away and how many notifications waited. `R` replays.

Pages serves these two files as they are, so editing them changes the live demos.

## Mac app

```sh
cd mac
# set teamID and bundleIDPrefix in Sources/GoQuietShared/Owner.swift first
./scripts/build.sh
open "build/Go Quiet.app"
swift test        # 38 unit tests, about 7 seconds, no root
```

Needs macOS 15 or later on Apple silicon, Xcode, and a paid Apple Developer account with a "Developer ID Application" certificate. How it works, what it protects against, recovery and known limits: [mac/README.md](mac/README.md). Tests: [mac/docs/rules/TESTING.md](mac/docs/rules/TESTING.md).
