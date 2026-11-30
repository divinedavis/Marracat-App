// marracat.com's homepage on a phone (owner, 2026-11-29: "Can we have our
// mobile site match this", a big retailer's Black Friday site; preview
// approved the same day). The layout only, in Marracat's words and the
// running event's own colours from the app's calendar. Every product comes
// in one small payload (/api/mobile-home, server/mobile-home.js), so the page
// draws before the full catalog arrives. A product the Mac cut out cleanly
// (scripts/web_cutouts.sh) stands on the event's colour; any other shows its
// photo whole on white, as in the app.
import React, { useEffect, useState } from "react";
import { imageURL } from "./catalog.js";
import { Price, Money } from "./fx.jsx";
import { toPath as hrefFor } from "./router";
import { inkOn, timeLeft } from "./mobile-home-format.js";

// Without an event: Marracat's own black and white.
const PLAIN = ["#E9E9E9", "#0A0A0A"];

const shopHref = (params) => hrefFor("/shop?" + new URLSearchParams(params).toString());
const productHref = (p) => "/p/" + encodeURIComponent(p.id);

// `first`: in view as the page opens, so it loads now rather than lazily.
function Photo({ p, size = 400, className = "", first = false }) {
  const load = first ? { loading: "eager", fetchPriority: "high" } : { loading: "lazy" };
  if (p.cut) return <img className={`m-cut ${className}`} src={p.cut} alt={p.title} decoding="async" {...load} />;
  return (
    <span className={`m-whole ${className}`}>
      <img src={imageURL(p.images?.[0], size)} alt={p.title} decoding="async" {...load} />
    </span>
  );
}

// The page's data. public/early-home.js asks for it in the page's first
// moments, while the page script is still downloading (owner, 2026-11-29:
// "Site takes a while to load"); this takes that answer, once, or asks
// itself when there is none or it failed. Later visits to Home ask afresh.
function loadPage() {
  const early = window.__mobileHome;
  window.__mobileHome = undefined;
  window.__mobileHomeStarted = true;
  const own = () => fetch("/api/mobile-home").then((r) => (r.ok ? r.json() : null)).catch(() => null);
  return (early || Promise.resolve(null)).then((d) => d || own());
}

function Card({ p, brand, canAdd, onAdd }) {
  return (
    <article className="m-card">
      <a href={productHref(p)} className="m-card-photo">
        <img src={imageURL(p.images?.[0], 300)} alt={p.title} loading="lazy" decoding="async" />
      </a>
      <a href={productHref(p)} className="m-card-text">
        <b className="m-price"><Price value={p.price} currency={p.currency} /></b>
        {p.compare_at > p.price && (
          <span className="m-reg">reg <s><Money value={p.compare_at} currency={p.currency} /></s> <em>Sale</em></span>
        )}
        <span className="m-title">{p.title}</span>
        <span className="m-by">{brand?.name}</span>
      </a>
      <button type="button" className="m-add" disabled={!p.available} onClick={() => onAdd(p, brand)}>
        {canAdd ? "Add to cart" : "Choose options"}
      </button>
    </article>
  );
}

