#!/usr/bin/env python3
"""Read-only parser for AndroidX DataStore Preferences protobuf.

Purpose: inspect a local copy of
  files/datastore/dshmobile_settings.preferences_pb
and print ONLY the whitelisted boolean keys used by the CH-A Android LAN
direct-connect re-verification:
  lanDirectEnabled, srflxEnabled, diagnosticLogging

It never touches a device, never network, never writes files, and never prints
other preference keys (which may contain session IDs or other user data).

Usage:
  python read_android_datastore_bool.py <local.preferences_pb>

Exit codes:
  0 = parsed (missing keys printed as ABSENT)
  2 = unreadable/invalid input or unsupported layout
"""
import sys

TARGETS = ("lanDirectEnabled", "srflxEnabled", "diagnosticLogging")
MAX_BYTES = 4 * 1024 * 1024


def read_varint(buf, pos):
    shift = 0
    result = 0
    while True:
        if pos >= len(buf) or shift > 63:
            raise ValueError("varint out of range")
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if not (b & 0x80):
            return result, pos
        shift += 7


def skip_field(buf, pos, wire):
    if wire == 0:
        _, pos = read_varint(buf, pos)
        return pos
    if wire == 1:
        if pos + 8 > len(buf):
            raise ValueError("fixed64 out of range")
        return pos + 8
    if wire == 2:
        n, pos = read_varint(buf, pos)
        if pos + n > len(buf):
            raise ValueError("length-delimited out of range")
        return pos + n
    if wire == 5:
        if pos + 4 > len(buf):
            raise ValueError("fixed32 out of range")
        return pos + 4
    raise ValueError("unsupported wire type %d" % wire)


def iter_fields(buf):
    pos = 0
    while pos < len(buf):
        tag, pos = read_varint(buf, pos)
        field = tag >> 3
        wire = tag & 7
        if field == 0:
            raise ValueError("field number 0")
        if wire == 2:
            n, pos = read_varint(buf, pos)
            if pos + n > len(buf):
                raise ValueError("length-delimited out of range")
            yield field, wire, buf[pos:pos + n]
            pos += n
        elif wire == 0:
            v, pos = read_varint(buf, pos)
            yield field, wire, v
        else:
            start = pos
            pos = skip_field(buf, pos, wire)
            yield field, wire, buf[start:pos]


def parse_value(buf):
    """Return ('boolean', bool) for Value.boolean, ('string', str), or None."""
    for field, wire, payload in iter_fields(buf):
        if field == 1 and wire == 0:
            return ("boolean", bool(payload))
        if field == 5 and wire == 2:
            return ("string", payload.decode("utf-8", "replace"))
    return (None, None)


def parse_map_entry(entry):
    key = None
    value = None
    for field, wire, payload in iter_fields(entry):
        if field == 1 and wire == 2:
            key = payload.decode("utf-8", "replace")
        elif field == 2 and wire == 2:
            value = parse_value(payload)
    return key, value


def main(argv):
    if len(argv) != 2:
        print("usage: read_android_datastore_bool.py <local.preferences_pb>")
        return 2
    path = argv[1]
    try:
        with open(path, "rb") as f:
            data = f.read(MAX_BYTES + 1)
    except OSError as exc:
        print("ERROR: cannot read file: %s" % exc)
        return 2
    if len(data) > MAX_BYTES:
        print("ERROR: file too large")
        return 2
    found = {}
    try:
        for field, wire, payload in iter_fields(data):
            if field != 1 or wire != 2:
                continue
            key, value = parse_map_entry(payload)
            if key in TARGETS and value is not None:
                found[key] = value
    except ValueError as exc:
        print("ERROR: invalid preferences protobuf: %s" % exc)
        return 2
    for key in TARGETS:
        if key not in found:
            print("%s=ABSENT" % key)
        elif found[key][0] == "boolean":
            print("%s=%s" % (key, "true" if found[key][1] else "false"))
        else:
            # Unexpected type for a boolean key: report type only, not value.
            print("%s=UNEXPECTED_TYPE" % key)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
