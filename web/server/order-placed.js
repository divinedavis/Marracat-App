import { productDetails, allProducts } from "./catalog.js";
import { restockMailer } from "./restock.js";
import { claimPush, releasePush } from "./push-once.js";

// "Your order went through", from Marracat, as soon as the app reports a paid
// order (owner, 2026-12-24). A creator who bought in the app wasn't sure her
// order was placed: the only email was the brand's own, forwarded as plain
// text. A signed-in shopper gets this email at the account's verified
// address; a guest, whose email Marracat doesn't have, gets a notification.
//
// Once per order: the app reports an order again from a second phone or after
// a reinstall (one came 19 days later, the day it was delivered), so an order
// number already followed on any of the account's phones says nothing, and
// each order is claimed in push_log before anything is sent. A late report
// carries `placedAt` and is ignored past FRESH_MS.
//
// Security: the request never names a recipient. The only client text used is
// the item title, escaped, on mail to the shopper's own account, and an
// account gets at most PER_DAY of these. ORDER_PLACED=off turns it all off.
//
// The email waits for ORDER_PLACED_EMAIL=on: on 2026-12-24 a test of it, like
// every hello@marracat.com message since October, never reached the owner's
// Gmail inbox. Until that's fixed only the guest notification goes out.

export const FRESH_MS = 30 * 60_000;
export const PER_DAY = 20;
const RETRY_MS = [60_000, 5 * 60_000];

