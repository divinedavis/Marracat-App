// The phone homepage (owner, 2026-11-29: "Can we have our mobile site match
// this", from a recording of a big retailer's Black Friday site; the layout
// only, in Marracat's own words and the event's own colours). One small
// payload with every product the page draws, picked here so a phone never
// waits for the full catalog:
//
//   event      the running event from the app's own calendar (holidays.json),
//              its colours and how many days it has left
//   upTo       "Up to N% off" with two products
//   aisles     the four departments with the most markdowns (buttons)
//   tiles      two big markdowns, one product each
//   strip      a row of markdowns with Add to cart
//   circles    up to nine departments, each with its top markdown
//   hot        four low prices, each named by its aisle
//   trending   tabs (Clothing, Beauty, Home, Bags) of markdowns
//
// A product whose photo the Mac cut out cleanly (scripts/web_cutouts.sh, the
// app's own LiftCheck) carries `cut`, the cut-out's path; the big visual slots
// prefer those, and the page shows the plain photo for any other.
import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import { keptOffHome } from "../src/catalog.js";
import { dayNumber, rotateDaily } from "../src/daily.js";

const HOLIDAYS = [new URL("./holidays.json", import.meta.url), new URL("../../Marracat/Resources/holidays.json", import.meta.url)];
export const CUTOUT_DIR = process.env.MARRACAT_CUTOUT_DIR || "/var/www/marracat-catalog/cutouts";

// A markdown worth a headline: at least 10% off and no more than 90% (beyond
// that it is almost always a placeholder compare-at price), at $5 or more
// (under that it was mostly stickers, beads and screen protectors).
const MIN_OFF = 0.1, MAX_OFF = 0.9, MIN_PRICE = 5;
const TABS = [
  ["clothing", "Clothing", ["clothing"]],
  ["beauty", "Beauty", ["skincare", "makeup", "hair", "fragrance", "bath-body"]],
  ["home", "Home", ["home", "household"]],
  ["bags", "Bags", ["bags"]],
];

// The cut-out's file name for a photo: the Mac and this server name it alike.
export const cutoutName = (url) => createHash("sha1").update(String(url)).digest("hex").slice(0, 16);

export const percentOff = (p) => (p.compare_at > p.price && p.price > 0 ? 1 - p.price / p.compare_at : 0);

function isDeal(p) {
  const off = percentOff(p);
  return p.available && (p.currency || "USD") === "USD" && p.price >= MIN_PRICE && p.images?.length && off >= MIN_OFF && off <= MAX_OFF && !keptOffHome(p);
}

// ---- The event calendar (Marracat/HolidayTheme.swift, in New York's days) ----

let holidayFile;
function holidays() {
  if (holidayFile === undefined) {
    const path = HOLIDAYS.find((u) => existsSync(u));
    holidayFile = path ? JSON.parse(readFileSync(path, "utf8")).holidays || [] : [];
  }
  return holidayFile;
}

/// The holiday's day in `year` as a day number (days since 1970-01-01).
export function holidayDay(h, year) {
  const { month, day, weekday, nth, offset = 0 } = h.date || {};
  let d;
  if (day) d = Date.UTC(year, month - 1, day);
  else if (weekday && nth) {
    const want = weekday % 7; // ISO 1 = Monday ... 7 = Sunday; getUTCDay 0 = Sunday
    if (nth > 0) {
      const first = new Date(Date.UTC(year, month - 1, 1));
      d = Date.UTC(year, month - 1, 1 + ((want - first.getUTCDay() + 7) % 7) + (nth - 1) * 7);
    } else {
      const last = new Date(Date.UTC(year, month, 0));
      d = Date.UTC(year, month - 1, last.getUTCDate() - ((last.getUTCDay() - want + 7) % 7));
    }
    if (new Date(d).getUTCMonth() !== month - 1) return null;
  } else return null;
  return Math.floor(d / 86400000) + offset;
}

