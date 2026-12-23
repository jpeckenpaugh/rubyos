/* RubyOS AArch64 kernel layer for QEMU virt:
   PL011 serial, ARM Generic Timer (100 Hz), GICv2 (and minimal GICv3),
   DTB memory map parser, demand-paged anonymous memory, and musl's
   AArch64 Linux syscall ABI. */
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
typedef uint64_t u64; typedef uint32_t u32; typedef uint16_t u16; typedef uint8_t u8;
#define PAGE 4096UL
#define VBASE 0x10000000000UL
#define GUARD 0x200UL

extern u64 pml4[];
extern char _end[], __tdata_start[], __tdata_end[], __tbss_end[];
extern void enter_user(void *);
void hw_sti(void);

/* ---- AArch64 system registers and memory barriers ---- */
#define READ_SYSREG(reg) ({ u64 __v; __asm__ volatile("mrs %0, " #reg : "=r"(__v)); __v; })
#define WRITE_SYSREG(reg, val) do { u64 __v = (u64)(val); __asm__ volatile("msr " #reg ", %0" :: "r"(__v)); } while (0)
static inline void dsb_sy(void){ __asm__ volatile("dsb sy" ::: "memory"); }
static inline void isb(void){ __asm__ volatile("isb" ::: "memory"); }
static inline void dsb_ish(void){ __asm__ volatile("dsb ish" ::: "memory"); }
static inline void dsb_ishst(void){ __asm__ volatile("dsb ishst" ::: "memory"); }

/* Layout matches the frame saved/restored in arch/aarch64/boot.S. */
struct trapframe {
  u64 x[31];       /* 0..240: x0..x30 */
  u64 elr;         /* 248 */
  u64 spsr;        /* 256 */
  u64 sp_el0;      /* 264 */
  u64 pad[2];      /* 272..287 */
  u64 q[64];       /* 288..799: q0..q31 */
};

/* ---- PL011 UART0 @ 0x09000000 ---- */
#define UART0_BASE 0x09000000UL
static u64 uart_base = UART0_BASE;
#define UART_DR   0x00
#define UART_FR   0x18
#define UART_IBRD 0x24
#define UART_FBRD 0x28
#define UART_LCRH 0x2C
#define UART_CR   0x30
#define UART_IMSC 0x38
#define UART_ICR  0x44
#define UART_FR_TXFF (1u << 5)
#define UART_FR_RXFE (1u << 4)
#define UART_CR_ENABLE 0x301u   /* UARTEN | TXE | RXE */

static inline u32 uart_read(u32 off){ return *(volatile u32 *)(uart_base + off); }
static inline void uart_write(u32 off, u32 v){ *(volatile u32 *)(uart_base + off) = v; }

static void uart_init(void){
  uart_write(UART_CR, 0);
  uart_write(UART_ICR, 0x7FF);
  uart_write(UART_IBRD, 13);          /* 115200 @ 24 MHz */
  uart_write(UART_FBRD, 1);
  uart_write(UART_LCRH, 0x70);        /* 8N1, FIFO enable */
  uart_write(UART_IMSC, 0);           /* polling RX for now */
  uart_write(UART_CR, UART_CR_ENABLE);
  dsb_sy();
}
static void serial(char c){
  while (uart_read(UART_FR) & UART_FR_TXFF) { }
  uart_write(UART_DR, (u8)c);
  dsb_sy();
}
static void say(const char *s){ while (*s) serial(*s++); }
static void hex(u64 v){ for (int i=60; i>=0; i-=4) serial("0123456789abcdef"[(v>>i)&15]); }
static void halt(void){
  __asm__ volatile("msr daifset, #0xf" ::: "memory");
  for (;;) __asm__ volatile("wfi");
}

/* ---- physical frames + demand-paged anonymous memory ---- */
static struct { u64 start, end; } ram[64];
static int rams, ram_at;
static u64 ram_total;
static u64 next_frame, free_list, used_frames, faults, vnext = VBASE;
static u64 fb_start, fb_end, dtb_start, dtb_end;

#define PA_MASK 0x0000FFFFFFFFF000UL
#define PTE_VALID 1UL
#define PTE_BLOCK 1UL
#define PTE_TABLE 3UL
#define PTE_PAGE  3UL
#define PTE_AF    (1UL << 10)
#define PTE_SH_INNER (3UL << 8)
#define PTE_ATTR_NORMAL 0UL
#define PTE_ATTR_DEVICE (1UL << 2)
#define PTE_ATTR_NC     (2UL << 2)
#define PAGE_NORMAL  (PTE_PAGE | PTE_AF | PTE_SH_INNER)
#define BLOCK_NORMAL (PTE_BLOCK | PTE_AF | PTE_SH_INNER)
#define BLOCK_DEVICE (PTE_BLOCK | PTE_AF | PTE_ATTR_DEVICE)
#define BLOCK_NC     (PTE_BLOCK | PTE_AF | PTE_ATTR_NC)

static u64 frame(void){
  u64 f = free_list;
  if (f) {
    free_list = *(u64 *)f;
  } else {
    for (;;) {
      if (ram_at >= rams) { say("\nPANIC: out of memory\n"); halt(); }
      if (!next_frame || next_frame < ram[ram_at].start) next_frame = ram[ram_at].start;
      if (next_frame + PAGE <= ram[ram_at].end) {
        f = next_frame;
        next_frame += PAGE;
        break;
      }
      ram_at++;
    }
  }
  used_frames++;
  u64 *p = (u64 *)f;
  for (int i = 0; i < 512; i++) p[i] = 0;
  return f;
}
static void unframe(u64 f){ *(u64 *)f = free_list; free_list = f; used_frames--; }

/* Entry for VA at the given walk shift (12 = L3 page, 21 = L2 block).
   0 when a block descriptor (device/hw_map) covers va. */
static u64 *entry(u64 va, int shift, int make){
  u64 *t = pml4;
  for (int s = 39; s > shift; s -= 9) {
    u64 *e = &t[(va >> s) & 511];
    if (!(*e & PTE_VALID)) {
      if (!make) return 0;
      *e = frame() | PTE_TABLE;
      dsb_sy();
    } else if ((*e & 3) == PTE_BLOCK) {
      return 0;
    }
    t = (u64 *)(*e & PA_MASK);
  }
  return &t[(va >> shift) & 511];
}
static u64 *pte(u64 va, int make){ return entry(va, 12, make); }

static void tlb_flush_page(u64 va){
  u64 arg = va >> 12;
  __asm__ volatile("dsb ishst\n\ttlbi vae1is, %0\n\tdsb ish\n\tisb" :: "r"(arg) : "memory");
}
static void tlb_flush_all(void){
  __asm__ volatile("dsb ishst\n\ttlbi vmalle1is\n\tdsb ish\n\tisb" ::: "memory");
}

static void release(u64 va, u64 len){
  for (u64 a = va, e = va + len; a < e; ) {
    u64 next = (a | 0x1FFFFFUL) + 1;
    u64 *pd = entry(a, 21, 0);
    if (!pd || !(*pd & PTE_VALID) || ((*pd & 3) == PTE_BLOCK)) {
      a = next;
      continue;
    }
    u64 *t = (u64 *)(*pd & PA_MASK);
    u64 first = a;
    int used = 0;
    for (; a < e && a < next; a += PAGE) {
      u64 *p = &t[(a >> 12) & 511];
      u64 old = *p;
      *p = 0;
      if (old & PTE_VALID) {
        tlb_flush_page(a);
        unframe(old & PA_MASK);
      }
    }
    for (int i = 0; i < 512; i++) used |= t[i] != 0;
    if (!used) {
      *pd = 0;
      dsb_sy();
      tlb_flush_page(first);
      unframe((u64)t);
    }
  }
}

static void protect(u64 va, u64 len, int prot){
  if (va < VBASE) return;
  if (!prot) release(va, len);
  for (u64 a = va; a < va + len; a += PAGE) {
    u64 *p = pte(a, !prot);
    if (!p) continue;
    if (!prot) {
      *p = GUARD;
      tlb_flush_page(a);
    } else if (*p == GUARD) {
      *p = 0;
      tlb_flush_page(a);
    }
  }
}

/* ---- signals, guard-page SEGV delivery and faults ---- */
static void (*segv_handler)(int, void *, void *);
static void (*alarm_handler)(int);
static u64 alt_sp, fault_va;

static void deliver_segv(void){
  static u64 info[16], uctx[128];
  info[0] = 11; info[2] = fault_va;   /* si_signo, si_addr */
  segv_handler(11, info, uctx);
  say("\nPANIC: SIGSEGV handler returned\n");
  halt();
}

static void deliver_guard(struct trapframe *tf, u64 va){
  faults++;
  fault_va = va;
  tf->elr = (u64)deliver_segv;
  tf->sp_el0 = alt_sp;
  tf->x[29] = 0;
  tf->x[30] = 0;
}

void sync_handler(struct trapframe *tf){
  u64 esr = READ_SYSREG(esr_el1);
  u64 far = READ_SYSREG(far_el1);
  u32 ec = (u32)((esr >> 26) & 0x3F);
  u32 fsc = (u32)(esr & 0x3F);

  /* Data abort from lower EL (0x24) or without EL change (0x25). */
  if ((ec == 0x24 || ec == 0x25) &&
      ((fsc >= 0x04 && fsc <= 0x07) || (fsc >= 0x0C && fsc <= 0x0F))) {
    if (far >= VBASE && far < vnext) {
      u64 *p = pte(far, 0);
      if (p && *p == GUARD && segv_handler && alt_sp) {
        deliver_guard(tf, far);
        return;
      }
      if (fsc >= 0x04 && fsc <= 0x07) {
        faults++;
        p = pte(far, 1);
        if (p && *p == 0) {
          *p = frame() | PAGE_NORMAL;
          dsb_sy();
          tlb_flush_page(far);
          return;
        }
        if (p && (*p & PTE_VALID)) { tlb_flush_page(far); return; }
      }
    }
  }

  say("\nPANIC: sync fault ec="); hex(ec);
  say(" esr="); hex(esr);
  say(" far="); hex(far);
  say(" elr="); hex(tf->elr);
  say("\n");
  halt();
}

void fiq_handler(struct trapframe *tf){
  say("\nPANIC: FIQ elr="); hex(tf->elr); say("\n"); halt();
}
void serror_handler(struct trapframe *tf){
  say("\nPANIC: SError elr="); hex(tf->elr); say("\n"); halt();
}

