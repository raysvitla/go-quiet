import Foundation

public enum GQ {
    /// Bump when the helper's behaviour or XPC protocol changes; the app asks to reinstall on mismatch.
    public static let helperVersion = 3

    // Every ID below is derived from Owner.swift. Do not hard-code IDs here.
    public static let helperLabel = Owner.bundleIDPrefix + ".helper"
    public static let helperPath = "/Library/PrivilegedHelperTools/" + helperLabel
    public static let daemonPlistPath = "/Library/LaunchDaemons/" + helperLabel + ".plist"

    /// Root-owned. The only thing that keeps a session alive across quit and reboot.
    public static let stateDir = "/Library/Application Support/GoQuiet"
    public static let statePath = stateDir + "/session.json"

    // Who is trusted. Fixed here at build time, never taken from whoever asks.
    // Set in Owner.swift.
    public static let teamID = Owner.teamID
    public static let appBundleID = Owner.bundleIDPrefix
    /// Apple's standard Developer ID requirement, pinned to one identifier and one team.
    private static func developerID(_ identifier: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    }
    /// What a process must be to talk to the helper.
    public static let clientRequirement = developerID(appBundleID)
    /// What a binary must be to get installed as the helper.
    public static let helperRequirement = developerID(helperLabel)

    /// While this root-owned file is fresh, an install or uninstall is in progress and no session may start.
    public static let maintenancePath = stateDir + "/maintenance"
    public static let maintenanceMaxAge: TimeInterval = 120
    /// Exists from just before the rules are loaded until earlier connections are confirmed dropped.
    public static let statesPendingPath = stateDir + "/states-pending"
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
    public static let pfTokenPath = "/var/run/" + Owner.bundleIDPrefix + ".pftoken"

    public static let maxSessionSeconds: TimeInterval = 24 * 3600
    public static let minSessionSeconds: TimeInterval = 5

    public static let earlyEndPhrase = "I am choosing to go back online now"
    public static let earlyEndWaitSeconds: TimeInterval = 60
    /// After the wait is over the door stays open this long, then closes again.
    public static let earlyEndWindowSeconds: TimeInterval = 300
}
