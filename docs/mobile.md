<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->

# Kosmos on a phone

Diego, 24 December 2026: "ANALYZE the effort to convert kosmos into a mobile
OS for devices like samsung S9 plus google pixel phones and others which we
could root and install kosmos OS", with the interface reworked for touch and
a working prototype in HTML.

This is the analysis. The prototype is `mobile-astra.html`, which continues
October's design (`mobile.html`), and the parts are drawn in
`mobile-architecture.png`. `mobile-phone.html` is a version to use on a real
phone (section 9). October's plan, P0 to P6, is in `roadmap.md`
(*Kosmos Mobile, on ARM phones*). Nothing here is agreed to be built.

## In short

- **It can be done, and the phone to do it on is a OnePlus 6T or 6.** Linux
  already describes its screen, touch, storage, USB, Wi-Fi and battery in
  code we can read.
- **A desktop on that phone's screen is a large piece of work of a kind we
  have done before.** A phone with touch, files and a cable to the Mac is
  several more. One to carry every day is far beyond that, and calls may
  never come.
- **The S9+ is a poor first phone.** Linux barely starts on it, we found no
  way to try a system without writing it to the phone, and unlocking it burns a fuse for
  good. The model sold in Latin America may not unlock at all.
- **Pixels split in two.** The 3a is a good second choice. From the 6 on,
  Linux has no driver for their screen controller, touch, graphics or Wi-Fi.
- **The touch interface needs no phone.** It can be built in QEMU and tried
  with real fingers on the Surface Go, which boots Kosmos today.
- **After Release 1.** The first two steps also serve the Surface Go and the
  Raspberry Pi 5, so they are worth having if no phone ever follows.

## 1. Which phones

### Rooting, and an unlocked bootloader

*Rooting* means becoming the administrator inside Android. Android is still
the system, its kernel still runs, and Kosmos gains nothing from it.

*Unlocking the bootloader* means the small program that starts the phone
agrees to start a system its maker did not sign. Kosmos replaces Android, so
this is what it needs. A phone can be rooted and still be no use to us.