const has = (db, table) => !!db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?").get(table);
const escapeHTML = (v) => String(v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const line = (v, max) => String(v || "").replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim().slice(0, max);
const orderNumber = (gid) => String(gid || "").split("/").pop().split("?")[0];

/// The account signed in on this phone, or null.
function accountOn(db, device) {
  if (!has(db, "restock_links") || !has(db, "users")) return null;
  return db.prepare("SELECT u.id, u.name, u.email FROM restock_links l JOIN users u ON u.id = l.user_id WHERE l.device=?").get(device) || null;
}

/// Whether this report is an order Marracat hasn't heard of: asked before the
/// order is stored. Looks at this phone and the account's other phones.
export function isNewOrder(db, { device, checkoutID, orderID, placedAt, now = Date.now() }) {
  if (Number.isFinite(placedAt) && now - placedAt > FRESH_MS) return false;
  const user = accountOn(db, device);
  const devices = new Set([device]);
  if (user) for (const r of db.prepare("SELECT device FROM restock_links WHERE user_id=?").all(user.id)) devices.add(r.device);
  const number = orderID ? orderNumber(orderID) : null;
  for (const d of devices)
    for (const r of db.prepare("SELECT checkout_id, order_gid FROM tracked_orders WHERE device=?").all(d))
      if (r.checkout_id === checkoutID || (number && r.order_gid && orderNumber(r.order_gid) === number)) return false;
  return true;
}

/// The catalog product behind the item the app named, for its photo.
export function productFor(brandID, title, { products = allProducts, details = productDetails } = {}) {
  const want = line(title, 300).toLowerCase();
  if (!want) return null;
  const hit = products().find((p) => p.brand === brandID && line(p.title, 300).toLowerCase() === want);
  return hit ? details(hit.id) || hit : null;
}

// Mail apps don't draw every format Shopify stores, so its CDN resizes and
// serves one they do. Any other https photo is used as it is.
function photoURL(product) {
  let url;
  try { url = new URL(product?.images?.[0]); } catch { return null; }
  if (url.protocol !== "https:") return null;
  if (url.hostname === "cdn.shopify.com") url.searchParams.set("width", "192");
  return url.toString();
}

export function orderPlacedEmail({ to, name, brand, item, more = 0, photo }) {
  const first = line(name, 80).split(" ")[0];
  const shop = line(brand, 80), what = line(item, 120);
  const hi = `${first ? `Hi ${first}, your` : "Your"} order with ${shop} is placed.`;
  const extra = more > 0 ? `and ${more} more item${more === 1 ? "" : "s"}` : "";
  const next = `${shop} will email your receipt, then tracking when it ships. You can follow the order in the Marracat app under You > Orders.`;
  const foot = [`${shop} sells and ships this order. Questions? Reply to this email.`, "Marracat never asks for passwords or payment details by email."];
  const e = escapeHTML;
  const row = (css, html) => `<tr><td style="${css}">${html}</td></tr>`;
  const table = 'role="presentation" width="100%" cellpadding="0" cellspacing="0"';
  const itemRow = what ? row("padding-top:24px", `<table ${table} style="border-top:1px solid #e5e5ea;border-bottom:1px solid #e5e5ea"><tr>` +
    (photo ? `<td width="96" style="padding:16px 16px 16px 0"><img src="${e(photo)}" width="96" alt="" style="display:block;width:96px;height:auto;border-radius:8px"></td>` : "") +
    `<td style="padding:16px 0;font-size:16px;line-height:22px"><span style="font-weight:500">${e(what)}</span><br>` +
    `<span style="color:#6b6b70">${extra ? `${e(extra)}<br>` : ""}${e(shop)}</span></td></tr></table>`) : "";
  return {
    to,
    subject: `Order placed with ${shop}`,
    text: `Your order went through\n\n${hi}\n\n${what ? `${what}${extra ? ` ${extra}` : ""}\n\n` : ""}What happens next\n${next}\n\n${foot.join("\n")}`,
    html: `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>` +
      `<body style="margin:0;background:#fff;color:#1c1c1e;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-weight:400">` +
      `<table ${table}><tr><td align="center" style="padding:32px 20px 40px"><table ${table} style="max-width:480px;text-align:left">` +
      row("", `<img src="https://marracat.com/icon-192.png" width="44" height="44" alt="Marracat" style="display:block;border-radius:10px">`) +
      row("padding-top:24px;font-size:26px;line-height:32px;font-weight:500", "Your order went through") +
      row("padding-top:12px;font-size:16px;line-height:24px", e(hi)) + itemRow +
      row("padding-top:24px;font-size:16px;line-height:24px", `<span style="font-weight:500">What happens next</span><br>${e(next)}`) +
      row("padding-top:28px;font-size:13px;line-height:19px;color:#6b6b70", foot.map(e).join("<br>")) +
      `</table></td></tr></table></body></html>`,
    headers: { "Auto-Submitted": "auto-generated" },
  };
}

/// Tells the shopper, by email or (a guest) by notification. Returns "email",
/// "push" or null. Never throws: the order is already placed.
export async function announceOrder(db, { device, brand, checkoutID, orderID, itemTitle, itemCount },
  { env = process.env, mail = null, apns = null, now = Date.now, log = console.log, lookup, wait = (ms) => new Promise((r) => { setTimeout(r, ms).unref(); }) } = {}) {
  if (env.ORDER_PLACED === "off") return null;
  try {
    const user = accountOn(db, device);
    const who = user?.id || device;
    if (user && env.ORDER_PLACED_EMAIL !== "on") return null;
    const key = `placed|${brand.id}|${orderNumber(orderID || checkoutID)}`;
    if (!claimPush(db, who, key, now())) return null;
    const sent = db.prepare("SELECT COUNT(*) AS n FROM push_log WHERE who=? AND key LIKE 'placed|%' AND sent>?").get(String(who), now() - 86400_000).n;
    if (sent > PER_DAY) { log(`Order placed: ${PER_DAY}/day cap for one shopper`); return null; }
    if (user?.email && mail) {
      const product = productFor(brand.id, itemTitle, lookup);
      const message = orderPlacedEmail({ to: user.email, name: user.name, brand: brand.name, item: itemTitle,
        more: Number.isInteger(itemCount) ? itemCount - 1 : 0, photo: photoURL(product) });
      for (let i = 0; ; i++) {
        try { await mail(message); return "email"; }
        catch (e) {
          log(`Order placed email failed (${e.code || e.name})`);
          if (i >= RETRY_MS.length) { releasePush(db, who, key); return null; }
          await wait(RETRY_MS[i]);
        }
      }
    }
    const phone = has(db, "restock_devices") ? db.prepare("SELECT token, environment FROM restock_devices WHERE hash=?").get(device) : null;
    if (!phone?.token || !apns?.configured?.()) return null;
    const result = await apns.send(phone, { aps: { alert: { title: "Your order went through", body: `Your order with ${line(brand.name, 80)} is placed.` }, sound: "default" },
      trackedOrder: { orderID: orderID || null, brandID: brand.id } });
    if (result.status === 200) return "push";
    log(`Order placed push not delivered (${result.status} ${result.reason})`);
    releasePush(db, who, key);
  } catch (e) { log(`Order placed notice failed (${e.name})`); }
  return null;
}

export const orderMailer = restockMailer;
