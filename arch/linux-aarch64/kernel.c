/* RubyOS AArch64 Linux userspace layer.
 *
 * This is the machine the Ruby drivers talk to (lib/hw.rb, lib/linux.rb) when
 * RubyOS runs as an ordinary static Linux process instead of owning the CPU.
 * It replaces arch/aarch64/kernel.c and boot.S for the linux-aarch64 target:
 * musl supplies _start, TLS and the system calls; this file supplies the
 * screen (/dev/fb0), keyboard/mouse/tablet (/dev/input/event*), a file-backed
 * disk, the 100 Hz timer (SIGALRM), and the PC port stubs the drivers poll.
 */
#define _GNU_SOURCE
#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <signal.h>
#include <poll.h>
#include <dirent.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/resource.h>

typedef uint64_t u64;
typedef uint32_t u32;
typedef uint16_t u16;
typedef uint8_t u8;

#define LINUX_TICK_NS 10000000L /* 100 Hz */
#define LINUX_DISK_BYTES (16ULL * 1024 * 1024)
#define LINUX_SECTOR_BYTES 512

/* ---- logging (stderr is the host's serial console) ---- */
static void log_msg(const char *fmt, ...) {
  char buf[320];
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(buf, sizeof buf, fmt, ap);
  va_end(ap);
  if (n <= 0) return;
  if (n > (int)sizeof buf) n = (int)sizeof buf;
  ssize_t w = write(2, buf, (size_t)n);
  (void)w;
}

/* ---- 100 Hz timer: SIGALRM, armed only once a real handler is installed ----
 *
 * Spinel's trap('ALRM') installs its own handler through sigaction; the link
 * wraps sigaction so that:
 *   - a SIG_DFL request for SIGALRM becomes a no-op (an alarm must never kill
 *     the process before Ruby has trapped it),
 *   - once a real handler is installed, the 10 ms interval timer is started.
 * The timer keeps firing while Ruby runs, and the handler's delivery wakes
 * hw_hlt()'s ppoll with EINTR.
 */
static volatile sig_atomic_t alarm_handler_ready;
static int alarm_armed;

static void alarm_noop(int sig) { (void)sig; }

static void arm_alarm_timer(void) {
  if (alarm_armed) return;
  struct itimerval it;
  memset(&it, 0, sizeof it);
  it.it_interval.tv_sec = 0;
  it.it_interval.tv_usec = 10000;
  it.it_value = it.it_interval;
  if (setitimer(ITIMER_REAL, &it, NULL) == 0) alarm_armed = 1;
}

extern int __real_sigaction(int, const struct sigaction *, struct sigaction *);

int __wrap_sigaction(int signum, const struct sigaction *act, struct sigaction *oldact) {
  if (signum != SIGALRM || act == NULL) return __real_sigaction(signum, act, oldact);

  struct sigaction copy = *act;
  int was_default = copy.sa_handler == SIG_DFL;
  if (was_default) {
    copy.sa_handler = alarm_noop;
    copy.sa_flags &= ~SA_SIGINFO;
  }
  int r = __real_sigaction(signum, &copy, oldact);
  if (r == 0 && !was_default && copy.sa_handler != SIG_IGN && copy.sa_handler != alarm_noop) {
    alarm_handler_ready = 1;
    arm_alarm_timer();
  }
  return r;
}

/* ---- stdout: a pipe whose write end is fd 1, read by hw_stdout() ---- */
static int stdout_read_fd = -1;

static void init_stdout_pipe(void) {
  int p[2];
  if (pipe(p) != 0) return;
#ifndef F_SETPIPE_SZ
#define F_SETPIPE_SZ 1031
#endif
  /* Grow the pipe to at least 1 MiB where the kernel allows it. */
  (void)fcntl(p[1], F_SETPIPE_SZ, 1 << 20);
  int flags = fcntl(p[0], F_GETFL, 0);
  if (flags >= 0) (void)fcntl(p[0], F_SETFL, flags | O_NONBLOCK);
  if (dup2(p[1], STDOUT_FILENO) < 0) {
    close(p[0]);
    close(p[1]);
    return;
  }
  close(p[1]);
  stdout_read_fd = p[0];
}

