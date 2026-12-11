const { chromium } = require('/Users/gumclaw/node_modules/playwright');
(async () => {
  const b = await chromium.launch();
  const ctx = await b.newContext({
    viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true,
    userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 Instagram 330.0.0.0 (iPhone14,5; iOS 17_5; en_US)',
    recordVideo: { dir: '/tmp/gp5807/scratch-qa/video', size: { width: 390, height: 844 } },
  });
  await ctx.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: 'http://app.localhost:3000' });
  const pg = await ctx.newPage();
  pg.on('console', m => { if (m.type() === 'error') console.log('console:', m.text().slice(0, 200)); });
  await pg.goto('http://app.localhost:3000/checkout?product=vptmem', { waitUntil: 'load', timeout: 120000 });
  await pg.getByText('This page is open inside another app').waitFor({ timeout: 60000 });
  await pg.waitForTimeout(1500);
  console.log('url', pg.url());
  await pg.screenshot({ path: 'notice-1-initial.png' });
  await pg.getByRole('button', { name: 'Copy link' }).click();
  await pg.getByRole('button', { name: 'Copied' }).waitFor({ timeout: 3000 });
  await pg.screenshot({ path: 'notice-2-copied.png' });
  console.log('clipboard', await pg.evaluate(() => navigator.clipboard.readText()));
  console.log('status', await pg.locator('[role=status]').filter({ hasText: 'Link copied' }).count());
  await pg.getByRole('button', { name: 'Copy link' }).waitFor({ timeout: 4000 });
  console.log('reset to Copy link ok');
  await pg.waitForTimeout(800);
  await ctx.close(); await b.close();
})().catch(e => { console.error(e); process.exit(1); });
