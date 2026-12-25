import { test } from "node:test";
import assert from "node:assert/strict";
import express from "express";
import Database from "better-sqlite3";
import { createHash } from "node:crypto";
import { trackingRoutes, installTrackingSchema } from "../server/order-tracking.js";
import { announceOrder, orderPlacedEmail, productFor, PER_DAY } from "../server/order-placed.js";

const hash = (v) => createHash("sha256").update(v).digest("hex");
const phoneA = "a".repeat(64), phoneB = "b".repeat(64), guest = "c".repeat(64);
const brand = { id: "joy", name: "Must Have Joy", domain: "joy.com", shopify: true };
const gid = (n, kind = "OrderIdentity") => `gid://shopify/${kind}/${n}`;

function database() {
  const db = new Database(":memory:");
  db.exec(`CREATE TABLE restock_devices (hash TEXT PRIMARY KEY, token TEXT, environment TEXT, updated INTEGER NOT NULL);
    CREATE TABLE restock_links (device TEXT PRIMARY KEY, user_id TEXT NOT NULL, updated INTEGER NOT NULL);
    CREATE TABLE users (id TEXT PRIMARY KEY, name TEXT, email TEXT);
    INSERT INTO users VALUES('u1','Ella Gills','ella@example.com');`);
  for (const p of [phoneA, phoneB]) db.prepare("INSERT INTO restock_links VALUES(?,?,0)").run(hash(p), "u1");
  for (const p of [phoneA, guest]) db.prepare("INSERT INTO restock_devices VALUES(?,?,'production',0)").run(hash(p), "token");
  installTrackingSchema(db);
  return db;
}

async function server(t) {
  const db = database(), mails = [], pushes = [];
  const app = express();
  trackingRoutes(app, db, { env: { ORDER_PLACED_EMAIL: "on" }, lookup: (id) => (id === "joy" ? brand : null), schedule: false, tracker: null,
    mail: async (m) => { mails.push(m); }, apns: { configured: () => true, send: async (d, p) => { pushes.push(p); return { status: 200 }; } } });
  const s = app.listen(0, "127.0.0.1");
  await new Promise((r) => s.once("listening", r));
  t.after(() => { s.close(); db.close(); });
  const post = async (device, body) => {
    const r = await fetch(`http://127.0.0.1:${s.address().port}/api/orders/tracked`, { method: "POST",
      headers: { "Content-Type": "application/json", "X-Marracat-Device": device }, body: JSON.stringify({ brandID: "joy", ...body }) });
    await new Promise((r) => setTimeout(r, 20));
    return r.status;
  };
  return { db, mails, pushes, post };
}

test("a signed-in shopper is emailed once, however often the order is reported", async (t) => {
  const { mails, pushes, post } = await server(t);
  assert.equal(await post(phoneA, { orderID: gid(1), itemTitle: "Bucket of Joy", itemCount: 2 }), 201);
  assert.equal(mails.length, 1);
  assert.equal(mails[0].to, "ella@example.com");
  assert.equal(mails[0].subject, "Order placed with Must Have Joy");
  assert.match(mails[0].text, /Hi Ella, your order[\s\S]*Bucket of Joy and 1 more item/);
  await post(phoneA, { orderID: gid(1) });
  await post(phoneB, { orderID: gid(1, "Order") });   // the other phone, 19 days later
  assert.equal(mails.length, 1);
  await post(phoneB, { orderID: gid(2) });
  assert.equal(mails.length, 2, "a second order gets its own");
  assert.equal(pushes.length, 0);
});

test("an order reported late says nothing; a bad date is refused", async (t) => {
  const { mails, post } = await server(t);
  assert.equal(await post(phoneA, { orderID: gid(3), placedAt: Date.now() - 86400_000 }), 201);
  assert.equal(mails.length, 0);
  assert.equal(await post(phoneA, { orderID: gid(4), placedAt: "yesterday" }), 400);
  await post(phoneA, { orderID: gid(5), placedAt: Date.now() - 5000 });
  assert.equal(mails.length, 1);
});

test("a guest gets a notification that opens the order, once", async (t) => {
  const { mails, pushes, post } = await server(t);
  await post(guest, { orderID: gid(6) });
  await post(guest, { orderID: gid(6) });
  assert.equal(mails.length, 0);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].aps.alert.title, "Your order went through");
  assert.deepEqual(pushes[0].trackedOrder, { orderID: gid(6), brandID: "joy" });
});

test("a failed email is retried, then given up without an error; the switch and the cap hold", async () => {
  const db = database(), order = (n) => ({ device: hash(phoneA), brand, checkoutID: gid(n), orderID: gid(n) });
  const base = { env: { ORDER_PLACED_EMAIL: "on" }, log: () => {}, wait: async () => {} };
  let tries = 0;
  assert.equal(await announceOrder(db, order(1), { ...base, mail: async () => { if (++tries < 3) throw new Error("down"); } }), "email");
  assert.equal(tries, 3);
  assert.equal(await announceOrder(db, order(2), { ...base, mail: async () => { throw new Error("down"); } }), null);
  assert.equal(await announceOrder(db, order(3), { ...base, env: { ORDER_PLACED: "off" }, mail: async () => assert.fail("off") }), null);
  assert.equal(await announceOrder(db, order(4), { ...base, env: {}, mail: async () => assert.fail("held") }), null);
  let sent = 0;
  for (let n = 10; n < 40; n++) await announceOrder(db, order(n), { ...base, mail: async () => { sent++; } });
  assert.equal(sent, PER_DAY - 1);
});

test("the email escapes what the app sent and only shows an https photo", () => {
  const m = orderPlacedEmail({ to: "a@b.co", name: "", brand: "A & B\r\nBcc: x@y.z", item: "<img src=x onerror=1>", photo: "https://cdn.shopify.com/a.png?v=1&width=192" });
  assert.ok(!m.html.includes("<img src=x"));
  assert.ok(!/[\r\n]/.test(m.subject));
  assert.ok(m.html.includes("a.png?v=1&amp;width=192"));
  assert.match(m.text, /^Your order went through\n\nYour order with/);
  const products = () => [{ id: "1", brand: "other", title: "Tote" }, { id: "2", brand: "joy", title: "Tote" }];
  assert.equal(productFor("joy", " tote ", { products, details: () => null }).id, "2");
  assert.equal(productFor("joy", "Hat", { products, details: () => null }), null);
});
