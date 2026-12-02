import { test } from "node:test";
import assert from "node:assert/strict";
import { filterProducts, relaxedSearch, setSearchCategories, interleaveBrands, daySeed, brandHash } from "../src/catalog.js";
import { fold, matchesTerm, matchesWord, phraseMatcher, respellWords, spellings, squash, tokens } from "../src/search-words.js";
import { createSearchIndex, suggest } from "../src/search-suggestions.js";

// The website searches as the app does (owner, 2026-10-31: "make sure both
// search works the same"). Checked against the app's own Swift search code on
// the whole catalog: 300 queries and 45 no-match searches came back identical,
// in identical order. These pin the rules that made the difference.

const p = (id, title, extra = {}) => ({ id, brand: "a", title, category: "health", price: 10, available: true, tags: [], ...extra });
const brands = [{ id: "a", name: "Glow Labs" }, { id: "b", name: "Fear of God" }, { id: "c", name: "Aqua Equity Water" }];
const titles = (products, q) => filterProducts(products, brands, { q, synonyms: {} }).map((x) => x.title);

test("words split and fold as the app's do", () => {
  assert.deepEqual(tokens("T-Shirt, Women’s"), ["t", "shirt", "womens"]);
  assert.equal(squash("Fear of God"), "fearofgod");
  // Only accented letters lose their marks; "™" stays, so "Oil™" is still "oil".
  assert.equal(fold("“Muse™” Beard Oil"), "“muse™” beard oil");
  assert.equal(fold("Crème Brûlée"), "creme brulee");
  assert.ok(matchesTerm(fold("Beard Oil™"), "oil"));
});

test("'vitamin d' finds Vitamin D3, never a Vitamin C or a word that starts with d", () => {
  const products = [p("1", "Vitamin D3 Drops"), p("2", "Vitamin C Serum"), p("3", "Dark Chocolate Vitamin Bar")];
  assert.deepEqual(titles(products, "vitamin d"), ["Vitamin D3 Drops"]);
});

// Owner, 2026-12-01, after a month of real searches: "men hats" led with a
// "Ban Hate" tee, "make up" found 138 products where "makeup" found 7,547,
// and "tetera" was shown as a search for "era" (New Era caps).
test("a plural is 's', or 'es' after s, x, ch and sh: 'hat' is not 'hate'", () => {
  for (const [text, word] of [["two hats", "hat"], ["gift boxes", "box"], ["maxi dresses", "dress"], ["watches", "watch"], ["hair brushes", "brush"], ["tote", "tote"]])
    assert.ok(matchesWord(text, word), `${word} in ${text}`);
  for (const [text, word] of [["ban hate tee", "hat"], ["he hates it", "hat"], ["skin care", "car"], ["cute top", "cut"], ["pine candle", "pin"], ["red wine", "win"], ["toe ring", "to"]])
    assert.ok(!matchesWord(text, word), `${word} is not in ${text}`);
  const products = [p("1", "Ban Hate Unisex Tee"), p("2", "Unisex Trucker Hat"), p("3", "Sun Hats for Men")];
  assert.deepEqual(titles(products, "men hats").slice(0, 2).sort(), ["Sun Hats for Men", "Unisex Trucker Hat"]);
  // Still found, as a word the search starts, below the hats.
  assert.equal(titles(products, "men hats").at(-1), "Ban Hate Unisex Tee");
});

test("one thing typed as two words or as one finds both spellings, ranked alike", () => {
  assert.deepEqual(spellings(["key", "chain"]), [[{ joined: "keychain" }]]);
  assert.deepEqual(spellings(["pink", "tshirts"]), [[{ joined: "pinktshirts" }], ["pink", { phrase: "t shirt" }]]);
  assert.deepEqual(spellings(["a", "b"]), [], "too short to be a word");
  assert.equal(spellings("a b c d e f g h i".split(" ").map((w) => w + w)).length, 6, "bounded");
  const products = [
    p("1", "Daisy Keychain"), p("2", "Knurly Key Chain"), p("3", "Key Lime Chain Necklace"), p("4", "Leather Key-Chain"),
    p("5", "Classic T-Shirt", { brand: "b" }), p("6", "Logo Tshirt", { brand: "b" }), p("7", "Plain T Shirt", { brand: "b" }), p("8", "Art Shirt", { brand: "b" }),
    p("9", "Makeup Bag", { brand: "c" }), p("10", "Make Up Sponge", { brand: "c" }), p("11", "Make It Up Journal", { brand: "c" }),
    p("12", "Lace V-Neck Top", { brand: "c" }), p("13", "Gold Necklace", { brand: "c" }),
  ];
  // The three spellings of the thing first, in any order; the words apart after them.
  assert.deepEqual(titles(products, "key chain").slice(0, 3).sort(), ["Daisy Keychain", "Knurly Key Chain", "Leather Key-Chain"]);
  assert.deepEqual(titles(products, "key chain").slice(3), ["Key Lime Chain Necklace"]);
  assert.deepEqual(titles(products, "tshirt").sort(), ["Classic T-Shirt", "Logo Tshirt", "Plain T Shirt"]);
  assert.deepEqual(titles(products, "t shirts").sort(), ["Classic T-Shirt", "Logo Tshirt", "Plain T Shirt"]);
  assert.deepEqual(titles(products, "make up").slice(0, 2).sort(), ["Make Up Sponge", "Makeup Bag"]);
  // Typed as one word, only the phrase is that thing: never the words apart.
  assert.deepEqual(titles(products, "makeup").sort(), ["Make Up Sponge", "Makeup Bag"]);
  assert.deepEqual(titles(products, "necklace").sort(), ["Gold Necklace", "Key Lime Chain Necklace"]);
  assert.deepEqual(titles(products, "vneck"), ["Lace V-Neck Top"]);
});

