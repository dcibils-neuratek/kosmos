/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The PC a sandbox's monitor answers for** - `vmm.h`, and
 * `docs/sandboxes.md` X2. The kernel enters the guest through VT-x (X1);
 * this is everything a guest then asks of a machine that is not there:
 *
 * - **Linux's 64-bit boot**, with no firmware: the bzImage's protected-mode
 *   kernel at 16 MB, the zero page, the e820 map, the command line, a GDT
 *   and identity page tables written into its RAM (`x86_boot`), and the
 *   vCPU started in long mode at the kernel's 64-bit entry;
 * - **ports**, every `in` and `out` exiting: the two 8259s, the 8254 and
 *   port 0x61, a 16550 at 0x3F8 that is the guest's console, and the rest
 *   answered as a PC with nothing there answers - all ones;
 * - **CPUID**, the processor's own answer filtered (`x86_cpuid`), with a
 *   local APIC a processor and an IOAPIC (`x86_lapic`, `x86_ioapic`), found
 *   through an MP table at 0xF0000, the 8259s passed through until Linux
 *   switches to them; and **MSRs**, every one exiting but those `syscall` and TLS use,
 *   EFER and PAT kept, the rest read as 0 and written to nothing - on the
 *   M700, Linux 6.18 asked seven others (0x8b, 0x3a, 0x140, 0xce, 0x64e,
 *   0x34, 0xc0011029) and booted on the zeros;
 * - **virtio-mmio** for its folders and its network, the same devices as on
 *   ARM (`vdev.c`), found by EPT violations: the exit says where, and the
 *   instruction the guest stopped on - read through its own page tables
 *   and decoded (`x86_decode_mov`) - says what and how wide. Announced on
 *   the command line as `virtio_mmio.device=`, since there is no device
 *   tree to put them in;
 * - **`hlt`**: with interrupts on, the guest waits and this process sleeps
 *   until its timer is due; with them off, it has stopped - which is how
 *   Linux switches a PC off that has no ACPI;
 * - **processors**, a thread a vCPU: the first entered in long mode, the
 *   others waiting until the guest sends them INIT and a SIPI through its
 *   local APIC, then entered in real mode at the page the SIPI names. One
 *   lock, `machine`, covers the 8259s, the PIT, the APICs and the devices.
 *
 * The devices themselves are `x86dev.c`, pure and held on the Mac by
 * `tools/test_x86dev.c`; this file is the glue, and is only ever run on a
 * PC with VT-x, since QEMU's TCG has none.
 */

#if defined(__x86_64__)

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "vmmproto.h"
#include "vmmfs.h"
#include "vmmnet.h"
#include "vmmblk.h"
#include "vmmgpu.h"
#include "vmminput.h"
#include "vmmclip.h"
#include "x86dev.h"
#include "vmm.h"
#include "init/say.h"

/*
 * Where its virtio devices are, above any RAM it may have (at most 3 GB):
 * its folders 0x200 apart, then its network; and their lines on the 8259s,
 * the ones a PC's ISA bus leaves free.
 */
#define X86_VIRTIO_BASE     0xd0000000ul
#define X86_NET_BASE        (X86_VIRTIO_BASE + 0x200ul * VMM_SHARES)

/* The first four on ISA lines; the rest on the IOAPIC's pins above them,
 * which the MP table lists and only the IOAPIC carries. */
static const unsigned share_irq[VMM_SHARES] = { 5, 7, 9, 10, 16, 17, 18, 19 };

#define X86_NET_IRQ         11u
#define X86_BLK_BASE        (X86_NET_BASE + 0x200ul)   /* its disk (`docs/linux.md` L1) */
#define X86_BLK_IRQ         12u
#define X86_GPU_BASE        (X86_BLK_BASE + 0x200ul)   /* its screen (L2) */
#define X86_GPU_IRQ         14u
#define X86_INPUT_BASE      (X86_GPU_BASE + 0x200ul)   /* keyboard, pointer (L3) */
static const unsigned input_irq[2] = { 15, 6 };
#define X86_CLIP_BASE       (X86_INPUT_BASE + 0x400ul) /* its clipboard line */
#define X86_CLIP_IRQ        3u
#define X86_UART_IRQ        4u
#define X86_UART_PORT       0x3f8u

#define EXIT_TRIPLE_FAULT   2u
#define EXIT_WINDOW         7u
#define EXIT_CPUID          10u
#define EXIT_HLT            12u
#define EXIT_CR             28u
#define EXIT_IO             30u
#define EXIT_RDMSR          31u
#define EXIT_WRMSR          32u
#define EXIT_EPT            48u

