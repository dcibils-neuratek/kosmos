# Android applications on Kosmos, how hard

Diego, 29 November 2026: "analyze how hard is to run android applications
in kosmos as we currently have linux sandboxes that can be used for this
purpose". He asked it once before, on 10 October ("can we create a virtual
machine environment to run android apps?"), and `roadmap.md` answered then
that the only fitting shape is a whole Android, Linux kernel and all, as a
guest - with no hypervisor yet to put it on. There is one now. This is the
analysis, for Diego to decide on. **Nothing here is built, and nothing here
is agreed.**

The short answer: **much easier than in October, because the hard half -
a hypervisor, a Linux guest with a disk, a screen, a keyboard, a pointer
and a network in a Kosmos window - exists.** The cheapest route is Waydroid,
Android in a container, inside the Linux sandbox that already runs Epiphany
in `cage`. Getting Android's launcher into a Kosmos window is a few weeks.
Getting it to feel like an Android phone is not: **graphics are the hard
part**, then more than one processor, then sound, and each is real work in
the monitor rather than in Android.

## What exists today, read from the code

| Piece | Where | State |
|---|---|---|
| Virtual CPUs and guest memory by capability | `kernel/vm.c`, `arch/aarch64/vcpu.c` (EL2), `arch/x86_64/vcpu.c` + `vmx.S` (VT-x) | built, V1-V2 and X1 |
| The monitor, one process a guest | `user/servers/vmm.c`, `vmm_arm.c`, `vmm_x86.c` | built |
| virtio-mmio transport | `user/servers/vdev.c` | built |
| A disk that keeps, a file in `/Sandboxes` | `vmmblk.c` | built, L1 |
| A screen: **virtio-gpu, 2D only** | `vmmgpu.c` - "3D, EDID, capsets: not offered" | built, L2 |
| Keyboard and an absolute tablet | `vmminput.c` | built, L3 |
| Network out through Kosmos's stack, ports in | `vmmnet.c` | built, S4 |
| Folders of `/Home` | `vmmfs.c` (virtio-fs) | built, S3 |
| The Linux window, `cage` running a setting | `user/bin/apps/linux.lua` (`--app`, `--memory`) | built, L4 |
| **Sound into the guest** | none: `vmm` offers no virtio-sound | missing |
| **More than one vCPU** | none: one vCPU; on x86 Linux is told `noapic nolapic acpi=off pci=off` (`vmm_x86.c`) | missing, L6 |
| **3D for the guest** | none in `vmm`; the host has `anv` on the M700 only (`state.md`, G7) and `lavapipe` everywhere | missing |
| Copy and paste | not yet | L5, missing |

**The limits that matter for Android**: a PC guest's RAM is at most 3 GB
(`x86dev.c`, `x86_boot`: "the RAM is over 3 GB"), and Linux gets 2 GB by
default (`linux.lua`, `MEMORY`). An x86 guest runs only on the M700 and the
ThinkPad, since QEMU's TCG does not emulate VT-x; an ARM guest runs under
QEMU's `virt` with `virtualization=on`, which is what the `arm-sandbox-*`
suites use in every gate.

## The routes

### (a) Waydroid in the Linux sandbox - recommended

Waydroid runs a whole Android userland (LineageOS 20, Android 13, built for
arm64 and x86_64) in an LXC container on a Linux host's own kernel. What it
asks of that kernel is **binder** (with binderfs), **memfd** (ashmem is gone
since Linux 5.18 and Android uses memfd), namespaces, and a Wayland
compositor for its screen. What it asks of the machine below that kernel is
nothing Android-specific at all - a screen, input, a network, a disk, and a
GPU if it is to be fast.

**The finding that decides this route, checked in the tree's own
downloads**: Alpine's netboot release 3.24.2, which the sandbox already
fetches (`build/downloads/alpine/`), ships two kernels, and they differ in
exactly the line that matters:

```
config-6.18.52-0-virt   # CONFIG_ANDROID_BINDER_IPC is not set
                        CONFIG_VIRTIO_MMIO=y (x86_64), =m (aarch64)
config-6.18.52-0-lts    CONFIG_ANDROID_BINDER_IPC=y
                        CONFIG_ANDROID_BINDERFS=y
                        CONFIG_ANDROID_BINDER_DEVICES="binder,hwbinder,vndbinder"
                        CONFIG_VIRTIO_MMIO=m
                        CONFIG_MEMFD_CREATE=y, CONFIG_PSI=y
```

