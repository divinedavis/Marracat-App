#!/usr/bin/env python3
"""Schedule Marracat's TikTok videos through Upload-Post (owner, 2026-12-06:
"Let's use upload post", picked over TikTok's own 10-day scheduler and our own
posting app, which TikTok keeps private until it audits it).

Upload-Post is already approved by TikTok, so a post goes up public. The
account owner connects Marracat's TikTok once, at app.upload-post.com under a
profile named PROFILE below; this script only uses that profile.

    scripts/tiktok_post.py schedule <video.mp4> "<caption>" "2026-12-08 18:30"   # New York time
    scripts/tiktok_post.py week <folder>        # every video in a week folder, from its plan.json
    scripts/tiktok_post.py list                 # what is scheduled
    scripts/tiktok_post.py cancel <job_id>
    scripts/tiktok_post.py status <job_id>

A week folder holds the videos and plan.json:
    [{"video": "1-new-brands.mp4", "caption": "...", "at": "2026-12-08 18:30"}, ...]
Each one is checked against TikTok's limits before anything is sent (MP4 or
MOV, 3 s to 10 min, caption up to 2,200 characters, a future time within 365
days, and at most 15 a day per account, Upload-Post's documented cap).

The key is the owner's, read from ~/Private/Keys/upload_post_api_key.txt (or
$UPLOAD_POST_API_KEY), never stored here. Docs: docs.upload-post.com/api/
upload-video, schedule-posts, upload-status, user-profiles (read 2026-12-06).
"""
from __future__ import annotations

import collections
import datetime as dt
import json
import mimetypes
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zoneinfo
from pathlib import Path

API = "https://api.upload-post.com/api"
PROFILE = os.environ.get("UPLOAD_POST_PROFILE", "marracat")
KEY_FILE = Path.home() / "Private" / "Keys" / "upload_post_api_key.txt"
NEW_YORK = zoneinfo.ZoneInfo("America/New_York")
CAPTION_MAX = 2200
PER_DAY = 15            # Upload-Post: 15 posts a day per TikTok account
MIN_SECONDS, MAX_SECONDS = 3, 600


def key() -> str:
    k = os.environ.get("UPLOAD_POST_API_KEY") or (KEY_FILE.read_text().strip() if KEY_FILE.exists() else "")
    if not k:
        sys.exit(f"no Upload-Post key: save it in {KEY_FILE} (one line) or set UPLOAD_POST_API_KEY")
    return k


def when(text: str, now: dt.datetime | None = None) -> dt.datetime:
    """'2026-12-08 18:30' in New York time -> an aware datetime, in the future
    and within 365 days (Upload-Post refuses anything else)."""
    at = dt.datetime.strptime(text.strip(), "%Y-%m-%d %H:%M").replace(tzinfo=NEW_YORK)
    now = now or dt.datetime.now(NEW_YORK)
    if at <= now + dt.timedelta(minutes=5):
        raise ValueError(f"{text}: not far enough in the future")
    if at > now + dt.timedelta(days=365):
        raise ValueError(f"{text}: more than 365 days ahead")
    return at


def duration(video: Path) -> float:
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(video)],
                         capture_output=True, text=True, check=True).stdout
    return float(out.strip())


def check_post(video: Path, caption: str, at: dt.datetime, seconds: float | None = None) -> None:
    if video.suffix.lower() not in (".mp4", ".mov", ".webm"):
        raise ValueError(f"{video.name}: TikTok takes MP4, MOV or WebM")
    if not video.exists():
        raise ValueError(f"{video}: no such file")
    s = duration(video) if seconds is None else seconds
    if not MIN_SECONDS <= s <= MAX_SECONDS:
        raise ValueError(f"{video.name}: {s:.1f} s; TikTok takes 3 s to 10 min")
    if not caption.strip() or len(caption) > CAPTION_MAX:
        raise ValueError(f"{video.name}: caption must be 1-{CAPTION_MAX} characters (is {len(caption)})")


