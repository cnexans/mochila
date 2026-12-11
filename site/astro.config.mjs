import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://mochila.example",
  output: "static",
  trailingSlash: "ignore",
  build: { inlineStylesheets: "always" },
  devToolbar: { enabled: false },
  server: { port: 4391 },
  preview: { port: 4391 },
});
