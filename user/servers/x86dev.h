/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef USER_SERVERS_X86DEV_H
#define USER_SERVERS_X86DEV_H

/*
 * **The PC a sandbox's guest sees, as data and arithmetic** -
 * `docs/sandboxes.md` X2, for `vmm_x86.c`.
 *
 * Everything here is pure: no system calls, no globals, the time handed in
 * as a counter and its rate - so `tools/test_x86dev.c` holds all of it to
 * what a guest expects on the Mac, since the only machine that can run it
 * for real is a PC with VT-x and QEMU's TCG emulates none.
 *
 * - **Two 8259A interrupt controllers**, master and slave, as Linux's
 *   `i8259.c` programs them; Linux runs on them with `noapic nolapic`.
 * - **An 8254 timer**: channel 0 on IRQ 0, the guest's clock tick; channel
 *   2 behind port 0x61, which Linux reads to calibrate.
 * - **A 16550A serial port** at 0x3F8 on IRQ 4: the guest's console.
 * - **CPUID, filtered**: the host's answer with what the machine does not
 *   have taken out - no APIC, no XSAVE or AVX, no VMX, one processor.
 * - **Linux's 64-bit boot** (`Documentation/arch/x86/boot.rst`): the zero
 *   page with its setup header, the e820 map and the command line; a GDT
 *   with `__BOOT_CS` and `__BOOT_DS`; identity page tables.
 * - **The guest's page tables walked**, to read an instruction at its RIP.
 * - **The `mov` an MMIO access stopped on, decoded** - which register or
 *   immediate, how wide, which way, and how long the instruction is - since
 *   an EPT violation says where and not what.
 */

#include <stdbool.h>
#include <stdint.h>

/* ------------------------------------------------------------ the 8259s */

struct x86_pic_chip {
    uint8_t irr, isr, imr, level;       /* level: lines a level source holds high */
    uint8_t base;                       /* the vector of its line 0, from ICW2 */
    uint8_t step;                       /* 0 ready; 1, 2, 3 waiting for ICW2-4 */
    bool    want_icw4, single, auto_eoi, read_isr;
    uint8_t elcr;                       /* port 0x4D0/1, kept and read back */
};

struct x86_pic {
    struct x86_pic_chip chip[2];        /* master, slave on its line 2 */
};

void    x86_pic_reset(struct x86_pic *p);
void    x86_pic_write(struct x86_pic *p, uint16_t port, uint8_t value);
uint8_t x86_pic_read(struct x86_pic *p, uint16_t port);
void    x86_pic_edge(struct x86_pic *p, unsigned irq);              /* 0-15 */
void    x86_pic_level(struct x86_pic *p, unsigned irq, bool high);
bool    x86_pic_pending(const struct x86_pic *p);                   /* one to deliver */
int     x86_pic_take(struct x86_pic *p);                            /* its vector, in service */

/* ------------------------------------------------------------- the 8254 */

#define X86_PIT_HZ      1193182u

struct x86_pit_channel {
    uint8_t  mode, access;              /* 0 to 5; 1 low, 2 high, 3 low then high */
    uint32_t reload;                    /* 1 to 65536 */
    uint64_t start;                     /* the counter when it was last loaded */
    uint64_t fired;                     /* periods already turned into edges */
    bool     loaded, write_high, read_high, latched;
    uint16_t latch, partial;
};

struct x86_pit {
    struct x86_pit_channel ch[3];
    uint64_t hz;                        /* the counter's rate */
    bool     gate2, speaker;            /* port 0x61, bits 0 and 1 */
    bool     refresh;                   /* bit 4, which toggles as it is read */
};

void     x86_pit_reset(struct x86_pit *t, uint64_t counter_hz);
void     x86_pit_write(struct x86_pit *t, uint16_t port, uint8_t value, uint64_t now);
uint8_t  x86_pit_read(struct x86_pit *t, uint16_t port, uint64_t now);
bool     x86_pit_due(struct x86_pit *t, uint64_t now);     /* channel 0 fired since asked */
uint64_t x86_pit_next(const struct x86_pit *t, uint64_t now);  /* when it next fires; ~0 never */

/* ----------------------------------------------------------- the 16550 */

