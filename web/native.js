// The web hypervisor shell: the explanatory overlay, the 7-option chooser,
// and a dashboard of 1 to 3 independent RubyOS instances fitted to the host
// viewport. Each instance lives in its own worker, memory, canvas and
// input/screen connection (see instance.js).
import { createInstance, requestedWasm, VIEWPORTS } from './instance.js?v=0.3.1b';
import { createScenarioDriver, scenarioCanDrive } from './driver.js?v=0.3.1b';
import {
  WIRE_LIST_URL,
  buildWireUrl,
  generateWireId,
  getPageSyncConfig,
  parseSyncConfig,
  sanitizeWireId,
  startHostSync,
} from './sync.js?v=0.3.1b';

const ORDER = ['desktop', 'tablet', 'mobile'];
const ROW_ORDER = ['mobile', 'desktop', 'tablet'];
const HEADER = 32; // .frame-header height, also used by the fit calculation
const GAP = 12;
const PADDING = 12;

const SCENARIOS = {
  gamer: {
    name: 'Gamer',
    description: 'Checkers on Mobile · Byte-Y-Mice on Desktop · Chess on Tablet',
    views: ['desktop', 'tablet', 'mobile'],
    apps: { desktop: 'Byte-Y-Mice', tablet: 'Chess', mobile: 'Checkers' },
    autoStart: true,
    canDrive: true,
  },
  qa: {
    name: 'QA & Debug',
    description: 'checkers.rb in Code · X-ray map on Tablet · Checkers on Mobile',
    views: ['desktop', 'tablet', 'mobile'],
    apps: { desktop: 'Code', tablet: 'X-ray', mobile: 'Checkers' },
    sources: { desktop: { url: 'scenarios/checkers.rb', name: 'checkers.rb' } },
    xray: { tablet: 'Checkers' },
    autoStart: ['mobile'],
    canDrive: false,
  },
  math: {
    name: 'Math Homework',
    description: 'Notes on Desktop · Calculator on Mobile',
    views: ['desktop', 'mobile'],
    apps: { desktop: 'Notes', mobile: 'Calculator' },
    autoStart: false,
    canDrive: false,
  },
};

const workspace = document.getElementById('workspace');
const dashboard = document.getElementById('dashboard');
const about = document.getElementById('about');
const aboutClose = document.getElementById('about-close');
const aboutChoose = document.getElementById('about-choose');
const chooser = document.getElementById('chooser');
const globalLog = document.getElementById('log');
const instanceLogs = document.getElementById('instance-logs');
const focusName = document.getElementById('focus-name');
const wasmBuildSelect = document.getElementById('wasm-build');
const chooserWasmBuildSelect = document.getElementById('chooser-wasm-build');
const wireButton = document.getElementById('wire');
const wirePopover = document.getElementById('wire-popover');
const wireClose = document.getElementById('wire-close');
const wireTabHost = document.getElementById('wire-tab-host');
const wireTabBrowse = document.getElementById('wire-tab-browse');
const wireHostPanel = document.getElementById('wire-host-panel');
const wireBrowsePanel = document.getElementById('wire-browse-panel');
const wireIdInput = document.getElementById('wire-id');
const wirePublicInput = document.getElementById('wire-public');
const wireTransmit = document.getElementById('wire-transmit');
const wireHostActive = document.getElementById('wire-host-active');
const wireViewerUrl = document.getElementById('wire-viewer-url');
const wireCopy = document.getElementById('wire-copy');
const wireHostStatus = document.getElementById('wire-host-status');
const wireRefresh = document.getElementById('wire-refresh');
const wireBrowseStatus = document.getElementById('wire-browse-status');
const wireListEl = document.getElementById('wire-list');

const frames = new Map();
let active = [];
let currentViews = [];
let focusedView = null;
let currentLayoutMode = null;
let generation = 0;
let teardownChain = Promise.resolve();
let resizeQueued = false;

// --- host bridge for the edge-injected INDEX ---------------------------------

const BRIDGE_VERSION = 1;
const BRIDGE_EVENT_LIMIT = 512;
const bridgeEvents = [];
const bridgeSubscribers = new Set();
let bridgeSeq = 0;
let bridgePhase = 'idle';
let activeScenarioId = null;
let activeScenarioSpec = null;
let currentDriveRequested = false;
let scenarioDriver = null;
const deviceStates = new Map();
const deviceApps = new Map();
const logsByView = new Map();
const appOpenAnnounced = new Set();

function canvasSelector(view) {
  return view === 'desktop' ? '#screen' : `#screen-${view}`;
}

function scenarioSnapshotList() {
  return Object.keys(SCENARIOS).map((id) => {
    const scenario = SCENARIOS[id];
    return Object.freeze({
      id,
      name: scenario.name,
      description: scenario.description,
      views: Object.freeze([...scenario.views]),
      apps: Object.freeze({ ...scenario.apps }),
      canDrive: Boolean(scenario.canDrive || scenarioCanDrive(id)),
    });
  });
}

function emitBridgeEvent(type, payload = {}) {
  try {
    const envelope = Object.freeze({
      v: BRIDGE_VERSION,
      type: String(type),
      seq: ++bridgeSeq,
      time: Date.now(),
      payload: payload && typeof payload === 'object' ? payload : { value: payload },
    });
    bridgeEvents.push(envelope);
    if (bridgeEvents.length > BRIDGE_EVENT_LIMIT) {
      bridgeEvents.splice(0, bridgeEvents.length - BRIDGE_EVENT_LIMIT);
    }
    for (const subscriber of [...bridgeSubscribers]) {
      try { subscriber(envelope); } catch { /* fail open */ }
    }
    try {
      window.dispatchEvent(new CustomEvent('rubyos:event', { detail: envelope }));
    } catch { /* fail open */ }
    return envelope;
  } catch {
    return null;
  }
}

