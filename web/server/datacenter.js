// Networks that host servers, not shoppers (web/metrics/datacenter.json, the
// list the dashboard's log count already used). The visitor tile counts
// /api/visit beacons, and until 2026-11-12 those had no such check: a
// headless crawler that ran the storefront's JavaScript from eight Tencent
// Cloud and Huawei Cloud addresses, one brand page each in four minutes,
// read as the day's 8 web visitors.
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

// Express reports an IPv4 client on a dual-stack socket as ::ffff:a.b.c.d.
const plain = (ip) => String(ip || "").replace(/^::ffff:/i, "");
const within = (b, a) => {
  try { return b.check(a, isIPv4(a) ? "ipv4" : "ipv6"); } catch { return false; }
};

export function isDatacenter(ip) {
  const a = plain(ip);
  if (!a) return false;
  if (within(people, a)) return false;
  return prefixes.some((p) => a.startsWith(p)) || within(nets, a);
}

/// Whether an address is on Apple's own network. App beacons ask this: the
/// server-network check above is for browsers and lets every app through.
export function isAppleNetwork(ip) {
  const a = plain(ip);
  return !!a && within(apple, a);
}
