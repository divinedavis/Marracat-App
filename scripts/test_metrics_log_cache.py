"""The dashboard job reads each compressed nginx log once (web/metrics/
marracat_metrics.py, LOG_CACHE).

2026-12-16: the job read all 50 days of logs every five minutes. A crawler
left 3.5 million lines in the logs of 12/9 and 12/10, a run went from 4
minutes to 12, and the runs ran back to back on the droplet's one CPU for a
week (a web deploy waits for the running one, and that wait ended a deploy
half way). A kept copy holds only the lines the count can use, and must give
exactly the numbers the log itself gives.
"""
import gzip
import os
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "web/metrics"))
import marracat_metrics as mm

CHROME = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36"
OLD_CHROME = CHROME.replace("Chrome/150", "Chrome/120")
IPHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
APP = "Marracat/221 channel/appstore iOS/26.4"
LINE = 'marracat.com {ip} - - [{day}/Dec/2026:15:{mi:02d}:00 +0000] "{method} {path} HTTP/2.0" {status} 100 "{ref}" "{ua}"\n'


def row(day, ip, path, ua=CHROME, method="GET", status=200, mi=0, ref="https://marracat.com/"):
    return LINE.format(day=day, ip=ip, path=path, ua=ua, method=method, status=status, mi=mi, ref=ref)


def a_day(day):
    """One day's log with every kind of line: ones the count uses and ones it drops."""
    used = [
        row(day, "71.190.10.4", "/", ua=IPHONE),                      # a page a visitor landed on
        row(day, "71.190.10.4", "/api/catalog", ua=IPHONE, mi=1),     # the storefront ran: a visitor
        row(day, "71.190.10.4", "/api/products/abc", ua=IPHONE, mi=2),  # a product view
        row(day, "71.190.10.4", "/api/catalog?o=1", ua=IPHONE, mi=3),  # the owner's mark rides on the line
        row(day, "98.113.4.7", "/p/bfyne-1", mi=4),
        row(day, "98.113.4.7", "/api/catalog", status=304, mi=5),
        row(day, "72.229.1.9", "/catalog-v3.json", ua=APP, mi=6),     # an app launch
        row(day, "72.229.1.9", "/api/mobile/home", ua=APP, method="POST", mi=7),  # the app, any request
        row(day, "49.51.242.33", "/api/catalog", mi=8),               # a server: kept for the burst rule
    ]
    dropped = [
        row(day, "71.190.10.4", "/assets/index-abc.js", ua=IPHONE),
        row(day, "71.190.10.4", "/assets/manrope-latin.woff2", ua=IPHONE),
        row(day, "71.190.10.4", "/api/events", ua=IPHONE, method="POST", status=204),
        row(day, "71.190.10.4", "/api/monitor", ua=IPHONE, method="POST", status=204),
        row(day, "71.190.10.4", "/api/products/abc", ua=IPHONE, status=404),
        row(day, "71.190.10.4", "/api/products/abc/stock", ua=IPHONE, status=304),
        row(day, "66.249.66.1", "/p/x", ua="Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"),
        row(day, "152.163.233.9", "/api/catalog", ua=OLD_CHROME),
        row(day, "203.0.113.5", "/api/catalog", ua="curl/8.5.0"),
        row(day, "203.0.113.5", "/p/x", status=500),
        "not a log line at all\n",
        'caprecruiting.com 71.190.10.4 - - [%02d/Dec/2026:15:00:00 +0000] "GET / HTTP/2.0" 200 100 "-" "%s"\n' % (day, CHROME),
    ]
    # Interleaved, so order inside a file matters to the test as it does to the count.
    out = []
    for i in range(max(len(used), len(dropped))):
        out += used[i:i + 1] + dropped[i:i + 1]
    return out, used


def logs(days_gz=(9, 10), day_1=11, today=12):
    """site.log (today), site.log.1 (yesterday, plain) and one .gz per older day."""
    d = Path(tempfile.mkdtemp())
    kept_lines = {}
    (d / "site.log").write_text("".join(a_day(today)[0]))
    (d / "site.log.1").write_text("".join(a_day(day_1)[0]))
    for n, day in enumerate(reversed(days_gz), start=2):
        lines, used = a_day(day)
        with gzip.open(d / f"site.log.{n}.gz", "wt") as f:
            f.write("".join(lines))
        kept_lines[f"site.log.{n}.gz"] = used
    return d, kept_lines


DEFAULT_CACHE = mm.LOG_CACHE


