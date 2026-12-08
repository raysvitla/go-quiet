#!/bin/bash
# Installs the Go Quiet helper as a root LaunchDaemon. Run as root:
#   sudo ./install-helper.sh "/path/to/Go Quiet.app/Contents/MacOS/GoQuietHelper"
# The app runs this for you behind the macOS password prompt.
set -euo pipefail
LABEL=com.raysvitla.goquiet.helper
BIN=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist
SRC="${1:?path to the GoQuietHelper binary}"
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
[ -x "$SRC" ] || { echo "no helper binary at $SRC" >&2; exit 1; }

launchctl bootout "system/$LABEL" 2>/dev/null || true
install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools "/Library/Application Support/GoQuiet"
# A copy outside the app, so moving or deleting the app cannot strand a running session.
install -o root -g wheel -m 755 "$SRC" "$BIN"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key><array><string>$BIN</string></array>
	<key>MachServices</key><dict><key>$LABEL</key><true/></dict>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>StandardErrorPath</key><string>/Library/Logs/GoQuietHelper.log</string>
</dict>
</plist>
PLIST
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
# bootout is not instant; retry until launchd lets the new job in.
for _ in 1 2 3 4 5 6 7 8 9 10; do
	launchctl bootstrap system "$PLIST" 2>/dev/null && { echo "Go Quiet helper installed."; exit 0; }
	sleep 0.5
done
echo "launchd refused to load $PLIST" >&2
exit 1
