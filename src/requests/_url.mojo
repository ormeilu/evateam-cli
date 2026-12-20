# URL parser — pure Mojo.
#
# Parses absolute HTTP URLs into scheme/host/port/path/query/fragment.
# Implements percent-encoding for query strings and form bodies.

from ._numbers import _parse_uint
from .exceptions import InvalidURL, UnsupportedScheme


struct URL(Movable, Writable):
    """A parsed absolute HTTP URL.

    Fields are all owned Strings. ``port`` defaults to 80 for http if absent.
    """

    var scheme: String
    var host: String
    var port: Int
    var path: String
    var query: String
    var fragment: String

    def __init__(out self):
        self.scheme = "http"
        self.host = ""
        self.port = 80
        self.path = "/"
        self.query = ""
        self.fragment = ""

    def request_target(self) -> String:
        """The request target for the HTTP request line (path [+ '?' + query])."""
        if self.query.byte_length() > 0:
            return self.path + "?" + self.query
        return self.path

    def is_ipv6_literal(self) -> Bool:
        """True if ``host`` is an IPv6 literal (contains a ``:``).

        Stored WITHOUT brackets (RFC 3986 authority form is ``[::1]``, but we store the bare
        ``::1`` for handing to DNS/connect); ``host_header``/``origin`` re-add the brackets per
        RFC 7230 §5.5.
        """
        return ":" in self.host

    def _display_host(self) -> String:
        """The host as it should appear in a Host header / origin URL — bracketed for IPv6
        literals (``::1`` → ``[::1]``), unchanged otherwise."""
        if self.is_ipv6_literal():
            return "[" + self.host + "]"
        return self.host

    def origin(self) -> String:
        """``scheme://host[:port]`` (omits default ports 80/443)."""
        if (self.scheme == "http" and self.port == 80) or (self.scheme == "https" and self.port == 443):
            return self.scheme + "://" + self._display_host()
        return self.scheme + "://" + self._display_host() + ":" + String(self.port)

    def host_header(self) -> String:
        """Host header value (host[:port] if non-default for the scheme)."""
        if (self.scheme == "http" and self.port == 80) or (self.scheme == "https" and self.port == 443):
            return self._display_host()
        return self._display_host() + ":" + String(self.port)

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.origin(), self.path)


def parse_url(raw: String) raises -> URL:
    """Parse an absolute ``http://host[:port][/path][?query][#fragment]`` URL.

    Raises ``InvalidURL`` on malformed input and ``UnsupportedScheme`` for non-http schemes.
    """
    var s = raw
    var u = URL()

    # scheme://
    guard case .some(var sep) = s.find("://") else:
        raise InvalidURL(String(t"URL missing scheme (use http://): {raw}"))
    u.scheme = _to_lower(String(s[byte=0:sep]))

    guard u.scheme == "http" or u.scheme == "https" else:
        raise UnsupportedScheme(
            String(t"scheme '{u.scheme}' not supported (only http/https)"),
            scheme=u.scheme,
        )

    var rest_start = sep + 3  # skip "://"
    var rest = String(s[byte=rest_start:])

    # fragment
    if case .some(var frag_pos) = rest.find("#"):
        u.fragment = String(rest[byte = frag_pos + 1 :])
        var sliced = String(rest[byte=0:frag_pos])
        rest = sliced

    # query
    if case .some(var q_pos) = rest.find("?"):
        u.query = String(rest[byte = q_pos + 1 :])
        var sliced = String(rest[byte=0:q_pos])
        rest = sliced

    # path
    var authority: String
    if case .some(var p_pos) = rest.find("/"):
        authority = String(rest[byte=0:p_pos])
        u.path = String(rest[byte=p_pos:])
    else:
        authority = rest
        u.path = "/"

    # authority = host[:port], where host may be a bracketed IPv6 literal: [::1] or [::1]:8080
    # (RFC 3986). We store the host WITHOUT brackets (bare "::1"), used directly for DNS/connect.
    guard authority != "" else:
        raise InvalidURL(String(t"URL missing host: {raw}"))

    u.port = 443 if u.scheme == "https" else 80
    if authority.startswith("["):
        guard case .some(var close) = authority.find("]") else:
            raise InvalidURL(String(t"URL has unterminated '[' in host: {raw}"))
        u.host = String(authority[byte=1:close])
        var suffix = String(authority[byte = close + 1 :])
        if suffix != "":
            guard suffix.startswith(":") else:
                raise InvalidURL(String(t"URL has garbage after IPv6 host: {raw}"))
            u.port = _parse_port(String(suffix[byte=1:]))
    elif case .some(var colon) = authority.find(":"):
        u.host = String(authority[byte=0:colon])
        u.port = _parse_port(String(authority[byte = colon + 1 :]))
    else:
        u.host = authority

    return u^


# --- Query string + form encoding -----------------------------------------


def url_encode(s: String) -> String:
    """Percent-encode a string for use in query strings / form bodies.

    Unreserved characters (A-Z a-z 0-9 - _ . ~) pass through; everything else is %XX-encoded. Space -> +.
    """
    var out = String()
    var sp = s.unsafe_ptr()
    var n = s.byte_length()
    var hex = "0123456789ABCDEF"
    var hp = hex.unsafe_ptr()
    for i in range(n):
        var b = sp[unsafe_offset=i]
        if _is_unreserved(b):
            out += String(Codepoint(unsafe_unchecked_codepoint=UInt32(b)))
        elif b == 0x20:  # space -> '+'
            out += "+"
        else:
            out += "%"
            out += String(Codepoint(unsafe_unchecked_codepoint=UInt32(hp[unsafe_offset=(b >> 4) & 0x0F])))
            out += String(Codepoint(unsafe_unchecked_codepoint=UInt32(hp[unsafe_offset=b & 0x0F])))
    return out


def build_query_string(params: Dict[String, String]) -> String:
    """Build a ``key=value&key=value`` query string from a dict, percent-encoding both sides."""
    var parts: List[String] = []
    for entry in params.items():
        parts.append(url_encode(entry.key) + "=" + url_encode(entry.value))
    return "&".join(parts)


# --- Helpers --------------------------------------------------------------


def _is_unreserved(b: UInt8) -> Bool:
    # A-Z a-z 0-9 - _ . ~
    if b >= 0x41 and b <= 0x5A:
        return True
    if b >= 0x61 and b <= 0x7A:
        return True
    if b >= 0x30 and b <= 0x39:
        return True
    if b == 0x2D or b == 0x5F or b == 0x2E or b == 0x7E:
        return True
    return False


def _parse_port(s: String) raises InvalidURL -> Int:
    guard case .some(var port) = _parse_uint[10](s) else:
        raise InvalidURL(String(t"URL has invalid port: {s}"))
    guard 1 <= port <= 65535 else:
        raise InvalidURL(String(t"URL has invalid port: {s}"))
    return port


def _to_lower(s: String) -> String:
    """Lowercase an ASCII string (non-ASCII codepoints pass through unchanged)."""
    var out = String()
    for cp in s.codepoints():
        var i = Int(cp)
        if i >= 65 and i <= 90:
            out += String(Codepoint(unsafe_unchecked_codepoint=UInt32(i + 32)))
        else:
            out += String(Codepoint(unsafe_unchecked_codepoint=UInt32(i)))
    return out
