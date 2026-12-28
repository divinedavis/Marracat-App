import { test } from "node:test";
import assert from "node:assert/strict";
import express from "express";
import Database from "better-sqlite3";
import { readFileSync } from "node:fs";
import { createECDH } from "node:crypto";
import { socialRoutes, deleteSocialData, installSocialSchema } from "../server/social.js";
import { seal, open, toB64, generateDeviceKey, exportPublic, sealForFriends, generateKemKey, isKemKey, KEM } from "../src/e2ee.js";
import { refusal } from "../server/content-filter.js";

const OWNER = "owner@example.test";

async function fixture(t) {
  const db = new Database(":memory:");
  db.exec("CREATE TABLE users(id TEXT PRIMARY KEY,name TEXT,email TEXT)");
  db.exec("CREATE TABLE mobile_sessions(hash TEXT PRIMARY KEY,user_id TEXT,expires INTEGER)");
  const people = { alice: "Alice Adams", bob: "Bob Brown", cara: "Cara Cole", owner: "Store Owner" };
  for (const [id, name] of Object.entries(people))
    db.prepare("INSERT INTO users(id,name,email) VALUES(?,?,?)").run(id, name, id === "owner" ? OWNER : `${id}@example.test`);
  const app = express();
  // Tests say who is asking with a header; production resolves the bearer
  // token or the web session.
  socialRoutes(app, db, {
    env: { OWNER_EMAILS: OWNER, NODE_ENV: "production" },
    viewer: (req) => {
      const id = req.get("X-Test-User");
      const user = id && db.prepare("SELECT id,name,email FROM users WHERE id=?").get(id);
      return user ? { ...user, via: req.get("X-Test-Via") || "app" } : null;
    },
  });
  const server = app.listen(0, "127.0.0.1");
  await new Promise((r) => server.once("listening", r));
  t.after(() => { server.close(); db.close(); });
  const base = `http://127.0.0.1:${server.address().port}/api/social/`;
  const call = async (who, path, body, method = body ? "POST" : "GET", headers = {}) => {
    const r = await fetch(base + path, {
      method,
      headers: { "Content-Type": "application/json", ...(who ? { "X-Test-User": who } : {}), ...headers },
      body: body ? JSON.stringify(body) : undefined,
    });
    return { status: r.status, data: r.status === 204 ? null : await r.json() };
  };
  const agree = (who) => call(who, "terms", { agree: true });
  const handle = async (who) => (await call(who, "me")).data.profile.handle;
  return { db, call, agree, handle };
}

test("profiles are made on first use, show a short name, and never expose emails or ids", async (t) => {
  const { call } = await fixture(t);
  const me = await call("alice", "me");
  assert.equal(me.status, 200);
  assert.equal(me.data.profile.name, "Alice A.");
  assert.match(me.data.profile.handle, /^alicea\d{4}$/);
  assert.ok(!JSON.stringify(me.data).includes("example.test"));
  assert.ok(!JSON.stringify(me.data).includes('"alice"'));
  assert.equal((await call(null, "me")).status, 401);
});

test("handles are unique, well formed and can't impersonate the store", async (t) => {
  const { call } = await fixture(t);
  assert.equal((await call("alice", "me", { handle: "alice" }, "PATCH")).status, 200);
  assert.equal((await call("bob", "me", { handle: "alice" }, "PATCH")).status, 409);
  assert.equal((await call("bob", "me", { handle: "marracat" }, "PATCH")).status, 422);
  assert.equal((await call("bob", "me", { handle: "no spaces" }, "PATCH")).status, 400);
  assert.equal((await call("bob", "me", { name: "a nigga" }, "PATCH")).status, 422);
  const ok = await call("bob", "me", { handle: "@Bobby_B", name: "  Bobby   B " }, "PATCH");
  assert.deepEqual(ok.data.profile, { handle: "bobby_b", name: "Bobby B" });
});

