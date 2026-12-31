import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// 개발할 때는 파이썬 서버(8787)를 켜 두고 npm run dev 로 띄운다. /api 요청은 그쪽으로 넘긴다.
export default defineConfig({
  base: "./",
  plugins: [react()],
  server: { port: 5173, proxy: { "/api": "http://127.0.0.1:8787" } },
});
