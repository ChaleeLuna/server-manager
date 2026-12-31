import react from "@vitejs/plugin-react";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [react()],
  server: {
    // development only: in production nginx/default.conf does this
    proxy: { "/api": "http://backend:8000" },
  },
  test: { environment: "jsdom" },
});
