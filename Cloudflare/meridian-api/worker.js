// TACTIX Meridian. Only the native browser API is reachable through this Worker.
const PUBLIC = "https://api.tactix.engineering";
const ROOT = "/v1/browser/";
const VERIFY = ROOT + "passkeys/verify";
const UUID = "[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}";
const jobAction = new RegExp("^dot/jobs/" + UUID + "/(?:run|pause)$", "i");
const job = new RegExp("^dot/jobs/" + UUID + "$", "i");
const agent = new RegExp("^dot/agent/" + UUID + "$", "i");
const media = /^profile-media\/(?:avatar|banner|decoration)$/;
const archive = /^updates\/(?:macos|artifacts)\/Atlas-[a-zA-Z0-9._-]+\.zip$/;
const get = new Set([
  "auth/me", "auth/google/status", "passkeys/status", "passkeys/credentials",
  "passkeys/verify", "dot/state", "dot/health",
]);
const post = new Set([
  "auth/login", "auth/register", "auth/refresh", "auth/logout", "sync",
  "passkeys/start", "passkeys/exchange", "passkeys/remove",
  "dot/jobs", "dot/agent", "dot/browser",
]);

function route(method, path) {
  if (method === "GET" && path === "/health") return "api";
  if (!path.startsWith(ROOT)) return;
  const p = path.slice(ROOT.length);
  if (method === "GET" && (p === "dot/browser/stream" || p === "dot/events")) return "socket";
  if ((method === "GET" || method === "HEAD") && p.length <= 248 &&
      (p === "updates/macos/appcast.xml" || archive.test(p))) return "release";
  if (method === "GET" && (get.has(p) || media.test(p) || agent.test(p) ||
      /^avatar-decorations\/[a-z0-9_]{1,128}$/.test(p))) return "api";
  if (method === "POST" && (post.has(p) || jobAction.test(p))) return "api";
  if (method === "PUT" && media.test(p)) return "api";
  if (method === "DELETE" && (agent.test(p) || job.test(p))) return "api";
}

const privateHeaders = {
  "Cache-Control": "private, no-store, no-transform",
  "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
  "Strict-Transport-Security": "max-age=31536000",
};

function reject(status, error) {
  return Response.json({ error }, { status, headers: privateHeaders });
}

function select(source, names, base = {}) {
  const headers = new Headers(base);
  for (const name of names) {
    if (source.has(name)) headers.set(name, source.get(name));
  }
  return headers;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const { method, headers } = request;
    const kind = route(method, url.pathname);
    if (url.origin !== PUBLIC || !kind || (url.search && kind !== "release")) {
      return reject(404, "Not found.");
    }
    // Never turn a cross-site browser request into a trusted native request.
    if (headers.has("Origin")) return reject(403, "Native clients only.");
    const upstream = env.MERIDIAN_ORIGIN;
    if (typeof upstream !== "string" ||
        !/^https:\/\/[a-z0-9-]{1,63}\.[a-z0-9-]{1,63}\.ts\.net$/.test(upstream)) {
      return reject(503, "Service unavailable.");
    }

    const upgrade = headers.get("Upgrade");
    if (kind === "socket") {
      if (method !== "GET" || upgrade?.toLowerCase() !== "websocket") {
        return reject(426, "WebSocket required.");
      }
    } else if (upgrade !== null) {
      return reject(400, "Unexpected protocol upgrade.");
    }

    if (url.pathname === VERIFY) {
      // Only the external verification page goes to the original WebAuthn RP.
      // The one-use flow ID stays in Safari's URL fragment, outside the HTTP request.
      if (headers.has("Authorization")) return reject(400, "Invalid verification request.");
      return new Response(null, {
        status: 302, headers: { ...privateHeaders, Location: upstream + VERIFY },
      });
    }

    const forward = kind === "release" ? ["Range", "If-Range"] :
      kind === "socket" ? ["Authorization", "Upgrade", "Sec-WebSocket-Key",
        "Sec-WebSocket-Version", "X-Atlas-Frames"] :
      ["Authorization", "Accept", "Content-Type", "If-None-Match"];
    const outbound = select(headers, forward);
    // No cookie, user-controlled destination, forwarding headers or OAuth callbacks.
    // Release query parameters are cache busters, never an upstream input.
    if (headers.has("Content-Encoding")) return reject(415, "Send unencoded JSON.");
    if (kind !== "socket") outbound.set("Accept-Encoding", "identity");
    try {
      const reply = await fetch(upstream + url.pathname, {
        method, headers: outbound, body: request.body,
        redirect: "manual", cache: "no-store",
      });
      if (kind === "socket" && reply.status === 101 && reply.webSocket) return reply;
      if (reply.status >= 300 && reply.status < 400 && reply.status !== 304) {
        await reply.body?.cancel();
        return reject(502, "Unexpected upstream redirect.");
      }
      // Preserve byte ranges, signed files, image validators and auth errors. Stream
      // without buffering, rewriting XML, or replaying single-use refresh requests.
      const outgoing = select(reply.headers, [
        "Content-Type", "Content-Length", "Content-Encoding", "Content-Range",
        "Accept-Ranges", "ETag", "Last-Modified", "Retry-After", "WWW-Authenticate",
      ], privateHeaders);
      return new Response(reply.body, { status: reply.status, headers: outgoing });
    } catch {
      return reject(502, "Meridian is temporarily unavailable.");
    }
  },
};
