// Boots the WebAssembly port in a headless browser and uses it a little:
//   node test/browser_smoke.js SITE   (SITE: what wasm/build.sh or web/assemble.sh made)
// The desktop has to come up, the network has to get its address from the
// page, Paint's fill tool has to fill and return, the Ruby prompt has to
// answer, and a file has to survive a reload. What happens inside is read from
// the kernel's log, which the page shows: Serial.log writes there.
const { spawn } = require('node:child_process');
const path = require('node:path');
const { chromium } = require('playwright');

const SITE = process.argv[2];
const PORT = 8937;
const PAGE = `http://127.0.0.1:${PORT}/`;
const URL = `${PAGE}?disk=new&views=desktop`;
// the old single-view alias still has to work, including reading the desktop disk
const RELOAD_URL = `${PAGE}?viewport=desktop`;
const TERMINAL_ICON = [66, 46]; // on the 1280x720 screen
const PAINT_ICON = [170, 46];
const PAINT_FILL_TOOL = [416, 317];
const PAINT_PAPER = [768, 305];
const WAIT_MS = 60000;

async function desktopUp(page) {
  await page.waitForFunction(() => window.rubyosDesktopUp && window.rubyosDesktopUp(), null, { timeout: WAIT_MS });
  await page.waitForTimeout(500);
}

// where a point of the 1280x720 screen is on the page
async function onPage(page, [x, y]) {
  const box = await page.locator('#screen').boundingBox();
  return [box.x + ((x * box.width) / 1280), box.y + ((y * box.height) / 720)];
}

async function openPrompt(page) {
  await page.mouse.dblclick(...await onPage(page, TERMINAL_ICON));
  await page.waitForTimeout(700);
  await page.keyboard.type('irb\n', { delay: 20 });
}

// the brightness (0..765) of a point of the screen
function brightness(page, [x, y]) {
  return page.evaluate(([left, top]) => {
    const [red, green, blue] = document.getElementById('screen').getContext('2d').getImageData(left, top, 1, 1).data;
    return red + green + blue;
  }, [x, y]);
}

// Fills the white paper with the dark first color. This once froze the whole
// desktop: the fill worked on a copy of the picture and never ended.
async function fillInPaint(page) {
  await page.mouse.dblclick(...await onPage(page, PAINT_ICON));
  await page.waitForTimeout(1000);
  if (await brightness(page, PAINT_PAPER) < 700) throw new Error('Paint did not open with white paper');
  await page.mouse.click(...await onPage(page, PAINT_FILL_TOOL));
  await page.waitForTimeout(300);
  await page.mouse.click(...await onPage(page, PAINT_PAPER));
  await page.waitForFunction(([left, top]) => {
    const [red, green, blue] = document.getElementById('screen').getContext('2d').getImageData(left, top, 1, 1).data;
    return red + green + blue < 150;
  }, PAINT_PAPER, { timeout: WAIT_MS });
  console.log('ok: Paint filled the paper');
}

async function logged(page, text) {
  await page.waitForFunction((wanted) => document.getElementById('log').textContent.includes(wanted), text,
    { timeout: WAIT_MS });
  console.log(`ok: ${text}`);
}

async function chooser(page) {
  await page.goto(PAGE);
  await page.waitForSelector('#about:not([hidden])');
  const about = await page.locator('#about').textContent();
  if (!about.includes('What is different from the PC') || !about.includes('RubyOS in QEMU Wasm')) {
    throw new Error('the initial overlay lacks the explanatory text');
  }
  await page.click('#about-choose');
  await page.waitForSelector('#chooser:not([hidden])');
  const options = page.locator('#chooser [data-views]');
  if (await options.count() !== 7) throw new Error('the chooser does not offer exactly 7 experiences');
  const labels = (await options.allTextContents()).join(' ');
  for (const label of ['360 × 480', '768 × 1024', '1280 × 720']) {
    if (!labels.includes(label)) throw new Error(`the chooser does not show ${label}`);
  }
  const scenarios = page.locator('#chooser [data-scenario]');
  if (await scenarios.count() !== 3) throw new Error('the chooser does not offer exactly 3 scenarios');
  const scenarioLabels = (await scenarios.allTextContents()).join(' ');
  for (const label of ['Gamer', 'QA & Debug', 'Math Homework']) {
    if (!scenarioLabels.includes(label)) throw new Error(`the chooser does not show the ${label} scenario`);
  }
  const chooserBuild = page.locator('#chooser-wasm-build');
  if (await chooserBuild.count() !== 1 || await chooserBuild.locator('option').count() !== 4) {
    throw new Error('the chooser does not offer the 4 wasm build profiles');
  }
  await chooserBuild.selectOption('32');
  const buildState = await page.evaluate(() => ({
    wasm: new URLSearchParams(location.search).get('wasm'),
    topbar: document.getElementById('wasm-build').value,
  }));
  if (buildState.wasm !== '32' || buildState.topbar !== '32') {
    throw new Error(`the chooser build profile did not update the page: ${JSON.stringify(buildState)}`);
  }
  console.log('ok: explanatory overlay, 7-option chooser, 3 scenarios and wasm build profile');
}

async function run() {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1340, height: 900 } });
  page.on('pageerror', (error) => { throw error; });

  await chooser(page);
  await page.goto(URL);
  await desktopUp(page);
  const bridge = await page.evaluate(() => {
    const host = window.RubyOSHost;
    if (!host) return null;
    const snapshot = host.getSnapshot();
    return {
      version: host.version,
      frozen: Object.isFrozen(host),
      phase: snapshot.phase,
      views: snapshot.views,
      device: snapshot.devices[0] || null,
      scenarios: snapshot.scenarios.map((scenario) => scenario.id),
      bridgeReady: host.getEvents(500).some((event) => event.type === 'bridge:ready'),
    };
  });
  if (!bridge || bridge.version !== 1 || !bridge.frozen || !bridge.bridgeReady
      || bridge.phase !== 'ready' || bridge.views.join(',') !== 'desktop'
      || bridge.device?.state !== 'ready' || bridge.device?.canvasSelector !== '#screen'
      || bridge.scenarios.join(',') !== 'gamer,qa,math') {
    throw new Error(`host bridge snapshot is wrong: ${JSON.stringify(bridge)}`);
  }
  console.log('ok: host bridge ready with a complete snapshot');
  await logged(page, 'New disk formatted');
  await logged(page, 'net: address 10.0.2.15');
  await fillInPaint(page);
  await openPrompt(page);
  await page.keyboard.type('Serial.log("six times seven is #{6 * 7}")\n', { delay: 20 });
  await logged(page, 'six times seven is 42');
  await page.keyboard.type('files["smoke.txt"] = "kept"\n', { delay: 20 });
  await page.waitForTimeout(2000); // the disk task writes it, the page stores the disk

  await page.goto(RELOAD_URL);
  await desktopUp(page);
  await logged(page, 'On disk');
  await openPrompt(page);
  await page.keyboard.type('Serial.log("smoke.txt was #{files["smoke.txt"]}")\n', { delay: 20 });
  await logged(page, 'smoke.txt was kept');
  await browser.close();
}

const server = spawn('python3', [path.join(__dirname, '..', 'web', 'serve.py'), SITE, String(PORT)], { stdio: 'ignore' });
setTimeout(() => run().then(() => server.kill(), (error) => {
  server.kill();
  console.error(`FAILED: ${error.message}`);
  process.exit(1);
}), 1000);