/* ---- interrupts, GICv2/GICv3 and ARM Generic Timer ---- */
static volatile u64 ticks;
static u64 gicd_base = 0x08000000UL;
static u64 gicc_base = 0x08010000UL;
static u64 gicr_base = 0x080A0000UL;
static int gic_version = 2;
static u32 timer_irq = 30;          /* PPI 14 -> INTID 16+14 */
static u32 timer_hz = 100;
static u64 timer_interval;
static u64 timer_freq_dtb;

static void tick(void){
  ++ticks;
  if (alarm_handler) alarm_handler(14);
}

static inline u32 gic_read(u64 a){
  u32 v = *(volatile u32 *)a;
  dsb_ish();
  return v;
}
static inline void gic_write(u64 a, u32 v){
  *(volatile u32 *)a = v;
  dsb_ishst();
}

static void timer_program(void){
  WRITE_SYSREG(cntp_tval_el0, timer_interval);
  WRITE_SYSREG(cntp_ctl_el0, 1UL);   /* ENABLE=1, IMASK=0 */
  isb();
}

static void timer_start(u32 hz){
  if (!hz) hz = 100;
  timer_hz = hz;
  u64 freq = READ_SYSREG(cntfrq_el0);
  if (!freq) freq = timer_freq_dtb ? timer_freq_dtb : 62500000UL;
  timer_interval = freq / (u64)hz;
  if (!timer_interval) timer_interval = 1;
  timer_program();
}

static void gic_init(void){
  if (gic_version == 3) {
    gic_write(gicd_base + 0x0000, 0);
    gic_write(gicd_base + 0x0000, (1u << 4) | (1u << 1));  /* ARE_NS | Grp1NS */
    u64 rd = gicr_base;
    gic_write(rd + 0x0014, gic_read(rd + 0x0014) & ~(1u << 1)); /* wake */
    while (gic_read(rd + 0x0014) & (1u << 2)) { }             /* ChildrenAsleep */
    u64 sgi = rd + 0x10000;
    gic_write(sgi + 0x0080, 0xFFFFFFFFu);                     /* IGROUPR0 */
    gic_write(sgi + 0x0100 + (timer_irq / 32) * 4, 1u << (timer_irq % 32));
    u64 sre = READ_SYSREG(icc_sre_el1);
    sre |= 1;                                                 /* SRE */
    WRITE_SYSREG(icc_sre_el1, sre);
    isb();
    WRITE_SYSREG(icc_pmr_el1, 0xFF);
    WRITE_SYSREG(icc_igrpen1_el1, 1);
    isb();
    return;
  }

  /* GICv2: distributor @ 0x08000000, CPU interface @ 0x08010000. */
  gic_write(gicd_base + 0x000, 0);                            /* disable */
  gic_write(gicd_base + 0x100 + (timer_irq / 32) * 4,
            1u << (timer_irq % 32));                          /* ISENABLER */
  gic_write(gicd_base + 0x000, 1);                            /* GICD_CTLR */
  gic_write(gicc_base + 0x004, 0xFF);                         /* GICC_PMR */
  gic_write(gicc_base + 0x000, 1);                            /* GICC_CTLR */
  isb();
}

static u32 gic_ack(void){
  if (gic_version == 3) return (u32)READ_SYSREG(icc_iar1_el1);
  return gic_read(gicc_base + 0x0C);                          /* GICC_IAR */
}
static void gic_eoi(u32 iar){
  if (gic_version == 3) {
    WRITE_SYSREG(icc_eoir1_el1, (u64)iar);
    isb();
  } else {
    gic_write(gicc_base + 0x10, iar);                         /* GICC_EOIR */
  }
}

void irq_handler(struct trapframe *tf){
  (void)tf;
  u32 iar = gic_ack();
  u32 id = iar & 0x3FFu;
  if (id >= 1020) return;             /* spurious: no EOI */
  if (id == timer_irq) {
    timer_program();
    tick();
  }
  gic_eoi(iar);
}

/* ---- stdout byte ring (stdout fd 1, serial is fd 2) ---- */
static char out[1 << 18];
static u64 outr, outw;
static void put(int fd, char c){
  if (fd == 2) serial(c);
  else if (fd == 1 && outw - outr < sizeof out) out[outw++ % sizeof out] = c;
}
struct iov { const char *p; size_t n; };

long syscall_c(long a, long b, long c, long d, long e, long f, long nr){
  (void)f;
  switch (nr) {
  case SYS_write:
    for (long i = 0; i < c; i++) put((int)a, ((char *)b)[i]);
    return c;
  case SYS_writev: {
    long t = 0;
    struct iov *v = (void *)b;
    for (long i = 0; i < c; i++) {
      for (size_t j = 0; j < v[i].n; j++) put((int)a, v[i].p[j]);
      t += (long)v[i].n;
    }
    return t;
  }
  case SYS_mmap: {
    if ((int)e >= 0) return -19;
    if (d & 0x10) return a;           /* MAP_FIXED */
    u64 r = vnext;
    vnext = r + (((u64)b + PAGE - 1) & ~(PAGE - 1));
    return (long)r;
  }
  case SYS_munmap: release((u64)a, (u64)b); return 0;
  case SYS_madvise: if (c == 4) release((u64)a, (u64)b); return 0;
  case SYS_brk: return 0;             /* musl falls back to mmap */
#ifdef SYS_arch_prctl
  case SYS_arch_prctl: return -22;    /* does not exist on AArch64 */
#endif
  case SYS_clock_gettime:
    ((u64 *)b)[0] = ticks / 100;
    ((u64 *)b)[1] = (ticks % 100) * 10000000;
    return 0;
  case SYS_prlimit64:
    if (d) { ((u64 *)d)[0] = 8 << 20; ((u64 *)d)[1] = 8 << 20; }
    return 0;
  case SYS_rt_sigaction:
    if (b && a == 11) segv_handler = *(void **)b > (void *)1 ? *(void **)b : 0;
    if (b && a == 14) alarm_handler = *(void **)b > (void *)1 ? *(void **)b : 0;
    if (c) for (int i = 0; i < 4; i++) ((u64 *)c)[i] = 0;
    return 0;
  case SYS_mprotect: protect((u64)a, (u64)b, (int)c); return 0;
  case SYS_sigaltstack:
    if (a) alt_sp = (((u64 *)a)[0] + ((u64 *)a)[2]) & ~15UL;
    return 0;
  case SYS_mremap: return -12;        /* musl copies instead */
  case SYS_rt_sigprocmask: return 0;
  case SYS_set_tid_address: case SYS_gettid: case SYS_getpid: return 1;
  case SYS_ioctl:
    if (b == 0x5413 && (a == 1 || a == 2)) {
      u16 *w = (void *)c;
      w[0] = 25; w[1] = 80; w[2] = w[3] = 0;
      return 0;
    }
    return -25;
#ifdef SYS_open
  case SYS_open:
    return strcmp((const char *)a, "/dev/null") ? -2 : 3;
#endif
  case SYS_openat:
    return strcmp((const char *)b, "/dev/null") ? -2 : 3;
#ifdef SYS_stat
  case SYS_stat:
#endif
#ifdef SYS_lstat
  case SYS_lstat:
#endif
#ifdef SYS_newfstatat
  case SYS_newfstatat:
#endif
#ifdef SYS_faccessat
  case SYS_faccessat:
#endif
#ifdef SYS_faccessat2
  case SYS_faccessat2:
#endif
#ifdef SYS_readlink
  case SYS_readlink:
#endif
#ifdef SYS_readlinkat
  case SYS_readlinkat:
#endif
#ifdef SYS_access
  case SYS_access:
#endif
    return -2;                        /* no files here */
  case SYS_getcwd:
    if (b < 2) return -34;
    ((char *)a)[0] = '/'; ((char *)a)[1] = 0;
    return 2;
  case SYS_read: case SYS_readv: case SYS_close: return 0;
  case SYS_fstat: case SYS_fcntl:
#ifdef SYS_pipe
  case SYS_pipe:
#endif
#ifdef SYS_pipe2
  case SYS_pipe2:
#endif
    return -9;
  case SYS_getuid: case SYS_geteuid: case SYS_getgid: case SYS_getegid: return 0;
  case SYS_exit: case SYS_exit_group:
    while (outr < outw) serial(out[outr++ % sizeof out]);
    say("\n[ruby exited]\n");
    halt();
  }
  say("[syscall? "); hex((u64)nr); say("]\n");
  return -38;
}

/* ---- DTB (FDT) parser with safe fallback ---- */
static u64 boot_fb[11];
static char bootargs[256];
static const void *boot_dtb;
static u32 dtb_totalsize;
static u64 dtb_mem_base[8], dtb_mem_size[8];
static int dtb_mem_count;
static u32 root_ac = 2, root_sc = 2;

static u32 be32(const u8 *p){
  return ((u32)p[0] << 24) | ((u32)p[1] << 16) | ((u32)p[2] << 8) | (u32)p[3];
}
static u64 read_cells(const u8 *p, int cells){
  u64 v = 0;
  for (int i = 0; i < cells && i < 4; i++) v = (v << 32) | be32(p + 4 * i);
  return v;
}
static int dtb_streq(const u8 *s, u32 avail, const char *lit){
  u32 i = 0;
  for (; lit[i]; i++) {
    if (i >= avail || s[i] != (u8)lit[i]) return 0;
  }
  return i >= avail || s[i] == 0;
}
static int dtb_compat_has(const u8 *v, u32 len, const char *needle){
  u32 i = 0;
  while (i < len) {
    if (dtb_streq(v + i, len - i, needle)) return 1;
    while (i < len && v[i]) i++;
    i++;
  }
  return 0;
}
static void dtb_copy_str(char *dst, size_t cap, const u8 *v, u32 len){
  if (!cap) return;
  size_t n = 0;
  while (n + 1 < cap && n < len && v[n]) {
    dst[n] = (char)v[n];
    n++;
  }
  dst[n] = 0;
}

#define FDT_MAGIC 0xd00dfeedu
#define FDT_BEGIN_NODE 1u
#define FDT_END_NODE 2u
#define FDT_PROP 3u
#define FDT_NOP 4u
#define FDT_END 9u
#define FDT_MAX_DEPTH 12

struct fdt_node {
  const char *name;
  const u8 *reg; u32 reg_len;
  const u8 *compat; u32 compat_len;
  const u8 *interrupts; u32 interrupts_len;
  const u8 *bootargs; u32 bootargs_len;
  const u8 *stdout_path; u32 stdout_len;
  const u8 *format; u32 format_len;
  u32 width, height, stride;
  int has_width, has_height, has_stride;
  int is_root, is_memory, is_chosen, is_aliases, is_cpus;
  int is_gic, is_timer, is_fb;
  int gic_version;
};

