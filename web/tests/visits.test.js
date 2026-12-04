import { test } from "node:test";
import assert from "node:assert/strict";
import Database from "better-sqlite3";
import { installVisitSchema, recordVisit, refHost, localDay, farmWatch, netOf, FARM_IPS, FARM_MEMORY_DAYS, burstWatch, pageOf, BURST_WINDOW_MS,
  labelVisitor, labelOf, isOwnerVisitor, installLabelSchema, notAPerson } from "../server/visits.js";
import { createHash } from "node:crypto";
import express from "express";
import { visitRoutes } from "../server/visits.js";
import { isAppleNetwork, isDatacenter, inRanges, readHostingRanges, useHostingRanges } from "../server/datacenter.js";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { installEventSchema, recordEvent } from "../server/events.js";

// One row per visitor per day; where they came from only on their first visit.
test("visits: one row a day, first visit keeps the source, ids are hashed", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  const day1 = Date.UTC(2026, 9, 4, 15), day2 = Date.UTC(2026, 9, 5, 15);
  recordVisit(db, { visitor: "abcdefghijklmnop1", platform: "web", ref: "https://www.tiktok.com/@x", src: "tt", now: day1 });
  recordVisit(db, { visitor: "abcdefghijklmnop1", platform: "web", ref: "https://google.com", now: day1 });
  recordVisit(db, { visitor: "abcdefghijklmnop1", platform: "web", ref: "https://google.com", userID: "u1", now: day2 });
  const rows = db.prepare("SELECT * FROM visits ORDER BY day").all();
  assert.equal(rows.length, 2);
  assert.deepEqual([rows[0].first, rows[0].ref_host, rows[0].src], [1, "tiktok.com", "tt"]);
  assert.deepEqual([rows[1].first, rows[1].ref_host, rows[1].user_id], [0, null, "u1"]);
  assert.notEqual(rows[0].visitor, "abcdefghijklmnop1");
});

test("own pages aren't a referrer; days are New York days", () => {
  assert.equal(refHost("https://marracat.com/#/shop"), "");
  assert.equal(refHost("not a url"), "");
  assert.equal(refHost("https://l.instagram.com/x"), "l.instagram.com");
  assert.equal(localDay(Date.UTC(2026, 9, 5, 2)), "2026-10-04", "10 pm in New York is still the 4th");
});

// 2026-10-24: Leaseweb sent one visit from each of ~47 addresses in one block.
test("a block of addresses with one browser is a bot farm, and its earlier visits go too", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  const isFarm = farmWatch(db), now = Date.UTC(2026, 9, 24, 15), ua = "Mozilla/5.0 (X11; Linux x86_64) Chrome/145.0.0.0";
  for (let i = 1; i < FARM_IPS; i++) {
    const id = `farmvisitor000000${i}`;
    assert.equal(isFarm(`152.163.233.${i}`, ua, id, now), false);
    recordVisit(db, { visitor: id, platform: "web", now });
  }
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, FARM_IPS - 1);
  assert.equal(isFarm("152.163.233.99", ua, "farmvisitor0000099", now), true, "the fifth address makes it a farm");
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 0, "its earlier visits are removed");
  // A household: two phones on one network, or one address all day, still count.
  recordVisit(db, { visitor: "homevisitor000001", platform: "web", now });
  assert.equal(isFarm("71.190.10.4", "Safari iPhone", "homevisitor000001", now), false);
  assert.equal(isFarm("71.190.10.5", "Safari Mac", "homevisitor000002", now), false);
  assert.equal(isFarm("71.190.10.4", "Safari iPhone", "homevisitor000001", now), false);
  assert.equal(netOf("::ffff:152.163.233.7"), "152.163.233");
});

