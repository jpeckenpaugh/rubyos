// Host/viewer input sync for RubyOS.
//
// A host batches the (w0, w1) words passed to sendEvent at 10 fps and sends
// them over a BroadcastChannel or WebSocket. A viewer locks its own canvas
// input and feeds the received words back into sendEvent, paced by each
// event's dt. With no ?sync=local|ws URL parameters this module is inert.

export const BATCH_INTERVAL_MS = 100;
export const HEARTBEAT_INTERVAL_MS = 2000;
export const CHANNEL_PREFIX = 'rubyos-sync-';

const MAX_WS_OUTBOX = 256;

export function parseSyncConfig(search = (typeof location !== 'undefined' ? location.search : '')) {
  let params;
  try {
    params = new URLSearchParams(search || '');
  } catch {
    return null;
  }
  const mode = params.get('sync');
  if (mode !== 'local' && mode !== 'ws') return null;
  const role = params.get('role');
  if (role !== 'host' && role !== 'viewer') return null;
  const rawSession = params.get('session');
  const session = rawSession && rawSession.trim() ? rawSession.trim() : 'default';
  const ws = params.get('ws');
  if (mode === 'ws' && !ws) return null;
  return { mode, role, session, ws: ws || null };
}

export function resolveWebSocketUrl(wsUrl, { role, session }) {
  const base = typeof location !== 'undefined' ? location.href : 'http://localhost/';
  const url = new URL(wsUrl, base);
  if (session && !url.searchParams.has('session')) url.searchParams.set('session', session);
  if (role && !url.searchParams.has('role')) url.searchParams.set('role', role);
  return url.href;
}

function decodeFrame(data) {
  try {
    const frame = typeof data === 'string' ? JSON.parse(data) : data;
    return frame && typeof frame === 'object' ? frame : null;
  } catch {
    return null;
  }
}

function createTransport(config, onMessage) {
  if (config.mode === 'local') {
    if (typeof BroadcastChannel !== 'function') return null;
    let channel;
    try {
      channel = new BroadcastChannel(CHANNEL_PREFIX + config.session);
    } catch {
      return null;
    }
    channel.onmessage = (event) => {
      const frame = decodeFrame(event.data);
      if (frame) onMessage(frame);
    };
    return {
      send(frame) {
        try { channel.postMessage(JSON.stringify(frame)); } catch { /* fail open */ }
      },
      close() {
        try { channel.close(); } catch { /* fail open */ }
      },
    };
  }

  if (typeof WebSocket !== 'function') return null;
  let socket;
  try {
    socket = new WebSocket(resolveWebSocketUrl(config.ws, config));
  } catch {
    return null;
  }
  const outbox = [];
  socket.addEventListener('open', () => {
    for (const text of outbox.splice(0)) {
      try { socket.send(text); } catch { /* fail open */ }
    }
  });
  socket.addEventListener('message', (event) => {
    const frame = decodeFrame(event.data);
    if (frame) onMessage(frame);
  });
  socket.addEventListener('error', () => {});
  return {
    send(frame) {
      let text;
      try { text = JSON.stringify(frame); } catch { return; }
      if (socket.readyState === WebSocket.OPEN) {
        try { socket.send(text); } catch { /* fail open */ }
      } else if (socket.readyState === WebSocket.CONNECTING) {
        if (outbox.length < MAX_WS_OUTBOX) outbox.push(text);
      }
    },
    close() {
      try { socket.close(); } catch { /* fail open */ }
    },
  };
}

function syncStatusElement() {
  if (typeof document === 'undefined') return null;
  let node = document.getElementById('sync-status');
  if (node) return node;
  if (!document.body) return null;
  node = document.createElement('div');
  node.id = 'sync-status';
  node.className = 'sync-status';
  node.setAttribute('role', 'status');
  node.setAttribute('aria-live', 'polite');
  node.hidden = true;
  document.body.append(node);
  return node;
}

