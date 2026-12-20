/* The part that cannot be Ruby: what must exist before Ruby's runtime can
   allocate memory (paging, faults, the ~20 syscalls musl makes). */
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
typedef uint64_t u64; typedef uint32_t u32; typedef uint8_t u8;
#define PAGE 4096UL
#define VBASE 0x10000000000UL
extern u64 pml4[], gdt[]; extern char _end[], __tdata_start[], __tdata_end[], __tbss_end[];
void syscall_entry(void); void enter_user(void *);

static inline void out8(uint16_t p, u8 v){ __asm__ volatile("outb %0,%1"::"a"(v),"Nd"(p)); }
static inline u8 in8(uint16_t p){ u8 v; __asm__ volatile("inb %1,%0":"=a"(v):"Nd"(p)); return v; }
static inline void wrmsr(u32 m, u64 v){ __asm__ volatile("wrmsr"::"c"(m),"a"((u32)v),"d"((u32)(v>>32))); }
static inline u64 rdmsr(u32 m){ u32 lo, hi; __asm__ volatile("rdmsr":"=a"(lo),"=d"(hi):"c"(m)); return ((u64)hi<<32)|lo; }
static void serial(char c){ while(!(in8(0x3FD)&0x20)); out8(0x3F8,c); }
static void say(const char*s){ while(*s) serial(*s++); }
static void hex(u64 v){ for(int i=60;i>=0;i-=4) serial("0123456789abcdef"[(v>>i)&15]); }
static void halt(void){ for(;;) __asm__ volatile("cli;hlt"); }

/* ---- physical frames + demand-paged anonymous memory ---- */
/* the usable RAM below 1 GB (what boot.S maps), in up to 64 ranges; frames come from them in order */
static struct { u64 start, end; } ram[64]; static int rams, ram_at; static u64 ram_total;
static u64 next_frame, free_list, used_frames, faults, vnext = VBASE;
static u64 frame(void){
  u64 f = free_list;
  if (f) free_list = *(u64*)f;
  else {
    while (next_frame >= ram[ram_at].end && ram_at+1 < rams) next_frame = ram[++ram_at].start;
    if (next_frame >= ram[ram_at].end) { say("\nPANIC: out of memory\n"); halt(); }
    f = next_frame; next_frame += PAGE;
  }
  used_frames++;
  u64 *p=(u64*)f; for (int i=0;i<512;i++) p[i]=0;
  return f;
}
/* the entry for va at the level of shift: 12 = its page, 21 = its page table;
   0 where a large page (device memory, hw_map) covers va, which has no table below */
#define LARGE 0x80UL
static u64 *entry(u64 va, int shift, int make){
  u64 *t = pml4;
  for (int s=39; s>shift; s-=9){
    u64 *e=&t[(va>>s)&511];
    if (!(*e&1)) { if(!make) return 0; *e = frame()|3; }
    if (*e&LARGE) return 0;
    t=(u64*)(*e & ~0xFFFUL);
  }
  return &t[(va>>shift)&511];
}
static u64 *pte(u64 va, int make){ return entry(va,12,make); }
static void unframe(u64 f){ *(u64*)f=free_list; free_list=f; used_frames--; }
#define GUARD 0x200UL   /* a page table entry: not present, PROT_NONE */
static void release(u64 va, u64 len){
  for (u64 a=va,e=va+len; a<e; ){
    u64 next=(a|0x1FFFFF)+1, *pd=entry(a,21,0);
    if (!pd || !(*pd&1) || (*pd&LARGE)) { a=next; continue; }
    u64 *t=(u64*)(*pd&~0xFFFUL), first=a; int used=0;
    for (; a<e && a<next; a+=PAGE){
      u64 *p=&t[(a>>12)&511], old=*p; *p=0;
      if (old&1){ __asm__ volatile("invlpg (%0)"::"r"(a)); unframe(old&~0xFFFUL); }
    }
    for (int i=0;i<512;i++) used|=t[i]!=0;
    if (!used) { *pd=0; __asm__ volatile("invlpg (%0)"::"r"(first)); unframe((u64)t); }
  }
}
static void protect(u64 va, u64 len, int prot){
  if (va<VBASE) return;
  if (!prot) release(va,len);
  for (u64 a=va; a<va+len; a+=PAGE){ u64 *p=pte(a,!prot); if (!p) continue; if (!prot) *p=GUARD; else if (*p==GUARD) *p=0; }
}

