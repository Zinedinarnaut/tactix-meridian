import { readFileSync } from "node:fs";
import { Miniflare } from "miniflare";

export const api = "https://api.tactix.engineering";
export const fixture = "https://mock.example.ts.net";

export function runtime(origin, handler) {
  const contents = readFileSync(new URL("../worker.js", import.meta.url), "utf8");
  const dev = handler ? { outboundService: { type: "fetcher", handler } } : {};
  return new Miniflare({ workers: [{
    config: {
      name: "meridian-api-test",
      compatibilityDate: "2026-12-01",
      manifest: { mainModule: "worker.js", modules: { "worker.js": { type: "esm", contents } } },
      env: { MERIDIAN_ORIGIN: { type: "text", value: origin } },
    },
    dev,
  }] });
}
