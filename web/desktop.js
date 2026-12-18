// The screen and the input of a RubyOS kernel whose memory the page can see:
// the PC kernel inside QEMU Wasm (pc.js) or the WebAssembly kernel in its
// worker (native.js). The page draws the screen straight from that memory
// and writes keyboard and mouse events into a ring behind it, which HostLink
// (lib/host_link.rb) describes and the window manager polls.

export const WIDTH = 1280;
export const HEIGHT = 720;
// HostLink's mailbox after the visible screen, in 32-bit words
export const SIGNATURE = 0x52624F53;
const STAGE = 4;
const WRITTEN = 5;
const READ = 6;
const COPIES = 7;
const COPIED_BYTES = 8;
const RING = 16;
const SLOTS = 256;
const COPIED_TEXT = RING + (SLOTS * 2); // after the ring
const OPEN_REQUESTS = 9;               // word: how many open-url requests RubyOS made
const OPEN_LENGTH = 10;                // word: bytes in the newest URL
const COPIED_CAPACITY = 16 * 1024;     // bytes of COPIED_TEXT
const OPEN_TEXT = COPIED_TEXT + (COPIED_CAPACITY / 4); // after COPIED_TEXT
const OPEN_BYTES = 1024;
const DESKTOP_UP = 2;
const KEY = 1;
const MOUSE = 2;
const CLIPBOARD = 3;
const ADDRESS = 4;

const canvas = document.getElementById('screen');
const status = document.getElementById('status');
const context = canvas.getContext('2d');
const image = context.createImageData(WIDTH, HEIGHT);
const imagePixels = new Uint32Array(image.data.buffer);

export function showStatus(text) {
  status.textContent = text;
  status.classList.toggle('hidden', !text);
}

// --- the kernel's memory ---

let memoryBuffer = () => null; // the kernel's memory once it is there
let locateMailbox = () => -1;  // HostLink's first word in it, counted in 32-bit words; -1 until known
let afterEvent = () => {};     // called when an event was queued
let mailbox = -1;

// buffer(): the memory as an ArrayBuffer or SharedArrayBuffer, or null.
// locate(words): the mailbox's index, or -1 while it is not there yet.
// notify(words): optional, wakes a kernel that sleeps until there is input.
export function connect({ buffer, locate, notify }) {
  memoryBuffer = buffer;
  locateMailbox = locate;
  afterEvent = notify ?? afterEvent;
  requestAnimationFrame(frame);
}

function words() {
  return new Uint32Array(memoryBuffer());
}

// Queues one event for HostLink#poll. What the ring has no room for waits
// here, and goes in as the kernel reads on (see frame).
const waiting = [];

function fillRing() {
  if (mailbox < 0 || !waiting.length) return;
  const memory = words();
  let written = Atomics.load(memory, mailbox + WRITTEN);
  const room = SLOTS - ((written - Atomics.load(memory, mailbox + READ)) >>> 0);
  waiting.splice(0, Math.max(room, 0)).forEach(([head, data]) => {
    const slot = mailbox + RING + ((written % SLOTS) * 2);
    Atomics.store(memory, slot, head);
    Atomics.store(memory, slot + 1, data);
    written = (written + 1) >>> 0;
    Atomics.store(memory, mailbox + WRITTEN, written);
  });
  afterEvent(memory);
}

function sendEvent(head, data) {
  if (mailbox < 0) return;
  waiting.push([head >>> 0, data >>> 0]);
  fillRing();
}

// --- keyboard: KeyboardEvent.code to PS/2 scancode set 1 ---

const SCANCODES = {
  Escape: 0x01, Minus: 0x0C, Equal: 0x0D, Backspace: 0x0E, Tab: 0x0F,
  BracketLeft: 0x1A, BracketRight: 0x1B, Enter: 0x1C, ControlLeft: 0x1D,
  Semicolon: 0x27, Quote: 0x28, Backquote: 0x29, ShiftLeft: 0x2A, Backslash: 0x2B,
  Comma: 0x33, Period: 0x34, Slash: 0x35, ShiftRight: 0x36, AltLeft: 0x38, Space: 0x39,
  CapsLock: 0x3A, F11: 0x57, F12: 0x58, NumpadEnter: 0x1C,
};
const EXTENDED = {
  ControlRight: 0x1D, AltRight: 0x38, ArrowUp: 0x48, ArrowDown: 0x50, ArrowLeft: 0x4B, ArrowRight: 0x4D,
  Home: 0x47, End: 0x4F, PageUp: 0x49, PageDown: 0x51, Insert: 0x52, Delete: 0x53, NumpadEnter: 0x1C,
};
'1234567890'.split('').forEach((digit, i) => { SCANCODES[`Digit${digit}`] = 0x02 + i; });
[['QWERTYUIOP', 0x10], ['ASDFGHJKL', 0x1E], ['ZXCVBNM', 0x2C]].forEach(([row, first]) => {
  row.split('').forEach((letter, i) => { SCANCODES[`Key${letter}`] = first + i; });
});
for (let n = 1; n <= 10; n += 1) SCANCODES[`F${n}`] = 0x3A + n;