static void fdt_parse_mem_reg(const u8 *v, u32 len){
  int ac = root_ac ? (int)root_ac : 2;
  int sc = root_sc ? (int)root_sc : 2;
  if (ac <= 0 || ac > 4 || sc <= 0 || sc > 4) return;
  u32 step = (u32)(ac + sc) * 4;
  for (u32 off = 0; off + step <= len && dtb_mem_count < 8; off += step) {
    u64 base = read_cells(v + off, ac);
    u64 size = read_cells(v + off + ac * 4, sc);
    if (size) {
      dtb_mem_base[dtb_mem_count] = base;
      dtb_mem_size[dtb_mem_count] = size;
      dtb_mem_count++;
    }
  }
}

static void fdt_parse_timer_irq(const u8 *v, u32 len){
  if (len < 12) return;
  int selected = -1;
  for (u32 off = 0; off + 12 <= len; off += 12) {
    u32 type = be32(v + off);
    u32 num = be32(v + off + 4);
    if (type == 1) {                  /* PPI */
      if (num == 14) { selected = 14; break; }   /* non-secure phys */
      if (selected < 0) selected = (int)num;
    }
  }
  if (selected >= 0) timer_irq = (u32)(16 + selected);
}

static void fdt_parse_gic(struct fdt_node *n){
  int ac = root_ac ? (int)root_ac : 2;
  int sc = root_sc ? (int)root_sc : 2;
  if (ac <= 0 || ac > 4 || sc <= 0 || sc > 4) return;
  u32 step = (u32)(ac + sc) * 4;
  if (!n->reg || n->reg_len < step) return;
  u64 b0 = read_cells(n->reg, ac);
  u64 s0 = read_cells(n->reg + ac * 4, sc);
  u64 b1 = 0, s1 = 0;
  if (n->reg_len >= 2 * step) {
    b1 = read_cells(n->reg + step, ac);
    s1 = read_cells(n->reg + step + ac * 4, sc);
  }
  if (n->gic_version == 3) {
    gic_version = 3;
    if (b0 && s0) gicd_base = b0;
    if (b1 && s1) gicr_base = b1;
  } else {
    gic_version = 2;
    if (b0 && s0) gicd_base = b0;
    if (b1 && s1) gicc_base = b1;
  }
}

static void fdt_parse_fb(struct fdt_node *n){
  int ac = root_ac ? (int)root_ac : 2;
  int sc = root_sc ? (int)root_sc : 2;
  if (ac <= 0 || ac > 4 || sc <= 0 || sc > 4) return;
  u32 step = (u32)(ac + sc) * 4;
  if (!n->reg || n->reg_len < step) return;
  u64 base = read_cells(n->reg, ac);
  u64 size = read_cells(n->reg + ac * 4, sc);
  u32 bpp = 0, rp = 0, rs = 0, gp = 0, gs = 0, bp = 0, bs = 0;
  if (n->format) {
    const u8 *f = n->format;
    u32 fl = n->format_len;
    if (dtb_streq(f, fl, "r5g6b5")) {
      bpp = 16; rp = 11; rs = 5; gp = 5; gs = 6; bp = 0; bs = 5;
    } else if (dtb_streq(f, fl, "a8r8g8b8") || dtb_streq(f, fl, "x8r8g8b8")) {
      bpp = 32; bp = 0; bs = 8; gp = 8; gs = 8; rp = 16; rs = 8;
    } else if (dtb_streq(f, fl, "a8b8g8r8") || dtb_streq(f, fl, "x8b8g8r8")) {
      bpp = 32; rp = 0; rs = 8; gp = 8; gs = 8; bp = 16; bs = 8;
    } else if (dtb_streq(f, fl, "r8g8b8a8")) {
      bpp = 32; rp = 0; rs = 8; gp = 8; gs = 8; bp = 16; bs = 8;
    } else if (dtb_streq(f, fl, "b8g8r8a8")) {
      bpp = 32; bp = 0; bs = 8; gp = 8; gs = 8; rp = 16; rs = 8;
    }
  }
  if (!bpp || !base || !size) return;
  u32 pitch = n->has_stride ? n->stride :
              (n->has_width ? n->width * (u32)(bpp / 8) : 0);
  if (!pitch || !n->has_width || !n->has_height) return;
  boot_fb[0] = base;
  boot_fb[1] = pitch;
  boot_fb[2] = n->width;
  boot_fb[3] = n->height;
  boot_fb[4] = bpp;
  boot_fb[5] = rp; boot_fb[6] = rs;
  boot_fb[7] = gp; boot_fb[8] = gs;
  boot_fb[9] = bp; boot_fb[10] = bs;
  fb_start = base & ~(PAGE - 1);
  u64 end = base + (u64)pitch * n->height;
  if (end > base && end - base <= size) {
    fb_end = (end + PAGE - 1) & ~(PAGE - 1);
  } else {
    fb_end = (base + size + PAGE - 1) & ~(PAGE - 1);
  }
}

static int fdt_parse(const void *dtb){
  boot_dtb = dtb;
  bootargs[0] = 0;
  dtb_totalsize = 0;
  dtb_start = dtb_end = 0;
  dtb_mem_count = 0;
  fb_start = fb_end = 0;
  gicd_base = 0x08000000UL;
  gicc_base = 0x08010000UL;
  gicr_base = 0x080A0000UL;
  gic_version = 2;
  timer_irq = 30;
  timer_freq_dtb = 0;
  root_ac = root_sc = 2;
  if (!dtb) return 0;

  const u8 *b = (const u8 *)dtb;
  if (be32(b) != FDT_MAGIC) return 0;
  u32 total = be32(b + 4);
  if (total < 40 || total > (64u << 20)) return 0;
  u32 off_struct = be32(b + 8);
  u32 off_strings = be32(b + 12);
  u32 size_strings = be32(b + 32);
  u32 size_struct = be32(b + 36);
  if (off_struct >= total || off_strings >= total ||
      (u64)size_struct > total || (u64)off_struct + size_struct > total ||
      (u64)off_strings + size_strings > total) return 0;

  dtb_totalsize = total;
  dtb_start = (u64)dtb;
  dtb_end = dtb_start + total;

  struct fdt_node nodes[FDT_MAX_DEPTH];
  memset(nodes, 0, sizeof nodes);
  const u8 *strings = b + off_strings;
  const u8 *p = b + off_struct;
  const u8 *end = p + size_struct;
  int depth = -1;

  while (p + 4 <= end) {
    u32 tok = be32(p);
    p += 4;
    if (tok == FDT_NOP) continue;
    if (tok == FDT_END) break;
    if (tok == FDT_BEGIN_NODE) {
      depth++;
      const char *name = (const char *)p;
      while (p < end && *p) p++;
      if (p >= end) break;
      p++;
      p = (const u8 *)(((u64)p + 3) & ~3ULL);
      if (depth >= 0 && depth < FDT_MAX_DEPTH) {
        struct fdt_node *n = &nodes[depth];
        memset(n, 0, sizeof *n);
        n->name = name;
        if (depth == 0) n->is_root = 1;
        else {
          if (!strncmp(name, "memory", 6)) n->is_memory = 1;
          if (!strncmp(name, "chosen", 6)) n->is_chosen = 1;
          if (!strncmp(name, "aliases", 7)) n->is_aliases = 1;
          if (!strncmp(name, "cpus", 4)) n->is_cpus = 1;
          if (!strncmp(name, "timer", 5)) n->is_timer = 1;
          if (!strncmp(name, "interrupt-controller", 20) ||
              !strncmp(name, "gic", 3)) n->is_gic = 1;
        }
      }
      continue;
    }
    if (tok == FDT_END_NODE) {
      if (depth >= 0 && depth < FDT_MAX_DEPTH) {
        struct fdt_node *n = &nodes[depth];
        if (n->is_memory && n->reg) fdt_parse_mem_reg(n->reg, n->reg_len);
        if (n->is_chosen) {
          if (n->bootargs) dtb_copy_str(bootargs, sizeof bootargs, n->bootargs, n->bootargs_len);
        }
        if (n->is_gic && n->reg) fdt_parse_gic(n);
        if (n->is_timer && n->interrupts) fdt_parse_timer_irq(n->interrupts, n->interrupts_len);
        if (n->is_fb) fdt_parse_fb(n);
      }
      depth--;
      continue;
    }
    if (tok == FDT_PROP) {
      if (p + 8 > end) break;
      u32 len = be32(p);
      u32 nameoff = be32(p + 4);
      p += 8;
      if (len > size_struct ||
          (u64)(p - (b + off_struct)) + ((len + 3u) & ~3u) > size_struct) break;
      const u8 *val = p;
      p += (len + 3u) & ~3u;
      if (nameoff >= size_strings) continue;
      const char *pname = (const char *)(strings + nameoff);
      if (depth == 0) {
        if (!strcmp(pname, "#address-cells") && len >= 4) root_ac = be32(val);
        else if (!strcmp(pname, "#size-cells") && len >= 4) root_sc = be32(val);
      } else if (depth > 0 && depth < FDT_MAX_DEPTH) {
        struct fdt_node *n = &nodes[depth];
        if (!strcmp(pname, "compatible")) {
          n->compat = val; n->compat_len = len;
          if (dtb_compat_has(val, len, "arm,gic-v3")) {
            n->is_gic = 1; n->gic_version = 3;
          } else if (dtb_compat_has(val, len, "arm,gic-2") ||
                     dtb_compat_has(val, len, "arm,gic-400") ||
                     dtb_compat_has(val, len, "arm,cortex-a15-gic")) {
            n->is_gic = 1; n->gic_version = 2;
          }
          if (dtb_compat_has(val, len, "arm,armv8-timer") ||
              dtb_compat_has(val, len, "arm,armv7-timer") ||
              dtb_compat_has(val, len, "arm,cortex-a15-timer")) n->is_timer = 1;
          if (dtb_compat_has(val, len, "simple-framebuffer")) n->is_fb = 1;
        } else if (!strcmp(pname, "device_type")) {
          if (dtb_streq(val, len, "memory")) n->is_memory = 1;
        } else if (!strcmp(pname, "reg")) {
          n->reg = val; n->reg_len = len;
        } else if (!strcmp(pname, "interrupts")) {
          n->interrupts = val; n->interrupts_len = len;
        } else if (!strcmp(pname, "bootargs")) {
          n->bootargs = val; n->bootargs_len = len;
        } else if (!strcmp(pname, "stdout-path")) {
          n->stdout_path = val; n->stdout_len = len;
        } else if (!strcmp(pname, "format")) {
          n->format = val; n->format_len = len;
        } else if (!strcmp(pname, "width") && len >= 4) {
          n->width = be32(val); n->has_width = 1;
        } else if (!strcmp(pname, "height") && len >= 4) {
          n->height = be32(val); n->has_height = 1;
        } else if (!strcmp(pname, "stride") && len >= 4) {
          n->stride = be32(val); n->has_stride = 1;
        } else if (!strcmp(pname, "timebase-frequency") && len >= 4) {
          for (int i = 1; i <= depth; i++) {
            if (nodes[i].is_cpus) { timer_freq_dtb = be32(val); break; }
          }
        }
      }
      continue;
    }
    /* Unknown token: stop safely rather than walking off the block. */
    break;
  }
  return 1;
}

