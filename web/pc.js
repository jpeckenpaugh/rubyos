// Boots the RubyOS PC kernel in QEMU compiled to WebAssembly (QEMU Wasm):
// every x86 instruction is emulated. desktop.js shows the screen and passes
// input on; QEMU's own ways in, the monitor and the serial port, are slow to
// pass input on in QEMU Wasm.
import initEmscriptenModule from './qemu/out.js';
import { WIDTH, HEIGHT, SIGNATURE, connect, showStatus } from './desktop.js?v=0.3.3';

const SERIAL = new URLSearchParams(location.search).has('serial'); // ?serial shows the kernel's log
const ROMS = ['bios-256k.bin', 'vgabios-stdvga.bin', 'kvmvapic.bin', 'linuxboot_dma.bin', 'multiboot_dma.bin'];

async function fetchBytes(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`${url}: ${response.status}`);
  return new Uint8Array(await response.arrayBuffer());
}

// --- the console: QEMU's stdio, with the kernel's serial log when ?serial is given ---

const terminal = new Terminal({ rows: 12, cols: 110, fontSize: 12, convertEol: true });
terminal.open(document.getElementById('console'));
const { master, slave } = openpty();
terminal.loadAddon(master);

// --- the screen is somewhere in the emulated machine's video memory ---

let qemu = null;
let searchFrom = 0;
const SEARCH_CHUNK = 16 * 1024 * 1024; // words per animation frame, so the page stays responsive

// looks for HostLink's marker in the next part of the heap; -1 until it is there
function searchMailbox(memory) {
  const complement = (SIGNATURE ^ 0xFFFFFFFF) >>> 0;
  const end = Math.min(searchFrom + SEARCH_CHUNK, memory.length - 4);
  for (let i = searchFrom; i < end; i += 1) {
    if (memory[i] === SIGNATURE && memory[i + 1] === complement && memory[i + 2] === WIDTH && memory[i + 3] === HEIGHT) {
      return i;
    }
  }
  searchFrom = end >= memory.length - 4 ? 0 : end;
  return -1;
}

// --- boot ---

async function boot() {
  showStatus('Downloading QEMU (about 45 MB) and the RubyOS kernel…');
  const [kernel, ...roms] = await Promise.all([fetchBytes('rubyos.elf'), ...ROMS.map((name) => fetchBytes(`rom/${name}`))]);
  showStatus('Starting the emulator and booting the kernel…');
  qemu = await initEmscriptenModule({
    arguments: [
      '-M', 'pc', '-m', '512M', '-accel', 'tcg,tb-size=500', '-L', '/rom',
      '-kernel', '/rubyos.elf', '-vga', 'std', '-display', 'none', '-nic', 'none',
      '-serial', SERIAL ? 'stdio' : 'none', '-monitor', 'none',
    ],
    locateFile: (path) => new URL(`qemu/${path}`, location.href).href,
    mainScriptUrlOrBlob: new URL('qemu/out.js', location.href).href,
    pty: slave,
    preRun: [(module) => {
      module.FS.mkdir('/rom');
      ROMS.forEach((name, i) => module.FS.writeFile(`/rom/${name}`, roms[i]));
      module.FS.writeFile('/rubyos.elf', kernel);
    }],
  });
}

connect({ buffer: () => qemu && qemu.HEAPU8.buffer, locate: searchMailbox });
boot().catch((error) => showStatus(`Could not start: ${error.message}`));
