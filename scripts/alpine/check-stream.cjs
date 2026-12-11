// Optional pre-deploy browser smoke test. Serve the staged docs/ directory
// over localhost, install playwright-core and Google Chrome, then run:
// node scripts/alpine/check-stream.cjs http://localhost:8000/
// PLAYWRIGHT_MODULE may point to an existing installation instead.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright-core');
const assert = require('node:assert/strict');

async function check() {
  const url = new URL('stream-sim.html', process.argv[2]);
  const browser = await chromium.launch({ channel: 'chrome', args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream'] });
  try {
    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(url.href);
    await page.click('#btn-boot-2vm');
    const playing = () => {
      const v = document.querySelector('#live-video');
      return v && !v.error && v.videoWidth > 0 && v.currentTime > 0.2;
    };
    await page.waitForFunction(playing, null, { timeout: 45000 });
    if (await page.locator('#cv-webgpu').isVisible()) {
      await page.click('#btn-webgpu-fx');
      assert.ok(await page.locator('#live-video').isVisible());
      await page.click('#btn-webgpu-fx');
      assert.ok(await page.locator('#cv-webgpu').isVisible());
      console.log('WebGPU output toggled');
    }
    await page.click('#btn-src-cam');
    await page.waitForFunction(() => document.querySelector('#src-video').srcObject?.getVideoTracks().some(t => t.readyState === 'live'));
    const track = await page.evaluateHandle(() => document.querySelector('#src-video').srcObject.getVideoTracks()[0]);
    await page.click('#btn-src-studio');
    await page.waitForFunction(t => t.readyState === 'ended', track);
    // Use a short locally generated clip: no real camera or media fixture needed.
    const clip = await page.evaluate(async () => {
      const canvas = document.createElement('canvas');
      canvas.width = canvas.height = 32;
      const ctx = canvas.getContext('2d');
      const stream = canvas.captureStream(10);
      const recorder = new MediaRecorder(stream, { mimeType: 'video/webm;codecs=vp8' });
      const chunks = [];
      recorder.ondataavailable = e => chunks.push(e.data);
      const done = new Promise(resolve => { recorder.onstop = resolve; });
      recorder.start();
      for (const color of ['red', 'green', 'blue']) {
        ctx.fillStyle = color; ctx.fillRect(0, 0, 32, 32);
        await new Promise(resolve => setTimeout(resolve, 160));
      }
      recorder.stop(); await done;
      stream.getTracks().forEach(t => t.stop());
      return Array.from(new Uint8Array(await new Blob(chunks).arrayBuffer()));
    });
    await page.setInputFiles('#video-file-input', { name: 'test.webm', mimeType: 'video/webm', buffer: Buffer.from(clip) });
    await page.waitForFunction(() => document.querySelector('#src-video').videoWidth === 32);
    await page.click('#btn-src-studio');
    await page.click('[data-tab="tab-stats"]');
    await page.waitForFunction(() => Number(document.querySelector('#kpi-rx').textContent) > 0
      && document.querySelector('#sql-table tbody tr'), null, { timeout: 60000 });
    console.log('TX:', await page.locator('#kpi-tx').textContent(),
      'RX:', await page.locator('#kpi-rx').textContent(), await page.locator('#sql-table').innerText());
    for (const preset of await page.locator('.sql-preset').all()) {
      await preset.click();
      assert.equal(await page.locator('#sql-editor').inputValue(), await preset.getAttribute('data-sql'));
      assert.doesNotMatch(await page.locator('#sql-table').innerText(), /ERROR:/i);
    }
    await page.fill('#sql-editor', 'SELECT * FROM no_such_table');
    await page.click('#btn-run-sql');
    await page.waitForFunction(() => document.querySelector('#sql-table').textContent.includes('no_such_table'));
    await page.fill('#sql-editor', 'SELECT COUNT(*) AS packet_count FROM packets');
    await page.click('#btn-run-sql');
    await page.waitForFunction(() => document.querySelector('#sql-table th')?.textContent === 'packet_count'
      && Number(document.querySelector('#sql-table td')?.textContent) > 0);
    // In TCP/MSE mode, packet loss triggers TCP retransmission (no JPEG fallback).
    await page.click('[data-tab="tab-live"]');
    await page.locator('#sl-loss').fill('40');
    await page.waitForFunction(() => document.querySelector('#b-codec').textContent.includes('TCP/MSE')
      && document.querySelector('#player-meta').textContent.includes('再送:'), null, { timeout: 30000 });
    await page.click('[data-tab="tab-stats"]');
    await page.fill('#sql-editor', "SELECT COUNT(*) AS drops FROM packets WHERE mode = 'mse_tcp' AND dropped = 1");
    await page.click('#btn-run-sql');
    await page.waitForFunction(() => Number(document.querySelector('#sql-table td')?.textContent) > 0, null, { timeout: 30000 });

    // Switch live to UDP / WebCodecs mode (WebRTC-style GOP + PLI recovery).
    await page.click('[data-tab="tab-live"]');
    await page.locator('#sl-loss').fill('0');
    await page.click('#btn-proto-udp');
    await page.waitForFunction(() => {
      const c = document.querySelector('#cv-fallback');
      const shown = c.checkVisibility() || document.querySelector('#cv-webgpu').checkVisibility();
      return document.querySelector('#b-codec').textContent.includes('UDP/WebCodecs')
        && shown
        && c.getContext('2d').getImageData(0, 0, 16, 16).data.some((v, i) => i % 4 !== 3 && v > 0);
    }, null, { timeout: 45000 });
    await page.click('[data-tab="tab-stats"]');
    await page.fill('#sql-editor', "SELECT COUNT(*) AS frames FROM packets WHERE mode = 'webcodecs_udp' AND dropped = 0");
    await page.click('#btn-run-sql');
    await page.waitForFunction(() => Number(document.querySelector('#sql-table td')?.textContent) > 0, null, { timeout: 30000 });
    console.log('UDP/WebCodecs received and decoded frames');
    await page.click('#btn-stop-2vm');
    await page.waitForFunction(() => !document.querySelector('#btn-boot-2vm').disabled);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}
check().catch(error => { console.error(error); process.exitCode = 1; });
