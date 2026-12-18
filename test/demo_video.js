// Records a ~30 second tour of the browser hypervisor in headless Chromium:
//   node test/demo_video.js [SITE] [OUTPUT]
// SITE defaults to _site (or DEMO_SITE/SITE); OUTPUT defaults to demo.webm
// (or DEMO_VIDEO_OUT/DEMO_OUTPUT/OUTPUT_PATH). The video is saved as WebM;
// the CI workflow transcodes it to demo.mp4 with ffmpeg.
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

function resolveOptions() {
  const positional = process.argv.slice(2);
  const envOutput = process.env.DEMO_VIDEO_OUT
    || process.env.DEMO_VIDEO_OUTPUT
    || process.env.DEMO_OUTPUT
    || process.env.OUTPUT_PATH;
  const envSite = process.env.DEMO_SITE || process.env.SITE;
  let site = envSite || null;
  let output = envOutput || null;

  if (positional.length >= 2) {
    site = site || positional[0];
    output = output || positional[1];
  } else if (positional.length === 1) {
    const only = positional[0];
    if (/\.(webm|mp4)$/i.test(only)) output = output || only;
    else site = site || only;
  }

  return {
    site: site || '_site',
    output: output || 'demo.webm',
    port: Number(process.env.DEMO_PORT || 8938),
  };
}

const { site: SITE, output: OUTPUT, port: PORT } = resolveOptions();
const PAGE = `http://127.0.0.1:${PORT}/`;
const WARM_URL = `${PAGE}?wasm=32&views=desktop`;
const DEMO_URL = `${PAGE}?wasm=32`;
const READY_TIMEOUT_MS = 90000;

const SINGLE_STEPS = [
  { views: 'mobile', holdMs: 3000 },
  { views: 'tablet', holdMs: 3000 },
  { views: 'desktop', holdMs: 3000 },
];

const SCENARIO_STEPS = [
  {
    id: 'gamer',
    name: 'Gamer',
    holdMs: 6000,
    logs: [
      'share: the link opens Byte-Y-Mice',
      'share: the link opens Chess',
      'share: the link opens Checkers',
    ],
  },
  {
    id: 'qa',
    name: 'QA & Debug',
    holdMs: 5000,
    logs: [
      'share: the link opens X-ray',
      'share: the link opens Checkers',
      'share: opened ',
    ],
  },
  {
    id: 'math',
    name: 'Math Homework',
    holdMs: 4000,
    logs: [
      'share: the link opens Notes',
      'share: the link opens Calculator',
    ],
  },
];

function waitForServer(url, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs;
  return new Promise((resolve, reject) => {
    const attempt = async () => {
      try {
        const response = await fetch(url);
        if (response.ok) { resolve(); return; }
      } catch { /* server is still starting */ }
      if (Date.now() >= deadline) {
        reject(new Error(`web/serve.py did not answer at ${url}`));
        return;
      }
      setTimeout(attempt, 150);
    };
    attempt();
  });
}

// Store every GET response in memory so the recorded session reuses the
// warmed ?wasm=32 build instead of downloading and recording boot loads.
async function installResponseCache(context, cache) {
  await context.route('**/*', async (route) => {
    const request = route.request();
    if (request.method() !== 'GET') {
      await route.continue();
      return;
    }
    try {
      const response = await route.fetch();
      const body = await response.body();
      const headers = { ...response.headers() };
      delete headers['content-encoding'];
      delete headers['content-length'];
      cache.set(request.url(), { status: response.status(), headers, body });
      await route.fulfill({ status: response.status(), headers, body });
    } catch {
      await route.continue().catch(() => {});
    }
  });
}

async function useResponseCache(context, cache) {
  if (!cache.size) return;
  await context.route('**/*', async (route) => {
    const request = route.request();
    if (request.method() !== 'GET') {
      await route.continue();
      return;
    }
    const hit = cache.get(request.url());
    if (hit) {
      await route.fulfill(hit);
      return;
    }
    await route.continue();
  });
}