// 2026-10-29: 205.188.100.0/24 was out of the visit count but read as 35 of
// 41 web people in the event report.
test("a farm's earlier events go too; phones and other visitors stay", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  installEventSchema(db);
  const isFarm = farmWatch(db), now = Date.UTC(2026, 9, 29, 15), ua = "Mozilla/5.0 (X11; Linux x86_64) Chrome/145.0.0.0";
  const open = { name: "product_open", product: "epara-skincare-1", platform: "web" };
  recordEvent(db, "shoppervisitor001", open, now);
  recordEvent(db, "phonevisitor00001", { ...open, platform: "ios" }, now);
  for (let i = 1; i < FARM_IPS; i++) {
    const id = `farmvisitor000000${i}`;
    assert.equal(isFarm(`205.188.100.${i}`, ua, id, now), false);
    recordEvent(db, id, open, now);
  }
  assert.equal(isFarm("205.188.100.99", ua, "farmvisitor0000099", now), true);
  const left = db.prepare("SELECT platform FROM site_events ORDER BY platform").all().map((r) => r.platform);
  assert.deepEqual(left, ["ios", "web"], "only the farm's web events are removed");
});

// 2026-11-04: the watcher lived only in memory, so each of 22 deploys on
// 11/3–4 let every farm block back in for four addresses (66 of 95 web people).
test("a farm block is remembered across a restart, and forgotten after a quiet month", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  const ua = "Mozilla/5.0 (X11; Linux x86_64) Chrome/145.0.0.0", now = Date.UTC(2026, 10, 3, 15);
  const first = farmWatch(db);
  for (let i = 1; i <= FARM_IPS; i++) first(`152.163.233.${i}`, ua, `farmvisitor000000${i}`, now);
  const stored = db.prepare("SELECT net, ua FROM farm_blocks").all();
  assert.equal(stored.length, 1);
  assert.equal(stored[0].net, "152.163.233", "only the /24 is kept, never an address");
  assert.notEqual(stored[0].ua, ua, "the browser string is hashed");

  const restarted = farmWatch(db), tomorrow = now + 86_400_000;
  assert.equal(restarted("152.163.233.200", ua, "farmvisitor0000200", tomorrow), true, "refused from the first request");
  assert.equal(restarted("152.163.233.201", "Safari iPhone", "homevisitor000003", tomorrow), false, "another browser on that block still counts");
  assert.equal(restarted("71.190.10.4", ua, "homevisitor000004", tomorrow), false, "that browser elsewhere still counts");

  const later = tomorrow + (FARM_MEMORY_DAYS + 1) * 86_400_000;
  assert.equal(farmWatch(db)("152.163.233.200", ua, "farmvisitor0000300", later), false, "a month after it was last seen, it starts over");
});

// 2026-11-09: the owner's signed-out Mac browser read as a returning visitor,
// and a creator's demo shopping read as a stranger's.
test("labels: an owner label removes that visitor's rows; a creator label keeps them", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  installEventSchema(db);
  const now = Date.UTC(2026, 10, 9, 15);
  const hash = (v) => createHash("sha256").update(v).digest("hex");
  for (const v of ["ownerbrowser00000001", "creatorphone00000001"]) {
    recordVisit(db, { visitor: v, platform: "web", now });
    recordEvent(db, v, { name: "search", q: "pants", platform: "web" }, now);
  }
  assert.deepEqual(labelVisitor(db, hash("ownerbrowser00000001"), "owner", "Divine's Mac", now), { visits: 1, site_events: 1 });
  assert.deepEqual(labelVisitor(db, hash("creatorphone00000001"), "creator", "Kaila", now), { visits: 0, site_events: 0 });
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 1);
  assert.equal(db.prepare("SELECT count(*) n FROM site_events").get().n, 1);
  assert.equal(isOwnerVisitor(db, "ownerbrowser00000001"), true);
  assert.deepEqual(labelOf(db, "creatorphone00000001"), { kind: "creator", name: "Kaila" });
  assert.equal(labelOf(db, "someoneelse000000001"), null);
  assert.throws(() => labelVisitor(db, "not-a-hash", "owner"));
  assert.throws(() => labelVisitor(db, hash("x"), "friend"));
  installLabelSchema(db);  // idempotent
});