def count(d, cache):
    mm.SHARED_LOG, mm.SITE_LOG, mm.LOG_CACHE = str(d / "none.log"), str(d / "site.log"), cache
    try:
        return mm.collect_log(set(), {"72.229.1.9"})
    finally:
        mm.LOG_CACHE = DEFAULT_CACHE     # other test files count logs too


def test_a_kept_log_counts_exactly_as_the_log_itself():
    d, _ = logs()
    plain = count(d, "")
    assert plain[0] and plain[1] and plain[2], plain   # app, visitors and product views all present
    cache = str(d / "cache")
    first = count(d, cache)       # writes the copies
    second = count(d, cache)      # reads them
    assert first == plain
    assert second == plain


def test_a_kept_copy_holds_only_the_lines_the_count_uses():
    d, kept_lines = logs()
    cache = d / "cache"
    count(d, str(cache))
    copies = sorted(cache.iterdir())
    assert len(copies) == 2, copies          # one per compressed log; today's and yesterday's are read as they are
    held = sorted(line for c in copies for line in gzip.open(c, "rt", encoding="utf-8"))
    assert held == sorted(line for used in kept_lines.values() for line in used)
    assert not any("/assets/" in line or "POST /api/events" in line or "caprecruiting" in line for line in held)
    assert all(oct(c.stat().st_mode & 0o777) == "0o600" for c in copies)
    assert oct(cache.stat().st_mode & 0o777) == "0o700"


def test_every_line_the_count_uses_passes_the_keep_rule():
    """_counts is asked of every line before anything is counted. If it ever
    refused a line the count would have used, both paths would lose it
    together and the test above could not tell: so check it line by line."""
    lines, used = a_day(9)
    passed = [l for l in lines if (m := mm.LINE.match(l)) and mm._counts(m)]
    assert passed == [l for l in lines if l in used]


def test_the_nightly_rename_keeps_the_copy_and_a_new_log_gets_its_own():
    d, _ = logs()
    cache = d / "cache"
    count(d, str(cache))
    before = {c.name: c.stat().st_mtime_ns for c in cache.iterdir()}
    # logrotate: every file moves up one, keeping its size and time; yesterday's is compressed.
    for n in (3, 2):
        os.rename(d / f"site.log.{n}.gz", d / f"site.log.{n + 1}.gz")
    with open(d / "site.log.1", "rb") as src, gzip.open(d / "site.log.2.gz", "wb") as dst:
        dst.write(src.read())
    os.rename(d / "site.log", d / "site.log.1")
    (d / "site.log").write_text("".join(a_day(13)[0]))
    plain = count(d, "")
    assert count(d, str(cache)) == plain
    after = {c.name: c.stat().st_mtime_ns for c in cache.iterdir()}
    assert len(after) == 3
    assert all(after[name] == at for name, at in before.items()), "the two older logs were read again"


def test_a_copy_whose_log_is_gone_is_deleted_and_so_is_a_half_written_one():
    d, _ = logs()
    cache = d / "cache"
    count(d, str(cache))
    (cache / "tmpleftover").write_text("half")
    os.unlink(d / "site.log.3.gz")
    count(d, str(cache))
    names = [c.name for c in cache.iterdir()]
    assert len(names) == 1 and "tmpleftover" not in names, names


def test_a_change_to_the_rules_reads_every_log_again():
    d, _ = logs()
    cache = d / "cache"
    count(d, str(cache))
    old = {c.name for c in cache.iterdir()}
    rules = mm._RULES
    try:
        mm._RULES = "0" * 12
        plain = count(d, "")
        assert count(d, str(cache)) == plain
        new = {c.name for c in cache.iterdir()}
        assert len(new) == 2 and not new & old
    finally:
        mm._RULES = rules


def test_a_folder_that_cannot_be_written_falls_back_to_the_log():
    d, _ = logs()
    plain = count(d, "")
    blocked = d / "file-not-a-folder"
    blocked.write_text("")
    assert count(d, str(blocked / "cache")) == plain


def test_a_damaged_copy_is_dropped_and_rebuilt():
    d, _ = logs()
    cache = d / "cache"
    plain = count(d, "")
    count(d, str(cache))
    victim = sorted(cache.iterdir())[0]
    victim.write_bytes(b"not gzip")
    count(d, str(cache))                       # this run loses that one log's lines and drops the copy
    assert not victim.exists() or victim.read_bytes() != b"not gzip"
    assert count(d, str(cache)) == plain       # the next run has it back