#define RFLAGS_IF           (1ul << 9)
#define EFER_LME            (1ul << 8)
#define EFER_LMA            (1ul << 10)
#define CR0_PG              (1ul << 31)

static struct x86_pic pic;
static struct x86_pit pit;
static struct x86_ioapic ioapic;

/*
 * Each vCPU's own: its registers, which only its thread touches once it
 * runs; what CPUID tells it; its local APIC and APIC base MSR. `on` is 0
 * while it waits for a SIPI, 1 running and 2 over; `wake` is bumped by a
 * kick. Both are futex words its thread sleeps on.
 */
static struct {
    struct vcpu_regs r;
    struct x86_cpu cpu;
    struct x86_lapic lapic;
    uint64_t apic_base;
    volatile uint32_t on;
    volatile uint32_t wake;
} cpus[VMM_PROCESSORS_MAX];

/* Held for everything the processors share; never while a vCPU runs or sleeps. */
static kosmos_lock_t machine = KOSMOS_LOCK_INIT;

/* Set once the guest has ended, or the monitor found it cannot go on. */
static volatile uint32_t over;

/* Marks the guest over; the thread that found it stops every vCPU. */
static void fault(void)
{
    __atomic_store_n(&over, 1, __ATOMIC_RELEASE);
}

/* The lines its virtio devices raise, held high until served: level-triggered. */
static uint32_t level_lines;
static struct x86_uart uart;
static struct x86_boot boot;
static uint64_t pat = 0x0007040600070406ull;    /* the reset value */
static uint8_t cmos_index;
static uint64_t rtc_started;               /* the counter when the guest was laid out */
static char line[X86_BOOT_CMDLINE_MAX];

static bool uart_ready(void) { return !vmm_rx_empty(); }
static void uart_put(char c) { vmm_guest_byte(c); }

static const struct x86_uart_io console = { uart_ready, vmm_rx_take, uart_put };

bool vmm_machine_start(void)
{
    x86_pic_reset(&pic);
    x86_uart_reset(&uart);
    return true;
}

/* The kernel inside the RAM, the initramfs too, and RAM below the devices. */
bool vmm_machine_setup_ok(void)
{
    return vmm_cfg.ram_bytes >= 64ul << 20 && vmm_cfg.ram_bytes <= 0xc0000000ul
        && vmm_cfg.kernel_offset + vmm_cfg.kernel_bytes <= vmm_cfg.ram_bytes
        && vmm_cfg.initrd_offset + vmm_cfg.initrd_bytes <= vmm_cfg.ram_bytes;
}

/* Appended to the line, `" word"`, as far as it fits. */
static void append(const char *word)
{
    size_t at = strlen(line), n = strlen(word);

    if (at + n < sizeof(line)) {
        memcpy(line + at, word, n + 1);
    }
}

static void append_hex(unsigned long v)
{
    static const char digits[] = "0123456789abcdef";
    char text[19] = "0x";
    int k, at = 2;
    bool started = false;

    for (k = 60; k >= 0; k -= 4) {
        unsigned d = (unsigned)(v >> k) & 15;

        if (d != 0 || started || k == 0) {
            text[at++] = digits[d];
            started = true;
        }
    }

    text[at] = '\0';
    append(text);
}

static void append_device(uint64_t base, unsigned irq)
{
    char n[4] = { 0 };

    append(" virtio_mmio.device=0x200@");
    append_hex(base);
    n[0] = (char)(irq >= 10 ? '1' : '0' + irq);
    n[1] = irq >= 10 ? (char)('0' + irq - 10) : '\0';
    append(":");
    append(n);
}

/*
 * **The machine, said on the command line**, after what the sandbox asked:
 * no ACPI, since there is none; no PCI bus to look for; a reset at the first
 * panic, which ends the sandbox with the fault the last thing it said; the
 * kernel where it was put, unmoved; the TSC as the clock, its frequency in
 * CPUID; one serial port; and each virtio device, where and on which line.
 */