// 2026-11-12: one crawler, eight cloud addresses (Tencent Cloud, Huawei
// Cloud), one brand page each in four minutes, read as the day's 8 web
// visitors. The visit count now refuses server networks, as the log count did.
test("server networks aren't visitors: prefixes and CIDR blocks, IPv4-mapped too", () => {
  for (const ip of ["119.28.133.79", "49.233.119.168", "116.204.0.225", "43.130.13.194", "43.156.153.86",
    "159.138.93.101", "46.250.169.157", "::ffff:119.28.133.79", "3.5.6.7",
    // 2026-11-30: a Hetzner Finland block the list's old Hetzner prefixes missed.
    "157.180.57.182", "65.21.4.4", "135.181.1.1"]) assert.ok(isDatacenter(ip), ip);
  for (const ip of ["74.105.101.195", "109.208.85.129", "2600:1700::1", "", undefined]) assert.ok(!isDatacenter(ip), String(ip));
});

// 2026-12-01: the same crawler, now one product page at a time from Tencent
// blocks the list lacked (some 80 minutes apart, too slow for the burst rule),
// was 6 of the day's 9 web visitors; a seventh sat on an M247 hosting block.
// The same day two real iPhones were refused: one on Spectrum home internet
// (inside the Google Cloud prefix "35.") and one on an iCloud Private Relay
// exit (inside Fastly's "146.75.").
test("Tencent's own blocks are refused; Spectrum and iCloud Private Relay are people", () => {
  for (const ip of ["142.86.93.235", "142.86.120.6", "49.51.242.33", "157.254.146.9",
    // Still refused either side of the carve-outs.
    "35.190.1.1", "35.80.1.1", "35.152.0.1", "146.75.0.9", "::ffff:142.86.6.103"]) assert.ok(isDatacenter(ip), ip);
  for (const ip of ["35.146.7.153", "35.128.0.1", "35.151.255.254", "146.75.128.1", "::ffff:146.75.128.1"])
    assert.ok(!isDatacenter(ip), ip);
  for (const ip of ["17.185.64.85", "::ffff:139.178.129.11", "139.178.130.77"]) assert.ok(isAppleNetwork(ip), ip);
  for (const ip of ["139.178.64.1", "172.56.35.227", "74.105.101.195", "", undefined]) assert.ok(!isAppleNetwork(ip), String(ip));
});

test("/api/visit records a home browser and skips one on a server network; the app is never judged by address", async (t) => {
  const db = new Database(":memory:");
  const app = express();
  app.set("trust proxy", "loopback");
  visitRoutes(app, db);
  const s = app.listen(0, "127.0.0.1");
  await new Promise((r) => s.once("listening", r));
  t.after(() => { s.close(); db.close(); });
  const BROWSER = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36";
  const visit = (ip, id, ua = BROWSER, headers = {}) => fetch(`http://127.0.0.1:${s.address().port}/api/visit`, {
    method: "POST", headers: { "Content-Type": "application/json", "User-Agent": ua, "X-Forwarded-For": ip, ...headers },
    body: JSON.stringify({ id }),
  });
  const rows = () => db.prepare("SELECT platform FROM visits ORDER BY platform").all().map((r) => r.platform);
  assert.equal((await visit("119.28.133.79", "crawler000000000001")).status, 204);
  assert.deepEqual(rows(), []);
  assert.equal((await visit("74.105.101.195", "shopper000000000001")).status, 204);
  assert.deepEqual(rows(), ["web"]);
  // A phone on a carrier that NATs through a cloud block still counts.
  await visit("3.5.6.7", "ignored", "Marracat/185 channel/appstore iOS/26.1", { "X-Marracat-Device": "device00000000000001" });
  assert.deepEqual(rows(), ["ios", "web"]);
  // The app on Apple's own network is App Review, not a shopper (2026-12-01).
  for (const ip of ["17.185.64.85", "139.178.129.11"])
    await visit(ip, "ignored", "Marracat/192 channel/appstore iOS/26.1", { "X-Marracat-Device": "review00000000000001" });
  assert.deepEqual(rows(), ["ios", "web"]);
});