/* ---- /dev/fb0 framebuffer (32 bpp XRGB8888) ---- */
struct fb_bitfield {
  u32 offset;
  u32 length;
  u32 msb_right;
};

struct fb_var_screeninfo {
  u32 xres, yres, xres_virtual, yres_virtual, xoffset, yoffset;
  u32 bits_per_pixel, grayscale;
  struct fb_bitfield red, green, blue, transp;
  u32 nonstd, activate, height, width, accel_flags;
  u32 pixclock, left_margin, right_margin, upper_margin, lower_margin;
  u32 hsync_len, vsync_len, sync, vmode, rotate, colorspace;
  u32 reserved[4];
};

struct fb_fix_screeninfo {
  char id[16];
  unsigned long smem_start;
  u32 smem_len, type, type_aux, visual;
  u16 xpanstep, ypanstep, ywrapstep;
  u32 line_length;
  unsigned long mmio_start;
  u32 mmio_len, accel;
  u16 capabilities;
  u16 reserved[2];
};

#define FBIOGET_VSCREENINFO 0x4600
#define FBIOPUT_VSCREENINFO 0x4601
#define FBIOGET_FSCREENINFO 0x4602
#define KWFB_IOCTL_DESIRED 0x46F0

static int fb_fd = -1;
static void *fb_ptr;
static size_t fb_map_len;
static long fb_pitch;
static long fb_width, fb_height;
static u64 boot_fb[11];
static long screen_w = 1280, screen_h = 720;
static int resize_pending;
static u32 resize_width, resize_height;

static long viewport_from_env(const char *name, long fallback, long minimum, long maximum) {
  const char *value = getenv(name);
  if (!value) return fallback;
  long parsed = atol(value);
  if (parsed < minimum) parsed = minimum;
  if (parsed > maximum) parsed = maximum;
  return parsed;
}

/* Map the current /dev/fb0 mode into fb_ptr and publish it through boot_fb. */
static int fb_refresh_geometry(int fd, int announce) {
  struct fb_var_screeninfo var;
  struct fb_fix_screeninfo fix;
  memset(&var, 0, sizeof var);
  memset(&fix, 0, sizeof fix);
  if (ioctl(fd, FBIOGET_VSCREENINFO, &var) != 0 || ioctl(fd, FBIOGET_FSCREENINFO, &fix) != 0 ||
      var.bits_per_pixel != 32 || var.xres == 0 || var.yres == 0)
    return 0;
  long pitch = (long)fix.line_length;
  if (pitch <= 0) pitch = (long)var.xres_virtual * 4;
  if (pitch < (long)var.xres * 4) pitch = (long)var.xres * 4;
  size_t bytes = (size_t)pitch * (size_t)(var.yres_virtual ? var.yres_virtual : var.yres);
  void *p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (p == MAP_FAILED) return 0;
  if (fb_ptr && fb_map_len) munmap(fb_ptr, fb_map_len);
  fb_ptr = p;
  fb_map_len = bytes;
  fb_pitch = pitch;
  fb_width = var.xres;
  fb_height = var.yres;
  boot_fb[0] = (u64)(uintptr_t)p;
  boot_fb[1] = (u64)pitch;
  boot_fb[2] = (u64)var.xres;
  boot_fb[3] = (u64)var.yres;
  boot_fb[4] = 32;
  boot_fb[5] = var.red.offset;
  boot_fb[6] = var.red.length;
  boot_fb[7] = var.green.offset;
  boot_fb[8] = var.green.length;
  boot_fb[9] = var.blue.offset;
  boot_fb[10] = var.blue.length;
  screen_w = fb_width;
  screen_h = fb_height;
  if (announce)
    log_msg("linux: fb0 %ldx%ld, pitch %ld, r/g/b at %u/%u/%u\n", fb_width, fb_height, fb_pitch,
            var.red.offset, var.green.offset, var.blue.offset);
  return 1;
}