test("comments need agreed terms, pass the filter, and nest only one level", async (t) => {
  const { call, agree } = await fixture(t);
  const first = await call("alice", "products/p1/comments", { body: "Love this" });
  assert.equal(first.status, 428);
  assert.equal(first.data.code, "terms_required");
  await agree("alice");
  await agree("bob");
  assert.equal((await call("alice", "products/p1/comments", { body: "check brand.com" })).status, 422);
  assert.equal((await call("alice", "products/p1/comments", { body: "k y s" })).status, 422);
  assert.equal((await call("alice", "products/p1/comments", { body: " " })).status, 400);
  const root = await call("alice", "products/p1/comments", { body: "Love this oil" });
  assert.equal(root.status, 201);
  const reply = await call("bob", "products/p1/comments", { body: "Same", parent_id: root.data.id });
  // A reply to a reply joins the same thread rather than nesting deeper.
  const deeper = await call("alice", "products/p1/comments", { body: "Right?", parent_id: reply.data.id });
  assert.equal(deeper.data.parent_id, root.data.id);
  const list = (await call(null, "products/p1/comments")).data.comments;
  assert.equal(list.length, 1);
  assert.deepEqual(list[0].replies.map((r) => r.body), ["Same", "Right?"]);
  assert.ok(list[0].replies.every((r) => !("replies" in r)));
  assert.equal(list[0].author.name, "Alice A.");
  // A reply can't be attached to another product's comment.
  assert.equal((await call("bob", "products/p2/comments", { body: "x", parent_id: root.data.id })).status, 404);
});

test("deleting keeps other people's replies, and only the author or the owner can delete", async (t) => {
  const { call, agree } = await fixture(t);
  await agree("alice"); await agree("bob");
  const root = await call("alice", "products/p1/comments", { body: "Root" });
  await call("bob", "products/p1/comments", { body: "Reply", parent_id: root.data.id });
  assert.equal((await call("bob", `comments/${root.data.id}`, null, "DELETE")).status, 403);
  await call("alice", `comments/${root.data.id}`, null, "DELETE");
  const [thread] = (await call(null, "products/p1/comments")).data.comments;
  assert.equal(thread.deleted, true);
  assert.equal(thread.body, "");
  assert.equal(thread.author, null);
  assert.equal(thread.replies[0].body, "Reply");
  const lone = await call("bob", "products/p1/comments", { body: "Lonely" });
  assert.equal((await call("owner", `comments/${lone.data.id}`, null, "DELETE")).status, 200);
  assert.equal((await call(null, "products/p1/comments")).data.comments.length, 1);
});

test("likes: one per person, counted for everyone, marked for the liker, gone with a deleted account", async (t) => {
  const { call, db } = await fixture(t);
  for (const who of ["alice", "bob", "cara"]) await call(who, "terms", { agree: true });
  const root = await call("alice", "products/p1/comments", { body: "Love this" });
  assert.equal((await call(null, `comments/${root.data.id}/like`, {})).status, 401, "liking needs an account");
  assert.deepEqual((await call("bob", `comments/${root.data.id}/like`, {})).data, { likes: 1, liked: true });
  assert.deepEqual((await call("bob", `comments/${root.data.id}/like`, {})).data, { likes: 1, liked: true }, "twice is once");
  await call("cara", `comments/${root.data.id}/like`, {});
  const [seenByBob] = (await call("bob", "products/p1/comments")).data.comments;
  assert.equal(seenByBob.likes, 2);
  assert.equal(seenByBob.liked, true);
  const [seenByAnyone] = (await call(null, "products/p1/comments")).data.comments;
  assert.equal(seenByAnyone.liked, false);
  assert.deepEqual((await call("bob", `comments/${root.data.id}/like`, null, "DELETE")).data, { likes: 1, liked: false });
  assert.equal((await call("bob", "comments/nope/like", {})).status, 404);
  // Blocked either way: no liking each other's comments.
  await call("alice", "users/" + (await call("cara", "me")).data.profile.handle + "/block", {});
  assert.equal((await call("cara", `comments/${root.data.id}/like`, {})).status, 404);
  deleteSocialData(db, "cara");
  assert.equal((await call(null, "products/p1/comments")).data.comments[0].likes, 0, "a deleted account's likes go");
});