struct x86_uart {
    uint8_t ier, lcr, mcr, scr, dll, dlm, fcr;
    bool    thre;                       /* the transmitter-empty interrupt, owed */
};

/* What the port reads and writes through: the monitor's console. */
struct x86_uart_io {
    bool (*ready)(void);                /* something typed */
    int  (*take)(void);                 /* the next byte typed, or -1 */
    void (*put)(char c);                /* a byte the guest wrote */
};

void    x86_uart_reset(struct x86_uart *u);
void    x86_uart_write(struct x86_uart *u, unsigned off, uint8_t value, const struct x86_uart_io *io);
uint8_t x86_uart_read(struct x86_uart *u, unsigned off, const struct x86_uart_io *io);
bool    x86_uart_raised(const struct x86_uart *u, const struct x86_uart_io *io);

/* ------------------------------------------------------------ the RTC */

/* MC146818 register `index` for the time `t`, seconds since 1970 in UTC. */
uint8_t x86_rtc(uint64_t t, unsigned index);

/* ----------------------------------------------------------------- CPUID */

/*
 * The vCPU a CPUID answer is for. With `apic` false it has no local APIC
 * and is the only processor; with it true it has APIC `apic_id` of
 * `processors`, and leaf 0x15 says the TSC runs at `tsc_hz` from a crystal
 * at X86_LAPIC_HZ, the rate its APIC timer counts at.
 */
struct x86_cpu {
    bool apic;
    unsigned apic_id, processors;
    uint64_t tsc_hz;
};

/* The host's answer to `leaf`, `sub` in r[0..3] (eax ebx ecx edx), filtered in place. */
void x86_cpuid(const struct x86_cpu *cpu, uint32_t leaf, uint32_t sub, uint32_t r[4]);

/* ----------------------------------------------------------- the boot */

/*
 * Where the boot's own structures go in the guest's RAM, below the 640 KB a
 * PC has always kept free of anything else, and where the bzImage's
 * protected-mode kernel is loaded - its preferred address, 16 MB.
 */
#define X86_BOOT_GDT        0x1000ul
#define X86_BOOT_PARAMS     0x2000ul
#define X86_BOOT_PML4       0x3000ul        /* then a PDPT and four directories */
#define X86_BOOT_CMDLINE    0x20000ul
#define X86_BOOT_CMDLINE_MAX 2048u
#define X86_BOOT_STACK      0x8f000ul
#define X86_BOOT_KERNEL     0x1000000ul

struct x86_boot {
    uint64_t rip, rsi, rsp, cr3, gdt_base, gdt_limit;
};

/*
 * The bzImage at `image` - its first byte at `image_at` in the guest's RAM,
 * so its protected-mode kernel is at `X86_BOOT_KERNEL` - started with its
 * initramfs and command line: the zero page, the e820 map, the GDT and the
 * page tables written into `ram`. False, and `why`, when the image is not
 * one this can boot or does not fit.
 */
bool x86_boot(uint8_t *ram, uint64_t ram_bytes, uint64_t image_at, uint64_t image_bytes,
              uint64_t initrd_at, uint64_t initrd_bytes, const char *cmdline,
              struct x86_boot *out, const char **why);

/* What a bzImage's header says: where its protected-mode kernel starts in the
 * file, and how much room it needs from where it is loaded. */
bool x86_bzimage(const uint8_t *image, uint64_t bytes, uint64_t *setup_bytes, uint64_t *init_size);

/* ------------------------------------------------- the guest's addresses */

/* A guest virtual address through its page tables at `cr3`: false when unmapped. */
bool x86_walk(const uint8_t *ram, uint64_t ram_bytes, uint64_t cr3, uint64_t va, uint64_t *pa);

/* ----------------------------------------------------- an MMIO `mov` */

struct x86_mov {
    unsigned length;                    /* the whole instruction's bytes */
    unsigned size;                      /* the access: 1, 2, 4 or 8 */
    bool     write;                     /* to memory */
    int      reg;                       /* the register, 0-15, or -1 for `imm` */
    bool     high8;                     /* AH, CH, DH or BH */
    unsigned dest_size;                 /* a load's destination: 1, 2, 4 or 8 */
    uint64_t imm;
};

