import assert from "node:assert/strict";
import { once } from "node:events";
import test from "node:test";
import { Response, WebSocketPair } from "miniflare";
import { api, fixture as origin, runtime } from "./runtime.js";

const root = "/v1/browser/";
const id = "12964242-8824-4f08-9b4d-552826f5bb21";

function run(t, handler, value = origin) {
  const mf = runtime(value, handler);
  t.after(() => mf.dispose());
  return (path, init) => mf.dispatchFetch(new URL(path, api).href, { redirect: "manual", ...init });
}

test("the underlying Rust APIs receive only their allowed paths and methods", async t => {
  const visited = [];
  const send = run(t, req => {
    visited.push([req.method, req.url]);
    return Response.json({ ok: true });
  });
  const matrix = {
    GET: ["auth/me", "auth/google/status", "passkeys/status", "passkeys/credentials",
      "profile-media/banner", "avatar-decorations/blue_7", "dot/state", "dot/health", "dot/agent/"+id],
    POST: ["auth/login", "auth/logout", "auth/register", "auth/refresh", "sync",
      "passkeys/start", "passkeys/exchange", "passkeys/remove", "dot/jobs", "dot/agent",
      "dot/browser", "dot/jobs/"+id+"/pause", "dot/jobs/"+id+"/run"],
    DELETE: ["dot/agent/"+id, "dot/jobs/"+id],
    PUT: ["profile-media/avatar", "profile-media/banner", "profile-media/decoration"],
    HEAD: ["updates/macos/appcast.xml", "updates/macos/Atlas-26.zip"],
  };
  for (const [method, paths] of Object.entries(matrix)) {
    for (const p of paths) {
      const response = await send(root+p, { method });
      assert.equal(response.status, 200, method+" "+p);
      assert.deepEqual(visited.pop(), [method, origin+root+p]);
      await response.arrayBuffer();
    }
  }
});

test("unrelated routes, wrong methods, browser origins and other hosts never reach the service", async t => {
  let count = 0;
  const send = run(t, () => { count++; return new Response("unexpected"); });
  for (const path of ["/", "/api/v1", "/metrics", "/v1/browser", "//else.invalid/health",
    "http://api.tactix.engineering/health", "https://test.workers.dev/health",
    root+"sync", root+"auth/me?x=1", root+"dot/%2Fhealth", root+"dot/jobs/unknown",
    root+"passkeys/finish", root+"passkeys/options", root+"auth/google/callback",
    root+"updates/macos/.private", root+"updates/macos/Atlas-abc%2fabc.zip"]) {
    assert.equal((await send(path)).status, 404, path);
  }
  assert.equal((await send(root+"auth/login", { method: "POST", headers: { Origin: "null" } })).status, 403);
  assert.equal((await send(root+"dot/events")).status, 426);
  assert.equal((await send(root+"auth/me", { headers: { Upgrade: "websocket" } })).status, 400);
  assert.equal(count, 0);
});

test("request and response credentials are limited to the native API contract", async t => {
  let received;
  const send = run(t, async req => {
    received = { headers: req.headers, data: await req.text() };
    return new Response('{"error":"expired"}', { status: 401, headers: {
      "Set-Cookie": "a=b", "Access-Control-Allow-Origin": "*", "X-Internal": "hidden",
      "Cache-Control": "public", "Content-Type": "application/json", ETag: '"123"',
    } });
  });
  const r = await send(root+"sync", { method: "POST", body: '{"records":[]}', headers: {
    Authorization: "Bearer synthetic", Cookie: "private=yes", "Content-Type": "application/json",
    "X-Forwarded-Host": "untrusted.invalid", "If-None-Match": '"122"',
  } });
  assert.equal(received.data, '{"records":[]}');
  assert.equal(received.headers.get("Authorization"), "Bearer synthetic");
  assert.equal(received.headers.get("If-None-Match"), '"122"');
  assert.equal(received.headers.get("Cookie"), null);
  assert.equal(received.headers.get("X-Forwarded-Host"), null);
  assert.equal(r.status, 401);
  assert.equal(r.headers.get("ETag"), '"123"');
  assert.match(r.headers.get("cache-control"), /no-store/);
  for (const h of ["Set-Cookie", "X-Internal", "Access-Control-Allow-Origin"]) assert.equal(r.headers.get(h), null);
  assert.deepEqual(await r.json(), { error: "expired" });
});

test("updates preserve bytes and byte ranges without credentials or query strings", async t => {
  let actual;
  const data = new Uint8Array([0, 255, 3, 4]);
  const send = run(t, req => {
    actual = req;
    return new Response(data, { status: 206, headers: {
      "Content-Range": "bytes 0-3/400", "Content-Type": "application/zip", "Accept-Ranges": "bytes",
    } });
  });
  const path = root+"updates/macos/Atlas-26.zip";
  const r = await send(path+"?check=1", { headers: { Range: "bytes=0-3", Authorization: "Bearer synthetic" } });
  assert.equal(actual.url, origin+path);
  assert.equal(actual.headers.get("Range"), "bytes=0-3");
  assert.equal(actual.headers.get("Authorization"), null);
  assert.equal(r.status, 206);
  assert.equal(r.headers.get("Content-Range"), "bytes 0-3/400");
  assert.deepEqual(new Uint8Array(await r.arrayBuffer()), data);
});

test("only the fixed, unauthenticated passkey verification page can redirect", async t => {
  let requests = 0;
  const send = run(t, () => {
    requests++;
    return Response.redirect("https://other.invalid/", 307);
  });
  const page = root+"passkeys/verify";
  const r = await send(page);
  assert.equal(r.status, 302);
  assert.equal(r.headers.get("location"), origin+page);
  assert.equal(r.headers.get("Referrer-Policy"), "no-referrer");
  assert.equal((await send(page, { headers: { Authorization: "Bearer synthetic" } })).status, 400);
  assert.equal((await send(page+"?url=other")).status, 404);
  const refused = await send(root+"auth/refresh", { method: "POST", body: "single use" });
  assert.equal(refused.status, 502);
  assert.equal(refused.headers.get("location"), null);
  assert.equal(requests, 1);
});

test("missing or unsafe configuration fails closed", async t => {
  let count = 0;
  for (const bad of ["", api, "http://localhost:8791", origin+"/other", "https://bad.ts.net@other.invalid"]) {
    const send = run(t, () => { count++; return new Response("unexpected"); }, bad);
    assert.equal((await send("/health")).status, 503);
  }
  assert.equal(count, 0);
});

test("Dot event and live browser sockets carry bearer auth and binary data", {timeout: 10000}, async t => {
  let received;
  const send = run(t, req => {
    received = req;
    const [client, server] = Object.values(new WebSocketPair());
    server.accept();
    server.addEventListener("message", e => server.send(e.data));
    server.addEventListener("close", () => server.close());
    return new Response(null, { status: 101, webSocket: client });
  });
  for (const p of ["dot/events", "dot/browser/stream"]) {
    const r = await send(root+p, { headers: {
      Upgrade: "websocket", Authorization: "Bearer synthetic", "X-Atlas-Frames": "jpeg-v1",
    } });
    assert.equal(r.status, 101);
    assert.equal(received.headers.get("Authorization"), "Bearer synthetic");
    assert.equal(received.headers.get("X-Atlas-Frames"), "jpeg-v1");
    const ws = r.webSocket;
    ws.accept();
    const bytes = new Uint8Array([1, 2, 3, 255]);
    const echo = once(ws, "message");
    ws.send(bytes);
    const [message] = await echo;
    assert.deepEqual(new Uint8Array(message.data), bytes);
    ws.close(1000);
  }
});