/* SIGSEGV for a guard page: the runtime's handler raises SystemStackError */
static void (*segv_handler)(int, void *, void *); static u64 alt_sp, fault_va;
static void say(const char*), halt(void);
static void deliver_segv(void){
  static u64 info[16], uctx[128]; info[0]=11; info[2]=fault_va;   /* si_signo, si_addr */
  segv_handler(11, info, uctx);
  say("\nPANIC: SIGSEGV handler returned\n"); halt();
}
struct iframe { u64 ip, cs, fl, sp, ss; };
__attribute__((interrupt)) static void on_fault(volatile struct iframe *f, u64 err){
  u64 va; __asm__ volatile("mov %%cr2,%0":"=r"(va));
  if (!(err&1) && va>=VBASE && va<vnext){ faults++; u64 *p=pte(va,1);
    if (p && *p!=GUARD) { *p=frame()|3; return; }
    if (p && segv_handler && alt_sp) { fault_va=va; f->ip=(u64)deliver_segv; f->sp=alt_sp-8; return; } }
  say("\nPANIC: page fault at "); hex(va); say(" rip "); hex(f->ip); say("\n"); halt();
}
__attribute__((interrupt)) static void on_gp(struct iframe *f, u64 err){ say("\nPANIC: #GP rip "); hex(f->ip); say("\n"); halt(); }
__attribute__((interrupt)) static void on_ud(struct iframe *f){ say("\nPANIC: #UD rip "); hex(f->ip); say("\n"); halt(); }

/* ---- interrupts: only record the event; Ruby handles it ---- */
static volatile u64 ticks; static volatile u8 keys[256]; static volatile u8 kr, kw;
static volatile u8 mice[256]; static volatile u8 mr, mw;
/* SIGALRM with every tick, a hundred times a second, once Ruby traps it. The runtime's handler only notes the signal; the trap's
   block runs at the interpreter's next safe point, where it can stop a program (Scheduler#stop_requested?)
   or take the CPU from it (Scheduler#preempt) */
static void (*alarm_handler)(int);
static void tick(void){ ++ticks; if (alarm_handler) alarm_handler(14); }
/* the PIT through the PIC (IRQ 0), or the local APIC's own timer (lib/timer.rb picks one) */
__attribute__((interrupt)) static void on_timer(struct iframe *f){ tick(); out8(0x20,0x20); }
__attribute__((interrupt)) static void on_apic_timer(struct iframe *f){
  tick(); u64 base=rdmsr(0x1B);
  if (base&0x400) wrmsr(0x80B,0); else *(volatile u32*)((base&0xFFFFF000UL)+0xB0)=0;   /* x2APIC: an MSR; else MMIO */
}
/* spurious interrupts (the APIC's, the PICs' IRQ 7 and 15) get no end of interrupt, except the master's for the slave */
__attribute__((interrupt)) static void on_spurious(struct iframe *f){}
__attribute__((interrupt)) static void on_spurious_slave(struct iframe *f){ out8(0x20,0x20); }
__attribute__((interrupt)) static void on_key(struct iframe *f){ keys[kw++]=in8(0x60); out8(0x20,0x20); }
__attribute__((interrupt)) static void on_mouse(struct iframe *f){ mice[mw++]=in8(0x60); out8(0xA0,0x20); out8(0x20,0x20); }

static struct { uint16_t lo,sel; u8 ist,type; uint16_t mid; u32 hi,z; } __attribute__((packed)) idt[256];
static void gate(int n, void *h, int ist){ u64 a=(u64)h; idt[n].lo=a; idt[n].sel=8; idt[n].ist=ist; idt[n].type=0x8E; idt[n].mid=a>>16; idt[n].hi=a>>32; }
static struct { u32 r0; u64 rsp[3], r1, ist[7], r2; uint16_t r3, iomap; } __attribute__((packed)) tss;
static u8 ist1[16384] __attribute__((aligned(16))), ist2[16384] __attribute__((aligned(16)));