// RubyOS reads a US layout. A key that types a character is sent as the US key
// for that character, with Shift as needed, so any keyboard layout works.
const US_CHARACTERS = {};
[
  ['1234567890-=', '!@#$%^&*()_+', 0x02], ['qwertyuiop[]', 'QWERTYUIOP{}', 0x10],
  ["asdfghjkl;'`", 'ASDFGHJKL:"~', 0x1E], ['\\zxcvbnm,./', '|ZXCVBNM<>?', 0x2B],
].forEach(([plain, shifted, first]) => {
  plain.split('').forEach((character, i) => { US_CHARACTERS[character] = [first + i, false]; });
  shifted.split('').forEach((character, i) => { US_CHARACTERS[character] = [first + i, true]; });
});
US_CHARACTERS[' '] = [0x39, false];

const SHIFT = 0x2A;
const MODIFIERS = [['ctrlKey', 0x1D], ['altKey', 0x38]];
const modifierDown = { ctrlKey: false, altKey: false };
let shiftDown = false;
const pressed = {}; // event.code -> [scancode, extended] sent for its keydown

function sendScancode(code, release, extended = false) {
  if (extended) sendEvent((KEY << 24) | 0xE0, 0);
  sendEvent((KEY << 24) | code | (release ? 0x80 : 0), 0);
}

function setShift(down) {
  if (down === shiftDown) return;
  shiftDown = down;
  sendScancode(SHIFT, !down);
}

// Ctrl and Alt as the event says, so one pressed while the page had no focus still counts
function syncModifiers(event) {
  MODIFIERS.forEach(([flag, code]) => {
    if (event[flag] !== modifierDown[flag]) {
      modifierDown[flag] = event[flag];
      sendScancode(code, !event[flag]);
    }
  });
}

canvas.addEventListener('keydown', (event) => {
  if (['ShiftLeft', 'ShiftRight', 'ControlLeft', 'ControlRight', 'AltLeft', 'AltRight'].includes(event.code)) {
    event.preventDefault();
    syncModifiers(event);
    setShift(event.shiftKey);
    return;
  }
  const character = !event.ctrlKey && !event.altKey && US_CHARACTERS[event.key];
  const extended = EXTENDED[event.code];
  const physical = extended ?? SCANCODES[event.code];
  if (!character && physical === undefined) return;
  event.preventDefault();
  syncModifiers(event);
  if (character) {
    const [code, shifted] = character;
    setShift(shifted);
    pressed[event.code] = [code, false];
    sendScancode(code, false);
  } else {
    setShift(event.shiftKey);
    pressed[event.code] = [physical, extended !== undefined];
    sendScancode(physical, false, extended !== undefined);
  }
});

canvas.addEventListener('keyup', (event) => {
  if (['ShiftLeft', 'ShiftRight', 'ControlLeft', 'ControlRight', 'AltLeft', 'AltRight'].includes(event.code)) {
    syncModifiers(event);
    setShift(event.shiftKey);
    return;
  }
  const key = pressed[event.code];
  if (!key) return;
  delete pressed[event.code];
  event.preventDefault();
  sendScancode(key[0], true, key[1]);
  setShift(event.shiftKey);
});

// --- mouse: absolute positions, PS/2 button bits (1 left, 2 right, 4 middle),
// and on a press the browser's click count, so that double clicks don't
// depend on how fast the emulated system runs ---

const BUTTON_BITS = [1, 4, 2];
let pointerX = WIDTH / 2;
let pointerY = HEIGHT / 2;
let buttons = 0;
let wheel = 0;
let pointerMoved = false;

// The picture keeps its shape: in full screen it has bars beside or above it.
function trackPointer(event) {
  const box = canvas.getBoundingClientRect();
  const scale = Math.min(box.width / WIDTH, box.height / HEIGHT);
  const left = box.left + ((box.width - (WIDTH * scale)) / 2);
  const top = box.top + ((box.height - (HEIGHT * scale)) / 2);
  pointerX = Math.max(0, Math.min(WIDTH - 1, Math.round((event.clientX - left) / scale)));
  pointerY = Math.max(0, Math.min(HEIGHT - 1, Math.round((event.clientY - top) / scale)));
  pointerMoved = true;
}