bool     x86_decode_mov(const uint8_t *code, unsigned avail, struct x86_mov *m);
uint64_t x86_mov_value(const struct x86_mov *m, const uint64_t gpr[16]);      /* what a store writes */
void     x86_mov_load(const struct x86_mov *m, uint64_t gpr[16], uint64_t value); /* a load's result */

/* -------------------------------------------------------- a local APIC */

#define X86_LAPIC_BASE      0xfee00000ul
#define X86_LAPIC_HZ        10000000u           /* its timer's clock before the divider */

struct x86_lapic {
    uint32_t id;                        /* its APIC ID, 0 to 254 */
    uint32_t tpr, ldr, dfr, svr, esr;
    uint32_t icr_lo, icr_hi;
    uint32_t lvt[6];                    /* timer, thermal, performance, LINT0, LINT1, error */
    uint32_t irr[8], isr[8], tmr[8];
    uint32_t initial, divide;           /* the timer's initial count and divide register */
    uint64_t start, fired;              /* the counter when it was loaded; periods turned into interrupts */
    uint64_t counter_hz;
};

/* What a write to a local APIC asks of the others and of the IOAPIC. */
struct x86_lapic_event {
    int     eoi;                        /* a level vector's EOI, for the IOAPIC; -1 none */
    bool    ipi;                        /* the ICR was written */
    uint8_t mode;                       /* 0 fixed, 1 lowest priority, 4 NMI, 5 INIT, 6 SIPI */
    uint8_t vector;
    uint8_t shorthand;                  /* 0 the destination, 1 self, 2 all, 3 all but self */
    bool    logical;
    bool    assert;                     /* the level bit: an INIT de-assert is 0 */
    uint8_t dest;
};

void     x86_lapic_reset(struct x86_lapic *l, unsigned id, uint64_t counter_hz);
uint32_t x86_lapic_read(struct x86_lapic *l, unsigned offset, uint64_t now);
void     x86_lapic_write(struct x86_lapic *l, unsigned offset, uint32_t value, uint64_t now,
                         struct x86_lapic_event *ev);
void     x86_lapic_accept(struct x86_lapic *l, unsigned vector, bool level);
bool     x86_lapic_match(const struct x86_lapic *l, unsigned dest, bool logical);
bool     x86_lapic_timer(struct x86_lapic *l, uint64_t now);       /* fired since asked */
uint64_t x86_lapic_next(const struct x86_lapic *l, uint64_t now);  /* when it next fires; ~0 never */
bool     x86_lapic_pending(const struct x86_lapic *l);             /* one to deliver */
int      x86_lapic_take(struct x86_lapic *l);                      /* its vector, in service */

/* ------------------------------------------------------------ an IOAPIC */

#define X86_IOAPIC_BASE     0xfec00000ul
#define X86_IOAPIC_PINS     24u

struct x86_ioapic {
    uint32_t id, select;
    uint64_t redir[X86_IOAPIC_PINS];
    uint32_t line;                      /* each pin's input, high or low */
    uint32_t edge;                      /* edges seen and not yet delivered */
};

/* An interrupt an IOAPIC sends, for the local APICs it names. */
struct x86_irq {
    uint8_t vector, mode, dest;
    bool    logical, level;
};

void     x86_ioapic_reset(struct x86_ioapic *io, unsigned id);
uint32_t x86_ioapic_read(struct x86_ioapic *io, unsigned offset);
void     x86_ioapic_write(struct x86_ioapic *io, unsigned offset, uint32_t value);
void     x86_ioapic_set(struct x86_ioapic *io, unsigned pin, bool high);
bool     x86_ioapic_next(struct x86_ioapic *io, struct x86_irq *out);  /* one to send */
void     x86_ioapic_eoi(struct x86_ioapic *io, unsigned vector);

/* ------------------------------------------------------------ the MP table */

#define X86_MPTABLE         0xf0000ul

/*
 * The MultiProcessor Specification's tables at `X86_MPTABLE`, how Linux
 * finds processors and the IOAPIC without ACPI: `processors` local APICs
 * numbered from 0, one ISA bus, the IOAPIC, ISA line n on its pin n (the
 * timer's on pin 2), level and active high on the pins `level` names.
 */
void x86_mptable(uint8_t *ram, uint64_t ram_bytes, unsigned processors, uint32_t level);

#endif /* USER_SERVERS_X86DEV_H */
