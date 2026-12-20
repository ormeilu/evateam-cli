def _parse_uint[
    base: Int
](s: String) -> Optional[Int] where base == 10 or base == 16 else "HTTP fields require decimal or hexadecimal digits":
    """Unsigned HTTP fields. Reject overflow before multiplying or adding."""
    guard s != "" else:
        return None
    var value = 0
    for b in s.as_bytes():
        var digit: Int
        if 0x30 <= b <= 0x39:
            digit = Int(b) - 0x30
        elif base == 16 and 0x41 <= b <= 0x46:
            digit = Int(b) - 0x41 + 10
        elif base == 16 and 0x61 <= b <= 0x66:
            digit = Int(b) - 0x61 + 10
        else:
            return None
        guard value < Int.max // base or (value == Int.max // base and digit <= Int.max % base) else:
            return None
        value = value * base + digit
    return value