/* stdout is a byte queue: Ruby's Screen draws it (hw_stdout). stderr is serial. */
static char out[1<<18]; static u64 outr, outw;
static void put(int fd, char c){ if (fd==2) serial(c); else if (fd==1 && outw-outr<sizeof out) out[outw++%sizeof out]=c; }
struct iov { const char *p; size_t n; };
long syscall_c(long a, long b, long c, long d, long e, long f, long nr){
  switch (nr) {
  case SYS_write: for(long i=0;i<c;i++) put(a,((char*)b)[i]); return c;
  case SYS_writev: { long t=0; struct iov*v=(void*)b; for(long i=0;i<c;i++){ for(size_t j=0;j<v[i].n;j++) put(a,v[i].p[j]); t+=v[i].n; } return t; }
  case SYS_mmap: { if ((int)e>=0) return -19; if (d&0x10) return a;
    u64 r=vnext; vnext=r+((b+PAGE-1)&~(PAGE-1)); return r; }
  case SYS_munmap: release(a,b); return 0;
  case SYS_madvise: if (c==4) release(a,b); return 0;
  case SYS_brk: return 0;                       /* musl falls back to mmap */
  case SYS_arch_prctl: if (a==0x1002) { wrmsr(0xC0000100,b); return 0; } return -22;
  case SYS_clock_gettime: ((u64*)b)[0]=ticks/100; ((u64*)b)[1]=(ticks%100)*10000000; return 0;
  case SYS_prlimit64: if (d) { ((u64*)d)[0]=8<<20; ((u64*)d)[1]=8<<20; } return 0;
  case SYS_rt_sigaction: if (b && a==11) segv_handler=*(void**)b>(void*)1 ? *(void**)b : 0;
    if (b && a==14) alarm_handler=*(void**)b>(void*)1 ? *(void**)b : 0;
    if (c) for(int i=0;i<4;i++) ((u64*)c)[i]=0; return 0;
  case SYS_mprotect: protect(a,b,c); return 0;
  case SYS_sigaltstack: if (a) alt_sp=(((u64*)a)[0]+((u64*)a)[2])&~15UL; return 0;
  case SYS_mremap: return -12;                  /* musl copies instead */
  case SYS_rt_sigprocmask: return 0;
  case SYS_set_tid_address: case SYS_gettid: case SYS_getpid: return 1;
  case SYS_ioctl: if (b==0x5413 && (a==1||a==2)) { uint16_t *w=(void*)c; w[0]=25; w[1]=80; w[2]=w[3]=0; return 0; } return -25; /* stdout is a tty */
  case SYS_open: case SYS_openat: { const char *p=(char*)(nr==SYS_open?a:b); return strcmp(p,"/dev/null")?-2:3; }
  case SYS_stat: case SYS_lstat: case SYS_newfstatat: case SYS_access: case SYS_readlink: return -2;  /* no files here */
  case SYS_getcwd: if (b<2) return -34; ((char*)a)[0]='/'; ((char*)a)[1]=0; return 2;
  case SYS_read: case SYS_readv: case SYS_close: return 0;
  case SYS_fstat: case SYS_fcntl: case SYS_pipe: return -9;
  case SYS_getuid: case SYS_geteuid: case SYS_getgid: case SYS_getegid: return 0;
  case SYS_exit: case SYS_exit_group: while(outr<outw) serial(out[outr++%sizeof out]); say("\n[ruby exited]\n"); halt();
  }
  say("[syscall? "); hex(nr); say("]\n"); return -38;
}

/* ---- what the boot loader tells: the usable memory, and the screen it set up ---- */
/* GRUB's tables may lie anywhere below 4 GB, and boot.S maps only the first
   GB: while kmain copies them, the GB they are in is mapped too */
static u64 early_pd[3][512] __attribute__((aligned(4096)));
static void *reach(u64 a, u64 len){
  u64 *pdpt=(u64*)(pml4[0]&~0xFFFUL);
  for (u64 s=a>>30; s<=(a+len)>>30 && s<4; s++)
    if (s && !(pdpt[s]&1)) { for (int i=0;i<512;i++) early_pd[s-1][i]=(s<<30)|((u64)i<<21)|0x83; pdpt[s]=(u64)early_pd[s-1]|3; }
  return (void*)a;
}
static void unreach(void){
  u64 *pdpt=(u64*)(pml4[0]&~0xFFFUL), cr3;
  for (int s=1;s<4;s++) if ((pdpt[s]&~0xFFFUL)==(u64)early_pd[s-1]) pdpt[s]=0;
  __asm__ volatile("mov %%cr3,%0; mov %0,%%cr3":"=r"(cr3)::"memory");
}
/* RAM from start to end, less what must never be handed out: everything
   below _end (the first MB, the kernel, its stacks) and the screen */
static u64 fb_start, fb_end;
static void add_ram(u64 start, u64 end){
  if (start<(u64)_end) start=(u64)_end;
  if (end>1UL<<30) end=1UL<<30;
  start=(start+PAGE-1)&~(PAGE-1); end&=~(PAGE-1);
  if (start>=end || rams==64) return;
  if (fb_end>start && fb_start<end) { add_ram(start,fb_start); add_ram(fb_end,end); return; }
  int i=rams++; while (i>0 && ram[i-1].start>start) { ram[i]=ram[i-1]; i--; }   /* kept in order */
  ram[i].start=start; ram[i].end=end; ram_total+=end-start;
}
/* the multiboot information with its command line and memory map, copied
   before the memory they are in is handed out; lib/acpi.rb and lib/timer.rb
   read the copy (hw_multiboot). Called while read_boot_info has them reached. */
