# USB

How USB works in Kosmos, from the host controller up. **Written as it is
built**: each step adds its section when it lands, and a section describes
what exists, not what is planned. The plan is the table below and nothing
else.

| step | what it ends in | state |
| ---- | --------------- | ----- |
| 1. controllers up | every xHCI controller found, taken from the firmware, reset, and its ports read | built, and run on the ThinkPad |
| 2. enumeration | a device's descriptors read: what it is, who made it | built, and run on the ThinkPad |
| 3. a mouse | a HID mouse's reports moving the pointer the TrackPoint moves | built, and run on the ThinkPad |
| 4. bulk transfers | bytes to and from an endpoint | built, and run under QEMU |
| 5. mass storage | the stick Kosmos booted from, mounted as its disk | built, 5a to 5f, and run on the ThinkPad: `/Home` on the stick it booted from (`roadmap.md`) |
| 6. drives | every drive shown and named - Tracker, a Drives app, one Open and Save window - and FAT16, FAT32 and exFAT read, read only (`drives.html`) | 6a-6f built: FAT16, FAT32 and exFAT at `/Drives`, under QEMU and FAT on the M700 |
| 7. Ethernet | a USB-C adapter carrying the network stack | 7a built: an adapter named, its MAC read, under QEMU and on Diego's RTL8153 through the Mac |
| 8. a camera | a USB Video Class camera's live picture in a window, and recorded (`roadmap.md` 6d) | 8a-8f built: live on the C920 as root on 24 September at 30 frames a second, and recording to H.264 in an MP4 (8f, 0.10.163). Before that: the app on the test pattern, both boards; the real C920 found and refused without root, waiting for `sudo sh tools/camera.sh`; 8f, recording, next |

`roadmap.md` has why USB is first, and `thinkpad.md` §6a the evening that
decided it: the ThinkPad carries its disk as memory because Kosmos cannot
read the stick it booted from. **The mouse went before bulk transfers on
13 September**, Diego's call, because his USB mouse did nothing on the
ThinkPad's desktop.

**Where step 5 is going, as Diego put it**: once USB works, the drive is
mounted over USB, so big files live on the disk. Today the loader reads the
whole disk image into memory before Kosmos starts, and a stick's image is kept
to 32 MB or less until the ThinkPad has booted a bigger one through Kosmos's
own loader (`boot.md`). Reading the stick directly removes the copy in
memory, and with it the limit. Decided on 14 September, in five calls Diego
approved together: the driver hears requests through the kernel's interrupt
wait, a Kosmos stick carries kfs in a partition of its own, only that
partition is mounted, as `/Home`, it is written as well as read, and bytes
cross between processes through a copy - `README.md` has each and why.

**And step 6 is Diego's too**, the same week: "we need fat32 driver so we can
mount usb drives that i have with content that i would like to have avaiable
on kosmos", "then you have exfat as well". Decided on 14 September: **Kosmos's
own reader, read-only first** - `docs/decisions.md` has the decision and why. Built
in six pieces, in the order Diego agreed ("go with your order"): **6a** the
FAT reader, tested on the Mac; **6b** the drive server, and every FAT
partition at `/Drives/<label>`; **6c** Tracker's sidebar - Places, System,
Drives - and the whole trail; **6d** one Open and Save window; **6e** the
Drives app; **6f** exFAT.

---

## 1. The shape: a driver is a process

**USB lives in userland**, decided on 12 September and recorded in
`drivers.md`. Three pieces, and each knows only its own part:

- **The board** (`hal/`) knows where a controller is. On a PC that is a
  question for the PCI bus, answered in `hal/pc/devices.c`.
- **The kernel** relays that answer and hands out four things a driver
  cannot take for itself: the controller's address (`SYS_DEV_FIND`), its
  registers mapped uncached (`SYS_DEV_MAP`), memory a device can reach
  (`MEM_CONTIGUOUS` and `SYS_MEM_PHYS`), and its interrupt as a capability
  (`SYS_IRQ_CLAIM`, `WAIT` - with a deadline since 0.10.52 - and `ACK`).
  The kernel does not know what USB is.
- **The driver** (`user/drivers/usb/xhci.c`) is a C server, spawned by init with
  device authority and the console's endpoint to report through.

The power button proved those primitives on a device where a failure could
only be *theirs* (`drivers.md` §4). xHCI is the first driver that uses them
for something that matters.

---

## 2. How an xHCI controller works

Enough of the controller to read the code by. Section numbers are the
Intel specification's, revision 1.2.

### Finding one

An xHCI controller is a PCI function with **class 0Ch** (serial bus),
**subclass 03h** (USB) and **programming interface 30h** (xHCI). The same
class and subclass with interface 00h, 10h and 20h are the three older
controller types - UHCI, OHCI, EHCI - so all three bytes are compared.
QEMU's `qemu-xhci` reads as `1b36:000d`, class `0c0330`, in this system's
own bus listing.

**A machine can have several.** A laptop of the ThinkPad's generation is
expected to carry one in its chipset and one for its USB-C ports; which of
them a given socket is wired to is the machine's business. So the driver
asks for controller 0, 1, 2 until it is told there are no more.

### Its registers

Everything is in the controller's first BAR, in four groups:

| group | where | what it is for |
| ----- | ----- | -------------- |
| capability | the start of the BAR | what this controller can do; read-only (5.3) |
| operational | + CAPLENGTH | command, status, and one register set per port (5.4) |
| runtime | + RTSOFF | the interrupters and their event rings (5.5) |
| doorbells | + DBOFF | how software tells the controller there is work (5.6) |

The ones step 1 uses:

| register | offset | fields used |
| -------- | ------ | ----------- |
| CAPLENGTH, HCIVERSION | 00h | 7:0 operational offset; 31:16 version in BCD |
| HCSPARAMS1 | 04h | 7:0 device slots; 31:24 ports |
| HCCPARAMS1 | 10h | 31:16 extended capability pointer, in 32-bit words |
| USBCMD | op + 00h | bit 0 Run/Stop; bit 1 reset |
| USBSTS | op + 04h | bit 0 halted; bit 11 not ready |
| PORTSC *n* | op + 400h + 10h × (*n* − 1) | bit 0 connected; 13:10 speed |

**Ports are numbered from one**, and a port speaks one protocol. Which ports
are USB 2 and which USB 3 is not in the port register: it is in the
*Supported Protocol* capability (7.2), one per protocol, giving a first port
and a count. A USB 3 socket on the outside of a machine is usually *two*
ports inside it - one USB 3, one USB 2 - because the two protocols run on
separate wires.

**Speeds** are a number in PORTSC, and Table 7-13 gives the defaults: 1
Full-speed, 2 Low-speed, 3 High-speed, 4 SuperSpeed, 5 to 7 SuperSpeedPlus.
A controller may define its own numbering in its protocol capability, which
is why the driver prints the number beside the name.

**And on a USB 2 port the number means nothing yet.** Table 5-27: the field
"is invalid on a USB2 protocol port until after the port is reset" - a USB 2
device says how fast it is during that reset. Step 1 resets no port, so it
names a speed only on a USB 3 port. The ThinkPad is how this was found.

### Extended capabilities

A linked list inside the BAR (7): each entry's first word holds an ID (7:0)
and the distance to the next one in 32-bit words (15:8), zero at the end.
Two IDs matter now - **1, USB Legacy Support**, and **2, Supported
Protocol**. The pointers are the device's to set, so the driver checks every
one against the size of its window before reading, and gives up after 64
entries in case the list is a loop.

### Taking it from the firmware

**On a real machine the firmware is using the controller first** - that is
how a USB keyboard works in a boot menu - and it must be asked to let go
(4.22.1, 7.1). The Legacy Support capability has two one-bit semaphores in
adjacent bytes: the firmware's at bit 16, the operating system's at bit 24.
The OS sets its own and waits for the firmware to clear its, for no more
than a second. They are in separate bytes so each side can write its own
without rewriting the other's, so the driver writes that one byte and not
the word.

The specification gives the firmware no way to refuse, only to be slow. If
it has not let go after a second the driver says so and carries on.

### Reset

In order (4.2, 5.4.1, 5.4.2):

1. **Wait for Controller Not Ready to clear.** Nothing operational may be
   written before it does.
2. **Halt it** if it is running: clear Run/Stop and wait for Halted. The
   specification allows 16 ms.
3. **Reset it**: set HCRST. Never on a running controller.
4. **Wait for HCRST to clear itself, and Not Ready again.** The controller
   decides when the reset is over; software cannot end it early.

After a reset every operational register, and every port, is back at its
initial state. **A port still reports a device while the controller is
halted** (4.19.2), which is what lets step 1 read ports without starting
anything.

### Rings and TRBs

Work crosses between software and the controller in circular buffers of
16-byte **TRBs** (6.4): four little-endian words, the type in word 3's bits
15:10 and a **cycle bit** in its bit 0. A reader takes TRBs while their cycle
bit matches its own copy, and the first that does not is where the writer has
got to (4.9). A ring ends in a **Link TRB** pointing back to its start with
Toggle Cycle set, so the cycle bit turns over each time round and the last
pass's TRBs stop matching. **Software writes a TRB's last word last**, because
the cycle bit is in it and the other three have to be in place first.

Three kinds, and step 2 uses all three: the **command ring**, software to
controller - No-Op, Enable Slot, Address Device, Evaluate Context; the
**event ring**, controller to software - a command completed, a transfer
completed, a port changed; and a **transfer ring** for each endpoint, here
only the default control endpoint's. A **doorbell** says a ring has new work
(5.6): doorbell 0, target 0, for commands; a device's own doorbell, target 1,
for its control endpoint.

| register | offset | fields used |
| -------- | ------ | ----------- |
| HCSPARAMS2 | 08h | 25:21 and 31:27 scratchpad pages |
| HCCPARAMS1 | 10h | bit 0 64-bit addressing; bit 2 64-byte contexts |
| DBOFF, RTSOFF | 14h, 18h | where the doorbells and runtime registers are |
| USBCMD | op + 00h | bit 2 interrupt enable |
| USBSTS | op + 04h | bit 3 event interrupt |
| PAGESIZE | op + 08h | bit 0: 4K pages |
| CRCR | op + 18h | the command ring, and its cycle bit in bit 0 |
| DCBAAP | op + 30h | the context array |
| CONFIG | op + 38h | 7:0 slots enabled |
| PORTSC *n* | op + 400h + 10h × (*n* − 1) | bit 1 enabled; 4 reset; 9 power; 21 reset changed |
| IMAN, IMOD | rt + 20h, 24h | interrupt pending and enable; moderation |
| ERSTSZ, ERSTBA, ERDP | rt + 28h, 30h, 38h | the event ring |

### The event ring and its interrupt

The event ring is described by a table of segments (6.5), here one of 256
TRBs. **The order of the writes matters**, and QEMU's model shows why: ERSTSZ,
then ERDP, then ERSTBA's low half and **its high half last**, the write that
starts the ring. Software takes events while their cycle bit matches its own,
which starts at 1 and turns over where the segment wraps, and then writes
ERDP with Event Handler Busy set, which lets the controller interrupt again
if more are waiting (5.5.2.3.3).

**Every one of those 64-bit registers is written low half first and high
half second**, because 5.1 says so in as many words: "low Dword-first,
high-Dword second". ERDP was written the other way round from 0.10.54 to 13
September, under a comment saying the low half's write is where the
controller looks - which is QEMU's model and not the specification:
`hcd-xhci.c` clears Busy and raises the interrupt again on the low write,
and only stores the high one. The ThinkPad's controller behaved as one that
takes the register when its high half arrives would (§5, On the ThinkPad).
QEMU cannot show the difference, so `run_x86.py` reads the order out of
QEMU's own trace of the writes (`testing.md` §18.47).

An interrupt needs Interrupter Enable in IMAN **and** INTE in USBCMD (4.17).
After one, USBSTS's EINT is cleared before IMAN's IP (5.4.2). On a PCI
controller it is an MSI or an **MSI-X** message (5.2.8); QEMU's controller
offers only MSI-X, and `hal/pc/pci.c` programs whichever the device has.

### Slots, contexts and an address

**Enable Slot** gives a device a slot ID (4.3.2), with the slot type the port's
Supported Protocol capability declares (Table 7-9): the number is the
controller's own, and software may not assume one. A device's state lives in
a **device context** software provides, found through the Device Context Base
Address Array - DCBAAP points at it, entry *n* is slot *n*'s context, and entry
0 is the scratchpad array when the controller asks for scratchpad pages
(4.20).

**Address Device** takes an **input context** (6.2.5): an input control
context whose add flags say which entries follow - A0 the slot, A1 endpoint 0 -
then the slot context, with the root port in 23:16 and one context entry, and
endpoint 0's, a control endpoint with its packet size by speed and its ring.
Contexts are 32 bytes, or 64 when HCCPARAMS1's CSZ is set. QEMU refuses any
add flags but those two.

**A USB 2 port is reset first** (4.3.1): Port Reset written with Port Power and
nothing else - the change bits are write-1-to-clear and must not be echoed -
and Port Reset Change awaited. After that, and not before, its speed is valid.
A USB 3 port enables itself.

### Asking a device what it is

A **control transfer** (4.11.2.2, 6.4.1.2) is three TRBs: Setup, with the
eight setup bytes inline; Data, pointing at a buffer; Status, which
interrupts on completion. GET_DESCRIPTOR - request type 80h, request 6 - with
value 0100h returns the **device descriptor**: the USB version, the class, the
vendor and product numbers, and which string names the product. A full-speed
device's control packet size is not known until its first eight bytes are
read, and Evaluate Context tells the controller (4.3.4). Strings are UTF-16,
and string 0 lists the languages.

**The descriptors' layout is the USB 2.0 specification's (9.6)**, which is not
in this project's references. The fields read are few and universal; the
product strings are checked against the emulator's own binary, and the vendor
and product numbers have no second source here.

---

## 3. Step 1: controllers up

### The board: `hal/pc/devices.c`

`hal_device_find(HAL_DEV_XHCI, index, out)` walks the USB-class devices on
PCI and counts only those with interface 30h. For the one asked for it:

- **sizes the BAR** (`pci_bar_size` in `pci.c`): all ones written, read
  back, the original restored, with memory decoding off meanwhile so the
  device never answers at an address that is somebody else's. Needed
  because a driver maps a window of a size and the address does not give
  it: extended capabilities can sit tens of kilobytes in;
- **enables it once** (`pci_enable`: memory decoding, bus mastering, and an
  MSI where the machine can) and keeps the answer. `pci_enable` takes an
  MSI vector from a range of four every time it runs, so a second call would
  spend a second vector.

It reports the BAR's address and size, the interrupt, and **`where`**: the
PCI address as bus << 8 | slot << 3 | function, which is what the driver
prints to name a controller. The ARM board has no xHCI, and says so for
every index.

### The kernel: `SYS_DEV_FIND (kind, index, &info)`

It gained **`index`** for the reason above, and `struct dev_info` gained
**`where`** in what was a reserved word, so the structure did not change
size. Past the last device of a kind the answer is `SYS_ERR_NO_DEVICE`.
Kind 2 is `DEV_XHCI`, held equal to the board's `HAL_DEV_XHCI` by a static
assertion as `DEV_PL061_POWER_KEY` already was.

### The driver: `user/drivers/usb/xhci.c`

For controller 0, 1, 2 until there are no more:

1. map the BAR, in pages rounded up from its size;
2. read the version, the port count and the slot count, and **print them**;
3. check the port registers lie inside the window;
4. walk the extended capabilities: take the controller from the firmware
   if there is a Legacy Support capability, and note which ports are USB 2
   and which USB 3;
5. wait for ready, halt, reset, wait for ready again;
6. give the ports half a second - a USB 3 link retrains after a reset - and
   print every port that has a device, with its protocol, and its speed where
   the field holds one: on a USB 3 port.

Then one closing line naming the controllers, with the totals, and **exit**. With no rings there is
nothing to wait for, and no interrupt is claimed: every question in this
step is a register read and every wait is polled and bounded.

A machine with no xHCI controller - the ARM board, and every x86 test boot
that does not ask for one - hears nothing at all: the driver is told there
is none and exits.

**It reports through the console server as a client**, with `say.h`, which
moved out of `powerbutton.c` when this became the second driver to need it.
A driver cannot own the console, because `owns_console` also grants every
key and pointer event on the machine.

### What QEMU cannot show

**The firmware handoff.** QEMU's controller has no Legacy Support
capability, so under emulation the driver prints *has no firmware handoff
to make* and that code never runs. The ThinkPad is where it first runs, and
its line says which of three things happened: the controller was not the
firmware's, it was taken after so many milliseconds, or the firmware had not
let go after a second. It also says if any of the firmware's SMI enables
(USBLEGCTLSTS bits 0, 4, 13, 14, 15; 7.1.2) are still set afterwards.

### On the ThinkPad

0.10.48 ran on the T14 on 12 September, from a stick with a 32 MB disk - a
64 MB one does not boot at all, `thinkpad.md` §6a. The driver's lines, as
photographed:

```
xhci: 00:14.0, version 1.2, 16 ports, 64 slots
xhci: 00:14.0 was not the firmware's; claimed
xhci: 00:14.0 port 3, USB 2: a Full-speed device (speed ID 1)
xhci: 00:14.0 port 4, USB 2: a Full-speed device (speed ID 1)
xhci: 00:14.0 port 7, USB 2: a Full-speed device (speed ID 1)
xhci: 00:14.0 port 10, USB 2: a Full-speed device (speed ID 1)
xhci: 2 controllers, 4 ports with something plugged in
```

What that established:

- **The chipset's controller is at 00:14.0**: xHCI 1.2, sixteen ports.
- **It has a Legacy Support capability**, which QEMU's does not, so the
  handoff code ran for the first time. The firmware no longer held the
  controller when Kosmos asked, and none of its SMI enables were left set.
- **The reset completed**, and four USB 2 ports have something behind them -
  most likely devices built into the laptop, which enumeration will name.
- **There is a second controller**, and none of its lines are on the
  photograph: they came before the shell's banner and scrolled away. The
  closing line names the controllers now, so one photograph is enough.

**And the four speeds were wrong.** Every USB 2 port said "Full-speed", from
a field the specification says is invalid on a USB 2 port until the port is
reset - which this step does not do. The driver now says a USB 2 port's
speed is unknown until then.

### How it is tested

`tools/run_x86.py` boots q35 with two `qemu-xhci` controllers, a USB stick on
the second and a USB keyboard on the first, and checks what the driver
prints: two controllers at different addresses, the stick on the second as a
SuperSpeed device, the keyboard's USB 2 port with its speed unknown, and a
closing line naming both controllers. A boot with no controller must hear
nothing from the driver. `testing.md` §18.32 has the negative controls, all
run and watched fail.

What QEMU printed at step 1 - step 2 resets the keyboard's port and names its
speed after it (§4):

```
xhci: 00:03.0, version 1.0, 8 ports, 64 slots
xhci: 00:03.0 has no firmware handoff to make
xhci: 00:03.0 port 5, USB 2: a device, its speed unknown until the port is reset
xhci: 00:04.0, version 1.0, 8 ports, 64 slots
xhci: 00:04.0 has no firmware handoff to make
xhci: 00:04.0 port 1, USB 3: a SuperSpeed device (speed ID 4)
xhci: 2 controllers (00:03.0, 00:04.0), 2 ports with something plugged in
```

The stick is on port 1 because QEMU numbers its USB 3 ports first
(`hcd-xhci.c`), and QEMU attached it at SuperSpeed - speed ID 4. The keyboard
is on port 5, the first USB 2 port, and its speed is left unsaid: before a
port reset QEMU's field reads High-speed, and the specification says not to
believe that field yet.

