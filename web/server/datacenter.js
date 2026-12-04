// Networks that host servers, not shoppers (web/metrics/datacenter.json, the
// list the dashboard's log count already used). The visitor tile counts
// /api/visit beacons, and until 2026-11-12 those had no such check: a
// headless crawler that ran the storefront's JavaScript from eight Tencent
// Cloud and Huawei Cloud addresses, one brand page each in four minutes,
// read as the day's 8 web visitors.
//
// From 2026-12-03 the list is backed by the registry: metrics/hosting_ranges.py
// writes every IPv4 range announced by an organisation that rents out
// machines (the list's "hosting_org" pattern over DB-IP's ASN table), and an
// address in one is refused as well. That day all seven "visitors" were
// machines on seven hosts the list had never heard of.
import { readFileSync } from "node:fs";
import { BlockList, isIPv4 } from "node:net";

const list = JSON.parse(readFileSync(new URL("../metrics/datacenter.json", import.meta.url), "utf8"));
const entries = list.groups.flatMap((g) => g.prefixes);
const prefixes = entries.filter((e) => !e.includes("/"));
const blockList = (cidrs) => {
  const b = new BlockList();
  for (const e of cidrs) {
    const [addr, bits] = e.split("/");
    b.addSubnet(addr, Number(bits), isIPv4(addr) ? "ipv4" : "ipv6");
  }
  return b;
};
const nets = blockList(entries.filter((e) => e.includes("/")));
// Shoppers inside those ranges ("people" in the list): iCloud Private Relay
// exits on Fastly and Charter's home internet in 35.x. Until 2026-12-01 a
// real iPhone on either was refused as a server. CIDR entries only.
const people = blockList((list.people || []).flatMap((g) => g.prefixes));

// Apple's own networks ("apple" in the list). The app running there is App
// Review or Apple's testing: in November 2026 they were 15 of the 41 "App
// Store" devices in the visit table, and all 3 that reported a failed sign-in.
const apple = blockList((list.apple || []).flatMap((g) => g.prefixes));

// The hosting ranges file: little-endian uint32 (start, end) pairs, sorted and
// merged. web/deploy.sh builds it on the droplet before the server starts.
// No file, or a damaged one, is an empty table: the rule is skipped and the
// list above still applies.
export const HOSTING_RANGES = process.env.MARRACAT_HOSTING_RANGES || "/var/lib/marracat-metrics/hosting-ranges.bin";
export function readHostingRanges(path = HOSTING_RANGES) {
  try {
    const bytes = readFileSync(path);
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength - (bytes.byteLength % 8));
    const flat = new Uint32Array(view.byteLength / 4);
    for (let i = 0; i < flat.length; i++) flat[i] = view.getUint32(i * 4, true);
    return flat;
  } catch {
    return new Uint32Array(0);
  }
}
/// Whether a dotted IPv4 address falls in one of the ranges of a table.
export function inRanges(flat, a) {
  if (!flat.length || !isIPv4(a)) return false;
  const n = a.split(".").reduce((sum, part) => sum * 256 + Number(part), 0);
  let lo = 0, hi = flat.length / 2;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (flat[2 * mid] <= n) lo = mid + 1; else hi = mid;
  }
  return lo > 0 && n <= flat[2 * lo - 1];
}
let hosting = readHostingRanges();
/// Swap the table in use (tests; the server reads it once, at start).
export function useHostingRanges(flat) {
  hosting = flat;
}

// Express reports an IPv4 client on a dual-stack socket as ::ffff:a.b.c.d.
const plain = (ip) => String(ip || "").replace(/^::ffff:/i, "");
const within = (b, a) => {
  try { return b.check(a, isIPv4(a) ? "ipv4" : "ipv6"); } catch { return false; }
};

export function isDatacenter(ip) {
  const a = plain(ip);
  if (!a) return false;
  if (within(people, a)) return false;
  return prefixes.some((p) => a.startsWith(p)) || within(nets, a) || inRanges(hosting, a);
}

/// Whether an address is on Apple's own network. App beacons ask this: the
/// server-network check above is for browsers and lets every app through.
export function isAppleNetwork(ip) {
  const a = plain(ip);
  return !!a && within(apple, a);
}
