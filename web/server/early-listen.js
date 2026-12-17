// The port opens before the catalog loads (boot.js), and requests that arrive
// in the meantime wait for the app instead of being refused.
//
// Why: the server reads the whole catalog before it can answer, 20-30 s on the
// 1-CPU droplet, and the catalog refresh restarts it every 3 hours. With the
// port shut for that long, nginx answered every /api/ call with 502: 111
// refused connections in the 26 hours to 2026-12-16, among them shoppers'
// product pages and the visit and event beacons. A request that waits 20 s is
// slow; one that is refused is lost.
//
// Only node: built-ins may be imported here. Anything else would run before
// the port opens, which is the delay this file exists to remove
// (tests/early-listen.test.js checks it).
import http from "node:http";

// More waiting requests than this are turned away at once: a start-up that
// never finishes must not collect them without limit.
export const MAX_WAITING = 500;

let opened = null;

// Opens the port and holds what arrives. Resolves once the port is open, so
// the caller can start the slow work knowing nothing is being refused.
export function listenEarly(port, host = "127.0.0.1") {
  let handler = null;
  const waiting = [];
  const server = http.createServer((req, res) => {
    if (handler) return handler(req, res);
    if (waiting.length >= MAX_WAITING) {
      res.writeHead(503, { "Retry-After": "30", "Content-Type": "text/plain" });
      return res.end("Starting up, try again shortly");
    }
    waiting.push([req, res]);
  });
  const early = {
    server,
    waiting: () => waiting.length,
    // The app takes over: first the requests that waited, oldest first, then
    // everything after. One whose client gave up is dropped.
    handOver(app) {
      handler = app;
      for (const [req, res] of waiting.splice(0)) {
        if (req.socket.destroyed || res.writableEnded) continue;
        app(req, res);
      }
      return server;
    },
  };
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, host, () => {
      server.off("error", reject);
      opened = early;
      resolve(early);
    });
  });
}

// What boot.js opened, once. Null when the app was started on its own
// (`node server/index.js`), which then opens the port itself.
export function takeEarly() {
  const early = opened;
  opened = null;
  return early;
}
