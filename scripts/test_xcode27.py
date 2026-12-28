"""scripts/xcode27.sh: every build uses the iOS 27 SDK (Apple requires it for
uploads from April 2027) while the Mac's default Xcode is still 26.x."""
import os
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent


def fake_xcode(folder, version):
    tool = folder / f"Xcode-{version}.app" / "Contents" / "Developer" / "usr" / "bin" / "xcodebuild"
    tool.parent.mkdir(parents=True)
    tool.write_text(f"#!/bin/sh\necho 'Xcode {version}'\n")
    tool.chmod(0o755)
    return tool.parents[4]


def pick(*apps):
    env = {k: v for k, v in os.environ.items() if not k.startswith("MARRACAT_XCODE") and k != "DEVELOPER_DIR"}
    env["MARRACAT_XCODE_SEARCH"] = " ".join(map(str, apps))
    return subprocess.run(["bash", "-c", f"source '{ROOT}/scripts/xcode27.sh'; echo $DEVELOPER_DIR"],
                          env=env, capture_output=True, text=True)


def test_skips_an_older_xcode_and_takes_27_1():
    with tempfile.TemporaryDirectory() as d:
        old, new = (fake_xcode(pathlib.Path(d), v) for v in ("26.6", "27.1"))
        r = pick(old, new)
    assert r.returncode == 0 and r.stdout.strip() == f"{new}/Contents/Developer"


def test_stops_the_build_when_only_an_older_xcode_is_there():
    with tempfile.TemporaryDirectory() as d:
        r = pick(*(fake_xcode(pathlib.Path(d), v) for v in ("26.6", "27.0")))
    assert r.returncode == 1 and "27.1" in r.stderr and not r.stdout.strip()


def test_every_script_that_runs_xcodebuild_sources_it():
    for name in ("ship.sh", "smoke_test.sh", "test_affected.sh"):
        text = (ROOT / "scripts" / name).read_text()
        assert text.index("source scripts/xcode27.sh") < text.index("xcodebuild -project"), name
