// Anonymous checks only. No saved browser sessions or personal API tokens.
import assert from "node:assert/strict";
import { createPublicKey, randomBytes, verify } from "node:crypto";
import { readFileSync } from "node:fs";
import { request } from "node:https";
import { api as host, runtime } from "./runtime.js";

const origin = process.env.MERIDIAN_ORIGIN;
const local = process.argv.includes("--local");
if (local && !origin) throw Error("Set MERIDIAN_ORIGIN to test with a local Worker.");
const mf = local && runtime(origin);

const send = local ? mf.dispatchFetch.bind(mf) : fetch;

function verifyFeed(bytes) {
  // Use the release trust key shipped by the project. No signing key or Keychain access.
  const raw = readFileSync(new URL("../../../Resources/Updates/mac-ed25519.pub", import.meta.url), "utf8");
  const key = createPublicKey({
    key: { kty: "OKP", crv: "Ed25519", x: Buffer.from(raw.trim(), "base64").toString("base64url") },
    format: "jwk",
  });
  const trailer = bytes.toString("latin1").match(/<!-- sparkle-signatures:\s+edSignature: ([A-Za-z0-9+/=]+)\s+length: (\d+)\s+-->\s*$/);
  assert.ok(trailer && trailer.index === Number(trailer[2]), "Unexpected Sparkle signature trailer");
  const xml = bytes.subarray(0, trailer.index);
  assert.ok(verify(null, xml, key, Buffer.from(trailer[1], "base64")), "Invalid Sparkle feed signature");
  console.log("Verified signed Mac feed with the release public key");
  return xml.toString("utf8");
}

async function checkSocket(path) {
  // Use an actual Upgrade request, with no Meridian credentials. It must not open.
  const status = await new Promise((resolve, reject) => {
    const req = request(host+path, {
      headers: {
        Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Version": "13",
        "Sec-WebSocket-Key": randomBytes(16).toString("base64"),
      },
      signal: AbortSignal.timeout(15000),
    });
    req.on("upgrade", (_, socket) => {
      socket.destroy();
      reject(Error("Unexpected anonymous WebSocket"));
    });
    req.on("response", res => { res.resume(); resolve(res.statusCode); });
    req.on("error", reject);
    req.end();
  });
  console.log("WebSocket", path, status);
  assert.equal(status, 401);
}

async function check(path, status, options = {}) {
  const method = options.method ?? "GET";
  const r = await send(host+path, { ...options, redirect: "manual", signal: AbortSignal.timeout(15000) });
  console.log(method, path, r.status);
  assert.equal(r.status, status);
  assert.match(r.headers.get("cache-control") ?? "", /no-store/);
  assert.ok(!r.headers.has("set-cookie"));
  return r;
}

try {
  const api = "/v1/browser/";
  assert.equal((await (await check("/health", 200)).json()).status, "ok");
  assert.equal((await (await check(api+"dot/health", 200)).json()).status, "ok");
  for (const p of ["auth/me", "profile-media/avatar", "passkeys/credentials", "dot/state"]) {
    await (await check(api+p, 401)).arrayBuffer();
  }
  for (const p of ["sync", "dot/browser"]) {
    await (await check(api+p, 401, { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" })).arrayBuffer();
  }
  await check(api+"dot/events", 426);
  if (!local) {
    await checkSocket(api+"dot/events");
    await checkSocket(api+"dot/browser/stream");
  }
  await check(api+"auth/me", 403, { headers: { Origin: "https://example.invalid" } });
  await check("/api/v1", 404);
  const passkeys = await (await check(api+"passkeys/status", 200)).json();
  if (passkeys.available) {
    const page = api+"passkeys/verify";
    const location = new URL((await check(page, 302)).headers.get("location"));
    assert.equal(location.pathname, page);
    assert.equal(location.protocol, "https:");
    assert.ok(!location.search && !location.hash && !location.username && !location.password);
    if (origin) assert.ok(location.origin === origin, "Unexpected WebAuthn origin");
  }
  const path = api+"updates/macos/appcast.xml";
  const bytes = Buffer.from(await (await check(path, 200)).arrayBuffer());
  const feed = verifyFeed(bytes);
  if (origin) {
    const original = await fetch(origin+path, { redirect: "error", signal: AbortSignal.timeout(15000) });
    assert.ok(original.ok && bytes.equals(Buffer.from(await original.arrayBuffer())), "Signed feed changed in transit");
    console.log("Identical signed feed");
  }
  const archive = feed.match(/<enclosure[^>]+url="([^"]+)"/)?.[1];
  if (archive) {
    const file = new URL(archive);
    if (origin) assert.ok(file.origin === origin, "Unexpected release host");
    assert.match(file.pathname, /^\/v1\/browser\/updates\/macos\/Atlas-[\w.-]+\.zip$/);
    const r = await check(file.pathname, 206, { headers: { Range: "bytes=0-3" } });
    assert.match(r.headers.get("content-range"), /^bytes 0-3\/\d+$/);
    assert.deepEqual(new Uint8Array(await r.arrayBuffer()), new Uint8Array([80, 75, 3, 4]));
  }
  console.log(local ? "Local Worker + live services passed" : "Live HTTPS checks passed");
} finally {
  if (local) await mf.dispose();
}
