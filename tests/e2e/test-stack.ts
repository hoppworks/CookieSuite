import { expect, type APIRequestContext, type Page, type Response } from '@playwright/test';

const productionDate = '2026-12-14';

export function localOrigin(variable: string): string {
    const value = process.env[variable];
    const url = value && URL.canParse(value) ? new URL(value) : undefined;
    if (!url || url.protocol !== 'http:' || url.hostname !== '127.0.0.1' || !url.port || url.href !== `${url.origin}/`) {
        throw new Error(`${variable} must be an HTTP loopback origin with an explicit port, for example http://127.0.0.1:8000.`);
    }

    return url.origin;
}

export function cookieRow(page: Page, name: string) {
    return page.getByRole('row').filter({ has: page.getByRole('cell', { name, exact: true }) });
}

export async function fillCreateForm(page: Page, origin: string, name: string, quantity: string) {
    const list = await page.goto(`${origin}/`);
    expect(list?.status()).toBe(200);
    const create = page.getByRole('link', { name: 'Create New Cookie', exact: true });
    await expect(create).toHaveJSProperty('href', `${origin}/cookies/create`);
    await create.click();
    await expect(page).toHaveURL(`${origin}/cookies/create`);
    await expect(page.locator('form')).toHaveJSProperty('action', `${origin}/cookies`);
    await page.getByLabel('Name', { exact: true }).fill(name);
    await page.getByLabel('Quantity', { exact: true }).fill(quantity);
    await page.getByLabel('Production Date', { exact: true }).fill(productionDate);
}

export async function createCookie(page: Page, origin: string, name: string) {
    await fillCreateForm(page, origin, name, '42');
    const [submission] = await Promise.all([
        page.waitForResponse(response => response.url() === `${origin}/cookies` && response.request().method() === 'POST'),
        page.getByRole('button', { name: 'Create', exact: true }).click(),
    ]);
    return submission;
}

export async function expectPersistedRow(page: Page, response: Response | null, name: string, quantity: string) {
    expect(response?.status()).toBe(200);
    // Parse the new response separately from the visible page to verify server rendering.
    const html = await response!.text();
    const rows = await page.evaluate(({ html, name }) => {
        const document = new DOMParser().parseFromString(html, 'text/html');
        return Array.from(document.querySelectorAll('tbody tr'))
            .map(row => Array.from(row.querySelectorAll('td'), cell => cell.textContent?.trim()))
            .filter(cells => cells[0] === name)
            .map(cells => cells.slice(0, 3));
    }, { html, name });
    expect(rows).toEqual([[name, quantity, productionDate]]);

    const row = cookieRow(page, name);
    await expect(row).toHaveCount(1);
    await expect(row).toBeVisible();
    await expect(row.getByRole('cell').nth(1)).toHaveText(quantity);
    await expect(row.getByRole('cell').nth(2)).toHaveText(productionDate);
}

export async function mailpitMessages(request: APIRequestContext, name?: string) {
    const origin = localOrigin('PLAYWRIGHT_MAILPIT_URL');
    const response = name
        ? await request.get(`${origin}/api/v1/search`, { params: { query: `"${name}"` }, maxRedirects: 0 })
        : await request.get(`${origin}/api/v1/messages`, { maxRedirects: 0 });
    await expect(response).toBeOK();
    return response.json() as Promise<{ total: number; messages_count: number; messages: { ID: string }[] }>;
}

export async function expectNotification(request: APIRequestContext, name: string) {
    await expect.poll(async () => (await mailpitMessages(request, name)).messages_count).toBe(1);
    const { messages } = await mailpitMessages(request, name);
    expect(messages).toHaveLength(1);

    const origin = localOrigin('PLAYWRIGHT_MAILPIT_URL');
    const response = await request.get(`${origin}/api/v1/message/${encodeURIComponent(messages[0].ID)}`, { maxRedirects: 0 });
    await expect(response).toBeOK();
    const mail: { Subject: string; From: { Address: string }; To: { Address: string }[]; HTML: string } = await response.json();
    expect(mail.Subject).toBe('New Cookie Created');
    expect(mail.From.Address === 'cookies@example.test', 'Mailpit receives mail from the reserved test sender').toBe(true);
    expect(mail.To.map(recipient => recipient.Address)).toEqual(['admin@example.test']);
    expect(mail.HTML).toContain(`<strong>Cookie Name:</strong> ${name}</p>`);
    expect(mail.HTML).toContain('<strong>Quantity:</strong> 42</p>');
    expect(mail.HTML).toContain(`<strong>Production Date:</strong> ${productionDate}</p>`);
}