The usual way is a switch in Android's developer options, then `fastboot
flashing unlock` from a computer. It erases the phone
([Android](https://source.android.com/docs/core/architecture/bootloader/locking_unlocking)).
Unlocking a phone from its *carrier* is something else and does not help:
Pixels sold by Verizon stay locked
([CalyxOS](https://calyxos.org/install/verizon/)).

### The candidates

| Phone | Unlocks | What Linux itself has | Verdict |
|---|---|---|---|
| **OnePlus 6 and 6T** (Snapdragon 845) | Yes, by `fastboot`. The T-Mobile 6T needs a code [from OnePlus](https://www.oneplus.com/unlock_token); whether that page still answers is not known | Screen, touch, storage, USB, Wi-Fi, Bluetooth, battery, charger ([source](https://raw.githubusercontent.com/torvalds/linux/master/arch/arm64/boot/dts/qcom/sdm845-oneplus-common.dtsi)) | **First** |
| **Pixel 3a** (Snapdragon 670) | Yes, unless a carrier locked it | Screen, touch, storage, USB, serial. No Wi-Fi or Bluetooth entry ([source](https://raw.githubusercontent.com/torvalds/linux/master/arch/arm64/boot/dts/qcom/sdm670-google-common.dtsi)) | Second |
| **Pixel 3 and 3 XL** (Snapdragon 845) | The same | Screen on the 3, Wi-Fi, Bluetooth. Touch is only a placeholder ([series, December 2025](https://lkml.iu.edu/hypermail/linux/kernel/2512.1/05818.html)) | Behind the 6T, which has the same chip |
| **Pixel 6 and later** (Google Tensor) | The same | Storage, USB, serial, battery gauge. No screen controller, touch, graphics or Wi-Fi ([chip](https://raw.githubusercontent.com/torvalds/linux/master/arch/arm64/boot/dts/exynos/google/gs101.dtsi), [phones](https://raw.githubusercontent.com/torvalds/linux/master/arch/arm64/boot/dts/exynos/google/gs101-pixel-common.dtsi)) | Not yet |
| **Galaxy S9+, SM-G965F** (Exynos 9810) | Yes, reported for [this model](https://community.e.foundation/t/samsung-s9-oem-unlock/10060) | The S9 beside it: processors, pins and a lit screen, "enough to boot to a minimal initramfs shell" ([patch](https://lkml.indiana.edu/hypermail/linux/kernel/2412.1/09806.html)). No file for the S9+ found | Poor |
| **Galaxy S9+, SM-G965U and others** (Snapdragon 845) | The U model is reported [not to unlock](https://community.e.foundation/t/galaxy-s9-sm-g965u-star2qlte/10534); Samsung does not say | Not known | No |
| **Fairphone 5** (QCM6490) | Yes, with a [code from the maker](https://support.fairphone.com/hc/en-us/articles/10492476238865) | Screen, graphics, touch, Wi-Fi, Bluetooth, kept up by the maker itself ([talk](https://fosdem.org/2026/schedule/event/mainline_kernel_for_fairphones_-_2026_update)) | The best newer one |
| **PinePhone** (Allwinner A64) | Nothing to unlock: it starts from a [memory card](https://genodians.org/nfeske/2020-12-10-pine-fun-warmup) | It was made for Linux, and its serial line is on the headphone socket. Its processors are slow Cortex-A53s | Easiest way in, poor to use |
| **PinePhone Pro** | The same | The same | [Discontinued](https://pine64.org/2025/08/14/august_2025_short_update/) in August 2025 |
| **Librem 5** (i.MX8M) | Nothing to unlock: Purism makes it for Linux | A53 processors, 3 GB, a 720 by 1440 screen, and its modem on a separate card ([specifications](https://www.cnx-software.com/2019/07/30/librem-5-specifications/)) | Possible, slow |

### If Diego has an S9+ in a drawer

Look at the model number first. Samsung sold two different phones under one
name: Exynos in most countries, and Snapdragon in the United States, Canada,
China, Japan and Latin America
([Wikipedia](https://en.wikipedia.org/wiki/Samsung_Galaxy_S9)). A phone
bought in Uruguay could be either.

### What cannot be undone

- **Samsung's Knox fuse.** The first system not signed by Samsung burns it
  inside the chip. Only a new board brings it back
  ([Samsung](https://docs.samsungknox.com/admin/knox-platform-for-enterprise/kbas/kba-115013151307/)).
  Samsung Pay and Knox's work profile stop for good, Android put back or not.
- **What was on the phone.** Unlocking erases it.
- **The way back on newer Samsungs.** One UI 8 is reported to remove
  unlocking altogether
  ([9to5Google](https://9to5google.com/2025/07/26/samsung-galaxy-one-ui-8-bootloader-unlock/)).

A Pixel or a OnePlus can be given its original system again and locked. Use a
phone nobody depends on all the same.

## 2. How Kosmos would start on one

**Trying it without installing it.** `fastboot boot kosmos.img` sends a system
over the cable, and the phone runs it from memory. Turn the phone off and
Android is still there. That is what makes a phone bearable to develop on, and
it is netboot's loop by another road. U-Boot's Qualcomm phones are
[started this way](https://docs.u-boot.org/en/latest/board/qualcomm/phones.html).

Samsung has no `fastboot`. Its Download mode takes an image from Odin or
[Heimdall](https://manpages.debian.org/bookworm/heimdall-flash/heimdall.1)
and writes it to the phone. No way of running one from memory was found, so
each try would be a write.

**The image.** Android's loader expects its own
[header](https://source.android.com/docs/core/architecture/bootloader/boot-image-header),
with an arm64 kernel and a device tree. `boot/kosmos.ld` links Nebula at
`0x40080000`, where QEMU has memory. The 6T's memory starts at `0x80000000`,
so Nebula needs the arm64 header and another address, or to move itself.

**U-Boot between the two, or Kosmos straight away.** U-Boot can be packed as
the Android image, and it then starts what we give it. It hides the quirks of
each phone's loader, at the price of one more program we did not write. Start
with it. Remove it when Kosmos starts reliably, as GRUB was removed from the
PC (`boot.md`).

**The device tree.** The loader hands over a description of the machine:
memory, processors, interrupt controller and every device. Kosmos cannot read
one. `user/servers/fdt.c` only writes them, for guests. Reading it is the
largest shared piece, because the Raspberry Pi 5 needs it too.

**The exception level.** `boot/start.S` starts at EL1 or EL2, so either works.
Sandboxes need EL2. On Qualcomm's laptops the maker's hypervisor stays there
and hands over EL1
([notes](https://github.com/TravMurav/Qcom-Secure-Launch/)). We expect the
same of the phones and have not confirmed it for the 845. If so, there are no
sandboxes on the phone, which means no Linux and no Android guest.

**The first picture.** The loader leaves the screen lit and the device tree
says where its pixels are. That is `hal_fb_init`'s model as it stands, and the
console draws on it with no display driver. On the S9 the stock loader leaves
the screen without refreshing, and
[uniLoader](https://github.com/ivoszbg/uniLoader) goes in first to repair it.

**Something to read when there is no picture.** This decides how long the
first week lasts.

| Phone | Serial line |
|---|---|
| Pixel 3a | Out of the USB-C socket, with a [debug board](https://lkml.iu.edu/2606.0/01545.html). The phone stays closed |
| OnePlus 6 and 6T | On [test points](https://patchwork.kernel.org/project/linux-arm-msm/patch/20210720153125.43389-3-caleb@connolly.tech/) inside, 1.8 V, 115200. The loader's messages come out there too |
| S9+ | Not known |

Without a serial line the 6T has two others: 4 MB of memory kept across a
restart for the last messages (`ramoops` in its device tree), and the screen.

**After a bad start.** With `fastboot boot`, hold the power key and Android
returns. This holds as long as nothing is written over the phone's own loader
partitions, and nothing here needs to be.

## 3. What Kosmos has already

| Piece | Where | On a phone |
|---|---|---|
| AArch64: page tables, exceptions, switching, lazy FP | `arch/aarch64/`, about 5,000 lines | As it is |
| Interrupt controller, GICv3 | `hal/qemu-virt/gic.c` | The 6T and the Pixels have one. The code reads fixed addresses, and must read the device tree's |
| Starting the other processors | `hal/qemu-virt/power.c` | QEMU answers `hvc` and phones answer `smc`. The 845 numbers its cores 0x000, 0x100 and up to 0x700, and this code would count one |
| Timer | `hal/qemu-virt/timer.c` | The interrupt's number is different |
| A lit screen | `hal_fb_init` | As it is |
| Servers, namespace, files, network stack | `user/servers/` | As they are |
| WPA2 and joining networks | `user/servers/wifid.c` | Shared; the radio's driver is new |
| Bluetooth's host stack | The stack and its application | Shared. A phone's radio is on a serial line rather than USB. It has never met a real adapter (R1-4) |
| Vulkan on Mesa | `user/kits/vulkan`, `runtime/ports/mesa` | Mesa has [Turnip](https://docs.mesa3d.org/drivers/freedreno.html) for the 6T's Adreno. We would write the part that talks to the chip |
| Kosmos's applications | `user/bin/apps`, in Lua | They run. Section 7 has how they would look |
| Lock screen, passwords, notifications, quick settings | Astra | Shared, drawn again for fingers |

Doom, Quake and the rest of the installed applications are built for AArch64.
JetSki is built for x86-64 only while the ARM suites wait.

**The Surface Go counts here too.** It has booted Kosmos since 16 December
(`boot.md`) and it has a touchscreen, without a driver so far. It is where a
finger can meet Astra first.

## 4. What is missing

*Shared* means written once for all phones and the Pi 5. *Chip* means for
every Snapdragon 845, say. *Phone* means for one model. The sizes are
`release1.md`'s: M is a few revisions over a day or two, L is a design and
several steps over about a week, XL is a season.

| Piece | Size | For | What to read |
|---|---|---|---|
| Device-tree reader; the GIC, timer, cores and memory by it | L | Shared | The Pi 5 needs it |
| Boot image and moving Nebula | M | Shared | U-Boot's `phones` page |
| GICv2 | M | S9+ | S9+ has a [GIC-400](https://raw.githubusercontent.com/torvalds/linux/master/arch/arm64/boot/dts/exynos/exynos9810.dtsi) |
| Clocks, regulators and pins | L | Chip | Linux, `drivers/clk/qcom`, `pinctrl` |
| IOMMU: a device's memory access let through | L | Chip | Linux, `arm-smmu`. Nebula has no IOMMU support, and on the 845 storage and USB are behind one |
| Touch: the I2C line, then the touch chip | M each | Chip, phone | Linux, `rmi4` |
| Several fingers in the HAL and the window manager | M | Shared | `struct pointer_state` holds one point today |
| USB as a device: Telnet and netboot over the cable | L | Shared by most | Linux, `dwc3` and its gadget |
| Storage, UFS | L | Shared by most | Linux, `ufshcd`. The Pixel 3a has eMMC, which is simpler |
| Wi-Fi | XL | Chip | Below |
| Bluetooth's serial transport | M | Shared | Linux, `hci_qca` |
| Display controller: turning the screen off and on, brightness, vsync | XL | Chip, with the panel per phone | Linux, `msm/disp/dpu1` |
| Graphics processor | XL | Chip | Linux `msm`, Mesa Turnip |
| Sound | L to XL | Chip, phone | Linux, `qdsp6`. The sound processor runs firmware of its own |
| Battery gauge and charging | M, L | Phone | Linux, `bq27xxx`. A wrong charging driver can damage a battery, so the phone's own settings stay until this is understood |
| Heat and processor speed | L | Chip | Linux, `tsens`, `cpufreq-hw` |
| Fast and slow cores | M | Shared | Nebula's scheduler takes all cores as equal (`smp.md`) |
| Sleep | XL | Chip | Idle is a plain `wfi` and the tick never stops. On the OnePlus 6, Linux [still has it broken](https://wiki.debian.org/InstallingDebianOn/OnePlus/OnePlus6) on recent kernels |
| Files encrypted under the passcode | L | Shared | The lock screen hides the desktop today, and the files are plain |
| Sensors: rotation, light, the ear | L | Chip | A separate processor owns them |
| Camera | XL | Phone | Among the last things Linux got on the OnePlus 6 |
| Modem and calls | XL, open-ended | Phone, carrier | Below |

**Wi-Fi is harder than on a PC.** On the 845 the radio's firmware is
[loaded by the modem's processor](https://lore.kernel.org/linux-wireless/20240130-wcn3990-firmware-path-v1-0-826b93202964@linaro.org/),
which asks the system for the file. So Wi-Fi needs that processor started,
a file service for it and its message protocol, though no call is ever made.
Until then the phone's network is the USB cable, or the RTL8192FU dongle that
Kosmos drives already, if the USB port is made a host.

**Calls.** After about five years of work by many people, Linux on the
OnePlus 6 is still
[not fully reliable](https://wiki.debian.org/InstallingDebianOn/OnePlus/OnePlus6)
at ordinary calls, and some
[never ring](https://gitlab.com/postmarketOS/pmaports/-/issues/2609). A phone
that may miss a call from family is worse than one that does not claim to make
them.

**Emergency calls must be said aloud.** Nobody would have tested that Kosmos
reaches an emergency number. The rules we read bind
[carriers](https://www.law.cornell.edu/cfr/text/47/9.10) in the United States;
Uruguay's are not known. A Kosmos phone would be a second phone, carried
beside a real one. Video Call (`call.md`) could give it calls over a network,
which reach people and not emergency services.

## 5. The effort, in stages

What this is measured against, from the git log. The repository began on 30
August 2026.

| What was done | How long it took |
|---|---|
| ThinkPad: from the first boot work to starting by our own loader | 9 to 13 September, with several sticks that did not boot |
| M700: from its first stick to booting | The same day. Its Ethernet took ten more |
| USB host: from the first step to `/Home` on a stick | 13 to 14 September. The driver has grown for three months since, to 14,219 lines |
| Mac Pro: from its first boot to Ethernet | 12 to 20 November |
| Wi-Fi: from the core to a real network | 1 to 9 December, two chips |
| M700's graphics: from finding the chip to a triangle | 17 October to 19 November |

Two lessons are in there. A machine that shows something on its screen moves in
days. One device that stays silent takes ten days, whatever the plan said. A
phone has more silent devices than a PC, and Linux's source is often the only
manual.

| Stage | What can be seen at the end | Size | What could change it |
|---|---|---|---|
| **1. Touch**, in QEMU and on the Surface Go | Kosmos's applications filling a phone-shaped screen, worked with fingers | L for the kit, the window manager and touch input; L for the keyboard; L or two for October's page, modes and post | The Surface's touch driver is separate, and its size is not known |
| **2. Hardware by the device tree** | The QEMU system starts with no address written in it, and the Pi 5 has its first half | L | Little; it can all be tested here |
| **3. A phone to the desktop** | Astra on the 6T, by `fastboot boot`. Nothing answers a finger | L | The most uncertain stage. It is days if the first picture comes, and has no ceiling if the screen stays black with no serial line |
| **4. A phone that can be worked on** | Telnet and netboot over the cable, touch, buttons, the battery | Two or three L | Clocks and the IOMMU, which nothing here has met |
| **5. A phone that keeps things** | `/Home` on its storage, then Wi-Fi | L, then XL | The modem's processor |
| **6. A phone one could carry** | The screen off and on, sleep, charging, heat, graphics, sound, encryption | Several XL | Sleep above all |
| **7. Calls** | | Not sized | Possibly never |

Stages 1 to 3 are comparable to what has been done here before. From 4 on, the
sizes are a judgement from the shape of the drivers, since none has been done.
The way to improve them is to do stage 3 and read what it says.

## 6. October's plan, point by point

| In the plan | This research |
|---|---|
| P0, the phone: "a Pixel, an older one that Linux already drives" | **Changes it to the OnePlus 6T or 6.** The argument was right, and it leads there: the 6T has touch, storage and Wi-Fi described today, where the Pixel 3 lacks touch and the 3a lacks Wi-Fi. The 3a is the choice if a serial line without opening the phone matters more |
| P1, Astra for touch in QEMU | Confirms it, first. Adds the Surface Go for real fingers. The QEMU installed here has `virtio-multitouch` |
| P2, `hal/` by the device tree, shared with the Pi 5 | Confirms it. The list is in section 3: `smc`, the cores' numbers, the timer's interrupt, the addresses, and where Nebula is linked |
| P3, `fastboot boot`, the console on its screen | Confirms it, with U-Boot in between at first |
| P4, the USB gadget | Confirms it, and it may need the IOMMU and clocks before it answers |
| P5, touch, buttons and battery | Confirms it. The charger stays alone until its driver is understood |
| P6, storage and Wi-Fi | **Splits it.** Storage is an L and Wi-Fi on the 845 an XL |
| "Most Galaxy phones sold in the US do not unlock" | Confirms it, by users' reports. Adds Latin America's Snapdragon models as a question |
| "The cellular modem is out of scope" | Confirms it for calls and data. Its processor is needed for Wi-Fi on the 845 all the same |
| "The first picture costs a `hal/` and a boot image" | Confirms it for the 6T and the 3a. On the S9 it also needs uniLoader |
| Not before Bluetooth is finished | **Met in part.** The stack, its application and two device kinds are built, and a real adapter has never been tried (R1-4) |

**The position.** Nothing for phones before Release 1. It is the focus, it
still has Wi-Fi and Bluetooth on real machines to prove, and a phone would take
the same attention.

After it, stage 1, because it gives the Surface Go a use and can be judged by
hand in days. Then stage 2, which is the Pi 5's own first step. `targets.md`
has the Pi 5 as the declared ARM machine, and it stays so: it has a serial line
and documents, and most of what it teaches is wanted by a phone. Then a used
OnePlus 6T.

The S9+ is worth no work as a first phone. Pixels from the 6 on should be
looked at again when Linux drives their screen and touch.

## 7. The interface

October settled the design: a page in place of a grid of icons, nine modes that
decide what it shows and who gets through, gestures as the way in, and every
gesture also something to tap. The prototype keeps it and puts Kosmos's
applications inside.

**The Paper look is dropped.** October drew the phone in a look of its own:
cream ground, serif type, ruled lines. Diego, 24 December 2026: "i dont like
the paper look on the mobile os version", "it was an experiment i wanted to
see but i dont love it". The phone wears Astra's looks, with Endeavour as the
default. `mobile.html`, `mobile-looks.html` and `mobile-astra.html` still show
Paper, and stay as they were.

### What changes in Astra

- **One application at a time**, filling the screen. The window manager already
  decides where windows go; this is another arrangement of the same windows.
- **The edges belong to the system.** Up goes home, up and hold gives the
  modes, along the bottom changes application, the left goes back, the top is
  the day and the right is Everything.
- **Menus come up from the bottom**, where the thumb is.
- **A keyboard on the screen.** Keys go through the Keymap Kit, so the layouts
  and accents are the ones Preferences has. An application is told how much
  height is left.
- **A server for modes.** An application left out of a mode is not handed the
  network or the right to notify. This is capabilities doing what they are for.

### What changes in the kit

| Today | On a phone |
|---|---|
| Rows 32 high, header buttons 31, icon buttons 26 | Rows 52, and nothing to press under 44 but the keyboard's keys |
| Sidebar and content side by side | The sidebar is the first page and the content the second, with Back. On its side both show |
| Header buttons fold into ⋮ when narrow | The same, with two words at most |
| Right click (`on_context`) | Hold for half a second, or the ⋮ on the row |
| Tips under the pointer | None, so a name is always written |
| Grids | Lists, except for pictures |
| One pointer | Several fingers: drag to scroll, and pinch where a view asks for it |

### How the applications we have would appear

An application says what it needs and the system draws it (`hig.md` 1.1). An
application made from the kit's own header, sidebar, lists and sheets could
change shape without a line of its own, once the kit can. One that draws
itself, or places things at fixed positions, needs work. That is the design.
It is untested, because the kit cannot do it yet.

| When | Which | Why |
|---|---|---|
| First | Calculator, Clock, Weather, Notifications, Bluetooth | Windows 260 to 480 wide already |
| Then | Mail, Chat, Passwords, Music, Preferences, Tracker, Photo Viewer | A sidebar and a content, which is the rule above |
| Later | JetSki, Maps, Terminal, Text Editor, Kosmos Write | Their middle is their own drawing, and they need fingers and the keyboard taught to them |
| Stay on the desktop | The IDE, Cafesa3D, System Monitor, Groove | Made for a large screen and a pointer |

Calculator and Mail prove most of it: one drawn by itself, one by the rule.
Phone and Messages do not exist in Kosmos. In the prototype they stand for
people; on a phone without a modem they would be Chat and Video Call.

## 8. For Diego to decide

1. **When.** Recommended: after Release 1, and nothing before.
2. **Whether to do the touch interface even if no phone follows.**
   Recommended: yes, for the Surface Go.
3. **Which phone.** Recommended: a used OnePlus 6T, not T-Mobile's. It replaces
   October's "a Pixel".
4. **The Pi 5 before or after.** Recommended: the shared device-tree work, then
   the Pi 5 to a console, then the phone.
5. **The S9+.** Recommended: leave it, and look at its model number out of
   curiosity.
6. **Calls.** Recommended: out of scope, and the phone described everywhere as a
   second one.
7. **Opening the phone for its serial line.** Recommended: yes, on a phone
   bought for this. The Pixel 3a is the answer if not.
8. **What Phone and Messages are without a modem.** Recommended: Video Call and
   Chat, under the names people know.
9. **The prototype's changes to October's design.** Its page lists them. The
   main ones are the switches at the top of the day and the left edge going
   back inside an application. Recommended: both.

## 9. The page to use on a phone

`docs/mobile-phone.html` fills a Pixel 8's or an S9+'s screen and works like a
phone: it keeps what you do, and every control does something. It wears
Endeavour, light and dark, with Kosmos's other looks in Settings.
`docs/mobile-astra.html` stays as the version for a desk.

`python3 tools/mobilebundle.py` makes one file of it,
`build/mobile/kosmos-phone.html`, with the icons, fonts and wallpapers inside.
It needs no network. Three ways to open that file on a phone:

| How | What to expect |
|---|---|
| The private page on claude.ai | The easiest. The page sits in a frame, which may refuse full screen, the camera, the microphone or storage. Settings, Storage says whether it remembers |
| From the Mac over USB: `python3 -m http.server 8000` in `build/mobile`, then `adb reverse tcp:8000 tcp:8000`, and `http://localhost:8000/kosmos-phone.html` in the phone's Chrome | Everything is allowed, the camera and microphone too |
| The same server over Wi-Fi, by the Mac's address | It remembers. Chrome keeps the camera, the microphone, the clipboard and Stay awake from a page without HTTPS |

