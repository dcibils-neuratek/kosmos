# Kosmos
#
# make qemu     build and run under QEMU virt, with a window
# make serial   the same, serial only, no window
# make test     run the suite under QEMU, exit code 0 or 1
# make screenshot  boot, screendump, and check the picture QEMU scans out
# make check-lua   parse every .lua file and check the globals it reads
# make debug    the same as qemu, stopped, with a gdbserver on :1234
# make clean

# Stated rather than left to fall out of rule order. Make takes the first
# explicit target it sees as the default, and adding a rule above `all`
# silently changes what a bare `make` builds.
.DEFAULT_GOAL := all

#
# **Which processor.** `ARCH=x86_64` builds the second one.
#
# The 64-bit line was drawn where it is precisely so that this is a new
# `arch/` and not a refactor: `kernel/` has no architecture-specific
# instruction left in it, and what a port has to supply is six headers.
#
# It began as a bring-up - the boot path, the serial port and enough C to
# report that long mode was on - and grew one piece at a time from there,
# the order this project used on ARM and for the same reason: a kernel that
# cannot print is a kernel debugged by bisecting a hang. It is the whole
# system now, SMP and the desktop included, and the processor `make test`
# runs its suites on and the ThinkPad, M700 and Mac Pro sticks are built
# for (`make x86-build`, `make MEGA=1 x86-usb-image`). The default stays
# `aarch64`, which every path written before there was a second one assumes.
#
ARCH    ?= aarch64

CROSS   := $(if $(filter x86_64,$(ARCH)),x86_64-elf-,aarch64-elf-)
CC      := $(CROSS)gcc
OBJDUMP := $(CROSS)objdump
OBJCOPY := $(CROSS)objcopy
NM      := $(CROSS)nm

SIZE    := $(CROSS)size

# Which of the three images is being built. The test and bench builds each
# carry a Lua chunk the shipping one must not, so their user images are
# different binaries and cannot share a directory or a generated .c with it -
# `make` and `make test` would trade stale ones back and forth.
#
# **`make qemu` is the whole system, at 1920x1080.**
#
# Doom, the browser, the network, every demo - because the thing you want to
# do with an operating system you are building is use it, and a build that
# leaves half of it out is a build that tells you about half of it. The
# variants exist so that *a suite* can be small and quick, not so that the
# machine you sit in front of is.
#
# `FULL=0` opts out and gives the lean image, which is a couple of seconds
# quicker to link and 3.5 MB smaller. The test and bench images set their
# own shape and are left alone: `make test` builds a chunk the shipping
# image must not carry, and its whole value is being fast enough to run
# without thinking about it.
#
# **And the licence, which follows from the first line.** Nothing here is
# linked dynamically, so what an image carries decides its terms, and
# `LICENSE` says which, and the About window reads it out of the image. The
# image `FULL=1` builds carried FFmpeg's LGPL decoder until M6d, and
# `media.elf` carries FFmpeg now; Doom, which made it a
# GPLv2 work until 28 September, is an application beside it now
# (`docs/elf.md` step 5), and `doom.elf` is the GPLv2 work.
#
# **`MEGA=1` is `FULL=1` now, and kept so the command a stick is built with
# still works.** It was everything this tree could put in one image: what
# `FULL=1` turns on, and Quake. Lite XL left the tree on 26 September, and
# Doom, Quake and the Super Nintendo are installed applications since 28
# September (`docs/elf.md` step 5) - images of their own that `make apps`
# links and a stick carries in `/Home/Apps` - so there is nothing left that
# only MEGA carries. The test and bench images ignore it as they ignore
# `FULL`, and the checks that build a variant of their own say `MEGA=`.
#
ifeq ($(MEGA),1)
ifndef TEST
ifndef BENCH
FULL   := 1
endif
endif
endif

FULL ?= 1

ifeq ($(FULL),1)
ifndef TEST
ifndef BENCH
FULL_IMAGE := 1
WALLPAPERS := 1
FILTERS := 1
BOOK := 1
FB   ?= 1920x1080
endif
endif
endif

#
# **Composed, not chosen.** This was a chain of else-ifs, so a build with
# Doom and the browser in it called itself `-doom` and shared a directory
# with one that had no browser - two different binaries under one name,
# which `make` settles by timestamp and gets wrong. Each switch that changes
# what the userland image carries adds its own part now: `-test`, `-bench`,
# `-full` (and `-ffmpeg`, until M6d). Doom and Quake are installed applications with images
# of their own (`docs/elf.md` step 5) and are no part of it. `-full` was
# `-web` until 6 December 2026, named for NetSurf, which went with Mail's
# move to WebKit (`docs/mailweb.md` W6); what still makes the full image
# another binary is the C Kit, the wallpapers, the filter lists and the book.
#
# It has to come *after* the block above, because `:=` expands where it
# stands: when `FULL` set `WEB` (now `FULL_IMAGE`) below this line, it was not visible here
# and the full build went into the lean build's directory - which is the
# collision this name exists to prevent, arrived at from the other
# direction.
#
#
# The architecture is part of it, and only when it is not the default.
#
# Two architectures share this tree and their objects are not
# interchangeable - an x86-64 `.o` in `build/kernel/` would be found by
# make, be newer than its source, and be linked into an ARM image, which
# fails at the link with a message about incompatible formats and no hint at
# all about why. Left out of the name for aarch64 so that every path in
# every document that was written before there was a second one still says
# what it says.
VARIANT := $(if $(filter-out aarch64,$(ARCH)),-$(ARCH))$(if $(TEST),-test)$(if $(BENCH),-bench)$(if $(FULL_IMAGE),-full)

#
# **Defined here, beside VARIANT, and not beside the flags that use it.**
# `UCFLAGS` and `ULDFLAGS` are `:=` assignments and expand it on the spot;
# further down it expanded to nothing, and what that produced was a userland
# compiled with `-DKOSMOS_USER_BASE=` and an `#error` that fires. That is
# the good outcome - the same mistake with `X86_BUILD` silently produced a
# generated file named `/font_8x16.c`, and with `FULL` and `VARIANT` it
# produced an image built at the wrong size. Three times now.
#
# Where a process image is linked, which has to agree with `USER_VA_BASE` in
# `arch/$(ARCH)/mmu.h`. The linker cannot read a C header, so those two are
# the irreducible pair; everything else takes it from here.
#
# Three things consume it: `user/user.ld` through `--defsym`, and
# `user/include/kosmos.h` through `-DKOSMOS_USER_BASE`, which is where the
# userland's own idea of its heap and stack comes from. That header used to
# write the number a third time and it went wrong the first time anything
# changed it - see the comment there.
#
# **The two architectures differ and the reason is the code model.** x86-64
# addresses static data with a sign-extended 32-bit displacement by default,
# which reaches -2GB to +2GB - and 0x80000000 is exactly the first address
# it cannot. The whole image fails to link with `relocation truncated to
# fit`, hundreds of times. So the user region there begins at 1 GB, which is
# also the boundary of the first PDPT slot: the kernel gets slot 0 and a
# process gets 1 upward, which is the same arrangement AArch64 has one level
# up. `mmu_init` panics if RAM would reach that far.
# AArch64's is at 256 GB, above any RAM its boards have (`arch/aarch64/mmu.h`).
USER_BASE := $(if $(filter x86_64,$(ARCH)),0x40000000,0x4000000000)

# What the image was built for, in the boot banner and along the bottom of
# the desktop. One place, because it was two: the kernel's generated
# version.c had it right and the userland's had "QEMU virt aarch64" written
# into it, so the desktop on the x86 machine named the other one.
#
# **What it was built for, not what it is running on.** The PC build said
# "QEMU q35 x86-64" here, and a ThinkPad printed that as its Host in
# `neofetch` and its Platform in About. The PC board reads the machine's name
# out of SMBIOS now (`hal_machine_ident`), so this names the board, which is
# true of every machine the image boots. The ARM string keeps QEMU in it
# because it is true there: that board's addresses are `virt`'s, and it runs
# on nothing else.
PLATFORM := $(if $(filter x86_64,$(ARCH)),PC x86-64,QEMU virt aarch64)


# Where generated sources go. Defined here rather than beside the rules that
# produce them, because SRCS below is a := assignment and expands it on the
# spot; further down it would expand to nothing and the object would be
# named build//init_bin.c.o.
# The display size, as `make FB=1920x1080`.
#
# These two constants are used in one file and nowhere else, so they go on
# that file's compile line rather than into CFLAGS. Putting them in CFLAGS
# was easier and wrong: every object depends on the flags it was built with,
# so changing the screen size rebuilt the kernel, the interpreter and the
# whole userland - seventy-eight objects to change one number that seven of
# them have never heard of.
ifdef FB
FB_FLAGS := -DFB_WIDTH=$(firstword $(subst x, ,$(FB))) \
            -DFB_HEIGHT=$(word 2,$(subst x, ,$(FB)))
endif

# What this build calls itself.
#
# VERSION is edited by a person. The rest is worked out here: the commit if
# there is one, and the date of that commit rather than the date of the
# build - so an unchanged tree produces an unchanged string, and `make` on a
# machine that has nothing to do still has nothing to do.
# major.minor.revision, from the VERSION file so that bumping it is an edit
# to one line and not a search.
#
#   revision   every push
#   minor      every milestone
#   major      when we decide something was big enough
#
# `make bump`, `make bump-minor` and `make bump-major` move it.
VERSION := $(shell cat VERSION 2>/dev/null || echo 0.0.0)

# The two names, which are not the same thing and were one for too long.
# Kosmos is the operating system - the servers, the desktop, the userland.
# Nebula is the microkernel underneath it: threads, address spaces, IPC,
# capabilities, and nothing else.
OS_NAME     := Kosmos
KERNEL_NAME := Nebula


GEN := build/gen$(VARIANT)

# The host-side Lua checks. Up here for the same reason GEN is: the rules
# that use them are read further down, and a target line is expanded when
# make reads it, so a variable defined below would be empty there.
HOST_CC := cc
HOSTDIR := build/host

# The library, without the two mains and without linit's open-everything.
LUA_HOST_SRCS := $(filter-out lua/upstream/lua.c lua/upstream/luac.c \
                              lua/upstream/linit.c, $(wildcard lua/upstream/*.c))

# Both halves of user/bin/, in one list. `apps/` and `programs/` are a
# reading order for whoever opens the tree; `/bin` itself is flat, and
# `progs2c.py` serves each file under its basename.
#
# **An app is one file or a directory, and both are gathered here.** Most
# are a single `.lua`. The four with a vendored engine under them - Doom,
# Quake, the Super Nintendo and the browser - own a directory with
# their own C in it, because that C is not reusable and never was: it is
# the binding to one engine, for one app. Diego, 23 September: "a kit is a
# reusable piece of code that an app, service, or server can leverage and
# reuse. doom is an specific app."
BIN_LUA := $(wildcard user/bin/apps/*.lua) $(wildcard user/bin/apps/*/*.lua) \
           $(wildcard user/bin/programs/*.lua)

LUA_FILES := user/init/init.lua $(BIN_LUA) $(wildcard user/installed/*/*.lua) \
             $(wildcard user/lib/*.lua) $(wildcard user/lib/translators/*.lua) $(wildcard user/lib/viewers/*.lua) \
             $(wildcard user/lib/askmodel/*.lua) $(wildcard user/lib/wm/*.lua) $(wildcard user/lib/groove/*.lua) \
             $(wildcard user/lib/sysmon/*.lua) $(wildcard user/lib/shell/*.lua) \
             $(wildcard user/tests/*.lua)

SRCS := boot/start.S \
        arch/aarch64/vectors.S \
        arch/aarch64/trap.c \
        arch/aarch64/mmu.c \
        arch/aarch64/cpu.c \
        arch/aarch64/switch.S \
        arch/aarch64/usercopy.S \
        arch/aarch64/fp.S \
        arch/aarch64/fp.c \
        arch/aarch64/el0.S \
        arch/aarch64/hyp.S \
        arch/aarch64/vcpu.c \
        hal/qemu-virt/uart.c \
        hal/qemu-virt/memory.c \
        hal/qemu-virt/gic.c \
        hal/qemu-virt/timer.c \
        hal/qemu-virt/rtc.c \
        hal/qemu-virt/power.c \
        hal/qemu-virt/virtio.c \
        hal/virtio/wait.c \
        hal/virtio/net.c \
        hal/virtio/snd.c \
        hal/qemu-virt/snd_bind.c \
        hal/fwcfg/fwcfg.c \
        hal/qemu-virt/fwcfg_mmio.c \
        hal/fwcfg/fbpixels.c \
        hal/fwcfg/ramfb.c \
        hal/virtio/gpu.c \
        hal/qemu-virt/fb.c \
        hal/virtio/input.c \
        hal/qemu-virt/input_bind.c \
        hal/keys.c \
        hal/pointer_edges.c \
        hal/qemu-virt/input_describe.c \
        hal/virtio/blk.c \
        hal/qemu-virt/blk_bind.c \
        hal/virtio/rng.c \
        hal/qemu-virt/entropy_bind.c \
        hal/qemu-virt/devices.c \
        kernel/console.c \
        kernel/screen.c \
        kernel/boot.c \
        $(GEN)/version.c \
        $(GEN)/font_8x16.c \
        runtime/libc/string.c \
        runtime/libc/setjmp-$(ARCH).S \
        kernel/panic.c \
        kernel/pmm.c \
        kernel/pmm_place.c \
        kernel/freemap.c \
        kernel/pool.c \
        kernel/thread.c \
        kernel/sched_rr.c \
        kernel/sched_prio.c \
        kernel/ipc.c \
        kernel/memobj.c \
        kernel/vm.c \
        kernel/sharemap.c \
        kernel/futex.c \
        kernel/reserve.c \
        kernel/irq.c \
        kernel/process.c \
        kernel/smp.c \
        kernel/spinlock.c \
        kernel/syscall.c \
        kernel/profile.c \
        kernel/entropy.c \
        kernel/wallclock.c \
        kernel/main.c \
        $(GEN)/init_bin.c

# What is not in that list, and why.
#
# **No Lua.** `CLAUDE.md` has said since the start that the kernel has none
# inside it from M4 onward, and until this commit that was simply untrue: the
# interpreter was most of the image, reachable from no code path, kept alive
# only because the tests drove the kernel through it. Those tests run at EL0
# now, where Lua does, and .text went from 204,800 bytes to 20,480.
#
# **No malloc, no math, no snprintf, no strtod, no stdio.** Every one of them
# was here for Lua. Nothing in kernel/, arch/ or hal/ allocates - the kernel's
# state is fixed pools - and a float anywhere in it is a bug that
# -mgeneral-regs-only turns into a compile error. The test image links them
# back for its own unit tests, which is where they are exercised.
#
# **No -lm**, for the same reason, and it goes back only in the test build.
#
# **No user/hello.S or user/faulty.S.** Those are the fixture blobs the tests
# run at EL0 to check that a process exits, that a null dereference kills only
# it, and that a syscall refuses a kernel pointer. Nothing outside the suite
# refers to them, so they were 4 KB of the shipping image that no code path
# could reach.
#
# What stays despite being unreachable in the shipping image is
# `fault_expect_begin`/`_end` in arch/aarch64/trap.c, and setjmp.S under it.
# Only the tests and the benchmarks call them. Compiling them out would mean
# the trap handler that ships is not the trap handler that was tested, and
# that is a worse trade than a couple of hundred bytes and one predictable
# branch on a path that is already an exception.

# Upstream Lua, for the user image. The core, plus the libraries that are
# allowed to exist.
#
# What is missing is the point, and it is a security decision rather than a
# build one (design.md 5.3): no liolib or loslib, because there is no global
# tree to open a path in and no wall clock; no loadlib, which wants dlopen;
# no ldblib, because debug.getupvalue breaks any abstraction built in Lua.
# linit.c is out too, since it opens all of them; user/init/lua_glue.c opens
# ours.
LUA_SRCS := \
        lua/upstream/lapi.c     lua/upstream/lcode.c    lua/upstream/lctype.c \
        lua/upstream/ldebug.c   lua/upstream/ldo.c      lua/upstream/ldump.c \
        lua/upstream/lfunc.c    lua/upstream/lgc.c      lua/upstream/llex.c \
        lua/upstream/lmem.c     lua/upstream/lobject.c  lua/upstream/lopcodes.c \
        lua/upstream/lparser.c  lua/upstream/lstate.c   lua/upstream/lstring.c \
        lua/upstream/ltable.c   lua/upstream/ltm.c      lua/upstream/lundump.c \
        lua/upstream/lvm.c      lua/upstream/lzio.c \
        lua/upstream/lauxlib.c  lua/upstream/lbaselib.c lua/upstream/lcorolib.c \
        lua/upstream/lstrlib.c  lua/upstream/ltablib.c  lua/upstream/lmathlib.c \
        lua/upstream/lutf8lib.c

# The test build is a separate image in a separate directory. Same sources
# plus the suite, with KOSMOS_TEST defined, so the tests cost the normal
# image nothing and the two never share a stale object file.
ifdef TEST
  BUILD     := build/test
  SRCS      += tests/tests.c
  # The EL0 fixture blobs, which only the suite runs.
  SRCS      += user/hello-$(ARCH).S user/faulty-$(ARCH).S user/pointer-$(ARCH).S
  # The libc the kernel no longer links, because the unit tests for it are
  # here and they call it directly. The shipping image needs none of it.
  SRCS      += runtime/libc/malloc.c \
               runtime/libc/math.c runtime/libc/snprintf.c \
               runtime/libc/strtod.c runtime/libc/strerror.c
  TESTDEFS  := -DKOSMOS_TEST -Itests
  # The user side needs the define too: main.c grows a chunk to dispatch to.
  UTESTDEFS := -DKOSMOS_TEST
else ifdef BENCH
  BUILD     := build/bench
  SRCS      += bench/bench.c
  TESTDEFS  := -DKOSMOS_BENCH -Ibench
  UTESTDEFS := -DKOSMOS_BENCH
else
  BUILD     := build
  TESTDEFS  :=
  UTESTDEFS :=
endif

TARGET := $(BUILD)/kosmos.elf

# Not to be changed without discussion. See CLAUDE.md.
#
# -mgeneral-regs-only is there because the kernel does not save FP/SIMD
# registers on a context switch. If something in the kernel needs a float,
# it is badly designed, and this turns that into a compile error rather than
# a corrupted register found three milestones later.
#
# **No heap flag, on either board, because the allocator grows.**
#
# `make DOOM=1` used to carry `-DUSER_HEAP_PAGES=3072`: Doom asks for a six
# megabyte zone before it draws anything and a fixed two megabyte heap
# could not hold it. That is a compile-time answer to a runtime question,
# and `runtime/libc/malloc.c` replaced it - `grow()` asks the kernel for
# another arena when the bins run dry, so a program that needs memory asks
# for it and one that does not never pays.
#
# **The flag outlived the reason and cost a quarter of a gigabyte.** The
# kernel allocates *and zeroes* `USER_HEAP_PAGES` for every process it
# builds, so twelve megabytes for Doom was twelve megabytes for the shell,
# the Deskbar, `binfs` and eighteen others: 21 processes at 13 MB each on a
# 507 MB machine. At the default they start at two and grow if they ever
# need to.
#
# It also had to be in two flag lists at once, which is how it was found.
# `X86_FLAGS` never had it, so that kernel mapped 512 pages while the
# userland compiled into it was built for 3072 - and `heap_init` was told
# it managed twelve megabytes of which two were mapped. The allocator never
# called `grow()`, because it believed it still had initial arena left. The
# TinyGL demos died at USER_HEAP + exactly 512 pages.
#
# One number in `user/include/kosmos.h` now, defaulted and not overridden,
# so there is no longer a `-D` that can be passed to one side and not the
# other.
#
CFLAGS_BASE := \
               -std=c11 -ffreestanding -nostdlib -nostartfiles \
               -Wall -Wextra -Werror -fno-common -fno-strict-aliasing \
               -O2 -g \
               -Iarch/$(ARCH) -Ihal -Ihal/virtio -Ihal/fwcfg -Ikernel -Iruntime/include -Iuser \
               $(TESTDEFS)

CFLAGS := $(CFLAGS_BASE) -mgeneral-regs-only

# The exceptions, and why there are any.
#
# -mgeneral-regs-only exists because the kernel may not touch an FP or SIMD
# register at all: lazy FP save (`arch/*/fp.c`) disarms them on a switch and
# serves the first use with a trap, which a kernel thread must never take.
# That reasoning covers kernel/, arch/ and hal/, and it still does.
#
# It cannot cover code whose entire job is floating point. math.c decomposes
# doubles and snprintf.c turns them into digits, and from the next commit Lua
# is here too, whose numbers are doubles. Those files get the same flags
# minus that one, so the boundary is per file and visible rather than a flag
# quietly dropped from the whole build.
CFLAGS_FP := $(CFLAGS_BASE)

# Lua, ours and upstream's alike, needs the Lua headers and the Kosmos
# configuration forced in front of every translation unit. -include is what
# lets `lua/upstream/` stay byte-for-byte what lua.org ships: every hook it
# overrides is guarded upstream by #if !defined, so arriving first is enough
# and `lua/patches/` stays empty. Used by the user link only; the kernel does
# not compile a line of it.
LUA_FLAGS := -Ilua/upstream -Ilua/kosmos -include lua/kosmos/kosmos_lua.h

# Upstream Lua is compiled with every flag our own code has, -Werror
# included, and is clean under them: unlike the other vendored code below,
# it needs no allowance.


$(BUILD)/runtime/libc/math.c.o:     CFLAGS := $(CFLAGS_FP)
$(BUILD)/runtime/libc/snprintf.c.o: CFLAGS := $(CFLAGS_FP)
$(BUILD)/runtime/libc/strtod.c.o:   CFLAGS := $(CFLAGS_FP)
$(BUILD)/$(GEN)/init_bin.c.o:        CFLAGS := $(CFLAGS_BASE)
# tests.c keeps the FP flags: it asserts on doubles, and one of its tests is
# that FP is usable at EL1 at all.
$(BUILD)/tests/tests.c.o:            CFLAGS := $(CFLAGS_FP)

# --build-id=none keeps a .note section out of an image that has no loader
# to read it.
#
# --no-warn-rwx-segments: the image is one ELF segment marked read, write and
# execute. The warning is aimed at userland binaries, where those flags are
# what the loader enforces. Here nothing reads them: there is no loader, QEMU
# copies the image in and jumps to it.
#
# The permissions that are real are the ones in the page tables, and since
# M1 they are enforced: .text is read-only and executable, .rodata read-only
# and never executable, everything else writable and never executable, with
# tests that assert a write to each of the first two faults. Splitting the
# ELF into matching segments would only make the file describe what the MMU
# already does.
LDFLAGS := -T boot/kosmos.ld \
           -Wl,--build-id=none \
           -Wl,--no-warn-rwx-segments \
           -Wl,-Map,$(BUILD)/kosmos.map

# ------------------------------------------------------------------
# The maths that is numerical analysis rather than bit manipulation.
#
# **This was `-lm` and the `-lm` was newlib's**, which worked because ARM's
# official GNU toolchain happens to bundle it. Homebrew's `x86_64-elf-gcc`
# ships `libgcc.a` and nothing else, so the second architecture found a
# dependency on what a toolchain vendor chose to package rather than on
# anything this system decided. `runtime/upstream/musl-math/README.kosmos.md`
# has the whole of it.
#
# Every file in it, compiled here rather than linked from an archive,
# because the closure was taken over undefined symbols and every one of
# them is reached.
# ------------------------------------------------------------------
MUSL := runtime/upstream/musl-math
MUSL_SRCS := $(wildcard $(MUSL)/src/math/*.c)

# `hidden` and `weak` are ELF visibility attributes musl's own build injects
# through a generated vis.h. This system links one static binary and has no
# use for either. Nothing in the vendored tree is modified; these come from
# outside it, which is the same arrangement lua/upstream/ has. `weak_alias`
# is the third, from musl's `features.h`: `remainder.c` names `drem` with
# it, an old name nothing here calls, so it names nothing.
#
# runtime/include first, so musl compiles against this system's headers.
# See the README for why musl's own include/ is not on this list.
MUSL_CFLAGS := -std=c99 -w -Dhidden= -Dweak= "-Dweak_alias(old,new)=" \
               -I$(MUSL)/src/internal -I$(MUSL)/arch/$(ARCH) \
               -I$(MUSL)/arch/generic -I$(MUSL)/include

#
# **libgcc, on the userland's link and nowhere else**: the compiler's own
# support routines, which `-nostdlib` leaves out along with the C library it
# was aimed at. FFmpeg's `av_sscanf` reads a number into a `long double`,
# which on AArch64 is a 128-bit float with no instructions behind it, so
# the compiler turns its arithmetic into calls - `__addtf3`, `__multf3` -
# that only libgcc defines. It is not a C library and brings none in; a
# function comes out of the archive only when a call names it. On x86-64 a
# `long double` is the x87's, in hardware, and nothing is taken.
#
LIBS := -lgcc

# The kernel links none of it. It has no floats by construction, and the one
# caller it ever had was Lua.
KLIBS :=

OBJS := $(addprefix $(BUILD)/,$(addsuffix .o,$(SRCS)))

DEPS := $(OBJS:.o=.d)

# ------------------------------------------------------------------
# The user side.
#
# A separate link, at a separate address, with a separate C library
# instance. Sharing the sources and not the objects is the point: the same
# libc is correct on both sides of the boundary and panic() means something
# different on each, so it is compiled twice rather than linked once.
#
# Under build/, with everything else this repository generates.
# ------------------------------------------------------------------

# Varies with the image for the same reason GEN does: the test and bench
# init.bin files are different binaries, and sharing a directory would mean
# sharing objects compiled with different flags.
#
# **This was `build-user$(VARIANT)` at the top level, and it made ten
# directories.** One per variant - `build-user-doom-web`,
# `build-user-x86_64-test`, and so on - each beside `arch/`, `kernel/` and
# `user/` in every file listing, and 802 MB of them. `make clean` removed
# four of the ten, which is how the other six accumulated.
#
# The comment here used to say a distinct top-level directory was necessary,
# because `build/user/x.c.o` would also match the kernel's `build/%.c.o`
# pattern "and which rule won would depend on how make breaks ties". That
# reasoning does not survive looking at the paths. An object keeps its
# source's path under the build root, so the userland's are
# `build/user/user/kits/gfx/gfx.c.o` - and the kernel's pattern matches that only
# with a stem of `user/user/kits/gfx/gfx`, whose prerequisite
# `user/user/kits/gfx/gfx.c` does not exist. Make discards a pattern rule whose
# prerequisites cannot be made, so there is no tie to break.
#
# It is also checked rather than argued: the kernel is built with
# `-mgeneral-regs-only`, so a userland file compiled by the wrong rule does
# not silently succeed - the first `float` in musl's math is a compile
# error. Every variant builds.
UBUILD := build/user$(VARIANT)

# TinyCC's source and the patched copy built from it (`docs/tinycc.md`): for
# the Mac's cross compilers in every build, and for the C Kit in the full one.
TCC_UP   := runtime/upstream/tinycc
TCC_HOST := $(HOSTDIR)/tinycc
TCC_KIT_TARGET := $(if $(filter x86_64,$(ARCH)),TCC_TARGET_X86_64,TCC_TARGET_ARM64)

USER_LIBC := runtime/libc/string.c \
             runtime/libc/malloc.c \
             runtime/libc/tls.c \
             runtime/libc/math.c \
             runtime/libc/fenv.c \
             runtime/libc/snprintf.c \
             runtime/libc/strerror.c \
             runtime/libc/strtod.c \
             runtime/libc/stdio.c \
             runtime/libc/scan.c \
             runtime/libc/time.c \
             runtime/libc/setjmp-$(ARCH).S \
             runtime/libc/callstack-$(ARCH).S \
             $(if $(filter aarch64,$(ARCH)),runtime/libc/halffloat-aarch64.c) \
             user/init/misc_user.c \
             user/init/clock_user.c \
             user/init/panic_user.c

#
# Quake, from Chocolate Quake, GPL like Doom - and, like Doom, an installed
# application since 28 September (`docs/elf.md` step 5): `make apps` links
# `QUAKE_SRCS` into `apps/quake.elf`, which lives in `/Home/Apps/Quake`
# beside `quake.lua` and the pak, and no system image carries it. It was
# `make QUAKE=1`, outside `FULL=1`.
#
# Chocolate Quake rather than the quakegeneric this began from, because
# quakegeneric says it builds only for 32-bit machines and Kosmos is only
# 64-bit; Chocolate Quake ships arm64 builds of the same WinQuake 1.09 code.
#
# **Two lists.** `QUAKE_ENGINE` is upstream's - 78 files, which `make quake`
# compiles on their own to say whether they still build against the shim.
# `QUAKE_SRCS` is what goes into the image: the engine, and
# `user/installed/Quake/quake_kosmos.c`, the platform under it (`Sys_*`, `VID_*`, `IN_*`,
# `SNDDMA_*`), which is Kosmos's and held to the ordinary flags.
#
# **Left out, to be replaced rather than patched**: `main.c`,
# `sys/src/sys.c`, all of `video/src/`, the four SDL input files,
# `snd_sdl.c`, music and its codecs (`bgmusic.c`, `snd_codec.c`,
# `snd_wave.c`, MP3, Vorbis, FLAC), the UDP driver and the datagram driver
# over it (`net_udp.c`, `net_dgrm.c`) with the table naming them
# (`net_drivers.c`), and `end_screen/`. `net_socket.c` stays: it is the
# engine's own book of connections, and Loopback keeps one too.
#
# **`-iquote` rather than `-I` for Quake's own headers.** `console.h` and
# `screen.h` are also the names of headers in `kernel/`, which every
# userland compile has on its path; `-iquote` directories are searched first
# for `#include "..."`, so no ordering of flags can pick the wrong one.
# `-Iuser/installed/Quake` is the SDL shim the engine's `#include <SDL.h>` and
# `<SDL_stdinc.h>` resolve to, so nothing upstream released is touched.
#
# `HAVE_STRCPY` and its two siblings are what upstream's CMake detects, and
# this libc has all three.
#
QUAKE_DIR := runtime/upstream/quake/src

QUAKE_INCLUDES := $(addprefix -iquote ,$(wildcard $(QUAKE_DIR)/*/include)) \
                  -iquote $(QUAKE_DIR) \
                  -Iuser/installed/Quake \
                  -include user/installed/Quake/kosmos_quake.h

QUAKE_CFLAGS := -w -Wno-error \
                -DHAVE_STRCPY -DHAVE_STRNCPY -DHAVE_STRCAT \
                $(QUAKE_INCLUDES)

QUAKE_ENGINE := $(addprefix $(QUAKE_DIR)/, \
                  camera/src/chase.c \
                  camera/src/view.c \
                  client/src/cl_demo.c \
                  client/src/cl_input.c \
                  client/src/cl_main.c \
                  client/src/cl_parse.c \
                  client/src/cl_tent.c \
                  cmd/src/cmd.c \
                  common/src/com_argv.c \
                  common/src/com_byte.c \
                  common/src/com_ext.c \
                  common/src/com_fs.c \
                  common/src/com_init.c \
                  common/src/com_link.c \
                  common/src/com_msg.c \
                  common/src/com_sizebuf.c \
                  common/src/com_stdio.c \
                  common/src/com_stdlib.c \
                  common/src/com_string.c \
                  common/src/com_token.c \
                  common/src/com_va.c \
                  console/src/console.c \
                  console/src/cvar.c \
                  crc/src/crc.c \
                  host/src/host.c \
                  host/src/host_cmd.c \
                  input/src/keys.c \
                  mathlib/src/mathlib.c \
                  memory/src/zone.c \
                  menu/src/menu.c \
                  model/src/model.c \
                  net/src/net_loop.c \
                  net/src/net_main.c \
                  net/src/net_poll.c \
                  net/src/net_socket.c \
                  net/src/net_vcr.c \
                  progs/src/pr_cmds.c \
                  progs/src/pr_edict.c \
                  progs/src/pr_exec.c \
                  renderer/src/d_edge.c \
                  renderer/src/d_fill.c \
                  renderer/src/d_init.c \
                  renderer/src/d_modech.c \
                  renderer/src/d_part.c \
                  renderer/src/d_polyse.c \
                  renderer/src/d_scan.c \
                  renderer/src/d_sky.c \
                  renderer/src/d_sprite.c \
                  renderer/src/d_surf.c \
                  renderer/src/d_vars.c \
                  renderer/src/d_zpoint.c \
                  renderer/src/draw.c \
                  renderer/src/nonintel.c \
                  renderer/src/r_aclip.c \
                  renderer/src/r_alias.c \
                  renderer/src/r_bsp.c \
                  renderer/src/r_draw.c \
                  renderer/src/r_edge.c \
                  renderer/src/r_efrag.c \
                  renderer/src/r_light.c \
                  renderer/src/r_main.c \
                  renderer/src/r_misc.c \
                  renderer/src/r_part.c \
                  renderer/src/r_sky.c \
                  renderer/src/r_sprite.c \
                  renderer/src/r_surf.c \
                  renderer/src/r_vars.c \
                  screen/src/screen.c \
                  server/src/sv_main.c \
                  server/src/sv_move.c \
                  server/src/sv_phys.c \
                  server/src/sv_user.c \
                  server/src/sv_world.c \
                  sound/src/snd_dma.c \
                  sound/src/snd_mem.c \
                  sound/src/snd_mix.c \
                  status_bar/src/sbar.c \
                  wad/src/wad.c)

QUAKE_SRCS := $(QUAKE_ENGINE) user/installed/Quake/quake_kosmos.c

#
# The Record Kit's two vendored halves, `minih264e` and `minimp4`, on their
# own terms - `-w -Wno-error`, for the reason every vendored thing gets it -
# each in a file of its own (`user/kits/record/record_config.h` says how and
# why). The kit's own two files keep every warning.
#
RECORD_CFLAGS := -w -Wno-error

#
# ufbx, which reads FBX for the 3D Kit (`runtime/upstream/ufbx/`), on its
# own terms too. Its switches are in a header of ours,
# `user/kits/3d/k3d_ufbx.h`, which `ufbx.h` includes first when
# `UFBX_CONFIG_HEADER` names it - so `k3d_fbx.c`, which keeps every
# warning, is compiled against the configuration ufbx was, and neither
# vendored file is touched.
#
UFBX_CONFIG := -Iruntime/upstream/ufbx -Iuser/kits/3d '-DUFBX_CONFIG_HEADER="k3d_ufbx.h"'
UFBX_CFLAGS := -w -Wno-error $(UFBX_CONFIG)

#
# **libwebp's decoder** (`docs/pictures.md`), vendored in
# `runtime/upstream/libwebp/` as it was released: what the gfx kit reads a
# WebP with. Upstream code, so `-w`; on x86-64 its SSE4.1 and AVX2 paths
# too, each file with its own `-m`, chosen at run time by its CPUID check -
# Nebula keeps AVX's registers with XSAVE (`arch/x86_64/fp.c`). Never
# `WEBP_USE_THREAD`, which would bring `pthread_create` into `init.elf`.
#
WEBP_DIR := runtime/upstream/libwebp
WEBP_DEC_SRCS := $(sort $(wildcard $(WEBP_DIR)/src/dec/*.c)) \
                 $(WEBP_DIR)/src/demux/anim_decode.c $(WEBP_DIR)/src/demux/demux.c \
                 $(sort $(wildcard $(WEBP_DIR)/src/utils/*.c)) \
                 $(sort $(wildcard $(WEBP_DIR)/src/dsp/*.c))
WEBP_CFLAGS := -I$(WEBP_DIR) -I$(WEBP_DIR)/src -DNDEBUG -w \
               $(if $(filter x86_64,$(ARCH)),-DWEBP_HAVE_SSE41 -DWEBP_HAVE_AVX2)

# BearSSL (`runtime/upstream/bearssl/`), the TLS Kit's protocol, on its own
# terms: `-w`, as vendored code is, and the parts that would reach an
# operating system switched off by `-D` rather than by an edit - its
# randomness is injected from `SYS_ENTROPY` and a certificate's dates are
# held to the machine's clock, both by the kit (`user/kits/tls/`).
BEARSSL_SRCS   := $(sort $(wildcard runtime/upstream/bearssl/src/*.c \
                                    runtime/upstream/bearssl/src/*/*.c))
BEARSSL_IFLAGS := -Iruntime/upstream/bearssl/inc
BEARSSL_CFLAGS := -w -Wno-error -Iruntime/upstream/bearssl/src \
                  -DBR_USE_URANDOM=0 -DBR_USE_GETENTROPY=0 -DBR_USE_UNIX_TIME=0 \
                  -DBR_USE_WIN32_RAND=0 -DBR_USE_WIN32_TIME=0 -DBR_RDRAND=0

# libsmb2 (`runtime/upstream/libsmb2/`), the SMB Kit's protocol, on its own
# terms (`docs/sharing.md` step N2): `-w`, as vendored code is, against a
# `config.h` of Kosmos's own that is the whole port - its socket a
# connection on the network stack's ring, its randomness the kernel's
# (`user/kits/smb/port/`). Left out of the build, by name: its own
# cryptography, which `user/kits/smb/smb_crypto.c` gives to the Crypto Kit
# and BearSSL instead; its signing, `smb2-signing.c`, whose AES-CMAC keyed
# AES again every sixteen bytes and which `user/kits/smb/smb_signing.c`
# supplies in full over the kit's (step N4); Kerberos; the synchronous API,
# a `poll` loop; and `compat.c`, other platforms' shims. Nothing in the tree
# is edited.
LIBSMB2 := runtime/upstream/libsmb2
LIBSMB2_LEFT_OUT := aes aes128ccm aes_reference aes_apple md4c md5 hmac-md5 \
                    hmac sha1 sha224-256 sha384-512 usha smb2-signing \
                    krb5-wrapper sync compat
LIBSMB2_SRCS := $(filter-out $(patsubst %,$(LIBSMB2)/lib/%.c,$(LIBSMB2_LEFT_OUT)),\
                             $(sort $(wildcard $(LIBSMB2)/lib/*.c)))
SMB_IFLAGS := -DHAVE_CONFIG_H -Iuser/kits/smb/port -Iuser/kits/smb \
              -isystem $(LIBSMB2)/include -isystem $(LIBSMB2)/include/smb2 \
              -isystem $(LIBSMB2)/lib $(BEARSSL_IFLAGS)
LIBSMB2_CFLAGS := -w -Wno-error $(SMB_IFLAGS)

# The SMB Kit's own C and smbfs: libsmb2's headers on the path as system
# headers, so its warnings stay its own, and every warning on for ours.
SMB_KOSMOS := user/kits/smb/smb_transport.c user/kits/smb/smb_crypto.c \
              user/kits/smb/smb_signing.c user/kits/smb/ntlm_name.c \
              user/servers/smbfs.c user/servers/smbd.c user/servers/smbpath.c \
              user/servers/smbrpc.c user/servers/sftpfs.c \
              user/servers/ftpfs.c user/kits/ftp/ftp.c

TINYGL_CFLAGS := -w -Wno-error \
                 -Iruntime/upstream/tinygl/include \
                 -Iruntime/upstream/tinygl/source

TINYGL_SRCS := $(wildcard runtime/upstream/tinygl/source/*.c)

#
# TinyGL's own demos, compiled so that eight of them can share one binary.
#
# Every one defines `draw`, `init`, `idle`, `reshape`, `key` and `main`,
# because upstream builds each as its own executable. Renaming them on the
# compile line is what lets all eight link together, and it leaves
# `runtime/upstream/tinygl/examples/` byte for byte as released - which
# patching them would not.
#
TINYGL_DEMOS := bounce cube gears mech morph3d spin teapot texobj
TINYGL_DEMO_SRCS := $(patsubst %,runtime/upstream/tinygl/examples/%.c,\
                                $(TINYGL_DEMOS))

# The rename, as a function of the demo's name.
tinygl_rename = -Ddraw=$(1)_draw -Dinit=$(1)_init -Didle=$(1)_idle \
                -Dreshape=$(1)_reshape -Dkey=$(1)_key -Dmain=$(1)_main

#
# **expat, in every image** (`docs/office.md`, *Opening the other side's
# files*): the XML Kit's parser, `use("/Kosmos/Kits/xml")`, which opens
# Word's files in Write - and NetSurf's XML binding beneath SVG, which had
# it to itself until 3 December 2026. Expat 2.8.5, vendored in
# `runtime/upstream/expat/` as released, configured by
# `runtime/config/expat_config.h` rather than by a `configure` that would
# have to run here.
#
EXPAT := runtime/upstream/expat
EXPAT_SRCS := $(EXPAT)/lib/xmlparse.c $(EXPAT)/lib/xmlrole.c \
              $(EXPAT)/lib/xmltok.c $(EXPAT)/lib/random_arc4random_buf.c
EXPAT_CFLAGS := -w -Wno-error -DHAVE_EXPAT_CONFIG_H -Iruntime/config \
                -I$(EXPAT)/lib

USER_SRCS := user/init/start-$(ARCH).S \
             user/init/main.c \
             user/servers/audio.c \
             user/servers/audiograph.c \
             user/kits/dsp/dsp_core.c \
             user/kits/dsp/dsp_eq.c \
             user/kits/dsp/dsp_dynamics.c \
             user/kits/dsp/dsp_space.c \
             user/servers/devices.c \
             user/servers/binfs.c \
             user/servers/appfs.c \
             user/servers/notify.c \
             $(SMB_KOSMOS) \
             $(LIBSMB2_SRCS) \
             user/servers/console.c \
             user/kits/keymap/keymap.c \
             user/kits/keymap/layout_us.c \
             user/servers/ramfs.c \
             user/servers/ramstore.c \
             user/servers/progcount.c \
             user/servers/net.c \
             user/servers/fwrules.c \
             user/servers/fwconf.c \
             user/servers/firewalld.c \
             user/servers/permits.c \
             user/servers/permitd.c \
             user/servers/updated.c \
             user/servers/updatesign.c \
             user/servers/bootplace.c \
             boot/efi/choice.c \
             boot/efi/sums.c \
             user/servers/drives.c \
             user/servers/drives_decode.c \
             user/servers/fat_decode.c \
             user/servers/exfat_decode.c \
             user/servers/drives_change.c \
             user/servers/fat_write.c \
             user/servers/fat_entries.c \
             user/servers/exfat_entries.c \
             user/servers/hfsplus_decode.c \
             user/servers/dnsmsg.c \
             user/servers/netprobe.c \
             user/servers/diskfs.c \
             user/servers/diskdoor.c \
             user/servers/narrowing.c \
             user/servers/folderwatch.c \
             user/servers/filelock.c \
             user/servers/clock_epoch.c \
             user/servers/keyring.c \
             user/servers/keyfile.c \
             user/servers/kfs.c \
             user/servers/diskcache.c \
             user/servers/packflat.c \
             user/drivers/net/e1000.c \
             user/drivers/net/e1000_decode.c \
             user/drivers/net/tg3.c \
             user/drivers/net/tg3_decode.c \
             user/drivers/net/ethserve.c \
             user/drivers/net/r8169.c \
             user/drivers/net/r8169_chip.c \
             user/drivers/storage/ahci.c \
             user/drivers/storage/ahci_decode.c \
             user/drivers/usb/xhci.c \
             user/drivers/usb/usb_decode.c \
             user/drivers/usb/pad_decode.c \
             user/drivers/usb/uvc_decode.c \
             user/drivers/usb/uac_decode.c \
             user/drivers/usb/uac_stream.c \
             user/drivers/usb/midi_decode.c \
             user/drivers/usb/btusb_decode.c \
             user/drivers/bluetooth/hci_decode.c \
             user/drivers/bluetooth/btsim.c \
             user/drivers/bluetooth/intelfw.c \
             user/drivers/bluetooth/gap_decode.c \
             user/drivers/bluetooth/bluetooth.c \
             user/drivers/bluetooth/classic.c \
             user/drivers/bluetooth/l2cap.c \
             user/drivers/bluetooth/bthid.c \
             user/drivers/bluetooth/sdp.c \
             user/drivers/bluetooth/le.c \
             user/drivers/bluetooth/smp.c \
             user/drivers/bluetooth/smp_crypto.c \
             user/drivers/bluetooth/hogp.c \
             user/drivers/bluetooth/btsim_le.c \
             user/servers/wifid.c \
             user/servers/wifi/ieee80211.c \
             user/servers/wifi/eapol.c \
             user/servers/wifi/station.c \
             user/drivers/net/wifisim.c \
             user/drivers/net/rtl8xxxu_decode.c \
             user/drivers/net/rtl8xxxu.c \
             user/drivers/net/iwx.c \
             user/drivers/net/iwx_decode.c \
             user/drivers/net/iwx_ctl.c \
             user/drivers/net/iwx_scan.c user/drivers/net/iwx_join.c user/drivers/net/iwx_tx.c user/drivers/net/iwx_ba.c \
             user/drivers/net/iwxsim.c \
             user/drivers/firmware.c \
             user/drivers/usb/storage_decode.c \
             user/kits/partition/partition.c \
             user/drivers/display/backlight.c \
             user/drivers/display/backlight_decode.c \
             user/drivers/display/intelgpu.c \
             user/drivers/display/intelgpu_decode.c \
             user/drivers/display/intelgpu_display.c \
             user/drivers/display/intelgpu_aux.c \
             user/kits/display/edid.c \
             user/drivers/display/intelgpu_kernel.c \
             user/drivers/display/intelgpu_lrc.c \
             user/drivers/display/intelgpu_ctx.c \
             user/drivers/display/amdgpu.c \
             user/drivers/display/amdgpu_decode.c \
             user/drivers/display/amdgpu_ih.c \
             user/drivers/display/amdgpu_vm.c \
             user/drivers/display/amdgpu_cp.c \
             user/drivers/display/amdgpu_fw.c \
             user/drivers/power/powerbutton.c \
             user/init/say.c \
             user/init/vmtest.c \
             user/kits/network/net_kosmos.c \
             user/kits/network/download.c \
             user/kits/crypto/crypto.c \
             user/kits/crypto/ed25519.c \
             user/kits/crypto/crypto_kosmos.c \
             user/kits/crypto/md4.c \
             user/kits/crypto/cmac.c \
             user/kits/crypto/ccm.c \
             user/kits/crypto/xts.c \
             user/kits/crypto/wpa.c \
             user/kits/crypto/kdf.c \
             user/kits/crypto/blake2s.c \
             user/kits/crypto/blake2b.c \
             user/kits/crypto/argon2.c \
             user/kits/crypto/secret.c \
             user/init/lua_glue.c \
             user/init/sys_user.c \
             user/init/elfimage.c \
             user/kits/gfx/gfx.c \
             user/kits/gfx/draw.c \
             user/kits/gfx/scene_core.c \
             user/kits/gfx/shadow.c \
             user/kits/gfx/yuv.c \
             user/kits/gfx/pack.c \
             user/kits/gfx/blur.c \
             user/kits/gfx/lens.c \
             user/kits/gfx/zrle.c \
             user/kits/gfx/rows.c \
             user/kits/gfx/raster.c \
             user/kits/gfx/path.c \
             user/kits/gfx/gradient.c \
             user/kits/gfx/outline.c \
             user/kits/map/pmtiles.c \
             user/kits/map/mvt.c \
             user/kits/map/mapdraw.c \
             user/kits/map/mercator.c \
             user/kits/map/elevation.c \
             user/kits/map/map_kosmos.c \
             user/kits/window/window.c \
             user/kits/gpu/gpu.c \
             user/kits/kitenv.c \
             user/kits/thread/threadchan.c \
             user/kits/thread/thread_kosmos.c \
             user/kits/compute/compute_kosmos.c \
             user/kits/compute/compute_core.c \
             user/bin/apps/fractal/fractal.c \
             user/init/syscalls.c \
             user/kits/game/game.c \
             user/kits/game/gamesoft.c \
             user/kits/3d/k3d_mesh.c \
             user/kits/3d/k3d_raster.c \
             user/kits/3d/k3d_trace.c \
             user/kits/3d/k3d_gpu.c \
             user/kits/3d/k3d_texture.c \
             user/kits/3d/k3d_formats.c \
             user/kits/3d/k3d_fbx.c \
             runtime/upstream/ufbx/ufbx.c \
             user/kits/3d/k3d_kosmos.c \
             user/kits/gfx/png.c \
             user/kits/gfx/jpeg.c \
             user/kits/gfx/webp_decode.c \
             user/kits/gfx/formats.c \
             $(WEBP_DEC_SRCS) \
             user/kits/gfx/picture_decode.c \
             user/kits/gfx/exif.c \
             user/kits/gfx/docfont.c \
             user/kits/gfx/docglyph.c \
             user/kits/gfx/face.c \
             user/kits/compress/inflate.c \
             user/kits/compress/deflate.c \
             user/kits/compress/zsync.c \
             user/kits/compress/gzip.c \
             user/kits/compress/base64.c \
             user/kits/compress/base64_core.c \
             user/kits/mail/mime.c \
             user/kits/mail/mailbuild.c \
             user/kits/mail/charset.c \
             user/kits/mail/mail_kosmos.c \
             user/kits/irc/irc.c \
             user/kits/irc/irc_kosmos.c \
             user/kits/spell/spell.c \
             user/kits/spell/spell_kosmos.c \
             user/kits/fold/fold.c \
             user/kits/folder/folder.c \
             user/kits/folder/folder_kosmos.c \
             user/kits/xml/xml.c \
             user/kits/xml/xml_kosmos.c \
             user/kits/svg/svg_values.c \
             user/kits/svg/svg_core.c \
             user/kits/svg/svg_draw.c \
             user/kits/svg/svg.c \
             $(EXPAT_SRCS) \
             user/kits/series/series_core.c \
             user/kits/series/series_kosmos.c \
             user/kits/synth/synth_dsp.c \
             user/kits/synth/synth_engine.c \
             user/kits/synth/synth_lua.c \
             user/kits/synth/synth_kosmos.c \
             user/kits/pdf/pdftok.c \
             user/kits/gl/gl_kosmos.c \
             user/kits/console/con_kosmos.c \
             user/kits/mp3/mp3_kosmos.c \
             user/kits/mp3/minimp3.c \
             user/kits/playback/playback_core.c \
             user/kits/playback/playback_kosmos.c \
             user/kits/playback/playback_player.c \
             user/kits/audio/audioclient.c \
             user/kits/record/record_kosmos.c \
             user/kits/record/record_core.c \
             user/kits/record/record_h264.c \
             user/kits/record/record_mp4.c \
             $(MUSL_SRCS) \
             runtime/upstream/miniz/miniz.c \
             $(BEARSSL_SRCS) \
             user/kits/tls/tls_core.c user/kits/tls/tls_cert.c \
             user/kits/network/netclient.c \
             user/kits/storage/storage.c \
             user/kits/debug/debug.c \
             user/kits/debug/debug_kosmos.c \
             user/kits/network/httpc.c \
             user/kits/network/icy.c \
             user/servers/tiles.c \
             user/servers/llm.c \
             user/kits/llm/llm_core.c \
             user/kits/llm/llm_dot.c \
             user/kits/llm/llm_dot_avx2.c \
             user/kits/llm/llm_gpu.c \
             user/servers/windowserver.c \
             user/servers/mdnsd.c \
             user/servers/wgd.c \
             user/kits/wireguard/wireguard.c \
             user/kits/ssh/ssh.c \
             user/kits/ssh/ssh_conn.c \
             user/kits/ssh/ssh_kosmos.c \
             user/kits/ssh/sftp.c \
             user/kits/ssh/sftp_client.c \
             user/kits/vt/vt.c \
             user/kits/vt/vt_kosmos.c \
             user/servers/vmm.c \
             user/servers/vmm_arm.c \
             user/servers/vmm_x86.c \
             user/servers/x86dev.c \
             user/servers/vmmfs.c \
             user/servers/vdev.c \
             user/servers/vmmblk.c \
             user/servers/vmmgpu.c \
             user/servers/vmminput.c \
             user/servers/vmmclip.c \
             user/servers/diskask.c \
             user/servers/ramask.c \
             user/servers/vmmnet.c \
             user/servers/fdt.c \
             user/kits/tls/tls_kosmos.c \
             $(TINYGL_SRCS) \
             $(TINYGL_DEMO_SRCS) \
             user/kits/gl/gl_demos.c \
             user/kits/gl/gl_window.c \
             $(GEN)/font_8x16.c \
             $(GEN)/programs.c \
             $(GEN)/version.c \
             $(GEN)/assets.c \
             $(GEN)/wallpapers.c \
             $(GEN)/fonts.c \
             $(GEN)/filters.c \
             runtime/upstream/stb/stb_impl.c \
             $(GEN)/libraries.c \
             lua/kosmos/serialize.c \
             $(USER_LIBC) \
             $(LUA_SRCS) \
             $(GEN)/init_lua.c \
             $(GEN)/tabletext_lua.c \
             $(GEN)/protostamp.c

# The Lua tests and the Lua benchmarks, each in one image only. Both used to
# run inside the kernel against a lua_State it carried; they run out here now,
# because out here is where Lua is.
ifdef TEST
USER_SRCS += $(GEN)/luatest_lua.c
endif
ifdef BENCH
USER_SRCS += $(GEN)/luabench_lua.c
endif

#
# There was a `make DOOM=1` here, and `FULL=1` turned it on: Doom compiled
# into the system's image, which made every ordinary image a GPLv2 work and
# every process pay for a megabyte one of them called. **Doom is an installed
# application now** (`docs/elf.md` step 5) - `apps/doom.elf`, linked below
# beside `apptest.elf` and built by `make apps` - so there is no variant to
# choose and no image to name after it.
#
#
# LakeSnes, a Super Nintendo - an installed application since 28 September
# (`docs/elf.md` step 5): `make apps` links `SNES_SRCS` into `apps/snes.elf`,
# in `/Home/Apps/SNES` beside `snes.lua`. It was `SNES=1`, on in `FULL=1`,
# and every process paid its writable data for the one that ran it.
#
# The twelve files upstream's own Makefile names for the core, listed rather
# than globbed for the reason Doom's are. Its SDL frontend, tracer and zip
# reader are not built: `user/installed/SNES/snes_kosmos.c` stands where the frontend
# was. `runtime/upstream/lakesnes/README.kosmos.md` is the account.
#
SNES_DIR   := runtime/upstream/lakesnes/snes
SNES_NAMES := spc dsp apu cpu dma ppu cart cx4 input statehandler snes \
              snes_other
SNES_SRCS  := $(addprefix $(SNES_DIR)/,$(addsuffix .c,$(SNES_NAMES))) \
              user/installed/SNES/snes_kosmos.c user/installed/SNES/snes_blit.c
SNES_CFLAGS := -w -Wno-error -iquote $(SNES_DIR)

#
# **Doom is an installed application now, not part of the system**
# (`docs/elf.md` step 5): its engine and its binding are linked into an
# image of their own, `apps/doom.elf`, which goes in `/Home/Apps/Doom` beside
# `doom.lua` and its WAD, and the system's image carries none of it. So what
# follows is defined whatever the build, and nothing adds it to `USER_SRCS`.
#
# The 79 objects doomgeneric's own Makefile names, and not one more.
#
# Listed rather than globbed, because `runtime/upstream/doom/` is upstream's
# whole tree and eight of the files in it are *other people's* platform
# layers - SDL, Xlib, Win32, Allegro. Globbing would compile all of them and
# then fail to link four different sets of missing symbols. The list is
# upstream's, from its Makefile, which is the authority on what Doom is made
# of.
#
DOOM_NAMES := dummy am_map doomdef doomstat dstrings d_event d_items \
              d_iwad d_loop d_main d_mode d_net f_finale f_wipe g_game \
              hu_lib hu_stuff info i_cdmus i_endoom i_joystick i_scale \
              i_sound i_system i_timer memio m_argv m_bbox m_cheat \
              m_config m_controls m_fixed m_menu m_misc m_random p_ceilng \
              p_doors p_enemy p_floor p_inter p_lights p_map p_maputl \
              p_mobj p_plats p_pspr p_saveg p_setup p_sight p_spec \
              p_switch p_telept p_tick p_user r_bsp r_data r_draw r_main \
              r_plane r_segs r_sky r_things sha1 sounds statdump st_lib \
              st_stuff s_sound tables v_video wi_stuff w_checksum w_file \
              w_main w_wad z_zone i_input i_video doomgeneric

DOOM_SRCS := $(addprefix runtime/upstream/doom/,$(addsuffix .c,$(DOOM_NAMES))) \
             user/installed/Doom/doom_kosmos.c

#
# id's source is 1997 C and does not compile clean under this project's
# flags, which is not a criticism of it - `-Wall -Wextra -Werror` did not
# exist as a habit then, and the code is thirty years old and correct.
#
# The warnings are turned off *for those files only*, further down, rather
# than for the build: Kosmos's own code including `doom_kosmos.c` is still
# held to the same bar it always was. Vendored code is not modified, which
# is the rule that decides this - patching eighty files to silence a warning
# would be exactly the modification `CLAUDE.md` forbids.
#
#
# Twelve megabytes of heap instead of two, for both halves of the build.
#
# `malloc` in a Kosmos process is the process's own heap, and Doom brought
# its own allocator: `I_ZoneBase` asks for six megabytes before the game
# draws anything, and `DG_ScreenBuffer` is another one at 640x400. Against a
# two-megabyte heap the first allocation fails, and what that looks like is
# a black window and not one line of output - Doom faults writing through
# the pointer it did not get, and the compositor goes on drawing the
# window's last contents because it owns them.
#
# It needed the kernel to agree, because it is the kernel that maps the
# heap when it builds the process - and `DOOM_HEAP` was already dead, the
# flag having moved into CFLAGS_BASE and nothing reading this. Both are
# gone: `grow()` asks for another arena when the first runs out.
#
#
# TinyGL, compiled on its own terms.
#
# `-w -Wno-error` for the same reason Doom gets them: this is other people's
# code and the rule about vendored trees forbids patching it. Kosmos's own
# `gl_kosmos.c` is still held to `-Wall -Wextra -Werror`; only the twenty-five
# files under `runtime/upstream/tinygl/source/` are not.
#
# It compiled freestanding on the first attempt with no errors at all, which
# is what seven thousand lines of self-contained software rasteriser looks
# like: it wants `malloc`, `memcpy`, `assert` and seven functions out of
# `math.h`, and this machine has all of them.
#
DOOM_CFLAGS := -DKOSMOS_DOOM -w -Wno-error -Iruntime/upstream/doom \
               -DNORMALUNIX -DLINUX -DDOOMGENERIC_RESX=640 \
               -DDOOMGENERIC_RESY=400 -DFEATURE_SOUND -Iuser/installed/Doom/include

#
# **What only the full image carries**, `FULL=1`'s and never a test's or a
# bench's: the C Kit, below. Until 6 December 2026 this was `WEB`, which
# also put NetSurf's HTML engine in the image for Mail; Mail draws HTML with
# WebKit now (`docs/mailweb.md` W6), and NetSurf left the tree.
#
# **No heap flag**, which was once a thing worth saying about this build in
# particular and is now true of every build: nothing carries
# `-DUSER_HEAP_PAGES` any more, because the heap grows and a program that
# needs more asks for it. See the note above `CFLAGS_BASE`.
#
ifdef FULL_IMAGE
#
# **The C Kit** (`docs/tinycc.md`, step C3): TinyCC inside Kosmos, in the
# full image alone - the applications' images never compile anything, and
# 0.4 MB in each would be for nothing. Its own three files are ordinary
# userland C; TinyCC itself is compiled from the patched copy the Mac's
# cross compilers are built from (`TCC_HOST`), with `shim.h` forced in -
# what TinyCC asks of a Unix, answered by the kit and not by the libc.
#
USER_SRCS += user/kits/tcc/tcc_kosmos.c user/kits/tcc/shim.c user/kits/tcc/stamp.c \
             $(TCC_HOST)/libtcc.c
endif

USER_OBJS := $(addprefix $(UBUILD)/,$(addsuffix .o,$(USER_SRCS)))

# miniz, for its deflater and its inflater (`runtime/upstream/miniz/README.md`,
# `roadmap.md` 6v and 6zz g): no stdio, no time, no archives and no
# allocator. On every userland file, since `miniz.h` reads them wherever it
# is included and the kit that includes it has to agree with the file that
# defines it. The inflater, `tinfl`, is gzip's (`user/kits/compress/gzip.c`)
# since 30 September and the only one since 5 October, when `puff` - zlib's
# small inflater, which PNG and `inflate` used - left the tree; it was left
# out while `puff` was the one wanted, and leaving it out took the archive
# code with it - which is now said here.
MINIZ_FLAGS := -DMINIZ_NO_STDIO -DMINIZ_NO_TIME \
               -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES -DMINIZ_NO_MALLOC \
               -DMINIZ_NO_ARCHIVE_APIS

# -Ikernel is for syscall.h and panic.h, and nothing else. The syscall
# numbers are the ABI and belong to both sides of it by definition.
UCFLAGS := $(CFLAGS_BASE) $(UTESTDEFS) -DKOSMOS_USER_BASE=$(USER_BASE) -DKOSMOS_USER \
           -Iruntime/upstream/stb \
           -Iruntime/upstream/miniz $(MINIZ_FLAGS) \
           -Iruntime/upstream/minimp3 \
           -Iruntime/upstream/minih264 -Iruntime/upstream/minimp4 \
           -Iuser/include -Ikernel -Iruntime/include \
           -Ilua/upstream -Ilua/kosmos \
           -fno-stack-protector


ULDFLAGS := -T user/user.ld -Wl,--defsym=USER_BASE=$(USER_BASE) \
            -Wl,--build-id=none -Wl,--no-warn-rwx-segments -Wl,--eh-frame-hdr \
            -Wl,-Map,$(UBUILD)/init.map

# ------------------------------------------------------------------
# Rebuild when the *flags* change, not only when a file does.
#
# make compares timestamps and knows nothing about the command line. So
# `make FB=1920x1080` after an ordinary build said "Nothing to be done" and
# then ran the old image at the old size - silently, with the change
# apparently applied and visibly not working. That is the worst shape a
# build bug can take, and it cost an evening once.
#
# The fix is a file holding the flags, rewritten only when they differ, that
# every object depends on. Written with `$(file ...)` at parse time rather
# than in a recipe, because it has to be up to date before make decides what
# is out of date.
# ------------------------------------------------------------------
#
# The vendored flag sets are in here too, and were not.
#
# `FLAGS_NOW` was `$(CFLAGS) | $(UCFLAGS)`, so changing `DOOM_CFLAGS`,
# `TINYGL_CFLAGS` or NetSurf's flags rebuilt nothing at all - the objects
# still matched a flags file that had not moved. Adding `-fcommon` to the
# NetSurf build, when Mail drew HTML with it, and watching the identical
# link error come back twice is how this was found. They expand to nothing when their variant is not selected.
#
#
# **Two stamps, because there are two sets of objects and they do not share
# a build directory.**
#
# There was one, `$(BUILD)/flags`, carrying every flag in the build - and
# `BUILD` is only ever `build`, `build/test` or `build/bench`. It does *not*
# vary with the userland's variant - `FULL`, and `FFMPEG`, `DOOM` and
# `QUAKE` while those were switches; `UBUILD` does. So the
# userland flags were recorded in a file the kernel's objects also depended
# on, and every switch between variants rewrote it.
#
# What that cost was the gate. `make prepush` builds plain, then `MEGA=1`,
# then plain again for the screenshot, and each switch changed
# `$(QUAKE_CFLAGS)` in the stamp - so **the whole
# kernel was recompiled three times for flags no kernel object uses.**
#
# Now each stamp covers exactly the flags its own objects are compiled with,
# which is what a stamp is for. The userland one lives in `UBUILD`, so it is
# per-variant and a MEGA build and a plain one cannot invalidate each other
# at all.
#
#
# **And one a processor.** `$(BUILD)` does not vary with `ARCH`: a
# `make ARCH=x86_64` puts its objects in `build/x86_64` but was writing its
# flags into `build/flags` and `build/test/flags` - the ARM kernels' own
# stamps - at parse time, before it compiled a thing. Every gate builds the
# x86 images after the ARM ones, so the next gate found both ARM kernels'
# stamps holding x86 flags and recompiled them, 127 objects, with nothing
# changed; that was most of the images step's 96 seconds, and what took the
# gate past ten minutes on 28 September (`roadmap.md` 6zp).
#
KFLAGS_NOW := $(CFLAGS)
KFLAGS_FILE := $(BUILD)/flags-$(ARCH)

UFLAGS_NOW := $(UCFLAGS) | $(WEBP_CFLAGS) | $(LIBSMB2_CFLAGS) | $(DOOM_CFLAGS) | $(TINYGL_CFLAGS) | $(RECORD_CFLAGS) | $(UFBX_CFLAGS) | $(EXPAT_CFLAGS) | $(MUSL_CFLAGS) | $(QUAKE_CFLAGS) | $(SNES_CFLAGS)
UFLAGS_FILE := $(UBUILD)/flags

$(shell mkdir -p $(BUILD) $(UBUILD))
$(shell [ "$$(cat $(KFLAGS_FILE) 2>/dev/null)" = '$(KFLAGS_NOW)' ] \
        || printf '%s' '$(KFLAGS_NOW)' > $(KFLAGS_FILE))
$(shell [ "$$(cat $(UFLAGS_FILE) 2>/dev/null)" = '$(UFLAGS_NOW)' ] \
        || printf '%s' '$(UFLAGS_NOW)' > $(UFLAGS_FILE))

# And a rule each, so a build that has never made this variant can still
# make it. The lines above only rewrite a file when it exists and differs;
# the test and bench builds use their own directories and had never seen
# one, which make reported as "no rule to make target" rather than as
# anything resembling the cause.
$(KFLAGS_FILE):
	@mkdir -p $(dir $@)
	@printf '%s' '$(KFLAGS_NOW)' > $@

$(UFLAGS_FILE):
	@mkdir -p $(dir $@)
	@printf '%s' '$(UFLAGS_NOW)' > $@

# And the same trick for the one file that carries its own flag, so that
# changing the screen size rebuilds that file and relinks, and touches
# nothing else.
FB_FILE := $(BUILD)/fb-$(ARCH).flags

$(shell [ "$$(cat $(FB_FILE) 2>/dev/null)" = '$(FB_FLAGS)' ] \
        || printf '%s' '$(FB_FLAGS)' > $(FB_FILE))

$(FB_FILE):
	@mkdir -p $(dir $@)
	@printf '%s' '$(FB_FLAGS)' > $@

$(BUILD)/hal/fwcfg/fbpixels.c.o: CFLAGS += $(FB_FLAGS)
$(BUILD)/hal/fwcfg/fbpixels.c.o: $(FB_FILE)

# Upstream code is compiled without -Werror: its warnings are not ours to
# fix, and patching them would mean the tree no longer holding what the
# author released.
#
# TinyGL, compiled on its own terms, and above the general upstream rule for
# the reason that rule's neighbour already records: make takes the first
# pattern that matches, and `runtime/upstream/%.c` matches these too.
#
$(UBUILD)/runtime/upstream/tinygl/examples/bounce.c.o: runtime/upstream/tinygl/examples/bounce.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,bounce) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/examples/cube.c.o: runtime/upstream/tinygl/examples/cube.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,cube) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/examples/gears.c.o: runtime/upstream/tinygl/examples/gears.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,gears) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

#
# `mech` is the one that does not follow the pattern: it calls its per-frame
# function `display`, which is GLUT's name for it rather than `ui.h`'s, so
# the ordinary rename finds no `draw` to rename. Given its own line here
# rather than patched, for the same reason as everything else in this tree.
#
$(UBUILD)/runtime/upstream/tinygl/examples/mech.c.o: runtime/upstream/tinygl/examples/mech.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,mech) \
	      -Ddisplay=mech_draw \
	      -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/examples/morph3d.c.o: runtime/upstream/tinygl/examples/morph3d.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,morph3d) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/examples/spin.c.o: runtime/upstream/tinygl/examples/spin.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,spin) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/examples/teapot.c.o: runtime/upstream/tinygl/examples/teapot.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,teapot) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/examples/texobj.c.o: runtime/upstream/tinygl/examples/texobj.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) $(call tinygl_rename,texobj) -Iruntime/upstream/tinygl/examples -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/record/record_h264.c.o: user/kits/record/record_h264.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(RECORD_CFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/record/record_mp4.c.o: user/kits/record/record_mp4.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(RECORD_CFLAGS) -MMD -MP -c $< -o $@

# libsmb2, and the SMB Kit's own files with smbfs (above).
$(UBUILD)/$(LIBSMB2)/lib/%.c.o: $(LIBSMB2)/lib/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(LIBSMB2_CFLAGS) -MMD -MP -c $< -o $@

$(addprefix $(UBUILD)/,$(addsuffix .o,$(SMB_KOSMOS))): $(UBUILD)/%.c.o: %.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(SMB_IFLAGS) -MMD -MP -c $< -o $@

# BearSSL, and the TLS Kit with its headers and the anchors the roots make.
$(UBUILD)/runtime/upstream/bearssl/%.c.o: runtime/upstream/bearssl/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) $(UCFLAGS) $(BEARSSL_CFLAGS) -MMD -MP -c $< -o $@

# The Crypto Kit's AES-CMAC, AES-CCM and SP 800-108 KDF, on BearSSL's AES,
# CCM and HMAC; Ed25519, on its SHA-512; WPA2's keys (`wpa.c`,
# `docs/wifi.md`), on its SHA-1 and AES; and a disk's AES-XTS.
$(UBUILD)/user/kits/crypto/cmac.c.o $(UBUILD)/user/kits/crypto/ccm.c.o \
$(UBUILD)/user/kits/crypto/wpa.c.o \
$(UBUILD)/user/kits/crypto/xts.c.o \
$(UBUILD)/user/kits/crypto/kdf.c.o \
$(UBUILD)/user/drivers/bluetooth/smp_crypto.c.o \
$(UBUILD)/user/kits/crypto/ed25519.c.o: $(UBUILD)/%.c.o: %.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

# The loader's own record and sums, which the update server writes.
$(UBUILD)/user/servers/updated.c.o $(UBUILD)/user/servers/bootplace.c.o: $(UBUILD)/%.c.o: %.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) -Iboot/efi $(UCFLAGS) -MMD -MP -c $< -o $@

# The TLS core holds the image's anchors; the Lua door and any C caller
# (`docs/maps.md` M6a) reach BearSSL's headers through `tls_core.h`.
$(UBUILD)/user/kits/tls/tls_core.c.o: user/kits/tls/tls_core.c $(HOSTDIR)/tls_anchors.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) -I$(HOSTDIR) $(UCFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/tls/tls_cert.c.o: user/kits/tls/tls_cert.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/tls/tls_kosmos.c.o: user/kits/tls/tls_kosmos.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

# A download into a region, over the TLS core (`docs/xavier.md`, *Models*).
$(UBUILD)/user/kits/network/download.c.o: user/kits/network/download.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

# The LLM Kit's GPU path carries the kernel's bytes, compiled from
# user/lib/llmgpu.lua by the host's Lua (`docs/xavier.md` X7). Named here,
# above both rules that need it: a prerequisite is read when its rule is.
LLMGPU_HEADER := build/llmgpu/llmgpu_kernels.h

$(UBUILD)/user/kits/llm/llm_gpu.c.o: user/kits/llm/llm_gpu.c $(LLMGPU_HEADER) $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) -I$(dir $(LLMGPU_HEADER)) $(UCFLAGS) -MMD -MP -c $< -o $@

# The map's tiles server speaks HTTPS through the TLS core (`docs/maps.md`).
$(UBUILD)/user/servers/tiles.c.o: user/servers/tiles.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(BEARSSL_IFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

# ufbx and the 3D Kit's reader of it, against the same switches.
$(UBUILD)/runtime/upstream/ufbx/ufbx.c.o: runtime/upstream/ufbx/ufbx.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(UFBX_CFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/3d/k3d_fbx.c.o: user/kits/3d/k3d_fbx.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(UFBX_CONFIG) -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/tinygl/source/%.c.o: runtime/upstream/tinygl/source/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(TINYGL_CFLAGS) -MMD -MP -c $< -o $@

# libwebp (`WEBP_CFLAGS` above), with no `kosmos_lua.h`: a vendored decoder
# has no business seeing Lua's redirections, as musl's maths does not.
$(UBUILD)/$(WEBP_DIR)/%.c.o: $(WEBP_DIR)/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(WEBP_CFLAGS) \
	    $(if $(filter x86_64,$(ARCH)),$(if $(findstring _sse41,$<),-msse4.1)$(if $(findstring _avx2,$<),-mavx2)) \
	    -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/gfx/webp_decode.c.o: user/kits/gfx/webp_decode.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -I$(WEBP_DIR)/src -MMD -MP -c $< -o $@

#
# musl's maths.
#
# Note what is *not* on this line: `-include lua/kosmos/kosmos_lua.h`, which
# the catch-all rule below adds to everything. That header redirects `time`
# and defines a handful of names for Lua's benefit, and a vendored libm has
# no business seeing any of it - the Doom rule omits it for the same
# reason.
#
$(UBUILD)/$(MUSL)/src/math/%.c.o: $(MUSL)/src/math/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(MUSL_CFLAGS) -MMD -MP -c $< -o $@

# expat, warnings off as for every vendored tree, and configured by ours.
$(UBUILD)/runtime/upstream/expat/%.c.o: runtime/upstream/expat/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(EXPAT_CFLAGS) -MMD -MP -c $< -o $@

#
# A pattern rule more specific than the one below it has to be *written*
# above it: `make` 3.81 picks the generic `runtime/upstream/%.c.o` otherwise,
# and the flags a vendored tree needs are silently dropped.
#
# **That is not hypothetical.** `DOOM_CFLAGS` was reaching none of Doom's
# eighty files - no `-DNORMALUNIX`, no screen size - because its rule sat
# below the generic one. TinyGL's has always been above, which is why TinyGL
# built and why this is the shape to copy.
#
$(UBUILD)/runtime/upstream/doom/%.c.o: runtime/upstream/doom/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(DOOM_CFLAGS) -MMD -MP -c $< -o $@

# Doom's binding, Kosmos's own and so every warning on, with Doom's headers.
$(UBUILD)/user/installed/Doom/doom_kosmos.c.o: user/installed/Doom/doom_kosmos.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -Iruntime/upstream/doom -include lua/kosmos/kosmos_lua.h -MMD -MP -c $< -o $@

# Quake's, above the generic rule for the reason Doom's is.
$(UBUILD)/runtime/upstream/quake/%.c.o: runtime/upstream/quake/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(QUAKE_CFLAGS) -MMD -MP -c $< -o $@

# And Kosmos's half of it: Quake's headers on the path, and the warnings on,
# because this file is ours - all but `-Wcomment`, which five `//` comments
# in Quake's own headers set off by ending in a backslash, and which is about
# upstream's text rather than anything this file does.
$(UBUILD)/user/installed/Quake/quake_kosmos.c.o: user/installed/Quake/quake_kosmos.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(QUAKE_INCLUDES) -Wno-comment -MMD -MP -c $< -o $@

# LakeSnes's core, above the generic rule for the reason Doom's is.
$(UBUILD)/runtime/upstream/lakesnes/%.c.o: runtime/upstream/lakesnes/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(SNES_CFLAGS) -MMD -MP -c $< -o $@

# And Kosmos's half: the core's headers on the path, and every warning on.
$(UBUILD)/user/installed/SNES/snes_kosmos.c.o: user/installed/SNES/snes_kosmos.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -iquote $(SNES_DIR) -MMD -MP -c $< -o $@

$(UBUILD)/runtime/upstream/%.c.o: runtime/upstream/%.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -Wno-error -MMD -MP -c $< -o $@

#
# id's source, compiled on its own terms.
#
# Before the general rule, because make takes the first pattern that
# matches. Three differences from everything else here:
#
#   `-w` and `-Wno-error`. This is 1997 C - unused parameters, missing field
#   initialisers, K&R habits - and it is thirty years old and correct.
#   Kosmos's own code including `doom_kosmos.c` is still held to
#   `-Wall -Wextra -Werror`; only these eighty files are not. The
#   alternative was patching them, which is the one thing the rule about
#   vendored code forbids.
#
#   No `-include kosmos_lua.h`. Doom does not know what Lua is and should
#   not be told.
#
$(UBUILD)/user/kits/gl/gl_demos.c.o: user/kits/gl/gl_demos.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -Iruntime/upstream/tinygl/include -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/gl/gl_kosmos.c.o: user/kits/gl/gl_kosmos.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -Iruntime/upstream/tinygl/include -MMD -MP -c $< -o $@

$(UBUILD)/user/kits/gl/gl_window.c.o: user/kits/gl/gl_window.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -Iruntime/upstream/tinygl/include -MMD -MP -c $< -o $@

$(UBUILD)/%.c.o: %.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -include lua/kosmos/kosmos_lua.h -MMD -MP -c $< -o $@

$(UBUILD)/%.S.o: %.S $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -MMD -MP -c $< -o $@

# The Lua source init runs, and then init itself, both carried inside the
# kernel image because there is no filesystem to load them from until M8.
$(GEN)/init_lua.c: user/init/init.lua tools/bin2c.py $(HOSTDIR)/lua.ok
	@mkdir -p $(dir $@)
	python3 tools/bin2c.py $< init_lua $@

# A table as text and back (`user/init/tabletext.lua`): loaded before the
# chunk above in every process, as the global `tabletext`, so a table stored
# in a file is a file a person can read (Diego, 4 October: "I don't like
# binary files for settings for anything in the system").
$(GEN)/tabletext_lua.c: user/init/tabletext.lua tools/bin2c.py $(HOSTDIR)/lua.ok
	@mkdir -p $(dir $@)
	python3 tools/bin2c.py $< tabletext_lua $@

# Which protocols an image speaks, as one word (`tools/protostamp.py`): in the
# system's image and every installed application's, compared when one starts
# the other, so an application built for another Kosmos says so.
#
# **And the system calls' shapes** (`kernel/syscall.h`), since 11 October: a
# struct the kernel copies out is written at the kernel's size, not the
# caller's, so `struct cpuload` growing two fields would have had the kernel
# write past the end of an older Doom's `sysinfo` rather than refuse it.
PROTO_HEADERS := $(wildcard user/include/*proto.h) $(wildcard user/include/*ring.h) \
                 kernel/syscall.h

$(GEN)/protostamp.c: $(PROTO_HEADERS) tools/protostamp.py
	@mkdir -p $(dir $@)
	python3 tools/protostamp.py $@ $(PROTO_HEADERS)

# The font, from the BDF the author ships to an array with one byte per
# pixel row. Vendored unmodified for the same reason lua/upstream/ is.
$(GEN)/font_8x16.c: assets/fonts/spleen-8x16.bdf tools/bdf2c.py
	@mkdir -p $(dir $@)
	python3 tools/bdf2c.py $< font_8x16 $@

# ------------------------------------------------------------------
# The Lua in this repository, checked before it is embedded.
#
# Everything written in Lua here is loaded at run time inside the guest, so a
# mistake in it is not a build failure: it is a process that dies at boot, or
# a shell that vanishes the moment somebody types the word that reaches the
# broken line. Those are expensive, because a dead process cannot say why it
# died - it prints by asking the console server.
#
# Three checks, the first two built from lua/upstream/ with the host
# compiler so the parser is exactly the one that will run the code:
#
#   luaparse    it parses
#   luaglobals  every global it reads will actually be there
#   clipcheck   every application says what it copies, and it is true
#               (docs/clipboard.md)
#
# `luaparse` was `luacheck` until 27 September, when the real luacheck
# arrived for the IDE (runtime/upstream/luacheck/) and the name had to be
# the one that says what this does.
#
# The second is the one that earns its place. A name that used to be a local
# and is not any more compiles perfectly happily - it is a global, and
# globals may be nil - and fails much later somewhere unhelpful. That has
# cost four separate debugging sessions in this project.
# ------------------------------------------------------------------

# -w because upstream's warnings are not ours to fix, the same reasoning the
# target build uses.
$(HOSTDIR)/luaparse: tools/luaparse.c $(LUA_HOST_SRCS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $^ -lm

# The Synth Kit's engine on this machine (`roadmap.md` 6zh): its pure half -
# the sound, the engine, the song read from Lua - with every warning on, and
# a Lua to drive it, whose own warnings are not ours.
# The DSP Kit (`docs/mediagraph.md` G2): the effects the Synth Kit and the
# audio server's graph share.
DSP_SRCS := user/kits/dsp/dsp_core.c user/kits/dsp/dsp_eq.c \
            user/kits/dsp/dsp_dynamics.c user/kits/dsp/dsp_space.c

SYNTH_PURE := user/kits/synth/synth_dsp.c user/kits/synth/synth_engine.c \
              user/kits/synth/synth_lua.c $(DSP_SRCS)

# The Series Kit (`docs/sysmonitor.md` S1): its rings on a fake clock, and
# its drawing held to `ui.history.draw` as it was in Lua, pixel for pixel.
SERIES_PURE := user/kits/series/series_core.c user/kits/series/series_kosmos.c

$(HOSTDIR)/test_series: tools/test_series.c $(SERIES_PURE) $(wildcard user/kits/series/*.h) \
                        user/include/seriesring.h user/kits/gfx/gfx_draw.h user/lib/ui.lua \
                        lua/upstream/linit.c $(LUA_HOST_SRCS)
	@mkdir -p $(HOSTDIR)/series
	@for f in tools/test_series.c $(SERIES_PURE); do \
	    $(HOST_CC) -O2 -std=c11 -Wall -Wextra -Werror -Iuser -Iuser/include -Iuser/kits/series \
	        -Ilua/upstream -c $$f -o $(HOSTDIR)/series/$$(basename $$f .c).o || exit 1; \
	done
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $(HOSTDIR)/series/*.o lua/upstream/linit.c \
	    $(LUA_HOST_SRCS) -lm

$(HOSTDIR)/test_synth: tools/test_synth.c $(SYNTH_PURE) $(wildcard user/kits/synth/*.h) \
                       $(wildcard user/kits/dsp/*.h) \
                       lua/upstream/linit.c $(LUA_HOST_SRCS)
	@mkdir -p $(HOSTDIR)/synth
	@for f in tools/test_synth.c $(SYNTH_PURE); do \
	    $(HOST_CC) -O2 -std=c11 -Wall -Wextra -Werror -Iuser/kits/synth -Ilua/upstream \
	        -c $$f -o $(HOSTDIR)/synth/$$(basename $$f .c).o || exit 1; \
	done
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $(HOSTDIR)/synth/*.o lua/upstream/linit.c \
	    $(LUA_HOST_SRCS) -lm

$(HOSTDIR)/luac: lua/upstream/luac.c $(LUA_HOST_SRCS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $^ -lm

# The interpreter, on this machine rather than the target.
#
# For unit-testing the Lua libraries that are pure logic. `kfs.lua` is the
# case that asked for it: it is a filesystem format, its whole job is
# arithmetic over blocks, and the only thing it needs from the system is
# two functions to read and write one. Given those as stubs over a byte
# string, every branch of it can be tested here in a tenth of a second -
# including the ones that need a machine to lose power at an exact instant,
# which cannot be arranged under QEMU on purpose at all.
#
# It does not replace the guest tests and it is not allowed to. What runs
# here is the same source, but not on the same machine, against the same
# libc, or through the same syscalls. This answers "is the format correct";
# `make test` and `make disktest` answer "does it work on the machine".
#
# `linit.c` is added back here and nowhere else. The rest of the host tools
# deliberately leave it out - it opens every standard library, including the
# ones the guest does not have - but an interpreter that cannot `require`
# its own standard library cannot run a test.
#
# The scanf family's scanner, on this machine.
#
# `runtime/libc/scan.c` includes nothing of Kosmos's, so the host compiler
# builds it as the cross one does. `vsscanf` and `sscanf` are renamed on the
# command line, so the ones the test calls are Kosmos's and not the host's.
#
$(HOSTDIR)/test_scan: tools/test_scan.c runtime/libc/scan.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -O1 -o $@ \
	    -Dvsscanf=kosmos_test_vsscanf -Dsscanf=kosmos_test_sscanf \
	    tools/test_scan.c runtime/libc/scan.c

# The libc's four that move and compare memory, against a byte loop at every
# alignment (`testing.md` 18.329) - built twice, because `string.c` is
# compiled twice and the copies take different paths: as a process links it,
# words at any address, and as the kernel does, words only where both
# addresses agree. Renamed so the host's are not what is called, and with
# the host's fortified string.h out of the way, which would rename them back.
STRING_TEST_FLAGS := -std=c11 -Wall -Wextra -O2 \
    -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0 \
    -Dmemcpy=kosmos_test_memcpy -Dmemmove=kosmos_test_memmove \
    -Dmemset=kosmos_test_memset -Dmemcmp=kosmos_test_memcmp

$(HOSTDIR)/test_string: tools/test_string.c runtime/libc/string.c
	@mkdir -p $(dir $@)
	$(HOST_CC) $(STRING_TEST_FLAGS) -DKOSMOS_USER \
	    '-DSIDE="as a process links them"' -o $@ \
	    tools/test_string.c runtime/libc/string.c

$(HOSTDIR)/test_string_kernel: tools/test_string.c runtime/libc/string.c
	@mkdir -p $(dir $@)
	$(HOST_CC) $(STRING_TEST_FLAGS) '-DSIDE="as the kernel links them"' \
	    -DKOSMOS_TEST_ALIGNMENT -o $@ tools/test_string.c runtime/libc/string.c

#
# The audio ring's arithmetic, on this machine.
#
# `audioring.h` is a header two processes agree on and nothing but `stdint.h`
# underneath it, so the host compiler builds it exactly as the cross compiler
# does - and a position that is wrong is a *number* that is wrong, which no
# amount of listening to QEMU would find.
#
$(HOSTDIR)/test_audioring: tools/test_audioring.c user/include/audioring.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ tools/test_audioring.c

# **The spectrum's 31 bands** (`user/include/audiobands.h`, `docs/player.md`
# P10a): each band's own tone at 0 dB and two bands away 20 dB down, RMS and
# peak, the floor, and the vector loop held to the scalar one - natively
# (NEON) and under Rosetta (SSE).
#
$(HOSTDIR)/test_audiobands: tools/test_audiobands.c user/include/audiobands.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -o $@ tools/test_audiobands.c -lm

$(HOSTDIR)/test_audiobands_x86: tools/test_audiobands.c user/include/audiobands.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -o $@ tools/test_audiobands.c -lm

# The firewall's decisions, without a machine (`docs/firewall.md`).
$(HOSTDIR)/test_fwrules: tools/test_fwrules.c user/servers/fwrules.c user/servers/fwrules.h \
                         user/servers/fwconf.c user/servers/fwconf.h user/include/fwproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -fsanitize=undefined -fno-sanitize-recover -Iuser/include -o $@ \
	    tools/test_fwrules.c user/servers/fwrules.c user/servers/fwconf.c

# **What TCP keeps that arrived out of order** (`user/servers/tcp_reasm.h`,
# 9 November 2026): streams sent shuffled, doubled, overlapped and lost,
# the kept ranges held to a bitmap after every piece, and read back whole.
#
$(HOSTDIR)/test_tcpreasm: tools/test_tcpreasm.c user/servers/tcp_reasm.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ tools/test_tcpreasm.c

#
# The framebuffer a loader hands over, checked without a machine.
#
# QEMU's `-kernel` ignores multiboot's video request, so nothing under
# emulation ever takes that branch - and on a laptop it is the only way to
# get a screen. Same split as `kfs.lua`: the decision is a pure function and
# this is where it is asked the awkward questions.
#
$(HOSTDIR)/test_loaderfb: tools/test_loaderfb.c hal/pc/loader_fb.c hal/pc/multiboot.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_loaderfb.c hal/pc/loader_fb.c

# An update written to a stick, the power gone at each write.
$(HOSTDIR)/test_bootplace: tools/test_bootplace.c user/servers/bootplace.c user/servers/bootplace.h \
	        boot/efi/choice.c boot/efi/sums.c user/servers/fat_decode.c user/kits/partition/partition.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iboot/efi -Iuser -Iuser/servers -Iuser/include \
	        -isystem runtime/upstream/miniz -o $@ tools/test_bootplace.c user/servers/bootplace.c \
	        boot/efi/choice.c boot/efi/sums.c user/servers/fat_decode.c \
	        user/kits/partition/partition.c runtime/upstream/miniz/miniz.c

# A new Kosmos's signed statement, and the key it is signed with.
$(HOSTDIR)/test_updatesign: tools/test_updatesign.c user/servers/updatesign.c user/servers/updatesign.h \
	        user/include/packageskey.h user/kits/crypto/crypto.c user/kits/crypto/ed25519.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -O1 -w -Iuser/include -Iuser/servers -Iruntime/upstream/bearssl/inc \
	        -Iruntime/upstream/bearssl/src -o $@ tools/test_updatesign.c user/servers/updatesign.c \
	        user/kits/crypto/crypto.c user/kits/crypto/ed25519.c $(TEST_CRYPTO_BEARSSL)

# Which of a stick's two Kosmoses the loader starts (`docs/selfupdate.md`).
$(HOSTDIR)/test_choice: tools/test_choice.c boot/efi/choice.c boot/efi/choice.h boot/efi/sums.c boot/efi/sums.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -I boot/efi -o $@ \
	        tools/test_choice.c boot/efi/choice.c boot/efi/sums.c

#
# And the UEFI loader's decisions - where the kernel goes, the firmware's map
# in Multiboot 2's shape, the information structure - read back through
# `loader_fb.c`, the kernel's own parser, because what counts is whether the
# kernel agrees. With a kernel image as its argument it also asks that the
# build's `kosmos.bin` is one the loader will take.
#
$(HOSTDIR)/test_efiboot: tools/test_efiboot.c boot/efi/mbi.c boot/efi/mbi.h boot/efi/sums.c boot/efi/sums.h hal/pc/loader_fb.c hal/pc/multiboot2.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -I boot/efi -I hal/pc -o $@ \
	        tools/test_efiboot.c boot/efi/mbi.c boot/efi/sums.c hal/pc/loader_fb.c

#
# And the Super Nintendo's picture at a scale: the only code between the
# core's pixels and the window, asked without a core or a ROM, including
# every byte it must not touch.
#
$(HOSTDIR)/test_snesblit: tools/test_snesblit.c user/installed/SNES/snes_blit.c user/installed/SNES/snes_blit.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/installed/SNES -o $@ \
	        tools/test_snesblit.c user/installed/SNES/snes_blit.c

#
# And where the page bitmap goes, for the same reason one layer down.
#
# `pmm_init` put its bitmap immediately after the kernel image and panicked
# if the memory the board reported began above it - right for every machine
# whose largest usable block is the one the kernel was loaded into, which is
# what `-kernel` gives and what firmware does not promise. OVMF reports
# 0x900000 at every memory size from 512 MB to 32 GB, below the image end at
# 0xf98000, so no QEMU configuration here reaches the case at all.
#
$(HOSTDIR)/test_pmmplace: tools/test_pmmplace.c kernel/pmm_place.c kernel/pmm_place.h \
                          kernel/freemap.c kernel/freemap.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_pmmplace.c kernel/pmm_place.c kernel/freemap.c

$(HOSTDIR)/test_freemap: tools/test_freemap.c kernel/freemap.c kernel/freemap.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ tools/test_freemap.c kernel/freemap.c

#
# And what the APIC registers say, for the same reason a third time: the
# chipset of the first real machine reports a hundred and twenty I/O APIC
# inputs, QEMU's reports twenty-four whatever it is given, and the driver
# refused anything above sixty-four - so the case that matters is arithmetic
# no emulator here produces.
#
$(HOSTDIR)/test_apicdecode: tools/test_apicdecode.c hal/pc/apic_decode.c hal/pc/apic_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_apicdecode.c hal/pc/apic_decode.c

#
# **BearSSL's own `brssl`, on the Mac, for one command**: `brssl ta`, which
# turns Mozilla's roots (`assets/ca/cacert.pem`) into the trust anchors the
# TLS Kit is compiled with - a build step, as the fonts are, rather than a
# converter of our own that would have to agree with BearSSL about DER.
# Built from the vendored sources whole, in one command, since it is built
# once; BearSSL's own randomness and clock are left on here, on the Mac.
#
$(HOSTDIR)/brssl: $(BEARSSL_SRCS) $(wildcard runtime/upstream/bearssl/tools/*.c runtime/upstream/bearssl/tools/*.h)
	@mkdir -p $(dir $@)
	$(HOST_CC) -O2 -w -Iruntime/upstream/bearssl/inc -Iruntime/upstream/bearssl/src \
	        -o $@ $(BEARSSL_SRCS) $(wildcard runtime/upstream/bearssl/tools/*.c)

$(HOSTDIR)/tls_anchors.c: assets/ca/cacert.pem $(HOSTDIR)/brssl
	$(HOSTDIR)/brssl ta assets/ca/cacert.pem > $@.tmp 2> /dev/null
	mv $@.tmp $@

#
# **The keyboard controller's drain, with the test as the controller**
# (`hal/pc/i8042_drain.c`): the M700's firmware answers as an i8042 until
# the USB driver takes the controller, and its ports read 0xff after -
# which the drain took as bytes, sixty-four port reads at every question.
# No emulator here has a controller that goes away.
#
$(HOSTDIR)/test_i8042drain: tools/test_i8042drain.c hal/pc/i8042_drain.c hal/pc/i8042_drain.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_i8042drain.c hal/pc/i8042_drain.c

#
# **The Crypto Kit against its specifications' vectors** (`user/kits/crypto/`):
# SHA-256, HMAC, ChaCha20, Poly1305, X25519 and DES. `crypto.c` said this
# check existed from the day it arrived; it was written on 29 September,
# with DES for VNC (`testing.md` 18.291).
#
# `time()` in a process: sysinfo once a minute, the counter between
# (`testing.md` 18.301), against a stand-in `kosmos.h` that counts calls.
$(HOSTDIR)/test_clock: tools/test_clock.c user/init/clock_user.c tools/stubs/clock/kosmos.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -DKOSMOS_CLOCK_TEST -Itools/stubs/clock \
	        -o $@ tools/test_clock.c user/init/clock_user.c

#
# And what SMB 2/3 needs (`docs/sharing.md`, N1): the kit's MD4, AES-CMAC and
# SP 800-108 KDF, and BearSSL's HMAC-MD5 and AES-CCM composed as SMB uses
# them - so the BearSSL files those stand on are built in, as vendored code
# is, with `-w`. Natively, where the AES is `aes_ct64`, and through Rosetta
# as `test_crypto_x86`, where it is AES-NI: the kit chooses, and the two
# runs are its two choices.
TEST_CRYPTO_SRCS := tools/test_crypto.c user/kits/crypto/crypto.c \
                    user/kits/crypto/md4.c user/kits/crypto/cmac.c user/kits/crypto/ccm.c \
                    user/kits/crypto/kdf.c user/kits/crypto/blake2s.c \
                    user/kits/crypto/blake2b.c user/kits/crypto/argon2.c \
                    user/kits/crypto/secret.c user/kits/crypto/ed25519.c \
                    user/kits/crypto/xts.c
TEST_CRYPTO_BEARSSL := $(addprefix runtime/upstream/bearssl/src/, \
                    aead/ccm.c mac/hmac.c hash/md5.c hash/sha2small.c hash/sha2big.c \
                    symcipher/aes_common.c symcipher/aes_ct64.c \
                    symcipher/aes_ct64_enc.c symcipher/aes_ct64_dec.c symcipher/aes_ct64_ctrcbc.c \
                    symcipher/aes_x86ni.c symcipher/aes_x86ni_ctrcbc.c) \
                    $(wildcard runtime/upstream/bearssl/src/codec/*.c)

# The keyring's file (`docs/keyring.md`, K2): `keyfile.c` on the Mac, on the
# kit's CCM, SHA-256 and MD4 and BearSSL's AES, as `test_crypto` builds them.
TEST_KEYFILE_SRCS := tools/test_keyfile.c user/servers/keyfile.c user/kits/crypto/crypto.c \
                     user/kits/crypto/md4.c user/kits/crypto/cmac.c user/kits/crypto/ccm.c

# The TLS core's two sides against each other, and the certificate a server
# makes (`docs/irc.md`, S1): all of BearSSL, on the Mac.
TEST_TLSSERVE_SRCS := tools/test_tlsserve.c user/kits/tls/tls_core.c user/kits/tls/tls_cert.c

$(HOSTDIR)/test_tlsserve: $(TEST_TLSSERVE_SRCS) $(BEARSSL_SRCS) $(HOSTDIR)/tls_anchors.c \
                          tools/hostkosmos/kosmos.h user/kits/tls/tls_core.h user/kits/tls/tls_cert.h
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(BEARSSL_SRCS))
	$(HOST_CC) -std=gnu11 -Wall -Wextra -Werror -O1 -fsanitize=undefined -Itools/hostkosmos \
	        -Iuser/kits/tls -I$(HOSTDIR) $(BEARSSL_IFLAGS) -o $@ $(TEST_TLSSERVE_SRCS) $@.o/*.o

$(HOSTDIR)/test_keyfile: $(TEST_KEYFILE_SRCS) $(TEST_CRYPTO_BEARSSL) user/include/crypto.h \
                         user/include/keyproto.h user/servers/keyfile.h
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_CRYPTO_BEARSSL))
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -Iuser/servers $(BEARSSL_IFLAGS) -o $@ \
	        $(TEST_KEYFILE_SRCS) $@.o/*.o

# A keyring made on the Mac for a suite's disk (K6), sealed by `keyfile.c`.
$(HOSTDIR)/keyring_seed: tools/keyring_seed.c $(TEST_KEYFILE_SRCS) $(TEST_CRYPTO_BEARSSL) \
                         user/include/keyproto.h user/servers/keyfile.h
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_CRYPTO_BEARSSL))
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -Iuser/servers $(BEARSSL_IFLAGS) -o $@ \
	        tools/keyring_seed.c $(filter-out tools/test_keyfile.c,$(TEST_KEYFILE_SRCS)) $@.o/*.o

# Wycheproof's AEAD vectors, as shipped, made headers: AES-CCM for the
# keyring (K1), ChaCha20-Poly1305 and XChaCha20-Poly1305 for WireGuard
# (`docs/vpn.md` V1).
$(HOSTDIR)/%_vectors.h: tools/vectors/wycheproof/%_test.json tools/wycheproof2c.py
	@mkdir -p $(dir $@)
	python3 tools/wycheproof2c.py $< $@

# BLAKE2s, HMAC-BLAKE2s and HKDF-BLAKE2s, as Python's hashlib and hmac
# compute them (V1): hashlib's BLAKE2 is the reference implementation's code.
$(HOSTDIR)/blake2s_vectors.h: tools/blake2s2c.py
	@mkdir -p $(dir $@)
	python3 tools/blake2s2c.py $@

CRYPTO_VECTORS := $(addprefix $(HOSTDIR)/,aes_ccm_vectors.h chacha20_poly1305_vectors.h \
                  xchacha20_poly1305_vectors.h blake2s_vectors.h)

$(HOSTDIR)/test_crypto: $(TEST_CRYPTO_SRCS) $(TEST_CRYPTO_BEARSSL) user/include/crypto.h $(CRYPTO_VECTORS)
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_CRYPTO_BEARSSL))
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -I$(HOSTDIR) $(BEARSSL_IFLAGS) -o $@ \
	        $(TEST_CRYPTO_SRCS) $@.o/*.o

# Signs the released packages' index (`tools/packages_release.py`).
SIGNFILE_SRCS := tools/signfile.c user/kits/crypto/ed25519.c runtime/upstream/bearssl/src/hash/sha2big.c \
                 runtime/upstream/bearssl/src/codec/dec64be.c runtime/upstream/bearssl/src/codec/enc64be.c

$(HOSTDIR)/signfile: $(SIGNFILE_SRCS) user/include/crypto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -O1 -w -Iuser/include -Iruntime/upstream/bearssl/src $(BEARSSL_IFLAGS) -o $@ $(SIGNFILE_SRCS)

$(HOSTDIR)/test_crypto_x86: $(TEST_CRYPTO_SRCS) $(TEST_CRYPTO_BEARSSL) user/include/crypto.h $(CRYPTO_VECTORS)
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -arch x86_64 -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_CRYPTO_BEARSSL))
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -I$(HOSTDIR) $(BEARSSL_IFLAGS) -o $@ \
	        $(TEST_CRYPTO_SRCS) $@.o/*.o

# WPA2-Personal's cryptography (`docs/wifi.md` W4): `wpa.c` held to RFC
# 6070, IEEE 802.11 Annex J and RFC 3394's vectors and a captured four-way
# handshake, natively (`aes_ct64`) and through Rosetta (AES-NI).
TEST_WPA_SRCS := tools/test_wpa.c user/kits/crypto/wpa.c user/kits/crypto/cmac.c \
                 user/kits/crypto/ccm.c
TEST_WPA_BEARSSL := $(addprefix runtime/upstream/bearssl/src/, \
                    aead/ccm.c mac/hmac.c hash/sha1.c symcipher/aes_common.c \
                    symcipher/aes_ct64.c symcipher/aes_ct64_enc.c symcipher/aes_ct64_dec.c \
                    symcipher/aes_ct64_ctrcbc.c symcipher/aes_ct64_cbcdec.c \
                    symcipher/aes_x86ni.c symcipher/aes_x86ni_ctrcbc.c \
                    symcipher/aes_x86ni_cbcdec.c) \
                    $(wildcard runtime/upstream/bearssl/src/codec/*.c)

define TEST_WPA_RULE
$(HOSTDIR)/$(1): $(TEST_WPA_SRCS) $(TEST_WPA_BEARSSL) user/kits/crypto/wpa.h
	@mkdir -p $$(dir $$@)
	@rm -rf $$@.o && mkdir -p $$@.o
	cd $$@.o && $(HOST_CC) $(2) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $$(addprefix $(CURDIR)/,$(TEST_WPA_BEARSSL))
	$(HOST_CC) $(2) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include $(BEARSSL_IFLAGS) -o $$@ \
	        $(TEST_WPA_SRCS) $$@.o/*.o
endef
$(eval $(call TEST_WPA_RULE,test_wpa,))
$(eval $(call TEST_WPA_RULE,test_wpa_x86,-arch x86_64))

# The station's frames, its supplicant and its decisions (`docs/wifi.md`
# W3): pure C, every prefix of a frame read against an unmapped page.
WIFI_CORE := user/servers/wifi/ieee80211.c user/servers/wifi/ieee80211.h \
             user/servers/wifi/eapol.c user/servers/wifi/eapol.h \
             user/servers/wifi/station.c user/servers/wifi/station.h

$(HOSTDIR)/test_ieee80211: tools/test_ieee80211.c $(WIFI_CORE)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O1 -g \
	        -fsanitize=undefined -fno-sanitize-recover=all -o $@ \
	        tools/test_ieee80211.c user/servers/wifi/ieee80211.c

$(HOSTDIR)/test_station: tools/test_station.c $(WIFI_CORE)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O1 -g \
	        -fsanitize=undefined -fno-sanitize-recover=all -o $@ \
	        tools/test_station.c user/servers/wifi/station.c user/servers/wifi/eapol.c \
	        user/servers/wifi/ieee80211.c

# wifisim (`docs/wifi.md` W6), the simulated access point, against the real
# station, supplicant and Crypto Kit.
TEST_WIFISIM_SRCS := tools/test_wifisim.c user/drivers/net/wifisim.c \
                     user/servers/wifi/station.c user/servers/wifi/eapol.c \
                     user/servers/wifi/ieee80211.c user/kits/crypto/wpa.c \
                     user/kits/crypto/cmac.c user/kits/crypto/ccm.c

$(HOSTDIR)/test_wifisim: $(TEST_WIFISIM_SRCS) $(TEST_WPA_BEARSSL) $(WIFI_CORE) \
                         user/drivers/net/wifisim.h user/kits/crypto/wpa.h
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_WPA_BEARSSL))
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O1 -g \
	        -fsanitize=undefined -fno-sanitize-recover=all -Iuser/include $(BEARSSL_IFLAGS) -o $@ \
	        $(TEST_WIFISIM_SRCS) $@.o/*.o

#
# The WireGuard Kit (`docs/vpn.md` V2), against itself on a clock the test
# turns, and against `wireguard-go` - `tools/wgpeer`, on its own user-space
# network stack, so it needs no interface and no root. Go is a tool of this
# test alone (`docs/setup.md`); its modules are held to `go.sum`. Natively
# and through Rosetta, as the Crypto Kit is.
TEST_WIREGUARD_SRCS := tools/test_wireguard.c user/kits/wireguard/wireguard.c \
                       user/kits/crypto/crypto.c user/kits/crypto/blake2s.c
TEST_WIREGUARD_DEPS := $(TEST_WIREGUARD_SRCS) user/include/wireguard.h user/include/crypto.h

$(HOSTDIR)/test_wireguard: $(TEST_WIREGUARD_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -o $@ \
	        tools/test_wireguard.c user/kits/crypto/crypto.c user/kits/crypto/blake2s.c

$(HOSTDIR)/test_wireguard_x86: $(TEST_WIREGUARD_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -o $@ \
	        tools/test_wireguard.c user/kits/crypto/crypto.c user/kits/crypto/blake2s.c

#
# The SSH Kit (`docs/ssh.md`), against itself in memory and against the
# Mac's own OpenSSH - `/usr/bin/ssh` to the kit's server, the kit's client
# to `/usr/sbin/sshd` run as this user on a port of its own. Natively and
# through Rosetta, as the Crypto Kit is. Ed25519 stands on BearSSL's
# SHA-512, built here with the codec it needs.
TEST_SSH_SRCS := tools/test_ssh.c user/kits/ssh/ssh.c user/kits/ssh/ssh_conn.c \
                 user/kits/ssh/sftp.c user/kits/ssh/sftp_client.c \
                 user/kits/crypto/crypto.c user/kits/crypto/ed25519.c \
                 user/kits/vt/vt.c
TEST_SSH_BEARSSL := $(addprefix runtime/upstream/bearssl/src/, \
                 hash/sha2big.c codec/dec64be.c codec/enc64be.c)
TEST_SSH_DEPS := $(TEST_SSH_SRCS) $(TEST_SSH_BEARSSL) user/include/ssh.h user/include/crypto.h \
                 user/include/sftp.h user/kits/ssh/sftp_client.h user/include/vt.h \
                 user/include/sshkeyproto.h user/include/keyproto.h

$(HOSTDIR)/test_ssh: $(TEST_SSH_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include $(BEARSSL_IFLAGS) -Iruntime/upstream/bearssl/src -o $@ \
	        $(TEST_SSH_SRCS) $(TEST_SSH_BEARSSL)

$(HOSTDIR)/test_ssh_x86: $(TEST_SSH_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include $(BEARSSL_IFLAGS) -Iruntime/upstream/bearssl/src -o $@ \
	        $(TEST_SSH_SRCS) $(TEST_SSH_BEARSSL)

# The VT Kit (`docs/ssh.md` S7), held to what vi, less and top really wrote
# in an xterm (`tools/vt/`), byte by byte and whole, and to random bytes.
TEST_VT_DEPS := tools/test_vt.c user/kits/vt/vt.c user/include/vt.h

$(HOSTDIR)/test_vt: $(TEST_VT_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -o $@ \
	        tools/test_vt.c user/kits/vt/vt.c

$(HOSTDIR)/test_vt_x86: $(TEST_VT_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -o $@ \
	        tools/test_vt.c user/kits/vt/vt.c

# Transfer's SFTP half of smbfs, against the SSH Kit's own server with the
# Mac's sftp-server behind it (`docs/transfer.md`, T3-T5).
TEST_NETFS_KIT := $(filter-out tools/test_ssh.c,$(TEST_SSH_SRCS))

$(HOSTDIR)/test_netfs_peer: tools/test_netfs_peer.c $(TEST_SSH_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser -Iuser/include -Iruntime/upstream/bearssl/inc -Iruntime/upstream/bearssl/src -o $@ \
	        tools/test_netfs_peer.c $(TEST_NETFS_KIT) $(TEST_SSH_BEARSSL)

$(HOSTDIR)/test_netfs: tools/test_netfs.c user/servers/sftpfs.c user/servers/sftpfs.h user/include/shareproto.h $(TEST_SSH_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser -Iuser/include -Iruntime/upstream/bearssl/inc -Iruntime/upstream/bearssl/src -o $@ \
	        tools/test_netfs.c user/servers/sftpfs.c $(TEST_NETFS_KIT) $(TEST_SSH_BEARSSL)

# The FTP Kit and Transfer's FTP half of smbfs, against tools/ftppeer.py
# (`docs/transfer.md`, T7).
$(HOSTDIR)/test_ftp: tools/test_ftp.c user/kits/ftp/ftp.c user/kits/ftp/ftp.h \
                     user/servers/ftpfs.c user/servers/ftpfs.h user/servers/sftpfs.h \
                     user/kits/tls/tls_core.c user/kits/tls/tls_core.h tools/ftppeer.py \
                     $(HOSTDIR)/tls_anchors.c $(BEARSSL_SRCS)
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(BEARSSL_SRCS))
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser -Iuser/include -Iuser/servers \
	        $(BEARSSL_IFLAGS) -Iruntime/upstream/bearssl/src -I$(HOSTDIR) -o $@ \
	        tools/test_ftp.c user/kits/ftp/ftp.c user/servers/ftpfs.c $@.o/*.o

# The IRC Kit: reading, writing, tags, splitting, casemapping, CAP and
# SASL, against ircdocs' parser tests (`docs/irc.md`, C1).
$(HOSTDIR)/test_irc: tools/test_irc.c user/kits/irc/irc.c user/kits/irc/irc.h user/kits/compress/base64_core.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/kits/irc -o $@ tools/test_irc.c user/kits/irc/irc.c user/kits/compress/base64_core.c

# The Keymap Kit (`docs/keys.md` K1): four layouts made from
# xkeyboard-config's files by `tools/xkb2keys.py`, and what each key of them
# types read from the same files a second time by `tools/xkbref.py`, which
# shares none of its code, for `test_keymap` to hold the kit to.
KEYMAP_LAYOUTS := latam es us us-intl
KEYMAP_XKB := $(wildcard assets/xkb/symbols/*) assets/xkb/keysyms/keysymdef.h \
              assets/xkb/compose/Compose.pre assets/xkb/keycodes/evdev
KEYMAP_KEYS := $(patsubst %,build/keys/%.keys,$(KEYMAP_LAYOUTS))
KEYMAP_REFS := $(patsubst %,build/keys/%.ref,$(KEYMAP_LAYOUTS))
keymap_file = $(word 1,$(subst -, ,$(1)))
keymap_variant = $(if $(findstring -intl,$(1)),intl,basic)

build/keys/%.keys: tools/xkb2keys.py $(KEYMAP_XKB)
	python3 tools/xkb2keys.py $* $(call keymap_file,$*) $(call keymap_variant,$*) $@

build/keys/%.ref: tools/xkbref.py $(KEYMAP_XKB)
	python3 tools/xkbref.py $(call keymap_file,$*) $(call keymap_variant,$*) $@

$(HOSTDIR)/test_keymap: tools/test_keymap.c user/kits/keymap/keymap.c user/kits/keymap/keymap.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=undefined \
	        -fno-sanitize-recover=all -Iuser/kits/keymap -o $@ \
	        tools/test_keymap.c user/kits/keymap/keymap.c

# The Spelling Kit (`docs/office.md` O3): words, affix forms, case,
# apostrophes and hyphens, a paragraph's misspellings at their bytes,
# suggestions worked by hand, and damaged graphs refused - over the graphs
# the image carries.
# The Folder Kit and fold.c (`docs/openpanel.md` O3): folding in six
# languages, every sort key, filters, type-ahead, and damaged regions refused.
FOLDER_KIT_SRCS := user/kits/folder/folder.c user/kits/fold/fold.c
$(HOSTDIR)/test_folderkit: tools/test_folderkit.c $(FOLDER_KIT_SRCS) user/kits/folder/folder.h \
                           user/kits/fold/fold.h user/include/rowsproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -fsanitize=undefined -fno-sanitize-recover=all \
	    -Iuser/kits/folder -Iuser/kits/fold -Iuser/include -o $@ tools/test_folderkit.c $(FOLDER_KIT_SRCS)

$(HOSTDIR)/test_spell: tools/test_spell.c user/kits/spell/spell.c user/kits/spell/spell.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/spell -o $@ tools/test_spell.c user/kits/spell/spell.c

# **The XML Kit, and Word's files opened through it** (`docs/office.md`
# O7, `docs/write.md` R3): `test_xml` alone holds the core - names in the
# caller's prefixes, text joined, a malformed document and an entity bomb
# refused - and given a script runs it with the kit's Lua door as
# `XML_KIT`, which is how `ooxml.lua` and `docxread.lua` are held:
# Write's documents round DOCX and back, and made-up files in Word's,
# Pages' and LibreOffice's shapes (`tools/fixtures/docx/make.py`).
$(HOSTDIR)/expat/%.o: $(EXPAT)/lib/%.c runtime/config/expat_config.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -O2 -w -DHAVE_EXPAT_CONFIG_H -Iruntime/config -I$(EXPAT)/lib -c -o $@ $<

$(HOSTDIR)/xmlkit/%.o: user/kits/xml/%.c user/kits/xml/xml.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -I$(EXPAT)/lib -Ilua/upstream -c -o $@ $<

$(HOSTDIR)/xmlkit/test_xml.o: tools/test_xml.c user/kits/xml/xml.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/xml -Ilua/upstream -c -o $@ $<

$(HOSTDIR)/test_xml: $(HOSTDIR)/xmlkit/test_xml.o $(HOSTDIR)/xmlkit/xml.o \
                     $(HOSTDIR)/xmlkit/xml_kosmos.o \
                     $(patsubst $(EXPAT)/lib/%.c,$(HOSTDIR)/expat/%.o,$(EXPAT_SRCS)) \
                     lua/upstream/linit.c $(LUA_HOST_SRCS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $^ -lm

# The Thread Kit's channels: the ring, values crossing between two Lua
# states, and two threads passing 100,000 values (`docs/nowait.md`, N2).
$(HOSTDIR)/test_threadchan: tools/test_threadchan.c user/kits/thread/threadchan.c \
        user/kits/thread/threadchan.h lua/kosmos/serialize.c lua/kosmos/serialize.h \
        lua/upstream/linit.c $(LUA_HOST_SRCS)
	@mkdir -p $(HOSTDIR)/threadchan
	@for f in tools/test_threadchan.c user/kits/thread/threadchan.c lua/kosmos/serialize.c; do \
	    $(HOST_CC) -O1 -std=c11 -Wall -Wextra -Werror -Ilua/upstream -Ilua/kosmos -Ikernel \
	        -Iarch/aarch64 -Iuser/kits/thread -c $$f -o $(HOSTDIR)/threadchan/$$(basename $$f .c).o || exit 1; \
	done
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $(HOSTDIR)/threadchan/*.o lua/upstream/linit.c \
	    $(LUA_HOST_SRCS) -lm -lpthread

$(HOSTDIR)/wgpeer: tools/wgpeer/main.go tools/wgpeer/go.mod tools/wgpeer/go.sum
	@mkdir -p $(dir $@)
	cd tools/wgpeer && go build -mod=readonly -o $(CURDIR)/$@ .

#
# And SMB's signatures (`docs/sharing.md`, N4): `user/kits/smb/smb_signing.c`,
# which replaces libsmb2's `smb2-signing.c` in the machine, held to that very
# file - compiled beside it with its names given a `ref_` prefix on the
# compile line, standing on libsmb2's own AES and SHA rather than the kit's
# or BearSSL's, so the two share no code. Natively (`aes_ct64`) and through
# Rosetta (AES-NI), as `test_crypto` is.
TEST_SMBSIGN_REF := smb2-signing aes aes_reference hmac sha1 sha224-256 sha384-512 usha
TEST_SMBSIGN_RENAME := -Dsmb3_aes_cmac_128=ref_smb3_aes_cmac_128 \
                       -Dsmb2_calc_signature=ref_smb2_calc_signature \
                       -Dsmb2_pdu_add_signature=ref_smb2_pdu_add_signature \
                       -Dsmb2_pdu_check_signature=ref_smb2_pdu_check_signature
TEST_SMBSIGN_SRCS := tools/test_smbsign.c user/kits/smb/smb_signing.c user/kits/crypto/cmac.c

define test_smbsign_rule
$(HOSTDIR)/$(1): $(TEST_SMBSIGN_SRCS) $(TEST_CRYPTO_BEARSSL) user/include/crypto.h \
	        tools/libsmb2_mac_config.h $(patsubst %,$(LIBSMB2)/lib/%.c,$(TEST_SMBSIGN_REF))
	@mkdir -p $$(dir $$@)
	@rm -rf $$@.o && mkdir -p $$@.o
	@mkdir -p $$@.o/ref
	@cp tools/libsmb2_mac_config.h $$@.o/config.h
	cd $$@.o && $(HOST_CC) $(2) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $$(addprefix $(CURDIR)/,$(TEST_CRYPTO_BEARSSL))
	cd $$@.o/ref && $(HOST_CC) $(2) -O1 -w -DHAVE_CONFIG_H $(TEST_SMBSIGN_RENAME) -I.. \
	        -I$(CURDIR)/$(LIBSMB2)/include -I$(CURDIR)/$(LIBSMB2)/include/smb2 \
	        -I$(CURDIR)/$(LIBSMB2)/lib -c $$(patsubst %,$(CURDIR)/$(LIBSMB2)/lib/%.c,$(TEST_SMBSIGN_REF))
	$(HOST_CC) $(2) -std=c11 -Wall -Wextra -Werror -O1 -DHAVE_CONFIG_H -I$$@.o \
	        -Iuser/include $(BEARSSL_IFLAGS) -isystem $(LIBSMB2)/include \
	        -isystem $(LIBSMB2)/include/smb2 -isystem $(LIBSMB2)/lib -o $$@ \
	        $(TEST_SMBSIGN_SRCS) $$@.o/*.o $$@.o/ref/*.o
endef

$(eval $(call test_smbsign_rule,test_smbsign,))
$(eval $(call test_smbsign_rule,test_smbsign_x86,-arch x86_64))

#
# And what SMBIOS says the machine is called, for the same reason from the
# other side: QEMU can be told to put a ThinkPad's name in its table, and
# `run_x86.py` does, but it cannot be made to produce a *malformed* table -
# and refusing those without walking off the end of memory at boot is most
# of what the decoder is for.
#
$(HOSTDIR)/test_smbiosdecode: tools/test_smbiosdecode.c hal/pc/smbios_decode.c hal/pc/smbios_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_smbiosdecode.c hal/pc/smbios_decode.c

#
# And a USB configuration descriptor, walked, for that reason a third time:
# QEMU's mouse sends one well-formed configuration and nothing else, and a
# device's lengths are the device's to get wrong. `usb_decode.h` has more.
#
#
# And an Intel backlight PWM's three registers, for that reason again and
# more so: QEMU has no Intel graphics at all, so the driver's only reading
# under QEMU is none, and the ThinkPad gives one. `backlight_decode.h` has more.
#
$(HOSTDIR)/test_backlightdecode: tools/test_backlightdecode.c user/drivers/display/backlight_decode.c user/drivers/display/backlight_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_backlightdecode.c user/drivers/display/backlight_decode.c

#
# And an Intel display engine's registers, for the same reason: QEMU has no
# Intel GPU, and the M700 is the one machine that reads them. `intelgpu_decode.h`.
#
# The display's timings, links and clocks as the registers say them, for the
# M700's `gpu look` (`docs/displaymodes.md` D1), and a monitor's EDID decoded
# into its modes by the Display Kit (D2): both on values built from i915's
# and DRM's own encodings, since QEMU has neither.
$(HOSTDIR)/test_intelgpu_display: tools/test_intelgpu_display.c user/drivers/display/intelgpu_display.c user/drivers/display/intelgpu_display.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_intelgpu_display.c user/drivers/display/intelgpu_display.c

$(HOSTDIR)/test_edid: tools/test_edid.c user/kits/display/edid.c user/kits/display/edid.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_edid.c user/kits/display/edid.c

# The Media Kit's sound at the file's own resolution (`docs/player.md` P1):
# `media_sound` held to this Mac's `ffmpeg -f md5`, on FFmpeg built for this
# Mac by `tools/w5_build.py` from the list the images' FFmpeg is built from.
W5_HOST := build/w5/host/install
$(W5_HOST)/lib/libavcodec.a: tools/w5_build.py tools/upstream.py
	python3 tools/w5_build.py host dav1d ffmpeg
$(HOSTDIR)/test_mediasound: tools/test_mediasound.c user/kits/media/media.c \
                            user/kits/media/media.h $(W5_HOST)/lib/libavcodec.a
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/media -isystem $(W5_HOST)/include \
	    -o $@ tools/test_mediasound.c user/kits/media/media.c \
	    $(W5_HOST)/lib/libavformat.a $(W5_HOST)/lib/libavcodec.a $(W5_HOST)/lib/libswresample.a \
	    $(W5_HOST)/lib/libavutil.a $(W5_HOST)/lib/libdav1d.a -lpthread -lm

$(HOSTDIR)/test_intelgpu_decode: tools/test_intelgpu_decode.c user/drivers/display/intelgpu_decode.c user/drivers/display/intelgpu_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_intelgpu_decode.c user/drivers/display/intelgpu_decode.c

#
# And an AMD Southern Islands GPU's registers and DMA commands, for the same
# reason: QEMU has no AMD GPU, and the Mac Pro is the one machine that reads
# them. `amdgpu_decode.h`.
#
$(HOSTDIR)/test_amdgpu_decode: tools/test_amdgpu_decode.c user/drivers/display/amdgpu_decode.c user/drivers/display/amdgpu_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_amdgpu_decode.c user/drivers/display/amdgpu_decode.c

#
# And the AMD GPU's engines brought up (docs/amdgpu.md V1-V4): the IH, the
# GART and programs' VMIDs, the RLC and the CP, as programs in Linux's
# order and packets, held to radeon's bits and - given the downloaded
# headers - every offset to amdgpu's dword headers, and the firmware parsed.
#
$(HOSTDIR)/test_amdgpu_engine: tools/test_amdgpu_engine.c user/drivers/display/amdgpu_ih.c user/drivers/display/amdgpu_ih.h user/drivers/display/amdgpu_vm.c user/drivers/display/amdgpu_vm.h user/drivers/display/amdgpu_cp.c user/drivers/display/amdgpu_cp.h user/drivers/display/amdgpu_decode.c user/drivers/display/amdgpu_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_amdgpu_engine.c user/drivers/display/amdgpu_ih.c \
	        user/drivers/display/amdgpu_vm.c user/drivers/display/amdgpu_cp.c \
	        user/drivers/display/amdgpu_decode.c

#
# And Gen9's context images and GPU page tables (gpu3d.md G6a): a wrong bit
# in one hangs the engine rather than answering, so they are held here to
# i915's fixed indices before the M700 is given one. `intelgpu_lrc.h`.
#
$(HOSTDIR)/test_intelgpu_lrc: tools/test_intelgpu_lrc.c user/drivers/display/intelgpu_lrc.c user/drivers/display/intelgpu_lrc.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_intelgpu_lrc.c user/drivers/display/intelgpu_lrc.c

#
# And programs' contexts on the GPU and the stand-in engine (gpu3d.md G6e):
# bindings, timelines, waits and the MI_ commands the stand-in runs, held
# with a backend of the test's own. `intelgpu_ctx.h`.
#
$(HOSTDIR)/test_intelgpu_ctx: tools/test_intelgpu_ctx.c user/drivers/display/intelgpu_ctx.c user/drivers/display/intelgpu_ctx.h user/drivers/display/intelgpu_lrc.c user/drivers/display/intelgpu_lrc.h user/include/gpuproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -o $@ \
	        tools/test_intelgpu_ctx.c user/drivers/display/intelgpu_ctx.c user/drivers/display/intelgpu_lrc.c

#
# And what a program's kernel may do on the GPU (compute.md C2, decision
# D2): the driver's check, held to kernels eu.lua assembles.
#
#
# And the Compute Kit's arithmetic (compute.md C3): buffers' shapes and a
# run's message, held to gpuproto.h.
#
$(HOSTDIR)/test_compute: tools/test_compute.c user/kits/compute/compute_core.c user/kits/compute/compute_core.h user/include/gpuproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -o $@ \
	        tools/test_compute.c user/kits/compute/compute_core.c

#
# And the emulator of the GPU's execution units (cafesa3d-gpu.md R2,
# decision E3): every kernel run where there is no GPU and held to the
# processor's answer.
#
$(HOSTDIR)/test_eu_emu: tools/test_eu_emu.c tools/eu_emu.c tools/eu_emu.h user/include/gpuproto.h user/drivers/display/intelgpu_fill.h user/bin/apps/fractal/fractal_core.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ tools/test_eu_emu.c tools/eu_emu.c -lm

# And the emulator from the command line, which kc.lua's tests drive
# (cafesa3d-gpu.md R3).
$(HOSTDIR)/eu_run: tools/eu_run.c tools/eu_emu.c tools/eu_emu.h user/include/gpuproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ tools/eu_run.c tools/eu_emu.c -lm

$(HOSTDIR)/test_intelgpu_kernel: tools/test_intelgpu_kernel.c user/drivers/display/intelgpu_kernel.c user/drivers/display/intelgpu_kernel.h user/drivers/display/intelgpu_fill.h user/include/gpuproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -o $@ \
	        tools/test_intelgpu_kernel.c user/drivers/display/intelgpu_kernel.c

#
# And a ThinkPad's battery registers, for the backlight's reason again: QEMU
# has no embedded controller, so only the ThinkPad hands this real bytes.
# `battery_decode.h` has more.
#
$(HOSTDIR)/test_batterydecode: tools/test_batterydecode.c hal/pc/battery_decode.c hal/pc/battery_decode.h hal/hal.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Ihal -o $@ \
	        tools/test_batterydecode.c hal/pc/battery_decode.c

#
# And `\_S5`'s sleep type, for the same reason in its plainest form: QEMU's
# is 0, which is also what the board wrote before it read one, so under QEMU
# a decoder that finds nothing powers off exactly like one that works. The
# ThinkPad's is 7. `s5_decode.h` has more.
#
$(HOSTDIR)/test_s5decode: tools/test_s5decode.c hal/pc/s5_decode.c hal/pc/s5_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_s5decode.c hal/pc/s5_decode.c

#
# And an Xbox 360 controller's reports, for the same reason: QEMU has no
# game controller to plug in. `pad_decode.h` has more.
#
$(HOSTDIR)/test_paddecode: tools/test_paddecode.c user/drivers/usb/pad_decode.c user/drivers/usb/pad_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_paddecode.c user/drivers/usb/pad_decode.c

#
# A USB Video Class camera's descriptors, probe and payloads (`roadmap.md`
# 6d): QEMU has no camera, so Diego's C920's own bytes are the fixture.
# With the undefined-behaviour sanitizer; the address sanitizer hangs before
# `main` on this Mac, so the reads past the end it would have caught are
# caught by a guard page in the test itself.
#
$(HOSTDIR)/test_uvcdecode: tools/test_uvcdecode.c tools/uvc_c920.h user/drivers/usb/uvc_decode.c user/drivers/usb/uvc_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra \
	        -Werror -O1 -g -fsanitize=undefined -fno-sanitize-recover=all \
	        -o $@ tools/test_uvcdecode.c user/drivers/usb/uvc_decode.c

# A USB Audio Class device's descriptors (`usbaudio.md` U1): QEMU's own
# speaker byte for byte, a UAC2 DAC, a UAC1 headset, a MIDI keyboard, and
# every length of each cut short against a guard page. Its control,
# UACTEST_BROKEN=1, breaks one field in each and must fail.
#
$(HOSTDIR)/test_uacdecode: tools/test_uacdecode.c user/drivers/usb/uac_decode.c user/drivers/usb/uac_decode.h \
                           user/drivers/usb/uac_stream.c user/drivers/usb/uac_stream.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra \
	        -Werror -O1 -g -fsanitize=undefined -fno-sanitize-recover=all \
	        -o $@ tools/test_uacdecode.c user/drivers/usb/uac_decode.c \
	        user/drivers/usb/uac_stream.c

# A USB MIDI device's descriptors and event packets (`roadmap.md` 6zg):
# QEMU has none, so a Launchpad MK2's printed bytes and the Launchkey's
# shape are the fixtures.
$(HOSTDIR)/test_mididecode: tools/test_mididecode.c user/drivers/usb/midi_decode.c user/drivers/usb/midi_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra \
	        -Werror -O1 -g -fsanitize=undefined -fno-sanitize-recover=all \
	        -o $@ tools/test_mididecode.c user/drivers/usb/midi_decode.c

# The simulated controller, SMP's functions on the Crypto Kit's CMAC and
# BearSSL's P-256, and the stack the Classic and LE tests drive.
TEST_BT_BEARSSL := $(TEST_CRYPTO_BEARSSL) \
                   runtime/upstream/bearssl/src/ec/ec_p256_m31.c \
                   runtime/upstream/bearssl/src/int/i32_div32.c \
                   $(wildcard runtime/upstream/bearssl/src/int/i31_*.c)
BT_DIR := user/drivers/bluetooth
TEST_BT_CRYPTO := $(BT_DIR)/smp_crypto.c user/kits/crypto/cmac.c user/kits/crypto/crypto.c
TEST_BT_SIM := $(BT_DIR)/btsim.c $(BT_DIR)/btsim_le.c $(BT_DIR)/hci_decode.c \
               $(BT_DIR)/gap_decode.c $(BT_DIR)/intelfw.c $(TEST_BT_CRYPTO)
TEST_BT_STACK := $(BT_DIR)/classic.c $(BT_DIR)/l2cap.c $(BT_DIR)/bthid.c \
                 $(BT_DIR)/sdp.c $(BT_DIR)/le.c $(BT_DIR)/smp.c $(BT_DIR)/hogp.c \
                 user/drivers/usb/usb_decode.c
TEST_BT_FLAGS := -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra \
                 -Werror -O1 -g -fsanitize=undefined -fno-sanitize-recover=all \
                 -Iuser/include $(BEARSSL_IFLAGS)
TEST_BT_DEPS := $(wildcard $(BT_DIR)/*.c $(BT_DIR)/*.h) user/drivers/usb/usb_decode.c \
                user/drivers/usb/usb_decode.h user/include/hciring.h user/include/crypto.h \
                assets/firmware/intel/ibt-19-0-4.sfi $(TEST_BT_BEARSSL)

# BearSSL's pieces, once, for every Bluetooth test.
$(HOSTDIR)/btbearssl.stamp: $(TEST_BT_BEARSSL)
	@rm -rf $(HOSTDIR)/btbearssl.o && mkdir -p $(HOSTDIR)/btbearssl.o
	cd $(HOSTDIR)/btbearssl.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_BT_BEARSSL))
	@touch $@

# A Bluetooth adapter's configuration and HCI's packets (`bluetooth.md`
# B1): QEMU has no adapter, so the Core specification's layout and answers
# are the fixtures.
$(HOSTDIR)/test_btdecode: tools/test_btdecode.c user/drivers/usb/btusb_decode.c user/drivers/usb/btusb_decode.h $(TEST_BT_DEPS) $(HOSTDIR)/btbearssl.stamp
	$(HOST_CC) $(TEST_BT_FLAGS) -o $@ tools/test_btdecode.c user/drivers/usb/btusb_decode.c \
	        $(TEST_BT_SIM) $(HOSTDIR)/btbearssl.o/*.o

# Bluetooth HID (`bluetooth.md` B5): reports as key changes and motion, SDP's
# Report descriptor, and L2CAP, pairing and the HID channels against btsim's
# K380 and M557, whose own L2CAP is written apart from `l2cap.c`.
$(HOSTDIR)/test_bthid: tools/test_bthid.c $(TEST_BT_DEPS) $(HOSTDIR)/btbearssl.stamp
	$(HOST_CC) $(TEST_BT_FLAGS) -o $@ tools/test_bthid.c $(TEST_BT_STACK) $(TEST_BT_SIM) \
	        $(HOSTDIR)/btbearssl.o/*.o

$(HOSTDIR)/test_l2cap: tools/test_l2cap.c $(TEST_BT_DEPS) $(HOSTDIR)/btbearssl.stamp
	$(HOST_CC) $(TEST_BT_FLAGS) -o $@ tools/test_l2cap.c $(TEST_BT_STACK) $(TEST_BT_SIM) \
	        $(HOSTDIR)/btbearssl.o/*.o

# SMP's functions held to the Core specification, Volume 3 Part H Appendix D
# (`bluetooth.md` B6).
$(HOSTDIR)/test_btsmp: tools/test_btsmp.c $(BT_DIR)/smp_crypto.c $(BT_DIR)/smp_crypto.h \
                       user/kits/crypto/cmac.c user/include/crypto.h $(HOSTDIR)/btbearssl.stamp
	$(HOST_CC) $(TEST_BT_FLAGS) -o $@ tools/test_btsmp.c $(BT_DIR)/smp_crypto.c \
	        user/kits/crypto/cmac.c $(HOSTDIR)/btbearssl.o/*.o

# Low Energy HID against btsim's MX Anywhere 3: connection, SMP, the key
# kept and given back, GATT's HID service and its notifications (B6).
$(HOSTDIR)/test_btle: tools/test_btle.c $(TEST_BT_DEPS) $(HOSTDIR)/btbearssl.stamp
	$(HOST_CC) $(TEST_BT_FLAGS) -o $@ tools/test_btle.c $(TEST_BT_STACK) $(TEST_BT_SIM) \
	        $(HOSTDIR)/btbearssl.o/*.o

# `depth.h` on the Mac: the rule the Synth Kit keeps its ring by and the audio
# server the device (`roadmap.md` 4i, `testing.md` 18.269).
$(HOSTDIR)/test_depth: tools/test_depth.c user/include/depth.h
	@mkdir -p $(HOSTDIR)
	$(HOST_CC) -O2 -std=c11 -Wall -Wextra -Werror -o $@ tools/test_depth.c

$(HOSTDIR)/test_usbdecode: tools/test_usbdecode.c user/drivers/usb/usb_decode.c user/drivers/usb/usb_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_usbdecode.c user/drivers/usb/usb_decode.c

$(HOSTDIR)/test_e1000decode: tools/test_e1000decode.c user/drivers/net/e1000_decode.c user/drivers/net/e1000_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/drivers/net -o $@ \
	        tools/test_e1000decode.c user/drivers/net/e1000_decode.c

# **The Broadcom 57765 family's decode** (`docs/drivers.md` *Broadcom
# Ethernet*): the Mac Pro's and the iMac's chip, held on the host because
# QEMU has no model of it.
$(HOSTDIR)/test_tg3decode: tools/test_tg3decode.c user/drivers/net/tg3_decode.c user/drivers/net/tg3_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/drivers/net -o $@ \
	        tools/test_tg3decode.c user/drivers/net/tg3_decode.c

# Realtek's RTL8111/8168 Ethernet (`docs/drivers.md` *Realtek Ethernet*),
# started and run against a simulated chip: QEMU has no model of one.
$(HOSTDIR)/test_r8169: tools/test_r8169.c user/drivers/net/r8169_chip.c user/drivers/net/r8169_chip.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/drivers/net -o $@ \
	        tools/test_r8169.c user/drivers/net/r8169_chip.c

# The NVMe driver against a simulated controller: a late answer, one that never
# comes, and a drive's write cache. `tools/nvmehost` stands in for the kernel.
$(HOSTDIR)/test_nvme: tools/test_nvme.c hal/pc/nvme.c hal/pc/nvme.h $(wildcard tools/nvmehost/*.h)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Itools/nvmehost -Ihal -Ihal/pc -o $@ \
	        tools/test_nvme.c

# Realtek's USB Wi-Fi descriptors and firmware header (`docs/wifi.md` W7):
# the RTL8192FU and RTL8188EUS, held on the host before the dongle meets them.
$(HOSTDIR)/test_rtl8xxxu: tools/test_rtl8xxxu.c user/drivers/net/rtl8xxxu_decode.c \
                          user/drivers/net/rtl8xxxu_decode.h user/drivers/net/rtl8xxxu.c \
                          user/drivers/net/rtl8xxxu.h assets/firmware/rtlwifi/rtl8188eufw.bin \
                          assets/firmware/rtlwifi/rtl8192fufw.bin
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/drivers/net -o $@ \
	        tools/test_rtl8xxxu.c user/drivers/net/rtl8xxxu_decode.c user/drivers/net/rtl8xxxu.c

# 802.11n's bundles put back in order (`iwx_ba.c`).
$(HOSTDIR)/test_iwxba: tools/test_iwxba.c user/drivers/net/iwx_ba.c user/drivers/net/iwx_ba.h
	@mkdir -p $(HOSTDIR)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=undefined -fno-sanitize-recover=all \
	        -Iuser/drivers/net -Iuser/servers/wifi -Iuser/include -o $@ tools/test_iwxba.c user/drivers/net/iwx_ba.c

# Intel's Wi-Fi 6 radios (`docs/wifi.md` W8a): the device table and the
# AX201's firmware file read and split, held on the host before the T14.
$(HOSTDIR)/test_iwx: tools/test_iwx.c user/drivers/net/iwx_decode.c user/drivers/net/iwx_decode.h \
                     $(IWLWIFI_FIRMWARE_FILES)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/drivers/net -o $@ \
	        tools/test_iwx.c user/drivers/net/iwx_decode.c

# The AX201's init sequence (`docs/wifi.md` W8c) against the firmware's
# side in software.
# The AX201's init sequence and scan (`docs/wifi.md` W8c, W8d) against
# iwxsim, with wifisim's access points as the air.
TEST_IWXCTL_SRCS := tools/test_iwxctl.c user/drivers/net/iwx_ctl.c user/drivers/net/iwx_scan.c user/drivers/net/iwx_join.c user/drivers/net/iwx_tx.c \
                    user/drivers/net/iwxsim.c user/drivers/net/iwx_decode.c \
                    user/drivers/net/wifisim.c user/servers/wifi/eapol.c \
                    user/servers/wifi/ieee80211.c user/kits/crypto/wpa.c \
                    user/kits/crypto/cmac.c user/kits/crypto/ccm.c

$(HOSTDIR)/test_iwxctl: $(TEST_IWXCTL_SRCS) $(TEST_WPA_BEARSSL) $(WIFI_CORE) \
                        user/drivers/net/iwx_ctl.h user/drivers/net/iwx_scan.h \
                        user/drivers/net/iwxsim.h user/drivers/net/iwx_decode.h \
                        user/drivers/net/wifisim.h
	@mkdir -p $(dir $@)
	@rm -rf $@.o && mkdir -p $@.o
	cd $@.o && $(HOST_CC) -O1 -w -I$(CURDIR)/runtime/upstream/bearssl/inc \
	        -I$(CURDIR)/runtime/upstream/bearssl/src -c $(addprefix $(CURDIR)/,$(TEST_WPA_BEARSSL))
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O1 -g \
	        -fsanitize=undefined -fno-sanitize-recover=all -Iuser/drivers/net -Iuser/servers/wifi \
	        -Iuser/include $(BEARSSL_IFLAGS) -o $@ $(TEST_IWXCTL_SRCS) $@.o/*.o

# The firmware door (`docs/wifi.md` W1): the vendored files found by their
# paths and read by the decoder as linux-firmware's WHENCE gives them.
$(HOSTDIR)/test_firmware: tools/test_firmware.c user/drivers/firmware.c user/drivers/firmware.h \
                          user/include/assets.h user/drivers/net/rtl8xxxu_decode.c \
                          user/drivers/net/rtl8xxxu_decode.h $(FIRMWARE_FILES)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -Iuser/drivers \
	        -Iuser/drivers/net -o $@ \
	        tools/test_firmware.c user/drivers/firmware.c user/drivers/net/rtl8xxxu_decode.c

$(HOSTDIR)/test_x86dev: tools/test_x86dev.c user/servers/x86dev.c user/servers/x86dev.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/servers -o $@ \
	        tools/test_x86dev.c user/servers/x86dev.c

$(HOSTDIR)/test_ahcidecode: tools/test_ahcidecode.c user/drivers/storage/ahci_decode.c user/drivers/storage/ahci_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/drivers/storage -o $@ \
	        tools/test_ahcidecode.c user/drivers/storage/ahci_decode.c

#
# And what a stick is sent and what it answers - Bulk-Only's wrappers, SCSI's
# command blocks, capacity, sense and a GPT header - for that reason once
# more: QEMU's stick answers every command, well. `storage_decode.h` has more.
# A stick's GPT header is the Partition Kit's, and `test_partition` holds it.
#
$(HOSTDIR)/test_storagedecode: tools/test_storagedecode.c user/drivers/usb/storage_decode.c user/drivers/usb/storage_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_storagedecode.c user/drivers/usb/storage_decode.c

#
# The Partition Kit (`docs/installer.md` I1): a GPT read, checked, planned
# and written - zlib's headers, every kind of LBA 0, every byte of a table
# flipped and every length cut against a guard page, hostile headers, plans
# at 512 and 4096 bytes a block and beside Windows, and the plans `partd`
# must refuse. Its control, PARTTEST_BROKEN=1, flips a bit of every header
# the kit is handed and must fail; `tools/test_partition.py` then drives it
# against tables macOS's own diskutil and gpt made, and has them read back
# the ones it writes.
#
$(HOSTDIR)/test_partition: tools/test_partition.c user/kits/partition/partition.c \
	        user/kits/partition/partition.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=undefined \
	        -fno-sanitize-recover=all -Iruntime/upstream/miniz -o $@ \
	        tools/test_partition.c user/kits/partition/partition.c \
	        runtime/upstream/miniz/miniz.c

#
# And what a FAT volume's bytes mean - its boot sector, its table, and a
# directory's short and long names - twice over, because this reader is ours
# and the drives it will read are not. `test_fatdecode` builds its bytes from
# the specification; `fatls` walks the volumes mtools makes, which is somebody
# else's reading of the same format, and `tools/test_fat.py` holds the two to
# the files that went in. `fat_decode.h` has more.
#
#
# A window's shadow, held on this computer to the method it replaced
# (`roadmap.md` 5zu): the same pixels, each within a step, a clip that
# changes nothing inside it - and how long each takes.
#
#
# A camera's YUY2 into the screen's pixels (`roadmap.md` 6d): every Y, U
# and V against BT.601 in floating point, and a frame straight and mirrored.
#
# **A surface in a viewer's pixel format** (`user/kits/gfx/pack.c`): eight
# pixels at a time held to one at a time, natively for NEON and through
# Rosetta for SSE2, with a frame timed both ways - VNC's packing (18.291).
#
# **gfx's PNG and JPEG with no Lua state** (`user/kits/gfx/picture_decode.c`,
# `docs/flight.md` F4d): each against pixels known before the file was
# written, stb itself and macOS's decoder; refusals; a padded pitch; eight
# threads at once. Pictures from `tools/picture_fixtures.py`.
PICTURE_SRCS := tools/test_picture_decode.c user/kits/gfx/picture_decode.c \
                user/kits/gfx/exif.c user/kits/gfx/webp_decode.c \
                user/kits/compress/gzip.c runtime/upstream/stb/stb_impl.c runtime/upstream/miniz/miniz.c
PICTURE_FLAGS = -std=c11 -O2 -D_DEFAULT_SOURCE $(MINIZ_FLAGS) -Iuser -Iuser/include \
                -Iuser/kits/gfx -Iuser/kits/compress -Iruntime/upstream/stb -Iruntime/upstream/miniz
$(HOSTDIR)/pictures/manifest.txt: tools/picture_fixtures.py $(wildcard assets/images/*) $(wildcard assets/wallpapers/*.jpg)
	@mkdir -p $(dir $@)
	python3 tools/picture_fixtures.py $(dir $@) >/dev/null
$(HOSTDIR)/test_picture_decode: $(PICTURE_SRCS) user/kits/gfx/picture_decode.h $(HOSTDIR)/pictures/manifest.txt
	@mkdir -p $(dir $@)
	$(HOST_CC) $(PICTURE_FLAGS) -c runtime/upstream/stb/stb_impl.c -w -o $@-stb.o
	$(HOST_CC) $(PICTURE_FLAGS) -c runtime/upstream/miniz/miniz.c -w -o $@-miniz.o
	@mkdir -p $@-webp
	@for f in $(WEBP_DEC_SRCS); do \
	    $(HOST_CC) -std=c11 -O2 -DNDEBUG -I$(WEBP_DIR) -I$(WEBP_DIR)/src -w \
	        -c $$f -o $@-webp/$$(echo $$f | tr / _).o || exit 1; \
	done
	$(HOST_CC) $(PICTURE_FLAGS) -Wall -Wextra -Werror -I$(WEBP_DIR)/src -o $@ tools/test_picture_decode.c \
	        user/kits/gfx/picture_decode.c user/kits/gfx/exif.c user/kits/gfx/webp_decode.c \
	        user/kits/compress/gzip.c $@-stb.o $@-miniz.o $@-webp/*.o -lpthread

#
# **A photograph's EXIF** (`user/kits/gfx/exif.c`, `docs/photos.md` V2):
# every orientation in both byte orders, decoded upright and held to the
# corners' colours; every tag the Info panel shows; the IFD1 thumbnail;
# hostile IFDs refused, and every cut and every flipped byte of the files
# read without a value from past their end. The fixtures carry EXIF this
# file's maker wrote and one `sips` wrote, and `sips` reads them back as a
# second opinion. Natively and through Rosetta. Its control - orientation
# ignored - is in the test.
#
EXIF_SRCS := tools/test_exif.c user/kits/gfx/exif.c user/kits/gfx/exif.h \
             user/kits/gfx/picture_decode.c user/kits/gfx/picture_decode.h \
             user/kits/compress/gzip.c runtime/upstream/stb/stb_impl.c runtime/upstream/miniz/miniz.c
$(HOSTDIR)/exif/manifest.txt: tools/exif_fixtures.py
	@mkdir -p $(dir $@)
	python3 tools/exif_fixtures.py $(dir $@) >/dev/null
# $(1): the program; $(2): `-arch x86_64` or nothing.
define EXIF_RULE
$(1): $(EXIF_SRCS) $(HOSTDIR)/exif/manifest.txt
	@mkdir -p $(1)-o
	$(HOST_CC) $(2) $(PICTURE_FLAGS) -c runtime/upstream/stb/stb_impl.c -w -o $(1)-o/stb.o
	$(HOST_CC) $(2) $(PICTURE_FLAGS) -c runtime/upstream/miniz/miniz.c -w -o $(1)-o/miniz.o
	$(HOST_CC) $(2) $(PICTURE_FLAGS) -Wall -Wextra -Werror -o $(1) tools/test_exif.c \
	        user/kits/gfx/exif.c user/kits/gfx/picture_decode.c user/kits/compress/gzip.c \
	        $(1)-o/stb.o $(1)-o/miniz.o -lpthread
endef
$(eval $(call EXIF_RULE,$(HOSTDIR)/test_exif,))
$(eval $(call EXIF_RULE,$(HOSTDIR)/test_exif_x86,-arch x86_64))

#
# **GIF and WebP** (`docs/pictures.md`): the maker, against W5a's host
# libwebp and this Mac's own ImageIO, writes pictures whose every pixel it
# knows; the test reads them through `gfx_picture_decode_into` - stb's GIF,
# the vendored libwebp - and holds each to those pixels. The test natively
# and through Rosetta, where libwebp takes its SSE4.1 and AVX2 paths.
#
PFMT := $(HOSTDIR)/picture-formats
PFMT_WEBP_HOST := $(W5_HOST)/lib/libwebpmux.a $(W5_HOST)/lib/libwebpdemux.a \
                  $(W5_HOST)/lib/libwebp.a $(W5_HOST)/lib/libsharpyuv.a
$(PFMT_WEBP_HOST): tools/w5_build.py tools/upstream.py
	python3 tools/w5_build.py host libwebp
$(PFMT)/maker: tools/test_picture_formats.c $(PFMT_WEBP_HOST)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -O2 -Wall -Wextra -DPICTURE_FORMATS_MAKER -I$(W5_HOST)/include \
	        tools/test_picture_formats.c $(PFMT_WEBP_HOST) \
	        -framework ApplicationServices -framework ImageIO -framework CoreFoundation -o $@
$(PFMT)/pictures/made: $(PFMT)/maker
	@mkdir -p $(dir $@)
	$(PFMT)/maker $(dir $@) >/dev/null
	@touch $@

PFMT_SRCS := tools/test_picture_formats.c user/kits/gfx/picture_decode.c \
             user/kits/gfx/picture_decode.h user/kits/gfx/exif.c user/kits/gfx/webp_decode.c \
             user/kits/compress/gzip.c runtime/upstream/stb/stb_impl.c \
             runtime/upstream/miniz/miniz.c $(WEBP_DEC_SRCS)

# $(1): the program; $(2): `-arch x86_64` or nothing; $(3): libwebp's x86 switches.
define PFMT_RULE
$(1): $(PFMT_SRCS) $(PFMT)/pictures/made
	@mkdir -p $(1)-o
	$(HOST_CC) $(2) $(PICTURE_FLAGS) -DSTBI_ONLY_GIF -c runtime/upstream/stb/stb_impl.c -w -o $(1)-o/stb.o
	$(HOST_CC) $(2) $(PICTURE_FLAGS) -c runtime/upstream/miniz/miniz.c -w -o $(1)-o/miniz.o
	@for f in $(WEBP_DEC_SRCS); do \
	    extra=""; \
	    if [ -n "$(3)" ]; then \
	        case $$$$f in *_sse41.c) extra=-msse4.1;; *_avx2.c) extra=-mavx2;; esac; \
	    fi; \
	    $(HOST_CC) $(2) -std=c11 -O2 -DNDEBUG $(3) $$$$extra -I$(WEBP_DIR) -I$(WEBP_DIR)/src -w \
	        -c $$$$f -o $(1)-o/$$$$(echo $$$$f | tr / _).o || exit 1; \
	done
	$(HOST_CC) $(2) $(PICTURE_FLAGS) -Wall -Wextra -Werror -I$(WEBP_DIR)/src -o $(1) \
	        tools/test_picture_formats.c user/kits/gfx/picture_decode.c user/kits/gfx/exif.c \
	        user/kits/gfx/webp_decode.c user/kits/compress/gzip.c $(1)-o/*.o -lpthread
endef
$(eval $(call PFMT_RULE,$(HOSTDIR)/test_picture_formats,,))
$(eval $(call PFMT_RULE,$(HOSTDIR)/test_picture_formats_x86,-arch x86_64,-DWEBP_HAVE_SSE41 -DWEBP_HAVE_AVX2))

#
# **The Picture Kit** (`user/kits/picture/`, `docs/photoedit.md` P2): every
# format read and written, against each library called directly, skcms on
# the same profile, and macOS's ImageIO as a second opinion; libavif's own
# test pictures (W5f's checkout). Its control - orientation ignored - must
# fail. On W5's host libraries, libtiff among them (`tools/w5_build.py`),
# and skcms vendored in `runtime/upstream/skcms`.
#
SKCMS_DIR := runtime/upstream/skcms
PICTURE_KIT_SRCS := user/kits/picture/picture.c user/kits/picture/encode.c \
                    user/kits/picture/turn.c user/kits/picture/bmp.c \
                    user/kits/picture/crop.c user/kits/picture/cropfile.c
PICTURE_KIT_GFX := user/kits/gfx/develop.c user/kits/gfx/effects.c user/kits/gfx/resample.c
PICTURE_KIT_HDRS := user/kits/picture/picture.h user/kits/picture/picture_internal.h \
                    user/kits/picture/crop.h
PICTURE_HOST_LIBS := $(W5_HOST)/lib/libtiff.a $(W5_HOST)/lib/libpng.a $(W5_HOST)/lib/libjpeg.a \
                     $(W5_HOST)/lib/libavif.a $(W5_HOST)/lib/libdav1d.a \
                     $(W5_HOST)/lib/libwebpdemux.a $(W5_HOST)/lib/libwebp.a \
                     $(W5_HOST)/lib/libsharpyuv.a $(W5_HOST)/lib/libz.a
$(W5_HOST)/lib/libtiff.a: tools/w5_build.py tools/upstream.py
	python3 tools/w5_build.py host libtiff
$(HOSTDIR)/test_picture: tools/test_picture.c $(PICTURE_KIT_SRCS) $(PICTURE_KIT_HDRS) \
                         user/kits/gfx/picture_decode.c user/kits/gfx/exif.c \
                         user/kits/gfx/webp_decode.c $(PICTURE_KIT_GFX) user/kits/gfx/develop.h \
                         $(PICTURE_HOST_LIBS)
	@mkdir -p $@-o
	$(HOST_CC) $(PICTURE_FLAGS) -c runtime/upstream/stb/stb_impl.c -w -o $@-o/stb.o
	$(HOST_CC) $(PICTURE_FLAGS) -c runtime/upstream/miniz/miniz.c -w -o $@-o/miniz.o
	clang++ -std=c++17 -O2 -ffp-contract=off -w -I$(SKCMS_DIR) -DSKCMS_FORCE_BASELINE -DSKCMS_DISABLE_HSW -DSKCMS_DISABLE_SKX -c $(SKCMS_DIR)/skcms.cc -o $@-o/skcms.o
	clang++ -std=c++17 -O2 -ffp-contract=off -w -I$(SKCMS_DIR) -DSKCMS_FORCE_BASELINE -DSKCMS_DISABLE_HSW -DSKCMS_DISABLE_SKX -c $(SKCMS_DIR)/src/skcms_TransformBaseline.cc \
	        -o $@-o/skcms_baseline.o
	$(HOST_CC) $(PICTURE_FLAGS) -Wall -Wextra -Werror -I$(W5_HOST)/include -I$(SKCMS_DIR) \
	        -Iuser/kits/picture -Iuser/kits/gfx -o $@ tools/test_picture.c $(PICTURE_KIT_SRCS) $(PICTURE_KIT_GFX) \
	        user/kits/gfx/picture_decode.c user/kits/gfx/exif.c user/kits/gfx/webp_decode.c \
	        user/kits/compress/gzip.c $@-o/*.o $(PICTURE_HOST_LIBS) -lc++ \
	        -framework ApplicationServices -framework ImageIO -framework CoreFoundation

# A frame turned, straightened and cut out of a picture (`docs/photos.md` V6).
$(HOSTDIR)/test_crop: tools/test_crop.c user/kits/picture/crop.c user/kits/picture/crop.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O2 -Iuser/kits/picture -o $@ \
	        tools/test_crop.c user/kits/picture/crop.c -lm

$(HOSTDIR)/test_crop_x86: tools/test_crop.c user/kits/picture/crop.c user/kits/picture/crop.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O2 -Iuser/kits/picture -o $@ \
	        tools/test_crop.c user/kits/picture/crop.c -lm

# **The 3D Kit's glTF binary reader** (`user/kits/3d/k3d_glb.c`, `docs/flight.md`
# F5d): the Cessna read whole - its parts, textures and movable surfaces -
# against counts an independent reading of the file gave, and a damaged copy.
$(HOSTDIR)/test_glb: tools/test_glb.c user/kits/3d/k3d_glb.c user/kits/3d/k3d_glb.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/3d -o $@ tools/test_glb.c user/kits/3d/k3d_glb.c -lm

$(HOSTDIR)/test_pack: tools/test_pack.c user/kits/gfx/pack.c user/kits/gfx/pack.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_pack.c user/kits/gfx/pack.c

# **`glob` and `fnmatch`** (`runtime/posix/glob.c`), held to this Mac's
# own, answer by answer, with a folder tree made for it.
#
$(HOSTDIR)/test_glob: tools/test_glob.c runtime/posix/glob.c runtime/posix/include/glob.h \
        runtime/posix/include/fnmatch.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -O2 -o $@ tools/test_glob.c

# **Addresses as text** (`runtime/posix/inet.c`): `inet_pton` for both
# families and `inet_ntop` for IPv6, held to this Mac's answer by answer
# (`testing.md` 18.797).
#
$(HOSTDIR)/test_inet: tools/test_inet.c runtime/posix/inet.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -O2 -o $@ tools/test_inet.c

# **gzip, read** (`user/kits/compress/gzip.c`): a stream Python wrote, every
# header flag, two members, a megabyte, every way of being cut short, checks
# that lie and a caller that says stop (`roadmap.md` 6zz g).
#
$(HOSTDIR)/test_gunzip: tools/test_gunzip.c user/kits/compress/gzip.c user/kits/compress/gzip.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 $(MINIZ_FLAGS) \
	        -Iuser/kits/compress -Iruntime/upstream/miniz -o $@ \
	        tools/test_gunzip.c user/kits/compress/gzip.c runtime/upstream/miniz/miniz.c

# **VNC's ZRLE tiles** (`user/kits/gfx/zrle.c`, `roadmap.md` remote 7c): a
# rectangle's tiles decoded back by a decoder written from RFC 6143 rather
# than from the encoder, in eight pixel formats, every subencoding reached.
#
# A zlib stream deflated in pieces and flushed whole - the lookahead too
# (`user/kits/compress/zsync.c`): what VNC's ZRLE stands on, and what lost
# the tail of a band of the M700's screen on 14 October 2026.
$(HOSTDIR)/test_zsync: tools/test_zsync.c user/kits/compress/zsync.c user/kits/compress/zsync.h \
                       user/kits/compress/gzip.c user/kits/compress/gzip.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/compress -Iruntime/upstream/miniz \
	        -DMINIZ_NO_STDIO -DMINIZ_NO_TIME -DMINIZ_NO_ARCHIVE_APIS -o $@ \
	        tools/test_zsync.c user/kits/compress/zsync.c user/kits/compress/gzip.c \
	        runtime/upstream/miniz/miniz.c

$(HOSTDIR)/test_zrle: tools/test_zrle.c user/kits/gfx/zrle.c user/kits/gfx/zrle.h user/kits/gfx/pack.c user/kits/gfx/pack.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_zrle.c user/kits/gfx/zrle.c user/kits/gfx/pack.c

$(HOSTDIR)/test_pack_x86: tools/test_pack.c user/kits/gfx/pack.c user/kits/gfx/pack.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_pack.c user/kits/gfx/pack.c

#
# **The DSP Kit and the audio server's graph** (`docs/mediagraph.md` G2,
# G3): every effect's lanes held to its scalar loop, and the graph's walk
# with no graph made held to today's machine bit for bit. Natively and
# through Rosetta, as `test_pack` is; `-ffp-contract=off` so the two
# compilers' fused multiply-adds do not decide the answer.
#
$(HOSTDIR)/test_dsp: tools/test_dsp.c $(DSP_SRCS) $(wildcard user/kits/dsp/*.h)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
	        -Iuser/kits/dsp -o $@ tools/test_dsp.c $(DSP_SRCS) -lm

$(HOSTDIR)/test_dsp_x86: tools/test_dsp.c $(DSP_SRCS) $(wildcard user/kits/dsp/*.h)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
	        -Iuser/kits/dsp -o $@ tools/test_dsp.c $(DSP_SRCS) -lm

AUDIOGRAPH_DEPS := tools/test_audiograph.c user/servers/audiograph.c \
                   user/servers/audiograph.h user/include/audioproto.h \
                   $(DSP_SRCS) $(wildcard user/kits/dsp/*.h)

$(HOSTDIR)/test_audiograph: $(AUDIOGRAPH_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
	        -Iuser -Iuser/include -Iuser/servers -o $@ \
	        tools/test_audiograph.c user/servers/audiograph.c $(DSP_SRCS) -lm

$(HOSTDIR)/test_audiograph_x86: $(AUDIOGRAPH_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
	        -Iuser -Iuser/include -Iuser/servers -o $@ \
	        tools/test_audiograph.c user/servers/audiograph.c $(DSP_SRCS) -lm

#
# **The blur** (`user/kits/gfx/blur.c`, Liquid Glass LG2): eight columns and
# four channels at a time held to a pixel at a time to the bit, and to the
# true average within one, natively (NEON) and through Rosetta (SSE2), with
# the screen's glass timed both ways (`testing.md` 18.873).
#
$(HOSTDIR)/test_blur: tools/test_blur.c user/kits/gfx/blur.c user/kits/gfx/blur.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_blur.c user/kits/gfx/blur.c -lm

$(HOSTDIR)/test_blur_x86: tools/test_blur.c user/kits/gfx/blur.c user/kits/gfx/blur.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_blur.c user/kits/gfx/blur.c -lm

#
# **The family's shared pieces and the Canvas Kit** (`docs/photoedit.md` P0
# and P1): blend modes, resampling, scopes, effects and the grade, each held
# to its scalar reference, and the Canvas Kit's core held to a whole-picture
# compositor and to undo, natively (NEON) and through Rosetta (SSE2), with
# `-ffp-contract=off` as `test_dsp` is. `test_canvas_nocopy` is the canvas's
# control: the kit built to write a shared tile without copying it.
#
PAINT_HOST_FLAGS := -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
                    -Iuser/kits/gfx -Iuser/kits/canvas
CANVAS_HOST_SRCS := user/kits/canvas/canvas_core.c user/kits/gfx/blendmode.c
CANVAS_HOST_DEPS := tools/test_canvas.c $(CANVAS_HOST_SRCS) user/kits/canvas/canvas_core.h \
                    user/kits/canvas/canvas.h user/kits/gfx/blendmode.h

$(HOSTDIR)/test_blendmode $(HOSTDIR)/test_blendmode_x86: tools/test_blendmode.c user/kits/gfx/blendmode.c user/kits/gfx/blendmode.h
$(HOSTDIR)/test_resample $(HOSTDIR)/test_resample_x86: tools/test_resample.c user/kits/gfx/resample.c user/kits/gfx/resample.h
$(HOSTDIR)/test_scopes $(HOSTDIR)/test_scopes_x86: tools/test_scopes.c user/kits/gfx/scopes.c user/kits/gfx/scopes.h \
                                                    user/kits/gfx/blendmode.c user/kits/gfx/blendmode.h
$(HOSTDIR)/test_effects $(HOSTDIR)/test_effects_x86: tools/test_effects.c user/kits/gfx/effects.c user/kits/gfx/effects.h
$(HOSTDIR)/test_develop $(HOSTDIR)/test_develop_x86: tools/test_develop.c user/kits/gfx/develop.c user/kits/gfx/develop.h \
                                                      user/kits/gfx/effects.c user/kits/gfx/effects.h
$(HOSTDIR)/test_grade $(HOSTDIR)/test_grade_x86: tools/test_grade.c user/kits/gfx/grade.c user/kits/gfx/grade.h

PAINT_P0_TESTS := blendmode resample scopes effects grade develop
$(addprefix $(HOSTDIR)/test_,$(PAINT_P0_TESTS)):
	@mkdir -p $(dir $@)
	$(HOST_CC) $(PAINT_HOST_FLAGS) -o $@ $(filter %.c,$^) -lm

$(addsuffix _x86,$(addprefix $(HOSTDIR)/test_,$(PAINT_P0_TESTS))):
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 $(PAINT_HOST_FLAGS) -o $@ $(filter %.c,$^) -lm

$(HOSTDIR)/test_canvas: $(CANVAS_HOST_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(PAINT_HOST_FLAGS) -o $@ tools/test_canvas.c $(CANVAS_HOST_SRCS) -lm

$(HOSTDIR)/test_canvas_x86: $(CANVAS_HOST_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 $(PAINT_HOST_FLAGS) -o $@ tools/test_canvas.c $(CANVAS_HOST_SRCS) -lm

$(HOSTDIR)/test_canvas_nocopy: $(CANVAS_HOST_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(PAINT_HOST_FLAGS) -DCANVAS_CONTROL_NOCOPY -o $@ tools/test_canvas.c $(CANVAS_HOST_SRCS) -lm

#
# **The Brush Kit's core** (`docs/photoedit.md` P7a): tips, a stroke's dabs
# along its curve, and strokes laid into the canvas's tiles, the lanes held
# to the blend's scalar reference both ways. `test_brush_shift` is its
# control: the lanes' dab a pixel to the right.
#
BRUSH_HOST_SRCS := tools/test_brush.c user/kits/brush/brush_core.c $(CANVAS_HOST_SRCS)
BRUSH_HOST_DEPS := $(BRUSH_HOST_SRCS) user/kits/brush/brush_core.h user/kits/canvas/canvas_core.h

$(HOSTDIR)/test_brush: $(BRUSH_HOST_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(PAINT_HOST_FLAGS) -Iuser/kits/brush -o $@ $(BRUSH_HOST_SRCS) -lm

$(HOSTDIR)/test_brush_x86: $(BRUSH_HOST_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 $(PAINT_HOST_FLAGS) -Iuser/kits/brush -o $@ $(BRUSH_HOST_SRCS) -lm

$(HOSTDIR)/test_brush_shift: $(BRUSH_HOST_DEPS)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(PAINT_HOST_FLAGS) -Iuser/kits/brush -DBRUSH_CONTROL_SHIFT -o $@ $(BRUSH_HOST_SRCS) -lm

#
# **The lens** (`user/kits/gfx/lens.c`, Liquid Glass LG3): every entry of the
# rim's table held to the ray traced another way - angles and `asin`, a
# rounded box's signed distance and its gradient - natively and through
# Rosetta (`testing.md` 18.874).
#
$(HOSTDIR)/test_lens: tools/test_lens.c user/kits/gfx/lens.c user/kits/gfx/lens.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_lens.c user/kits/gfx/lens.c -lm

$(HOSTDIR)/test_lens_x86: tools/test_lens.c user/kits/gfx/lens.c user/kits/gfx/lens.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_lens.c user/kits/gfx/lens.c -lm

#
# **The rasteriser** (`user/kits/gfx/raster.c`, the browser's SVG's since `roadmap.md`
# 6zz j5 and gfx's since Maps' M1): what a shape covers, and four pixels at a time held to one at a
# time, natively for NEON and through Rosetta for SSE2. `-ffp-contract=off`
# because the two have to be the same float operations to agree to the bit,
# and a fused multiply-add in one and not the other is not; GCC builds the
# guest with it off already, as it does for any ISO `-std`. And clang's own
# vectorisers off, because left on they turn the one-at-a-time reference into
# lanes by themselves, and the time printed compares vectors with vectors -
# the guest's GCC is not to be relied on to do the same, which is why the
# lanes are written out. Written vector types are not touched by the flags.
#
RASTER_TEST_FLAGS := -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
                     -fno-vectorize -fno-slp-vectorize -Iuser/kits/gfx

$(HOSTDIR)/test_raster: tools/test_raster.c user/kits/gfx/raster.c user/kits/gfx/raster.h
	@mkdir -p $(dir $@)
	$(HOST_CC) $(RASTER_TEST_FLAGS) -o $@ \
	        tools/test_raster.c user/kits/gfx/raster.c

#
# **Filling, and a glyph over a row** (`user/kits/gfx/rows.c`, `roadmap.md`
# 6zz h): four pixels at a time held to one, every coverage over every ink
# and ground, natively for NEON and through Rosetta for SSE2 - built as the
# rasteriser's test is, its vectorisers off so the scalar loop is one.
#
ROWS_TEST_FLAGS := -std=c11 -Wall -Wextra -Werror -O2 -fno-vectorize \
                   -fno-slp-vectorize -Iuser/kits/gfx

$(HOSTDIR)/test_rows: tools/test_rows.c user/kits/gfx/rows.c user/kits/gfx/rows.h user/kits/gfx/surface.h
	@mkdir -p $(dir $@)
	$(HOST_CC) $(ROWS_TEST_FLAGS) -o $@ tools/test_rows.c user/kits/gfx/rows.c

$(HOSTDIR)/test_rows_x86: tools/test_rows.c user/kits/gfx/rows.c user/kits/gfx/rows.h user/kits/gfx/surface.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 $(ROWS_TEST_FLAGS) -o $@ tools/test_rows.c user/kits/gfx/rows.c

# **gfx's paths** (`user/kits/gfx/path.c`, `docs/maps.md` M1): a polygon and
# a wide line on the rasteriser, held to areas worked out by hand.
$(HOSTDIR)/test_path: tools/test_path.c user/kits/gfx/path.c user/kits/gfx/path.h \
                      user/kits/gfx/outline.c user/kits/gfx/outline.h \
                      user/kits/gfx/gradient.c user/kits/gfx/gradient.h user/kits/gfx/matrix.h \
                      user/kits/gfx/raster.c user/kits/gfx/raster.h
	@mkdir -p $(dir $@)
	$(HOST_CC) $(RASTER_TEST_FLAGS) -o $@ tools/test_path.c user/kits/gfx/path.c \
	        user/kits/gfx/outline.c user/kits/gfx/gradient.c user/kits/gfx/raster.c

# **The SVG Kit** (`user/kits/svg/`): each feature held to areas and colours
# worked out by hand, the limits, files cut short and damaged, and every SVG
# in `assets/` drawn at 16, 32, 64 and 256.
SVG_TEST_FLAGS := -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=undefined \
                  -fno-sanitize-recover=all -Iuser -Iuser/kits/gfx
SVG_TEST_SRCS := user/kits/svg/svg_values.c user/kits/svg/svg_core.c \
                 user/kits/svg/svg_draw.c user/kits/xml/xml.c \
                 user/kits/gfx/raster.c user/kits/gfx/path.c user/kits/gfx/gradient.c \
                 user/kits/gfx/outline.c user/kits/gfx/draw.c user/kits/gfx/rows.c \
                 user/kits/gfx/shadow.c

$(HOSTDIR)/svgkit/%.o: %.c $(wildcard user/kits/svg/*.h user/kits/gfx/*.h) user/kits/xml/xml.h
	@mkdir -p $(dir $@)
	$(HOST_CC) $(SVG_TEST_FLAGS) -I$(EXPAT)/lib -Dmalloc=kit_malloc -Dcalloc=kit_calloc \
	        -Drealloc=kit_realloc -Dfree=kit_free -c -o $@ $<

$(HOSTDIR)/test_svg: tools/test_svg.c $(patsubst %.c,$(HOSTDIR)/svgkit/%.o,$(SVG_TEST_SRCS)) \
                     $(patsubst $(EXPAT)/lib/%.c,$(HOSTDIR)/expat/%.o,$(EXPAT_SRCS))
	@mkdir -p $(dir $@)
	$(HOST_CC) $(SVG_TEST_FLAGS) -o $@ $^ -lm

# **Maps' made-up region** (`tools/mapcity.py`, `docs/maps.md` M2): Port
# Alder as a PMTiles archive of vector tiles, the same bytes every time.
$(HOSTDIR)/port-alder.pmtiles: tools/mapcity.py
	@mkdir -p $(dir $@)
	python3 tools/mapcity.py $@ >/dev/null

# **The Map Kit's reading** (`user/kits/map/pmtiles.c`, `mvt.c`): an archive
# opened and a tile decoded, held to the specification and to Port Alder;
# and Web Mercator and a terrarium tile's heights (`mercator.c`,
# `elevation.c`, `docs/flight.md` F2), held to places worked out by hand.
MAP_PURE := user/kits/map/pmtiles.c user/kits/map/mvt.c user/kits/map/mapdraw.c \
            user/kits/map/mercator.c user/kits/map/elevation.c

$(HOSTDIR)/test_map: tools/test_map.c $(MAP_PURE) $(wildcard user/kits/map/*.h) \
                     user/kits/compress/gzip.c user/kits/compress/gzip.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -D_DEFAULT_SOURCE $(MINIZ_FLAGS) \
	        -Iuser -Iuser/kits/map -Iuser/kits/compress -Iuser/kits/gfx -Iruntime/upstream/miniz -o $@ \
	        tools/test_map.c $(MAP_PURE) user/kits/compress/gzip.c runtime/upstream/miniz/miniz.c \
	        user/kits/gfx/path.c user/kits/gfx/gradient.c user/kits/gfx/raster.c

# **The Mail Kit's reading** (`user/kits/mail/mime.c`, `docs/mail.md` M1):
# messages written in the test, each answer held to the byte. The charset
# tables are libparserutils', read as they ship.
MAIL_PURE := user/kits/mail/mime.c user/kits/mail/mailbuild.c user/kits/mail/charset.c user/kits/compress/base64_core.c
PARSERUTILS_TABLES := runtime/upstream/netsurf/libparserutils/src/charset/codecs
$(HOSTDIR)/test_mail: tools/test_mail.c $(MAIL_PURE) user/kits/mail/mime.h \
                      user/kits/compress/base64_core.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser -Iuser/kits/mail \
	        -I$(PARSERUTILS_TABLES) -o $@ tools/test_mail.c $(MAIL_PURE)

# **The share list over IPC$'s srvsvc pipe** (`user/servers/smbrpc.c`,
# `docs/sharing.md` N12d): DCE/RPC's bind and three srvsvc operations,
# answered from bytes the test writes.
$(HOSTDIR)/test_smbrpc: tools/test_smbrpc.c user/servers/smbrpc.c user/servers/smbrpc.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/servers -o $@ \
	        tools/test_smbrpc.c user/servers/smbrpc.c

# **Broken files and packets** (`docs/security.md` X3): what reads something
# from outside, given it damaged, with undefined operations checked and its
# memory ending at pages nobody may touch (`tools/broken/memory.h`).
BROKEN_TESTS := $(addprefix $(HOSTDIR)/broken/tests/test_, usbdecode uvcdecode uacdecode mididecode \
                btdecode bthid l2cap btle storagedecode ieee80211 station iwx dnsmsg netprobe smbrpc \
                icy irc ssh vt zrle gunzip mail svg glb map elfimage keyfile edid smbiosdecode exif)
BROKEN_SRCS := tools/broken/readers.c tools/broken/worlds.c tools/broken/networld.c user/servers/kfs.c user/kits/tls/tls_core.c \
               user/kits/tls/tls_cert.c user/kits/pdf/pdftok.c user/kits/gfx/docfont.c user/kits/gfx/docglyph.c \
               user/kits/gfx/rows.c hal/pc/smbios_decode.c user/init/elfimage.c \
               $(addprefix user/drivers/, net/iwx_decode.c usb/btusb_decode.c usb/midi_decode.c \
                 usb/storage_decode.c usb/uac_decode.c usb/usb_decode.c usb/uvc_decode.c) \
               $(addprefix $(BT_DIR)/, classic.c l2cap.c bthid.c sdp.c le.c smp.c hogp.c smp_crypto.c \
                 hci_decode.c gap_decode.c) \
               $(addprefix user/servers/, dnsmsg.c exfat_decode.c fat_decode.c hfsplus_decode.c \
                 keyfile.c netprobe.c fwrules.c smbrpc.c wifi/ieee80211.c wifi/station.c wifi/eapol.c) \
               $(addprefix user/kits/, 3d/k3d_glb.c compress/gzip.c display/edid.c ftp/ftp.c gfx/exif.c \
                 gfx/pack.c gfx/picture_decode.c gfx/webp_decode.c gfx/zrle.c irc/irc.c \
                 network/httpc.c network/icy.c partition/partition.c ssh/ssh.c ssh/ssh_conn.c vt/vt.c wireguard/wireguard.c \
                 crypto/crypto.c crypto/ed25519.c crypto/blake2s.c crypto/md4.c crypto/cmac.c \
                 crypto/ccm.c) \
               $(MAIL_PURE) $(MAP_PURE) $(SVG_TEST_SRCS) \
               runtime/upstream/stb/stb_impl.c runtime/upstream/miniz/miniz.c
BROKEN_VENDORED := $(BEARSSL_SRCS) $(LUA_HOST_SRCS) $(EXPAT_SRCS) $(WEBP_DEC_SRCS)
BROKEN_FLAGS := -std=c11 -O1 -g -fno-omit-frame-pointer -D_DARWIN_C_SOURCE -D_DEFAULT_SOURCE $(MINIZ_FLAGS) \
                -include tools/broken/memory.h -Ihal -Iuser -Iuser/include \
                $(addprefix -Iuser/kits/, gfx compress map 3d mail network irc) -Iuser/servers -Iuser/drivers \
                -Iuser/drivers/net -Iruntime/upstream/miniz -Iruntime/upstream/stb -Iruntime/upstream/bearssl/src \
                -I$(PARSERUTILS_TABLES) $(BEARSSL_IFLAGS) -I$(WEBP_DIR)/src
BROKEN_UB := -fsanitize=undefined -fno-sanitize-recover=all
BROKEN_OBJS := $(patsubst %.c,$(HOSTDIR)/broken/obj/%.o,$(sort $(BROKEN_SRCS)))
BROKEN_VENDORED_OBJS := $(patsubst %.c,$(HOSTDIR)/broken/obj/%.o,$(sort $(BROKEN_VENDORED)))

# These four reach the system, through `tools/broken/host/kosmos.h`.
$(addprefix $(HOSTDIR)/broken/obj/,tools/broken/worlds.o user/kits/tls/tls_core.o user/kits/pdf/pdftok.o \
    user/kits/gfx/docfont.o): BROKEN_WORLD := -Itools/broken/host -I$(HOSTDIR) -Ilua/upstream
$(HOSTDIR)/broken/obj/user/kits/tls/tls_core.o: $(HOSTDIR)/tls_anchors.c
# Lua's own memory is the Mac's: what it holds goes back when it collects.
# `stb_truetype.h`, inside it, moves a byte's top bit into a sign.
$(HOSTDIR)/broken/obj/user/kits/gfx/docglyph.o: BROKEN_UB += -fno-sanitize=shift,signed-integer-overflow,pointer-overflow,float-cast-overflow
$(patsubst %.c,$(HOSTDIR)/broken/obj/%.o,$(LUA_HOST_SRCS)): BROKEN_WORLD := -DKOSMOS_BROKEN_MEMORY_H -Ilua/upstream

$(BROKEN_OBJS): $(HOSTDIR)/broken/obj/%.o: %.c tools/broken/memory.h tools/broken/broken.h
	@mkdir -p $(dir $@)
	$(HOST_CC) $(BROKEN_WORLD) $(BROKEN_FLAGS) $(BROKEN_UB) -w -MMD -MP -c -o $@ $<

$(BROKEN_VENDORED_OBJS): $(HOSTDIR)/broken/obj/%.o: %.c tools/broken/memory.h
	@mkdir -p $(dir $@)
	$(HOST_CC) $(BROKEN_WORLD) $(BROKEN_FLAGS) $(BEARSSL_CFLAGS) $(EXPAT_CFLAGS) $(WEBP_CFLAGS) -w -c -o $@ $<

-include $(BROKEN_OBJS:.o=.d)

$(HOSTDIR)/test_broken: tools/test_broken.c tools/broken/broken.h $(BROKEN_OBJS) $(BROKEN_VENDORED_OBJS)
	$(HOST_CC) -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -O2 -g $(BROKEN_UB) -o $@ \
	        tools/test_broken.c $(BROKEN_OBJS) $(BROKEN_VENDORED_OBJS) -lm

# Its good inputs, from the readers' own tests built to keep what they read.
$(HOSTDIR)/broken/inputs.stamp: tools/broken/inputs.py tools/broken/keep.c tools/broken/keepcc \
                                $(patsubst $(HOSTDIR)/broken/tests/%,tools/%.c,$(BROKEN_TESTS)) \
                                $(HOSTDIR)/port-alder.pmtiles $(HOSTDIR)/pictures/manifest.txt $(HOSTDIR)/test_exif \
                                $(HOSTDIR)/test_broken
	@mkdir -p $(HOSTDIR)/broken/tests
	rm -f $(BROKEN_TESTS)
	$(MAKE) --no-print-directory HOSTDIR=$(HOSTDIR)/broken/tests HOST_CC=$(CURDIR)/tools/broken/keepcc $(BROKEN_TESTS)
	python3 tools/broken/inputs.py $(HOSTDIR)/broken/inputs $(HOSTDIR)/broken/tests $(HOSTDIR) \
	        $(HOSTDIR)/port-alder.pmtiles $(HOSTDIR)/test_broken
	@touch $@

# Every reader for BROKEN_SECONDS each, ten at a time. `make broken
# BROKEN_SECONDS=600 BROKEN_SEED=7` is the long one, before a release.
BROKEN_SECONDS ?= 8
BROKEN_SEED ?= 1
.PHONY: broken
broken: $(HOSTDIR)/test_broken $(HOSTDIR)/broken/inputs.stamp
	$(HOSTDIR)/test_broken $(HOSTDIR)/broken/inputs tools/broken/kept $(BROKEN_SECONDS) $(BROKEN_SEED)

# **A name inside an SMB share** (`user/servers/smbpath.c`, `docs/sharing.md`
# N12b): smbd's refusal of a climb, which Samba's client never sends.
$(HOSTDIR)/test_smbpath: tools/test_smbpath.c user/servers/smbpath.c user/servers/smbpath.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/servers -o $@ \
	        tools/test_smbpath.c user/servers/smbpath.c

# **The disk server's doors** (`user/servers/diskdoor.c`, `docs/maps.md`
# M6d): the map's cache door held to what it may reach and what not.
$(HOSTDIR)/test_diskdoor: tools/test_diskdoor.c user/servers/diskdoor.c user/servers/diskdoor.h \
                          user/include/diskproto.h $(HOSTDIR)/kfs.o
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -Iuser/servers -o $@ \
	        tools/test_diskdoor.c user/servers/diskdoor.c $(HOSTDIR)/kfs.o

# What a badged capability to the disk reaches (`docs/confine.md` C2).
$(HOSTDIR)/test_narrowing: tools/test_narrowing.c user/servers/narrowing.c user/servers/narrowing.h \
                           user/servers/diskdoor.c user/servers/diskdoor.h user/include/diskproto.h \
                           $(HOSTDIR)/kfs.o
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -Iuser/servers -o $@ \
	        tools/test_narrowing.c user/servers/narrowing.c user/servers/diskdoor.c $(HOSTDIR)/kfs.o

# What a person allowed each application (`docs/security.md` D7).
$(HOSTDIR)/test_permits: tools/test_permits.c user/servers/permits.c user/servers/permits.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -fsanitize=undefined -Iuser/servers -o $@ \
	        tools/test_permits.c user/servers/permits.c

# **Folders that tell** (`user/servers/folderwatch.c`, `docs/pulses.md` P4):
# which watcher a change tells, moved and taken back by its owner.
$(HOSTDIR)/test_folderwatch: tools/test_folderwatch.c user/servers/folderwatch.c \
                             user/servers/folderwatch.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/servers -o $@ \
	        tools/test_folderwatch.c user/servers/folderwatch.c

# **Locks on a file's bytes** (`user/servers/filelock.c`).
$(HOSTDIR)/test_filelock: tools/test_filelock.c user/servers/filelock.c user/servers/filelock.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/servers -o $@ \
	        tools/test_filelock.c user/servers/filelock.c

# The names inside a radio station's sound.
$(HOSTDIR)/test_icy: tools/test_icy.c user/kits/network/icy.c user/kits/network/icy.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -fsanitize=undefined -fsanitize-trap=undefined \
	        -Iuser/kits/network -o $@ tools/test_icy.c user/kits/network/icy.c

# **HTTP from C** (`user/kits/network/httpc.c`, `docs/maps.md` M6c): the
# client held to replies written in the test, in pieces of every size.
$(HOSTDIR)/test_httpc: tools/test_httpc.c user/kits/network/httpc.c user/kits/network/httpc.h \
                       user/kits/compress/gzip.c user/kits/compress/gzip.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -D_DEFAULT_SOURCE $(MINIZ_FLAGS) \
	        -Iuser -Iuser/kits/network -Iuser/kits/compress -Iruntime/upstream/miniz -o $@ \
	        tools/test_httpc.c user/kits/network/httpc.c user/kits/compress/gzip.c \
	        runtime/upstream/miniz/miniz.c

$(HOSTDIR)/test_raster_x86: tools/test_raster.c user/kits/gfx/raster.c user/kits/gfx/raster.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 $(RASTER_TEST_FLAGS) -o $@ \
	        tools/test_raster.c user/kits/gfx/raster.c

# The LLM Kit's core against llama.cpp's own answers (`docs/xavier.md`
# X1). The answers are in the tree; llama.cpp is needed only to write them
# again, by `make llm-reference`, from a llama.cpp built in build/downloads.
LLM_KIT_SRCS := user/kits/llm/llm_core.c user/kits/llm/llm_dot.c user/kits/llm/llm_dot_avx2.c

# **No fused multiply-add in the kit's host builds.** Clang on this Mac's
# ARM fuses `a * b + c` into one instruction rounded once, where the guest's
# GCC in ISO C mode and an x86 without FMA round twice. The difference is
# an ulp now and then, and once in a long answer it changes which word is
# likeliest: Xavier's box answered like the x86 kit to the byte and unlike
# this Mac's for its last hundred bytes, one gate in a few (`testing.md`
# 18.984). Every build of the kit is to give the same answer to the bit.
LLM_HOST_FLAGS := -ffp-contract=off

# The LLM Kit's GPU kernels as C (`docs/xavier.md` X7): `user/lib/llmgpu.lua`
# compiled by `kc.lua` with the host's Lua, for the server, which runs none.
$(LLMGPU_HEADER): tools/llmgpu_header.lua user/lib/llmgpu.lua user/lib/kc.lua user/lib/eu.lua $(HOSTDIR)/lua
	@mkdir -p $(dir $@)
	$(HOSTDIR)/lua tools/llmgpu_header.lua $@

$(HOSTDIR)/test_llm: tools/test_llm.c $(LLM_KIT_SRCS) user/kits/llm/llm_core.h user/kits/llm/llm_dot.h \
                     user/kits/llm/llm_gpu.c user/kits/llm/llm_gpu.h $(LLMGPU_HEADER) tools/eu_emu.c tools/eu_emu.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 $(LLM_HOST_FLAGS) -DLLM_TRACE -Iuser/kits/llm -I$(dir $(LLMGPU_HEADER)) -Itools -o $@ \
	        tools/test_llm.c $(LLM_KIT_SRCS) user/kits/llm/llm_gpu.c tools/eu_emu.c -lm

# The kit's own answer to a prompt, which `tools/run_llm.py` holds the LLM
# server inside Kosmos to, byte for byte (`docs/xavier.md` X3).
$(HOSTDIR)/llm_answer: tools/llm_answer.c $(LLM_KIT_SRCS) user/kits/llm/llm_core.h user/kits/llm/llm_dot.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 $(LLM_HOST_FLAGS) -Iuser/kits/llm -o $@ \
	        tools/llm_answer.c $(LLM_KIT_SRCS) -lm

# The kit's vector dot products against its scalar ones, to the bit:
# natively (NEON) and as x86-64 under Rosetta (SSE2), as `test_yuv` is.
$(HOSTDIR)/test_llmdot: tools/test_llmdot.c $(LLM_KIT_SRCS) user/kits/llm/llm_core.h user/kits/llm/llm_dot.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 $(LLM_HOST_FLAGS) -Iuser/kits/llm -o $@ \
	        tools/test_llmdot.c $(LLM_KIT_SRCS) -lm

# The kit's own answer again, on an x86 under Rosetta, which
# `tools/test_llmsame.py` holds this Mac's to (`testing.md` 18.984).
$(HOSTDIR)/llm_answer_x86: tools/llm_answer.c $(LLM_KIT_SRCS) user/kits/llm/llm_core.h user/kits/llm/llm_dot.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 $(LLM_HOST_FLAGS) -Iuser/kits/llm -o $@ \
	        tools/llm_answer.c $(LLM_KIT_SRCS) -lm

$(HOSTDIR)/test_llmdot_x86: tools/test_llmdot.c $(LLM_KIT_SRCS) user/kits/llm/llm_core.h user/kits/llm/llm_dot.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 $(LLM_HOST_FLAGS) -Iuser/kits/llm -o $@ \
	        tools/test_llmdot.c $(LLM_KIT_SRCS) -lm

# **The LLM Kit's operations on Vulkan** (Xavier X12, V2 and V3): llama.cpp's
# shaders, fetched at the commit `tools/upstream.py` names, compiled to SPIR-V
# by `tools/vkshaders.py`, and each operation held on this Mac's lavapipe -
# Homebrew's Mesa - against the arithmetic done in double precision.
LLMVK_GOT := build/upstream/ggml-vulkan.got
LLMVK_HEADER := build/llmvk/llmvk_shaders.h
LVP_LIB := /opt/homebrew/lib

$(LLMVK_GOT): tools/upstream.py
	python3 tools/upstream.py fetch ggml-vulkan
	@touch $@

$(LLMVK_HEADER): tools/vkshaders.py $(LLMVK_GOT) $(wildcard user/kits/llm/shaders/*.comp)
	@mkdir -p $(dir $@)
	python3 tools/vkshaders.py build/upstream/ggml-vulkan/ggml/src/ggml-vulkan/vulkan-shaders $@

$(HOSTDIR)/test_llmvk: tools/test_llmvk.c user/kits/llm/llm_vk.c user/kits/llm/llm_vk.h user/kits/llm/llm_core.h user/kits/vulkan/kvk.c user/kits/vulkan/kvk.h $(LLMVK_HEADER) $(LLM_KIT_SRCS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -DLLM_UNROUNDED -pthread $(LLM_HOST_FLAGS) -Iuser -Iuser/kits/llm -I$(dir $(LLMVK_HEADER)) \
	        -isystem build/mesa/tree/include -o $@ tools/test_llmvk.c user/kits/llm/llm_vk.c \
	        user/kits/vulkan/kvk.c $(LLM_KIT_SRCS) -L$(LVP_LIB) -lvulkan_lvp -Wl,-rpath,$(LVP_LIB) -lm

.PHONY: host-llmvk-check
host-llmvk-check: $(HOSTDIR)/test_llmvk
	$(HOSTDIR)/test_llmvk
	$(HOSTDIR)/test_llmvk --control > $(HOSTDIR)/test_llmvk.control.txt || \
	        { cat $(HOSTDIR)/test_llmvk.control.txt; echo "FAIL: a product read as another type still held"; exit 1; }
	@echo "PASS: every operation held, and every one broke in the control, as it must"
	for f in tiny-phi2.F16 tiny-phi2.Q4_0; do \
	        $(HOSTDIR)/test_llmvk --model build/models/$$f.gguf || exit 1; \
	        $(HOSTDIR)/test_llmvk --batch --model build/models/$$f.gguf || exit 1; \
	        $(HOSTDIR)/test_llmvk --batch 9 --model build/models/$$f.gguf || exit 1; \
	        $(HOSTDIR)/test_llmvk --batch --model build/models/$$f.gguf --control > $(HOSTDIR)/test_llmvk.control.txt || \
	                { cat $(HOSTDIR)/test_llmvk.control.txt; echo "FAIL: $$f held in a batch with a token dropped"; exit 1; }; \
	        $(HOSTDIR)/test_llmvk --model build/models/$$f.gguf --control > $(HOSTDIR)/test_llmvk.control.txt || \
	                { cat $(HOSTDIR)/test_llmvk.control.txt; echo "FAIL: $$f held with a token dropped"; exit 1; }; \
	done
	@# Qwen is 0.4 and 1 GB and kept only where it is wanted: without it
	@# these say so and the tiny phi-2's checks above are the suite.
	if [ -f build/models/qwen2.5-0.5b-instruct-q4_0.gguf ]; then \
	    $(HOSTDIR)/test_llmvk --model build/models/qwen2.5-0.5b-instruct-q4_0.gguf --whole && \
	    $(HOSTDIR)/test_llmvk --batch --model build/models/qwen2.5-0.5b-instruct-q4_0.gguf --whole && \
	    $(HOSTDIR)/test_llmvk --batch 10 --model build/models/qwen2.5-0.5b-instruct-q4_0.gguf --whole || exit 1; \
	    $(HOSTDIR)/test_llmvk --model build/models/qwen2.5-0.5b-instruct-q4_0.gguf --whole --control > $(HOSTDIR)/test_llmvk.control.txt || \
	            { cat $(HOSTDIR)/test_llmvk.control.txt; echo "FAIL: Qwen's answer held with a token dropped"; exit 1; }; \
	    $(HOSTDIR)/test_llmvk --batch --model build/models/qwen2.5-0.5b-instruct-q4_0.gguf --whole --rounded > $(HOSTDIR)/test_llmvk.control.txt || \
	            { cat $(HOSTDIR)/test_llmvk.control.txt; echo "FAIL: Qwen's answer held to the rounded pass"; exit 1; }; \
	else echo "SKIP: no build/models/qwen2.5-0.5b-instruct-q4_0.gguf"; fi
	if [ -f build/models/qwen2.5-1.5b-instruct-q4_0.gguf ]; then \
	    $(HOSTDIR)/test_llmvk --batch --model build/models/qwen2.5-1.5b-instruct-q4_0.gguf --whole || exit 1; \
	else echo "SKIP: no build/models/qwen2.5-1.5b-instruct-q4_0.gguf"; fi
	@echo "PASS: a token on the GPU, every step - the models' answers the processor's, and every control broke"

LLAMA_CPP := build/downloads/llama.cpp-b12205

# **The LLM Kit held to llama.cpp on the real models** (Xavier X1, 18.736):
# phi-2 as Q8_0 and Q4_0, Qwen2.5 0.5B, the second architecture, 1.5B,
# whose output matrix is Q6_K, and 3B (22 November 2026) -
# RMSNorm, grouped-query attention, SwiGLU, Qwen2's split and ChatML. A
# skip that says so where `build/models/` has no model. Two minutes of the
# host suite's four, so a suite of its own, run beside it (9 November 2026).
#
# **One model a suite, side by side** (23 November 2026, `testing.md`
# 18.1007): the five one after another were 335 s of one core, the gate's
# longest suite at 624 s under its load, and the end of every whole gate.
# `host-llm-model LLM_MODEL=...` is one; the gate runs the five as
# `host-llm-1` to `-5`, and `gate-images` builds `test_llm` first, so no
# two of them build it at once.
LLM_HOST_MODELS := phi-2.Q8_0 phi-2.Q4_0 qwen2.5-0.5b-instruct-q4_0 \
                   qwen2.5-1.5b-instruct-q4_0 qwen2.5-3b-instruct-q4_0
.PHONY: host-llm-check host-llm-model
host-llm-check: $(HOSTDIR)/test_llm
	for m in $(LLM_HOST_MODELS); do \
	    $(HOSTDIR)/test_llm build/models/$$m.gguf tools/llm_reference_$$m.txt || exit 1; \
	done
host-llm-model: $(HOSTDIR)/test_llm
	$(HOSTDIR)/test_llm build/models/$(LLM_MODEL).gguf tools/llm_reference_$(LLM_MODEL).txt

.PHONY: llm-reference
llm-reference:
	@mkdir -p $(HOSTDIR)
	c++ -std=c++17 -O2 -I$(LLAMA_CPP)/include -I$(LLAMA_CPP)/ggml/include \
	    tools/llm_reference.cpp -L$(LLAMA_CPP)/build-cpu/bin -lllama -lggml -lggml-base \
	    -Wl,-rpath,$(CURDIR)/$(LLAMA_CPP)/build-cpu/bin -o $(HOSTDIR)/llm_reference
	for q in Q8_0 Q4_0; do \
	    $(HOSTDIR)/llm_reference build/models/phi-2.$$q.gguf 2>/dev/null \
	        | sed 's#build/models/##' > tools/llm_reference_phi-2.$$q.txt || exit 1; \
	done
	for q in Q8_0 Q4_0 F16; do \
	    $(HOSTDIR)/llm_reference build/models/tiny-phi2.$$q.gguf 2>/dev/null \
	        | sed 's#build/models/##' > tools/llm_reference_tiny-phi2.$$q.txt || exit 1; \
	done
	$(HOSTDIR)/llm_reference build/models/qwen2.5-0.5b-instruct-q4_0.gguf 2>/dev/null \
	    | sed 's#build/models/##' > tools/llm_reference_qwen2.5-0.5b-instruct-q4_0.txt
	$(HOSTDIR)/llm_reference build/models/qwen2.5-1.5b-instruct-q4_0.gguf 2>/dev/null \
	    | sed 's#build/models/##' > tools/llm_reference_qwen2.5-1.5b-instruct-q4_0.txt
	$(HOSTDIR)/llm_reference build/models/qwen2.5-3b-instruct-q4_0.gguf 2>/dev/null \
	    | sed 's#build/models/##' > tools/llm_reference_qwen2.5-3b-instruct-q4_0.txt

# The tiny phi-2 the guest suite and the host check use (`tools/llm_tiny.py`):
# its tokenizer is copied from the real phi-2, so that is needed to make it.
.PHONY: llm-tiny
llm-tiny:
	build/venv-gguf/bin/python -I tools/llm_tiny.py build/models/phi-2.Q4_0.gguf build/models

# The resampler `sys.pcm` and the Playback Kit share (`docs/playback.md`),
# held to the loop as it was before it moved, and to its own terms.
$(HOSTDIR)/test_pcmconvert: tools/test_pcmconvert.c user/include/pcmconvert.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/include -o $@ \
	        tools/test_pcmconvert.c -lm

$(HOSTDIR)/test_yuv: tools/test_yuv.c user/kits/gfx/yuv.c user/kits/gfx/yuv.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_yuv.c user/kits/gfx/yuv.c -lm

# The 3D Kit (`roadmap.md` 4l, Cafesa3D): every shape wound outwards and
# counted, and the rasteriser on scenes small enough to reason about.
#
K3D_CORE := user/kits/3d/k3d_mesh.c user/kits/3d/k3d_raster.c user/kits/3d/k3d_texture.c \
            user/kits/3d/k3d_formats.c

$(HOSTDIR)/test_k3d: tools/test_k3d.c $(K3D_CORE) user/kits/3d/k3d.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_k3d.c $(K3D_CORE) -lm

# Its terrain (`k3d_terrain.c`, `docs/flight.md` F4a): the frame, the
# chunks chosen for an eye, and a chunk's mesh on a known plane and hill.
$(HOSTDIR)/test_terrain: tools/test_terrain.c user/kits/3d/k3d_terrain.c user/kits/3d/k3d_terrain.h \
                         user/kits/3d/k3d_island.c user/kits/3d/k3d_island.h \
                         user/kits/map/mercator.c user/kits/map/mercator.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -D_DEFAULT_SOURCE -Iuser -Iuser/kits/map \
	        -Iuser/kits/3d -o $@ tools/test_terrain.c user/kits/3d/k3d_terrain.c \
	        user/kits/3d/k3d_island.c user/kits/map/mercator.c -lm

# Its footprints made solid (`k3d_extrude.c`, `docs/flight.md` F6, B2):
# roofs' areas and windings, walls facing out, refusals appending nothing.
$(HOSTDIR)/test_extrude: tools/test_extrude.c user/kits/3d/k3d_extrude.c user/kits/3d/k3d_extrude.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -D_DEFAULT_SOURCE -Iuser/kits/3d \
	        -o $@ tools/test_extrude.c user/kits/3d/k3d_extrude.c -lm

# Its FBX reader (`tools/test_fbx.c`): Blender's, Maya's and 3ds Max's own
# files, each against the OBJ its program exported of the same scene, and
# damaged copies refused. ufbx is an object of its own, being a megabyte of
# C that does not change when the test does.
$(HOSTDIR)/ufbx.o: runtime/upstream/ufbx/ufbx.c runtime/upstream/ufbx/ufbx.h \
                   user/kits/3d/k3d_ufbx.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -w -O1 $(UFBX_CONFIG) -c -o $@ $<

$(HOSTDIR)/test_fbx: tools/test_fbx.c user/kits/3d/k3d_fbx.c user/kits/3d/k3d_formats.c \
                     user/kits/3d/k3d.h user/kits/3d/k3d_ufbx.h $(HOSTDIR)/ufbx.o
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 $(UFBX_CONFIG) -o $@ \
	        tools/test_fbx.c user/kits/3d/k3d_fbx.c user/kits/3d/k3d_formats.c \
	        $(HOSTDIR)/ufbx.o -lm

# Its ray tracer: shapes against their triangles, the four-wide hierarchy
# against every triangle, light against the arithmetic, and four threads
# against one, bit for bit (`tools/test_trace.c`).
$(HOSTDIR)/test_trace: tools/test_trace.c $(K3D_CORE) user/kits/3d/k3d_trace.c user/kits/3d/k3d_trace.h user/kits/3d/k3d.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_trace.c $(K3D_CORE) user/kits/3d/k3d_trace.c -lm -lpthread

# And the scene laid out for the GPU's tracer (cafesa3d-gpu.md R4): sixty
# objects, the trees threaded, twenty thousand rays walked by skips meeting
# what the processor's tracer meets (`tools/test_k3d_gpu.c`).
$(HOSTDIR)/test_k3d_gpu: tools/test_k3d_gpu.c $(K3D_CORE) user/kits/3d/k3d_trace.c user/kits/3d/k3d_trace.h \
                         user/kits/3d/k3d_gpu.c user/kits/3d/k3d_gpu.h user/kits/3d/k3d.h \
                         tools/eu_emu.c tools/eu_emu.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Itools -o $@ \
	        tools/test_k3d_gpu.c $(K3D_CORE) user/kits/3d/k3d_trace.c user/kits/3d/k3d_gpu.c tools/eu_emu.c \
	        -lm -lpthread

# The Playback Kit's core (`docs/playback.md`, step 2): WAV and MP3
# through the input ring into a stream's ring, held to the decoders' own
# output converted whole, and a seek; the MP3 from
# `tools/mp3_conformance.txt`. AAC was a third until M6d.
$(HOSTDIR)/test_playback: tools/test_playback.c user/kits/playback/playback_core.c \
                          user/kits/playback/playback_core.h user/kits/mp3/minimp3.c \
                          user/include/pcmconvert.h user/include/audioring.h \
                          user/include/audioproto.h
	@mkdir -p $(dir $@)
	python3 tools/fetch_conformance.py mp3
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 \
	        -Iuser/include -Iruntime/upstream/minimp3 -o $@ tools/test_playback.c \
	        user/kits/playback/playback_core.c user/kits/mp3/minimp3.c

#
# Broken-down time, `runtime/libc/time.c`, against the Mac's own libc
# (`tools/test_time.c`). Compiled with its functions renamed, so the two
# are in one program and every answer is compared with the host's.
#
$(HOSTDIR)/test_time: tools/test_time.c runtime/libc/time.c runtime/include/time.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -c -o $@-libc.o \
	        -Dgmtime=k_gmtime -Dlocaltime=k_localtime -Dmktime=k_mktime \
	        -Dstrftime=k_strftime runtime/libc/time.c
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_time.c $@-libc.o

#
# The same test built for x86-64, so the SSE2 path is held on this Mac as
# well as the NEON one: Rosetta runs it (`tools/test_yuv.c`).
#
$(HOSTDIR)/test_yuv_x86: tools/test_yuv.c user/kits/gfx/yuv.c user/kits/gfx/yuv.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -arch x86_64 -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_yuv.c user/kits/gfx/yuv.c -lm

#
# The Record Kit's core on this Mac (`tools/test_record.c`), with the two
# vendored halves beside it: `minih264e` and `minimp4` compiled on their own
# terms, `-w`, as they are in the guest, and the core and the test with every
# warning. `x86-record` reads what the app records with the Media Kit.
#
RECORD_HOST := -Iruntime/upstream/minih264 -Iruntime/upstream/minimp4

$(HOSTDIR)/record_h264.o: user/kits/record/record_h264.c \
                          user/kits/record/record_config.h \
                          runtime/upstream/minih264/minih264e.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -w -O2 $(RECORD_HOST) -c $< -o $@

$(HOSTDIR)/record_mp4.o: user/kits/record/record_mp4.c \
                         user/kits/record/record_config.h \
                         runtime/upstream/minimp4/minimp4.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -w -O2 $(RECORD_HOST) -c $< -o $@

$(HOSTDIR)/test_record: tools/test_record.c user/kits/record/record_core.c \
                        user/kits/record/record_core.h \
                        user/kits/record/record_config.h \
                        user/kits/gfx/yuv.c user/kits/gfx/yuv.h \
                        $(HOSTDIR)/record_h264.o $(HOSTDIR)/record_mp4.o
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -fno-common \
	        -fno-strict-aliasing -O2 $(RECORD_HOST) -Iruntime/upstream/stb \
	        -o $@ tools/test_record.c user/kits/record/record_core.c \
	        user/kits/gfx/yuv.c $(HOSTDIR)/record_h264.o \
	        $(HOSTDIR)/record_mp4.o -lm

# The primitives and the scene, with no Lua (Astra's D3b-1): drawn and
# composed on this Mac, as the window server will.
DRAW_HOST_SOURCES = user/kits/gfx/draw.c user/kits/gfx/scene_core.c \
                    user/kits/gfx/rows.c user/kits/gfx/shadow.c user/kits/gfx/lens.c \
                    user/kits/gfx/blur.c
$(HOSTDIR)/test_draw: tools/test_draw.c $(DRAW_HOST_SOURCES) user/kits/gfx/surface.h \
                      user/kits/gfx/draw_primitives.h user/kits/gfx/scene_core.h \
                      user/kits/gfx/lens.h user/kits/gfx/blur.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Iuser/kits/gfx -o $@ \
	        tools/test_draw.c $(DRAW_HOST_SOURCES) -lm

$(HOSTDIR)/test_shadow: tools/test_shadow.c user/kits/gfx/shadow.c user/kits/gfx/shadow.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_shadow.c user/kits/gfx/shadow.c -lm

# The ELF reader (`docs/elf.md` step 2): a Kosmos program built in memory,
# read into its image and broken twenty-three ways - and the system's own ELF
# read into exactly the bytes `objcopy` made of it, when it has been built.
$(HOSTDIR)/test_elfimage: tools/test_elfimage.c user/init/elfimage.c user/include/elfimage.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -o $@ \
	        tools/test_elfimage.c user/init/elfimage.c

# The Debug Kit (`docs/debug.md`): a function's name from an address, held
# to the functions `readelf` lists in the system's own image - every
# thousandth looked up at the middle of its span - and in JetSki's, when
# it has been built.
$(HOSTDIR)/test_debug: tools/test_debug.c user/kits/debug/debug.c user/kits/debug/debug.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ \
	        tools/test_debug.c user/kits/debug/debug.c

$(HOSTDIR)/test_dnsmsg: tools/test_dnsmsg.c user/servers/dnsmsg.c user/servers/dnsmsg.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/servers -o $@ \
	        tools/test_dnsmsg.c user/servers/dnsmsg.c

$(HOSTDIR)/test_netprobe: tools/test_netprobe.c user/servers/netprobe.c user/servers/netprobe.h \
                          user/servers/inetsum.h user/servers/dnsmsg.c user/servers/dnsmsg.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -fsanitize=undefined -Iuser/servers -Iuser/include -o $@ \
	        tools/test_netprobe.c user/servers/netprobe.c user/servers/dnsmsg.c

$(HOSTDIR)/test_fatdecode: tools/test_fatdecode.c user/servers/fat_decode.c user/servers/fat_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_fatdecode.c user/servers/fat_decode.c

$(HOSTDIR)/fatls: tools/fatls.c user/servers/fat_decode.c user/servers/fat_decode.h \
	        user/servers/exfat_decode.c user/servers/exfat_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/fatls.c user/servers/fat_decode.c user/servers/exfat_decode.c

FAT_WRITER := $(addprefix user/servers/,fat_write.c fat_entries.c exfat_entries.c \
	        fat_decode.c exfat_decode.c)

$(HOSTDIR)/fatput: tools/fatput.c $(FAT_WRITER) user/servers/fat_write.h \
	        user/servers/fat_entries.h user/servers/fat_decode.h user/servers/exfat_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -fsanitize=undefined \
	        -fno-sanitize-recover=all -o $@ tools/fatput.c $(FAT_WRITER)

$(HOSTDIR)/test_hfsplusdecode: tools/test_hfsplusdecode.c user/servers/hfsplus_decode.c \
	        user/servers/hfsplus_decode.h user/servers/hfsplus_tables.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_hfsplusdecode.c user/servers/hfsplus_decode.c

$(HOSTDIR)/hfsls: tools/hfsls.c user/servers/hfsplus_decode.c \
	        user/servers/hfsplus_decode.h user/servers/hfsplus_tables.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/hfsls.c user/servers/hfsplus_decode.c

$(HOSTDIR)/test_exfatdecode: tools/test_exfatdecode.c user/servers/exfat_decode.c \
	        user/servers/exfat_decode.h user/servers/fat_decode.c user/servers/fat_decode.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_exfatdecode.c user/servers/exfat_decode.c user/servers/fat_decode.c

#
# **NTFS, read through `libntfs-3g`** (`docs/drives.md`, *NTFS*; daily
# driver 8, piece 3). The library is vendored untouched in
# `runtime/upstream/ntfs-3g/` and built here for this Mac, with the
# configuration `runtime/ports/ntfs-3g/host/config.h` writes down in place of
# a configure script, into three tools: `mkntfs`, which makes the volumes
# the suite reads (Homebrew's ntfs-3g needs macFUSE, which needs a
# password); `ntfsput`, which puts a folder, a fragmented file and a sparse
# one in them; and `ntfsls`, which reads them back through the same seam
# the NTFS server reads a stick through (`kosmos_volume.c`). `unix_io.c` is
# the library's device for the first two and not in the third, whose device
# is the seam's own.
#
NTFS_UP       := runtime/upstream/ntfs-3g
NTFS_LIB_SRCS := $(filter-out $(NTFS_UP)/libntfs-3g/win32_io.c $(NTFS_UP)/libntfs-3g/ioctl.c \
                     $(NTFS_UP)/libntfs-3g/unix_io.c, $(wildcard $(NTFS_UP)/libntfs-3g/*.c))
NTFS_HOST_CFLAGS := -std=gnu99 -w -O1 -DHAVE_CONFIG_H -Iruntime/ports/ntfs-3g/host \
                    -I$(NTFS_UP)/include/ntfs-3g
NTFS_HOST_OBJS := $(patsubst $(NTFS_UP)/libntfs-3g/%.c,$(HOSTDIR)/ntfs/%.o,$(NTFS_LIB_SRCS))
NTFS_HOST_HDRS := $(wildcard $(NTFS_UP)/include/ntfs-3g/*.h) runtime/ports/ntfs-3g/host/config.h

$(HOSTDIR)/ntfs/%.o: $(NTFS_UP)/libntfs-3g/%.c $(NTFS_HOST_HDRS)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(NTFS_HOST_CFLAGS) -c $< -o $@

$(HOSTDIR)/ntfs/progs/%.o: $(NTFS_UP)/ntfsprogs/%.c $(NTFS_HOST_HDRS) $(wildcard $(NTFS_UP)/ntfsprogs/*.h)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(NTFS_HOST_CFLAGS) -I$(NTFS_UP)/ntfsprogs -c $< -o $@

$(HOSTDIR)/mkntfs: $(addprefix $(HOSTDIR)/ntfs/progs/,attrdef.o boot.o sd.o mkntfs.o utils.o) \
	        $(NTFS_HOST_OBJS) $(HOSTDIR)/ntfs/unix_io.o
	$(HOST_CC) -o $@ $^

$(HOSTDIR)/ntfsput: tools/ntfsput.c $(NTFS_HOST_OBJS) $(HOSTDIR)/ntfs/unix_io.o $(NTFS_HOST_HDRS)
	$(HOST_CC) $(NTFS_HOST_CFLAGS) -o $@ tools/ntfsput.c $(NTFS_HOST_OBJS) $(HOSTDIR)/ntfs/unix_io.o

$(HOSTDIR)/ntfs/kosmos_volume.o: runtime/ports/ntfs-3g/kosmos_volume.c \
	        runtime/ports/ntfs-3g/kosmos_volume.h $(NTFS_HOST_HDRS)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(NTFS_HOST_CFLAGS) -c $< -o $@

$(HOSTDIR)/ntfsls: tools/ntfsls.c runtime/ports/ntfs-3g/kosmos_volume.h \
	        $(HOSTDIR)/ntfs/kosmos_volume.o $(NTFS_HOST_OBJS)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ tools/ntfsls.c \
	        $(HOSTDIR)/ntfs/kosmos_volume.o $(NTFS_HOST_OBJS)

#
# And where the volumes on a drive are, and what they are called (USB step
# 6b): the two partition tables, kfs's superblock, FAT32's free-cluster hint,
# and the naming Diego settled on 16 September - `Untitled` for a volume with
# no label, and a repeated label numbered in arrival order.
#
# **The kfs half is held to a volume `mkfs` really wrote**, and that is the
# point of the fixture rather than a convenience. This test first built a
# superblock by hand and passed while agreeing with nothing: a real 32 MB
# volume has 512 inodes, its journal at block 18 and its data at 274, where
# the invented numbers were 64, 40 and 64. The drive server reads a volume
# with `kfs.c` itself since `docs/diskfs.md` step 4 - there is no second
# copy of the layout - and the fixture is made by `tools/kfs.lua` on it.
#
$(HOSTDIR)/kfs-fixture.img: tools/kfs.lua $(HOSTDIR)/lua
	@mkdir -p $(dir $@)
	@rm -f $@
	$(HOSTDIR)/lua tools/kfs.lua create $@ 32 >/dev/null

#
# /Temporary's store, on this machine: everything `ramfs.c` does but receive
# and reply, driven with the requests the namespace sends (step 4 after
# 0.11) - more than the 128 files and 16 KB it once held, and a ceiling that
# refuses.
#
# Which programs read and wrote a drive: the table the four servers behind
# a drive keep (`deviceproto.h`, Disk Monitor's D2).
$(HOSTDIR)/test_progcount: tools/test_progcount.c user/servers/progcount.c \
	        user/servers/progcount.h user/include/deviceproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -fno-strict-aliasing \
	        -Iuser/include -Iuser/servers -o $@ \
	        tools/test_progcount.c user/servers/progcount.c

$(HOSTDIR)/test_ramstore: tools/test_ramstore.c user/servers/ramstore.c \
	        user/servers/ramstore.h user/include/ramproto.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -fno-strict-aliasing \
	        -Iuser/include -Iuser/servers -o $@ \
	        tools/test_ramstore.c user/servers/ramstore.c

#
# libsmb2 on this Mac (`docs/sharing.md` N0): its own `smb2-ls-async` and
# `smb2-cat-async`, built from the vendored tree as released with the
# `config.h` its cmake would have made, for `tools/test_smbpeer.py` to hold
# to Samba run as the user. Its Kerberos and Apple AES are left out, as the
# port leaves them.
#
LIBSMB2_HOST_SRCS := $(filter-out $(LIBSMB2)/lib/aes_apple.c $(LIBSMB2)/lib/krb5-wrapper.c,$(wildcard $(LIBSMB2)/lib/*.c))

$(HOSTDIR)/libsmb2/%: $(LIBSMB2)/examples/%.c $(LIBSMB2_HOST_SRCS) tools/libsmb2_mac_config.h
	@mkdir -p $(dir $@)
	@cp tools/libsmb2_mac_config.h $(dir $@)config.h
	$(HOST_CC) -O2 -w -DHAVE_CONFIG_H '-D_U_=__attribute__((unused))' \
	        -I$(dir $@) -I$(LIBSMB2)/include -I$(LIBSMB2)/include/smb2 \
	        -I$(LIBSMB2)/lib $(LIBSMB2_HOST_SRCS) $< -o $@

# What a share says its volume is, asked as macOS's smbfs asks it, for
# `tools/run_smbd.py` (`testing.md` 18.715): the same libsmb2, a tool of ours.
$(HOSTDIR)/smb_fsattr: tools/smb_fsattr.c $(LIBSMB2_HOST_SRCS) tools/libsmb2_mac_config.h
	@mkdir -p $(dir $@)libsmb2-fsattr
	@cp tools/libsmb2_mac_config.h $(dir $@)libsmb2-fsattr/config.h
	$(HOST_CC) -O2 -w -DHAVE_CONFIG_H '-D_U_=__attribute__((unused))' \
	        -I$(dir $@)libsmb2-fsattr -I$(LIBSMB2)/include -I$(LIBSMB2)/include/smb2 \
	        -I$(LIBSMB2)/lib $(LIBSMB2_HOST_SRCS) $< -o $@

# What a server calls itself, out of NTLM's challenge (`testing.md` 18.415).
$(HOSTDIR)/test_ntlmname: tools/test_ntlmname.c user/kits/smb/ntlm_name.c \
	        user/kits/smb/ntlm_name.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/kits/smb -o $@ \
	        tools/test_ntlmname.c user/kits/smb/ntlm_name.c

$(HOSTDIR)/test_drivesdecode: tools/test_drivesdecode.c \
	        user/servers/drives_decode.c user/servers/drives_decode.h \
	        user/servers/fat_decode.c user/servers/fat_decode.h \
	        user/servers/kfs.c user/servers/kfs.h \
	        user/kits/partition/partition.c user/kits/partition/partition.h \
	        $(HOSTDIR)/kfs-fixture.img
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser -Iruntime/upstream/miniz -o $@ \
	        -DKFS_FIXTURE='"$(HOSTDIR)/kfs-fixture.img"' \
	        tools/test_drivesdecode.c user/servers/drives_decode.c \
	        user/servers/fat_decode.c user/servers/kfs.c \
	        user/kits/partition/partition.c runtime/upstream/miniz/miniz.c

#
# And whether the userland image's canary works, which is the same argument
# a fourth time with one difference: the two halves are written in different
# languages.
#
# `tools/bin2c.py` computes the checksums on the host in Python and
# `kernel/image_sum.h` recomputes them on the machine in C. If those ever
# disagree the boot log calls a healthy image corrupt, on every machine - and
# a canary that cries on a healthy boot is worse than none, because the next
# real one is read as the same false alarm. Nothing at run time can catch
# that: the two never meet except on the machine whose memory is in question.
#
# So the fixture goes through the real script, and the test compiles against
# what it emitted. Ten thousand and one bytes rather than a round number, so
# the last page is short - which is the case every real blob has and a wrong
# length would report as one permanently bad page.
#
$(HOSTDIR)/imagesum_fixture.c: tools/bin2c.py
	@mkdir -p $(dir $@)
	@python3 -c "import sys; sys.stdout.buffer.write(bytes((i * 37 + 11) % 251 for i in range(10001)))" \
	        > $(HOSTDIR)/imagesum_fixture.bin
	@python3 tools/bin2c.py $(HOSTDIR)/imagesum_fixture.bin fixture $@

# The userland image's sums, by `kernel/image_sum.h` on the host, for
# `bin2c.py --incbin` (`roadmap.md` 6zp): the kernel's own functions, so the
# build and the machine cannot disagree about what a sum is.
$(HOSTDIR)/imagesums: tools/imagesums.c kernel/image_sum.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -o $@ tools/imagesums.c

$(HOSTDIR)/test_imagesum: tools/test_imagesum.c kernel/image_sum.h \
                          $(HOSTDIR)/imagesum_fixture.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ \
	        tools/test_imagesum.c $(HOSTDIR)/imagesum_fixture.c

# The Mac's Lua, with the filesystem's C core in it as `require "kfsc"`
# (`docs/diskfs.md`): `tools/host_lua.c` runs a script as upstream's `lua.c`
# does, and `tools/kfs.lua` makes every disk with the C the disk server is
# moving to. The core and the wrapper are built with every warning, as the
# machine builds them; upstream Lua with none, as it always was here.
$(HOSTDIR)/kfs.o: user/servers/kfs.c user/servers/kfs.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -c -o $@ user/servers/kfs.c

$(HOSTDIR)/host_lua.o: tools/host_lua.c user/servers/kfs.h user/servers/packflat.h \
                       user/servers/diskcache.h lua/kosmos/serialize.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Ilua/upstream -Ilua/kosmos \
	      -Ikernel -Iarch/aarch64 -c -o $@ tools/host_lua.c

# The disk server's reader of `sys.pack`'s tables, and the serialiser itself
# for it to be held to (`tools/test_packflat.lua`). `serialize.c` reads the
# kernel's `struct message`, whose headers are the ARM board's: this Mac is
# an arm64 one, and nothing here calls what their assembly is for.
$(HOSTDIR)/packflat.o: user/servers/packflat.c user/servers/packflat.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -c -o $@ user/servers/packflat.c

$(HOSTDIR)/serialize.o: lua/kosmos/serialize.c lua/kosmos/serialize.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -Ilua/upstream -Ilua/kosmos \
	      -Ikernel -Iarch/aarch64 -c -o $@ lua/kosmos/serialize.c

$(HOSTDIR)/diskcache.o: user/servers/diskcache.c user/servers/diskcache.h user/servers/kfs.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -c -o $@ user/servers/diskcache.c

# The disk server's cache, asked the questions `blockcache.lua`'s test asked
# of the Lua cache it replaced (`docs/diskfs.md` step 3).
$(HOSTDIR)/test_diskcache: tools/test_diskcache.c user/servers/diskcache.c \
                           user/servers/diskcache.h user/servers/kfs.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -o $@ tools/test_diskcache.c \
	      user/servers/diskcache.c

$(HOSTDIR)/lua: $(HOSTDIR)/kfs.o $(HOSTDIR)/host_lua.o $(HOSTDIR)/packflat.o \
                $(HOSTDIR)/serialize.o $(HOSTDIR)/diskcache.o lua/upstream/linit.c \
                $(LUA_HOST_SRCS)
	@mkdir -p $(dir $@)
	$(HOST_CC) -O1 -w -Ilua/upstream -o $@ $^ -lm

# A stamp rather than a phony target: the generated sources depend on this,
# and a phony one would rebuild them on every make.
$(HOSTDIR)/lua.ok: $(LUA_FILES) $(HOSTDIR)/luaparse $(HOSTDIR)/luac tools/luaglobals.py \
                  tools/clipcheck.py
	@$(HOSTDIR)/luaparse $(LUA_FILES)
	@python3 tools/luaglobals.py $(HOSTDIR)/luac $(LUA_FILES)
	@python3 tools/clipcheck.py $(LUA_FILES)
	@touch $@

.PHONY: check-lua
check-lua: $(HOSTDIR)/lua.ok

# Everything in user/bin/, as Lua source the /bin server serves. There is
# no disk until M8, so a program reaches the system by being in the image.
#
# **Two directories, one namespace.** `apps/` is what opens a window and
# `programs/` is what prints - the split is `glossary.md`'s and it is for
# whoever is reading the tree, not for the machine. Both are served flat at
# `/bin`, so a name typed at the prompt is the same name it always was, and
# `progs2c.py` takes each file's basename.
# The version string, as a source file.
#
# Written only when it would differ, so a no-op build stays a no-op. A
# timestamp taken at build time would relink on every make and tell you
# nothing you did not already know; the commit is the thing that identifies
# what is running.
# The commit, and whether the *sources* differ from it.
#
# `builds/` is excluded on purpose. Publishing an image starts by deleting
# the previous one, which dirties the tree before this is evaluated, so
# `make release` stamped every image it built "-dirty" while the source it
# was built from was clean. The name is a claim about the source.
#
# `docs/` and the top-level dot-directories are left out for the same
# reason: nothing in an image comes from them. A ThinkPad photograph of
# 0.10.54 said `d6dfabb-dirty` because of an editor's `.vscode/` and a stray
# screenshot. Untracked files elsewhere still count, because `user/bin/` is
# picked up by wildcard.
#
# **Except the two parts of `docs/` the image carries**, asked about on
# their own: the cheat sheet and Cafesa3D's tutorial (the assets rule
# below). All of `docs/` used to count, and on 27 September a note written
# into `boot.md` while the gate ran made its second make `-dirty` and its
# first not: `make apps` relinked `init.elf` for the new string and had no
# reason to make `init.bin` again, so the host suite found the two
# disagreeing - a failure about the notes, in a gate about the code.
#
# **One make, one name** - worked out by the make somebody typed and handed
# to every make it starts, rather than asked of git again by each. The same
# evening the note in `boot.md` was fixed, a *commit* made during the gate
# did the same thing: `gate-images` is several makes in turn, the one after
# the commit named a different revision, and `make apps` relinked `init.elf`
# for it and left `init.bin`. Whatever happens to the tree while a build
# runs, the build is of one revision and says one.
#
IMAGE_DOCS := docs/cheatsheet.html docs/cafesa3d-tutorial docs/ide-tutorial

ifndef KOSMOS_BUILD
KOSMOS_DIRTY := $(shell { git status --porcelain -- . ':!builds' ':!docs' ':!.*'; \
                          git status --porcelain -- $(IMAGE_DOCS); } 2>/dev/null | head -1)
KOSMOS_BUILD := $(shell git describe --always 2>/dev/null || echo "no-git")$(if $(KOSMOS_DIRTY),-dirty,)
KOSMOS_DATE  := $(shell git log -1 --format=%cd --date=format:'%Y-%m-%d' \
                        2>/dev/null || echo "unknown")
endif

export KOSMOS_BUILD KOSMOS_DATE

# The pictures in assets/images/, as a C table. Binary, so unlike programs
# and libraries these cannot travel as Lua source: a PNG contains every byte
# value there is, including the ones that would end a Lua long string early.
#
# The icons are drawings, carried as SVG and drawn at the size they are
# shown at (`user/lib/pictures.lua`): Kosmos's own (`tools/icons.py`) as
# `icons/<name>.svg` and `icons/<name>-16.svg`, and the line icons
# (`tools/lineicons.py`) as `line/<name>.svg`.
ICON_FILES := $(sort $(wildcard assets/icons/drawn/*.svg))
LINE_FILES := $(sort $(wildcard assets/icons/line/*.svg))

# Not a picture, and in the same table anyway.
#
# `assets/*.txt` is the project's own artwork rather than something
# vendored - the banner `neofetch` draws. It is here because the table is
# already "small files carried inside the image", which is exactly what it
# is, and `sys.asset` is already the door to them. A second mechanism for
# one text file would be a second mechanism.
#
# Text, so it *could* have travelled as Lua source. It does not, because
# then it would be a program in /bin or a library in /lib - two places whose
# listings are meant to be things you can run and things you can load - and
# a picture is neither.
ART_FILES := $(sort $(wildcard assets/*.txt))

# The pointer's shapes (`wm.lua`), as `pointer/<name>.svg`.
POINTER_FILES := $(sort $(wildcard assets/pointer/*.svg))

# And `LICENSE`, the one file from the root of the tree the image carries.
# The About window lists what it says, read with `sys.asset("LICENSE")`,
# so the window keeps no licence text of its own to fall out of step with
# the file. `licence_for` finds `LICENSE` itself as the only licence in its
# directory, so it is not reported as unlicensed.
#
# And `docs/cheatsheet.html`, which the desktop writes into `/Home/Desktop`
# whenever it finds it missing or different - see `tracker.lua`. It is the
# project's own work, so there is no licence beside it and the generated
# file says so, which is what that line of the report is for.

#
# **A file taken out rebuilds its table too.** Make rebuilds when a
# prerequisite is newer, and a file that is gone is newer than nothing - so
# a font or an icon removed from `assets/` stayed in the image, unnoticed,
# until something else touched the table. The faces check found it on 18
# September: a control's broken font, removed after the run, was still in
# the "real" image and killed the next one. So each table also depends on
# a stamp holding its list of files, rewritten only when the list changes,
# which is the flags stamps' trick for the same kind of question.
#
ASSET_LIST := $(GEN)/assets.list

# Liang's hyphenation patterns, each language's beside its licence
# (`assets/hyphenation/README.kosmos.md`), for Kosmos Write's setting.
HYPH_FILES := $(sort $(wildcard assets/hyphenation/*.txt))

# **The spelling dictionaries** (`assets/dictionaries/README.kosmos.md`,
# `docs/office.md` O3): LibreOffice's Hunspell dictionaries, every form
# their affix rules make packed into a word graph by `tools/dic2kd.py`,
# `dictionaries/<tag>.kd` in the image, read where it lies by the Spelling
# Kit. In `build/dictionaries`, which every variant and the host test
# share: about two seconds to make, once. Each graph's terms go beside it
# as `LICENSE.<language>`, where `assets2c.py` looks for them.
SPELL_DICTS := build/dictionaries/en-US.kd build/dictionaries/es.kd

build/dictionaries/en-US.kd: tools/dic2kd.py assets/dictionaries/en_US.aff assets/dictionaries/en_US.dic
	@mkdir -p $(dir $@)
	cp assets/dictionaries/README_en_US.txt $(dir $@)LICENSE.en
	python3 tools/dic2kd.py assets/dictionaries/en_US.aff assets/dictionaries/en_US.dic en-US $@

build/dictionaries/es.kd: tools/dic2kd.py assets/dictionaries/es_ES.aff assets/dictionaries/es_ES.dic
	@mkdir -p $(dir $@)
	cp assets/dictionaries/LICENSE.md $(dir $@)LICENSE.es
	python3 tools/dic2kd.py assets/dictionaries/es_ES.aff assets/dictionaries/es_ES.dic es $@

# **The time zones** (`docs/timesync.md` T5, `assets/tzdata/README.kosmos.md`):
# tz 2026f's own `zic`, built on the host from the vendored code with the
# two headers its Makefile writes, run with `-b slim` over the region files,
# and what it writes packed into one file by `tools/tzpack.py`. In the
# image as `zoneinfo/zones` and `zoneinfo/zone1970.tab`, read by `tzif.lua`.
TZ_REGIONS := $(addprefix assets/tzdata/,africa antarctica asia australasia \
                europe northamerica southamerica etcetera backward)
TZ_ZONES := build/zoneinfo/zones

build/tzcode/zic: assets/tzdata/zic.c assets/tzdata/private.h assets/tzdata/tzfile.h \
                  assets/tzdata/version
	@mkdir -p $(dir $@)
	printf '%s\n' 'static char const PKGVERSION[]="(tzcode) ";' \
	  "static char const TZVERSION[]=\"$$(cat assets/tzdata/version)\";" \
	  'static char const REPORT_BUGS_TO[]="tz@iana.org";' > $(dir $@)version.h
	printf '%s\n' '#define TZDEFAULT "/etc/localtime"' \
	  '#define TZDIR "/usr/share/zoneinfo"' > $(dir $@)tzdir.h
	cc -O2 -I$(dir $@) -Iassets/tzdata -o $@ assets/tzdata/zic.c

# zic writes every zone into build/tzcode/zoneinfo, over what was there.
$(TZ_ZONES): build/tzcode/zic tools/tzpack.py $(TZ_REGIONS)
	@mkdir -p build/tzcode/zoneinfo $(dir $@)
	build/tzcode/zic -b slim -d build/tzcode/zoneinfo $(TZ_REGIONS)
	python3 tools/tzpack.py build/tzcode/zoneinfo $@
	cp assets/tzdata/LICENSE $(dir $@)LICENSE

# **Firmware** (`docs/wifi.md` W1, `assets/firmware/README.md`): what a
# chip is sent before it works, in every image, since the Wi-Fi dongle that
# needs it is how a machine with no cable gets a network to fetch anything.
# `firmware/rtlwifi/<file>`, read by drivers through `firmware.c`.
FIRMWARE_FILES := $(sort $(wildcard assets/firmware/rtlwifi/*.bin))
# `firmware/intel/<file>`: the AX201's Bluetooth (`docs/bluetooth.md` B3).
INTEL_FIRMWARE_FILES := $(sort $(wildcard assets/firmware/intel/*.sfi \
                                          assets/firmware/intel/*.ddc))
# `firmware/intel/iwlwifi/<file>`: the AX201's Wi-Fi (`docs/wifi.md` W8).
IWLWIFI_FIRMWARE_FILES := $(sort $(wildcard assets/firmware/intel/iwlwifi/*.ucode))

ASSET_FILES := $(ICON_FILES) $(LINE_FILES) $(POINTER_FILES) \
               $(ART_FILES) $(HYPH_FILES) $(FIRMWARE_FILES) \
               $(INTEL_FIRMWARE_FILES) $(IWLWIFI_FIRMWARE_FILES)
$(shell mkdir -p $(GEN); [ "$$(cat $(ASSET_LIST) 2>/dev/null)" = '$(ASSET_FILES)' ] \
        || printf '%s' '$(ASSET_FILES)' > $(ASSET_LIST))

$(ASSET_LIST):
	@mkdir -p $(dir $@)
	@printf '%s' '$(ASSET_FILES)' > $@

# Cafesa3D's sample scenes (`roadmap.md` 4l): written by the build from
# `tools/cafesa3d_samples.py`, which is the scenes, and carried in the image
# as `scenes/house.gltf` and the rest - so nothing generated is in the tree.
SCENE_FILES := $(GEN)/scenes/house.gltf $(GEN)/scenes/car.gltf $(GEN)/scenes/plane.gltf

$(GEN)/scenes/.made: tools/cafesa3d_samples.py
	python3 tools/cafesa3d_samples.py $(GEN)/scenes
	@touch $@

# **A recipe, even one that does nothing, and it is not decoration.** With
# none, make never looks at the files' times again once the stamp is made,
# so it held the assets against the scenes' old times and carried the old
# scenes in the image - found on 26 September, when the second cut of the
# samples opened in Kosmos as the first.
$(SCENE_FILES): $(GEN)/scenes/.made

# **Kosmos Write's templates** (`docs/office.md` O4): Blank, Letter, Report,
# Essay and CV, made by the build from `tools/write_templates.lua` - the
# documents, checked by `writedoc` on this Mac - and zipped as `.write`
# files by `tools/write_templates.py`; carried as `templates/write/<name>`
# and served by `binfs` as `/Kosmos/Templates/write`. Nothing generated is
# in the tree, as with the scenes above.
WRITE_TEMPLATE_FILES := $(foreach n,Blank Letter Report Essay CV,$(GEN)/templates/write/$(n).write)

$(GEN)/templates/write/.made: tools/write_templates.py tools/write_templates.lua \
                              user/lib/writedoc.lua user/lib/richtext.lua \
                              user/init/tabletext.lua $(HOSTDIR)/lua
	python3 tools/write_templates.py $(GEN)/templates/write $(HOSTDIR)/lua
	@touch $@

$(WRITE_TEMPLATE_FILES): $(GEN)/templates/write/.made ;
	@:

# Cafesa3D's tutorial, `docs/cafesa3d-tutorial/`: every page and picture
# in the folder, carried as `tutorial/cafesa3d/index.html` and the rest and
# read by the browser where they lie (`asset:` addresses). The folder is
# flat because a name here is the file's own. `tools/test_tutorial.lua`
# holds that nothing in it is unreachable from the first page.
TUTORIAL_FILES := $(wildcard docs/cafesa3d-tutorial/*.html docs/cafesa3d-tutorial/*.png)

# **The IDE's tutorial** (`docs/ide-tutorial/`), the same way: carried as
# `tutorial/ide/index.html` and the rest. Its lessons' finished projects are
# `user/tutorial/`, served as `/Kosmos/Tutorial` with the templates' store.
IDE_TUTORIAL_FILES := $(wildcard docs/ide-tutorial/*.html docs/ide-tutorial/*.png)
LESSONS := $(wildcard user/tutorial/*/*)

# **The Kosmos Book** (`book/`, `roadmap.md`, agreed 29 November 2026:
# "carried in the image as /Kosmos/Documentation/book/"): every page,
# picture and the stylesheet, its folders kept (`assets2c.py --root`), as
# `tutorial/book/...` - which binfs shows as /Kosmos/Documentation/book/,
# beside the tutorials its pages link to, and whose `../../Fonts` is the
# image's /Kosmos/Fonts. Its Markdown (the outline) is not carried. `book`
# opens it in JetSki.
# Only in the whole image (`FULL=1`), as the wallpapers are: `FULL=0`, the
# lean image, goes without.
BOOK_FILES := $(if $(BOOK),$(sort $(shell find book -type f ! -name '*.md' ! -name '.*')))

# **Welcome's words** (`docs/welcome.md`, W1 and W2): what changed in each
# version, a hand-written file per minor version (`user/changes/0.12.txt`),
# and Welcome's written pages (`user/welcome/`), carried as
# `tutorial/changes/...` and `tutorial/welcome/...` - which binfs shows as
# /Kosmos/Documentation/changes/ and /welcome/ - in every image, the lean
# one too: a few kilobytes, and What's new is how a person learns what an
# update brought.
CHANGES_FILES := $(sort $(wildcard user/changes/*.txt))
# The translations of what Kosmos says (docs/languages.md).
LANGUAGE_FILES := $(sort $(wildcard user/languages/*/*.txt))
WELCOME_FILES := $(sort $(wildcard user/welcome/*.txt))


# **Whom the TLS Kit trusts, by name**, for the browser's Settings (`roadmap.md`
# 6zz d5): the date of Mozilla's bundle and each root's name, read out of
# curl's file, where every certificate follows its name underlined with `=`.
# A few kilobytes where the bundle is 225, which the image does not carry -
# BearSSL's anchors are made from it at build time (`tls_anchors.c`).
ROOT_NAMES := $(GEN)/ca/roots.txt

$(ROOT_NAMES): assets/ca/cacert.pem
	@mkdir -p $(dir $@)
	awk '/^## Certificate data from Mozilla as of:/ { sub(/^## Certificate data from Mozilla as of: /, ""); print "as of " $$0 } prev != "" && /^=+$$/ { print prev } { prev = $$0 }' $< > $@

# **Maps' made-up region, in every image** (`tools/mapcity.py`, `docs/maps.md`
# M3): `sys.asset("maps/port-alder.pmtiles")`, 110 KB.
$(GEN)/port-alder.pmtiles: tools/mapcity.py
	@mkdir -p $(dir $@)
	python3 tools/mapcity.py $@ >/dev/null

# **The pictures a person chooses** (`tools/avatars.py`, `docs/login.md`
# D17): ten, drawn from shapes as SVG, in
# `build/avatars`, which every variant shares. The names here are the
# tool's `NAMES`, in its order. `sys.asset("avatars/cat.svg")`.
AVATAR_NAMES := planet moon rocket comet galaxy sun earth astronaut mountains cat
AVATAR_FILES := $(foreach n,$(AVATAR_NAMES),build/avatars/$(n).svg)

build/avatars/.made: tools/avatars.py
	@mkdir -p $(dir $@)
	python3 tools/avatars.py $(dir $@)
	@touch $@

$(AVATAR_FILES): build/avatars/.made ;

$(GEN)/assets.c: assets/images/test-pattern.png assets/images/test-quads.jpg \
                 assets/images/test-screen.jpg assets/images/test-texture.jpg \
                 $(ASSET_FILES) $(ASSET_LIST) LICENSE \
                 docs/cheatsheet.html tools/assets2c.py $(SCENE_FILES) $(TUTORIAL_FILES) \
                 $(WRITE_TEMPLATE_FILES) \
                 $(IDE_TUTORIAL_FILES) $(BOOK_FILES) $(CHANGES_FILES) $(WELCOME_FILES) $(LANGUAGE_FILES) \
                 $(ROOT_NAMES) $(GEN)/port-alder.pmtiles $(AVATAR_FILES) \
                 $(SPELL_DICTS) $(TZ_ZONES) assets/tzdata/zone1970.tab
	@mkdir -p $(dir $@)
	python3 tools/assets2c.py assets_table $@ \
	        assets/images/test-pattern.png assets/images/test-quads.jpg \
	        assets/images/test-screen.jpg assets/images/test-texture.jpg \
	        $(ART_FILES) LICENSE \
	        docs/cheatsheet.html \
	        --prefix=icons/ $(ICON_FILES) \
	        --prefix=line/ $(LINE_FILES) \
	        --prefix=pointer/ $(POINTER_FILES) \
	        --prefix=scenes/ $(SCENE_FILES) \
	        --prefix=templates/write/ $(WRITE_TEMPLATE_FILES) \
	        --prefix=tutorial/cafesa3d/ $(TUTORIAL_FILES) \
	        --prefix=tutorial/ide/ $(IDE_TUTORIAL_FILES) \
	        --prefix=tutorial/book/ --root=book $(BOOK_FILES) --root= \
	        --prefix=tutorial/changes/ $(CHANGES_FILES) \
	        --prefix=tutorial/welcome/ $(WELCOME_FILES) \
	        --prefix=tutorial/languages/ --root=user/languages $(LANGUAGE_FILES) --root= \
	        --prefix=hyphenation/ $(HYPH_FILES) \
	        --prefix=dictionaries/ $(SPELL_DICTS) \
	        --prefix=zoneinfo/ $(TZ_ZONES) assets/tzdata/zone1970.tab \
	        --prefix=ca/ $(ROOT_NAMES) \
	        --prefix=maps/ $(GEN)/port-alder.pmtiles \
	        --prefix=avatars/ $(AVATAR_FILES) \
	        --prefix=firmware/rtlwifi/ $(FIRMWARE_FILES) \
	        --prefix=firmware/intel/ $(INTEL_FIRMWARE_FILES) \
	        --prefix=firmware/intel/iwlwifi/ $(IWLWIFI_FIRMWARE_FILES)
	python3 tools/test_drawnonly.py $@

# The outline fonts, embedded the same way.
#
# In the image rather than on the disk, because the desktop has to be able
# to draw text on a machine with no drive - which is how every display test
# runs. They are read-only data, so they are paid for once: the image's
# code and read-only data are mapped into every process from one copy
# (design.md, "The read-only half is mapped where it lies"). This said each
# process paid for them, which was true until that mapping was built.
FONT_FILES := $(sort $(wildcard assets/fonts/*.ttf) $(wildcard assets/fonts/*.otf))

FONT_LIST := $(GEN)/fonts.list
$(shell mkdir -p $(GEN); [ "$$(cat $(FONT_LIST) 2>/dev/null)" = '$(FONT_FILES)' ] \
        || printf '%s' '$(FONT_FILES)' > $(FONT_LIST))

$(FONT_LIST):
	@mkdir -p $(dir $@)
	@printf '%s' '$(FONT_FILES)' > $@

#
# **The desktop's pictures**, in `FULL=1` images only - the
# desktop's six drawings, and the test, bench and lean images have no
# use for them (`assets/wallpapers/README.md`). A table of their own, so an
# image without them carries an empty one rather than a different
# `sys.asset`, and named `wallpaper/<file>` so a list of what the image
# carries says which pictures are meant for the desktop.
#
WALLPAPER_FILES := $(if $(WALLPAPERS),$(sort $(wildcard assets/wallpapers/*.svg)))

WALLPAPER_LIST := $(GEN)/wallpapers.list
$(shell mkdir -p $(GEN); [ "$$(cat $(WALLPAPER_LIST) 2>/dev/null)" = '$(WALLPAPER_FILES)' ] \
        || printf '%s' '$(WALLPAPER_FILES)' > $(WALLPAPER_LIST))

$(WALLPAPER_LIST):
	@mkdir -p $(dir $@)
	@printf '%s' '$(WALLPAPER_FILES)' > $@

$(GEN)/wallpapers.c: $(WALLPAPER_FILES) $(WALLPAPER_LIST) tools/assets2c.py
	@mkdir -p $(dir $@)
	python3 tools/assets2c.py wallpapers_table $@ --prefix=wallpaper/ $(WALLPAPER_FILES)
	python3 tools/test_drawnonly.py $@

#
# **The filter lists blocking starts with** (`docs/adblock.md` B2):
# EasyList, EasyPrivacy and EasyList Cookie, vendored in `assets/filters/`,
# converted into WebKit's content rules by `filters.lua` on this Mac and
# gzipped - 1.6 MB, against 25 MB of JSON - and served as `/Kosmos/Filters`
# by the program store (`binfs.c`). In the images that carry the browser
# only, as the wallpapers are: the test and bench images have an empty
# table, so a browser suite never compiles 120,000 rules under TCG.
#
FILTER_LISTS := $(if $(FILTERS),$(sort $(wildcard assets/filters/*.txt)))
FILTER_RULES := $(patsubst assets/filters/%.txt,$(GEN)/filters/%.json.gz,$(FILTER_LISTS))

# Which lists the table in `$(GEN)` was made from: written by the rule that
# makes it, and only compared here. `FILTERS=` changes the lists without
# changing `$(GEN)`, and every make parses this file - `make FILTERS=
# x86-build` among them, at the AArch64 default - so a list rewritten at
# parse time was emptied and filled again on every gate, and AArch64's
# 10 MB table compiled and its image relinked each time: 18 s with nothing
# changed (`testing.md` 18.937).
FILTER_LIST := $(GEN)/filters.list
FILTER_STALE := $(shell [ "$$(cat $(FILTER_LIST) 2>/dev/null)" = '$(FILTER_LISTS)' ] || echo filters-stale)

.PHONY: filters-stale
filters-stale:

$(GEN)/filters/%.json.gz: assets/filters/%.txt user/lib/filters.lua user/lib/json.lua \
                          tools/filters_build.lua $(HOSTDIR)/lua
	@mkdir -p $(dir $@)
	@cp assets/filters/README.md $(dir $@)LICENSE
	$(HOSTDIR)/lua tools/filters_build.lua $< $(@:.gz=)
	gzip -9 -n -f $(@:.gz=)

$(GEN)/filters.c: $(FILTER_RULES) $(FILTER_STALE) tools/assets2c.py
	@mkdir -p $(dir $@)
	python3 tools/assets2c.py filters_table $@ $(FILTER_RULES)
	@printf '%s' '$(FILTER_LISTS)' > $(FILTER_LIST)

$(GEN)/fonts.c: $(FONT_FILES) $(FONT_LIST) tools/assets2c.py
	@mkdir -p $(dir $@)
	python3 tools/assets2c.py fonts_table $@ $(FONT_FILES)

$(GEN)/version.c: FORCE
	@mkdir -p $(dir $@)
	@printf '/* Generated by the Makefile. Do not edit. */\n\nconst char kosmos_name[] = "$(OS_NAME)";\nconst char kernel_name[] = "$(KERNEL_NAME)";\nconst char kosmos_version[] = "$(VERSION)";\nconst char kosmos_build[] = "$(KOSMOS_BUILD)";\nconst char kosmos_date[] = "$(KOSMOS_DATE)";\nconst char kosmos_platform[] = "$(PLATFORM)";\n' > $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@
	@rm -f $@.tmp

.PHONY: FORCE
FORCE:

# **And the looks** (`roadmap.md` 6s c3b): `user/themes/*.theme`, carried
# under `themes/` in the same store and shown as `/Kosmos/Themes` - a folder
# of the store, which the applications and the programs, its top level,
# never include. A file name without a space: make cannot hold one.
THEMES := $(wildcard user/themes/*.theme)

# **The desktops** (`docs/pewter.md` P1): `user/desktops/*.desktop`, the
# same way and shown as `/Kosmos/Desktops` - which programs are each
# desktop, for the window manager to start.
DESKTOPS := $(wildcard user/desktops/*.desktop)

# **Pages the menu opens** (`user/pages/*.page`): a launcher in the shipped
# menu that starts the browser at an address - the cheat sheet, a tutorial -
# made by `binfs` from the file's lines as an application's is from its
# header, and kept in `pages/` so neither /Kosmos/Apps nor /Kosmos/Programs
# lists them.
PAGES := $(wildcard user/pages/*.page)

# **The keyboards' layouts** (`docs/keys.md` K3): the `.keys` files
# `xkb2keys.py` makes from xkeyboard-config, under `keyboards/`, shown as
# `/Kosmos/Keyboards` for the window manager and init to hand the console.

# **The IDE's templates** (`docs/tinycc.md`, C6): a folder each, read only in
# `/Kosmos/Templates`, copied whole into a new project.
TEMPLATES := $(wildcard user/templates/*/*)

# **The IDE's examples** (`tools/examples.py`): put together at the build
# from TinyGL's own demos, Weather and its library, and
# `user/examples/`, so none
# is a second copy kept in the tree - and served as `/Kosmos/Examples`.
EXAMPLE_INPUTS := tools/examples.py $(wildcard user/examples/*/*) \
                  $(wildcard runtime/upstream/tinygl/examples/*) \
                  user/bin/apps/weather.lua user/lib/weather.lua

$(GEN)/programs.c: $(BIN_LUA) $(THEMES) $(DESKTOPS) $(PAGES) $(TEMPLATES) $(LESSONS) $(EXAMPLE_INPUTS) $(KEYMAP_KEYS) tools/progs2c.py $(HOSTDIR)/lua.ok
	@mkdir -p $(dir $@)
	python3 tools/progs2c.py programs_lua $@ $(BIN_LUA) \
	    --rooted user/themes themes/ $(THEMES) \
	    --rooted build/keys keyboards/ $(KEYMAP_KEYS) \
	    --rooted user/desktops desktops/ $(DESKTOPS) \
	    --rooted user/pages pages/ $(PAGES) \
	    --rooted user/templates templates/ $(TEMPLATES) \
	    --rooted user/tutorial tutorial/ $(LESSONS) \
	    --rooted $(GEN)/examples examples/ $$(python3 tools/examples.py $(GEN)/examples)

# The libraries in user/lib/, the same way and for the same reason. A
# separate store rather than a directory inside /bin, because a program is
# something you run and a library is something you load, and a `/bin` that
# lists both is a `/bin` where `ls` lies about what you can type.
#
# The solar system's portable core: nine Lua files that are a program's
# library rather than a program, carried under `solar/` so
# `use("/lib/solar/app.lua")` reads them straight out. The library store is
# the honest place for them - they are libraries carried in the image, which
# is what `/lib` is - and it costs nothing: `binfs.c` finds an entry with
# `strcmp`, so a key with slashes reads straight out, and no server, role or
# capability had to be invented to serve them. Lite XL's 78 files were the
# first to be carried this way, until it left the tree on 26 September. They live in a directory of their own because they arrive from
# another repository unmodified - `user/lib/solar/README.kosmos.md` - and a
# wildcard over `user/lib/*.lua` deliberately does not reach into it.
#
SOLAR_DATA := $(shell find user/lib/solar -name '*.lua' 2>/dev/null)
SOLAR_ROOTED := --rooted user/lib/solar solar/

#
# The translators - one Lua file a format, found by `formats.lua` - under `translators/`, so a new format is a
# new file here and nothing else.
#
TRANSLATORS := $(wildcard user/lib/translators/*.lua)
TRANSLATORS_ROOTED := --rooted user/lib/translators translators/

# Preview's viewers, one Lua file for each kind of file it shows.
VIEWERS := $(wildcard user/lib/viewers/*.lua)
VIEWERS_ROOTED := --rooted user/lib/viewers viewers/

# The services `askmodel.lua` asks, one Lua file each.
MODEL_SERVICES := $(wildcard user/lib/askmodel/*.lua)
MODEL_SERVICES_ROOTED := --rooted user/lib/askmodel askmodel/

#
# **The window manager's parts** (`roadmap.md` 6zn): `wm.lua` in files by
# job, under `wm/`, used by whole path as any library is.
#
WM_PARTS := $(wildcard user/lib/wm/*.lua)
WM_ROOTED := --rooted user/lib/wm wm/

#
# **Groove's parts** (`roadmap.md` 6zh): PulseMusic's files, converted -
# the window, the widgets, the song, the sound bank and the demos - under
# `groove/`, used by whole path. The sound itself is the Synth Kit.
#
GROOVE_PARTS := $(wildcard user/lib/groove/*.lua)
GROOVE_ROOTED := --rooted user/lib/groove groove/
SYSMON_PARTS := $(wildcard user/lib/sysmon/*.lua)
SYSMON_ROOTED := --rooted user/lib/sysmon sysmon/

#
# **The shell's parts** (`docs/shell.md`): its lexer, parser, expansion,
# globbing, history, completion, prompt, line editor and the shell itself,
# under `shell/` - one library the machine's prompt and a Terminal share.
#
SHELL_PARTS := $(wildcard user/lib/shell/*.lua)
SHELL_ROOTED := --rooted user/lib/shell shell/

#
# **luacheck**, for the IDE's checking (`roadmap.md` 6n, step 4): vendored
# unmodified in runtime/upstream/luacheck/ and carried as `/lib/luacheck/`,
# where `/lib/lint.lua`'s `require` finds its modules. Not in LUA_FILES:
# it is upstream's Lua, written for a Lua with `io` and `require`, and the
# checks above are about Kosmos's.
#
LUACHECK := $(shell find runtime/upstream/luacheck/src/luacheck -name '*.lua' 2>/dev/null)
LUACHECK_ROOTED := --rooted runtime/upstream/luacheck/src/luacheck luacheck/

$(GEN)/libraries.c: $(wildcard user/lib/*.lua) $(SOLAR_DATA) $(TRANSLATORS) $(VIEWERS) $(MODEL_SERVICES) \
                    $(WM_PARTS) $(GROOVE_PARTS) $(SYSMON_PARTS) $(SHELL_PARTS) $(LUACHECK) tools/progs2c.py $(HOSTDIR)/lua.ok
	@mkdir -p $(dir $@)
	python3 tools/progs2c.py libraries_lua $@ $(wildcard user/lib/*.lua) \
	    $(SOLAR_ROOTED) $(SOLAR_DATA) \
	    $(TRANSLATORS_ROOTED) $(TRANSLATORS) \
	    $(VIEWERS_ROOTED) $(VIEWERS) \
	    $(MODEL_SERVICES_ROOTED) $(MODEL_SERVICES) \
	    $(WM_ROOTED) $(WM_PARTS) \
	    $(GROOVE_ROOTED) $(GROOVE_PARTS) \
	    $(SYSMON_ROOTED) $(SYSMON_PARTS) \
	    $(SHELL_ROOTED) $(SHELL_PARTS) \
	    $(LUACHECK_ROOTED) $(LUACHECK)

$(GEN)/luatest_lua.c: user/tests/luatest.lua tools/bin2c.py $(HOSTDIR)/lua.ok
	@mkdir -p $(dir $@)
	python3 tools/bin2c.py $< luatest_lua $@

$(GEN)/luabench_lua.c: user/tests/luabench.lua tools/bin2c.py $(HOSTDIR)/lua.ok
	@mkdir -p $(dir $@)
	python3 tools/bin2c.py $< luabench_lua $@

$(UBUILD)/init.elf: $(USER_OBJS) user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) -o $@ $(LIBS)

$(UBUILD)/init.bin: $(UBUILD)/init.elf
	$(OBJCOPY) -O binary $< $@

#
# **The POSIX layer's parts** (`docs/w3.md`), named here because the C++
# runtimes stand on them since W4a; its rules and its test image are below.
#
POSIX_SRCS := runtime/posix/pthread.c runtime/posix/mman.c runtime/posix/time.c \
              runtime/posix/process.c runtime/posix/fd.c runtime/posix/stdio.c \
              runtime/posix/socket.c runtime/posix/pipe.c runtime/posix/inet.c runtime/posix/glob.c runtime/posix/program.c \
              runtime/posix/locale.c runtime/posix/memalign.c
POSIX_CFLAGS := -I runtime/posix/include
POSIX_OBJS := $(addprefix $(UBUILD)/,$(addsuffix .o,$(POSIX_SRCS)))
#
# **The C++ runtimes** (`docs/webkit.md` W1c): libc++, libc++abi and
# libunwind from `runtime/upstream/llvm/`, built by clang for this
# architecture with Kosmos's toolchain file, into `build/cxx/<arch>/`. CMake
# configures once and ninja rebuilds what changed after that. Make asks
# ninja again when a libc header or the toolchain changed, and an image
# that links the runtimes is linked again only when the stamp moves -
# `make cxx-runtimes` builds them on their own, and `ARCH=x86_64` the other.
#
CXXRT      := build/cxx/$(ARCH)
CXXRT_LIBS := $(CXXRT)/lib/libc++.a $(CXXRT)/lib/libc++abi.a $(CXXRT)/lib/libunwind.a
# Asked for by name in every C++ image's link, so the unwinder's backtrace
# is in it: `abort` reaches for it weakly (`runtime/libc/malloc.c`) to say
# the whole chain, and a weak reference never pulls an archive's member.
CXXRT_UNWIND := -Wl,--undefined=_Unwind_Backtrace -Wl,--undefined=_Unwind_GetIP

.PHONY: cxx-runtimes
cxx-runtimes: $(CXXRT)/.built

$(CXXRT_LIBS): $(CXXRT)/.built

$(CXXRT)/.built: runtime/cxx/kosmos.cmake runtime/cxx/runtimes.cmake \
                 tools/cxx_source.py $(wildcard runtime/patches/cxx/*.patch) \
                 $(wildcard runtime/include/*.h runtime/include/sys/*.h) \
                 $(wildcard runtime/posix/include/*.h runtime/posix/include/sys/*.h)
	@# The options and the toolchain are an initial cache, read only when
	@# CMake configures: a change to either starts this build again, or an
	@# old one keeps what it was configured with (threads off, W4a).
	@# `.configured` is written only by a fresh configure - CMake rewrites
	@# its own files when it regenerates, so their dates say nothing.
	@if [ ! -f $(CXXRT)/.configured ] || [ runtime/cxx/runtimes.cmake -nt $(CXXRT)/.configured ] \
	        || [ runtime/cxx/kosmos.cmake -nt $(CXXRT)/.configured ]; then rm -rf $(CXXRT); fi
	@mkdir -p $(CXXRT)
	@# From the vendored runtimes with `runtime/patches/cxx/` in them
	@# (`tools/cxx_source.py`), cut again only when either changed.
	python3 tools/cxx_source.py
	@if [ ! -f $(CXXRT)/build.ninja ]; then \
	    cmake -G Ninja -S build/cxx/tree/runtimes -B $(CXXRT) -Wno-author \
	        -C runtime/cxx/runtimes.cmake \
	        -DCMAKE_TOOLCHAIN_FILE=$(CURDIR)/runtime/cxx/kosmos.cmake \
	        -DKOSMOS_ARCH=$(ARCH) -DKOSMOS_ROOT=$(CURDIR) > $(CXXRT)/cmake.log \
	    || { cat $(CXXRT)/cmake.log; exit 1; }; touch $(CXXRT)/.configured; fi
	ninja -C $(CXXRT) --quiet
	@touch $@

#
# **A program's own image** (`docs/elf.md` step 3): the system's objects and
# the kit it brings, linked as `init.elf` is. Nothing is compiled twice - a
# kit it brings is declared weak in `sys_user.c`, so that file is the same
# in every image - and an image costs a link. `apptest` is the loader's test
# kit, in no image but this one; the build says so every time it links it,
# because a kit that leaked into the system's image would make the loader's
# test pass without the loader.
#
APPTEST_OBJS := $(UBUILD)/user/kits/apptest/apptest.c.o $(UBUILD)/user/kits/apptest/apptest_tls.c.o

$(UBUILD)/apps/apptest.elf: $(USER_OBJS) $(APPTEST_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(APPTEST_OBJS) -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_apptest_kit$$' \
	    || { echo "apps: apptest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_apptest_kit$$' \
	    || { echo "apps: the system's image has the loader's test kit in it"; rm -f $@; exit 1; }

# **Random input for every system call** (`docs/security.md` X1), in an image
# of its own as the loader's test is.
SYSCALLTEST_OBJS := $(UBUILD)/user/kits/syscalltest/syscalltest.c.o

$(UBUILD)/apps/syscalltest.elf: $(USER_OBJS) $(SYSCALLTEST_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(SYSCALLTEST_OBJS) -o $@ $(LIBS)

#
# **C++'s image** (`docs/webkit.md` W1d): the system's objects, the test kit
# in C++ and its door in C, and the runtimes `cxx-runtimes` builds - linked
# by GCC as every image is, since clang's objects and GCC's meet at the ELF
# ABI. The C++ is compiled by clang against libc++'s headers first and then
# Kosmos's libc, the order libc++ needs: its `<cstdlib>` includes the C
# library's `<stdlib.h>` after itself. The runtimes as a group, since each
# of the three calls into the others. `-z noexecstack`: clang's objects say their stack
# is not executable and GCC's bare-metal ones say nothing, and GNU ld warns
# at the difference; Kosmos's loader reads no such flag either way.
#
CXXRT_TRIPLE := $(if $(filter x86_64,$(ARCH)),x86_64,aarch64)-unknown-none-elf
CXXFLAGS_KOSMOS := --target=$(CXXRT_TRIPLE) -std=c++20 -O2 -g \
                   -Wall -Wextra -Werror -fno-stack-protector \
                   -ffunction-sections -fdata-sections \
                   -nostdinc -nostdinc++ -isystem $(CXXRT)/include/c++/v1 \
                   -isystem runtime/posix/include \
                   -isystem $(shell /opt/homebrew/opt/llvm/bin/clang -print-resource-dir)/include \
                   -isystem runtime/include -isystem user/include \
                   -DKOSMOS_USER -DKOSMOS_USER_BASE=$(USER_BASE) -D__kosmos__

$(UBUILD)/%.cpp.o: %.cpp $(CXXRT)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -c $< -o $@

CXXTEST_OBJS := $(UBUILD)/user/kits/cxxtest/cxxtest.cpp.o $(UBUILD)/user/kits/cxxtest/cxxtest_kit.c.o

$(UBUILD)/apps/cxxtest.elf: $(USER_OBJS) $(CXXTEST_OBJS) $(POSIX_OBJS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(CXXTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_cxxtest_kit$$' \
	    || { echo "apps: cxxtest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_cxxtest_kit$$' \
	    || { echo "apps: the system's image has C++'s test kit in it"; rm -f $@; exit 1; }

#
# **ICU** (`docs/w4.md` W4b): its `common` and `i18n` as `tools/icu_build.py`
# compiles them - from source fetched and held to its sum
# (`tools/upstream.py`), never committed - and its data as an object the
# image carries. Run again when the script, the runtimes or a header ICU
# compiles against changed; the script itself compiles everything again
# when a define or a header did, and only what moved otherwise.
#
ICU_SRC  := build/upstream/icu/icu/source
ICU_DIR  := build/icu/$(ARCH)
ICU_LIBS := $(ICU_DIR)/libicui18n.a $(ICU_DIR)/libicuuc.a $(ICU_DIR)/icudata.o
ICU_DEFS := -DU_STATIC_IMPLEMENTATION -DU_DISABLE_RENAMING=1 -DU_USING_ICU_NAMESPACE=0

$(ICU_DIR)/.built: tools/icu_build.py tools/upstream.py $(CXXRT)/.built \
                   $(wildcard runtime/include/*.h runtime/posix/include/*.h runtime/ports/icu/include/*.h)
	@mkdir -p $(ICU_DIR)
	@python3 tools/icu_build.py $(ARCH) > $(ICU_DIR)/build.log 2>&1 \
	    || { cat $(ICU_DIR)/build.log; exit 1; }
	@touch $@

$(ICU_LIBS): $(ICU_DIR)/.built

#
# **ICU's test image**: the system's objects, `icutest.cpp` and its door, the
# POSIX layer, ICU and the C++ runtimes - one group, since ICU calls libc++
# and libc++ the layer. ICU's headers as system headers, so its warnings
# are not ours.
#
ICUTEST_OBJS := $(UBUILD)/user/kits/icutest/icutest.cpp.o $(UBUILD)/user/kits/icutest/icutest_kit.c.o

$(UBUILD)/user/kits/icutest/icutest.cpp.o: user/kits/icutest/icutest.cpp $(CXXRT)/.built $(ICU_DIR)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) $(ICU_DEFS) \
	    -isystem $(ICU_SRC)/common -isystem $(ICU_SRC)/i18n -c $< -o $@

$(UBUILD)/apps/icutest.elf: $(USER_OBJS) $(ICUTEST_OBJS) $(POSIX_OBJS) $(ICU_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(ICUTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(ICU_LIBS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_icutest_kit$$' \
	    || { echo "apps: icutest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_icutest_kit$$' \
	    || { echo "apps: the system's image has ICU's test kit in it"; rm -f $@; exit 1; }

#
# **WTF and bmalloc** (`docs/w4.md` W4c): WebKit's foundation, from the
# release fetched and held to its sum, with `runtime/patches/webkit/`
# applied - `tools/webkit_build.py` cuts the copy, configures it with CMake
# and has ninja build it, each step only when what it stands on moved, so
# this rule runs the script whenever anything it reads is newer and the
# script decides how little to do.
#
WEBKIT_DIR  := build/webkit/$(ARCH)
WEBKIT_LIBS := $(WEBKIT_DIR)/lib/libWTF.a $(WEBKIT_DIR)/lib/libbmalloc.a
JSC_LIBS    := $(WEBKIT_DIR)/lib/libJavaScriptCore.a $(WEBKIT_DIR)/lib/libJavaScriptCoreJIT.a

$(WEBKIT_DIR)/.built: tools/webkit_build.py tools/upstream.py runtime/cxx/jsc.cmake \
                      runtime/cxx/kosmos.cmake $(CXXRT)/.built $(ICU_DIR)/.built \
                      build/w5/$(ARCH)/.built \
                      $(wildcard runtime/patches/webkit/*.patch) \
                      $(shell find runtime/ports/webkit -type f 2>/dev/null) \
                      $(wildcard runtime/include/*.h runtime/include/sys/*.h \
                                 runtime/posix/include/*.h runtime/posix/include/*/*.h)
	@mkdir -p $(WEBKIT_DIR)
	@python3 tools/webkit_build.py $(ARCH) > build/webkit-$(ARCH).log 2>&1 \
	    || { tail -60 build/webkit-$(ARCH).log; exit 1; }
	@touch $@

$(WEBKIT_LIBS) $(JSC_LIBS): $(WEBKIT_DIR)/.built

#
# **WTF's test image**: `wtftest.cpp` and its door, the POSIX layer, WTF,
# bmalloc, ICU - which WTF's text calls - and the C++ runtimes, one group.
# Compiled as WTF was: C++23, no exceptions, no RTTI, libc++'s hardening,
# and the build's own `cmakeconfig.h` first, so the headers and the
# library agree on every ENABLE_. WTF's headers are system headers, so
# their warnings are WebKit's.
#
# **What code using WebKit's headers is compiled with**, the same as WebKit
# was: its `cmakeconfig.h` for every ENABLE_ and USE_, and the port's own
# define, which `OptionsKosmos.cmake` gives WebKit's and nothing gives
# ours - without it, `PLATFORM(KOSMOS)` would be true in the library and
# false in its callers (`docs/w6.md` W6a). `WEBKIT_PORT_DEFINE=` on the
# command line is the control: `x86-wtf` then reads `port=none`.
WEBKIT_PORT_DEFINE ?= -DBUILDING_KOSMOS__=1
WEBKIT_USER_FLAGS := -include cstdlib -include $(WEBKIT_DIR)/cmakeconfig.h -DBUILDING_WITH_CMAKE=1 \
    $(WEBKIT_PORT_DEFINE) \
    -DSTATICALLY_LINKED_WITH_WTF -DSTATICALLY_LINKED_WITH_bmalloc \
    -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE -DNDEBUG

WTFTEST_OBJS := $(UBUILD)/user/kits/wtftest/wtftest.cpp.o $(UBUILD)/user/kits/wtftest/wtftest_kit.c.o

$(UBUILD)/user/kits/wtftest/wtftest.cpp.o: user/kits/wtftest/wtftest.cpp $(WEBKIT_DIR)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++23 -fno-exceptions -fno-rtti \
	    $(WEBKIT_USER_FLAGS) \
	    -isystem build/webkit/src/Source/WTF -isystem $(WEBKIT_DIR)/bmalloc/Headers \
	    -isystem $(ICU_DIR)/include -c $< -o $@

$(UBUILD)/apps/wtftest.elf: $(USER_OBJS) $(WTFTEST_OBJS) $(POSIX_OBJS) $(WEBKIT_LIBS) $(ICU_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(WTFTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(WEBKIT_LIBS) $(ICU_LIBS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_wtftest_kit$$' \
	    || { echo "apps: wtftest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_wtftest_kit$$' \
	    || { echo "apps: the system's image has WTF's test kit in it"; rm -f $@; exit 1; }

#
# **JavaScriptCore's image** (`docs/w4.md` W4d): `jsc.elf`, installed in
# `/Home/Apps/JSC` beside `jsc.lua` - the engine, driven through its public
# C API by `jsc_kosmos.cpp`, with WTF, bmalloc, ICU and its data, the POSIX
# layer and the C++ runtimes, one group. Compiled as `wtftest.cpp` is, with
# the engine's API headers beside WTF's.
#
JSC_OBJS := $(UBUILD)/user/installed/JSC/jsc_kosmos.cpp.o $(UBUILD)/user/installed/JSC/jsc_kit.c.o

$(UBUILD)/user/installed/JSC/jsc_kosmos.cpp.o: user/installed/JSC/jsc_kosmos.cpp $(WEBKIT_DIR)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++23 -fno-exceptions -fno-rtti \
	    $(WEBKIT_USER_FLAGS) \
	    -isystem build/webkit/src/Source/WTF -isystem $(WEBKIT_DIR)/bmalloc/Headers \
	    -isystem $(WEBKIT_DIR)/JavaScriptCore/Headers \
	    -isystem $(WEBKIT_DIR)/JavaScriptCore/PrivateHeaders \
	    -isystem $(ICU_DIR)/include -c $< -o $@

$(UBUILD)/apps/jsc.elf: $(USER_OBJS) $(JSC_OBJS) $(POSIX_OBJS) $(JSC_LIBS) $(WEBKIT_LIBS) $(ICU_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(JSC_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(JSC_LIBS) $(WEBKIT_LIBS) $(ICU_LIBS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_jsc_kit$$' \
	    || { echo "apps: jsc.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_jsc_kit$$' \
	    || { echo "apps: the system's image has JavaScriptCore in it"; rm -f $@; exit 1; }

#
# **The POSIX layer** (`docs/w3.md`): `runtime/posix/`, for ported code only.
# Its headers are on the include path of what links it and of nothing else,
# so no Kosmos kit, server or application can include `<pthread.h>` by
# accident (`design.md` §17.3). `posixtest.elf` holds it, as `cxxtest.elf`
# holds C++, and the system's image must not have it.
#
# (`POSIX_SRCS` and the rest are above, with the C++ runtimes, which need them.)
POSIXTEST_OBJS := $(UBUILD)/user/kits/posixtest/posixtest.c.o \
                  $(UBUILD)/user/kits/posixtest/storagetest.c.o \
                  $(UBUILD)/user/kits/posixtest/sockettest.c.o \
                  $(UBUILD)/user/kits/posixtest/posixtest_kit.c.o

$(POSIX_OBJS) $(UBUILD)/user/kits/posixtest/posixtest.c.o $(UBUILD)/user/kits/posixtest/storagetest.c.o \
$(UBUILD)/user/kits/posixtest/sockettest.c.o: $(UBUILD)/%.c.o: %.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/apps/posixtest.elf: $(USER_OBJS) $(POSIXTEST_OBJS) $(POSIX_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(POSIXTEST_OBJS) $(POSIX_OBJS) -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_posixtest_kit$$' \
	    || { echo "apps: posixtest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (pthread_create|mmap)$$' \
	    || { echo "apps: the system's image has the POSIX layer in it"; rm -f $@; exit 1; }

#
# **W5's libraries** (`docs/w5.md`): zlib, libpng, libjpeg-turbo and
# libwebp from their releases, fetched and held to their sums
# (`tools/upstream.py`), each built by its own CMake into a static library
# (`tools/w5_build.py`), which runs whenever anything it reads is newer and
# leaves the rest to ninja.
#
W5_DIR  := build/w5/$(ARCH)/install
W5_LIBS := $(W5_DIR)/lib/libwebpmux.a $(W5_DIR)/lib/libwebp.a $(W5_DIR)/lib/libsharpyuv.a $(W5_DIR)/lib/libpng.a \
           $(W5_DIR)/lib/libjpeg.a $(W5_DIR)/lib/libz.a
W5_TEXT_LIBS := $(W5_DIR)/lib/libharfbuzz.a $(W5_DIR)/lib/libfreetype.a

build/w5/$(ARCH)/.built: tools/w5_build.py tools/upstream.py runtime/cxx/kosmos.cmake $(CXXRT)/.built \
                         $(ICU_DIR)/.built \
                         runtime/cxx/openssl-kosmos.conf \
                         $(wildcard runtime/include/*.h runtime/include/sys/*.h \
                                    runtime/posix/include/*.h runtime/posix/include/*/*.h \
                                    runtime/posix/refused/*.h runtime/posix/refused/*/*.h) \
                         $(filter $(UBUILD)/runtime/libc/% $(UBUILD)/user/init/%,$(USER_OBJS)) \
                         $(POSIX_OBJS)
	@mkdir -p build/w5/$(ARCH)
	@# The userland's objects are read for what the image defines: curl's
	@# configure is told which of the functions it asks about are missing
	@# (`w5_build.py`, `defined_symbols`).
	@KOSMOS_UBUILD=$(UBUILD) python3 tools/w5_build.py $(ARCH) > build/w5/$(ARCH)/build.log 2>&1 \
	    || { tail -60 build/w5/$(ARCH)/build.log; exit 1; }
	@touch $@

W5_XML_LIBS := $(W5_DIR)/lib/libxml2.a
W5_SSL_LIBS := $(W5_DIR)/lib/libssl.a $(W5_DIR)/lib/libcrypto.a
# curl decodes HTTP's `br` with Brotli since W5f (`docs/w5.md`), and
# speaks HTTP/2 with nghttp2 since 0.11.452.
W5_CURL_LIBS := $(W5_DIR)/lib/libcurltool.a $(W5_DIR)/lib/libcurl.a $(W5_DIR)/lib/libnghttp2.a \
                $(W5_DIR)/lib/libbrotlidec.a $(W5_DIR)/lib/libbrotlicommon.a

$(W5_LIBS) $(W5_TEXT_LIBS) $(W5_XML_LIBS) $(W5_SSL_LIBS) $(W5_CURL_LIBS): build/w5/$(ARCH)/.built

#
# **W5a's picture test** (`tools/run_pictures.py`): `picturetest.c` and its
# door, the POSIX layer it reads its pictures through, and the four
# libraries - in no image but its own.
#
PICTURETEST_OBJS := $(UBUILD)/user/kits/picturetest/picturetest.c.o \
                    $(UBUILD)/user/kits/picturetest/picturetest_kit.c.o

$(UBUILD)/user/kits/picturetest/picturetest.c.o: user/kits/picturetest/picturetest.c \
        user/kits/picturetest/picturetest.h build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem $(W5_DIR)/include -MMD -MP -c $< -o $@

$(UBUILD)/apps/picturetest.elf: $(USER_OBJS) $(PICTURETEST_OBJS) $(POSIX_OBJS) $(W5_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(PICTURETEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(W5_LIBS) -Wl,--end-group -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_picturetest_kit$$' \
	    || { echo "apps: picturetest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_picturetest_kit|png_create_read_struct|inflate)$$' \
	    || { echo "apps: the system's image has W5's libraries in it"; rm -f $@; exit 1; }

#
# **W5b's text test** (`tools/run_text.py`): `texttest.c` and its door, the
# POSIX layer it reads its fonts through, HarfBuzz and FreeType - FreeType
# reading PNG glyphs through libpng and compressed fonts through zlib - and
# the C++ runtimes HarfBuzz is compiled against; in no image but its own.
#
TEXTTEST_OBJS := $(UBUILD)/user/kits/texttest/texttest.c.o \
                 $(UBUILD)/user/kits/texttest/texttest_kit.c.o

$(UBUILD)/user/kits/texttest/texttest.c.o: user/kits/texttest/texttest.c \
        user/kits/texttest/texttest.h build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem $(W5_DIR)/include/harfbuzz \
	    -isystem $(W5_DIR)/include/freetype2 -MMD -MP -c $< -o $@

$(UBUILD)/apps/texttest.elf: $(USER_OBJS) $(TEXTTEST_OBJS) $(POSIX_OBJS) $(W5_TEXT_LIBS) $(W5_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(TEXTTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(W5_TEXT_LIBS) $(W5_LIBS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_texttest_kit$$' \
	    || { echo "apps: texttest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_texttest_kit|hb_shape|FT_Init_FreeType)$$' \
	    || { echo "apps: the system's image has HarfBuzz or FreeType in it"; rm -f $@; exit 1; }

#
# **W5f's format test** (`tools/run_formats.py`): `formattest.cpp` and its
# door, the POSIX layer it reads its files through, Brotli, woff2, and
# libavif on dav1d - the web's other formats (`docs/w5.md`) - and the C++
# runtimes woff2 is compiled against; in no image but its own.
#
W5F_LIBS := $(W5_DIR)/lib/libavif.a $(W5_DIR)/lib/libdav1d.a $(W5_DIR)/lib/libwoff2dec.a \
            $(W5_DIR)/lib/libwoff2common.a $(W5_DIR)/lib/libbrotlidec.a \
            $(W5_DIR)/lib/libbrotlienc.a $(W5_DIR)/lib/libbrotlicommon.a
FORMATTEST_OBJS := $(UBUILD)/user/kits/formattest/formattest.cpp.o \
                   $(UBUILD)/user/kits/formattest/formattest_kit.c.o

$(W5F_LIBS): build/w5/$(ARCH)/.built

$(UBUILD)/user/kits/formattest/formattest.cpp.o: user/kits/formattest/formattest.cpp \
        user/kits/formattest/formattest.h build/w5/$(ARCH)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++17 -fno-exceptions -fno-rtti \
	    -isystem $(W5_DIR)/include -c $< -o $@

$(UBUILD)/apps/formattest.elf: $(USER_OBJS) $(FORMATTEST_OBJS) $(POSIX_OBJS) $(W5F_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(FORMATTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(W5F_LIBS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_project_kit$$' \
	    || { echo "apps: formattest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_project_kit|dav1d_open|avifDecoderCreate)$$' \
	    || { echo "apps: the system's image has W5f's libraries in it"; rm -f $@; exit 1; }

#
# **The Media Kit** (`docs/media.md` M1, `tools/run_mediakit.py`):
# `user/kits/media/` on FFmpeg built whole, with its assembly, and dav1d -
# `tools/w5_build.py`'s `ffmpeg` - and `mediatest.c`, which holds it to
# this Mac, in no image but `mediatest.elf` yet. JetSki's image is the
# kit's first user (M2). The vendored closure of H.264 and AAC that the
# system's image carried (`FFMPEG=1`) went in M6d, once Video had moved
# here (M6c): this is the one FFmpeg in the tree.
#
FFMPEG_W5_LIBS := $(W5_DIR)/lib/libavformat.a $(W5_DIR)/lib/libavcodec.a \
                  $(W5_DIR)/lib/libswresample.a $(W5_DIR)/lib/libavutil.a \
                  $(W5_DIR)/lib/libdav1d.a
MEDIA_OBJS     := $(UBUILD)/user/kits/media/media.c.o
MEDIATEST_OBJS := $(UBUILD)/user/kits/mediatest/mediatest.c.o \
                  $(UBUILD)/user/kits/mediatest/mediatest_kit.c.o

$(FFMPEG_W5_LIBS): build/w5/$(ARCH)/.built

# FFmpeg's headers are its install's, and they are only these files'.
$(MEDIA_OBJS) $(MEDIATEST_OBJS): UCFLAGS += -isystem $(W5_DIR)/include -Iuser/kits/media
$(MEDIA_OBJS) $(MEDIATEST_OBJS): build/w5/$(ARCH)/.built

$(UBUILD)/apps/mediatest.elf: $(USER_OBJS) $(MEDIA_OBJS) $(MEDIATEST_OBJS) $(POSIX_OBJS) $(FFMPEG_W5_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(MEDIA_OBJS) $(MEDIATEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(FFMPEG_W5_LIBS) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_project_kit$$' \
	    || { echo "apps: mediatest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (avformat_open_input|dav1d_open)$$' \
	    || { echo "apps: the system's image has FFmpeg built whole in it"; rm -f $@; exit 1; }

#
# **`media.elf`, the media family's image** (`docs/media.md` M6): the Media
# Kit and its Lua door, `/Kosmos/Kits/media`, on FFmpeg built whole - the
# image Video and `listen` name with `-- kosmos: image media`, kept in
# /Home/System/Media and seen as /Kosmos/Media (`tools/installed.py`), and
# the one the new Music, Cut and Paint will run in. Like every image `make
# apps` links it is `FULL=0`'s userland. (Until M6d the system's image
# carried a vendored closure of FFmpeg's H.264 and AAC, and this kept the
# two apart.)
#
MEDIAKIT_OBJS := $(MEDIA_OBJS) $(UBUILD)/user/kits/media/media_kosmos.c.o

# Paint's and Cut's per-pixel C (`docs/photoedit.md` P0, P1): the family's
# image carries it, so the system's image does not. Nothing calls it until
# the Canvas Kit's Lua door (P3); linked here, both architectures compile it
# with the userland's flags on every `make apps`.
PAINT_KIT_SRCS := user/kits/gfx/blendmode.c user/kits/gfx/resample.c \
                  user/kits/gfx/scopes.c user/kits/gfx/effects.c \
                  user/kits/gfx/grade.c user/kits/gfx/develop.c user/kits/canvas/canvas_core.c \
                  user/kits/brush/brush_core.c
PAINT_KIT_OBJS := $(patsubst %.c,$(UBUILD)/%.c.o,$(PAINT_KIT_SRCS))
MEDIAKIT_OBJS += $(PAINT_KIT_OBJS)
$(PAINT_KIT_OBJS): UCFLAGS += -Iuser/kits/gfx -Iuser/kits/canvas -Iuser/kits/brush

$(UBUILD)/user/kits/media/media_kosmos.c.o: UCFLAGS += -Iuser/kits/media -Iuser/kits/gfx

# **The Picture Kit** (`docs/photoedit.md` P2): every picture format read
# and three written, its Lua door `/Kosmos/Kits/picture`, on W5's libraries
# - libtiff, libpng, libjpeg-turbo, libwebp, libavif and dav1d - and skcms,
# vendored, built for the baseline transform only
# (`runtime/upstream/skcms/README.kosmos.md`). The family's image carries
# it, so Photo Viewer's V4 and Paint share one door. W5's libwebp is the
# whole library, the encoder with it; the system's image has the vendored
# decoder, and the decoder's own symbols resolve to that one first.
PICTURE_K_OBJS := $(patsubst %.c,$(UBUILD)/%.c.o,$(PICTURE_KIT_SRCS) user/kits/picture/picture_kosmos.c)
SKCMS_K_OBJS := $(UBUILD)/runtime/upstream/skcms/skcms.cc.o \
                $(UBUILD)/runtime/upstream/skcms/src/skcms_TransformBaseline.cc.o
PICTURE_W5_LIBS := $(W5_DIR)/lib/libtiff.a $(W5_DIR)/lib/libavif.a $(W5_DIR)/lib/libpng.a \
                   $(W5_DIR)/lib/libjpeg.a $(W5_DIR)/lib/libwebpdemux.a \
                   $(W5_DIR)/lib/libwebp.a $(W5_DIR)/lib/libsharpyuv.a $(W5_DIR)/lib/libz.a
# The Canvas Kit's Lua door (P3), on the core above and the Picture Kit's
# pictures; its `.tiles` deflated by miniz, which the userland carries.
CANVAS_K_OBJS := $(UBUILD)/user/kits/canvas/canvas_kosmos.c.o
MEDIAKIT_OBJS += $(PICTURE_K_OBJS) $(SKCMS_K_OBJS) $(CANVAS_K_OBJS)
$(CANVAS_K_OBJS): UCFLAGS += -Iuser/kits/canvas -Iuser/kits/gfx -Iuser/kits/picture -Iuser/kits/brush
$(CANVAS_K_OBJS): user/kits/canvas/canvas_core.h user/kits/canvas/canvas.h user/kits/picture/picture_lua.h \
                  user/kits/brush/brush_core.h
$(PICTURE_W5_LIBS): build/w5/$(ARCH)/.built
$(PICTURE_K_OBJS): UCFLAGS += -isystem $(W5_DIR)/include -I$(SKCMS_DIR) -Iuser/kits/picture -Iuser/kits/gfx
$(PICTURE_K_OBJS): $(PICTURE_KIT_HDRS) user/kits/picture/picture_lua.h build/w5/$(ARCH)/.built
$(SKCMS_K_OBJS): $(UBUILD)/%.cc.o: %.cc $(wildcard $(SKCMS_DIR)/src/*.h) $(CXXRT)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++17 -fno-exceptions -fno-rtti \
	    -ffp-contract=off -w -Wno-error -DSKCMS_FORCE_BASELINE -DSKCMS_DISABLE_HSW -DSKCMS_DISABLE_SKX -I$(SKCMS_DIR) -c $< -o $@

$(UBUILD)/apps/media.elf: $(USER_OBJS) $(MEDIAKIT_OBJS) $(POSIX_OBJS) $(FFMPEG_W5_LIBS) $(PICTURE_W5_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(MEDIAKIT_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(FFMPEG_W5_LIBS) $(PICTURE_W5_LIBS) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_media_kit$$' \
	    || { echo "apps: media.elf does not have its kit"; rm -f $@; exit 1; }
	@$(NM) $@ | grep -q ' T kosmos_picture_kit$$' && $(NM) $@ | grep -q ' T kosmos_canvas_kit$$' \
	    || { echo "apps: media.elf does not have the Picture and Canvas Kits"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_picture_kit|TIFFClientOpen|skcms_Parse)$$' \
	    || { echo "apps: the system's image has the Picture Kit in it"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_media_kit|avformat_open_input)$$' \
	    || { echo "apps: the system's image has the Media Kit in it"; rm -f $@; exit 1; }

#
# **`ntfs.elf`, the NTFS server's image** (`ntfsproto.h`, `docs/drives.md`
# *NTFS*): `libntfs-3g`, vendored untouched, built against the POSIX layer
# as ported code - its configuration `runtime/ports/ntfs-3g/kosmos/config.h`
# and what a Unix would have and Kosmos does not in `kosmos_ntfs.h`, forced
# in front of each file - with its device over the USB driver
# (`kosmos_volume.c`) and the server that answers the drive server
# (`user/servers/ntfs.c`), which includes neither. Kept in /Home/System/NTFS
# and started by init when it is there (`tools/installed.py`).
#
NTFS_K_CFLAGS := $(POSIX_CFLAGS) -isystem runtime/posix/refused -std=gnu11 -w -Wno-error \
                 -DHAVE_CONFIG_H -Iruntime/ports/ntfs-3g/kosmos -Iruntime/ports/ntfs-3g/include \
                 -I$(NTFS_UP)/include/ntfs-3g -include runtime/ports/ntfs-3g/kosmos_ntfs.h
NTFS_K_LIB_OBJS := $(patsubst %.c,$(UBUILD)/%.c.o,$(NTFS_LIB_SRCS))
NTFS_K_OBJS := $(NTFS_K_LIB_OBJS) $(UBUILD)/runtime/ports/ntfs-3g/kosmos_volume.c.o \
               $(UBUILD)/user/servers/ntfs.c.o

$(NTFS_K_LIB_OBJS) $(UBUILD)/runtime/ports/ntfs-3g/kosmos_volume.c.o: $(UBUILD)/%.c.o: %.c \
	        $(UFLAGS_FILE) runtime/ports/ntfs-3g/kosmos/config.h runtime/ports/ntfs-3g/kosmos_ntfs.h
	@mkdir -p $(dir $@)
	$(CC) $(NTFS_K_CFLAGS) $(UCFLAGS) -std=gnu11 -w -Wno-error -MMD -MP -c $< -o $@

$(UBUILD)/user/servers/ntfs.c.o: user/servers/ntfs.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/apps/ntfs.elf: $(USER_OBJS) $(NTFS_K_OBJS) $(POSIX_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(NTFS_K_OBJS) $(POSIX_OBJS) \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T ntfs_server$$' \
	    || { echo "apps: ntfs.elf does not have its server"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (ntfs_server|ntfs_device_mount)$$' \
	    || { echo "apps: the system's image has the NTFS server in it"; rm -f $@; exit 1; }

#
# **W5e's Skia test** (`tools/run_skia.py`): `skiatest.cpp` and its door,
# Skia as WebKit carries it (`libSkia.a`, built by WebKit's CMake beside
# WTF), drawing text through FreeType and decoding pictures through
# libpng and libjpeg-turbo, with the C++ runtimes; in no image but its
# own. Skia's headers are system headers, so their warnings are Skia's,
# and `skia_defines.h` is what its CMake declares PUBLIC.
#
SKIA_LIB := $(WEBKIT_DIR)/lib/libSkia.a
SKIATEST_OBJS := $(UBUILD)/user/kits/skiatest/skiatest.cpp.o \
                 $(UBUILD)/user/kits/skiatest/skiatest_kit.c.o

$(SKIA_LIB): $(WEBKIT_DIR)/.built

$(UBUILD)/user/kits/skiatest/skiatest.cpp.o: user/kits/skiatest/skiatest.cpp \
        user/kits/skiatest/skiatest.h user/kits/skiatest/skia_defines.h \
        $(WEBKIT_DIR)/.built build/w5/$(ARCH)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -fno-exceptions -fno-rtti \
	    -isystem build/webkit/src/Source/ThirdParty/skia \
	    -isystem $(W5_DIR)/include/freetype2 -c $< -o $@

$(UBUILD)/apps/skiatest.elf: $(USER_OBJS) $(SKIATEST_OBJS) $(POSIX_OBJS) $(SKIA_LIB) $(W5_TEXT_LIBS) $(W5_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(SKIATEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(SKIA_LIB) $(W5_TEXT_LIBS) $(W5_LIBS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_skiatest_kit$$' \
	    || { echo "apps: skiatest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_skiatest_kit|_ZN8SkCanvasC1Ev)$$' \
	    || { echo "apps: the system's image has Skia in it"; rm -f $@; exit 1; }

#
# **W5c's SQLite** (`docs/w5.md`): 3.54.1's amalgamation and, for its test,
# `fuzzcheck`, `speedtest1` and the extensions `fuzzcheck` links, from the
# source tree - both fetched and held to sqlite.org's SHA3-256
# (`tools/upstream.py`), compiled here unmodified, since SQLite has no
# CMake: one file is its build. Its options are `fuzzcheck`'s own, from
# `main.mk`, and Kosmos's (`SQLITE_KOSMOS`). The two programs' `main`s are
# renamed as they are compiled, and `exit` in everything beside the library
# is `posix_program_exit`, which returns to the kit: Kosmos's `exit` ends
# the process, and with it what the program printed before it gave up.
# `main.mk`'s `SQLITE_PRINTF_PRECISION_LIMIT=1000` is left out: it cuts
# `speedtest1`'s longest `CREATE TABLE` short, on this Mac as here.
#
SQLITE_AMAL := build/upstream/sqlite/sqlite-amalgamation-3540100
SQLITE_SRC  := build/upstream/sqlite-src/sqlite-src-3540100

build/upstream/sqlite/.unpacked: tools/upstream.py
	@python3 tools/upstream.py unpack sqlite > /dev/null
	@python3 tools/upstream.py unpack sqlite-src > /dev/null
	@touch $@

# Both builds of SQLite, the test's and WebKit's, have these. SQLite's own
# `unix` lock is `fcntl`'s, which `diskfs` keeps. There is no write-ahead
# log: its index is memory that processes share through a file, and the
# POSIX layer's `mmap` is private (`docs/w3.md`).
SQLITE_KOSMOS := -DSQLITE_THREADSAFE=1 -DHAVE_USLEEP=1 -DSQLITE_MAX_MMAP_SIZE=0 \
    -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_WAL

SQLITE_OPTS := -DSQLITE_OSS_FUZZ -DSQLITE_DECIMAL_MAX_DIGIT=1000 \
    -DSQLITE_ENABLE_BYTECODE_VTAB -DSQLITE_ENABLE_CARRAY -DSQLITE_ENABLE_DBPAGE_VTAB \
    -DSQLITE_ENABLE_DBSTAT_VTAB -DSQLITE_ENABLE_DESERIALIZE -DSQLITE_ENABLE_EXPLAIN_COMMENTS \
    -DSQLITE_ENABLE_FTS3_PARENTHESIS -DSQLITE_ENABLE_FTS4 -DSQLITE_ENABLE_FTS5 \
    -DSQLITE_ENABLE_GEOPOLY -DSQLITE_ENABLE_MATH_FUNCTIONS -DSQLITE_ENABLE_MEMSYS5 \
    -DSQLITE_ENABLE_NORMALIZE -DSQLITE_ENABLE_OFFSET_SQL_FUNC -DSQLITE_ENABLE_PERCENTILE \
    -DSQLITE_ENABLE_PREUPDATE_HOOK -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_SESSION \
    -DSQLITE_ENABLE_STMTVTAB -DSQLITE_ENABLE_UNKNOWN_SQL_FUNCTION -DSQLITE_ENABLE_STAT4 \
    -DSQLITE_ENABLE_STMT_SCANSTATUS -DSQLITE_JSON_MAX_DEPTH=500 -DSQLITE_MAX_MEMORY=50000000 \
    -DSQLITE_PRIVATE= -DSQLITE_STRICT_SUBTYPE=1 -DSQLITE_STATIC_RANDOMJSON \
    $(SQLITE_KOSMOS)

# The options are a file, rewritten when they change, which every object
# depends on - as `$(UFLAGS_FILE)` is for the rest - so changing one
# compiles SQLite again rather than linking the old objects.
SQLITE_OPTS_FILE := $(UBUILD)/w5c/options
SQLITE_OPTS_NOW := $(subst ',,$(SQLITE_OPTS)) -Dexit=posix_program_exit -Dmain=sqltest_*_main
$(shell mkdir -p $(UBUILD)/w5c; [ "$$(cat $(SQLITE_OPTS_FILE) 2>/dev/null)" = '$(SQLITE_OPTS_NOW)' ] \
        || printf '%s' '$(SQLITE_OPTS_NOW)' > $(SQLITE_OPTS_FILE))

SQLTEST_UPSTREAM := $(SQLITE_AMAL)/sqlite3.c \
    $(addprefix $(SQLITE_SRC)/test/,fuzzcheck.c ossfuzz.c fuzzinvariants.c vt02.c speedtest1.c) \
    $(addprefix $(SQLITE_SRC)/ext/recover/,dbdata.c sqlite3recover.c) \
    $(addprefix $(SQLITE_SRC)/ext/misc/,base64.c base85.c completion.c decimal.c diskused.c \
        ieee754.c randomjson.c regexp.c series.c shathree.c sha1.c stmtrand.c strdup.c)

SQLTEST_OBJS := $(patsubst %,$(UBUILD)/w5c/%.o,$(notdir $(SQLTEST_UPSTREAM))) \
                $(UBUILD)/user/kits/sqltest/sqltest.c.o $(UBUILD)/user/kits/sqltest/sqltest_kit.c.o

sqltest_main_fuzzcheck.c  := -Dmain=sqltest_fuzzcheck_main
sqltest_main_speedtest1.c := -Dmain=sqltest_speedtest1_main

define SQLTEST_RULE
$(UBUILD)/w5c/$(notdir $(1)).o: build/upstream/sqlite/.unpacked $(UFLAGS_FILE) \
        $(SQLITE_OPTS_FILE)
	@mkdir -p $$(dir $$@)
	$$(CC) $$(POSIX_CFLAGS) -I runtime/posix/refused $$(UCFLAGS) -w -I$(SQLITE_AMAL) -I$(SQLITE_SRC)/test \
	    -I$(SQLITE_SRC)/ext/recover $$(SQLITE_OPTS) $$(sqltest_main_$(notdir $(1))) \
    $(if $(filter sqlite3.c,$(notdir $(1))),,-Dexit=posix_program_exit) \
	    -c $(1) -o $$@
endef
$(foreach f,$(SQLTEST_UPSTREAM),$(eval $(call SQLTEST_RULE,$(f))))

$(UBUILD)/user/kits/sqltest/sqltest.c.o: user/kits/sqltest/sqltest.c user/kits/sqltest/sqltest.h \
        build/upstream/sqlite/.unpacked $(UFLAGS_FILE) $(SQLITE_OPTS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem $(SQLITE_AMAL) -MMD -MP -c $< -o $@

# Its door runs the programs through the POSIX layer (`posix_program.h`).
$(UBUILD)/user/kits/sqltest/sqltest_kit.c.o: user/kits/sqltest/sqltest_kit.c \
        user/kits/sqltest/sqltest.h runtime/posix/include/posix_program.h $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/apps/sqltest.elf: $(USER_OBJS) $(SQLTEST_OBJS) $(POSIX_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(SQLTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_sqltest_kit$$' \
	    || { echo "apps: sqltest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_sqltest_kit|sqlite3_open)$$' \
	    || { echo "apps: the system's image has SQLite in it"; rm -f $@; exit 1; }

#
# **W5c's libxml2 and libpsl** (`docs/w5.md`), and their test.
#
# libxml2 is built by its own CMake with the rest (`tools/w5_build.py`).
# libpsl has no CMake, and two files are its build, as SQLite's one is:
# `psl.c` with the list compiled in (`ENABLE_BUILTIN`, the table its
# tarball ships), and no IDN library - WebKit and curl hand it hosts
# already in ASCII, and it carries its own punycode for the list's.
#
LIBXML2_SRC := build/upstream/libxml2/libxml2-2.15.4
LIBPSL_SRC  := build/upstream/libpsl/libpsl-0.23.3

build/upstream/libpsl/.unpacked: tools/upstream.py
	@python3 tools/upstream.py unpack libpsl > /dev/null
	@touch $@

LIBPSL_FLAGS := -DENABLE_BUILTIN -DPACKAGE_VERSION='"0.23.3"' -I$(LIBPSL_SRC)/include -I$(LIBPSL_SRC)/src
LIBPSL_OBJS  := $(UBUILD)/w5c/psl/psl.c.o $(UBUILD)/w5c/psl/lookup_string_in_fixed_set.c.o

$(UBUILD)/w5c/psl/%.c.o: build/upstream/libpsl/.unpacked $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -w $(LIBPSL_FLAGS) -c $(LIBPSL_SRC)/src/$*.c -o $@

#
# **The test** (`tools/run_xml.py`): libxml2's `runtest.c` and libpsl's
# five tests, unmodified, their `main`s renamed and their `exit` brought
# back to the kit (`posix_program.h`), in no image but `xmltest.elf`.
# libpsl's are told where the guest keeps the list and its tests.
#
XMLTEST_PSL := /Home/apps/xml/psl
XMLTEST_PSL_FLAGS := -DPSL_FILE='"$(XMLTEST_PSL)/public_suffix_list.dat"' \
    -DPSL_TESTFILE='"$(XMLTEST_PSL)/tests.txt"' -DPSL_DAFSA='"$(XMLTEST_PSL)/psl.dafsa"' \
    -DPSL_ASCII_DAFSA='"$(XMLTEST_PSL)/psl_ascii.dafsa"' -DSRCDIR='"$(XMLTEST_PSL)"'

xmltest_main_test-is-public.c                   := xmltest_psl_is_public_main
xmltest_main_test-is-public-all.c               := xmltest_psl_is_public_all_main
xmltest_main_test-is-cookie-domain-acceptable.c := xmltest_psl_cookie_main
xmltest_main_test-is-public-builtin.c           := xmltest_psl_builtin_main
xmltest_main_test-registrable-domain.c          := xmltest_psl_registrable_main

XMLTEST_PSL_TESTS := test-is-public test-is-public-all test-is-cookie-domain-acceptable \
                     test-is-public-builtin test-registrable-domain

XMLTEST_OBJS := $(UBUILD)/w5c/xml/runtest.c.o \
                $(patsubst %,$(UBUILD)/w5c/xml/%.c.o,$(XMLTEST_PSL_TESTS)) \
                $(UBUILD)/user/kits/xmltest/xmltest_kit.c.o

$(UBUILD)/w5c/xml/runtest.c.o: build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -w -Ibuild/w5/$(ARCH)/libxml2 -I$(LIBXML2_SRC)/include \
	    -I$(LIBXML2_SRC) -Dmain=xmltest_runtest_main -Dexit=posix_program_exit \
	    -c $(LIBXML2_SRC)/runtest.c -o $@

$(UBUILD)/w5c/xml/test-%.c.o: build/upstream/libpsl/.unpacked $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -w $(LIBPSL_FLAGS) $(XMLTEST_PSL_FLAGS) \
	    -Dmain=$(xmltest_main_test-$*.c) -Dexit=posix_program_exit \
	    -c $(LIBPSL_SRC)/tests/test-$*.c -o $@

$(UBUILD)/user/kits/xmltest/xmltest_kit.c.o: user/kits/xmltest/xmltest_kit.c \
        runtime/posix/include/posix_program.h $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -MMD -MP -c $< -o $@

$(UBUILD)/apps/xmltest.elf: $(USER_OBJS) $(XMLTEST_OBJS) $(LIBPSL_OBJS) $(POSIX_OBJS) $(W5_XML_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(XMLTEST_OBJS) $(LIBPSL_OBJS) $(POSIX_OBJS) \
	    $(W5_XML_LIBS) -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_xmltest_kit$$' \
	    || { echo "apps: xmltest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_xmltest_kit|xmlReadMemory|psl_builtin)$$' \
	    || { echo "apps: the system's image has libxml2 or libpsl in it"; rm -f $@; exit 1; }

#
# **W5d's OpenSSL test** (`docs/w5.md`, `tools/run_ssl.py`): three of
# OpenSSL's own test programs - `evp_test`, `bntest` and `sslapitest` -
# and the test library they share, unmodified, in no image but
# `ssltest.elf`. Each program's `setup_tests`, `cleanup_tests` and
# `test_get_options` are renamed as it is compiled, and the kit holds the
# names the library calls and passes each call to the program running; the
# library's own defaults for two of them, which an archive would let a
# program override, are left out. `exit` comes back to the kit
# (`posix_program.h`), and `main` is the library's, renamed.
#
OPENSSL_SRC   := build/upstream/openssl/openssl-4.1.0
OPENSSL_BUILD := build/w5/$(ARCH)/openssl
SSLTEST_FLAGS := -w -I$(OPENSSL_BUILD)/include -I$(OPENSSL_BUILD)/apps/include \
    -I$(OPENSSL_SRC)/include -I$(OPENSSL_SRC)/apps/include \
    -I$(OPENSSL_SRC)/providers/common/include -I$(OPENSSL_SRC) -I$(OPENSSL_SRC)/test \
    -I$(OPENSSL_SRC)/test/mfail -isystem runtime/posix/refused -Dexit=posix_program_exit

SSLTEST_TESTUTIL := basic_output output driver tests cb stanza format_output load fake_random \
                    main testutil_init options provider apps_shims random helper compare

ssltest_rename_evp_test   := ssltest_evp
ssltest_rename_bntest     := ssltest_bn
ssltest_rename_sslapitest := ssltest_ssl

SSLTEST_OBJS := $(patsubst %,$(UBUILD)/w5d/testutil/%.c.o,$(SSLTEST_TESTUTIL)) \
                $(UBUILD)/w5d/mfail.c.o $(UBUILD)/w5d/opt.c.o \
                $(UBUILD)/w5d/evp_test.c.o $(UBUILD)/w5d/bntest.c.o $(UBUILD)/w5d/sslapitest.c.o \
                $(UBUILD)/w5d/helpers/ssltestlib.c.o $(UBUILD)/w5d/filterprov.c.o \
                $(UBUILD)/w5d/tls-provider.c.o \
                $(UBUILD)/user/kits/ssltest/ssltest_kit.c.o

$(UBUILD)/w5d/testutil/main.c.o: SSLTEST_MAIN := -Dmain=ssltest_testutil_main

$(UBUILD)/w5d/testutil/%.c.o: build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(SSLTEST_FLAGS) $(SSLTEST_MAIN) \
	    -c $(OPENSSL_SRC)/test/testutil/$*.c -o $@

$(UBUILD)/w5d/mfail.c.o: build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(SSLTEST_FLAGS) -c $(OPENSSL_SRC)/test/mfail/mfail.c -o $@

$(UBUILD)/w5d/opt.c.o: build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(SSLTEST_FLAGS) -c $(OPENSSL_SRC)/apps/lib/opt.c -o $@

$(UBUILD)/w5d/evp_test.c.o $(UBUILD)/w5d/bntest.c.o $(UBUILD)/w5d/sslapitest.c.o: \
        $(UBUILD)/w5d/%.c.o: build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(SSLTEST_FLAGS) \
	    -Dsetup_tests=$(ssltest_rename_$*)_setup_tests \
	    -Dcleanup_tests=$(ssltest_rename_$*)_cleanup_tests \
	    -Dtest_get_options=$(ssltest_rename_$*)_test_get_options \
	    -c $(OPENSSL_SRC)/test/$*.c -o $@

$(UBUILD)/w5d/helpers/ssltestlib.c.o $(UBUILD)/w5d/filterprov.c.o $(UBUILD)/w5d/tls-provider.c.o: \
        $(UBUILD)/w5d/%.c.o: build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(SSLTEST_FLAGS) -c $(OPENSSL_SRC)/test/$*.c -o $@

$(UBUILD)/user/kits/ssltest/ssltest_kit.c.o: user/kits/ssltest/ssltest_kit.c \
        runtime/posix/include/posix_program.h build/w5/$(ARCH)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(SSLTEST_FLAGS) -Wall -Werror -MMD -MP -c $< -o $@

$(UBUILD)/apps/ssltest.elf: $(USER_OBJS) $(SSLTEST_OBJS) $(POSIX_OBJS) $(W5_SSL_LIBS) $(W5_LIBS) \
                            $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(SSLTEST_OBJS) $(POSIX_OBJS) \
	    $(W5_SSL_LIBS) $(W5_DIR)/lib/libz.a -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_ssltest_kit$$' \
	    || { echo "apps: ssltest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_ssltest_kit|SSL_new|EVP_DigestInit)$$' \
	    || { echo "apps: the system's image has OpenSSL in it"; rm -f $@; exit 1; }

#
# **W5d's curl test** (`docs/w5.md`, `tools/run_curl.py`): curl's own
# program, compiled by curl's CMake and archived with its `main` renamed
# (`tools/w5_build.py`), on libcurl, OpenSSL, zlib and libpsl - in no image
# but `curltest.elf`.
#
CURLTEST_OBJS := $(UBUILD)/user/kits/curltest/curltest_kit.c.o

$(UBUILD)/user/kits/curltest/curltest_kit.c.o: user/kits/curltest/curltest_kit.c \
        runtime/posix/include/posix_program.h $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -Wall -Werror -MMD -MP -c $< -o $@

$(UBUILD)/apps/curltest.elf: $(USER_OBJS) $(CURLTEST_OBJS) $(LIBPSL_OBJS) $(POSIX_OBJS) \
                             $(W5_CURL_LIBS) $(W5_SSL_LIBS) $(W5_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(CURLTEST_OBJS) $(LIBPSL_OBJS) $(POSIX_OBJS) \
	    $(W5_CURL_LIBS) $(W5_SSL_LIBS) $(W5_DIR)/lib/libz.a -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_curltest_kit$$' \
	    || { echo "apps: curltest.elf does not have its kit"; rm -f $@; exit 1; }
	@$(NM) $@ | grep -q ' T curltest_curl_main$$' \
	    || { echo "apps: curltest.elf does not have curl's program"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_curltest_kit|curl_easy_init)$$' \
	    || { echo "apps: the system's image has curl in it"; rm -f $@; exit 1; }

#
# **W6b's EGL Kit** (`docs/w6.md`, Diego's decision of 13 November): EGL
# with no display, for WebCore, which links GL ES on every port. Its EGL
# is `egl_kosmos.c`; its GL ES is generated from the Khronos header WebKit
# carries (`tools/gles_unreached.py`), one function each that stops the
# process with its name - a caller that did not ask EGL for a display
# first. The headers are those in WebKit's ANGLE folder, in their form for
# no particular platform.
#
# **Twenty of those names are TinyGL's already** - `glEnable`, `glViewport`
# and the rest GL 1.1 and GL ES share - and TinyGL, the GL Kit, is in every
# image. Those are left to it, by what `nm` says its objects define rather
# than by reading C: in an image with no TinyGL context they reach a null
# one and fault, which stops the process as loudly, with an address
# instead of a name.
#
KHRONOS_INCLUDE := build/webkit/src/Source/ThirdParty/ANGLE/include
EGL_KIT_FLAGS := -isystem $(KHRONOS_INCLUDE) -DEGL_NO_PLATFORM_SPECIFIC_TYPES=1
EGL_KIT_OBJS := $(UBUILD)/user/kits/egl/egl_kosmos.c.o $(UBUILD)/user/kits/egl/gles_unreached.c.o

$(UBUILD)/user/kits/egl/egl_kosmos.c.o: user/kits/egl/egl_kosmos.c $(WEBKIT_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(EGL_KIT_FLAGS) -MMD -MP -c $< -o $@

TINYGL_OBJS := $(addprefix $(UBUILD)/,$(addsuffix .o,$(TINYGL_SRCS)))

$(UBUILD)/user/kits/egl/tinygl_defines.txt: $(TINYGL_OBJS)
	@mkdir -p $(dir $@)
	$(NM) --defined-only $(TINYGL_OBJS) | awk '$$2 == "T" { print $$3 }' | sort -u > $@

$(UBUILD)/user/kits/egl/gles_unreached.c: tools/gles_unreached.py $(WEBKIT_DIR)/.built \
        $(UBUILD)/user/kits/egl/tinygl_defines.txt
	@mkdir -p $(dir $@)
	python3 tools/gles_unreached.py $(KHRONOS_INCLUDE)/GLES3/gl32.h $@ \
	    $(UBUILD)/user/kits/egl/tinygl_defines.txt

$(UBUILD)/user/kits/egl/gles_unreached.c.o: $(UBUILD)/user/kits/egl/gles_unreached.c $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(EGL_KIT_FLAGS) -c $< -o $@

#
# **SQLite as WebKit uses it** (W6b): the same amalgamation as W5c's test,
# compiled as an application's library rather than as its fuzzer's - no
# memory ceiling, no fuzzing hooks, no test-only virtual tables.
#
WEBKIT_SQLITE_OBJ := $(UBUILD)/w6/sqlite3.c.o

$(WEBKIT_SQLITE_OBJ): build/upstream/sqlite/.unpacked $(UFLAGS_FILE) $(SQLITE_OPTS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) -I runtime/posix/refused $(UCFLAGS) -w $(SQLITE_KOSMOS) \
	    -c $(SQLITE_AMAL)/sqlite3.c -o $@

#
# **W6b's WebCore test** (`tools/run_webcore.py`): `webcoretest.cpp` and
# its door - pages laid out by WebCore with no window and their render
# trees said - with everything WebCore stands on, one group: PAL,
# JavaScriptCore, Skia, WTF and bmalloc; curl, OpenSSL, libxml2, libpsl,
# SQLite, HarfBuzz with its ICU, FreeType and the picture libraries (W5);
# ICU; the EGL Kit; the C++ runtimes. In no image but its own. Compiled
# as WebCore was: its `cmakeconfig.h`, the libraries it is linked with
# named static, Skia's public defines (`skia_defines.h`, held to Skia's
# CMake by `x86-skia`) and EGL's for no particular platform.
#
# WebCore's media engine stands on the Media Kit and FFmpeg under it
# (`docs/media.md` M2), so every image with WebCore in it links both.
#
# WebCore is five libraries: its own, and the four object libraries
# `webkit_build.py` archives - style, DOM and rendering, bindings, inspector.
WEBCORE_LIBS := $(WEBKIT_DIR)/lib/libWebCore.a $(WEBKIT_DIR)/lib/libWebCoreStyle.a \
    $(WEBKIT_DIR)/lib/libWebCoreDOMAndRendering.a $(WEBKIT_DIR)/lib/libWebCoreJSBindings.a \
    $(WEBKIT_DIR)/lib/libWebCoreInspector.a $(WEBKIT_DIR)/lib/libPAL.a
WEBCORETEST_OBJS := $(UBUILD)/user/kits/webcoretest/webcoretest.cpp.o \
                    $(UBUILD)/user/kits/webcoretest/webcoretest_kit.c.o
WEBCORE_W5_LIBS := $(W5_DIR)/lib/libcurl.a $(W5_DIR)/lib/libnghttp2.a $(W5_SSL_LIBS) $(W5_XML_LIBS) \
    $(W5_DIR)/lib/libharfbuzz-icu.a $(W5_TEXT_LIBS) $(W5_DIR)/lib/libwebpdemux.a $(W5_LIBS) \
    $(W5F_LIBS) $(MEDIA_OBJS) $(FFMPEG_W5_LIBS)

$(WEBCORE_LIBS): $(WEBKIT_DIR)/.built

$(UBUILD)/user/kits/webcoretest/webcoretest.cpp.o: user/kits/webcoretest/webcoretest.cpp \
        user/kits/webcoretest/webcoretest.h user/kits/skiatest/skia_defines.h \
        $(WEBKIT_DIR)/.built build/w5/$(ARCH)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++23 -fno-exceptions -fno-rtti \
	    $(WEBKIT_USER_FLAGS) -include user/kits/skiatest/skia_defines.h \
	    -DSTATICALLY_LINKED_WITH_JavaScriptCore -DSTATICALLY_LINKED_WITH_PAL \
	    -DSTATICALLY_LINKED_WITH_WebCore $(EGL_KIT_FLAGS) \
	    -isystem $(WEBKIT_DIR)/WTF/Headers -isystem $(WEBKIT_DIR)/bmalloc/Headers \
	    -isystem $(WEBKIT_DIR)/JavaScriptCore/Headers -isystem $(WEBKIT_DIR)/JavaScriptCore/PrivateHeaders \
	    -isystem $(WEBKIT_DIR)/PAL/Headers -isystem $(WEBKIT_DIR)/WebCore/PrivateHeaders \
	    -isystem $(WEBKIT_DIR)/WebCore/PrivateHeaders/WebCore \
	    -isystem $(WEBKIT_DIR)/Skia/Headers/top -isystem $(WEBKIT_DIR)/Skia/Headers/mod \
	    -isystem build/webkit/src/Source/ThirdParty/skia \
	    -isystem $(ICU_DIR)/include -isystem $(W5_DIR)/include/harfbuzz \
	    -isystem $(W5_DIR)/include/freetype2 -c $< -o $@

# **Whom WebKit's network trusts** (`docs/w7.md` W7b): Mozilla's roots, the
# file the TLS Kit's anchors are made from, as the bytes curl is handed
# (`CurlSSLHandleKosmos.cpp`). Every image with WebCore in it carries them.
CA_ROOTS_OBJ := $(UBUILD)/ca_roots.c.o

$(GEN)/ca/ca_roots.c: assets/ca/cacert.pem tools/roots2c.py
	@mkdir -p $(dir $@)
	python3 tools/roots2c.py $< $@

$(CA_ROOTS_OBJ): $(GEN)/ca/ca_roots.c
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -c $< -o $@

$(UBUILD)/apps/webcoretest.elf: $(USER_OBJS) $(WEBCORETEST_OBJS) $(CA_ROOTS_OBJ) $(POSIX_OBJS) $(WEBCORE_LIBS) $(JSC_LIBS) \
        $(SKIA_LIB) $(WEBKIT_LIBS) $(WEBCORE_W5_LIBS) $(ICU_LIBS) $(LIBPSL_OBJS) $(WEBKIT_SQLITE_OBJ) \
        $(EGL_KIT_OBJS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(WEBCORETEST_OBJS) $(CA_ROOTS_OBJ) $(POSIX_OBJS) \
	    -Wl,--start-group $(WEBCORE_LIBS) $(JSC_LIBS) $(SKIA_LIB) $(WEBKIT_LIBS) $(WEBCORE_W5_LIBS) \
	    $(ICU_LIBS) $(LIBPSL_OBJS) $(WEBKIT_SQLITE_OBJ) $(EGL_KIT_OBJS) $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_webcoretest_kit$$' \
	    || { echo "apps: webcoretest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_webcoretest_kit|eglGetDisplay)$$' \
	    || { echo "apps: the system's image has WebCore or the EGL Kit in it"; rm -f $@; exit 1; }

#
# **W7a's WebKit2 test** (`tools/run_webkit2.py`, `docs/w7.md`): a UI
# process with no window, and the web and network processes it starts,
# which are this image again in their roles. WebCore's test's group, with
# WebKit2's four parts before it: what is shared, and each process's own.
#
WEBKIT2_LIBS := $(WEBKIT_DIR)/lib/libWebKit.a $(WEBKIT_DIR)/lib/libWebKitUIProcess.a \
    $(WEBKIT_DIR)/lib/libWebKitWebProcess.a $(WEBKIT_DIR)/lib/libWebKitNetworkProcess.a \
    $(WEBKIT_DIR)/lib/libWebKitShared.a
WEBKIT2TEST_OBJS := $(UBUILD)/user/kits/webkit2test/webkit2test.cpp.o \
                    $(UBUILD)/user/kits/webkit2test/webkit2test_kit.c.o

$(WEBKIT2_LIBS): $(WEBKIT_DIR)/.built

$(UBUILD)/user/kits/webkit2test/webkit2test.cpp.o: user/kits/webkit2test/webkit2test.cpp \
        user/kits/webkit2test/webkit2test.h $(WEBKIT_DIR)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++23 -fno-exceptions -fno-rtti \
	    $(WEBKIT_USER_FLAGS) \
	    -isystem $(WEBKIT_DIR)/WTF/Headers -isystem $(WEBKIT_DIR)/bmalloc/Headers \
	    -isystem $(WEBKIT_DIR)/WebKit/Headers -isystem $(ICU_DIR)/include \
	    -isystem user/include -iquote kernel -c $< -o $@

$(UBUILD)/apps/webkit2test.elf: $(USER_OBJS) $(WEBKIT2TEST_OBJS) $(CA_ROOTS_OBJ) $(POSIX_OBJS) $(WEBKIT2_LIBS) \
        $(WEBCORE_LIBS) $(JSC_LIBS) $(SKIA_LIB) $(WEBKIT_LIBS) $(WEBCORE_W5_LIBS) $(ICU_LIBS) \
        $(LIBPSL_OBJS) $(WEBKIT_SQLITE_OBJ) $(EGL_KIT_OBJS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(WEBKIT2TEST_OBJS) $(CA_ROOTS_OBJ) $(POSIX_OBJS) \
	    -Wl,--start-group $(WEBKIT2_LIBS) $(WEBCORE_LIBS) $(JSC_LIBS) $(SKIA_LIB) $(WEBKIT_LIBS) \
	    $(WEBCORE_W5_LIBS) $(ICU_LIBS) $(LIBPSL_OBJS) $(WEBKIT_SQLITE_OBJ) $(EGL_KIT_OBJS) \
	    $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_webkit2test_kit$$' \
	    || { echo "apps: webkit2test.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_webkit2test_kit|kosmos_webkit_role)$$' \
	    || { echo "apps: the system's image has WebKit2 in it"; rm -f $@; exit 1; }

#
# **Kosmos's WebKit image** (`docs/w7.md` W7c, `docs/mailweb.md` W1):
# `webkit.elf`, installed in `/Home/System/WebKit` with Web Inspector's
# pages and seen as `/Kosmos/WebKit`, the image JetSki runs in (`-- kosmos:
# image webkit`) - WebKit2's UI process as the WebKit Kit, views
# (`user/kits/webkit/`, `docs/mailweb.md` W2), and again as each page's web
# process and as the network process. Linked as `webkit2test.elf` is, and
# held to the same promises.
#
JETSKI_OBJS := $(UBUILD)/user/kits/webkit/webkit.cpp.o \
               $(UBUILD)/user/kits/webkit/webkit_kit.c.o

$(UBUILD)/user/kits/webkit/webkit.cpp.o: user/kits/webkit/webkit.cpp \
        user/kits/webkit/webkit.h $(WEBKIT_DIR)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++23 -fno-exceptions -fno-rtti \
	    $(WEBKIT_USER_FLAGS) \
	    -isystem $(WEBKIT_DIR)/WTF/Headers -isystem $(WEBKIT_DIR)/bmalloc/Headers \
	    -isystem $(WEBKIT_DIR)/WebKit/Headers -isystem $(ICU_DIR)/include -isystem $(W5_DIR)/include \
	    -isystem user/include -iquote kernel -c $< -o $@

$(UBUILD)/apps/webkit.elf: $(USER_OBJS) $(JETSKI_OBJS) $(CA_ROOTS_OBJ) $(POSIX_OBJS) $(WEBKIT2_LIBS) \
        $(WEBCORE_LIBS) $(JSC_LIBS) $(SKIA_LIB) $(WEBKIT_LIBS) $(WEBCORE_W5_LIBS) $(ICU_LIBS) \
        $(LIBPSL_OBJS) $(WEBKIT_SQLITE_OBJ) $(EGL_KIT_OBJS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(JETSKI_OBJS) $(CA_ROOTS_OBJ) $(POSIX_OBJS) \
	    -Wl,--start-group $(WEBKIT2_LIBS) $(WEBCORE_LIBS) $(JSC_LIBS) $(SKIA_LIB) $(WEBKIT_LIBS) \
	    $(WEBCORE_W5_LIBS) $(ICU_LIBS) $(LIBPSL_OBJS) $(WEBKIT_SQLITE_OBJ) $(EGL_KIT_OBJS) \
	    $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_webkit_kit$$' \
	    || { echo "apps: webkit.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -qE ' T (kosmos_webkit_kit|kosmos_webkit_role)$$' \
	    || { echo "apps: the system's image has WebKit in it"; rm -f $@; exit 1; }

#
# **Doom's image** (`docs/elf.md` step 5): the system's objects and Doom's,
# linked as `apptest.elf` is, and held to the same two promises - the image
# has the kit, and the system's does not.
#
DOOM_OBJS := $(addprefix $(UBUILD)/,$(addsuffix .o,$(DOOM_SRCS)))

$(UBUILD)/apps/doom.elf: $(USER_OBJS) $(DOOM_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(DOOM_OBJS) -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_doom_kit$$' \
	    || { echo "apps: doom.elf does not have Doom"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_doom_kit$$' \
	    || { echo "apps: the system's image has Doom in it"; rm -f $@; exit 1; }

# **Quake's and the Super Nintendo's**, the same way and to the same two
# promises (`docs/elf.md` step 5).
QUAKE_OBJS := $(addprefix $(UBUILD)/,$(addsuffix .o,$(QUAKE_SRCS)))
SNES_OBJS  := $(addprefix $(UBUILD)/,$(addsuffix .o,$(SNES_SRCS)))

$(UBUILD)/apps/quake.elf: $(USER_OBJS) $(QUAKE_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(QUAKE_OBJS) -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_quake_kit$$' \
	    || { echo "apps: quake.elf does not have Quake"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_quake_kit$$' \
	    || { echo "apps: the system's image has Quake in it"; rm -f $@; exit 1; }

$(UBUILD)/apps/snes.elf: $(USER_OBJS) $(SNES_OBJS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(SNES_OBJS) -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_snes_kit$$' \
	    || { echo "apps: snes.elf does not have the Super Nintendo"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_snes_kit$$' \
	    || { echo "apps: the system's image has the Super Nintendo in it"; rm -f $@; exit 1; }

#
# **Against the lean userland, whatever this build is.** An application's
# image carries its own copy of the runtime and not the system's files -
# binfs serves those from the system's image - and linked against a `FULL=1`
# userland it carried the wallpapers, the browser and FFmpeg as well: Doom's
# was 33 MB stripped, read off the disk at every first start, for nothing it
# uses. So `make apps` builds `build/user/apps/` (or `build/user-x86_64/`),
# the one place `run_loader.py` and the stick take them from, and `MEGA=`
# says so because an inherited one would turn `FULL` back on.
#
#
# **TinyCC** (`docs/tinycc.md`, step C1): built on the Mac from the vendored
# source, as shipped, with Kosmos's layout as a patch applied to a copy -
# `.text.start` first, two segments, the code a page into the file, and
# `__bss_start` and `__bss_end` defined - so the loader takes what it links.
# Cross compilers for both processors, in one build of TinyCC's own make,
# run with nothing of this one's variables in its environment.
#
TCC      := $(TCC_HOST)/$(if $(filter x86_64,$(ARCH)),x86_64,arm64)-tcc
TCC_INC  := -nostdinc -Iuser/kits/tcc/include -I$(TCC_HOST)/include -Ilua/upstream \
            -Ilua/kosmos -Iruntime/include -Iuser/include -DKOSMOS_USER \
            -include lua/kosmos/kosmos_lua.h

# TinyCC for Kosmos itself, the C Kit's compiler (C3): the same patched copy,
# vendored code under `-w` as Doom's is, `-std=gnu11` for the extensions it
# is written in, and none of its parts a compiler that writes a file and runs
# nothing needs - no `-run`, no bounds checker, no backtraces, no lock.
$(UBUILD)/$(TCC_HOST)/libtcc.c.o: $(TCC_HOST)/.built user/kits/tcc/shim.h \
                                  user/kits/tcc/sys/time.h $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -std=gnu11 -w -Wno-error -Iuser/kits/tcc -I$(TCC_HOST) \
	        -include user/kits/tcc/shim.h -D$(TCC_KIT_TARGET) -DONE_SOURCE=1 \
	        -DCONFIG_TCC_STATIC=1 -DCONFIG_TCC_BACKTRACE=0 -DCONFIG_TCC_BCHECK=0 \
	        -DCONFIG_TCC_SEMLOCK=0 -DTCC_KOSMOS_LAYOUT=1 -DTCC_VERSION='"0.9.28rc"' \
	        -DCONFIG_TCCDIR='"/Home/Developer"' -c $(TCC_HOST)/libtcc.c -o $@

$(UBUILD)/user/kits/tcc/tcc_kosmos.c.o: $(TCC_HOST)/.built
$(UBUILD)/user/kits/tcc/tcc_kosmos.c.o: UCFLAGS += -I$(TCC_HOST) -Iuser/kits/tcc
# The Mac Pro's AMD GPUs' CP and RLC microcode, linux-firmware's, carried in
# the image (`amdgpu_fw.c`, docs/amdgpu.md V3). Downloaded, not committed:
# build/downloads/radeon-firmware/, from linux-firmware's radeon/.
RADEON_FW := build/downloads/radeon-firmware
RADEON_FW_FILES := $(foreach c,tahiti pitcairn,$(foreach e,pfp me ce rlc,$(RADEON_FW)/$(c)_$(e).bin))
$(UBUILD)/user/drivers/display/amdgpu_fw.c.o: UCFLAGS += -DAMDGPU_FW_DIR='"$(RADEON_FW)"'
$(UBUILD)/user/drivers/display/amdgpu_fw.c.o: $(RADEON_FW_FILES)
$(UBUILD)/user/kits/tcc/stamp.c.o: UCFLAGS += -Iuser/kits/tcc
# The console's Keymap Kit (docs/keys.md, K2): its header beside it, and
# the US layout carried in the image as the `.keys` file xkb2keys.py made.
$(UBUILD)/user/servers/console.c.o: UCFLAGS += -Iuser/kits/keymap
$(UBUILD)/user/kits/console/con_kosmos.c.o: UCFLAGS += -Iuser/kits/keymap
$(UBUILD)/user/kits/keymap/layout_us.c.o: UCFLAGS += -DKEYMAP_US_FILE='"build/keys/us.keys"'
$(UBUILD)/user/kits/keymap/layout_us.c.o: build/keys/us.keys
# The XML Kit's core speaks to expat by its own header.
$(UBUILD)/user/kits/xml/xml.c.o: UCFLAGS += -I$(EXPAT)/lib
# The Mail Kit's charsets are libparserutils' tables, read as they ship.
$(UBUILD)/user/kits/mail/charset.c.o: UCFLAGS += -I$(PARSERUTILS_TABLES)
$(UBUILD)/user/kits/tcc/shim.c.o: UCFLAGS += -Iuser/kits/tcc

$(TCC_HOST)/.built: $(wildcard $(TCC_UP)/*.c $(TCC_UP)/*.h $(TCC_UP)/lib/* $(TCC_UP)/include/*) \
                    $(wildcard runtime/patches/tinycc/*.patch)
	@rm -rf $(TCC_HOST) && mkdir -p $(TCC_HOST)
	cp -R $(TCC_UP)/. $(TCC_HOST)/
	for p in runtime/patches/tinycc/*.patch; do patch -s -d $(TCC_HOST) -p0 < $$p || exit 1; done
	cd $(TCC_HOST) && env -i PATH="$$PATH" HOME="$$HOME" sh -c \
	    './configure >/dev/null && make cross-arm64 cross-x86_64 CFLAGS="-O2 -DTCC_KOSMOS_LAYOUT" >/dev/null 2>&1'
	@test -x $(TCC_HOST)/arm64-tcc && test -x $(TCC_HOST)/x86_64-tcc
	@touch $@

$(HOSTDIR)/tcc_stamp: tools/tcc_stamp.c user/kits/tcc/stamp.c user/kits/tcc/stamp.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O1 -Iuser/kits/tcc -o $@ \
	        tools/tcc_stamp.c user/kits/tcc/stamp.c

#
# **The loader's test kit, built by TinyCC** (C1's test): `apptest.c` compiled
# by TinyCC and linked by it with the lean userland - packed into one object
# by GCC's `ld -r`, as the image will carry it (C2) - and stamped. In a folder
# of its own beside `apps/`, with the other applications linked in, so
# `run_loader.py` runs over it exactly as it runs over GCC's.
#
#
# **Without the system's own GL demos**: they are TinyGL's examples linked
# into the image under renamed entry points, and their other globals -
# `vertices`, `Ymin` - are what a project built from the same demos defines
# too (the IDE's examples, 7 October). The GL Kit's `demos` is weak.
#
TCC_RUNTIME_OBJS := $(filter-out $(UBUILD)/runtime/upstream/tinygl/examples/%.c.o \
                                 $(UBUILD)/user/kits/gl/gl_demos.c.o,$(USER_OBJS))

$(UBUILD)/tcc/runtime.o: $(USER_OBJS)
	@mkdir -p $(dir $@)
	$(CROSS)ld -r $(TCC_RUNTIME_OBJS) -o $@

$(UBUILD)/tcc/head.o: user/kits/tcc/head.c $(TCC_HOST)/.built
	@mkdir -p $(dir $@)
	$(TCC) -c $< -o $@

$(UBUILD)/tcc/apptest.o: user/kits/apptest/apptest.c $(TCC_HOST)/.built
	@mkdir -p $(dir $@)
	$(TCC) $(TCC_INC) -c $< -o $@

#
# **The developer files** (step C2, `/Home/Developer` - Diego's decision 1):
# what TinyCC needs to build an image anywhere, and nothing else. The runtime
# without its debugging information, which carries the build's protocol
# stamp behind its marker, so the C Kit can refuse a pack from another build;
# libgcc; the header slot; and the headers - TinyCC's own, the two GCC gives
# Kosmos's build and TinyCC lacks, Lua's, the libc's and Kosmos's. Installed
# by `make install-apps` and carried by a stick's `/Home` (`installed.py`).
#
DEV := $(UBUILD)/developer

$(DEV)/.made: $(UBUILD)/tcc/runtime.o $(UBUILD)/tcc/head.o $(TCC_HOST)/.built \
              $(wildcard user/kits/tcc/include/*.h user/kits/window/kosmos_window.h user/kits/gl/kosmos_gl.h runtime/upstream/tinygl/include/GL/*.h runtime/upstream/tinygl/examples/ui.h kernel/syscall.h runtime/include/*.h runtime/include/sys/*.h \
                         user/include/*.h lua/upstream/*.h lua/kosmos/kosmos_lua.h)
	@rm -rf $(DEV) && mkdir -p $(DEV)/include/sys $(DEV)/include/lua $(DEV)/include/GL
	$(OBJCOPY) --strip-debug $(UBUILD)/tcc/runtime.o $(DEV)/runtime.o
	cp $(shell $(CC) -print-libgcc-file-name) $(DEV)/libgcc.a
	cp $(UBUILD)/tcc/head.o $(DEV)/head.o
	cp $(TCC_HOST)/include/*.h user/kits/tcc/include/*.h user/kits/window/kosmos_window.h runtime/include/*.h \
	   user/include/*.h kernel/syscall.h lua/kosmos/kosmos_lua.h $(DEV)/include/
	cp runtime/include/sys/*.h $(DEV)/include/sys/
	@# TinyGL's, for a C program that draws in GL - the IDE's examples are
	@# its own demos, unchanged, so their `ui.h` comes too - and the GL
	@# Kit's door that gives such a program its window.
	cp runtime/upstream/tinygl/include/GL/*.h $(DEV)/include/GL/
	cp runtime/upstream/tinygl/examples/ui.h user/kits/gl/kosmos_gl.h $(DEV)/include/
	cp lua/upstream/lua.h lua/upstream/luaconf.h lua/upstream/lauxlib.h \
	   lua/upstream/lualib.h $(DEV)/include/
	@grep -q "KOSMOS-PROTOSTAMP:" $(DEV)/runtime.o \
	    || { echo "developer: the runtime carries no protocol stamp"; exit 1; }
	@touch $@

#
# Linked from the developer files alone - its headers and nothing of the
# tree's - so the test that runs it says the pack is enough.
#
$(UBUILD)/tcc/apptest-dev.o: user/kits/apptest/apptest.c $(DEV)/.made
	$(TCC) -nostdinc -I$(DEV)/include -DKOSMOS_USER -include kosmos_lua.h -c $< -o $@

$(UBUILD)/apps-tcc/apptest.elf: $(DEV)/.made $(UBUILD)/tcc/apptest-dev.o $(HOSTDIR)/tcc_stamp \
                                $(UBUILD)/apps/doom.elf $(UBUILD)/apps/quake.elf $(UBUILD)/apps/snes.elf
	@mkdir -p $(dir $@)
	$(TCC) -nostdlib -static -Wl,-Ttext=$(USER_BASE) -o $@ $(DEV)/head.o \
	        $(DEV)/runtime.o $(UBUILD)/tcc/apptest-dev.o $(DEV)/libgcc.a
	$(HOSTDIR)/tcc_stamp $@ $(USER_BASE)
	@for a in doom quake snes; do ln -sf ../apps/$$a.elf $(dir $@)$$a.elf; done

#
# **LLVM** (`docs/gpu3d.md` G1): its libraries - code generation for both
# processors and the ORC JIT - from the release fetched and held to its sum,
# with `runtime/patches/llvm/` applied; `tools/llvm_build.py` cuts the copy,
# configures it and has ninja build it, each only when what it stands on
# moved, as `webkit_build.py` does for WebKit. Mesa's lavapipe (G2) is what
# it is for; `llvmtest.elf` is what holds it.
#
LLVM_DIR := build/llvm/$(ARCH)

$(LLVM_DIR)/.built: tools/llvm_build.py tools/upstream.py runtime/cxx/llvm.cmake \
                    runtime/cxx/kosmos.cmake $(CXXRT)/.built \
                    $(wildcard runtime/patches/llvm/*.patch) \
                    $(wildcard runtime/include/*.h runtime/include/sys/*.h \
                               runtime/posix/include/*.h runtime/posix/include/*/*.h)
	@mkdir -p $(LLVM_DIR)
	@python3 tools/llvm_build.py $(ARCH) > build/llvm-$(ARCH).log 2>&1 \
	    || { tail -60 build/llvm-$(ARCH).log; exit 1; }
	@touch $@

#
# **LLVM's test image**: `llvmtest.cpp` and its door, the POSIX layer, every
# LLVM library as one group - the linker keeps what the JIT and the two
# back ends reach - and the C++ runtimes. Compiled as LLVM was: no
# exceptions, no RTTI, its headers as system headers and its generated
# ones from the build.
#
LLVMTEST_OBJS := $(UBUILD)/user/kits/llvmtest/llvmtest.cpp.o $(UBUILD)/user/kits/llvmtest/llvmtest_kit.c.o

$(UBUILD)/user/kits/llvmtest/llvmtest.cpp.o: user/kits/llvmtest/llvmtest.cpp $(LLVM_DIR)/.built
	@mkdir -p $(dir $@)
	/opt/homebrew/opt/llvm/bin/clang++ $(CXXFLAGS_KOSMOS) -std=c++17 -fno-exceptions -fno-rtti \
	    -isystem build/llvm/tree/llvm/include -isystem $(LLVM_DIR)/include -c $< -o $@

$(UBUILD)/apps/llvmtest.elf: $(USER_OBJS) $(LLVMTEST_OBJS) $(POSIX_OBJS) $(LLVM_DIR)/.built $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(LLVMTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(LLVM_DIR)/lib/libLLVM*.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_llvmtest_kit$$' \
	    || { echo "apps: llvmtest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_llvmtest_kit$$' \
	    || { echo "apps: the system's image has LLVM's test kit in it"; rm -f $@; exit 1; }

#
# **Mesa** (`docs/gpu3d.md` G1): its utilities, NIR, SPIR-V's front end and
# the Vulkan runtime, configured for lavapipe (G2) on the LLVM above, from
# the release fetched and held to its sum with `runtime/patches/mesa/` and
# `runtime/ports/mesa/` applied; `tools/mesa_build.py` cuts the copy,
# writes Meson's cross file, configures and has ninja build, each only when
# what it stands on moved. Meson's checks link against this userland's
# runtime objects, so those come first.
#
MESA_DIR := build/mesa/$(ARCH)
MESA_BUILD := $(MESA_DIR)/build
MESA_LIBS := $(MESA_BUILD)/src/compiler/nir/libnir.a $(MESA_BUILD)/src/compiler/spirv/libvtn.a \
             $(MESA_BUILD)/src/compiler/libcompiler.a $(MESA_BUILD)/src/util/libmesa_util.a \
             $(MESA_BUILD)/src/util/blake3/libblake3.a $(MESA_BUILD)/src/c11/impl/libmesa_util_c11.a \
             build/w5/$(ARCH)/install/lib/libz.a

$(MESA_DIR)/.built: tools/mesa_build.py tools/mesa_trial_ld.py tools/upstream.py $(LLVM_DIR)/.built \
                    $(wildcard runtime/patches/mesa/*.patch) \
                    $(shell find runtime/ports/mesa -type f 2>/dev/null) \
                    $(USER_OBJS) $(POSIX_OBJS) \
                    $(wildcard runtime/include/*.h runtime/include/sys/*.h \
                               runtime/posix/include/*.h runtime/posix/include/*/*.h)
	@mkdir -p $(MESA_DIR)
	@python3 tools/mesa_build.py $(ARCH) $(UBUILD) > build/mesa-$(ARCH).log 2>&1 \
	    || { tail -60 build/mesa-$(ARCH).log; exit 1; }
	@touch $@

#
# **Mesa's test image**: `mesatest.c` - NIR's builder, passes, printer and
# serializer, `docs/gpu3d.md` G1 - with Mesa's libraries and the POSIX
# layer. Compiled with what decides Mesa's structures' shapes as Mesa was:
# the defines Meson gave NIR (`defines.txt`, `tools/mesa_build.py`), its
# headers and its generated ones.
#
MESATEST_OBJS := $(UBUILD)/user/kits/mesatest/mesatest.c.o
MESA_INCLUDES := -isystem build/mesa/tree/include -isystem build/mesa/tree/src \
                 -isystem build/mesa/tree/src/compiler/nir -isystem $(MESA_BUILD)/src \
                 -isystem $(MESA_BUILD)/src/compiler -isystem $(MESA_BUILD)/src/compiler/nir

$(UBUILD)/user/kits/mesatest/mesatest.c.o: user/kits/mesatest/mesatest.c $(MESA_DIR)/.built
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) @$(MESA_DIR)/defines.txt \
	    $(MESA_INCLUDES) -Wno-unused-parameter -Wno-sign-compare -Wno-missing-field-initializers \
	    -c $< -o $@

$(UBUILD)/apps/mesatest.elf: $(USER_OBJS) $(MESATEST_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(MESATEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group $(MESA_LIBS) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_mesatest_kit$$' \
	    || { echo "apps: mesatest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_mesatest_kit$$' \
	    || { echo "apps: the system's image has Mesa's test kit in it"; rm -f $@; exit 1; }

#
# **Vulkan's test image** (`docs/gpu3d.md` G2): `vulkantest.c` on lavapipe,
# with no loader - lavapipe's `vk_icdGetInstanceProcAddr` is linked in and
# called. Its shaders are SPIR-V compiled on the host by `glslangValidator`
# into arrays; Mesa's archives are the list `mesa_build.py` read from
# lavapipe's own link (`lavapipe.txt`), with LLVM's and the C++ runtimes.
#
# The Vulkan Kit's base, `kvk.c` (`user/kits/vulkan/`): the device, memory,
# recording, a pipeline and a window's swapchain, once, for `vulkantest.c`
# and the 3D Kit's Vulkan half (`docs/flight.md` F3).
#
# The 3D Kit's renderer on that base, `k3d_vk.c` (F3b): a sky, then meshes
# with a depth buffer, lit by the sun and hazed by distance - its shaders
# compiled as the cube's are.
KVK_OBJS := $(UBUILD)/user/kits/vulkan/kvk.c.o
K3D_VK_OBJS := $(UBUILD)/user/kits/3d/k3d_vk.c.o $(UBUILD)/user/kits/3d/k3d_terrain.c.o \
               $(UBUILD)/user/kits/3d/k3d_island.c.o $(UBUILD)/user/kits/3d/k3d_glb.c.o \
               $(UBUILD)/user/kits/3d/k3d_extrude.c.o
K3D_VK_SPV := $(foreach s,mesh sky ground model overlay shadow,$(foreach k,vert frag,$(UBUILD)/gen/k3d/k3d_$(s)_$(k).h))
VULKANTEST_OBJS := $(UBUILD)/user/kits/vulkantest/vulkantest.c.o $(KVK_OBJS) $(K3D_VK_OBJS)
VULKANTEST_SPV := $(foreach s,triangle cube,$(foreach k,vert frag,$(UBUILD)/gen/vulkantest/$(s)_$(k).h)) \
                  $(UBUILD)/gen/vulkantest/compute_comp.h

$(UBUILD)/gen/vulkantest/compute_comp.h: user/kits/vulkantest/compute.comp
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn compute_comp -o $@ $<

$(UBUILD)/gen/vulkantest/triangle_%.h: user/kits/vulkantest/triangle.%
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn triangle_$* -o $@ $<

$(UBUILD)/gen/vulkantest/cube_%.h: user/kits/vulkantest/cube.%
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn cube_$* -o $@ $<

$(UBUILD)/user/kits/vulkantest/vulkantest.c.o: user/kits/vulkantest/vulkantest.c $(VULKANTEST_SPV) \
        user/kits/vulkan/kvk.h user/kits/3d/k3d_vk.h $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem build/mesa/tree/include -I $(UBUILD)/gen/vulkantest \
	    -Wno-unused-parameter -c $< -o $@

$(UBUILD)/user/kits/vulkan/kvk.c.o: user/kits/vulkan/kvk.c user/kits/vulkan/kvk.h \
        $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem build/mesa/tree/include -c $< -o $@

$(UBUILD)/gen/k3d/k3d_mesh_%.h: user/kits/3d/k3d_mesh.% user/kits/3d/k3d_view.glsl
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn k3d_mesh_$* -o $@ $<

$(UBUILD)/gen/k3d/k3d_sky_%.h: user/kits/3d/k3d_sky.%
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn k3d_sky_$* -o $@ $<

$(UBUILD)/gen/k3d/k3d_ground_%.h: user/kits/3d/k3d_ground.% user/kits/3d/k3d_view.glsl
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn k3d_ground_$* -o $@ $<

$(UBUILD)/gen/k3d/k3d_model_%.h: user/kits/3d/k3d_model.% user/kits/3d/k3d_view.glsl
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn k3d_model_$* -o $@ $<

$(UBUILD)/gen/k3d/k3d_overlay_%.h: user/kits/3d/k3d_overlay.%
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn k3d_overlay_$* -o $@ $<

$(UBUILD)/gen/k3d/k3d_shadow_%.h: user/kits/3d/k3d_shadow.%
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn k3d_shadow_$* -o $@ $<

$(UBUILD)/user/kits/3d/k3d_vk.c.o: user/kits/3d/k3d_vk.c user/kits/3d/k3d_vk.h $(K3D_VK_SPV) \
        user/kits/3d/k3d_terrain.h \
        user/kits/vulkan/kvk.h $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem build/mesa/tree/include -I $(UBUILD)/gen/k3d \
	    -c $< -o $@

$(UBUILD)/apps/vulkantest.elf: $(USER_OBJS) $(VULKANTEST_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                               $(LLVM_DIR)/.built $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(VULKANTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/lavapipe.txt $(LLVM_DIR)/lib/libLLVM*.a \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_vulkantest_kit$$' \
	    || { echo "apps: vulkantest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_vulkantest_kit$$' \
	    || { echo "apps: the system's image has Vulkan's test kit in it"; rm -f $@; exit 1; }

#
# **The 3D Kit on Vulkan, for Lua** (`docs/flight.md` F4c): `k3dvk.elf`,
# the image Flight - and Cafesa3D's Solid view after it - names, with the
# renderer, the terrain and lavapipe linked in as `vulkantest.elf` has
# them. The system's image carries no Vulkan driver, so neither has it.
K3DVK_OBJS := $(UBUILD)/user/kits/3d/k3d_vk_kosmos.c.o $(KVK_OBJS) $(K3D_VK_OBJS)

$(UBUILD)/user/kits/3d/k3d_vk_kosmos.c.o: user/kits/3d/k3d_vk_kosmos.c user/kits/3d/k3d_vk.h \
        user/kits/3d/k3d_terrain.h user/kits/3d/k3d_island.h user/kits/3d/k3d_glb.h user/kits/gfx/picture_decode.h user/kits/vulkan/kvk.h user/kits/map/elevation.h \
        user/kits/3d/k3d_extrude.h user/kits/map/mvt.h user/kits/compress/gzip.h \
        $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem build/mesa/tree/include -c $< -o $@

$(UBUILD)/apps/k3dvk.elf: $(USER_OBJS) $(K3DVK_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                          $(LLVM_DIR)/.built $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(K3DVK_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/lavapipe.txt $(LLVM_DIR)/lib/libLLVM*.a \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_k3dvk_kit$$' \
	    || { echo "apps: k3dvk.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_k3dvk_kit$$' \
	    || { echo "apps: the system's image has the 3D Kit's Vulkan door in it"; rm -f $@; exit 1; }

# The same door with Intel's driver, `anv`, in place of lavapipe: what a
# machine with an Intel GPU starts Flight in (`-- kosmos: image on
# intel-gpu`, init's `IMAGES.named`). Two of Mesa's drivers cannot share an
# image - each carries its own copy of Mesa's Vulkan runtime - so it is an
# image of its own, x86-64's alone as anv is.
K3DVK_ANV_IMAGE := $(if $(filter x86_64,$(ARCH)),$(UBUILD)/apps/k3dvk-anv.elf)

$(UBUILD)/apps/k3dvk-anv.elf: $(USER_OBJS) $(K3DVK_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                              $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(K3DVK_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/anv.txt \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_k3dvk_kit$$' \
	    || { echo "apps: k3dvk-anv.elf does not have its kit"; rm -f $@; exit 1; }

#
# **Quake III Arena, from Quake3e** (`docs/quake3e.md`): an installed
# application, as Quake 1 is, in `/Home/Apps/Quake3` beside `quake3.lua` and
# the game's paks, and in no system image. GPL, as Quake 1 and Doom are.
#
# **Fetched, not committed**: ec-'s Quake3e at the commit `tools/upstream.py`
# names (a commit is the publisher's sum), into `build/upstream/quake3e`,
# and compiled as released. Nothing in it is edited: what this machine
# needs said before its headers is `kosmos_q3.h`, forced in front of every
# file, and what it needs below them is the platform in
# `user/installed/Quake3/` - `q3_kosmos.c` (start, frame, `Sys_*`),
# `q3_vk.c` (the window and Vulkan's surface), `q3_input.c`, `q3_snd.c`
# and `q3_net.c` - in place of `unix_main.c`, `unix_shared.c` and SDL.
#
# **The engine's files are upstream's own list** (its Makefile's `Q3OBJ`
# with `USE_VULKAN=1`, `USE_RENDERER_DLOPEN=0`), less `net_ip.c`, which a
# game on one machine does not need and which reaches for `ioctl`
# (`q3_net.c` is in its place until multiplayer, Q6), and less its own
# libjpeg: libjpeg-turbo, W5's, is the system's one JPEG library
# (`USE_SYSTEM_JPEG`). The QVMs are interpreted (`NO_VM_COMPILED`) until
# the compiler is a step of its own (Q5).
#
# **Two images**, as Flight's door has: `quake3.elf` with lavapipe, which a
# machine without an Intel GPU and QEMU run, and `quake3-anv.elf` with
# Intel's driver, which init chooses on the M700 (`-- kosmos: image on
# intel-gpu`). x86-64's alone for now: the mixer's SSE half is x86's, and
# AArch64's suites wait (`CLAUDE.md`).
#
Q3E_SRC := build/upstream/quake3e
Q3E_GOT := build/upstream/quake3e.got

$(Q3E_GOT): tools/upstream.py
	python3 tools/upstream.py fetch quake3e
	@touch $@

Q3E_ENGINE := \
    client/cl_avi client/cl_cgame client/cl_cin client/cl_console client/cl_input \
    client/cl_jpeg client/cl_keys client/cl_main client/cl_net_chan client/cl_parse \
    client/cl_scrn client/cl_ui client/snd_adpcm client/snd_codec client/snd_codec_wav \
    client/snd_dma client/snd_main client/snd_mem client/snd_mix client/snd_wavelet \
    qcommon/cm_load qcommon/cm_patch qcommon/cm_polylib qcommon/cm_test qcommon/cm_trace \
    qcommon/cmd qcommon/common qcommon/cvar qcommon/files qcommon/history qcommon/huffman \
    qcommon/huffman_static qcommon/keys qcommon/md4 qcommon/md5 qcommon/msg \
    qcommon/net_chan qcommon/puff qcommon/q_math qcommon/q_shared qcommon/unzip \
    qcommon/vm qcommon/vm_interpreted \
    server/sv_bot server/sv_ccmds server/sv_client server/sv_filter server/sv_game \
    server/sv_init server/sv_main server/sv_net_chan server/sv_snapshot server/sv_world \
    renderercommon/tr_font renderercommon/tr_image_bmp renderercommon/tr_image_jpg \
    renderercommon/tr_image_pcx renderercommon/tr_image_png renderercommon/tr_image_tga \
    renderercommon/tr_noise \
    renderervk/tr_animation renderervk/tr_backend renderervk/tr_bsp renderervk/tr_cmds \
    renderervk/tr_curve renderervk/tr_image renderervk/tr_init renderervk/tr_light \
    renderervk/tr_main renderervk/tr_marks renderervk/tr_mesh renderervk/tr_model \
    renderervk/tr_model_iqm renderervk/tr_scene renderervk/tr_shade renderervk/tr_shade_calc \
    renderervk/tr_shader renderervk/tr_shadows renderervk/tr_sky renderervk/tr_surface \
    renderervk/tr_world renderervk/vk renderervk/vk_flares renderervk/vk_vbo

Q3E_BOTLIB := \
    be_aas_bspq3 be_aas_cluster be_aas_debug be_aas_entity be_aas_file be_aas_main \
    be_aas_move be_aas_optimize be_aas_reach be_aas_route be_aas_routealt be_aas_sample \
    be_ai_char be_ai_chat be_ai_gen be_ai_goal be_ai_move be_ai_weap be_ai_weight be_ea \
    be_interface l_crc l_libvar l_log l_memory l_precomp l_script l_struct

Q3E_PLATFORM := q3_kosmos q3_vk q3_input q3_snd q3_net

Q3E_OBJS := $(addprefix $(UBUILD)/q3e/,$(addsuffix .c.o,$(Q3E_ENGINE))) \
            $(addprefix $(UBUILD)/q3e/botlib/,$(addsuffix .c.o,$(Q3E_BOTLIB))) \
            $(UBUILD)/q3e/asm/snd_mix_x86_64.s.o \
            $(addprefix $(UBUILD)/user/installed/Quake3/,$(addsuffix .c.o,$(Q3E_PLATFORM))) \
            $(UBUILD)/q3g/game.o $(UBUILD)/q3g/cgame.o $(UBUILD)/q3g/ui.o

# **The game code** (Q3): ioquake3's game, cgame and q3_ui - id's GPL
# release - compiled native into the image, since the demo's own QVMs
# (1999) speak a user interface older than any 1.32 engine. Each module is
# upstream's list (`cmake/basegame.cmake`, the binary one), compiled as
# released with its own define, and made one object whose only names
# outside it are its two doors, renamed for it - `q3_game_vmMain` and
# `q3_game_dllEntry` - so three modules that each have a `vmMain`, a
# `q_shared.c` and a `bg_misc.c` sit in one image without meeting.
# `q3_kosmos.c`'s `Sys_LoadLibrary` hands the engine those doors when it
# asks for `qagamex86_64.so`.
Q3G_SRC := build/upstream/ioq3
Q3G_GOT := build/upstream/ioq3.got

$(Q3G_GOT): tools/upstream.py
	python3 tools/upstream.py fetch ioq3
	@touch $@

Q3G_SHARED := game/bg_misc game/bg_lib qcommon/q_math qcommon/q_shared
Q3G_game := game/g_main game/ai_chat game/ai_cmd game/ai_dmnet game/ai_dmq3 game/ai_main \
    game/ai_team game/ai_vcmd game/bg_pmove game/bg_slidemove game/g_active game/g_arenas \
    game/g_bot game/g_client game/g_cmds game/g_combat game/g_items game/g_mem game/g_misc \
    game/g_missile game/g_mover game/g_session game/g_spawn game/g_svcmds game/g_target \
    game/g_team game/g_trigger game/g_utils game/g_weapon game/g_syscalls $(Q3G_SHARED)
Q3G_cgame := cgame/cg_main game/bg_pmove game/bg_slidemove cgame/cg_consolecmds cgame/cg_draw \
    cgame/cg_drawtools cgame/cg_effects cgame/cg_ents cgame/cg_event cgame/cg_info \
    cgame/cg_localents cgame/cg_marks cgame/cg_particles cgame/cg_players cgame/cg_playerstate \
    cgame/cg_predict cgame/cg_scoreboard cgame/cg_servercmds cgame/cg_snapshot cgame/cg_view \
    cgame/cg_weapons cgame/cg_syscalls $(Q3G_SHARED)
Q3G_ui := $(addprefix q3_ui/,ui_main ui_addbots ui_atoms ui_cdkey ui_cinematics ui_confirm \
    ui_connect ui_controls2 ui_credits ui_demo2 ui_display ui_gameinfo ui_ingame ui_loadconfig \
    ui_menu ui_mfield ui_mods ui_network ui_options ui_playermodel ui_players ui_playersettings \
    ui_preferences ui_qmenu ui_removebots ui_saveconfig ui_serverinfo ui_servers2 ui_setup \
    ui_sound ui_sparena ui_specifyserver ui_splevel ui_sppostgame ui_spskill ui_startserver \
    ui_team ui_teamorders ui_video) ui/ui_syscalls $(Q3G_SHARED)
Q3G_DEFINE_game := QAGAME
Q3G_DEFINE_cgame := CGAME
Q3G_DEFINE_ui := UI

Q3G_CFLAGS := -std=gnu11 -w -Wno-error -DNDEBUG -include user/installed/Quake3/kosmos_q3game.h

# One module: its files, then one object with two doors, rewritten in place.
define Q3G_MODULE
$$(UBUILD)/q3g/$(1)/%.c.o: $$(Q3G_GOT) user/installed/Quake3/kosmos_q3game.h \
        user/installed/Quake3/kosmos_q3.h $$(UFLAGS_FILE)
	@mkdir -p $$(dir $$@)
	$$(CC) $$(POSIX_CFLAGS) $$(UCFLAGS) $$(Q3G_CFLAGS) -D$$(Q3G_DEFINE_$(1)) -c $$(Q3G_SRC)/code/$$*.c -o $$@

$$(UBUILD)/q3g/$(1).o: $$(addprefix $$(UBUILD)/q3g/$(1)/,$$(addsuffix .c.o,$$(Q3G_$(1))))
	$$(CROSS)ld -r $$^ -o $$@
	$$(OBJCOPY) -G q3_$(1)_vmMain -G q3_$(1)_dllEntry --redefine-sym vmMain=q3_$(1)_vmMain \
	    --redefine-sym dllEntry=q3_$(1)_dllEntry $$@
endef

$(foreach m,game cgame ui,$(eval $(call Q3G_MODULE,$(m))))

# Upstream's code as it is: GNU C, its own warnings its own business.
Q3E_CFLAGS := -std=gnu11 -w -Wno-error -DNDEBUG -DUSE_VULKAN_API -DNO_VM_COMPILED \
              -DUSE_SYSTEM_JPEG -isystem $(W5_DIR)/include \
              -include user/installed/Quake3/kosmos_q3.h

# Kosmos's half: the engine's headers on the path, and every warning on but
# for the unused parameters an interface it did not choose hands it.
Q3E_PLATFORM_CFLAGS := -include user/installed/Quake3/kosmos_q3.h -DUSE_VULKAN_API \
                       -iquote $(Q3E_SRC)/code/qcommon -iquote $(Q3E_SRC)/code/client \
                       -iquote $(Q3E_SRC)/code/renderercommon -isystem build/mesa/tree/include \
                       -Wno-unused-parameter

$(UBUILD)/q3e/botlib/%.c.o: $(Q3E_GOT) user/installed/Quake3/kosmos_q3.h $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(Q3E_CFLAGS) -DBOTLIB -c $(Q3E_SRC)/code/botlib/$*.c -o $@

$(UBUILD)/q3e/%.c.o: $(Q3E_GOT) user/installed/Quake3/kosmos_q3.h $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(Q3E_CFLAGS) -c $(Q3E_SRC)/code/$*.c -o $@

# The mixer's SSE loop, as upstream assembles it.
$(UBUILD)/q3e/asm/snd_mix_x86_64.s.o: $(Q3E_GOT)
	@mkdir -p $(dir $@)
	$(CC) -DELF -x assembler-with-cpp -c $(Q3E_SRC)/code/asm/snd_mix_x86_64.s -o $@

Q3E_PLATFORM_OBJS := $(addprefix $(UBUILD)/user/installed/Quake3/,$(addsuffix .c.o,$(Q3E_PLATFORM)))

# A static pattern, because the userland's own `%.c.o` comes first and
# would otherwise take these without the engine's headers.
$(Q3E_PLATFORM_OBJS): $(UBUILD)/user/installed/Quake3/%.c.o: user/installed/Quake3/%.c user/installed/Quake3/q3_kosmos.h \
        user/installed/Quake3/kosmos_q3.h $(Q3E_GOT) $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) $(Q3E_PLATFORM_CFLAGS) -MMD -MP -c $< -o $@

# The images, each to the two promises Doom's keeps: the game is in it, and
# not in the system's.
Q3E_IMAGES := $(if $(filter x86_64,$(ARCH)),$(UBUILD)/apps/quake3.elf $(UBUILD)/apps/quake3-anv.elf)

$(UBUILD)/apps/quake3.elf: $(USER_OBJS) $(Q3E_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                           $(LLVM_DIR)/.built $(W5_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(Q3E_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/lavapipe.txt $(LLVM_DIR)/lib/libLLVM*.a \
	    $(W5_DIR)/lib/libjpeg.a $(W5_DIR)/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_quake3_kit$$' \
	    || { echo "apps: quake3.elf does not have Quake III"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_quake3_kit$$' \
	    || { echo "apps: the system's image has Quake III in it"; rm -f $@; exit 1; }

$(UBUILD)/apps/quake3-anv.elf: $(USER_OBJS) $(Q3E_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                               $(W5_LIBS) $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(Q3E_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/anv.txt \
	    $(W5_DIR)/lib/libjpeg.a $(W5_DIR)/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_quake3_kit$$' \
	    || { echo "apps: quake3-anv.elf does not have Quake III"; rm -f $@; exit 1; }

#
# **The LLM server on Vulkan** (`docs/xavier.md` X12, V4): the same server,
# `llm.c` compiled a second time with `LLM_VK`, so a loaded model's whole
# forward pass is handed to `llm_vk.c` - llama.cpp's shaders - on a Vulkan
# device. Two images, as Quake III's: `llm-vk.elf` with lavapipe, which QEMU
# and a machine without an Intel GPU run, and `llm-anv.elf` with Intel's
# driver. Installed in `/Home/System/LLM` (`tools/installed.py`), and chosen
# by init when it starts the server; the system's image keeps the plain one.
LLMVK_SERVER_OBJ := $(UBUILD)/user/servers/llm-vk.c.o
LLMVK_KIT_OBJ := $(UBUILD)/user/kits/llm/llm_vk.c.o
LLMVK_OBJS := $(filter-out $(UBUILD)/user/servers/llm.c.o,$(USER_OBJS)) $(LLMVK_SERVER_OBJ) \
              $(LLMVK_KIT_OBJ) $(KVK_OBJS)
LLMVK_IMAGES := $(if $(filter x86_64,$(ARCH)),$(UBUILD)/apps/llm-vk.elf $(UBUILD)/apps/llm-anv.elf)

$(LLMVK_SERVER_OBJ): user/servers/llm.c user/kits/llm/llm_vk.h user/kits/vulkan/kvk.h \
        $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) -DLLM_VK -isystem build/mesa/tree/include -include lua/kosmos/kosmos_lua.h \
	    -MMD -MP -c $< -o $@

$(LLMVK_KIT_OBJ): user/kits/llm/llm_vk.c user/kits/llm/llm_vk.h user/kits/llm/llm_core.h \
        user/kits/vulkan/kvk.h $(LLMVK_HEADER) $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) -isystem build/mesa/tree/include -I $(dir $(LLMVK_HEADER)) \
	    -c $< -o $@

$(UBUILD)/apps/llm-vk.elf: $(LLMVK_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                           $(LLVM_DIR)/.built $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(LLMVK_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/lavapipe.txt $(LLVM_DIR)/lib/libLLVM*.a \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T llm_vk_step$$' \
	    || { echo "apps: llm-vk.elf does not have the forward pass on Vulkan"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T llm_vk_step$$' \
	    || { echo "apps: the system's image has the LLM's Vulkan pass in it"; rm -f $@; exit 1; }

$(UBUILD)/apps/llm-anv.elf: $(LLMVK_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                            $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(LLMVK_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/anv.txt \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T llm_vk_step$$' \
	    || { echo "apps: llm-anv.elf does not have the forward pass on Vulkan"; rm -f $@; exit 1; }

#
# **`anv`'s test image** (`docs/gpu3d.md` G7a): `anvtest.c` with Intel's
# Vulkan driver linked in as `lavapipe` is in `vulkantest.elf` - its
# object and archives the list `mesa_build.py` read from `anv`'s own link
# (`anv.txt`), x86-64 only, as `anv` is. The kit reaches Intel's compiler
# too, so it is compiled with Mesa's defines and its Intel headers; its
# shaders are SPIR-V compiled on the host - `store.comp` for the compiler
# alone, `write.comp` for a dispatch on the GPU (G7b). And `vulkantest.c`
# beside it (G7c): the triangle, the cube and the cube in a window are
# plain Vulkan, so the one source runs on whichever driver the image has -
# `lavapipe` in `vulkantest.elf`, `anv` here.
#
ANVTEST_OBJS := $(UBUILD)/user/kits/anvtest/anvtest.c.o $(VULKANTEST_OBJS)
ANVTEST_IMAGE := $(if $(filter x86_64,$(ARCH)),$(UBUILD)/apps/anvtest.elf)

$(UBUILD)/gen/anvtest/%_comp.h: user/kits/anvtest/%.comp
	@mkdir -p $(dir $@)
	glslangValidator -V --target-env vulkan1.3 --quiet --vn $*_comp -o $@ $<

$(UBUILD)/user/kits/anvtest/anvtest.c.o: user/kits/anvtest/anvtest.c $(UBUILD)/gen/anvtest/store_comp.h \
        $(UBUILD)/gen/anvtest/write_comp.h \
        $(MESA_DIR)/.built $(UFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(POSIX_CFLAGS) $(UCFLAGS) @$(MESA_DIR)/defines.txt $(MESA_INCLUDES) \
	    -isystem build/mesa/tree/src/intel -isystem $(MESA_BUILD)/src/intel \
	    -isystem $(MESA_BUILD)/src/intel/compiler/gen -isystem $(MESA_BUILD)/src/intel/compiler/brw \
	    -isystem build/mesa/tree/src/compiler -isystem $(MESA_BUILD)/src/compiler/spirv \
	    -isystem runtime/posix/refused -I $(UBUILD)/gen/anvtest \
	    -Wno-unused-parameter -Wno-sign-compare -Wno-missing-field-initializers \
	    -c $< -o $@

$(UBUILD)/apps/anvtest.elf: $(USER_OBJS) $(ANVTEST_OBJS) $(POSIX_OBJS) $(MESA_DIR)/.built \
                            $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(ANVTEST_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(MESA_DIR)/anv.txt \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_anvtest_kit$$' \
	    || { echo "apps: anvtest.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_anvtest_kit$$' \
	    || { echo "apps: the system's image has anv's test kit in it"; rm -f $@; exit 1; }

#
# **Khronos's Vulkan conformance suite** (`docs/gpu3d.md` G2): dEQP-VK's
# `info` and `api` groups from VK-GL-CTS 1.4.7.1, built by
# `tools/cts_build.py` with the CTS's own CMake for a target of Kosmos's
# (`runtime/ports/cts/`) and `runtime/patches/cts/` applied, each only when
# what it stands on moved. `deqpvk.txt` is what upstream's `deqp-vk` links,
# read from that link; `tcuKosmosMain.cpp` stands where its `main` was, and
# lavapipe is linked in as `vulkantest.elf` has it. x86-64 only for now, as
# the suites are (`CLAUDE.md`, *x86-64 only, for now*).
#
CTS_DIR := build/cts/$(ARCH)

$(CTS_DIR)/.built: tools/cts_build.py tools/upstream.py $(CXXRT)/.built \
                   $(wildcard runtime/patches/cts/*.patch) \
                   $(shell find runtime/ports/cts -type f 2>/dev/null) \
                   $(wildcard runtime/include/*.h runtime/include/sys/*.h \
                              runtime/posix/include/*.h runtime/posix/include/*/*.h)
	@mkdir -p $(CTS_DIR)
	@python3 tools/cts_build.py $(ARCH) > build/cts-$(ARCH).log 2>&1 \
	    || { tail -60 build/cts-$(ARCH).log; exit 1; }
	@touch $@

VKCTS_OBJS := $(UBUILD)/user/kits/vkcts/vkcts_kit.c.o

$(UBUILD)/apps/vkcts.elf: $(USER_OBJS) $(VKCTS_OBJS) $(POSIX_OBJS) $(CTS_DIR)/.built $(MESA_DIR)/.built \
                          $(LLVM_DIR)/.built $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(VKCTS_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(CTS_DIR)/deqpvk.txt @$(MESA_DIR)/lavapipe.txt $(LLVM_DIR)/lib/libLLVM*.a \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_vkcts_kit$$' \
	    || { echo "apps: vkcts.elf does not have its kit"; rm -f $@; exit 1; }
	@! $(NM) $(UBUILD)/init.elf | grep -q ' T kosmos_vkcts_kit$$' \
	    || { echo "apps: the system's image has the Vulkan conformance kit in it"; rm -f $@; exit 1; }

# **The same suite on Intel's driver** (`docs/gpu3d.md` G7d): dEQP-VK linked
# against `anv` instead of lavapipe, so with no LLVM, for the M700's GPU.
# Its kit is `vkcts`'s, chosen by the image's name, so the M700 suite puts
# it there as `vkcts.elf` beside its program (`tools/run_m700.py`).
$(UBUILD)/apps/vkcts-anv.elf: $(USER_OBJS) $(VKCTS_OBJS) $(POSIX_OBJS) $(CTS_DIR)/.built $(MESA_DIR)/.built \
                              $(CXXRT_LIBS) $(UBUILD)/init.elf user/user.ld
	@mkdir -p $(dir $@)
	$(CC) $(UCFLAGS) $(ULDFLAGS) $(USER_OBJS) $(VKCTS_OBJS) $(POSIX_OBJS) \
	    -Wl,--start-group @$(CTS_DIR)/deqpvk.txt @$(MESA_DIR)/anv.txt \
	    build/w5/$(ARCH)/install/lib/libz.a $(CXXRT_LIBS) $(CXXRT_UNWIND) -Wl,--end-group \
	    -Wl,-z,noexecstack -o $@ $(LIBS)
	@$(NM) $@ | grep -q ' T kosmos_vkcts_kit$$' \
	    || { echo "apps: vkcts-anv.elf does not have its kit"; rm -f $@; exit 1; }

# WebCore's images: its own test's, WebKit2's test's, and JetSki's and Mail's.
WEBCORE_IMAGE := $(UBUILD)/apps/webcoretest.elf $(UBUILD)/apps/webkit2test.elf $(UBUILD)/apps/webkit.elf
# Khronos's tests, 4.6 GB of source and objects, only when asked: `VKCTS=1`.
VKCTS_IMAGE := $(if $(and $(VKCTS),$(filter x86_64,$(ARCH))),$(UBUILD)/apps/vkcts.elf $(UBUILD)/apps/vkcts-anv.elf)

.PHONY: apps app-images
apps:
	@$(MAKE) --no-print-directory FULL=0 MEGA= app-images

app-images: $(UBUILD)/apps/apptest.elf $(UBUILD)/apps/syscalltest.elf $(UBUILD)/apps/cxxtest.elf $(UBUILD)/apps/posixtest.elf \
            $(UBUILD)/apps/icutest.elf $(UBUILD)/apps/wtftest.elf $(UBUILD)/apps/jsc.elf \
            $(UBUILD)/apps/picturetest.elf $(UBUILD)/apps/texttest.elf $(UBUILD)/apps/sqltest.elf \
            $(UBUILD)/apps/xmltest.elf $(UBUILD)/apps/ssltest.elf $(UBUILD)/apps/curltest.elf \
            $(UBUILD)/apps/skiatest.elf $(UBUILD)/apps/formattest.elf $(UBUILD)/apps/mediatest.elf \
            $(UBUILD)/apps/media.elf $(UBUILD)/apps/ntfs.elf \
            $(UBUILD)/apps/llvmtest.elf $(UBUILD)/apps/mesatest.elf $(UBUILD)/apps/vulkantest.elf \
            $(UBUILD)/apps/k3dvk.elf $(K3DVK_ANV_IMAGE) $(Q3E_IMAGES) $(LLMVK_IMAGES) \
            $(WEBCORE_IMAGE) $(VKCTS_IMAGE) $(ANVTEST_IMAGE) \
            $(UBUILD)/apps/doom.elf \
            $(UBUILD)/apps/quake.elf $(UBUILD)/apps/snes.elf \
            $(UBUILD)/apps-tcc/apptest.elf

$(GEN)/init_bin.c: $(UBUILD)/init.bin tools/bin2c.py $(HOSTDIR)/imagesums
	@mkdir -p $(dir $@)
	python3 tools/bin2c.py --incbin $(HOSTDIR)/imagesums $< init_image $@

QEMU      := qemu-system-aarch64
# gic-version=3 is not the default. Plain `-M virt` gives a GICv2, and this
# kernel's interrupt controller code is GICv3: it would find no
# redistributor and no interrupt would ever arrive.
#
# -device ramfb is the display. It is a device rather than machine state, so
# a machine started without it simply has no screen, which is a case the
# kernel handles and `make test` exercises.
#
# -display cocoa opens a window; -serial mon:stdio keeps the serial console
# and the QEMU monitor in the terminal, which is where the shell lives. The
# two together are why this is no longer -nographic: that flag means "no
# window", and a window is now the point.
#
# Ctrl-A x still quits, from the terminal.
# -global virtio-mmio.force-legacy=false is not optional. QEMU's virtio-mmio
# transports report version 1, the legacy interface, unless told otherwise -
# a different ring layout reached through QUEUE_PFN, which modern structures
# read as garbage. Linux passes the same thing. Without it the keyboard is
# found, correctly refused, and the boot says there is none.
#
# The disk. Kept between runs rather than made fresh, because the point of
# it is that what was written is still there next time - which is the whole
# of M8. `make disk` remakes it when it needs to be empty again.
#
# The disk. Overridable, and worth overriding.
#
#   make qemu DISK=build/play.img
#
# QEMU takes a write lock on the image, so two machines cannot share one:
# the second says `Failed to get "write" lock` and refuses to start. That is
# the right behaviour - two writers on one filesystem is corruption - but it
# means a machine left running blocks the next one, and a machine running at
# all blocks `kfs.lua put` from this side.
#
# `make test` is not the problem: every harness makes its own temporary
# image, on purpose, so a pass can never be a leftover. The collision is
# between one person's machine and another's, or between a machine and the
# host tool writing to the image underneath it.
#
# Making a second image is one command, and it can be filled while it is
# made:
#
#   build/host/lua tools/kfs.lua create build/play.img 32 \
#       ~/Downloads/book.pdf:/Home/book.pdf
#
#
# **128 MB since 21 September**, because the solar system's baked textures
# are eleven and a half megabytes and the old 32 would not hold them beside
# Doom's WAD and a Super Nintendo cartridge. Diego: "grow the disk to
# 128mb".
#
# **What that costs, and it is not nothing.** 32 was the number that worked
# on *both* QEMU and the ThinkPad's stick, where a disk over 32 MB does not
# boot - `tools/mkusb_image.py` refuses one and `docs/thinkpad.md` §6a has
# why. That refusal is still there and is now the thing that catches it, so
# **the old stick layout needs `make usb USB_HOME=disk DISK_MB=32`**; the
# layout every stick has had since 19 September carries `/Home` in a
# partition of its own and does not use this disk at all.
#
DISK      := build/kosmos.img
DISK_MB   ?= 128

#
# What to start once the machine is up. Empty means the shell.
#
#   make qemu BOOT=wm            straight to the desktop
#   make qemu BOOT="wm blocks"   the desktop with something on it
#
# Passed through QEMU's fw_cfg, which is how a machine is told what to do
# without being rebuilt. `opt/` is the namespace QEMU reserves for exactly
# this, so nothing here can collide with a name QEMU defines itself.
#
comma     := ,
BOOT      :=
# Quoted, because a boot string with a space in it is the normal case -
# `BOOT="wm blocks"` is in the comment above and did not work: the shell
# split it and QEMU took `blocks` for a filename it could not open. The
# example was written before anything used one.
BOOTARG   := $(if $(BOOT),-fw_cfg 'name=opt/kosmos/boot$(comma)string=$(BOOT)',)

#
# Making it readable on a Retina display.
#
# QEMU draws one guest pixel per point, so a 1920x1080 guest in a window
# that is 1000 points wide is scaled *down* - a 16-pixel glyph lands in nine
# physical pixels and the desktop is unreadable at arm's length. Asking for
# more guest pixels makes that worse, not better, which is the opposite of
# what it feels like it should do.
#
# The fix is the one macOS uses for every native application: draw at half
# and show at 2x. So pick a guest size around half the screen's points and
# let `zoom-to-fit` scale it up - on a Retina panel the doubling lands on
# real pixels and the result is sharp.
#
#   make FB=1280x800 qemu          a good default on a 16-inch MacBook Pro
#   make FB=1280x800 FULLSCREEN=1 qemu
#
# `zoom-to-fit` is on always: with the window at its natural size it changes
# nothing, and it is what makes resizing the window scale the picture
# instead of revealing more grey.
#
# The real answer is a UI scale factor inside Kosmos - `appearance` already
# chooses a font and a size, so the mechanism half exists - and that is what
# a Pi 5 on a 4K monitor will need. This is the host-side stopgap.
#
FULLSCREEN_FLAG := $(if $(FULLSCREEN),$(comma)full-screen=on,)

#
# `make ZOOM=1 qemu` scales the guest to fill the window.
#
# Off by default, and it used to be on. On a Retina display the window is
# half the size the pixel count says and zooming is the only way to read it;
# on an ordinary monitor the same setting resamples a 1024x768 guest onto a
# window of some other size, and every one-pixel bevel this desktop is built
# out of goes soft. Which of those is happening depends on the monitor
# somebody plugged in this morning, so it is a flag rather than a decision.
#
ZOOM_FLAG := $(if $(ZOOM),$(comma)zoom-to-fit=on,)

#
# Sound, through the host's own audio.
#
# `coreaudio` is the macOS backend and the only one that plays in *real
# time*, which matters for more than hearing it: `wav` and `none` both take
# samples as fast as they are offered, so a latency measurement against
# either measures the backend. `beep` says which it got and refuses to
# report a number it did not earn.
#
# `make NOAUDIO=1 qemu` leaves the device out, for when something else on
# the Mac wants the audio hardware to itself.
#
AUDIO_FLAGS := $(if $(NOAUDIO),,-audiodev coreaudio$(comma)id=snd0 \
                                -device virtio-sound-device$(comma)audiodev=snd0)

#
# **`make FAST=1 qemu` runs the guest on this Mac's own cores.**
#
# `hvf` is Apple's Hypervisor.framework. The guest is aarch64 and so is the
# host, so there is nothing to translate: the instructions execute natively
# and the only thing QEMU does is emulate the devices. `gfxbench` says 4x on
# a fill, 5x on a blit and **14x on a circle drawn in Lua** - the interpreter
# is branch-heavy, which is what TCG is worst at, and the interface is Lua.
#
# Three things travel with it and none of them is optional:
#
#   - `-cpu host` is required. HVF cannot pretend to be a different core, so
#     this is the *Mac's* processor rather than a Cortex-A72 or the A76 the
#     Pi 5 has. Fidelity and speed are two targets, not one flag.
#   - GICv3 only. HVF refuses to emulate GICv2 and says so.
#   - **`-icount` is TCG only**, so `make bench` cannot use this and must
#     not: the whole reason those numbers mean anything is that instruction
#     counting is deterministic. This is for how the desktop *feels*, which
#     is the one question TCG cannot answer; `-icount` is for whether a
#     change made something slower.
#
# It needed a kernel fix to work at all. `mmio_write32` used to be a
# volatile store and the compiler chose a post-indexed addressing mode for
# it, which is correct on hardware and cannot be emulated by any hypervisor:
# ARM sets ISV=0 in the syndrome for a load or store with writeback, so
# there is nothing in the trap to say which register or what width. See
# `arch/aarch64/mmio.h`.
#
ACCEL := $(if $(FAST),-accel hvf -cpu host,-cpu cortex-a72)

#
# The network, and what `user` mode actually is.
#
# QEMU's `-netdev user` is slirp: a NAT in the emulator, no privileges
# needed. The guest is 10.0.2.15, the gateway and DNS are 10.0.2.2 and
# 10.0.2.3, and slirp answers ARP for them. **Guest ICMP is translated into
# a host ping socket** rather than put on a wire, which works unprivileged
# on macOS - so `ping 8.8.8.8` really does reach 8.8.8.8, through a
# translation rather than as raw ICMP.
#
# Real layer 2 is `-netdev vmnet-shared`, which needs root. Worth knowing
# before anybody claims a frame went out exactly as written.
#
# `make NONET=1 qemu` leaves the card out, which is how the no-card branch
# of `hal_net_init` gets exercised.
#
#
# `HTTP=8080` forwards a port *in*, which is the other direction.
#
# slirp NATs outbound and drops everything inbound, so a server inside the
# machine is unreachable from this computer until a port is forwarded.
# `make HTTP=8080 qemu` then `curl localhost:8080` reaches `httpd` on port 80
# inside the guest - which is what makes the HTTP server testable at all.
#
FORWARD := $(if $(HTTP),$(comma)hostfwd=tcp::$(HTTP)-:80,)$(if $(TELNET),$(comma)hostfwd=tcp::$(TELNET)-:23,)$(if $(VNC),$(comma)hostfwd=tcp::$(VNC)-:5900,)

# **`TELNET=2323` and `VNC=5901`, the same way**, for the command line and
# the screen (`telnetd` on 23 inside, `vncd` on 5900). Diego, 30 September,
# with the Servers window open in `make qemu`: "how can i telnet into the
# kosmos qemu instance?" - 10.0.2.15 is slirp's address for the guest and
# this computer cannot reach it. `TELNET=` also starts `telnetd` at boot, as
# a development stick does, so `make TELNET=2323 qemu` and then `telnet
# localhost 2323` is the whole of it. `VNC=` forwards only: the screen is
# switched on in Servers, since it lends the desktop. 5901 rather than 5900
# on this side, which macOS's own Screen Sharing may hold.
TELNETARG := $(if $(TELNET),-fw_cfg 'name=opt/kosmos/telnetd$(comma)string=23',)

NET_FLAGS := $(if $(NONET),,-netdev user$(comma)id=net0$(FORWARD) \
                            -device virtio-net-device$(comma)netdev=net0)

# How many processors the machine has, which is not how many Kosmos
# schedules on.
#
# **Four, so that the machine you use is the machine the suite tests.** The
# other three are started at boot, claim their `struct percpu` and park in
# `wfi` - `docs/smp.md` step three - and until step four they run no
# threads. `make SMP=1 qemu` is the single-core machine, and the difference
# is visible in `cores`, in `sysmon`, and in the boot log's third line.
#
# It costs nothing to leave on: a core in `wfi` is a QEMU thread that is not
# scheduled. What it buys is that the bring-up path runs every single time
# somebody boots this thing, rather than only under `make test` - and the
# one bug in it that reached a commit was invisible except in that line.
SMP ?= 4

# How many processors new threads are spread across, inside the guest.
#
# **Separate from `SMP`, which is how many the machine has.** The default is
# every processor that arrived, and this narrows it: `make SMPWORK=1 qemu`
# homes every new thread on core zero, as every boot did until 0.10.22, and
# `make SMPWORK=2 qemu` halves the search space when something breaks. It
# cannot widen past what arrived; `docs/smp.md` has why it is on.
SMPWORK ?=

SMPARG := $(if $(SMPWORK),-fw_cfg 'name=opt/kosmos/smp$(comma)string=$(SMPWORK)',)

# **The display: ramfb, or virtio-gpu when asked** (`roadmap.md` 4h a) -
# `make GPU=virtio qemu`. ramfb scans the guest's pixels out as they are;
# virtio-gpu shows only what the guest sends it, which is what
# `hal_fb_flush` exists for, and this Mac's QEMU has it without virgl.
GPU ?= ramfb
ARM_DISPLAY := $(if $(filter virtio,$(GPU)),-device virtio-gpu-device,-device ramfb)
X86_DISPLAY := $(if $(filter virtio,$(GPU)),-device virtio-gpu-pci,-device ramfb)

QEMUFLAGS := -M virt,gic-version=3 $(ACCEL) -m 512M -smp $(SMP) $(SMPARG) \
             -global virtio-mmio.force-legacy=false \
             $(ARM_DISPLAY) -device virtio-keyboard-device \
             -device virtio-tablet-device \
             -device virtio-rng-device \
             $(AUDIO_FLAGS) \
             $(NET_FLAGS) \
             -drive file=$(DISK),format=raw,if=none,id=disk \
             -device virtio-blk-device,drive=disk \
             $(BOOTARG) $(TELNETARG) \
             -display cocoa$(ZOOM_FLAG)$(FULLSCREEN_FLAG) -serial mon:stdio \
             -kernel $(TARGET)

# The same machine with no screen, for when the window is in the way or the
# terminal is all there is - over ssh, for instance.
# No window, and therefore no keyboard: with -display none QEMU has nowhere
# to take key presses from, so the virtio device would sit there empty.
QEMUFLAGS_SERIAL := -M virt,gic-version=3 $(ACCEL) -m 512M -smp $(SMP) $(SMPARG) -nographic \
                    -global virtio-mmio.force-legacy=false \
                    $(NET_FLAGS) \
                    -drive file=$(DISK),format=raw,if=none,id=disk \
                    -device virtio-blk-device,drive=disk \
                    $(BOOTARG) $(TELNETARG) \
                    -kernel $(TARGET)

.PHONY: all bump bump-minor bump-major qemu fast serial test droplet disktest powertest stress screenshot shot prepush frames bench bench-record debug disasm size clean dist release disk

# A disk image, built here, with whatever you want already in it.
#
#   make image FILES="book.pdf:/Home/books/book.pdf song.mp3:/Home/music/a.mp3"
#
# The same kfs.lua the machine runs, over a file. `tools/kfs.lua` also does
# ls, put, get and rm on an existing image, which is how a file gets on and
# off a disk this Mac cannot mount.
.PHONY: image
image: $(HOSTDIR)/lua
	$(HOSTDIR)/lua tools/kfs.lua create $(DISK) $(DISK_MB) $(FILES)

#
# **The applications the build installs, onto that disk** (`docs/elf.md`
# step 5): Doom, Quake and the Super Nintendo into `/Home/Apps`, each its Lua
# and its image, stripped, over what is there, and the WAD and the pak from
# the top of `HOME_DIR` when the folder has them - `tools/installed.py`'s
# list. Nothing else on the disk is touched; a stick gets the same.
#
.PHONY: install-apps
install-apps: $(HOSTDIR)/lua
	@$(MAKE) --no-print-directory apps
	@for pair in $$(python3 tools/installed.py aarch64 "$(HOME_DIR)"); do \
	    $(HOSTDIR)/lua tools/kfs.lua put $(DISK) "$${pair%%:*}" "$${pair#*:}" || exit 1; \
	done

# An empty disk. Made when it is missing and never overwritten by accident:
# `make disk` after deleting it is a deliberate act, and a build that
# silently reformatted the disk would be a build that eats the filesystem it
# is meant to be testing.
$(DISK):
	@mkdir -p $(dir $@)
	@dd if=/dev/zero of=$@ bs=1m count=$(DISK_MB) 2>/dev/null
	@echo "$@: $(DISK_MB) MB, empty"

# Moving the version. One of these before each push, and `bump` is the one
# that happens most.
bump:
	@python3 tools/bump.py revision

bump-minor:
	@python3 tools/bump.py minor

bump-major:
	@python3 tools/bump.py major

disk: $(DISK)

# **The browser's test page into `/Home/www` on the QEMU disk**
# (`assets/www/`, `roadmap.md` 6zz a), where the Servers window's web server
# serves it - Diego, 30 September: "put a sample doc in /www so you can try".
# The disk is formatted by its first boot, so this is for one that has been
# booted, and never while QEMU has it open.
.PHONY: www
www: $(HOSTDIR)/lua
	@test -s $(DISK) || { echo "$(DISK): boot it once first (make qemu), so it is formatted"; exit 1; }
	@if pgrep -f "qemu-system.*$(DISK)" >/dev/null; then echo "QEMU has $(DISK) open: quit it first"; exit 1; fi
	@for f in $(wildcard assets/www/*.html assets/www/*.css assets/www/*.png assets/www/*.jpg assets/www/*.svg); do \
	    $(HOSTDIR)/lua tools/kfs.lua put $(DISK) $$f /Home/www/$$(basename $$f) || exit 1; \
	done
	@echo "the test page is in /Home/www: switch Web on in Servers, and make HTTP=8080 qemu serves it at localhost:8080"

#
# A Dock icon you can drop files on, and they land in the image's /Home.
#
# The tedious part of putting a song or a PDF on the machine was never the
# copy - it was remembering where the image is and what `kfs.lua put` wants
# its arguments in. This is one gesture instead, and it shells out to the
# same `tools/kfs.lua` the machine itself runs, so a file put in by dropping
# it is written by the code that will read it.
#
# Built rather than committed: an `.app` is a directory of generated files,
# and the repository keeps the script it is generated from.
#
DROPLET := build/Kosmos Drop.app

droplet: $(DISK)
	@rm -rf "$(DROPLET)"
	@mkdir -p build
	@sed 's|__REPO__|$(CURDIR)|' tools/kosmos-drop.applescript > build/kosmos-drop.applescript
	@osacompile -o "$(DROPLET)" build/kosmos-drop.applescript
	@rm -f build/kosmos-drop.applescript
	@echo "Built $(DROPLET)"
	@echo "Drag it to the Dock, then drop files on it."

# Does what was written survive the power going off?
#
# A separate harness because that question cannot be asked inside one boot.
# It boots the machine twice against one image: the first run formats, the
# second is a machine that has never seen a disk and has to find a
# filesystem there. Everything else about M8 would pass with a filesystem
# that quietly forgot everything.
disktest: $(TARGET)
	python3 tools/run_disk.py $(TARGET)

all: $(TARGET)

$(TARGET): $(OBJS) boot/kosmos.ld
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) $(LDFLAGS) $(OBJS) -o $@ $(KLIBS)

$(BUILD)/%.c.o: %.c $(KFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -MMD -MP -c $< -o $@

$(BUILD)/%.S.o: %.S $(KFLAGS_FILE)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -MMD -MP -c $< -o $@

#
# Everything needed to run this somewhere else, in one directory.
#
# The image is self-contained: the userland, the interpreter, every program
# and the font are inside it, so there is nothing to install and nothing to
# mount. What the other machine needs is a copy of QEMU and the right
# command line - and the command line is the part worth carrying, because
# `-global virtio-mmio.force-legacy=false` is not something anybody guesses
# and without it the keyboard and the pointer are silently absent.
#
dist: $(TARGET)
	@rm -rf build/dist && mkdir -p build/dist
	@cp $(TARGET) build/dist/kosmos.elf
	@sed 's|^image="build/kosmos.elf"|image="$$(dirname "$$0")/kosmos.elf"|' \
	    run-kosmos.sh > build/dist/run-kosmos.sh
	@chmod +x build/dist/run-kosmos.sh
	@echo "build/dist: kosmos.elf and run-kosmos.sh - copy the directory anywhere"
	@ls -l build/dist

#
# A build somebody can download and run, kept in the repository.
#
# Named by version and commit, so several can sit side by side and it is
# always clear which one is being run - and so that "it worked in the one
# from Tuesday" is a thing that can be checked rather than remembered.
#
# The image is self-contained: the userland, the interpreter, every program
# and the font are inside it. A copy of this file and `run-kosmos.sh` are
# the whole of what has to travel.
#
#
# The display size an image is built with is only its default.
#
# It was one image per display size, the framebuffer a static array and its
# size a compile-time constant. Since the pixels come from the page
# allocator the size is chosen when the machine starts - `opt/kosmos/fb=WxH`
# through fw_cfg, which `run-kosmos.sh -r` passes (`roadmap.md` 6zt) - and
# `FB=` says what an image does without one.
#
# Changing it while the machine runs is a different question and is written
# up in hal.md: every process that called `gfx.screen()` is holding a
# mapping of a particular length, and a mode change is a protocol none of
# them speak yet.
#
#
# One image, at the size `make qemu` defaults to (`cleanup.md` decision 5).
#
# It was two images for a full release and three for a lean one, each
# relinked with a different `FB=`, because a compiled-in framebuffer could
# not be resized and an image too big for the screen is unusable. Since the
# size is a boot option every one after the first said the same thing again:
# `run-kosmos.sh -r` takes any size from 640x480 to 7680x4320. The size stays
# in the name, because it is still the image's default and because
# `get-and-run-kosmos.sh` reads it from there.
#
RELEASE_SIZE := 1920x1080

# What is in it, in the name, because the images are not interchangeable and
# a name that did not say so is a trap. `-full` is the whole system,
# `FULL=1`, which is what `make release` builds unless told otherwise; Doom
# is no longer in it, being an application installed beside it
# (`docs/elf.md` step 5).
RELEASE_TAG := $(if $(filter 1,$(FULL)),-full,)

# A binary that leaves this machine has been used for a while first.
#
# `make test` says the parts work and `make screenshot` says the machine
# works once. Neither notices a pool that fills on the fiftieth try, and a
# release is the thing somebody else runs without watching it.
release: $(TARGET) stress
	@mkdir -p builds
	@rm -f $(BUILD)/hal/fwcfg/fbpixels.c.o $(TARGET)
	@$(MAKE) --no-print-directory FB=$(RELEASE_SIZE) $(TARGET) >/dev/null
	@cp $(TARGET) \
	   builds/kosmos-$(VERSION)-$(KOSMOS_BUILD)-$(RELEASE_SIZE)$(RELEASE_TAG).elf
	@echo "builds/kosmos-$(VERSION)-$(KOSMOS_BUILD)-$(RELEASE_SIZE)$(RELEASE_TAG).elf"
	@rm -f $(BUILD)/hal/fwcfg/fbpixels.c.o $(TARGET)
	@$(MAKE) --no-print-directory $(TARGET) >/dev/null
	@cp run-kosmos.sh builds/run-kosmos.sh
	@ls -l builds/

# Ctrl-A then x to quit QEMU.
qemu: $(TARGET) $(DISK)
	$(QEMU) $(QEMUFLAGS)

#
# x86-64, under QEMU.
#
#   make x86            build it and boot it
#   make x86-build      build only
#
# **A flat binary, not an ELF, and the reason is worth keeping.** A
# multiboot loader parses ELF32; this image is ELF64, and QEMU refuses it
# with "Cannot load x86-64 image, give a 32bit one." Bit 16 of the multiboot
# flags - the a.out kludge - tells the loader to use five explicit addresses
# from the header instead of parsing the format, and then the file may be
# anything. `objcopy -O binary` is what makes it anything.
#
# `-mno-red-zone` is not optional either: the red zone is 128 bytes below
# the stack pointer that a leaf function may use without adjusting `rsp`,
# and an interrupt handler pushes over it. Nobody notices until there are
# interrupts.
#
# $(FB_FLAGS) is here rather than on one file's compile line, and the
# comment above it explains why that is right there and wrong here: on ARM
# putting the screen size in CFLAGS rebuilt seventy-eight objects to change
# a number seven of them have never heard of. This build has no objects. It
# is one compile-and-link of every source, so there is nothing finer than
# "all of it" to attach a flag to, and no saving to be had by trying.
#
# Left out, it was not a missing size but the *wrong* one: `ramfb.c` has a
# 1024x768 fallback for a build that names none, so the machine came up at
# a resolution nothing had asked for and the ARM build had not used in
# months. It looked like a display bug and was a Makefile line.
#
# No floating point in the kernel, which is this architecture's spelling of
# `-mgeneral-regs-only`. Kept in a variable of its own because two files in
# the test build have to be compiled *without* it - see `X86_FLAGS_FP`.
#
X86_NO_FP := -mno-mmx -mno-sse -mno-sse2

X86_FLAGS := -std=c11 -ffreestanding -nostdlib -nostartfiles \
             -Wall -Wextra -Werror -fno-common -fno-strict-aliasing -O2 -g \
             -mno-red-zone $(X86_NO_FP) \
             $(FB_FLAGS) \
             -Ihal -Ihal/virtio -Ihal/fwcfg -Iarch/x86_64 -Ikernel -Iruntime/include

#
# The test image gets its own directory, exactly as the ARM one does.
#
# Same sources plus the suite, with `KOSMOS_TEST` defined - so the tests
# cost the shipping image nothing and the two never share a stale object.
# `build/test` is taken by the ARM build, which sets `BUILD` without
# reference to the architecture, so this is the second name rather than a
# suffix on the first.
X86_BUILD := build/x86_64$(if $(TEST),-test)

X86_SRCS  := boot/x86_64/start.S \
             arch/x86_64/vectors.S \
             arch/x86_64/trap.c \
             arch/x86_64/mmu.c \
             arch/x86_64/cpu.c \
             arch/x86_64/vcpu.c \
             arch/x86_64/vmx.S \
             arch/x86_64/switch.S \
             arch/x86_64/usercopy.S \
             arch/x86_64/fp.c \
             arch/x86_64/gdt.c \
             arch/x86_64/user.c \
             arch/x86_64/user.S \
             arch/x86_64/entry.c \
             hal/pc/uart.c \
             hal/pc/memory.c \
             hal/pc/pic.c \
             hal/pc/apic.c \
             hal/pc/apic_decode.c \
             hal/pc/irq_bind.c \
             hal/pc/timer.c \
             hal/pc/rtc.c \
             hal/pc/power.c \
             hal/pc/s5_decode.c \
             hal/pc/battery_decode.c \
             hal/pc/cpus.c \
             hal/pc/cpu_on.c \
             hal/pc/cpu_here.c \
             hal/pc/trampoline.S \
             hal/fwcfg/fwcfg.c \
             hal/fwcfg/fbpixels.c \
             hal/fwcfg/ramfb.c \
             hal/virtio/gpu.c \
             hal/pc/fb.c \
             hal/pc/loader_fb.c \
             hal/pc/fwcfg_port.c \
             hal/pc/boot_option.c \
             hal/pc/acpi.c \
             hal/pc/ec.c \
             hal/pc/smbios.c \
             hal/pc/smbios_decode.c \
             hal/pc/pci.c \
             hal/pc/virtio.c \
             hal/virtio/wait.c \
             hal/virtio/blk.c \
             hal/pc/nvme.c \
             hal/pc/memdisk.c \
             hal/pc/blk_bind.c \
             hal/virtio/rng.c \
             hal/pc/entropy_bind.c \
             hal/pc/devices.c \
             hal/virtio/net.c \
             hal/virtio/input.c \
             hal/pc/i8042.c \
             hal/pc/i8042_drain.c \
             hal/pc/input_bind.c \
             hal/pc/pointer.c \
             hal/keys.c \
             hal/pointer_edges.c \
             hal/pc/input_describe.c \
             hal/virtio/snd.c \
             hal/pc/hda.c \
             hal/pc/snd_bind.c \
             kernel/console.c \
             kernel/screen.c \
             kernel/boot.c \
             $(X86_BUILD)/version.c \
             $(X86_BUILD)/font_8x16.c \
             runtime/libc/string.c \
             runtime/libc/setjmp-x86_64.S \
             kernel/panic.c \
             kernel/pmm.c \
             kernel/pmm_place.c \
             kernel/freemap.c \
             kernel/pool.c \
             kernel/thread.c \
             kernel/sched_rr.c \
             kernel/sched_prio.c \
             kernel/ipc.c \
             kernel/memobj.c \
             kernel/vm.c \
             kernel/sharemap.c \
             kernel/futex.c \
             kernel/reserve.c \
             kernel/irq.c \
             kernel/process.c \
             kernel/smp.c \
             kernel/spinlock.c \
             kernel/syscall.c \
             kernel/profile.c \
             kernel/entropy.c \
             kernel/wallclock.c \
             kernel/main.c \
             $(X86_BUILD)/init_bin.c

ifdef TEST
  # The same additions `SRCS` gets on the other board, and for the same
  # reasons: the suite, the ring-3 fixture blobs only it runs, and the libc
  # the kernel no longer links because the unit tests for it call it
  # directly.
  X86_SRCS += tests/tests.c \
              user/hello-x86_64.S user/faulty-x86_64.S user/pointer-x86_64.S \
              runtime/libc/malloc.c \
              runtime/libc/math.c runtime/libc/snprintf.c \
              runtime/libc/strtod.c runtime/libc/strerror.c

  # `-Iuser` because the blobs include `syscall.h` from there, and `-Itests`
  # for the suite's own headers. `$(TESTDEFS)` carries `-DKOSMOS_TEST`.
  X86_FLAGS += $(TESTDEFS) -Iuser

  #
  # The four files that need floating point, compiled with it.
  #
  # `CFLAGS_FP` does exactly this on the other board and for the same
  # reason: the suite tests `snprintf("%f")` and the maths library, and the
  # unit tests for a thing have to be able to call it. **This build has no
  # per-object rules to hang a flag on** - it is one compile-and-link of
  # every source - so these four become objects first and are handed to the
  # link beside the rest.
  #
  # It also settles a second thing, and settles it correctly rather than by
  # accident. `runtime/include/math.h` refuses to compile where
  # `FLT_EVAL_METHOD` is 2, which is what x87 reports and what a build
  # without SSE gets: every `double_t` would be a `long double`, and Kosmos
  # has decided it will not have one. Turning SSE on for these files makes
  # the answer 0, which is the machine actually being used - x86-64 does
  # its arithmetic in SSE and has since it was designed.
  #
  X86_FP_SRCS := tests/tests.c runtime/libc/math.c \
                 runtime/libc/snprintf.c runtime/libc/strtod.c
  X86_FP_OBJS := $(patsubst %,$(X86_BUILD)/%.o,$(X86_FP_SRCS))

  X86_SRCS := $(filter-out $(X86_FP_SRCS),$(X86_SRCS)) $(X86_FP_OBJS)

  #
  # **And what they include, so a changed header makes them again.** The
  # rest of the kernel is compiled afresh at every link, so it never went
  # stale; these four are objects, and their `.d` files were written and
  # never read. On 26 September the heap moved in `kernel/process.h`, the
  # kernel was rebuilt with it and `tests.c` was not, and the suite looked
  # for the heap where it used to be - failing every time on x86-64 and
  # never on AArch64, whose objects' files `DEPS` has always named.
  #
  -include $(X86_FP_OBJS:.o=.d)
endif

# Everything the kernel is built with, minus the ban on FP.
X86_FLAGS_FP := $(filter-out $(X86_NO_FP),$(X86_FLAGS))

$(X86_BUILD)/%.c.o: %.c
	@mkdir -p $(dir $@)
	$(CC) $(X86_FLAGS_FP) -MMD -MP -c $< -o $@

# The userland image, built for this architecture and turned into an array.
# The same two steps the ARM image takes, with the arch carried through
# `VARIANT` so the objects of the two never meet.
# `$(UBUILD)`, not a written-out path: inside the recursive call above it is
# `build/user-x86_64`, and naming it literally is how the two came to
# disagree once already.
# **What this image was built as**, rewritten only when it changes. Make
# compares times and not variants: `build/x86_64` is one directory for the
# lean image and the whole one, so after `make test262` (FULL=0) the gate's
# FULL=1 build found `init_bin.c` and `kosmos.bin` newer than the whole
# image's `init.bin` and kept the lean ones - and every suite booted a
# 1024x768 image without the browser's half (`testing.md` 18.846). The
# same stamp catches a source dropped from `X86_SRCS`, which relinked
# nothing either.
$(X86_BUILD)/variant: FORCE
	@mkdir -p $(dir $@)
	@echo '$(UBUILD) $(X86_FLAGS) $(X86_SRCS)' > $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@
	@rm -f $@.tmp

$(X86_BUILD)/init_bin.c: $(UBUILD)/init.bin tools/bin2c.py $(HOSTDIR)/imagesums $(X86_BUILD)/variant
	@mkdir -p $(dir $@)
	python3 tools/bin2c.py --incbin $(HOSTDIR)/imagesums $< init_image $@

.PHONY: x86 x86-build
#
# `FULL` is passed through rather than forced, and it has to be *passed*.
#
# Inside the recursive call `FULL` decides `FULL_IMAGE` and the rest, which decide
# `VARIANT`, which decides `UBUILD` - so leaving it out once built the
# userland into a directory the rule below did not name, and the image
# linked against whatever `init_bin.c` was lying there. It was one built
# before the user region moved, and the machine faulted at an address from
# the previous layout.
#
# It was `FULL=0` for as long as there was nothing to draw on. There is now.
x86-build:
	@mkdir -p $(X86_BUILD)
	@# `TEST` is passed for the same reason `FULL` is: it moves `VARIANT`,
	@# which moves `UBUILD`, and leaving it out builds the userland into a
	@# directory the rule below does not name. It also carries `UTESTDEFS`
	@# to the userland, where `main.c` grows a chunk for the suite to
	@# dispatch to.
	@$(MAKE) --no-print-directory ARCH=x86_64 FULL=$(FULL) TEST=$(TEST) $(X86_BUILD)/kosmos.bin

# Who this is and what it was built from, for the other architecture. A
# second rule rather than a shared one for the same reason the font has one:
# $(GEN) moves with the image variant and this build has no variants. The
# platform string is the one line that differs, and it is the line that
# makes `uname` on this machine say something true.
$(X86_BUILD)/version.c: FORCE
	@mkdir -p $(dir $@)
	@printf '/* Generated by the Makefile. Do not edit. */\n\nconst char kosmos_name[] = "$(OS_NAME)";\nconst char kernel_name[] = "$(KERNEL_NAME)";\nconst char kosmos_version[] = "$(VERSION)";\nconst char kosmos_build[] = "$(KOSMOS_BUILD)";\nconst char kosmos_date[] = "$(KOSMOS_DATE)";\nconst char kosmos_platform[] = "$(PLATFORM)";\n' > $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@
	@rm -f $@.tmp

# The same font the ARM image carries, from the same BDF through the same
# converter. A second copy of the rule rather than a shared one, because
# $(GEN) moves with the image variant and this build has no variants.
$(X86_BUILD)/font_8x16.c: assets/fonts/spleen-8x16.bdf tools/bdf2c.py
	@mkdir -p $(dir $@)
	python3 tools/bdf2c.py $< font_8x16 $@

$(X86_BUILD)/kosmos.bin: $(X86_SRCS) boot/x86_64/kosmos.ld $(X86_BUILD)/variant
	@mkdir -p $(X86_BUILD)
	$(CC) $(X86_FLAGS) -T boot/x86_64/kosmos.ld -Wl,--build-id=none \
	      -o $(X86_BUILD)/kosmos.elf $(X86_SRCS)
	$(OBJCOPY) -O binary $(X86_BUILD)/kosmos.elf $@
	@# What every source read, so a header alone changing rebuilds this.
	@$(CC) $(X86_FLAGS) -MM -MP -MT $@ $(filter %.c %.S,$(X86_SRCS)) > $@.d
	@echo "$@: $$(wc -c < $@) bytes"

# Accelerate it on a machine whose processor is the one being emulated.
#
# `make KVM=1 x86` on an x86-64 Linux host runs the guest on the host's own
# cores, which is the whole point of a second architecture: a PC running
# this natively rather than a PC emulating an ARM emulating this. It needs
# `-cpu host`, because KVM cannot pretend to be another processor - the same
# trade `make fast` makes on ARM, and it is why `make bench` stays on TCG.
#
# It does nothing on this Mac. Apple Silicon's hypervisor virtualises the
# processor it is, and that is not an x86-64.
ifeq ($(KVM),1)
X86_ACCEL := -accel kvm -cpu host
else
X86_ACCEL :=
endif

#
# The whole machine, the way `make qemu` gives it on ARM: a display, a
# keyboard, a pointer, a disk, a card and a sound device.
#
# `-vga none` is not optional. q35 adds a VGA adapter unless told not to,
# and QEMU scans out the *first* display device - so ramfb draws faithfully
# into memory nobody looks at, and a screenshot is 640x480 of black.
#
# `make SERIAL=1 x86` is the other one: no window, everything on the
# terminal, which is what `make serial` is on the other board.
# The same display the ARM target picks, so the window behaves the same way
# on this Mac and falls back to something sane elsewhere.
X86_DISPLAY := $(if $(filter Darwin,$(shell uname)),cocoa$(ZOOM_FLAG)$(FULLSCREEN_FLAG),gtk)

#
# **A tablet but no virtio keyboard.** q35's i8042 is the keyboard on this
# board - see `hal/pc/input_bind.c` - and leaving a virtio one attached
# would mean QEMU delivering keys to it instead, so the driver that has to
# work on a laptop would be the one never exercised. The tablet stays
# because the i8042's auxiliary port does not yet deliver.
#
# **And an NVMe drive rather than a virtio-blk one**, for that argument a
# second time. A ThinkPad's storage is NVMe or nothing - `docs/thinkpad.md`
# has the table, and there is no SATA option on the machine at all - so the
# driver that has to work there is the one this board exercises, and
# `hal/qemu-virt/` keeps virtio-blk so neither is orphaned.
#
# **And an Intel HDA controller rather than a virtio sound device**, for
# exactly that argument a third time. A laptop has an HDA controller and no
# virtio anything, `hal/pc/hda.c` is the driver that has to work there, and
# a machine configured with the easy device would leave it untested.
# `hal/qemu-virt/` still runs virtio-sound, so neither driver is orphaned.
#
X86_DEVICES := $(X86_DISPLAY) \
               -device virtio-tablet-pci \
               -device virtio-rng-pci \
               -device virtio-net-pci,netdev=n0 -netdev user,id=n0$(FORWARD) \
               -drive file=$(DISK),format=raw,if=none,id=d0 \
               -device nvme,drive=d0,serial=kosmos \
               -device ich9-intel-hda -device hda-output,audiodev=a0 \
               -audiodev coreaudio,id=a0

#
# A stick somebody can boot, which is the thing `-kernel` is not.
#
# **QEMU's `-kernel` is not a loader**, and every x86 boot in this project
# went through it for a long time. It reads the multiboot header, copies the
# image in and jumps - and it does not answer the video request, so the one
# path a laptop depends on entirely had never run. `docs/thinkpad.md` has what
# that hid: three faults, none of them a driver, all of them fatal and silent
# on a machine with no serial port.
#
# **The loader is Kosmos's own, and it was GRUB until 13 September 2026.**
# `boot/efi/` is `BOOTX64.EFI`: it claims the kernel's memory from the
# firmware by address, refuses on the screen what it cannot claim, keeps two
# copies of the kernel with a checksum a page, and checks and repairs them
# before and after ExitBootServices, then the kernel in its place. It hands
# over the Multiboot 2 tags GRUB did, so the kernel did not change for it.
# `docs/boot.md` has why: on the ThinkPad a GRUB-loaded image arrived with
# bytes already changed in some layouts, and under OVMF GRUB had been loading
# the kernel over memory the firmware keeps.
#
# Built with the same x86-64 compiler as the kernel, freestanding and
# position-independent, and linked as a PE32+ EFI application by the same
# binutils, whose `i386pep` emulation does it. No other tool is needed. It
# carries the kernel's boot-log font, because it draws its own lines: the
# ThinkPad's firmware console showed none of them.
#
EFI_LOADER := $(X86_BUILD)/BOOTX64.EFI
EFI_CFLAGS := -std=c11 -ffreestanding -fno-stack-protector -mno-red-zone \
              -mgeneral-regs-only -fpie -fvisibility=hidden \
              -fno-asynchronous-unwind-tables -fno-unwind-tables \
              -fno-tree-loop-distribute-patterns -O2 -Wall -Wextra -Werror

$(EFI_LOADER): boot/efi/loader.c boot/efi/mbi.c boot/efi/mbi.h boot/efi/trampoline.S \
               boot/efi/sums.c boot/efi/sums.h boot/efi/choice.c boot/efi/choice.h \
               $(X86_BUILD)/font_8x16.c
	@mkdir -p $(X86_BUILD)/efi
	x86_64-elf-gcc $(EFI_CFLAGS) -c boot/efi/loader.c -o $(X86_BUILD)/efi/loader.o
	x86_64-elf-gcc $(EFI_CFLAGS) -c boot/efi/mbi.c -o $(X86_BUILD)/efi/mbi.o
	x86_64-elf-gcc $(EFI_CFLAGS) -c boot/efi/sums.c -o $(X86_BUILD)/efi/sums.o
	x86_64-elf-gcc $(EFI_CFLAGS) -c boot/efi/choice.c -o $(X86_BUILD)/efi/choice.o
	x86_64-elf-gcc $(EFI_CFLAGS) -c $(X86_BUILD)/font_8x16.c -o $(X86_BUILD)/efi/font.o
	x86_64-elf-gcc -c boot/efi/trampoline.S -o $(X86_BUILD)/efi/trampoline.o
	x86_64-elf-objcopy -R .comment $(X86_BUILD)/efi/loader.o
	x86_64-elf-objcopy -R .comment $(X86_BUILD)/efi/mbi.o
	x86_64-elf-objcopy -R .comment $(X86_BUILD)/efi/sums.o
	x86_64-elf-objcopy -R .comment $(X86_BUILD)/efi/choice.o
	x86_64-elf-objcopy -R .comment $(X86_BUILD)/efi/font.o
	x86_64-elf-ld -m i386pep --subsystem 10 -e efi_main --image-base 0x10000000 \
	    -o $@ $(X86_BUILD)/efi/loader.o $(X86_BUILD)/efi/mbi.o $(X86_BUILD)/efi/sums.o \
	    $(X86_BUILD)/efi/choice.o $(X86_BUILD)/efi/font.o \
	    $(X86_BUILD)/efi/trampoline.o
	@ls -l $@

#
# And booting it the way the machine will: firmware, a loader, an image.
#
# `edk2-x86_64-code.fd` is OVMF, the same EDK II a ThinkPad's firmware is
# built from. `-vga std` gives it something to put a GOP on; a laptop has a
# panel and needs no equivalent.
#
OVMF_CODE := $(shell brew --prefix qemu 2>/dev/null)/share/qemu/edk2-x86_64-code.fd
OVMF_VARS := $(shell brew --prefix qemu 2>/dev/null)/share/qemu/edk2-i386-vars.fd

#
# **The closest thing to the ThinkPad that exists on this desk**, and the
# device list is a statement rather than a convenience.
#
# `make x86` is the whole system: ramfb, a virtio tablet, virtio networking,
# a virtio disk. Every one of those is QEMU's own and none of them is on a
# laptop. This machine has what the T14 has and nothing else - firmware that
# sets a mode, a loader, a panel, an i8042, and an Intel HDA controller - so
# anything that quietly depends on virtio fails here rather than on the
# hardware.
#
# What it therefore does *not* have, deliberately: a pointer, because the
# i8042's auxiliary port does not deliver yet and the TrackPoint is what it
# will be; a disk, because the T14's is NVMe and there is no driver; and a
# network card, because the I219 is not written either. The desktop comes up
# keyboard-only with `/Home` in memory, which is exactly what the first real
# boot will look like.
#
# 16 GB and 1920x1080 because that is the machine. Both were faults once:
# more than a gigabyte faulted at boot stage three until the boot page
# tables covered four, and the panel's 8 MB framebuffer is four times what
# OVMF offers by default.
#
PANEL ?= 1920x1080
PANEL_W := $(word 1,$(subst x, ,$(PANEL)))
PANEL_H := $(word 2,$(subst x, ,$(PANEL)))

#
# The stick, in one line.
#
# Builds the image and then hands it to `tools/mkusb.sh`, which is where
# every check lives: only external physical drives are offered, the answer
# is re-checked against that list, an internal drive and the running
# system's own disk are refused by two further routes, and the confirmation
# is the drive's name typed out rather than a `y`.
#
# A make target rather than a documented `dd` line, for the reason the
# script's own header gives: a `dd` copied out of a README is one keystroke
# from the disk this Mac boots from, and it gives no warning at all.
#
# **Named for its version, and a development build until Diego says
# otherwise.** Diego, 14 September 2026: "we always need 1 stable build we
# agree is stable to use", with `-stable` and `-development` in the names.
# So this writes `kosmos-usb-<version>-development.img`; a build he agrees is
# stable is renamed `-stable` by hand, the same bytes, never by a rebuild
# (`CLAUDE.md`, *How to work here*).
#
USB_IMG := $(X86_BUILD)/kosmos-usb-$(VERSION)-development.img

#
# The stick's image: a GPT, one EFI System Partition, Kosmos's loader and
# Kosmos.
#
# **One FAT partition, and the loader reads nothing else**, which is what a
# UEFI firmware is required to read. A `grub-mkrescue` ISO once booted perfectly under OVMF and
# dropped to `grub rescue>` on the ThinkPad, because its modules were only in
# an El Torito image the firmware did not choose. `tools/mkusb_image.py` has
# the rest.
#
# `KOSMOS_ARGS` is the kernel's command line - on a machine with no fw_cfg,
# the only way to give it a boot option. The loader reads it from
# `\boot\kosmos.cmdline`:
#
#     make usb KOSMOS_ARGS=opt/kosmos/smp=1
#
# **And `$(DISK)` on the stick as well, when it holds a filesystem** - the
# disk `make image FILES=...` makes, which is where Doom's WAD and Quake's
# pak live. The loader reads it into memory and hands it over, and Kosmos
# mounts it at boot, ahead of the machine's own drive; `hal/pc/blk_bind.c`
# says why. Only a disk `kfs.lua` can read goes on: `make qemu` leaves an
# empty one behind, and carrying that would hide a ThinkPad's NVMe `/Home`
# for nothing.
#
#     make image FILES="doom1.wad:/Home/doom1.wad pak0.pak:/Home/id1/pak0.pak"
#     make MEGA=1 usb
#
# **Or `/Home` in a partition of its own - the default since 19 September**
# (USB step 5f). A second partition beside the ESP, whose GUID the kernel is
# told: Kosmos opens `/Home` on the stick it started from through its own USB
# driver, and nothing is loaded into memory. **The ThinkPad has booted this
# layout four times** - `c70d9df`, `9af841c`, `895aa3f` and `b5ce4a4`, the
# last of which Diego used and called stable. It was a flag until 0.10.86 was
# built without it, as `CLAUDE.md` read, and came out the other layout; so it
# is the default, and `USB_HOME=disk` asks for the old one.
#
# **That `/Home` is made fresh for each stick, from a folder on this Mac**:
# `HOME_DIR`, `~/Kosmos/home`, at `STICK_HOME_MB` - 512 from 19 September
# ("from now on we need to make the drive image at least 512mb"), and 2048
# from 8 October: "i dont want a limit", "we format the stick to a certain
# size and thats it", "8gb", then "we can do a 2gb stick now" (`docs/diskfs.md`,
# *No limit*). The image is sparse, so the Mac holds the blocks in use;
# the stick is written whole. `tools/homeimage.py` has the rest. The folder
# is his and never the repository's.
#
#     make MEGA=1 x86-usb-image
#
# **And the desktop, started by itself.** Diego, 15 September: "i think the
# desktop should start automatically yes upon booting". The shell starts what
# `opt/kosmos/boot` names exactly as though it were typed, and the prompt is
# back when it ends. `USB_BOOT=` makes a stick that stops at the prompt.
#
USB_BOOT ?= wm

# **And its command line on the network**, by Telnet (`roadmap.md`, remote;
# Diego, 29 September - "no key, local network only", and started by itself
# on a development stick): `telnetd` on port 23, before the desktop.
# `USB_TELNETD=` makes a stick without it. A stick made stable is the same
# bytes renamed, so it keeps it.
#
# **And a release has none** (Diego, 29 November 2026: "Is good for testiny
# but when we build releases we switch it off because is a security
# hazard"): `RELEASE=1` - for anything published for another computer to
# run - empties it and refuses a `telnetd` word in `KOSMOS_ARGS`, so a
# release listens on nothing until somebody turns it on in Servers.
#
# **And it says it is one**: `opt/kosmos/release=1` on the stick, which
# takes Sandboxes, Linux and Automations out of the menus
# (`deskbarmenu.lua`, `RELEASE_HIDDEN`; `docs/release1.md` question 14).
# The QEMU release's scripts pass the same word.
#
ifeq ($(RELEASE),1)
USB_TELNETD :=
ifneq ($(findstring telnetd,$(KOSMOS_ARGS)),)
$(error RELEASE=1 builds without Telnet: take telnetd out of KOSMOS_ARGS)
endif
else
USB_TELNETD ?= 23
endif

# **And the installed applications** (`docs/elf.md` step 5): Doom, Quake
# and the Super Nintendo, each its Lua and its image, stripped, into
# `/Home/Apps/<name>` - the build's, over anything the folder has there -
# and the data a game plays from the top of the folder copied in beside
# them, since the WAD and the pak are part of the game (Diego, 27
# September) and the folder is his to leave as it is. `tools/installed.py`
# is the list, for this and for `install-apps`.
#
#
# **A machine booted over the network** (`roadmap.md`; Diego, 2 October:
# "lets try network boot"). `netboot` lays out what a boot server hands it -
# the loader, the kernel, the kernel's sums and the command line - and
# `netboot-serve` starts `dnsmasq` as a proxy to serve it, which asks for
# Diego's password (`tools/netboot-serve.sh`).
#
.PHONY: netboot netboot-serve

# `NETBOOT_ADD` - words after the shared ones: the screen's keys and pointer lent
# to a viewer from boot, for the build, boot and test loop (Diego, 3
# October), and **word to this Mac once the machine is up** (`ready.lua`,
# Diego, 10 October: "send a small message to the mac ... to let it know
# the kosmos is booted and ready") - to this Mac's address on its network,
# port `READY_PORT`, where `kosmos_telnet.py restart` listens. `make netboot
# NETBOOT_ADD=` serves the shared words alone.
READY_PORT ?= 47700
MAC_ADDRESS := $(shell ipconfig getifaddr en0 2>/dev/null)
PACKAGES_PORT ?= 47701
NETBOOT_ADD ?= opt/kosmos/vnc=control $(if $(MAC_ADDRESS),opt/kosmos/ready=$(MAC_ADDRESS):$(READY_PORT) opt/kosmos/packages=$(MAC_ADDRESS):$(PACKAGES_PORT))

# **And the packages this build offers, served** (`docs/packages.md` P6): a
# boot that names a package server finds one - its applications brought up
# to this build at login, and any it does not have installed on a click.
# **One command line for every machine** (`docs/boot.md`): it names no
# partition, and each machine finds its own `/Home` and `/Sandboxes`.

netboot: x86-build $(EFI_LOADER)
	python3 tools/netboot.py $(X86_BUILD)/kosmos.bin --loader $(EFI_LOADER) $(if $(NETBOOT_ADD),--add "$(NETBOOT_ADD)") --out build/netboot
	$(if $(MAC_ADDRESS),python3 tools/packages.py $(HOME_DIR) && bash tools/packages_up.sh $(PACKAGES_PORT))

netboot-serve:
	bash tools/netboot-serve.sh build/netboot

# **The packages this build offers** (`roadmap.md`, Kosmos App Store): Doom,
# Quake, the SNES and the developer files, each a zip of its folder made from
# this tree, with an index - for a Kosmos machine to fetch with `install`
# when it wants them, rather than have them pushed after every netboot
# (Diego, 12 October 2026: "i need them on demand"). `packages-serve` serves
# them on PACKAGES_PORT, which `make netboot` names on the command line.
packages:
	python3 tools/packages.py $(HOME_DIR)

# This build's Kosmos, signed and offered beside them (`docs/selfupdate.md` U3).
system-offer: x86-build
	python3 tools/system_release.py

packages-serve:
	python3 tools/packages_serve.py $(PACKAGES_PORT)

# **The M700's suite** (`roadmap.md`, a suite on the M700; Diego, 3
# October: "a subset of tests on the m700 mostly for performance tests and
# real Hardware"): this build served, the M700 restarted into it over
# Telnet, and `tools/run_m700.py` - its hardware checked, its numbers kept
# beside the last run's in build/m700, every application opened and
# pictured, all of it shown on the M700's screen as it goes. Needs the boot
# server running (`netboot-serve`) and the M700 on the network.
.PHONY: m700
m700: netboot
	python3 tools/run_m700.py --restart $(M700)

USB_HOME      ?= partition
HOME_DIR      ?= $(HOME)/Kosmos/home
STICK_HOME_MB ?= 2048
STICK_HOME    := build/stick-home.img

x86-usb-image: x86-build $(HOSTDIR)/lua $(EFI_LOADER)
	@if [ "$(USB_HOME)" = partition ]; then \
	    $(MAKE) --no-print-directory ARCH=x86_64 apps && \
	    python3 tools/homeimage.py "$(HOME_DIR)" $(STICK_HOME) $(STICK_HOME_MB) \
	        $$(python3 tools/installed.py x86_64 "$(HOME_DIR)") && \
	    echo "$(HOME_DIR) goes on the stick as /Home, $(STICK_HOME_MB) MB, in a partition of its own" && \
	    python3 tools/mkusb_image.py $(X86_BUILD)/kosmos.bin $(USB_IMG) --loader $(EFI_LOADER) --home $(STICK_HOME) $(if $(USB_BOOT),opt/kosmos/boot=$(USB_BOOT)) $(if $(USB_TELNETD),opt/kosmos/telnetd=$(USB_TELNETD)) $(if $(filter 1,$(RELEASE)),opt/kosmos/release=1) $(KOSMOS_ARGS) && \
	    python3 tools/packages.py --essentials $(USB_IMG:.img=.essentials.zip); \
	elif [ -f $(DISK) ] && $(HOSTDIR)/lua tools/kfs.lua ls $(DISK) >/dev/null 2>&1; then \
	    echo "$(DISK) goes on the stick too: the loader reads it and Kosmos mounts it"; \
	    python3 tools/mkusb_image.py $(X86_BUILD)/kosmos.bin $(USB_IMG) --loader $(EFI_LOADER) --disk $(DISK) $(if $(USB_BOOT),opt/kosmos/boot=$(USB_BOOT)) $(KOSMOS_ARGS); \
	else \
	    python3 tools/mkusb_image.py $(X86_BUILD)/kosmos.bin $(USB_IMG) --loader $(EFI_LOADER) $(if $(USB_BOOT),opt/kosmos/boot=$(USB_BOOT)) $(KOSMOS_ARGS); \
	fi
	@# **Its symbols, beside it** (`tools/profile_report.py`): a profile taken
	@# on the machine names its addresses from exactly these, and a rebuild
	@# after the stick was made would name them wrongly. The system's image,
	@# the kernel and the installed applications, unstripped, and no test
	@# program, which a stick never carries. **Cloned, on
	@# a Mac** (`cp -c`, APFS's clonefile): a copy cost 3.1 GB a stick, and
	@# a clone costs nothing until the build rewrites the file it came
	@# from; elsewhere `cp -c` fails and it is a plain copy.
	@S=$(USB_IMG:.img=.symbols); rm -rf $$S && mkdir -p $$S && \
	cp -c $(X86_BUILD)/kosmos.elf $$S/kernel.elf 2>/dev/null || cp $(X86_BUILD)/kosmos.elf $$S/kernel.elf; \
	i=$$($(MAKE) --no-print-directory -s ARCH=x86_64 FULL=$(FULL) ubuild-path)/init.elf; \
	cp -c $$i $$S/init.elf 2>/dev/null || cp $$i $$S/init.elf; \
	for a in build/user-x86_64/apps/*.elf; do case "$$a" in *test.elf|*/vkcts*.elf) continue;; esac; [ -f "$$a" ] && { cp -c "$$a" $$S/ 2>/dev/null || cp "$$a" $$S/; }; done; \
	echo "its symbols, for a profile taken on it: $$S"
	@python3 tools/tidy.py

# **Old development sticks taken out of build/** (`tools/tidy.py`): every
# `-stable` stick and the newest development one kept, the rest's image,
# pieces and symbols deleted; with them the stick's `/Home` copy, variants
# unbuilt for 30 days and loose logs older than 14. Run after every stick,
# and by itself here; `make tidy DRY=1` says what it would delete.
.PHONY: tidy
tidy:
	python3 tools/tidy.py $(if $(DRY),--dry)

# **The M700 from here, by Telnet** (`tools/kosmos_telnet.py`): a profile
# taken there, fetched and read, in one command. `HOST` is its address -
# `python3 tools/kosmos_telnet.py find` says which - and `SECONDS` how long.
.PHONY: remote-profile
remote-profile:
	@test -n "$(HOST)" || { echo "HOST=<address>; python3 tools/kosmos_telnet.py find says which"; exit 1; }
	@mkdir -p build/stick-profiles
	python3 tools/kosmos_telnet.py $(HOST) run "profile $(if $(SECONDS),$(SECONDS),30) remote"
	python3 tools/kosmos_telnet.py $(HOST) get /Home/profiles/remote.kprof build/stick-profiles/remote.kprof
	python3 tools/profile_report.py build/stick-profiles/remote.kprof

# Where this build's userland is, for a rule that has to name its `init.elf`.
.PHONY: ubuild-path
ubuild-path:
	@echo $(UBUILD)

# **A profile, named** (`roadmap.md`, the App Inspector's first step):
# `profile` on the machine, `make stick-log FILE=/Home/profiles/` here, and
# this reads the newest - or `KPROF=path` - against the symbols that ran,
# into `build/profiles/<name>.html` and the terminal.
.PHONY: profile-report
profile-report:
	@python3 tools/profile_report.py $(KPROF)

usb: x86-usb-image
	@bash tools/mkusb.sh $(USB_IMG)

# A file from `/Home` on a Kosmos stick, onto this Mac: `diagnose` on the
# machine, then `make stick-log` here, which puts `/Home/diagnose.txt` in
# `build/stick-diagnose.txt` - `FILE=/Home/log.txt` for what `log save` wrote,
# or any other file, and `FILE=/Home/acpi/` for a whole folder, into
# `build/stick-acpi/`. It reads the stick and never writes it; macOS asks for a
# password, because only root may read a whole disk (`tools/sticklog.sh`).
stick-log: $(HOSTDIR)/lua
	@bash tools/sticklog.sh $(if $(FILE),$(FILE),/Home/diagnose.txt) $(HOSTDIR)/lua

x86-uefi: x86-usb-image
	@cp $(OVMF_VARS) $(X86_BUILD)/ovmf-vars.fd
	qemu-system-x86_64 -M q35 -m $(if $(MEM),$(MEM),16G) -no-reboot \
	  -drive if=pflash,format=raw,unit=0,readonly=on,file=$(OVMF_CODE) \
	  -drive if=pflash,format=raw,unit=1,file=$(X86_BUILD)/ovmf-vars.fd \
	  -vga none -device VGA,xres=$(PANEL_W),yres=$(PANEL_H) \
	  -device ich9-intel-hda -device hda-output,audiodev=a0 \
	  -audiodev coreaudio,id=a0 \
	  $(if $(SERIAL),-display none -serial stdio,-display $(X86_DISPLAY) -serial mon:stdio) \
	  -device qemu-xhci,id=xhci \
	  -drive if=none,id=stick,format=raw,file=$(USB_IMG) \
	  -device usb-storage,bus=xhci.0,drive=stick

x86: x86-build $(DISK)
	qemu-system-x86_64 -M q35 -m 512M -no-reboot $(X86_ACCEL) -vga none \
	  $(if $(SERIAL),-nographic,-display $(X86_DISPLAY) -serial mon:stdio) \
	  $(X86_DEVICES) \
	  $(if $(BOOT),-fw_cfg name=opt/kosmos/boot$(comma)string=$(BOOT)) \
	  $(TELNETARG) \
	  -kernel $(X86_BUILD)/kosmos.bin

# The same machine, running on this Mac's own cores. See ACCEL above for
# what that costs and what it cannot be used for.
fast: $(TARGET) $(DISK)
	$(MAKE) FAST=1 qemu

# No window. The same system, serial only, which is how it ran until M6 and
# how it will run on a board with a cable and no monitor.
serial: $(TARGET) $(DISK)
	$(QEMU) $(QEMUFLAGS_SERIAL)

# **Every paved runway an airport with a code has** (`docs/flight.md` F8):
# OurAirports' two files at a pinned commit, fetched once into
# build/downloads and held to their sums, made into the one Flight carries.
build/airports/airports.tsv: tools/airports.py
	@mkdir -p $(dir $@)
	python3 tools/airports.py $@

# Recursive so the test image gets its own BUILD and its own flags. The
# runner lives on the host and owns the QEMU line for tests, because it needs
# semihosting and a timeout.
# The host half of the tests: every check that boots nothing. Seconds, and
# run by `tools/gate.py` beside the machines rather than before them.
host-check: build/airports/airports.tsv $(TZ_ZONES) $(HOSTDIR)/test_partition $(HOSTDIR)/test_wpa $(HOSTDIR)/test_wpa_x86 $(HOSTDIR)/test_ieee80211 $(HOSTDIR)/test_station $(HOSTDIR)/test_wifisim $(HOSTDIR)/test_rtl8xxxu $(HOSTDIR)/test_iwx $(HOSTDIR)/test_iwxba $(HOSTDIR)/test_iwxctl $(HOSTDIR)/test_firmware $(HOSTDIR)/test_pcmconvert $(HOSTDIR)/test_playback $(HOSTDIR)/test_progcount $(HOSTDIR)/test_keyfile $(HOSTDIR)/test_tlsserve $(HOSTDIR)/test_ntlmname $(HOSTDIR)/libsmb2/smb2-ls-async $(HOSTDIR)/libsmb2/smb2-cat-async $(HOSTDIR)/smb_fsattr $(HOSTDIR)/test_ramstore $(HOSTDIR)/test_clock $(HOSTDIR)/test_crypto $(HOSTDIR)/test_crypto_x86 $(HOSTDIR)/test_wireguard $(HOSTDIR)/test_wireguard_x86 $(HOSTDIR)/wgpeer $(HOSTDIR)/test_ssh $(HOSTDIR)/test_ssh_x86 $(HOSTDIR)/test_vt $(HOSTDIR)/test_vt_x86 $(HOSTDIR)/test_threadchan $(HOSTDIR)/test_irc $(HOSTDIR)/test_keymap $(KEYMAP_KEYS) $(KEYMAP_REFS) $(HOSTDIR)/test_spell $(SPELL_DICTS) $(HOSTDIR)/test_folderkit $(HOSTDIR)/test_xml $(HOSTDIR)/test_netfs_peer $(HOSTDIR)/test_netfs $(HOSTDIR)/test_ftp $(HOSTDIR)/test_smbsign $(HOSTDIR)/test_smbsign_x86 $(HOSTDIR)/test_e1000decode $(HOSTDIR)/test_tg3decode $(HOSTDIR)/test_r8169 $(HOSTDIR)/test_nvme $(HOSTDIR)/test_ahcidecode $(HOSTDIR)/test_x86dev $(HOSTDIR)/lua $(HOSTDIR)/test_diskcache $(HOSTDIR)/test_audioring $(HOSTDIR)/test_audiobands $(HOSTDIR)/test_audiobands_x86 $(HOSTDIR)/test_tcpreasm $(HOSTDIR)/test_fwrules $(HOSTDIR)/test_loaderfb $(HOSTDIR)/test_efiboot $(HOSTDIR)/test_choice $(HOSTDIR)/test_updatesign $(HOSTDIR)/test_pmmplace $(HOSTDIR)/test_freemap $(HOSTDIR)/test_apicdecode $(HOSTDIR)/test_i8042drain $(HOSTDIR)/test_smbiosdecode $(HOSTDIR)/test_usbdecode $(HOSTDIR)/test_uvcdecode $(HOSTDIR)/test_uacdecode $(HOSTDIR)/test_mididecode $(HOSTDIR)/test_btdecode $(HOSTDIR)/test_bthid $(HOSTDIR)/test_l2cap $(HOSTDIR)/test_btsmp $(HOSTDIR)/test_btle $(HOSTDIR)/test_depth $(HOSTDIR)/test_backlightdecode $(HOSTDIR)/test_intelgpu_decode $(HOSTDIR)/test_intelgpu_display $(HOSTDIR)/test_edid $(HOSTDIR)/test_mediasound $(HOSTDIR)/test_amdgpu_decode $(HOSTDIR)/test_amdgpu_engine $(HOSTDIR)/test_intelgpu_lrc $(HOSTDIR)/test_intelgpu_ctx $(HOSTDIR)/test_intelgpu_kernel $(HOSTDIR)/test_eu_emu $(HOSTDIR)/eu_run $(HOSTDIR)/test_compute $(HOSTDIR)/test_s5decode $(HOSTDIR)/test_batterydecode $(HOSTDIR)/test_paddecode $(HOSTDIR)/test_storagedecode $(HOSTDIR)/test_fatdecode $(HOSTDIR)/test_exfatdecode $(HOSTDIR)/test_hfsplusdecode $(HOSTDIR)/hfsls $(HOSTDIR)/test_dnsmsg $(HOSTDIR)/test_netprobe $(HOSTDIR)/fatls $(HOSTDIR)/fatput $(HOSTDIR)/mkntfs $(HOSTDIR)/ntfsput $(HOSTDIR)/ntfsls $(HOSTDIR)/test_drivesdecode $(HOSTDIR)/test_scan $(HOSTDIR)/test_string $(HOSTDIR)/test_string_kernel $(HOSTDIR)/test_imagesum $(HOSTDIR)/test_elfimage $(HOSTDIR)/test_debug $(HOSTDIR)/test_snesblit $(HOSTDIR)/test_shadow $(HOSTDIR)/test_draw $(HOSTDIR)/test_yuv $(HOSTDIR)/test_yuv_x86 $(HOSTDIR)/test_pack $(HOSTDIR)/test_pack_x86 $(HOSTDIR)/test_picture_decode $(HOSTDIR)/test_exif $(HOSTDIR)/test_exif_x86 $(HOSTDIR)/test_picture_formats $(HOSTDIR)/test_picture_formats_x86 $(HOSTDIR)/test_glb $(HOSTDIR)/test_crop $(HOSTDIR)/test_crop_x86 $(HOSTDIR)/test_blur $(HOSTDIR)/test_blur_x86 $(HOSTDIR)/test_blendmode $(HOSTDIR)/test_blendmode_x86 $(HOSTDIR)/test_resample $(HOSTDIR)/test_resample_x86 $(HOSTDIR)/test_scopes $(HOSTDIR)/test_scopes_x86 $(HOSTDIR)/test_effects $(HOSTDIR)/test_effects_x86 $(HOSTDIR)/test_grade $(HOSTDIR)/test_grade_x86 $(HOSTDIR)/test_develop $(HOSTDIR)/test_develop_x86 $(HOSTDIR)/test_canvas $(HOSTDIR)/test_canvas_x86 $(HOSTDIR)/test_canvas_nocopy $(HOSTDIR)/test_brush $(HOSTDIR)/test_brush_x86 $(HOSTDIR)/test_brush_shift $(HOSTDIR)/test_lens $(HOSTDIR)/test_lens_x86 $(HOSTDIR)/test_zrle $(HOSTDIR)/test_zsync $(HOSTDIR)/test_raster $(HOSTDIR)/test_raster_x86 $(HOSTDIR)/test_path $(HOSTDIR)/test_svg $(HOSTDIR)/test_map $(HOSTDIR)/port-alder.pmtiles $(HOSTDIR)/test_httpc $(HOSTDIR)/test_icy $(HOSTDIR)/test_diskdoor $(HOSTDIR)/test_narrowing $(HOSTDIR)/test_permits $(HOSTDIR)/test_folderwatch $(HOSTDIR)/test_filelock $(HOSTDIR)/test_smbpath $(HOSTDIR)/test_smbrpc $(HOSTDIR)/test_mail $(HOSTDIR)/test_rows $(HOSTDIR)/test_rows_x86 $(HOSTDIR)/test_gunzip $(HOSTDIR)/test_glob $(HOSTDIR)/test_inet $(HOSTDIR)/test_k3d $(HOSTDIR)/test_terrain $(HOSTDIR)/test_extrude $(HOSTDIR)/test_fbx $(HOSTDIR)/test_trace $(HOSTDIR)/test_k3d_gpu $(HOSTDIR)/test_record $(HOSTDIR)/test_time $(HOSTDIR)/test_synth $(HOSTDIR)/test_dsp $(HOSTDIR)/test_dsp_x86 $(HOSTDIR)/test_audiograph $(HOSTDIR)/test_audiograph_x86 $(HOSTDIR)/test_series $(HOSTDIR)/test_llm $(HOSTDIR)/test_llmdot $(HOSTDIR)/test_llmdot_x86 $(HOSTDIR)/llm_answer $(HOSTDIR)/llm_answer_x86 $(HOSTDIR)/test_picture
	@# No C outside `kosmos_lua_open` puts a name into every Lua state.
	@# Doom's, Quake's and the Super Nintendo's kits did, and a global with
	@# a program's name hides the program from the prompt: `snes --scale 3`
	@# printed a table. This reads the source, so it sees every variant -
	@# `MEGA=1` included, which the display harness never boots. It also
	@# found the one the move itself left behind. design.md §6.
	@# Comment lines are skipped: the first version matched the comment in
	@# `sys_user.c` that says this search exists, and failed on it.
	@if grep -rn --include='*.c' --include='*.h' --exclude-dir=upstream \
	    'lua_setglobal\|lua_pushglobaltable\|LUA_RIDX_GLOBALS' \
	    user runtime lua/kosmos | grep -v '^user/init/lua_glue.c:' \
	    | grep -v '^[^:]*:[0-9]*: *\(/\*\|\*\|//\)'; then \
	    echo "FAIL: C sets a Lua global outside kosmos_lua_open. A kit is"; \
	    echo "      reached with use(\"/kits/<name>\"); see design.md §6."; \
	    exit 1; \
	fi
	@echo "cglobals: no C sets a Lua global outside kosmos_lua_open"
	@# **Every setting through the settings kit** (Diego, 4 October: "So
	@# apps use that kit instead of inventing their own way"). Nothing in an
	@# application, a program or a library names the settings folder but
	@# `prefs.lua`, which reads and writes it as text for all of them -
	@# `prefs.open(name, defaults)`, `prefs.folder(name)`. A comment may say it.
	@if grep -rn '/Home/Preferences' user/bin user/lib user/installed \
	    | grep -v '^user/lib/prefs.lua:' \
	    | grep -v '^[^:]*:[0-9]*: *--'; then \
	    echo "FAIL: a program names /Home/Preferences itself. A setting goes"; \
	    echo "      through use(\"/Kosmos/Libraries/prefs.lua\"); see design.md 8.3e."; \
	    exit 1; \
	fi
	@echo "prefs: every setting through the settings kit"
	@# No local declared twice in one scope (testing.md 18.960): Flight's
	@# second `TIMES` ended it with no line to show where. Then every
	@# airport Flight can start from, and the library that answers which
	@# (`docs/flight.md` F8, testing.md 18.962).
	@# And Mail's conversations, OAuth 2 and signatures (`docs/mailrework.md`,
	@# R4, R6 and D4c).
	$(HOSTDIR)/lua tools/test_mailthreads.lua
	$(HOSTDIR)/lua tools/test_lastwords.lua
	$(HOSTDIR)/lua tools/test_conversations.lua
	$(HOSTDIR)/lua tools/test_invitation.lua
	$(HOSTDIR)/lua tools/test_answertext.lua
	$(HOSTDIR)/lua tools/test_oauth.lua
	$(HOSTDIR)/lua tools/test_mailsigs.lua
	$(HOSTDIR)/lua tools/test_listchoice.lua
	$(HOSTDIR)/lua tools/test_mailrules.lua
	$(HOSTDIR)/lua tools/test_mailtext.lua
	$(HOSTDIR)/lua tools/test_people.lua
	$(HOSTDIR)/lua tools/test_mailnames.lua
	$(HOSTDIR)/lua tools/test_weather.lua
	$(HOSTDIR)/lua tools/test_signalpath.lua
	@# And the address book a composer completes from, which crosses back
	@# from Mail's window's worker as a list (`docs/mailrework.md` R2).
	$(HOSTDIR)/lua tools/test_addresses.lua
	@# Welcome's What's new: the changes library and the tree's own files
	@# (`docs/welcome.md` 2.3, W1).
	$(HOSTDIR)/lua tools/test_changes.lua
	$(HOSTDIR)/lua tools/test_consent.lua
	$(HOSTDIR)/lua tools/test_panels.lua
	@# The words of Network's Connections page (`docs/netadapters.html`).
	$(HOSTDIR)/lua tools/test_connections.lua
	@# A time server's packet and arithmetic (`docs/timesync.md` T1).
	$(HOSTDIR)/lua tools/test_sntp.lua
	python3 tools/test_tzif.py $(HOSTDIR)/lua
	$(HOSTDIR)/lua tools/test_apk.lua
	$(HOSTDIR)/lua tools/test_pe.lua
	$(HOSTDIR)/lua tools/test_wine.lua
	$(HOSTDIR)/lua tools/test_airports.lua build/airports/airports.tsv
	@# Flight's model flown on this machine (`docs/flight.md` F10b): both
	@# aircraft under the autopilot, then the control - its integrators
	@# frozen - which must fail.
	$(HOSTDIR)/lua tools/test_flightmodel.lua build/airports/airports.tsv
	@for c in frozen no-descent no-flare; do \
	  if $(HOSTDIR)/lua tools/test_flightmodel.lua build/airports/airports.tsv $$c >/dev/null; then \
	    echo "FAIL: the flight model's control $$c passed: the checks do not bite"; exit 1; fi; done
	@$(HOSTDIR)/lua tools/luaredefined.lua $$(find user -name '*.lua' -not -path '*/upstream/*' | sort)
	@# The format, `kfs.c`, on this machine before anything is booted - the
	@# fastest of these and the one that fails first when the disk layout is
	@# wrong - plain and through the disk server's cache (`docs/diskfs.md`).
	$(HOSTDIR)/lua tools/test_kfs.lua
	KFS_CACHE=1 $(HOSTDIR)/lua tools/test_kfs.lua
	@# And the host's disk tool through every command, twice: the same
	@# images and the same words both times (step 2; held to the Lua's until
	@# step 4 took the Lua out).
	python3 tools/test_kfs_tool.py
	@# `/Sandboxes` added to a stick with `/Home` left as it was: the table
	@# moved to the stick's end, one partition after `/Home`, the word on
	@# the command line - and a stick it refuses left byte for byte
	@# (`docs/linux.md` L1).
	python3 tools/test_stick_drive.py
	python3 tools/test_init_caps.py
	python3 tools/test_declared_icons.py
	@if python3 tools/test_declared_icons.py --absent >/dev/null; then \
	  echo "FAIL: test_declared_icons's control passed: the check does not bite"; exit 1; fi
	@# The disk server's reader of `sys.pack`'s tables, held to the
	@# serialiser itself (step 3).
	$(HOSTDIR)/lua tools/test_packflat.lua
	@# /Temporary's store, which grows to a ceiling, and the one door to a
	@# region, whose windows land each at its own offset (5 October 2026).
	$(HOSTDIR)/test_ramstore
	@# Which programs read and wrote a drive (Disk Monitor's D2).
	$(HOSTDIR)/test_progcount
	$(HOSTDIR)/lua tools/test_regions.lua
	@# The RFB kit, both sides of VNC: vncd's and Remote Screen's handshake,
	@# messages and keysyms, its DES held to OpenSSL's (`docs/screens.md`).
	$(HOSTDIR)/lua tools/test_rfb.lua
	@# The paths, text and addresses every program shares, one copy of each
	@# since the second half of the review's second copies (5 October 2026):
	@# a path made whole and a folder with its parents; thousands, a bar and
	@# lines; an address both ways and a network program's scaffolding.
	$(HOSTDIR)/lua tools/test_files.lua
	@# Music's covers (`docs/covers.md`): a folder's picture, the file's own,
	@# and the archive's answer, held to fixtures without a network.
	$(HOSTDIR)/lua tools/test_covers.lua
	$(HOSTDIR)/lua tools/test_shell.lua
	$(HOSTDIR)/lua tools/test_text.lua
	$(HOSTDIR)/lua tools/test_ipv4.lua
	@# libsmb2, as vendored, against Samba run as the user on this Mac, at
	@# every dialect sharing will speak (`docs/sharing.md` N0); a skip that
	@# says so where Homebrew's Samba is not installed.
	python3 tools/test_smbpeer.py $(HOSTDIR)/libsmb2
	@# And what a server calls itself, out of NTLM's challenge: its NetBIOS
	@# computer name, its DNS name's first label, and never a piece of its
	@# address, which is what macOS's server named itself (18.415).
	$(HOSTDIR)/test_ntlmname
	$(HOSTDIR)/test_diskcache
	@# And what an audio file says about itself - ID3v2, ID3v1 and a WAV's
	@# INFO - read through the same tags.lua Music uses, on this machine.
	$(HOSTDIR)/lua tools/test_tags.lua
	@# And the Library kit over an fs in memory: albums, compilations, a file
	@# read again only when its stamp or size moved, search and smart rules
	@# (`docs/player.md` P4).
	$(HOSTDIR)/lua tools/test_library.lua
	@# And what comes next in the play queue, changed while a song plays.
	$(HOSTDIR)/lua tools/test_playqueue.lua
	@# And Photo Viewer's folder, zoom and facts in words, and the Library
	@# kit's photo: facts kept on a file (docs/photos.md V1, V2), with its
	@# controls: a folder reversed, a pan that moves nothing, a stamp moved.
	$(HOSTDIR)/lua tools/test_photos.lua
	@# And the crop frame, kept inside the picture whatever is done to it.
	$(HOSTDIR)/lua tools/test_cropframe.lua
	@# And every monitor's differences from two readings, the M700's
	@# (`docs/sysmonitor.md` S2): a counter that wrapped, a server started
	@# again, a source that vanished, a first reading; then the controls.
	$(HOSTDIR)/lua tools/test_meters.lua
	@for c in no-seconds no-wrap no-first no-lanes; do \
	  if $(HOSTDIR)/lua tools/test_meters.lua $$c >/dev/null; then \
	    echo "FAIL: the meters' control $$c passed: the checks do not bite"; exit 1; fi; done
	$(HOSTDIR)/lua tools/test_procshare.lua
	$(HOSTDIR)/lua tools/test_verdict.lua
	@# The kit's keys: every sequence the board makes read back whole, as
	@# its key and its modifiers, and nothing typed that was not (6n, step 0).
	$(HOSTDIR)/lua tools/test_keys.lua
	@# The browser's favorites as files: names from titles, the order they
	@# were starred, folders, and removed wherever kept (`roadmap.md` 6zz d3).
	$(HOSTDIR)/lua tools/test_favorites.lua
	@# And its history on the disk, a file a day: recorded once a day each,
	@# lately across days, searched, and let go after its days (6zz d4).
	$(HOSTDIR)/lua tools/test_history.lua
	@# And the sites' icons: which file, when one is wanted, let go.
	$(HOSTDIR)/lua tools/test_siteicons.lua
	@# The documents opened lately and where each was left, one library
	@# for the Text Editor and the PDF Viewer (`docs/pdfview.md` step 5).
	$(HOSTDIR)/lua tools/test_recentdocs.lua
	@# The office templates' list: Blank first, the system's then one's own,
	@# only an application's own files (`docs/office.md` O4); then the controls.
	$(HOSTDIR)/lua tools/test_templates.lua
	@for c in no-blank no-filter; do \
	  if $(HOSTDIR)/lua tools/test_templates.lua $$c >/dev/null 2>&1; then \
	    echo "FAIL: the templates' control $$c passed: the checks do not bite"; exit 1; fi; done
	@# Saved hosts and known server keys, the libraries Remote Terminal and
	@# ssh share (`docs/sshclient.md` R1).
	$(HOSTDIR)/lua tools/test_remotehosts.lua
	@# And its settings: read back as written, false included, and what is
	@# not one of the choices the default (6zz d5).
	$(HOSTDIR)/lua tools/test_browserprefs.lua
	@# Filter lists in Adblock Plus syntax into WebKit's content rules,
	@# every pattern one WebKit takes (`docs/adblock.md` B2).
	$(HOSTDIR)/lua tools/test_filters.lua
	@# The IDE's editor: the text it edits, every edit undoable, and Lua
	@# coloured a line at a time with what carries across lines (6n, step 1).
	$(HOSTDIR)/lua tools/test_textbuf.lua
	@# And Text Editor's page: where a line breaks into rows, and the
	@# caret's steps whole characters (`roadmap.md` 6zs).
	$(HOSTDIR)/lua tools/test_docview.lua
	@# And the Markdown it styles while it is written (6zs step 2).
	$(HOSTDIR)/lua tools/test_mdstyle.lua
	@# And the Synth Kit's engine, heard: Groove's sound (6zh).
	$(HOSTDIR)/test_synth tools/test_synth.lua
	@# And Groove's Lua held to it: the sound bank, the demos, projects.
	$(HOSTDIR)/test_synth tools/test_groove.lua
	@# The LLM Kit held to llama.cpp on the real models is `host-llm-check`,
	@# a suite of its own beside this one; here, the tiny phi-2, in all
	@# three of the kit's row types, in a second.
	$(HOSTDIR)/test_llm build/models/tiny-phi2.Q8_0.gguf tools/llm_reference_tiny-phi2.Q8_0.txt
	$(HOSTDIR)/test_llm build/models/tiny-phi2.Q4_0.gguf tools/llm_reference_tiny-phi2.Q4_0.txt
	$(HOSTDIR)/test_llm build/models/tiny-phi2.F16.gguf tools/llm_reference_tiny-phi2.F16.txt
	@# And the Q4_0 one again with its products on the GPU, in the emulator:
	@# the same checks, and its logits the processor's to the bit (X7 G3).
	$(HOSTDIR)/test_llm --gpu build/models/tiny-phi2.Q4_0.gguf tools/llm_reference_tiny-phi2.Q4_0.txt
	@# And its vector rows held to its scalar ones, to the bit (X2).
	$(HOSTDIR)/test_llmdot
	@# Under Rosetta twice: as CPUID has it, which hides AVX, and with AVX
	@# advertised - Rosetta runs AVX2, and its loops are the M700's.
	$(HOSTDIR)/test_llmdot_x86
	ROSETTA_ADVERTISE_AVX=1 $(HOSTDIR)/test_llmdot_x86
	@# And a whole answer, on this Mac and on an x86, to the byte (18.984).
	python3 tools/test_llmsame.py build/models/tiny-phi2.Q8_0.gguf $(HOSTDIR)/llm_answer $(HOSTDIR)/llm_answer_x86
	$(HOSTDIR)/lua tools/test_lualex.lua
	$(HOSTDIR)/lua tools/test_clex.lua
	$(HOSTDIR)/lua tools/test_cdoc.lua
	@# And its checking: Lua's own parser, and the vendored luacheck loaded
	@# as the machine loads it (6n, step 4).
	$(HOSTDIR)/lua tools/test_lint.lua
	@# And what a library offers, read from its source - the IDE's
	@# suggestions and its check of a name a library has not got (6n, step 5).
	$(HOSTDIR)/lua tools/test_libdoc.lua
	@# JSON, and Cafesa3D's scenes read out of glTF: the samples written
	@# here and read back, their two descriptions held to each other.
	$(HOSTDIR)/lua tools/test_json.lua
	@# A stream of events, cut at every byte.
	$(HOSTDIR)/lua tools/test_sse.lua user/lib/sse.lua
	python3 tools/cafesa3d_samples.py $(HOSTDIR)/scenes
	$(HOSTDIR)/lua tools/test_scenefile.lua $(HOSTDIR)/scenes
	@# And Cafesa3D's tutorial held to Cafesa3D: every page and picture
	@# reachable from the first page, every picture one the browser can
	@# decode at the size its page gives it, only what the browser draws,
	@# and every control a page names in bold one the application has.
	$(HOSTDIR)/lua tools/test_tutorial.lua $(TUTORIAL_FILES)
	$(HOSTDIR)/lua tools/test_tutorial.lua --app user/bin/apps/ide.lua \
	    --prefix tutorial/ide/ $(IDE_TUTORIAL_FILES)
	@# The WAV header walker, likewise: pure Lua over a reader, so the
	@# awkward headers can be built by hand rather than found in the wild.
	$(HOSTDIR)/lua tools/test_wav.lua
	$(HOSTDIR)/lua tools/test_iconlayout.lua
	@# The themes that ship, colours and faces (roadmap 5s): each read with
	@# no complaint, every face one the image embeds - which is why it is
	@# handed FONT_FILES - and Plex as docs/plex.html lists it.
	$(HOSTDIR)/lua tools/test_theme.lua $(FONT_FILES)
	@# The type scale (`docs/astra.md` A1, `hig.md` 11a): its steps as
	@# agreed, and no size written into a `ui.sized` call outside the
	@# files it lists, each with why.
	$(HOSTDIR)/lua tools/test_typescale.lua $(sort $(shell find user/bin user/lib \
	    user/installed user/desktops -name '*.lua' -type f))
	@# A stick updated in place: the start-up partition replaced, /Home kept.
	python3 tools/test_stickupdate.py
	@# Labels that open something end in one character, never three full stops.
	$(HOSTDIR)/lua tools/test_labels.lua $(sort $(shell find user/bin user/lib \
	        user/installed user/desktops -name '*.lua'))
	@# No message in the passive voice (`hig.md` 11, rule 9).
	python3 tools/test_voice.py
	$(HOSTDIR)/lua tools/test_words.lua
	python3 tools/messages.py es --check
	@# The dock's arithmetic (roadmap, a dock at the bottom): its cells for
	@# what is pinned and what runs, where each goes, what a press does.
	$(HOSTDIR)/lua tools/test_dock.lua
	$(HOSTDIR)/lua tools/test_launchgrid.lua
	@# The places inside applications the launcher pad finds (search.md Q8).
	$(HOSTDIR)/lua tools/test_launchplaces.lua $(sort $(wildcard user/bin/apps/*.lua))
	@# A table as text, values only: what a settings file is.
	$(HOSTDIR)/lua tools/test_tabletext.lua
	@# The settings kit every application keeps its settings with.
	$(HOSTDIR)/lua tools/test_prefs.lua
	@# Kosmos Write's document (docs/write.md, W1): checked once is
	@# checked, out as text and back the same, and what a hundred pages cost.
	$(HOSTDIR)/lua tools/test_writedoc.lua
	@# Its pages (W2): lines broken and placed, pages filled without a
	@# line left alone, and which face a look is set in.
	$(HOSTDIR)/lua tools/test_pageset.lua
	$(HOSTDIR)/lua tools/test_spellmarks.lua
	$(HOSTDIR)/lua tools/test_textedit.lua
	$(HOSTDIR)/lua tools/test_outline.lua
	@# And its own styles, updated, added, renamed and deleted (R2).
	$(HOSTDIR)/lua tools/test_stylebook.lua
	@# Text and Markdown into a document, and a document as HTML and back.
	$(HOSTDIR)/lua tools/test_textdoc.lua
	@# One line edited (fieldedit.lua): what ui.field and pk.textfield share -
	@# the caret, a word and a line chosen, cut, copy and paste, and a
	@# password's field refusing to copy.
	$(HOSTDIR)/lua tools/test_fieldedit.lua
	$(HOSTDIR)/lua tools/test_findreplace.lua
	@# Its hyphenation (W4e) and its DOCX (W6).
	$(HOSTDIR)/lua tools/test_hyphen.lua
	$(HOSTDIR)/lua tools/test_docx.lua
	@# The Deskbar's menu, read off a folder tree - what counts as an item,
	@# what order things come in, how deep a folder may go. The store it
	@# reads through is a table here, which is the whole reason the reading
	@# lives in `/lib` and not inside the Deskbar.
	$(HOSTDIR)/lua tools/test_deskbarmenu.lua
	@# Which mount a path belongs to, from init.lua itself.
	$(HOSTDIR)/lua tools/test_mountmatch.lua
	@# Why an application did not start, in a person's words, for the
	@# window that says it (docs/launchfail.html).
	$(HOSTDIR)/lua tools/test_launchwhy.lua
	@# A network's sign-in page told from the internet.
	$(HOSTDIR)/lua tools/test_signin.lua
	$(HOSTDIR)/lua tools/test_crashreport.lua
	@# Kosmos Backlog's items (docs/backlog.md B1), and its control, which
	@# takes any state in an answer and must fail.
	$(HOSTDIR)/lua tools/test_backlog.lua
	@if $(HOSTDIR)/lua tools/test_backlog.lua trusting >/dev/null; then \
	  echo "FAIL: test_backlog's control passed: the checks do not bite"; exit 1; fi
	@# The marks' geometry (docs/backlog.md B6), and its control, an arrow's
	@# head drawn along its shaft, which must fail.
	$(HOSTDIR)/lua tools/test_annotate.lua
	@if $(HOSTDIR)/lua tools/test_annotate.lua straight >/dev/null; then \
	  echo "FAIL: test_annotate's control passed: the checks do not bite"; exit 1; fi
	$(HOSTDIR)/lua tools/test_places.lua
	@# Shares as a window shows them (docs/sharing.md N6): the Network
	@# group, an address as typed, the status line, the gone-away banner.
	$(HOSTDIR)/lua tools/test_netshares.lua
	@# What a right click offers on each kind of thing, and how Info counts
	@# a folder a slice at a time (`roadmap.md` 6za).
	$(HOSTDIR)/lua tools/test_filemenu.lua
	@# The file view Tracker draws its files with and the Open and Save
	@# panel will (docs/openpanel.md O1): a click, a double click, a band,
	@# a heading and the keys, and the order rows are shown in.
	$(HOSTDIR)/lua tools/test_fileview.lua
	$(HOSTDIR)/lua tools/test_tally.lua
	@# The local time of a moment: the Deskbar's clock, and Info's Modified.
	$(HOSTDIR)/lua tools/test_clock.lua
	$(HOSTDIR)/lua tools/test_wgconf.lua
	@# What kind of thing a process is, for Processes: a driver by its
	@# device authority, a server by init starting it, the rest by /bin.
	$(HOSTDIR)/lua tools/test_prockind.lua
	@# And what a file *is*: the attribute first, the extension second.
	$(HOSTDIR)/lua tools/test_filetypes.lua $(wildcard user/bin/apps/*.lua user/bin/apps/*/*.lua user/bin/programs/*.lua user/installed/*/*.lua)
	@# And the audio ring's position arithmetic. It models the client, the
	@# server and the device queue, because the thing worth asserting is
	@# that a period taken out of the ring is not yet a period heard.
	$(HOSTDIR)/test_audioring
	@# And the spectrum's bands, both ways (P10a).
	$(HOSTDIR)/test_audiobands
	$(HOSTDIR)/test_audiobands_x86
	@# And the Series Kit: rings, steps, gaps, and ui.history drawn as before (S1).
	$(HOSTDIR)/test_series
	@# And what TCP keeps that arrived ahead of the next byte expected.
	$(HOSTDIR)/test_tcpreasm
	@# And who may reach this machine from outside.
	$(HOSTDIR)/test_fwrules
	@# And the scanf family's scanner, which reads Quake's demos out of a
	@# pak: `%f` writes a float, and nothing past a length is read.
	$(HOSTDIR)/test_scan
	@# And the libc's memcpy, memset, memcmp and memmove, against a byte
	@# loop at every alignment, as a process links them and as the kernel
	@# does - the two copies take different paths (`testing.md` 18.329).
	$(HOSTDIR)/test_string
	$(HOSTDIR)/test_string_kernel
	@#
	@# And where the page bitmap goes, which is the same shape of test one
	@# layer down: arithmetic with an awkward case that firmware produces
	@# and QEMU does not.
	$(HOSTDIR)/test_pmmplace
	$(HOSTDIR)/test_freemap
	$(HOSTDIR)/test_loaderfb
	$(HOSTDIR)/test_efiboot
	$(HOSTDIR)/test_choice
	$(HOSTDIR)/test_updatesign user/lib/packages.lua
	$(HOSTDIR)/test_apicdecode
	$(HOSTDIR)/test_i8042drain
	$(HOSTDIR)/test_clock
	$(HOSTDIR)/test_crypto
	$(HOSTDIR)/test_crypto_x86
	@# And Wi-Fi: WPA2's cryptography, the frames, the station (`docs/wifi.md`).
	$(HOSTDIR)/test_wpa
	$(HOSTDIR)/test_wpa_x86
	$(HOSTDIR)/test_ieee80211
	$(HOSTDIR)/test_station
	$(HOSTDIR)/test_wifisim
	$(HOSTDIR)/test_rtl8xxxu
	$(HOSTDIR)/test_iwx
	$(HOSTDIR)/test_iwxba
	$(HOSTDIR)/test_iwxctl
	$(HOSTDIR)/test_firmware
	@# And WireGuard, against itself and against wireguard-go (`docs/vpn.md` V2).
	$(HOSTDIR)/test_wireguard $(HOSTDIR)/wgpeer
	$(HOSTDIR)/test_wireguard_x86 $(HOSTDIR)/wgpeer
	@# And SSH, against itself and against the Mac's own OpenSSH (`docs/ssh.md`).
	$(HOSTDIR)/test_ssh
	$(HOSTDIR)/test_ssh_x86
	@# And Transfer's SFTP under /Network, against a server of the SSH Kit's own (T3-T5).
	$(HOSTDIR)/test_netfs
	@# And the FTP Kit and FTP/FTPS under /Network, against tools/ftppeer.py (T7).
	$(HOSTDIR)/test_ftp
	@# And the VT Kit, against recorded xterm sessions (S7).
	$(HOSTDIR)/test_vt
	$(HOSTDIR)/test_vt_x86
	@# And the Thread Kit's channels, between two Lua states (`docs/nowait.md`, N2).
	$(HOSTDIR)/test_threadchan
	@# And the IRC Kit, against ircdocs' parser tests (`docs/irc.md`, C1).
	$(HOSTDIR)/test_irc
	@# And the Keymap Kit, four layouts typed against xkb (`docs/keys.md`, K1).
	$(HOSTDIR)/test_keymap assets/xkb/keycodes/evdev build/keys $(KEYMAP_LAYOUTS)
	@# And the Spelling Kit, over both dictionaries' graphs (`docs/office.md` O3).
	$(HOSTDIR)/test_spell $(SPELL_DICTS)
	@# And the Folder Kit, a folder's rows sorted and filtered (`docs/openpanel.md` O3).
	$(HOSTDIR)/test_folderkit
	@# And the XML Kit, and Word's files opened through it (O7, R3).
	$(HOSTDIR)/test_xml
	python3 tools/fixtures/docx/make.py $(HOSTDIR)/docx
	$(HOSTDIR)/test_xml tools/test_docxread.lua $(HOSTDIR)/docx
	@# And the feed library, News's (`docs/news.md` N1): four formats, dates,
	@# merging, OPML and discovery, over `tools/feeds/`.
	$(HOSTDIR)/test_xml tools/test_feeds.lua tools/feeds
	@# And the keyring's file, sealed whole (`docs/keyring.md`, K2).
	$(HOSTDIR)/test_keyfile
	@# And a TLS server here, with a certificate it made (`docs/irc.md`, S1).
	$(HOSTDIR)/test_tlsserve
	@# And who a launcher hands the keyring's door to (K4).
	$(HOSTDIR)/lua tools/test_keyring_grant.lua user/init/init.lua
	$(HOSTDIR)/test_smbsign
	$(HOSTDIR)/test_smbsign_x86
	$(HOSTDIR)/test_snesblit
	$(HOSTDIR)/test_shadow
	@# The primitives and the scene, as the window server will hold them.
	$(HOSTDIR)/test_draw
	$(HOSTDIR)/test_yuv
	$(HOSTDIR)/test_k3d
	$(HOSTDIR)/test_terrain
	$(HOSTDIR)/test_extrude
	@# Its FBX reader, against the programs' own files (`roadmap.md` 4l).
	python3 tools/fetch_conformance.py fbx
	$(HOSTDIR)/test_fbx
	$(HOSTDIR)/test_trace
	$(HOSTDIR)/test_yuv_x86
	$(HOSTDIR)/test_pack
	$(HOSTDIR)/test_pack_x86
	@# The DSP Kit and the audio server's graph (docs/mediagraph.md G2, G3).
	$(HOSTDIR)/test_dsp
	$(HOSTDIR)/test_dsp_x86
	$(HOSTDIR)/test_audiograph
	$(HOSTDIR)/test_audiograph_x86
	@# gfx's PNG and JPEG from plain C, on any thread (docs/flight.md F4d).
	$(HOSTDIR)/test_picture_decode $(HOSTDIR)/pictures
	@# A photograph's EXIF, and JPEGs decoded upright, natively and through
	@# Rosetta (docs/photos.md V2).
	$(HOSTDIR)/test_exif $(HOSTDIR)/exif
	$(HOSTDIR)/test_exif_x86 $(HOSTDIR)/exif
	@# GIF and WebP, natively and through Rosetta (docs/pictures.md).
	$(HOSTDIR)/test_picture_formats $(PFMT)/pictures
	$(HOSTDIR)/test_picture_formats_x86 $(PFMT)/pictures
	@# The Picture Kit: every format read and written, ICC through skcms,
	@# and its control - orientation ignored - which must fail (photoedit.md P2).
	@mkdir -p $(HOSTDIR)/picture-kit
	$(HOSTDIR)/test_picture $(HOSTDIR)/picture-kit
	@if $(HOSTDIR)/test_picture $(HOSTDIR)/picture-kit ignore-orientation >/dev/null; then \
	  echo "FAIL: test_picture's control passed: the checks do not bite"; exit 1; fi
	$(HOSTDIR)/test_glb assets/models/cessna172/cessna_172.glb
	@# The crop, both ways, and its control - a turn the other way.
	$(HOSTDIR)/test_crop
	$(HOSTDIR)/test_crop_x86
	@if $(HOSTDIR)/test_crop other-way >/dev/null; then \
	  echo "FAIL: test_crop's control passed: the checks do not bite"; exit 1; fi
	$(HOSTDIR)/test_blur
	$(HOSTDIR)/test_blur_x86
	@# The family's shared pieces and the Canvas Kit (docs/photoedit.md P0,
	@# P1), both ways, and each one's control, which must fail.
	@for t in blendmode resample scopes effects grade develop canvas brush; do \
	  $(HOSTDIR)/test_$$t || exit 1; $(HOSTDIR)/test_$${t}_x86 || exit 1; done
	@for c in "blendmode swap" "resample lanczos2" "scopes with-transparent" \
	          "effects unrounded" "grade order" "develop order" "canvas_nocopy" "brush_shift"; do \
	  set -- $$c; \
	  if $(HOSTDIR)/test_$$1 $$2 >/dev/null; then \
	    echo "FAIL: test_$$1's control $$2 passed: the checks do not bite"; exit 1; fi; done
	$(HOSTDIR)/lua tools/test_undo.lua
	$(HOSTDIR)/lua tools/test_params.lua
	$(HOSTDIR)/lua tools/test_develop.lua
	$(HOSTDIR)/lua tools/test_photoedit.lua
	$(HOSTDIR)/lua tools/test_exportsheet.lua
	@if $(HOSTDIR)/lua tools/test_develop.lua trusting >/dev/null; then \
	  echo "FAIL: test_develop.lua's control passed: the checks do not bite"; exit 1; fi
	@if $(HOSTDIR)/lua tools/test_undo.lua no-coalesce >/dev/null; then \
	  echo "FAIL: test_undo's control passed: the checks do not bite"; exit 1; fi
	@if $(HOSTDIR)/lua tools/test_params.lua lenient >/dev/null; then \
	  echo "FAIL: test_params's control passed: the checks do not bite"; exit 1; fi
	@# Paint's document: document.json round-tripped, a hostile one refused,
	@# and its control - taken as parsed - which must fail (photoedit.md P3).
	$(HOSTDIR)/lua tools/test_paintdoc.lua
	@if $(HOSTDIR)/lua tools/test_paintdoc.lua trusting >/dev/null; then \
	  echo "FAIL: test_paintdoc's control passed: the checks do not bite"; exit 1; fi
	$(HOSTDIR)/test_lens
	$(HOSTDIR)/test_lens_x86
	$(HOSTDIR)/test_glob
	$(HOSTDIR)/test_inet
	@KOSMOS_INET_BREAK=1 $(HOSTDIR)/test_inet > /dev/null && { echo "FAIL: test_inet passed with IPv6 refused, as Kosmos refused it"; exit 1; } || true
	$(HOSTDIR)/test_zrle
	$(HOSTDIR)/test_zsync
	$(HOSTDIR)/test_raster
	$(HOSTDIR)/test_raster_x86
	$(HOSTDIR)/test_rows
	$(HOSTDIR)/test_rows_x86
	@# gfx's paths: polygons and wide lines (docs/maps.md M1).
	$(HOSTDIR)/test_path
	@# The SVG Kit, over every SVG in assets/.
	@find assets -name '*.svg' | xargs -n 4000 $(HOSTDIR)/test_svg
	@# The Map Kit's reading: PMTiles and vector tiles (docs/maps.md M2).
	$(HOSTDIR)/test_map $(HOSTDIR)/port-alder.pmtiles
	@# HTTP from C (docs/maps.md M6c).
	$(HOSTDIR)/test_httpc
	$(HOSTDIR)/test_icy
	$(HOSTDIR)/lua tools/test_stations.lua
	$(HOSTDIR)/test_diskdoor
	$(HOSTDIR)/test_narrowing
	$(HOSTDIR)/test_permits
	$(HOSTDIR)/test_folderwatch
	$(HOSTDIR)/test_filelock
	$(HOSTDIR)/test_smbpath
	$(HOSTDIR)/test_smbrpc
	$(HOSTDIR)/test_mail
	python3 tools/check_needs.py
	$(HOSTDIR)/test_gunzip
	@# Broken-down time, which FFmpeg's option parser and logger reach.
	$(HOSTDIR)/test_time
	@# The camera's recording: H.264 in an MP4, decoded by FFmpeg (`roadmap.md`
	@# 6d 8f). Video's reader holds it in `x86-record` since M6d, through the
	@# Media Kit; `test_record_mp4.lua` read it with `mp4.lua` until then.
	$(HOSTDIR)/test_record
	@# And the script that travels beside a released image, held to the
	@# command line it gives QEMU (a stand-in QEMU prints it).
	sh tools/test_runscript.sh
	$(HOSTDIR)/test_smbiosdecode
	$(HOSTDIR)/test_usbdecode
	$(HOSTDIR)/test_uvcdecode
	$(HOSTDIR)/test_uacdecode
	! UACTEST_BROKEN=1 $(HOSTDIR)/test_uacdecode > /dev/null
	$(HOSTDIR)/test_mididecode
	$(HOSTDIR)/test_btdecode
	$(HOSTDIR)/test_bthid
	$(HOSTDIR)/test_l2cap
	$(HOSTDIR)/test_btsmp
	$(HOSTDIR)/test_btle
	$(HOSTDIR)/test_depth
	$(HOSTDIR)/test_backlightdecode
	$(HOSTDIR)/test_intelgpu_decode
	$(HOSTDIR)/test_intelgpu_display
	! IGPUDISPLAYTEST_BROKEN=1 $(HOSTDIR)/test_intelgpu_display > /dev/null
	$(HOSTDIR)/test_edid
	! EDIDTEST_BROKEN=1 $(HOSTDIR)/test_edid > /dev/null
	@# The Media Kit's sound, every format at its own depth, against ffmpeg's
	@# MD5 (`docs/player.md` P1); through float, 32 bits must not survive.
	$(HOSTDIR)/test_mediasound $(HOSTDIR)/mediasound
	! MEDIASOUNDTEST_BROKEN=1 $(HOSTDIR)/test_mediasound $(HOSTDIR)/mediasound > /dev/null
	$(HOSTDIR)/test_amdgpu_decode
	$(HOSTDIR)/test_amdgpu_engine build/downloads/linux-amd build/downloads/radeon-firmware
	$(HOSTDIR)/test_intelgpu_lrc
	$(HOSTDIR)/test_intelgpu_ctx
	$(HOSTDIR)/test_s5decode
	$(HOSTDIR)/test_batterydecode
	$(HOSTDIR)/test_paddecode
	$(HOSTDIR)/test_storagedecode
	@# And FAT, the drives' filesystem, read from bytes the specification
	@# describes and then from volumes mtools made.
	$(HOSTDIR)/test_fatdecode
	@# And exFAT's (USB step 6f): its boot sector and entry sets, the same way.
	$(HOSTDIR)/test_exfatdecode
	@# And HFS+'s (`docs/hfsplus.md`): names, the wrapper and refused
	@# nodes a byte at a time, then volumes this Mac's hdiutil made, every
	@# folder listed and every file read back by the server's own reader.
	$(HOSTDIR)/test_hfsplusdecode
	python3 tools/test_hfsplus.py $(HOSTDIR)/hfsls
	@# A DNS message's names and records, as the stack and mdnsd read them.
	$(HOSTDIR)/test_dnsmsg
	$(HOSTDIR)/test_netprobe
	python3 tools/test_fat.py $(HOSTDIR)/fatls
	python3 tools/test_fatwrite.py $(HOSTDIR)/fatput build/fatwrite
	@# And NTFS's: the NTFS server's half that reads a volume through
	@# libntfs-3g, over an image libntfs-3g made here, held to the files put
	@# on it and to macOS's own NTFS for its free space.
	python3 tools/test_ntfs.py $(HOSTDIR)/ntfsls
	@# And where a drive's volumes are, which is the step above reading one:
	@# both partition tables, kfs's superblock read from a volume mkfs wrote,
	@# FAT32's free-cluster hint, and what an unlabelled or repeated name is
	@# called (USB step 6b).
	$(HOSTDIR)/test_drivesdecode
	@# And the table under them, by the Partition Kit that reads it for the
	@# drive server, diskfs and the USB driver and will write it for the
	@# installer (`docs/installer.md` I1): its own checks, its control, and
	@# macOS's diskutil and gpt reading what it writes.
	$(HOSTDIR)/test_partition
	! PARTTEST_BROKEN=1 $(HOSTDIR)/test_partition > /dev/null
	python3 tools/test_partition.py $(HOSTDIR)/test_partition
	@# `make stick-log` without the stick: an image built as `mkusb_image.py`
	@# builds one, its Kosmos partition copied out by `sticklog.py`, and a log
	@# taken from the copy by `kfs.lua`.
	python3 tools/test_sticklog.py $(HOSTDIR)/lua
	@# And the stick's /Home, made from a folder on this Mac.
	python3 tools/test_homeimage.py
	@# And a released stick fetched and checked on another Mac: getstick.sh
	@# against a release on this disk, its mkusb.sh one that writes nothing.
	python3 tools/test_getstick.py
	@# And a window's own text size - the Terminal's and Log View's View
	@# menu - which is arithmetic over a settings file and a face name.
	$(HOSTDIR)/lua tools/test_textsize.lua
	@# And how big the icons are where a grid of them is drawn: the three
	@# Haiku exports and nothing else, kept per place in one file.
	$(HOSTDIR)/lua tools/test_iconsize.lua
	@# And how fast each processor ran, from its own two counters: QEMU's
	@# keeps none, so the arithmetic is held here (pulse.speeds).
	$(HOSTDIR)/lua tools/test_pulse.lua
	@# And the list Preferences draws itself from: every setting in a
	@# category that exists, every default on its own list of choices, and
	@# a write that keeps what another program put in the same file.
	$(HOSTDIR)/lua tools/test_settings.lua
	$(HOSTDIR)/lua tools/test_scheduling.lua
	@# Which control a label means and which windows are an application's,
	@# for every automation that presses something by name (A2).
	$(HOSTDIR)/lua tools/test_automate.lua
	@# An automation written as Lua: what it is handed, a failure's line, a
	@# loop stopped, and cards written as a script (A6).
	$(HOSTDIR)/lua tools/test_autoscript.lua
	@# Servers and drivers in their directories, and Lua and C on their
	@# sides of the line. Nothing ran this for two months while three
	@# documents said it held the gate (`cleanup.md` finding 132).
	python3 tools/test_layout.py
	@# The PDF object layer against a document made here: four hundred
	@# numbered lines are nine pages of text (finding 136).
	seq 1 400 > $(HOSTDIR)/pdf_lines.txt
	@# Its /Info an author in UTF-16, which the viewer's header shows.
	python3 tools/mkpdf.py $(HOSTDIR)/pdf_lines.txt $(HOSTDIR)/pdf_lines.pdf --author "Diego Cibils é"
	$(HOSTDIR)/lua tools/test_pdf.lua $(HOSTDIR)/pdf_lines.pdf 9 9 0 - - "Diego Cibils é"
	@# And when an automation fires next, what a step found in the next
	@# one's words, and what makes a file not an automation (A3).
	$(HOSTDIR)/lua tools/test_automations.lua
	@# And every device as This Machine lists it: the M700's bus and USB
	@# ports handed in, each device in its group, driven by whom, and hung
	@# from what (machine.md M2).
	$(HOSTDIR)/lua tools/test_devices.lua
	@# And the GPU's own instructions assembled on Kosmos: every line of the
	@# corpus held bit for bit to Mesa's assembler (compute.md C1).
	$(HOSTDIR)/lua tools/test_eu.lua
	@# And the driver's check on every kernel, over kernels eu.lua makes
	@# (compute.md C2, decision D2).
	$(HOSTDIR)/lua tools/eu_kernels.lua $(HOSTDIR)/eu_kernels.txt
	$(HOSTDIR)/test_intelgpu_kernel $(HOSTDIR)/eu_kernels.txt
	$(HOSTDIR)/test_eu_emu $(HOSTDIR)/eu_kernels.txt
	@# And the scene laid out for the GPU, and Cafesa3D's tracer drawing in
	@# the emulator what the processor draws (cafesa3d-gpu.md R4, R5).
	$(HOSTDIR)/test_k3d_gpu $(HOSTDIR)/eu_kernels.txt
	@# And Kosmos's kernel language, its programs run in the emulator
	@# (cafesa3d-gpu.md R3).
	$(HOSTDIR)/lua tools/test_kc.lua $(HOSTDIR)/eu_run
	@# And the LLM Kit's products on the GPU, the processor's sums to the bit
	@# (xavier.md X7 G1).
	$(HOSTDIR)/lua tools/test_llmgpu.lua $(HOSTDIR)/eu_run
	$(HOSTDIR)/test_compute
	@# And every method an application calls on its window: Lua resolves one
	@# at the call, so a name the kit does not have is a control that ends
	@# the program when somebody presses it, and nothing else notices.
	python3 tools/test_winmethods.py
	@# And an Intel Ethernet controller's registers and descriptors: the
	@# link, the MAC, and the errors a frame can arrive with.
	$(HOSTDIR)/test_e1000decode
	@# And a Broadcom 57765-family controller's, the Mac Pro's and the iMac's.
	$(HOSTDIR)/test_tg3decode
	$(HOSTDIR)/test_r8169
	$(HOSTDIR)/test_nvme
	$(HOSTDIR)/test_ahcidecode
	$(HOSTDIR)/test_x86dev
	@# And the tools' temporary files: made only through scratch.py, and gone
	@# when the tool is (19 GB were left behind before, and filled the disk).
	python3 tools/test_scratch.py
	@# And a failed suite's log kept where the next gate cannot overwrite it,
	@# with why it failed printed from wherever in the log that is.
	python3 tools/test_gatelogs.py
	@# And a library's suite skipped only while nothing it stands on changed.
	python3 tools/test_gatelibs.py
	@# And the resampler sys.pcm and the Playback Kit share.
	$(HOSTDIR)/test_pcmconvert
	@# And the Playback Kit's core: WAV and MP3 into a stream's ring, and
	@# decoded songs joined sample for sample, trimmed (`docs/player.md` P3);
	@# joined untrimmed, it must fail.
	$(HOSTDIR)/test_playback
	! PLAYBACKTEST_BROKEN=untrimmed $(HOSTDIR)/test_playback > /dev/null
	@# And the userland image's canary, over a blob the real script
	@# generated during this build - because its two halves are Python and
	@# C and nothing at run time can notice them disagreeing.
	$(HOSTDIR)/test_imagesum
	@if [ -f $(UBUILD)/init.elf ] && [ -f $(UBUILD)/init.bin ]; then \
	    $(HOSTDIR)/test_elfimage $(UBUILD)/init.elf $(UBUILD)/init.bin; \
	else \
	    $(HOSTDIR)/test_elfimage; \
	fi
	@for image in $(UBUILD)/init.elf build/installed/x86_64/webkit.elf; do \
	    [ -f $$image ] || continue; \
	    x86_64-elf-readelf -sW $$image | awk '$$4=="FUNC" {print $$2, $$3, $$8}' \
	        > $(HOSTDIR)/debug-functions.txt || exit 1; \
	    $(HOSTDIR)/test_debug $$image $(HOSTDIR)/debug-functions.txt || exit 1; \
	done
	@# And LICENSE, read the way the About window reads it: every line of
	@# it, and every vendored tree named in it - so a library added without
	@# an entry fails here, by name.
	$(HOSTDIR)/lua tools/test_licences.lua LICENSE $(wildcard runtime/upstream/*/) lua/upstream/ \
	        assets/hyphenation/ assets/dictionaries/ assets/firmware/rtlwifi/ assets/firmware/intel/ \
	        assets/firmware/intel/iwlwifi/
	@# What of the image's pictures must be a drawing (each build asks it).
	python3 tools/test_drawnonly.py --self
	@# Drawing commands at every scale: one thickness, no gaps, whole icons.
	$(HOSTDIR)/lua tools/test_paintscale.lua
	@# And the line icons: every one the list names written as the tool writes it,
	@# nothing stray, and every name the Lua uses
	@# among them - `tools/lineicons.py` is run by hand, so nothing else
	@# would notice an icon named and never drawn.
	python3 tools/test_lineicons.py
	@# And every syscall's arguments: what the kernel reads from each case,
	@# against what userland passes. A wrapper that passes fewer hands the
	@# kernel whatever the register last held - SYS_MEM_CREATE's flags did.
	$(HOSTDIR)/lua tools/test_syscall_args.lua kernel/syscall.c $(sort $(wildcard user/*/*.c user/*/*.h lua/kosmos/*.c runtime/libc/*.c))
	@# And `run_uefi.py` where it cannot boot anything: no OVMF is a skip
	@# that says so, and a boot that gives no picture fails. Nothing boots.
	python3 tools/test_run_uefi.py
	python3 tools/test_runx86.py

# Every image the suites boot, built before any of them starts, each with
# `-j`: the plain one, the test image, and on x86 the same two plus the
# UEFI sticks `run_uefi.py` and `test_stickcheck.py` read. Building them up
# front is what lets the suites run side by side without two of them
# building the same thing at once.
J ?= $(shell sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)

#
# **The applications' images against the test userland** (`roadmap.md`
# 6zp): the loader's suite needs an image of each, and linking them against
# a userland built for them alone was two more userlands to compile every
# time a library changed - 100 seconds of images where 56 had been. The
# test userland is built here anyway; an image linked against it carries
# the suites' roles as well, which nothing asks it for. A stick and
# `install-apps` still link against the lean one.
#
# **ARM's applications only when a suite reads them.** While ARM is out of
# the gate (CLAUDE.md, "x86-64 only, for now") the suites left on it are the
# sandboxes', which boot the two kernels and nothing in `apps/` - and the
# apps were most of the step: every W5 library rebuilt for AArch64 whenever
# a runtime header changed, minutes nobody read. `tools/gate.py` says 1 when
# a chosen suite reads `build/user-test/apps`; by hand it is 1.
GATE_ARM_APPS ?= 1

# **The x86 image without the filter lists** (`docs/adblock.md` B2). The
# suites boot the full image, and with EasyList in it every page a browser
# suite opens would wait for 124,000 rules to compile under TCG - minutes,
# where B1's two rules take 72 ms. `FILTERS=` on the command line empties
# the table; the lists' conversion is held by `tools/test_filters.lua`, and
# their compile is measured on the M700.
#
# **The order, and what runs beside what** (`testing.md` 18.937). The two
# x86-64 builds stay one after the other: they share `build/gen-x86_64` and
# Mesa's stamp. Once they are done, AArch64's test image and applications
# are built beside the sticks - which only read `build/x86_64`, and are
# made fresh every gate because the suites boot them and write to them -
# and the four sticks are made side by side, each one's own temporary
# files named after it.
gate-images: $(HOSTDIR)/lua $(HOSTDIR)/signfile $(HOSTDIR)/test_bootplace $(HOSTDIR)/llm_answer $(HOSTDIR)/test_llm $(HOSTDIR)/wgpeer $(HOSTDIR)/test_picture \
             $(HOSTDIR)/test_broken $(HOSTDIR)/broken/inputs.stamp
	@if command -v x86_64-elf-gcc >/dev/null 2>&1; then \
	    $(MAKE) --no-print-directory -j$(J) FILTERS= x86-build >/dev/null && \
	    $(MAKE) --no-print-directory -j$(J) TEST=1 x86-build >/dev/null && \
	    $(MAKE) --no-print-directory -j$(J) ARCH=x86_64 TEST=1 apps >/dev/null && \
	    $(MAKE) --no-print-directory $(EFI_LOADER) >/dev/null; \
	else \
	    echo "SKIP: the x86-64 images, because x86_64-elf-gcc is not installed."; \
	fi
	@( $(MAKE) --no-print-directory -j$(J) FILTERS= $(TARGET) >/dev/null && \
	   $(MAKE) --no-print-directory -j$(J) TEST=1 build/test/kosmos.elf && \
	   $(if $(filter 1,$(GATE_BENCH)),$(MAKE) --no-print-directory -j$(J) BENCH=1 build/bench/kosmos.elf >/dev/null &&,) \
	   $(if $(filter 1,$(GATE_ARM_APPS)),$(MAKE) --no-print-directory -j$(J) TEST=1 apps,echo "gate-images: ARM's applications left out - no suite chosen reads them") ) & arm=$$!; \
	sticks=0; \
	if command -v x86_64-elf-gcc >/dev/null 2>&1; then \
	    $(HOSTDIR)/lua tools/kfs.lua create build/x86_64/uefi-disk.img 4 >/dev/null && \
	    head -c 65536 /dev/zero > build/x86_64/uefi-zeros.bin && { \
	        python3 tools/mkusb_image.py build/x86_64/kosmos.bin build/x86_64/kosmos-uefi.img --loader $(EFI_LOADER) --disk build/x86_64/uefi-disk.img >/dev/null & s1=$$!; \
	        python3 tools/mkusb_image.py build/x86_64/kosmos.bin build/x86_64/kosmos-uefi-video.img --loader $(EFI_LOADER) video=1024x768 >/dev/null & s2=$$!; \
	        python3 tools/mkusb_image.py build/x86_64/uefi-zeros.bin build/x86_64/kosmos-refusal.img --loader $(EFI_LOADER) >/dev/null & s3=$$!; \
	        python3 tools/mkusb_image.py build/x86_64/kosmos.bin build/x86_64/kosmos-uefi-home.img --loader $(EFI_LOADER) --home build/x86_64/uefi-disk.img >/dev/null && \
	        python3 tools/netboot.py build/x86_64/kosmos.bin --loader $(EFI_LOADER) --words opt/kosmos/sandboxes=search --out build/x86_64/netboot-test >/dev/null; \
	        s4=$$?; wait $$s1 && wait $$s2 && wait $$s3 && [ $$s4 = 0 ]; } || sticks=1; \
	fi; \
	wait $$arm && [ $$sticks = 0 ]

# **The tests, in five to ten minutes** - Diego, 18 September 2026: "i dont
# want 40 minutes tests any more, 5 to 10 minutes max from now on". The same
# checks as ever, run side by side by `tools/gate.py`, which says why each
# suite is there and how long it took. `J=` sets how many at once.
# `make test ONLY=x86-jetski,host`: the suites for what changed,
# by name (CLAUDE.md, "Test what changed"); with no ONLY, all of them.
# A suite runs only when what it stands on changed since it last passed -
# a document changes nothing, a test kit runs its own suites, anything else
# runs everything (`tools/gate.py`, `WRITING`); `ALL=1` (or `LIBS=1`) runs
# every one, as `make prepush` does.
test:
	@python3 tools/gate.py --jobs $(J) $(if $(filter 1,$(ARM)),--arm,) $(if $(filter 1,$(LIBS) $(ALL)),--all,) $(if $(ONLY),--only $(ONLY),)

# Used for a while, then asked whether it gave everything back.
#
# Not part of `make test`: that is the fast gate and this boots a machine and
# works it for minutes. This is the gate on a *release* - see the `release`
# target, which will not produce a binary that has not survived it.
.PHONY: stress
stress: $(TARGET)
	python3 tools/run_stress.py $(TARGET) $(if $(ROUNDS),$(ROUNDS),60)

# **test262's language tests** (`docs/w4.md` W4e), run by JavaScriptCore in
# eight x86-64 guests side by side and held to `bench/test262.json`: a test
# that passed there and fails now is a failure. Not part of `make test`
# (Diego, 12 November 2026): 23,000 tests, most twice, is past its ten
# minutes. `UPDATE=1` keeps this run's count as the baseline; `ONLY=` a
# pattern of the tests' paths, for one directory.
.PHONY: test262
test262:
	@$(MAKE) --no-print-directory x86-build FULL=0
	@$(MAKE) --no-print-directory ARCH=x86_64 FULL=0 MEGA= build/user-x86_64/apps/jsc.elf
	python3 tools/run_test262.py build/x86_64/kosmos.elf build/user-x86_64/apps \
	    $(if $(SHARDS),--shards $(SHARDS),) $(if $(ONLY),--only '$(ONLY)',) \
	    $(if $(filter 1,$(UPDATE)),--update,)

# Power loss, which cannot be asked inside one boot. Not part of `make test`
# because it boots eleven times and kills five of them.
.PHONY: powertest
powertest: $(TARGET)
	python3 tools/run_power.py $(TARGET)

# The display, checked from outside the guest.
#
# Not part of `make test`, because it is a second boot and it asks QEMU
# rather than the kernel. The suite proves what the kernel wrote into its own
# memory; this proves the picture QEMU is scanning out of it, which is the
# half no test inside the guest can reach.
#
# And on both boards, because the display is where the two differ most:
# ramfb is found through fw_cfg either way, but the keyboard and the
# pointer behind it are a device-tree window on one machine and a walk of
# the PCI bus on the other. The sixty-two checks are the same sixty-two,
# which is the point - a second architecture that passes a *different*
# suite has not been shown to work, it has been shown to be different.
#
# Skipped rather than failed where the cross compiler is not installed, and
# said out loud, for the reason `test` gives at greater length.
screenshot: $(TARGET)
	python3 tools/run_screenshot.py $(TARGET) --png build/screenshot.png
	@if command -v x86_64-elf-gcc >/dev/null 2>&1; then \
	    $(MAKE) --no-print-directory x86-build >/dev/null && \
	    python3 tools/run_screenshot.py $(X86_BUILD)/kosmos.elf; \
	else \
	    echo "SKIP: the x86-64 display, because x86_64-elf-gcc is not installed."; \
	fi

# One picture of the desktop, for the record.
#
#   make shot
#
# Boots at 1920x1080, opens Tracker, the widget gallery, Processes, Monitor
# and the cube, lays them out so all of them are visible, and saves the
# screen to `builds/screenshots/` under the date and the revision.
#
# The point is the series rather than any one of them: a repository full of
# these is the only honest account of what the desktop looked like on a
# given day. A commit message says what changed; a screenshot says what it
# became, and nothing else here records that.
#
# In `docs/`, because that is what these are. `build/` is gitignored and
# `make clean` deletes it, so a history kept there would vanish the first
# time anybody cleaned; `builds/` is for things you can run. A picture of
# what the desktop looked like on a given day is documentation, and it sits
# with the rest of it.
#
# The size is a build flag, so this rebuilds at 1920x1080 and then puts the
# default image back - otherwise the next `make screenshot` would silently
# be testing a different machine.
SHOTDIR := docs/screenshots

# Everything a push should carry.
#
#   make prepush
#
# The suites, the display harness, and a picture of the desktop. The
# screenshot is the one that would otherwise be forgotten - it is not a
# check, nothing fails without it, and a series with gaps in it is worth
# much less than a series without. So it is a step in a target rather than
# something to remember.
.PHONY: prepush
# Cafesa3D's tutorial's pictures, taken again: the image booted, Cafesa3D
# driven, the car of chapters 6 and 7 built by its steps and rendered, and
# every picture written into `docs/cafesa3d-tutorial/`. Twenty minutes and
# more under TCG, most of it the render, which is why it is not a suite;
# run it when Cafesa3D's look changes, and look at the pictures before
# committing them. It fails, by name, on a step the pages give that cannot
# be followed.
tutorial-shots: $(HOSTDIR)/lua
	@$(MAKE) --no-print-directory $(TARGET)
	python3 tools/cafesa3d_tutorial_shots.py $(TARGET) docs/cafesa3d-tutorial

# The IDE tutorial's pictures, the same way (`docs/ide-tutorial/`): each
# lesson followed in the IDE as its page gives it, a step that cannot be
# followed a failure by name. A few minutes.
ide-tutorial-shots: $(HOSTDIR)/lua
	@$(MAKE) --no-print-directory $(TARGET)
	python3 tools/ide_tutorial_shots.py $(TARGET) docs/ide-tutorial

# The full ARM image, linked. `MEGA=1` is `FULL=1` now, the default, and
# Doom and Quake are images of their own, so what this step proves is that
# the AArch64 system image with the browser in it still links -
# and still ends inside the gigabyte below its heap, which `user/user.ld`
# asserts. The suites before it build images of their own, x86-64's but for
# the sandboxes', and `shot` after it builds x86-64's. Built rather than
# booted.
.PHONY: mega
mega:
	@$(MAKE) --no-print-directory MEGA=1 $(TARGET)

#
# **The stages in order, each compiled in parallel.**
#
# They were prerequisites - `prepush: test screenshot litexl-check mega
# shot`, when Lite XL was in the tree - which is correct and slow. Make
# builds a prerequisite's own dependencies one at a time unless told
# otherwise, so every object in every variant was compiled serially on a
# machine with ten cores.
#
# `-j` on the whole thing is not the answer: the stages would run at
# once, which means several QEMUs racing for the same build directories and
# a screenshot taken of whichever image happened to be linked last. The
# stages are *ordered* on purpose.
#
# So the ordering stays here in the recipe and the parallelism goes inside
# each stage, where it is safe: one stage at a time, its compiles spread
# across `J` jobs. `make J=4 prepush` for a quieter machine.
#
prepush:
	@$(MAKE) --no-print-directory -j$(J) ALL=1 test
	@$(MAKE) --no-print-directory -j$(J) mega
	@$(MAKE) --no-print-directory -j$(J) shot
	@echo
	@echo "ready to push: suites green and $(SHOTDIR) has today's picture."


.PHONY: shot book-shots tutorial-shots ide-tutorial-shots packages packages-serve system-offer
# **On x86-64**, where the suites run since 8 October, and where the
# machine's memory is read from the firmware: the ARM board assumes 512 MB
# whatever `-m` says (`hal/qemu-virt/memory.c`), and twenty applications
# did not fit in it - Cafesa3D's view refused, Groove's window, Maps gone
# (12 October). The gallery gives its machine a gigabyte.
shot:
	@$(MAKE) --no-print-directory x86-build
	@mkdir -p $(SHOTDIR)
	python3 tools/run_gallery.py build/x86_64/kosmos.elf \
	  --out $(SHOTDIR)/$$(date +%Y-%m-%d-%H%M)-$$(git rev-parse --short HEAD).png

# The Kosmos Book's pictures: every application the book names, one at a
# time, in the default look, and the desktop (`tools/book_shots.py`). Run it
# again whenever the UI changes - Diego, 29 November 2026: "make sure we
# have a screenshot tool to run many times as we migh tneed to redo them",
# "because we change the UI often". ONLY=calc,maps takes just those.
book-shots:
	@$(MAKE) --no-print-directory x86-build
	@$(MAKE) --no-print-directory ARCH=x86_64 apps
	python3 tools/book_shots.py build/x86_64/kosmos.elf --out build/book-shots \
	  $(if $(ONLY),--only $(ONLY))

# Where a window manager pass goes, under an idle desktop, an animating one
# and a drag. Not gated and deliberately not: these are QEMU numbers and
# `CLAUDE.md` is clear about what those are worth. It exists because every
# other measurement here is of the kernel, and a system aiming at a
# responsive desktop had nothing at all that measured a frame.
frames: $(TARGET)
	python3 tools/run_frames.py $(TARGET) --seconds 6

# Separate image again, and a separate runner: a benchmark needs QEMU's
# -icount to be repeatable at all, and -icount makes everything several times
# slower, so the test suite must not pay for it.
bench:
	@$(MAKE) --no-print-directory BENCH=1 build/bench/kosmos.elf
	python3 tools/run_bench.py build/bench/kosmos.elf

# **Where a benchmark's instructions go**, by kernel function and exactly
# (`testing.md` 18.343): the benchmark image under a QEMU plugin that counts
# every instruction, summed by the symbol table. The plugin is built against
# the header the installed QEMU ships, so its API is the binary's.
QEMU_PLUGIN_INCLUDE := $(abspath $(dir $(shell command -v qemu-system-aarch64))../include)

$(HOSTDIR)/qemu_pcprof.dylib: tools/qemu_pcprof.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -std=c11 -O2 -Wall -Wextra -shared -fPIC -undefined dynamic_lookup \
	        -I$(QEMU_PLUGIN_INCLUDE) $(shell pkg-config --cflags glib-2.0) -o $@ $<

.PHONY: bench-profile
bench-profile: $(HOSTDIR)/qemu_pcprof.dylib
	@$(MAKE) --no-print-directory BENCH=1 build/bench/kosmos.elf
	python3 tools/prof_bench.py build/bench/kosmos.elf ipc --kinds
	python3 tools/prof_bench.py build/bench/kosmos.elf switch --kinds

# Records the current numbers as the new baseline. By hand, never
# automatically: testing.md 18.6 is explicit that a baseline which updates
# itself detects nothing. Run it when a number moves on purpose, and say why
# in the commit.
bench-record:
	@$(MAKE) --no-print-directory BENCH=1 build/bench/kosmos.elf
	python3 tools/run_bench.py build/bench/kosmos.elf --record

#
# Whether upstream's engine still compiles against the shim, file by file,
# without building an image. The question worth asking after moving the
# vendored tree forward, and the one a link failure answers badly.
#
.PHONY: quake
quake:
	@mkdir -p build/quake
	@ok=0; fail=0; \
	for f in $(QUAKE_ENGINE); do \
	    o=build/quake/$$(echo $$f | tr / _).o; \
	    if $(CC) $(UCFLAGS) $(QUAKE_CFLAGS) -c $$f -o $$o 2>build/quake/err; then \
	        printf "  ok    %-54s %s bytes\n" "$$f" "$$(wc -c < $$o | tr -d ' ')"; \
	        ok=$$((ok + 1)); \
	    else \
	        printf "  FAIL  %s\n" "$$f"; \
	        head -5 build/quake/err | sed 's/^/        /'; \
	        fail=$$((fail + 1)); \
	    fi; \
	done; \
	echo; \
	echo "  $$ok of $$((ok + fail)) Quake engine files compile."; \
	echo "  quake.elf carries them and user/installed/Quake/quake_kosmos.c."; \
	test $$fail -eq 0


# Quake on the machine: a window, the engine started, the demo and its map,
# the game drawn, a command typed at Quake's console and answered, and
# Control-C closing it without a fault.
#
# Not part of `make test` or `make prepush`: it needs the shareware
# `pak0.pak`, which is not in the repository, so it is handed one. The pak is
# asked for before the build, which takes minutes, rather than after it.
.PHONY: quake-check
quake-check: $(HOSTDIR)/lua
	@test -f "$(PAK)" || { echo "FAIL: no pak. make quake-check PAK=/path/to/pak0.pak"; exit 1; }
	@$(MAKE) --no-print-directory MEGA= FULL=0
	@$(MAKE) --no-print-directory apps
	python3 tools/run_quake.py build/kosmos.elf $(PAK)

# The Super Nintendo on the machine: a ROM from `/Home/roms/snes`, a window
# drawing the game, its sound out of a virtio-sound device and recorded to a
# WAV, and how many frames a second the core really manages - which is the
# number this port was started to find. Enter is pressed to get past title
# screens and not checked; the pictures show whether it arrived.
#
# Not part of `make test` or `make prepush`, for the reason `quake-check` is
# not: it needs a ROM, and no ROM is in the repository. The pictures it takes
# go to `build/snes/`.
.PHONY: snes-check
snes-check: $(HOSTDIR)/lua
	@test -f "$(ROM)" || { echo "FAIL: no ROM. make snes-check ROM=/path/to/game.sfc"; exit 1; }
	@$(MAKE) --no-print-directory MEGA= FULL=0
	@$(MAKE) --no-print-directory apps
	python3 tools/run_snes.py build/kosmos.elf "$(ROM)"

# **Doom playing its own demo**, with a WAD - the shareware one will do - and
# `profile` watching: its frames a second, and whether it sleeps while it
# waits rather than spinning (`tools/run_doom.py`). Outside the gate for
# `quake-check`'s reason: the WAD is id's, and never in the repository.
.PHONY: doom-check
doom-check: $(HOSTDIR)/lua
	@test -f "$(WAD)" || { echo "FAIL: no WAD. make doom-check WAD=/path/to/doom1.wad"; exit 1; }
	@$(MAKE) --no-print-directory MEGA= FULL=0
	@$(MAKE) --no-print-directory apps
	python3 tools/run_doom.py build/kosmos.elf "$(WAD)"

# In another terminal: aarch64-elf-gdb build/kosmos.elf
#                      (gdb) target remote :1234
debug: $(TARGET)
	$(QEMU) $(QEMUFLAGS) -S -gdb tcp::1234

disasm: $(TARGET)
	$(OBJDUMP) -d $(TARGET)

size: $(TARGET)
	@$(SIZE) $(TARGET)
	@echo
	@python3 tools/kernel_size.py

# One directory now, so this removes everything rather than the four of ten
# it happened to name. That is the other half of moving the userland's
# objects under `build/`: a clean that misses some of what a build makes is
# a clean you cannot trust, and the six it left behind are what made the
# tree look the way it did.
clean:
	rm -rf build

-include $(DEPS)

#
# **Every dependency file the userland's objects have written**, whichever
# list the object is in - not only `USER_OBJS`'s. The installed
# applications' objects (`DOOM_OBJS`, `QUAKE_OBJS`, `SNES_OBJS`, the app
# test's) wrote theirs with `-MMD` like everything else, and nothing read
# them, so they were never rebuilt when a header changed. On 29 September
# Quake died with a general protection fault on the M700 every time it
# started: `quake_kosmos.c.o` was compiled on the 28th, before 4i-f grew
# `struct sysinfo` to 2744 bytes, and `l_start` kept the old size on its
# stack while the kernel wrote the new one over its return address
# (`testing.md` 18.281). Found by the file, not by a list, so the next
# application's objects are believed too.
#
-include $(shell find $(UBUILD) -name '*.d' 2>/dev/null)

# And the x86 kernel's, which is one compile of every source and so wrote
# none: its rule named its sources and none of their headers.
-include $(X86_BUILD)/kosmos.bin.d
