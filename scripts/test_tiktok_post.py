"""scripts/tiktok_post.py: the checks made before anything goes to Upload-Post,
and the request it builds. No network."""
import datetime as dt
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tiktok_post as tp  # noqa: E402

NOW = dt.datetime(2026, 12, 6, 12, 0, tzinfo=tp.NEW_YORK)


class TikTokPostTests(unittest.TestCase):
    def test_times_are_new_york_future_and_within_a_year(self):
        at = tp.when("2026-12-08 18:30", NOW)
        self.assertEqual(at.astimezone(dt.timezone.utc).strftime("%H:%M"), "23:30")   # EST is UTC-5
        for bad in ("2026-12-06 12:02", "2026-12-05 09:00", "2027-12-07 09:00"):
            with self.assertRaises(ValueError, msg=bad):
                tp.when(bad, NOW)
        with self.assertRaises(ValueError):
            tp.when("Dec 8 6:30pm", NOW)

    def test_a_post_is_checked_before_it_is_sent(self):
        with tempfile.TemporaryDirectory() as d:
            mp4, gif = Path(d) / "a.mp4", Path(d) / "a.gif"
            mp4.write_bytes(b"x")
            gif.write_bytes(b"x")
            at = tp.when("2026-12-08 18:30", NOW)
            tp.check_post(mp4, "New brands this week", at, seconds=28)
            for video, caption, seconds in ((gif, "ok", 28), (mp4, "ok", 2), (mp4, "ok", 601), (mp4, "", 28),
                                            (mp4, "x" * 2201, 28), (Path(d) / "missing.mp4", "ok", 28)):
                with self.assertRaises(ValueError, msg=f"{video.name} {seconds} {len(caption)}"):
                    tp.check_post(video, caption, at, seconds=seconds)

    def test_no_more_than_fifteen_a_day_counting_what_is_already_scheduled(self):
        day = [tp.when(f"2026-12-08 {9 + i // 2:02d}:{(i % 2) * 30:02d}", NOW) for i in range(10)]
        tp.check_day_counts(day)
        with self.assertRaises(ValueError):
            tp.check_day_counts(day, already=day[:6])
        # Days are New York days: 11:30 PM ET on the 8th is the 9th in UTC.
        late = tp.when("2026-12-08 23:30", NOW)
        tp.check_day_counts([late] * 15)

    def test_the_request_is_one_public_tiktok_post_from_our_profile_at_the_time_in_utc(self):
        f = tp.fields_for("New brands this week #marracat", tp.when("2026-12-08 18:30", NOW))
        self.assertEqual(f["user"], tp.PROFILE)
        self.assertEqual(f["platform[]"], "tiktok")
        self.assertEqual(f["privacy_level"], "PUBLIC_TO_EVERYONE")
        self.assertEqual(f["scheduled_date"], "2026-12-08T23:30:00Z")
        self.assertEqual(f["tiktok_title"], "New brands this week #marracat")
        body, ctype = tp.multipart({"user": "marracat"}, {})
        self.assertIn(b'name="user"', body)
        self.assertTrue(ctype.startswith("multipart/form-data; boundary="))


if __name__ == "__main__":
    unittest.main()