Tap once and it fills the screen, where the browser allows it. The lock screen
opens without a code while the design is being worked on. `ASK_CODE` near the top
of the page's script brings the passcode, the fingerprint and their settings back.

**On the home screen.** `python3 tools/mobilebundle.py --out-dir DIR` writes a
folder for a web server: the page as `index.html`, `manifest.webmanifest` and the
icons. Android then installs it as an application that fills the screen. On an
iPhone it is Share, then Add to Home Screen. A page cannot hide an iPhone's own
time, signal and battery, so there Kosmos leaves its own out and darkens the
ground behind them. The light and what only Kosmos shows go just under. In a
phone's own browser the first screen and the foot of Settings say how to add it.

Only the phones can prove the rest: that iOS shows the icon and draws the page
under its status bar to the very foot of the glass, that its white text reads well
over the light look, and that Android offers the installation and hides its own
bars. This was tried with Chrome on a Mac, with an iPhone's sizes and insets.

**Settings** is Preferences under the name a phone uses, with the same icon.
It is on Home in every mode and a tap from The day. It opens on a search field
over every setting. The groups are networks, look and sound, modes and
notifications, applications and privacy, you, and this phone. "preferences"
still finds it. A page used before this version keeps everything it had, and
Settings and the new applications are added to its modes once. The first page has
what is changed often, and six groups under it.

