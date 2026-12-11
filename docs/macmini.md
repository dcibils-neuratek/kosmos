<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos on the Mac mini M1

Diego, 11 December 2026: "We have a Mac mini m1 which we can use as an arm
target for kosmos", and "Ok" to writing this before any code. A new machine
is a decision (`targets.md`), so this is the plan for him to agree, with
what it costs counted. Nothing here is built.

The facts about the machine come from Asahi Linux's documentation, the
m1n1 source and Linux's drivers and device trees, each linked where it is
used. Where a fact could not be confirmed, it says so.

---

## What it would give

- **Kosmos's first real ARM machine.** Everything ARM so far is QEMU's
  `virt`. A real core finds what TCG forgives, as `make fast` did twice
  (`hal.md`), and caches QEMU does not model (`hyp.S`'s note about EL2's
  own translation).
- **Fast cores.** Four Firestorm and four Icestorm cores, a desktop's speed
  on ARM.
- **A second ARM `hal/`.** CLAUDE.md says the HAL interface is shaped by a
  second real target. The Pi 5 is the intended one and is not here; the
  Mac mini would be that second target first.

What it would not give is a faster way to run Android's ARM steps. This
Mac, an M4, gives a guest EL2 under Apple's hypervisor, and `KOSMOS_HVF=1`
runs the ARM sandbox suites on its cores (`android.md`, 11 December).

---

## How it differs from QEMU's `virt`

| | QEMU `virt` | Mac mini M1 (`t8103`, board `j274`) |
|---|---|---|
| boot | QEMU loads the image at EL2 | iBoot, then Asahi's m1n1, then optionally U-Boot (UEFI) |
| how it says what it has | QEMU's device tree | m1n1's device tree, filled from Apple's |
| EL2 | non-VHE, as `hyp.S` is written | **VHE only**: `HCR_EL2.E2H` reads as one and ignores writes |
| interrupts | GICv3 | Apple's AIC1 |
| timer | generic timer, by IRQ | generic timer, **by FIQ only** |
| other cores | PSCI | spin table, cores started by m1n1 |
| pages for DMA | 4 KB, no IOMMU | DART IOMMUs, **16 KB pages only** |
| serial | PL011 | none exposed; m1n1's USB serial, or the debug UART on a USB-C port |
| screen | ramfb or virtio-gpu | the framebuffer m1n1 leaves, `/chosen/framebuffer` |
| disk | virtio-blk | NVMe behind an RTKit coprocessor and SART |
| keyboard, mouse | virtio-input | USB: the USB-A ports' xHCI on PCIe, or USB-C's dwc3 |
| network | virtio-net | Broadcom BCM57766 on PCIe (tg3 family) |

### The boot chain