---

## 4. Step 2: enumeration

### The kernel: a deadline, a wrapper put right, and MSI-X

- **`SYS_IRQ_WAIT (cap, ticks)`** returns `SYS_NO_INTERRUPT` when the deadline
  passes (0.10.52, `testing.md` §18.35). A driver waiting on an interrupt that
  never comes would otherwise hang and say nothing, and the ThinkPad is where
  that would happen.
- **`kosmos_mem_create` passes the flags argument the kernel reads** - found
  wrong while writing this driver's wrappers (0.10.53, §18.36).
- **MSI-X, in `hal/pc/pci.c`** (0.10.54). QEMU's xHCI controller has no MSI
  capability - measured: its list is MSI-X at 90h and PCI Express at A0h, and
  nothing else - so the controller was left on a PCI line and no interrupt
  reached the driver. The same message MSI uses is written into entry 0 of a
  table in one of the device's BARs. Enable and the mask bits are PCI 6.8.2's,
  which is not in the references; a probe in the kernel then saw every
  interrupt delivered to the driver's claim, and the check below fails when
  MSI-X is not enabled (`testing.md` §18.37).

### The driver

For each controller, after step 1:

1. read the page size, the context size, the scratchpad count and whether it
   addresses 64 bits, and refuse to drive what this does not support, saying
   which;
2. one contiguous region: the context array, the command ring, the event
   segment, the segment table with the scratchpad array, four pages for each
   of eight devices - six since step 3 - and the scratchpad pages;
3. program the slots enabled, DCBAAP, CRCR, the event ring in its order,
   moderation at 1 ms and both interrupt enables; claim the interrupt; Run -
   and print a line saying the context size, the scratchpads, the slots and
   the interrupt;
4. a **No-Op command**, answered on the event ring, and then **the interrupt
   line asked** whether its interrupt came - "by interrupt", or "found by
   looking" when a second passes without one. Asked, because QEMU completes a
   command inside the doorbell write: the answer is on the ring before anybody
   waits, and the first version of this reported no interrupt while one sat
   pending on its line;
5. for every port: its change bits cleared, and if it has a device, a reset
   if it is USB 2 and its speed printed after; Enable Slot; Address Device,
   once more if that fails; the device descriptor and the product string,
   printed as one line;
6. **keep every controller that started, and watch it** - below. One that did
   not start is stopped and reset: the kernel takes the region back when the
   process ends, and a controller still running would go on writing events
   into pages that may be somebody else's by then. With none running, the
   driver exits.

### On the ThinkPad

0.10.54 ran on the T14 on 12 September. Read off the photograph:

- **Both controllers answered the No-Op by interrupt**, on interrupts 21 and
  22: 00:14.0, the chipset's, and 00:0d.0 - most likely the one behind the
  USB-C sockets. It is the first time a real
  chipset's interrupt has reached a process on x86.
- **Both asked for 34 scratchpad pages**, and ran with them - a path QEMU
  never takes. **Both use 32-byte contexts**, so the 64-byte path has still
  run nowhere.
- **Three devices named themselves:** port 1, `04d9:fc38`, "USB Gaming
  Mouse", full-speed - Diego's mouse; port 4, `04f2:b724`, "Integrated
  Camera", class 239; port 3, `06cb:00bd`, class 255 and no product string.
  Ports 3, 4, 7 and 10 are the four step 1 found on 00:14.0.
  06cb is Synaptics, so port 3 is most likely the fingerprint reader; that is
  an inference, not a lookup.
- **Two did not**: port 7, high-speed, and port 10, full-speed, each "no slot
  and address for the device" - which said nothing about which command
  failed, or how. Diego sees three things plugged in, the stick, the mouse
  and the camera, so port 7 is probably the stick Kosmos booted from and
  port 10 something inside the laptop - and on 13 September both named
  themselves, below.

So the driver now says why, tries once more, and stays to watch - the two
sections below.

### Why a device was not named, and a second try

**Every failure now says which step failed and what the controller
answered**: the completion code in its event (6.4.5, Table 6-91), named for
codes 1 to 9 and given as a number beyond them, or "no answer within a
second" when no event came. The form, which the ThinkPad has not yet
printed:

```
xhci: 00:14.0 port 7: Address Device failed: USB Transaction Error (4)
```

**Then once more**, as 4.6.5's notes allow: a failed Address Device leaves
its slot in Default, and software may disable the slot or reset the device
and try again. So the slot is given back, a USB 2 port is reset again, the
driver waits 50 ms, and Enable Slot and Address Device run from the start. A
line says whether that worked. The wait stood for USB 2.0's recovery
interval (9.2.6.3), which was not in the references then, so 50 ms was
chosen well above it as remembered rather than quoted. **Since step 3 the
first attempt waits what USB 2.0 asks** - 10 ms after the reset and 2 ms
after the address (§5) - and the second 50 ms on top of that, so a photograph
still says which of the two a device needed.

**Every slot is given back** - after an unplug, after a first failure, and
after a second, which the first version of the retry forgot: the port
records no slot for a device it could not address, so nothing later would
have disabled it, and the ThinkPad's two failing ports would have held two of
the eight slots from boot. A slot numbered past the ones enabled, which QEMU
hands out and a controller should not (5.4.7), is given back too. Its entry
in the context array goes to 0 once the controller has said it is disabled
(4.6.4, 6.1).

### Plugged in and pulled out

**Diego asked for it on 12 September**: unplug the mouse and see which port
went quiet, so the sockets on the outside of the laptop can be matched to the
port numbers inside it. There were two ways. A `usbscan` command could run
the driver again, but it would need a way to ask init for device authority.
Or the driver could stay up and print changes as they happen. He chose the
second, which is also the driver a mouse needs.

**After the boot scan the driver stays**, with every controller that started.
It waits up to 50 ms for an interrupt - on each controller in turn until
step 3, and on all of them at once since (§5) - then empties the event rings
and reads every port's status. **The ports decide, not the
events.** 4.19.2 promises no agreement between a read of PORTSC and the
events already on the ring, so an event only makes the driver look sooner. A
plug interrupts at once; the 50 ms bounds a controller whose interrupt never
comes.

**A port's change bits are cleared before anything is done about it**,
because a port raises no further change events until every one is clear
(4.19.2). The boot scan clears them too, before it looks at each port, so a
change after that instant belongs to the watch. On a connect change:

- a device recorded on the port has left: a line saying "unplugged" and what
  it was, and its slot given back;
- and if the port holds a device now, it is reset, addressed and named
  exactly as at boot - after USB 2.0's debounce, since step 3.

What QEMU prints, with a keyboard pulled out and put back:

```
xhci: watching for devices plugged in and out
xhci: 00:03.0 port 5: unplugged, 0627:0001 "QEMU USB Keyboard"
xhci: 00:03.0 port 5, USB 2: a High-speed device (speed ID 3), after its reset
xhci: 00:03.0 port 5: 0627:0001, USB 2.0, class 0, "QEMU USB Keyboard"
```

**What it did not do was talk to a device after naming it.** A mouse needs
its configuration set, an interrupt endpoint read, and a way for a process to
move the pointer - which is step 3.

### On the ThinkPad, 13 September

The first boot with the second try and the plug lines, through Kosmos's own
loader. Read off the photographs:

- **Port 7 is the stick Kosmos booted from**, and it needed the second try:
  Address Device had no answer within a second, and the device was addressed
  after a reset and a pause - `abcd:1234`, class 0, its product string `UDisk`
  padded with spaces.
- **Port 10 is `8087:0026`, class 224**, a wireless controller under Intel's
  vendor ID; `thinkpad.md` §0 lists Bluetooth among the machine's USB devices,
  so most likely that. An inference, not a lookup.
- **Five devices named on 00:14.0**, and both controllers by interrupt again.
- **The plug lines on metal**: the mouse pulled out of port 1 and put back,
  twice.

```
[37.501] xhci: 00:14.0 port 1: unplugged, 04d9:fc38 "USB Gaming Mouse"
[44.850] xhci: 00:14.0 port 1, USB 2: a Full-speed device (speed ID 1), after its reset
[44.862] xhci: 00:14.0 port 1: GET_DESCRIPTOR for 8 bytes failed: USB Transaction Error (4)
[44.874] xhci: 00:14.0 port 1: the device did not say what it is
[134.186] xhci: 00:14.0 port 1: unplugged
[150.794] xhci: 00:14.0 port 1, USB 2: a Full-speed device (speed ID 1), after its reset
[151.807] xhci: 00:14.0 port 1: 04d9:fc38, USB 2.0, class 0, "USB Gaming Mouse"
```

**Every change was seen, and a replug is not yet reliable.** The first time the
mouse came back, its first request failed 12 ms after the line saying its port
was reset; the second time those two lines are a second apart, and it was
named. On every boot photographed the same mouse was named on the same port.
The first attempt deliberately has no wait (above), so the likeliest reading is
a device asked before its reset recovery was over - a reading, not a
measurement. USB 2.0 came into the references with the mouse, and step 3
gives every device the intervals it is owed (§5); whether their absence was
the fault is the ThinkPad's to say.

### What QEMU cannot show

- **Scratchpad pages, 64-byte contexts, and a controller that addresses only
  32 bits.** QEMU's asks for no scratchpads (HCSPARAMS2 reads 0Fh), has CSZ
  clear and AC64 set. All three paths are written, and the "runs:" line says
  which apply. The ThinkPad has run the first: both its controllers asked for
  34 pages. Both use 32-byte contexts, so the second has run nowhere.
- **A second attempt at an address.** QEMU addresses every device the first
  time, so the retry, and the slots it gives back, are read and not run. The
  ThinkPad's ports 7 and 10 are where they first run.
- **A SuperSpeed device pulled out.** The check pulls the keyboard, a USB 2
  device, and the stick stays in.
- **A full-speed device's packet size.** QEMU attaches the keyboard at high
  speed and the stick at SuperSpeed, so Evaluate Context never runs.
- **An interrupt that takes time.** QEMU's arrive with the answer; a real
  controller's do not, which is the path `wait_event` waits on.
- **The firmware handoff**, as in step 1.

### How it is tested

`tools/run_x86.py`'s USB check boots q35 with the same two controllers, the
stick on the second and the keyboard on the first, and asks for: both
controllers running with their interrupts claimed; a No-Op answered **by
interrupt** on each - the first MSI-X to reach a process on x86; the
keyboard's port reset and named high-speed after it, and no USB 2 speed named
without a reset; two devices' descriptors and product strings; and the closing
line's two devices.

**What the devices said is compared with QEMU, not with this driver's idea of
it.** A second QEMU with the same devices, never started, is asked `info usb`
over its monitor, and the speeds must match. The product strings must each be
one the QEMU binary carries: `info usb`'s "Product" is QEMU's name for the
device model, and for the stick that is "QEMU USB MSD" while the stick itself
says "QEMU USB HARDDRIVE" - which the first run found. 14 checks,
with four negative controls in `testing.md` §18.37.

**Then a keyboard is pulled out and put back** through QEMU's monitor, on
the port it left, once for every slot its controller enabled - eight - and
each time must bring exactly one unplug line and one named keyboard on that
port. **Eight, because a replug alone cannot catch a driver that keeps its
slots**: QEMU forgets a slot's port when its device leaves, and that driver
passed two rounds. What QEMU keeps is the slot enabled, so the same driver
now runs out on the eighth. 17 checks, with two negative controls in
`testing.md` §18.38.

What QEMU prints:

```
xhci: 00:03.0, version 1.0, 8 ports, 64 slots
xhci: 00:03.0 has no firmware handoff to make
xhci: 00:03.0 runs: contexts of 32 bytes, 0 scratchpad pages, 8 slots enabled, interrupt 20
xhci: 00:03.0 answered a No-Op command on its event ring, by interrupt
xhci: 00:03.0 port 5, USB 2: a High-speed device (speed ID 3), after its reset
xhci: 00:03.0 port 5: 0627:0001, USB 2.0, class 0, "QEMU USB Keyboard"
xhci: 00:04.0, version 1.0, 8 ports, 64 slots
xhci: 00:04.0 has no firmware handoff to make
xhci: 00:04.0 runs: contexts of 32 bytes, 0 scratchpad pages, 8 slots enabled, interrupt 21
xhci: 00:04.0 answered a No-Op command on its event ring, by interrupt
xhci: 00:04.0 port 1, USB 3: a SuperSpeed device (speed ID 4)
xhci: 00:04.0 port 1: 46f4:0001, USB 3.0, class 0, "QEMU USB HARDDRIVE"
xhci: 2 controllers (00:03.0, 00:04.0), 2 ports with something plugged in, 2 devices named
```

---

## 5. Step 3: a mouse

**Diego's ThinkPad has a TrackPoint and a USB mouse, and the mouse did
nothing on the desktop.** On 13 September his call was the mouse before bulk
transfers: "yes / lets make the mouse work". It is the first time the driver
talks to a device after naming it, and the first time anything goes round a
ring.

### The pointer: relative devices add

The window manager asks one question, `hal_pointer_poll`, and a PC had one
answer to it: a virtio tablet under QEMU, or the TrackPoint on the i8042's
auxiliary port. `hal.h` said pointing devices are not merged, because a
position has one source and a second would be a second opinion to choose
between.

**That is true of a tablet, and not of a mouse.** A tablet says where it is;
a TrackPoint and a mouse say how far they moved, and two of those are only
more movement. So the position, its range and its speed moved out of
`i8042.c` into the board, `hal/pc/pointer.c`, and every relative device adds
into it:

- **each source holds its own buttons**, and the pointer reports them
  together, so a TrackPoint packet with nothing held cannot release a button
  the mouse is holding;
- **down is positive**, USB's way round - HID 1.11 5.9 has a report's values
  increase "from far to near" - and the i8042 turns PS/2's count over before
  calling in;
- **the speed is one number for both**, `pointer` at the prompt, which is a
  follow-up in `roadmap.md`.

**A driver in a process reaches it through `SYS_POINTER_MOVE (dx, dy,
buttons)`**, and the kernel the board through `hal_pointer_move`, which a
board whose pointer is a tablet refuses. The call is gated on device
authority, because a process able to move the pointer and press its buttons
can click anything on the screen; it clamps each count to fifteen bits; and
it wakes whoever is asleep waiting for input, which the i8042's interrupt
does for its own packets in the trap handler. `syscall.h` has why a report
is a call and not a shared region - the question `CLAUDE.md`'s rule about
streams asks. **And when that process ends** - killed, faulted, or gone
between a press and its release - the kernel reports no movement and no
buttons for it (`process_exit`), so a button it held comes up. The window
manager did not change.

### The intervals a device is owed

USB 2.0 came into the references with the mouse, and with it three waits the
driver had never given:

| interval | USB 2.0 | when |
| -------- | ------- | ---- |
| 100 ms | 7.1.7.3, TATTDB | after a device is plugged in, before its reset; a disconnect starts it again |
| 10 ms | 7.1.7.5, 9.2.6.2, TRSTRCY | after a port's reset, before the first request |
| 2 ms | 9.2.6.3 | after SET_ADDRESS - which Address Device sends, and whose timing xHCI 4.6.5 leaves to software - before a request to the new address |

**The debounce is only for a plug**: a device found at boot has been in its
socket since before the firmware ran. A connection that drops during the
interval starts it again, five times at most, and each drop's change is
cleared so the watch does not see it twice. The mouse's failed replug on the
ThinkPad (§4) came 12 ms after its reset with none of these given; whether
that was the fault is the ThinkPad's to say.

### Choosing a mouse

Once a device has said what it is, **its configuration is asked for** - nine
bytes for the total, then all of it - and walked by
`user/drivers/usb/usb_decode.c`. That file has no hardware and no system calls in
it, so a host test can hand it what QEMU never sends: a length of zero, a
descriptor past the end, a total longer than what arrived. The walk steps by
each descriptor's own length (USB 2.0 9.5) and refuses one that does not add
up.

**One kind is taken: a HID boot mouse** - interface class 3, subclass 1,
protocol 2 (HID 1.11 4.1 to 4.3) - at alternate setting 0, with an interrupt
IN endpoint. Its HID descriptor, between the interface and the endpoint
(7.1), gives the length of its Report descriptor (6.2.1), which is kept. Any
other HID interface is said, with its subclass and protocol, and left alone. A SuperSpeed mouse is said and not read: its
endpoint's largest payload an interval comes from a companion descriptor this
does not walk (xHCI 4.14.2).

Then **the controller before the device**, the order xHCI 4.3.5 gives,
because a SET_CONFIGURATION after a Configure Endpoint that failed is
undefined:

1. **Configure Endpoint** (4.6.6), with an input context that adds the slot
   and the endpoint and drops nothing; the slot's Context Entries raised to
   the endpoint's index (6.2.2.2); and the endpoint as 4.8.2.4 describes an
   interrupt IN one - three errors allowed, its packet and extra
   transactions, its interval, its ring with the cycle bit at 1, its largest
   payload an interval, and an average TRB length that is its one request's
   (Tables 6-8 and 6-9). **The interval is translated** (6.2.3.6, Table
   6-12): a full- or low-speed device gives milliseconds, rounded down to a
   power of two in 125 µs steps, and a high-speed one gives the power
   already, plus one.
2. **SET_CONFIGURATION** (USB 2.0 9.4.7), a request with no data stage: in
   xHCI a Setup stage of transfer type 0 and a Status stage that is IN
   (Table 4-7).
3. **Its Report descriptor**, asked of the interface - GET_DESCRIPTOR with
   request type 10000001, type 0x22 in wValue and the interface in wIndex
   (HID 1.11 7.1.1) - printed a byte at a time, and laid out by
   `usb_decode_mouse_report` (below).
4. **SET_PROTOCOL** (HID 1.11 7.2.6): the report protocol when the descriptor
   lays out relative X and Y in a report that fits one packet, and the boot
   protocol otherwise, with a line saying why. The host sets it either way
   rather than assume. **SET_IDLE is not sent**: a boot mouse need not
   support it (Appendix G), and a mouse's idle rate starts at infinity - a
   report only when something changes (7.2.4).

### Its Report descriptor, because a boot mouse need not honour the boot protocol

**This used to ask for the boot protocol and read every report as B.2 lays
one out**: a byte of buttons, a byte of X, a byte of Y. That is what a boot
mouse is required to send once asked, and it is what QEMU's sends. **The
ThinkPad's 04d9:fc38 "USB Gaming Mouse" took the request without an error
and kept sending its own reports**: moved right, the arrow went down; left,
up; up and down, nothing; and it never left the middle of the screen
sideways. Its first report said `buttons 0, moved 0,-1`. A byte 0 of zero is
no Report ID (6.2.2.7 reserves 0), so the second byte must be something that
is zero while the mouse moves - the upper eight of sixteen buttons being the
likeliest - with X third and Y fourth. Linux, Windows and macOS never meet
this, because they never use the boot protocol: they read the Report
descriptor and do what it says.

So does `usb_decode_mouse_report` now, and it is the whole of the change:

- **Items** (6.2.2.2): a prefix of tag, type and size, then 0, 1, 2 or 4
  bytes, low byte first. A long item (6.2.2.3) is stepped over.
- **Globals** (6.2.2.7) hold until changed - Usage Page, Logical Minimum,
  Report Size, Report Count, Report ID - and Push and Pop keep four of them.
  **Locals** (6.2.2.8) - Usage, Usage Minimum and Maximum - end at the next
  Main item, and a usage of one or two bytes takes the page in force at that
  Main item; a four-byte one carries its own.
- **An Input item** (6.2.2.4) adds Report Size bits Report Count times. A
  constant or an array one is stepped over; a variable one takes its usages a
  field at a time, the last going on to any fields past them. X and Y are
  Generic Desktop 0x30 and 0x31 and a button is the Button page, 0x09 - the
  values E.10 encodes them with - and a field is signed when its Logical
  Minimum is negative (5.8).