bool vmm_machine_prepare(void)
{
    const char *why = "";

    x86_pit_reset(&pit, vmm_counter_hz);
    rtc_started = kosmos_ticks();
    memset(line, 0, sizeof(line));
    append(vmm_cfg.cmdline);
    append(" acpi=off pci=off nokaslr tsc=reliable 8250.nr_uarts=1 panic=-1");
    level_lines = 1u << X86_NET_IRQ | 1u << X86_BLK_IRQ | 1u << X86_GPU_IRQ
                  | 1u << input_irq[0] | 1u << input_irq[1] | 1u << X86_CLIP_IRQ;

    for (unsigned i = 0; i < VMM_SHARES; i++) {
        level_lines |= 1u << share_irq[i];
    }

    /*
     * A local APIC a processor, as firmware leaves them: the first's LINT0
     * passing the 8259s through (ExtINT) and each LINT1 an NMI; and the
     * IOAPIC, its ID after theirs.
     */
    for (unsigned i = 0; i < vmm_cfg.processors; i++) {
        cpus[i].cpu = (struct x86_cpu){ true, i, vmm_cfg.processors, vmm_counter_hz };
        x86_lapic_reset(&cpus[i].lapic, i, vmm_counter_hz);
        cpus[i].lapic.lvt[3] = i == 0 ? 0x700u : 0x10700u;
        cpus[i].lapic.lvt[4] = 0x400u;
        cpus[i].apic_base = X86_LAPIC_BASE | 1u << 11 | (i == 0 ? 1u << 8 : 0);
        cpus[i].on = i == 0 ? 1 : 0;
    }

    x86_ioapic_reset(&ioapic, vmm_cfg.processors);

    for (unsigned i = 0; i < VMM_SHARES; i++) {
        if (vmm_cfg.shares[i].root[0] != '\0') {
            append_device(X86_VIRTIO_BASE + 0x200ul * i, share_irq[i]);
        }
    }

    if (vmm_networked()) {
        append_device(X86_NET_BASE, X86_NET_IRQ);
    }

    if (vmmblk_on()) {
        append_device(X86_BLK_BASE, X86_BLK_IRQ);
    }

    if (vmmgpu_on()) {
        append_device(X86_GPU_BASE, X86_GPU_IRQ);
    }

    for (unsigned i = 0; vmminput_on() && i < 2; i++) {
        append_device(X86_INPUT_BASE + 0x200ul * i, input_irq[i]);
    }

    if (vmmclip_on()) {
        append_device(X86_CLIP_BASE, X86_CLIP_IRQ);
    }

    if (!x86_boot(vmm_ram, vmm_cfg.ram_bytes, vmm_cfg.kernel_offset, vmm_cfg.kernel_bytes,
                  vmm_cfg.initrd_offset, vmm_cfg.initrd_bytes, line, &boot, &why)) {
        vmm_note(why);
        return false;
    }

    x86_mptable(vmm_ram, vmm_cfg.ram_bytes, vmm_cfg.processors, level_lines);
    return true;
}

/* ------------------------------------------------------------- the ports */

/*
 * **The real-time clock**, as Linux reads it at boot (`mc146818_get_time`):
 * the time the sandbox was started (`vmm_cfg.epoch`, from `/Devices/clock`)
 * and the monitor's counter since (`x86_rtc`). A setup with no time says
 * 1 January 2026, so a date is still a date.
 */
static uint8_t cmos_read(void)
{
    uint64_t t = vmm_cfg.epoch != 0 ? vmm_cfg.epoch : 1767225600ull;   /* 2026-01-01 */

    if (vmm_cfg.epoch != 0 && vmm_counter_hz != 0) {
        t += (kosmos_ticks() - rtc_started) / vmm_counter_hz;
    }

    return x86_rtc(t, cmos_index & 0x7f);
}

static uint32_t port_in(uint16_t port, unsigned size)
{
    uint64_t now = kosmos_ticks();

    if (size == 1) {
        switch (port) {
        case 0x20: case 0x21: case 0xa0: case 0xa1: case 0x4d0: case 0x4d1:
            return x86_pic_read(&pic, port);
        case 0x40: case 0x41: case 0x42: case 0x61:
            return x86_pit_read(&pit, port, now);
        case 0x71:
            return cmos_read();
        case 0x64:
            return 0;                   /* a keyboard controller with nothing to say */
        default:
            break;
        }

        if (port >= X86_UART_PORT && port < X86_UART_PORT + 8) {
            return x86_uart_read(&uart, port - X86_UART_PORT, &console);
        }
    }

    return size == 4 ? 0xffffffffu : size == 2 ? 0xffffu : 0xffu;
}

/* False: the guest asked the machine to reset, which ends it. */
static bool port_out(uint16_t port, unsigned size, uint32_t value)
{
    uint64_t now = kosmos_ticks();

    if (size != 1) {
        return true;
    }

    switch (port) {
    case 0x20: case 0x21: case 0xa0: case 0xa1: case 0x4d0: case 0x4d1:
        x86_pic_write(&pic, port, (uint8_t)value);
        return true;
    case 0x40: case 0x41: case 0x42: case 0x43: case 0x61:
        x86_pit_write(&pit, port, (uint8_t)value, now);
        return true;
    case 0x70:
        cmos_index = (uint8_t)value;
        return true;
    case 0x64:
        return value != 0xfe;           /* the keyboard controller's reset */
    case 0xcf9:
        return (value & 4) == 0;        /* the PCI reset register */
    default:
        break;
    }

    if (port >= X86_UART_PORT && port < X86_UART_PORT + 8) {
        x86_uart_write(&uart, port - X86_UART_PORT, (uint8_t)value, &console);
    }

    return true;
}

