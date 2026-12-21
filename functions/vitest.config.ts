import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    // Unit tests run everywhere; integration tests need the emulator suite
    // and are executed with `npm run test:integration`.
    exclude: ["**/node_modules/**", "test/integration/**", "lib/**"],
  },
});