A setting acts where it matters. Aeroplane mode shows in the bar, stops calls
and holds messages until it is off. An application refused the camera, the
microphone, the place or the contacts does without and says so. Battery saver
dims the screen and stops the movement.

**The Inbox is a place, beside Home, and always there** (decided 24 December
2026). It holds mail, texts, Kosmos Chat, missed calls and nine services:
WhatsApp, Telegram, Signal, Teams, Slack, Discord, Google Chat, LinkedIn and
Instagram. A person has one row, whatever they write with. Every message says how
it came, the reply goes out the way the last one came, and one tap changes the
way. The reason is what phones do today: each service has an application of its
own, so a conversation with one person is spread over several of them. A place
that is always there needs no opening and no closing, and is never among the open
applications.

| To | Do |
|---|---|
| Open it from Home, or from the lock screen | Swipe right |
| Open it from an application | Swipe up from the bar and bend right. The application slides aside and the newest rows show under it |
| Only look | Bend, and let go early. The application is as it was, with what was being typed |
| Open it without a gesture | The Inbox button on the bar, which carries how many are new in the light's colour |
| Go back to where you were | Swipe left, Android's Back, or the button again |

The bend is read when the finger has gone up 26 pixels and then 28 to the right
at less than about 30 degrees. A swipe up that only leans still goes Home, up and
hold still shows the cards, and along the bar still changes application. The bar
keeps five buttons: People gave its place to the Inbox and is now inside it, at
the top.