/// The running events with Home rows, the one ending soonest first (as the
/// app's HolidayCalendar.events), on `today` (a day number).
export function eventsOn(today = dayNumber(), list = holidays()) {
  const year = new Date(today * 86400000).getUTCFullYear();
  const on = [];
  for (const h of list) {
    if (!h.event || !h.rows || !h.banner) continue;
    for (const y of [year - 1, year, year + 1]) {
      const day = holidayDay(h, y);
      if (day == null) continue;
      const from = day + h.event.from, to = day + h.event.to;
      if (today >= from && today <= to) on.push({ h, to });
    }
  }
  return on.sort((a, b) => a.to - b.to).map(({ h, to }) => ({
    id: h.id,
    name: h.name,
    title: h.event.name || h.name,
    colors: h.banner,
    ends: new Date(to * 86400000).toISOString().slice(0, 10),
    daysLeft: to - today + 1,
  }));
}

// ---- The picks ----

let cutoutIndex = { mtime: -1, names: new Set() };
/// Changes whenever cutouts/index.json does (a cache key).
export const cutoutsVersion = () => cutoutIndex.mtime;
/// The names of the photos cut out cleanly (cutouts/index.json, written by
/// scripts/web_cutouts.sh), re-read when the file changes.
export function cutouts(dir = CUTOUT_DIR) {
  const file = dir + "/index.json";
  try {
    const mtime = statSync(file).mtimeMs;
    if (mtime !== cutoutIndex.mtime) cutoutIndex = { mtime, names: new Set(JSON.parse(readFileSync(file, "utf8")).cut || []) };
  } catch {
    cutoutIndex = { mtime: -1, names: new Set() };
  }
  return cutoutIndex.names;
}

/// Products that could take a slot, for the Mac to cut out ahead of time:
/// the deepest markdowns overall, in each department, and the low prices.
export function cutoutCandidates(compact, perDepartment = 24, overall = 120) {
  const deals = compact.filter(isDeal).sort((a, b) => percentOff(b) - percentOff(a));
  const pick = new Map();
  for (const p of deals.slice(0, overall)) pick.set(p.id, p);
  const seen = new Map();
  for (const p of deals) {
    const n = seen.get(p.category) || 0;
    if (n < perDepartment) { pick.set(p.id, p); seen.set(p.category, n + 1); }
  }
  for (const p of lowPrices(deals).slice(0, 60)) pick.set(p.id, p);
  return [...pick.values()].map((p) => ({ id: p.id, image: p.images[0], name: cutoutName(p.images[0]) }));
}

// Low prices for "Hot prices": $25 or less, the deepest markdowns first.
const lowPrices = (deals) => deals.filter((p) => p.price <= 25);

/// The aisle a product sits in, lowercased for a line such as "hair oils".
function noun(p, aisleNames, departmentNames) {
  for (const leaf of p.subs || []) {
    const name = aisleNames.get(`${p.category}:${leaf}`);
    if (name) return name.toLowerCase();
  }
  return (departmentNames.get(p.category) || "finds").toLowerCase();
}