static void io(struct vcpu_regs *r)
{
    uint64_t q = r->qualification;
    unsigned size = (unsigned)(q & 7) + 1;
    uint16_t port = (uint16_t)(q >> 16);
    uint64_t *rax = &r->gpr[VCPU_GPR_RAX];

    if (q & 0x10) {
        vmm_tell("string port I/O the monitor does not do, port and rip ", port, r->rip);
        fault();
        return;
    }

    if (q & 8) {
        uint32_t v = port_in(port, size);

        *rax = size == 4 ? v : size == 2 ? (*rax & ~0xffffull) | v : (*rax & ~0xffull) | v;
    } else if (!port_out(port, size, (uint32_t)*rax)) {
        vmm_note("the guest reset its machine");
        fault();
        return;
    }

    r->rip += r->length;
}

/* -------------------------------------------------------- CPUID and MSRs */

static void cpuid(unsigned cpu, struct vcpu_regs *r)
{
    uint32_t v[4], leaf = (uint32_t)r->gpr[VCPU_GPR_RAX], sub = (uint32_t)r->gpr[VCPU_GPR_RCX];

    __asm__ volatile("cpuid" : "=a"(v[0]), "=b"(v[1]), "=c"(v[2]), "=d"(v[3])
                     : "a"(leaf), "c"(sub));
    x86_cpuid(&cpus[cpu].cpu, leaf, sub, v);
    r->gpr[VCPU_GPR_RAX] = v[0];
    r->gpr[VCPU_GPR_RBX] = v[1];
    r->gpr[VCPU_GPR_RCX] = v[2];
    r->gpr[VCPU_GPR_RDX] = v[3];
    r->rip += r->length;
}

#define MSR_TSC             0x10u
#define MSR_APIC_BASE       0x1bu
#define MSR_PAT             0x277u
#define MSR_MISC_ENABLE     0x1a0u
#define MSR_EFER            0xc0000080u

static void msr(unsigned cpu, struct vcpu_regs *r, bool write)
{
    uint32_t index = (uint32_t)r->gpr[VCPU_GPR_RCX];
    uint64_t value = (r->gpr[VCPU_GPR_RDX] & 0xffffffffu) << 32
                     | (r->gpr[VCPU_GPR_RAX] & 0xffffffffu);

    if (write) {
        switch (index) {
        case MSR_EFER: r->efer = (value & ~EFER_LMA) | (r->efer & EFER_LMA); break;
        case MSR_PAT:  pat = value; break;
        case MSR_APIC_BASE:        /* the place is fixed; enabled, and which is first, kept */
            cpus[cpu].apic_base = (cpus[cpu].apic_base & ~(1ull << 11)) | (value & 1ull << 11);
            break;
        default:       break;      /* written to nothing */
        }
    } else {
        switch (index) {
        case MSR_EFER: value = r->efer; break;
        case MSR_PAT:  value = pat; break;
        case MSR_APIC_BASE: value = cpus[cpu].apic_base; break;
        case MSR_TSC:  value = kosmos_ticks(); break;
        case MSR_MISC_ENABLE: value = 1u | 1u << 11 | 1u << 12; break;  /* fast strings; no BTS, PEBS */
        default:       value = 0; break;
        }

        r->gpr[VCPU_GPR_RAX] = value & 0xffffffffu;
        r->gpr[VCPU_GPR_RDX] = value >> 32;
    }

    r->rip += r->length;
}

/* A move to CR0 or CR4 that changed what VMX keeps fixed: the guest's value kept. */
static void control_register(struct vcpu_regs *r)
{
    uint64_t q = r->qualification;
    unsigned cr = (unsigned)(q & 15), type = (unsigned)(q >> 4) & 3, reg = (unsigned)(q >> 8) & 15;

    if (type == 0 && cr == 0) {
        /* Paging turned on with LME set is long mode, as the processor would make it. */
        r->cr0 = r->gpr[reg];
        r->efer = (r->cr0 & CR0_PG) != 0 && (r->efer & EFER_LME) != 0
                  ? r->efer | EFER_LMA : r->efer & ~EFER_LMA;
    } else if (type == 0 && cr == 4) {
        r->cr4 = r->gpr[reg];
    } else if (type == 2) {
        r->cr0 &= ~8ul;                 /* CLTS */
    } else if (type == 3) {
        r->cr0 = (r->cr0 & ~0xeul) | ((q >> 16) & 0xe);   /* LMSW cannot clear PE */
    } else {
        vmm_tell("a control register the monitor does not keep, qualification and rip ", q, r->rip);
        fault();
        return;
    }

    r->rip += r->length;
}

