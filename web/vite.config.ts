import react from "@vitejs/plugin-react";
import { defineConfig } from "vitest/config";

// The built UI is served by the agora binary itself (docs/design.md §9); in
// development, Vite proxies the API to a locally running server.
export default defineConfig({
  plugins: [react()],
  server: {
    proxy: {
      "/api": "http://127.0.0.1:8080",
    },
  },
  build: {
    outDir: "dist",
    sourcemap: true,
  },
  test: {
    include: ["src/**/*.test.{ts,tsx}"],
  },
});
