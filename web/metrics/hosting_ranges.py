#!/usr/bin/env python3
"""Every IPv4 range announced by an organisation that rents out machines.

datacenter.json is a list somebody keeps, and it kept losing: on 2026-12-03
all seven of the day's "visitors" were machines on Google Cloud, Private
Layer, EGIHosting, Maxihost, Clouvider, DigitalOcean and Datacamp, none of
them in the list. The registry's record of who announces an address needs no
keeping. DB-IP's free ASN table (CC BY 4.0, https://db-ip.com) is that record;
this reads its CSV and writes the ranges whose organisation name matches
datacenter.json's "hosting_org" as a flat file of little-endian uint32
(start, end) pairs, sorted and merged, that the server (server/datacenter.js)
and the log count (marracat_metrics.py) both search. The owner dashboard
makes the same judgement for its other sites (owner-dashboard
crease_metrics.HOSTING_ORG); the pattern started as a copy of that one.

    hosting_ranges.py <dbip-asn-lite.csv.gz> <out.bin>

web/deploy.sh runs it on the droplet: it keeps the CSV, fetches a new one when
that is over 35 days old, and rebuilds the ranges on every deploy, since the
pattern can change with one. No file = the rule is skipped and the list still
applies. IPv4 only: marracat.com has no AAAA record.
"""
import array
import csv
import gzip
import io
import ipaddress
import json
import os
import re
import sys
import tempfile

LIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "datacenter.json")
# Fewer ranges than this means the table or the pattern is broken, not that
# the world's clouds shrank (2026-12: about 100,000).
MIN_RANGES = 20_000


def rules(path=LIST):
    """(compiled organisation pattern, AS numbers never judged by name)."""
    with open(path) as f:
        data = json.load(f)
    return re.compile(data["hosting_org"], re.I), frozenset(data.get("people_asns", []))


def build(rows, pattern, people_asns=frozenset()):
    """Sorted, merged [(start, end)] of the IPv4 rows whose organisation rents
    out machines. rows: (start ip, end ip, AS number, organisation)."""
    found = []
    for row in rows:
        if len(row) < 4 or ":" in row[0]:
            continue
        try:
            asn = int(row[2])
            start, end = int(ipaddress.IPv4Address(row[0])), int(ipaddress.IPv4Address(row[1]))
        except ValueError:
            continue
        if asn in people_asns or end < start or not pattern.search(row[3]):
            continue
        found.append((start, end))
    found.sort()
    merged = []
    for start, end in found:
        if merged and start <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def pack(ranges):
    flat = array.array("I", [n for r in ranges for n in r])
    if flat.itemsize != 4:
        raise RuntimeError("this Python's unsigned int is not 4 bytes")
    if sys.byteorder != "little":
        flat.byteswap()
    return flat.tobytes()


def unpack(data):
    """The flat (start, end, start, end, ...) array a packed file holds."""
    flat = array.array("I")
    flat.frombytes(data[:len(data) - len(data) % 8])
    if sys.byteorder != "little":
        flat.byteswap()
    return flat


def contains(flat, ip):
    """Whether a dotted IPv4 address falls in a range of an unpacked array."""
    try:
        n = int(ipaddress.IPv4Address(ip))
    except ValueError:
        return False
    lo, hi = 0, len(flat) // 2
    while lo < hi:
        mid = (lo + hi) // 2
        if flat[2 * mid] <= n:
            lo = mid + 1
        else:
            hi = mid
    return lo > 0 and n <= flat[2 * lo - 1]


def main(source, out):
    pattern, people = rules()
    with gzip.open(source, "rt", encoding="utf-8", errors="replace", newline="") as f:
        ranges = build(csv.reader(f), pattern, people)
    flat = unpack(pack(ranges))
    # 8.8.8.8 is Google's; 1.1.1.1 is Cloudflare's, which carries people.
    if len(ranges) < MIN_RANGES or not contains(flat, "8.8.8.8") or contains(flat, "1.1.1.1"):
        raise SystemExit(f"refusing to write {out}: {len(ranges)} ranges do not look like the hosting networks")
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(out)))
    with io.open(fd, "wb") as f:
        f.write(pack(ranges))
    os.chmod(tmp, 0o644)
    os.replace(tmp, out)
    print(f"{len(ranges)} hosting ranges -> {out}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    main(sys.argv[1], sys.argv[2])
