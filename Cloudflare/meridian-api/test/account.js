// Launched by isolated.py against a disposable Rust instance on loopback.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { request } from "node:http";
import { Response } from "miniflare";
import { api, fixture, runtime } from "./runtime.js";

const port = Number(process.argv[2]);
assert.ok(Number.isInteger(port) && port > 1024 && port <= 65535);
const contract = new URL("../../../Tests/AtlasTests/Fixtures/browser_sync_contract.json", import.meta.url);
const { request: mutation } = JSON.parse(readFileSync(contract, "utf8"));

// Stand in for the Funnel. Never resolve the public or mock host in this test.
const worker = runtime(fixture, async req => {
  const url = new URL(req.url);
  assert.equal(url.origin, fixture);
  const body = Buffer.from(await req.arrayBuffer());
  const headers = { host: url.host };
  for (const key of ["authorization", "content-type", "accept"]) {
    if (req.headers.has(key)) headers[key] = req.headers.get(key);
  }
  return new Promise((resolve, reject) => {
    const upstream = request({
      hostname: "127.0.0.1", port, path: url.pathname, method: req.method,
      headers, signal: AbortSignal.timeout(15000),
    }, res => {
      const chunks = [];
      res.on("error", reject);
      res.on("data", part => chunks.push(part));
      res.on("end", () => resolve(new Response(res.statusCode === 204 ? null : Buffer.concat(chunks), {
        status: res.statusCode, headers: { "content-type": res.headers["content-type"] || "application/json" },
      })));
    });
    upstream.on("error", reject);
    upstream.end(body);
  });
});

async function send(path, payload, token, expected = 200) {
  const headers = { Accept: "application/json" };
  if (token) headers.Authorization = "Bearer " + token;
  if (payload) headers["Content-Type"] = "application/json";
  const reply = await worker.dispatchFetch(api + "/v1/browser/" + path, {
    method: payload ? "POST" : "GET", headers, redirect: "manual",
    body: payload ? JSON.stringify(payload) : undefined,
  });
  assert.equal(reply.status, expected, path + " returned " + reply.status);
  if (reply.status === 200) return reply.json();
  await reply.arrayBuffer();
}

try {
  const identity = { username: "meridian_fixture", password: randomBytes(23).toString("hex") };
  const { session } = await send("auth/register", identity);
  assert.equal((await send("auth/me", null, session.accessToken)).user.username, identity.username);
  const written = await send("sync", mutation, session.accessToken);
  assert.equal(written.changes[0].payload.title, mutation.mutations[0].payload.title);
  const read = await send("sync", { ...mutation, mutations: [] }, session.accessToken);
  assert.equal(read.changes[0].id.toLowerCase(), mutation.mutations[0].id.toLowerCase());
  const renewed = await send("auth/refresh", { refreshToken: session.refreshToken });
  await send("auth/me", null, session.accessToken, 401);
  await send("auth/me", null, renewed.session.accessToken);
  await send("auth/logout", { refreshToken: renewed.session.refreshToken }, null, 204);
  await send("auth/me", null, renewed.session.accessToken, 401);
  const next = await send("auth/login", identity);
  await send("auth/me", null, next.session.accessToken);
  console.log("Worker → Rust registration, sync, rotation, revocation and login passed.");
} finally {
  await worker.dispose();
}