static void init_framebuffer(void) {
  int fd = open("/dev/fb0", O_RDWR | O_CLOEXEC);
  if (fd >= 0) {
    if (fb_refresh_geometry(fd, 1)) {
      fb_fd = fd;
    } else {
      log_msg("linux: fb0 is not a usable 32bpp framebuffer\n");
      close(fd);
    }
  } else {
    log_msg("linux: no /dev/fb0 (%s); drawing into memory\n", strerror(errno));
  }
  if (!fb_ptr) {
    screen_w = viewport_from_env("RUBYOS_VIEWPORT_WIDTH", 1280, 200, 1600);
    screen_h = viewport_from_env("RUBYOS_VIEWPORT_HEIGHT", 720, 120, 2000);
  }
}

/* Ask the host (through kwfb's private ioctl) whether it wants another mode. */
static void poll_desired_mode(void) {
  if (fb_fd < 0 || resize_pending) return;
  u32 mode = 0;
  if (ioctl(fb_fd, KWFB_IOCTL_DESIRED, &mode) != 0 || mode == 0) return;
  u32 w = mode >> 16, h = mode & 0xffff;
  if (w == 0 || h == 0) return;
  if (w != (u32)fb_width || h != (u32)fb_height) {
    resize_width = w;
    resize_height = h;
    resize_pending = 1;
  }
}

long hw_resize_pending(void) {
  return resize_pending ? (long)(((u32)resize_width << 16) | resize_height) : 0;
}

/* Apply the pending host mode: unmap, FBIOPUT_VSCREENINFO, map the new buffer. */
long hw_resize_apply(void) {
  if (fb_fd < 0 || !resize_pending) return 0;
  u32 w = resize_width, h = resize_height;
  resize_pending = 0;
  struct fb_var_screeninfo var;
  memset(&var, 0, sizeof var);
  if (ioctl(fb_fd, FBIOGET_VSCREENINFO, &var) != 0) return 0;
  if (fb_ptr && fb_map_len) {
    munmap(fb_ptr, fb_map_len);
    fb_ptr = NULL;
    fb_map_len = 0;
  }
  var.xres = w;
  var.yres = h;
  var.xres_virtual = w;
  var.yres_virtual = h;
  var.xoffset = 0;
  var.yoffset = 0;
  var.bits_per_pixel = 32;
  var.activate = 0; /* FB_ACTIVATE_NOW */
  if (ioctl(fb_fd, FBIOPUT_VSCREENINFO, &var) != 0) {
    log_msg("linux: fb0 resize to %ux%u failed: %s\n", w, h, strerror(errno));
    fb_refresh_geometry(fb_fd, 0);
    return 0;
  }
  if (!fb_refresh_geometry(fb_fd, 1)) {
    log_msg("linux: fb0 remap after resize failed\n");
    return 0;
  }
  return (long)(((u32)fb_width << 16) | (u32)fb_height);
}

/* ---- Linux evdev input -> the PS/2 rings lib/input.rb decodes ---- */
#define EV_SYN 0x00
#define EV_KEY 0x01
#define EV_REL 0x02
#define EV_ABS 0x03
#define SYN_REPORT 0
#define REL_X 0
#define REL_Y 1
#define REL_HWHEEL 6
#define REL_WHEEL 8
#define ABS_X 0
#define ABS_Y 1
#define BTN_LEFT 0x110
#define BTN_RIGHT 0x111
#define BTN_MIDDLE 0x112
#define BTN_TOUCH 0x14a

#define KEY_RING_SIZE 1024
#define MOUSE_RING_SIZE 1024
#define MAX_INPUT_DEVS 16

/* musl's sys/ioctl.h has _IOC; the image has no linux/input.h. */
#define EVIOCGBIT(ev, len) _IOC(_IOC_READ, 'E', 0x20 + (ev), len)
#define EVIOCGABS(abs) _IOC(_IOC_READ, 'E', 0x40 + (abs), sizeof(struct input_absinfo))
#define EVIOCGNAME(len) _IOC(_IOC_READ, 'E', 0x06, len)

struct input_absinfo {
  int32_t value, minimum, maximum, fuzz, flat, resolution;
};

struct linux_input_event {
  long tv_sec;
  long tv_usec;
  uint16_t type;
  uint16_t code;
  int32_t value;
};
_Static_assert(sizeof(struct linux_input_event) == 24, "Linux input_event is 24 bytes on AArch64");

