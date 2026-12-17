// The service's entry (marracat-web.service). It opens the port first, then
// loads the app: requests that come in while the catalog is being read wait
// for it instead of getting a 502 (early-listen.js says why).
//
// Keep this file to the one import below. A second static import would be
// loaded before the port opens.
import { listenEarly } from "./early-listen.js";

const port = Number(process.env.PORT || 3107);
try {
  await listenEarly(port, "127.0.0.1");
  console.log(`Marracat port ${port} open, loading the catalog`);
  await import("./index.js");
} catch (e) {
  // A port that is taken or an app that cannot load: leave with an error, so
  // systemd restarts it and a deploy's health check fails and rolls back.
  console.error("Marracat could not start:", e);
  process.exit(1);
}
