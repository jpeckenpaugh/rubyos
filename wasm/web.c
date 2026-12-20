/* RubyOS on WebAssembly: what kernel.c and boot.S are on the PC.
 *
 * There the kernel boots the CPU, pages memory and answers the system calls
 * of the C library. Here the browser's engine does all of that, and this
 * file only has to be the machine the Ruby drivers talk to (lib/hw.rb): a
 * screen in memory, a clock, a sound card (sound.c), a hard disk (disk.c), a network card (net.c)
 * and the few I/O ports they ask. Nothing is emulated instruction by
 * instruction: the Ruby is compiled to WebAssembly
 * and runs as such, in a worker (web/kernel-worker.js).
 *
 * The page shares the worker's memory. It draws the screen from it and
 * writes keyboard and mouse events into HostLink's ring behind the screen
 * (lib/host_link.rb), as it does for the PC kernel in QEMU.
 */
#include <emscripten.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <malloc.h>
#include "sound.h"
#include "disk.h"
#include "net.h"
#include <math.h>
#include <emscripten/heap.h>

#define VGA_DEVICE (2 << 3)          /* 00:02.0, where QEMU puts its VGA card */
#define VGA_ID 0x11111234u           /* device 1111, vendor 1234 */

static uint8_t *screen;              /* the framebuffer, and HostLink's mailbox behind it */
static int32_t wake;                 /* the page notifies this cell when there is input */
static volatile int32_t timer_due;   /* the page sets this a few times a second: the timer interrupt */
extern volatile int sp_sig_pending_flag; /* the runtime's "look at the signals" flag, set by the page with it */
static uint8_t pit_answer[3];        /* the timer's latched status and count, for the next reads */
static int pit_answers;
static uint32_t pci_address;
static int cmos_register;
static char serial_line[512];
static int serial_length;

EM_JS(void, host_log, (const char *line), { Module.kernelLog(UTF8ToString(Number(line))); });
/* tells the page where the screen and the cell to wake the kernel by are */
EM_JS(void, host_screen_ready, (void *screen_address, void *wake_cell, void *timer_cell, void *signal_cell, void *sound,
                                void *disk, void *net), {
  Module.screenReady(wasmMemory, Number(screen_address), Number(wake_cell), Number(timer_cell), Number(signal_cell),
                     Number(sound), Number(disk), Number(net));
});
EM_JS(void, host_reboot, (void), { Module.reboot(); });
EM_JS(int, host_stdout_byte, (void), { return Module.stdoutBytes.length ? Module.stdoutBytes.shift() : -1; });
/* sleeps until the page has input, or for at most this long: a worker may block */
EM_JS(void, host_sleep, (int32_t *cell, double milliseconds), {
  Atomics.wait(HEAP32, Number(cell) / 4, 0, milliseconds);
});

static int bcd(int value) { return ((value / 10) << 4) | (value % 10); }

/* the hardware clock, as the CMOS chip gives it: BCD, 24 hours, UTC */
static int cmos_read(void) {
  time_t now = time(NULL);
  struct tm *utc = gmtime(&now);
  switch (cmos_register) {
  case 0: return bcd(utc->tm_sec);
  case 2: return bcd(utc->tm_min);
  case 4: return bcd(utc->tm_hour);
  case 6: return utc->tm_wday + 1;
  case 7: return bcd(utc->tm_mday);
  case 8: return bcd(utc->tm_mon + 1);
  case 9: return bcd(utc->tm_year % 100);
  case 0x32: return bcd(19 + utc->tm_year / 100);
  case 0x0B: return 0x02;            /* status B: 24 hours, BCD */
  default: return 0;
  }
}

/* two PCI devices: the screen, whose memory is wherever hw_map says, and the sound card */
static uint32_t pci_read(void) {
  int device = (pci_address >> 8) & 0xFF, offset = pci_address & 0xFC;
  if ((pci_address >> 16) & 0xFF) return 0xFFFFFFFFu; /* all on bus 0 */
  if (device == SOUND_PCI_DEVICE) return sound_pci_read(offset);
  if (device == NET_PCI_DEVICE) return net_pci_read(offset);
  if (device != VGA_DEVICE) return 0xFFFFFFFFu;
  if (offset == 0) return VGA_ID;
  if (offset == 8) return 0x03000000u; /* class: display, VGA */
  return 0;
}

#define PIT_RELOAD (1193182 / 100)    /* the divisor RubyOS.main programs: 100 ticks a second */

/* The timer chip's read-back of channel 0: how far into the current tick we
   are, as its counter shows it (it counts down by two, twice a tick, and the
   status says which half). System Monitor measures idle time with it. */
static void pit_latch(void) {
  double into_tick = fmod(emscripten_get_now(), 10) / 10;
  int first_half = into_tick < 0.5;
  int count = PIT_RELOAD - (int)(2 * (first_half ? into_tick : into_tick - 0.5) * PIT_RELOAD);
  pit_answer[0] = first_half ? 0x80 : 0;
  pit_answer[1] = count & 0xFF;
  pit_answer[2] = count >> 8;
  pit_answers = 3;
}

static void serial_write(int byte) {
  if (byte != '\n' && serial_length < (int)sizeof serial_line - 1) { serial_line[serial_length++] = byte; return; }
  serial_line[serial_length] = 0;
  serial_length = 0;
  host_log(serial_line);
}

/* The timer interrupt, as far as there is one. On the PC the timer delivers
   SIGALRM a few times a second, and the interpreter's trap looks whether
   Ctrl+C was pressed (Fluxpinel::STOP_TRAP). Nothing can interrupt a wasm
   thread, so the page raises two flags in the shared memory instead, and the
   runtime's next safe point calls this (wasm/build-rt.sh). */