struct input_dev {
  int fd;
  int has_abs;
  int abs_min_x, abs_max_x, abs_min_y, abs_max_y;
  int abs_raw_x, abs_raw_y;
  int abs_seen_x, abs_seen_y;
  int abs_pos_x, abs_pos_y;
};

static struct input_dev input_devs[MAX_INPUT_DEVS];
static int input_dev_count;
static int stdin_done;

static u8 key_ring[KEY_RING_SIZE];
static u32 key_rd, key_wr;
static u8 mouse_ring[MOUSE_RING_SIZE];
static u32 mouse_rd, mouse_wr;
static u8 mouse_buttons, mouse_buttons_sent;
static int mouse_pending_dx, mouse_pending_dy;
static int mouse_wheel; /* drained; a 3-byte PS/2 packet carries no wheel */

static int key_space(void) { return KEY_RING_SIZE - (int)(key_wr - key_rd); }
static void key_put(u8 b) {
  if (key_wr - key_rd < KEY_RING_SIZE) key_ring[key_wr++ & (KEY_RING_SIZE - 1)] = b;
}
static void key_emit_scancode(u8 scan, int ext, int release) {
  if (key_space() < (ext ? 2 : 1)) return;
  if (ext) key_put(0xE0);
  key_put(release ? (u8)(scan | 0x80) : scan);
}

/* Linux evdev KEY_* code to PS/2 Set 1 scancode (same map as the bare-metal
   AArch64 virtio-input port). Codes 1..83 line up with Set 1; navigation and
   the extra modifiers use the E0 prefix. */
static int linux_key_to_ps2(u16 code, u8 *scan, int *ext) {
  *ext = 0;
  if (code >= 1 && code <= 83) {
    *scan = (u8)code;
    return 1;
  }
  switch (code) {
  case 86:  *scan = 0x56; return 1;           /* KEY_102ND */
  case 87:  *scan = 0x57; return 1;           /* KEY_F11 */
  case 88:  *scan = 0x58; return 1;           /* KEY_F12 */
  case 96:  *scan = 0x1C; *ext = 1; return 1; /* KEY_KPENTER */
  case 97:  *scan = 0x1D; *ext = 1; return 1; /* KEY_RIGHTCTRL */
  case 98:  *scan = 0x35; *ext = 1; return 1; /* KEY_KPSLASH */
  case 100: *scan = 0x38; *ext = 1; return 1; /* KEY_RIGHTALT */
  case 102: *scan = 0x47; *ext = 1; return 1; /* KEY_HOME */
  case 103: *scan = 0x48; *ext = 1; return 1; /* KEY_UP */
  case 104: *scan = 0x49; *ext = 1; return 1; /* KEY_PAGEUP */
  case 105: *scan = 0x4B; *ext = 1; return 1; /* KEY_LEFT */
  case 106: *scan = 0x4D; *ext = 1; return 1; /* KEY_RIGHT */
  case 107: *scan = 0x4F; *ext = 1; return 1; /* KEY_END */
  case 108: *scan = 0x50; *ext = 1; return 1; /* KEY_DOWN */
  case 109: *scan = 0x51; *ext = 1; return 1; /* KEY_PAGEDOWN */
  case 110: *scan = 0x52; *ext = 1; return 1; /* KEY_INSERT */
  case 111: *scan = 0x53; *ext = 1; return 1; /* KEY_DELETE */
  case 125: *scan = 0x5B; *ext = 1; return 1; /* KEY_LEFTMETA */
  case 126: *scan = 0x5C; *ext = 1; return 1; /* KEY_RIGHTMETA */
  case 127: *scan = 0x5D; *ext = 1; return 1; /* KEY_COMPOSE */
  }
  return 0;
}

static void input_handle_key(u16 code, u32 value) {
  if (code == BTN_LEFT || code == BTN_TOUCH) {
    if (value) mouse_buttons |= 1; else mouse_buttons &= (u8)~1u;
    return;
  }
  if (code == BTN_RIGHT) {
    if (value) mouse_buttons |= 2; else mouse_buttons &= (u8)~2u;
    return;
  }
  if (code == BTN_MIDDLE) {
    if (value) mouse_buttons |= 4; else mouse_buttons &= (u8)~4u;
    return;
  }
  if (code >= 0x100) return; /* other pointer buttons / keys */

  u8 scan;
  int ext;
  if (!linux_key_to_ps2(code, &scan, &ext)) return;
  if (value == 0) key_emit_scancode(scan, ext, 1);
  else key_emit_scancode(scan, ext, 0); /* press or repeat */
}

