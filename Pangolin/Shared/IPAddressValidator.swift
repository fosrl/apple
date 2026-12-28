import Foundation
import Darwin

enum IPAddressValidator {
    /// Returns true if the string is empty/whitespace-only or a valid IPv4 or IPv6 address.
    static func isValid(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return trimmed.withCString { cString in
            var addr = in_addr()
            if inet_pton(AF_INET, cString, &addr) == 1 { return true }
            var addr6 = in6_addr()
            return inet_pton(AF_INET6, cString, &addr6) == 1
        }
    }
}

extension IPAddressValidator {
    /// Checks a DNS server given as an IP address with an optional port, as olm accepts it:
    /// "10.0.0.53", "10.0.0.53:5353", "fd00::1" or "[fd00::1]:53". Returns whether the
    /// address is IPv4, or nil if the string isn't such a server.
    static func dnsServerIsIPv4(_ string: String) -> Bool? {
        let server = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if server.isEmpty { return nil }
        if server.hasPrefix("[") {
            guard let close = server.firstIndex(of: "]") else { return nil }
            let host = String(server[server.index(after: server.startIndex)..<close])
            let rest = server[server.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), isPort(rest.dropFirst()) else { return nil }
            }
            return addressIsIPv4(host)
        }
        if let isIPv4 = addressIsIPv4(server) {
            return isIPv4
        }
        // An IPv4 address and a port. An IPv6 address with a port needs brackets.
        let parts = server.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, isPort(parts[1]), addressIsIPv4(String(parts[0])) == true else {
            return nil
        }
        return true
    }

    /// True for an IPv4 address, false for an IPv6 one, nil for anything else.
    private static func addressIsIPv4(_ host: String) -> Bool? {
        host.withCString { cString in
            var addr = in_addr()
            if inet_pton(AF_INET, cString, &addr) == 1 { return true }
            var addr6 = in6_addr()
            return inet_pton(AF_INET6, cString, &addr6) == 1 ? false : nil
        }
    }

    private static func isPort(_ text: Substring) -> Bool {
        guard let port = UInt16(text) else { return false }
        return port > 0
    }
}
