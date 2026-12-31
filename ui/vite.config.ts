import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [react()],
  // Fonts stay separate files: the page's CSP does not allow data: fonts.
  build: { assetsInlineLimit: 0, modulePreload: false },
});