/// The whole page for `day`. `cut` is the set of cut-out names.
export function mobileHome(catalog, { day = dayNumber(), cut = cutouts(), events = eventsOn(day) } = {}) {
  const departmentNames = new Map((catalog.categories || []).map((c) => [c.id, c.name]));
  const aisleNames = new Map((catalog.subcategories || []).map((s) => [s.id, s.name]));
  const brandsById = new Map((catalog.brands || []).map((b) => [b.id, b]));
  const hasCut = (p) => cut.has(cutoutName(p.images[0]));
  // Deepest first; ties in catalog order. Each day starts a little further in,
  // so the page changes daily without leaving the deepest markdowns.
  const deals = catalog.products.filter(isDeal).sort((a, b) => percentOff(b) - percentOff(a));
  const used = new Set(), brandsUsed = new Set();
  // `count` products from `list`, one a brand, none already on the page;
  // cut-outs first when `cutFirst`.
  const take = (list, count, { cutFirst = false, salt = 0, window = 12, ownBrands = true } = {}) => {
    const fresh = list.filter((p) => !used.has(p.id));
    const ordered = cutFirst ? [...fresh.filter(hasCut), ...fresh.filter((p) => !hasCut(p))] : fresh;
    const head = rotateDaily(ordered.slice(0, window), salt, day);
    const out = [];
    const brands = new Set();
    for (const p of [...head, ...ordered.slice(window)]) {
      if (out.length >= count) break;
      if (brands.has(p.brand) || (ownBrands && brandsUsed.has(p.brand))) continue;
      out.push(p); brands.add(p.brand);
    }
    for (const p of out) { used.add(p.id); brandsUsed.add(p.brand); }
    return out;
  };

  const byDepartment = new Map();
  for (const p of deals) {
    if (!byDepartment.has(p.category)) byDepartment.set(p.category, []);
    byDepartment.get(p.category).push(p);
  }
  const departments = [...byDepartment].filter(([id]) => departmentNames.has(id)).sort((a, b) => b[1].length - a[1].length);

  const upToProducts = take(deals, 2, { cutFirst: true, window: 8 });
  const upTo = {
    percent: deals.length ? Math.floor(percentOff(deals[0]) * 100) : 0,
    departments: departments.slice(0, 3).map(([id]) => departmentNames.get(id)),
    ids: upToProducts.map((p) => p.id),
  };
  const tiles = take(deals, 2, { cutFirst: true, salt: 3 }).map((p) => ({
    id: p.id, percent: Math.round(percentOff(p) * 100), line: `${brandsById.get(p.brand)?.name || ""} ${noun(p, aisleNames, departmentNames)}`.trim(),
  }));
  const strip = take(deals, 10, { salt: 5, window: 30 }).map((p) => p.id);
  const circles = departments.slice(0, 9).map(([id, list]) => {
    const [p] = take(list, 1, { cutFirst: true, salt: 7, ownBrands: false });
    return p && { category: id, name: departmentNames.get(id), id: p.id };
  }).filter(Boolean);
  // Four different aisles: "hats & caps" twice read as a mistake.
  // Each aisle's deepest markdown, a cut-out one if it has any.
  const perAisle = new Map();
  for (const p of lowPrices(deals)) {
    if (used.has(p.id)) continue;
    const line = noun(p, aisleNames, departmentNames), held = perAisle.get(line);
    if (!held || (!hasCut(held) && hasCut(p))) perAisle.set(line, p);
  }
  const hot = take([...perAisle.values()], 4, { cutFirst: true, salt: 11, window: 20 }).map((p) => ({ id: p.id, line: noun(p, aisleNames, departmentNames) }));
  const trending = TABS.map(([key, name, ids]) => ({
    key, name,
    ids: take(deals.filter((p) => ids.includes(p.category)).sort((a, b) => (a.best_rank ?? 999) - (b.best_rank ?? 999)), 8, { salt: 13, window: 24, ownBrands: false }).map((p) => p.id),
  })).filter((t) => t.ids.length >= 2);

  const byId = new Map(deals.map((p) => [p.id, p]));
  // Only what the page draws: the full record is on /api/products/:id.
  const products = [...used].map((id) => byId.get(id)).map((p) => ({
    id: p.id, brand: p.brand, title: p.title, category: p.category, price: p.price, currency: p.currency || "USD",
    compare_at: p.compare_at, available: p.available, variants: p.variants, images: p.images.slice(0, 1),
    cut: hasCut(p) ? `/cutouts/${cutoutName(p.images[0])}.webp` : undefined,
  }));
  return {
    generated_at: catalog.generated_at,
    day,
    event: events[0] || null,
    deals: deals.length,
    upTo,
    aisles: departments.slice(0, 4).map(([id, list]) => ({ category: id, name: departmentNames.get(id), count: list.length })),
    tiles,
    strip,
    circles,
    hot,
    trending,
    products,
    // Each product's brand, as much as a card needs (its name, and whether
    // it checks out in our cart: catalog.js usesMarracatCart), so the page
    // draws without waiting for the 140 KB home catalog.
    brands: [...new Set(products.map((p) => p.brand))].map((id) => brandsById.get(id)).filter(Boolean)
      .map(({ id, name, shopify, platform, checkout }) => ({ id, name, shopify, platform, checkout })),
  };
}