static void mouse_put(u8 b) { mouse_ring[mouse_wr++ & (MOUSE_RING_SIZE - 1)] = b; }
static void mouse_put_packet(u8 flags, u8 dx, u8 dy) {
  if (mouse_wr - mouse_rd + 3 > MOUSE_RING_SIZE) return;
  mouse_put(flags);
  mouse_put(dx);
  mouse_put(dy);
}

static void mouse_flush(void) {
  int dx = mouse_pending_dx;
  int dy = -mouse_pending_dy; /* Linux REL_Y grows down; PS/2 dy grows up */
  mouse_pending_dx = 0;
  mouse_pending_dy = 0;
  mouse_wheel = 0;
  if (dx == 0 && dy == 0 && mouse_buttons == mouse_buttons_sent) return;
  for (;;) {
    int sx = dx, sy = dy;
    if (sx > 127) sx = 127; else if (sx < -127) sx = -127;
    if (sy > 127) sy = 127; else if (sy < -127) sy = -127;
    u8 flags = (u8)(0x08 | (mouse_buttons & 7));
    if (sx < 0) flags |= 0x10;
    if (sy < 0) flags |= 0x20;
    mouse_put_packet(flags, (u8)(sx & 0xFF), (u8)(sy & 0xFF));
    dx -= sx;
    dy -= sy;
    if (dx == 0 && dy == 0) break;
  }
  mouse_buttons_sent = mouse_buttons;
}

static int abs_scale(int v, int min, int max, int extent) {
  if (max <= min || extent <= 1) return 0;
  if (v < min) v = min; else if (v > max) v = max;
  return (int)(((long long)(v - min) * (extent - 1)) / (max - min));
}

static void input_handle_event(struct input_dev *d, u16 type, u16 code, u32 value) {
  int ival = (int)value;
  switch (type) {
  case EV_KEY:
    input_handle_key(code, value);
    break;
  case EV_REL:
    if (code == REL_X) mouse_pending_dx += ival;
    else if (code == REL_Y) mouse_pending_dy += ival;
    else if (code == REL_WHEEL) mouse_wheel += ival;
    else if (code == REL_HWHEEL) { }
    break;
  case EV_ABS:
    if (!d->has_abs) { /* no ABS_INFO: assume 15-bit */
      d->has_abs = 1;
      d->abs_min_x = d->abs_min_y = 0;
      d->abs_max_x = d->abs_max_y = 0x7fff;
    }
    if (code == ABS_X) { d->abs_raw_x = ival; d->abs_seen_x = 1; }
    else if (code == ABS_Y) { d->abs_raw_y = ival; d->abs_seen_y = 1; }
    break;
  case EV_SYN:
    if (code == SYN_REPORT) {
      if (d->has_abs && (d->abs_seen_x || d->abs_seen_y)) {
        if (d->abs_seen_x) {
          int x = abs_scale(d->abs_raw_x, d->abs_min_x, d->abs_max_x, (int)screen_w);
          mouse_pending_dx += x - d->abs_pos_x;
          d->abs_pos_x = x;
          d->abs_seen_x = 0;
        }
        if (d->abs_seen_y) {
          int y = abs_scale(d->abs_raw_y, d->abs_min_y, d->abs_max_y, (int)screen_h);
          mouse_pending_dy += y - d->abs_pos_y;
          d->abs_pos_y = y;
          d->abs_seen_y = 0;
        }
      }
      mouse_flush();
    }
    break;
  }
}

static int has_bit(const unsigned char *bits, int bit) {
  return (bits[bit / 8] & (1u << (bit % 8))) != 0;
}