test("a report hides a comment for everyone but its author and the owner, until reviewed", async (t) => {
  const { call, agree } = await fixture(t);
  await agree("alice"); await agree("bob");
  const c = await call("alice", "products/p1/comments", { body: "Borderline" });
  assert.equal((await call("alice", `comments/${c.data.id}/report`, {})).status, 400);
  await call("bob", `comments/${c.data.id}/report`, { reason: "rude" });
  assert.equal((await call("cara", "products/p1/comments")).data.comments.length, 0);
  assert.equal((await call(null, "products/p1/comments")).data.comments.length, 0);
  assert.equal((await call("alice", "products/p1/comments")).data.comments[0].under_review, true);
  assert.equal((await call("owner", "products/p1/comments")).data.comments.length, 1);
  // Only the owner sees the queue.
  assert.equal((await call("bob", "moderation")).status, 404);
  const [r] = (await call("owner", "moderation")).data.reports;
  assert.equal(r.subject.body, "Borderline");
  await call("owner", `moderation/${r.id}`, { action: "restore" });
  assert.equal((await call("cara", "products/p1/comments")).data.comments.length, 1);
  assert.equal((await call("owner", "moderation")).data.reports.length, 0);
});

test("suspending an author stops them posting", async (t) => {
  const { call, agree } = await fixture(t);
  await agree("alice"); await agree("bob");
  const c = await call("alice", "products/p1/comments", { body: "Spam spam" });
  await call("bob", `comments/${c.data.id}/report`, {});
  const [r] = (await call("owner", "moderation")).data.reports;
  await call("owner", `moderation/${r.id}`, { action: "suspend" });
  assert.equal((await call("cara", "products/p1/comments")).data.comments.length, 0);
  assert.equal((await call("alice", "products/p1/comments", { body: "again" })).status, 403);
});

test("blocking hides both people from each other and ends the friendship", async (t) => {
  const { call, agree, handle } = await fixture(t);
  await agree("alice"); await agree("bob");
  const a = await handle("alice"), b = await handle("bob");
  await call("alice", `users/${b}/friend`, {});
  assert.equal((await call("bob", `users/${a}/friend`, {})).data.relationship, "friends");
  await call("alice", "products/p1/comments", { body: "From Alice" });
  const fromBob = await call("bob", "products/p1/comments", { body: "From Bob" });
  await call("alice", `comments/${fromBob.data.id}/block`, {});
  const seenByAlice = (await call("alice", "products/p1/comments")).data.comments.map((c) => c.body);
  const seenByBob = (await call("bob", "products/p1/comments")).data.comments.map((c) => c.body);
  assert.deepEqual(seenByAlice, ["From Alice"]);
  assert.deepEqual(seenByBob, ["From Bob"]);
  assert.equal((await call("bob", "friends")).data.friends.length, 0);
  assert.equal((await call("bob", `users/${a}`)).status, 404);
  assert.equal((await call("bob", `users/${a}/friend`, {})).status, 404);
  assert.equal((await call("bob", "search?q=ali")).data.people.length, 0);
  // Alice can still find Bob to unblock him.
  assert.equal((await call("alice", `users/${b}`)).data.relationship, "blocked");
  await call("alice", `users/${b}/block`, null, "DELETE");
  assert.equal((await call("alice", `users/${b}`)).data.relationship, "none");
});

test("friend requests: send, accept by asking back, decline, cancel", async (t) => {
  const { call, handle } = await fixture(t);
  const a = await handle("alice"), b = await handle("bob"), c = await handle("cara");
  assert.equal((await call("alice", `users/${b}/friend`, {})).data.relationship, "requested");
  assert.equal((await call("bob", `users/${a}`)).data.relationship, "incoming");
  assert.equal((await call("bob", "me")).data.counts.incoming, 1);
  assert.equal((await call("bob", `users/${a}/friend`, {})).data.relationship, "friends");
  await call("alice", `users/${c}/friend`, {});
  await call("cara", `users/${a}/friend`, null, "DELETE"); // decline
  assert.deepEqual((await call("alice", "friends")).data, {
    friends: [{ handle: b, name: "Bob B." }], incoming: [], outgoing: [],
  });
  assert.equal((await call("alice", `users/${a}/friend`, {})).status, 400);
});

