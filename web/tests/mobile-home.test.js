import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync, utimesSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { mobileHome, eventsOn, holidayDay, cutoutName, cutoutCandidates, cutouts, percentOff } from "../server/mobile-home.js";
import { inkOn, timeLeft } from "../src/mobile-home-format.js";
import { createHash } from "node:crypto";

const day = (iso) => Math.floor(Date.parse(iso + "T00:00:00Z") / 86400000);

// The phone homepage's event comes from the app's own calendar
// (Marracat/Resources/holidays.json), counted as the app counts it.
test("Black Friday 2026 is its last day on Nov 29, Cyber Monday's runs to Dec 1", () => {
  const on = eventsOn(day("2026-11-29"));
  assert.equal(on[0].id, "black-friday");
  assert.equal(on[0].daysLeft, 1);
  assert.deepEqual(on[0].colors, ["#D4AF37", "#0A0A0A"]);
  const next = eventsOn(day("2026-11-30"));
  assert.equal(next[0].id, "cyber-monday");
  assert.equal(next[0].ends, "2026-12-01");
  assert.equal(next[0].daysLeft, 2);
});

test("a day with no event has none", () => {
  assert.deepEqual(eventsOn(day("2026-08-12")), []);
});

test("nth-weekday dates: Thanksgiving, the last Monday of May, and an offset", () => {
  const thanksgiving = { date: { month: 11, weekday: 4, nth: 4 } };
  assert.equal(holidayDay(thanksgiving, 2026), day("2026-11-26"));
  assert.equal(holidayDay(thanksgiving, 2027), day("2027-11-25"));
  assert.equal(holidayDay({ date: { month: 5, weekday: 1, nth: -1 } }, 2026), day("2026-05-25"));
  assert.equal(holidayDay({ date: { month: 11, weekday: 4, nth: 4, offset: 1 } }, 2026), day("2026-11-27"));
  assert.equal(holidayDay({ date: { month: 12, day: 25 } }, 2026), day("2026-12-25"));
});

test("the countdown line", () => {
  assert.equal(timeLeft({ daysLeft: 1, ends: "2026-11-29" }), "Last day!");
  assert.equal(timeLeft({ daysLeft: 3, ends: "2026-12-01" }), "Last 3 days!");
  assert.equal(timeLeft({ daysLeft: 22, ends: "2026-12-20" }), "Through Dec 20");
  assert.equal(timeLeft(null), "");
});

test("type on an event colour is whichever of black and white reads", () => {
  assert.equal(inkOn("#D4AF37"), "#0A0A0A"); // Black Friday's gold
  assert.equal(inkOn("#2E5BFF"), "#FFFFFF"); // Cyber Monday's blue: black is 3.8:1
  assert.equal(inkOn("#0A0A0A"), "#FFFFFF");
});

// A small catalog: departments with markdowns, full-price products, and the
// cases the page must leave out.
function fixture() {
  const categories = [["clothing", "Clothing"], ["skincare", "Skincare"], ["bags", "Bags"], ["home", "Candles & Home"], ["hair", "Hair Care"]]
    .map(([id, name]) => ({ id, name }));
  const subcategories = [{ id: "hair:hair-oils", name: "Hair Oils" }, { id: "clothing:hats", name: "Hats & Caps" }];
  const brands = [];
  const products = [];
  let n = 0;
  const add = (p) => {
    const id = `p${n++}`;
    products.push({ id, brand: p.brand || `b${n}`, title: `Product ${id}`, category: "clothing", currency: "USD", available: true,
      images: [`https://cdn.shopify.com/s/files/${id}.jpg`], ...p });
    return id;
  };
  for (const c of categories)
    for (let i = 0; i < 12; i++) add({ category: c.id, price: 10 + i * 3, compare_at: 40 + i * 5, subs: c.id === "hair" ? ["hair-oils"] : c.id === "clothing" ? ["hats"] : undefined });
  const ids = {
    fullPrice: add({ price: 30, compare_at: 30 }),
    tiny: add({ price: 1, compare_at: 20 }),
    placeholder: add({ price: 5, compare_at: 500 }),
    soldOut: add({ price: 10, compare_at: 50, available: false }),
    foreign: add({ price: 10, compare_at: 50, currency: "GBP" }),
    adult: add({ price: 10, compare_at: 60, subs: ["sexual-wellness"] }),
    noPhoto: add({ price: 10, compare_at: 60, images: [] }),
  };
  for (const p of products) if (!brands.some((b) => b.id === p.brand)) brands.push({ id: p.brand, name: `Brand ${p.brand}` });
  return { catalog: { generated_at: "2026-11-29T00:00:00Z", categories, subcategories, brands, products }, ids };
}

const allIds = (page) => [...page.upTo.ids, ...page.tiles.map((t) => t.id), ...page.strip, ...page.circles.map((c) => c.id),
  ...page.hot.map((h) => h.id), ...page.trending.flatMap((t) => t.ids)];

test("every product on the page is a real markdown, shown once, and in the payload", () => {
  const { catalog, ids } = fixture();
  const page = mobileHome(catalog, { day: day("2026-11-29"), cut: new Set(), events: [] });
  const shown = allIds(page);
  assert.equal(new Set(shown).size, shown.length, "a product appears twice");
  const sent = new Map(page.products.map((p) => [p.id, p]));
  for (const id of shown) {
    const p = sent.get(id);
    assert.ok(p, `${id} missing from the payload`);
    assert.ok(p.compare_at > p.price && p.price >= 5 && p.available && p.currency === "USD", `${id} isn't a headline markdown`);
  }
  for (const left of Object.values(ids)) assert.ok(!shown.includes(left), `${left} shouldn't be on the page`);
  assert.equal(page.products.length, new Set(shown).size, "the payload carries only what the page shows");
});