// 2026-12-03: all seven of the day's visitors were machines: five server
// addresses on the home page inside two minutes (a link-safety sweep) and two
// lone scanners, on Google Cloud, Private Layer, EGIHosting, Maxihost,
// Clouvider, DigitalOcean and Datacamp. None was in datacenter.json, and all
// landed on one page, which the burst rule reads as people from one link.
// The registry's record of who announces an address now backs the list
// (metrics/hosting_ranges.py writes the file read here).
test("a browser on a network that rents out machines isn't a visitor, listed or not", async (t) => {
  const n = (ip) => ip.split(".").reduce((sum, part) => sum * 256 + Number(part), 0);
  // Sorted, as hosting_ranges.py writes them: (first, last) address pairs.
  const pairs = [["45.131.192.0", "45.131.195.255"], ["46.19.136.0", "46.19.143.255"], ["46.101.128.0", "46.102.0.255"],
    ["136.116.0.0", "136.119.255.255"], ["200.162.146.0", "200.162.146.255"], ["205.188.36.0", "205.188.39.255"]];
  const bytes = Buffer.alloc(pairs.length * 8 + 3);  // 3 stray bytes: a cut-off write is ignored
  pairs.flat().forEach((ip, i) => bytes.writeUInt32LE(n(ip), i * 4));
  const dir = mkdtempSync(join(tmpdir(), "marracat-ranges-"));
  writeFileSync(join(dir, "ranges.bin"), bytes);
  const table = readHostingRanges(join(dir, "ranges.bin"));
  t.after(() => { useHostingRanges(new Uint32Array(0)); rmSync(dir, { recursive: true, force: true }); });
  assert.equal(table.length, 12);
  assert.equal(readHostingRanges(join(dir, "missing.bin")).length, 0, "no file: the rule is skipped");
  const SERVERS = ["136.116.116.163", "46.19.136.251", "45.131.193.216", "200.162.146.15", "46.101.164.72", "205.188.37.45"];
  for (const ip of SERVERS) {
    assert.ok(!isDatacenter(ip), `${ip} is not in the list itself`);
    assert.ok(inRanges(table, ip), ip);
  }
  for (const ip of ["45.131.191.255", "45.131.196.0", "74.105.101.195", "0.0.0.0", "255.255.255.255", "2600:1700::1", "", "nonsense"])
    assert.ok(!inRanges(table, ip), ip);
  assert.ok(!inRanges(new Uint32Array(0), "46.101.164.72"));
  // EGIHosting's block is announced by RCN, a home internet company, so the
  // registry cannot name it: the list does.
  assert.ok(isDatacenter("192.177.172.9"));

  useHostingRanges(table);
  for (const ip of [...SERVERS, "::ffff:205.188.37.45"]) assert.ok(isDatacenter(ip), ip);
  // The list's people still count when a range covers them, and phones and
  // home internet are in no range.
  for (const ip of ["35.146.7.153", "146.75.128.1", "74.105.101.195", "172.56.35.227"]) assert.ok(!isDatacenter(ip), ip);

  const db = new Database(":memory:");
  const app = express();
  app.set("trust proxy", "loopback");
  visitRoutes(app, db);
  const s = app.listen(0, "127.0.0.1");
  await new Promise((r) => s.once("listening", r));
  t.after(() => { s.close(); db.close(); });
  const CHROME = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36";
  const visit = (ip, id, ua = CHROME) => fetch(`http://127.0.0.1:${s.address().port}/api/visit`, {
    method: "POST",
    headers: { "Content-Type": "application/json", "User-Agent": ua, "X-Forwarded-For": ip, Referer: "https://marracat.com/" },
    body: JSON.stringify({ id }),
  });
  for (const [i, ip] of [...SERVERS, "192.177.172.9"].entries()) await visit(ip, `sweep0000000000000${i}`);
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 0);
  await visit("74.105.101.195", "shopper000000000002");
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 1);
  // Two that said what they were, from addresses that would have counted.
  await visit("100.1.1.2", "scanner000000000001", "CSIRT PyLib Agent");
  await visit("100.1.2.3", "scanner000000000002", `${CHROME.replace("153.0.0.0", "125.0.6422.60")} Edge/12.246`);
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 1);
});

