# Android applications on Kosmos, how hard

Diego, 29 November 2026: "analyze how hard is to run android applications
in kosmos as we currently have linux sandboxes that can be used for this
purpose". He asked it once before, on 10 October ("can we create a virtual
machine environment to run android apps?"), and `roadmap.md` answered then
that the only fitting shape is a whole Android, Linux kernel and all, as a
guest - with no hypervisor yet to put it on. There is one now. This is the
analysis, for Diego to decide on. **Agreed the same night** (Diego: "Also
the android app a support with waydroid per your suggestion"): route (a)
and D1-D7 as proposed below - Waydroid in a sandbox and disk of its own,
SwiftShader, F-Droid first and GApps offered at setup, `libndk_translation`
on the PCs only - on an ARM machine Android's arm64 image runs ARM
applications as they are, with nothing translated (Diego: "If kosmos is
running on arm then no need for translation") - one Android screen in one window - and A1-A3 started under QEMU
by a lane. A1-A3 are written and not yet booted (*A1-A3, written*).
**Started again on 11 December 2026** (Diego: "Ok let's start with
android apps in kosmos"): A2 and A3 run under QEMU, then A4 on the M700.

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
**The second is answered, from the kernels' own configurations, and the
answer is no** (29 November, A1): x86-64's `lts` is built without
`CONFIG_VIRTIO_MMIO_CMDLINE_DEVICES` and without `CONFIG_OF`, so it has no
way to hear where the devices are - the monitor names them on the command
line (`vmm_x86.c`) because a PC sandbox has no device tree and no ACPI.
ARM is untouched by this: there the monitor writes a device tree, which
`lts` reads like `virt` does. What it costs, and the choices, are under
*A1-A3, written*, below.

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

- **Input.** The pointer reaches Android as a touchscreen. A window
  started with `--pointer touch` has the sandbox's second virtio-input
  device say it is a "Kosmos touchscreen" (`vmmscreen.h`'s `pointer`, read
  by `vmminput.c` when Linux asks), and sends a left press as a finger
  down, a move while it is held as a drag, and the release as the finger
  lifted. As a tablet it arrived through Waydroid as a mouse, and Android
  runs a mouse in `POINTER` mode, placing it by relative steps from where
  it began: the pointer drifted off the screen, and a click pulled the
  notification shade down rather than pressing an icon (`testing.md`
  18.1252). The keyboard works as Epiphany's does. The wheel is not
  carried yet, since a touchscreen has none; nor is multi-touch (pinch,
  two-finger rotate), which wants a device speaking multi-touch, fed from
  a trackpad when Kosmos has one.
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
- **Storage.** Android's userdata lives on a disk of its own,
  `/Sandboxes/android.img` (D2). Waydroid's system and vendor images -
  2.4 GB unpacked, 1.06 GB as the zips Waydroid publishes - travel in the
  sandbox's image, beside its kernel and modloop, and Waydroid reads them
  from there through the image's share; they are never copied onto the
  disk (*A1-A3, written*). APKs from Kosmos: `/Home/Downloads` is shared already, so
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
   bearable, go on; if not, A5 before anything else. **Built, not run,
   0.12.358**: `tools/linuxkernel.py --arch x86_64` builds the kernel
   (debug info off, which took about 20 GB across its modules), and
   `tools/packages.py` makes `alpine` and `android` for a PC. `alpine`
   is installed first: installing it again replaces its folder, and
   `android/` with it. **Run on the M700, 0.12.370** (`testing.md`
   18.1268): the launcher 129 s after the start, about 33 frames a second
   on the home screen and 16 to 33, about 24, scrolling Settings, with
   gaps up to half a second. Whether one core is bearable is Diego's.
5. **A5 - more processors (Q for ARM, two to four weeks). ARM built in
   0.12.357 (`testing.md` 18.1255); Android on four still slow under Apple's
   hypervisor, the cause open.** L6, which
   Linux wanted already: on ARM, PSCI `CPU_ON` and a redistributor per vCPU
   in the emulated GICv3; on x86, a local APIC per vCPU (timer, IPIs) and an
   IOAPIC in `vmm_x86.c`, dropping `noapic nolapic`. A vCPU a thread. The
   largest single piece of monitor work here, and the one that most changes
   how Android feels in software.

   **A5 on x86-64 next, 13 December 2026** (Diego, shown A4's numbers on
   the M700 - 24 frames a second scrolling Settings on one processor, with
   pauses up to half a second: "yes do A5 first", "i want to use it fast
   in m700"). The steps, each tried on the M700, since QEMU's TCG has no
   VT-x and the Mac cannot run an x86 guest:

   - **A5a, the models** (`x86dev.c`, held on the Mac by
     `tools/test_x86dev.c` as the 8259 is): a local APIC - its ID, TPR,
     EOI, the ISR and IRR, the spurious vector, the ICR, and the LVT timer
     one-shot and periodic - and an IOAPIC with its 24 redirection entries,
     edge and level, and remote IRR.
   - **A5b, Nebula**: VT-x's unrestricted guest, where the processor has
     it, and a flag on `SYS_VCPU_RUN` that enters a vCPU in real mode at
     the page a SIPI names - how Linux starts a processor.
   - **A5c, one processor on the APIC**: an MP table in the guest's low
     memory (no ACPI), `noapic nolapic` dropped, CPUID saying there is an
     APIC, the local APIC's and the IOAPIC's pages answered by EPT exits,
     and the timer the local APIC's: the same Android, booted that way.
     **Built in 0.12.371** (`testing.md` 18.1269): four starts of four on
     the M700 reached Running, 88 to 102 s from `open`, on one processor.
   - **A5d, more processors**: INIT and SIPI from the ICR starting the
     others, an IPI kicking the vCPU it is for (`SYS_VCPU_KICK`), a vCPU a
     thread, and `processors` no longer forced to 1. Measured on the M700
     with two and four, against A4's one. **Built in 0.12.372**
     (`testing.md` 18.1270): from `open` to Running, twice each on one
     boot, 113 and 115 s on one processor, 79 and 78 on two, 50 and 66 on
     four, 52 and 62 on eight. Four is as far as it goes for now: past it
     the vCPUs wait on each other at the monitor's one lock, and on
     drawing done by the processor until A9.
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
   **Widened on 13 December 2026** (Diego: "A7 yes", to it proposed under
   that name): a feature of every Linux sandbox, Alpine's as much as
   Android's, with only ANGLE Android's own (`roadmap.md`).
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

## The Android package (12 December 2026)

Diego, 12 December 2026: "I want the entire Android on kosmos to be an
installable optional package in kosmos". So Android is one package,
`android`, made by `tools/packages.py` from `user/installed/Android/`:

- **What it holds:** the Android application, `android.lua`, and
  LineageOS 20's `system.img` and `vendor.img`, in `/Home/Apps/Android`.
  It depends on `alpine`, the sandbox image Android boots in.
- **What the application does:** it opens the Linux window with Android's
  settings: Waydroid in `cage` at 1280x800, 3 GB, the pointer as a
  finger, and Android's own disk, `/Home/Sandboxes/android.img`. Options
  given to it reach the window first, so a suite can name a local
  repository.
- **How Linux finds the images:** the window's `--android FOLDER` shares the
  package's folder with the guest as `/kosmos/android`. The session points
  Waydroid at it, and at `/kosmos/image/android` only when the package's
  folder is not there.
- **Optional:** `tools/installed.py` keeps it off disks and sticks
  (`OPTIONAL`). It is on a machine when someone installs it, and removing
  it removes all of Android but its disk.
- **The suites** install it the way the package does and open the Android
  application, so the path they prove is the one a person takes.

**The scroll wheel** (0.12.359). Android's pointer is a touchscreen,
which has no wheel, and a second device would not help: Android counts a
device with only a wheel as nothing, and a whole mouse scrolls where its
own pointer is, not where the wheel turned. So the Linux window makes each
notch a finger: pressed where the pointer is, moved 96 pixels over six of
its passes, held still a tenth of a second and lifted. Android's velocity
tracker takes a finger that stopped for more than 40 ms as still, so the
list scrolls by the drag and does not fling. A turn toward the person moves
the finger up and the list down, as a wheel does; more notches during a
drag lengthen it. `run_android_window.py` turns three notches over Settings
and measures 182 pixels, and the list at rest.

**An APK dropped on the window** (0.12.360). Files dropped from Tracker
on the Android window, and the window's `--install PATH`, take one door:
an `.apk` is copied into `/Home/Downloads` under a `.part` name and then
renamed, so the guest never sees half of one. Asked before Android is up,
it waits for the watcher's first word. The watcher looks in Downloads on
every pass, ten seconds apart, installs what it has not seen with
`pm install`, and remembers each by name and size in `/var/lib/kosmos-apks`
on the disk, so a restart installs none again and a failed one is not
tried until it changes. It says `installed NAME` or why not, and the
window posts that as a notification. `android --install PATH` is the door
Tracker's Open with Android will use (`androidapp.md`, feature 5).

Still outside the package: Waydroid's Alpine packages, which the first
start installs from Alpine's servers, as the Linux window's own do. The
Android application as drawn (`docs/androidapp.md`, AA1-AA5) replaces the
small one inside the same package.

## A1-A3, written (29 November 2026)

**A1 runs in the gate since 0.12.161** (`arm-sandbox-androidbinder`,
`testing.md` 18.1068). A2 and A3 are written and not yet run: each is an
hour or more under TCG and wants about 10 GB of this Mac's disk, which had
7.9 GB free that night.

Written by a lane under QEMU's ARM machine, and not booted yet: the main
session runs them (*For the main session*, below). What each piece is, and
what was found on the way, read from the files themselves.

**The kernel needed no download.** Alpine's 3.24.2 netboot tarball, which
`tools/alpine.py` already fetches and holds to its sum, carries
`vmlinuz-lts`, `initramfs-lts` and `modloop-lts` beside `virt`'s, for both
architectures. Its `config-6.18.52-0-lts` has `ANDROID_BINDER_IPC=y`,
`ANDROID_BINDERFS=y` and `ANDROID_BINDER_DEVICES="binder,hwbinder,vndbinder"`;
`EROFS_FS`, `OVERLAY_FS`, `BRIDGE`, `VETH`, `NF_TABLES` and `NF_NAT` as
modules, all in `modloop-lts`; and the namespaces, cgroups, seccomp and
`MEMFD_CREATE` LXC and Android ask for. The arm64 `vmlinuz-lts` is the same
EFI zboot wrapping as `virt`'s, 40 MB unwrapped.

**Two things `lts` does differently**, and how each is met:

- **Its built-ins.** `lts` builds the framebuffer and the backlight into
  the kernel on both machines, and DRM and `i2c-core` too on x86-64, where
  `virt` has them as modules. `alpine.py` reads the initramfs's own
  `modules.builtin` and leaves a module out when the kernel already has it,
  so one list of modules serves both kernels. This replaces the x86-64
  special case for `virtio_mmio`, which is in `virt`'s `modules.builtin`
  there.
- **Its devices on a PC.** On ARM the monitor's device tree names them and
  `lts` finds them. On x86-64 `lts` has no `VIRTIO_MMIO_CMDLINE_DEVICES` and
  no device tree support, and the monitor offers no ACPI, so the kernel
  would boot and find no disk, network or screen. `alpine.py --arch x86_64
  --kernel lts` refuses, saying why. **This is A4's first problem**, before
  anything is measured on the M700. The ways out, for Diego to choose
  between when A4 comes: a kernel built here from `virt`'s configuration
  with binder added - one `make` of Linux, kept in `build/downloads` like
  the other ported sources; or ACPI in `vmm_x86.c`, a DSDT naming each
  device as `LNRO0005`, which `virtio_mmio` matches - more work in the
  monitor, and it would let any distribution kernel boot there.

**Android's images travel in the sandbox's image.** Waydroid would fetch
them itself, 1.06 GB of zips unpacked to 2.4 GB on the guest's disk; on
Kosmos that is every block a `diskfs` transaction, and under TCG hours.
So `tools/android_image.py` fetches the two zips on the Mac, holds each to
the SHA-256 Waydroid publishes for it (its OTA channel's `id`, which
Waydroid's own `images.py` checks a download against), unpacks
`system.img` and `vendor.img`, and they go in the image's `android/`
folder. The session points Waydroid at them through its *preinstalled
images* path, `/etc/waydroid-extra/images`, and reads them through the
image's share where they are. When an image has no `android/system.img`,
the session lets Waydroid fetch from its servers instead, with a
`channels.cfg` from `android/` when one is there - that path is written,
and no suite uses it yet.

The pins, read from `ota.waydro.id` on 11 December:

| | Zip | Bytes | SHA-256 | Image inside |
|---|---|---|---|---|
| system | `lineage-20.0-20260927-VANILLA-waydroid_arm64_only-system.zip` | 733,009,660 | `a7806741...b7a95031ca5b35c40620b6273ccd` | `system.img`, 1,633,239,040 |
| vendor | `lineage-20.0-20261022-MAINLINE-waydroid_arm64_only-vendor.zip` | 77,356,908 | `b634f637...ca9a538a17282f25af04b44cc` | `vendor.img`, 235,610,112 |

The sums are given whole in `tools/android_image.py`.

**`arm64_only`, and not `arm64`** (11 December). The pins were the
`waydroid_arm64` builds until A2 ran under Apple's hypervisor. An M-series
core has no AArch32, and that build's `boringssl_self_test32_vendor` is a
32-bit program with `reboot_on_failure`: Android shut itself down five
seconds into every boot. The `arm64_only` builds are the same releases
without 32-bit programs, and Waydroid's own `arch.py` asks for them on
such a processor. They run on every AArch64 core and give up only
32-bit-only applications (`decisions.md`).

**Waydroid's packages**, from Alpine 3.24's index as kept on the Mac:
`waydroid` 1.6.2-r0 in `community` depends on `dnsmasq gbinder-python
iptables kmod lxc py3-dbus py3-gobject3 py3-pyclip python3`; with the
session's own packages and `dbus` that is 129 packages, 113 MB to fetch,
326 MB installed. `tools/alpine_repo.py` resolves and serves them as it does
Epiphany's.

**The session** (`tools/alpine.py`, `ANDROID`): on a disk with `waydroid`
on it, and only there, it mounts `/run` in memory and cgroup2 for LXC, loads
the modules Waydroid's network and root want, starts the system bus,
runs `waydroid init` once and sets `ro.hardware.egl=swiftshader` and
`ro.hardware.gralloc=default` in `waydroid.cfg`'s `[properties]` -
Waydroid's own documented setting for a machine without 3D - then starts
the container service and waits for it on the bus before `cage` starts.
`cage` then runs what the window was given: `waydroid session start` for
A2, `waydroid show-full-ui` for A3; both make the session themselves. A
watcher asks Android for `sys.boot_completed` every ten seconds and says
`kosmos-android: booted` on the console when it is 1, which the Linux
window passes on. With `.kosmos-android-tell` in Linux's Downloads it also
says the display's size, the launcher's icons with their bounds (by
`uiautomator dump`), and the activity in front each time it changes.
Linux's disks, without Waydroid, run exactly as before.

**Nothing in Lua changed.** The Linux window already takes `--app`,
`--packages`, `--repo`, `--memory` and `--disk`; it names its image
`alpine`, so the suites give Android's image that name on their own
`/Home`.

### What to expect under TCG

- **A1**: two boots of a task, about two to four minutes in all. `lts`
  is a larger kernel than `virt` and probes more on the way up.
- **A2**: the first run makes a 2 GB disk (about five to eight minutes, by
  the browser suite's rate), installs 129 packages (ten to twenty minutes:
  the browser's 277 took most of its hour), then boots Android. That boot
  is the unknown: on real hardware Waydroid's LineageOS 20 is up in 20 to
  40 seconds, and the machine here runs Linux under Kosmos's EL2 on one
  emulated core with SwiftShader, where 20 to 50 times slower is likely -
  so ten minutes to an hour. **Half an hour to an hour and a half in
  all**, which is why it is outside the gate. The suite waits two hours
  for the boot before it gives up.
- **A3**: A2 and then SwiftShader drawing the launcher, `uiautomator` and
  `dumpsys` on the same core: an hour or more.
- **The first run on a Mac** also fetches the 1.06 GB of zips and unpacks
  them; after that they are kept in `build/downloads/waydroid`. Each run's
  `/Home` image is about 5.5 GB in the scratch directory, since
  `system.img` is in it, so about 10 GB free is wanted.

### The risks, plainly

- **Never booted.** Every piece is read from its source - the kernels'
  configurations and `modules.builtin`, Waydroid 1.6.2's own Python, the
  OTA listings - and none of it has run. The likeliest places to fail
  first are below.
- **2 GB files through `/Home`.** The host's `kfs.lua` reads each file whole
  into a string to put it on the disk image, so `system.img` is a 2 GB Lua
  string on the Mac; and inside, Waydroid loop-mounts it over virtio-fs
  (`vmmfs.c`), whose reads beyond 2 GB and 4 GB offsets have not been
  exercised by anything before.
- **Waydroid's network is not optional.** Its container start runs
  `waydroid-net.sh` and fails if it fails: a bridge, `dnsmasq`, and NAT by
  `nft` or `iptables`. The modules are loaded first; whether busybox and
  `kmod` find every one `nft` asks for is untried.
- **The system bus** needs the `messagebus` user, which `dbus`'s install
  script makes - inside `apk add --root`, which has run Epiphany's scripts
  but never `dbus`'s.
- **lmkd and PSI.** `lts` has `PSI_DEFAULT_DISABLED=y`, so `/proc/pressure`
  is missing unless the kernel line says `psi=1`, and the monitor's line
  takes only `kosmos.*` words. Android's low-memory killer then falls back
  or complains; whether that stops a boot is not known.
- **The click.** `uiautomator` is in AOSP's base system and should be in
  LineageOS's; if it is missing the suite fails saying so, and a fixed
  position for a launcher icon would be the fallback. A press and release
  under TCG could arrive far enough apart to be a long press; the suite
  presses Back and tries once more.
- **x86-64** (A4) cannot use Alpine's `lts` at all, as above.

## For the main session (A1 folded in, 0.12.161)

**Files**: `tools/alpine.py` changed; new `tools/android_image.py`,
`tools/android_suite.py`, `tools/run_android_binder.py`,
`tools/run_android_boot.py`, `tools/run_android_window.py`; this section.

**The suites**, each on the ARM image the `arm-sandbox-*` suites use:

    python3 tools/run_android_binder.py build/kosmos.elf     # A1, minutes
    python3 tools/run_android_boot.py build/kosmos.elf       # A2, about an hour
    python3 tools/run_android_window.py build/kosmos.elf     # A3, an hour or more

- `run_android_binder.py` proves the one kernel question: with `lts`,
  binderfs mounted and `binder`, `hwbinder`, `vndbinder` made, its devices
  found with `virtio_mmio` a module; with `virt`, the control, no binder.
  Short enough for the gate - as `arm-sandbox-androidbinder`, beside
  `arm-sandbox-linux` in `tools/gate.py`, with its subjects in
  `tools/suite_subjects.py`, if that is wanted.
- `run_android_boot.py` proves Android boots on Kosmos's devices: Waydroid
  set up from this Mac, `sys.boot_completed` 1, memfd and SwiftShader as
  decided, and Android's network reaching Kosmos's gateway.
- `run_android_window.py` proves the screen and the pointer: the launcher's
  pixels in the window, an icon clicked and its application in front.
- Both long ones keep the serial line and Waydroid's own logs in
  `build/gate/arm-android-*`, and say every `kosmos-android:` line when
  they fail.

**The ordinary sandbox suites need running too**, since every image's
initramfs changed: `/init` now carries the image's folder into the root
when it holds `android/`, and `kosmos/android.sh` is in every initramfs,
read only on a disk with Waydroid. `arm-sandbox-linux`, `arm-sandboxwin`,
`arm-sandbox-linuxwin` and `arm-sandbox-linuxsetup` should pass unchanged.

**Changes in Lua the lane did not make**, for when Android is a thing a
person opens and not only a suite:

- `user/bin/apps/linux.lua`: `--image NAME` (it says `alpine`, in `IMAGE`
  and `s.image`) and `--name NAME` (its sandbox is always `linux`, and a
  second window looks for the title `Linux`) - so Android's image and
  `/Sandboxes/android.img` run as a sandbox of their own beside Linux, as
  D2 decided. Its setup panel's third step says "Alpine and the browser",
  which for Android should say Waydroid.
- `user/lib/sandboxes.lua`: if lmkd turns out to need it, a way to put
  `psi=1` on the guest's kernel line; today a word must be `kosmos.NAME=`.
- Installing the image as a package (`pkg install android`) is A8's, with
  the 2.4 GB of images in it.

## Why `system_server` dies (11 December 2026)

A2 stopped at the same place under Apple's hypervisor and under TCG:
`system_server`'s `android.display` thread dies about seven seconds after
it starts, at `ActivityThread.acquireProvider`, with a tombstone saying
"signal 0 (SIGSEGV)" and no fault address.

**The fault itself is normal.** Android 13 starts the display service
before it publishes the activity manager. `DisplayModeDirector` asks
`DeviceConfig` for the default peak refresh rate. That asks the settings
provider, so `acquireProvider` calls `ActivityManager.getService()`, which
is still null. The call sits in `catch (Exception)` with the comment "Do
nothing": every Android device throws this `NullPointerException` at boot.

**What fails is the step that makes it an exception.** ART compiles a
null check as a plain load and catches the SIGSEGV. Its handler first
checks that the fault is in Java code by reading the method's class with
`process_vm_readv` on its own process (`SafeCopy`). With
`-verbose:signals` on, ART logged "Checking for generated code", "not a
class", and "Caught unknown SIGSEGV in ART fault handler - chaining to
next handler". So the copy failed, the fault went to the crash handler,
and the process died.

**`process_vm_readv` is not in the kernel.** Alpine's `lts` configuration
has `# CONFIG_CROSS_MEMORY_ATTACH is not set`, on both architectures.
Distributions that run Waydroid have it on. No Alpine kernel has both it
and binder: `virt` has neither, and `asahi` has it without binder, built
for 16 KB pages.

So A2 needs a kernel that Alpine does not ship. The ways to get one are
under *For Diego to decide*, D8.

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
8. **D8 - the sandbox's kernel for Android** (11 December 2026, from *Why
   `system_server` dies*). **Decided 11 December: Linux built here.** Alpine's `lts` lacks `process_vm_readv`, which
   ART needs for every null check. Proposed: **Linux built here**, from
   the source of Alpine's `lts` release with its configuration and
   `CONFIG_CROSS_MEMORY_ATTACH=y` added, the source fetched into
   `build/downloads` and pinned by its sum. The same build answers A4's
   x86-64 problem (binder added to `virt`'s devices). The alternative is
   Debian's arm64 kernel, which has both options, with its modules put into
   the Alpine image: a download with no build, but a second distribution's
   kernel and module layout to keep in step.