function sendMouse(clicks = 0) {
  const steps = Math.max(-127, Math.min(127, wheel));
  sendEvent(((MOUSE << 24) | (buttons << 16) | ((steps + 128) << 8) | Math.min(clicks, 255)) >>> 0,
    ((pointerX << 16) | pointerY) >>> 0);
  wheel = 0;
  pointerMoved = false;
}

canvas.addEventListener('mousemove', trackPointer);
canvas.addEventListener('mousedown', (event) => {
  canvas.focus();
  trackPointer(event);
  buttons |= BUTTON_BITS[event.button] ?? 0;
  sendMouse(event.detail);
  event.preventDefault();
});
window.addEventListener('mouseup', (event) => {
  if (!buttons) return;
  trackPointer(event);
  buttons &= ~(BUTTON_BITS[event.button] ?? 0);
  sendMouse();
});
canvas.addEventListener('wheel', (event) => {
  wheel += Math.sign(event.deltaY);
  pointerMoved = true;
  event.preventDefault();
}, { passive: false });
canvas.addEventListener('contextmenu', (event) => event.preventDefault());

// --- touch: a finger is the left button; two taps close together are a double click ---

const DOUBLE_TAP_MS = 400;
const DOUBLE_TAP_PIXELS = 40;
let lastTap = { time: 0, x: 0, y: 0 };

function isSecondTap(touch) {
  const near = Math.hypot(touch.clientX - lastTap.x, touch.clientY - lastTap.y) < DOUBLE_TAP_PIXELS;
  const second = near && performance.now() - lastTap.time < DOUBLE_TAP_MS;
  lastTap = second ? { time: 0, x: 0, y: 0 } : { time: performance.now(), x: touch.clientX, y: touch.clientY };
  return second;
}

canvas.addEventListener('touchstart', (event) => {
  event.preventDefault(); // or the browser makes mouse events of it as well
  canvas.focus();
  const touch = event.changedTouches[0];
  trackPointer(touch);
  sendMouse(); // the pointer jumps there first, so the press is not a drag from where it was
  buttons |= 1;
  sendMouse(isSecondTap(touch) ? 2 : 1);
}, { passive: false });
canvas.addEventListener('touchmove', (event) => {
  event.preventDefault();
  trackPointer(event.changedTouches[0]);
}, { passive: false });
['touchend', 'touchcancel'].forEach((type) => canvas.addEventListener(type, (event) => {
  event.preventDefault();
  trackPointer(event.changedTouches[0]);
  buttons &= ~1;
  sendMouse();
}));

// --- the clipboard: the host's text becomes RubyOS's (lib/clipboard.rb), and Ctrl+V pastes it ---

const CLIPBOARD_BYTES = 6;         // in one event
const MAX_PASTE_BYTES = 64 * 1024;
const CONTROL = 0x1D;
const KEY_V = 0x2F;
// what RubyOS's font has no glyph for in a text from elsewhere
const PLAIN = {
  '\u2018': "'", '\u2019': "'", '\u201C': '"', '\u201D': '"', '\u2013': '-', '\u2014': '-', '\u2026': '...', '\u00A0': ' ',
};

function plainBytes(text) {
  const plain = text.replace(/\r\n?/g, '\n').replace(/\t/g, '  ')
    .replace(/[^\n\x20-\x7E]/g, (character) => PLAIN[character] ?? '?');
  return new TextEncoder().encode(plain).subarray(0, MAX_PASTE_BYTES);
}

// A text for HostLink: an empty event of its kind, then the bytes, six in an event.
function sendBytes(kind, bytes) {
  sendEvent(kind << 24, 0);
  for (let start = 0; start < bytes.length; start += CLIPBOARD_BYTES) {
    const piece = [...bytes.subarray(start, start + CLIPBOARD_BYTES)];
    const count = piece.length;
    while (piece.length < CLIPBOARD_BYTES) piece.push(0);
    sendEvent((kind << 24) | (count << 16) | (piece[0] << 8) | piece[1],
      (piece[2] << 24) | (piece[3] << 16) | (piece[4] << 8) | piece[5]);
  }
}

// Puts text into RubyOS's clipboard and presses Ctrl+V, so the app in front pastes it.
export function pasteText(text) {
  sendBytes(CLIPBOARD, plainBytes(text));
  setShift(false);
  sendScancode(CONTROL, false);
  sendScancode(KEY_V, false);
  sendScancode(KEY_V, true);
  sendScancode(CONTROL, true);
  canvas.focus();
}

// The other way: what an app in RubyOS copied goes to the host's clipboard.
// The browser allows that while the page has the focus, shortly after a key or a click.
let copiesSeen = 0;