test("a cookie-signed-in write from another site is refused", async (t) => {
  const { call, agree } = await fixture(t);
  await agree("alice");
  const foreign = await call("alice", "products/p1/comments", { body: "hi" }, "POST", { "X-Test-Via": "web", Origin: "https://evil.test" });
  assert.equal(foreign.status, 403);
  const own = await call("alice", "products/p1/comments", { body: "hi" }, "POST", { "X-Test-Via": "web", Origin: "https://marracat.com" });
  assert.equal(own.status, 201);
  // The app authenticates with a bearer token and sends no Origin.
  assert.equal((await call("alice", "products/p1/comments", { body: "hi again" })).status, 201);
});

test("the encryption matches the shared test vector byte for byte", async () => {
  const v = JSON.parse(readFileSync(new URL("./fixtures/share-vector.json", import.meta.url)));
  const b64u = (b) => Buffer.from(b).toString("base64url");
  const pub = (hex) => { const e = createECDH("prime256v1"); e.setPrivateKey(Buffer.from(hex, "hex")); return e.getPublicKey(); };
  const jwk = (hex) => { const p = pub(hex); return { kty: "EC", crv: "P-256", d: b64u(Buffer.from(hex, "hex")), x: b64u(p.subarray(1, 33)), y: b64u(p.subarray(33)) }; };
  const C = { name: "ECDH", namedCurve: "P-256" };
  const ephemeral = {
    privateKey: await crypto.subtle.importKey("jwk", jwk(v.ephemeral_private), C, true, ["deriveBits"]),
    publicKey: await crypto.subtle.importKey("raw", pub(v.ephemeral_private), C, true, []),
  };
  const sealed = await seal(v.recipient_public, v.message, { ephemeral, nonce: Buffer.from(v.envelope.nonce, "base64") });
  assert.deepEqual(sealed, v.envelope);
  const recipient = await crypto.subtle.importKey("jwk", jwk(v.recipient_private), C, false, ["deriveBits"]);
  assert.deepEqual(await open(recipient, v.recipient_public, v.envelope), v.message);
  // One flipped bit and it won't open.
  const bad = Buffer.from(v.envelope.ciphertext, "base64"); bad[3] ^= 1;
  await assert.rejects(() => open(recipient, v.recipient_public, { ...v.envelope, ciphertext: bad.toString("base64") }));
});

// Well-formed base64 that is no key at all ("not a key"), for the refusals.
const NOT_A_KEY = Buffer.from("not a key").toString("base64");

// Version 2: the same share with a second, quantum-safe key agreement
// (ML-KEM-768). The iPhone app's ShareCryptoTests open the same vector.
async function p256(hex) {
  const b64u = (b) => Buffer.from(b).toString("base64url");
  const e = createECDH("prime256v1"); e.setPrivateKey(Buffer.from(hex, "hex"));
  const p = e.getPublicKey(), C = { name: "ECDH", namedCurve: "P-256" };
  const jwk = { kty: "EC", crv: "P-256", d: b64u(Buffer.from(hex, "hex")), x: b64u(p.subarray(1, 33)), y: b64u(p.subarray(33)) };
  return { privateKey: await crypto.subtle.importKey("jwk", jwk, C, true, ["deriveBits"]), publicKey: await crypto.subtle.importKey("raw", p, C, true, []) };
}

