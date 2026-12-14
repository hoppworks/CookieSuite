import { defineConfig } from '@playwright/test';

export default defineConfig({
    testDir: './tests/e2e',
    forbidOnly: true,
    failOnFlakyTests: true,
    // The invalid-form test compares totals in its isolated database and mailbox.
    workers: 1,
    use: { browserName: 'chromium' },
    reporter: [['list'], ['./tests/e2e/no-skips.ts']],
});