function driverState() {
  try {
    return scenarioDriver ? scenarioDriver.getState() : null;
  } catch {
    return null;
  }
}

function buildSnapshot() {
  try {
    const driverInfo = driverState();
    const scenarioSpec = activeScenarioId ? SCENARIOS[activeScenarioId] : null;
    const views = [...currentViews];
    const devices = views.map((view) => {
      const instance = active.find((candidate) => candidate.view === view);
      const spec = VIEWPORTS[view];
      let state = deviceStates.get(view) || 'booting';
      try {
        const live = instance?.state?.();
        if (live) state = live;
      } catch { /* fail open */ }
      if (!['booting', 'ready', 'error'].includes(state)) state = 'booting';
      return {
        view,
        name: spec?.name ?? view,
        width: instance?.width ?? spec?.width ?? 0,
        height: instance?.height ?? spec?.height ?? 0,
        state,
        app: deviceApps.get(view) ?? scenarioSpec?.apps?.[view] ?? null,
        canvasSelector: canvasSelector(view),
      };
    });
    return {
      version: BRIDGE_VERSION,
      ready: true,
      phase: bridgePhase,
      scenarioId: activeScenarioId,
      scenarioName: scenarioSpec?.name ?? null,
      views,
      focusedView,
      devices,
      scenarios: scenarioSnapshotList(),
      stepIndex: driverInfo?.stepIndex ?? 0,
      stepCount: driverInfo?.stepCount ?? 0,
      stepLabel: driverInfo?.stepLabel ?? '',
      paused: Boolean(driverInfo?.paused),
    };
  } catch {
    return {
      version: BRIDGE_VERSION,
      ready: false,
      phase: 'failed',
      scenarioId: null,
      scenarioName: null,
      views: [],
      focusedView: null,
      devices: [],
      scenarios: scenarioSnapshotList(),
      stepIndex: 0,
      stepCount: 0,
      stepLabel: '',
      paused: false,
    };
  }
}

function stopScenarioDriver(reason = 'stopped') {
  const current = scenarioDriver;
  if (!current) return false;
  try { current.stop(reason); } catch { /* fail open */ }
  scenarioDriver = null;
  return true;
}

function attachScenarioDriver(scenarioId, scenarioSpec) {
  if (!scenarioId || !scenarioSpec || !scenarioCanDrive(scenarioId)) return null;
  const driver = createScenarioDriver({
    scenarioId,
    scenario: scenarioSpec,
    emit: (type, payload) => emitBridgeEvent(type, payload),
    onPhase: (phase) => { bridgePhase = phase; },
    pressKey: (view, key) => {
      const instance = active.find((candidate) => candidate.view === view);
      return instance ? instance.pressKey(key) : false;
    },
    isDeviceReady: (view) => {
      const instance = active.find((candidate) => candidate.view === view);
      if (!instance) return false;
      try {
        return Boolean(instance.isDesktopUp?.() && (instance.state?.() === 'ready' || deviceStates.get(view) === 'ready'));
      } catch {
        return false;
      }
    },
    getLog: (view) => logsByView.get(view) || '',
  });
  scenarioDriver = driver;
  driver.start();
  return driver;
}

function phaseWhenReady() {
  if (scenarioDriver || bridgePhase !== 'booting') return;
  if (!active.length) return;
  const ready = active.every((instance) => {
    try {
      return instance.isDesktopUp?.() && instance.state?.() === 'ready';
    } catch {
      return false;
    }
  });
  if (ready) bridgePhase = 'ready';
}

function handleInstanceState(view, state) {
  const previous = deviceStates.get(view);
  deviceStates.set(view, state);
  if (state === 'ready' && previous !== 'ready') {
    emitBridgeEvent('device:ready', {
      scenarioId: activeScenarioId,
      view,
      name: VIEWPORTS[view]?.name ?? view,
      app: deviceApps.get(view) ?? null,
      width: VIEWPORTS[view]?.width ?? 0,
      height: VIEWPORTS[view]?.height ?? 0,
      canvasSelector: canvasSelector(view),
    });
  }
  if (state === 'error') bridgePhase = 'failed';
  phaseWhenReady();
}

function handleInstanceLog(view, line) {
  const text = `${line}\n`;
  if (globalLog) globalLog.textContent += text;
  logsByView.set(view, (logsByView.get(view) || '') + text);

  let appName = null;
  const opened = /share: the link opens (.+)$/.exec(line);
  if (opened) appName = opened[1].trim();
  else if (line.includes('share: opened ') && deviceApps.get(view) === 'Code') appName = 'Code';
  if (!appName) return;
  const key = `${view}:${appName}`;
  if (appOpenAnnounced.has(key)) return;
  appOpenAnnounced.add(key);
  emitBridgeEvent('app:open', {
    scenarioId: activeScenarioId,
    view,
    name: VIEWPORTS[view]?.name ?? view,
    app: appName,
  });
}