export function createSync(config) {
  if (!config) return null;

  const now = () => performance.now();
  const dateNow = () => Date.now();
  let disposed = false;
  let statusText = '';
  const screens = new Set();

  function setStatus(text) {
    statusText = text;
    const node = syncStatusElement();
    if (!node) return;
    if (node.textContent !== text) node.textContent = text;
    node.hidden = false;
    node.dataset.syncMode = config.mode;
    node.dataset.syncRole = config.role;
    node.dataset.syncSession = config.session;
  }

  // --- host: batch sendEvent calls at 10 fps, heartbeat when idle ---

  let seq = 0;
  let pending = [];
  let lastEventAt = 0;
  let lastSentAt = 0;
  let batchTimer = 0;
  let heartbeatTimer = 0;

  function queueEvent(w0, w1, view = null) {
    if (disposed || config.role !== 'host') return;
    const timestamp = now();
    const dt = pending.length ? Math.max(0, Math.round(timestamp - lastEventAt)) : 0;
    lastEventAt = timestamp;
    pending.push({ dt, w0: w0 >>> 0, w1: w1 >>> 0, view });
  }

  function flush() {
    if (disposed || config.role !== 'host' || !pending.length) return null;
    const tagged = screens.size > 1;
    const events = pending.map(({ dt, w0, w1, view }) => (
      tagged && view ? { dt, w0, w1, view } : { dt, w0, w1 }
    ));
    pending = [];
    seq += 1;
    const frame = { type: 'batch', seq, events };
    transport.send(frame);
    lastSentAt = now();
    scheduleHeartbeat();
    return frame;
  }

  function scheduleHeartbeat() {
    if (disposed || config.role !== 'host') return;
    if (heartbeatTimer) clearTimeout(heartbeatTimer);
    heartbeatTimer = setTimeout(sendHeartbeat, HEARTBEAT_INTERVAL_MS);
  }

  function sendHeartbeat() {
    heartbeatTimer = 0;
    if (disposed || config.role !== 'host') return;
    if (pending.length) {
      heartbeatTimer = setTimeout(sendHeartbeat, BATCH_INTERVAL_MS);
      return;
    }
    const elapsed = now() - lastSentAt;
    if (elapsed < HEARTBEAT_INTERVAL_MS) {
      heartbeatTimer = setTimeout(sendHeartbeat, HEARTBEAT_INTERVAL_MS - elapsed);
      return;
    }
    transport.send({ type: 'heartbeat', seq, ts: dateNow() });
    lastSentAt = now();
    scheduleHeartbeat();
  }

  // --- viewer: replay batches into the registered screens, paced by dt ---

  const replayQueue = [];
  let replayTimer = 0;
  let replayAt = 0;

  function enqueueBatch(events) {
    if (!Array.isArray(events) || !events.length) return;
    for (const event of events) {
      if (!event || typeof event !== 'object') continue;
      const rawDt = Number(event.dt);
      const dt = Number.isFinite(rawDt) && rawDt > 0 ? rawDt : 0;
      replayQueue.push({
        dt,
        w0: Number(event.w0) >>> 0,
        w1: Number(event.w1) >>> 0,
        view: typeof event.view === 'string' ? event.view : null,
      });
    }
    if (!replayTimer) pumpReplay();
  }

  function pumpReplay() {
    replayTimer = 0;
    if (disposed) {
      replayQueue.length = 0;
      replayAt = 0;
      return;
    }
    if (!replayQueue.length) {
      replayAt = 0;
      return;
    }
    const item = replayQueue.shift();
    const current = now();
    const base = Math.max(replayAt, current);
    replayAt = base + item.dt;
    const wait = Math.max(0, replayAt - current);
    replayTimer = setTimeout(() => {
      replayTimer = 0;
      if (disposed) return;
      for (const screen of screens) {
        if (item.view && screen.view && screen.view !== item.view) continue;
        try { screen.injectEvent?.(item.w0, item.w1); } catch { /* fail open */ }
      }
      pumpReplay();
    }, wait);
  }

  function handleViewerFrame(frame) {
    if (disposed || config.role !== 'viewer') return;
    if (frame.type === 'batch') {
      const nextSeq = Number(frame.seq);
      if (Number.isFinite(nextSeq)) seq = nextSeq;
      setStatus(`Sync: Viewer (seq #${seq})`);
      enqueueBatch(frame.events);
      return;
    }
    if (frame.type === 'heartbeat') {
      const nextSeq = Number(frame.seq);
      if (Number.isFinite(nextSeq) && nextSeq > seq) seq = nextSeq;
      setStatus(`Sync: Viewer (seq #${seq})`);
    }
  }

  const transport = createTransport(config, (frame) => {
    if (config.role === 'viewer') handleViewerFrame(frame);
  });
  if (!transport) return null;

  if (config.role === 'host') {
    lastSentAt = now();
    batchTimer = setInterval(flush, BATCH_INTERVAL_MS);
    scheduleHeartbeat();
  }

  setStatus(config.role === 'host' ? 'Sync: Host (10fps)' : 'Sync: Viewer (seq #0)');

  function attachScreen({ canvas = null, view = null, injectEvent = null, setEventHook = null, setLocalInputEnabled = null } = {}) {
    if (disposed) return () => {};
    const registration = { canvas, view, injectEvent };
    screens.add(registration);
    if (config.role === 'host') {
      if (typeof setEventHook === 'function') setEventHook((w0, w1) => queueEvent(w0, w1, view));
    } else {
      if (typeof setLocalInputEnabled === 'function') setLocalInputEnabled(false);
      try {
        if (canvas?.classList) canvas.classList.add('sync-locked');
        canvas?.setAttribute?.('aria-disabled', 'true');
        if (canvas?.dataset) canvas.dataset.syncLocked = 'true';
      } catch { /* fail open */ }
    }
    return function detachScreen() {
      if (!screens.delete(registration)) return;
      if (config.role === 'host') {
        if (typeof setEventHook === 'function') setEventHook(null);
      } else {
        if (typeof setLocalInputEnabled === 'function') setLocalInputEnabled(true);
        try {
          canvas?.classList?.remove('sync-locked');
          canvas?.removeAttribute?.('aria-disabled');
          if (canvas?.dataset) delete canvas.dataset.syncLocked;
        } catch { /* fail open */ }
      }
    };
  }

  function dispose() {
    if (disposed) return;
    disposed = true;
    if (batchTimer) clearInterval(batchTimer);
    if (heartbeatTimer) clearTimeout(heartbeatTimer);
    if (replayTimer) clearTimeout(replayTimer);
    batchTimer = 0;
    heartbeatTimer = 0;
    replayTimer = 0;
    pending.length = 0;
    replayQueue.length = 0;
    transport.close();
  }

  const controller = {
    config: { ...config },
    attachScreen,
    dispose,
    flush,
    get seq() { return seq; },
    get status() { return statusText; },
  };
  try {
    if (typeof window !== 'undefined') window.rubyosSync = controller;
  } catch { /* fail open */ }
  return controller;
}

let pageSync;

// One sync connection per page, shared by all screen instances. This keeps a
// multi-view host to a single relay connection and one monotonic batch seq.
export function attachScreenSync(screenOptions = {}) {
  if (pageSync === undefined) {
    const config = parseSyncConfig(screenOptions.search);
    pageSync = config ? createSync(config) : null;
  }
  if (!pageSync) return null;
  return pageSync.attachScreen(screenOptions);
}