Channels are one line each, "#design in Slack, 12 new", and only direct messages
and mentions count as new, unless Settings says Everything for that service.
Requests from people one does not know are one line at the end, and light
nothing. Work lets Teams, Slack, Google Chat and LinkedIn through and holds
Instagram. The other modes hold those four. What is held comes with the post, and
one line in the Inbox says how many wait. Accounts in the Inbox, in Settings,
turns each service on or off. The services are one table in the page, `SERVICE`,
and a new one is one line there.

The names belong to their owners. The conversations are made up, nothing is
connected to those services, and the page uses letters and colours of its own
rather than their logos. A real Kosmos would need each service to offer a way in.
Mail and texts have one, some of the work services do, and several of the others
do not offer one to a personal application, which is the open question here.

**A light** at the top of the screen says that something new is in the Inbox, in
the colour of the person or the service, and goes out when the Inbox has been
seen. It blinks on the lock screen and on the dark one.

**Typing on Kosmos's keyboard** (24 December 2026). The help is in the keys, and
none of it guesses a word.

| Do | What it does | The same with a tap |
|---|---|---|
| Hold a letter a moment | Its capital | Shift |
| Keep holding, and slide | Its accents. They were at the first hold before, and Settings can put them back there | The keys behind `?123` |
| Two spaces | A full stop, a space and a capital | |
| Space in a mail address | `@`, and after it the full stops. The space bar shows which is next | Their own keys |
| A short word and a space | AutoText writes the long one: "omw" becomes "on my way" | |
| Backspace right after | Puts back what was typed, after AutoText or two spaces | |
| Slide along the space bar | Moves the cursor a letter for every 9 pixels, with a short vibration where the phone has one | `‹` and `›` behind `?123` |

