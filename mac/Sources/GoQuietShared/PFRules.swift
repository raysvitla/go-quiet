import Foundation

public enum PFRules {
    /// Everything off except loopback and the plumbing that keeps the Mac's
    /// address alive (DHCP, IPv6 neighbour discovery), so the network is ready
    /// the second the session ends. `block return` makes apps fail at once
    /// instead of hanging on a timeout. None of these rules creates pf state.
    public static let text = """
    # Go Quiet: offline until the session ends. Loaded into anchor \(GQ.pfAnchor).
    pass quick on lo0 all no state
    pass out quick inet proto udp from any port 68 to any port 67 no state
    pass in quick inet proto udp from any port 67 to any port 68 no state
    pass quick inet6 proto ipv6-icmp all icmp6-type { 133, 134, 135, 136 } no state
    block return out quick all
    block drop in quick all

    """

    /// pfctl prints rules one per line. Normalise spacing, keep the order: with `quick`, order is meaning.
    public static func ruleList(_ pfctlOutput: String) -> [String] {
        pfctlOutput.split(separator: "\n").map {
            $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        }.filter { !$0.isEmpty }
    }

    /// Decide what the live pf configuration means. Pure, so it can be tested.
    /// - expected: the rules as pfctl prints them after parsing our rule file (`pfctl -nvf`).
    /// - anchor: `pfctl -a <anchor> -sr`. main: `pfctl -sr`. info: `pfctl -s info`.
    /// - siblings: `pfctl -a com.apple -s Anchors`. interfaces: `pfctl -s Interfaces -v`.
    /// nil for any command that failed. Anything not positively confirmed is "unverified".
    public static func judge(expected: String?, anchor: String?, main: String?, info: String?, siblings: String?, interfaces: String?) -> Enforcement {
        guard let anchor else { return .off }
        let loaded = ruleList(anchor)
        guard loaded.contains("block return out quick all"), loaded.contains("block drop in quick all") else { return .off }
        guard let info else { return .unverified("pf status could not be read") }
        guard info.split(separator: "\n").contains(where: { $0.hasPrefix("Status: Enabled") }) else { return .off }

        guard let expected, !ruleList(expected).isEmpty else { return .unverified("the rule file could not be parsed for comparison") }
        guard loaded == ruleList(expected) else { return .unverified("the loaded rules differ from the ones Go Quiet wrote") }

        guard let main else { return .unverified("the main pf ruleset could not be read") }
        let lines = ruleList(main)
        guard let at = lines.firstIndex(of: "anchor \"\(GQ.pfParentAnchor)/*\" all") else {
            return .unverified("another firewall tool has replaced the main pf ruleset, so the block rules are not evaluated")
        }
        if lines[..<at].contains(where: { $0.hasPrefix("pass") && $0.contains(" quick") }) {
            return .unverified("a rule in the main pf ruleset lets traffic through before the block is reached")
        }
        // An anchor evaluated earlier may hold a quick pass. We do not read other tools' anchors, so we do not vouch.
        if let earlier = lines[..<at].first(where: { $0.hasPrefix("anchor ") }) {
            return .unverified("the main pf ruleset evaluates another anchor first (\(earlier))")
        }
        guard let siblings else { return .unverified("the other pf anchors could not be listed") }
        let ahead = siblings.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix(GQ.pfParentAnchor + "/") && $0 < GQ.pfAnchor }
        if let first = ahead.first { return .unverified("pf anchor \(first) is evaluated before the block") }

        guard let interfaces else { return .unverified("pf's interface list could not be read") }
        let skipped = interfaces.split(separator: "\n").filter { $0.contains("(skip)") }
            .compactMap { $0.split(separator: " ").first.map(String.init) }.filter { $0 != "lo0" }
        if let first = skipped.first { return .unverified("pf is set to skip interface \(first)") }
        return .enforced
    }
}