def check_day_counts(times: list[dt.datetime], already: list[dt.datetime] = ()) -> None:
    days = collections.Counter(t.astimezone(NEW_YORK).date() for t in [*times, *already])
    over = {d: n for d, n in days.items() if n > PER_DAY}
    if over:
        raise ValueError(f"more than {PER_DAY} posts on {', '.join(map(str, over))}")


def multipart(fields: dict[str, str], files: dict[str, Path]) -> tuple[bytes, str]:
    boundary = uuid.uuid4().hex
    out = bytearray()
    for name, value in fields.items():
        out += f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
    for name, path in files.items():
        ctype = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        out += (f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"; filename="{path.name}"\r\n'
                f"Content-Type: {ctype}\r\n\r\n").encode()
        out += path.read_bytes() + b"\r\n"
    out += f"--{boundary}--\r\n".encode()
    return bytes(out), f"multipart/form-data; boundary={boundary}"


def call(method: str, path: str, body: bytes | None = None, ctype: str | None = None, query: dict | None = None,
         headers: dict | None = None) -> dict:
    url = f"{API}{path}" + (f"?{urllib.parse.urlencode(query)}" if query else "")
    h = {"Authorization": f"Apikey {key()}", **(headers or {})}
    if ctype:
        h["Content-Type"] = ctype
    req = urllib.request.Request(url, data=body, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=600) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        sys.exit(f"Upload-Post {method} {path}: HTTP {e.code}: {e.read()[:400].decode(errors='replace')}")


def fields_for(caption: str, at: dt.datetime) -> dict[str, str]:
    """One TikTok post, public, from our own account (brand_organic_toggle:
    promoting our own business, which TikTok asks brands to disclose)."""
    return {
        "user": PROFILE,
        "platform[]": "tiktok",
        "tiktok_title": caption,
        "privacy_level": "PUBLIC_TO_EVERYONE",
        "brand_organic_toggle": "true",
        "scheduled_date": at.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }


def schedule(video: Path, caption: str, at: dt.datetime) -> dict:
    body, ctype = multipart(fields_for(caption, at), {"video": video})
    # The same video at the same time is one post, however often this is run.
    idem = uuid.uuid5(uuid.NAMESPACE_URL, f"{video.resolve()}|{at.isoformat()}").hex
    return call("POST", "/upload", body, ctype, headers={"Idempotency-Key": idem})


def scheduled() -> list[dict]:
    return call("GET", "/uploadposts/schedule", query={"profile_username": PROFILE, "limit": 200}).get("scheduled_posts", [])


def main(argv: list[str]) -> None:
    if not argv:
        sys.exit(__doc__)
    cmd, args = argv[0], argv[1:]
    if cmd == "schedule" and len(args) == 3:
        video, caption, at = Path(args[0]), args[1], when(args[2])
        check_post(video, caption, at)
        print(json.dumps(schedule(video, caption, at), indent=1))
    elif cmd == "week" and len(args) == 1:
        folder = Path(args[0])
        plan = json.loads((folder / "plan.json").read_text())
        posts = [(folder / p["video"], p["caption"], when(p["at"])) for p in plan]
        for video, caption, at in posts:
            check_post(video, caption, at)
        already = [dt.datetime.fromisoformat(p["scheduled_date"].replace("Z", "+00:00")) for p in scheduled()
                   if p.get("scheduled_date")]
        check_day_counts([at for *_x, at in posts], already)
        for video, caption, at in posts:
            r = schedule(video, caption, at)
            print(f"{at:%a %b %-d %H:%M} ET  {video.name}  job {r.get('job_id') or r}")
    elif cmd == "list" and not args:
        for p in scheduled():
            print(p.get("job_id"), p.get("scheduled_date"), (p.get("title") or p.get("caption") or "")[:60])
    elif cmd == "cancel" and len(args) == 1:
        print(json.dumps(call("DELETE", f"/uploadposts/schedule/{args[0]}"), indent=1))
    elif cmd == "status" and len(args) == 1:
        print(json.dumps(call("GET", "/uploadposts/status", query={"job_id": args[0]}), indent=1))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except ValueError as e:
        sys.exit(f"refused: {e}")
