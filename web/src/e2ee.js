// End-to-end encryption for products shared between friends.
//
// Every device holds its own P-256 key pair; the private half never leaves it.
// To send, the sender makes a fresh ephemeral key pair per recipient device,
// agrees a secret with that device's public key (ECDH), stretches it with
// HKDF-SHA256 into an AES-256-GCM key, and seals the message. The server only
// ever sees public keys and ciphertext.
//
//   salt = ephemeral public key (65 bytes) || recipient public key (65 bytes)
//   info = "marracat-share-v1"
//   plaintext = JSON with sorted keys: {"note":"…","product_id":"…"}
//   ciphertext = AES-GCM output with its 16-byte tag appended
//
// The iPhone app's ShareCrypto.swift implements the same thing with CryptoKit,
// and tests/e2ee.test.js plus the app's ShareCryptoTests pin both to one test
// vector, so a share sealed on either opens on the other.
//
// Version 2 (2026-12-28) adds a second, quantum-safe key agreement on top of
// the first, so a share recorded today cannot be opened later by a quantum
// computer that breaks P-256. A device that has one also publishes an
// ML-KEM-768 key (FIPS 203). The sender encapsulates to it and both secrets go
// into the key:
//
//   ikm  = ECDH secret (32 bytes) || ML-KEM shared secret (32 bytes)
//   salt = ephemeral public key || recipient public key || ML-KEM ciphertext (1088 bytes)
//   info = "marracat-share-v2"
//   envelope gains kem_ct, the ML-KEM ciphertext
//
// The key is as strong as the stronger of the two: breaking it needs both the
// P-256 secret and the ML-KEM secret. A device with no ML-KEM key (an older
// app, an iPhone below iOS 26) is still sent version 1, and a version 1
// envelope still opens. An envelope is version 2 exactly when it has kem_ct.
//
// ECDH and AES stay in WebCrypto. ML-KEM is @noble/post-quantum, because no
// browser ships it in WebCrypto yet; when they do, only kemEncapsulate and
// kemDecapsulate below change.

import { ml_kem768 } from "@noble/post-quantum/ml-kem.js";

const enc = new TextEncoder();
const dec = new TextDecoder();
const INFO = enc.encode("marracat-share-v1");
const INFO_V2 = enc.encode("marracat-share-v2");
/** Byte lengths of the ML-KEM-768 values that travel or are stored. */
export const KEM = { publicKey: 1184, ciphertext: 1088, seed: 64 };
const CURVE = { name: "ECDH", namedCurve: "P-256" };

export function toB64(bytes) {
  let s = "";
  for (const b of new Uint8Array(bytes)) s += String.fromCharCode(b);
  return btoa(s);
}
export function fromB64(text) {
  const s = atob(text);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}
const concat = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
};

/** A new ML-KEM-768 key for this device. Only the 64-byte seed is kept; the
 * key pair is rebuilt from it when a share is opened. `seed` is only passed by
 * tests. */
export function generateKemKey(seed = crypto.getRandomValues(new Uint8Array(KEM.seed))) {
  return { seed, publicKey: toB64(ml_kem768.keygen(seed).publicKey) };
}
/** True for a well-formed ML-KEM-768 public key in base64. */
export function isKemKey(b64) {
  try {
    return typeof b64 === "string" && fromB64(b64).length === KEM.publicKey;
  } catch {
    return false;
  }
}
function kemEncapsulate(publicB64, random) {
  const { cipherText, sharedSecret } = ml_kem768.encapsulate(fromB64(publicB64), random);
  return { ciphertext: cipherText, secret: sharedSecret };
}
function kemDecapsulate(ciphertext, seed) {
  if (ciphertext.length !== KEM.ciphertext) throw new Error("Invalid envelope");
  return ml_kem768.decapsulate(ciphertext, ml_kem768.keygen(seed).secretKey);
}

/** A new device key pair. The private key can be used but never exported, so
 * a script injected into the page later can't carry it away. */
export function generateDeviceKey() {
  return crypto.subtle.generateKey(CURVE, false, ["deriveBits"]);
}
export async function exportPublic(publicKey) {
  return toB64(await crypto.subtle.exportKey("raw", publicKey));
}
function importPublic(b64) {
  return crypto.subtle.importKey("raw", fromB64(b64), CURVE, true, []);
}