AutoText works at a space, a sign or Return, in messages, mail, notes and other
writing. It leaves names, addresses, passwords, searches and Terminal alone, and
the Send key sends a message as it is shown. Its words are in Settings, Language
and keyboard, where they are added, changed and removed. In a field that takes a
name or an address, the space bar stays a space while a known person's name goes on,
and Backspace turns an unwanted `@` into a space. The phone's own keyboard, for
whoever chooses it, keeps its own ways.

**The applications a phone is expected to have** are Calendar, Contacts, Notes,
Weather, Recorder and Packages, beside the ones there were. Contacts are the
people of Phone, Messages and Mail. Calendar's events show in The day and on
the lock screen. Notes keeps files in `/Home/Notes`, as text or as a list to
tick, and Recorder keeps them in `/Home/Recordings`. Packages installs and
removes six small applications that are already inside the page.

**Five places that applications add to** (24 December 2026). Diego: "my problem
with current mobile systems is that is an app for evrerything". So an application
puts what it has in places the phone already shows, and its own page is where one
goes for the rest. In the page this works; on a real Kosmos it is a design, and
none of it is built.

| Place | What it answers |
|---|---|
| The Inbox | What came, and from whom |
| A person's page | Everything with somebody, whichever application it came from |
| The day | What happens today |
| Actions | What can be done with the thing under the finger |
| Everything | Where something is |