m1n1 is installed beside macOS by the Asahi installer, which lowers that
macOS volume's boot policy to Permissive Security in recoveryOS. That
needs the machine owner's password, so Diego does it himself
(<https://asahilinux.org/docs/sw/m1n1-user-guide/>).

m1n1 hands the next stage the arm64 Linux boot state: EL2, MMU off, `x0`
pointing at a device tree. Two ways in follow from that:

- **A raw image from m1n1, over USB, from this Mac.** m1n1's proxy shows
  up as two USB serial devices, and its `linux.py` loads a kernel and a
  device tree. This is the development loop: no stick, a few seconds per
  try, and m1n1's serial line as Kosmos's console.
- **Kosmos's own UEFI loader under U-Boot.** U-Boot on m1n1 offers UEFI and
  boots `\EFI\BOOT\BOOTAA64.EFI` from USB or NVMe
  (<https://asahilinux.org/docs/sw/u-boot/>). Kosmos's loader is x86-64
  only today (`boot/efi/`), so this needs an AArch64 build of it. **The
  USB-A ports do not work in U-Boot**, because their controller needs
  firmware Asahi cannot redistribute, so a stick goes in a USB-C port.
  Whether U-Boot offers a GOP framebuffer was not confirmed.

### EL2 is VHE-only

This is the largest difference. Nebula runs at EL1, with a small piece of
code at EL2 that enters guests (`hyp.S`, Linux's split mode). On the M1,
`HCR_EL2.E2H` is fixed at one (Linux's `el2_setup.h`: "Fruity CPUs ...
seem to have HCR_EL2.E2H implemented as RAO/WI"). Two ways to live with it:

- **Nebula at EL2, as Linux runs on M1.** With E2H set, Nebula's `_EL1`
  register accesses reach EL2's registers, and a guest's are reached as
  `_EL12`. The kernel's code mostly does not change; its entry, its
  exception return and `hyp.S` do. This is how KVM runs there.
- **Nebula at EL1, under EL2 code written for VHE.** The EL2 piece stays
  small, but it switches EL1 state differently. Less natural on a machine
  whose EL2 was built for a kernel to live in.

**Recommended: Nebula at EL2 with VHE on this machine**, chosen at boot by
reading whether E2H stuck, so `virt` keeps today's split mode. Sandboxes
work there either way.

### Interrupts and the timer

The AIC1 has a mask-set and mask-clear bit per line. A core reads one
event register, which says what arrived and masks it; the kernel unmasks
it when done. Interrupts between cores go through Apple's own system
registers ("fast IPIs") (<https://github.com/torvalds/linux/blob/master/drivers/irqchip/irq-apple-aic.c>).

**The timers raise FIQ, never IRQ** ("The M1's timers cannot deliver IRQs
at all", <https://asahilinux.org/2021/03/progress-report-january-february-2021/>).
Nebula's vectors send FIQ nowhere today. A FIQ handler has to check every
FIQ source each time - the fast IPIs, the four timers, the performance
counters - or the FIQ keeps firing.

A new `hal/apple-m1/` holds the AIC; the FIQ entry is `arch/`'s.

### The other cores

There is no PSCI. m1n1 starts every core before it hands over and parks
them in a spin table, giving each one's release address in the device tree
(<https://github.com/AsahiLinux/m1n1/blob/main/src/smp.c>). `hal_cpu_on`
becomes a write of the entry point to that address and a `sev`. Cores
0-3 are the Icestorm cluster, and 0x10100-0x10103 the Firestorm cluster.

### DMA and the IOMMU

Every PCIe port and the USB-C controllers sit behind a DART, which maps
only 16 KB pages. Nebula uses 4 KB pages. Linux with 4 KB pages puts each
DART in bypass, which works where the DART supports bypass; t8103's PCIe
DARTs are expected to, and each is checked as it is set up
(<https://github.com/torvalds/linux/blob/master/drivers/iommu/apple-dart.c>).
**Recommended: bypass first**, and 16 KB DART pages only if a device needs
them.

### Devices

- **The screen.** m1n1 sets up the HDMI output at up to 1920x1200, 60 Hz,
  and gives the buffer in `/chosen/framebuffer`: 32 bits a pixel,
  `x8r8g8b8` or 10-bit `x2r10g10b10`, read from its `format`
  (<https://github.com/AsahiLinux/m1n1/blob/main/src/display.c>). This is
  `hal_fb_init` asking the firmware for a linear framebuffer, as on a PC.
- **PCIe.** m1n1 applies the PHY tunables before handoff; Kosmos brings the
  ports up and routes their message interrupts to the AIC, as Linux's
  `pcie-apple` does. Port 0 holds Wi-Fi and Bluetooth, port 2 Ethernet.
- **The USB-A ports.** An xHCI controller on PCIe, which Kosmos already
  drives, once its firmware is loaded. The chip and where its firmware
  comes from (macOS's own files) were not confirmed.
- **Ethernet.** A BCM57766 on PCIe. Linux drives it with tg3, as the Mac
  Pro's BCM57762 is; Kosmos's `tg3` driver would gain the chip
  (<https://patchwork.kernel.org/comment/25404211>).
- **The disk.** NVMe behind Apple's RTKit coprocessor and SART. A USB
  stick first; the internal disk later.
- **Hard, and later:** Wi-Fi (BCM4378, Broadcom's full-MAC firmware from
  macOS), the USB-C ports' USB 3 (Apple's Type-C PHY, in Linux only since
  6.19), sound (MCA, a CS42L83 codec and an amplifier), the SMC, the RTC.
- **Not attempted:** the GPU. Asahi's driver is a project of its own.

---

## The steps

| Step | What it proves | Size |
|---|---|---|
| **MM1** | Kosmos's image loaded by m1n1 over USB from this Mac; "Kosmos" printed on m1n1's serial line, then on the framebuffer | days |
| **MM2** | EL2 with VHE: Nebula boots at EL2 on the M1 and at EL1 on `virt`, chosen at boot; exceptions taken | one to two weeks |
| **MM3** | The AIC and the FIQ timer: the tick runs, a thread is preempted | one to two weeks |
| **MM4** | All eight cores from the spin table, each with its own timer and IPIs | a week |
| **MM5** | The desktop on m1n1's framebuffer, with nothing to type with | days |
| **MM6** | PCIe and the DARTs in bypass; the USB-A ports' xHCI with its firmware: a keyboard, a mouse, a stick with `/Home` | three to six weeks |
| **MM7** | Ethernet by tg3: the network, Telnet and VNC, as on the M700 | one to two weeks |
| **MM8** | A sandbox at EL2 on real ARM: Linux, then Android's arm64 image | one to two weeks |
| later | the internal disk, Wi-Fi, USB-C, sound, the UEFI loader for AArch64 | each its own |

**MM1 to MM5 is about a month**, to a desktop on the screen with no input.
**MM6 is the long one.** PCIe was where Asahi spent the most time before
USB and Ethernet worked (their order: a framebuffer in February 2021, USB-A
and Ethernet in September 2021, with a team). Kosmos starts from their
documentation and code, so it should be shorter.

**Two to three months in all to MM8**: a Kosmos to use with a keyboard,
a mouse, a stick and the network, and Android at full ARM speed.

---

## What stays the same

- **`arch/aarch64`**, apart from VHE and the FIQ entry.
- **No hardware addresses outside `hal/`**: the AIC, the PMGR, the PCIe
  ports and the DARTs come from m1n1's device tree, through
  `hal_device_find`, as on a PC.
- **The drivers**: xHCI, USB HID, mass storage and tg3 are Kosmos's
  already. What is new is getting to them.

---

## For Diego to decide

1. **MD1 - whether the Mac mini becomes a Kosmos machine.** Proposed:
   **yes, after Android's A2 to A4**, which do not need it.
2. **MD2 - EL2.** Proposed: **Nebula at EL2 with VHE on the M1**, chosen at
   boot, split mode kept on `virt`.
3. **MD3 - how it boots while being built.** Proposed: **m1n1 over USB from
   this Mac** (MM1), the UEFI loader later.
4. **MD4 - the debug line.** m1n1's USB serial is enough to start. The
   Mac mini's own debug UART needs a second Apple Silicon Mac and a cable
   (`macvdmtool`), or a Central Scrutinizer board
   (<https://asahilinux.org/docs/hw/soc/serial-debug/>). Proposed: **m1n1's
   USB serial first**, a cable only if a hang leaves nothing to read.
5. **MD5 - installing m1n1.** It lowers that macOS volume's boot security,
   and needs the owner's password in recoveryOS. **Diego's to do**, when
   MD1 is yes.
