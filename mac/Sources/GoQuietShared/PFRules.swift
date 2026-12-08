import Foundation

public enum PFRules {
    /// Everything off except loopback and the plumbing that keeps the Mac's
    /// address alive (DHCP, IPv6 neighbour discovery), so the network is ready
    /// the second the session ends. `block return` makes apps fail at once
    /// instead of hanging on a timeout.
    public static let text = """
    # Go Quiet: offline until the session ends. Loaded into anchor \(GQ.pfAnchor).
    pass quick on lo0 all no state
    pass out quick inet proto udp from any port 68 to any port 67 no state
    pass in quick inet proto udp from any port 67 to any port 68 no state
    pass quick inet6 proto ipv6-icmp all icmp6-type { 133, 134, 135, 136 } no state
    block return out quick all
    block drop in quick all

    """
}