- **Report IDs**: once one appears every report starts with its ID, so
  offsets are kept for each ID, and the mouse is the first report with both
  X and Y. A report under another ID is skipped when it arrives; a
  keyboard's volume keys are read from an interface of their own (9d).
- **Refused rather than guessed**: an item running past the end, a Pop with
  nothing pushed or a Push too deep, ID 0, a report over 65535 bits, and X or
  Y that is absolute - a tablet, which the pointer takes from no driver - or
  wider than 32 bits.

Buttons 1 to 3 go to the pointer in the boot report's order - primary,
secondary, tertiary - and a field is read least significant bit first, bit 0
of byte 0 upwards (5.8).

### Reading reports

**One request on the ring at a time**: a Normal TRB over the mouse's report
page, as long as its packet, that interrupts when it completes and when a
report comes back short (6.4.1.1), and the doorbell with the endpoint's
context index as its target. A Transfer Event says how many bytes did not
arrive (Table 6-38), and a report is read by its descriptor's layout - after
its Report ID, when it has one - or, for a mouse read as a boot mouse, as B.2
lays it out: the buttons, then X and Y as signed bytes. The movement and the
buttons go to the pointer when there is something new in them, and the next
request goes on the ring whatever there was. The first report is said.

- **A report that arrives while the driver waits for a command or a control
  transfer is kept, not passed over.** Passed over, its mouse would have no
  request on its ring and would never send another. There are never more
  kept than there are mice, since each has one request out.
- **A mouse pulled out stops being read before its slot goes, and a button it
  was holding is let go** - or the desktop would drag until something else
  pressed and released that button. QEMU sends no release for a device it
  deletes, which is the case the check makes.
- **A report that failed stops the mouse**, with a line. Its endpoint is
  halted (4.10.2.1, 4.10.2.3), and bringing it back is a Reset Endpoint, a
  CLEAR_FEATURE and a new dequeue pointer - none of which QEMU's mouse can be
  made to need, so none of which is written. Plugged in again, it is read
  again. `roadmap.md` has it.
- **The ring goes round.** A ring is 255 requests and a Link back to its
  start (§2), and the mouse is the first thing to reach the Link - two seconds
  after it starts moving - so the check sends past two rounds before it
  clicks.

### Waiting on every controller at once

**The watch waited on each controller in turn, 50 ms apiece**, which a plug
can afford and a mouse cannot: a mouse on the second of the ThinkPad's two
controllers would have its reports sit behind the first's wait and reach the
pointer in bursts. The kernel gained `SYS_IRQ_WAIT_ANY` for it
(`drivers.md` §4), and the watch waits on every running controller's
interrupt at once, then looks at all of them; since step 5c the same wait
can take an endpoint too (§7). A controller whose
interrupt could not be claimed is looked at when the wait's deadline comes
round.

**Found while testing it: under `opt/kosmos/irq=pic`, QEMU's two controllers
share line 11.** The second's claim is refused, its line says "not claimed,
so polled", and the shared line wakes the driver for both - so on the 8259s
the wait on two lines never runs. That is a machine on the legacy path. The
ThinkPad's ACPI describes an I/O APIC, its controllers each have an MSI of
their own (§4), and the check boots the same way.

What QEMU prints, with the mouse on the second controller - its Report
descriptor byte for byte the one in `hw/usb/dev-hid.c`, and the layout read
from it - moved, clicked, held and pulled out, and plugged back in at full
speed:

```
xhci: 00:02.0 runs: contexts of 32 bytes, 0 scratchpad pages, 8 slots enabled, interrupt 20
xhci: 00:03.0 runs: contexts of 32 bytes, 0 scratchpad pages, 8 slots enabled, interrupt 21
xhci: 00:03.0 port 5, USB 2: a High-speed device (speed ID 3), after its reset
xhci: 00:03.0 port 5: 0627:0001, USB 2.0, class 0, "QEMU USB Mouse"
xhci: 00:03.0 port 5: its Report descriptor, 52 bytes: 05 01 09 02 a1 01 09 01 a1 00 05 09 19 01 29 05 15 00 25 01 95 05 75 01 81 02 95 01 75 03 81 01
xhci: 00:03.0 port 5:   from byte 32: 05 01 09 30 09 31 09 38 15 81 25 7f 75 08 95 03 81 06 c0 c0
xhci: 00:03.0 port 5: a mouse, read from endpoint 1, up to 4 bytes every 8 ms
xhci: 00:03.0 port 5: its reports, by its descriptor: 5 buttons from bit 0, X from bit 8 in 8, Y from bit 16 in 8, no report ID
xhci: 2 controllers (00:02.0, 00:03.0), 1 port with something plugged in, 1 device named
xhci: watching for devices plugged in and out
xhci: 00:03.0 port 5: the mouse's first report: buttons 0, moved 3,-2
wm: button down at 965,537 raw=1
wm: button up at 965,537 raw=0
wm: button down at 965,537 raw=1
xhci: 00:03.0 port 5: unplugged, 0627:0001 "QEMU USB Mouse", after 4 reports
wm: button up at 965,537 raw=0
xhci: 00:03.0 port 5, USB 2: a Full-speed device (speed ID 1), after its reset
xhci: 00:03.0 port 5: 0627:0001, USB 2.0, class 0, "QEMU USB Mouse"
xhci: 00:03.0 port 5: its Report descriptor, 52 bytes: 05 01 09 02 a1 01 09 01 a1 00 05 09 19 01 29 05 15 00 25 01 95 05 75 01 81 02 95 01 75 03 81 01
xhci: 00:03.0 port 5:   from byte 32: 05 01 09 30 09 31 09 38 15 81 25 7f 75 08 95 03 81 06 c0 c0
xhci: 00:03.0 port 5: a mouse, read from endpoint 1, up to 4 bytes every 8 ms
xhci: 00:03.0 port 5: its reports, by its descriptor: 5 buttons from bit 0, X from bit 8 in 8, Y from bit 16 in 8, no report ID
```

The last `button up` is the driver letting go: nothing released the button
in QEMU.

### A plug does not hold a mouse

**Naming a device held every mouse until it was done.** The driver has one
thread, and a plug's waits were that thread's: USB 2.0's debounce, the port's
reset and its recovery, and one command or control transfer at a time, each
waiting on its own controller's interrupt and keeping any report that came
meanwhile to read afterwards. A mouse's next request goes on its ring only
when its report is read, so it sent nothing until the plug was done - on
either controller. In QEMU's trace, with the mouse moved every 10 ms and a
keyboard plugged in, the longest gap between two of the mouse's requests
went from 12 ms to 107 with the keyboard on the mouse's own controller and 104
on the other: the debounce, since QEMU answers everything else at once. On
the ThinkPad, the stick that dropped off its bus on 14 September took 2.3
seconds to be named again.

**So every one of those waits reads mice** (`wait_serving`): it waits on
every running controller's interrupt, reads each mouse's report as it comes,
and answers the waiter only with an event that is not one. The same trace
gave 12.5 ms and 11.4. What it does not do is attach or detach: a port that
changes meanwhile keeps its change bits for the watch, so nothing re-enters.

**It is not enumeration rewritten as steps**, which is what `roadmap.md` had
proposed: the sequence stays a sequence, and a failure is still said where it
happened. Two consequences are worth writing down. **The deadline is the
counter's** (`counter_hz`, from `sysinfo`), because a wait counted in wakes
would let a mouse's thousand interrupts a second use up a command's second;
and **the kept reports are gone**, since nothing waits without reading them.

### What QEMU cannot show

- **A full-speed mouse whose endpoint 0 is bigger than 8 bytes.** QEMU's
  mouse attaches at full speed when asked to (`usb_version=1`), and the check
  plugs it back in that way, so turning milliseconds into an interval runs
  here; but its endpoint 0 is 8 bytes, so Evaluate Context has still run
  nowhere.
- **A mouse that keeps sending its own reports after SET_PROTOCOL(boot)**,
  which the ThinkPad's does. QEMU's honours the request and its report is
  its boot report, so the clicks and movements here pass whichever way it is
  read: the line naming the layout is what says the descriptor was read, and
  `test_usbdecode.c` has the layouts QEMU cannot send.
- **A mouse that refuses SET_PROTOCOL**, or GET_DESCRIPTOR for its Report
  descriptor. QEMU's answers both; the line would name the step and the code,
  and a STALL on endpoint 0 is not recovered from (`roadmap.md`).
- **A halted endpoint**, above.
- **Contacts that bounce.** QEMU's plug is one clean change, so the debounce
  is always a single interval.
- **A thousand reports a second**, which a gaming mouse may send.
- **A command or a transfer that takes time.** QEMU answers at once, so the
  check measures what a plug's debounce cost a mouse and nothing else a plug
  waits for. The commands wait through the same `wait_serving`, and the
  ThinkPad's 2.3 seconds are what they can cost.
- **A controller that takes a 64-bit register when its high half arrives.**
  QEMU acts on ERDP's low half, so a driver writing the halves in the wrong
  order works perfectly here; the order is read out of QEMU's trace instead
  (§2).

### How it is tested

- **`tools/test_usbdecode.c`, 56 checks** on the host: QEMU's mouse as its
  device model declares it, HID 1.11 Appendix E's keyboard and mouse (the
  mouse behind the keyboard, and not the keyboard's endpoint, nor its Report
  descriptor's length), a stick, and every length a device can get wrong -
  each of which must end the walk. **And Report descriptors**: E.10's and
  QEMU's, a sixteen-button layout made to match what the ThinkPad's mouse
  did, Report IDs beside a consumer control and behind a keyboard, a Usage
  Page given after its usages, signedness from the Logical Minimum, and the
  descriptors to refuse (`testing.md` §18.46).
- **The suite, on both boards**: `irq: a wait on two lines takes whichever
  has one`, and `input: a driver's movement adds to the pointer` - which on
  the ARM board is the refusal, since its pointer is a tablet.
- **`tools/run_x86.py`'s `usb_mouse`**, 22 checks, on q35 with two
  controllers and QEMU's mouse on the second: the driver reads it there, by
  the layout its Report descriptor gives, on two interrupts; 640 movements a little over 10 ms apart, and at least four
  in five come back as reports of their own - QEMU folds a movement into the
  one before while that is unread, so a driver reading late reads fewer - and
  more than two rounds of a ring; then a click on the Deskbar's button opens
  its menu, through USB alone; a button held as the mouse is pulled out comes
  up, and the line it leaves counts no more than one report in ten found by
  looking rather than brought by the controller's interrupt; and a full-speed
  mouse plugged back in is read every 8 ms, from its first report. **And a
  keyboard plugged in while it moves**, into the other controller and then
  into its own: each named, and no gap over 50 ms between two of the mouse's
  requests in the second and a half after, read out of QEMU's trace.

The controls, each watched fail, are in `testing.md` §18.43, §18.46, §18.47
and §18.53.

### On the ThinkPad