function shareCopiedText() {
  const memory = words();
  const copies = memory[mailbox + COPIES];
  if (copies === copiesSeen) return;
  copiesSeen = copies;
  // a copy of the bytes: the decoder takes no shared memory
  const bytes = new Uint8Array(memoryBuffer(), (mailbox + COPIED_TEXT) * 4, memory[mailbox + COPIED_BYTES]).slice();
  const text = new TextDecoder().decode(bytes);
  const written = navigator.clipboard?.writeText(text) ?? Promise.reject(new Error('no clipboard'));
  written.catch(() => showLinkInstead(text));
}

// --- opening links: RubyOS writes a URL into HostLink's OPEN_TEXT area and bumps
// OPEN_REQUESTS; the page opens it in a new tab. A blocked popup falls back to
// copying the URL and saying so in the status line. ---

let opensSeen = 0;

function openRequestedUrl() {
  const memory = words();
  const requests = Atomics.load(memory, mailbox + OPEN_REQUESTS);
  if (requests === opensSeen) return;
  opensSeen = requests;
  const length = Math.max(0, Math.min(Atomics.load(memory, mailbox + OPEN_LENGTH), OPEN_BYTES));
  const bytes = new Uint8Array(memoryBuffer(), (mailbox + OPEN_TEXT) * 4, length).slice();
  const url = new TextDecoder().decode(bytes);
  if (!/^https?:\/\/[\x21-\x7E]+$/.test(url)) {
    showStatus('RubyOS asked to open something that is not a web link.');
    setTimeout(() => showStatus(''), 4000);
    return;
  }
  let popup = null;
  try {
    popup = window.open(url, '_blank', 'noopener,noreferrer');
  } catch {
    popup = null;
  }
  // With noopener some browsers return null even when the tab opened, so a
  // null handle is not proof of a block: try copying the link and say both.
  if (popup === null) {
    const copied = navigator.clipboard?.writeText(url) ?? Promise.reject(new Error('no clipboard'));
    copied.then(
      () => showStatus(`If no new tab opened, the browser blocked it — the link was copied: ${url}`),
      () => showStatus(`If no new tab opened, the browser blocked it. Open this link: ${url}`),
    );
    setTimeout(() => showStatus(''), 8000);
  }
}

// --- share links: RubyOS reads ?app= and #code= from the page's address, and Code's
// Share builds such an address; both are done in Ruby (apps/share_link.rb) ---

const ADDRESS_END = 0xFF; // the count of the event after an address

function tellAddress() {
  sendBytes(ADDRESS, new TextEncoder().encode(location.href).subarray(0, MAX_PASTE_BYTES));
  sendEvent((ADDRESS << 24) | (ADDRESS_END << 16), 0);
}

// When the browser refuses the clipboard, a share link RubyOS copied goes to the address bar.
function showLinkInstead(text) {
  if (!text.startsWith(`${location.href.split(/[?#]/)[0]}#code=`)) return;
  history.replaceState(null, '', text);
  showStatus('The browser did not allow writing the clipboard: the link is in the address bar.');
  setTimeout(() => showStatus(''), 6000);
}

// someone opened another share link in this tab: only the part after # changed, so the page stays
window.addEventListener('hashchange', () => {
  if (desktopUp) tellAddress();
});

document.getElementById('paste')?.addEventListener('click', async () => {
  try {
    pasteText(await navigator.clipboard.readText());
  } catch {
    showStatus('The browser did not allow reading the clipboard.');
    setTimeout(() => showStatus(''), 3000);
  }
});

document.getElementById('fullscreen')?.addEventListener('click', () => {
  canvas.parentElement.requestFullscreen().then(() => canvas.focus());
});

// --- the screen ---

function drawScreen() {
  const screen = new Uint32Array(memoryBuffer(), (mailbox - (WIDTH * HEIGHT)) * 4, WIDTH * HEIGHT);
  for (let i = 0; i < imagePixels.length; i += 1) {
    const pixel = screen[i]; // 0x00RRGGBB; the canvas wants R, G, B, A in memory order
    imagePixels[i] = 0xFF000000 | ((pixel & 0xFF) << 16) | (pixel & 0xFF00) | ((pixel >>> 16) & 0xFF);
  }
  context.putImageData(image, 0, 0);
}

let desktopUp = false;
window.rubyosDesktopUp = () => desktopUp; // for tests

function frame() {
  if (memoryBuffer() && mailbox < 0) {
    mailbox = locateMailbox(words());
    if (mailbox >= 0) showStatus('The kernel is up. Painting the wallpaper and the window chrome, in Ruby…');
  }
  if (mailbox >= 0 && !desktopUp && words()[mailbox + STAGE] === DESKTOP_UP) {
    desktopUp = true;
    showStatus('');
    tellAddress();
  }
  if (desktopUp) {
    drawScreen();
    if (pointerMoved) sendMouse();
    fillRing();
    shareCopiedText();
    openRequestedUrl();
  }
  requestAnimationFrame(frame);
}
