const puppeteer = require('puppeteer');
const fs = require('fs');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const BASE = 'http://app.localhost:3001';
const OUT = '/tmp/shots9486/drawer';
const PHONE = { width: 390, height: 844, isMobile: true, hasTouch: true, deviceScaleFactor: 2 };
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
fs.rmSync(OUT, { recursive: true, force: true });
fs.mkdirSync(OUT, { recursive: true });

async function login(page, email) {
  await page.goto(BASE + '/login', { waitUntil: 'networkidle2', timeout: 90000 });
  await page.waitForSelector('input[type=email]', { timeout: 60000 });
  await page.type('input[type=email]', email, { delay: 5 });
  await page.type('input[type=password]', 'password', { delay: 5 });
  await Promise.all([
    page.waitForNavigation({ waitUntil: 'networkidle2', timeout: 90000 }).catch(() => null),
    page.click('button[type=submit]'),
  ]);
}

const clickBar = (page, label) => page.evaluate((want) => {
  const bar = document.querySelector('nav div.override');
  if (!bar) return 'no bar';
  const el = Array.from(bar.querySelectorAll('button,a')).find((e) => (e.getAttribute('aria-label') || '') === want);
  if (!el) return 'no ' + want;
  el.click();
  return 'ok';
}, label);

const paletteOpen = (page) => page.evaluate(() =>
  !!document.querySelector('input[placeholder*="Search products"]'));

(async () => {
  const cases = [['on', 'seller@gumroad.com', false], ['on-dark', 'seller@gumroad.com', true], ['off', 'gumbo_film@gumroad.com', false]];
  for (const [tag, email, dark] of cases) {
    const browser = await puppeteer.launch({ headless: true, executablePath: CHROME, args: ['--no-sandbox'] });
    const page = await browser.newPage();
    await page.setViewport(PHONE);
    if (dark) await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
    await login(page, email);
    await page.goto(BASE + '/dashboard', { waitUntil: 'networkidle2', timeout: 90000 });
    await wait(6000);
    console.log(tag, 'palette before', await paletteOpen(page));
    console.log(tag, 'drawer', await clickBar(page, 'Toggle navigation'));
    await wait(3000);
    console.log(tag, 'palette after', await paletteOpen(page));
    await page.screenshot({ path: `${OUT}/phone-${tag}-drawer.png` });
    console.log(tag, 'done');
    await browser.close();
  }
})();