/* ---- QEMU virt fw_cfg MMIO and ramfb display ---- */
#define FW_CFG_BASE        0x09020000UL
#define FW_CFG_DATA        0x00
#define FW_CFG_SELECTOR    0x08
#define FW_CFG_DMA         0x10
#define FW_CFG_FILE_DIR    0x0019
#define FW_CFG_DMA_ERROR   (1u << 0)
#define FW_CFG_DMA_READ    (1u << 1)
#define FW_CFG_DMA_SKIP    (1u << 2)
#define FW_CFG_DMA_SELECT  (1u << 3)
#define FW_CFG_DMA_WRITE   (1u << 4)

#define RAMFB_W 1280u
#define RAMFB_H 720u
#define RAMFB_STRIDE (RAMFB_W * 4u)

static inline u16 fw_be16(const u8 *p){
  return (u16)(((u16)p[0] << 8) | p[1]);
}
static inline u32 fw_be32(const u8 *p){
  return ((u32)p[0] << 24) | ((u32)p[1] << 16) | ((u32)p[2] << 8) | p[3];
}
static inline u16 bswap16(u16 v){ return __builtin_bswap16(v); }
static inline u32 bswap32(u32 v){ return __builtin_bswap32(v); }
static inline u64 bswap64(u64 v){ return __builtin_bswap64(v); }

static void fw_cfg_select(u16 sel){
  *(volatile u16 *)(FW_CFG_BASE + FW_CFG_SELECTOR) = bswap16(sel);
  dsb_sy();
}
static u8 fw_cfg_read_byte(void){
  return *(volatile u8 *)(FW_CFG_BASE + FW_CFG_DATA);
}

/* Find a fw_cfg file by name in FW_CFG_FILE_DIR and return its selector. */
static int fw_cfg_find_file(const char *name, u16 *selector){
  fw_cfg_select(FW_CFG_FILE_DIR);
  u8 b[4];
  for (int i = 0; i < 4; i++) b[i] = fw_cfg_read_byte();
  u32 count = fw_be32(b);
  if (count > 4096) return 0;
  u8 entry[64];
  for (u32 i = 0; i < count; i++) {
    for (int j = 0; j < 64; j++) entry[j] = fw_cfg_read_byte();
    const char *ename = (const char *)(entry + 8);
    size_t nlen = strlen(name);
    if (nlen >= 56 || memcmp(ename, name, nlen) || ename[nlen] != 0) continue;
    *selector = fw_be16(entry + 4);
    return 1;
  }
  return 0;
}

struct ramfb_cfg {
  u64 addr;
  u32 fourcc;
  u32 flags;
  u32 width;
  u32 height;
  u32 stride;
} __attribute__((packed));

struct fw_cfg_dma_access {
  u32 control;
  u32 length;
  u64 address;
} __attribute__((packed));

static struct ramfb_cfg ramfb_cfg __attribute__((aligned(16)));
static struct fw_cfg_dma_access fw_dma __attribute__((aligned(16)));

/* Program fw_cfg with a DMA WRITE of len bytes to the selected file. */
static int fw_cfg_dma_write(u16 sel, const void *buf, u32 len){
  volatile struct fw_cfg_dma_access *dma = &fw_dma;
  dma->control = bswap32(((u32)sel << 16) | FW_CFG_DMA_SELECT | FW_CFG_DMA_WRITE);
  dma->length = bswap32(len);
  dma->address = bswap64((u64)buf);
  dsb_sy();
  *(volatile u64 *)(FW_CFG_BASE + FW_CFG_DMA) = bswap64((u64)&fw_dma);
  dsb_sy();
  for (u64 spin = 0; spin < 10000000UL; spin++) {
    u32 ctl = bswap32(dma->control);
    if (!ctl) return 1;
    if (ctl & FW_CFG_DMA_ERROR) return 0;
    dsb_sy();
  }
  return 0;
}

static u8 ramfb_fb[RAMFB_STRIDE * RAMFB_H] __attribute__((aligned(4096)));

static void ramfb_init(void){
  u16 sel = 0;
  if (!fw_cfg_find_file("etc/ramfb", &sel)) {
    say("kernel: ramfb: etc/ramfb not found\n");
    return;
  }
  ramfb_cfg.addr   = bswap64((u64)ramfb_fb);
  ramfb_cfg.fourcc = bswap32(0x34325258u); /* 'XR24' (XRGB8888) */
  ramfb_cfg.flags  = 0;
  ramfb_cfg.width  = bswap32(RAMFB_W);
  ramfb_cfg.height = bswap32(RAMFB_H);
  ramfb_cfg.stride = bswap32(RAMFB_STRIDE);
  dsb_sy();
  if (!fw_cfg_dma_write(sel, &ramfb_cfg, (u32)sizeof ramfb_cfg)) {
    say("kernel: ramfb: fw_cfg write failed\n");
    return;
  }
  boot_fb[0] = (u64)ramfb_fb;
  boot_fb[1] = RAMFB_STRIDE;
  boot_fb[2] = RAMFB_W;
  boot_fb[3] = RAMFB_H;
  boot_fb[4] = 32;
  boot_fb[5] = 16; boot_fb[6] = 8;  /* red */
  boot_fb[7] = 8;  boot_fb[8] = 8;  /* green */
  boot_fb[9] = 0;  boot_fb[10] = 8; /* blue */
  say("kernel: ramfb 1280x720x32 at "); hex((u64)ramfb_fb); say("\n");
}

/* ---- RAM ranges, boot info (DTB replaces Multiboot) ---- */
static void add_ram(u64 start, u64 end){
  if (start < (u64)_end) start = (u64)_end;
  if (end > (1ULL << 32)) end = 1ULL << 32;
  start = (start + PAGE - 1) & ~(PAGE - 1);
  end &= ~(PAGE - 1);
  if (start >= end || rams >= 64) return;
  if (dtb_end > start && dtb_start < end) {
    add_ram(start, dtb_start);
    add_ram(dtb_end, end);
    return;
  }
  if (fb_end > start && fb_start < end) {
    add_ram(start, fb_start);
    add_ram(fb_end, end);
    return;
  }
  int i = rams++;
  while (i > 0 && ram[i - 1].start > start) {
    ram[i] = ram[i - 1];
    i--;
  }
  ram[i].start = start;
  ram[i].end = end;
  ram_total += end - start;
}

static void virtio_input_init(void);
static void virtio_blk_init(void);
static void virtio_net_init(void);

void kmain(const void *dtb){
  uart_init();
  say("kernel: boot info at "); hex((u64)dtb); say("\n");

  fdt_parse(dtb);
  if (dtb_mem_count) {
    for (int i = 0; i < dtb_mem_count; i++)
      add_ram(dtb_mem_base[i], dtb_mem_base[i] + dtb_mem_size[i]);
  }
  if (!rams) {
    say("kernel: no usable DTB memory map, using fallback\n");
    add_ram(0x40000000UL, 0x60000000UL);
  }
  if (!rams) { say("PANIC: no usable RAM\n"); halt(); }
  next_frame = ram[0].start;
  ram_at = 0;

  gic_init();
  timer_start(100);
  say("kernel: ram "); hex(ram[0].start); say("-"); hex(ram[rams - 1].end);
  say(" timer irq "); hex(timer_irq); say("\n");
  ramfb_init();
  virtio_input_init();
  virtio_blk_init();
  virtio_net_init();

  /* The initial stack musl execve would have provided (incl. single PT_TLS). */
  static struct { u32 type, flags; u64 off, va, pa, fsz, msz, al; } ph;
  static u8 rnd[16] = "rubyos-not-rand";
  ph.type = 7;
  ph.va = (u64)__tdata_start;
  ph.fsz = (u64)(__tdata_end - __tdata_start);
  ph.msz = (u64)(__tbss_end - __tdata_start);
  ph.al = 64;
  extern char main_stack_top[];
  u64 top = (u64)main_stack_top;
  __asm__("" : "+r"(top));
  u64 *s = (u64 *)top - 24;
  int i = 0;
  s[i++] = 1;
  s[i++] = (u64)"rubyos";
  s[i++] = 0;
  s[i++] = 0;
  s[i++] = 3; s[i++] = (u64)&ph;
  s[i++] = 4; s[i++] = 56;
  s[i++] = 5; s[i++] = 1;
  s[i++] = 6; s[i++] = PAGE;
  s[i++] = 25; s[i++] = (u64)rnd;
  s[i++] = 0; s[i++] = 0;
  hw_sti();
  enter_user(s);
  halt();
}

/* ---- the hardware, as seen by Ruby through ffi_func ---- */
long hw_arch(void){ return 1; }

/* No x86 port I/O on AArch64.  The kernel's Ruby log (lib/hw.rb Serial)
   writes COM1's data port (0x3F8) and polls its line status port (0x3FD),
   so emulate those two registers over the PL011; all other PC ports report
   an absent device. */
void hw_outb(long p, long v){
  if (p == 0x3F8) { serial((char)v); return; }
}
long hw_inb(long p){
  if (p == 0x3FD) {                     /* COM1 LSR */
    long lsr = 0x60;                    /* THRE | TEMT */
    if (!(uart_read(UART_FR) & UART_FR_RXFE)) lsr |= 0x01;
    return lsr;
  }
  if (p == 0x3F8) {                     /* COM1 RBR */
    return (uart_read(UART_FR) & UART_FR_RXFE) ? -1 : (long)(uart_read(UART_DR) & 0xFF);
  }
  return 0xFF;
}
void hw_outw(long p, long v){ (void)p; (void)v; }
long hw_inw(long p){ (void)p; return 0xFFFF; }
void hw_outl(long p, long v){ (void)p; (void)v; }
long hw_inl(long p){ (void)p; return 0xFFFFFFFFL; }