/* ------------------------------------------------------------- MMIO */

/*
 * **An access to a virtio device**: the guest's instruction read through
 * its own page tables - up to the fifteen bytes an instruction may have,
 * stopping where they stop being mapped - decoded, and done.
 */
static void ipi(unsigned from, const struct x86_lapic_event *ev);

static void mmio(unsigned cpu, struct vcpu_regs *r)
{
    uint8_t code[15];
    unsigned avail = 0;
    struct x86_mov m;
    uint64_t gpa = r->gpa, v = 0;
    bool done;

    for (avail = 0; avail < sizeof(code); avail++) {
        uint64_t pa = r->rip + avail;

        if ((r->cr0 & 0x80000000ul) != 0
            && !x86_walk(vmm_ram, vmm_cfg.ram_bytes, r->cr3, r->rip + avail, &pa)) {
            break;
        }

        if (pa >= vmm_cfg.ram_bytes) {
            break;
        }

        code[avail] = vmm_ram[pa];
    }

    if (!x86_decode_mov(code, avail, &m)) {
        uint64_t first = 0;

        for (unsigned k = 0; k < 8 && k < avail; k++) {
            first |= (uint64_t)code[k] << (8 * k);
        }

        vmm_tell("an access the monitor cannot decode, at and its bytes ", r->rip, first);
        fault();
        return;
    }

    if (m.write) {
        v = x86_mov_value(&m, r->gpr);
    }

    if (gpa >= X86_LAPIC_BASE && gpa < X86_LAPIC_BASE + 0x1000 && m.size == 4) {
        unsigned off = (unsigned)(gpa - X86_LAPIC_BASE);
        struct x86_lapic_event ev;

        if (m.write) {
            x86_lapic_write(&cpus[cpu].lapic, off, (uint32_t)v, kosmos_ticks(), &ev);
            if (ev.eoi >= 0) {
                x86_ioapic_eoi(&ioapic, (unsigned)ev.eoi);
            }
            if (ev.ipi) {
                ipi(cpu, &ev);
            }
        } else {
            v = x86_lapic_read(&cpus[cpu].lapic, off, kosmos_ticks());
        }
        done = true;
    } else if (gpa >= X86_IOAPIC_BASE && gpa < X86_IOAPIC_BASE + 0x20 && m.size == 4) {
        if (m.write) {
            x86_ioapic_write(&ioapic, (unsigned)(gpa - X86_IOAPIC_BASE), (uint32_t)v);
        } else {
            v = x86_ioapic_read(&ioapic, (unsigned)(gpa - X86_IOAPIC_BASE));
        }
        done = true;
    } else if (gpa >= X86_NET_BASE && gpa < X86_NET_BASE + 0x200 && vmm_networked()) {
        done = vmmnet_mmio(gpa - X86_NET_BASE, m.size, m.write, &v);
    } else if (gpa >= X86_BLK_BASE && gpa < X86_BLK_BASE + 0x200 && vmmblk_on()) {
        done = vmmblk_mmio(gpa - X86_BLK_BASE, m.size, m.write, &v);
    } else if (gpa >= X86_GPU_BASE && gpa < X86_GPU_BASE + 0x200 && vmmgpu_on()) {
        done = vmmgpu_mmio(gpa - X86_GPU_BASE, m.size, m.write, &v);
    } else if (gpa >= X86_CLIP_BASE && gpa < X86_CLIP_BASE + 0x200 && vmmclip_on()) {
        done = vmmclip_mmio(gpa - X86_CLIP_BASE, m.size, m.write, &v);
    } else if (gpa >= X86_INPUT_BASE && gpa < X86_INPUT_BASE + 0x400 && vmminput_on()) {
        done = vmminput_mmio((unsigned)((gpa - X86_INPUT_BASE) / 0x200),
                             (gpa - X86_INPUT_BASE) % 0x200, m.size, m.write, &v);
    } else if (gpa >= X86_VIRTIO_BASE && gpa < X86_VIRTIO_BASE + 0x200ul * VMM_SHARES) {
        unsigned i = (unsigned)((gpa - X86_VIRTIO_BASE) / 0x200);

        done = vmmfs_mmio(i, (gpa - X86_VIRTIO_BASE) % 0x200, m.size, m.write, &v);
    } else {
        done = false;
    }

    if (!done) {
        vmm_tell("the guest touched what is not there, at ", gpa, r->rip);
        fault();
        return;
    }

    if (!m.write) {
        x86_mov_load(&m, r->gpr, v);
    }

    r->rip += m.length;
}

