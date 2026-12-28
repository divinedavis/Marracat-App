// This browser's end-to-end encryption key, one per signed-in account.
//
// The private key is generated non-extractable and kept in IndexedDB as a
// CryptoKey object, so page scripts can use it to open shares but never read
// its bytes. Only the public half is sent to the server (POST /devices).
// Signing out forgets it here and unregisters it there, which means shares sent
// to this browser can't be opened again afterwards; that is the price of the
// server never holding a key.
//
// Since 2026-12-28 the device also has an ML-KEM-768 key, the quantum-safe
// half of a version 2 share (see e2ee.js). WebCrypto has no ML-KEM yet, so its
// 64-byte seed cannot be a non-extractable CryptoKey; it is kept encrypted
// under an AES key that is one, and decrypted only while a share is opened. A
// share's key needs both halves, so the P-256 key that cannot be read out
// still guards every share. A browser that registered before then adds the
// ML-KEM key the next time it loads.

import { generateDeviceKey, exportPublic, generateKemKey } from "./e2ee.js";

const DB = "marracat-keys";
const STORE = "devices";

function idb() {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open(DB, 1);
    request.onupgradeneeded = () => request.result.createObjectStore(STORE);
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
}
async function run(mode, action) {
  const db = await idb();
  return new Promise((resolve, reject) => {
    const request = action(db.transaction(STORE, mode).objectStore(STORE));
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
}
const read = (userID) => run("readonly", (s) => s.get(userID));
const write = (userID, record) => run("readwrite", (s) => s.put(record, userID));
const remove = (userID) => run("readwrite", (s) => s.delete(userID));

/** A new ML-KEM key, its seed sealed under a fresh AES key that can be used
 * but not exported. */
async function newKem() {
  const { seed, publicKey } = generateKemKey();
  const wrapKey = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv }, wrapKey, seed));
  seed.fill(0);
  return { publicKey, wrapKey, iv, sealed, published: false };
}

/** The ML-KEM seed of a device record, to open a version 2 share; undefined
 * when the record has none or it cannot be unsealed. */
export async function kemSeedOf(record) {
  const kem = record?.kem;
  if (!kem?.wrapKey) return undefined;
  try {
    return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: kem.iv }, kem.wrapKey, kem.sealed));
  } catch {
    return undefined;
  }
}

/** This browser's device for `userID`, registering one if there isn't one yet,
 * and giving an older registration its ML-KEM key. */
export async function ensureDevice(userID, api) {
  const existing = await read(userID).catch(() => null);
  if (existing?.deviceId && existing.privateKey) {
    if (existing.kem?.published) return existing;
    // Registered before ML-KEM, or the upload did not get through last time.
    // If it fails again the device still works for version 1 shares.
    try {
      const kem = existing.kem ?? (await newKem());
      const record = { ...existing, kem };
      if (!existing.kem) await write(userID, record);
      await api(`devices/${encodeURIComponent(existing.deviceId)}/kem`, { method: "PUT", body: { kem_key: kem.publicKey } });
      record.kem = { ...kem, published: true };
      await write(userID, record);
      return record;
    } catch {
      return existing;
    }
  }
  const pair = await generateDeviceKey();
  const publicKey = await exportPublic(pair.publicKey);
  const kem = await newKem();
  const { device_id } = await api("devices", { method: "POST", body: { public_key: publicKey, kem_key: kem.publicKey } });
  const record = { deviceId: device_id, privateKey: pair.privateKey, publicKey, kem: { ...kem, published: true } };
  await write(userID, record);
  return record;
}

/** A fresh key for this browser, when the old one is gone from the server. */
export async function replaceDevice(userID, api) {
  await remove(userID).catch(() => {});
  return ensureDevice(userID, api);
}

/** Unregister and forget this browser's key; used when signing out. */
export async function forgetDevice(userID, api) {
  const existing = await read(userID).catch(() => null);
  if (!existing) return;
  try {
    await api(`devices/${encodeURIComponent(existing.deviceId)}`, { method: "DELETE" });
  } catch {}
  await remove(userID).catch(() => {});
}