void hw_poke8(long a, long v){ *(volatile u8 *)a = (u8)v; }
long hw_peek8(long a){ return *(volatile u8 *)a; }
void hw_poke16(long a, long v){ *(volatile u16 *)a = (u16)v; }
long hw_peek16(long a){ return *(volatile u16 *)a; }
void hw_poke32(long a, long v){ *(volatile u32 *)a = (u32)v; }
long hw_peek32(long a){ return *(volatile u32 *)a; }
void hw_poke64(long a, long v){ *(volatile u64 *)a = (u64)v; }
long hw_peek64(long a){ return (long)*(volatile u64 *)a; }

void hw_sti(void){
  __asm__ volatile("msr daifclr, #2" ::: "memory"); /* unmask IRQ only */
  isb();
}
void hw_hlt(void){
  __asm__ volatile("dsb sy\n\twfi" ::: "memory");
}
long hw_ticks(void){ return (long)ticks; }
long hw_timer_count(void){ return (long)READ_SYSREG(cntpct_el0); }
long hw_timer_start(long hz){ timer_start(hz > 0 ? (u32)hz : 100); return 0; }
long hw_gic_init(void){ gic_init(); return 0; }
long hw_serial_putc(long c){ serial((char)c); return 0; }
long hw_serial_ready(void){ return (uart_read(UART_FR) & UART_FR_RXFE) ? 0 : 1; }
long hw_serial_getc(void){
  if (uart_read(UART_FR) & UART_FR_RXFE) return -1;
  return (long)(uart_read(UART_DR) & 0xFF);
}
void hw_reboot(void){
  register u64 fn __asm__("x0") = 0x84000009UL;  /* PSCI SYSTEM_RESET */
  __asm__ volatile("hvc #0" : "+r"(fn) :: "memory");
  fn = 0x84000009UL;
  __asm__ volatile("smc #0" : "+r"(fn) :: "memory");
  for (;;) __asm__ volatile("wfi");
}

/* ---- virtio-input (keyboard, mouse/tablet) on QEMU virt virtio-mmio ----
   QEMU virt places up to 32 virtio-mmio transports at 0x0a000000, stride
   0x200. Device ID 18 is virtio-input; both legacy (v1) and modern (v2)
   transports are supported. Eventq 0 is polled from hw_key()/hw_mouse();
   events are translated into the PS/2 Set 1 scancodes and 3-byte mouse
   packets that lib/input.rb already decodes. */
#define VIRTIO_MMIO_BASE    0x0a000000UL
#define VIRTIO_MMIO_STRIDE  0x200UL
#define VIRTIO_MMIO_SLOTS   32
#define VIRTIO_MMIO_MAGIC   0x74726976u
#define VIRTIO_ID_NET       1
#define VIRTIO_ID_BLOCK     2
#define VIRTIO_ID_INPUT     18

#define VIRTIO_MMIO_MAGIC_VALUE          0x000
#define VIRTIO_MMIO_VERSION              0x004
#define VIRTIO_MMIO_DEVICE_ID            0x008
#define VIRTIO_MMIO_VENDOR_ID            0x00c
#define VIRTIO_MMIO_DEVICE_FEATURES      0x010
#define VIRTIO_MMIO_DEVICE_FEATURES_SEL  0x014
#define VIRTIO_MMIO_DRIVER_FEATURES      0x020
#define VIRTIO_MMIO_DRIVER_FEATURES_SEL  0x024
#define VIRTIO_MMIO_GUEST_PAGE_SIZE      0x028
#define VIRTIO_MMIO_QUEUE_SEL            0x030
#define VIRTIO_MMIO_QUEUE_NUM_MAX        0x034
#define VIRTIO_MMIO_QUEUE_NUM            0x038
#define VIRTIO_MMIO_QUEUE_ALIGN          0x03c
#define VIRTIO_MMIO_QUEUE_PFN            0x040
#define VIRTIO_MMIO_QUEUE_READY          0x044
#define VIRTIO_MMIO_QUEUE_NOTIFY         0x050
#define VIRTIO_MMIO_INTERRUPT_STATUS     0x060
#define VIRTIO_MMIO_INTERRUPT_ACK        0x064
#define VIRTIO_MMIO_STATUS               0x070
#define VIRTIO_MMIO_QUEUE_DESC_LOW       0x080
#define VIRTIO_MMIO_QUEUE_DESC_HIGH      0x084
#define VIRTIO_MMIO_QUEUE_AVAIL_LOW      0x090
#define VIRTIO_MMIO_QUEUE_AVAIL_HIGH     0x094
#define VIRTIO_MMIO_QUEUE_USED_LOW       0x0a0
#define VIRTIO_MMIO_QUEUE_USED_HIGH      0x0a4
#define VIRTIO_MMIO_CONFIG               0x100

#define VIRTIO_STATUS_ACKNOWLEDGE 1u
#define VIRTIO_STATUS_DRIVER      2u
#define VIRTIO_STATUS_DRIVER_OK   4u
#define VIRTIO_STATUS_FEATURES_OK 8u
#define VIRTIO_F_VERSION_1_HI     1u  /* high feature word bit 0 */

#define VIRTIO_QUEUE_SIZE     32
#define VIRTIO_MAX_INPUT_DEVS 8
#define VIRTQ_DESC_F_NEXT     1u
#define VIRTQ_DESC_F_WRITE    2u

#define EV_SYN       0x00
#define EV_KEY       0x01
#define EV_REL       0x02
#define EV_ABS       0x03
#define SYN_REPORT   0
#define REL_X        0
#define REL_Y        1
#define REL_HWHEEL   6
#define REL_WHEEL    8
#define ABS_X        0
#define ABS_Y        1
#define BTN_LEFT     0x110
#define BTN_RIGHT    0x111
#define BTN_MIDDLE   0x112
#define BTN_TOUCH    0x14a

#define INPUT_SCREEN_W 1280
#define INPUT_SCREEN_H 720
#define KEY_RING_SIZE   1024
#define MOUSE_RING_SIZE 1024

struct virtio_input_event {
  u16 type;
  u16 code;
  u32 value;
} __attribute__((packed));

struct vring_desc {
  u64 addr;
  u32 len;
  u16 flags;
  u16 next;
} __attribute__((packed));

struct vring_avail {
  volatile u16 flags;
  volatile u16 idx;
  volatile u16 ring[VIRTIO_QUEUE_SIZE];
  volatile u16 used_event;
} __attribute__((packed));

struct vring_used_elem {
  u32 id;
  u32 len;
} __attribute__((packed));

struct vring_used {
  volatile u16 flags;
  volatile u16 idx;
  volatile struct vring_used_elem ring[VIRTIO_QUEUE_SIZE];
  volatile u16 avail_event;
} __attribute__((packed));

struct vinput_dev {
  u64 base;
  u32 version;
  int num;
  int used;
  char name[32];
  int has_abs;
  int abs_min_x, abs_max_x, abs_min_y, abs_max_y;
  int abs_raw_x, abs_raw_y;
  int abs_seen_x, abs_seen_y;
  int abs_pos_x, abs_pos_y;
  u16 avail_idx;
  u16 last_used;
  u8 *qmem;
  struct virtio_input_event *bufs;
};

static struct vinput_dev vinputs[VIRTIO_MAX_INPUT_DEVS];
static int vinput_count;
/* Two page-aligned pages per device: descriptors+avail in page 0 (avail
   immediately after the descriptor table), used ring at page 1. */
static u8 vinput_qmem[VIRTIO_MAX_INPUT_DEVS][2 * PAGE] __attribute__((aligned(PAGE)));
static struct virtio_input_event vinput_bufs[VIRTIO_MAX_INPUT_DEVS][VIRTIO_QUEUE_SIZE]
  __attribute__((aligned(64)));

static u8 key_ring[KEY_RING_SIZE];
static u32 key_rd, key_wr;
static u8 mouse_ring[MOUSE_RING_SIZE];
static u32 mouse_rd, mouse_wr;
static u8 mouse_buttons, mouse_buttons_sent;
static int mouse_pending_dx, mouse_pending_dy;
static int mouse_wheel; /* drained; a 3-byte PS/2 packet carries no wheel */

static inline u32 vmmio_read(u64 base, u32 off){
  return *(volatile u32 *)(base + off);
}
static inline void vmmio_write(u64 base, u32 off, u32 v){
  *(volatile u32 *)(base + off) = v;
  dsb_sy();
}
static inline void vmmio_write64(u64 base, u32 off, u64 v){
  vmmio_write(base, off, (u32)v);
  vmmio_write(base, off + 4, (u32)(v >> 32));
}

/* Shared virtio-mmio (v1 legacy and v2 modern) transport helpers. */
struct virtq {
  u64 base;
  u32 version;
  int num;
  u8 *mem;
  struct vring_desc *desc;
  struct vring_avail *avail;
  struct vring_used *used;
  u16 last_used;
};

static void virtio_dma_clean(u64 addr, u64 len){
  if (!addr || !len) return;
  u64 a = addr & ~63UL;
  u64 end = addr + len;
  for (; a < end; a += 64) __asm__ volatile("dc cvac, %0" :: "r"(a) : "memory");
  dsb_sy();
}
static void virtio_dma_invalidate(u64 addr, u64 len){
  if (!addr || !len) return;
  u64 a = addr & ~63UL;
  u64 end = addr + len;
  for (; a < end; a += 64) __asm__ volatile("dc ivac, %0" :: "r"(a) : "memory");
  dsb_sy();
}

/* Reset the device, acknowledge it and negotiate wanted_low (masked by what
   the device offers) plus VIRTIO_F_VERSION_1 on modern transports. */