Both architectures' `lts` kernels carry binder, as does `rpi` - the Pi 5's.
Both have `DRM_VIRTIO_GPU`, `SND_VIRTIO`, `UHID` and `VIRTIO_FS` as
modules. And `waydroid` is an Alpine package in `community`, with its
OpenRC service. **So the binder Android needs lives in the guest's Linux,
and Kosmos never sees it.** The sandbox boots `vmlinuz-lts` and its
`modloop-lts` instead of `virt`'s, and the rest of Waydroid is `apk add`,
the same first-run path L4 already takes for Epiphany.

What then runs is: the Linux window shows `cage` (`linux.lua --app`), and
`cage` runs `waydroid show-full-ui` instead of Epiphany. Decision 1 of
`linux.md` - "what `cage` runs stays a setting" - is exactly what makes
this a setting and not a redesign.

What this route costs: two Linuxes' worth of userland in one guest (Alpine,
then Android's own init, servicemanager, zygote, SurfaceFlinger), so memory
- Android 13 wants 2 GB of its own, and the guest needs 3, which is the PC
monitor's ceiling. And Waydroid's container network is a bridge with
`dnsmasq` and NAT inside the guest, which is one more hop than Epiphany has
but nothing Kosmos does.

**Risks on this route, to find out first**: whether the `lts` kernel boots
on the monitor's bare PC (no APIC, no ACPI, no PCI - it is a generic distro
kernel and should, but `virt` is the one that has been tried), and whether
`virtio_mmio.device=` on the command line still finds the devices when
`virtio_mmio` is a module loaded from the initramfs rather than built in.
Both are a boot away.

### (b) A whole Android as its own guest - not now

Android-x86 / BlissOS, AOSP's Cuttlefish, or the emulator's goldfish
images, booted by `vmm` directly, with Android's own kernel.

Each is built for a machine Kosmos's monitor is deliberately not:

