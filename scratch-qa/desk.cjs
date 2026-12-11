const { chromium } = require('/Users/gumclaw/node_modules/playwright');
(async () => {
  const b = await chromium.launch();
  const ctx = await b.newContext({ viewport: { width: 1280, height: 900 },
    userAgent: 'Mozilla/5.0 (iPad; CPU OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 Instagram 330.0.0.0' });
  const pg = await ctx.newPage();
  await pg.goto('http://app.localhost:3000/checkout?product=vptmem', { waitUntil: 'load', timeout: 120000 });
  await pg.getByText('This page is open inside another app').waitFor({ timeout: 60000 });
  await pg.waitForTimeout(2000);
  await pg.screenshot({ path: 'notice-3-wide.png' });
  await pg.screenshot({ path: 'full.png', fullPage: true });
  console.log(await pg.locator('button').allInnerTexts());
  await b.close();
})().catch(e => { console.error(e); process.exit(1); });
