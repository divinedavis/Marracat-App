import { test, expect } from "./fixtures.js";

// Owner, 2026-12-16 (after IKEA's header): on wide screens the top bar (logo,
// search, account, cart) scrolls away, the nav row (Departments, All brands,
// New discoveries…) locks at the top with the logo on its left, and the search
// locks too, smaller, in the empty space on the nav's right. Phones unchanged.
const box = (page, selector) =>
  page.evaluate((s) => {
    const e = document.querySelector(s);
    if (!e) return null;
    const r = e.getBoundingClientRect();
    return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height };
  }, selector);

async function open(page, viewport) {
  await page.setViewportSize(viewport);
  await page.goto("/");
  await expect(page.locator(".nav")).toBeVisible({ timeout: 60000 });
  // Long enough to scroll: wait for the page's products.
  await expect(page.locator(".product-card").first()).toBeVisible({ timeout: 60000 });
}

test("desktop: the top bar scrolls away and the nav locks with the logo and a small search", async ({ page }) => {
  await open(page, { width: 1440, height: 900 });
  await expect(page.locator(".header")).not.toHaveClass(/header-compact/);
  await expect(page.locator(".nav .nav-logo")).toBeHidden();
  const navBefore = await box(page, ".nav");

  await page.mouse.wheel(0, 1200);
  await expect(page.locator(".header")).toHaveClass(/header-compact/);

  const nav = await box(page, ".nav");
  // The banner above the header (get the app) has scrolled away too.
  expect(Math.abs(nav.top)).toBeLessThan(1);
  // Locking doesn't change the row's height, so nothing below it jumps.
  expect(Math.abs(nav.height - navBefore.height)).toBeLessThan(1);
  // The top bar is out of view.
  expect((await box(page, ".header-main")).bottom).toBeLessThanOrEqual(1);

  const logo = await box(page, ".nav .nav-logo");
  await expect(page.locator(".nav .nav-logo")).toBeVisible();
  expect(logo.left).toBeLessThan(60);

  const search = await box(page, ".search-area");
  expect(search.top).toBeGreaterThanOrEqual(nav.top);
  expect(search.bottom).toBeLessThanOrEqual(nav.bottom);
  expect(search.height).toBeLessThan(40);
  expect(search.right).toBeGreaterThan(1440 - 60);
  // The nav's links end before the search starts.
  const links = await box(page, ".nav a[href*='sale']");
  expect(links.right).toBeLessThan(search.left);

  // Scrolling back to the top puts the full header back.
  await page.mouse.wheel(0, -5000);
  await expect(page.locator(".header")).not.toHaveClass(/header-compact/);
  await expect(page.locator(".nav .nav-logo")).toBeHidden();
  expect((await box(page, ".search-area")).height).toBeGreaterThan(40);
});

// Owner, 2026-12-18: "a hiccup as I scroll down and the header transitions".
// The links jumped ~150px right in one frame when the logo appeared, and the
// switch re-rendered the whole app. Now the logo widens from nothing, so at the
// moment the header turns compact the links are still where they were, and
// they arrive beside the logo a moment later.
test("desktop: the nav links glide over for the logo instead of jumping", async ({ page }) => {
  await open(page, { width: 1440, height: 900 });
  const before = (await box(page, ".departments-button")).left;
  await page.evaluate(() => {
    const header = document.querySelector(".header");
    window.__atSwitch = null;
    new MutationObserver(() => {
      if (window.__atSwitch === null && header.classList.contains("header-compact"))
        window.__atSwitch = document.querySelector(".departments-button").getBoundingClientRect().left;
    }).observe(header, { attributes: true, attributeFilter: ["class"] });
  });
  await page.mouse.wheel(0, 1200);
  await expect(page.locator(".header")).toHaveClass(/header-compact/);
  const atSwitch = await page.evaluate(() => window.__atSwitch);
  expect(Math.abs(atSwitch - before)).toBeLessThan(20);
  await expect
    .poll(async () => (await box(page, ".departments-button")).left, { timeout: 2000 })
    .toBeGreaterThan(before + 120);
  // Only the class changes: React never re-renders the header for it.
  expect(await page.locator(".nav .nav-logo").getAttribute("aria-hidden")).toBe("false");
});

test("desktop: the locked search still searches", async ({ page }) => {
  await open(page, { width: 1280, height: 800 });
  await page.mouse.wheel(0, 1200);
  await expect(page.locator(".header")).toHaveClass(/header-compact/);
  await page.locator(".search-form input").fill("shea butter");
  await page.locator(".search-form input").press("Enter");
  await expect(page).toHaveURL(/q=shea/, { timeout: 30000 });
});

test("phone: the header stays as it was", async ({ page }) => {
  await open(page, { width: 390, height: 844 });
  await page.mouse.wheel(0, 1200);
  await page.waitForTimeout(400);
  await expect(page.locator(".header")).not.toHaveClass(/header-compact/);
  await expect(page.locator(".nav .nav-logo")).toBeHidden();
});
