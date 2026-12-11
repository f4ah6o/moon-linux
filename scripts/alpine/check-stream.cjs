// Optional pre-deploy browser smoke test. Serve the staged docs/ directory
// over localhost, install playwright-core and Google Chrome, then run:
// node scripts/alpine/check-stream.cjs http://localhost:8000/
// PLAYWRIGHT_MODULE may point to an existing installation instead.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright-core');
const assert = require('node:assert/strict');

async function check() {
  const url = new URL('stream-sim.html', process.argv[2]);
  const browser = await chromium.launch({ channel: 'chrome' });
  try {
    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(url.href);
    await page.click('#btn-boot-2vm');
    await page.click('[data-tab="tab-stats"]');
    await page.waitForFunction(() => Number(document.querySelector('#kpi-rx').textContent) > 0
      && document.querySelector('#sql-table tbody tr'), null, { timeout: 60000 });
    console.log('TX:', await page.locator('#kpi-tx').textContent(),
      'RX:', await page.locator('#kpi-rx').textContent(), await page.locator('#sql-table').innerText());
    await page.fill('#sql-editor', 'SELECT * FROM no_such_table');
    await page.click('#btn-run-sql');
    await page.waitForFunction(() => document.querySelector('#sql-table').textContent.includes('no_such_table'));
    await page.fill('#sql-editor', 'SELECT COUNT(*) AS packet_count FROM packets');
    await page.click('#btn-run-sql');
    await page.waitForFunction(() => document.querySelector('#sql-table th')?.textContent === 'packet_count'
      && Number(document.querySelector('#sql-table td')?.textContent) > 0);
    await page.click('#btn-stop-2vm');
    await page.waitForFunction(() => !document.querySelector('#btn-boot-2vm').disabled);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}
check().catch(error => { console.error(error); process.exitCode = 1; });