export default function MobileHome({ brandMap, canAdd, onAdd }) {
  const [page, setPage] = useState(null);
  const [tab, setTab] = useState(0);
  useEffect(() => {
    let live = true;
    loadPage().then((d) => live && d && setPage(d));
    return () => { live = false; };
  }, []);
  // The page's outline in grey while its data is on the way, never a blank.
  if (!page) {
    return (
      <div className="m-home m-loading" aria-busy="true" aria-label="Loading deals" data-testid="mobile-home-loading">
        <div className="m-skel m-skel-banner" />
        <div className="m-skel m-skel-upto" />
        <div className="m-skel-pair"><div className="m-skel" /><div className="m-skel" /></div>
      </div>
    );
  }

  const products = new Map(page.products.map((p) => [p.id, p]));
  // The brands come with the page, so cards draw before the catalog lands.
  const pageBrands = new Map((page.brands || []).map((b) => [b.id, b]));
  const brandOf = (p) => brandMap.get(p.brand) || pageBrands.get(p.brand);
  const event = page.event;
  const [accent, ground] = event?.colors?.length >= 2 ? event.colors : PLAIN;
  const style = { "--m-accent": accent, "--m-ground": ground, "--m-on-accent": inkOn(accent), "--m-on-ground": inkOn(ground) };
  const sale = shopHref({ sale: "1" });
  const card = (id) => {
    const p = products.get(id);
    return p && <Card key={id} p={p} brand={brandOf(p)} canAdd={canAdd(p, brandOf(p))} onAdd={onAdd} />;
  };
  const upTo = page.upTo.ids.map((id) => products.get(id)).filter(Boolean);
  const departments = page.upTo.departments.map((d) => d.toLowerCase());
  const trending = page.trending[Math.min(tab, page.trending.length - 1)];

  return (
    <div className="m-home" style={style} data-testid="mobile-home">
      {event && (
        <section className="m-banner">
          <a href={sale} className="m-banner-frame">
            <span className="m-eyebrow">{event.name}</span>
            <strong className="m-countdown">{timeLeft(event)}</strong>
            <span className="m-banner-link">Shop {event.title}</span>
          </a>
        </section>
      )}

      {page.upTo.percent > 0 && (
        <a href={sale} className="m-upto">
          <span className="m-upto-lead">Up to</span>
          <span className="m-big">{page.upTo.percent}<sup>%</sup><small>off</small></span>
          {departments.length > 0 && (
            <span className="m-upto-sub">
              {departments.length > 1 ? `${departments.slice(0, -1).join(", ")} & ${departments.at(-1)}` : departments[0]} and more from independent brands
            </span>
          )}
          <span className="m-upto-photos">
            {upTo.map((p) => <Photo key={p.id} p={p} first />)}
          </span>
        </a>
      )}

      <nav className="m-aisles" aria-label="Departments on sale">
        {page.aisles.map((a) => (
          <a key={a.category} href={shopHref({ category: a.category, sale: "1" })}>{a.name}</a>
        ))}
      </nav>

      {page.tiles.length > 0 && (
        <div className="m-tiles">
          {page.tiles.map((t) => {
            const p = products.get(t.id);
            return p && (
              <a key={t.id} href={productHref(p)} className="m-tile">
                <span className="m-big m-big-small">{t.percent}<sup>%</sup><small>off</small></span>
                <span className="m-tile-line">{t.line}</span>
                <span className="m-tile-when">Today’s pick</span>
                <Photo p={p} className="m-tile-photo" />
              </a>
            );
          })}
        </div>
      )}

      <section className="m-strip">
        <a href={sale} className="m-strip-head">
          <h2>Can’t-miss {event ? event.name + " " : ""}savings</h2>
          <span>Shop all</span>
        </a>
        <div className="m-row">{page.strip.map(card)}</div>
      </section>

      {page.circles.length > 0 && (
        <nav className="m-circles" aria-label="Deals by department">
          {page.circles.map((c) => {
            const p = products.get(c.id);
            return p && (
              <a key={c.category} href={shopHref({ category: c.category, sale: "1" })}>
                <span className="m-disc"><Photo p={p} size={200} /></span>
                <span>{c.name} deals</span>
              </a>
            );
          })}
        </nav>
      )}

      {page.hot.length > 0 && (
        <section className="m-hot">
          <h2>Hot prices on top picks</h2>
          <div className="m-hot-grid">
            {page.hot.map((h) => {
              const p = products.get(h.id);
              return p && (
                <a key={h.id} href={productHref(p)}>
                  <span className="m-hot-photo"><Photo p={p} /></span>
                  <b>Sale <Price value={p.price} currency={p.currency} /></b>
                  <span>{h.line}</span>
                </a>
              );
            })}
          </div>
        </section>
      )}

      {trending && (
        <section className="m-trending">
          <h2>Trending deals</h2>
          <div className="m-tabs" role="tablist">
            {page.trending.map((t, i) => (
              <button key={t.key} type="button" role="tab" aria-selected={t === trending} onClick={() => setTab(i)}>{t.name}</button>
            ))}
          </div>
          <div className="m-row" role="tabpanel">{trending.ids.map(card)}</div>
        </section>
      )}
    </div>
  );
}