test("version 2 matches its test vector, and opens what the iPhone's CryptoKit sealed", async () => {
  const v = JSON.parse(readFileSync(new URL("./fixtures/share-vector-v2.json", import.meta.url)));
  const seed = Buffer.from(v.kem_seed, "hex");
  assert.equal(generateKemKey(new Uint8Array(seed)).publicKey, v.kem_public, "the ML-KEM key is the one that seed makes");
  const sealed = await seal(v.recipient_public, v.message, {
    ephemeral: await p256(v.ephemeral_private), nonce: Buffer.from(v.envelope.nonce, "base64"),
    kemKey: v.kem_public, kemRandom: Buffer.from(v.kem_random, "hex"),
  });
  assert.deepEqual(sealed, v.envelope);
  assert.equal(Buffer.from(sealed.kem_ct, "base64").length, KEM.ciphertext);
  const recipient = (await p256(v.recipient_private)).privateKey;
  assert.deepEqual(await open(recipient, v.recipient_public, v.envelope, seed), v.message);
  // Sealed once by CryptoKit (MLKEM768 + P256) on a Mac, for the same keys.
  const fromApple = JSON.parse(readFileSync(new URL("./fixtures/share-from-cryptokit-v2.json", import.meta.url)));
  assert.deepEqual(await open(recipient, v.recipient_public, fromApple, seed), v.message);
});

test("a version 2 share needs both keys: neither half alone opens it", async () => {
  const v = JSON.parse(readFileSync(new URL("./fixtures/share-vector-v2.json", import.meta.url)));
  const seed = Buffer.from(v.kem_seed, "hex");
  const recipient = (await p256(v.recipient_private)).privateKey;
  // No ML-KEM seed, or another device's: refused.
  await assert.rejects(() => open(recipient, v.recipient_public, v.envelope));
  await assert.rejects(() => open(recipient, v.recipient_public, v.envelope, generateKemKey().seed));
  // The right ML-KEM seed with another device's P-256 key: refused.
  const other = await generateDeviceKey(), otherPublic = await exportPublic(other.publicKey);
  await assert.rejects(() => open(other.privateKey, otherPublic, v.envelope, seed));
  // The ML-KEM ciphertext is part of the key: one flipped bit and it won't open,
  // and it cannot be stripped to pass the envelope off as version 1.
  const ct = Buffer.from(v.envelope.kem_ct, "base64"); ct[100] ^= 1;
  await assert.rejects(() => open(recipient, v.recipient_public, { ...v.envelope, kem_ct: ct.toString("base64") }, seed));
  const { kem_ct, ...stripped } = v.envelope;
  await assert.rejects(() => open(recipient, v.recipient_public, stripped, seed));
  // A version 1 envelope still opens on a device that has an ML-KEM key.
  const v1 = JSON.parse(readFileSync(new URL("./fixtures/share-vector.json", import.meta.url)));
  assert.deepEqual(await open(recipient, v1.recipient_public, v1.envelope, seed), v1.message);
  // A malformed ML-KEM key is refused before anything is sealed.
  assert.equal(isKemKey(NOT_A_KEY), false);
  await assert.rejects(() => seal(v.recipient_public, v.message, { kemKey: NOT_A_KEY }));
});