/* ------------------------------------------------------- interrupts */

/* A line, as both the 8259s and the IOAPIC see it; ISA line 0 is its pin 2. */
static void set_line(unsigned irq, bool high)
{
    x86_pic_level(&pic, irq, high);
    x86_ioapic_set(&ioapic, irq == 0 ? 2 : irq, high);
}

/* Processor `c` told to look: its thread woken if it waits, and brought out of the guest if in it. */
static void kick(unsigned c)
{
    __atomic_add_fetch(&cpus[c].wake, 1, __ATOMIC_RELEASE);
    (void)kosmos_futex_wake(&cpus[c].wake, 1);
    (void)kosmos_vcpu_kick(vmm_vcpus[c]);
}

/*
 * **An interrupt to the APICs it names**: fixed to every one that matches,
 * lowest priority to the first. `shorthand` 1 is the sender alone, 2 all,
 * 3 all but the sender. Each one taken by another processor than `self`,
 * the thread sending, is kicked.
 */
static void send(unsigned self, unsigned from, unsigned shorthand, unsigned dest, bool logical,
                 unsigned mode, unsigned vector, bool level)
{
    for (unsigned i = 0; i < vmm_cfg.processors; i++) {
        bool to = shorthand == 1 ? i == from
                : shorthand == 2 ? true
                : shorthand == 3 ? i != from
                : x86_lapic_match(&cpus[i].lapic, dest, logical);

        if (to) {
            x86_lapic_accept(&cpus[i].lapic, vector, level);
            if (i != self) {
                kick(i);
            }
            if (mode == 1) {
                return;
            }
        }
    }
}

/* Whether processor `i` is one an IPI from `from` names. */
static bool named(unsigned i, unsigned from, const struct x86_lapic_event *ev)
{
    return ev->shorthand == 1 ? i == from
         : ev->shorthand == 2 ? true
         : ev->shorthand == 3 ? i != from
         : x86_lapic_match(&cpus[i].lapic, ev->dest, ev->logical);
}

/*
 * **A processor started by a SIPI**: real mode, CS at the page the vector
 * names and IP 0, as a PC's processor begins (`VCPU_SET_REAL`), and its
 * thread woken. Only one waiting for it, so a second SIPI does nothing.
 */
static void start(unsigned t, unsigned vector)
{
    struct vcpu_regs *r = &cpus[t].r;

    if (__atomic_load_n(&cpus[t].on, __ATOMIC_ACQUIRE) != 0) {
        return;
    }

    memset(r, 0, sizeof(*r));
    r->rip = (uint64_t)vector << 12;
    r->rflags = 2;
    r->cr0 = 0x30;                          /* NE, ET */
    r->flags = VCPU_SET_REAL;
    __atomic_store_n(&cpus[t].on, 1, __ATOMIC_RELEASE);
    (void)kosmos_futex_wake(&cpus[t].on, 1);
}

/*
 * An IPI one APIC sent through its ICR: fixed and lowest priority as
 * interrupts; a SIPI starting each processor it names that waits. INIT
 * needs nothing, since a processor not started waits already.
 */
static void ipi(unsigned from, const struct x86_lapic_event *ev)
{
    if (ev->mode == 0 || ev->mode == 1) {
        send(from, from, ev->shorthand, ev->dest, ev->logical, ev->mode, ev->vector, false);
    } else if (ev->mode == 6) {
        for (unsigned i = 0; i < vmm_cfg.processors; i++) {
            if (i != from && named(i, from, ev)) {
                start(i, ev->vector);
            }
        }
    }
}

/* Whether the 8259s still reach processor 0: its APIC off, or LINT0 passing them through. */
static bool through_pic(unsigned cpu)
{
    const struct x86_lapic *l = &cpus[cpu].lapic;

    return cpu == 0 && ((l->svr & 0x100u) == 0
                        || (l->lvt[3] & 0x10700u) == 0x700u);
}

/*
 * **The lines, as they are now, and the next one in**: the timer's edge if
 * it came round, the serial port's and each device's level, through the
 * IOAPIC to the local APICs and their timers; then the vCPU's APIC, or the
 * 8259s while they still reach it, gives the next one - with the entry when
 * the guest can take it, or the guest is asked to stop as soon as it can.
 */
