#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What each suite without a `watch` actually exercises: its subjects.

`tools/gate.py` runs a suite that names no `watch` on any change to the
tree, so a change to one application runs every x86 suite. This file gives
each of those suites a short list of **subjects** - what it really tests,
read off the script it runs (its parts, its phases, the programs it types,
the applications it opens) - from which the files it stands on can be
derived.

A subject is one of:

  app:NAME       user/bin/apps/NAME.lua, user/bin/apps/NAME/, or
                 user/installed/NAME/
  program:NAME   user/bin/programs/NAME.lua
  lib:NAME       user/lib/NAME (a .lua file, or a folder: lib:wm, lib:groove)
  kit:NAME       user/kits/NAME/
  server:NAME    user/servers/NAME.c
  driver:PATH    user/drivers/PATH* (driver:usb/xhci is xhci.c; driver:usb/uac
                 is every uac_ file)
  files:GLOB     anything else, as a glob from the top of the tree
  core           the suite tests the system as a whole - the kernel, boot,
                 the scheduler, memory, the whole desktop - and keeps
                 running on any change to the kernel, arch/, hal/ or init

and `tier` is "core" for a suite about the kernel, arch, hal, servers,
drivers, kits, runtime, init, the window manager or the UI kit, and "app"
for one about an application or program and what it uses.

