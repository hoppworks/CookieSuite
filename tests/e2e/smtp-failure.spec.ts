import { randomUUID } from 'node:crypto';
import { expect, test } from '@playwright/test';
import { createCookie, expectPersistedRow, localOrigin, mailpitMessages } from './test-stack';

test('keeps exactly one cookie and reports the failed notification when SMTP is unavailable', async ({ browser, page, request }) => {
    const origin = localOrigin('PLAYWRIGHT_SMTP_FAILURE_URL');
    expect(origin).not.toBe(localOrigin('PLAYWRIGHT_BASE_URL'));
    const name = `Zimtstern SMTP ${randomUUID()}`;
    const submission = await createCookie(page, origin, name);

    // Verify persistence first so a failed submission response still proves what was saved.
    const fresh = await browser.newContext();
    try {
        const otherPage = await fresh.newPage();
        await expectPersistedRow(otherPage, await otherPage.goto(`${origin}/`), name, '42');
    } finally {
        await fresh.close();
    }
    expect(submission.status()).toBe(302);
    await expect(page).toHaveURL(`${origin}/`);
    await expect(page.getByText('Cookie created successfully.')).toBeVisible();
    await expect(page.getByText('The notification email could not be sent.')).toBeVisible();
    await expectPersistedRow(page, await page.reload(), name, '42');
    expect((await mailpitMessages(request, name)).messages_count).toBe(0);
});