static void init_input(void) {
  input_dev_count = 0;
  key_rd = key_wr = 0;
  mouse_rd = mouse_wr = 0;
  mouse_buttons = mouse_buttons_sent = 0;
  mouse_pending_dx = mouse_pending_dy = 0;
  mouse_wheel = 0;

  DIR *dir = opendir("/dev/input");
  if (!dir) {
    log_msg("linux: input: no /dev/input (%s)\n", strerror(errno));
    return;
  }
  struct dirent *ent;
  while ((ent = readdir(dir)) != NULL && input_dev_count < MAX_INPUT_DEVS) {
    if (strncmp(ent->d_name, "event", 5) != 0) continue;
    char path[300];
    snprintf(path, sizeof path, "/dev/input/%s", ent->d_name);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;

    unsigned char evbits[8] = {0}, relbits[8] = {0}, absbits[8] = {0};
    if (ioctl(fd, EVIOCGBIT(0, sizeof evbits), evbits) < 0) {
      close(fd);
      continue;
    }
    int has_key = has_bit(evbits, EV_KEY);
    int has_rel = has_bit(evbits, EV_REL);
    int has_abs = has_bit(evbits, EV_ABS);
    if (has_rel) (void)ioctl(fd, EVIOCGBIT(EV_REL, sizeof relbits), relbits);
    if (has_abs) (void)ioctl(fd, EVIOCGBIT(EV_ABS, sizeof absbits), absbits);

    int is_abs = has_abs && has_bit(absbits, ABS_X) && has_bit(absbits, ABS_Y);
    int is_rel = has_rel && has_bit(relbits, REL_X) && has_bit(relbits, REL_Y);
    if (!is_abs && !is_rel && !has_key) {
      close(fd);
      continue;
    }

    struct input_dev *d = &input_devs[input_dev_count];
    memset(d, 0, sizeof *d);
    d->fd = fd;
    if (is_abs) {
      d->has_abs = 1;
      d->abs_min_x = d->abs_min_y = 0;
      d->abs_max_x = d->abs_max_y = 0x7fff;
      struct input_absinfo ai;
      memset(&ai, 0, sizeof ai);
      if (ioctl(fd, EVIOCGABS(ABS_X), &ai) == 0 && ai.maximum > ai.minimum) {
        d->abs_min_x = ai.minimum;
        d->abs_max_x = ai.maximum;
      }
      memset(&ai, 0, sizeof ai);
      if (ioctl(fd, EVIOCGABS(ABS_Y), &ai) == 0 && ai.maximum > ai.minimum) {
        d->abs_min_y = ai.minimum;
        d->abs_max_y = ai.maximum;
      }
      d->abs_pos_x = (int)screen_w / 2;
      d->abs_pos_y = (int)screen_h / 2;
    }
    input_dev_count++;

    char name[64] = "";
    if (ioctl(fd, EVIOCGNAME(sizeof name - 1), name) >= 0) name[sizeof name - 1] = 0;
    log_msg("linux: input %s: %s%s%s\n", ent->d_name, name[0] ? name : "?",
            is_abs ? " (tablet)" : is_rel ? " (mouse)" : " (keyboard)", "");
  }
  closedir(dir);
  if (input_dev_count == 0) log_msg("linux: input: no evdev devices\n");
}

static void input_poll_all(void) {
  for (int i = 0; i < input_dev_count; i++) {
    struct input_dev *d = &input_devs[i];
    for (;;) {
      struct linux_input_event ev;
      ssize_t n = read(d->fd, &ev, sizeof ev);
      if (n == (ssize_t)sizeof ev) {
        input_handle_event(d, ev.type, ev.code, (u32)ev.value);
      } else if (n < 0 && errno == EINTR) {
        continue;
      } else {
        break;
      }
    }
  }
}

/* ---- file-backed disk: RUBYOS_DISK or disk.img, 16 MiB when new/empty ---- */
static int disk_fd = -1;
static long disk_sectors;

static void init_disk(void) {
  const char *path = getenv("RUBYOS_DISK");
  if (!path || !*path) path = "disk.img";
  int fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
  if (fd < 0) {
    log_msg("linux: disk %s: %s\n", path, strerror(errno));
    return;
  }
  struct stat st;
  if (fstat(fd, &st) != 0) {
    log_msg("linux: disk %s: fstat failed: %s\n", path, strerror(errno));
    close(fd);
    return;
  }
  if (st.st_size == 0) {
    if (ftruncate(fd, (off_t)LINUX_DISK_BYTES) != 0) {
      log_msg("linux: disk %s: cannot size to 16 MiB: %s\n", path, strerror(errno));
      close(fd);
      return;
    }
    st.st_size = (off_t)LINUX_DISK_BYTES;
  }
  disk_fd = fd;
  disk_sectors = (long)(st.st_size / LINUX_SECTOR_BYTES);
  log_msg("linux: disk %s: %ld sectors\n", path, disk_sectors);
}

