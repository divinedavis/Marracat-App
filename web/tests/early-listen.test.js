import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import { readFileSync } from "node:fs";
import { listenEarly, takeEarly, MAX_WAITING } from "../server/early-listen.js";

// 2026-12-16: the catalog refresh restarts the server every 3 hours and the
// server read the whole catalog before it opened its port, so for 20-30 s
// nginx answered every /api/ call with 502 (111 refused connections in 26
// hours). The port now opens first and those requests wait for the app.

const echo = (req, res) => {
  let body = "";
  req.on("data", (c) => { body += c; });
  req.on("end", () => res.writeHead(200, { "Content-Type": "application/json" }).end(JSON.stringify({ url: req.url, method: req.method, body })));
};
const portOf = (early) => early.server.address().port;
const closed = (early) => new Promise((done) => { early.server.closeAllConnections(); early.server.close(done); });
const until = async (check) => { while (!check()) await new Promise((r) => setTimeout(r, 5)); };

test("requests that arrive before the app is ready are answered once it is, in order, bodies intact", async () => {
  const early = await listenEarly(0);
  const base = `http://127.0.0.1:${portOf(early)}`;
  const first = fetch(`${base}/api/products/one`);
  await until(() => early.waiting() === 1);
  const second = fetch(`${base}/api/events`, { method: "POST", body: "tapped" });
  await until(() => early.waiting() === 2);
  const seen = [];
  early.handOver((req, res) => { seen.push(req.url); echo(req, res); });
  const [a, b] = await Promise.all([first, second]);
  assert.equal(a.status, 200);
  assert.deepEqual(await a.json(), { url: "/api/products/one", method: "GET", body: "" });
  assert.deepEqual(await b.json(), { url: "/api/events", method: "POST", body: "tapped" });
  assert.deepEqual(seen, ["/api/products/one", "/api/events"]);
  assert.equal(early.waiting(), 0);
  await closed(early);
});

test("after the hand-over a request goes straight to the app", async () => {
  const early = await listenEarly(0);
  early.handOver(echo);
  const answer = await fetch(`http://127.0.0.1:${portOf(early)}/api/health`);
  assert.equal((await answer.json()).url, "/api/health");
  assert.equal(early.waiting(), 0);
  await closed(early);
});

test("a waiting request whose client gave up is not handed to the app", async () => {
  const early = await listenEarly(0);
  const gone = http.get({ host: "127.0.0.1", port: portOf(early), path: "/api/gone" });
  gone.on("error", () => {});
  await until(() => early.waiting() === 1);
  gone.destroy();
  // The server learns of the hang-up a moment after the client's side closes.
  await new Promise((r) => setTimeout(r, 100));
  const kept = fetch(`http://127.0.0.1:${portOf(early)}/api/kept`);
  await until(() => early.waiting() === 2);
  const seen = [];
  early.handOver((req, res) => { seen.push(req.url); echo(req, res); });
  assert.equal((await kept).status, 200);
  assert.deepEqual(seen, ["/api/kept"]);
  await closed(early);
});

test("a start-up that never finishes does not collect requests without limit", async () => {
  const early = await listenEarly(0);
  const agent = new http.Agent({ keepAlive: false, maxSockets: MAX_WAITING + 1 });
  const ask = () => new Promise((done, fail) => {
    const req = http.get({ host: "127.0.0.1", port: portOf(early), path: "/api/x", agent }, (res) => { res.resume(); done(res); });
    req.on("error", fail);
  });
  const held = Array.from({ length: MAX_WAITING }, () => ask().catch(() => null));
  await until(() => early.waiting() === MAX_WAITING);
  const turnedAway = await ask();
  assert.equal(turnedAway.statusCode, 503);
  assert.equal(turnedAway.headers["retry-after"], "30");
  assert.equal(early.waiting(), MAX_WAITING);
  early.handOver(echo);
  assert.ok((await Promise.all(held)).every((res) => res && res.statusCode === 200));
  agent.destroy();
  await closed(early);
});

test("the app takes the port boot.js opened exactly once", async () => {
  const early = await listenEarly(0);
  assert.equal(takeEarly(), early);
  assert.equal(takeEarly(), null, "a second start in the same process opens its own port");
  await closed(early);
});

test("a port that is taken fails the start instead of hanging", async () => {
  const early = await listenEarly(0);
  await assert.rejects(listenEarly(portOf(early)), { code: "EADDRINUSE" });
  await closed(early);
});

// The point is lost if anything slow is loaded before the port opens: boot.js
// may import only early-listen.js, and early-listen.js only node: built-ins.
test("nothing is loaded before the port opens", () => {
  const imports = (file) => [...readFileSync(new URL(`../server/${file}`, import.meta.url), "utf8").matchAll(/^import\s[^;]*?from\s+["']([^"']+)["']|^import\s+["']([^"']+)["']/gm)].map((m) => m[1] || m[2]);
  assert.deepEqual(imports("boot.js"), ["./early-listen.js"]);
  assert.ok(imports("early-listen.js").every((name) => name.startsWith("node:")), "early-listen.js imports only node: built-ins");
  const boot = readFileSync(new URL("../server/boot.js", import.meta.url), "utf8");
  assert.ok(boot.indexOf("await listenEarly(") < boot.indexOf('await import("./index.js")'), "the port opens before the app is imported");
});

test("the service and npm start run boot.js, and the app takes over its port", () => {
  const unit = readFileSync(new URL("../marracat-web.service", import.meta.url), "utf8");
  assert.match(unit, /^ExecStart=\/usr\/bin\/node server\/boot\.js$/m);
  const scripts = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")).scripts;
  assert.equal(scripts.start, "node server/boot.js");
  const index = readFileSync(new URL("../server/index.js", import.meta.url), "utf8");
  assert.match(index, /early \? early\.handOver\(app\) : app\.listen\(port, "127\.0\.0\.1"\)/);
});

// A held request is only answered if nginx waits for it. The load takes 22-26 s
// on the droplet and took 41 s under load (2026-12-16), when nginx's 30 s limit
// answered 85 of 150 waiting requests with 504.
test("nginx waits a full minute for the app on every proxied path", () => {
  const nginx = readFileSync(new URL("../nginx.conf", import.meta.url), "utf8");
  const waits = [...nginx.matchAll(/^\s*proxy_read_timeout\s+(\d+)s;/gm)].map((m) => Number(m[1]));
  const proxied = [...nginx.matchAll(/^\s*proxy_pass\s+http:\/\/127\.0\.0\.1:3107/gm)].length;
  assert.ok(waits.length >= 9, `found ${waits.length} proxy_read_timeout lines`);
  assert.ok(waits.every((s) => s >= 60), `every wait is at least 60 s: ${waits.join(", ")}`);
  assert.ok(waits.length >= proxied - 1, `${proxied} proxied paths, ${waits.length} with a wait set`);
});
