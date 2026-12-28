"""The nightly Mac job sends its photo outputs WITHOUT keeping the Mac's file
dates: the refresh droplet treats a file's date as "last sent" and alerts past
three days (scripts/refresh_catalog.sh). With dates kept, an unchanged
photo_moves.json emailed that alert eight times a day (2026-11-22 to 12-27)."""
import re
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


def send_command():
    text = (SCRIPTS / "refresh_ml.sh").read_text()
    found = re.search(r"^\S*rsync\b[^\n]*\\\n[^\n]*photo_moves\.json[^\n]*:in/", text, re.M)
    assert found, "refresh_ml.sh no longer sends photo_moves.json to the droplet's in/"
    return found.group(0)


def flags():
    return re.findall(r"\s-(\w+)", send_command().split(" -e ")[0])


def test_the_send_does_not_keep_the_macs_file_dates():
    assert not any(set(f) & set("ta") for f in flags()), flags()


def test_an_unchanged_file_is_sent_again_so_its_date_moves():
    # Without -I rsync skips a file whose size and date match the droplet's
    # copy; photo_moves.json kept its 12/16 date through a send without -t.
    assert any("I" in f for f in flags()), flags()


def test_the_droplet_still_reads_the_date_as_last_sent():
    text = (SCRIPTS / "refresh_catalog.sh").read_text()
    assert 'find "$src" -mmin +4320' in text and "was last sent" in text
