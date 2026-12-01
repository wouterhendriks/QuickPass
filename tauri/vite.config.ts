import path from "node:path";
import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";

export default defineConfig({
  plugins: [react(), tailwindcss()],
  resolve: { alias: { "@": path.resolve(import.meta.dirname, "./src") } },
  clearScreen: false,
  // Its own port, so the proof can run next to TechVault's dev server (1442).
  server: { port: 1443, strictPort: true, watch: { ignored: ["**/src-tauri/**"] } },
  test: { include: ["src/**/*.test.ts", "src/**/*.test.tsx"], environment: "jsdom" },
});
