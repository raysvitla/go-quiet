import Foundation

public enum GQ {
    /// Bump when the helper's behaviour or XPC protocol changes; the app asks to reinstall on mismatch.
    public static let helperVersion = 2

    public static let helperLabel = "com.raysvitla.goquiet.helper"
    public static let helperPath = "/Library/PrivilegedHelperTools/com.raysvitla.goquiet.helper"
    public static let daemonPlistPath = "/Library/LaunchDaemons/com.raysvitla.goquiet.helper.plist"

    /// Root-owned. The only thing that keeps a session alive across quit and reboot.
    public static let stateDir = "/Library/Application Support/GoQuiet"
    public static let statePath = stateDir + "/session.json"

    /// Written by root at install: the code signing requirement a client must meet.
    public static let clientConfigPath = stateDir + "/client.json"
    public static let logPath = "/Library/Logs/GoQuietHelper.log"

    /// A child of the `com.apple/*` wildcard anchor that ships in /etc/pf.conf,
    /// so the rules are evaluated without editing any system file. The `000.`
    /// makes it the first child evaluated, ahead of any other tool's `quick` rule.
    public static let pfParentAnchor = "com.apple"
    public static let pfAnchorName = "000.goquiet"
    public static let pfAnchor = pfParentAnchor + "/" + pfAnchorName
    /// Anchors used by earlier versions. Cleared along with the current one.
    public static let pfLegacyAnchors = ["com.apple/goquiet"]
    /// Lives in /var/run, which is wiped at boot together with pf's own state.
    public static let pfTokenPath = "/var/run/com.raysvitla.goquiet.pftoken"

    public static let maxSessionSeconds: TimeInterval = 24 * 3600
    public static let minSessionSeconds: TimeInterval = 5

    public static let earlyEndPhrase = "I am choosing to go back online now"
    public static let earlyEndWaitSeconds: TimeInterval = 60
    /// After the wait is over the door stays open this long, then closes again.
    public static let earlyEndWindowSeconds: TimeInterval = 300
}