test("browser names no browser sends, and scanners that name themselves, aren't people", () => {
  const chrome = (v, tail = "") => `Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${v} Safari/537.36${tail}`;
  for (const ua of ["CSIRT PyLib Agent", "python-requests/2.32.3", "curl/8.7.1", "Wget/1.21", chrome("125.0.6422.60", " Edge/12.246"),
    "Mozilla/5.0 (compatible; SecurityScanner/1.0)"]) assert.ok(notAPerson(ua), ua);
  // Today's Edge ("Edg/"), the real 2015 Edge 12 (it called itself Chrome
  // 42), Safari on an iPhone and the app are untouched.
  for (const ua of [chrome("153.0.0.0", " Edg/153.0.0.0"), chrome("153.0.0.0"), chrome("42.0.2311.135", " Edge/12.246"),
    "Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1",
    "Marracat/210 channel/appstore iOS/26.3"]) assert.ok(!notAPerson(ua), ua);
});

// 2026-11-30: the 11/12 crawler came back from 9 addresses in 75 seconds, one
// brand page each, rotating Chrome versions; 7 sat on networks datacenter.json
// didn't list and were the day's whole "7 visitors".
const CRAWL = [["49.0.200.103", "/p/ellie-bianca-7351684726820"], ["43.134.161.52", "/p/archwood-exchange-10276866719908"],
  ["36.148.23.213", "/p/black-stationery-8192385220678"], ["46.250.168.190", "/p/bfyne-7568213147848"],
  ["141.98.143.244", "/p/ams-beauty-8585886499150"], ["182.160.3.133", "/p/the-trini-gee-7377852268599"],
  ["150.109.34.118", "/p/whitney-mero-7586902081594"], ["101.42.158.11", "/p/sassy-jones-8201481519193"],
  ["121.37.89.169", "/p/seirus-innovation-9591616536816"]];
const at = (i, start = Date.UTC(2026, 10, 30, 8, 15)) => start + i * 9_000;
const page = (p) => `https://marracat.com${p}`;

test("a crawler spread over many networks is a burst: its visits and events go, and later beacons are refused", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  installEventSchema(db);
  const burst = burstWatch(db);
  // A real shopper earlier that morning stays.
  recordVisit(db, { visitor: "shopper000000000001", platform: "web", now: at(0) - 3_600_000 });
  const caught = CRAWL.map(([ip, p], i) => {
    const id = `crawler00000000000${i}`, now = at(i);
    const hit = burst.check(ip, id, { page: page(p), ref: "" }, now);
    if (!hit) {
      recordVisit(db, { visitor: id, platform: "web", now });
      recordEvent(db, id, { name: "product_open", product: p.slice(3), platform: "web" }, now);
    }
    return hit;
  });
  assert.deepEqual(caught, [false, false, false, false, true, true, true, true, true], "the fifth stranger makes it a burst");
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 1, "only the shopper's visit is left");
  assert.equal(db.prepare("SELECT count(*) n FROM site_events").get().n, 0, "the crawler's page views are gone");
  assert.equal(burst.flagged("crawler000000000000", at(20)), true, "an early member is refused for the rest of the day");
  assert.equal(burstWatch(db).flagged("crawler000000000003", at(20)), true, "remembered across a restart");
  assert.equal(burst.flagged("crawler000000000003", at(0) + 86_400_000), false, "and only for that day");
  assert.equal(burst.flagged("shopper000000000001", at(20)), false);
});

