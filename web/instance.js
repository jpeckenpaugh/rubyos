// One independent RubyOS instance of the web hypervisor: its own worker and
// WebAssembly memory, HostLink screen/input, canvas, sound card connection,
// network router and namespaced disk.
import { createScreen } from './desktop.js?v=0.3.1b';
import { connectSound } from './sound.js?v=0.3.1b';
import { createDisk } from './disk.js?v=0.3.1b';
import { connectNetwork } from './net.js?v=0.3.1b';

export const VIEWPORTS = {
  desktop: { name: 'Desktop', width: 1280, height: 720 },
  tablet: { name: 'Tablet', width: 768, height: 1024 },
  mobile: { name: 'Mobile', width: 360, height: 480 },
};

const TIMER_MS = 10; // a hundred times a second, as kernel.c delivers SIGALRM on the PC

export function supported() {
  return typeof WebAssembly.Suspending === 'function' && Boolean(self.crossOriginIsolated);
}

export function requestedWasm() {
  const value = new URLSearchParams(location.search).get('wasm');
  if (value === '64-2g') return '64';
  return ['64', '64-1g', '64-512', '32'].includes(value) ? value : '64';
}

function workerUrl(wasm) {
  const params = new URLSearchParams(location.search);
  params.set('v', '0.3.1b');
  params.set('wasm', wasm);
  return `kernel-worker.js?${params.toString()}`;
}