**0.10.62, 13 September**: the driver named Diego's mouse - `04d9:fc38, USB
2.0, class 0, "USB Gaming Mouse"`, full speed, on `00:14.0` port 1 - and read
it, `a boot mouse, read from endpoint 1, up to 8 bytes every 1 ms`, first
report `buttons 0, moved 0,-1`. **With its axes wrong**: sideways moved the
arrow up and down, and up and down did nothing - the boot protocol asked for
and not given, above. The TrackPoint and the touchpad, through the board's
merge, worked "great".

**The Report descriptor version, `a543f20`, 13 September**, with the mouse in
port 7 at boot and moved to port 1 after 25 minutes. Its descriptor, 67
bytes, lays out sixteen buttons in two bytes, then X and Y in sixteen bits
each from -32767 to 32767, a wheel and a horizontal pan - eight bytes, no
Report ID - and the driver read it so:

```
[1507.858] xhci: 00:14.0 port 1, USB 2: a Full-speed device (speed ID 1), after its reset
[1509.874] xhci: 00:14.0 port 1: 04d9:fc38, USB 2.0, class 0, "USB Gaming Mouse"
[1511.881] xhci: 00:14.0 port 1: its Report descriptor, 67 bytes: 05 01 09 02 a1 01 09 01 a1 00 05 09 19 01 29 10 15 00 25 01 75 01 95 10 81 02 05 01 09 30 09 31
[1511.893] xhci: 00:14.0 port 1:   from byte 32: 16 01 80 26 ff 7f 75 10 95 02 81 06 09 38 15 81 25 7f 75 08 95 01 81 06 05 0c 0a 38 02 95 01 81
[1511.893] xhci: 00:14.0 port 1:   from byte 64: 06 c0 c0
[1512.900] xhci: 00:14.0 port 1: a mouse, read from endpoint 1, up to 8 bytes every 1 ms
[1512.913] xhci: 00:14.0 port 1: its reports, by its descriptor: 16 buttons from bit 0, X from bit 16 in 16, Y from bit 32 in 16, no report ID
[1513.177] xhci: 00:14.0 port 1: the mouse's first report: buttons 0, moved 207,-391
```

**The axes were right, and the mouse was not.** Diego: "really jumpy and
slow. the trackpad is perfectly smooth though", and then "the mouse feels
like the kernel is reading the mouse coordinates in intervals of 20ms". The
same log says why, three ways:

- **882 reports in 25 minutes** on port 7, for clicks, drags and a Deskbar
  menu - the clicks with no `i8042` line beside them, which the i8042 prints
  for its first twenty button changes - from a mouse that sends one a
  millisecond while it moves.
- **Each step of naming it took a second, or two**: 1507.858 its reset,
  1509.874 named, 1511.881 its Report descriptor, 1512.900 read - and 43.327
  to 44.335 on port 7. A second is the driver's deadline for an answer that
  comes by interrupt; when it passes, the driver looks at the ring and finds
  the answer there.
- **Its first reports moved hundreds of counts** at once, `-446,102` and
  `207,-391`: movement kept in the mouse because nobody had asked for it.

So the answers were on the ring and their interrupts did not come, and a
mouse's reports would be read only when the watch's 50 ms deadline came
round. **The reading is the ERDP order** (§2): the driver wrote the high half
first, and a controller that takes the register when its high half arrives
clears Event Handler Busy one write late - so once events were taken, Busy
stayed set and no interrupt came for the next ones. It fits every line
above, and the No-Op answered by interrupt on 0.10.54 too, which came while
Busy was still clear.

**Ruled out under QEMU first**, with scratch copies of the mouse check:
plain MSI, as that machine has, rather than QEMU's MSI-X (`msix=off,msi=on`),
and one, four and eight processors - every run passed, and those that
printed the count read 658 to 668 reports for 640 movements. And the four
MSI vectors do not run out on the stick's boot: its disk is in memory, so
the NVMe driver does not start, and audio and the two controllers take at
most three.

**The fix writes ERDP low half first**, and the line when a mouse leaves
counts the reports found by looking rather than brought by their
controller's interrupt, so the next photograph says whether the reading was
right: naming steps in milliseconds, and almost no report found by looking.

**And it was right.** The stick built from the fix booted the ThinkPad on the
morning of 14 September, and Diego: "Mouse works perfectly now!" - the mouse,
the touchpad and the TrackPoint together. Its `log xhci`, with the mouse
pulled out 201 seconds into the boot:

- **13736 reports, 0 found by looking**: every one brought by the
  controller's interrupt, where the build before read 882 in 25 minutes.
- **Each step of naming it milliseconds apart**: 4.670 its reset, 4.686
  named, 4.698 its Report descriptor, 4.709 read.
- **Its last report failed as it left** - `USB Transaction Error (4)` twelve
  milliseconds before the unplug line - which is a request that was out when
  the device went, not a failure while it was there.

---

## 6. Step 4: bulk transfers

**Bytes each way on a stick's two bulk endpoints**, and a stick to prove it
with: nothing on a stick's bulk endpoints means anything except Bulk-Only
Transport, so the smallest real exchange is one command carried by it. Diego's
word, on 14 September, once a plug stopped holding the mouse: "then start bulk
transfers".

### What a stick declares

**A configuration walked for a stick as well as a mouse** (`usb_decode.c`): an
interface of class 08h, subclass 06h and protocol 50h - mass storage, SCSI
transparent, Bulk-Only (Bulk-Only 1.0 Table 4.5; the Mass Storage Overview 1.4,
Tables 1 and 2) - at alternate setting 0, with a bulk IN and a bulk OUT
endpoint (4.4). At SuperSpeed each endpoint is followed by a SuperSpeed
Endpoint Companion, whose `bMaxBurst` is the burst the controller is told;
its layout is the one xHCI 1.2 gives its own Debug Capability (Table 7-37).
A mouse is still taken first, then a stick, and mass storage that is neither
is said: USB Attached SCSI, another subclass, an interface short of an
endpoint, or a burst past fifteen.

### The endpoints

**One Configure Endpoint for both** (4.8.2.3): bulk OUT at context index twice
its number and bulk IN at one more (4.5.1), Bulk Out and Bulk In from Table
6-9, three errors allowed, the packet and the burst, no streams, and an
Average TRB Length of three kilobytes, which 4.14.1 gives as a reasonable
first value for a bulk endpoint. Then SET_CONFIGURATION, in the order a mouse
takes. The two rings are the device's pages 4 and 5 - a mouse's ring and
reports otherwise - and what is sent and received goes in the device's buffer
page, which enumeration has finished with.

**A transfer is one Normal TRB** (6.4.1.1): its length, interrupt on
completion and on a short IN, the endpoint's doorbell, and the Transfer Event
for that TRB, which says how much was left. It waits through `wait_serving`,
so a stick answering slowly holds no mouse.

### INQUIRY, through Bulk-Only Transport

**A 31-byte wrapper out, 36 bytes in, and a 13-byte status in** (Bulk-Only 1.0
5.1 to 5.3): the wrapper with its signature, a tag, the length expected, the
direction, LUN 0, and INQUIRY's six bytes - operation code 12h and an
allocation length of 36 (SPC, as Seagate's reference gives it, Table 58). The
status is held to what 6.3 asks of a host: thirteen bytes, its signature, the
same tag, a residue no larger than asked for. And the standard data's first
36 bytes say what the stick is: the device type in byte 0, then vendor,
product and revision (Table 59).

What QEMU's stick makes the driver say, at SuperSpeed on the second
controller:

```
xhci: 00:04.0 port 1, USB 3: a SuperSpeed device (speed ID 4)
xhci: 00:04.0 port 1: 46f4:0001, USB 3.0, class 0, "QEMU USB HARDDRIVE"
xhci: 00:04.0 port 1: a stick: SCSI over Bulk-Only, bulk IN endpoint 1 and OUT endpoint 2, up to 1024 bytes a packet in bursts of 16
xhci: 00:04.0 port 1: the stick says it is "QEMU" "QEMU HARDDISK", revision "2.5+", device type 0
```

"QEMU", "QEMU HARDDISK" and the revision come from `hw/scsi/scsi-disk.c`, and
the endpoints from `hw/usb/dev-storage.c`.

### What is not done yet

- **Recovery.** A stall on either bulk endpoint, or a status that is not
  valid, is what Bulk-Only 1.0 answers with a Reset Recovery - the class
  reset, then CLEAR_FEATURE on both endpoints (5.3.4). The driver says which
  step failed and leaves the stick; `roadmap.md` has it.
- **LUN 0 only.** Get Max LUN is not asked, because a stick with one unit may
  stall it (3.2) and a stall on endpoint 0 is not recovered from either.
- **No streams**, which Bulk-Only does not use; USB Attached SCSI does.

### What QEMU cannot show

- **A stick that stalls, is slow, or answers wrongly.** QEMU's answers every
  command at once and well.
- **A stick at high speed on a real controller**: here it is SuperSpeed, on a
  USB 3 port, and the decoder's high-speed case is its host test.

### How it is tested

- **`tools/test_usbdecode.c`**, 71 checks, 15 of them new: a high-speed stick,
  QEMU's SuperSpeed one with its companions, bursts given to the right
  endpoint and one past fifteen refused, OUT before IN, USB Attached SCSI,
  subclass 00h, alternate setting 1, an interrupt endpoint, endpoint 0, two
  INs, a packet size of 0, a keyboard with a stick behind it, a mouse with a
  stick behind it, and a hub's interface.
- **`tools/run_x86.py`'s `usb`**, 15 checks, 2 of them new: the stick's
  endpoints as QEMU declares them, and INQUIRY answered through them as QEMU's
  disk answers it. Controls in `testing.md` §18.54.

---

## 7. Step 5: mass storage

**The stick Kosmos booted from, mounted as its disk**, in six parts that each
end in something visible. `roadmap.md` has the list, and `README.md` the five
calls Diego approved under it on 14 September. This section grows a part at a
time.

### 5a: the stick's size, and its first blocks

**Ready, how big, and two blocks read.** After INQUIRY the driver asks TEST
UNIT READY until the stick is ready, READ CAPACITY (10) for its size, and READ
(10) for block 1 and for the last block, and asks of each whether it holds a
GUID partition table's header. A stick made by `mkusb_image.py` holds one at
each end, and that table is what a disk server will find Kosmos's partition
by.

**Laid out and read in `storage_decode.c`**, with no hardware in it: the
command and status wrappers, the command blocks, READ CAPACITY's answer, sense
data and a GPT header. The driver's `inquire` became `transact`, which carries
any command: its wrapper out, its data in - copied out of the buffer page
before the status comes back through the same page - and the status held to
6.3, valid first and then meaningful. A status of 01h is not the transport
failing. It is the stick saying the command did, and REQUEST SENSE says why.

**TEST UNIT READY, and why it may fail at first.** A device reports a unit
attention after a reset, and the driver has just reset the stick's port; a
real stick may also say NOT READY while it wakes. So a failure is asked why
with REQUEST SENSE, which also clears what it reports (Seagate's REQUEST SENSE,
3.37), a stick that says NOT READY is given 250 ms, and the command is tried up
to eight times. What the stick said is printed, first and last. Sense data is
read in both formats: fixed, which is what is asked for, and descriptor, which
a device may send anyway (Tables 27 and 28).

**READ CAPACITY (10)** answers the last block's address and the block's size,
big-endian (Table 120). FFFFFFFFh means more blocks than it can count - about
2 TB - which READ CAPACITY (16) would answer, and nothing here asks it yet.
**READ (10)** takes a 32-bit address and a 16-bit count (Table 97). One block
at a time for now, through the 4 KB buffer page, so a block larger than a page
is said and not read; the 256 KB transfer buffer is 5d's.

**A GPT header** is held to its signature, a header size from 92 bytes to the
block's, its CRC-32 over that size with its own field taken as zero, and MyLBA
equal to the block it was read from - so a backup read from the wrong block
does not pass. Those are the UEFI specification's checks as `mkusb_image.py`
already writes to them, for sticks OVMF and the ThinkPad's firmware both
boot; a copy of the specification was not downloaded for this.

What QEMU's stick makes the driver say:

```
xhci: 00:04.0 port 1: the stick says it is "QEMU" "QEMU HARDDISK", revision "2.5+", device type 0
xhci: 00:04.0 port 1: the stick holds 32768 blocks of 512 bytes, 16 MB
xhci: 00:04.0 port 1: block 1 holds a GUID partition table's header, and block 32767 its backup
```

QEMU's stick passes the first TEST UNIT READY, so the line saying what a stick
answered does not appear here. On the ThinkPad it may.

### What QEMU cannot show

- **A stick that is not ready, or reports a unit attention.** The sense paths
  are `test_storagedecode`'s.
- **Blocks of 4096 bytes, and a stick past 2 TB.**
- **A stick that stalls a command it does not support**, which is 5b.

### How it is tested

- **`tools/test_storagedecode.c`**, 48 checks: INQUIRY's wrapper byte for byte
  as Table 5.1 lays it out, one with no data, one for LUN 3, and the lengths a
  wrapper has no room for; each command block; statuses that pass, fail, end
  in a phase error with any residue, are twelve bytes, carry the wrong
  signature or tag, a residue past the length or a status of 03h; QEMU's
  capacity for 16 MB, 4096-byte blocks, a count past 32 bits, FFFFFFFFh, seven
  bytes and a block of no bytes; sense in fixed format as QEMU sends it and
  for a unit attention, with VALID set, deferred, short and with an additional
  length that stops short, and in descriptor format; the sense keys' names;
  CRC-32's check value, and carried across two calls; and GPT headers written
  by Python's `zlib`, at their own block and the wrong one, changed by a bit,
  sized to the whole block, 91 bytes, larger than the block, with a lowercase
  signature, and empty.
- **`tools/run_x86.py`'s `usb`**, 17 checks, 2 of them new: its stick is laid
  out by `mkusb_image.write_gpt` as a real one is, and the driver has to say it
  holds 32768 blocks of 512 bytes and find the header at block 1 and its
  backup at block 32767. Controls in `testing.md` §18.56.

### 5b: Reset Recovery

**A command that goes wrong is recovered from, and sent again once.** What
Bulk-Only 1.0 asks of a host after a stall, a status that is not valid, or a
phase error (6.4 to 6.6) - and done here after a transfer that never answered
as well, because the other choice is a stick left in the middle of a
command: the class reset to the stick's interface (3.1), then the halt
cleared on bulk IN and then on bulk OUT (5.3.4).

**Clearing a halt has two halves.** The stick's is CLEAR_FEATURE with
ENDPOINT_HALT, to the endpoint's address (USB 2.0 9.4.1, Table 9-6). The
controller's is xHCI's "reset a pipe" (4.6.8), which puts that request in the
middle: Reset Endpoint, which takes a Halted endpoint to Stopped; the
CLEAR_FEATURE; then Set TR Dequeue Pointer (4.6.10), which moves the
controller past the TRB that stalled to where the next one will go, with the
cycle bit it will carry. Without that last command a doorbell tries the
stalled transfer again. The endpoint that did not halt - usually the other
one - refuses Reset Endpoint with a Context State Error and is stopped with
Stop Endpoint instead (4.6.9), so both are Stopped before their dequeue
pointers move.

**Then the command once more**; a second failure is said, and the stick left.
One stall is a line in the log rather than a stick unused. A command the stick
answers with a failed status is not sent again, because that is the stick
working: REQUEST SENSE says why, now after any command rather than only TEST
UNIT READY.

**A fault on request, because QEMU has none.** QEMU's stick stalls nothing a
driver sends it well, and nothing in QEMU makes it misbehave; a wrapper with
the wrong signature it stalls at once (`hw/usb/dev-storage.c`). So a machine
started with `opt/kosmos/stickfault=signature` sends each stick's first
wrapper with its signature's first byte turned over, and the driver says so
on a line of its own, so a log with that stall in it also says why. It is
the one fault this driver makes when asked (`README.md`).

What QEMU's stick makes the driver say, started that way:

```
xhci: 00:04.0 port 1: its first command goes out with a wrong signature, as opt/kosmos/stickfault asks
xhci: 00:04.0 port 1: the INQUIRY's command failed: Stall Error (6), so the stick is reset
xhci: 00:04.0 port 1: the stick is reset, and the INQUIRY sent again
xhci: 00:04.0 port 1: the stick says it is "QEMU" "QEMU HARDDISK", revision "2.5+", device type 0
xhci: 00:04.0 port 1: the stick holds 32768 blocks of 512 bytes, 16 MB
xhci: 00:04.0 port 1: block 1 holds a GUID partition table's header, and block 32767 its backup
```

### What QEMU cannot show

- **The stick's half.** QEMU's stick answers CLEAR_FEATURE and does nothing
  with it, and its class reset only returns it to waiting for a wrapper -
  which after a bad signature it already is (`dev-storage.c`). What QEMU
  shows is the controller's half; whether a real stick's halt is cleared,
  only a real stick can say.
- **A stall on endpoint 0**, which the class reset or a CLEAR_FEATURE could
  meet. Endpoint 0 is still not recovered (`roadmap.md`).
- **A command the stick fails, in a permanent check.** QEMU's stick fails
  nothing this driver sends it; the line that says why is shown by a control
  in `testing.md` §18.57, and the sense it reads is `test_storagedecode`'s.

### How it is tested

- **`tools/run_x86.py`'s `usb`**, 19 checks, 2 of them new: started with
  `opt/kosmos/stickfault=signature`, the driver has to say it spoiled the
  first wrapper, meet the stall with Reset Recovery, and send INQUIRY again -
  so the checks before them, INQUIRY's answer, the size and both GPT headers,
  all pass on a stick that was recovered. `usb_hotplug` and `usb_mouse` run
  without the fault. Controls in `testing.md` §18.57.

### 5c: one wait for interrupts and callers

**The first of the five calls** (`README.md`): a driver with clients of its
own waits for them on the same wait as its interrupt lines. The xHCI driver
is one thread, waiting on every controller's interrupt so that no mouse
waits behind anything; a request from a disk server, from 5d on, has to reach
that same thread without it looking at its endpoint between interrupts -
which on an idle machine would make every block wait out a nap.

**`SYS_IRQ_WAIT_ANY` takes endpoints**, as its fourth argument and - since
storage at full speed - its fifth, each -1 for none. A caller queued on the
first answers `IRQ_WAIT_CALLER` and on the second `IRQ_WAIT_CALLER + 1`, never
a line's place in the array, and the driver collects the message with a
receive that does not block. **A line with an interrupt is answered before a
caller**, and the caller on the next wait, at once - so a stream of requests
cannot hold off a mouse.

**Two locks, and no wake lost between them** (`kernel/irq.c`). The endpoint
belongs to `ipc.c`, under its own lock, and the lines to `irq.c`, under
theirs. Each round takes the endpoint's lock and then the lines', looks at
both, and records the thread as the lines' waiter and the endpoint's watcher
with both held. It then lets the endpoint's go - into the masked state,
since the lines' is still held - and blocks releasing the lines'. A caller
wakes a watcher only under the lines' lock (`irq_wake_watcher`), so its wake
waits until the thread is blocked: a bare `thread_wake` does nothing to a
thread that has not blocked yet, and there it would be lost. Nothing takes
the two locks in the other order.

`ipc.c` exports four small things for it and for nothing else: an endpoint
locked by a capability, whether a caller is queued on it, and a watcher
recorded or taken off, each under that lock. The driver passes -1 on both of
its waits until 5d gives it an endpoint.

### How it is tested

- **The guest suite, on both boards**: `irq: a wait on lines and an endpoint
  takes a caller too`. With an interrupt pending and a caller queued, the
  line comes first and the caller at once on the next wait; a caller ten
  ticks into a two-second wait ends it long before its deadline, with the
  wait off both lines; and an interrupt ending another leaves it no longer
  the endpoint's watcher, so a second thread's watch is not refused.
  Controls in `testing.md` §18.58.
- **The USB checks**, `usb_mouse` among them, on the driver's new call.

### 5d: the block protocol, served by the driver

**A program reads a stick's blocks through the driver**, and `sticks` is the
program: each stick's size and names, then its GUID partition table - the
header at block 1, held to the block it says it is at, and the entries it
points to - all asked of the driver through `/Devices/blocks`.

**The shape is `blockproto.h`**, declared as `audioproto.h` is: a 24-byte
request - operation, unit, first block, count, handle - and a 48-byte reply -
error, block size, blocks, count moved, handle, and the vendor and product
INQUIRY answered. Info, open, read and close; a write is refused. The driver
answers a request of any other length with `BLOCK_ERR_BAD_OP`, and
`/Kosmos/Libraries/blocks.lua` writes the layout a second time in Lua and asserts its
sizes when it loads, so a disagreement is loud.

**Control by message, data by shared memory** (the fifth call, `README.md`).
A client creates a region and hands it over once, with `BLOCK_OP_OPEN`; the
driver maps it and answers a handle whose low byte is its place and whose
other bits a generation, so a handle kept past its close, or guessed, names
nothing. A read goes to the stick through the stick's own transfer buffer - a
run the controller reaches - and is copied from there into the client's
region; a client's pages are never the controller's to write. Eight opens at
once. Every command's data now comes through that buffer, INQUIRY's
included, and every status through the device's page, so neither is written
over the other.

**One read moves at most 124 KB**, and the proposal was wrong to promise 512
sectors a command: a read is one Normal TRB, whose length is seventeen bits -
at most 131,071 bytes (xHCI 1.2 6.4.1.1). 124 KB is the largest whole number
of pages under that, and so of 512- and 4096-byte blocks; each stick's buffer
is 128 KB. Chaining TRBs would lift it, when a measurement says it matters.

**Checked before the stick is asked anything**: a unit that is ready, a handle
that names an open region, a count from one to what one read can move, and a
last block no further than the stick's - so a block past the end is refused
by the driver, by name, rather than failed by the stick. A read that goes
wrong at the stick goes through Reset Recovery and is sent again (5b), and
one the stick fails says why (`say_why_failed`).

**A unit is the number a stick is given as it becomes ready** - the next never
given out, and never given to another stick. That is 5e's correction: here it
was the Nth stick ready, counting controllers and then slots, which is a
position rather than a name (5e, below). A stick becomes a unit once its
size is known, keeps its own copy of its device from its first command -
`attach` holds the device in a variable of its own, and Reset Recovery
during a client's read goes on that device's endpoint 0 ring - and gives its
buffer back when it is unplugged.

**How it is wired.** init makes the endpoint and hands it to the driver as its
second capability; the driver waits for callers on the same wait as its
interrupts (5c) and serves every request waiting after each wake. The shell
is given it too and mounts it as `/Devices/blocks`, and so does every program it
starts, as `/Devices/audio` is. **Read only, and mounted for everybody for that
reason**: writing is given to one process, the disk server, on 5e's second
endpoint (`README.md`). A driver that finds no controller stays, and answers every
request with "no stick at that unit", as the audio and network servers answer
on a machine with no card: the endpoint is in every program's capability
list, and a destroyed one has the kernel refuse every spawn - which
`run_headless.py` caught the first time the driver ended by destroying it.

What `sticks` prints under QEMU, for the stick `mkusb_image.write_gpt` lays
out:

```
kosmos> sticks
unit 0: 32768 blocks of 512 bytes, "QEMU" "QEMU HARDDISK"
  partition 1: "KOSMOS", blocks 34 to 32734, type C12A7328-F81F-11D2-BA4B-00A0C93EC93B
```

### 5e: `/Home` on a stick's Kosmos partition, read and written

**A machine started with `opt/kosmos/home=usb` keeps `/Home` on a USB stick**:
the first partition of Kosmos's own type,
`8A9DC8A8-83CF-4F7F-962B-43157A68F14A`, on the first stick that has one.
Without the option nothing changes - the disk server's disk is the kernel's,
as it was - so every boot that exists keeps its one path, and this is a
second beside it. From 5f a stick names its own partition instead of `usb`.

**`kfs.lua` does not change, and cannot tell.** It reaches blocks through
`sys.disk`, `sys.disk_read` and `sys.disk_write` and nothing else, and `sys`
is a plain table - so the disk server replaces those three in its own process
with ones over the partition, as `tools/kfs.lua` replaces them with a file on
the Mac. A block number has the partition's first block added to it, and one
outside the partition is refused before the driver is asked.

**Found through `/Devices/blocks`, written through an endpoint of its own.** The
disk server walks the units, reads each 512-byte stick's GPT header at block 1
and the entries it points to, and takes the first entry of the Kosmos type. A
server cannot tell its callers apart - it knows which endpoint a message came
in on and nothing else - so the right to write is a second endpoint: init makes
it and gives it to the driver and the disk server, and to nobody else. The
driver answers a write or a flush there, and refuses both on `/Devices/blocks`.

**One wait, both endpoints.** The driver's wait watches the write endpoint
and `/Devices/blocks` together, and a caller on either wakes it at once; after
every wake it answers the write endpoint and then `/Devices/blocks`.

**It watched one, and that cost 17 requests a second.** `SYS_IRQ_WAIT_ANY`
took a single endpoint in 5c, and the write endpoint had it: the disk server
was the busy client, and `sticks` reads a handful of blocks when somebody types
it, so a read on `/Devices/blocks` waiting for the watch's next deadline, 50 ms,
looked affordable. Disk Benchmark reads `/Devices/blocks` continuously, and on the
ThinkPad `diskbench usb 0` gave 2.1 MB/s and 17 IOPS - 58 ms a request. QEMU
gave the same 17 on a stick whose `/Home` read at 938, and that is what said
the stick was not the cost. The disk server's search for its partition asks
`/Devices/blocks` too, four or five requests a look, and every one of them waited
the same way.

So the wait takes a second endpoint (`kernel/irq.c`): both locked in the order
of where they are, lower first - nothing else in the kernel holds two
endpoints' locks - one endpoint named twice refused, and a caller on the first
answering `IRQ_WAIT_CALLER`, on the second `IRQ_WAIT_CALLER + 1`. **Two
endpoints rather than one for both**, because a server knows which endpoint a
message came in on and nothing else, so the right to write stays an endpoint of
its own. Under QEMU the same stick's blocks then read at 759 MB/s and 9765 IOPS
(`testing.md` §18.71) - numbers that say the wait is gone, not how fast a stick
is.

A driver with no controller has nothing to wait on but `/Devices/blocks`, and
nothing is left waiting on the write endpoint there: the disk server asks it
only once a stick with its partition has been found, which on such a machine
never happens.

**Not there yet is not blank, and it is waited for.** The disk server starts
before the driver has named any stick, and init does not wait for the driver -
on the ThinkPad naming a stick takes seconds. The shell, meanwhile, decides
where `/Home` is from one read of `/Home/.super` as it builds its namespace: a
filesystem, or memory for the life of the machine. So the first time the disk
server looks for its partition and does not find it, it keeps looking, a
tenth of a second apart, for at least twenty seconds, and after that each
request looks once. Until the partition is found the disk answers nothing, so
nothing is formatted: a stick not named yet must never read as a blank disk.
Once found, a blank partition is formatted the first time it is asked for, as
a blank disk always was.

**A commit the stick has kept.** kfs's journal promises one instant: once the
journal's header block says COMMITTED, the transaction survives a power cut.
A stick with a write cache can acknowledge a write it has not kept, so after
any write that begins with the journal's magic - the header marked committed,
and the header cleared again - the disk server asks for `BLOCK_OP_FLUSH`:
SYNCHRONIZE CACHE (10), operation 35h, with block 0 and a count of 0 meaning
every block, and IMMED clear so the status comes once the cache is written
(Seagate's *SCSI Commands Reference Manual*, rev. J, 3.51). Two flushes a
transaction, and none for the blocks between, which the journal covers.

**Said through `diskinfo`, because the disk server cannot print.** It owns no
console, and the kernel refuses a write from a process that does not -
`run_disk.py` says the same of its format line. So where `/Home` is, why a
stick's cache is not written out, and what finding the stick took come back in
`sys.disk()`'s answer and through `/Home/.super`; and the driver, which can
print, says a stick's first flush that it kept, because nothing else shows one
was ever sent:

```
kosmos> save notes.txt kept on a stick
xhci: 00:04.0 port 1: the stick wrote out its cache when asked, by SYNCHRONIZE CACHE (10)
saved notes.txt: 15 bytes, 1 extent(s)
kosmos> diskinfo
disk: 28639 sectors of 512 bytes, 13 MB
  on the Kosmos partition on USB unit 0, blocks 4096 to 32734