*A person's page* opens with a tap on somebody in People, in Contacts, in
Everything or in an event. Write, by the way last used, Call and Add a date are at
the top. Under them come where they are, if they share it, and the next dates. Then
messages by every service, calls, mail, files, pictures they are in, and the notes
and documents that name them, newest first and a line each. Messages by one service
on one day are one line. It opens in every mode, because it is part of the Inbox.

*Actions* are one menu for a message, a mail, a file, a picture, a song, a person,
a number or an address, whichever application shows it. A message opens it with a
tap; a row, a picture or an icon with a hold or its three dots. It shows six at
most, the likeliest first and tinted, and the rest behind More. Dates, addresses,
numbers, links and mail addresses inside a message are underlined and bring their
own actions, so "Dinner on Friday at nine, 12 Harbour Street" offers the calendar
with "Dinner" filled in, and Maps. A mail lists what was found in it under its text.
Sending puts the thing in a message and leaves the sending to the person.

What each application adds. `ADDS`, in the page's script, is this table, and the
places are drawn by walking it:

| Application | The Inbox | A person's page | The day | Actions | Everything |
|---|---|---|---|---|---|
| Inbox | the nine services | messages by those services | | send, on anything; write, on a person | their conversations |
| Phone | missed calls | calls with them | | call, on a number or a person | missed calls |
| Messages | texts | texts with them | | write a text, on a number | texts |
| Mail | mail | mail with them | | write a mail, on an address | mail |
| Chat | Kosmos Chat | chats with them | | | what was said |
| Contacts | | | | their page; keep a number or an address | people |
| Calendar | | dates with them | events | add to the calendar, on a date or a person | events |
| Clock | | | alarms | set an alarm, on a time in the next day | |
| Maps | | where they are, if they share it | | show in Maps, on an address | places |
| Photo Viewer | | pictures they are in | | who is in it, on a picture | |
| Tracker | | files sent either way | | show in Tracker, on a file | files |
| Notes | | notes that name them | | keep as a note, on words | |
| Kosmos Write | | documents that name them | | begin a document, on words | |
| JetSki | | | | open, on a link | pages |
| Music | | | | play next, on a song | |
| Settings | | | | use as wallpaper, on a picture | |
| **Parcels** | a line when a parcel moves | parcels they sent | the day it comes | track this, on a parcel's number | parcels |

Settings, Applications shows an application's row of this table in words, with a
switch for each place. What is switched off goes at once. What applications add,
beside it, is the same table by place. For the Inbox the switch is the one in
Accounts in the Inbox.

*Parcels* is the proof. It comes from Packages, which says what it adds before it is
installed. It has no icon on Home in any mode. It turns up as Track this on a
parcel's number, as a line in the Inbox when the parcel moves, on The day it comes,
on the sender's page and in Everything. In a mode that holds mail, its news waits
for the post. Removing it takes all of that away. To try it: install it, open Nico's
messages, and tap the one with the number.

**As a declaration in an application's own file**, beside the lines that name its
icon and what it needs, it could read:

```lua
-- kosmos: application
-- kosmos: adds inbox "A line when a parcel moves"
-- kosmos: adds people "Parcels they sent"
-- kosmos: adds day "The day a parcel comes, with the hours"
-- kosmos: adds action "Track this" on "KP%d%d%d%d%d%d"
-- kosmos: adds search "Parcels, by number, sender or what is in them"
```

What a real Kosmos would need for it:

- **A server that holds the places.** Each application hands it entries of a fixed
  shape: a title, a line, a time, a person, and what to open. The places are drawn
  from those, so a slow or stopped application never holds up the Inbox. In the page
  the places call the applications' functions directly.
- **One way only.** An application is handed the right to add to a place and to
  change its own entries, and none to read the place. That is one capability for
  each line above, and turning a switch off takes it back.
- **Kosmos reads the text, and the application does not.** An application gives a
  pattern to look for. Kosmos finds it in a message and shows the action, and the
  application is told that one number when the action is chosen.
- **One idea of who a person is**, so that a number, a mail address and a name in a
  service lead to the same page. Contacts would hold it.
- **An order for actions.** Here each has a fixed rank. What a person chooses most
  could move up, kept on the phone.

