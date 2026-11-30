// The phone homepage's own data, asked for in the page's first moments
// (owner, 2026-11-29: "Site takes a while to load"). The page script is half
// a megabyte; until now this request waited for it to download and run, and
// then for the 140 KB home catalog, before it even began. MobileHome.jsx takes
// this answer. A plain file, not an inline script: the site's
// Content-Security-Policy allows scripts only from itself.
(function () {
  try {
    if (window.__mobileHomeStarted || location.pathname !== "/" || !matchMedia("(max-width: 640px)").matches) return;
    window.__mobileHomeStarted = true;
    window.__mobileHome = fetch("/api/mobile-home")
      .then(function (r) { return r.ok ? r.json() : null; })
      .catch(function () { return null; });
  } catch (e) {}
})();
