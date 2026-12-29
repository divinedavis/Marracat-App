"""Security alerts that were closed for a reason other than an upgrade, and
the upgrades that must not slip back. These tests keep the reasons true.

  Pillow    GHSA-rr9w-vmjp-9cg9  ImageMath integer divide or modulo can crash
            the process (INT32_MIN by -1, reachable from a crafted TIFF). No
            fixed release as of 13.0.0. Nothing here imports ImageMath, and
            inside Pillow only ImageMath.py itself does, so it cannot be
            reached. Dismissed on GitHub as "not used" on 2026-12-29.

  domutils  six advisories (deeply nested HTML) fixed in 4.1.0. It came in
            through mailparser's html-to-text; mailparser 3.15.11 bundles the
            repaired packages and no longer installs domutils at all.
"""
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _tracked(*patterns):
    out = subprocess.run(["git", "ls-files", "--", *patterns], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    return [ROOT / line for line in out.splitlines() if line and (ROOT / line).is_file()]


def _version(text):
    return tuple(int(x) for x in re.findall(r"\d+", text)[:3])


class DependencyGuards(unittest.TestCase):
    def test_imagemath_is_never_used(self):
        files = [p for p in _tracked("*.py") if p.name != Path(__file__).name]
        self.assertGreater(len(files), 100, "git ls-files found too few Python files to trust this check")
        for path in files:
            self.assertNotIn("ImageMath", path.read_text(encoding="utf-8", errors="replace"),
                             f"{path.relative_to(ROOT)}: ImageMath has an unfixed crash; see refresh-server/requirements.txt")

    def test_pillow_itself_does_not_reach_imagemath(self):
        try:
            import PIL
        except ImportError:
            self.skipTest("Pillow is not installed for this Python")
        users = [p.name for p in Path(PIL.__file__).parent.glob("*.py")
                 if p.name != "ImageMath.py" and re.search(r"ImageMath|_imagingmath", p.read_text(encoding="utf-8", errors="replace"))]
        self.assertEqual(users, [], "another Pillow module now uses ImageMath: check whether our image code calls it")

    def test_pillow_pin_carries_its_reason(self):
        text = (ROOT / "refresh-server" / "requirements.txt").read_text(encoding="utf-8")
        pin = re.search(r"^pillow==(\S+)$", text, re.M)
        self.assertIsNotNone(pin, "pillow is no longer pinned in refresh-server/requirements.txt")
        self.assertGreaterEqual(_version(pin.group(1)), (13, 0, 0), "pillow is older than the release the other fixes need")
        self.assertIn("GHSA-rr9w-vmjp-9cg9", text, "keep the reason for the open Pillow advisory next to the pin")

    def test_the_website_installs_no_unrepaired_domutils(self):
        lock = json.loads((ROOT / "web" / "package-lock.json").read_text(encoding="utf-8"))["packages"]
        for path, meta in lock.items():
            if path.endswith("node_modules/domutils"):
                self.assertGreaterEqual(_version(meta["version"]), (4, 1, 0), f"{path} {meta['version']} is older than the fixed release")
        self.assertGreaterEqual(_version(lock["node_modules/mailparser"]["version"]), (3, 15, 11),
                                "mailparser below 3.15.11 installs html-to-text with the unrepaired domutils")


if __name__ == "__main__":
    unittest.main()
