#!/bin/bash
# Removes the Go Quiet helper and anything it left in pf. Ends a running session.
#   sudo ./uninstall-helper.sh
set -u
LABEL=com.raysvitla.goquiet.helper
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/Application Support/GoQuiet/session.json"
/sbin/pfctl -a com.apple/goquiet -F all 2>/dev/null || true
if [ -f /var/run/com.raysvitla.goquiet.pftoken ]; then
	/sbin/pfctl -X "$(cat /var/run/com.raysvitla.goquiet.pftoken)" 2>/dev/null || true
	rm -f /var/run/com.raysvitla.goquiet.pftoken
fi
rm -f "/Library/LaunchDaemons/$LABEL.plist" "/Library/PrivilegedHelperTools/$LABEL" /Library/Logs/GoQuietHelper.log
rm -rf "/Library/Application Support/GoQuiet"
echo "Go Quiet helper removed. Connectivity restored."