def test_the_web_server_cannot_see_the_kept_logs():
    """Only the metrics unit may read nginx's logs (group adm). Both units run
    as marracat, so the copies are hidden from the web server's unit, and the
    folder must exist before that unit starts or there is nothing to hide."""
    web = Path(__file__).resolve().parents[1] / "web"
    unit = (web / "marracat-web.service").read_text()
    assert "\nInaccessiblePaths=-/var/lib/marracat-metrics/log-cache\n" in unit
    deploy = (web / "deploy.sh").read_text()
    made = deploy.index("install -d -m 700 -o marracat -g marracat /var/lib/marracat-metrics/log-cache")
    assert made < deploy.index("systemctl restart marracat-web")
    assert DEFAULT_CACHE == os.environ.get("MARRACAT_LOG_CACHE", "/var/lib/marracat-metrics/log-cache")
    metrics_unit = (web / "metrics/marracat-metrics.service").read_text()
    assert "ReadWritePaths=/var/lib/marracat-metrics " in metrics_unit


# 2026-12-16, later the same day: the kept copies still held 750,000 crawler
# lines and a run still took three minutes. Most of that was asking the same
# thing again for line after line: the same second parsed three times a line,
# the same browser matched against the crawler list twice a line. Those
# answers are now remembered, and must be exactly the answers given before.

def test_a_remembered_timestamp_is_the_one_parsed():
    import datetime
    for ts in ("10/Dec/2026:04:59:59 +0000", "10/Dec/2026:05:00:00 +0000", "31/Dec/2026:23:30:00 -0500", "01/Jul/2026:03:59:59 +0000"):
        t = datetime.datetime.strptime(ts, "%d/%b/%Y:%H:%M:%S %z")
        want = (t.astimezone(datetime.timezone.utc).date(), t.astimezone(mm.LOCAL).date())
        assert mm._days(ts) == want and mm._days(ts) == want       # first asked, then remembered
        assert mm._epoch(ts) == t.timestamp()
    # Midnight in New York is 05:00 UTC in December: one second apart, two local days.
    assert mm._days("10/Dec/2026:04:59:59 +0000")[1] != mm._days("10/Dec/2026:05:00:00 +0000")[1]
    for junk in ("", "yesterday", "32/Dec/2026:00:00:00 +0000"):
        assert mm._days(junk) == (None, None) and mm._epoch(junk) is None


def test_a_remembered_browser_is_judged_as_before():
    cases = {CHROME: True, IPHONE: True, OLD_CHROME: False, APP: False, "curl/8.5.0": False, "": False,
             "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)": False,
             CHROME.replace("Chrome/150", "HeadlessChrome/150"): False,
             CHROME.replace("Chrome/150", "Chrome/135"): True, CHROME.replace("Chrome/150", "Chrome/134"): False}
    for ua, want in cases.items():
        before = ua.startswith("Mozilla/") and not mm.BOT.search(ua) \
            and int((mm.CHROME.search(ua) or [0, 999])[1]) >= mm.STALE_CHROME
        assert mm._shopper_browser(ua) is bool(before) is want, ua
        assert mm._shopper_browser(ua) is want, ua                  # and again, remembered


def test_a_busy_second_is_parsed_once_and_counts_the_same():
    """A crawler's day: thousands of lines, a few to the second, one browser,
    a few hundred addresses. The count is the same with nothing remembered."""
    lines = [LINE.format(day=10, ip=f"198.51.100.{1 + i % 200}", mi=i // 240 % 60, method="GET", status=200,
                         ref="https://marracat.com/", ua=CHROME,
                         path="/api/catalog" if i % 4 == 0 else f"/api/products/p{i}") for i in range(2400)]
    lines += a_day(10)[0]
    d = Path(tempfile.mkdtemp())
    (d / "site.log").write_text("".join(lines))
    for f in (mm._when, mm._shopper_browser, mm._net):
        f.cache_clear()
    remembered = count(d, "")
    asked = mm._when.cache_info()
    assert asked.misses <= 80 and asked.hits > 2400, asked          # 10 minutes of the hour + a_day's, not 2,400 parses
    assert mm._shopper_browser.cache_info().misses <= 6, mm._shopper_browser.cache_info()
    plain = {name: getattr(mm, name) for name in ("_when", "_shopper_browser", "_net")}
    try:
        for name, f in plain.items():
            setattr(mm, name, f.__wrapped__)                        # the same functions, remembering nothing
        assert count(d, "") == remembered
    finally:
        for name, f in plain.items():
            setattr(mm, name, f)