test("people arriving together from a post, a tagged link, one shared page, or on their own aren't a burst", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  const burst = burstWatch(db);
  const go = (ip, id, opts, now) => { const hit = burst.check(ip, id, opts, now); if (!hit) recordVisit(db, { visitor: id, platform: "web", now }); return hit; };
  // Ten people from an Instagram post, each on a different product.
  for (let i = 0; i < 10; i++)
    assert.equal(go(`71.190.${i}.4`, `instagram0000000${i}`, { page: page(CRAWL[i % 9][1]), ref: "https://l.instagram.com/x" }, at(i)), false);
  // Ten from a creator's tagged link.
  for (let i = 0; i < 10; i++)
    assert.equal(go(`72.80.${i}.9`, `taggedlink0000000${i}`, { page: page(CRAWL[i % 9][1]), src: "kaila" }, at(i, at(0) + 3_600_000)), false);
  // Twelve from a group chat (no referrer), all on the one product they were sent.
  const chat = at(0) + 2 * 3_600_000;
  for (let i = 0; i < 12; i++)
    assert.equal(go(`98.113.${i}.7`, `groupchat0000000${i}`, { page: page(i < 10 ? "/p/bfyne-7568213147848" : "/") }, at(i, chat)), false);
  // Five strangers on their own, spread across the afternoon.
  const noon = at(0) + 4 * 3_600_000;
  for (let i = 0; i < 5; i++)
    assert.equal(go(`76.229.${i}.105`, `alone0000000000${i}`, { page: page(CRAWL[i][1]) }, noon + i * (BURST_WINDOW_MS + 1)), false);
  // Returning visitors aren't strangers.
  for (let i = 0; i < 6; i++)
    assert.equal(go(`24.1.${i}.1`, `instagram0000000${i}`, { page: page(CRAWL[i][1]) }, at(i, noon + 3_600_000)), false);
  assert.equal(db.prepare("SELECT count(*) n FROM burst_visitors").get().n, 0);
  assert.equal(pageOf("https://marracat.com/p/x?y=1"), "/p/x");
  assert.equal(pageOf(undefined), "");
});

test("a crawl during a group-chat rush: the crawler goes, the people who shared a page stay", () => {
  const db = new Database(":memory:");
  installVisitSchema(db);
  const burst = burstWatch(db);
  const hits = [];
  for (let i = 0; i < 6; i++) {
    const chat = `groupchat0000000${i}`;
    if (!burst.check(`98.113.${i}.7`, chat, { page: page("/p/rucker-roots-1429282881578") }, at(i) - 1)) recordVisit(db, { visitor: chat, platform: "web", now: at(i) - 1 });
    const [ip, p] = CRAWL[i], id = `crawler00000000000${i}`;
    hits.push(burst.check(ip, id, { page: page(p) }, at(i)));
    if (!hits.at(-1)) recordVisit(db, { visitor: id, platform: "web", now: at(i) });
  }
  assert.deepEqual(hits, [false, false, false, false, true, true]);
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 6, "all six from the chat, none of the crawler");
});

test("/api/visit refuses a burst by the page each beacon came from", async (t) => {
  const db = new Database(":memory:");
  const app = express();
  app.set("trust proxy", "loopback");
  visitRoutes(app, db);
  const s = app.listen(0, "127.0.0.1");
  await new Promise((r) => s.once("listening", r));
  t.after(() => { s.close(); db.close(); });
  const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36";
  // Residential-looking addresses, so only the burst rule can refuse them.
  for (let i = 0; i < 6; i++)
    await fetch(`http://127.0.0.1:${s.address().port}/api/visit`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "User-Agent": UA, "X-Forwarded-For": `100.${i}.1.2`, Referer: page(CRAWL[i][1]) },
      body: JSON.stringify({ id: `routecrawler00000${i}`, ref: "" }),
    });
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 0);
  assert.equal(db.prepare("SELECT count(*) n FROM burst_visitors").get().n, 6, "refused as a burst, not by address");
});

test("/api/visit: addresses the server-network list refuses still make up a burst", async (t) => {
  const db = new Database(":memory:");
  const app = express();
  app.set("trust proxy", "loopback");
  visitRoutes(app, db);
  const s = app.listen(0, "127.0.0.1");
  await new Promise((r) => s.once("listening", r));
  t.after(() => { s.close(); db.close(); });
  const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36";
  // Three on listed cloud networks first, then three only the burst rule can see.
  const ips = ["119.28.133.79", "43.130.13.194", "159.138.93.101", "100.1.1.2", "100.2.1.2", "100.3.1.2"];
  for (const [i, ip] of ips.entries())
    await fetch(`http://127.0.0.1:${s.address().port}/api/visit`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "User-Agent": UA, "X-Forwarded-For": ip, Referer: page(CRAWL[i][1]) },
      body: JSON.stringify({ id: `mixedcrawler00000${i}`, ref: "" }),
    });
  assert.ok(isDatacenter("119.28.133.79") && !isDatacenter("100.1.1.2"));
  assert.equal(db.prepare("SELECT count(*) n FROM visits").get().n, 0, "the home-looking addresses go with the burst");
});