static void deliver(unsigned cpu, struct vcpu_regs *r)
{
    uint64_t now = kosmos_ticks();
    struct x86_irq irq;
    bool apic, legacy;

    if (x86_pit_due(&pit, now)) {
        x86_pic_edge(&pic, 0);
        x86_ioapic_set(&ioapic, 2, true);
        x86_ioapic_set(&ioapic, 2, false);
    }

    set_line(X86_UART_IRQ, x86_uart_raised(&uart, &console));
    vmmnet_pump();
    set_line(X86_NET_IRQ, vmm_networked() && vmmnet_raised());
    set_line(X86_BLK_IRQ, vmmblk_raised());
    set_line(X86_GPU_IRQ, vmmgpu_raised());
    vmmgpu_pump();
    vmminput_pump();
    vmmclip_pump();
    set_line(X86_CLIP_IRQ, vmmclip_raised());

    for (unsigned i = 0; i < 2; i++) {
        set_line(input_irq[i], vmminput_raised(i));
    }

    for (unsigned i = 0; i < VMM_SHARES; i++) {
        set_line(share_irq[i], vmmfs_raised(i));
    }

    while (x86_ioapic_next(&ioapic, &irq)) {
        if (irq.mode <= 1) {
            send(cpu, 0, 0, irq.dest, irq.logical, irq.mode, irq.vector, irq.level);
        }
    }

    x86_lapic_timer(&cpus[cpu].lapic, now);

    /* One already taken goes in first: its APIC or the 8259s hold it in service. */
    if ((r->inject & VCPU_INJECT) != 0) {
        return;
    }

    r->flags &= ~(uint64_t)VCPU_WANT_WINDOW;
    apic = x86_lapic_pending(&cpus[cpu].lapic);
    legacy = !apic && through_pic(cpu) && x86_pic_pending(&pic);

    if (!apic && !legacy) {
        return;
    }

    if (!r->interruptible) {
        r->flags |= VCPU_WANT_WINDOW;
    } else if (apic) {
        r->inject = (uint64_t)(unsigned)x86_lapic_take(&cpus[cpu].lapic) | VCPU_INJECT;
    } else {
        r->inject = (uint64_t)(unsigned)x86_pic_take(&pic) | VCPU_INJECT;
    }
}

/* When this vCPU's next timer is due, the PIT's or its APIC's; 0 for never. */
static uint64_t next_timer(unsigned cpu, uint64_t now)
{
    uint64_t pit_at = cpu == 0 ? x86_pit_next(&pit, now) : ~0ull;
    uint64_t apic_at = x86_lapic_next(&cpus[cpu].lapic, now);
    uint64_t next = apic_at < pit_at ? apic_at : pit_at;

    return next == ~0ull ? 0 : next;
}

/*
 * **A processor is waiting** (`hlt` with interrupts on): back at once if
 * something is already there for it, otherwise its thread sleeps on its
 * `wake` until its next timer is due or another processor kicks it. The
 * first wakes every scheduler tick (4 ms) at the most, since keys arrive
 * on the serving thread, which does not kick it; the others, a tenth of a
 * second.
 */