**What is not repeated in every entry, on purpose:**

  - the suite's own scripts - its `cmd` names them, and the gate has them;
  - the pieces every window and every program stands on: the runtime, init
    and the namespace, `ui.lua`, the window manager, `gfx`, the console
    server. A suite whose point is one of those lists it; an application's
    suite that merely opens a window does not, because CLAUDE.md runs the
    whole gate when a shared piece changes ("the whole gate when something
    shared changed") - that is the deriving tool's rule to apply, not
    something to spell into two hundred lists;
  - a server the suite only passes through: every x86 suite boots the same
    image with every server started, and `/Home` on a disk is `diskfs`'s
    for half of them. A server is listed only where the suite checks what
    it does.

`python3 tools/suite_subjects.py` checks this file against `gate.py` and
the tree: every name a suite of gate's, every suite without a watch here,
every subject a path that exists.
"""

import glob
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# ---------------------------------------------------------------------------
# Bundles: the same few groups recur, so they are named once.
# ---------------------------------------------------------------------------

# The window manager and the kit a window is drawn with, for the suites
# whose point is them.
WM = ["program:wm", "lib:wm", "lib:wmproto.lua", "lib:ui.lua", "server:windowserver",
      "kit:gfx", "kit:window", "server:console"]
# Astra's own pieces: what `Astra.desktop` starts, and the file that says so.
SHELL = ["app:deskbar", "app:desktop", "app:notifications", "lib:desktops.lua",
         "files:user/desktops/*.desktop", "lib:kosmosmenu.lua", "lib:deskbarmenu.lua",
         "lib:dock.lua", "lib:theme.lua", "lib:themes.lua", "files:user/themes/*.theme"]
# The disk `/Home` lives on, for the suites that test it.
DISK = ["server:diskfs", "server:kfs", "files:user/servers/disk*", "files:user/servers/narrowing*", "files:user/include/diskproto.h"]
# The network stack and the cards under it.
NET = ["server:net", "kit:network", "files:user/servers/fwrules.*", "files:user/servers/tcp_reasm.h", "files:hal/virtio/net.c"]
TLS = ["kit:tls", "kit:crypto", "files:assets/ca/*"]
# Sound, from a program's stream to the device.
AUDIO = ["server:audio", "kit:audio", "lib:audio.lua", "files:user/include/audioproto.h"]
AUDIO_X86 = AUDIO + ["files:hal/pc/hda*"]
AUDIO_ARM = AUDIO + ["files:hal/virtio/snd.c"]
# A sandbox: the monitor that runs a guest and the processor's half of it.
VMM = ["server:vmm", "files:user/servers/vmm*", "files:user/servers/vdev*",
       "files:arch/aarch64/hyp.*", "files:arch/aarch64/vcpu.c"]
SANDBOX = VMM + ["program:sandbox", "lib:sandboxes.lua"]
USB = ["driver:usb/xhci", "driver:usb/usb_decode", "files:user/include/usbproto.h"]
KEYRING = ["server:keyring", "files:user/servers/keyfile*", "program:keyring"]
SMB = ["server:smbfs", "files:user/servers/smbrpc*", "files:user/servers/smbpath*", "kit:smb",
       "program:share", "kit:crypto", "files:user/servers/sftpfs*"]
LLM = ["server:llm", "kit:llm", "lib:llm.lua"]
MAIL = ["app:mail", "app:mailsettings", "program:maild", "program:mailpass", "kit:mail", "lib:imap.lua", "lib:smtp.lua",
        "lib:pop3.lua", "lib:mailcompose.lua", "lib:mailarrived.lua", "lib:mailout.lua",
        "lib:netstream.lua", "lib:maillist.lua", "lib:mailpane.lua", "lib:mailsheet.lua",
        "lib:mailside.lua", "lib:mailfolder.lua", "lib:mailperson.lua", "lib:mailnames.lua", "lib:mailindex.lua", "lib:mailthreads.lua", "lib:oauth.lua", "lib:mailsigs.lua", "lib:mailrules.lua"] + TLS + KEYRING
FILM = ["app:video", "lib:video.lua", "kit:playback", "kit:media"]
WRITE = ["lib:writedoc.lua", "lib:docfile.lua", "lib:richtext.lua", "lib:pageset.lua",
         "lib:pdfwrite.lua", "lib:docxwrite.lua", "lib:faces.lua", "lib:hyphen.lua", "kit:pdf",
         "lib:pdf.lua", "lib:pdfpage.lua", "kit:compress", "lib:docxread.lua", "lib:ooxml.lua",
         "kit:xml"]
AUTOMATE = ["program:automate", "lib:automate.lua", "lib:markup.lua"]
GALLERY = ["app:gallery"]


def x(*parts):
    """Bundles and subjects as one list, each once, in order."""
    out = []
    for p in parts:
        for s in ([p] if isinstance(p, str) else x(*p)):
            if s not in out:
                out.append(s)
    return out


SUBJECTS = {}


def suite(names, tier, subjects, why):
    for name in names.split():
        SUBJECTS[name] = {"tier": tier, "subjects": x(*subjects), "why": why}


# ---------------------------------------------------------------------------
# The machine itself: boots, processors, memory, the tests inside the kernel.
# ---------------------------------------------------------------------------

suite("host", "core", ["core", "kit:svg", "files:tools/test_svg.c", "files:assets/icons/*", "files:tools/test_fieldedit.lua", "lib:fieldedit.lua", "files:tools/test_addresses.lua", "lib:addresses.lua", "files:tools/test_people.lua", "lib:people.lua", "files:tools/test_templates.lua", "lib:templates.lua", "files:tools/test_netfs*", "files:user/servers/sftpfs*", "kit:ftp", "files:tools/test_ftp.c", "files:user/servers/ftpfs*", "files:tools/ftppeer.py", "files:tools/test_mailthreads.lua", "files:tools/test_lastwords.lua", "lib:netstream.lua", "lib:smtp.lua", "lib:imap.lua", "lib:pop3.lua", "files:tools/test_mailrules.lua", "lib:mailrules.lua", "files:tools/test_mailnames.lua", "lib:mailnames.lua", "files:tools/test_oauth.lua", "lib:mailthreads.lua", "lib:oauth.lua", "kit:irc", "files:tools/test_irc.c", "kit:spell", "files:tools/test_spell.c", "kit:keymap", "files:tools/test_keymap.c", "files:tools/xkb2keys.py", "files:tools/xkbref.py", "files:assets/xkb/*", "kit:xml", "files:tools/test_xml.c", "files:tools/test_docxread.lua", "lib:feeds.lua", "files:tools/test_feeds.lua", "files:tools/feeds/*", "files:tools/fixtures/docx/*", "lib:ooxml.lua", "lib:docxread.lua", "files:runtime/upstream/expat/*", "files:runtime/config/expat_config.h", "files:tools/test_spellmarks.lua", "files:tools/dic2kd.py", "files:assets/dictionaries/*", "lib:spelling.lua", "kit:thread", "files:tools/test_threadchan.c", "kit:dsp", "files:tools/test_picture_formats.c", "files:runtime/upstream/libwebp/*", "files:tools/test_dsp.c", "files:tools/test_audiograph.c", "files:tools/test_audiobands.c", "files:tools/test_shell.lua", "lib:shell", "files:tools/test_picture.c", "kit:picture", "files:runtime/upstream/skcms/*", "files:tools/test_paintdoc.lua", "lib:paintdoc.lua", "files:tools/test_crypto.c",
                       "files:tools/test_ntfs.py", "files:tools/ntfs*", "files:runtime/ports/ntfs-3g/*",
                       "files:tools/test_wireguard.c", "files:tools/wgpeer/*", "files:tools/test_iwx.c",
                       "files:tools/vectors/wycheproof/*", "files:user/kits/wireguard/*"],
      "make host-check: every decoder, kfs.lua, the crypto, WireGuard against wireguard-go, "
      "the drivers' decode halves, the "
      "GPU emulator, the LLM's dot products and greps across user/ - the whole tree on the Mac")
suite("arm-kernel x86-kernel", "core", ["core", "files:tests/*"],
      "run_tests.py: the kernel's own TAP suite (tests/tests.c) - syscalls, IPC, memory, threads")
suite("arm-sandbox", "core", ["core", "files:tests/*", "files:user/init/vmtest.c", VMM],
      "run_tests.py --virt: the kernel's TAP suite booted at EL2, so the guest test enters a guest")
suite("rebuilds", "core", ["core", "files:Makefile", "files:kernel/syscall.h"],
      "test_rebuilds.py: every object whose .d names kernel/syscall.h is rebuilt when it changes")
suite("x86-heapback", "core", ["files:runtime/libc/malloc.c", "files:kernel/reserve.c"],
      "run_heapback.py: freed blocks' whole pages given back, no arena wholly free")
suite("lanes", "core", ["kit:gfx", "files:runtime/libc/*", "files:Makefile"],
      "check_lanes.py: gfx's vector rows, pack, raster and blend call no memcpy (built objects)")
suite("x86-bin", "core", ["core", "files:boot/*", "files:tools/test_efiboot.c"],
      "test_efiboot on kosmos.bin: the kernel image is one the EFI path can boot")
suite("x86-uefi", "core", ["core", "files:boot/efi/*", "files:hal/pc/loader_fb.c", "files:hal/pc/fb.c",
                           "files:tools/mkusb_image.py", "files:tools/homeimage.py"],
      "run_uefi.py: OVMF, Kosmos's loader and the image - the loader's framebuffer, /Home on the stick")
suite("x86-places", "core", ["core", "files:boot/efi/*", "files:tools/mkusb_image.py"],
      "run_places.py: two Kosmoses on a stick, a new one tried once, and the one from before")
suite("x86-update-window", "app", ["app:packages", "files:user/servers/updated.c",
                                   "files:user/lib/selfupdate.lua", "files:user/lib/packages.lua",
                                   "files:user/bin/programs/system.lua",
                                   "files:user/bin/programs/systemapps.lua",
                                   "files:user/bin/programs/pkg.lua", "files:tools/system_release.py"],
      "run_updatewin.py: a new Kosmos said at login, brought in Packages, started by Restart, kept")
suite("x86-autoupdate", "core", ["core", "files:user/bin/programs/systemapps.lua", "files:user/lib/packages.lua",
                                 "files:user/lib/selfupdate.lua", "files:user/lib/settings.lua",
                                 "files:user/servers/updated.c", "files:tools/system_release.py"],
      "a release that updates its apps and itself")
suite("x86-update", "core", ["core", "files:boot/efi/*", "files:tools/mkusb_image.py",
                             "files:user/servers/bootplace.*", "files:user/servers/updatesign.*",
                             "files:user/servers/updated.c", "files:user/lib/selfupdate.lua",
                             "files:user/bin/programs/system.lua", "files:tools/test_bootplace.c",
                             "files:user/lib/packages.lua", "files:tools/system_release.py"],
      "run_update.py: a new Kosmos put on the stick, bad ones refused, started, kept, gone back from")
suite("x86-netboot", "core", ["core", "files:boot/efi/*", "files:tools/netboot.py", "driver:usb/xhci"],
      "run_netboot.py: PXE/TFTP loader, kernel over the network, /Home on a USB stick, long cmdline")
suite("x86-stickcheck", "core", ["files:tools/stickcheck.py", "files:tools/mkusb_image.py",
                                 "files:tools/homeimage.py", "files:boot/efi/*"],
      "test_stickcheck.py: stickcheck.py names faults made in the built UEFI image and its /Home")
suite("arm-headless x86-headless", "core", ["core", "program:hello", "program:ls", "program:apps"],
      "run_headless.py: a machine with no display still reaches a prompt and runs a program")
suite("x86-timer", "core", ["core", "files:hal/pc/timer.c", "files:hal/pc/apic*", "program:clocks"],
      "run_timer.py: the TSC and local APIC calibrations survive QEMU being stopped mid-measure")
suite("x86-virtprobe", "core", ["core", "files:kernel/vm.c", "files:arch/x86_64/vcpu.c",
                                "files:arch/x86_64/cpu.c"],
      "run_virtprobe.py: the kernel's VT-x probe says 'nothing to run a guest with' without faulting")
suite("x86-restart", "core", ["core", "files:user/servers/binfs.c", "program:kill", "program:hello",
                              "program:service", "files:user/lib/services.lua",
                              "files:user/include/serviceproto.h"],
      "run_restart.py: binfs and libfs killed and started again by init; given up on at a fourth death")
suite("entropy", "core", ["files:kernel/entropy.c", "files:hal/pc/entropy_bind.c",
                          "files:hal/qemu-virt/entropy_bind.c", "files:hal/virtio/rng.c", "kit:crypto"],
      "run_entropy.py: virtio-rng, RDRAND and none, through sys.entropy and crypto.random, both boards")
suite("arm-fbsize x86-fbsize", "core", ["core", "files:hal/fwcfg/*", "files:hal/pc/fb.c",
                                        "files:hal/qemu-virt/fb.c"],
      "run_fbsize.py: opt/kosmos/fb sizes the ramfb screen at boot; a bad size falls back")
suite("arm-virtio-gpu x86-virtio-gpu", "core",
      ["core", "files:hal/virtio/gpu.c", WM, SHELL, "program:monitor", "app:terminal",
       "files:assets/wallpapers/*"],
      "run_screenshot.py phases keyboard,direct,terminal,wallpapers,desktop on virtio-gpu (flush, cursor)")
suite("x86-profile arm-profile", "core", ["core", "files:kernel/profile.c", "program:profile",
                                          "files:tools/profile_report.py", "app:terminal"],
      "run_profile.py: kernel PC sampling, `profile` to /Home/profiles, the report says Lua vs C")

# x86-core: run_x86.py --parts core,power_button,battery,ethernet,ethernet_unsent,
# ethernet_pch,restart,notifications
suite("x86-core", "core",
      ["core", "files:hal/pc/ec.c", "files:hal/pc/acpi.c", "files:hal/pc/power.c",
       "files:hal/pc/s5_decode.c", "driver:power/powerbutton", "files:hal/pc/battery_decode.c",
       "server:devices", "app:deskbar", "lib:indicators.lua", "driver:net/e1000", "files:user/drivers/net/ethserve.c", "files:user/drivers/net/r8169.c",
       "files:user/drivers/net/r8169_chip.c", NET,
       "program:restart", "server:notify", "program:notify", "lib:notify.lua"],
      "run_x86.py parts core (boot, SMP, memory, IRQ), power_button, battery, ethernet (e1000e "
      "MSI, unsent, PCH), restart, notifications (server + SYS_SENDER)")
# x86-storage: storage,memdisk,memory,memory_home,identity,firmware,machine_report,settings_text
suite("x86-storage", "core",
      ["core", "files:hal/pc/nvme.c", "files:hal/pc/memdisk.c", DISK, "server:ramfs",
       "files:user/servers/ramstore*", "program:diagnose", "files:hal/pc/smbios*", "program:neofetch",
       "app:about", "program:acpi", "files:hal/pc/pci.c", "files:hal/pc/devices.c", "app:machine",
       "lib:devices.lua", "lib:hardware.lua", "lib:prefs.lua", "program:save", "program:cat"],
      "run_x86.py parts storage (NVMe), memdisk, memory (>768 MB), memory_home, identity "
      "(SMBIOS/neofetch), firmware (acpi save), machine_report, settings_text (prefs as text)")
suite("x86-gifwebp", "core", ["kit:gfx", "files:runtime/upstream/libwebp/*", "files:runtime/upstream/stb/*",
                               "files:tools/test_picture_formats.c"],
      "run_gifwebp.py: a GIF and a lossless WebP read in the machine by gfx.picture, pixels to the Mac's")
suite("x86-mediagraph", "core", [AUDIO_X86, "kit:dsp", "kit:synth", "program:mediagraph"],
      "run_mediagraph.py: the audio server's graph - an EQ and a limiter on the mix, a wire out, no graph bit for bit")
suite("x86-sound", "core",
      [AUDIO_X86, "program:beep", "program:synthstart", "program:audiorestart", "program:audioclock", "kit:synth",
       "kit:dsp"],
      "run_x86.py parts sound (HDA tone heard), sound_slow_codec, sound_eapd, synth_start, "
      "audio_restart (the audio server killed and its streams back), audio_clock (G1, the media clock)")
suite("x86-usb-1", "core",
      [USB, "driver:usb/storage_decode", "program:sticks", "program:diskbench", "lib:diskbench.lua",
       "lib:blocks.lua", "lib:gpt.lua", DISK, "program:save", NET, "program:ping"],
      "run_x86.py parts usb, usb_blocks, usb_diskbench, usb_home, usb_second_stick, "
      "usb_home_late, usb_ethernet, usb_replug, usb_stack (xHCI, sticks, /Home on USB, USB Ethernet)")
suite("x86-usb-2", "core",
      ["core", USB, "driver:usb/storage_decode", "driver:usb/pad_decode", "driver:usb/uac", DISK,
       "server:drives", "files:user/servers/fat_decode*", "files:user/servers/exfat_decode*", "files:user/servers/drives_decode*",
       "lib:drivelist.lua", "lib:blocks.lua", "lib:sandboxes.lua", "program:cp", "program:models",
       "program:lsusb", "program:lsdev", "files:hal/pc/pointer.c", "files:hal/pc/i8042*",
       "files:kernel/boot.c", "app:deskbar"],
      "run_x86.py parts usb_home_named, usb_sandboxes, usb_models, usb_home_large, usb_drives, usb_exfat "
      "(FAT at /Drives), flush_refused, cmdline_long, hotplug, usb_mouse(+recovers), usb_hub, usb_keyboard, "
      "usb_list(+none), usb_audio, pointer (PS/2)")
suite("x86-keys", "core",
      ["core", "server:console", "kit:keymap", "files:user/kits/console/*", "files:hal/pc/i8042*",
       "files:hal/keys.c", "files:hal/pc/input_bind.c", "files:user/include/conproto.h",
       "files:tools/xkb2keys.py", "files:assets/xkb/*", "program:keyboard",
       "files:user/lib/keyboard.lua", "files:user/lib/shell/lineedit.lua"],
      "run_x86.py parts keys_ps2 and keys_latam: keys typed on the PS/2 keyboard made into text by "
      "the console's Keymap Kit (Shift, Control, the LSGT key), a held key repeated by the console "
      "(K2); Latin American chosen with `keyboard latam` and typed at the prompt, dead keys, AltGr "
      "and every character, then US again (K3)")
suite("x86-usb-3", "core",
      [USB, "driver:usb/uac", AUDIO_X86, "program:beep", "app:mixer", "app:deskbar"],
      "run_x86.py parts usb_audio_tone, _play, _choose, _mixer, _format (USB speaker, the mix "
      "converted, devices chosen, Mixer and the Deskbar told)")

# ---------------------------------------------------------------------------
# The display harness: the whole desktop, phase by phase.
# ---------------------------------------------------------------------------

DISPLAY = ["core", WM, SHELL]
suite("arm-display-1 x86-display-1", "core",
      [DISPLAY, "program:kits", "program:latency", "app:wmlatency", "program:monitor", "program:edit",
       "app:gallery", "app:preferences", "lib:settings.lua", "app:sysmon", "lib:pulse.lua", "app:plasma",
       "files:user/examples/*/*", "lib:g3d.lua", "app:terminal", "program:hello", "lib:filetypes.lua", "app:info",
       "app:tracker", "program:play", "program:mkdir", "lib:zip.lua", "kit:compress"],
      "run_screenshot.py phases keyboard .. compress: keys, programs by name, latency, interrupt, "
      "editor, registry, widgets, scripting, idle, direct, 3d, terminal, preferences, file types, compress")
suite("arm-display-2", "core",
      [DISPLAY, "app:logview", "lib:textsize.lua", "lib:keys.lua", "driver:power/powerbutton",
       "app:gallery", "files:hal/virtio/input.c"],
      "run_screenshot.py phases log view .. drag order on ARM: log view, text size, resize, triangle, "
      "repaints, power button (driver), volume keys, compositor budget, corners, shadow, wheel")
suite("x86-display-2", "core",
      [DISPLAY, "app:logview", "lib:textsize.lua", "lib:keys.lua", "files:hal/pc/i8042*",
       "files:hal/keys.c", "app:gallery"],
      "run_screenshot.py phases log view .. drag order on x86: log view, text size, resize, triangle, "
      "repaints, unknown keys, power setting, volume keys, compositor budget, corners, shadow, wheel")
suite("arm-display-3 x86-display-3", "core",
      [DISPLAY, "lib:faces.lua", "files:assets/fonts/*", "files:assets/wallpapers/*", "app:preferences",
       "app:sysmon", "app:tracker", "app:calc", "app:launcheredit", "program:launcher", "program:save",
       "lib:startup.lua", "lib:panel.lua", "lib:places.lua", "lib:sidebar.lua", "lib:keys.lua"],
      "run_screenshot.py phases faces .. panel: faces, wallpapers, direct menu, super drag, no title "
      "bar, tabs, appearance, deskbar(+focus, layers), starting, desktop, places, Open/Save panel")
suite("arm-display-4 x86-display-4", "core",
      [DISPLAY, "app:machine", "app:sysmon", "app:camera", "lib:camera.lua", "driver:usb/uvc_decode",
       "driver:usb/xhci", "lib:prockind.lua", "app:gallery", "files:user/examples/*/*",
       "app:hello-win", "app:drives", "lib:drivelist.lua", "app:tracker", "lib:iconsize.lua",
       "program:pointer"],
      "run_screenshot.py phases clipboard .. icon sizes: clipboard, cpu split, monitor, camera, "
      "reaped, clicks, graphical, replicants, window_manager, drives app, scale(+changed), icon sizes")
suite("arm-display-5 x86-display-5", "core", [DISPLAY],
      "run_screenshot.py phase default look: the desktop's look on a machine with nothing saved")

# ---------------------------------------------------------------------------
# The window manager and Astra, one behaviour each.
# ---------------------------------------------------------------------------

suite("arm-windows x86-windows", "core", [WM, "app:deskbar", "app:calc", "program:tile"],
      "run_windows.py: twenty Calculators - the wm's window list paged, tile, /Running past 24 names")
suite("arm-wmwait x86-wmwait", "core", ["core", WM],
      "run_wmwait.py: the window manager sleeps to the tick a window asked for, and does not spin")
suite("x86-fieldselect", "core", [WM, "lib:keys.lua"],
      "run_fieldselect.py: ui.field's selection by double click, drag and keys, and a text emptied")
suite("x86-switcher", "core", [WM, "app:calc", "app:preferences"],
      "run_switcher.py: Super+Tab panel (lib/wm/switcher.lua) and Alt+Tab, with Calculator/Preferences")
suite("x86-welcome", "app", ["app:welcome", "lib:changes.lua", "files:user/changes/*", "lib:deskbarmenu.lua", "lib:prefs.lua",
                             "lib:zonelist.lua", "lib:keyboard.lua"],
      "run_welcome.py: Welcome's five pages - its files, the menu's applications, What's new")
suite("x86-quick", "app", ["app:quick", "lib:kosmosmenu.lua", "lib:audio.lua", "lib:backlight.lua",
                           "lib:prefs.lua", "program:screenshot"],
      "run_quick.py: quick settings - Super A, Do Not Disturb, the volume and mute, Screenshot")
suite("x86-launcher", "app", ["app:launchpad", "lib:launchgrid.lua", "lib:launchplaces.lua", "lib:settings.lua",
                              "lib:automate.lua", "app:preferences", "app:network", "app:tracker"],
      "run_launcher.py: the launcher pad's places - a page, a setting, a command, by keys and the pointer")
suite("x86-motion", "core", [WM, "app:deskbar", "app:tracker", "lib:prefs.lua"],
      "run_motion.py: motion (A5) - the minimise outline into the bar's button, back, and Reduce motion")
suite("x86-shortcuts", "core", [WM, "lib:prefs.lua", "app:terminal", "app:calc", "app:shortcuts"],
      "run_shortcuts.py: the person's global keys from /Home/Preferences/shortcuts, listening windows")
suite("x86-mediakeys", "core", [WM, "app:terminal", "lib:ui.lua"],
      "run_mediakeys.py: play, next and stop from the keyboard sent to the window making sound or called Music")
suite("x86-desktops", "core", [WM, SHELL, "app:loading", "app:tracker", "lib:startup.lua",
                               "lib:prefs.lua"],
      "run_desktops.py: Astra at boot, in its own style, its loading screen and startup items")
suite("x86-glass", "core",
      [WM, SHELL, "app:about", "app:passwords", "app:launchpad", "lib:notify.lua", "program:profile",
       "files:tools/run_gallery.py", "files:assets/wallpapers/*"],
      "run_glass.py: Liquid Glass's wallpaper glass, frosted dock, banner and window, lit rim")
suite("x86-menus", "core", [WM, SHELL, "app:pdfview"],
      "run_menus.py: menus in the window under Astra, the PDF viewer's three dots opened in its header")
suite("x86-deskdrive", "core", [WM, SHELL, "app:tracker", "lib:iconlayout.lua"],
      "run_deskdrive.py: Astra's desktop arrangement, and the Drive opened in a Tracker window")
suite("x86-magnet", "core", [WM, "app:tracker", "app:preferences", "lib:prefs.lua", "files:hal/pc/i8042*"],
      "run_magnet.py: Tracker dragged to edges and Super+arrow keys snap halves, quarters, thirds")
suite("x86-dock-1 x86-dock-2", "core",
      [WM, SHELL, "app:launchpad", "lib:launchgrid.lua", "app:calc", "app:preferences",
       "lib:prefs.lua", "files:assets/wallpapers/*", "program:setprop"],
      "run_dock.py --part 1|2: the Deskbar as a dock in Starlight, launcher pad, Kosmos menu, bar moved, "
      "wallpaper fill and centre at 1720x1440")
suite("x86-mouse", "core", [WM, "app:preferences", "lib:prefs.lua", "files:hal/pc/pointer.c",
                            "files:hal/pc/i8042*"],
      "run_mouse.py: Preferences' Mouse page - double-click span and pointer speed reach the wm and board")
suite("x86-capture", "core", [WM, "files:hal/pc/pointer.c", "files:hal/pc/i8042*"],
      "run_capture.py: pointer capture (wmproto.capture) with a PS/2 mouse: motion past the edge")
suite("x86-drawself", "core", [WM, "app:calc"],
      "run_drawself.py: every window draws its own frame; rescaled vs opened-at-150% pixel equal")
suite("x86-scene", "core", ["core", WM, SHELL, "app:calc", "app:preferences", "files:user/examples/*/*"],
      "run_scene.py: the window server composes the wm's scene - deskbar, icons, shadows, menus, scale")
suite("x86-notify", "core",
      [WM, "app:notifications", "server:notify", "program:notify", "lib:notify.lua", "app:preferences",
       "app:terminal", "app:deskbar", "program:crashreport", "lib:crashreport.lua"],
      "run_notify.py: banners, alerts, history, Do Not Disturb, Preferences' Notifications, crashes said")
suite("x86-scaled", "core",
      [WM, "app:notifications", "app:quick", "app:capture", "app:preferences"],
      "run_notify.py --scaled: windows placed by the screen's edge open whole at 125 and 200%")
suite("x86-controls", "core", [WM, "app:calc", "app:texteditor", "lib:findbar.lua"],
      "run_controls.py: every control published by name under /Running/<app>/controls (ui.lua)")
suite("x86-scriptable-1 x86-scriptable-2", "core", [WM, "program:automate", "lib:automate.lua", "lib:keys.lua",
                                 "lib:pixelkit.lua", "app:bluetooth", "app:maps", "app:calc"],
      "run_scriptable.py: every application publishes what it draws, pressed by name (ui.lua)")
suite("arm-launch x86-launch", "core", [WM, "app:Doom", "files:user/init/elfimage.c", "files:tools/installed.py"],
      "run_launch.py: the wm keeps answering while it reads Doom's installed image a window a pass")
suite("arm-game", "core", ["kit:game", "app:solar", "lib:solar", "program:frames"],
      "run_game.py: `solar --compare` - the Game Kit's rasterizer against soft.lua, pixel for pixel")
suite("x86-game", "core", ["kit:game", "app:solar", "lib:solar", "program:frames"],
      "run_game.py: `solar --compare` - the Game Kit's rasterizer against soft.lua, pixel for pixel")

# ---------------------------------------------------------------------------
# Storage: the disk, its protocol, the filesystem's format, the drives.
# ---------------------------------------------------------------------------

suite("x86-disk", "core",
      ["core", DISK, "files:hal/virtio/blk.c", "files:tools/kfs.lua", "program:attr", "program:cat",
       "program:cp", "program:diskinfo", "program:find", "program:ls", "program:mkdir", "program:mkfs",
       "program:mv", "program:rm", "program:save", "program:touch", "program:which"],
      "run_disk.py: what is written to the disk survives a power-off; two boots of one image")
suite("arm-interchange", "core",
      [DISK, "files:tools/kfs.lua", "program:zip", "program:unzip", "program:df", "program:rm",
       "program:open", "lib:zip.lua", "lib:writedoc.lua", "kit:compress"],
      "run_interchange.py: kfs.lua put/get - files into and out of the image, zip both ways")
suite("arm-queries x86-queries", "core",
      ["core", DISK, "server:ramfs", "server:appfs", "server:binfs", "files:user/init/init.lua",
       "program:launcher", "program:kits", "lib:deskbarmenu.lua", "kit:pdf", "lib:clock.lua",
       "lib:text.lua", "lib:video.lua", "program:play"],
      "run_queries.py: attributes and live queries on both kinds of mount, the namespace's paths, "
      "/Kosmos/Apps, Kits and Deskbar listed, launchers")
suite("arm-diskwire x86-diskwire", "core", [DISK, "program:keyring", "program:checkhome"],
      "run_diskwire.py: diskfs refuses every malformed diskproto.h request by number and stays whole")
suite("x86-confine", "core", [DISK, "server:binfs", "program:forecast", "lib:prefs.lua"],
      "run_confine.py: a program that declares its folders reaches those and nothing else of /Home")
suite("arm-slowdisk x86-slowdisk", "core", [DISK, "files:hal/virtio/wait.c", "files:hal/virtio/blk.c"],
      "run_slowdisk.py: a disk throttled to 16 KB/s is waited for, and the driver stays in step")
suite("x86-ahci", "core", ["driver:storage/ahci", "server:drives", "lib:blocks.lua", "lib:drivelist.lua",
                           "lib:gpt.lua"],
      "run_ahci.py: the AHCI driver finds the q35 controller, reads the disk, serves it read only")
suite("x86-satahome", "core", ["driver:storage/ahci", DISK, "lib:blocks.lua", "program:mkfs",
                               "program:save", "program:disks", "program:diskinfo"],
      "run_sata_home.py: /Home on a SATA partition named by GUID, formatted only on `mkfs --yes`")
suite("x86-satadrives", "core", ["driver:storage/ahci", "server:drives", DISK, "lib:drivelist.lua",
                                 "app:drives", "lib:sidebar.lua", "files:user/servers/drives_decode*",
                                 "files:user/include/drivesproto.h", "files:tools/kfs.lua"],
      "run_sata_drives.py: a disk like the M700's - EFI, reserved, Windows, Kosmos Home and "
      "Sandboxes - every partition named in the Drives window, Home's facts, Open at /Home, "
      "Home never served by the drive server")
suite("arm-fonts x86-fonts", "core", ["kit:gfx", "lib:faces.lua"],
      "run_fonts.py: CJK faces loaded from /Home/Fonts the first time a character needs one (gfx)")
suite("arm-keyring x86-keyring", "core", [KEYRING, "program:mailpass"],
      "run_keyring.py: the keyring made, reopened and set aside across three boots; forged copy refused")
suite("arm-loader x86-loader", "core",
      ["core", "files:user/init/elfimage.c", "kit:apptest", "kit:posixtest", "files:runtime/posix/*",
       "app:Doom", "app:Quake", "app:SNES", "files:tools/protostamp.py"],
      "run_loader.py: programs from their own ELF image - apptest, posixtest, broken/stale refused, Doom")
suite("arm-syscalls x86-syscalls", "core", ["core", "kit:syscalltest", "server:appfs", "server:devices"],
      "run_syscalls.py: random input for every system call; no server ended, Nebula's pools back where they were")
suite("x86-protocols-1 x86-protocols-2", "core",
      ["core", "files:user/include/*proto.h", "files:user/servers/*", "files:user/drivers/usb/*",
       "files:user/drivers/bluetooth/*"],
      "run_protocols.py: random requests to every server and rings a program lies in; none ends, none keeps anything")
suite("arm-tcc x86-tcc", "core",
      ["files:user/init/elfimage.c", "kit:apptest", "kit:tcc", "files:tools/protostamp.py"],
      "run_loader.py with apps-tcc: the loader's checks on images TinyCC linked")
suite("arm-tcc-2 x86-tcc-2", "core",
      ["kit:tcc", "lib:tccbuild.lua", "program:tcc", "kit:apptest", "files:tools/installed.py"],
      "run_tcc.py: C compiled and linked inside Kosmos through tccbuild.lua; errors on their line")

# ---------------------------------------------------------------------------
# The network and what speaks over it.
# ---------------------------------------------------------------------------

suite("arm-network x86-network", "core",
      ["core", NET, "files:hal/pc/virtio.c", "program:fetch", "program:httpd", "program:neofetch",
       "program:netframe", "program:netstat", "program:ping", "lib:http.lua"],
      "run_network.py: virtio-net frames in a pcap, ARP, DHCP, TCP, a page fetched, httpd served")
suite("arm-tls x86-tls", "core", [TLS, NET, "program:fetch", "lib:http.lua"],
      "run_tls.py: fetch https:// through the TLS Kit - right certificate, four refusals, roots")
suite("x86-tcploss", "core", [NET, "program:vncd"],
      "run_tcploss.py: TCP resends through opt/kosmos/net_drop, a whole screen by VNC three times")
suite("x86-tcpmtu", "core", [NET, "program:vncd"],
      "run_tcploss.py --mtu: path MTU 1400 answered with fragmentation-needed, segments made 1360")
suite("x86-tcpin x86-tcpfar", "core", [NET, "program:netspeed"],
      "run_tcpin.py (--far): out-of-order kept in the ring, window scaling; 8 MB SHA-256 whole")
suite("x86-udp", "core", [NET, "program:udp"],
      "run_udp.py: datagrams and a multicast group on a wire of its own, IGMP, ARP, echo")
suite("x86-firewall", "core", [NET, "program:telnetd", "program:host", "files:tools/run_udp.py"],
      "run_firewall.py: a neighbour let in, a stranger's scan, ping and datagrams not; forged addresses, one owner a port, a flood of SYNs")
suite("x86-firewalld", "core", [NET, "server:firewalld", "server:fwconf", "program:fw", "lib:firewall.lua",
                               "files:user/include/fwproto.h", "files:tools/run_firewall.py",
                               "files:tools/run_udp.py"],
      "run_firewalld.py: Home and Public, who may reach a program, blocked, disconnected, the log; kept across restarts")
suite("x86-firewallwin", "app", [NET, WM, SHELL, "server:firewalld", "server:fwconf", "app:firewall", "app:servers",
                                 "program:fw", "lib:firewall.lua", "lib:automate.lua",
                                 "files:tools/firewallwin_probe.lua", "files:tools/run_firewall.py",
                                 "files:tools/run_udp.py"],
      "run_firewallwin.py: the Firewall window - Home, nobody, chosen, blocked, disconnected - and what the wire then sees")
suite("x86-timed", "core", [NET, "program:timed", "lib:sntp.lua", "lib:timesync.lua", "lib:tzif.lua",
                           "files:kernel/wallclock.c"],
      "run_timed.py: timed sets the clock and the zone at boot from fake servers; Set Now; a refusal, a wrong stamp and silence leave it")
suite("x86-tun", "core", [NET, "program:tun", "files:tools/run_udp.py"],
      "run_tun.py: tun0 beside the card - routes, the server's own, the kill switch, TCP's MSS")
suite("x86-vpn", "core", [NET, KEYRING, "server:wgd", "kit:wireguard", "kit:crypto", "lib:vpn.lua",
                          "program:vpn", "files:user/include/vpnproto.h", "files:tools/wgpeer/*",
                          "files:tools/run_udp.py"],
      "run_vpn.py: wgd against wireguard-go - a page, a name and a megabyte through the tunnel, no leak")
suite("x86-lock-keyring", "core", [KEYRING, "kit:crypto", "program:locktest", "program:mailpass",
                                   "files:user/include/lockproto.h"],
      "run_lock_keyring.py: the keyring sealed under a password - set, wrong, right, changed, removed, power cuts, forgot")
suite("x86-lock", "core", [WM, KEYRING, "kit:crypto", "program:locktest", "lib:kosmosmenu.lua",
                          "files:user/include/lockproto.h"],
      "run_lock.py: the lock screen - Super+L, no window shown, keys kept from the window behind, waits")
suite("x86-autologin", "core", [WM, KEYRING, "kit:crypto", "program:locktest",
                               "files:user/include/lockproto.h", "files:tools/run_lock.py"],
      "run_autologin.py: signed in at boot - ticked on the sheet, nothing asked, turned off by the password")
suite("x86-lockpage", "core", [WM, KEYRING, "kit:crypto", "program:locktest", "app:preferences",
                              "lib:settings.lua", "files:user/include/lockproto.h",
                              "files:tools/run_lock.py"],
      "run_lockpage.py: Preferences' Lock page - Change, signing in at boot, Measure, Remove, by the pointer")
suite("x86-vpnwin", "core", [NET, KEYRING, WM, SHELL, "server:wgd", "kit:wireguard", "lib:vpn.lua",
                             "lib:wgconf.lua", "lib:indicators.lua", "lib:automate.lua",
                             "app:network", "files:tools/vpnwin_probe.lua", "files:tools/vpnwin_panel.lua",
                             "files:tools/run_vpn.py", "files:tools/wgpeer/*", "files:tools/run_udp.py"],
      "run_vpnwin.py: Network's VPN page - a provider's file added, switched on, the Deskbar's key")
suite("x86-mdns", "core", [NET, "server:mdnsd", "program:mdns", "lib:mdns.lua", "program:sharing",
                           "app:connect", "app:chat", "lib:netshares.lua", "files:user/servers/dnsmsg*"],
      "run_mdns.py: mdns browse/resolve against a peer, and sharing announced as Studio2 (mdnsd)")
suite("arm-share x86-share", "core", [SMB, "files:tools/smbrelay.py"],
      "run_share.py --part 1: smbfs signs into Samba - dialects, signing, sealing, the relay's bites")
suite("arm-share-2 x86-share-2", "core", [SMB, "app:tracker", "program:cat", "program:cp"],
      "run_share.py --part 2: a share is a folder under /Network, big reads, gone away and back")
suite("arm-share-3 x86-share-3", "core", [SMB, "app:tracker", "app:connect", "lib:netshares.lua",
                                          "lib:places.lua"],
      "run_share.py --part 3: Connect to Server and Tracker on the share, password field, amber band")
suite("arm-share-4 x86-share-4", "core", [SMB, KEYRING],
      "run_share.py --part 4: the keyring remembers a share's password across boots")
suite("x86-smbd", "core", ["server:smbd", "files:user/servers/smbrpc*", "files:user/servers/smbpath*",
                           "program:sharing", KEYRING, "app:servers"],
      "run_smbd.py: smbd shares /Home folders read only to smbclient; told through its own door")
suite("x86-tiles", "core", ["server:tiles", "program:tiles", "lib:tiles.lua", "kit:map", "lib:json.lua",
                            "kit:compress"],
      "run_tiles.py: /Tiles with several sources at once, cache folders, formats, slow server")
suite("arm-telnetd x86-telnetd", "app", ["program:telnetd", "lib:remoteshell.lua",
                                          "files:tools/kosmos_telnet.py", "app:tracker"],
      "run_telnetd.py: telnetd and the Mac's client - output, cd, get, input, exit codes, Control-C")
suite("x86-sshd", "app", ["program:sshd", "program:ssh-keys", "kit:ssh", "lib:remoteshell.lua",
                          "server:keyring", "program:locktest"],
      "run_sshd.py: sshd and the Mac's ssh - keys, password, commands, exit codes, a terminal, waits")
suite("x86-vt", "app", ["app:terminal", "kit:vt", "kit:console", "lib:shell/pipes.lua"],
      "run_vt.py: a program's grid in the Terminal - escape sequences, the cursor's report, keys, RAW's wait")
suite("x86-ssh", "app", ["program:ssh", "kit:ssh", "program:sshd", "app:terminal", "kit:vt",
                         "lib:netstream.lua", "lib:knownhosts.lua", "lib:askline.lua",
                         "program:scp", "program:cp", SMB, "files:tools/run_sshc.py"],
      "run_sshc.py: ssh in the Terminal to the guest's own sshd - the key asked and kept, "
      "the password, a far prompt in a grid, a known server, a changed key refused, "
      "this computer's key, and scp up and down")
suite("x86-screens", "app", ["app:screens", "lib:rfb.lua", "program:vncd", "kit:gfx", "kit:compress",
                             "kit:network", "lib:pixelkit.lua", "files:tools/run_screens.py"],
      "run_screens.py: Remote Screen against a VNC server of the suite's own - a wrong password said, "
      "the picture exact by ZRLE and Raw, a change and a smaller screen, a click and keys, and vncd")
suite("x86-netsettings", "app", [NET, WM, "app:network", "lib:ipv4.lua", "lib:hardware.lua", "driver:net/e1000",
                                 "program:service", "files:tools/run_netsettings.py"],
      "run_netsettings.py: Network's Ethernet page - the cable off and on, its link, DHCP or typed in, kept across a stack restart")
suite("x86-handover", "core", [NET, "files:user/servers/netprobe.c", "files:user/servers/netprobe.h",
                               "files:user/servers/inetsum.h", "driver:net/e1000", "lib:wifi.lua",
                               "files:tools/run_handover.py"],
      "run_handover.py: a cable that reaches no internet hands over to Wi-Fi, is asked again, and takes "
      "over when it answers")
suite("x86-handed", "core", [DISK, WM, "app:filepanel", "lib:panel.lua", "lib:wmproto.lua", "files:user/lib/wm/panels.lua",
                             "files:user/lib/wm/pointer.lua", "files:tools/run_handed.py"],
      "run_handed.py: files dropped on a held program and pasted into it - it gets those, but for the ones their "
      "source does not reach")
suite("x86-groove", "app", ["app:groove", "kit:synth", "files:tools/run_groove.py"],
      "run_groove.py: Groove, held to its folders, saves its project, opens it and exports a WAV")
suite("x86-panel", "core", [DISK, WM, "app:filepanel", "app:texteditor", "lib:panel.lua", "lib:panelview.lua",
                            "lib:sidebar.lua", "files:user/lib/wm/panels.lua", "files:user/lib/wm/consent.lua",
                            "files:tools/run_panel.py"],
      "run_panel.py: the Open and Save window in its own process - a held program gets the file a person "
      "chose and nothing beside it")
suite("x86-language", "app", [WM, "app:network", "lib:words.lua", "lib:connections.lua", "lib:connview.lua",
                              "lib:wifi.lua", "lib:ipv4.lua", "files:user/languages/es/network.txt",
                              "files:tools/run_language.py", "files:tools/run_wifi.py"],
      "run_language.py: Network in Spanish, in a pretend language that finds what has no translation, and "
      "back in English")
suite("x86-connections", "app", [NET, WM, "app:network", "app:deskbar", "lib:connections.lua", "lib:connview.lua",
                                 "lib:indicators.lua", "lib:wifi.lua", "driver:net/e1000",
                                 "files:tools/run_connections.py", "files:tools/run_wifi.py"],
      "run_connections.py: Network's Connections page - the cable and Wi-Fi, one in use, the cable out "
      "and back, and the order dragged and kept")
suite("x86-remoteterm", "app", ["app:remoteterm", "lib:remotehosts.lua", "lib:knownhosts.lua",
                                "kit:ssh", "kit:vt", "program:sshd", "lib:netstream.lua",
                                "files:tools/run_remoteterm.py"],
      "run_remoteterm.py: Remote Terminal to the guest's own sshd - a host added and kept with no "
      "password, the new key asked and kept, the password, hello in the session, a changed key refused")
suite("arm-servers x86-servers", "app",
      ["app:servers", "lib:netprogram.lua", "program:telnetd", "program:httpd", "program:vncd",
       "files:tools/kosmos_vnc.py", "app:calc", "app:about", "app:groove", "app:terminal"],
      "run_servers.py: the Servers window, its servers kept starting at boot, VNC looked at")
suite("x86-attacked-1 x86-attacked-2", "core",
      ["server:net", "server:smbd", "lib:netprogram.lua", "program:telnetd", "program:sshd",
       "program:vncd", "program:httpd", "program:ircd", "server:firewalld", "kit:network", "kit:smb",
       "files:tools/attack.py"],
      "run_attacked.py: every server attacked from outside - silent visitors, endless lines, noise, "
      "paths outside the web folder, wrong passwords")
suite("x86-bluetooth", "core", ["driver:bluetooth", "driver:usb/btusb_decode", "driver:usb/xhci",
                                "program:bt", "lib:bluetooth.lua"],
      "run_bluetooth.py: the host stack over btsim through the USB driver's ring; bt scan")
suite("x86-btapp", "app", ["app:bluetooth", "driver:bluetooth", "lib:bluetooth.lua", KEYRING],
      "run_btapp.py: the Bluetooth window - Add with the digits, Forget, the switch")
suite("x86-wifi-window", "app", ["app:network", "app:quick", "app:deskbar", "app:passwords",
                                 "lib:wifi.lua", "lib:wifiarcs.lua", "server:wifid", "server:keyring",
                                 "driver:net/wifisim"],
      "run_wifi.py --window: Network's Wi-Fi page - networks heard, an open join, a wrong "
      "password refused in the sheet, WPA2 kept in the keyring and forgotten, the arcs' list")
suite("x86-wifi", "core", ["server:wifid", "files:user/servers/wifi/*", "driver:net/wifisim",
                           "files:user/kits/crypto/wpa.*", "files:user/include/wifiproto.h",
                           "program:wifi", "lib:wifi.lua"],
      "run_wifi.py: wifid over wifisim - a scan, an open join, a wrong password, WPA2, "
      "a lease, a ping and a page over the radio")

suite("x86-wifi-signin", "app", ["program:signin", "lib:signin.lua", "lib:wifi.lua", "app:deskbar",
                                 "app:notifications", "server:wifid", "driver:net/wifisim"],
      "run_wifi.py --signin: an open network's sign-in page said and opened, and nothing "
      "said on a network without one")

suite("x86-wifi-intel", "core", ["driver:net/iwx", "server:wifid", "files:user/include/wifiring.h",
                                 "program:wifi"],
      "run_wifi.py --intel: wifid over the Intel driver's door, iwxsim behind it; wifi scan")
suite("x86-wifi-stops", "core", ["driver:net/iwx", "server:wifid", "server:net",
                                 "files:user/include/wifiring.h", "program:wifi"],
      "run_wifi.py --stops: the Intel radio's firmware stops, the stack goes on, the radio comes back")
suite("x86-wifi-restarts", "core", ["driver:net/iwx", "server:wifid", "server:net",
                                    "files:user/include/wifiring.h", "program:wifi"],
      "run_wifi.py --restarts: the Intel driver and the station ended, stopped and started again")
suite("x86-wifi-both", "core", ["driver:net/iwx", "server:wifid", "files:user/include/wifiring.h",
                                "program:wifi"],
      "run_wifi.py --both: wifid handed the USB and Intel doors, the Intel radio taken by itself")

# ---------------------------------------------------------------------------
# Sound, pictures and film.
# ---------------------------------------------------------------------------

suite("arm-film", "app", [FILM, "program:listen", AUDIO_ARM],
      "run_film.py: listen plays MJPEG+AAC through video.lua, held sample for sample; Video opens it")
suite("x86-fsprobe", "core",
      [USB, "driver:usb/storage_decode", "server:drives", "lib:drivelist.lua",
       "files:user/servers/drives_decode*", "files:user/include/drivesproto.h",
       "files:tools/run_fsprobe.py"],
      "run_fsprobe.py: sixteen formats named at /Drives from their superblocks, four pages "
      "of fs.volumes, the M700's HFS+ on an MBR stick, drivelist.details")
suite("x86-ntfs", "core",
      [USB, "driver:usb/storage_decode", "server:drives", "server:ntfs",
       "files:user/servers/drives_decode*", "files:user/include/ntfsproto.h",
       "files:user/include/drivesproto.h", "files:runtime/ports/ntfs-3g/*",
       "files:runtime/upstream/ntfs-3g/*", "files:runtime/posix/*", "files:tools/ntfsimage.py",
       "files:tools/ntfsput.c", "files:tools/installed.py"],
      "run_ntfs.py: an NTFS stick at /Drives read by ntfs.elf (libntfs-3g), BitLocker listed, "
      "and the volume listed without the server")
suite("x86-hfsplus", "core",
      [USB, "driver:usb/storage_decode", "server:drives",
       "files:user/servers/drives_decode*", "files:user/servers/hfsplus_*",
       "files:user/include/drivesproto.h", "files:tools/hfsls.c"],
      "run_hfsplus.py: a Mac's HFS+ stick (MBR 0xAF) read at /Drives - names, free space, "
      "the film into a region, a file past its eighth piece; a zeroed partition read as nothing")
suite("x86-drivewrite", "core",
      [USB, "driver:usb/storage_decode", "server:drives", "lib:files.lua",
       "files:user/servers/drives_*", "files:user/servers/fat_*", "files:user/servers/exfat_*",
       "files:user/include/drivesproto.h", "files:user/include/blockproto.h",
       "files:tools/fatmac.py"],
      "run_drivewrite.py: FAT16, FAT32 and exFAT sticks changed by Kosmos and read by the Mac, "
      "ejected, and pulled out in a write")
suite("x86-sticktracker", "app",
      ["app:tracker", "app:drives", "program:cp", "lib:sticks.lua", "lib:sidebar.lua",
       "lib:filemenu.lua", "lib:fileview.lua", "lib:drivelist.lua", "lib:files.lua",
       "server:drives", "files:tools/fatmac.py"],
      "run_sticktracker.py: copies onto a stick, Eject in the middle of one, moves, deletes, "
      "drags and Stop in Tracker, and Eject in Drives, read by the Mac")
suite("x86-copyfiles", "app",
      ["app:tracker", "app:desktop", "app:texteditor", "program:wm", "lib:wmproto.lua",
       "lib:files.lua", "files:tools/run_sticktracker.py"],
      "run_copyfiles.py: files copied, cut and pasted by the keys between windows and the desktop")
suite("x86-film", "app", [FILM, "program:listen", AUDIO_X86],
      "run_film.py: listen plays MJPEG+AAC through video.lua, held sample for sample; Video opens it")
suite("x86-film-load", "app", [FILM, "program:listen", "program:spin", AUDIO_X86],
      "run_film.py --load: the same film under spinners in the display band")
suite("x86-player", "app", [["app:music", "lib:playqueue.lua", "lib:library.lua", "lib:covers.lua", "lib:tags.lua",
                             "lib:pictures.lua", "kit:playback", "kit:media"], AUDIO_X86],
      "run_player.py: the new Music in media.elf - an album played and heard, badges, library, mute")
suite("x86-playlists", "app", ["app:music", "lib:library.lua"],
      "run_playlists.py: a playlist made, filled, ordered, renamed and thrown away; a song rated")
suite("x86-radiopage", "app", ["app:music", "lib:radiopage.lua", "lib:radio.lua", "lib:stations.lua",
                                 "kit:network", "kit:playback", AUDIO_X86],
      "run_radiopage.py: a station added, played, paused and refused on Music's Radio page")
suite("x86-info", "app", ["app:music", "lib:infosheet.lua", "lib:library.lua"],
      "run_info.py: Info on one song and on three, kept by the library and never in the files")
suite("x86-columns", "app", ["app:music", "lib:library.lua"],
      "run_columns.py: the song list narrowed by genre, artist and album")
suite("x86-miniplayer", "app", [WM, "app:music", "app:deskbar", "lib:miniplayer.lua"],
      "run_miniplayer.py: Music folded, kept on top and opened again; the Deskbar's previous, pause and next")
suite("x86-equaliser", "app", ["app:music", "lib:equaliser.lua", "lib:audio.lua", AUDIO_X86],
      "run_equaliser.py: a tone cut by the equaliser, measured in the recording; the preamp, presets, the next song")
suite("x86-outputs", "app", ["app:music", "lib:audio.lua", "driver:usb/xhci", "driver:usb/uac"],
      "run_outputs.py: Music's sound moved between a USB speaker and the machine's own")
suite("x86-player-exact", "app", ["app:music", "lib:playqueue.lua", "lib:audio.lua", "kit:playback",
                                  "server:audio", "driver:usb/xhci", "driver:usb/uac"],
      "run_playerexact.py: a USB speaker sent two songs bit for bit, and the silence at a change of rate")
suite("x86-signalpath", "app", ["app:music", "lib:signalpath.lua", "lib:playqueue.lua", "lib:audio.lua"],
      "run_signalpath.py: a song bit-perfect, then changed by the volume, the equaliser and Even Volume")
suite("x86-crossfade", "app", ["app:music", "lib:playqueue.lua", "lib:tags.lua", "kit:playback"],
      "run_crossfade.py: an album's songs joined and another's faded, measured in the recording")
suite("x86-evenvolume", "app", ["app:music", "lib:playqueue.lua", "lib:tags.lua", "kit:playback"],
      "run_evenvolume.py: ReplayGain by song and by album, measured in the recording, and off")
suite("x86-upnext", "app", ["app:music", "lib:playqueue.lua", "lib:library.lua"],
      "run_upnext.py: songs put next, moved, taken out and cleared, and heard in that order")
suite("arm-media", "app", ["app:music", "lib:media.lua", "lib:wav.lua", "lib:tags.lua", "kit:playback",
                           "kit:mp3", AUDIO_ARM],
      "run_media.py: media.lua plays, seeks and finishes a tone, heard in the WAV; Music's bar seeks")
suite("arm-synth", "core", ["kit:synth", "app:groove", "lib:groove", AUDIO_ARM],
      "run_synth.py: the Synth Kit's thread plays rim shots on the beat, exports a WAV; Groove plays")
suite("arm-synth-load", "core", ["kit:synth", "app:groove", "lib:groove", "program:spin", AUDIO_ARM],
      "run_synth.py --load: the same under load, in the audio band")
suite("arm-midi x86-midi", "core", ["driver:usb/midi_decode", "driver:usb/xhci", "program:midi",
                                    "lib:midi.lua", "app:groove", "lib:groove", "kit:synth"],
      "run_midi.py: /Devices/midi with the virtual keyboard, refusals; Groove plays its pad (ARM)")
suite("arm-record x86-record", "app",
      ["app:camera", "lib:camera.lua", "kit:record", "driver:usb/uvc_decode", "driver:usb/xhci",
       "lib:video.lua", "kit:media", "program:frames"],
      "run_record.py: Camera records the test pattern to /Home/Captures; MP4 read and decoded")
suite("x86-record-screen", "app",
      ["program:record-screen", "lib:recording.lua", "kit:record", "kit:media", "lib:video.lua",
       "program:screenshot"],
      "run_record_screen.py: five seconds of the screen to /Home/Captures beside a screenshot; read and decoded")
suite("x86-tour", "app",
      ["program:tour", "lib:automate.lua", "program:record-screen"],
      "run_tour.py: a two-scene tour filmed by tour record; its scenes' times beside the film")

# ---------------------------------------------------------------------------
# Applications.
# ---------------------------------------------------------------------------

suite("arm-write x86-write", "app", [WRITE, "kit:gfx", "files:assets/fonts/*", "program:head"],
      "run_write.py: faces' metrics, paragraphs set, a hundred pages, a PDF read three ways")
suite("arm-writeapp x86-writeapp", "app", ["app:writer", WRITE, "kit:spell", "lib:spelling.lua", "lib:pagedraw.lua", "lib:pagedesk.lua",
                                           "app:pdfview", "lib:filetypes.lua", "lib:templates.lua",
                                           "files:tools/write_templates.*"],
      "run_writeapp.py: Write's page on the screen is the PDF Control-E exports, line by line;"
      " a save's preview, New from Template")
suite("x86-writestyles", "app", ["app:writer", "lib:stylebook.lua", "lib:richtext.lua", "lib:textedit.lua", "lib:inspector.lua",
                                 "files:tools/run_writestyles.py", "files:tools/test_stylebook.lua"],
      "run_writestyles.py: Write's own styles, of paragraphs and of words - updated, added, renamed, deleted")
suite("x86-writehead", "app", ["app:writer", "lib:headfoot.lua", "lib:pageset.lua", "lib:pdfwrite.lua", "lib:docxwrite.lua",
                               "lib:docxread.lua", "files:tools/run_writehead.py", "files:tools/run_write.py"],
      "run_writehead.py: Write's headers and footers - typed, fields, the first page's own")
suite("x86-writelink", "app", ["app:writer", "lib:richtext.lua", "lib:pageset.lua", "lib:pdfwrite.lua", "lib:docxwrite.lua",
                               "lib:docxread.lua", "lib:inspector.lua", "files:tools/run_writelink.py"],
      "run_writelink.py: Write's links - made, refused, opened, in the PDF and in Word's file, removed")
suite("x86-writetext", "app", ["app:writer", "lib:textdoc.lua", "lib:richhtml.lua", "lib:markdown.lua", "lib:mdstyle.lua",
                               "lib:panel.lua", "files:tools/run_writetext.py", "files:tools/test_textdoc.lua"],
      "run_writetext.py: Write's text and Markdown - opened, saved, written over only when asked, and a web page")
suite("x86-writenote", "app", ["app:writer", "lib:richtext.lua", "lib:pageset.lua", "lib:inspector.lua",
                               "files:tools/run_writenote.py"],
      "run_writenote.py: Write's footnotes - put in, numbered, pressed at the foot, undone, deleted")
suite("x86-writesection", "app", ["app:writer", "lib:richtext.lua", "lib:pageset.lua", "lib:writedoc.lua",
                                  "lib:pagedesk.lua", "files:tools/run_writesection.py"],
      "run_writesection.py: Write's sections - columns under a heading, a landscape page, pressed in, undone, exported")
suite("x86-writeoutline", "app", ["app:writer", "lib:outline.lua", "lib:pageside.lua", "lib:pagedesk.lua",
                                  "lib:textedit.lua", "files:tools/run_writeoutline.py"],
      "run_writeoutline.py: Write's sidebar - its headings, a section dragged, its pages - and a table of contents")
suite("arm-editor x86-editor", "app", ["app:texteditor", "app:ide", "lib:docview.lua", "lib:textbuf.lua",
                                       "lib:keys.lua", "lib:textedit.lua"],
      "run_editor.py: keys typed into Text Editor and the IDE, saved with Control-S, read back")
suite("arm-ide x86-ide", "app", ["app:ide", "lib:lint.lua", "lib:lualex.lua", "lib:clex.lua",
                                 "lib:cdoc.lua", "lib:libdoc.lua", "lib:textsize.lua", "lib:textbuf.lua",
                                 "kit:console", "files:user/examples/*/*", "lib:bench.lua"],
      "run_ide.py: the IDE's editor keys, saving, project memory, Run/Stop, checking, Find a file")
suite("arm-cafesa3d-1 arm-cafesa3d-2 x86-cafesa3d-1 x86-cafesa3d-2", "app",
      ["app:cafesa3d", "kit:3d", "kit:game", "lib:k3dgpu.lua", "lib:scenefile.lua", "lib:translators", "lib:formats.lua",
       "lib:panel.lua", "lib:weblink.lua"],
      "run_cafesa3d.py --part 1|2: select, outline, hide, orbit, wireframe; scenes edited and saved")
suite("arm-script x86-script", "app", ["app:cafesa3d", "kit:3d", "lib:scenefile.lua"],
      "run_script.py: Cafesa3D's Script panel - runs, undo, refusals, budget, saved with the scene")
suite("arm-mail x86-mail", "app", [MAIL, NET, "lib:regions.lua"],
      "run_mail.py --part 1: imap.lua/smtp.lua against mailpeer over TLS - IDLE, CONDSTORE, STARTTLS")
suite("arm-mail-2 x86-mail-2", "app", [MAIL, "lib:automations.lua", "program:autod", "lib:automate.lua"],
      "run_mail.py --part 2: maild syncs, keeps and sends; an automation on a mail arriving")
suite("arm-mail-3 x86-mail-3", "app", [MAIL, "lib:http.lua", "lib:pagedraw.lua"],
      "run_mail.py --part 3: the Mail window - lists, an HTML message as text with no WebKit")
suite("arm-mail-4 x86-mail-4", "app", [MAIL, "lib:addresses.lua"],
      "run_mail.py --part 4: the composer - Reply All, threading, Bcc, drafts, refused recipient")
suite("arm-mail-5 x86-mail-5", "app", [MAIL, "lib:panel.lua", "app:texteditor"],
      "run_mail.py --part 5: attachments - saved, opened in Text Editor, attached and forwarded")
suite("arm-mail-6 x86-mail-6", "app", [MAIL],
      "run_mail.py --part 6: several accounts, All Inboxes, Flagged, search, From chosen")
suite("x86-mail-8", "app", [MAIL],
      "run_mail.py --part 8: R0 timings, the index, conversations, Load Older, body")
suite("x86-mail-9", "app", [MAIL, "lib:http.lua"],
      "run_mail.py --part 9: OAuth 2, XOAUTH2, a token refreshed")
suite("x86-mail-10", "app", [MAIL, "lib:ui.lua"],
      "run_mail.py --part 10: several chosen, Junk, 200 moved in one UID MOVE")
suite("x86-mail-11", "app", [MAIL, "lib:addresses.lua"],
      "run_mail.py --part 11: R0 against the server - 10,000 served, Load Older, the window, addresses on the worker")
suite("x86-mail-12", "app", [MAIL, "kit:webkit", "lib:weblink.lua", "program:wm"],
      "run_mail.py --part 12: a message in WebKit - flex, grid, cid:, Load Pictures, no scripts, links")
suite("x86-mail-19", "app", [MAIL, "kit:webkit", "lib:weblink.lua", "program:wm"],
      "run_mail.py --part 19: part 12 with the rule that holds the network unable to compile")
suite("x86-mail-13", "app", [MAIL],
      "run_mail.py --part 13: Mail's folders - a message dragged onto one, made, renamed, moved to the Trash")
suite("x86-mail-14", "app", [MAIL, "kit:spell", "lib:spelling.lua", "lib:docview.lua", "app:mailsettings"],
      "run_mail.py --part 14: spelling in the composer - waves, the menu, Add to Dictionary, the switch")
suite("x86-mail-15", "app", [MAIL, "lib:richview.lua", "lib:mailtext.lua", "lib:richhtml.lua", "lib:textedit.lua",
                             "app:mailsettings"],
      "run_mail.py --part 15: a styled message - typed, sent as text and HTML, plain and back, its draft")
suite("x86-mail-16", "app", [MAIL, "lib:people.lua", "lib:addresses.lua"],
      "run_mail.py --part 16: contacts - the card, Add to Contacts, changed, a group written to, a .vcf in and out")
suite("x86-mail-17", "app", [MAIL],
      "run_mail.py --part 17: rules made in Mail Settings and applied as mail arrives, their order, and Reading")
suite("x86-mail-18", "app", [MAIL, "lib:ui.lua"],
      "run_mail.py --part 18: every control Mail publishes pressed by its name")
suite("arm-mail-7 x86-mail-7", "app", [MAIL],
      "run_mail.py --part 7: POP3 over TLS and STLS, and maild keeping a POP3 account")
suite("x86-maps", "app", ["app:maps", "kit:map", "lib:mapstyle.lua", "lib:tiles.lua", "server:tiles",
                          "program:tiles", "lib:themes.lua"],
      "run_maps.py: Maps' window, search and places, the world from a tile server, a stalled host")
suite("x86-weather", "app", ["app:weather", "lib:weather.lua", "lib:tiles.lua", "server:tiles",
                             "program:forecast", "files:tools/run_weather.py",
                             "files:tools/weatherpeer.py", "files:tools/weatherfixtures.py",
                             "files:tools/examples.py"],
      "run_weather.py: forecast at the prompt, Weather's window, places found, added and "
      "removed, Offline, the IDE's example")
suite("x86-photocrop", "app", ["app:photo", "kit:picture", "lib:cropview.lua", "lib:cropframe.lua",
                               "lib:photosave.lua", "lib:photoedit.lua",
                               "lib:pictures.lua", "lib:photos.lua", "files:user/kits/gfx/exif.*",
                               "files:tools/run_photocrop.py"],
      "run_photocrop.py: Photo Viewer - a frame dragged, Save Copy's pixels, a photograph straightened")
suite("x86-photoadjust", "app", ["app:photo", "kit:picture", "lib:adjustview.lua", "lib:develop.lua",
                                 "lib:photoedit.lua", "lib:photosave.lua", "lib:photos.lua",
                                 "files:user/kits/gfx/develop.*", "files:user/kits/gfx/scopes.*",
                                 "files:tools/run_photoadjust.py"],
      "run_photoadjust.py: Photo Viewer - the sliders and Looks on the screen and in the copy, the histogram")
suite("x86-photoexport", "app", ["app:photo", "kit:picture", "lib:exportsheet.lua", "lib:photosave.lua",
                                 "files:user/kits/gfx/exif.*", "files:user/kits/gfx/resample.*",
                                 "files:tools/run_photoexport.py"],
      "run_photoexport.py: Photo Viewer - the Export sheet: a size, an edit, the camera's facts and the place")
suite("x86-photos", "app", ["app:photo", "kit:picture", "lib:photos.lua", "lib:picturezoom.lua", "lib:library.lua", "lib:pictures.lua",
                            "files:user/kits/gfx/exif.*", "files:tools/run_photos.py"],
      "run_photos.py: Photo Viewer - a folder stepped through, zoom, full screen, the EXIF Info panel")
suite("x86-sketch", "app", ["app:sketch", "files:tools/run_sketch.py"],
      "run_sketch.py: Sketch - a drag through the tablet draws a stroke on its canvas")
# `files:` for the app: `app:sketch` is the drawing app (`user/bin/apps/sketch.lua`).
suite("x86-paint", "app", ["files:user/installed/Paint/*", "lib:paintdoc.lua", "kit:picture", "kit:canvas",
                           "files:runtime/upstream/skcms/*", "files:tools/run_paint.py",
                           "files:tools/installed.py"],
      "run_paint.py: Kosmos Paint in media.elf - a picture and a Multiply layer on the screen as the "
      "host composes them, saved as a .paint and opened again")
suite("x86-copypicture", "app", FILM + ["app:camera", "lib:camera.lua", "app:cafesa3d", "app:writer", "app:calc", "lib:wmproto.lua",
                                        "files:tools/run_copypicture.py", "files:tools/installed.py"],
      "run_copypicture.py: Camera's frame, Video's frame and Cafesa3D's render copied with Ctrl C")
suite("x86-screenshot-app", "app", ["files:user/bin/programs/screenshot.lua", "lib:wmproto.lua",
                                    "files:tools/run_screenshot_app.py"],
      "run_screenshot_app.py: Screenshot S1 - the arrow left out of a picture and put in with "
      "--pointer, and each stage of the path timed")
suite("x86-capture-bar", "app", ["app:capture", "files:user/bin/programs/screenshot.lua",
                                 "files:user/bin/programs/record-screen.lua", "lib:wm/keys.lua",
                                 "files:tools/run_capture_bar.py"],
      "run_capture_bar.py: Screenshot S4 - the capture bar on Super+Shift+5 and S, Screen kept, "
      "the bar and the timer's count out of the picture, Super+Shift+4, Record Screen stopped")
suite("x86-screenshot-after", "app", ["files:user/bin/programs/screenshot.lua", "lib:screenthumb.lua",
                                      "lib:wm/pointer.lua", "files:tools/run_screenshot_after.py"],
      "run_screenshot_after.py: Screenshot S5 - the thumbnail, its buttons under the pointer, Copy, "
      "Move to Trash, a drag onto Tracker, six seconds, the banner with it off")
suite("x86-backlog-pull", "app", ["lib:backlog.lua", "files:user/bin/programs/report.lua",
                                  "files:tools/backlog.py", "files:tools/run_backlog_pull.py",
                                  "files:tools/kosmos_telnet.py"],
      "run_backlog_pull.py: Kosmos Backlog's report and tools/backlog.py - items written, pulled "
      "byte for byte, only what changed fetched again, answers checked")
suite("x86-backlog", "app", ["app:backlog", "lib:backlog.lua", "files:user/bin/programs/report.lua",
                             "files:tools/run_backlog.py"],
      "run_backlog.py: Kosmos Backlog's window - 300 items read on its worker, the counts, "
      "Waiting for Me, a search, a conversation, a thumbnail, and an answer arriving by the pulse")
suite("x86-paintbrush", "app", ["files:user/installed/Paint/*", "kit:canvas", "kit:brush",
                                "lib:undo.lua", "files:tools/run_paintbrush.py",
                                "files:tools/run_paint.py", "files:tools/installed.py"],
      "run_paintbrush.py: Kosmos Paint's brush and eraser - a stroke painted, undone and "
      "redone, and the eraser's, through the tablet")
suite("x86-picturekit", "core", ["kit:picture", "files:runtime/upstream/skcms/*", "files:tools/run_picturekit.py",
                              "files:tools/test_picture.c", "files:tools/installed.py"],
      "run_picturekit.py: the Picture Kit in media.elf - PNG, JPEG, TIFF, BMP, GIF, WebP and AVIF decoded "
      "to the size, depth and pixels test_picture decoded on the Mac, EXIF orientation applied")
suite("x86-transfer", "core", [SMB, "kit:ssh", "kit:ftp", "program:cp", "lib:netshares.lua", "files:user/servers/ftpfs*", "files:tools/ftppeer.py", "files:tools/run_transfer.py", "files:tools/test_netfs_peer.c"],
      "run_transfer.py: SFTP, FTP and FTPS under /Network - a write, a folder, a rename, a delete, copy jobs both ways, a cut copy resumed from its .part, an FTPS key pinned")
suite("x86-transfer-window", "app", ["app:transfer", "app:connect", "program:cp", SMB, "kit:ftp", "files:user/servers/ftpfs*", "lib:remotehosts.lua", "lib:knownhosts.lua", "files:tools/run_transfer.py", "files:tools/ftppeer.py"],
      "run_transfer.py --window: Transfer's window - an FTP server without TLS said so, connected and saved, a download, an upload, Keep Both")
suite("x86-news", "app", ["program:newsd", "lib:feeds.lua", "lib:http.lua", "lib:json.lua", "kit:xml", "files:tools/run_news.py", "files:tools/newspeer.py"],
      "run_news.py: newsd against newspeer - nine channels in four formats eight at a time, a 301 moving the address, the second look all 304 with no body, a new item kept, a failure moving the next look out, follow and unfollow, a pulse")
suite("x86-irc", "app", ["kit:irc", "program:chatd", "app:chat", KEYRING, "files:tools/run_chat.py", "files:tools/ircpeer.py"],
      "run_chat.py: chatd against ircpeer - TLS, CAP 302, SASL, joins, a long line split, a mention, coming back after a drop, the history file")
suite("x86-irc-window", "app", ["app:chat", "program:chatd", "kit:irc", KEYRING, "files:tools/run_chat.py", "files:tools/ircpeer.py"],
      "run_chat.py --window: Chat's window - opens on its file, two networks, a pending line, banners, a second launch shows a path, a paste asked about, the irc door, Browse Channels filtered and joined")
suite("x86-irc-login", "app", ["program:chatd", "kit:irc", WM, "files:tools/run_chat.py", "files:tools/ircpeer.py"],
      "run_chat.py --login: the Kosmos network written on a fresh /Home and joined at boot without the window, after the network is up; off by one switch")
suite("x86-ircd", "core", ["program:ircd", "kit:irc", TLS, NET, "files:tools/run_ircd.py"],
      "run_ircd.py: Kosmos's chat server to clients on this Mac - its certificate, rooms, modes, what was missed, a flood, passwords, SASL, Disconnect")
suite("x86-ircd-window", "app", ["app:servers", "app:chat", "program:ircd", "program:chatd", "lib:invitation.lua",
                                "lib:mdns.lua", TLS, NET, "files:tools/run_ircd.py"],
      "run_ircd.py --window: the Servers window's Chat page, an invitation pasted into Chat, a changed certificate")
suite("x86-ircd-chat", "app", ["program:ircd", "program:chatd", "kit:irc", TLS, NET, "files:tools/run_ircd.py"],
      "run_ircd.py --chat: chatd on the same machine with it - the certificate remembered, a changed and an unknown one refused")
suite("x86-ask", "core", [WM, "kit:thread", "lib:files.lua"],
      "run_ask.py: window:ask - a worker asleep while its window ticks and takes clicks, answers in done, a busy worker's window closed leaving no thread")
suite("x86-tracker", "app", ["app:tracker", "lib:files.lua", "kit:thread"],
      "run_tracker.py: Tracker's rows open on a double click and only on one")
suite("x86-trackerlist", "app", ["app:tracker", "kit:thread", "kit:folder", "lib:fileview.lua", "lib:files.lua", "lib:filetypes.lua", "lib:prefs.lua"],
      "run_trackerlist.py: Tracker's list view on ui's columns - dates, widths kept, menus")
suite("x86-folders", "core", ["app:tracker", "kit:thread", DISK, "server:ramfs", "files:user/servers/folderwatch*",
                              "lib:pulse.lua", "files:kernel/ipc.c"],
      "run_livefolders.py: Tracker relists a folder on the disk's and /Temporary's pulses (P4)")
suite("x86-quicklook", "app", ["app:tracker", "lib:preview.lua", "lib:formats.lua", "lib:viewers", "lib:playcontrols.lua", "lib:pictures.lua", "lib:pdf.lua",
                               "kit:pdf", "lib:media.lua", "lib:video.lua", "app:photo", AUDIO_X86],
      "run_quicklook.py: Space in Tracker - picture, text, PDF, WAV heard, MP4 playing; Photo opens")
suite("x86-preview", "app", ["app:preview", "app:tracker", "lib:preview.lua", "lib:formats.lua", "lib:viewers",
                             "lib:playcontrols.lua", "lib:picturezoom.lua", "lib:photos.lua",
                             "lib:docview.lua", "lib:markdown.lua", "lib:mdstyle.lua", "lib:filetypes.lua", "lib:pictures.lua", "lib:pdf.lua", "kit:pdf",
                             "lib:media.lua", "lib:video.lua", AUDIO_X86],
      "run_preview.py: Preview's window - picture, PDF, song, film, zoom, arrows, from Tracker's panel")
suite("x86-previewwords", "app", ["app:preview", "lib:preview.lua", "lib:formats.lua", "lib:viewers", "lib:docview.lua",
                                  "lib:pdf.lua", "lib:pdfpage.lua", "kit:pdf", "lib:pageset.lua", "lib:textedit.lua",
                                  "lib:docxread.lua", "lib:wmproto.lua"],
      "run_previewwords.py: Preview's find bar, words selected and copied, File Types")
suite("x86-previewpane", "app", ["app:tracker", "lib:previewpane.lua", "lib:preview.lua", "lib:formats.lua", "lib:viewers",
                                 "lib:playcontrols.lua", "lib:fileview.lua", "lib:media.lua", AUDIO_X86],
      "run_previewpane.py: the panel beside Tracker's list - each kind of file, its edge, keys and memory")
suite("x86-askmodel", "app", ["lib:askmodel.lua", "lib:askmodel", "lib:sse.lua", "lib:http.lua", "lib:json.lua",
                              "lib:llm.lua", "lib:netstream.lua", "kit:thread", "files:user/servers/llm*"],
      "run_askmodel.py: an answer as it arrives - cut, quiet, refused, stopped; the LLM server and four services")
suite("x86-xavierasks", "app", ["app:assistant", "lib:modelservices.lua", "lib:modelpicker.lua", "lib:askmodel.lua",
                                "lib:askmodel", "lib:conversations.lua", "lib:http.lua"],
      "run_xavierasks.py: a service's model chosen and asked from Xavier's window, its cost, and the limit")
suite("x86-modelservices", "app", ["app:assistant", "lib:modelservices.lua", "lib:modelsheet.lua", "lib:askmodel.lua",
                                   "lib:askmodel", "lib:http.lua", "lib:prefs.lua", "files:user/servers/keyring*",
                                   "files:user/servers/keyfile*"],
      "run_modelservices.py: Xavier's services - keys refused, kept, removed; another address; prices and the limit")
suite("x86-wallpapers", "app", ["app:preferences", "lib:prefs.lua", "lib:wm", "lib:panel.lua",
                                "app:tracker", "lib:places.lua", "files:assets/wallpapers/*"],
      "run_wallpapers.py: Preferences' wallpaper carousel, wm's thumbnails, Choose a picture")
suite("x86-prefsystem", "app", ["app:preferences", "lib:settings.lua", "lib:devices.lua",
                                "lib:hardware.lua", "lib:clock.lua", "lib:wm",
                                "files:hal/pc/smbios*"],
      "run_prefsystem.py: Preferences' System page, both passes, its buttons")
suite("x86-pdfkit", "core", ["kit:pdf", "lib:pdf.lua", "lib:pdfpage.lua", "files:tools/mkpdf.py"],
      "run_pdfkit.py: the PDF Kit's text, outline, render and boxes, with controls")
suite("x86-pdfview", "app", ["app:pdfview", "kit:pdf", "lib:pdf.lua", "lib:pdfpage.lua",
                             "lib:recentdocs.lua", "files:tools/mkpdf.py"],
      "run_pdfview.py: the PDF Viewer - fit width, zoom, menus, sidebar thumbnails, find, copy")
suite("x86-watchdog", "core", ["files:user/drivers/net/e1000.c", "files:user/init/init.lua"],
      "run_watchdog.py: a driver that hangs is ended and started again, its card cut off from memory meanwhile")
suite("x86-setaside x86-careful", "core", ["program:setaside", "program:service", "lib:services.lua", "lib:notify.lua",
                               "app:notifications", "files:user/include/serviceproto.h",
                               "files:user/init/init.lua", "files:user/drivers/net/e1000.c"],
      "run_setaside.py: a driver left off is said once with Try Again, which starts it")
suite("x86-sharp", "app", ["app:pdfview", "app:writer", "lib:pagedesk.lua", "files:tools/stretched.py"],
      "run_sharp.py: PDF Viewer and Kosmos Write drawn at the screen's pixels at 125%, with a control")
suite("x86-automate", "app", [AUTOMATE, "app:calc", "app:texteditor", "lib:mailout.lua"],
      "run_automate.py: automation verbs - open, press, read, menu, type, mail, check, copy, notify")
suite("x86-autod", "app", [AUTOMATE, "program:autod", "lib:automations.lua", "lib:autoscript.lua", "program:autoscript", "app:calc",
                           "lib:notify.lua"],
      "run_autod.py: autod runs automations by hand, on a file appearing, failures said once")
suite("x86-consent", "app", [AUTOMATE, "app:allowdrive", "program:autod", "lib:automations.lua", "lib:autoscript.lua", "program:autoscript", "lib:settings.lua",
                             "app:preferences", "app:calc"],
      "run_consent.py: a person asked before a program uses another's window, and the ways round it refused")
suite("x86-permits", "core", [DISK, WM, "app:allowapp", "lib:question.lua", "files:user/lib/wm/permits.lua",
                              "files:user/servers/permitd.c", "files:user/servers/permits.c",
                              "files:user/include/permitproto.h"],
      "run_permits.py: what a person allowed each program on the disk, kept for its exact files")
suite("x86-appaccess", "core", [DISK, WM, "app:appaccess", "lib:appaccess.lua", "app:filepanel", "lib:panel.lua",
                                "files:user/servers/permitd.c", "files:user/servers/permits.c",
                                "files:user/include/permitproto.h", "files:tools/run_permits.py"],
      "run_appaccess.py: a folder and a file taken back from a running application, and only by a person")
suite("x86-automations", "app", ["app:automations", AUTOMATE, "program:autod", "lib:automations.lua", "lib:autoscript.lua", "program:autoscript",
                                 "app:calc", "program:chatd", "files:tools/ircpeer.py"],
      "run_automationswin.py: the Automations window - Run now, history, switch, new, steps")
suite("arm-sysmon x86-sysmon", "app", ["app:sysmon", "lib:sysmon", "kit:series", "lib:meters.lua", "lib:pulse.lua",
                            "lib:procshare.lua", "lib:drivelist.lua", "lib:gpu.lua", "lib:hardware.lua",
                            "app:deskbar", "lib:indicators.lua",
                            "lib:prockind.lua", "lib:wmproto.lua", "lib:prefs.lua", "lib:clock.lua",
                            "lib:filetypes.lua", "lib:proctable.lua", "program:spin",
                            "program:clocks", "app:scheduler"],
      "run_sysmon.py: System Monitor - inventory rows 1-86, 96-99, 102 on their pages, Memory and Heat and power, QEMU's absences, cost, pages, paces, Programs' columns, rows and End, Deskbar meters")
suite("x86-sysmon-io", "app", ["app:sysmon", "lib:sysmon", "kit:series", "lib:meters.lua",
                               "server:net",
                               "server:drives", "lib:drivelist.lua", "driver:usb/xhci",
                               "lib:proctable.lua", "lib:http.lua", "files:tools/fatstick.py",
                               "files:tools/run_sysmon.py"],
      "run_sysmon.py --io: GPU, Disks and Network pages - a stick read, the network pulled, Programs' search")
suite("x86-sysmon-cores", "app", ["app:sysmon", "lib:sysmon", "kit:series", "lib:procshare.lua",
                                  "files:tools/run_sysmon.py"],
      "run_sysmon.py --cores: the Processor page with twenty-four cores, every one read and no word cut")
suite("x86-scheduler", "app", ["app:scheduler", "lib:scheduling.lua", "files:kernel/sched*",
                               "lib:wm/gamemode.lua", "lib:meters.lua"],
      "run_scheduler.py: the Scheduler window - lanes, Fair (round-robin), 20 ms turn, game mode")
suite("x86-gpu", "core", ["program:gpustat", "program:gpu", "lib:gpu.lua",
                            "program:rendering", "lib:rendering.lua", "driver:display/intelgpu"],
      "run_gpu.py: gpustat, the gpu programs, contexts, the desktop's label and rendering modes with no Intel GPU")
suite("x86-clipboard-1", "app", ["program:wm", "lib:ui.lua", "lib:wmproto.lua", "lib:wm/keys.lua",
                                   "lib:wm/osd.lua", "lib:automate.lua"],
      "run_clipboard.py 1: Control-A, C, X and V answered in a quarter of the applications (clipboard C2)")
suite("x86-clipboard-2", "app", ["program:wm", "lib:ui.lua", "lib:wmproto.lua", "lib:wm/keys.lua",
                                   "lib:wm/osd.lua", "lib:automate.lua"],
      "run_clipboard.py 2: Control-A, C, X and V answered in a quarter of the applications (clipboard C2)")
suite("x86-clipboard-3", "app", ["program:wm", "lib:ui.lua", "lib:wmproto.lua", "lib:wm/keys.lua",
                                   "lib:wm/osd.lua", "lib:automate.lua"],
      "run_clipboard.py 3: Control-A, C, X and V answered in a quarter of the applications (clipboard C2)")
suite("x86-clipboard-4", "app", ["program:wm", "lib:ui.lua", "lib:wmproto.lua", "lib:wm/keys.lua",
                                   "lib:wm/osd.lua", "lib:automate.lua"],
      "run_clipboard.py 4: Control-A, C, X and V answered in a quarter of the applications (clipboard C2)")
suite("x86-select", "app", ["program:wm", "lib:ui.lua", "lib:textbuf.lua", "lib:markdown.lua",
                            "app:preview", "lib:viewers", "lib:docview.lua", "app:logview", "lib:wmproto.lua", "lib:automate.lua"],
      "run_select.py: a Reader paragraph and a Log Viewer line selected by a drag and copied (clipboard C3)")
suite("x86-dots", "app", ["app:passwords", "app:shortcuts", "app:bluetooth", "app:launcheredit",
                          "app:preview", "app:machine", "app:mixer", "app:scheduler",
                          "app:sandboxes", "app:preferences", "app:servers", "app:fractal",
                          "lib:automate.lua"],
      "run_dots.py: the three dots in twelve windows, each one's own row and Shortcuts, "
      "and This Machine's Full Report pressed from them")
suite("x86-machine", "app", ["app:machine", "lib:devices.lua", "lib:hardware.lua", "server:devices",
                             "app:deskbar", "files:hal/pc/pci.c"],
      "run_machine.py: This Machine's cards, By connection, No driver; the Deskbar's USB indicator")
suite("x86-fractal", "app", ["app:fractal", "kit:compute", "lib:eukernels.lua", "driver:display/intelgpu"],
      "run_fractal.py: GPU Fractal draws on the processor and says there is no GPU")
suite("x86-install", "app", ["program:install", "program:pkg", "lib:packages.lua", "lib:download.lua",
                             "lib:zip.lua", "lib:http.lua"],
      "run_install.py: packages listed, installed, reinstalled, a bad zip refused")
suite("x86-packages", "app", ["app:packages", "program:pkg", "lib:packages.lua", "lib:zip.lua",
                              "lib:http.lua"],
      "run_packages.py: the Packages window - update, install with a dependency, remove")
suite("x86-essentials", "app", ["program:systemapps", "program:pkg", "lib:packages.lua", "lib:notify.lua",
                                "files:tools/run_install.py", "files:tools/packages.py"],
      "run_essentials.py: a release offers Essentials; the Launcher's come in signed; a removed app stays out")
suite("x86-packages-signed", "app", ["app:packages", "program:pkg", "lib:packages.lua", "lib:download.lua", "lib:http.lua",
      "kit:crypto", "files:tools/run_install.py", "files:tools/packages.py", "files:tools/signfile.c"],
      "run_packagessigned.py: a signed index accepted, and a changed list, a missing signature and a swapped zip refused")
suite("x86-onrequest", "app", ["program:pkg", "program:wm", "program:systemapps", "lib:packages.lua",
                               "lib:deskbarmenu.lua", "lib:kosmosmenu.lua", "lib:http.lua",
                               "app:launchfail", "lib:launchwhy.lua"],
      "run_onrequest.py: an offered application kept, marked, and brought then opened by name; "
      "one install of a package at a time; a start that failed said in a window")
suite("x86-updating", "app", ["program:systemapps", "program:pkg", "program:wm", "lib:packages.lua",
                              "server:notify", "lib:notify.lua", "app:notifications", "app:deskbar",
                              "app:quick", "app:launchpad", "lib:kosmosmenu.lua", "lib:dock.lua",
                              "lib:download.lua", "lib:http.lua", "lib:wmproto.lua",
                              "files:user/include/notifyproto.h"],
      "run_updating.py: the update at login - a banner that fills, dependencies first, a click on "
      "one still waiting opened on its new copy, the end said; Do Not Disturb's ring and Quick "
      "settings' row; the server gone, an alert with Try Again, which finishes it")
suite("arm-passwords x86-passwords", "app", ["app:passwords", KEYRING],
      "run_passwords.py: Passwords lists, sorts, shows, notes, searches and deletes keyring entries")
suite("arm-diskbench x86-diskbench", "app", ["program:diskbench", "lib:diskbench.lua", DISK],
      "run_diskbench.py: Disk Benchmark finds /Home, every row a number or a reason, file removed")
suite("arm-shell x86-shell", "core",
      ["server:ramfs", "program:acpi", "program:attr", "program:df", "program:du", "program:grep",
       "program:head", "program:keys", "program:kill", "program:mkdir", "program:say", "program:stat",
       "program:tail", "program:touch", "program:tree", "program:wc", "program:which",
       "program:cat", "program:sort", "program:uniq", "lib:shell", "app:terminal"],
      "run_shell.py: the prompt's verbs agree with each other on /Temporary; pipes and redirects on the shell library")
suite("arm-nogame x86-nogame", "app", ["app:Doom", "app:Quake", "files:runtime/libc/malloc.c",
                                       "files:user/init/elfimage.c"],
      "run_nogame.py: Doom and Quake start on an empty WAD/pak and come back to Lua cleanly")
suite("x86-llm", "core", [LLM, "program:llm", "program:models", "program:ready"],
      "run_llm.py: /Running/llm answers byte for byte as the kit on the Mac; refusals, stop")
suite("x86-llm-vk", "core", [LLM, "kit:vulkan", "program:models", "program:ready"],
      "run_llmvk.py: llm-vk.elf from /Home/System/LLM, on lavapipe; F16 answers the kit's; fallback")
suite("x86-xavier", "app", ["app:assistant", "program:xavier", "lib:conversations.lua", "lib:xavierbox.lua",
                            "lib:models.lua", LLM],
      "run_assistant.py: Xavier's window - questions, follow-ups, Stop, conversations kept, settings")
suite("x86-llmmon", "app", ["app:llmmon", "kit:series", "program:llm", "program:xavier", LLM],
      "run_llmmon.py: the LLM Monitor and `llm` count askers and tokens; llm inside")
suite("x86-models", "app", ["program:models", "lib:models.lua", "lib:download.lua", "lib:http.lua",
                            "lib:json.lua", TLS],
      "run_models.py: models search/files/get from a Hugging Face stand-in, cut off and resumed")
suite("x86-modelspage", "app", ["app:assistant", "lib:models.lua", "lib:download.lua", "lib:xavierbox.lua",
                                LLM, TLS],
      "run_modelspage.py: Xavier's Models page - search, Get, Pause, Resume, Load")

# ---------------------------------------------------------------------------
# Sandboxes (ARM, at EL2).
# ---------------------------------------------------------------------------

suite("arm-sandbox-androidbinder", "core", [SANDBOX, "files:tools/alpine.py", "files:tools/android_*.py",
                                           "files:tools/run_android_binder.py"],
      "run_android_binder.py: binderfs and its three devices in the lts kernel, none in virt")
suite("arm-sandbox-linux", "core", [SANDBOX, "files:tools/alpine.py"],
      "run_sandbox.py: Alpine in a VM - sandbox run/images, a shell, exit code, starts with Kosmos")
suite("arm-sandboxwin", "app", ["app:sandboxes", SANDBOX],
      "run_sandboxwin.py: the Sandboxes window - cards, Start, Console, Restart, Settings, New, Stop")
suite("arm-sandbox-linuxwin", "core", ["app:linux", SANDBOX, "files:user/include/vmmscreen.h"],
      "run_linuxwin.py: Linux's virtio-gpu screen in a window, pointer and keyboard into the guest")
suite("arm-sandbox-linuxsetup", "app", ["app:linux", SANDBOX, NET],
      "run_linuxsetup.py: the Linux window makes its disk, installs Alpine over the network, boots it")


# ---------------------------------------------------------------------------
# The check.
# ---------------------------------------------------------------------------

def resolve(subject):
    """The paths a subject names, from the top of the tree; empty when none."""
    if subject == "core":
        return ["(core)"]

    kind, _, name = subject.partition(":")
    found = []

    def there(*rel):
        for r in rel:
            if os.path.exists(os.path.join(ROOT, r)):
                found.append(r)

    if kind == "app":
        there("user/bin/apps/%s.lua" % name, "user/bin/apps/%s" % name, "user/installed/%s" % name)
    elif kind == "program":
        there("user/bin/programs/%s.lua" % name)
    elif kind == "lib":
        there("user/lib/%s" % name)
    elif kind == "kit":
        if os.path.isdir(os.path.join(ROOT, "user/kits", name)):
            found.append("user/kits/%s" % name)
    elif kind == "server":
        there("user/servers/%s.c" % name)
    elif kind == "driver":
        found += [os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, "user/drivers", name + "*"))]
    elif kind == "files":
        found += [os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, name))]

    return found


def main():
    sys.path.insert(0, HERE)
    import gate

    problems = []
    names = {s.name for s in gate.SUITES}
    unwatched = [s.name for s in gate.SUITES if not s.watch]

    for name in SUBJECTS:
        if name not in names:
            problems.append("%s: not a suite in tools/gate.py" % name)
        elif name not in unwatched:
            problems.append("%s: has a watch in tools/gate.py, so it needs no subjects" % name)

    for name in unwatched:
        if name not in SUBJECTS:
            problems.append("%s: a suite without a watch, and no subjects here" % name)

    for name, entry in SUBJECTS.items():
        if entry["tier"] not in ("core", "app"):
            problems.append("%s: tier %r is neither core nor app" % (name, entry["tier"]))
        if not entry["subjects"]:
            problems.append("%s: no subjects" % name)
        if not entry.get("why"):
            problems.append("%s: no why" % name)
        for s in entry["subjects"]:
            if s != "core" and s.partition(":")[0] not in ("app", "program", "lib", "kit", "server",
                                                           "driver", "files"):
                problems.append("%s: %r is no kind of subject" % (name, s))
            elif not resolve(s):
                problems.append("%s: %r names nothing in the tree" % (name, s))

    tiers = {}
    for entry in SUBJECTS.values():
        tiers[entry["tier"]] = tiers.get(entry["tier"], 0) + 1
    whole = sorted(n for n, e in SUBJECTS.items() if "core" in e["subjects"])
    subjects = {s for e in SUBJECTS.values() for s in e["subjects"]}

    print("suites: %d in gate.py, %d without a watch, %d here" % (len(names), len(unwatched), len(SUBJECTS)))
    print("tiers: %s" % ", ".join("%s %d" % kv for kv in sorted(tiers.items())))
    print("distinct subjects: %d" % len(subjects))
    print("marked `core` (whole system, %d): %s" % (len(whole), " ".join(whole)))

    if problems:
        print("\nFAIL: %d problem(s)" % len(problems))
        for p in problems:
            print("  " + p)
        return 1

    print("PASS: every suite without a watch has subjects, and every subject names a path")
    return 0


if __name__ == "__main__":
    sys.exit(main())