const hostControl = Object.freeze({
  async launchDevices(views) {
    try {
      const list = Array.isArray(views) ? views : String(views ?? '').split(',');
      const selection = canonicalize(list);
      if (!selection.length) return false;
      await bootSelection(selection, { updateUrl: true, scenario: null, drive: false });
      return buildSnapshot();
    } catch {
      return false;
    }
  },
  async openScenario(id) {
    try {
      const key = String(id ?? '');
      if (!Object.hasOwn(SCENARIOS, key)) return false;
      await bootSelection(SCENARIOS[key].views, { updateUrl: true, scenario: key, drive: false });
      return buildSnapshot();
    } catch {
      return false;
    }
  },
  async startScenario(id, options = {}) {
    try {
      const key = String(id ?? '');
      if (!Object.hasOwn(SCENARIOS, key)) return false;
      const drive = Boolean(options && options.drive);
      await bootSelection(SCENARIOS[key].views, { updateUrl: true, scenario: key, drive });
      return buildSnapshot();
    } catch {
      return false;
    }
  },
  async takeTheWheel(id) {
    try {
      const key = id === undefined || id === null ? activeScenarioId : String(id);
      if (!key || !Object.hasOwn(SCENARIOS, key)) return false;
      return await hostControl.startScenario(key, { drive: true });
    } catch {
      return false;
    }
  },
  pause() {
    try {
      return scenarioDriver ? scenarioDriver.pause() : false;
    } catch {
      return false;
    }
  },
  resume() {
    try {
      return scenarioDriver ? scenarioDriver.resume() : false;
    } catch {
      return false;
    }
  },
  stop() {
    try {
      const current = scenarioDriver;
      if (!current) return false;
      return current.stop('user');
    } catch {
      return false;
    }
  },
  async reset() {
    try {
      const scenarioId = activeScenarioId;
      const views = scenarioId && Object.hasOwn(SCENARIOS, scenarioId)
        ? [...SCENARIOS[scenarioId].views]
        : [...currentViews];
      const drive = Boolean(scenarioId && currentDriveRequested && scenarioCanDrive(scenarioId));
      if (!scenarioId && !views.length) return false;
      stopScenarioDriver('reset');
      emitBridgeEvent('scenario:reset', { scenarioId, views, drive });
      if (scenarioId) {
        await bootSelection(SCENARIOS[scenarioId].views, { updateUrl: true, scenario: scenarioId, drive });
      } else {
        await bootSelection(views, { updateUrl: true, scenario: null, drive: false });
      }
      return buildSnapshot();
    } catch {
      return false;
    }
  },
  async step() {
    try {
      if (!scenarioDriver) return false;
      return await scenarioDriver.step();
    } catch {
      return false;
    }
  },
});

function installHostBridge() {
  const bridge = Object.freeze({
    version: BRIDGE_VERSION,
    subscribe(fn) {
      try {
        if (typeof fn !== 'function') return () => {};
        bridgeSubscribers.add(fn);
        return () => {
          try { bridgeSubscribers.delete(fn); } catch { /* fail open */ }
        };
      } catch {
        return () => {};
      }
    },
    getEvents(limit = 100) {
      try {
        let count = Number(limit);
        if (!Number.isFinite(count)) count = 100;
        count = Math.max(0, Math.min(bridgeEvents.length, Math.floor(count)));
        if (count === 0) return [];
        return bridgeEvents.slice(bridgeEvents.length - count);
      } catch {
        return [];
      }
    },
    getSnapshot() {
      return buildSnapshot();
    },
    control: hostControl,
  });
  try {
    window.RubyOSHost = bridge;
  } catch { /* fail open */ }
  emitBridgeEvent('bridge:ready', {
    version: BRIDGE_VERSION,
    scenarios: scenarioSnapshotList().map((scenario) => scenario.id),
  });
}

try {
  installHostBridge();
} catch { /* fail open: never break page boot */ }

// A shared-program address: Code opens the text named without saving or running it.
function sharedCodeAddress(text, name) {
  const bytes = new TextEncoder().encode(text);
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  }
  const encoded = btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const url = new URL(location.href);
  url.searchParams.delete('app');
  url.hash = `code=${encoded}&name=${encodeURIComponent(name)}`;
  return url.href;
}

function addressWithParam(app, key, value) {
  const url = new URL(location.href);
  url.hash = '';
  url.searchParams.set('app', app);
  url.searchParams.set(key, value);
  return url.href;
}

function canonicalize(views) {
  const wanted = new Set(views.map((view) => String(view).trim().toLowerCase()));
  return ORDER.filter((view) => wanted.has(view));
}