test("devices publish an ML-KEM key, new or old, and shares to them are quantum-safe", async (t) => {
  const { call, agree, handle, db } = await fixture(t);
  await agree("alice"); await agree("bob");
  const a = await handle("alice"), b = await handle("bob");
  await call("alice", `users/${b}/friend`, {}); await call("bob", `users/${a}/friend`, {});
  // Bob's new phone registers both keys at once; his old laptop registered before ML-KEM.
  const phone = await generateDeviceKey(), phoneKem = generateKemKey();
  const laptop = await generateDeviceKey(), laptopKem = generateKemKey();
  const phoneID = (await call("bob", "devices", { public_key: await exportPublic(phone.publicKey), kem_key: phoneKem.publicKey })).data.device_id;
  const laptopID = (await call("bob", "devices", { public_key: await exportPublic(laptop.publicKey) })).data.device_id;
  assert.equal((await call("bob", "devices", { public_key: await exportPublic(phone.publicKey), kem_key: NOT_A_KEY })).status, 400);
  assert.equal((await call("bob", `shares?device=${phoneID}`)).data.device_kem, true);
  assert.equal((await call("bob", `shares?device=${laptopID}`)).data.device_kem, false);

  const message = { product_id: "koba-skincare-123", note: "For your wash day" };
  const keys = (await call("alice", `keys?handles=${b}`)).data.keys;
  const { messages } = await sealForFriends(keys, [b], message);
  const byDevice = Object.fromEntries(messages[0].envelopes.map((e) => [e.device_id, e]));
  assert.ok(byDevice[phoneID].kem_ct, "the phone has an ML-KEM key, so its envelope is version 2");
  assert.equal(byDevice[laptopID].kem_ct, undefined, "the laptop has none yet, so it is still sent version 1");
  assert.equal((await call("alice", "shares", { messages })).status, 201);
  const stored = JSON.stringify(db.prepare("SELECT * FROM share_envelopes").all());
  assert.ok(!stored.includes("koba") && !stored.includes("wash day"));
  const fromPhone = (await call("bob", `shares?device=${phoneID}`)).data.shares[0].envelope;
  const phonePublic = await exportPublic(phone.publicKey);
  assert.deepEqual(await open(phone.privateKey, phonePublic, fromPhone, phoneKem.seed), message);
  await assert.rejects(() => open(phone.privateKey, phonePublic, fromPhone), "not without the ML-KEM seed");
  const fromLaptop = (await call("bob", `shares?device=${laptopID}`)).data.shares[0].envelope;
  assert.equal(fromLaptop.kem_ct, undefined);
  assert.deepEqual(await open(laptop.privateKey, await exportPublic(laptop.publicKey), fromLaptop), message);

  // The laptop updates and adds its key: only its owner can, and only once.
  assert.equal((await call("alice", `devices/${laptopID}/kem`, { kem_key: laptopKem.publicKey }, "PUT")).status, 404);
  assert.equal((await call("bob", `devices/${laptopID}/kem`, { kem_key: NOT_A_KEY }, "PUT")).status, 400);
  assert.equal((await call("bob", `devices/${laptopID}/kem`, { kem_key: laptopKem.publicKey }, "PUT")).status, 204);
  assert.equal((await call("bob", `devices/${laptopID}/kem`, { kem_key: laptopKem.publicKey }, "PUT")).status, 204, "sending the same key again is fine");
  assert.equal((await call("bob", `devices/${laptopID}/kem`, { kem_key: generateKemKey().publicKey }, "PUT")).status, 409, "a key is never replaced");
  const again = await sealForFriends((await call("alice", `keys?handles=${b}`)).data.keys, [b], message);
  assert.ok(again.messages[0].envelopes.every((e) => e.kem_ct), "now both of Bob's devices get version 2");

  // The server refuses an ML-KEM ciphertext of the wrong size, and one for a device with no ML-KEM key.
  const cara = await generateDeviceKey();
  await agree("cara"); const c = await handle("cara");
  await call("alice", `users/${c}/friend`, {}); await call("cara", `users/${a}/friend`, {});
  const caraID = (await call("cara", "devices", { public_key: await exportPublic(cara.publicKey) })).data.device_id;
  const good = await seal(await exportPublic(cara.publicKey), message, { kemKey: phoneKem.publicKey });
  assert.equal((await call("alice", "shares", { messages: [{ to: c, envelopes: [{ device_id: caraID, ...good }] }] })).status, 400);
  const short = { ...byDevice[phoneID], kem_ct: byDevice[phoneID].kem_ct.slice(0, 100) };
  assert.equal((await call("alice", "shares", { messages: [{ to: b, envelopes: [short] }] })).status, 400);
});

