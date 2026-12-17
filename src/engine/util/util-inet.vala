/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

namespace Geary.Inet {

private const string HOST_PART_REGEX = """^(?!-)[\p{L}\p{N}-]{1,63}(?<!-)$""";
private const string IPv6_REGEX = """^(([0-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])\.){3}([0-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])$|^(([a-zA-Z]|[a-zA-Z][a-zA-Z0-9\-]*[a-zA-Z0-9])\.)*([A-Za-z]|[A-Za-z][A-Za-z0-9\-]*[A-Za-z0-9])$|^\s*((([0-9A-Fa-f]{1,4}:){7}([0-9A-Fa-f]{1,4}|:))|(([0-9A-Fa-f]{1,4}:){6}(:[0-9A-Fa-f]{1,4}|((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3})|:))|(([0-9A-Fa-f]{1,4}:){5}(((:[0-9A-Fa-f]{1,4}){1,2})|:((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3})|:))|(([0-9A-Fa-f]{1,4}:){4}(((:[0-9A-Fa-f]{1,4}){1,3})|((:[0-9A-Fa-f]{1,4})?:((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}))|:))|(([0-9A-Fa-f]{1,4}:){3}(((:[0-9A-Fa-f]{1,4}){1,4})|((:[0-9A-Fa-f]{1,4}){0,2}:((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}))|:))|(([0-9A-Fa-f]{1,4}:){2}(((:[0-9A-Fa-f]{1,4}){1,5})|((:[0-9A-Fa-f]{1,4}){0,3}:((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}))|:))|(([0-9A-Fa-f]{1,4}:){1}(((:[0-9A-Fa-f]{1,4}){1,6})|((:[0-9A-Fa-f]{1,4}){0,4}:((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}))|:))|(:(((:[0-9A-Fa-f]{1,4}){1,7})|((:[0-9A-Fa-f]{1,4}){0,5}:((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}))|:)))(%.+)?\s*$""";

/**
 * Formats a socket address as a "name:port" string.
 */
public string address_to_string(InetSocketAddress addr) {
    return "%s:%u".printf(addr.address.to_string(), addr.port);
}

/**
 * Determines if a host name or IP address may be one on the Internet.
 *
 * Returns false for names and addresses only used in local networks
 * or on this computer. This doesn't look up names, so also use {@link
 * is_public_address} for the addresses that are actually used.
 */
public bool is_public_host(string name) {
    // See RFC 6761, RFC 6762, RFC 8375 and ICANN's list
    const string[] LOCAL_DOMAINS = {
        "localhost", "localdomain", "local", "internal", "intranet",
        "private", "corp", "home", "lan", "home.arpa", "onion"
    };

    string? host = GLib.Hostname.to_ascii(name);
    if (host == null) {
        return false;
    }
    host = host.down();
    if (host.has_suffix(".")) {
        host = host[0:-1];
    }

    var address = new GLib.InetAddress.from_string(host);
    if (address != null) {
        return is_public_address(address);
    }

    // Names without a domain are looked up in the local one
    string[] labels = host.split(".");
    if (labels.length < 2) {
        return false;
    }
    foreach (string label in labels) {
        if (!GLib.Regex.match_simple("^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?$", label)) {
            return false;
        }
    }

    // Some resolvers also accept addresses such as 127.1 or 0x7f.1,
    // and there are no such top-level domains
    if (GLib.Regex.match_simple("^([0-9]+|0x[0-9a-f]*)$", labels[labels.length - 1])) {
        return false;
    }

    foreach (string domain in LOCAL_DOMAINS) {
        if (host == domain || host.has_suffix("." + domain)) {
            return false;
        }
    }
    return true;
}

/** Determines if an address is for a host on the Internet. */
public bool is_public_address(GLib.InetAddress address) {
    if (address.is_any ||
        address.is_loopback ||
        address.is_link_local ||
        address.is_site_local ||
        address.is_multicast) {
        return false;
    }

    unowned uint8[] bytes = address.to_bytes();
    bytes.length = (int) address.get_native_size();
    if (address.family == IPV4) {
        return is_public_ipv4(bytes[0], bytes[1], bytes[2]);
    }

    // Only 2000::/3 is in use, apart from those for IPv4 addresses
    if ((bytes[0] & 0xe0) == 0x20) {
        if (bytes[0] == 0x20 && bytes[1] == 0x02) {
            // 6to4
            return is_public_ipv4(bytes[2], bytes[3], bytes[4]);
        }
        bool is_special = (
            // Teredo and others, documentation
            (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] < 0x02) ||
            (bytes[0] == 0x20 && bytes[1] == 0x01 &&
             bytes[2] == 0x0d && bytes[3] == 0xb8)
        );
        return !is_special;
    }
    if (bytes[0] == 0x00 && bytes[1] == 0x64 &&
        bytes[2] == 0xff && bytes[3] == 0x9b) {
        // NAT64, 64:ff9b::/96
        for (int i = 4; i < 12; i++) {
            if (bytes[i] != 0) {
                return false;
            }
        }
        return is_public_ipv4(bytes[12], bytes[13], bytes[14]);
    }
    return false;
}

// See the IANA IPv4 Special-Purpose Address Registry
private bool is_public_ipv4(uint8 a, uint8 b, uint8 c) {
    return !(
        a == 0 || a == 10 || a == 127 || a >= 224 ||
        (a == 100 && (b & 0xc0) == 64) ||
        (a == 169 && b == 254) ||
        (a == 172 && (b & 0xf0) == 16) ||
        (a == 192 && b == 168) ||
        (a == 192 && b == 0 && (c == 0 || c == 2)) ||
        (a == 198 && (b == 18 || b == 19)) ||
        (a == 198 && b == 51 && c == 100) ||
        (a == 203 && b == 0 && c == 113)
    );
}

/**
 * Determines if a string represents a valid host name or IP address.
 *
 * This function validates a host name or IP address for display,
 * i.e. without IDN or URI encoding. It simply performs a syntactic
 * check, it does not attempt to resolve the host name. Note that both
 * valid IPv4 addresses (such as "123.0.10.100") and invalid IPv4
 * addresses (such as "123" or "555.123.456.789") are valid host
 * names, so it is not possible to determine if an IPv4 address is
 * invalid.
 */
public bool is_valid_display_host(owned string? name) {
    bool is_valid = false;
    if (!Geary.String.is_empty(name)) {
        // Check for a valid host name validation here is a modified version of:
        // http://stackoverflow.com/questions/2532053/validate-a-hostname-string
        if (name.length <= 253) {
            if (name[name.length - 1] == '.')
                name = name[0:-1];
            try {
                Regex part_regex = new Regex(HOST_PART_REGEX);
                is_valid = true;
                foreach (string part in name.split(".")) {
                    if (!part_regex.match(part)) {
                        is_valid = false;
                        break;
                    }
                }
            } catch (Error err) {
                debug("Error validating as host name: %s", err.message);
            }
        }

        // Check for a IPv6 address
        if (!is_valid) {
            try {
                Regex address_regex = new Regex(
                    IPv6_REGEX, RegexCompileFlags.CASELESS
                );
                is_valid = address_regex.match(name);
            } catch (Error err) {
                debug("Error validating as IPv6 address: %s", err.message);
            }
        }
    }
    return is_valid;
}

}

