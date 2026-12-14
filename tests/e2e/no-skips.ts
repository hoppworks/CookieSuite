import type { FullConfig, Reporter, Suite } from '@playwright/test/reporter';

export default class NoSkips implements Reporter {
    private suite!: Suite;

    onBegin(_config: FullConfig, suite: Suite) {
        this.suite = suite;
    }

    onEnd() {
        // Playwright's standard reporter exits successfully for skipped tests.
        const bypassed = this.suite.allTests().filter(test =>
            test.results.length > 0 && (test.expectedStatus !== 'passed' || test.outcome() === 'skipped'),
        );
        if (bypassed.length > 0) {
            for (const test of bypassed) {
                console.error(`Skipped or expected-to-fail browser test: ${test.titlePath().filter(Boolean).join(' > ')}`);
            }
            return { status: 'failed' as const };
        }
    }
}