void rubyos_host_signals(void) {
  struct sigaction current;
  if (!__atomic_exchange_n(&timer_due, 0, __ATOMIC_SEQ_CST)) return;
  if (sigaction(SIGALRM, NULL, &current) != 0) return;
  if (current.sa_handler != SIG_DFL && current.sa_handler != SIG_IGN) current.sa_handler(SIGALRM);
}

/* ---- the hardware, as seen by Ruby through ffi_func ---- */

void hw_outb(long port, long value) {
  if (sound_port(port)) sound_out(port, value);
  else if (disk_port(port)) disk_out(port, value);
  else if (net_port(port)) net_out(port, value);
  else if (port == 0x3F8) serial_write(value);
  else if (port == 0x70) cmos_register = value & 0x7F;
  else if (port == 0x43 && value == 0xC2) pit_latch();
  else if (port == 0x64 && value == 0xFE) host_reboot();
}

long hw_inb(long port) {
  if (sound_port(port)) return sound_in(port);
  if (disk_port(port)) return disk_in(port);
  if (net_port(port)) return net_in(port);
  switch (port) {
  case 0x3FD: return 0x20;           /* serial: ready to send */
  case 0x71: return cmos_read();
  case 0x40: return pit_answers ? pit_answer[3 - pit_answers--] : 0;
  case 0x60: case 0x64: return 0xFF; /* no PS/2 controller: input comes through HostLink */
  default: return 0xFF;              /* nothing there: an empty bus reads ones */
  }
}

/* (the graphics mode's registers are written too: the mode is the canvas's) */
void hw_outw(long port, long value) {
  if (sound_port(port)) sound_out(port, value);
  else if (disk_port(port)) disk_out(port, value);
  else if (net_port(port)) net_out(port, value);
}

long hw_inw(long port) {
  if (sound_port(port)) return sound_in(port);
  if (net_port(port)) return net_in(port);
  return disk_port(port) ? disk_in(port) : 0xFFFF;
}

void hw_outl(long port, long value) {
  if (sound_port(port)) sound_out(port, value);
  else if (net_port(port)) net_out(port, value);
  else if (port == 0xCF8) pci_address = value;
}

long hw_inl(long port) {
  if (sound_port(port)) return sound_in(port);
  if (net_port(port)) return net_in(port);
  return port == 0xCFC ? pci_read() : 0xFFFFFFFFl;
}

void hw_poke8(long address, long value) { *(volatile uint8_t *)address = value; }
long hw_peek8(long address) { return *(volatile uint8_t *)address; }
void hw_poke16(long address, long value) { *(volatile uint16_t *)address = value; }
long hw_peek16(long address) { return *(volatile uint16_t *)address; }
void hw_poke32(long address, long value) { *(volatile uint32_t *)address = value; }
long hw_peek32(long address) { return *(volatile uint32_t *)address; }
void hw_poke64(long address, long value) { *(volatile uint64_t *)address = value; }

void hw_sti(void) {}
long hw_ticks(void) { return (long)(emscripten_get_now() / 10); } /* 100 a second, as the PC's timer */
/* Sleeps until the next tick of the 100 Hz timer, as hlt until the timer's
   interrupt, or until the page has input. */
void hw_hlt(void) {
  long tick = hw_ticks();
  __atomic_store_n(&wake, 0, __ATOMIC_SEQ_CST);
  while (hw_ticks() == tick && !__atomic_load_n(&wake, __ATOMIC_SEQ_CST))
    host_sleep(&wake, 10.5 - fmod(emscripten_get_now(), 10));
}
long hw_key(void) { return -1; }
long hw_mouse(void) { return -1; }

/* the screen's memory, whatever address the card claims */
long hw_map(long physical, long length) {
  (void)physical;
  if (!screen) {
    screen = calloc(1, length);
    host_screen_ready(screen, &wake, (void *)&timer_due, (void *)&sp_sig_pending_flag, sound_cells(), disk_cells(), net_cells());
  }
  return (long)screen;
}

static long viewport_from_env(const char *name, long fallback, long minimum, long maximum) {
  const char *value = getenv(name);
  if (!value) return fallback;
  long parsed = atol(value);
  if (parsed < minimum) parsed = minimum;
  if (parsed > maximum) parsed = maximum;
  return parsed;
}

long hw_viewport_width(void) {
  return viewport_from_env("RUBYOS_VIEWPORT_WIDTH", 1280, 200, 1600);
}

long hw_viewport_height(void) {
  return viewport_from_env("RUBYOS_VIEWPORT_HEIGHT", 720, 120, 2000);
}

/* the screen is what hw_map gives; there is no boot loader and no firmware framebuffer */
long hw_map_screen(long physical, long length) { return hw_map(physical, length); }
long hw_boot_info(long field) { (void)field; return 0; }

/* memory a device reads by itself: here any memory will do, the page sees all of it */
long hw_dma(long length) { return (long)calloc(1, length); }
long hw_stdout(void) { fflush(stdout); return host_stdout_byte(); }

/* 0: memory there is, 1: memory in use, 2: page faults, 3: in how many pieces */
long hw_stat(long what) {
  if (what == 0) return (long)emscripten_get_heap_max();
  if (what == 1) return (long)mallinfo().uordblks;
  if (what == 3) return 1;            /* the heap is one piece */
  return 0;
}

/* no local APIC and no boot loader here: lib/timer.rb keeps the PIT's ticks, which hw_ticks gives */
long hw_rdmsr(long msr) { (void)msr; return 0; }
void hw_wrmsr(long msr, long value) { (void)msr; (void)value; }
long hw_multiboot(void) { return 0; }