static int virtio_begin(u64 base, u32 *version_out, u32 wanted_low, u32 *got_low){
  u32 version = vmmio_read(base, VIRTIO_MMIO_VERSION);
  if (version != 1 && version != 2) return 0;

  vmmio_write(base, VIRTIO_MMIO_STATUS, 0); /* reset */
  for (int spin = 0; spin < 100000 && vmmio_read(base, VIRTIO_MMIO_STATUS); spin++) { }
  if (version == 1) vmmio_write(base, VIRTIO_MMIO_GUEST_PAGE_SIZE, (u32)PAGE);

  vmmio_write(base, VIRTIO_MMIO_STATUS, VIRTIO_STATUS_ACKNOWLEDGE);
  vmmio_write(base, VIRTIO_MMIO_STATUS,
              VIRTIO_STATUS_ACKNOWLEDGE | VIRTIO_STATUS_DRIVER);

  vmmio_write(base, VIRTIO_MMIO_DEVICE_FEATURES_SEL, 0);
  u32 dev_lo = vmmio_read(base, VIRTIO_MMIO_DEVICE_FEATURES);
  vmmio_write(base, VIRTIO_MMIO_DEVICE_FEATURES_SEL, 1);
  u32 dev_hi = vmmio_read(base, VIRTIO_MMIO_DEVICE_FEATURES);
  u32 drv_lo = dev_lo & wanted_low;

  if (version == 2) {
    if (!(dev_hi & VIRTIO_F_VERSION_1_HI)) return 0;
    vmmio_write(base, VIRTIO_MMIO_DRIVER_FEATURES_SEL, 0);
    vmmio_write(base, VIRTIO_MMIO_DRIVER_FEATURES, drv_lo);
    vmmio_write(base, VIRTIO_MMIO_DRIVER_FEATURES_SEL, 1);
    vmmio_write(base, VIRTIO_MMIO_DRIVER_FEATURES, VIRTIO_F_VERSION_1_HI);
    vmmio_write(base, VIRTIO_MMIO_STATUS,
                VIRTIO_STATUS_ACKNOWLEDGE | VIRTIO_STATUS_DRIVER |
                VIRTIO_STATUS_FEATURES_OK);
    if (!(vmmio_read(base, VIRTIO_MMIO_STATUS) & VIRTIO_STATUS_FEATURES_OK))
      return 0;
  } else {
    vmmio_write(base, VIRTIO_MMIO_DRIVER_FEATURES_SEL, 0);
    vmmio_write(base, VIRTIO_MMIO_DRIVER_FEATURES, drv_lo);
  }
  *version_out = version;
  if (got_low) *got_low = drv_lo;
  return 1;
}

/* Select a queue and point it at two page-aligned pages: descriptors and
   avail ring in the first, used ring in the second. */
static int virtio_queue_setup(u64 base, u32 version, int qsel, int want,
                              u8 *qmem, struct virtq *q){
  vmmio_write(base, VIRTIO_MMIO_QUEUE_SEL, (u32)qsel);
  u32 max = vmmio_read(base, VIRTIO_MMIO_QUEUE_NUM_MAX);
  if (!max) return 0;
  int num = 1;
  while (num < want && (u32)(num * 2) <= max) num *= 2;
  vmmio_write(base, VIRTIO_MMIO_QUEUE_NUM, (u32)num);
  if (version == 1) vmmio_write(base, VIRTIO_MMIO_QUEUE_ALIGN, (u32)PAGE);

  memset(qmem, 0, 2 * PAGE);
  q->base = base;
  q->version = version;
  q->num = num;
  q->mem = qmem;
  q->desc = (struct vring_desc *)qmem;
  q->avail = (struct vring_avail *)(qmem + (u64)num * sizeof(struct vring_desc));
  q->used = (struct vring_used *)(qmem + PAGE);
  q->last_used = 0;
  dsb_sy();

  if (version == 2) {
    vmmio_write64(base, VIRTIO_MMIO_QUEUE_DESC_LOW, (u64)q->desc);
    vmmio_write64(base, VIRTIO_MMIO_QUEUE_AVAIL_LOW, (u64)q->avail);
    vmmio_write64(base, VIRTIO_MMIO_QUEUE_USED_LOW, (u64)q->used);
    vmmio_write(base, VIRTIO_MMIO_QUEUE_READY, 1);
  } else {
    vmmio_write(base, VIRTIO_MMIO_QUEUE_PFN, (u32)((u64)qmem >> 12));
  }
  return 1;
}

static void virtio_driver_ok(u64 base, u32 version){
  vmmio_write(base, VIRTIO_MMIO_STATUS,
              VIRTIO_STATUS_ACKNOWLEDGE | VIRTIO_STATUS_DRIVER |
              (version == 2 ? VIRTIO_STATUS_FEATURES_OK : 0) |
              VIRTIO_STATUS_DRIVER_OK);
}

static void virtq_add_avail(struct virtq *q, int qidx, u16 desc_id){
  q->avail->ring[q->avail->idx % q->num] = desc_id;
  dsb_sy();
  q->avail->idx++;
  virtio_dma_clean((u64)q->mem, PAGE);
  vmmio_write(q->base, VIRTIO_MMIO_QUEUE_NOTIFY, (u32)qidx);
}

/* Wait for one used entry; false on timeout. */
static int virtq_wait_used(struct virtq *q, u32 *out_len){
  u64 deadline = ticks + 500;
  u64 used_bytes = 4 + 8 * (u64)q->num + 4;
  for (u64 spin = 0; spin < 50000000UL; spin++) {
    virtio_dma_invalidate((u64)q->used, used_bytes);
    dsb_sy();
    u16 idx = q->used->idx;
    if (idx != q->last_used) {
      u16 slot = (u16)(q->last_used % q->num);
      if (out_len) *out_len = q->used->ring[slot].len;
      q->last_used++;
      return 1;
    }
    if (ticks > deadline) return 0;
  }
  return 0;
}

static struct vring_desc *vinput_desc(struct vinput_dev *d){
  return (struct vring_desc *)d->qmem;
}
static struct vring_avail *vinput_avail(struct vinput_dev *d){
  return (struct vring_avail *)(d->qmem + (u64)d->num * sizeof(struct vring_desc));
}
static struct vring_used *vinput_used(struct vinput_dev *d){
  return (struct vring_used *)(d->qmem + PAGE);
}

/* Read a NUL-terminated name from the virtio-input device config. */
static int vinput_config_name(u64 base, char *out, int cap){
  if (cap <= 0) return 0;
  *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG) = 0x01; /* ID_NAME */
  *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG + 1) = 0;
  dsb_sy();
  u32 size = *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG + 2);
  if ((int)size > cap - 1) size = (u32)(cap - 1);
  for (u32 i = 0; i < size; i++)
    out[i] = (char)*(volatile u8 *)(base + VIRTIO_MMIO_CONFIG + 8 + i);
  out[size] = 0;
  return size > 0;
}

/* Read min/max for an ABS axis (VIRTIO_INPUT_CFG_ABS_INFO). */
static int vinput_config_abs(u64 base, int axis, int *min, int *max){
  *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG) = 0x12; /* ABS_INFO */
  *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG + 1) = (u8)axis;
  dsb_sy();
  u32 size = *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG + 2);
  if (size < 8) return 0;
  u32 lo = *(volatile u32 *)(base + VIRTIO_MMIO_CONFIG + 8);
  u32 hi = *(volatile u32 *)(base + VIRTIO_MMIO_CONFIG + 12);
  if (hi <= lo) return 0;
  *min = (int)lo;
  *max = (int)hi;
  return 1;
}

static int vinput_setup(u64 base, struct vinput_dev *d){
  u32 version = 0;
  if (!virtio_begin(base, &version, 0, 0)) return 0;
  d->base = base;
  d->version = version;

  /* Device identification and tablet ABS range, before DRIVER_OK. */
  d->name[0] = 0;
  vinput_config_name(base, d->name, sizeof d->name);
  d->abs_pos_x = INPUT_SCREEN_W / 2;
  d->abs_pos_y = INPUT_SCREEN_H / 2;
  int has_x = vinput_config_abs(base, ABS_X, &d->abs_min_x, &d->abs_max_x);
  int has_y = vinput_config_abs(base, ABS_Y, &d->abs_min_y, &d->abs_max_y);
  d->has_abs = has_x && has_y;

  struct virtq q;
  if (!virtio_queue_setup(base, version, 0, VIRTIO_QUEUE_SIZE, d->qmem, &q)) return 0;
  d->num = q.num;
  struct vring_desc *desc = q.desc;
  struct vring_avail *avail = q.avail;
  for (int i = 0; i < d->num; i++) {
    desc[i].addr = (u64)&d->bufs[i];
    desc[i].len = sizeof(struct virtio_input_event);
    desc[i].flags = VIRTQ_DESC_F_WRITE;
    desc[i].next = 0;
    avail->ring[i] = (u16)i;
  }
  avail->flags = 0;
  avail->idx = (u16)d->num;
  d->avail_idx = (u16)d->num;
  d->last_used = 0;
  dsb_sy();

  virtio_driver_ok(base, version);
  vmmio_write(base, VIRTIO_MMIO_QUEUE_NOTIFY, 0);
  d->used = 1;
  return 1;
}

static int key_space(void){
  return KEY_RING_SIZE - (int)(key_wr - key_rd);
}
static void key_put(u8 b){
  if (key_wr - key_rd < KEY_RING_SIZE)
    key_ring[key_wr++ & (KEY_RING_SIZE - 1)] = b;
}
static void key_emit_scancode(u8 scan, int ext, int release){
  if (key_space() < (ext ? 2 : 1)) return;
  if (ext) key_put(0xE0);
  key_put(release ? (u8)(scan | 0x80) : scan);
}

/* Linux evdev KEY_* code to PS/2 Set 1 scancode. Codes 1..83 line up with
   the Set 1 codes (Esc, digits, letters, punctuation, F1-F10, keypad);
   navigation and the extra modifiers use the E0 prefix. */
static int linux_key_to_ps2(u16 code, u8 *scan, int *ext){
  *ext = 0;
  if (code >= 1 && code <= 83) {
    *scan = (u8)code;
    return 1;
  }
  switch (code) {
  case 86:  *scan = 0x56; return 1;             /* KEY_102ND */
  case 87:  *scan = 0x57; return 1;             /* KEY_F11 */
  case 88:  *scan = 0x58; return 1;             /* KEY_F12 */
  case 96:  *scan = 0x1C; *ext = 1; return 1;   /* KEY_KPENTER */
  case 97:  *scan = 0x1D; *ext = 1; return 1;   /* KEY_RIGHTCTRL */
  case 98:  *scan = 0x35; *ext = 1; return 1;   /* KEY_KPSLASH */
  case 100: *scan = 0x38; *ext = 1; return 1;   /* KEY_RIGHTALT */
  case 102: *scan = 0x47; *ext = 1; return 1;   /* KEY_HOME */
  case 103: *scan = 0x48; *ext = 1; return 1;   /* KEY_UP */
  case 104: *scan = 0x49; *ext = 1; return 1;   /* KEY_PAGEUP */
  case 105: *scan = 0x4B; *ext = 1; return 1;   /* KEY_LEFT */
  case 106: *scan = 0x4D; *ext = 1; return 1;   /* KEY_RIGHT */
  case 107: *scan = 0x4F; *ext = 1; return 1;   /* KEY_END */
  case 108: *scan = 0x50; *ext = 1; return 1;   /* KEY_DOWN */
  case 109: *scan = 0x51; *ext = 1; return 1;   /* KEY_PAGEDOWN */
  case 110: *scan = 0x52; *ext = 1; return 1;   /* KEY_INSERT */
  case 111: *scan = 0x53; *ext = 1; return 1;   /* KEY_DELETE */
  case 125: *scan = 0x5B; *ext = 1; return 1;   /* KEY_LEFTMETA */
  case 126: *scan = 0x5C; *ext = 1; return 1;   /* KEY_RIGHTMETA */
  case 127: *scan = 0x5D; *ext = 1; return 1;   /* KEY_COMPOSE */
  }
  return 0;
}

