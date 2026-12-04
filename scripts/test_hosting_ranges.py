"""Networks that rent out machines, from the registry's own record of who
announces an address (web/metrics/hosting_ranges.py; 2026-12-03, when all
seven of the day's "visitors" were machines on hosts datacenter.json lacked)."""
import gzip, os, sys, tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "web/metrics"))
import hosting_ranges as hr
import marracat_metrics as mm

# DB-IP's rows for that morning's addresses, and for people who must stay.
ROWS = [
    ("1.1.1.0", "1.1.1.255", "13335", "Cloudflare, Inc."),              # WARP exits: people
    ("45.131.192.0", "45.131.195.255", "262287", "Maxihost LTDA"),
    ("46.19.136.0", "46.19.143.255", "51852", "Private Layer INC"),
    ("46.101.128.0", "46.101.255.255", "14061", "DigitalOcean, LLC"),
    ("46.102.0.0", "46.102.0.255", "14061", "DigitalOcean, LLC"),       # adjacent: merged
    ("74.105.0.0", "74.105.255.255", "701", "Verizon Business"),
    ("136.116.0.0", "136.119.255.255", "396982", "Google LLC"),
    ("136.32.0.0", "136.63.255.255", "16591", "Google Fiber Inc."),     # home internet
    ("146.75.0.0", "146.75.255.255", "54113", "Fastly, Inc."),          # Private Relay exits
    ("172.56.0.0", "172.59.255.255", "21928", "T-Mobile USA, Inc."),
    ("192.177.172.0", "192.177.173.255", "6079", "RCN"),                # EGIHosting, announced by RCN
    ("200.162.146.0", "200.162.146.255", "62240", "Clouvider Limited"),
    ("205.188.36.0", "205.188.39.255", "212238", "Datacamp Limited"),
    ("2a03:b0c0::", "2a03:b0c0:ffff:ffff:ffff:ffff:ffff:ffff", "14061", "DigitalOcean, LLC"),
    ("not an address", "x", "y", "Hosting"), ("9.9.9.9",),
]


def table():
    pattern, people = hr.rules()
    return hr.build(ROWS, pattern, people), pattern, people


def test_the_list_names_hosts_by_what_they_call_themselves():
    ranges, pattern, people = table()
    assert 54113 in people and 13335 in people
    flat = hr.unpack(hr.pack(ranges))
    for ip in ("136.116.116.163", "46.19.136.251", "45.131.193.216", "200.162.146.15", "46.101.164.72", "205.188.37.45"):
        assert hr.contains(flat, ip), ip
    # People: phone and home networks, Google Fiber, and the edge networks
    # iCloud Private Relay and WARP leave through, whatever their name says.
    for ip in ("74.105.101.195", "172.56.35.227", "136.40.1.1", "146.75.128.1", "1.1.1.1", "192.177.172.9",
               "46.19.135.255", "46.19.144.0", "0.0.0.0", "255.255.255.255", "2a03:b0c0::1", "", "nonsense"):
        assert not hr.contains(flat, ip), ip
    # Sorted and merged: DigitalOcean's two touching rows are one range.
    assert ranges == sorted(ranges) and len(ranges) == 6
    assert (int.from_bytes(bytes([46, 101, 128, 0]), "big"), int.from_bytes(bytes([46, 102, 0, 255]), "big")) in ranges
    assert not hr.contains(hr.unpack(b""), "8.8.8.8")


def test_the_file_is_refused_when_it_does_not_look_like_the_hosts():
    with tempfile.TemporaryDirectory() as d:
        src, out = os.path.join(d, "asn.csv.gz"), os.path.join(d, "ranges.bin")
        with gzip.open(src, "wt", newline="") as f:
            f.write("".join(",".join(f'"{c}"' for c in r) + "\n" for r in ROWS))
        try:
            hr.main(src, out)
        except SystemExit as e:
            assert "refusing" in str(e)
        else:
            raise AssertionError("a table of six ranges was written")
        assert not os.path.exists(out) and os.listdir(d) == ["asn.csv.gz"]


def test_the_log_count_refuses_them_and_keeps_the_carve_outs():
    ranges, _pattern, _people = table()
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, "ranges.bin")
        Path(path).write_bytes(hr.pack(ranges))
        was = mm.HOSTING
        mm.HOSTING = mm._load_hosting(path)
        mm._datacenter.cache_clear()
        try:
            for ip in ("136.116.116.163", "46.19.136.251", "45.131.193.216", "200.162.146.15", "46.101.164.72",
                       "205.188.37.45", "192.177.172.9"):  # the last by datacenter.json's EGIHosting block
                assert mm._datacenter(ip), ip
            for ip in ("74.105.101.195", "172.56.35.227", "35.146.7.153", "146.75.128.1"):
                assert not mm._datacenter(ip), ip
        finally:
            mm.HOSTING = was
            mm._datacenter.cache_clear()
    # No file on the box: the rule is skipped, the list still applies.
    assert len(mm._load_hosting("/nonexistent/ranges.bin")) == 0
    assert mm._datacenter("119.28.133.79") and mm._datacenter("192.177.172.9")
