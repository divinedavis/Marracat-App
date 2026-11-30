import { test, expect, webkit, devices, blockAnalytics } from "./fixtures.js";

// The phone homepage (src/MobileHome.jsx, server/mobile-home.js): a phone-width
// window gets the event layout, a desktop window keeps the usual homepage.
const PHONE = { width: 390, height: 844 };

test("a phone opens on the running event's deals", async ({ page }) => {
  await page.setViewportSize(PHONE);
  await page.goto("/");
  const home = page.getByTestId("mobile-home");
  await expect(home).toBeVisible({ timeout: 60000 });
  await expect(page.getByRole("heading", { name: /Your next favorite/ })).toHaveCount(0);
  await expect(home.getByText(/^Up to$/)).toBeVisible();
  await expect(home.getByRole("navigation", { name: "Departments on sale" }).getByRole("link")).toHaveCount(4);
  // Every product link opens a product; every department link its markdowns.
  for (const href of await home.locator("a[href^='/p/']").evaluateAll((as) => as.map((a) => a.getAttribute("href"))))
    expect(href).toMatch(/^\/p\/[^/?#]+$/);
  for (const href of await home.getByRole("navigation", { name: "Deals by department" }).getByRole("link").evaluateAll((as) => as.map((a) => a.getAttribute("href"))))
    expect(href).toMatch(/sale=1/);
  await page.screenshot({ path: "test-results/mobile-home.png" });
});

test("the event banner counts down in the event's colours", async ({ page }) => {
  await page.setViewportSize(PHONE);
  await page.route("**/api/mobile-home", async (route) => {
    const live = await (await route.fetch()).json();
    live.event = { id: "cyber-monday", name: "Cyber Monday", title: "Cyber Monday Deals", colors: ["#2E5BFF", "#0A0A0A"], ends: "2026-12-01", daysLeft: 2 };
    await route.fulfill({ json: live });
  });
  await page.goto("/");
  const home = page.getByTestId("mobile-home");
  await expect(home.getByText("Last 2 days!")).toBeVisible({ timeout: 60000 });
  await expect(home.getByRole("link", { name: /Shop Cyber Monday Deals/ })).toBeVisible();
  await expect(home.getByRole("heading", { name: "Can’t-miss Cyber Monday savings" })).toBeVisible();
  // White on the blue (black reads at only 3.8:1 there).
  const aisle = home.getByRole("navigation", { name: "Departments on sale" }).getByRole("link").first();
  await expect(aisle).toHaveCSS("background-color", "rgb(46, 91, 255)");
  await expect(aisle).toHaveCSS("color", "rgb(255, 255, 255)");
});

test("with no event running there's no banner, and the rest still shows", async ({ page }) => {
  await page.setViewportSize(PHONE);
  await page.route("**/api/mobile-home", async (route) => {
    const live = await (await route.fetch()).json();
    await route.fulfill({ json: { ...live, event: null } });
  });
  await page.goto("/");
  const home = page.getByTestId("mobile-home");
  await expect(home.getByRole("heading", { name: "Can’t-miss savings" })).toBeVisible({ timeout: 60000 });
  await expect(home.getByText(/^Last /)).toHaveCount(0);
});

test("trending tabs switch, and Add to cart fills the cart", async ({ page }) => {
  await page.setViewportSize(PHONE);
  await page.goto("/");
  const trending = page.getByTestId("mobile-home").locator(".m-trending");
  await expect(trending).toBeVisible({ timeout: 60000 });
  const tabs = trending.getByRole("tab");
  const first = await trending.getByRole("tabpanel").locator(".m-title").first().textContent();
  await tabs.nth(1).click();
  await expect(tabs.nth(1)).toHaveAttribute("aria-selected", "true");
  await expect(trending.getByRole("tabpanel").locator(".m-title").first()).not.toHaveText(first);
  const add = page.getByTestId("mobile-home").getByRole("button", { name: "Add to cart" }).first();
  if (await add.count()) {
    await add.click();
    await expect(page.getByText("Added to your cart")).toBeVisible();
  }
});

// 2026-11-29 ("Site takes a while to load"): the page's data is asked for by
// public/early-home.js as the page opens, once, and the page draws without
// waiting for the home catalog, brand names and buttons included.
test("a phone draws the deals before the home catalog arrives, asking for them once", async ({ page }) => {
  await page.setViewportSize(PHONE);
  let asked = 0;
  page.on("request", (r) => { if (new URL(r.url()).pathname === "/api/mobile-home") asked++; });
  // Hold the home catalog and the full one back until the deals are on screen.
  let release;
  const held = new Promise((resolve) => { release = resolve; });
  await page.route(/\/api\/(home|catalog)\b/, async (route) => { await held; await route.continue(); });
  await page.goto("/");
  const home = page.getByTestId("mobile-home");
  await expect(home.locator(".m-upto")).toBeVisible({ timeout: 60000 });
  await expect(home.locator(".m-card .m-by").first()).not.toBeEmpty();
  await expect(home.getByRole("button", { name: /^(Add to cart|Choose options)$/ }).first()).toBeVisible();
  release();
  await expect(page.locator(".loading-state")).toHaveCount(0);
  await expect(home.locator(".m-upto")).toBeVisible();
  expect(asked).toBe(1);
});

test("a phone asks for the deals while the page script is still downloading", async ({ page }) => {
  await page.setViewportSize(PHONE);
  let askedEarly = false;
  const asked = new Promise((resolve) => page.on("request", (r) => { if (new URL(r.url()).pathname === "/api/mobile-home") resolve(); }));
  // Hold the page script until the deals are asked for (or 10 s go by).
  await page.route(/\/(assets\/index-[^/]+|src\/main)\.jsx?$/, async (route) => {
    askedEarly = await Promise.race([asked.then(() => true), new Promise((r) => setTimeout(() => r(false), 10000))]);
    await route.continue();
  });
  await page.goto("/");
  await expect(page.getByTestId("mobile-home").locator(".m-upto")).toBeVisible({ timeout: 60000 });
  expect(askedEarly).toBe(true);
});

test("while the deals load a phone sees their outline, not a blank page", async ({ page }) => {
  await page.setViewportSize(PHONE);
  let release;
  const held = new Promise((resolve) => { release = resolve; });
  await page.route("**/api/mobile-home", async (route) => { await held; await route.continue(); });
  await page.goto("/");
  await expect(page.getByTestId("mobile-home-loading").locator(".m-skel").first()).toBeVisible({ timeout: 60000 });
  release();
  await expect(page.getByTestId("mobile-home").locator(".m-upto")).toBeVisible({ timeout: 60000 });
  await expect(page.getByTestId("mobile-home-loading")).toHaveCount(0);
});

// 2026-11-29, the owner's iPhone recording: a Hot prices photo several
// screens wide. Safari sizes a plain 1fr grid column to its photo's natural
// width; Chrome doesn't, so this one runs in WebKit, Safari's engine.
test("in Safari's engine every section fits the phone and Hot prices photos are squares", async ({}, info) => {
  const browser = await webkit.launch({ channel: undefined });
  try {
    const context = await browser.newContext({ ...devices["iPhone 15 Pro"], baseURL: info.project.use.baseURL, serviceWorkers: "block" });
    await blockAnalytics(context);
    const page = await context.newPage();
    await page.goto("/");
    await page.locator(".m-hot").scrollIntoViewIfNeeded({ timeout: 60000 });
    await page.locator(".m-trending").scrollIntoViewIfNeeded();
    await page.waitForTimeout(1500);
    const m = await page.evaluate(() => ({
      width: innerWidth, page: document.documentElement.scrollWidth,
      hot: [...document.querySelectorAll(".m-hot-photo")].map((e) => e.getBoundingClientRect()).map((r) => [r.width, r.height]),
    }));
    expect(m.page).toBeLessThanOrEqual(m.width);
    expect(m.hot.length).toBeGreaterThan(0);
    for (const [w, h] of m.hot) {
      expect(w).toBeLessThanOrEqual(m.width / 2);
      expect(Math.abs(w - h)).toBeLessThanOrEqual(1);
    }
  } finally {
    await browser.close();
  }
});

// 2026-11-29 ("Move cart to the right of the page"): logo on the left,
// Account and the cart on the right, the cart last, at the edge.
test("on a phone the cart sits at the right edge of the header, Account beside it", async ({ page }) => {
  await page.setViewportSize(PHONE);
  await page.goto("/");
  const cart = page.locator(".header-cart");
  await expect(cart).toBeVisible({ timeout: 60000 });
  const box = await cart.boundingBox();
  const account = await page.locator(".header-main > button.header-action").boundingBox();
  const logo = await page.locator(".header-main .logo").boundingBox();
  expect(PHONE.width - (box.x + box.width)).toBeLessThanOrEqual(24);
  expect(account.x).toBeGreaterThan(logo.x + logo.width + 40);
  expect(account.x + account.width).toBeLessThanOrEqual(box.x);
});

test("a desktop window keeps the usual homepage", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 900 });
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /Your next favorite/ })).toBeVisible({ timeout: 60000 });
  await expect(page.getByTestId("mobile-home")).toHaveCount(0);
});