function requestedSelection() {
  const params = new URLSearchParams(location.search);
  const views = params.get('views');
  if (views !== null) {
    const selection = canonicalize(views.split(','));
    if (selection.length) return selection;
  }
  const viewport = (params.get('viewport') || '').trim().toLowerCase();
  if (Object.hasOwn(VIEWPORTS, viewport)) return [viewport];
  // Old share links (?app= or #code=, often with ?disk=new) still open desktop directly.
  if (params.has('app') || new URLSearchParams(location.hash.replace(/^#/, '')).has('code')) return ['desktop'];
  // A sync session without views/scenario also opens a desktop to share.
  if (params.get('sync') === 'local' || params.get('sync') === 'ws') return ['desktop'];
  return null;
}

function requestedScenario() {
  const key = new URLSearchParams(location.search).get('scenario');
  return key && Object.hasOwn(SCENARIOS, key) ? key : null;
}

function setUrlViews(selection, scenario = null) {
  const params = new URLSearchParams(location.search);
  params.delete('viewport');
  params.set('views', selection.join(','));
  if (scenario) params.set('scenario', scenario);
  else params.delete('scenario');
  const query = params.toString();
  history.replaceState(null, '', `${query ? `?${query}` : ''}${location.hash}`);
}

function clearViewsUrl() {
  const params = new URLSearchParams(location.search);
  if (!params.has('views') && !params.has('viewport') && !params.has('scenario')) return;
  params.delete('views');
  params.delete('viewport');
  params.delete('scenario');
  const query = params.toString();
  history.replaceState(null, '', `${query ? `?${query}` : ''}${location.hash}`);
}

function updateFocusLabel() {
  if (!focusName) return;
  focusName.textContent = focusedView && VIEWPORTS[focusedView]
    ? `Focused: ${VIEWPORTS[focusedView].name}`
    : 'No frame focused';
}

function setFocused(view) {
  if (!frames.has(view)) return;
  focusedView = view;
  for (const [name, frame] of frames) frame.classList.toggle('focused', name === view);
  updateFocusLabel();
}

function focusedInstance() {
  return active.find((instance) => instance.view === focusedView) || active[0] || null;
}

function updateFrameState(frame, stateEl, state, text) {
  frame.classList.remove('state-booting', 'state-ready', 'state-error');
  frame.classList.add(`state-${state}`);
  stateEl.classList.remove('booting', 'ready', 'error');
  stateEl.classList.add(state);
  stateEl.title = text || '';
  if (state === 'ready') {
    stateEl.textContent = 'Ready';
  } else if (state === 'error') {
    stateEl.textContent = 'Error';
  } else {
    const percent = text?.match(/\d+\s*%/);
    stateEl.textContent = percent ? `Booting ${percent[0]}` : 'Booting…';
  }
}

function createFrame(view) {
  const spec = VIEWPORTS[view];
  const frame = document.createElement('section');
  frame.className = 'instance-frame state-booting';
  frame.dataset.view = view;
  frame.setAttribute('aria-label', `${spec.name} RubyOS instance, ${spec.width} by ${spec.height}`);

  const header = document.createElement('div');
  header.className = 'frame-header';
  const title = document.createElement('span');
  title.className = 'frame-title';
  title.textContent = spec.name;
  const size = document.createElement('span');
  size.className = 'frame-size';
  size.textContent = `${spec.width}×${spec.height}`;
  const focusBadge = document.createElement('span');
  focusBadge.className = 'frame-focus';
  focusBadge.textContent = 'Focused';
  const stateEl = document.createElement('span');
  stateEl.className = 'frame-state booting';
  stateEl.textContent = 'Booting…';
  header.append(title, size, focusBadge, stateEl);

  const body = document.createElement('div');
  body.className = 'frame-body';
  const canvas = document.createElement('canvas');
  canvas.className = 'instance-canvas';
  canvas.dataset.view = view;
  canvas.id = view === 'desktop' ? 'screen' : `screen-${view}`;
  canvas.width = spec.width;
  canvas.height = spec.height;
  canvas.tabIndex = 0;
  canvas.setAttribute('aria-label', `${spec.name} RubyOS screen`);
  const statusEl = document.createElement('div');
  statusEl.className = 'instance-status';
  statusEl.textContent = 'Loading…';
  body.append(canvas, statusEl);
  frame.append(header, body);

  // Clicking/tapping anywhere on the frame focuses its canvas.
  frame.addEventListener('pointerdown', () => {
    setFocused(view);
    canvas.focus({ preventScroll: true });
  }, { capture: true });

  return { frame, canvas, statusEl, stateEl };
}

function createInstanceLog(view) {
  const details = document.createElement('details');
  details.className = 'per-instance-log';
  const summary = document.createElement('summary');
  summary.textContent = `${VIEWPORTS[view].name} kernel log`;
  const pre = document.createElement('pre');
  pre.className = 'instance-log';
  details.append(summary, pre);
  instanceLogs.append(details);
  return pre;
}

function buildLayout(views, mode) {
  if (views.length === 1) return frames.get(views[0]);
  // On wide screens every frame sits in one row: Mobile | Desktop | Tablet.
  if (mode === 'row') {
    const row = document.createElement('div');
    row.className = 'layout-row';
    for (const view of ROW_ORDER) {
      if (views.includes(view)) row.append(frames.get(view));
    }
    return row;
  }
  if (views.includes('desktop')) {
    const row = document.createElement('div');
    row.className = 'layout-row';
    row.append(frames.get('desktop'));
    const right = document.createElement('div');
    right.className = 'layout-col';
    for (const view of ['tablet', 'mobile']) {
      if (views.includes(view)) right.append(frames.get(view));
    }
    row.append(right);
    return row;
  }
  // Narrow host with Mobile + Tablet: stack with Mobile first.
  const col = document.createElement('div');
  col.className = 'layout-col';
  for (const view of ['mobile', 'tablet']) {
    if (views.includes(view)) col.append(frames.get(view));
  }
  return col;
}

// The scale each layout would get, using the same gaps and frame headers as CSS.
function layoutMetrics(views, availableW, availableH) {
  const spec = (view) => VIEWPORTS[view];
  const rowW = views.reduce((sum, view) => sum + spec(view).width, 0);
  const rowMaxH = Math.max(...views.map((view) => spec(view).height));
  const rowScale = Math.min(
    1,
    (availableW - (GAP * (views.length - 1))) / rowW,
    (availableH - HEADER) / rowMaxH,
  );

  let stackScale;
  if (views.includes('desktop')) {
    const desktop = spec('desktop');
    const portraits = views.filter((view) => view !== 'desktop');
    const maxPortraitW = Math.max(...portraits.map((view) => spec(view).width));
    const sumPortraitH = portraits.reduce((sum, view) => sum + spec(view).height, 0);
    const count = portraits.length;
    stackScale = Math.min(
      1,
      (availableW - GAP) / (desktop.width + maxPortraitW),
      (availableH - HEADER) / desktop.height,
      (availableH - (count * HEADER) - ((count - 1) * GAP)) / sumPortraitH,
    );
  } else {
    const maxW = Math.max(...views.map((view) => spec(view).width));
    const sumH = views.reduce((sum, view) => sum + spec(view).height, 0);
    stackScale = Math.min(
      1,
      availableW / maxW,
      (availableH - (views.length * HEADER) - ((views.length - 1) * GAP)) / sumH,
    );
  }
  return {
    scale: Math.max(0, Math.max(rowScale, stackScale)),
    mode: rowScale >= stackScale ? 'row' : 'stack',
  };
}

// One coherent fit calculation for the whole selection. Every frame is scaled
// by the same factor; singles never upscale past 1 CSS pixel per logical pixel.
function fitLayout() {
  if (!currentViews.length) return;
  const availableW = Math.max(0, workspace.clientWidth - PADDING * 2);
  const availableH = Math.max(0, workspace.clientHeight - PADDING * 2);
  const spec = (view) => VIEWPORTS[view];

  let scale;
  if (currentViews.length === 1) {
    const { width, height } = spec(currentViews[0]);
    scale = Math.min(1, availableW / width, (availableH - HEADER) / height);
  } else {
    const layout = layoutMetrics(currentViews, availableW, availableH);
    scale = layout.scale;
    if (layout.mode !== currentLayoutMode) {
      currentLayoutMode = layout.mode;
      dashboard.replaceChildren(buildLayout(currentViews, layout.mode));
    }
  }
  scale = Math.max(0, scale);

  for (const [view, frame] of frames) {
    const { width, height } = spec(view);
    frame.style.width = `${width * scale}px`;
    frame.style.height = `${HEADER + (height * scale)}px`;
  }
}

function scheduleFit() {
  if (resizeQueued) return;
  resizeQueued = true;
  requestAnimationFrame(() => {
    resizeQueued = false;
    fitLayout();
  });
}

function stopActive() {
  const old = active;
  active = [];
  focusedView = null;
  currentViews = [];
  currentLayoutMode = null;
  frames.clear();
  updateFocusLabel();
  const stopping = teardownChain.then(() => Promise.all(old.map((instance) => instance.destroy().catch(() => {}))));
  teardownChain = stopping.catch(() => {});
  return stopping;
}

function showAbout() {
  about.hidden = false;
  chooser.hidden = true;
  if (aboutClose) aboutClose.hidden = active.length === 0;
}

function showChooser() {
  generation += 1; // invalidate any boot still in progress
  stopScenarioDriver('chooser');
  activeScenarioId = null;
  activeScenarioSpec = null;
  currentDriveRequested = false;
  bridgePhase = 'idle';
  deviceStates.clear();
  deviceApps.clear();
  logsByView.clear();
  appOpenAnnounced.clear();
  stopActive();
  dashboard.replaceChildren();
  instanceLogs.replaceChildren();
  globalLog.textContent = '';
  about.hidden = true;
  chooser.hidden = false;
  emitBridgeEvent('view:change', { views: [], scenarioId: null });
  clearViewsUrl();
}

async function bootSelection(views, { updateUrl = false, scenario = null, drive = false } = {}) {
  const selection = canonicalize(views);
  if (!selection.length) {
    showAbout();
    return;
  }
  const previousViews = [...currentViews];
  stopScenarioDriver('switch');
  const token = ++generation;
  if (updateUrl) setUrlViews(selection, scenario);
  stopActive();
  await teardownChain;
  if (token !== generation) return;

  activeScenarioId = scenario && Object.hasOwn(SCENARIOS, scenario) ? scenario : null;
  activeScenarioSpec = activeScenarioId ? SCENARIOS[activeScenarioId] : null;
  currentDriveRequested = Boolean(drive && activeScenarioId && scenarioCanDrive(activeScenarioId));
  bridgePhase = 'booting';
  deviceStates.clear();
  deviceApps.clear();
  logsByView.clear();
  appOpenAnnounced.clear();

  dashboard.replaceChildren();
  instanceLogs.replaceChildren();
  globalLog.textContent = '';
  frames.clear();
  currentViews = selection;
  currentLayoutMode = null;
  focusedView = null;
  updateFocusLabel();
  about.hidden = true;
  chooser.hidden = true;

  const resetDisk = new URLSearchParams(location.search).get('disk') === 'new';
  const scenarioSpec = activeScenarioSpec;

  // A scenario source is fetched once as a shared program (never run).
  const sourceAddresses = {};
  if (scenarioSpec?.sources) {
    for (const [view, source] of Object.entries(scenarioSpec.sources)) {
      try {
        const response = await fetch(source.url, { cache: 'no-store' });
        if (!response.ok) throw new Error(`HTTP ${response.status}`);
        sourceAddresses[view] = sharedCodeAddress(await response.text(), source.name);
      } catch (error) {
        console.warn(`Scenario source ${source.url} did not load`, error);
      }
    }
    if (token !== generation) return;
  }

  const instances = [];
  for (const view of selection) {
    const { frame, canvas, statusEl, stateEl } = createFrame(view);
    frames.set(view, frame);
    const logEl = createInstanceLog(view);
    const launchApp = scenarioSpec?.apps?.[view] ?? null;
    let launchAddr = sourceAddresses[view] ?? null;
    if (!launchAddr && scenarioSpec?.xray?.[view] && launchApp === 'X-ray') {
      launchAddr = addressWithParam('X-ray', 'xray', scenarioSpec.xray[view]);
    }
    const autoStart = scenarioSpec?.autoStart === true
      || (Array.isArray(scenarioSpec?.autoStart) && scenarioSpec.autoStart.includes(view));
    deviceStates.set(view, 'booting');
    deviceApps.set(view, launchApp);
    emitBridgeEvent('device:boot', {
      scenarioId: activeScenarioId,
      view,
      name: VIEWPORTS[view].name,
      width: VIEWPORTS[view].width,
      height: VIEWPORTS[view].height,
      state: 'booting',
      app: launchApp,
      canvasSelector: canvasSelector(view),
    });
    const instance = createInstance(view, {
      canvas,
      statusEl,
      logEl,
      resetDisk,
      launchApp,
      launchAddress: launchAddr,
      autoStart,
      onLog: (line) => handleInstanceLog(view, line),
      onState: (state, text) => {
        updateFrameState(frame, stateEl, state, text);
        handleInstanceState(view, state);
      },
      onFocus: (focused) => setFocused(focused),
    });
    instances.push(instance);
  }
  active = instances;

  const availableW = Math.max(0, workspace.clientWidth - PADDING * 2);
  const availableH = Math.max(0, workspace.clientHeight - PADDING * 2);
  const initialLayout = selection.length === 1
    ? 'single'
    : layoutMetrics(selection, availableW, availableH).mode;
  if (initialLayout !== 'single') currentLayoutMode = initialLayout;
  dashboard.append(buildLayout(selection, initialLayout));
  fitLayout();

  const initialFocus = selection.includes('desktop') ? 'desktop' : selection[0];
  setFocused(initialFocus);
  focusedInstance()?.focus();

  window.rubyosDesktopUp = () => active.some((instance) => instance.isDesktopUp());
  window.rubyosSoundLevel = () => {
    const chosen = active.find((instance) => instance.view === focusedView) || active[0];
    return chosen ? chosen.soundLevel() : 0;
  };
  window.rubyosViews = () => active.map((instance) => instance.view);
  window.rubyosInstance = (view) => active.find((instance) => instance.view === view);

  emitBridgeEvent('view:change', {
    views: [...selection],
    previousViews,
    focusedView: initialFocus,
    scenarioId: activeScenarioId,
  });
  if (activeScenarioId) {
    const driver = currentDriveRequested
      ? attachScenarioDriver(activeScenarioId, activeScenarioSpec)
      : null;
    emitBridgeEvent('scenario:start', {
      scenarioId: activeScenarioId,
      name: activeScenarioSpec?.name ?? null,
      description: activeScenarioSpec?.description ?? null,
      views: [...selection],
      apps: { ...(activeScenarioSpec?.apps ?? {}) },
      drive: Boolean(driver),
      stepCount: driver?.totalSteps ?? 0,
    });
  }
}

// --- Wire popover: transmit as host or browse public wires ---

let wireHostState = null;
let wireCurrentTab = 'host';
let wireDefaultViewsKey = '';
let wireFetchSeq = 0;

function currentWireViews() {
  if (currentViews.length) return [...currentViews];
  const views = new URLSearchParams(location.search).get('views');
  if (views) {
    const selection = canonicalize(views.split(','));
    if (selection.length) return selection;
  }
  return ['desktop'];
}

function ensureDefaultWireId(force = false) {
  if (!wireIdInput || wireHostState) return;
  const views = currentWireViews();
  const key = views.join(',');
  if (force || !wireIdInput.value.trim()
      || (wireIdInput.dataset.auto === 'true' && wireDefaultViewsKey !== key)) {
    wireIdInput.value = generateWireId(views);
    wireIdInput.dataset.auto = 'true';
    wireDefaultViewsKey = key;
  } else if (!wireDefaultViewsKey) {
    wireDefaultViewsKey = key;
  }
}

function resolveWireId() {
  const raw = wireIdInput?.value ?? '';
  const id = sanitizeWireId(raw) || generateWireId(currentWireViews());
  if (wireIdInput) wireIdInput.value = id;
  return id;
}

function showWireHostActive({ id, views = '', scenario = null, isPublic = false }) {
  const viewsValue = Array.isArray(views) ? views.join(',') : String(views ?? '');
  const viewerUrl = buildWireUrl({
    role: 'viewer',
    session: id,
    views: viewsValue,
    scenario,
  });
  wireHostState = {
    id,
    views: viewsValue,
    scenario,
    isPublic: Boolean(isPublic),
    viewerUrl,
  };
  if (wireIdInput) {
    wireIdInput.value = id;
    wireIdInput.disabled = true;
    wireIdInput.dataset.auto = 'false';
  }
  if (wirePublicInput) {
    wirePublicInput.checked = Boolean(isPublic);
    wirePublicInput.disabled = true;
  }
  if (wireTransmit) {
    wireTransmit.disabled = true;
    wireTransmit.textContent = 'Transmitting';
  }
  if (wireHostActive) wireHostActive.hidden = false;
  if (wireViewerUrl) wireViewerUrl.value = viewerUrl;
  if (wireCopy) wireCopy.disabled = false;
  if (wireHostStatus) {
    wireHostStatus.textContent = isPublic
      ? 'Live. This Wire is listed in Browse Wires.'
      : 'Private. Share the Viewer URL with people you want to watch.';
  }
}

function refreshWireHostFromPage() {
  if (wireHostState) return true;
  const config = getPageSyncConfig() || parseSyncConfig(location.search);
  if (!config || config.mode !== 'ws' || config.role !== 'host') return false;
  showWireHostActive({
    id: config.session,
    views: config.views || currentWireViews().join(','),
    scenario: config.scenario || activeScenarioId || null,
    isPublic: Boolean(config.public),
  });
  return true;
}

async function startWireTransmit() {
  if (wireHostState) return;
  const id = resolveWireId();
  const views = currentWireViews();
  const scenario = activeScenarioId || null;
  const isPublic = Boolean(wirePublicInput?.checked);
  if (!active.length) {
    await bootSelection(views, { updateUrl: false, scenario });
  }
  const viewsValue = currentWireViews().join(',');
  const hostUrl = buildWireUrl({
    role: 'host',
    session: id,
    views: viewsValue,
    scenario,
    isPublic,
  });
  const controller = startHostSync({
    session: id,
    isPublic,
    views: viewsValue,
    scenario,
  });
  if (!controller) {
    if (wireHostStatus) wireHostStatus.textContent = 'Could not start transmitting in this browser.';
    return;
  }
  try { history.replaceState(null, '', hostUrl); } catch { /* fail open */ }
  showWireHostActive({ id, views: viewsValue, scenario, isPublic });
}

async function copyWireViewerUrl() {
  const value = wireViewerUrl?.value || wireHostState?.viewerUrl || '';
  if (!value) return;
  let copied = false;
  try {
    await navigator.clipboard.writeText(value);
    copied = true;
  } catch { /* fall through to execCommand */ }
  if (!copied) {
    try {
      wireViewerUrl?.focus();
      wireViewerUrl?.select();
      copied = document.execCommand('copy');
    } catch { /* report failure below */ }
  }
  if (wireHostStatus) {
    wireHostStatus.textContent = copied
      ? 'Viewer URL copied to clipboard.'
      : 'Copy failed — select the Viewer URL and copy it.';
  }
  if (copied && wireCopy) {
    wireCopy.textContent = 'Copied';
    setTimeout(() => { if (wireCopy.textContent === 'Copied') wireCopy.textContent = 'Copy'; }, 1500);
  }
}

function normalizeWireList(payload) {
  const raw = Array.isArray(payload)
    ? payload
    : (Array.isArray(payload?.wires) ? payload.wires : []);
  const wires = [];
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue;
    const id = String(item.id ?? '').trim();
    if (!id) continue;
    const views = Array.isArray(item.views) ? item.views.join(',') : String(item.views ?? '');
    const scenario = item.scenario === null || item.scenario === undefined ? '' : String(item.scenario);
    const viewerRaw = Number(item.viewer_count);
    const viewerCount = Number.isFinite(viewerRaw) ? Math.max(0, Math.floor(viewerRaw)) : 0;
    const status = String(item.status ?? '').toLowerCase() === 'live' ? 'live' : 'recorded';
    wires.push({ id, views, scenario, status, viewerCount });
  }
  return wires;
}

function renderWireGroup(title, wires) {
  const section = document.createElement('section');
  section.className = 'wire-group';
  const heading = document.createElement('h3');
  heading.textContent = `${title} (${wires.length})`;
  section.append(heading);
  if (!wires.length) {
    const empty = document.createElement('p');
    empty.textContent = title === 'Live' ? 'No live public wires right now.' : 'No recorded public wires yet.';
    section.append(empty);
    return section;
  }
  const list = document.createElement('ul');
  list.className = 'wire-list';
  for (const wire of wires) {
    const item = document.createElement('li');
    item.className = 'wire-item';
    const info = document.createElement('div');
    info.className = 'wire-info';
    const idEl = document.createElement('strong');
    idEl.className = 'wire-id';
    idEl.textContent = wire.id;
    const meta = document.createElement('span');
    meta.className = 'wire-meta';
    meta.textContent = `views: ${wire.views || 'desktop'} · scenario: ${wire.scenario || 'none'} · ${wire.viewerCount} watching`;
    info.append(idEl, meta);
    const watch = document.createElement('button');
    watch.type = 'button';
    watch.className = 'wire-watch';
    watch.textContent = 'Watch';
    watch.addEventListener('click', () => {
      location.href = buildWireUrl({
        role: 'viewer',
        session: wire.id,
        views: wire.views,
        scenario: wire.scenario,
      });
    });
    item.append(info, watch);
    list.append(item);
  }
  section.append(list);
  return section;
}

function renderWireList(wires) {
  if (!wireListEl) return;
  const live = wires.filter((wire) => wire.status === 'live');
  const recorded = wires.filter((wire) => wire.status !== 'live');
  wireListEl.replaceChildren(
    renderWireGroup('Live', live),
    renderWireGroup('Recorded', recorded),
  );
}

async function loadWires() {
  const token = ++wireFetchSeq;
  if (wireRefresh) wireRefresh.disabled = true;
  if (wireBrowseStatus) wireBrowseStatus.textContent = 'Loading wires…';
  if (wireListEl) wireListEl.replaceChildren();
  try {
    const response = await fetch(WIRE_LIST_URL, {
      cache: 'no-store',
      headers: { Accept: 'application/json' },
    });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const payload = await response.json();
    if (token !== wireFetchSeq) return;
    const wires = normalizeWireList(payload);
    renderWireList(wires);
    if (wireBrowseStatus) wireBrowseStatus.textContent = wires.length ? '' : 'No public wires yet.';
  } catch (error) {
    if (token !== wireFetchSeq) return;
    if (wireBrowseStatus) {
      wireBrowseStatus.textContent = `Could not load wires: ${error?.message ?? error}`;
    }
  } finally {
    if (token === wireFetchSeq && wireRefresh) wireRefresh.disabled = false;
  }
}

function setWireTab(tab) {
  wireCurrentTab = tab === 'browse' ? 'browse' : 'host';
  const hostSelected = wireCurrentTab === 'host';
  if (wireTabHost) {
    wireTabHost.setAttribute('aria-selected', String(hostSelected));
    wireTabHost.tabIndex = hostSelected ? 0 : -1;
  }
  if (wireTabBrowse) {
    wireTabBrowse.setAttribute('aria-selected', String(!hostSelected));
    wireTabBrowse.tabIndex = hostSelected ? -1 : 0;
  }
  if (wireHostPanel) wireHostPanel.hidden = !hostSelected;
  if (wireBrowsePanel) wireBrowsePanel.hidden = hostSelected;
  if (hostSelected) {
    ensureDefaultWireId();
    refreshWireHostFromPage();
  } else {
    loadWires();
  }
}

function openWirePopover() {
  if (!wirePopover) return;
  wirePopover.hidden = false;
  wireButton?.setAttribute('aria-expanded', 'true');
  setWireTab(wireCurrentTab);
}

function closeWirePopover() {
  if (!wirePopover) return;
  wirePopover.hidden = true;
  wireButton?.setAttribute('aria-expanded', 'false');
}

wireButton?.addEventListener('click', () => {
  if (wirePopover && !wirePopover.hidden) closeWirePopover();
  else openWirePopover();
});
wireClose?.addEventListener('click', closeWirePopover);
wireTabHost?.addEventListener('click', () => setWireTab('host'));
wireTabBrowse?.addEventListener('click', () => setWireTab('browse'));
wireRefresh?.addEventListener('click', () => loadWires());
wireCopy?.addEventListener('click', () => { copyWireViewerUrl(); });
wireIdInput?.addEventListener('input', () => {
  wireIdInput.dataset.auto = 'false';
});
wireIdInput?.addEventListener('change', () => {
  const sanitized = sanitizeWireId(wireIdInput.value);
  if (sanitized) wireIdInput.value = sanitized;
});
wireTransmit?.addEventListener('click', async () => {
  if (!wireTransmit || wireTransmit.disabled) return;
  wireTransmit.disabled = true;
  try {
    await startWireTransmit();
  } catch (error) {
    if (wireHostStatus) {
      wireHostStatus.textContent = `Could not start transmitting: ${error?.message ?? error}`;
    }
  } finally {
    if (wireTransmit && !wireHostState) wireTransmit.disabled = false;
  }
});
document.addEventListener('pointerdown', (event) => {
  if (!wirePopover || wirePopover.hidden) return;
  if (wirePopover.contains(event.target) || wireButton?.contains(event.target)) return;
  closeWirePopover();
});
document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && wirePopover && !wirePopover.hidden) closeWirePopover();
});