test("a phrase is said with a space, a hyphen or any one mark between its words", () => {
  const said = (phrase, text) => phraseMatcher(phrase)(fold(text));
  assert.ok(said("t shirt", "Blue T-Shirt Dress") && said("t shirt", "Blue T Shirts") && said("leave in", "Leave-In Conditioner"));
  assert.ok(said("vitamin d", "Vitamin D3 Drops") && said("dress", "Dresses"));
  assert.ok(!said("t shirt", "Blue Tshirt") && !said("t shirt", "Art Shirt") && !said("bag charm", "Bag - Charm") && !said("vitamin d", "Vitamin Dark"));
});

test("a purse is a handbag, the word typed first", () => {
  const products = [p("1", "Evening Clutch Purse"), p("2", "Studded Handbag", { brand: "b" }), p("3", "Beaded Hand Bag", { brand: "c" }), p("4", "Tote")];
  assert.equal(titles(products, "purse")[0], "Evening Clutch Purse");
  assert.deepEqual(titles(products, "purses").slice(1).sort(), ["Beaded Hand Bag", "Studded Handbag"]);
  // "Handbag" and "Hand Bag" are the word typed, in either order; the purse follows.
  assert.deepEqual(titles(products, "handbag").slice(0, 2).sort(), ["Beaded Hand Bag", "Studded Handbag"]);
  assert.equal(titles(products, "handbag")[2], "Evening Clutch Purse");
});

test("a word split in two is dropped whole, never down to one of its pieces", () => {
  // "tetera": "tet" and "era" are both words products use, never together.
  const products = [p("1", "New Era Cap"), p("2", "Hot Mom Era Tee"), p("3", "Tet Lantern"), p("4", "Tet Card"), p("5", "Pink Era Mug"), p("6", "Pink Bow")];
  const vocab = new Map([["tet", 2], ["era", 3], ["pink", 2]]);
  assert.deepEqual(respellWords("tetera pink", vocab), ["tet era", "pink"]);
  assert.equal(relaxedSearch(products, brands, { q: "tetera", synonyms: {} }), null);
  // Beside a real word, the whole split word goes and the real word stays.
  assert.equal(relaxedSearch(products, brands, { q: "tetera pink", synonyms: {} })?.q, "pink");
});

test("a department's name finds its products", () => {
  setSearchCategories([{ id: "hair", name: "Hair Care" }, { id: "health", name: "Health" }]);
  const products = [p("1", "Growth Oil", { category: "hair" }), p("2", "Growth Gummies")];
  assert.deepEqual(titles(products, "care oil"), ["Growth Oil"]);
  setSearchCategories([]);
});

test("the best match leads, and brands take turns among equal matches", () => {
  const products = [
    p("1", "Pink Top"), p("2", "Classic Top", { variants: [{ title: "Pink" }] }), p("3", "Womens Pink Top"),
  ];
  // One brand's matches keep their ranking (the app used to return these in catalog order).
  assert.deepEqual(titles(products, "pink top women"), ["Womens Pink Top", "Pink Top", "Classic Top"]);
  // Equal matches from three brands take turns: each pick skips the last two
  // brands shown (with only two brands in play the app lets one repeat).
  const mixed = [1, 2, 3, 4, 5, 6].map((n) => p(`x${n}`, `Shea Butter ${n}`, { brand: "abc"[n % 3] }));
  const order = filterProducts(mixed, brands, { q: "shea butter", synonyms: {} }).map((x) => x.brand);
  for (let i = 1; i < order.length; i++) assert.notEqual(order[i], order[i - 1], `brands should take turns: ${order}`);
});

test("brand mixing uses the app's seed and hash", () => {
  assert.equal(daySeed(new Date("2026-10-31T16:00:00Z")), 739920);
  assert.equal(daySeed(new Date("2026-11-01T03:59:00Z")), 739920, "still Oct 31 in New York");
  assert.equal(typeof brandHash("fear-of-god", 739920), "bigint");
  assert.deepEqual(interleaveBrands([]), []);
});

test("a brand typed without its spaces is that brand, in results and suggestions", () => {
  const products = [p("h", "Essentials Hoodie", { brand: "b" }), p("s", "Shea Butter")];
  const relaxed = relaxedSearch(products, brands, { q: "fearofgod", synonyms: {} });
  assert.equal(relaxed.q, "Fear of God");
  assert.deepEqual(relaxed.result.map((x) => x.id), ["h"]);
  const index = createSearchIndex(products, brands, []);
  assert.ok(suggest(index, "fearofgod").items.some((x) => x.id === "brand:b"), "fearofgod should suggest Fear of God");
  assert.ok(suggest(index, "fearof").items.some((x) => x.id === "brand:b"), "and while it's still being typed");
});

test("a brand's words in any order suggest it; stray letters inside words don't", () => {
  const index = createSearchIndex([p("w", "Spring Water", { brand: "c" })], brands, []);
  assert.ok(suggest(index, "water aqua").items.some((x) => x.id === "brand:c"));
  assert.ok(!suggest(index, "od").items.some((x) => x.kind === "Brand"), "'od' is inside 'God', not the start of a word");
});