filesystem: version 1, 3579 blocks of 4096 bytes
```

**A stick that does not do SYNCHRONIZE CACHE is told once.** The ThinkPad's
Kingston answers every one with ILLEGAL REQUEST, 20h/00h - INVALID COMMAND
OPERATION CODE - and the driver asked it twice a commit, each time with a
REQUEST SENSE after it and a line on the screen. A command block that never
changes gets the same answer every time, so `scsi_not_supported` - ILLEGAL
REQUEST with 20h/00h, or 24h/00h, INVALID FIELD IN CDB - marks the stick, the
driver says so once, and every later flush is answered `BLOCK_ERR_NO_FLUSH`
without a transfer. **The disk server still asks every time**: one memory of
the answer, in the driver that owns the stick. A second memory in the disk
server was tried first and hid the driver's - it stopped asking after the first
refusal, so the driver was never asked twice, and the check passed with the
driver's memory taken out. QEMU's stick does every flush, so to see this under
QEMU blkdebug fails the image's flushes with EINVAL, which QEMU's SCSI disk
answers as 24h/00h:

```
xhci: 00:04.0 port 1: the stick does not do SYNCHRONIZE CACHE (10), so it is not asked again: ILLEGAL REQUEST (24h/00h)
saved a.txt: 3 bytes, 1 extent(s)
saved b.txt: 3 bytes, 1 extent(s)
saved c.txt: 5 bytes, 1 extent(s)
kosmos> diskinfo
disk: 28639 sectors of 512 bytes, 13 MB
  on the Kosmos partition on USB unit 0, blocks 4096 to 32734
  found at 1.36 s, by look 1; the first look was at 0.10 s
  its cache: not written out when asked, so a commit is only as safe as the stick (the stick does not do SYNCHRONIZE CACHE)
```

Before, the same stick printed `the SYNCHRONIZE CACHE (10), which the stick
failed: ILLEGAL REQUEST (24h/00h)` twice for every save.

**What finding the stick took.** On the ThinkPad the driver had the Kingston
ready at 4.963 s and the prompt came at 22, and the disk server may spend up
to twenty seconds looking without a word to anyone. So it counts every look,
the step each look that found nothing stopped at - no stick named yet, a stick
with no GPT, no Kosmos partition, and the rest - and the counter at the first
look and at the one that found it. `diskinfo` says them in the log's own
seconds: the kernel hands out the counter's reading at the log's zero as
`sys.info().log_origin`, so they read beside the driver's stamped lines in
`log`. A stick plugged in five seconds after the driver started watching:

```
kosmos> diskinfo
disk: 28639 sectors of 512 bytes, 13 MB
  on the Kosmos partition on USB unit 0, blocks 4096 to 32734
  found at 6.52 s, by look 47; the first look was at 0.10 s
    46 look(s) before it found no stick named yet