/** The AES key for one envelope. `kem` is { secret, ciphertext } for a version
 * 2 envelope and absent for version 1. */
async function messageKey(privateKey, peerPublic, ephemeralRaw, recipientRaw, kem) {
  const ecdh = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: peerPublic }, privateKey, 256));
  const shared = kem ? concat(ecdh, kem.secret) : ecdh;
  const salt = kem ? concat(ephemeralRaw, recipientRaw, kem.ciphertext) : concat(ephemeralRaw, recipientRaw);
  const hkdf = await crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt, info: kem ? INFO_V2 : INFO },
    hkdf,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}

/** The exact bytes sealed: sorted keys, so every platform produces the same
 * plaintext for the same message. */
export function plaintext({ product_id, note = "" }) {
  return enc.encode(JSON.stringify({ note: String(note), product_id: String(product_id) }));
}

/** Seal `message` for one device. With `kemKey`, the device's ML-KEM public
 * key, the envelope is version 2. `ephemeral`, `nonce` and `kemRandom` are
 * only passed by tests, to reproduce the shared test vectors. */
export async function seal(recipientPublicB64, message, { ephemeral, nonce, kemKey, kemRandom } = {}) {
  const recipientRaw = fromB64(recipientPublicB64);
  if (recipientRaw.length !== 65 || recipientRaw[0] !== 4) throw new Error("Invalid device key");
  const recipient = await importPublic(recipientPublicB64);
  const eph = ephemeral ?? (await crypto.subtle.generateKey(CURVE, true, ["deriveBits"]));
  const ephemeralRaw = new Uint8Array(await crypto.subtle.exportKey("raw", eph.publicKey));
  if (kemKey != null && !isKemKey(kemKey)) throw new Error("Invalid device key");
  const kem = kemKey ? kemEncapsulate(kemKey, kemRandom) : undefined;
  const key = await messageKey(eph.privateKey, recipient, ephemeralRaw, recipientRaw, kem);
  const iv = nonce ?? crypto.getRandomValues(new Uint8Array(12));
  const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, plaintext(message));
  const envelope = { ephemeral_key: toB64(ephemeralRaw), nonce: toB64(iv), ciphertext: toB64(sealed) };
  return kem ? { ...envelope, kem_ct: toB64(kem.ciphertext) } : envelope;
}

/** Open an envelope sealed for this device. A version 2 envelope (it has
 * kem_ct) needs `kemSeed`, this device's ML-KEM seed. Throws if it was
 * tampered with, or if a version 2 envelope arrives with no seed to open it. */
export async function open(devicePrivate, devicePublicB64, envelope, kemSeed) {
  const ephemeralRaw = fromB64(envelope.ephemeral_key);
  let kem;
  if (envelope.kem_ct) {
    if (!kemSeed) throw new Error("This share needs a key this device does not have");
    const ciphertext = fromB64(envelope.kem_ct);
    kem = { ciphertext, secret: kemDecapsulate(ciphertext, kemSeed) };
  }
  const key = await messageKey(devicePrivate, await importPublic(envelope.ephemeral_key), ephemeralRaw, fromB64(devicePublicB64), kem);
  const bytes = await crypto.subtle.decrypt({ name: "AES-GCM", iv: fromB64(envelope.nonce) }, key, fromB64(envelope.ciphertext));
  const m = JSON.parse(dec.decode(bytes));
  return { product_id: String(m.product_id ?? ""), note: typeof m.note === "string" ? m.note : "" };
}

/** Seal one message for every device of every recipient, in the shape
 * POST /api/social/shares takes. `keys` is GET /api/social/keys's answer. */
export async function sealForFriends(keys, handles, message) {
  const messages = [];
  const unreachable = [];
  for (const handle of handles) {
    const devices = keys[handle] || [];
    if (!devices.length) {
      unreachable.push(handle);
      continue;
    }
    messages.push({
      to: handle,
      // A device that published an ML-KEM key gets a version 2 envelope.
      envelopes: await Promise.all(devices.map(async (d) => ({
        device_id: d.device_id,
        ...(await seal(d.public_key, message, isKemKey(d.kem_key) ? { kemKey: d.kem_key } : {})),
      }))),
    });
  }
  return { messages, unreachable };
}