// options:
//   canvas, statusEl, logEl (per-instance <pre>), resetDisk (bool),
//   onLog(line, view), onState(state, text, view), onFocus(view), onDesktopUp(view)
export function createInstance(view, options) {
  const spec = VIEWPORTS[view];
  const width = spec.width;
  const height = spec.height;
  const resetDisk = Boolean(options.resetDisk);
  const logEl = options.logEl ?? null;
  const canvas = options.canvas;

  let worker = null;
  let workerToken = 0;
  let memory = null; // the kernel's WebAssembly.Memory
  let screenAddress = 0;
  let wake = 0;
  let timer = 0;
  let signal = 0;
  let timerId = null;
  let sound = null;
  let network = null;
  let destroyed = false;
  let state = 'booting';
  let launchTimerId = null;
  let launchStarted = false;

  const disk = createDisk(view);

  // Scenarios launch an app inside this instance through RubyOS's share-link
  // address (apps/share_link.rb), without putting ?app= on the shared page URL.
  function launchAddress(appName) {
    if (!appName) return null;
    const url = new URL(location.href);
    url.searchParams.set('app', appName);
    return url.href;
  }

  function appendLog(line) {
    const text = `${line}\n`;
    if (logEl) logEl.textContent += text;
    options.onLog?.(line, view);
    if (options.autoStart && !launchStarted && options.launchApp
        && line.includes(`share: the link opens ${options.launchApp}`)) {
      launchStarted = true;
      // The game is on its Start screen; press Enter to pass it.
      launchTimerId = setTimeout(() => {
        launchTimerId = null;
        if (!destroyed && screen.isDesktopUp()) screen.pressEnter();
      }, 400);
    }
  }

  const screen = createScreen({
    canvas,
    status: options.statusEl ?? null,
    width,
    height,
    manageStage: false,
    bindGlobal: false,
    initialAddress: options.launchAddress || launchAddress(options.launchApp),
    onFocus: () => options.onFocus?.(view),
    onStatus: (text) => handleStatus(text),
  });

  function handleStatus(text) {
    const message = text || '';
    if (message.startsWith('The kernel stopped') || message.startsWith('This browser lacks')) {
      state = 'error';
    } else if (screen.isDesktopUp()) {
      state = 'ready';
    } else {
      state = 'booting';
    }
    options.onState?.(state, message, view);
  }

  // The kernel's thread cannot be interrupted. Its safe points look at these two cells, and that
  // is how the scheduler takes the CPU from an interpreted program, and how Ctrl+C reaches it.
  function raiseTimer() {
    if (destroyed || !memory) return;
    const cells = new Int32Array(memory.buffer);
    Atomics.store(cells, timer / 4, 1);
    Atomics.store(cells, signal / 4, 1);
  }

  function showDownload({ received, total }) {
    if (memory || destroyed) return; // the kernel is already running
    const megabytes = (bytes) => (bytes / 1048576).toFixed(1);
    const progress = total ? `${Math.round((received / total) * 100)} %` : `${megabytes(received)} MB`;
    screen.showStatus(`Downloading the RubyOS kernel: ${progress}`);
  }

  // ?disk=new starts on a blank disk for each selected instance, which the
  // kernel formats: that instance's stored files are erased.
  async function storedDisk() {
    if (!resetDisk) return disk.load();
    await disk.erase().catch(() => {});
    return null;
  }

  function launchWorker(wasm, diskImage, fallbackAvailable) {
    if (destroyed) return;
    const token = ++workerToken;
    const current = new Worker(workerUrl(wasm));
    worker = current;
    const fallbackTo32 = (reason) => {
      if (destroyed || token !== workerToken) return;
      current.terminate();
      if (worker === current) worker = null;
      appendLog(`The 64-bit RubyOS kernel could not start (${reason}); falling back to the low-memory wasm32 build.`);
      screen.showStatus('Starting the low-memory RubyOS kernel…');
      launchWorker('32', diskImage, false);
    };
    current.onmessage = async ({ data }) => {
      if (destroyed || token !== workerToken) return;
      if (data.log !== undefined) {
        appendLog(data.log);
        if (!memory && /\((?:RangeError|RuntimeError|TypeError|NameError|NoMethodError|ArgumentError|LoadError|SystemStackError)\)/.test(data.log)) {
          if (fallbackAvailable) {
            fallbackTo32(data.log);
            return;
          }
          screen.showStatus(`The kernel stopped: ${data.log}`);
        }
      } else if (data.download) {
        showDownload(data.download);
      } else if (data.screen !== undefined) {
        ({ memory, screen: screenAddress, wake, timer, signal } = data);
        sound = connectSound(memory, data.sound);
        disk.connect(memory, data.disk, (error) => {
          appendLog(`The browser does not store the ${spec.name} disk (${error}): files are lost when the page closes.`);
        });
        network = connectNetwork(memory, data.net, (line) => appendLog(line));
        timerId = setInterval(raiseTimer, TIMER_MS);
      } else if (data.reboot) {
        // the kernel has written its files and flushed the disk: keep that before the page goes
        screen.showStatus('Restarting…');
        await disk.save().catch(() => {});
        if (!destroyed) location.reload();
      } else if (data.error) {
        if (data.fallback && fallbackAvailable && !memory) {
          fallbackTo32(data.error);
          return;
        }
        screen.showStatus(`The kernel stopped: ${data.error}`);
      }
    };
    current.onerror = (event) => {
      if (destroyed || token !== workerToken) return;
      if (fallbackAvailable && !memory) {
        fallbackTo32(event.message || 'worker failed to load');
        return;
      }
      screen.showStatus(`The kernel stopped: ${event.message} (${event.filename}:${event.lineno})`);
    };

    // Keep the page's disk image intact when a failed wasm64 attempt may need
    // to hand it to the wasm32 fallback. The successful/fallback transfer
    // detaches it only after no retry remains.
    current.postMessage({ disk: diskImage, width, height }, diskImage && !fallbackAvailable ? [diskImage] : []);
  }

  async function start() {
    if (!supported()) {
      screen.showStatus('This browser lacks JSPI or cross-origin isolation. Try a current Chrome or Firefox, '
        + 'or the slower emulated version linked below.');
      return;
    }
    screen.showStatus('Downloading the RubyOS kernel…');

    screen.connect({
      buffer: () => memory && memory.buffer,
      locate: () => (screenAddress / 4) + (width * height),
      notify: (words) => {
        const cell = new Int32Array(words.buffer, wake, 1);
        Atomics.store(cell, 0, 1);
        Atomics.notify(cell, 0);
      },
    });

    const diskImage = await storedDisk();
    if (destroyed) return;
    const wasm = requestedWasm();
    launchWorker(wasm, diskImage, wasm !== '32');
  }

  start().catch((error) => {
    if (!destroyed) screen.showStatus(`The kernel stopped: ${error.message ?? error}`);
  });

  return {
    view,
    spec,
    width,
    height,
    canvas,
    isDesktopUp: () => screen.isDesktopUp(),
    state: () => state,
    pressKey: (name) => screen.pressKey(name),
    clickAt: (x, y, clicks = 1) => screen.clickAt(x, y, clicks),
    focus: () => canvas.focus({ preventScroll: true }),
    paste: (text) => screen.pasteText(text),
    notice: (text, ms) => screen.notice(text, ms),
    requestFullscreen: () => screen.requestFullscreen(),
    tellAddress: () => screen.tellAddress(),
    soundLevel: () => (sound ? sound.level() : 0),
    log: (line) => appendLog(line),
    async destroy() {
      if (destroyed) return;
      destroyed = true;
      if (timerId) clearInterval(timerId);
      timerId = null;
      if (launchTimerId) clearTimeout(launchTimerId);
      launchTimerId = null;
      screen.destroy();
      if (sound) sound.destroy();
      if (network) network.destroy();
      workerToken += 1;
      if (worker) worker.terminate();
      await disk.finish().catch(() => {});
    },
  };
}