```

**The log's zero is the moment the kernel first knew the counter's rate**,
not power-on and not necessarily the kernel's first line: lines before it are
stamped from the scheduler tick, which has not started, so they read `0.000`.
Under QEMU on x86 the rate is measured rather than stated, and a first look at
0.10 s says that happened shortly before init first asked for `/Home`.

**And a diagnosis off the stick, on the Mac.** A photograph of the screen
was the only way anything reached this Mac from the ThinkPad. `diagnose`
writes the build, the machine as `sys.info()` has it, the device server's
nodes, `/Home/.super` and `/Home/.device`, `/Home`, the sticks, the processes
and the whole log to `/Home/diagnose.txt`, the log last so that a file cut
short shows it; `log save` writes the log alone to `/Home/log.txt`. Both go
through pages (`fs.write_from`), since the log is a quarter of a megabyte and
a message is two kilobytes. Then, with the stick in the Mac:

```
make stick-log                          # /Home/diagnose.txt -> build/stick-diagnose.txt
make stick-log FILE=/Home/log.txt       # what `log save` wrote
```

`tools/sticklog.sh` offers only external physical drives, as `mkusb.sh` does,
and `tools/sticklog.py` reads the stick's GPT as the disk server does - the
header at block 1, the first entry of Kosmos's type - and copies that
partition out through the raw device, as root because macOS lets nobody else
read a whole disk. **Nothing opens the stick for writing.** `kfs.lua get` takes
the file from the copy, which is the filesystem code the machine itself runs.

Three names in `/Devices` are not read by `diagnose`, because they are other
servers mounted there: `/Devices/audio` and `/Devices/blocks` speak their own
protocols, and a read of `/Devices/console` is a line somebody types - which the
first version found by waiting at the prompt for one and writing nothing.

**A unit is a name, and 5d's was not.** In 5d a unit was the Nth stick ready,
counting controllers and then slots. The disk server keeps the unit it found
its partition on, so a stick plugged into an earlier controller would have
made itself unit 0, moved `/Home`'s stick to 1, and taken `/Home`'s next
requests. It was found by reading 5d's own paragraph on units, before any
stick was written, and `usb_second_stick` is the check. Now a stick is given
the next number never given out as it becomes ready and keeps it until it
leaves; `BLOCK_OP_INFO` answers how many have been given, so `sticks` and the
disk server walk up to it and step over the gaps. A stick that leaves takes
`/Home` with it until the machine starts again, rather than another stick's
blocks being written.

### 5f: a stick whose `/Home` is a partition of its own

**`make MEGA=1 x86-usb-image USB_HOME=partition`** writes the stick's kfs disk
into a second partition, of Kosmos's type, right after the EFI system
partition, rather than as `\boot\disk.img` inside it; and it puts
`opt/kosmos/home=` and that partition's unique GUID on the kernel's command
line, in `\boot\kosmos.cmdline`. Kosmos starts with no disk in memory, and the
disk server opens the partition through the USB driver as `/Home`, on the
stick the machine started from. Without `USB_HOME` nothing changes: the stick
is the layout that has booted (`boot.md` §1).

**The stick names its partition, and the loader passes the name on.** The
call was that the loader passes the partition's unique ID (`README.md`), and
there were two ways to do it: the loader finds the Kosmos partition on the
disk it started from, through the firmware's Block I/O and the GPT; or the
image builder writes the GUID into the words the loader already passes. This
is the second, for two reasons. The loader does not change at all, on the
machine where the loader is what has failed (`boot.md` §3). And the GUID is
written in the same moment as the partition it names, so a stick names its
own. What it gives up: a loader that searched could not name a partition on
another disk, where this one passes on whatever the stick says - which the
disk server holds to the partition's type as well as its GUID.

**One partition, by name.** `opt/kosmos/home` takes `usb`, or a GUID in either
case; given a GUID, the disk server takes only the Kosmos partition that has
it, and waits for it once as it waits for any (5e), so a second Kosmos stick
plugged in beside the one the machine started from is never taken for it.

**The kernel's command line is longer than any the loader passes.** The
loader passes up to 384 characters - a stick's words first, then 117 of its
own `kosmos-boot/...` words - and the kernel kept 255. So long `KOSMOS_ARGS`
lost the loader's words from the end without a sign, and would have lost the
partition's name with them. It keeps 511 now.

**The partition is compared, and not checked.** The loader holds the kernel,
and a `\boot\disk.img`, to the build's page sums; nothing holds the partition
to anything before Kosmos mounts it, because the loader never reads it. What
`mkusb.sh`'s read-back compares is every sector of it, and `stickcheck.py`
names that partition when one differs, rather than calling it the backup GPT.

### What is not done yet, and what QEMU cannot show

- **A client that ends without closing** keeps its open slot, and the region's
  address in the driver, for the life of the driver. Nothing tells a server
  that a client has gone.
- **A handle's generation** is checked and nothing here presents a stale one;
  **the endpoint on the wait** is what makes a request prompt, and the check
  does not time one - a request left off the wait still waits at most 50 ms,
  and passes (`testing.md` §18.59).
- **A stick's blocks on the ThinkPad were read on 14 September**, from the
  Kingston DataTraveler Exodia 128 GB it booted from (`b8c6f10`, `boot.md`):
  `0951:1666` at SuperSpeed on `00:14.0` port 14, in bursts of 4 where QEMU's
  stick bursts 16, 242155520 blocks of 512 bytes, the GPT's header at block 1,
  and `sticks` reading its partition through `/Devices/blocks`. Its last block
  holds **no backup** table, which is the image rather than the stick:
  `mkusb_image.py` writes the backup where the image ends, 475202 blocks in,
  and the firmware boots it anyway. **And written**: the `c70d9df` stick, whose
  `/Home` is its own partition (5f), booted there with no disk in memory, and
  a file saved to `/Home` read back.
- **A stick that leaves while `/Home` is on it.** The disk server's requests
  are refused as no stick at that unit, and `/Home` stays gone until the
  machine starts again: a stick put back is a new unit. The journal is what
  covers a write in flight. QEMU can pull a stick (`device_del`), and no check
  does it yet.
- **A stick that never comes**: with `opt/kosmos/home=usb` and no Kosmos
  partition anywhere, the machine waits twenty seconds for `/Home` and then
  keeps it in memory.
- **What a flush buys** is not visible under QEMU, whose stick writes straight
  to a file: the check sees the driver say one was sent and kept, not a power
  cut survived.
- **Why that stick's desktop came 20 seconds late on the ThinkPad**, with its
  bar and windows appearing only once the pointer moved. Not the USB driver
  held back by init: under QEMU it starts at 0.126 s with `opt/kosmos/home`
  and without it. The ThinkPad's own timestamps are what is needed.
- **Two sticks written from one image** carry the same partition GUID, and the
  disk server takes the lower unit of the two.

### How it is tested

- **`tools/run_x86.py`'s `usb_blocks`**, 4 checks: `sticks` at the prompt says
  unit 0 is 32768 blocks of 512 bytes, "QEMU" "QEMU HARDDISK", through
  `/Devices/blocks`; it reads the partition `write_gpt` wrote, "KOSMOS", blocks 34
  to 32734, an EFI system partition; a two-line program written to `/Temporary`
  and run by its file reads one block past the last and is refused as past the
  last; and another sends a write and a flush there, each refused as read only
  (5e). `usb`, `usb_hotplug` and `usb_mouse` pass with every command's data
  going through the transfer buffer. Controls in `testing.md` §18.59.
- **`usb_home`**, 4 checks (5e): a stick with an EFI partition and a blank
  Kosmos partition, booted twice with `opt/kosmos/home=usb`. `diskinfo` says on
  both boots that the disk is 28639 sectors, on the Kosmos partition, blocks
  4096 to 32734; the first boot formats it and saves a file; the driver says the
  stick kept the save's flush; and the second boot - a machine that has never
  seen the stick - reads the file back.
- **`usb_second_stick`**, 4 checks (5e): `/Home` on a stick on the second
  controller and a file saved; then a stick with a partition of its own plugged
  into the first controller through QEMU's monitor, read by the driver, and a
  second file saved. Not one of the new stick's blocks differs from what it
  held; both files are in `/Home`; and `sticks` shows `/Home`'s stick as unit 0
  and the new one as unit 1.
- **`usb_home_late`**, 3 checks (5e): the machine started with
  `opt/kosmos/home=usb` and no stick in, and the stick plugged in five seconds
  after the driver says it is watching. The driver reads it and a prompt comes;
  `diskinfo` says `/Home` is the Kosmos partition; and a file saved there has
  extents on a disk. Controls in `testing.md` §18.60.
- **`usb_home_named`**, 3 checks (5f): two sticks with a Kosmos partition each,
  and `opt/kosmos/home` naming the second's GUID in small letters. `/Home` is
  that stick's partition, on unit 1; a file saved there has extents; and the
  other stick's blocks are unchanged.
- **`cmdline_long`**, 1 check (5f): a word at the end of a 335-character
  command line reaches `sys.boot`.
- **`tools/run_uefi.py`'s home stick**, 4 checks (5f): the stick `mkusb_image.py
  --home` makes, booted through OVMF with no screen. The loader hands over no
  disk and a kernel that is the build's; `sys.boot` gives the partition's GUID
  from the stick's command line; `diskinfo` says `/Home` is that partition; and
  a file saved there has extents. `test_stickcheck.py` asks about the same
  stick: itself, and a byte of its partition changed, named as `/Home`'s
  partition. Controls in `testing.md` §18.61.

---

## 8. Step 6: drives

**Every drive shown and named, and other machines' filesystems read, read
only.** `drives.html` is the design; the table at the top has the six pieces
and their order.

### 6a: what a FAT volume's bytes mean

**`user/servers/fat_decode.c` reads FAT16 and FAT32, and nothing on the
machine uses it yet.** It is what the drive server stands on from 6b, and it is
a file of its own for `storage_decode.c`'s reason: no hardware and no system
calls, so the host can ask it anything. Every rule in it is Microsoft's, from
the FAT32 File System Specification, version 1.03, with the section named
beside it. It writes nothing.

- **A boot sector is held to what one must be before anything in it is
  trusted**: 0x55 0xAA at byte 510, a jump at byte 0, 512 to 4096 bytes a
  sector, a power of two sectors a cluster, clusters of 64 KB at most, a
  reserved sector, a FAT, a sector count, a data region after the FATs, a
  table long enough for every cluster, and for FAT32 FAT16's fields empty, a
  root cluster the volume has, and version 0.0 - drivers "must check this
  field and not mount the volume" otherwise.
- **The kind is the count of clusters and nothing else**: under 4,085 is FAT12,
  under 65,525 FAT16, and the rest FAT32 - "when it says <, it does not mean
  <=". The name in the boot sector decides nothing. FAT12 is named and
  refused.
- **A table entry says where a file goes next**: two bytes on FAT16,
  twenty-eight bits of four on FAT32, whose top four are reserved and ignored.
  The end of a chain, a free cluster, the bad cluster mark and a number the
  volume does not have are told apart, so a damaged chain is reported rather
  than followed.
- **A directory, an entry at a time**: 0x00 ends it, 0xE5 is a free entry, and
  0x05 is a live one whose name begins with the character 0xE5. A long name is
  gathered from its pieces, each carrying its ordinal and the short name's
  checksum, and counts only when every piece came in order for that short
  entry; otherwise they are orphans and the short name is shown, as the
  specification says. UTF-16 comes out as UTF-8.
- **Short names in the case they were saved in.** `hello.txt` is stored as
  `HELLO   TXT`, and Windows NT keeps the lower case in two bits of
  `DIR_NTRes` - 0x08 for the name, 0x10 for the extension. The specification
  calls that byte reserved; mtools writes the bits, and its `hello.txt` came
  back `HELLO.TXT` until they were read.
- **A name is found as FAT finds it, without regard to case**, and a search
  matches the long name or the short one. ASCII letters only: an accented
  letter is compared exactly. A short name's bytes outside ASCII are shown as
  `_`, because which code page wrote them is not recorded - the specification's
  own rule for a character that cannot be translated.

**`tools/fatls.c`** is the same file walking a volume in an image on the Mac:
every directory and file, with its size, a hash of its bytes and how many runs
of clusters it is in, or one path found in whatever case it is typed.

**What mtools showed that the specification did not.** FAT32 keeps a hint of
where to look for a free cluster (`FSI_Nxt_Free`), and mtools follows it: a
file deleted from the middle leaves a hole the next file never goes into. The
test sets the hint back to cluster 2, which is where the specification says a
driver with no hint begins, so a file really does land in two runs. A reader
never needs the hint; a writer will.

### 6c: a volume remembered by its own identity

**A shortcut in Tracker's Places has to find its volume again after the
drive has been unplugged**, and nothing `/Drives` said could do that. A
volume's *name* depends on the order drives arrived - `PHOTOS` can come back
as `PHOTOS 2` - and a *unit* is worse: `xhci.c` hands one out with
`units_named++`, "the next never given out", so the very same stick replugged
into the very same port is a new unit. The roadmap had said shortcuts would key
on unit and partition, and `drivesproto.h` called those "the stable handle";
both were written before anybody read how a unit is numbered.

**So each volume now carries an identity read off the volume itself**, in a
field of `struct drives_volume` that the four bytes of `reserved` and sixteen
new ones make room for - 120 bytes where it was 104. Eight of them still fit in
the reply's 1024 bytes of data, so the reply is the size it was, and a
`_Static_assert` now holds both facts rather than a comment.

- **A FAT volume's serial number, `BS_VolID`**, at byte 39 on FAT16 and byte 67
  on FAT32, beside the label and under the same `BS_BootSig` 0x29 that says
  the label is there. Without that signature the four bytes are not a serial,
  and a volume is not remembered by whatever happens to be in them. It wins
  over anything else, because it belongs to the filesystem.
- **A GPT partition's unique GUID**, bytes 16 to 31 of its entry, for anything
  with no serial of its own - a kfs volume on a stick. It is the same GUID the
  stick's command line already names `/Home`'s partition by.
- **Nothing**, for a volume on an MBR drive whose filesystem carries no serial.

The namespace hands it to Lua as text that says what it is -
`fat:1A2B-3C4D`, the serial as Windows' `vol` prints it, or `gpt:` and the
GUID in its usual form - because a shortcut stores it, and a stored value has
to read as itself without the reader knowing `drivesproto.h`. A GUID's first
three fields are little-endian on disk and its last two are not.

**This is what Finder's Favorites and Windows' Quick Access key on**, and why
neither is a mount: the drive itself never changes.

### 6e: the Drives app

`drives.lua`, as `drives.html` drew it, over `drivelist.lua`: the USB
driver's units with what each says it is, the drive server's volumes on
each, and the machine's own disk. It shows and does not change: Format...
and New partition... are there and greyed. What it cannot say yet it says it
cannot - a stick's partition table and the partitions no filesystem claims
need a question the drive server does not answer yet, and the internal
disk's partitions are the kernel's and not read.

### What is not done yet

- **6b is built, as far as naming volumes goes** (16 September). A drive
  server in C owns the whole `/Drives` prefix - one server, not a mount per
  volume, because a volume plugged in later could never be given a mount in a
  namespace that already exists. It walks every unit, reads whichever
  partition table the drive has, identifies FAT16, FAT32 and kfs, names each
  volume (`Untitled` for no label, `PHOTOS 2` for a repeat) and measures free
  space. Whether a volume's sector count fits its partition is checked there,
  since only the caller knows the partition.

  **What it did not do at first was open one.** A FAT volume's contents
  answered `DRIVES_ERR_UNREADABLE` until the directory walk was written; it
  is read now (`walk_next` in `drives.c`). A kfs volume is still listed and
  not opened, and the reason changed: this said kfs's reader was
  `user/lib/kfs.lua`, and the format has been C since 29 September
  (`user/servers/kfs.c`, which this server already uses to read a kfs
  volume's superblock and free space). What is left is that the volume
  Kosmos started from is already open as `/Home`, through the disk server,
  and opening a second Kosmos volume here - a stick with Kosmos on it, say -
  is a piece of work of its own that nothing has asked for yet.
- **exFAT is 6f, built on 28 November** (`exfat_decode.c`, `testing.md`
  18.1046): its volume is a `struct fat_volume` of kind FAT_EX, so the table
  is read as FAT32's with all 32 bits; its entry sets, NoFatChain, sizes
  past four gigabytes, ValidDataLength, its label and its allocation bitmap
  are its own. FAT12 is refused, short names are not read through a code
  page, exFAT's up-case table is not read, and nothing is written.

### How it is tested

`tools/test_fatdecode.c` builds its bytes from the specification: 78 checks
on each field a boot sector is held to, a volume's serial at the offset
each kind keeps it, both type boundaries a cluster either
side, the table entries of both kinds, and long names in order, out of order,
orphaned and in UTF-16 surrogates. That cannot catch a field read at the wrong
offset, since the test would write it at the same wrong offset - so
`tools/test_fat.py` has **mtools**, somebody else's reading of the format, make
FAT16 and FAT32 volumes with no partition table and inside an MBR partition,
fill them with files, and `fatls` read every one back: 24 checks. Controls in
`testing.md` §18.62.

---

## 9. Game controllers

**Agreed with Diego on 19 September** (`roadmap.md` 4c): Xbox 360 and Xbox
One pads, "which are the most common", and his 8BitDo SN30 Pro USB - which
is an Xbox 360 pad in its X-input mode, and on this Mac says so:
**045E:028E, "Controller"**, Microsoft's own identity.

### 9a: an Xbox 360 pad is not HID

Its gamepad interface is class FFh, subclass 5Dh, protocol 01h - Microsoft's
own - with an interrupt IN endpoint, 81h, and an OUT, 01h, for its lights
and rumble. Between the interface and its endpoints is a 17-byte descriptor
of type 21h, which is HID's number and not HID's descriptor. Its other
interfaces (5Dh/03h a headset, 5Dh/02h, FDh/13h a security handshake) are
not the pad. It needs no Report descriptor and no protocol set: configured,
it sends its 20-byte report - type 00h, length 14h, the buttons in bytes 2
and 3, the triggers in 4 and 5, the sticks in 6 to 13 (`pad_decode.h`).

`usb_decode_config` finds the interface and its IN; `use_device` gives the
endpoint a ring and configures the device as it does a mouse's, and
`take_report` hands each report to `pad_report` rather than `read_report`.

### 9b: its buttons are keys

**A pad's buttons reach a program the way a key does**, not through a
device of their own. The driver turns a report into what programs see down
- the buttons, each trigger past half-way, the left stick as the D-pad past
half-way and let go only inside three eighths - and each change goes to the
kernel with `SYS_KEY_PUSH`, a key a driver presses as `SYS_POINTER_MOVE` is
a mouse a driver moves. The board queues it beside its keyboard's
(`hal_key_push`, `hal/keys.c`), the console server collects it with the
rest, and the window manager gives it to the focused window as a `rawkey`.
The codes are evdev's gamepad ones, which name a button by where it sits:
`BTN_SOUTH` (130h) is the bottom face button whoever made the pad, and the
D-pad is 220h to 223h.

So **focus decides who has the pad**, as it decides who has the keyboard,
and nothing new had to be built for that. What this cannot carry is an
analogue value - how far the stick is pushed - rumble, or two players; each
of those wants a state block per pad, shared, and is later. What a driver
held down when it ended is let go by the kernel, as a mouse's buttons are.

The Super Nintendo, Doom and Quake map the codes in their key tables.

### What is not done yet, and what QEMU cannot show

- **Xbox One and Series pads** - FFh/47h/D0h, and a start-up packet before
  the pad sends anything.
- **The Xbox 360 wireless receiver**, whose four pads' reports come wrapped.
- **QEMU has no game controller.** `tools/usbhost.sh` hands one of the
  Mac's to QEMU through libusb - and **macOS has its own Xbox 360 driver**
  (`com.apple.gamecontroller.driver.XboxGamepad`), which holds the pad, so
  it runs under `sudo`. Without root, the pad refuses SET_CONFIGURATION.

### How it is tested

- `test_paddecode`, on the host: each of the fifteen buttons by itself, the
  sticks and triggers signed and little-endian, the stick as the D-pad with
  its hysteresis, the triggers as buttons, and reports that are not input.
- `test_usbdecode`: an Xbox 360 configuration, its interface 0 byte for byte
  from a published dump - found, and a headset's interface and a pad with no
  IN not taken for one.
- The kernel suite, both boards: a driver's keys come out of
  `hal_key_event` in order, a full queue refuses, and `hal_key_release_all`
  lets go of what is still down.
- The real pad, under QEMU on the Mac through `tools/usbhost.sh`, run as
  root: on 19 September Diego's SN30 Pro gave every button, down and up, as
  the key its place names.

### 9c: a keyboard

**Diego's ThinkCentre M700 has no PS/2 port** (`roadmap.md` 5zd-b), so the
USB keyboard plugged into it is the machine's only one - and this driver
read it as *a mouse*:

```
xhci: 00:14.0 port 4: 05ac:0220, USB 1.1, class 0, "USB Keyboard"
xhci: 00:14.0 port 4: a mouse, read from endpoint 2, up to 8 bytes every 32 ms
xhci: 00:14.0 port 4: read as a boot mouse, because its Report descriptor lays out no relative X and Y
```

It walked past the boot keyboard interface looking for something it knew,
found the Apple keyboard's *second* HID interface - the one carrying its
media and system keys - and settled on that. A machine with a pointer and no
keys.

**A boot keyboard is the same shape as a boot mouse**: HID class 3, subclass
1 (boot), protocol 1, with an interrupt IN endpoint. What is different is
that there is nothing to work out: the boot protocol's report is eight fixed
bytes - a byte of modifier bits, a reserved byte and six usages in no
particular order (HID 1.11 B.1) - which is what the firmware types on and
what every keyboard offers. No Report descriptor is read.

**It is found before a mouse**, and that is the whole fix for the machine
above: a configuration yields one device and the first interface that
yields anything settles it, so a keyboard's own interface - which comes
first on every keyboard there is - now wins.

**The report is read against the one before it.** A keyboard sends its whole
state every time, so a driver that pushed what it read would repeat every
held key at the report rate. `usb_decode_keys` does the comparing, in
`usb_decode.c` where a host test can hold it: a usage in this report and not
the one before went down, one in that and not this came up, and the eight
modifier bits are the same comparison a bit at a time. The slots are in no
order, so each is looked for in the other report - a keyboard is free to
move a held key from one slot to another and several do.

**Rollover is not six keys.** A keyboard with more down than it can tell
apart fills all six slots with `ErrorRollOver`; that report says nothing
about which keys are down and is read as no key changes at all. The
modifiers still count, being bits rather than slots.

**What it holds, it lets go.** A keyboard unplugged with Control held is a
machine holding Control for ever, because the thing that would have sent the
release is gone. The driver keeps what it pushed and undoes it, the same way
the pad lets go of its buttons.

#### A key is two things

The keys go out through `kosmos_key_push`, which is what the game pad
already used - and that only ever made an **event**, which the window
manager reads. The **character** - what the console server, the shell and
every program reading a line read - was never made, because a pad's buttons
are not characters.

For a keyboard that is half a keyboard: a key could move a window and could
not type its own name. So `hal/keys.c` now turns a pushed key into
characters as well, through the same `hal_key_sequence`, `hal_key_char` and
`hal_key_super` a key on a cable goes through, with the modifiers tracked
from the pushed stream itself. A board's `keyboard_getchar` reads its own
keyboard's characters and then those.

**That is also what the on-screen keyboard will need** (`roadmap.md`
5zd-c), and it is why this belongs in `keys.c` rather than in the USB
driver.

### How it is tested

- `test_usbdecode`, on the host: every letter, digit, arrow, function key
  and modifier against the usage page; a key held sending nothing the second
  time; a held key moved between slots sending nothing; two let go together;
  shift down and up; a rollover report; a report too short; and room for
  fewer changes than there are.
- `run_x86.py`'s `usb_keyboard`, five: QEMU's `usb-kbd` named as a keyboard
  with an eight-byte report, not as a mouse; a key arriving; and **`devices`
  typed on it**, a key at a time through QEMU's monitor, and running.
  **Controls**, two: the keyboard interface walked past gives a mouse again;
  and a pushed key that makes no character types nothing at the prompt.

### 9d: its media keys

**Diego, 1 December 2026: "why does the volume keys on the keboard wont
work in kosmos?"** Because 9c read one interface. A keyboard sends its
letters on the boot interface and its mute, volume, play and next keys on a
second HID interface, as Consumer page usages (HID Usage Tables 15), and
the driver never looked at the second one. The Apple keyboard at the top of
9c is the same shape, and so is a keyboard with a Mac and a Windows mode in
either mode.

**The second interface is read by its Report descriptor**, since nothing
about it is fixed the way the boot report is. `usb_decode_hid_interfaces`
lists a configuration's HID interfaces with their IN endpoints; once the
keyboard is running, each of the others has its Report descriptor asked
for, printed (so a keyboard whose keys are not found shows why), and handed
to `usb_decode_media_report`. The first that lays out a Consumer usage, or
Apple's Fn (vendor page 0xFF, usage 3), is used.

**A descriptor lays its keys out one of two ways**, and both are read:

- **as bits**, one per usage, a key down while its bit is 1;
- **as a list**, Usage Minimum to Maximum with a logical range, each slot
  holding the usage of a key that is down, as a boot keyboard's six do.

The usages Kosmos has a key for go out as the key codes the window manager
already handles: mute 113, volume down 114, up 115, play/pause 164, next
163, previous 165, stop 166. The report is compared with the one before it,
as the typing is, and what is held is let go when the keyboard goes.

**Its endpoint is added with a second Configure Endpoint** (xHCI 4.6.6):
the slot context's last endpoint raised if it must be, the new endpoint's
context filled the way the first one's was, and only the slot and that
endpoint flagged in the input control context. Its ring and its reports
use the two device pages a keyboard otherwise leaves empty, the ones an
Xbox One pad uses for what it sends.

**An Apple keyboard's top row** sends F7 to F12, and on a Mac the computer
decides they are media keys unless Fn is held. For a keyboard whose vendor
is Apple's, 05ac, the driver does the same: F7 previous, F8 play, F9 next,
F10 mute, F11 and F12 the volume. What a key went down as is what it comes
up as, whatever Fn did in between. Any other keyboard's F-keys are F-keys.

**Unplugging a keyboard now lets go of its keys** in `detach`, which until
this only a failed report did.

**Brightness, search, back, home, voice command and "every window"** are
read as well (Consumer 6F, 70, 221, 224, 223, CF and 29F), as evdev's 225,
224, 217, 158, 172, 582 and 120. They reach the window manager, which does
nothing with them yet; a monitor's brightness would need DDC/CI. **A usage
with no key of ours is named once** in the log, `a media key Kosmos has no
code for, Consumer usage 0x...`, so one boot with a keyboard says what its
unmarked keys send.

#### Where play, next and previous go

Diego, 1 December 2026: yes to "Should play, next and previous go to
whatever is playing?". The window manager takes 163 to 166 before any
window, as it takes the volume, and sends a `media` event - `play`,
`next`, `previous` or `stop` - to one window:

1. the one whose audio stream is making a noise, by the stream's name
   (`Music`, `Video`) against the windows' titles and program names;
2. then one that has a stream at all;
3. then Music, if it is open;
4. then the window in front.

The UI kit calls `win:on_media(action)`. Music plays, pauses, skips and
goes back; Video plays and pauses, and moves ten seconds for next and
previous. A stream's name is the program's own word and nothing checks
it, so a program could take the keys by naming its stream `Music`. What
it gets is four key presses, which the window in front would otherwise
have had.

The PS/2 keyboard sends the same keys, e0 19, e0 10, e0 22 and e0 24
(`hal/pc/i8042.c`), which is how a suite presses them.

### How it is tested

- `test_usbdecode`, on the host: a Consumer list under report ID 2 with
  16-bit slots; a descriptor of bits with System Control under ID 1 and the
  Consumer keys and Apple's Fn under ID 3; ID 0 refused; QEMU's mouse
  descriptor read as no media keys; the Apple F-key table; and a two-
  interface keyboard's configuration listed. 166 checks.
- `run_x86.py`'s `usb_keyboard` still passes: QEMU's `usb-kbd` has one
  interface, so the driver says it found no media keys and types as before.
  No QEMU device sends Consumer usages, so the media endpoint itself is
  proved on the M700, from the descriptor the driver prints.
- `run_mediakeys.py`, six: next and play from QEMU's keyboard reach a
  window called Music behind a Terminal, and the window manager says it
  chose it as the one open; stop reaches it too; none arrives as a raw key
  as well; and with Music closed, play goes to the window in front. The
  choice by a stream making a noise needs a sound device the suite does not
  give the machine.

### 9f: a keyboard's own mouse

A Logitech receiver pairs a keyboard and a mouse, so it says it is both: a
boot keyboard on interface 0 and a mouse on interface 1. The Surface's Type
Cover is a keyboard on interface 0, its media keys on 1, and its touchpad
on another, which starts as a plain relative mouse until a host switches it
to report fingers. The driver took the first input interface it found and
stopped, so both were a keyboard and nothing else (16 December, the
Surface Go: the touchpad and an M270's receiver did nothing).

So after a keyboard and its media keys, `use_pointer` reads the Report
descriptor of every other HID interface, says each one, and takes the first
that lays out relative X and Y, or is a boot mouse, as a mouse of the same
device: its endpoint added by Configure Endpoint, as the media keys' is, on
the device's ninth and tenth pages (`PAGES_A_DEVICE` grew from 8 to 10), and
its reports moving the pointer as a mouse's do. A report that fails stops
it and says so; the typing goes on.

QEMU has no device with a keyboard and a mouse on one connection, so this
is first seen on a machine: the log names every interface and its
descriptor, which is what to read when one is not taken.

### 9g: the interfaces nobody uses, read all the same

On the Surface with 0.12.390 the touchpad moved the pointer, and the Type
Cover then disconnected and came back every three to five seconds while it
was used (16 December, `make stick-log`). Its four HID interfaces: 0 the
keyboard, 1 the media keys and two vendor reports, 2 a vendor channel of
64-byte reports in and out (usage page FF00h), and 3 a Precision Touchpad
- a mouse under report ID 1, five fingers under ID 4, and its Input Mode
feature under ID 8, which starts at 0, the mouse. Before 0.12.390 the
touchpad's interface was not read either, and clicking it reset the cover.

The likeliest reading is that the cover resets itself when an interface's
reports are never collected, which Linux and Windows never show because
both read every interface they bind. So `use_drains` reads every HID
interface of a keyboard that the typing, the media keys and the mouse did
not take - two at most, on the device's eleventh to thirteenth pages
(`PAGES_A_DEVICE` 13) - and sets their reports aside, saying the first
three of each so the next log shows what the cover sent there.

## 10. Step 7: Ethernet

**Agreed with Diego on 21 September** (`roadmap.md` 5m), for what a
network on the ThinkPad unlocks: its only card is an Intel AX201 that no
driver here speaks, and he bought a LINKON USB-C adapter the same evening.

### 7a: the adapter, named

**It is a Realtek RTL8153, `0bda:8153`, and it is not a Realtek driver that
runs it.** Read on this Mac, it offers two configurations: the first is
Realtek's own interface, class FFh, which only Linux's `r8152.c` documents;
the second is the USB-IF's **CDC-ECM**, the Ethernet Control Model, which is
what macOS runs it in with a class driver that knows nothing about Realtek.
Kosmos is MIT and `r8152.c` is GPL, so that second configuration is the
whole reason this can be written - from a published class specification,
for any ECM adapter rather than one chip.

An ECM function is two interfaces:

| interface | class | carries |
| --------- | ----- | ------- |
| Communications | 02h, subclass 06h | a Union naming the Data interface; an Ethernet Networking descriptor with the MAC address's string and the largest frame; an interrupt IN for the link's state |
| Data | 0Ah | at **setting 0, nothing** - and at another setting a bulk IN and a bulk OUT, one frame a transfer, ended by a short packet |

That empty setting 0 is the trap ECM is known for: it is the setting an
interface is in once the configuration is chosen, so a driver that does not
select another sees a device that works and never receives a frame.
`usb_decode_config` reads setting 0 alone, deliberately, so the adapter has
a walk of its own, `usb_decode_ecm`, in two passes - the Communications
interface and what it carries, then the setting of the Data interface the
Union named that has both bulk endpoints. `usb_decode_mac` reads the address
out of its string: exactly twelve hex digits, the first the high nibble of
the first byte (ECM 5.4).

**Every configuration, until one is of use.** `use_device` used to read the
first and stop, and a device that was nothing it knew was passed over
without a word - which is why the adapter on the ThinkPad printed its name
and nothing else. It now asks for each in turn while the answer is none of
a mouse, a stick or a pad, takes an adapter where it finds one, and
otherwise says the first interface's class:

```
xhci: 00:02.0 port 5: class 02/02/ff - nothing here reads it
```

which is what QEMU's `usb-net` looks like to a driver that stops at its
first configuration - RNDIS, Microsoft's. Read whole:

```
xhci: 00:02.0 port 1: 0bda:8153, USB 3.0, class 0, "USB 10/100/1000 LAN"
xhci: 00:02.0 port 1: USB Ethernet, CDC-ECM, in configuration 2: MAC 00:e0:4c:68:02:86, frames up to 1514 bytes; not driven yet
xhci: 00:02.0 port 1: its frames on interface 1 setting 1, bulk IN 1 and OUT 2 of 1024 bytes; its link on interrupt IN 3
```

That is the dongle itself, handed to QEMU from the Mac with `usb-host`. It
needed no root: reading descriptors is a request to the device, and macOS
let it through while keeping the interfaces for its own driver
(`libusb_detach_kernel_driver: ACCESS`). **Moving frames on it from here
will need root**, as the 8BitDo pad did (`tools/usbhost.sh`); `usb-net` is
what the gate uses, and needs nothing.

Nothing is configured yet: an adapter is named and left exactly as it was
found. **On the ThinkPad on 22 September** (0.10.105) the same two lines
came from port 3 of `00:0d.0`, the Thunderbolt controller's USB side.

### 7b: the adapter driven, and its link listened for

Five things, in this order, and the order is the specification's:

1. **Configure Endpoint**, with the adapter's three endpoints - the two bulk
   ones and the interrupt IN. That is xHCI's business and has nothing to do
   with what the device believes.
2. **SET_CONFIGURATION**, which puts the device in its ECM configuration -
   and every interface at setting 0.
3. **SET_INTERFACE**, which is the whole point of the step. ECM's Data
   interface at setting 0 has no endpoints at all (ECM 1.2 3.3), so a driver
   that stops at 2 has a device that answers every request it is sent and
   never delivers a frame. This is the trap ECM is known for.
4. **SET_ETHERNET_PACKET_FILTER** (ECM 6.2.4), asking for frames addressed
   to this machine, broadcast and multicast - D2, D3 and D4. Not promiscuous:
   a stack handed every frame on the wire throws most of them away, and on a
   switch there would be few extra ones to have. Multicast is in because
   neighbour discovery and mDNS are multicast, and a device with no multicast
   table takes D4 as "all of them", which is the answer we would give it.
5. **One read on the interrupt endpoint**, and the next queued whenever one
   comes back. The link is listened for, never asked about.

```
xhci: 00:02.0 port 5: USB Ethernet, CDC-ECM, in configuration 1: MAC 52:54:00:4b:4d:53, frames up to 1514 bytes
xhci: 00:02.0 port 5: its frames on interface 1 setting 1, bulk IN 2 and OUT 2 of 64 bytes; its link on interrupt IN 1
xhci: 00:02.0 port 5: configured, on setting 1 as it says itself, taking frames addressed to it, broadcast and multicast; listening for its link
```

**"as it says itself" is GET_INTERFACE** (9.4.4), and it is there because
step 3 is the one request in the sequence whose failure is invisible.
SET_CONFIGURATION that fails stops everything after it; a filter that is
refused says so in the line. An interface left on setting 0 behaves exactly
like one that was set - until a frame is expected, which is 7c, by which
point the fault is three steps back. So the driver asks the device which
setting it is on and prints the answer, and a driver that never sent
SET_INTERFACE prints a 0 there.

**A notification is read the way a mouse's report is**: one request
outstanding, the next queued when it completes, served in `wait_serving`
beside every other controller's work. So a link that comes up an hour from
now is noticed, nothing polls, and no plug anywhere on the machine waits for
an adapter that has nothing to say. `usb_decode_notify` reads what arrives -
NETWORK_CONNECTION for the link and CONNECTION_SPEED_CHANGE for the two
rates (CDC 1.2 6.3.1, 6.3.3) - and says how long each notification is,
because a transfer may carry more than one. Only a *change* is logged, so an
adapter that repeats itself does not fill the screen.

### 7c: frames, both ways

**A frame is one bulk transfer, ended by a short packet.** Out on the bulk
OUT, in on the bulk IN, one frame a transfer (ECM 1.2 3.3.1) - which is why
a read is queued with `TRB_ISP` and why a short completion is success here
rather than a fault.

**And a frame whose length is an exact multiple of the endpoint's packet is
followed by a zero-length one.** Without it the adapter is still waiting for
the rest of a frame that has already ended, and the next frame sent joins the
end of this one. It costs a second transfer on exactly the lengths that need
it - 64, 128, 512, 1024 - and nothing on any other.

**One read outstanding**, as a mouse's report is: the next is queued when one
comes back, served in `wait_serving` beside every other device on the
machine. Frames that arrive while this end is busy are NAKed and sent again,
which is what a bulk endpoint is for. Several reads in flight is what makes
a link *fast* rather than what makes it work, and it belongs with the ring
that carries frames to the stack (7d).

**The frames live in a page of their own**, a contiguous run the controller
can reach, made with the same three calls a stick's transfer buffer is: a
frame each way with room to spare, since the largest an ECM adapter will
claim is 1514.

#### `opt/kosmos/ethprobe`, the diagnostic that proves it

```
opt/kosmos/ethprobe=10.0.2.15,10.0.2.2      this machine, then who to ask about
```

The driver sends **two ARP requests** and writes down the first four frames
that arrive with their length, their source and their type:

```
xhci: 00:02.0 port 5: asking who has 10.0.2.2, twice - 60 bytes and 64 - as opt/kosmos/ethprobe asks
xhci: 00:02.0 port 5: a frame of 64 bytes from 52:55:0a:00:02:02, type 0806 (ARP)
xhci: 00:02.0 port 5: its link is up
xhci: 00:02.0 port 5: a frame of 64 bytes from 52:55:0a:00:02:02, type 0806 (ARP)
```

ARP is the right first traffic: small, unsolicited, and something on the
other end answers without being asked twice (RFC 826).

**Two requests, and the second one is the zero-length packet's test.** The
first is 60 bytes, Ethernet's shortest frame, which no endpoint's packet size
divides. The second is padded to a multiple of the bulk OUT endpoint's packet
- 64 on QEMU's adapter, 512 on a high-speed one - which is exactly the case
3.3.1 is about. A driver without the rule gets one answer instead of two,
which is a test rather than a specification quoted in a comment. Padding an
ARP request is legal and every receiver ignores it.

**Frames and a stick at once** (0.12.520). One thread drives every device, and
it used to wait inside a stick's write, which on a slow stick is seconds: the
network stopped meanwhile. A frame is now handed to the adapter and its end
collected when the controller says so, and while the driver waits for a stick
it goes on answering the network's requests. Bluetooth's commands and a Wi-Fi
dongle's frames still wait (`testing.md` 18.1428).

**It is a diagnostic and it stays one.** From 7d the stack sends the real
traffic; what this is for afterwards is the question a person standing in
front of the ThinkPad wants answered - *is the adapter moving frames* -
separately from whether the stack above it is. It is off unless the option
is there, so nothing this machine has not been told to send goes out.

#### What QEMU shows, and when

**Its `usb-net` sends no notification at all while nothing moves.** A
forty-second boot with an idle adapter produced none on the interrupt
endpoint. With frames moving, NETWORK_CONNECTION arrives and the link is
said. That is an observation rather than a mechanism, and what it means for
the driver is only what was true anyway: the read is outstanding and nothing
waits on it.

**CONNECTION_SPEED_CHANGE never arrives**, so the two rates are read by
`usb_decode_notify` under `test_usbdecode` on the host - along with RNDIS's
RESPONSE_AVAILABLE, which lands on the same endpoint when a device is put in
its other configuration - and will be seen for the first time on the
ThinkPad's dongle.

### 7d: the frames reach the stack, and the machine is on the network

**This is the design decision of the lot.** Until now the stack called
`kosmos_net_send` and `kosmos_net_recv`, which are *syscalls* into the
kernel's own virtio driver. A USB adapter is driven by a process, and the
kernel must not learn what USB is - so frames have to cross from one EL0
process to another.

**Control by message, data by shared memory** (`CLAUDE.md`), and a frame is
the case that rule names. `ethring.h` is the region: two rings, each
single-producer and single-consumer with monotonic indices, the same
discipline `tcpring.h` sets out. Slots rather than bytes, because a frame
has a length and a boundary; an array beside the indices says how long each
one is, published with it.

`ethproto.h` is the conversation, three operations and no more: **attach**,
which hands over the region and asks what the adapter is; **send**, which
says "look at the ring" and carries no frame and no count, so a stack with
five frames to put out writes five and calls once; and **info**.

```
xhci: 00:02.0 port 5: the network stack has it; frames go through a ring of 32 each way
kosmos> ping 10.0.2.2
64 bytes from 10.0.2.2: seq=1 ttl=255 time=0.607 ms
```

**The stack makes the region and the driver maps it**, which is the shape
`audioproto.h` uses: the client owns the memory, the server maps what it is
given, and a region of the wrong shape is refused rather than read.

**Only when the kernel has no card.** A machine with virtio-net keeps every
path it had; this is what a machine without one gets instead.

**Attaching waits for the driver**, because a call waits for whoever
receives it. So init spawns the USB driver *before* the stack and hands the
capability on only when that spawn succeeded - a capability to an endpoint
nobody will ever receive on is a stack that hangs on its first attempt.

#### Four things this found, and none of them was the ring

- **The driver's idle pass swallowed frames.** `service` drained the event
  ring into `take_report` alone, so an adapter's frames and its link
  notifications were read only when something else happened to be inside
  `wait_serving` - often during a plug, never once the machine is idle.
  Exactly one frame ever reached the stack: the one that arrived while the
  adapter was still being configured.
- **The stack drained the wire after blocking rather than before.** A reply
  to something it had just sent - which is where the answer to a ping lands -
  sat in the ring until its own deadline came round. **103 ms over the
  kernel's virtio card, 104 over this, on a link whose real round trip is
  under a millisecond**, and it had been that way for as long as there has
  been a stack.
- **`process_wake_net` stopped at the first holder**, and init holds every
  grant it passes on and comes first in the table. So the wake went to init.
  It wakes every holder now; the cost is one pass of a loop each of them was
  about to make anyway.
- **A machine with no card was given no address.** init's `may_pass_net`
  gated the configuration as well as the capability, so a machine whose
  network arrived on USB came up with frames moving and `ping` saying "this
  machine has no address yet". An address is the *stack's*, not a card's.

#### What it cost the kernel, and why

Three small changes, each with the same cause - a driver in userland needs
what a driver in the kernel had:

- **`SYS_NET_WAKE`**, for a driver process to cut short the stack's timed
  receive, which is what `hal/virtio/net.c` does from its interrupt handler.
  Refused to a process that does not drive devices.
- **A wait watches three endpoints, not two**, and takes them as an array
  rather than two arguments: a syscall has five and all five were spoken
  for. The driver watches the disk server's writes, `/Devices/blocks` and now
  the stack's frames, and an endpoint that is not on the wait waits out the
  driver's whole watch interval - which is the fault that made this two
  rather than one.
- **A wait on endpoints with no interrupt lines**, which is what the same
  driver has on a machine with no USB controller at all: it still answers
  `/Devices/blocks` and the stack, and polling the two would be wakes a second
  where nothing is happening.
- **`process_grant_net` no longer asks whether there is a card.** The grant
  says who holds the network, and the kernel's part in that is that it is
  one process; whether there is a card is `SYS_NET_INFO`'s question, and it
  answers a machine without one honestly.

### How it is tested

- `run_x86.py`'s `usb_stack`, four: the stack attaches, it has an address,
  four pings come back from QEMU's gateway through the adapter, and **the
  slowest round trip is under 50 ms** - which is the check that holds the
  drain, since the stack's own deadline is 100.
  **Controls**, two: the driver's idle pass draining reports alone gives
  nought of four pings; the stack draining after blocking gives 104 ms.
- `tests/tests.c`, in the guest suite: three endpoints on one wait, one of
  them naming nothing; a wait on endpoints with no lines; and a wait on
  nothing at all still refused.

### How it is tested

- `test_usbdecode`, on the host: both of the RTL8153's configurations byte
  for byte, as libusb read them on this Mac - the ECM one taken with every
  field, the vendor one said by its class; the Data interface ahead of the
  Communications one; a setting with half the endpoints that must not lend
  the next its IN; and a Union pointing anywhere else, no Ethernet
  descriptor, an iMACAddress of 0, a Data setting of the wrong class, a burst
  of 16 and a short configuration, each refused. The MAC string, and eleven
  characters, a G, a character past U+00FF and a string one byte short,
  refused - with the answer untouched by a failure on the last digit.
- `run_x86.py`'s `usb_ethernet`, twelve: QEMU's `usb-net` with a MAC this
  machine chose, which must come back from the adapter's string; its ECM
  configuration, its largest frame, its setting and its endpoints; that it
  is then configured, with the setting the *device* reports and the filter
  it accepted; that nothing in the sequence was refused; both ARP requests
  out; both answered by the gateway at 10.0.2.2; and the link said.
  **Controls**, four: the driver reading only the first configuration says
  `class 02/02/ff - nothing here reads it`; a SET_INTERFACE never sent leaves
  the adapter saying it is on setting 0; a filter asked for with the wrong
  request number is refused, and the line says so; and a frame of exactly a
  packet sent without the zero-length packet after it gets one answer
  instead of two.

## 11. Step 8: a camera

`roadmap.md` 6d. Diego, 24 September: "now work on a simple camera capture
app", "I have a logitech camera connected to the mac mini", "i want to have a
simple app that shows the live feed of the camera" - and then a Record button.
The camera is an HD Pro Webcam C920, 046d:08e5, high speed, USB Video Class
1.0; the app is drawn in `docs/camera.html`.

**Kosmos drives it itself**, Diego's choice over frames sent from the Mac
over the network. What that costs on this Mac was found first, with a
program using libusb the way QEMU's `usb-host` does: macOS lets anybody read
the camera's descriptors, and keeps both its video interfaces for its own
driver - `libusb_claim_interface` answers `LIBUSB_ERROR_ACCESS` on each, and
only root may take them. So the live test runs QEMU with `sudo`, as the game
pad's did (§9), and is Diego's to start; everything that can be held without
the camera is held on the Mac and in the gate.

The steps, each written here when it lands:

- **8a** - the camera's descriptors read, its formats and sizes known, the
  stream's setting chosen, and payloads put together into frames. On the Mac.
- **8b** - isochronous IN transfers in the xHCI driver.
- **8c** - the stream negotiated with the camera and frames put together, in
  the driver.
- **8d** - `/Devices/camera`, and the region the frames are in.
- **8e** - the app, as drawn.
- **8f** - recording, to H.264 in an MP4.

### 8a: what a camera says it is

`user/drivers/usb/uvc_decode.c`, with no hardware and no system calls in it,
like the decoders beside it. A camera is a Video Interface Collection: a
**VideoControl** interface (class 0Eh, subclass 01h), whose class-specific
header says the UVC version, and a **VideoStreaming** one (subclass 02h),
whose setting 0 lists the formats and their sizes and whose other settings
each carry one isochronous IN endpoint of a different size. A camera may
stream on a bulk endpoint in setting 0 instead, and that is read too.

The C920 says: UVC 1.0, VideoControl on interface 0 and VideoStreaming on 1;
format 1 uncompressed YUY2 in 18 sizes from 160x90 to 2560x1472, format 2
MJPEG in 17 up to 1920x1080; and eleven settings of endpoint 1 IN carrying
192, 384, 512, 640, 800, 944, 1280, 1600, 1984, 2688 and 3072 bytes a
microframe - the last three with two or three transactions each, which
`wMaxPacketSize` 12:11 says. YUY2 640x480 is 614,400 bytes a frame at 30 a
second; at 1920x1080 YUY2 manages 5 a second, and MJPEG 30.

**Probe and commit** (UVC 1.1 4.3.1.1) are one block the host and camera
pass back and forth: the host names a format, a size and an interval; the
camera answers with the largest frame and the largest payload it will send;
the host commits that answer. The block is 26 bytes in UVC 1.0, 34 in 1.1 and
48 in 1.5, and a camera refuses one of the wrong length - so its version,
from the VideoControl header, decides it. The setting to stream on is then
the least of those that carry the largest payload, because the bus's
bandwidth is shared and a camera that takes all of it leaves none for the
mouse.

**Payloads into frames** (UVC 1.1 2.4.3.3). Each payload starts with a
header: its length, a flag for the frame's identity (FID) that toggles from
one frame to the next, a flag for its end (EOF), and one for an error (ERR).
A frame is whole at EOF, or when FID changes without one. A stream is joined
in the middle of a frame, so nothing is kept until a boundary has gone past;
and a YUY2 frame whose size is not exactly width by height by two lost a
payload on the way, and is dropped rather than shown with a tear in it.

### 8b and 8c: the stream, in the driver

Written on 24 September; **not yet run with a picture**, which needs QEMU as
root (below).

- **Found**: a configuration `uvc_decode_config` calls a camera goes to
  `use_camera`, beside the Ethernet adapter's check - after the mouse, the
  stick and the pad, because a webcam with a HID button is still a camera.
- **Agreed**: PROBE with the size, format and interval; the camera's answer
  read back; COMMIT with that answer. Both SET_CURs are the driver's first
  control transfers that *send* data, so `control_out` is new: a Setup whose
  transfer type is an OUT data stage, an OUT Data stage, and an IN Status.
- **Streamed**: the least setting that carries the camera's largest payload;
  its isochronous IN endpoint configured (type 5, no retries, the extra
  transactions as Max Burst, the payload as Max ESIT); SET_INTERFACE; and
  **64 TDs on the ring**, each one interval into its own slice of a
  contiguous buffer, each queued again the moment it comes back. Every TD
  asks for an event, because a payload's length is only in its event; seven
  in eight block the interrupt, so the driver looks once a millisecond. One
  doorbell per pass over the event ring, not one per TD.
- **Put together**: each payload to `uvc_payload`, a whole frame counted,
  and a line every five seconds - frames, dropped, intervals missed - which
  is what the live test is read by. Until `/Devices/camera` (8d) it streams
  640x480 from the moment it is plugged in.

**Run without root on 24 September**, the camera through QEMU's `usb-host`:

```
xhci: 00:02.0 port 5: 046d:08e5, USB 2.1, class 239, "HD Pro Webcam C920"
xhci: 00:02.0 port 5: a camera, USB Video Class 1.0: 18 sizes in YUY2 and 17 in MJPEG, streaming on interface 1 in 11 settings up to 3072 bytes an interval
xhci: 00:02.0 port 5: SET_CONFIGURATION for the camera failed: Stall Error (6); it is not driven
```

The camera found and read right by the driver itself; then refused, because
macOS holds its interfaces. `sudo sh tools/usbhost.sh 046d:08e5 30` is the
run with root, and Diego's to start.

### 8d and 8e: `/Devices/camera`, and the Camera app

**Asked for, not streamed at plug.** A camera is configured when it is
plugged in and streams only when a program opens it - or, with
`opt/kosmos/camera=count`, at once and to nobody, which is how
`tools/usbhost.sh` counts frames with no window.

**`/Devices/camera`** is the USB driver's fourth endpoint (the kernel's wait now
watches four, `IPC_WATCH_MAX`), and speaks `cameraproto.h`: LIST a camera's
name and sizes, OPEN one size with a region the program made, CLOSE by the
handle OPEN answered. The frames are in that region, never in a message:

- **a triple buffer, not a queue** - the driver writes whole frames into
  three slots and publishes the newest; the program marks the slot it reads
  and checks it is still the newest; the driver never writes into the
  newest or the marked one. That handshake is a store then a load on each
  side, which x86 may reorder, so it takes `mfence` there (`CAMERA_FENCE`);
- **a lease** - a program that has not taken a frame for three seconds has
  gone, and the driver closes its stream, so a Camera window that died
  cannot keep the camera "in use";
- **a handle** - CLOSE names the stream it opened, so a window whose stream
  already ended cannot close another's.

**Only to a program that declares it.** `/Devices/camera` is handed down to a
program whose header says `kosmos: needs camera`, and to the window manager,
which declares it to pass it on - so a program in a Terminal never holds the
camera at all. `/bin` now reads six needs a program, not four: the window
manager has five.

**A test pattern behind the same door.** With `opt/kosmos/camera=pattern`
the driver offers a camera of its own - eight colour bars and a square that
moves, 30 a second, at three sizes - on both boards; on AArch64, which has
no USB controller, from the loop that serves `/Devices/blocks` there. That is
what the gate holds the Camera app to, since QEMU has no camera. LIST says
which it is - `source`, `CAMERA_SOURCE_USB` or `CAMERA_SOURCE_PATTERN` -
because the foot said "over USB" of the pattern until Diego saw it on his
MacBook, and a window should say where its pixels came from.

**The app** (`camera.lua`, `docs/camera.html`) draws its own pixels, as the
video player does: `pixelkit`'s header, Record greyed until 8f, the size as
a dropdown, Mirror and the cameras behind the dots, M for the mirror, and the
picture from `surface:camera` - the handshake and the YUY2 conversion in C,
in the graphics kit (`yuv.c`, BT.601 studio range). No pixel passes through
Lua. It wears Haiku's CodyCam icon.

Run on 24 September with the C920 through `tools/camera.sh`, without root:

```
xhci: 00:03.0 port 5: a camera, USB Video Class 1.0: 18 sizes in YUY2 and 17 in MJPEG, streaming on interface 1 in 11 settings up to 3072 bytes an interval
xhci: 00:03.0 port 5: SET_CONFIGURATION for the camera failed: Stall Error (6); it is not driven
wm: started /Kosmos/Apps/camera.lua as 20
camera: no camera - there is no camera with that number
```

The picture from the real camera is `sudo sh tools/camera.sh`: the same
machine in a window, with root.

### How it is tested

- `tools/test_uvcdecode.c`, 63, on the host, against **Diego's C920's own
  2,427 bytes** (`tools/uvc_c920.h`), read from the camera through libusb on
  the Mac: its interfaces, version, 35 sizes and eleven settings - the same
  eleven libusb listed - a size and a setting chosen, the probe both ways,
  every length of the configuration cut short, a bulk camera, a keyboard,
  and payloads into frames: mid-frame, EOF, FID without EOF, short, ERR, too
  large, and a header longer than its payload.
- **The cut-short lengths end on a page nobody may read**, so a read one byte
  past the end is a fault rather than a pass. The address sanitizer was the
  first choice and hangs before `main` on this Mac.
- **Controls**, two: a decoder that trusts a length one byte too far dies on
  the guard page (exit 138), and one that forgets a setting's extra
  transactions fails 7 checks.
- `tools/test_yuv.c`, 10: every one of the 16,777,216 Y, U and V within a
  step of BT.601 in floating point, the known colours, a frame straight and
  mirrored with nothing written past a row. 0.36 ms for 640x480 on the Mac.
  Control: U and V swapped fails 2.
- **camera** (display harness, both boards): the Camera app on the test
  pattern - the bars in the right colours, mirrored by default; M turning the
  mirror off; the square moving; the app counting frames (29 a second under
  TCG on AArch64). Control: the kit with its mirror inverted fails the first.

### 8e, live: the C920 with root, and what it found

Run by Diego on 24 September, `sudo sh tools/camera.sh`, on QEMU's x86
machine on the Mac mini. Four runs, each ending on a fault the one before
could not have shown:

1. **Streaming, and no picture.** The camera was configured and streamed,
   and the driver made no frame; three seconds later **the lease** closed
   the stream, and the app opened it again, for ever. The lease ran on
   frames *taken*, and a camera sending nothing leaves nothing to take - so
   it runs on the program *looking* (`looked` in the ring). And the driver
   said only "0 frames": its numbers came with a frame. They come with every
   interval now, and with the stop: intervals, the bytes they carried, EOF,
   FID and ERR.
2. **A quarter of the intervals.** 10,478 in five seconds where a high-speed
   camera has 40,000: 26 frames' ends, 41 frames dropped, none whole. QEMU's
   USB host passes the camera on only as the guest takes it, a microframe a
   TD, and holds 16 ms; and QEMU's xHCI paces a TD started *as soon as
   possible* one interval after the last, and when it falls behind jumps to
   the present and serves one (`xhci_calc_iso_kick`, hcd-xhci.c 11.1.1) -
   about a timer tick's worth, 2,000 a second. A TD with a Frame ID it serves
   the moment its frame has come, every one that is due. So on QEMU's
   controller - known by its PCI identity, 1b36:000d, which the board now
   passes through the kernel (`dev_info.id`) - each TD is given one, seven
   eighths of an interval after the last so a backlog drains. Every other
   controller is still given SIA, which is what Linux gives one without CFC.
   `camera.sh` asks QEMU for 32 ms of the camera (`isobufs=8`) and keeps
   its USB trace in `build/camera-qemu.log`.
3. **Thirty frames a second, freezing, then stopping.** A busy desktop held
   the driver off its core (6i), the 256-entry event ring filled, and QEMU
   dropped the Transfer Events it could not write. A TD whose event never
   came was never put back: each freeze lost some, and the second lost the
   rest, down to the 50 ms watch's 21 intervals a second. Isochronous TDs
   complete in order, so an event for one place means every place before it
   is done - and those are put back now, their payloads counted lost.
4. **Half a minute, then 30 intervals a second, every TD still carrying
   bytes.** QEMU reads a Frame ID in the window it is in when it first looks
   (`mfindex & ~0x3fff`), so a frame just before MFINDEX wraps, first looked
   at just after, reads as two seconds ahead, and the endpoint waited. So no
   TD is handed a frame that has passed, nor one in the last 16 ms before
   the wrap; a TD back more than 32 ms after its frame is said.

Then: **640 x 480 at 29 to 30 frames a second for minutes**, 144 to 150
frames in every five seconds, the sizes Diego chose from the dropdown
(320 x 240, 432 x 240, 160 x 90) each opening at once, and no TD late.

**What the gate holds of it**: the silent pattern - `pattern+silent`, a
second camera that never sends - keeping its stream while the app looks
(the old lease closes it: the control), and the PCI identity reaching the
driver on both of `run_x86.py`'s controllers (the board sending 0: the
control). The Frame ID schedule needs a camera, and these runs are its
evidence. The events put back were never needed after the fix went in -
"0 events lost" in every report since - so that path has run on no camera
yet, and says so when it does.

### 8f: recording, H.264 in an MP4

**The Record Kit** (`user/kits/record`), `use("/Kosmos/Kits/record")`: lieff's
`minih264e` encodes and his `minimp4` writes the file, both CC0 and vendored
unchanged (`runtime/upstream/minih264`, `minimp4`, each with a README of how
it is built). Diego chose H.264, "as all modern video players are h264".

- **Taken from the ring as the window takes it**: `camera_take` and
  `camera_done` in `cameraproto.h` are the program's half of the handshake,
  written once for `surface:camera` and the kit. A frame is converted to
  planar 4:2:0 (`gfx_yuy2_i420`, NEON and SSE2 bit for bit with the scalar
  path), encoded, and its NAL units written with how long it is shown, in
  90 kHz ticks from the counter at the moment it was taken - so a machine
  too slow for every frame makes a recording with fewer that plays at the
  speed things happened.
- **Never mirrored**: the kit reads the camera's bytes; the mirror is the
  window's.
- **All of its memory in regions**: the encoder's frames, and the file whole,
  written with one `write_from` into `/Home/videos` when it stops - which
  kfs takes at any size since 0.10.162 (`design.md` 8.3b). `minimp4`'s own
  allocations come from an arena at the end of the encoder's region, a stack
  that takes back the two copies of every NAL unit it makes and gives up.
- **The file's region** is a quarter of free memory, 16 to 256 MB; a
  recording that fills it stops and is kept.
- **The app**, as drawn: Record becomes Stop, filled red; a red dot and the
  minutes and seconds on the picture; the file's name and size in the foot;
  the size greyed while it records. R does it from the keyboard, as M
  mirrors. The foot says the file's name rather than its path - the folder
  is always `/Home/videos`, and at the machine's 18 the path ran into
  "Mirrored".

Recorded under QEMU on the test pattern, 640 x 480: 128 frames in four
seconds, 22.6 KB. How it is tested is `testing.md` 18.179.

## 12. Step 9: MIDI

**A keyboard that plays notes rather than types letters** (`roadmap.md`
6zg), for Groove first. USB MIDI is the Audio class's MIDIStreaming
subclass: two bulk endpoints, and on them four-byte *event packets* - a
cable number and a Code Index Number in the first byte, then one to three
bytes of MIDI. Nothing about it is isochronous, and nothing needs a
setting chosen for bandwidth; it is the simplest class this driver has
met.

### 12a: what a MIDI device says it is

`user/drivers/usb/midi_decode.c`, pure C held on the Mac
(`tools/test_mididecode.c`), as `uvc_decode.c` is:

- **The interface**: the first MIDIStreaming setting with a bulk endpoint -
  a device may declare a setting without any first.
- **Ports are cables.** A device with several ports carries them on the same
  two endpoints; each endpoint's class descriptor lists the embedded jacks
  it carries, and the order of that list is the cable numbering. A jack's
  `iJack` names the port. The Launchkey Mini MK3 has two each way - its keys
  on cable 0 and its DAW controls on cable 1 - which is what PulseMusic
  found by name on the Mac ("MIDI 2", "DAW").
- **The specification asks for more than devices give.** Novation's
  Launchpad MK2 declares no external jacks at all, only the embedded pair,
  and a parser that looked for the full topology would not find it. An
  endpoint that lists no jacks still carries cable 0.
- **Packets both ways**: the Code Index Number says how many bytes follow;
  0 and 1 are reserved, and 0 is also what the zeros padding a short
  transfer look like. System Exclusive goes three bytes a packet, the last
  saying how many it holds.

**The fixtures**: the MK2 rebuilt field for field from a Linux `lsusb -D`
of it (espressif/esp-idf issue 11616), and the Launchkey's two-port shape
composed from the specification with its ports' names, until its own
bytes are read from it (12d).

### 12b: `/Devices/midi`

**In the USB driver, as `/Devices/camera` is**, with a header both sides
compile against (`user/include/midiproto.h`): LIST a device by its place -
its id, its name and its ports each way by name - OPEN a page of the
program's own for the events of one device or of all of them, CLOSE, and
SEND whole messages to a device's port.

- **A device is an id**, given when it arrives and never to anything else;
  places move as things are plugged in, ids do not.
- **The class driver** keeps a read out on the bulk IN, as an adapter's
  frames are; each transfer is taken apart into packets and each event
  written, with the counter's time, into the page of every program
  listening for it. The slot's own pages hold its rings and its data - a
  device is one class, so nothing else in the slot uses them.
- **The page is a ring**: `write` is the driver's and counts every event,
  published with release after the slot it fills; `read` is the program's
  place, which it writes back after reading - the one field it writes, and
  how the driver knows a listener a whole ring behind has stopped
  listening, whose place goes to the next program that opens. Lua reads
  `write` with `sys.region_load32`, an acquire load: `region_read` is a
  plain copy, and on an ARM core a plain copy of the index may be ordered
  before the slot it publishes.
- **A virtual keyboard** under `opt/kosmos/midi=virtual`: one port each way,
  and what is sent to it on cable 0 comes back as its own events. QEMU has
  no MIDI device, so this is what the gate plays; the display harness
  offers it on every boot, as it does the camera's pattern.
- **The fifth endpoint the driver waits on**, beside the disk's two, the
  network's frames and the camera: the kernel took four, a thread's watch
  slots (`kernel/thread.h`), and takes eight now. Were it refused, the driver
  would go on by napping - every device looked at every 50 ms - which looks
  like nothing but a slower machine, so a refused wait is now said once.
- **`needs midi`**: only a program that declares it is given `/Devices/midi`,
  and the window manager declares it so it can pass it on. A program that
  did not ask still *resolves* the path - to `/Devices`, the devices server
  behind it - which answered a MIDI request, and `midi.lua` read the reply
  as seven devices. So a raw request now names the protocol it expects
  (`fs.raw(path, bytes, pass, "midi")`) and is told the path is not there
  when it resolves to any other; audio, blocks, the backlight and the
  camera say theirs too.
- **`midi`** at the prompt: every device and how many programs listen to
  it, `midi listen`, `midi send ID CABLE HEX..` - `midi send 3 1 9F 0C 7F`
  puts a Launchkey in its DAW mode - and `midi try ID`, which sends five
  messages and prints what comes back.

### 12c: Groove plays from it

**PulseMusic's MIDI, over `/Devices/midi`.** Its app spoke to a small
interface - open, the ports' names, poll with a handler, send to a port by
name - which it had over PortMidi through LuaJIT's FFI, and
`groove/midiport.lua` is that interface over `midi.lua`. What sits on top of
it is PulseMusic's, converted and otherwise unchanged: the keys play the
selected track, channel 10's pads the drum track, the knobs the selected
track's sound, the sustain pedal, bend and program change, and
`groove/launchkey.lua` puts a Launchkey Mini MK3 in its DAW mode with its
pads showing clips and scenes, or lighting as the drums hit.

- **A port's name is its device's and its jack's**, "Launchkey Mini MK3 DAW
  Port" - what PulseMusic matched on under macOS. A jack with no name of its
  own is its cable counted from one, "Launchkey Mini MK3 2", which the
  Launchkey's matcher takes as it took Windows's second port. Which of the
  two the real unit gives is step d's to find out, from its own bytes.
- **Every pass while a keyboard is open, and a tick's wait between them**:
  the events arrive in a page rather than as messages, so nothing wakes the
  window for one, and Groove looks every 4 ms instead of the 100 it waits
  when nothing moves. A note is played in the pass that finds it and drawn
  in the same pass. Waking the window for an event is 4i's, with the rest of
  the path from a key to the ear.
- **LIST says how many programs listen to a device**, which is what the
  gate's helper waits for before it plays: the thing rather than a time.
  A number of *pages*, strictly: Groove opens two since 4i step d.
- **The sound thread takes the notes itself** (4i d): Groove hands the Synth
  Kit a second page, which its thread reads every pass in the audio band,
  so a key waits for no window. The window's page is for what it shows,
  the Launchkey's lights and recording.

## 13. Hubs

**Why now.** The Surface Go has one USB-C port, and on 16 December
everything plugged into the hub in it - the `/Home` stick, a mouse - was
invisible: the driver spoke only to devices on the controller's own ports,
with a route string of 0 in every slot context (`address_once`). The
ThinkPad and the M700 have ports enough that nobody had plugged in a hub.
Diego: "let's make the surface work first".

**What a hub needs from the driver** (USB 2.0 chapter 11, xHCI 4.3 and 6.2.2):

1. **It is recognised** by its class, 09h, as a device or as its one
   interface, and configured like any device.
2. **Its hub descriptor** (GET_DESCRIPTOR of type 29h, a class request):
   how many ports, whether it has one transaction translator or one per
   port, and how long its ports take to power up.
3. **The controller is told it is a hub**: Hub, MTT, Number of Ports and
   the TT Think Time in its slot context, by Evaluate Context, before any
   device behind it is addressed (6.2.2, 4.6.7).
4. **Its ports powered** (SET_FEATURE PORT_POWER), and the time its
   descriptor names waited.
5. **Its ports watched.** The proper way is the hub's interrupt endpoint,
   one bit per port that changed. This polls GET_PORT_STATUS instead, every
   `HUB_POLL_MS`, from the watch: a hub has a handful of ports, a status is
   four bytes, and it keeps the hub out of the event path every other kind
   of device shares. The interrupt endpoint is the later improvement.
6. **A device on a hub port**: debounced, the port reset by SET_FEATURE
   PORT_RESET until C_PORT_RESET, its speed read from the port's status -
   low, full or high - and then addressed like any device, with three
   fields a root port's device does not need:
   - the **route string**, four bits a tier, the hub port at each level
     below the root (8.9);
   - the **root port** it is reached through, the hub's own;
   - for a low- or full-speed device behind a high-speed hub, the **TT hub
     slot and port**: the hub whose transaction translator carries its
     split transactions. A device behind a full-speed hub inherits its
     hub's TT, if that hub had one.
7. **Unplugged**: a device leaving a hub port is detached as a root port's
   device is, its slot given back; and a hub leaving takes every device
   behind it, deepest first.

**What stays the same.** Everything after the address - what the device
is, a stick, a mouse, Ethernet - does not know where the device is plugged
in, and a hub behind a hub is the same code a level down.

**Slots.** `DEVICES_MAX` is eight, and a hub makes it easier to reach: the
Surface with its Type Cover, its Bluetooth adapter, a hub, a stick, a mouse
and an Ethernet adapter is six. It became sixteen in 0.12.391, with
USB 3 hubs: a USB-C dock is two hubs, a USB 2 one and a USB 3 one, and
what is in them. `usb_hotplug` plugs a keyboard once per slot enabled, so
it takes about twenty seconds more.

**Built in 0.12.390** (`use_hub`, `hub_look`, `hub_attach`, `hub_reset`,
`hub_drop` in `xhci.c`). A device behind a hub is named by both ports, the
root port first: `port 5, hub port 2`. When a hub leaves, the devices behind
it are said to leave first and the hub last, which is the order they go
in. **A USB 3 hub** (0.12.391) is two hubs in one box: a USB 2 hub on the
root's USB 2 port, for slow devices, and a SuperSpeed hub on its USB 3
port, for fast ones - a dock's Ethernet chip, a USB 3 stick. The
SuperSpeed half has a descriptor of its own, type 2Ah, is told its depth
by SET_HUB_DEPTH (USB 3.2 10.16.2.9), and every device on it is SuperSpeed
with no transaction translator. QEMU has no USB 3 hub, so this is first
seen on a dock.

**Tested** by `usb_hub` in `x86-usb-2`, on QEMU's `usb-hub`, a full-speed
hub with eight ports on `qemu-xhci`: a stick holding `/Home` on hub port 1
and a mouse on port 2 at boot, with no word naming `/Home`, so the disk
server finds it by searching; the mouse moves the pointer, a file saved
there reads back, a keyboard plugged into port 3 while the machine runs is
named, and pulling the hub out says all three left. QEMU has no high-speed
hub, so the transaction translator's fields are exercised only on a real
machine - the Surface's hub, a Terminus FE1.1s (`1a40:0101`), high-speed
with one TT.

## Sources

- Microsoft, *FAT32 File System Specification*, version 1.03, 6 December 2000
  ("fatgen103") - every rule in `fat_decode.c`, with its section beside it.
  Downloaded from download.microsoft.com on 14 September 2026 to read, and not
  kept in the repository.
- Microsoft, *exFAT File System Specification*, learn.microsoft.com - for
  6f. Read on 14 September 2026, and not kept.
- GNU mtools 4.0.49 - the FAT volumes `test_fat.py` holds the reader to,
  used as a program and never read for how: its `hello.txt` is what showed
  `DIR_NTRes`'s case bits, and its allocation what showed FAT32's free cluster
  hint. Nothing is copied from it.
- Intel, *eXtensible Host Controller Interface for Universal Serial Bus
  (xHCI)*, revision 1.2 - every offset and bit in `xhci.c`, with the table
  or section beside it. Downloaded from intel.com on 12 September 2026 to
  read, and not kept in the repository.
- QEMU 11.1.1, `hw/usb/hcd-xhci.c` and `hcd-xhci.h` - the model the tests
  run against, read for how it behaves: that it has no Legacy Support
  capability, that its ports are USB 3 first and USB 2 after, four of each
  by default. Nothing is copied from it.
- USB-IF, *Universal Serial Bus Specification*, revision 2.0, as usb.org
  distributes it with its errata and engineering change notices - the
  descriptors, the standard requests and the intervals a device is owed
  (§5), and CLEAR_FEATURE with ENDPOINT_HALT (§7). Downloaded from usb.org on 13 September 2026 to read, and not kept
  in the repository.
- USB-IF, *Universal Serial Bus Mass Storage Class Bulk-Only Transport*,
  revision 1.0, and the *Mass Storage Class Specification Overview*, revision
  1.4 - a stick's interface, its endpoints, the command and status wrappers,
  and what a host checks and does when they are wrong (§6). Downloaded from
  usb.org on 14 September 2026 to read, and not kept.
- Seagate, *SCSI Commands Reference Manual*, rev. J (SPC-5 and SBC-4) -
  INQUIRY's command and its standard data (§6); TEST UNIT READY, REQUEST
  SENSE, READ CAPACITY (10) and READ (10), sense data in both formats, and the
  sense keys (§7). Downloaded from seagate.com on 14 September 2026 to read,
  and not kept.
- QEMU 11.1.1, `hw/usb/dev-storage.c` and `hw/scsi/scsi-disk.c` - the stick
  the check runs against, read for its descriptors at each speed, what it does
  with a wrapper and a status, and what INQUIRY, READ CAPACITY (10) and
  REQUEST SENSE answer; what makes the stick stall, and what it does with
  CLEAR_FEATURE and the class reset. Nothing is copied from them.
- USB-IF, *Device Class Definition for Human Interface Devices (HID)*,
  version 1.11 - the boot subclass and the mouse protocol, SET_PROTOCOL and
  SET_IDLE, which of them a boot mouse must support, and a boot mouse's
  report. Downloaded from usb.org on 13 September 2026, and not kept.
- USB-IF, *Class Definitions for Communications Devices*, revision 1.2
  with errata and ECNs through 3 April 2025, and its *Subclass Specification
  for Ethernet Control Model Devices*, revision 1.2 - the class numbers, the
  Union and Ethernet Networking functional descriptors, the empty setting 0,
  the MAC string, the packet filter and the link's notifications (step 7).
  Downloaded from usb.org on 21 September 2026 as
  `CDC1.2_WMC1.1_012011_0.zip`, 4.0 MB, SHA-256 `25dd732a...aebcd`, to read,
  and not kept in the repository.
- QEMU 11.1.1's `usb-net`, used as a device and not read: what it offers is
  what the driver read from it.
- FreeBSD's `sys/dev/usb/controller/xhci.h`, BSD-licensed - read for one
  fact on 22 September, the values of an Endpoint Context's EP State
  (xHCI 1.2 6.2.3), when Intel's copy of the specification would not
  download; `reset_pipe` acts on that state. Nothing else is taken from it.
- QEMU 11.1.1, `hw/usb/dev-hid.c` and `hw/input/hid.c` - the mouse the check
  runs against, read for how it behaves: that it attaches at high speed with
  a four-byte packet every 8 ms, honours SET_PROTOCOL, clamps a report's
  movement to 127 and keeps the rest for the next, and folds movement into a
  report the guest has not read yet. Nothing is copied from it.
