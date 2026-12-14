import { randomUUID } from 'node:crypto';
import { expect, test } from '@playwright/test';
import { cookieRow, createCookie, expectNotification, expectPersistedRow, fillCreateForm, localOrigin, mailpitMessages } from './test-stack';

test('creates a cookie, reloads it from PostgreSQL, and sends exactly one SMTP notification', async ({ browser, page, request }) => {
    const origin = localOrigin('PLAYWRIGHT_BASE_URL');
    const name = `Zimtstern ${randomUUID()}`;
    const before = await mailpitMessages(request);
    const submission = await createCookie(page, origin, name);
    expect(submission.status()).toBe(302);
    await expect(page.getByText('Cookie created successfully.')).toBeVisible();
    await expectPersistedRow(page, await page.reload(), name, '42');

    const fresh = await browser.newContext();
    try {
        const otherPage = await fresh.newPage();
        await expectPersistedRow(otherPage, await otherPage.goto(`${origin}/`), name, '42');
        await cookieRow(otherPage, name).getByRole('link', { name: 'View', exact: true }).click();
        await expect(otherPage.getByRole('heading', { name: 'Cookie Details' })).toBeVisible();
        await expect(otherPage.getByRole('cell', { name, exact: true })).toBeVisible();
        await expect(otherPage.getByRole('row', { name: 'Quantity: 42' })).toBeVisible();
        await expect(otherPage.getByRole('row', { name: 'Production Date: 2026-12-14' })).toBeVisible();
    } finally {
        await fresh.close();
    }

    await expectNotification(request, name);
    expect((await mailpitMessages(request)).total).toBe(before.total + 1);
});

test('persists edits and deletion across reloads and fresh browser sessions', async ({ browser, page }) => {
    const origin = localOrigin('PLAYWRIGHT_BASE_URL');
    const name = `Vanillekipferl ${randomUUID()}`;
    expect((await createCookie(page, origin, name)).status()).toBe(302);
    const row = cookieRow(page, name);
    const details = await row.getByRole('link', { name: 'View', exact: true }).getAttribute('href');
    expect(details).toMatch(/\/cookies\/\d+$/);
    const detailUrl = new URL(details!, origin);
    expect(detailUrl.origin).toBe(origin);

    const edit = row.getByRole('link', { name: 'Edit', exact: true });
    await expect(edit).toHaveJSProperty('href', `${detailUrl.href}/edit`);
    await edit.click();
    await expect(page.locator('form')).toHaveJSProperty('action', detailUrl.href);
    await expect(page.getByLabel('Quantity', { exact: true })).toHaveValue('42');
    await page.getByLabel('Quantity', { exact: true }).fill('100');
    await page.getByRole('button', { name: 'Update', exact: true }).click();
    await expect(page.getByText('Cookie updated successfully.')).toBeVisible();
    await expectPersistedRow(page, await page.reload(), name, '100');

    const fresh = await browser.newContext();
    try {
        const otherPage = await fresh.newPage();
        await expectPersistedRow(otherPage, await otherPage.goto(`${origin}/`), name, '100');
    } finally {
        await fresh.close();
    }

    await expect(row.locator('form')).toHaveJSProperty('action', detailUrl.href);
    await row.getByRole('button', { name: 'Delete', exact: true }).click();
    await expect(page.getByText('Cookie deleted successfully.')).toBeVisible();
    const reloaded = await page.reload();
    expect(reloaded?.status()).toBe(200);
    expect(await reloaded!.text()).not.toContain(name);
    await expect(row).toHaveCount(0);

    const afterDelete = await browser.newContext();
    try {
        const otherPage = await afterDelete.newPage();
        const result = await otherPage.goto(`${origin}/`);
        expect(result?.status()).toBe(200);
        expect(await result!.text()).not.toContain(name);
        await expect(cookieRow(otherPage, name)).toHaveCount(0);
        expect((await otherPage.goto(detailUrl.href))?.status()).toBe(404);
    } finally {
        await afterDelete.close();
    }
});

test('a missing quantity blocks submission and leaves PostgreSQL and Mailpit unchanged', async ({ page, request }) => {
    const origin = localOrigin('PLAYWRIGHT_BASE_URL');
    const name = `Ungültig ${randomUUID()}`;
    const listing = await page.goto(`${origin}/`);
    expect(listing?.status()).toBe(200);
    const rowCount = await page.getByRole('row').count();
    const before = await mailpitMessages(request);

    await fillCreateForm(page, origin, name, '');
    const quantity = page.getByLabel('Quantity', { exact: true });
    const submissions: string[] = [];
    page.on('request', request => {
        if (request.method() === 'POST') submissions.push(request.url());
    });
    await page.getByRole('button', { name: 'Create', exact: true }).click();
    await expect(quantity).toBeFocused();
    expect(await quantity.evaluate((input: HTMLInputElement) => input.validity.valueMissing)).toBe(true);
    await expect(page).toHaveURL(`${origin}/cookies/create`);

    const result = await page.goto(`${origin}/`);
    expect(result?.status()).toBe(200);
    await expect(page.getByRole('row')).toHaveCount(rowCount);
    await expect(cookieRow(page, name)).toHaveCount(0);
    expect((await mailpitMessages(request)).total).toBe(before.total);
    expect(submissions).toEqual([]);
});

test('rejects a submitted fractional quantity without storing a cookie or sending mail', async ({ browser, page, request }) => {
    const origin = localOrigin('PLAYWRIGHT_BASE_URL');
    const name = `Bruchmenge ${randomUUID()}`;
    expect((await page.goto(`${origin}/`))?.status()).toBe(200);
    const rowsBefore = await page.getByRole('table').getByRole('row').allTextContents();
    const mailBefore = (await mailpitMessages(request)).total;

    await fillCreateForm(page, origin, name, '1.5');
    // Let the browser send the fraction through the real form.
    await page.getByLabel('Quantity', { exact: true }).evaluate((input: HTMLInputElement) => {
        input.step = 'any';
    });
    const [post] = await Promise.all([
        page.waitForRequest(request => request.method() === 'POST' && request.url() === `${origin}/cookies`),
        page.getByRole('button', { name: 'Create', exact: true }).click(),
    ]);
    const fields = new URLSearchParams(post.postData() ?? '');
    expect(fields.get('name')).toBe(name);
    expect(fields.get('quantity')).toBe('1.5');
    const response = await post.response();
    expect(response?.status()).toBe(302);
    await expect(page).toHaveURL(`${origin}/cookies/create`);
    expect(await response?.headerValue('location')).toBe(`${origin}/cookies/create`);
    await expect(page.getByText('Cookie created successfully.', { exact: true })).toHaveCount(0);

    const fresh = await browser.newContext();
    try {
        const otherPage = await fresh.newPage();
        expect((await otherPage.goto(`${origin}/`))?.status()).toBe(200);
        expect(await otherPage.getByRole('table').getByRole('row').allTextContents()).toEqual(rowsBefore);
        await expect(cookieRow(otherPage, name)).toHaveCount(0);
    } finally {
        await fresh.close();
    }

    expect((await mailpitMessages(request)).total).toBe(mailBefore);
    expect((await mailpitMessages(request, name)).messages_count).toBe(0);
});