// --- page controls ---

document.getElementById('paste')?.addEventListener('click', async () => {
  const instance = focusedInstance();
  if (!instance) return;
  try {
    instance.paste(await navigator.clipboard.readText());
  } catch {
    instance.notice('The browser did not allow reading the clipboard.', 3000);
  }
});

document.getElementById('fullscreen')?.addEventListener('click', () => {
  const instance = focusedInstance();
  if (!instance) return;
  instance.requestFullscreen().catch((error) => {
    instance.notice(`Full screen is not available: ${error.message ?? error}`, 3000);
  });
});

function syncWasmBuildSelects(build) {
  if (wasmBuildSelect) wasmBuildSelect.value = build;
  if (chooserWasmBuildSelect) chooserWasmBuildSelect.value = build;
}

function setWasmBuild(value) {
  const build = ['64-1g', '64-512', '32'].includes(value) ? value : '64';
  syncWasmBuildSelects(build);
  const params = new URLSearchParams(location.search);
  params.set('wasm', build);
  const query = params.toString();
  history.replaceState(null, '', `${query ? `?${query}` : ''}${location.hash}`);
  if (!active.length) return;
  const scenarioId = activeScenarioId;
  if (scenarioId && Object.hasOwn(SCENARIOS, scenarioId)) {
    bootSelection(SCENARIOS[scenarioId].views, {
      updateUrl: false,
      scenario: scenarioId,
      drive: Boolean(currentDriveRequested && scenarioCanDrive(scenarioId)),
    });
  } else {
    bootSelection([...currentViews], { updateUrl: false, scenario: null });
  }
}