**On a tablet.** The same page, opened on a tablet, takes a layout of its own. It is
one page with one state and one set of applications: each is drawn once, and only
the space it is given changes. A touch screen whose shorter side is 600 px or more
counts as a tablet. A phone on its side does not, and keeps the layout it had. On a
computer the page is a phone, with Phone and Tablet to choose from above it.
Settings, Display can fix either.

- *The five places* stand in a column at the side, always there, on the left or on
  the right. On an upright tablet they are the bar at the foot, as on the phone.
- *Home* has the clock and the mode beside the mode's applications and today's events.
- *Lists and their pages side by side.* Inbox, Contacts, Mail, Messages, Chat, Notes,
  Kosmos Write, Tracker, Settings, Packages and Music keep the list on the left with
  the chosen row marked. Choosing another changes the page beside it. Back leaves the
  application in one step, unless something deeper was opened.
- *Two applications beside each other.* The sign with two panes at the top of an
  application asks which one goes beside it. The cards and an icon's menu offer it
  too. The bar between them is dragged to share the width, and neither side goes
  under 320 px. Tapped, it swaps them, evens them or leaves one. The cross on a side,
  Back, and the bar dragged to an edge all leave one. Each side has its own Back. What
  is opened from one side opens on the other, and what is opened from Everything takes
  the side last touched. Going Home keeps the pair, and opening either brings both.
- *Dragging across.* Hold a picture, a file, a message, a mail's date or an underlined
  word, and carry it to the other side. That side says what it would do before the
  finger lifts: add the date to the calendar, put the picture in the message to Ana,
  put the words in the open note. It is the same entry the menu shows, from the
  application's own actions, which are now told where the thing was let go. An
  application with no use for it says so. Nothing is sent by dragging: a picture waits
  in the message until Send.
- *Typing.* Both sides end above the keyboard, so the field stays in view. The keys can
  be split in two halves, near both thumbs (Settings, Language and keyboard). A real
  key pressed puts the drawn keyboard away. Tab, the arrows, Enter and Escape work in
  lists, in menus and on the bar between two applications.

A phone on its side changed in one thing: the menu of a thing has two columns there,
and no longer scrolls.

What a real Kosmos would need for it:

- **An application drawn at the size it is given**, told when that changes, and told
  whether there is room for a list and its page. Astra's windows are already sized
  this way, so the phone's and the tablet's could be one application.
- **Two applications in front at once.** Both are drawn and both answer, and input goes
  to the one last touched. The scheduler has to treat both as on the screen.
- **A thing carried between two processes.** Astra holds it and asks the application
  underneath what it would do with that kind of thing. The application is handed the
  file or the words only when the finger lifts.

**What is open, as cards.** Swipe up from the bar and hold. Each open
application is a card with its own page on it and the current one is in the
middle. Swipe sideways to move, tap a card to open it, and swipe it up to close
it. Close all is at the top. The same view has a button in Everything and one in
The day. An application outside the mode is faint, names the mode it is not part
of, and asks before it opens. The quick choice of modes had this gesture; it is
now a hold on the mode's button, to slide from or to let go and tap. A short
swipe up still goes Home, and a swipe along the bar still changes application.

**Real:** the time, the battery where the browser tells it, documents, notes and
folders with a Trash, events and contacts, the calculator, the camera, the
recorder, pictures from the phone, music made by the page or brought from the
phone, search, Terminal's commands over the same files, the modes and their
plan, the time each application spent on the screen, the back up, and every
setting. Alarms, reminders and the timer ring only while the page is open on the
screen.

**Pretend:** the people and what they say, where Ana and Leo are, and the parcels. Calls, messages, mail and chat come
from a small script and never leave the page. Wi-Fi, Bluetooth, the SIM, the
hotspot, the VPN, accounts and the update are Kosmos's own and touch nothing of
the phone's. Weather and Maps describe towns that do not exist, and JetSki carries a
few pages. Settings, About this mockup says the same.

It uses nothing newer than Chrome 88 and Samsung Internet 15 (2021). That was
checked against the page's code, and tried only on this Mac's Chrome.

**Android keeps the edges.** A page cannot take the back and home gestures, so
Kosmos's start further in: across the page for back, the Inbox and Everything, and
from the bar above Android's own for home, the open applications and the next one.
Android's Back goes back inside Kosmos and warns before leaving. A real Kosmos
would own the edges, as section 7 has it.

**Agreed, and not in the page yet:** marks for delivered and read, speed dial, a
bedside mode, on and off by the clock, shortcuts of one letter for a keyboard, and a
bold look.

## What is not known

- Whether the 845's phones hand over EL1 or EL2.
- Whether OnePlus still gives codes for T-Mobile's 6T.
- What Linux has for the S9+ beyond the S9. The community's tables (postmarketOS,
  called Nura since September 2026) refuse automated readers and were not read.
- Whether `fastboot boot` works on every version of the 6T's own loader.
- How the Surface Go's touchscreen is connected.
- The state of any phone we would buy. Nothing here was tried on one.