test("a share to twenty friends with ten devices each fits in one request", async (t) => {
  const { call, agree, handle, db } = await fixture(t);
  await agree("alice"); await agree("bob");
  const a = await handle("alice"), b = await handle("bob");
  await call("alice", `users/${b}/friend`, {}); await call("bob", `users/${a}/friend`, {});
  const devices = [];
  for (let i = 0; i < 10; i++) {
    const k = await generateDeviceKey();
    devices.push((await call("bob", "devices", { public_key: await exportPublic(k.publicKey), kem_key: generateKemKey().publicKey })).data.device_id);
  }
  const keys = (await call("alice", `keys?handles=${b}`)).data.keys;
  const { messages } = await sealForFriends(keys, [b], { product_id: "p1", note: "x".repeat(280) });
  assert.equal(messages[0].envelopes.length, 10);
  // The size of twenty such messages, the most one request may carry.
  assert.ok(JSON.stringify({ messages: Array(20).fill(messages[0]) }).length < 512 * 1024);
  assert.equal((await call("alice", "shares", { messages })).status, 201);
  assert.equal(db.prepare("SELECT COUNT(*) n FROM share_envelopes WHERE kem_ct IS NOT NULL").get().n, 10);
});

test("a database made before ML-KEM gains the two columns and keeps its rows", () => {
  const db = new Database(":memory:");
  db.exec(`CREATE TABLE devices (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, public_key TEXT NOT NULL, created_at INTEGER NOT NULL, last_seen INTEGER NOT NULL);
    CREATE TABLE share_envelopes (share_id TEXT NOT NULL, device_id TEXT NOT NULL, ephemeral_key TEXT NOT NULL, nonce TEXT NOT NULL, ciphertext TEXT NOT NULL, PRIMARY KEY(share_id, device_id));
    INSERT INTO devices VALUES('d1','u1','key',1,1);`);
  installSocialSchema(db);
  installSocialSchema(db);     // and it is safe to run again
  assert.deepEqual(db.prepare("SELECT id, public_key, kem_key FROM devices").all(), [{ id: "d1", public_key: "key", kem_key: null }]);
  assert.ok(db.prepare("PRAGMA table_info(share_envelopes)").all().some((c) => c.name === "kem_ct"));
  db.close();
});

test("shares are sealed per device, only friends can receive them, and the server never sees the product", async (t) => {
  const { call, agree, handle, db } = await fixture(t);
  await agree("alice"); await agree("bob");
  const a = await handle("alice"), b = await handle("bob"), c = await handle("cara");
  await call("alice", `users/${b}/friend`, {}); await call("bob", `users/${a}/friend`, {});
  // Bob has a phone and a laptop.
  const phone = await generateDeviceKey(), laptop = await generateDeviceKey();
  const phoneID = (await call("bob", "devices", { public_key: await exportPublic(phone.publicKey) })).data.device_id;
  const laptopID = (await call("bob", "devices", { public_key: await exportPublic(laptop.publicKey) })).data.device_id;
  assert.equal((await call("bob", "devices", { public_key: "bm90IGEga2V5" })).status, 400);
  // Strangers' keys aren't handed out.
  const cara = await generateDeviceKey();
  await call("cara", "devices", { public_key: await exportPublic(cara.publicKey) });
  const keys = (await call("alice", `keys?handles=${b},${c}`)).data.keys;
  assert.deepEqual(Object.keys(keys), [b]);
  assert.equal(keys[b].length, 2);

  const message = { product_id: "koba-skincare-123", note: "For your wash day" };
  const { messages, unreachable } = await sealForFriends(keys, [b], message);
  assert.deepEqual(unreachable, []);
  assert.equal((await call("alice", "shares", { messages })).status, 201);
  // Nothing readable is stored.
  const stored = JSON.stringify(db.prepare("SELECT * FROM shares").all()) + JSON.stringify(db.prepare("SELECT * FROM share_envelopes").all());
  assert.ok(!stored.includes("koba") && !stored.includes("wash day"));
  // Each of Bob's devices opens its own envelope.
  for (const [id, key] of [[phoneID, phone], [laptopID, laptop]]) {
    const [share] = (await call("bob", `shares?device=${id}`)).data.shares;
    assert.equal(share.from.handle, a);
    assert.deepEqual(await open(key.privateKey, await exportPublic(key.publicKey), share.envelope), message);
  }
  // A device the server has forgotten is told so, to make a new key.
  assert.equal((await call("bob", "shares?device=forgotten")).data.device_known, false);
  assert.equal((await call("bob", `shares?device=${phoneID}`)).data.device_known, true);
  // A device that wasn't registered when it was sent gets no envelope.
  const later = await generateDeviceKey();
  const laterID = (await call("bob", "devices", { public_key: await exportPublic(later.publicKey) })).data.device_id;
  assert.equal((await call("bob", `shares?device=${laterID}`)).data.shares[0].envelope, null);
  // Not a friend: refused. An envelope aimed at someone else's device: refused.
  const toCara = [{ to: c, envelopes: [{ device_id: phoneID, ...(await seal(await exportPublic(cara.publicKey), message)) }] }];
  assert.equal((await call("alice", "shares", { messages: toCara })).status, 400);
  const misdirected = [{ to: b, envelopes: [{ device_id: "someone-elses", ...(await seal(await exportPublic(phone.publicKey), message)) }] }];
  assert.equal((await call("alice", "shares", { messages: misdirected })).status, 400);
});

