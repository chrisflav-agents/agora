import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vitest/config";

// the config runs in Node; the UI's tsconfig has no Node types
declare const process: { env: Record<string, string | undefined> };

// The built UI is served by the agora binary itself (docs/design.md §9.1), which fills in the
// `agora-config` meta tag of index.html. In development, Vite proxies the API to a locally running
// server and fills the tag from the environment variable AGORA_UI_CONFIG, e.g.
// AGORA_UI_CONFIG='{"registration":"open","oidc":null,"ownerTrading":true}' npm run dev
function devConfig(): Plugin {
  return {
    name: "agora-dev-config",
    apply: "serve",
    transformIndexHtml(html) {
      const json = process.env.AGORA_UI_CONFIG ?? "";
      const escaped = json.replace(/[&<>"']/g, (c: string) => `&#${c.charCodeAt(0)};`);
      return html.replace("__AGORA_CONFIG__", escaped);
    },
  };
}

export default defineConfig({
  plugins: [react(), devConfig()],
  server: {
    proxy: {
      "/api": { target: process.env.AGORA_API ?? "http://127.0.0.1:8080" },
    },
  },
  build: {
    outDir: "dist",
    sourcemap: true,
    // no inline scripts or styles: the server's CSP allows only same-origin files (§6.11)
    assetsInlineLimit: 0,
    modulePreload: { polyfill: false },
  },
  test: {
    include: ["src/**/*.test.{ts,tsx}"],
  },
});