// 2026-11-29 ("Site takes a while to load"): the page draws before the home
// catalog lands, so it carries each product's brand: the name a card shows
// and what usesMarracatCart reads to choose "Add to cart", nothing more.
test("the payload carries each product's brand, and only what a card needs", () => {
  const { catalog } = fixture();
  catalog.brands[0] = { ...catalog.brands[0], shopify: true, platform: "shopify", checkout: "add", tagline: "long words", instagram: "x" };
  const page = mobileHome(catalog, { day: day("2026-11-29"), cut: new Set(), events: [] });
  const brands = new Map(page.brands.map((b) => [b.id, b]));
  for (const p of page.products) assert.equal(brands.get(p.brand)?.name, `Brand ${p.brand}`, `${p.id}'s brand`);
  assert.equal(brands.size, new Set(page.products.map((p) => p.brand)).size, "no brand the page doesn't show");
  for (const b of page.brands) for (const key of Object.keys(b)) assert.ok(["id", "name", "shopify", "platform", "checkout"].includes(key), key);
});

test("the sections are filled and named from the catalog", () => {
  const { catalog } = fixture();
  const page = mobileHome(catalog, { day: day("2026-11-29"), cut: new Set(), events: [] });
  assert.equal(page.upTo.ids.length, 2);
  const eligible = catalog.products.filter((p) => p.available && p.currency === "USD" && p.price >= 5 && p.images.length
    && percentOff(p) >= 0.1 && percentOff(p) <= 0.9 && !(p.subs || []).includes("sexual-wellness"));
  assert.equal(page.upTo.percent, Math.floor(Math.max(...eligible.map(percentOff)) * 100));
  assert.equal(page.aisles.length, 4);
  assert.equal(page.tiles.length, 2);
  assert.equal(page.strip.length, 10);
  assert.equal(page.circles.length, 5);
  assert.equal(page.hot.length, new Set(page.hot.map((h) => h.line)).size, "two hot prices from one aisle");
  const hair = page.circles.find((c) => c.category === "hair");
  assert.equal(hair.name, "Hair Care");
  for (const t of page.trending) assert.ok(t.ids.length >= 2);
  assert.equal(page.event, null);
});

test("the big slots prefer products the Mac cut out, and those carry the cut-out's path", () => {
  const { catalog } = fixture();
  // A shallow markdown (the last bag), which wouldn't make a big slot on its own.
  const deep = catalog.products.filter((p) => p.category === "bags").at(-1);
  const cut = new Set([cutoutName(deep.images[0])]);
  const page = mobileHome(catalog, { day: day("2026-11-29"), cut, events: [] });
  const sent = page.products.find((p) => p.id === deep.id);
  assert.ok(sent, "the cut-out product should take a slot");
  assert.equal(sent.cut, `/cutouts/${cutoutName(deep.images[0])}.webp`);
  assert.ok(page.products.filter((p) => p.id !== deep.id).every((p) => !p.cut));
});

test("the picks are the same all day and change from day to day", () => {
  const { catalog } = fixture();
  const a = mobileHome(catalog, { day: day("2026-11-29"), cut: new Set(), events: [] });
  const b = mobileHome(catalog, { day: day("2026-11-29"), cut: new Set(), events: [] });
  const c = mobileHome(catalog, { day: day("2026-11-30"), cut: new Set(), events: [] });
  assert.deepEqual(allIds(a), allIds(b));
  assert.notDeepEqual(allIds(a), allIds(c));
});

test("cut-out names are 16 hex characters of the photo's hash, the Mac's and the server's alike", () => {
  assert.match(cutoutName("https://cdn.shopify.com/a.jpg"), /^[0-9a-f]{16}$/);
  // scripts/web_cutouts.sh takes the names from the server, so the two can't drift; the hash is SHA-1.
  assert.equal(cutoutName("https://cdn.shopify.com/a.jpg"), createHash("sha1").update("https://cdn.shopify.com/a.jpg").digest("hex").slice(0, 16));
  assert.notEqual(cutoutName("https://cdn.shopify.com/a.jpg"), cutoutName("https://cdn.shopify.com/b.jpg"));
  const { catalog } = fixture();
  const list = cutoutCandidates(catalog.products);
  assert.ok(list.length > 0);
  for (const c of list) assert.equal(c.name, cutoutName(c.image));
});

test("the cut-out list is read from index.json and re-read when it changes", () => {
  const dir = mkdtempSync(join(tmpdir(), "cutouts-"));
  assert.equal(cutouts(dir).size, 0, "no list yet: no cut-outs");
  writeFileSync(join(dir, "index.json"), JSON.stringify({ cut: ["0123456789abcdef"] }));
  assert.ok(cutouts(dir).has("0123456789abcdef"));
  writeFileSync(join(dir, "index.json"), JSON.stringify({ cut: ["0123456789abcdef", "fedcba9876543210"] }));
  utimesSync(join(dir, "index.json"), new Date(), new Date(Date.now() + 5000));
  assert.equal(cutouts(dir).size, 2);
  writeFileSync(join(dir, "index.json"), "not json");
  utimesSync(join(dir, "index.json"), new Date(), new Date(Date.now() + 10000));
  assert.equal(cutouts(dir).size, 0, "a broken list shows every photo whole");
});
