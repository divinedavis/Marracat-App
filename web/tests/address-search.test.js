import { test } from "node:test";
import assert from "node:assert/strict";
import { placeToAddress, tokenSource } from "../src/addressSearch.js";

// A checkout tab left open overnight asked for 14 tokens in one second
// (2026-12-30); the route allows 20 a minute for everyone on that address.
test("MapKit's token callbacks that arrive together share one request", async () => {
  let asked = 0;
  let answer;
  const fresh = tokenSource(() => {
    asked += 1;
    return new Promise((resolve) => (answer = resolve));
  });
  const callers = Array.from({ length: 14 }, () => fresh());
  await Promise.resolve();
  answer({ ok: true, text: async () => "token-1" });
  assert.deepEqual(await Promise.all(callers), Array(14).fill("token-1"));
  assert.equal(asked, 1);
  // Once that request has answered, the next expiry asks the server again.
  const later = fresh();
  await Promise.resolve();
  answer({ ok: true, text: async () => "token-2" });
  assert.equal(await later, "token-2");
  assert.equal(asked, 2);
});

test("a token request that fails or is refused hands MapKit nothing, and the next one is tried", async () => {
  const answers = [
    () => Promise.reject(new TypeError("Load failed")),
    () => Promise.resolve({ ok: false, status: 429, text: async () => "Too many requests, please try again later." }),
    () => Promise.resolve({ ok: true, text: async () => "token-3" }),
  ];
  const fresh = tokenSource(() => answers.shift()());
  assert.equal(await fresh(), null);
  assert.equal(await fresh(), null);
  assert.equal(await fresh(), "token-3");
});

// A picked Apple Maps suggestion fills street, city, state and ZIP.
test("a MapKit place becomes the form's address fields", () => {
  assert.deepEqual(
    placeToAddress({ subThoroughfare: "228", thoroughfare: "Grant St", locality: "Brooklyn",
      administrativeArea: "New York", administrativeAreaCode: "NY", postCode: "11205", countryCode: "US" }),
    { street: "228 Grant St", city: "Brooklyn", region: "NY", postalCode: "11205", country: "US" });
});

test("fullThoroughfare wins, missing parts stay blank, no place is null", () => {
  assert.equal(placeToAddress({ fullThoroughfare: "1600 Pennsylvania Ave NW", thoroughfare: "x" }).street, "1600 Pennsylvania Ave NW");
  assert.deepEqual(placeToAddress({ locality: "Newark", administrativeArea: "NJ" }),
    { street: "", city: "Newark", region: "NJ", postalCode: "", country: "" });
  assert.equal(placeToAddress(null), null);
});