static void input_handle_key(u16 code, u32 value){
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

static void mouse_put(u8 b){
  mouse_ring[mouse_wr++ & (MOUSE_RING_SIZE - 1)] = b;
}
static void mouse_put_packet(u8 flags, u8 dx, u8 dy){
  if (mouse_wr - mouse_rd + 3 > MOUSE_RING_SIZE) return;
  mouse_put(flags);
  mouse_put(dx);
  mouse_put(dy);
}

/* Send one or more 3-byte PS/2 packets for the accumulated movement. */
static void mouse_flush(void){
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

static int abs_scale(int v, int min, int max, int extent){
  if (max <= min) return 0;
  if (v < min) v = min; else if (v > max) v = max;
  return (int)(((long long)(v - min) * (extent - 1)) / (max - min));
}

static void input_handle_event(struct vinput_dev *d, u16 type, u16 code, u32 value){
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
    if (!d->has_abs) { /* tablet without readable ABS_INFO: assume 15-bit */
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
          int x = abs_scale(d->abs_raw_x, d->abs_min_x, d->abs_max_x, INPUT_SCREEN_W);
          mouse_pending_dx += x - d->abs_pos_x;
          d->abs_pos_x = x;
          d->abs_seen_x = 0;
        }
        if (d->abs_seen_y) {
          int y = abs_scale(d->abs_raw_y, d->abs_min_y, d->abs_max_y, INPUT_SCREEN_H);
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

static void vinput_poll(void){
  for (int i = 0; i < vinput_count; i++) {
    struct vinput_dev *d = &vinputs[i];
    if (!d->used) continue;
    struct vring_used *used = vinput_used(d);
    dsb_sy();
    u16 seen = used->idx;
    if (seen == d->last_used) continue;
    struct vring_avail *avail = vinput_avail(d);
    while (d->last_used != seen) {
      u16 slot = (u16)(d->last_used % d->num);
      u32 id = used->ring[slot].id;
      d->last_used++;
      if (id >= (u32)d->num) continue;
      volatile struct virtio_input_event *ev = &d->bufs[id];
      u16 type = ev->type;
      u16 code = ev->code;
      u32 value = ev->value;
      avail->ring[d->avail_idx % d->num] = (u16)id;
      d->avail_idx++;
      input_handle_event(d, type, code, value);
    }
    avail->idx = d->avail_idx;
    dsb_sy();
    vmmio_write(d->base, VIRTIO_MMIO_QUEUE_NOTIFY, 0);
  }
}

static void virtio_input_init(void){
  vinput_count = 0;
  key_rd = key_wr = 0;
  mouse_rd = mouse_wr = 0;
  mouse_buttons = mouse_buttons_sent = 0;
  mouse_pending_dx = mouse_pending_dy = 0;
  mouse_wheel = 0;

  for (int slot = 0; slot < VIRTIO_MMIO_SLOTS; slot++) {
    u64 base = VIRTIO_MMIO_BASE + (u64)slot * VIRTIO_MMIO_STRIDE;
    if (vmmio_read(base, VIRTIO_MMIO_MAGIC_VALUE) != VIRTIO_MMIO_MAGIC) continue;
    if (vmmio_read(base, VIRTIO_MMIO_DEVICE_ID) != VIRTIO_ID_INPUT) continue;
    if (vinput_count >= VIRTIO_MAX_INPUT_DEVS) break;
    int idx = vinput_count;
    struct vinput_dev *d = &vinputs[idx];
    memset(d, 0, sizeof *d);
    d->qmem = &vinput_qmem[idx][0];
    d->bufs = &vinput_bufs[idx][0];
    if (!vinput_setup(base, d)) {
      say("kernel: virtio-input init failed at "); hex(base); say("\n");
      continue;
    }
    say("kernel: virtio-input at "); hex(base);
    say(" v"); serial((char)('0' + (d->version == 2 ? 2 : 1)));
    say(" ");
    for (int k = 0; d->name[k]; k++) {
      char c = d->name[k];
      serial((c >= 32 && c < 127) ? c : '?');
    }
    if (d->has_abs) say(" (tablet)");
    say(" eventq "); hex((u64)d->num); say("\n");
    vinput_count++;
  }
  if (!vinput_count) say("kernel: input: no virtio-input devices\n");
}

/* ---- virtio-blk (device_id 2) ---- */
#define VIRTIO_BLK_F_FLUSH_LOW  (1u << 9)
#define VIRTIO_BLK_T_IN         0u
#define VIRTIO_BLK_T_OUT        1u
#define VIRTIO_BLK_T_FLUSH      4u
#define VIRTIO_BLK_CHUNK_SECTORS 64

struct virtio_blk_req {
  u32 type;
  u32 reserved;
  u64 sector;
} __attribute__((packed));

static struct virtq vblk_q;
static u8 vblk_qmem[2 * PAGE] __attribute__((aligned(PAGE)));
static struct virtio_blk_req vblk_hdr __attribute__((aligned(64)));
static u8 vblk_status __attribute__((aligned(64)));
static u64 vblk_sectors;
static int vblk_present, vblk_flush_ok;

static int vblk_request(u32 type, u64 sector, u64 data_addr, u32 data_len){
  if (!vblk_present) return 0;
  vblk_hdr.type = type;
  vblk_hdr.reserved = 0;
  vblk_hdr.sector = sector;
  vblk_status = 0xFF;

  struct vring_desc *d = vblk_q.desc;
  d[0].addr = (u64)&vblk_hdr;
  d[0].len = sizeof vblk_hdr;
  d[0].flags = VIRTQ_DESC_F_NEXT;
  d[0].next = 1;

  if (type == VIRTIO_BLK_T_FLUSH) {
    d[1].addr = (u64)&vblk_status;
    d[1].len = 1;
    d[1].flags = VIRTQ_DESC_F_WRITE;
    d[1].next = 0;
  } else {
    if (!data_addr || !data_len) return 0;
    d[1].addr = data_addr;
    d[1].len = data_len;
    d[1].flags = (type == VIRTIO_BLK_T_IN ? VIRTQ_DESC_F_WRITE : 0) | VIRTQ_DESC_F_NEXT;
    d[1].next = 2;
    d[2].addr = (u64)&vblk_status;
    d[2].len = 1;
    d[2].flags = VIRTQ_DESC_F_WRITE;
    d[2].next = 0;
    /* Clean before the device reads the write data, or before it overwrites
       the read buffer (discarding any stale dirty lines). */
    virtio_dma_clean(data_addr, data_len);
  }
  virtio_dma_clean((u64)&vblk_hdr, sizeof vblk_hdr);
  virtio_dma_clean((u64)&vblk_status, 1);
  virtq_add_avail(&vblk_q, 0, 0);
  if (!virtq_wait_used(&vblk_q, 0)) return 0;
  virtio_dma_invalidate((u64)&vblk_status, 1);
  if (type == VIRTIO_BLK_T_IN) virtio_dma_invalidate(data_addr, data_len);
  return vblk_status == 0;
}

static void virtio_blk_init(void){
  vblk_present = 0;
  vblk_sectors = 0;
  vblk_flush_ok = 0;

  for (int slot = 0; slot < VIRTIO_MMIO_SLOTS; slot++) {
    u64 base = VIRTIO_MMIO_BASE + (u64)slot * VIRTIO_MMIO_STRIDE;
    if (vmmio_read(base, VIRTIO_MMIO_MAGIC_VALUE) != VIRTIO_MMIO_MAGIC) continue;
    if (vmmio_read(base, VIRTIO_MMIO_DEVICE_ID) != VIRTIO_ID_BLOCK) continue;
    u32 version = 0, got = 0;
    if (!virtio_begin(base, &version, VIRTIO_BLK_F_FLUSH_LOW, &got)) {
      say("kernel: virtio-blk init failed at "); hex(base); say("\n");
      continue;
    }
    if (!virtio_queue_setup(base, version, 0, VIRTIO_QUEUE_SIZE, vblk_qmem, &vblk_q)) {
      say("kernel: virtio-blk queue setup failed at "); hex(base); say("\n");
      continue;
    }
    virtio_driver_ok(base, version);
    u32 lo = vmmio_read(base, VIRTIO_MMIO_CONFIG);
    u32 hi = vmmio_read(base, VIRTIO_MMIO_CONFIG + 4);
    vblk_sectors = (u64)lo | ((u64)hi << 32);
    vblk_present = 1;
    vblk_flush_ok = (got & VIRTIO_BLK_F_FLUSH_LOW) != 0;
    say("kernel: virtio-blk at "); hex(base);
    say(" v"); serial((char)('0' + (version == 2 ? 2 : 1)));
    say(" capacity "); hex(vblk_sectors); say(" sectors\n");
    return;
  }
  say("kernel: blk: no virtio-blk devices\n");
}

long hw_blk_present(void){ return vblk_present; }
long hw_blk_sectors(void){ return (long)vblk_sectors; }

long hw_blk_read(long lba, long count, long addr){
  if (!vblk_present || lba < 0 || count <= 0 || addr == 0) return 0;
  u64 start = (u64)lba, left = (u64)count;
  if (start > vblk_sectors || left > vblk_sectors - start) return 0;
  u64 dst = (u64)addr;
  while (left) {
    u32 chunk = left > VIRTIO_BLK_CHUNK_SECTORS ? VIRTIO_BLK_CHUNK_SECTORS : (u32)left;
    u32 bytes = chunk * 512u;
    if (!vblk_request(VIRTIO_BLK_T_IN, start, dst, bytes)) return 0;
    start += chunk;
    left -= chunk;
    dst += bytes;
  }
  return 1;
}

long hw_blk_write(long lba, long count, long addr){
  if (!vblk_present || lba < 0 || count <= 0 || addr == 0) return 0;
  u64 start = (u64)lba, left = (u64)count;
  if (start > vblk_sectors || left > vblk_sectors - start) return 0;
  u64 src = (u64)addr;
  while (left) {
    u32 chunk = left > VIRTIO_BLK_CHUNK_SECTORS ? VIRTIO_BLK_CHUNK_SECTORS : (u32)left;
    u32 bytes = chunk * 512u;
    if (!vblk_request(VIRTIO_BLK_T_OUT, start, src, bytes)) return 0;
    start += chunk;
    left -= chunk;
    src += bytes;
  }
  return 1;
}

long hw_blk_flush(void){
  if (!vblk_present) return 0;
  if (!vblk_flush_ok) return 1;
  return vblk_request(VIRTIO_BLK_T_FLUSH, 0, 0, 0);
}

/* ---- virtio-net (device_id 1) ---- */
#define VIRTIO_NET_F_MAC_LOW    (1u << 5)
#define VIRTIO_NET_QUEUE_RX     0
#define VIRTIO_NET_QUEUE_TX     1
#define VIRTIO_NET_BUF_BYTES    2048
#define VIRTIO_NET_MAX_FRAME    1514

static struct virtq vnet_rxq, vnet_txq;
static u8 vnet_rx_qmem[2 * PAGE] __attribute__((aligned(PAGE)));
static u8 vnet_tx_qmem[2 * PAGE] __attribute__((aligned(PAGE)));
static u8 vnet_rx_bufs[VIRTIO_QUEUE_SIZE][VIRTIO_NET_BUF_BYTES] __attribute__((aligned(64)));
static u8 vnet_tx_buf[VIRTIO_NET_BUF_BYTES] __attribute__((aligned(64)));
static u8 vnet_mac[6];
static int vnet_present, vnet_hdr_len;

static void virtio_net_init(void){
  vnet_present = 0;
  vnet_hdr_len = 0;

  for (int slot = 0; slot < VIRTIO_MMIO_SLOTS; slot++) {
    u64 base = VIRTIO_MMIO_BASE + (u64)slot * VIRTIO_MMIO_STRIDE;
    if (vmmio_read(base, VIRTIO_MMIO_MAGIC_VALUE) != VIRTIO_MMIO_MAGIC) continue;
    if (vmmio_read(base, VIRTIO_MMIO_DEVICE_ID) != VIRTIO_ID_NET) continue;
    u32 version = 0, got = 0;
    if (!virtio_begin(base, &version, VIRTIO_NET_F_MAC_LOW, &got)) {
      say("kernel: virtio-net init failed at "); hex(base); say("\n");
      continue;
    }
    if (!virtio_queue_setup(base, version, VIRTIO_NET_QUEUE_RX, VIRTIO_QUEUE_SIZE,
                            vnet_rx_qmem, &vnet_rxq) ||
        !virtio_queue_setup(base, version, VIRTIO_NET_QUEUE_TX, VIRTIO_QUEUE_SIZE,
                            vnet_tx_qmem, &vnet_txq)) {
      say("kernel: virtio-net queue setup failed at "); hex(base); say("\n");
      continue;
    }
    vnet_hdr_len = version == 2 ? 12 : 10;
    for (int i = 0; i < vnet_rxq.num; i++) {
      vnet_rxq.desc[i].addr = (u64)&vnet_rx_bufs[i][0];
      vnet_rxq.desc[i].len = VIRTIO_NET_BUF_BYTES;
      vnet_rxq.desc[i].flags = VIRTQ_DESC_F_WRITE;
      vnet_rxq.desc[i].next = 0;
      vnet_rxq.avail->ring[i] = (u16)i;
    }
    vnet_rxq.avail->flags = 0;
    vnet_rxq.avail->idx = (u16)vnet_rxq.num;
    vnet_rxq.last_used = 0;
    dsb_sy();
    virtio_dma_clean((u64)vnet_rx_qmem, PAGE);
    virtio_driver_ok(base, version);
    for (int i = 0; i < 6; i++)
      vnet_mac[i] = *(volatile u8 *)(base + VIRTIO_MMIO_CONFIG + (u32)i);
    vnet_present = 1;
    vmmio_write(base, VIRTIO_MMIO_QUEUE_NOTIFY, VIRTIO_NET_QUEUE_RX);
    say("kernel: virtio-net at "); hex(base);
    say(" v"); serial((char)('0' + (version == 2 ? 2 : 1)));
    say(" mac ");
    for (int i = 0; i < 6; i++) {
      if (i) serial(':');
      u8 b = vnet_mac[i];
      serial("0123456789abcdef"[b >> 4]);
      serial("0123456789abcdef"[b & 15]);
    }
    say("\n");
    return;
  }
  say("kernel: net: no virtio-net devices\n");
}

long hw_net_present(void){ return vnet_present; }
long hw_net_mac(long index){
  if (!vnet_present || index < 0 || index >= 6) return -1;
  return (long)vnet_mac[index];
}

long hw_net_tx(long addr, long len){
  if (!vnet_present || addr == 0 || len <= 0 || len > VIRTIO_NET_MAX_FRAME) return 0;
  u32 frame_len = (u32)len;
  if (frame_len < 60) frame_len = 60; /* minimum Ethernet frame */
  u32 total = (u32)vnet_hdr_len + frame_len;
  if (total > sizeof vnet_tx_buf) return 0;
  memset(vnet_tx_buf, 0, total);
  volatile u8 *src = (volatile u8 *)addr;
  for (u32 i = 0; i < (u32)len; i++) vnet_tx_buf[vnet_hdr_len + i] = src[i];

  struct vring_desc *d = vnet_txq.desc;
  d[0].addr = (u64)vnet_tx_buf;
  d[0].len = total;
  d[0].flags = 0;
  d[0].next = 0;
  virtio_dma_clean((u64)vnet_tx_buf, total);
  virtq_add_avail(&vnet_txq, VIRTIO_NET_QUEUE_TX, 0);
  return virtq_wait_used(&vnet_txq, 0) ? 1 : 0;
}

long hw_net_rx(long addr, long cap){
  if (!vnet_present || addr == 0 || cap <= 0) return 0;
  for (int tries = 0; tries < vnet_rxq.num; tries++) {
    u64 used_bytes = 4 + 8 * (u64)vnet_rxq.num + 4;
    virtio_dma_invalidate((u64)vnet_rxq.used, used_bytes);
    dsb_sy();
    if (vnet_rxq.used->idx == vnet_rxq.last_used) return 0;
    u16 slot = (u16)(vnet_rxq.last_used % vnet_rxq.num);
    u32 id = vnet_rxq.used->ring[slot].id;
    u32 used_len = vnet_rxq.used->ring[slot].len;
    vnet_rxq.last_used++;
    if (id >= (u32)vnet_rxq.num) continue;

    u64 buf = (u64)&vnet_rx_bufs[id][0];
    u32 inv_len = used_len > VIRTIO_NET_BUF_BYTES ? VIRTIO_NET_BUF_BYTES : used_len;
    virtio_dma_invalidate(buf, inv_len);

    long result = 0;
    if (used_len > (u32)vnet_hdr_len) {
      u32 frame_len = used_len - (u32)vnet_hdr_len;
      if (frame_len > VIRTIO_NET_MAX_FRAME) frame_len = VIRTIO_NET_MAX_FRAME;
      if (frame_len > (u32)cap) frame_len = (u32)cap;
      volatile u8 *dst = (volatile u8 *)addr;
      for (u32 i = 0; i < frame_len; i++)
        dst[i] = vnet_rx_bufs[id][vnet_hdr_len + i];
      result = (long)frame_len;
    }

    vnet_rxq.avail->ring[vnet_rxq.avail->idx % vnet_rxq.num] = (u16)id;
    dsb_sy();
    vnet_rxq.avail->idx++;
    virtio_dma_clean((u64)vnet_rx_qmem, PAGE);
    vmmio_write(vnet_rxq.base, VIRTIO_MMIO_QUEUE_NOTIFY, VIRTIO_NET_QUEUE_RX);
    if (result > 0) return result;
  }
  return 0;
}

long hw_key(void){
  vinput_poll();
  if (key_rd == key_wr) return -1;
  return (long)key_ring[key_rd++ & (KEY_RING_SIZE - 1)];
}
long hw_mouse(void){
  vinput_poll();
  if (mouse_rd == mouse_wr) return -1;
  return (long)mouse_ring[mouse_rd++ & (MOUSE_RING_SIZE - 1)];
}

static int mappable(long phys, long len){
  return phys >= 0 && len >= 0 && (u64)phys + (u64)len <= VBASE;
}
static long map_phys(long phys, long len, u64 flags){
  if (!mappable(phys, len)) return 0;
  u64 start = (u64)phys & ~0x1FFFFFUL;
  u64 end = ((u64)phys + (u64)len + 0x1FFFFFUL) & ~0x1FFFFFUL;
  int changed = 0;
  for (u64 a = start; a < end; a += 0x200000UL) {
    if (a < 0x100000000UL) continue;   /* boot identity map covers first 4 GB */
    u64 *e = entry(a, 21, 1);
    if (e && !(*e & PTE_VALID)) {
      *e = a | flags;
      changed = 1;
    }
  }
  if (changed) { dsb_sy(); tlb_flush_all(); }
  return phys;
}
long hw_map(long phys, long len){ return map_phys(phys, len, BLOCK_DEVICE); }
long hw_map_screen(long phys, long len){ return map_phys(phys, len, BLOCK_NC); }

long hw_boot_info(long n){
  return (n >= 0 && n < 11) ? (long)boot_fb[n] : 0;
}
static u8 dma_pool[16 << 20] __attribute__((aligned(4096)));
static u64 dma_used;
long hw_dma(long len){
  if (len < 0) return 0;
  u64 a = (u64)dma_pool + dma_used;
  if ((u64)len > sizeof dma_pool - dma_used + 4095UL) return 0;
  len = (len + 4095) & ~4095L;
  if (dma_used + (u64)len > sizeof dma_pool) return 0;
  dma_used += (u64)len;
  for (long i = 0; i < len; i++) ((u8 *)a)[i] = 0;
  return (long)a;
}

long hw_stdout(void){
  if (outr == outw) fflush(0);
  return outr == outw ? -1 : (long)(u8)out[outr++ % sizeof out];
}
long hw_stat(long w){
  return w == 0 ? (long)ram_total :
         w == 1 ? (long)(used_frames * PAGE) :
         w == 2 ? (long)faults :
         w == 3 ? (long)rams : (long)faults;
}
long hw_viewport_width(void){ return 1280; }
long hw_viewport_height(void){ return 720; }
void hw_wrmsr(long m, long v){ (void)m; (void)v; }
long hw_rdmsr(long m){ (void)m; return 0; }
long hw_multiboot(void){ return 0; }
long hw_bootargs(void){ return (long)bootargs; }
long hw_fdt(void){ return (long)boot_dtb; }