static void wait_for_guest(unsigned cpu, struct vcpu_regs *r)
{
    uint64_t now = kosmos_ticks(), next, ticks = cpu == 0 ? 1 : vmm_tick_hz / 10;
    uint32_t seen = __atomic_load_n(&cpus[cpu].wake, __ATOMIC_ACQUIRE);
    bool due;

    kosmos_lock(&machine);
    vmm_flush_out();
    deliver(cpu, r);
    due = r->inject != 0 || (r->flags & VCPU_WANT_WINDOW) != 0
          || (cpu == 0 && !vmm_rx_empty());
    next = next_timer(cpu, now);
    kosmos_unlock(&machine);

    if (due) {
        return;
    }

    if (next != 0 && next > now) {
        uint64_t wait = (next - now) * vmm_tick_hz / vmm_counter_hz;

        ticks = wait < ticks ? wait : ticks;
    }

    (void)kosmos_futex_wait(&cpus[cpu].wake, seen, ticks > 0 ? (unsigned long)ticks : 1);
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

/* A line of the monitor's, said under the lock, since every processor's thread says them. */
static void note(const char *text)
{
    kosmos_lock(&machine);
    vmm_note(text);
    kosmos_unlock(&machine);
}

/* ------------------------------------------------------------ the run */

/* Processor `index`'s thread: run, answer, run again, until the guest stops. */
void vmm_machine_run(unsigned long index)
{
    unsigned cpu = (unsigned)index;
    struct vcpu_regs *r = &cpus[cpu].r;
    uint64_t before;
    long why;

    if (cpu == 0) {
        memset(r, 0, sizeof(*r));
        r->rip = boot.rip;
        r->gpr[6] = boot.rsi;               /* rsi: the zero page */
        r->gpr[VCPU_GPR_RSP] = boot.rsp;
        r->rflags = 2;                      /* interrupts off, as Linux is entered */
        r->cr0 = 0x80000031ul;              /* PG, NE, ET, PE */
        r->cr3 = boot.cr3;
        r->cr4 = 0x20;                      /* PAE */
        r->efer = 0x500;                    /* LME, LMA */
        r->gdt_base = boot.gdt_base;
        r->gdt_limit = boot.gdt_limit;
        r->flags = VCPU_SET_SYSTEM;
    }

    for (;;) {
        uint32_t on;

        /* Waiting until a SIPI, which sets its registers first. */
        while ((on = __atomic_load_n(&cpus[cpu].on, __ATOMIC_ACQUIRE)) == 0) {
            (void)kosmos_futex_wait(&cpus[cpu].on, 0, 0);
        }

        if (on == 2) {
            vmm_finish();
        }

        if (__atomic_load_n(&over, __ATOMIC_ACQUIRE)) {
            stop();
        }

        if (vmm_stop_asked) {
            note("stopped, as asked");
            stop();
        }

        if (vmm_panicked) {
            note("its kernel panicked");
            stop();
        }

        kosmos_lock(&machine);
        deliver(cpu, r);
        r->deadline = next_timer(cpu, kosmos_ticks());
        kosmos_unlock(&machine);

        before = kosmos_ticks();
        why = kosmos_vcpu_run(vmm_vcpus[cpu], r);
        __atomic_add_fetch(&vmm_guest_ticks, kosmos_ticks() - before, __ATOMIC_RELAXED);
        __atomic_add_fetch(&vmm_exits, 1, __ATOMIC_RELAXED);
        r->flags &= ~(uint64_t)(VCPU_SET_SYSTEM | VCPU_SET_REAL);

        if (why == VCPU_EXIT_HOST) {
            continue;
        }

        if (why != VCPU_EXIT_TRAP) {
            kosmos_lock(&machine);
            vmm_tell("the vCPU would not run: ", (unsigned long)why, cpu);
            kosmos_unlock(&machine);
            stop();
        }

        if (r->reason == 0xffffffffu || (r->reason & 0x80000000u) != 0) {
            kosmos_lock(&machine);
            vmm_tell("the guest could not be entered: reason and error ", r->reason, r->error);
            kosmos_unlock(&machine);
            stop();
        }

        switch ((unsigned)(r->reason & 0xffff)) {
        case EXIT_WINDOW:
            break;                          /* it can take one now: next pass */
        case EXIT_CPUID:
            cpuid(cpu, r);
            break;
        case EXIT_HLT:
            r->rip += r->length;

            /*
             * With interrupts off it has stopped: the first processor
             * switching the machine off, another parked by Linux, waiting
             * for a SIPI again.
             */
            if ((r->rflags & RFLAGS_IF) == 0) {
                if (cpu == 0) {
                    note("the guest switched itself off");
                    stop();
                }

                __atomic_store_n(&cpus[cpu].on, 0, __ATOMIC_RELEASE);
                break;
            }

            wait_for_guest(cpu, r);
            break;
        case EXIT_IO:
            kosmos_lock(&machine);
            io(r);
            kosmos_unlock(&machine);
            break;
        case EXIT_RDMSR:
        case EXIT_WRMSR:
            kosmos_lock(&machine);
            msr(cpu, r, (r->reason & 0xffff) == EXIT_WRMSR);
            kosmos_unlock(&machine);
            break;
        case EXIT_CR:
            kosmos_lock(&machine);
            control_register(r);
            kosmos_unlock(&machine);
            break;
        case EXIT_EPT:
            kosmos_lock(&machine);
            mmio(cpu, r);
            kosmos_unlock(&machine);
            break;
        case EXIT_TRIPLE_FAULT:
            kosmos_lock(&machine);
            vmm_tell("the guest reset itself (a triple fault) at ", r->rip, cpu);
            kosmos_unlock(&machine);
            stop();
        default:
            kosmos_lock(&machine);
            vmm_tell("the guest stopped: exit reason and rip ", r->reason, r->rip);
            kosmos_unlock(&machine);
            stop();
        }
    }
}

#endif /* __x86_64__ */
