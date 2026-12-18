"""scripts/wait_for_build.py against a fake App Store Connect: when the
build list's buildBetaDetail include comes back empty (it did for hours on
build 225), the poller asks the detail endpoint and still sees the build is
testable."""
import pathlib
import sys
import types
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
# The pre-push hook's python3 has neither requests nor PyJWT; the poller only
# needs their names, since the API calls are faked below.
for name in ("requests", "jwt"):
    try:
        __import__(name)
    except ImportError:
        stub = types.ModuleType(name)
        if name == "requests":
            stub.exceptions = types.SimpleNamespace(RequestException=type("RequestException", (Exception,), {}))
        sys.modules[name] = stub
import wait_for_build as w  # noqa: E402


def fake_api(included, detail_state):
    def api(token, method, path, params=None, body=None, ok_statuses=()):
        if path == "/builds":
            return 200, {"data": [{"id": "b1", "attributes": {"processingState": "VALID"}}],
                         "included": included}
        if path == "/builds/b1/buildBetaDetail":
            return 200, {"data": {"attributes": {"internalBuildState": detail_state}}}
        raise AssertionError(path)
    return api


class WaitForBuild(unittest.TestCase):
    def run_main(self, api):
        with mock.patch.object(w, "api", api), \
             mock.patch.object(w, "load_config", lambda: {"ASC_APP_ID": "1"}), \
             mock.patch.object(w, "make_token", lambda cfg: "t"), \
             mock.patch.object(w.time, "sleep", lambda s: None), \
             mock.patch.object(sys, "argv", ["wait_for_build.py", "225", "--timeout", "1"]):
            return w.main()

    def test_empty_include_falls_back_to_the_detail(self):
        self.assertEqual(self.run_main(fake_api([], "IN_BETA_TESTING")), 0)

    def test_include_answers_when_present(self):
        inc = [{"type": "buildBetaDetails", "attributes": {"internalBuildState": "IN_BETA_TESTING"}}]
        self.assertEqual(self.run_main(fake_api(inc, "PROCESSING")), 0)


if __name__ == "__main__":
    unittest.main()