static u32 boot_info[32]; static char boot_cmdline[256]; static u8 boot_mmap[4096];
static void keep_boot_info(u32 *m){
  memcpy(boot_info,m,sizeof boot_info);
  if (m[0]&4) { strncpy(boot_cmdline,reach(m[4],sizeof boot_cmdline),sizeof boot_cmdline-1); boot_info[4]=(u32)(u64)boot_cmdline; }
  if (m[0]&64) { if (m[11]>sizeof boot_mmap) boot_info[11]=sizeof boot_mmap; memcpy(boot_mmap,reach(m[12],boot_info[11]),boot_info[11]); boot_info[12]=(u32)(u64)boot_mmap; }
}
/* the framebuffer, for Ruby (hw_boot_info): address, pitch, width, height,
   bits per pixel, then position and size of red, green and blue; 0s if none */
static u64 boot_fb[11];
static void read_boot_info(u32 *mbi){
  u32 *m=reach((u64)mbi,sizeof boot_info); u8 *b=(u8*)m;
  keep_boot_info(m);
  if ((m[0]&(1<<12)) && b[109]==1) {                    /* a framebuffer with RGB pixels */
    boot_fb[0]=*(u64*)(b+88); boot_fb[1]=m[24]; boot_fb[2]=m[25]; boot_fb[3]=m[26]; boot_fb[4]=b[108];
    for (int i=0;i<6;i++) boot_fb[5+i]=b[112+i];        /* GRUB aligns them to 4, unlike the spec's 110 */
    fb_start=boot_fb[0]&~(PAGE-1); fb_end=(boot_fb[0]+boot_fb[1]*boot_fb[3]+PAGE-1)&~(PAGE-1);
  }
  if (m[0]&(1<<6)) {                                    /* the memory map: type 1 is RAM */
    u8 *e=reach(m[12],m[11]), *last=e+m[11];
    for (; e<last; e+=*(u32*)e+4) if (*(u32*)(e+20)==1) add_ram(*(u64*)(e+4),*(u64*)(e+4)+*(u64*)(e+12));
  }
  if (!rams) add_ram(0x100000,0x100000+(u64)m[2]*1024); /* no map: mem_upper, the RAM above 1 MB */
  unreach();
}

void kmain(u32 *mbi){
  out8(0x3FB,0x80); out8(0x3F8,1); out8(0x3F9,0); out8(0x3FB,3); out8(0x3FA,7);
  say("kernel: boot info at "); hex((u64)mbi); say("\n");
  read_boot_info(mbi); next_frame=ram[0].start;
  wrmsr(0x277,0x0007040600070106UL);  /* PAT entry 1 (PWT alone) becomes write-combining, for the screen */
  u64 t=(u64)&tss; tss.ist[0]=(u64)(ist1+sizeof ist1); tss.ist[1]=(u64)(ist2+sizeof ist2); tss.iomap=sizeof tss;
  gdt[3]=(sizeof tss-1)|((t&0xFFFFFF)<<16)|(0x89UL<<40)|((t>>24&0xFF)<<56); gdt[4]=t>>32;
  __asm__ volatile("ltr %w0"::"r"(0x18));
  gate(6,on_ud,1); gate(13,on_gp,1); gate(14,on_fault,1); gate(32,on_timer,2); gate(33,on_key,2); gate(44,on_mouse,2);
  gate(39,on_spurious,2); gate(47,on_spurious_slave,2); gate(48,on_apic_timer,2); gate(255,on_spurious,2);
  struct { uint16_t n; u64 p; } __attribute__((packed)) idtr={sizeof idt-1,(u64)idt};
  __asm__ volatile("lidt %0"::"m"(idtr));
  wrmsr(0xC0000081,(0x08UL<<32)); wrmsr(0xC0000082,(u64)syscall_entry); wrmsr(0xC0000084,0x700);
  /* what execve would have put on the stack */
  static struct { u32 type,flags; u64 off,va,pa,fsz,msz,al; } ph; static u8 rnd[16]="rubyos-not-rand";
  ph.type=7; ph.va=(u64)__tdata_start; ph.fsz=__tdata_end-__tdata_start; ph.msz=__tbss_end-__tdata_start; ph.al=64;
  extern char main_stack_top[]; u64 top=(u64)main_stack_top; __asm__("":"+r"(top));
  u64 *s=(u64*)top-24; int i=0;
  s[i++]=1; s[i++]=(u64)"rubyos"; s[i++]=0; s[i++]=0;
  s[i++]=3; s[i++]=(u64)&ph; s[i++]=4; s[i++]=56; s[i++]=5; s[i++]=1; s[i++]=6; s[i++]=PAGE; s[i++]=25; s[i++]=(u64)rnd; s[i++]=0; s[i++]=0;
  enter_user(s);
}