async function waitForReady(page) {
  await page.waitForFunction(() => {
    const frames = [...document.querySelectorAll('.instance-frame')];
    const states = [...document.querySelectorAll('.frame-state')];
    if (!frames.length || states.length !== frames.length) return false;
    if (states.some((state) => state.textContent.trim() !== 'Ready')) return false;
    const snapshot = window.RubyOSHost?.getSnapshot?.();
    return Boolean(snapshot
      && snapshot.phase === 'ready'
      && snapshot.devices.length === frames.length
      && snapshot.devices.every((device) => device.state === 'ready'));
  }, null, { timeout: READY_TIMEOUT_MS });
}

async function waitForLogs(page, lines) {
  await page.waitForFunction((wanted) => {
    const log = document.getElementById('log')?.textContent || '';
    return wanted.every((line) => log.includes(line));
  }, lines, { timeout: READY_TIMEOUT_MS });
}

async function openChooser(page) {
  const chooser = page.locator('#chooser');
  if (!(await chooser.isVisible())) {
    await page.click('#experiences');
  }
  await page.waitForSelector('#chooser:not([hidden])');
}

async function runDemo(page, cache) {
  await page.goto(DEMO_URL, { waitUntil: 'domcontentloaded' });

  // The initial overlay offers the chooser.
  await page.waitForSelector('#about:not([hidden])');
  await page.click('#about-choose');
  await page.waitForSelector('#chooser:not([hidden])');

  for (const step of SINGLE_STEPS) {
    await openChooser(page);
    await page.click(`#chooser [data-views="${step.views}"]`);
    await waitForReady(page);
    await page.waitForTimeout(step.holdMs);
  }

  for (const step of SCENARIO_STEPS) {
    await openChooser(page);
    await page.click(`#chooser [data-scenario="${step.id}"]`);
    await waitForReady(page);
    await waitForLogs(page, step.logs);
    await page.waitForTimeout(step.holdMs);
  }
}

async function run() {
  const outPath = path.resolve(OUTPUT);
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  const recordDir = fs.mkdtempSync(path.join(os.tmpdir(), 'rubyos-demo-'));
  const cache = new Map();
  const server = spawn('python3', [
    path.join(__dirname, '..', 'web', 'serve.py'), SITE, String(PORT),
  ], { stdio: 'ignore' });

  let browser = null;
  let video = null;
  let failure = null;
  let serverExited = false;
  server.on('exit', () => { serverExited = true; });

  try {
    await waitForServer(PAGE);
    browser = await chromium.launch();

    // 1. Warm the ?wasm=32 cache before recording begins.
    const warmContext = await browser.newContext({
      viewport: { width: 1280, height: 720 },
    });
    await installResponseCache(warmContext, cache);
    const warmPage = await warmContext.newPage();
    await warmPage.goto(WARM_URL, { waitUntil: 'domcontentloaded' });
    await waitForReady(warmPage);
    await warmContext.close();

    // 2. Start recording at 1280x720.
    const context = await browser.newContext({
      viewport: { width: 1280, height: 720 },
      recordVideo: {
        dir: recordDir,
        size: { width: 1280, height: 720 },
      },
    });
    await useResponseCache(context, cache);
    const page = await context.newPage();
    const pageErrors = [];
    page.on('pageerror', (error) => pageErrors.push(error));
    video = page.video();

    try {
      await runDemo(page, cache);
      if (pageErrors.length) {
        throw new Error(`page error: ${pageErrors[0].message || pageErrors[0]}`);
      }
    } finally {
      await context.close();
    }
    await browser.close();
    browser = null;

    await video.saveAs(outPath);
    video = null;
  } catch (error) {
    failure = error;
  } finally {
    if (browser) await browser.close().catch(() => {});
    if (!serverExited) server.kill();
    if (failure && video) await video.saveAs(outPath).catch(() => {});
    fs.rmSync(recordDir, { recursive: true, force: true });
  }

  if (failure) throw failure;
  console.log(`Saved demo video to ${outPath}`);
}

run().catch((error) => {
  console.error(`FAILED: ${error.message || error}`);
  process.exit(1);
});
