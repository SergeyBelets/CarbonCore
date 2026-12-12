import { defineConfig } from "vite";

export default defineConfig({
  // config/, abi/ and shared/ live outside the frontend folder.
  server: { fs: { allow: [".."] } },
  build: { target: "es2022", sourcemap: true },
});
