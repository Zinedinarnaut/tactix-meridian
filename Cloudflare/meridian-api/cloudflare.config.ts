import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "tactix-meridian-api",
    entrypoint: "./worker.js",
    env: { MERIDIAN_ORIGIN: bindings.secret() },
    compatibilityDate: "2026-12-01",
    domains: ["api.tactix.engineering"],
    workersDev: false,
    previewUrls: false,
    observability: { enabled: false, redactQueryString: true },
  },
});