test("reporting a share sends only what the reporter's device decrypted", async (t) => {
  const { call, agree, handle } = await fixture(t);
  await agree("alice"); await agree("bob");
  const a = await handle("alice"), b = await handle("bob");
  await call("alice", `users/${b}/friend`, {}); await call("bob", `users/${a}/friend`, {});
  const key = await generateDeviceKey();
  const id = (await call("bob", "devices", { public_key: await exportPublic(key.publicKey) })).data.device_id;
  const { messages } = await sealForFriends((await call("alice", `keys?handles=${b}`)).data.keys, [b], { product_id: "p9", note: "nasty" });
  await call("alice", "shares", { messages });
  const [share] = (await call("bob", `shares?device=${id}`)).data.shares;
  const opened = await open(key.privateKey, await exportPublic(key.publicKey), share.envelope);
  await call("bob", `shares/${share.id}/report`, { message: opened });
  const [r] = (await call("owner", "moderation")).data.reports;
  assert.equal(r.kind, "share");
  assert.equal(r.subject.note, "nasty");
  await call("owner", `moderation/${r.id}`, { action: "remove" });
  assert.equal((await call("bob", `shares?device=${id}`)).data.shares.length, 0);
});

test("deleting an account removes everything social and keeps others' threads", async (t) => {
  const { call, agree, handle, db } = await fixture(t);
  await agree("alice"); await agree("bob");
  const a = await handle("alice"), b = await handle("bob");
  await call("alice", `users/${b}/friend`, {}); await call("bob", `users/${a}/friend`, {});
  const root = await call("alice", "products/p1/comments", { body: "Mine" });
  await call("bob", "products/p1/comments", { body: "Bob's reply", parent_id: root.data.id });
  const key = await generateDeviceKey();
  await call("alice", "devices", { public_key: await exportPublic(key.publicKey) });
  deleteSocialData(db, "alice");
  for (const [table, col] of [["profiles", "user_id"], ["devices", "user_id"], ["ugc_terms", "user_id"]])
    assert.equal(db.prepare(`SELECT COUNT(*) n FROM ${table} WHERE ${col}='alice'`).get().n, 0, table);
  assert.equal(db.prepare("SELECT COUNT(*) n FROM friends").get().n, 0);
  assert.equal(db.prepare("SELECT COUNT(*) n FROM comments WHERE user_id='alice'").get().n, 0);
  const [thread] = (await call(null, "products/p1/comments")).data.comments;
  assert.equal(thread.deleted, true);
  assert.equal(thread.replies[0].body, "Bob's reply");
});

test("the content filter", () => {
  assert.equal(refusal("This oil is the shit"), null);
  assert.equal(refusal("rapeseed and grape"), null);
  assert.ok(refusal("f4gg0t"));
  assert.ok(refusal("go to www.spam.shop"));
});
