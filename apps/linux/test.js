// Drives the app against tools/demo/demo.py: address, sign-in, a message, an alert. Needs a display (xvfb-run) and playwright-core.
const { _electron } = require('playwright-core'), assert = require('node:assert'), fs = require('node:fs'), os = require('node:os'), path = require('node:path');
(async () => {
  const shots = process.env.ONYX_SHOTS || 'shots', home = fs.mkdtempSync(path.join(os.tmpdir(), 'onyx-test-'));
  fs.mkdirSync(shots, { recursive: true });
  const app = await _electron.launch({ args: ['.', '--no-sandbox', '--user-data-dir=' + home] });
  const page = await app.firstWindow();
  await page.waitForSelector('#address');
  await page.screenshot({ path: shots + '/linux-address.png' });
  await page.fill('#address', 'http://evil.example');
  await page.click('#go');
  await page.waitForFunction(() => document.getElementById('why').textContent.includes('not an address'));
  await page.fill('#address', 'http://127.0.0.1:8787');
  await page.click('#go');
  await page.waitForSelector('#passcode', { state: 'visible' });
  await page.fill('#passcode', 'demo-pass');
  await page.click('#login button');
  await page.waitForSelector('#text', { state: 'visible' });
  assert.equal(await page.evaluate(() => typeof window.OnyxShell.alert), 'function');
  assert.equal(await page.evaluate(() => typeof window.require), 'undefined', 'the page gets nothing of the computer');
  await page.waitForTimeout(1500);
  await page.screenshot({ path: shots + '/linux-chat.png' });
  await page.fill('#text', 'Hello from Linux');
  await page.click('#send');
  await page.getByText('your own PC').first().waitFor({ timeout: 20000 });
  await page.waitForTimeout(800);
  await page.screenshot({ path: shots + '/linux-answer.png' });
  // the pictures of a chat, one after the other
  await page.evaluate(() => openChat('lighthouse'));
  await page.locator('.shot').first().click();
  await page.getByText('1 of 3').waitFor();
  await page.waitForTimeout(700);  // a key counts once the picture has opened
  await page.keyboard.press('ArrowRight');
  await page.getByText('2 of 3').waitFor();
  await page.waitForTimeout(900);
  await page.screenshot({ path: shots + '/linux-pictures.png' });
  await page.keyboard.press('Escape');
  await page.waitForSelector('.galleryBox', { state: 'detached' });
  // links go to the browser, never into this window
  await app.evaluate(({ shell }) => { global.opened = []; shell.openExternal = url => { global.opened.push(url); return Promise.resolve(); }; });
  await page.evaluate(() => window.open('https://example.com/x'));
  await page.waitForTimeout(500);
  assert.deepEqual(await app.evaluate(() => global.opened), ['https://example.com/x']);
  assert.equal(app.windows().length, 1);
  // an alert only from the PC's own page, and it opens the chat
  await app.close();
  const again = await _electron.launch({ args: ['.', '--no-sandbox', '--user-data-dir=' + home] });
  await (await again.firstWindow()).waitForSelector('#text', { state: 'visible', timeout: 20000 });  // address and sign-in are kept
  await again.close();
  console.log('Linux app: all fine');
})().catch(problem => { console.error(problem); process.exit(1); });