static int disk_io(long lba, long count, long addr, int writing) {
  if (disk_fd < 0 || lba < 0 || count <= 0 || addr == 0) return 0;
  if (lba > disk_sectors || count > disk_sectors - lba) return 0;
  off_t off = (off_t)lba * LINUX_SECTOR_BYTES;
  size_t left = (size_t)count * LINUX_SECTOR_BYTES;
  u8 *p = (u8 *)(uintptr_t)addr;
  while (left > 0) {
    ssize_t n = writing ? pwrite(disk_fd, p, left, off) : pread(disk_fd, p, left, off);
    if (n < 0) {
      if (errno == EINTR) continue;
      return 0;
    }
    if (n == 0) return 0;
    p += n;
    off += n;
    left -= (size_t)n;
  }
  return 1;
}

/* ---- CMOS clock: BCD, 24 hours, UTC (as the browser port's) ---- */
static int cmos_register;

static int bcd(int value) { return ((value / 10) << 4) | (value % 10); }

static int cmos_read(void) {
  time_t now = time(NULL);
  struct tm utc;
  if (!gmtime_r(&now, &utc)) return 0;
  switch (cmos_register) {
  case 0: return bcd(utc.tm_sec);
  case 2: return bcd(utc.tm_min);
  case 4: return bcd(utc.tm_hour);
  case 6: return utc.tm_wday + 1;
  case 7: return bcd(utc.tm_mday);
  case 8: return bcd(utc.tm_mon + 1);
  case 9: return bcd(utc.tm_year % 100);
  case 0x32: return bcd(19 + utc.tm_year / 100);
  case 0x0B: return 0x02; /* status B: 24 hours, BCD */
  default: return 0;
  }
}

/* ---- the hardware, as seen by Ruby through ffi_func ---- */
long hw_arch(void) { return 3; }

void hw_outb(long p, long v) {
  if (p == 0x3F8) {
    char c = (char)v;
    ssize_t w = write(2, &c, 1);
    (void)w;
    return;
  }
  if (p == 0x70) cmos_register = (int)(v & 0x7F);
}

long hw_inb(long p) {
  if (p == 0x3FD) return 0x60; /* COM1 LSR: THRE | TEMT */
  if (p == 0x71) return cmos_read();
  return 0xFF; /* no PS/2 controller, no PCI config port, empty bus */
}

void hw_outw(long p, long v) { (void)p; (void)v; }
long hw_inw(long p) { (void)p; return 0xFFFF; }
void hw_outl(long p, long v) { (void)p; (void)v; }
long hw_inl(long p) { (void)p; return 0xFFFFFFFFL; }

void hw_poke8(long a, long v) { *(volatile u8 *)(uintptr_t)a = (u8)v; }
long hw_peek8(long a) { return *(volatile u8 *)(uintptr_t)a; }
void hw_poke16(long a, long v) { *(volatile u16 *)(uintptr_t)a = (u16)v; }
long hw_peek16(long a) { return *(volatile u16 *)(uintptr_t)a; }
void hw_poke32(long a, long v) { *(volatile u32 *)(uintptr_t)a = (u32)v; }
long hw_peek32(long a) { return *(volatile u32 *)(uintptr_t)a; }
void hw_poke64(long a, long v) { *(volatile u64 *)(uintptr_t)a = (u64)v; }
long hw_peek64(long a) { return (long)*(volatile u64 *)(uintptr_t)a; }

void hw_sti(void) {
  if (alarm_handler_ready) arm_alarm_timer();
}

