// ┌──────────────────────────────────────────────────────────────────────────┐
// │ OWNER CONFIG. The only file a new owner edits to build and sign Go Quiet. │
// └──────────────────────────────────────────────────────────────────────────┘
//
// 1. teamID: your Apple Developer team ID (10 characters, developer.apple.com > Membership).
//    You need a "Developer ID Application" certificate for that team in your keychain.
// 2. bundleIDPrefix: a reverse-DNS ID you own. The app gets this ID and the helper gets
//    "<prefix>.helper". The same strings name the launchd job, the helper's file and the pf token file.
//
// scripts/build.sh reads both values from this file: it signs with them, writes the app
// ID into Info.plist and refuses to build while either value is still a placeholder.
// The helper and the app compile the values in, so trust is fixed at build time.
//
// After you change them, an earlier helper installed under other IDs is not replaced.
// Remove it with its own `--uninstall` (see HANDOFF.md).

public enum Owner {
    public static let teamID = "SET_TEAM_ID"
    public static let bundleIDPrefix = "com.example.goquiet"
}
