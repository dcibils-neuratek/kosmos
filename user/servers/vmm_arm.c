/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The ARM machine a sandbox's monitor answers for** - `vmm.h`, and
 * `docs/virtualization.md` V3. Described to the guest in a device tree at
 * the top of its RAM:
 *
 * - **a PL011 serial port** at `VMM_UART_BASE`, which nothing maps, so every
 *   touch of it stops the guest with a stage-2 fault that says the register,
 *   the size and whether it was a write (ESR's ISV): a byte written to its
 *   data register is a byte in the console the monitor keeps, and what is
 *   typed comes back to its receiver;
 * - **its processors**, one to eight, each a vCPU run by a thread of this
 *   process. The first starts at the kernel; the others wait until the
 *   guest starts them;
 * - **PSCI**, by `hvc`, the firmware calls Linux makes - its version, a
 *   processor started, stopped and asked about, and the machine off;
 * - **a GICv3**: its distributor and a redistributor a processor as
 *   register files here, which say what is enabled and how it is
 *   configured - and delivery through each processor's own virtual CPU
 *   interface: an interrupt the guest should take is written into a list
 *   register, and the guest acknowledges and ends it without a word to
 *   this process. A processor's interrupt for another (an SGI) traps here
 *   and is put in the other's list. Every shared interrupt goes to the
 *   first processor;
 * - **each processor's timer**, the core's virtual one, which is the
 *   guest's while it runs: when it is due the timer's interrupt is
 *   injected, and when the guest waits (`wfi`, trapped) its thread sleeps
 *   until it is, or until another processor sends it something;
 * - and everything else is said and stops the guest.
 */

#if defined(__aarch64__)

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "kosmos.h"
#include "vmmproto.h"
#include "fdt.h"
#include "vdev.h"
#include "vmmfs.h"
#include "vmmnet.h"
#include "vmmblk.h"
#include "vmmgpu.h"
#include "vmminput.h"
#include "vmmclip.h"
#include "vmm.h"

#define DTB_SPACE       0x200000ul          /* the top 2 MB of RAM */

#define EC_WFX          0x01u
#define EC_HVC          0x16u
#define EC_SYSREG       0x18u
#define EC_SMC          0x17u
#define EC_DABT_LOW     0x24u

#define PSCI_VERSION        0x84000000u
#define PSCI_CPU_OFF        0x84000002u
#define PSCI_CPU_ON         0x84000003u     /* and 0xc4000003, its 64-bit form */
#define PSCI_AFFINITY_INFO  0x84000004u     /* and 0xc4000004 */
#define PSCI_MIGRATE_INFO   0x84000006u
#define PSCI_SYSTEM_OFF     0x84000008u
#define PSCI_SYSTEM_RESET   0x84000009u
#define PSCI_FEATURES       0x8400000au
#define PSCI_NOT_SUPPORTED  ((uint64_t)-1)
#define PSCI_INVALID        ((uint64_t)-2)
#define PSCI_ALREADY_ON     ((uint64_t)-4)


/*
 * **The GIC's registers, as files of bytes** - the distributor's 64 KB and
 * the redistributor's two 64 KB frames - which a guest's reads and writes
 * land in, with the few registers that are not plain storage handled
 * beside them. 64 interrupts: the 32 private ones (the timer's is 27) and
 * 32 shared (the serial port's is 33).
 */
#define GIC_IRQS        64u
#define IRQ_TIMER       27u
#define IRQ_UART        33u

/* Allocated when the monitor starts, not in the system image's static data,
 * which every process carries. */
#define GICD_BYTES      0x10000u
#define GICR_FRAME      0x20000u            /* a processor's redistributor */

static uint8_t *gicd;
static uint8_t *gicr;                   /* a frame a processor */
static uint64_t gic_enabled;            /* the shared interrupts', 32 to 63 */

/*
 * **A processor**: its registers, which only its own thread touches, and
 * what the others leave for it. `on` and `wake` are futex words its thread
 * sleeps on, stopped and waiting. `sgis` is a bit an SGI sent to it and not
 * yet in a list register.
 */
struct cpu {
    struct vcpu_regs r;
    volatile uint32_t on;
    volatile uint32_t wake;
    volatile uint32_t sgis;
    uint32_t enabled;                   /* its private interrupts, 0 to 31 */
};

static struct cpu cpus[VMM_PROCESSORS_MAX];

/* Held for the devices and the GIC's registers, which every processor
 * reaches; never while a vCPU runs or a thread sleeps. */
static kosmos_lock_t machine = KOSMOS_LOCK_INIT;

/* Set once the guest has ended, so every processor's thread ends too. */
static volatile uint32_t over;

/* The PL011's interrupt state: what is masked in, and what is raised. */
static uint32_t uart_imsc;

/*
 * The machine, described: one processor started by PSCI over `hvc`, the
 * RAM, ARM's generic timer, a GICv3 and the PL011 - and the command line,
 * the initramfs if there is one, and where the console is.
 */
static size_t write_tree(uint8_t *at, size_t cap)
{
    struct fdt f;
    uint64_t ram_end = VMM_RAM_BASE + vmm_cfg.ram_bytes;
    uint32_t cells[12];

    fdt_begin(&f, at, cap);
    fdt_node(&f, "");
    fdt_prop_u32(&f, "#address-cells", 2);
    fdt_prop_u32(&f, "#size-cells", 2);
    fdt_prop_str(&f, "compatible", "linux,dummy-virt");
    fdt_prop_u32(&f, "interrupt-parent", 1);

    fdt_node(&f, "chosen");
    fdt_prop_str(&f, "bootargs", vmm_cfg.cmdline);
    fdt_prop_str(&f, "stdout-path", "/pl011@9000000");

    if (vmm_cfg.initrd_bytes != 0) {
        uint64_t start = VMM_RAM_BASE + vmm_cfg.initrd_offset;
        uint64_t end = start + vmm_cfg.initrd_bytes;

        cells[0] = (uint32_t)(start >> 32); cells[1] = (uint32_t)start;
        fdt_prop_cells(&f, "linux,initrd-start", cells, 2);
        cells[0] = (uint32_t)(end >> 32); cells[1] = (uint32_t)end;
        fdt_prop_cells(&f, "linux,initrd-end", cells, 2);
    }

    fdt_end_node(&f);

    fdt_node(&f, "memory@40000000");
    fdt_prop_str(&f, "device_type", "memory");
    cells[0] = (uint32_t)(VMM_RAM_BASE >> 32); cells[1] = (uint32_t)VMM_RAM_BASE;
    cells[2] = (uint32_t)(vmm_cfg.ram_bytes >> 32); cells[3] = (uint32_t)vmm_cfg.ram_bytes;
    fdt_prop_cells(&f, "reg", cells, 4);
    fdt_end_node(&f);
    (void)ram_end;

    fdt_node(&f, "cpus");
    fdt_prop_u32(&f, "#address-cells", 1);
    fdt_prop_u32(&f, "#size-cells", 0);

    for (unsigned i = 0; i < vmm_cfg.processors; i++) {
        char node[8] = "cpu@0";

        node[4] = (char)('0' + i);
        fdt_node(&f, node);
        fdt_prop_str(&f, "device_type", "cpu");
        fdt_prop_str(&f, "compatible", "arm,armv8");
        fdt_prop_u32(&f, "reg", i);
        fdt_prop_str(&f, "enable-method", "psci");
        fdt_end_node(&f);
    }

    fdt_end_node(&f);

    fdt_node(&f, "psci");
    fdt_prop(&f, "compatible", "arm,psci-1.0\0arm,psci-0.2", 26);
    fdt_prop_str(&f, "method", "hvc");
    fdt_end_node(&f);

    /* The four timer interrupts as PPIs: secure, non-secure physical,
     * virtual, hypervisor - 13, 14, 11, 10, level-triggered low. */
    fdt_node(&f, "timer");
    fdt_prop_str(&f, "compatible", "arm,armv8-timer");
    {
        uint32_t ppis[12] = { 1, 13, 4, 1, 14, 4, 1, 11, 4, 1, 10, 4 };

        fdt_prop_cells(&f, "interrupts", ppis, 12);
    }
    fdt_prop_empty(&f, "always-on");
    fdt_end_node(&f);

    fdt_node(&f, "intc@8000000");
    fdt_prop_str(&f, "compatible", "arm,gic-v3");
    fdt_prop_u32(&f, "#interrupt-cells", 3);
    fdt_prop_empty(&f, "interrupt-controller");
    fdt_prop_u32(&f, "phandle", 1);
    {
        uint32_t reg[8] = { 0, (uint32_t)VMM_GICD_BASE, 0, 0x10000,
                            0, (uint32_t)VMM_GICR_BASE, 0, GICR_FRAME * vmm_cfg.processors };

        fdt_prop_cells(&f, "reg", reg, 8);
    }
    fdt_end_node(&f);

    fdt_node(&f, "apb-pclk");
    fdt_prop_str(&f, "compatible", "fixed-clock");
    fdt_prop_u32(&f, "#clock-cells", 0);
    fdt_prop_u32(&f, "clock-frequency", 24000000);
    fdt_prop_u32(&f, "phandle", 2);
    fdt_end_node(&f);

    fdt_node(&f, "pl011@9000000");
    fdt_prop(&f, "compatible", "arm,pl011\0arm,primecell", 24);
    {
        uint32_t reg[4] = { 0, (uint32_t)VMM_UART_BASE, 0, 0x1000 };
        uint32_t irq[3] = { 0, 1, 4 };
        uint32_t clocks[2] = { 2, 2 };

        fdt_prop_cells(&f, "reg", reg, 4);
        fdt_prop_cells(&f, "interrupts", irq, 3);
        fdt_prop_cells(&f, "clocks", clocks, 2);
    }
    fdt_prop(&f, "clock-names", "uartclk\0apb_pclk", 17);
    fdt_end_node(&f);

    /* Its folders: a virtio-mmio device each, 0x200 apart, edge-triggered
     * from SPI 16 - QEMU `virt`'s own arrangement. */
    for (unsigned i = 0; i < VMM_SHARES; i++) {
        char node[32] = "virtio_mmio@a000000";
        uint64_t at = VMM_SHARE_BASE + 0x200ul * i;
        static const char hex[] = "0123456789abcdef";

        if (vmm_cfg.shares[i].root[0] == '\0') {
            continue;
        }

        for (unsigned k = 0; k < 7; k++) {
            node[12 + k] = hex[(at >> (4 * (6 - k))) & 15];
        }

        fdt_node(&f, node);
        fdt_prop_str(&f, "compatible", "virtio,mmio");
        {
            uint32_t reg[4] = { 0, (uint32_t)at, 0, 0x200 };
            uint32_t irq[3] = { 0, VMM_SHARE_IRQ - 32 + i, 1 };

            fdt_prop_cells(&f, "reg", reg, 4);
            fdt_prop_cells(&f, "interrupts", irq, 3);
        }
        fdt_prop_empty(&f, "dma-coherent");
        fdt_end_node(&f);
    }

    /* Its network: one more virtio-mmio device, after its folders. */
    if (vmm_networked()) {
        uint32_t reg[4] = { 0, (uint32_t)VMM_NET_BASE, 0, 0x200 };
        uint32_t irq[3] = { 0, VMM_NET_IRQ - 32, 1 };

        fdt_node(&f, "virtio_mmio@a000800");
        fdt_prop_str(&f, "compatible", "virtio,mmio");
        fdt_prop_cells(&f, "reg", reg, 4);
        fdt_prop_cells(&f, "interrupts", irq, 3);
        fdt_prop_empty(&f, "dma-coherent");
        fdt_end_node(&f);
    }

    /* Its disk (`docs/linux.md` L1): one more, after its network. */
    if (vmmblk_on()) {
        uint32_t reg[4] = { 0, (uint32_t)VMM_BLK_BASE, 0, 0x200 };
        uint32_t irq[3] = { 0, VMM_BLK_IRQ - 32, 1 };

        fdt_node(&f, "virtio_mmio@a000a00");
        fdt_prop_str(&f, "compatible", "virtio,mmio");
        fdt_prop_cells(&f, "reg", reg, 4);
        fdt_prop_cells(&f, "interrupts", irq, 3);
        fdt_prop_empty(&f, "dma-coherent");
        fdt_end_node(&f);
    }

    /* Its screen (`docs/linux.md` L2): one more, after its disk. */
    if (vmmgpu_on()) {
        uint32_t reg[4] = { 0, (uint32_t)VMM_GPU_BASE, 0, 0x200 };
        uint32_t irq[3] = { 0, VMM_GPU_IRQ - 32, 1 };

        fdt_node(&f, "virtio_mmio@a000c00");
        fdt_prop_str(&f, "compatible", "virtio,mmio");
        fdt_prop_cells(&f, "reg", reg, 4);
        fdt_prop_cells(&f, "interrupts", irq, 3);
        fdt_prop_empty(&f, "dma-coherent");
        fdt_end_node(&f);
    }

    /* Its keyboard and pointer (L3): two more, after its screen. */
    for (unsigned i = 0; vmminput_on() && i < 2; i++) {
        uint32_t reg[4] = { 0, (uint32_t)(VMM_INPUT_BASE + 0x200ul * i), 0, 0x200 };
        uint32_t irq[3] = { 0, VMM_INPUT_IRQ + i - 32, 1 };

        fdt_node(&f, i == 0 ? "virtio_mmio@a000e00" : "virtio_mmio@a001000");
        fdt_prop_str(&f, "compatible", "virtio,mmio");
        fdt_prop_cells(&f, "reg", reg, 4);
        fdt_prop_cells(&f, "interrupts", irq, 3);
        fdt_prop_empty(&f, "dma-coherent");
        fdt_end_node(&f);
    }

    /* Its clipboard line: one more, after them. */
    if (vmmclip_on()) {
        uint32_t reg[4] = { 0, (uint32_t)VMM_CLIP_BASE, 0, 0x200 };
        uint32_t irq[3] = { 0, VMM_CLIP_IRQ - 32, 1 };

        fdt_node(&f, "virtio_mmio@a001200");
        fdt_prop_str(&f, "compatible", "virtio,mmio");
        fdt_prop_cells(&f, "reg", reg, 4);
        fdt_prop_cells(&f, "interrupts", irq, 3);
        fdt_prop_empty(&f, "dma-coherent");
        fdt_end_node(&f);
    }

    fdt_end_node(&f);
    return fdt_finish(&f);
}

/*
 * **The PL011**, as far as a console needs it: a byte written to its data
 * register is a byte in the console's ring, a byte read from it is the
 * next one typed, and the transmitter is always empty. Its interrupt is
 * raised while the transmitter is empty and the guest asked to hear that
 * (TXIM) - which is how Linux's driver finishes a write - and while
 * something typed is waiting and it asked to hear that (RXIM, RTIM).
 */
#define UART_RXIS       (1u << 4)
#define UART_TXIS       (1u << 5)
#define UART_RTIS       (1u << 6)

static uint32_t uart_raw(void)
{
    return UART_TXIS | (vmm_rx_empty() ? 0 : UART_RXIS | UART_RTIS);
}

static bool uart_raised(void)
{
    return (uart_raw() & uart_imsc) != 0;
}

static uint64_t uart_read(uint64_t offset)
{
    static const uint8_t ids[8] = { 0x11, 0x10, 0x14, 0x00, 0x0d, 0xf0, 0x05, 0xb1 };

    switch (offset) {
    case 0x000: {                           /* DR: the next byte typed */
        int c = vmm_rx_take();

        return c < 0 ? 0 : (uint64_t)c;
    }
    case 0x018:                             /* FR: transmit empty; RXFE */
        return 0x80 | (vmm_rx_empty() ? 0x10 : 0);
    case 0x038: return uart_imsc;           /* IMSC */
    case 0x03c: return uart_raw();          /* RIS */
    case 0x040: return uart_raw() & uart_imsc;  /* MIS */
    default:
        break;
    }

    if (offset >= 0xfe0 && offset < 0x1000) {
        return ids[(offset - 0xfe0) / 4];   /* the PrimeCell's identity */
    }

    return 0;
}

static void uart_write(uint64_t offset, uint64_t value)
{
    if (offset == 0x000) {
        vmm_guest_byte((char)value);
    } else if (offset == 0x038) {
        uart_imsc = (uint32_t)value & 0x7ff;
    }
}

/* A little-endian value of `size` bytes at `p`, and the other way. */
static uint64_t get_le(const uint8_t *p, unsigned size)
{
    uint64_t v = 0;

    while (size-- > 0) {
        v = (v << 8) | p[size];
    }

    return v;
}

static void put_le(uint8_t *p, unsigned size, uint64_t v)
{
    unsigned i;

    for (i = 0; i < size; i++) {
        p[i] = (uint8_t)(v >> (8 * i));
    }
}

/*
 * Set-enable and clear-enable: `first` is the interrupt the word's bit 0
 * names, and below 32 they are processor `c`'s own. A read of either says
 * what is enabled.
 */
static uint64_t enables(unsigned c, unsigned first)
{
    if (first == 0) {
        return cpus[c].enabled;
    }

    return first < GIC_IRQS ? (uint32_t)(gic_enabled >> first) : 0;
}

static void enable(unsigned c, unsigned first, uint64_t bits, bool on)
{
    if (first == 0) {
        cpus[c].enabled = on ? cpus[c].enabled | (uint32_t)bits : cpus[c].enabled & ~(uint32_t)bits;
    } else if (first < GIC_IRQS) {
        uint64_t mask = (uint64_t)(uint32_t)bits << first;

        gic_enabled = on ? gic_enabled | mask : gic_enabled & ~mask;
    }
}

/* The distributor, as processor `c` reaches it. */
static uint64_t gicd_read(unsigned c, uint64_t off, unsigned size)
{
    if (off == 0x0004) {
        /* TYPER: 10 ID bits, 64 lines, and how many processors less one */
        return (9u << 19) | ((vmm_cfg.processors - 1) << 5) | 1u;
    }

    if (off == 0x0008) {
        return 0x43b;                       /* IIDR: Arm */
    }

    if (off == 0xffe8) {
        return 0x3b;                        /* PIDR2: GICv3 */
    }

    if (off >= 0x100 && off < 0x200) {
        return enables(c, (unsigned)((off & 0x7f) * 8));
    }

    return get_le(gicd + off, size);
}

static void gicd_write(unsigned c, uint64_t off, unsigned size, uint64_t v)
{
    if (off >= 0x100 && off < 0x180) {
        enable(c, (unsigned)((off - 0x100) * 8), v, true);
    } else if (off >= 0x180 && off < 0x200) {
        enable(c, (unsigned)((off - 0x180) * 8), v, false);
    } else if (off == 0x0000) {
        put_le(gicd, 4, v & 0x37);          /* CTLR; RWP reads 0 */
    } else if (off >= 0x0004 && off < 0x0010) {
        /* TYPER, IIDR, TYPER2: read only */
    } else {
        put_le(gicd + off, size, v);
    }
}

/*
 * The redistributors, a frame each: which one is the offset's, whoever
 * reaches it. TYPER says its processor's number and affinity, and Last on
 * the last, which is how Linux finds its own.
 */
static uint64_t gicr_read(uint64_t off, unsigned size)
{
    unsigned f = (unsigned)(off / GICR_FRAME);
    uint64_t typer = ((uint64_t)f << 32) | (f << 8)
                     | (f + 1 == vmm_cfg.processors ? 0x10u : 0);

    off %= GICR_FRAME;

    switch (off) {
    case 0x0004: return 0x43b;              /* IIDR */
    case 0x0008: return size == 8 ? typer : (uint32_t)typer;
    case 0x000c: return typer >> 32;        /* TYPER's high word: affinity */
    case 0x0014: return get_le(gicr + f * GICR_FRAME + 0x14, 4) & ~4u;  /* WAKER: awake */
    case 0xffe8: return 0x3b;               /* PIDR2: GICv3 */
    default:
        break;
    }

    if (off == 0x10100 || off == 0x10180) {
        return enables(f, 0);               /* ISENABLER0, ICENABLER0 */
    }

    return get_le(gicr + f * GICR_FRAME + off, size);
}

static void gicr_write(uint64_t off, unsigned size, uint64_t v)
{
    unsigned f = (unsigned)(off / GICR_FRAME);

    off %= GICR_FRAME;

    if (off == 0x10100) {
        enable(f, 0, v, true);
    } else if (off == 0x10180) {
        enable(f, 0, v, false);
    } else if (off >= 0x0004 && off < 0x0010) {
        /* IIDR, TYPER: read only */
    } else {
        put_le(gicr + f * GICR_FRAME + off, size, v);
    }
}

/*
 * A load or a store to something nothing maps. ESR's ISS says, when ISV is
 * set, which register (SRT), how wide (SAS) and which way (WnR); the page
 * comes from HPFAR and the offset in it from FAR. Answers false for an
 * access it cannot describe or a place nothing is.
 */
static bool emulate(unsigned c, struct vcpu_regs *r)
{
    uint64_t iss = r->syndrome & 0x1ffffff;
    uint64_t at = r->ipa | (r->address & 0xfff);
    unsigned reg = (unsigned)(iss >> 16) & 31;
    unsigned size = 1u << ((iss >> 22) & 3);
    bool write = ((iss >> 6) & 1) != 0;
    uint64_t value = (write && reg != 31) ? r->x[reg] : 0, got = 0;

    if (((iss >> 24) & 1) == 0) {
        return false;                       /* no syndrome to go by */
    }

    if (size < 8) {
        value &= (1ul << (8 * size)) - 1;
    }

    if (at >= VMM_UART_BASE && at < VMM_UART_BASE + 0x1000) {
        if (write) {
            uart_write(at - VMM_UART_BASE, value);
        } else {
            got = uart_read(at - VMM_UART_BASE);
        }
    } else if (at >= VMM_NET_BASE && at < VMM_NET_BASE + 0x200) {
        uint64_t v = value;

        if (!vmmnet_mmio(at - VMM_NET_BASE, size, write, &v)) {
            return false;
        }

        got = v;
    } else if (at >= VMM_BLK_BASE && at < VMM_BLK_BASE + 0x200) {
        uint64_t v = value;

        if (!vmmblk_mmio(at - VMM_BLK_BASE, size, write, &v)) {
            return false;
        }

        got = v;
    } else if (at >= VMM_GPU_BASE && at < VMM_GPU_BASE + 0x200) {
        uint64_t v = value;

        if (!vmmgpu_mmio(at - VMM_GPU_BASE, size, write, &v)) {
            return false;
        }

        got = v;
    } else if (at >= VMM_INPUT_BASE && at < VMM_INPUT_BASE + 0x400) {
        uint64_t v = value;

        if (!vmminput_mmio((unsigned)((at - VMM_INPUT_BASE) / 0x200),
                           (at - VMM_INPUT_BASE) % 0x200, size, write, &v)) {
            return false;
        }

        got = v;
    } else if (at >= VMM_CLIP_BASE && at < VMM_CLIP_BASE + 0x200) {
        uint64_t v = value;

        if (!vmmclip_mmio(at - VMM_CLIP_BASE, size, write, &v)) {
            return false;
        }

        got = v;
    } else if (at >= VMM_SHARE_BASE && at < VMM_SHARE_BASE + 0x200ul * VMM_SHARES) {
        uint64_t v = value;
        unsigned i = (unsigned)((at - VMM_SHARE_BASE) / 0x200);

        if (!vmmfs_mmio(i, (at - VMM_SHARE_BASE) % 0x200, size, write, &v)) {
            return false;
        }

        got = v;
    } else if (at >= VMM_GICD_BASE && at + size <= VMM_GICD_BASE + GICD_BYTES) {
        if (write) {
            gicd_write(c, at - VMM_GICD_BASE, size, value);
        } else {
            got = gicd_read(c, at - VMM_GICD_BASE, size);
        }
    } else if (at >= VMM_GICR_BASE
               && at + size <= VMM_GICR_BASE + GICR_FRAME * vmm_cfg.processors) {
        if (write) {
            gicr_write(at - VMM_GICR_BASE, size, value);
        } else {
            got = gicr_read(at - VMM_GICR_BASE, size);
        }
    } else {
        return false;
    }

    if (!write && reg != 31) {
        r->x[reg] = got;
    }

    r->pc += 4;
    return true;
}

/* An interrupt's priority for processor `c`, as the guest set it. */
static unsigned priority_of(unsigned c, unsigned irq)
{
    return irq < 32 ? gicr[c * GICR_FRAME + 0x10400 + irq] : gicd[0x400 + irq];
}

/* Whether the guest's timer is due: enabled, not masked, compare passed. */
static bool timer_due(const struct vcpu_regs *r)
{
    return (r->timer_ctl & 1) != 0 && (r->timer_ctl & 2) == 0
           && kosmos_ticks() >= r->timer_cval;
}

/*
 * **What a processor should take next, into its list registers.** An
 * interrupt that is raised, enabled, and in none of them already goes into
 * a free one, pending, group 1, at the priority the guest gave it. Levels
 * are offered again once the guest has ended them (its list register reads
 * free) and only if they are still raised. Returns whether it is in one.
 */
static bool in_a_list(const struct vcpu_regs *r, unsigned irq)
{
    unsigned i;

    for (i = 0; i < 4; i++) {
        if ((r->lr[i] >> 62) != 0 && (uint32_t)r->lr[i] == irq) {
            return true;
        }
    }

    return false;
}

static bool offer(unsigned c, struct vcpu_regs *r, unsigned irq)
{
    unsigned i;
    bool on = irq < 32 ? ((cpus[c].enabled >> irq) & 1) != 0 : ((gic_enabled >> irq) & 1) != 0;

    if (!on) {
        return false;
    }

    if (in_a_list(r, irq)) {
        return true;
    }

    for (i = 0; i < 4; i++) {
        if ((r->lr[i] >> 62) == 0) {
            r->lr[i] = (1ul << 62)              /* pending */
                       | (1ul << 60)            /* group 1 */
                       | ((uint64_t)priority_of(c, irq) << 48)
                       | irq;
            return true;
        }
    }

    return false;
}

/* Whether any device has its interrupt raised. Under the lock. */
static bool devices_raised(void)
{
    bool any = uart_raised() || vmmnet_raised() || vmmblk_raised() || vmmgpu_raised()
               || vmmclip_raised();

    for (unsigned i = 0; i < 2; i++) {
        any = any || vmminput_raised(i);
    }

    for (unsigned i = 0; i < VMM_SHARES; i++) {
        any = any || vmmfs_raised(i);
    }

    return any;
}

/* Processor `c`'s interrupts, and the devices' on the first. Under the lock. */
static bool deliver(unsigned c, struct vcpu_regs *r)
{
    bool any = false;
    uint32_t sgis = __atomic_load_n(&cpus[c].sgis, __ATOMIC_ACQUIRE);

    if (timer_due(r)) {
        offer(c, r, IRQ_TIMER);
        any = true;
    }

    /* An SGI is an edge: taken off once it is in a list register. */
    for (unsigned irq = 0; sgis != 0 && irq < 16; irq++) {
        if (((sgis >> irq) & 1) != 0 && offer(c, r, irq)) {
            __atomic_and_fetch(&cpus[c].sgis, ~(1u << irq), __ATOMIC_ACQ_REL);
            any = true;
        }
    }

    if (c != 0) {
        return any;
    }

    if (uart_raised()) {
        offer(c, r, IRQ_UART);
        any = true;
    }

    vmmnet_pump();

    if (vmmnet_raised()) {
        offer(c, r, VMM_NET_IRQ);
        any = true;
    }

    if (vmmblk_raised()) {
        offer(c, r, VMM_BLK_IRQ);
        any = true;
    }

    if (vmmgpu_raised()) {
        offer(c, r, VMM_GPU_IRQ);
        any = true;
    }

    vmmgpu_pump();
    vmminput_pump();
    vmmclip_pump();

    if (vmmclip_raised()) {
        offer(c, r, VMM_CLIP_IRQ);
        any = true;
    }

    for (unsigned i = 0; i < 2; i++) {
        if (vmminput_raised(i)) {
            offer(c, r, VMM_INPUT_IRQ + i);
            any = true;
        }
    }

    for (unsigned i = 0; i < VMM_SHARES; i++) {
        if (vmmfs_raised(i)) {
            offer(c, r, VMM_SHARE_IRQ + i);
            any = true;
        }
    }

    return any;
}

/* Processor `c` told to look: its thread woken if it waits in `wfi`, and
 * brought out of the guest if it is in it, to take what it was sent. */
static void kick(unsigned c)
{
    __atomic_add_fetch(&cpus[c].wake, 1, __ATOMIC_RELEASE);
    (void)kosmos_futex_wake(&cpus[c].wake, 1);
    (void)kosmos_vcpu_kick(vmm_vcpus[c]);
}

/*
 * **An SGI, sent by processor `c`** through ICC_SGI1R_EL1: its number in
 * bits 24-27, and either every other processor (IRM, bit 40) or a list of
 * them by Aff0 (bits 0-15) at Aff1, Aff2 and Aff3 zero, which are all
 * there are here.
 */
static void send_sgi(unsigned c, uint64_t v)
{
    unsigned irq = (unsigned)(v >> 24) & 15;
    bool all = ((v >> 40) & 1) != 0;

    if (!all && (((v >> 16) & 0xff) != 0 || ((v >> 32) & 0xff) != 0
                 || ((v >> 44) & 0xf) != 0 || ((v >> 48) & 0xff) != 0)) {
        return;
    }

    for (unsigned t = 0; t < vmm_cfg.processors; t++) {
        if (all ? t != c : ((v >> t) & 1) != 0) {
            __atomic_or_fetch(&cpus[t].sgis, 1u << irq, __ATOMIC_RELEASE);
            kick(t);
        }
    }
}

/*
 * **A processor is waiting for an interrupt** (`wfi`, trapped by HCR.TWI).
 * If one is already due it simply goes on; otherwise its thread sleeps on
 * its `wake` until its timer is due, or another processor kicks it. The
 * first wakes every scheduler tick (4 ms) at the most, since keys arrive on
 * the serving thread, which does not kick it; the others, a tenth of a
 * second.
 */
static void wait_for_guest(unsigned c, struct vcpu_regs *r)
{
    uint64_t now = kosmos_ticks(), ticks = c == 0 ? 1 : vmm_tick_hz / 10;
    uint32_t seen = __atomic_load_n(&cpus[c].wake, __ATOMIC_ACQUIRE);
    bool due;

    kosmos_lock(&machine);

    /* A prompt has no newline after it: what the guest said goes in the
     * ring before it is waited on, once nothing is adding to it. */
    vmm_flush_quiet();
    due = (c == 0 && !vmm_rx_empty()) || deliver(c, r)
          || (r->lr[0] | r->lr[1] | r->lr[2] | r->lr[3]) >> 62;
    kosmos_unlock(&machine);

    if (due) {
        return;
    }

    if ((r->timer_ctl & 1) != 0 && (r->timer_ctl & 2) == 0 && r->timer_cval > now) {
        uint64_t wait = (r->timer_cval - now) * vmm_tick_hz / vmm_counter_hz;

        ticks = wait < ticks ? wait : ticks;
    }

    (void)kosmos_futex_wait(&cpus[c].wake, seen, ticks > 0 ? (unsigned long)ticks : 1);
}

/* The guest has ended: every processor's thread is told, and this one ends. */
static void __attribute__((noreturn)) stop(void)
{
    __atomic_store_n(&over, 1, __ATOMIC_RELEASE);

    for (unsigned i = 0; i < vmm_cfg.processors; i++) {
        __atomic_store_n(&cpus[i].on, 2, __ATOMIC_RELEASE);
        (void)kosmos_futex_wake(&cpus[i].on, 1);
        kick(i);
    }

    vmm_finish();
}

/* A processor named in x1 by its MPIDR: its number, or -1 if none. */
static int target(uint64_t mpidr)
{
    mpidr &= 0xff00ffffffull;
    return mpidr < vmm_cfg.processors ? (int)mpidr : -1;
}

/*
 * A PSCI call from processor `c`, in x0, answered in x0. CPU_ON starts
 * another at x2 with x3 in its x0, as Linux's secondaries are entered.
 * False: the guest asked to stop.
 */
static bool psci(unsigned c, struct vcpu_regs *r)
{
    uint32_t fn = (uint32_t)r->x[0];
    int t;

    switch (fn & ~0x40000000u) {
    case PSCI_VERSION:
        r->x[0] = 0x10000;                  /* 1.0 */
        return true;
    case PSCI_CPU_ON:
        if ((t = target(r->x[1])) < 0) {
            r->x[0] = PSCI_INVALID;
        } else if (__atomic_load_n(&cpus[t].on, __ATOMIC_ACQUIRE) != 0) {
            r->x[0] = PSCI_ALREADY_ON;
        } else {
            memset(&cpus[t].r, 0, sizeof(cpus[t].r));
            cpus[t].r.pc = r->x[2];
            cpus[t].r.x[0] = r->x[3];
            cpus[t].r.pstate = 0x3c5;       /* EL1h, D A I F masked */
            __atomic_store_n(&cpus[t].on, 1, __ATOMIC_RELEASE);
            (void)kosmos_futex_wake(&cpus[t].on, 1);
            r->x[0] = 0;
        }
        return true;
    case PSCI_CPU_OFF:
        __atomic_store_n(&cpus[c].on, 0, __ATOMIC_RELEASE);
        return true;
    case PSCI_AFFINITY_INFO:
        t = target(r->x[1]);
        r->x[0] = t < 0 ? PSCI_INVALID : __atomic_load_n(&cpus[t].on, __ATOMIC_ACQUIRE) != 0 ? 0 : 1;
        return true;
    case PSCI_MIGRATE_INFO:
        r->x[0] = 2;                        /* nothing to migrate */
        return true;
    case PSCI_FEATURES:
        r->x[0] = (uint32_t)r->x[1] == PSCI_VERSION ? 0 : PSCI_NOT_SUPPORTED;
        return true;
    case PSCI_SYSTEM_OFF:
    case PSCI_SYSTEM_RESET:
        vmm_note("the guest switched itself off");
        return false;
    default:
        r->x[0] = PSCI_NOT_SUPPORTED;
        return true;
    }
}

/* ICC_SGI1R_EL1 as ESR's ISS names a trapped system register: Op0 3, Op1
 * 0, CRn 12, CRm 11, Op2 5, without Rt and the direction. */
#define ISS_SGI1R       ((3u << 20) | (5u << 17) | (0u << 14) | (12u << 10) | (11u << 1))
#define ISS_SYSREG_MASK ((3u << 20) | (7u << 17) | (7u << 14) | (15u << 10) | (15u << 1))

/* Processor `index`'s thread: run, answer, run again, until the guest stops. */
void vmm_machine_run(unsigned long index)
{
    unsigned c = (unsigned)index;
    struct vcpu_regs *r = &cpus[c].r;
    uint64_t before;
    long why;

    if (c == 0) {
        memset(r, 0, sizeof(*r));
        r->pc = VMM_RAM_BASE + vmm_cfg.kernel_offset;
        r->pstate = 0x3c5;                  /* EL1h, D A I F masked */
        r->x[0] = VMM_RAM_BASE + vmm_cfg.ram_bytes - DTB_SPACE;   /* the device tree */
        __atomic_store_n(&cpus[c].on, 1, __ATOMIC_RELEASE);
    }

    for (;;) {
        uint32_t on;

        /* Stopped until CPU_ON, which sets its registers first. */
        while ((on = __atomic_load_n(&cpus[c].on, __ATOMIC_ACQUIRE)) == 0) {
            (void)kosmos_futex_wait(&cpus[c].on, 0, 0);
        }

        if (on == 2 || __atomic_load_n(&over, __ATOMIC_ACQUIRE)) {
            vmm_finish();
        }

        if (vmm_stop_asked) {
            vmm_note("stopped, as asked");
            stop();
        }

        if (vmm_panicked) {
            vmm_note("its kernel panicked");
            stop();
        }

        kosmos_lock(&machine);
        deliver(c, r);
        kosmos_unlock(&machine);

        before = kosmos_ticks();
        why = kosmos_vcpu_run(vmm_vcpus[c], r);
        __atomic_add_fetch(&vmm_guest_ticks, kosmos_ticks() - before, __ATOMIC_RELAXED);
        __atomic_add_fetch(&vmm_exits, 1, __ATOMIC_RELAXED);

        if (why == VCPU_EXIT_HOST) {
            continue;
        }

        if (why != VCPU_EXIT_TRAP) {
            vmm_tell("couldn't run the vCPU: ", (unsigned long)why, c);
            stop();
        }

        switch ((unsigned)(r->syndrome >> 26)) {
        case EC_WFX:
            /* `wfe` (ISS bit 0) is a spin on a lock another processor
             * holds: this one gives way and goes on. `wfi` waits. */
            r->pc += 4;

            if ((r->syndrome & 1) != 0) {
                kosmos_yield();
            } else {
                wait_for_guest(c, r);
            }
            break;
        case EC_SYSREG: {
            /* An SGI sent, which the virtual interface leaves to EL2; any
             * other GIC register trapped is done as nothing. */
            uint32_t iss = (uint32_t)r->syndrome & 0x1ffffff;
            unsigned rt = (iss >> 5) & 31;

            if ((iss & ISS_SYSREG_MASK) == ISS_SGI1R && (iss & 1) == 0) {
                send_sgi(c, rt == 31 ? 0 : r->x[rt]);
            }

            r->pc += 4;
            break;
        }
        case EC_HVC:
        case EC_SMC: {
            bool on_still;

            if (((r->syndrome >> 26) & 0x3f) == EC_SMC) {
                r->pc += 4;
            }

            kosmos_lock(&machine);
            on_still = psci(c, r);
            kosmos_unlock(&machine);

            if (!on_still) {
                stop();
            }
            break;
        }
        case EC_DABT_LOW: {
            bool done, raised;

            kosmos_lock(&machine);
            done = emulate(c, r);
            raised = c != 0 && devices_raised();
            kosmos_unlock(&machine);

            /* A device's interrupt goes to the first processor: it is told
             * now, rather than when it next leaves the guest. */
            if (raised) {
                kick(0);
            }

            if (!done) {
                vmm_tell("the guest used an address with nothing at it: ", r->ipa | (r->address & 0xfff), r->pc);
                stop();
            }
            break;
        }
        default:
            vmm_tell("the guest stopped: syndrome and pc ", r->syndrome, r->pc);
            stop();
        }
    }
}

bool vmm_machine_start(void)
{
    gicd = calloc(1, GICD_BYTES);
    gicr = calloc(VMM_PROCESSORS_MAX, GICR_FRAME);
    return gicd != NULL && gicr != NULL;
}

/* An arm64 Image 2 MB aligned, and the device tree's 2 MB at the top. */
bool vmm_machine_setup_ok(void)
{
    return vmm_cfg.ram_bytes >= 4 * DTB_SPACE
        && (vmm_cfg.kernel_offset & (DTB_SPACE - 1)) == 0
        && vmm_cfg.kernel_offset + vmm_cfg.kernel_bytes <= vmm_cfg.ram_bytes - DTB_SPACE
        && vmm_cfg.initrd_offset + vmm_cfg.initrd_bytes <= vmm_cfg.ram_bytes - DTB_SPACE;
}

bool vmm_machine_prepare(void)
{
    return write_tree(vmm_ram + vmm_cfg.ram_bytes - DTB_SPACE, DTB_SPACE) != 0;
}

#endif /* __aarch64__ */