void hw_hlt(void) {
  struct timespec ts;
  poll_desired_mode();
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return;
  long long now_ns = (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
  long long wait_ns = LINUX_TICK_NS - (now_ns % LINUX_TICK_NS);
  if (wait_ns <= 0) wait_ns = 1;

  struct pollfd pfds[1 + MAX_INPUT_DEVS];
  nfds_t n = 0;
  if (!stdin_done) {
    pfds[n].fd = STDIN_FILENO;
    pfds[n].events = POLLIN;
    pfds[n].revents = 0;
    n++;
  }
  for (int i = 0; i < input_dev_count; i++) {
    pfds[n].fd = input_devs[i].fd;
    pfds[n].events = POLLIN;
    pfds[n].revents = 0;
    n++;
  }
  struct timespec timeout;
  timeout.tv_sec = (time_t)(wait_ns / 1000000000LL);
  timeout.tv_nsec = (long)(wait_ns % 1000000000LL);
  int r = ppoll(pfds, n, &timeout, NULL);
  if (r > 0 && !stdin_done && (pfds[0].revents & (POLLIN | POLLHUP | POLLERR))) {
    char buf[256];
    ssize_t got = read(STDIN_FILENO, buf, sizeof buf);
    if (got <= 0 && !(got < 0 && (errno == EINTR || errno == EAGAIN))) stdin_done = 1;
  }
}

long hw_ticks(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
  return (long)((long long)ts.tv_sec * 100 + ts.tv_nsec / LINUX_TICK_NS);
}

long hw_key(void) {
  input_poll_all();
  if (key_rd == key_wr) return -1;
  return (long)key_ring[key_rd++ & (KEY_RING_SIZE - 1)];
}

long hw_mouse(void) {
  input_poll_all();
  if (mouse_rd == mouse_wr) return -1;
  return (long)mouse_ring[mouse_rd++ & (MOUSE_RING_SIZE - 1)];
}

long hw_map(long phys, long len) { (void)phys; (void)len; return 0; }
long hw_map_screen(long phys, long len) {
  (void)phys;
  (void)len;
  return fb_ptr ? (long)(uintptr_t)fb_ptr : 0;
}

long hw_boot_info(long n) {
  return (n >= 0 && n < 11) ? (long)boot_fb[n] : 0;
}

long hw_viewport_width(void) { return screen_w; }
long hw_viewport_height(void) { return screen_h; }

long hw_dma(long len) {
  if (len <= 0) return 0;
  void *p = calloc(1, (size_t)len);
  return (long)(uintptr_t)p;
}

long hw_stat(long what) {
  if (what == 0) {
    long pages = sysconf(_SC_PHYS_PAGES);
    long page = sysconf(_SC_PAGESIZE);
    return pages > 0 && page > 0 ? (long)((long long)pages * page) : 0;
  }
  if (what == 1) {
    FILE *f = fopen("/proc/self/statm", "r");
    if (!f) return 0;
    long total = 0, resident = 0;
    int got = fscanf(f, "%ld %ld", &total, &resident);
    fclose(f);
    long page = sysconf(_SC_PAGESIZE);
    return got >= 2 && page > 0 ? (long)((long long)resident * page) : 0;
  }
  if (what == 2) {
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) != 0) return 0;
    return (long)(ru.ru_minflt + ru.ru_majflt);
  }
  if (what == 3) return 1;
  return 0;
}

long hw_stdout(void) {
  if (stdout_read_fd < 0) return -1;
  fflush(stdout);
  unsigned char c;
  ssize_t n = read(stdout_read_fd, &c, 1);
  return n == 1 ? (long)c : -1;
}

void hw_wrmsr(long m, long v) { (void)m; (void)v; }
long hw_rdmsr(long m) { (void)m; return 0; }
long hw_multiboot(void) { return 0; }

long hw_blk_present(void) { return disk_fd >= 0 && disk_sectors > 0; }
long hw_blk_sectors(void) { return disk_sectors; }
long hw_blk_read(long lba, long count, long addr) { return disk_io(lba, count, addr, 0); }
long hw_blk_write(long lba, long count, long addr) { return disk_io(lba, count, addr, 1); }
long hw_blk_flush(void) {
  if (disk_fd < 0) return 0;
  return fsync(disk_fd) == 0;
}

void hw_reboot(void) {
  fflush(NULL);
  exit(0);
}

__attribute__((constructor)) static void linux_aarch64_init(void) {
  init_stdout_pipe();
  init_framebuffer();
  init_input();
  init_disk();
}
