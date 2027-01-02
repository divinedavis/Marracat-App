"""How a Shopify store's feed is asked for, and what a refusal means.

From 2026-12-31 18:00 UTC Shopify's edge answered the builder's Safari user
agent with a bot challenge (403) on every store, and the curl fallback was
answered 429 with a JSON body, which was read as "a store with no products":
1,700 stores a run kept yesterday's products, logged as "no products twice",
and each was asked twice more."""
import email.message
import io
import json
import urllib.error
from unittest import mock

import build_catalog as bc

FEED = "https://shop.example/products.json?limit=250&page=1"
TOO_MANY = '{"errors": [{"message": "You have sent too many requests. Try again soon."}]}'


def http_error(code, **headers):
    h = email.message.Message()
    for k, v in headers.items():
        h[k.replace("_", "-")] = v
    return urllib.error.HTTPError(FEED, code, "refused", h, io.BytesIO(b""))


def curl_answers(body, status, returncode=0):
    return mock.Mock(returncode=returncode, stdout=f"{body}\n{status}", stderr="")


class Feed:
    def __init__(self, products): self.body = json.dumps({"products": products}).encode()
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def read(self): return self.body


def test_the_feed_is_asked_under_the_builders_own_name():
    seen = []

    def fake(req, timeout=None):
        seen.append(req)
        return Feed([{"id": 1}])

    bc.FETCH_TROUBLE.clear()
    with mock.patch.object(bc.urllib.request, "urlopen", fake), mock.patch.object(bc, "DELAY", 0):
        assert bc.fetch_store("shop.example") == [{"id": 1}]
    assert [r.get_header("User-agent") for r in seen] == [bc.FEED_UA]
    assert "shop.example" not in bc.FETCH_TROUBLE


def test_the_feed_name_says_what_it_is_and_does_not_pose_as_a_browser():
    ua = bc.FEED_UA.lower()
    assert "marracat" in ua
    assert not any(word in ua for word in ("mozilla", "safari", "chrome", "applewebkit", "gecko"))


def test_the_currency_lookup_uses_the_same_name():
    seen = []

    def fake(url, attempts=3, ua=bc.UA):
        seen.append(ua)
        return {"currency": "gbp"}

    with mock.patch.object(bc, "fetch_json", fake), mock.patch.object(bc, "DELAY", 0):
        assert bc.fetch_currency("shop.example") == "GBP"
    assert seen == [bc.FEED_UA]


def test_curl_hands_back_a_good_answer():
    with mock.patch.object(bc.subprocess, "run", return_value=curl_answers('{"products": [{"id": 7}]}', 200)) as run:
        assert bc.fetch_curl(FEED, bc.FEED_UA) == {"products": [{"id": 7}]}
    argv = run.call_args.args[0]
    assert argv[argv.index("-A") + 1] == bc.FEED_UA


def test_a_refusal_with_a_json_body_is_not_an_answer():
    with mock.patch.object(bc.subprocess, "run", return_value=curl_answers(TOO_MANY, 429)):
        try:
            bc.fetch_curl(FEED)
        except urllib.error.HTTPError as e:
            assert e.code == 429
        else:
            raise AssertionError("a 429's body came back as the store's answer")


def test_a_bot_challenge_is_trouble_that_passes_and_a_locked_store_is_not():
    assert bc.passing_trouble(http_error(403, Cf_Mitigated="challenge"))
    assert not bc.passing_trouble(http_error(403))
    assert not bc.passing_trouble(http_error(401))
    assert not bc.passing_trouble(http_error(402))
    assert not bc.passing_trouble(http_error(404))
    assert bc.passing_trouble(http_error(429))
    assert bc.passing_trouble(http_error(503))
    assert bc.passing_trouble(OSError("connection reset"))


def test_a_challenged_store_keeps_its_products_and_is_asked_once():
    """The edge challenges Python and refuses curl: the brand is carried, the
    log says it was a challenge, and nobody waits 20 seconds to ask again."""
    asked = []

    def fake(req, timeout=None):
        asked.append(req.full_url)
        raise http_error(403, Cf_Mitigated="challenge")

    bc.FETCH_TROUBLE.clear()
    err = io.StringIO()
    with mock.patch.object(bc.urllib.request, "urlopen", fake), \
         mock.patch.object(bc.subprocess, "run", return_value=curl_answers(TOO_MANY, 429)) as curl, \
         mock.patch.object(bc.time, "sleep") as slept, mock.patch.object(bc.sys, "stderr", err):
        assert bc.fetch_store("shop.example") == []
    assert bc.FETCH_TROUBLE["shop.example"] is True
    assert asked == [FEED] and curl.call_count == 1
    assert not slept.called
    assert "bot challenge" in err.getvalue() and "no products twice" not in err.getvalue()


def test_a_store_that_is_really_forbidden_is_not_carried():
    bc.FETCH_TROUBLE.clear()
    with mock.patch.object(bc.urllib.request, "urlopen", side_effect=http_error(403)), \
         mock.patch.object(bc.subprocess, "run", return_value=curl_answers("", 403)), \
         mock.patch.object(bc.time, "sleep"), mock.patch.object(bc.sys, "stderr", io.StringIO()):
        assert bc.fetch_store("shop.example") == []
    assert bc.FETCH_TROUBLE["shop.example"] is False


def test_a_rate_limit_that_outlasts_the_retries_carries_the_store():
    bc.FETCH_TROUBLE.clear()
    with mock.patch.object(bc.urllib.request, "urlopen", side_effect=http_error(429, Retry_After="60")) as asked, \
         mock.patch.object(bc.subprocess, "run", return_value=curl_answers(TOO_MANY, 429)), \
         mock.patch.object(bc.time, "sleep") as slept, mock.patch.object(bc.sys, "stderr", io.StringIO()):
        assert bc.fetch_store("shop.example") == []
    assert bc.FETCH_TROUBLE["shop.example"] is True
    assert asked.call_count == 3
    assert [c.args[0] for c in slept.call_args_list] == [60, 60]  # the wait the store asked for