- **Android-x86 and BlissOS** expect a PC - PCI for their virtio devices,
  ACPI, a local APIC and an IOAPIC, firmware and a bootloader. `vmm_x86.c`
  has none of the four and is proud of it (`sandboxes.md`: "No firmware,
  no PCI").
- **Cuttlefish** expects crosvm's device set - virtio-pci, vsock for half
  its HALs, gfxstream for graphics, a modem simulator - and its own
  bootloader.
- **goldfish/ranchu** expects the Android emulator, which is QEMU with
  Google's pipe devices.

So route (b) is either building a PC in the monitor (PCI, ACPI tables,
APIC, firmware) or building AOSP ourselves for virtio-mmio - a tree of
hundreds of gigabytes and hours a build, on a Mac with the disk
`full-disk-breaks-the-gate` already warns about. What it would buy: one
Linux instead of two, and Android's own kernel. That is not worth either
price while (a) needs neither, and **everything (a) adds to the monitor -
SMP, sound, 3D - is what (b) would need too**, so choosing (a) now loses
nothing if (b) is wanted later.

### (c) Android's runtime on Kosmos itself - rejected

Running ART, bionic and the framework as Kosmos processes, Binder in
Nebula or in a server, as Anbox once did on Linux or as the Android
Translation Layer project tries to do with Android's APIs. Rejected, for
the reason `design.md` §17 exists: Android is not a set of APIs over an
operating system, it is Linux - binder, futexes, `epoll`, memfd, cgroups,
SELinux, `fork` from zygote for every application. Hosting it means a Linux
personality at system level, which is the one thing Kosmos has said it will
never grow, and it would be years of chasing a moving target. The
principle protects Kosmos from becoming a worse Linux; that applies here in
full. **Emulating the whole phone in QEMU-style TCG** is rejected too, for
`virtualization.md`'s reasons: POSIX and glib, and a small fraction of the
machine's speed.

## The architecture question: ARM applications on x86 machines

Android applications are Java or Kotlin compiled to DEX, which ART runs on
any processor - **plus, in many of them, native libraries**, almost always
built for `arm64-v8a` only. Games, anything with a media engine, many
banking and messaging apps ship ARM `.so` files; an x86_64 build is rare
outside Google's own.

| Machine | Guest | ARM apps |
|---|---|---|
| M700, ThinkPad T14, Mac Pro (x86-64, VT-x) | Waydroid x86_64 | through a **native bridge**: `libndk_translation` (Google's, from the emulator and ChromeOS) or `libhoudini` (Intel's), installed into the image by a script, as Waydroid users do with `waydroid_script` |
| QEMU `virt` (AArch64) | Waydroid arm64 | native, but the whole guest runs under TCG - a test, not a speed |
| Raspberry Pi 5 | Waydroid arm64 | **native**, at EL2, no translation at all |

**The cost of translation**, honestly: there is no measured head-to-head,
only folklore - each translator runs some applications the other does not,
`libhoudini` is said to suit Intel processors and `libndk_translation` AMD
ones, and CPU-bound native code runs several times slower than native.
Java-only applications pay nothing. Both are proprietary binaries; they
would be fetched at setup time onto the guest's disk, never committed - the
same bookkeeping as JavaScriptCore's source (`w4.md`). On the Pi 5, the
target, the question disappears.

## Graphics - the hard part

Android draws everything through GLES (and, since 10, Vulkan):
SurfaceFlinger composes with it, every application's RenderThread draws
with it. There is no "2D framebuffer" mode for Android the way there is for
Epiphany. So the choices are:

| Path | Guest side | What Kosmos's side must do | Where |
|---|---|---|---|
| **Software: SwiftShader** | Waydroid's `ro.hardware.egl=swiftshader`, `ro.hardware.gralloc=default` - the documented setting for a VM without 3D | nothing new: the 2D virtio-gpu that exists | everywhere, today |
| Software: llvmpipe | Mesa in Android's vendor image, no GPU | nothing new | everywhere; Waydroid's default is SwiftShader for this case |
| **Venus** (Vulkan forwarded) | Mesa's `venus` driver in the guest; GLES on top by ANGLE or Zink | virtio-gpu **3D**: context-init, blob resources, a Vulkan capset, host memory mapped into the guest; and **virglrenderer's `vkr`** ported to Kosmos, running on the host's Vulkan | **the M700 only**, on `anv` |
| virgl (GL forwarded) | Mesa's `virgl` | virglrenderer on a host **GL** driver | nowhere: Kosmos has no host GL (only `anv` and `lavapipe`) |
| gfxstream | Google's guest encoders, as Cuttlefish | Google's host renderer, large C++ with its own dependencies, on host Vulkan | the M700 only, and more to port than venus |

**Venus is the only hardware path that fits what Kosmos has**, because the
host speaks Vulkan and nothing else, on the one machine with a GPU driver.
The ThinkPad's Iris Xe (Gen12) and the Mac Pro's FirePros have no Kosmos
driver (`gpu3d.md`'s table), so on those Android is software-drawn whatever
is built in the monitor.

**What frame rates to expect**, said as expectations to measure, not
claims:

- **SwiftShader on one vCPU** (what exists today): Android's launcher and
  settings draw, scroll and animate visibly below sixty - the guess is
  between ten and thirty frames a second at 1280x800, with stalls when an
  application starts. Usable to try things; not to like them.
- **SwiftShader on four vCPUs** (after L6/A4): SwiftShader spreads its
  work over threads, SurfaceFlinger and RenderThread are separate threads,
  so ordinary applications - mail, chat, maps, a reader - plausibly reach
  thirty to sixty. 3D games do not.
- **Venus on the M700's HD 530**: near what Linux gets on that GPU, which
  is a low-end 2015 GPU - light games playable, Android's UI smooth. Behind
  months of work.

**The copies, at software speed**: a frame goes guest RenderThread ->
SurfaceFlinger -> Waydroid's Wayland buffer -> `cage` (pixman) ->
virtio-gpu transfer -> `vmm`'s copy into the screen region -> the window's
blit -> the compositor. Five copies of 4 MB at 1280x800 is about 1.2 GB a
second at sixty frames - affordable on the M700, but worth taking out
later: `cage` in direct scanout, and the region mapped where the guest's
resource already is.

## Everything else Android needs

- **Input.** The tablet `vmminput.c` already offers arrives in Android as
  a mouse through Wayland, which Android applications accept as touches on
  the whole; the keyboard works as Epiphany's does. What is missing is
  multi-touch (pinch, two-finger rotate) - a second virtio-input device
  speaking multi-touch, fed from a trackpad when Kosmos has one. Not first.
- **Sound.** **None today**, for Linux either (`linux.md`: "Not in the
  first version: sound"). Needed: a **virtio-sound device in `vmm`**, its
  PCM in a single-producer single-consumer ring the audio server reads -
  *control by message, data by shared memory*, like every period in Kosmos
  - and PipeWire or PulseAudio in the guest, which Waydroid's audio HAL
  speaks to. Kosmos already has a virtio-sound *driver* for QEMU's device
  (`hal/pc/snd_bind.c`), so the protocol is known here; the device side is
  new. It serves Linux as much as Android.
- **Network.** Works as Epiphany's does: Waydroid's bridge and NAT inside
  the guest, out through `vmmnet.c` and Kosmos's stack.
- **Storage.** Waydroid's system and vendor images (roughly a gigabyte
  together) and Android's userdata live on `/Sandboxes/linux.img`, the
  32 GB disk decided for Linux. A second disk for Android is a choice, not
  a need. APKs from Kosmos: `/Home/Downloads` is shared already, so
  `waydroid app install` on a file there is the first "install from
  Tracker".
- **Google Play and Google's services.** Waydroid offers images with GApps;
  the Play Store then works once the device's Android ID is registered with
  Google as an uncertified device, for a person's own use. What does not
  work, and cannot be made to: **applications that check Play Integrity** -
  banking, some streaming in high definition, some games - refuse an
  uncertified device, in every Android VM. The alternatives are microG and
  F-Droid or Aurora Store. This is a technical reality, not a licence
  objection.
- **Clipboard.** Waydroid hands the clipboard to the Wayland session; with
  L5 (Linux's copy and paste, not yet built) Kosmos's clipboard reaches it
  through the same door.
- **One screen, or a window per application.** First, **one Android screen
  in one Kosmos window**, as Linux is. Waydroid has a multi-window mode
  (`persist.waydroid.multi_windows`), each application a Wayland window -
  but in the guest, so a Kosmos window each would need the guest compositor
  to give each toplevel a virtio-gpu scanout of its own (virtio-gpu allows
  up to sixteen) and the monitor a region per scanout, or a Wayland bridge
  across the sandbox. Both are new; the first is the smaller. And separately,
  cheaply: a Kosmos launcher per Android application, running
  `waydroid app launch <package>` in the one window.

## The principles

All of it is inside a sandbox, so most of them are not touched at all, and
the reasons are worth saying rather than assuming:

- **No POSIX personality at system level** - respected. Binder, memfd,
  LXC, `fork` from zygote: all in the guest's Linux kernel. Nebula learns
  nothing new on route (a); the monitor learns devices.
- **Capabilities** - respected, and this is the point of the sandbox:
  Android gets the folders it is handed, a network only if asked, and
  nothing of `/Home` it was not given. Android's own permission system runs
  inside that.
- **Control by message, data by shared memory** - the screen is a region
  today; sound must be a ring, never a period in a message; venus's command
  streams and blobs are shared memory by their design.
- **Kits supply, applications orchestrate** - every new piece is the
  monitor's and serves every sandbox: SMP, sound and 3D make Linux better
  as much as Android. The Android application, if it is one, is
  `linux.lua` with another setting, or a thin window beside it - not a
  second copy of the Linux window.
- **C for what runs for another process** - the devices are C, in `vmm`.
- **Ported POSIX code** - venus's host half is virglrenderer, POSIX C. It
  would link `runtime/posix/` as ported code may (§17.1), and should run in
  a process of its own per guest, as crosvm keeps its GPU device apart -
  a guest's malformed command stream crashing a renderer, not the monitor.
  That is a decision when it comes.
- **Responsiveness** - a guest is a few threads at NORMAL like any program;
  Android cannot take the desktop's band.

## The steps

Each with what it proves, what exists, what is new, and a rough size.
**Q** marks a step that can be checked under QEMU first (*simulate, don't
wait*): the ARM sandbox under TCG with EL2.

1. **A1 - binder in the guest (Q, small: days).** Boot the sandbox with
   Alpine's `lts` kernel and `modloop-lts` instead of `virt`'s, on both
   machines' monitors: `/dev/binderfs` mounted, `binder` listed, the
   devices found through `virtio_mmio` as a module. Proves the one kernel
   question. New: a kernel choice in `tools/alpine.py` and the sandbox's
   image; nothing in Kosmos. The control: the `virt` kernel, no binder.
2. **A2 - Android boots, headless (Q, a week).** `waydroid` and its
   dependencies installed by the first run, the arm64 image fetched and
   held to its sums, `waydroid session start`, and
   `sys.boot_completed=1` read back over the console. Proves binder, LXC,
   memfd and the container's network on Kosmos's devices. Guest RAM to
   3 GB. Risk: how long Android boots under TCG - possibly many minutes;
   if so, a long suite outside the gate, like Epiphany's.
3. **A3 - Android's screen in the window (Q, a week).** `cage -- waydroid
   show-full-ui` as the Linux window's application, SwiftShader set;
   the launcher's pixels seen in the screen region, a click on an icon
   opening its application. Exists: L2-L4 entire. New: the setting, and a
   check.
4. **A4 - on the M700 (days, then a measurement).** The x86_64 image under
   VT-x: time to the launcher, frames a second scrolling Settings at
   1280x800, on one vCPU. **This is the decision point**: if one core is
   bearable, go on; if not, A5 before anything else.
5. **A5 - more processors (Q for ARM, two to four weeks).** L6, which
   Linux wanted already: on ARM, PSCI `CPU_ON` and a redistributor per vCPU
   in the emulated GICv3; on x86, a local APIC per vCPU (timer, IPIs) and an
   IOAPIC in `vmm_x86.c`, dropping `noapic nolapic`. A vCPU a thread. The
   largest single piece of monitor work here, and the one that most changes
   how Android feels in software.
6. **A6 - sound (Q, one to two weeks).** virtio-sound in `vmm`, playback
   first, PCM in a ring into the audio server; PipeWire in the guest. Linux
   gains sound at the same moment.
7. **A7 - ARM applications on x86 (the M700, days).** The native bridge
   added to the x86_64 image at setup; an arm64-only APK run; translated
   against native measured on one application that ships both.
8. **A8 - Android as Kosmos sees it (a week or two).** Android in the
   Deskbar (drawn first: a mockup, as every app is), APKs installed from
   `/Home/Downloads` and Tracker, a launcher per installed application,
   F-Droid; L5's copy and paste. Google's services per D4.
9. **A9 - 3D by venus (the M700 only, months).** virtio-gpu's 3D half in
   `vmm` (context-init, blob resources, the Vulkan capset, host-visible
   memory given to the guest as a region), virglrenderer's `vkr` ported on
   `anv` in a process of its own, Mesa's `venus` and ANGLE in the guest.
   The riskiest step by far: nobody has run venus on a host that is not
   Linux, and the M700's Gen9 is the only GPU it could use.
10. **A10 - a window per Android application (later, if wanted).** A
    scanout per toplevel, a region per scanout, a Kosmos window each.

**Size, honestly**: A1-A4 a month, giving Android in a Kosmos window,
software-drawn, on one core. A5-A8 about two more, giving something a
person could use for ordinary applications. A9 is a project of its own, the
size of G6-G7 again.

**The riskiest unknowns**, in order: how Android feels in SwiftShader on
the M700 (A4 answers it, cheaply); whether venus can be made to run on
Kosmos's `anv` (A9, expensive to answer); Play Integrity, which cannot be
answered and should be expected to fail.

## Recommendation

**Route (a), Waydroid in the Linux sandbox, built to A4 and then decided
again on the M700's number.** It reuses everything L1-L4 built, needs no
change to Nebula, keeps Android inside a sandbox where the principles say
it belongs, and every piece added after it - more processors, sound, 3D -
is the monitor's and makes Linux better too. Route (b) is deferred, not
rejected: nothing (a) builds is wasted if it is ever wanted. Route (c) is
rejected.

## For Diego to decide

1. **D1 - the route.** Proposed: **(a), Waydroid inside the Linux
   sandbox**, the `lts` kernel for binder; (b) deferred; (c) no.
2. **D2 - one Linux or two.** Android in the same sandbox and disk as
   Epiphany (a setting of the Linux window), or a sandbox and a
   `/Sandboxes/android.img` of its own. Proposed: **its own sandbox and
   disk**, the same image and devices - so Epiphany and Android can run at
   once, and a broken Android is deleted without touching Linux. Memory:
   3 GB of the M700's 8 for Android, 2 for Linux.
3. **D3 - graphics.** Proposed: **SwiftShader now**; venus (A9) decided
   after A4 and A5 have said what software is worth. Not virgl or
   gfxstream.
4. **D4 - Google's services.** GApps (the Play Store, registered as an
   uncertified device; Play Integrity applications will not run), microG,
   or none with F-Droid. Proposed: **F-Droid first, GApps as an option at
   setup**, since it is Diego's machine and his account.
5. **D5 - ARM applications on the PCs.** Proposed: **`libndk_translation`
   at setup**, fetched and not committed; `libhoudini` as the alternative
   for an application that refuses it. On the Pi 5, nothing.
6. **D6 - one window or one per application.** Proposed: **one Android
   screen in one window**, with a Kosmos launcher per Android application;
   a window each (A10) later if the single screen is the thing that
   bothers.
7. **D7 - when.** After what is in the queue, and A5 (L6, more
   processors) and A6 (sound) are worth doing for Linux whatever is decided
   here. Proposed: A1-A3 under QEMU as a lane-sized piece when the queue
   allows, A4 on the M700 straight after.