/* ---- the hardware, as seen by Ruby through ffi_func ---- */
void hw_outb(long p,long v){ out8(p,v); }
long hw_inb(long p){ return in8(p); }
void hw_outl(long p,long v){ __asm__ volatile("outl %0,%w1"::"a"((u32)v),"Nd"((uint16_t)p)); }
long hw_inl(long p){ u32 v; __asm__ volatile("inl %w1,%0":"=a"(v):"Nd"((uint16_t)p)); return v; }
void hw_poke16(long a,long v){ *(volatile uint16_t*)a=v; }
long hw_peek16(long a){ return *(volatile uint16_t*)a; }
void hw_sti(void){ __asm__ volatile("sti"); }
void hw_hlt(void){ __asm__ volatile("hlt"); }
long hw_ticks(void){ return ticks; }
long hw_key(void){ return kr==kw ? -1 : keys[kr++]; }
long hw_mouse(void){ return mr==mw ? -1 : mice[mr++]; }
/* device memory (a PCI BAR) above the first GB: identity-mapped, 2 MB pages.
   0 for memory at or above VBASE (1 TB), where the heap's addresses begin:
   mapped there, the device and the heap would overwrite each other */
static int mappable(long phys, long len){ return phys>=0 && len>=0 && (u64)phys+len<=VBASE; }
long hw_map(long phys, long len){
  if (!mappable(phys,len)) return 0;
  for (u64 a=phys&~0x1FFFFFUL; a<(u64)phys+len; a+=0x200000) { u64 *e=entry(a,21,1); if(e && !(*e&1)) { *e=a|0x83|0x18; __asm__ volatile("invlpg (%0)"::"r"(a)); } }
  return phys;
}
/* the screen: the same, but write-combining (PAT entry 1, see kmain), so the
   CPU sends pixel stores in bursts instead of one at a time */
long hw_map_screen(long phys, long len){
  if (!mappable(phys,len)) return 0;
  for (u64 a=phys&~0x1FFFFFUL; a<(u64)phys+len; a+=0x200000) { u64 *e=entry(a,21,1); if(e && !(*e&1)) { *e=a|0x83|0x08; __asm__ volatile("invlpg (%0)"::"r"(a)); } }
  return phys;
}
long hw_boot_info(long n){ return n>=0 && n<11 ? (long)boot_fb[n] : 0; }
/* physically contiguous memory for DMA (a sound card's buffers): identity-mapped */
static u8 dma_pool[16<<20] __attribute__((aligned(4096))); static u64 dma_used;
long hw_dma(long len){ u64 a=(u64)dma_pool+dma_used; len=(len+4095)&~4095L; if (dma_used+len>sizeof dma_pool) return 0; dma_used+=len; for(long i=0;i<len;i++) ((u8*)a)[i]=0; return (long)a; }
void hw_outw(long p,long v){ __asm__ volatile("outw %w0,%w1"::"a"((uint16_t)v),"Nd"((uint16_t)p)); }
long hw_inw(long p){ uint16_t v; __asm__ volatile("inw %w1,%w0":"=a"(v):"Nd"((uint16_t)p)); return v; }
void hw_poke32(long a,long v){ *(volatile u32*)a=v; }
void hw_poke64(long a,long v){ *(volatile u64*)a=v; } /* two pixels of the screen at once */
long hw_peek32(long a){ return *(volatile u32*)a; }
void hw_poke8(long a,long v){ *(volatile u8*)a=v; }
long hw_peek8(long a){ return *(volatile u8*)a; }
long hw_stdout(void){ if (outr==outw) fflush(0); return outr==outw ? -1 : (u8)out[outr++%sizeof out]; }
/* 0: the RAM there is for frames, 1: in use, 2: page faults, 3: in how many pieces */
long hw_stat(long w){ return w==0?(long)ram_total:w==1?(long)(used_frames*PAGE):w==3?rams:(long)faults; }
long hw_viewport_width(void){ return 1280; }
long hw_viewport_height(void){ return 720; }
void hw_wrmsr(long m,long v){ wrmsr(m,v); }
long hw_rdmsr(long m){ return rdmsr(m); }
long hw_multiboot(void){ return (long)boot_info; }   /* the copied multiboot information */
