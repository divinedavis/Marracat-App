"""A store that does not answer keeps last run's products for CARRY_DAYS, not
for ever (2026-12-27: fourteen brands whose stores had been closed, unpaid or
moved off their domain for up to seven weeks still had 331 products on the
shelf, because every failed fetch counted as "briefly unreachable")."""
import json
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

import build_catalog as bc

DAY0 = datetime(2026, 12, 1, 12, 0, tzinfo=timezone.utc)
ALL = {"a", "b", "c"}


def note():
    return Path(tempfile.mkdtemp()) / "silent_stores.json"


def test_silence_is_counted_from_the_first_failed_run():
    path = note()
    assert bc.silent_days({"a"}, ALL, DAY0, path) == {"a": 0}
    assert bc.silent_days({"a"}, ALL, DAY0 + timedelta(days=6, hours=23), path) == {"a": 6}
    assert bc.silent_days({"a", "b"}, ALL, DAY0 + timedelta(days=8), path) == {"a": 8, "b": 0}


def test_a_store_that_answers_starts_from_nothing_next_time():
    path = note()
    bc.silent_days({"a"}, ALL, DAY0, path)
    assert bc.silent_days(set(), ALL, DAY0 + timedelta(days=9), path) == {}
    assert json.loads(path.read_text()) == {}
    assert bc.silent_days({"a"}, ALL, DAY0 + timedelta(days=10), path) == {"a": 0}


def test_a_build_of_a_few_brands_leaves_the_others_dates_alone():
    path = note()
    bc.silent_days({"a", "b"}, ALL, DAY0, path)
    # --only=c: a and b were not fetched, so nothing is known about them.
    assert bc.silent_days(set(), {"c"}, DAY0 + timedelta(days=3), path) == {}
    assert bc.silent_days({"a", "b"}, ALL, DAY0 + timedelta(days=8), path) == {"a": 8, "b": 8}


def test_an_unreadable_note_only_keeps_products_longer():
    path = note()
    path.write_text("not json")
    assert bc.silent_days({"a"}, ALL, DAY0, path) == {"a": 0}
    path.write_text(json.dumps({"a": "last tuesday", "b": 7}))
    assert bc.silent_days({"a", "b"}, ALL, DAY0, path) == {"a": 0, "b": 0}
    assert set(json.loads(path.read_text())) == {"a", "b"}


def test_a_date_typed_by_hand_counts():
    path = note()
    path.write_text(json.dumps({"a": "2026-11-20"}))
    assert bc.silent_days({"a"}, ALL, DAY0, path) == {"a": 11}


def test_a_note_that_cannot_be_written_does_not_stop_the_build():
    missing_dir_is_a_file = Path(tempfile.mkdtemp()) / "file"
    missing_dir_is_a_file.write_text("")
    assert bc.silent_days({"a"}, ALL, DAY0, missing_dir_is_a_file / "silent_stores.json") == {"a": 0}


def test_the_limit_is_a_week():
    # The build carries a brand while its count is under CARRY_DAYS.
    assert bc.CARRY_DAYS == 7