if (wasmBuildSelect) {
  wasmBuildSelect.value = requestedWasm();
  wasmBuildSelect.addEventListener('change', () => setWasmBuild(wasmBuildSelect.value));
}
if (chooserWasmBuildSelect) {
  chooserWasmBuildSelect.value = requestedWasm();
  chooserWasmBuildSelect.addEventListener('change', () => setWasmBuild(chooserWasmBuildSelect.value));
}

document.getElementById('info')?.addEventListener('click', () => showAbout());
document.getElementById('experiences')?.addEventListener('click', () => showChooser());
aboutChoose?.addEventListener('click', () => showChooser());
aboutClose?.addEventListener('click', () => {
  if (active.length) about.hidden = true;
  else showAbout();
});

for (const button of document.querySelectorAll('#chooser [data-views]')) {
  button.addEventListener('click', () => {
    const selection = canonicalize(button.dataset.views.split(','));
    if (!selection.length) return;
    bootSelection(selection, { updateUrl: true });
  });
}

for (const button of document.querySelectorAll('#chooser [data-scenario]')) {
  button.addEventListener('click', () => {
    const key = button.dataset.scenario;
    const scenario = SCENARIOS[key];
    if (!scenario) return;
    bootSelection(scenario.views, { updateUrl: true, scenario: key });
  });
}

window.addEventListener('hashchange', () => {
  const ready = active.filter((instance) => instance.isDesktopUp());
  const target = ready.find((instance) => instance.view === focusedView) || ready[0];
  target?.tellAddress();
});

window.addEventListener('resize', scheduleFit);
document.addEventListener('fullscreenchange', scheduleFit);
if (typeof ResizeObserver === 'function') new ResizeObserver(scheduleFit).observe(workspace);

// --- initial route ---

const initialScenario = requestedScenario();
const initial = initialScenario ? SCENARIOS[initialScenario].views : requestedSelection();
if (initial) {
  bootSelection(initial, { updateUrl: false, scenario: initialScenario });
} else {
  showAbout();
}
