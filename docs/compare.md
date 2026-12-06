<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos against Linux, macOS and Windows

*Written 6 December 2026, a plan for Diego to decide on. Nothing here is
built. Every figure about Kosmos below was read from the tree that day;
every figure about another system has its source beside it.*

Diego, 6 December 2026: "how can we measure kosmos against linux, macos and
windows on performance and security? what things we need to say that kosmos
is the fastest and most secure os?"

---

## 1. In short

**"Fastest" and "most secure" cannot be said about an operating system as a
whole.** Nobody can say them about Linux, macOS or Windows either. What can
be said is narrower: *on this machine, doing this work, measured this way,
Kosmos took this long and the others took that long*. A claim that names
the workload, the machine and the method, and publishes the raw numbers
and the harness so someone else can run it, is worth something. A claim
without those is an advert.

**On performance, Kosmos has a real chance at some honest wins.** Small
paths, few layers, a strict-priority scheduler and a band for input and
audio are exactly what wins on latency: key to pixel, a sound's round trip,
the worst frame under load, the boot. Throughput races (a big compile, a
file copy, a web page's JavaScript) are where twenty years of tuning in the
others will usually win, and where Kosmos often runs the same ported code
(FFmpeg, JavaScriptCore, SQLite) anyway.

**But today there are almost no numbers that count.** `make bench` runs under
QEMU with `-icount`, and `CLAUDE.md` is right that those ticks are not
performance. The numbers taken on real cores are scattered through
`testing.md`, taken once and for a different purpose, and none was taken
with Linux, macOS or Windows on the same machine beside it.

**On security, "most secure" is not a claim Kosmos can make now, and a
claim against seL4 or OpenBSD would be easy to knock down.** The
architecture is a good one: capabilities by index, no global names, no
ambient authority, a small kernel, most of the userland in a memory-safe
language. But architecture is a property of the design, and security is a
property of what was built. Nebula has no ASLR, no stack protector, no
Meltdown mitigation on the two Intel machines that need one, no SMAP, no
IOMMU behind its userland drivers, and no Secure Boot. Nobody has fuzzed
its syscalls, audited it, or tried to break it. It has no CVEs because
nobody has looked, and that proves nothing.

**What can honestly be said today** is a short list (section 5): a kernel
of about 14,000 lines of code against tens of millions, 85 system calls
against hundreds, no page that is writable and executable, capabilities
instead of a global namespace. Those are facts about structure, and they
are worth saying plainly with their limits beside them.

---

## 2. Performance

### 2.1 The rules for a fair comparison

Six rules, and every row in 2.3 is held to them.

1. **The same machine.** The M700, the T14 and the Mac Pro, each running
   every system it can. QEMU numbers do not count, `make fast` included:
   under `hvf` the devices are still emulated.
2. **The same work.** A test that does less on Kosmos than elsewhere is
   not a comparison. Kosmos at idle is faster than Windows at idle because
   it runs fewer things, and that proves very little.
3. **Each system as a person gets it, and each system tuned.** Two runs of
   the others: as installed (updates applied, defaults kept) and tuned for
   the test (Linux with a low-latency kernel and `mitigations=off` where
   Kosmos has no mitigation either; Windows in its high-performance power
   plan). Both are published. Choosing only the run that flatters Kosmos is
   the commonest way these comparisons lie.
4. **The worst case, and the distribution.** Median, 99th percentile and
   maximum, over thousands of samples. Kosmos's whole aim is bounded
   latency, so the tail is the result, and an average hides it.
5. **Measured from outside where it can be.** A camera or a photodiode on
   the screen and a loopback cable on the sound card cannot be fooled by
   each system's own clock or by what it chooses to report.
6. **Raw data and the harness published.** Every sample, every command,
   every version, every BIOS setting. Someone else should be able to get
   the same answer.

### 2.2 The machines

| Machine | Processor | Kosmos | Linux | Windows | macOS |
|---|---|---|---|---|---|
| ThinkCentre M700 | i7-6700, Skylake, 4C/8T | yes, netboot and SATA | yes | yes | no |
| ThinkPad T14 Gen 2 | i5-1145G7, Tiger Lake, 4C/8T | yes, stick | yes | yes (11 supported) | no |
| Mac Pro 2013 | Xeon E5 v2, Ivy Bridge-EP | yes, stick, no network | yes | yes (Boot Camp drivers) | yes, Monterey at newest ([Apple](https://support.apple.com/en-us/HT202888)) |

**The Mac Pro is the only machine where all four can run on the same
hardware**, so it is where a four-way result has to come from. It has a
cost: Kosmos has no network driver there (the BCM57762) and its GPUs are
still being brought up (`docs/amdgpu.md`), so for now it can take the
kernel, boot, input, sound and frame tests but not network or GPU ones.
The M700 is the best three-way machine (Kosmos, Linux, Windows) and the
one Kosmos knows best. The T14 is the laptop case: battery, power states,
Wi-Fi when it lands.

Each system goes on its own disk or partition, so a run never shares a
filesystem with another system's.

### 2.3 The measures

Grouped by what Kosmos says it is for: responsive first, then media, then
the rest. For each: what it is, what Kosmos has today, what is missing, and
how the others are measured.

#### A. Kernel primitives (the floor everything stands on)

These are the numbers microkernel papers publish. They are cheap to take,
easy to repeat, and easy to misread.

| Measure | Kosmos today | Missing | Linux | macOS | Windows |
|---|---|---|---|---|---|
| Null syscall | `exception` in `bench/baselines.json`, `-icount` only | a run on real cores, in nanoseconds | `lat_syscall null` from [lmbench](https://lmbench.sourceforge.net/) | the same, lmbench builds on macOS | a harness of our own, timing a call that really enters the kernel (`GetCurrentProcessId` reads user memory and does not), with `QueryPerformanceCounter` |
| IPC round trip, two processes | `ipc_roundtrip` (59.397 `-icount` ticks); the window server round trip is "about 20 microseconds" on the M700 through Lua and the Window Kit (`testing.md` 18.514) | a minimal round trip on real cores, two processes, two cores and one core | pipe and Unix socket ping-pong (`lat_pipe`, `lat_unix`), and futex ping-pong | Mach message round trip, and pipes | named pipes and events; ALPC is undocumented and should be named as such if used |
| Context switch | `context_switch` (12.754 ticks), `-icount` | real cores | `lat_ctx` | `lat_ctx` | thread ping-pong on events |
| Thread create and join | none | a measure | `pthread_create`+`join` loop | the same | `CreateThread`+`WaitForSingleObject` |
| Process start | none | spawn to first instruction, and to exit | `posix_spawn` of a static binary | the same | `CreateProcess` |
| Page fault, first touch | none (first-touch memory since 18.604) | a measure | `lat_pagefault`, and an anonymous `mmap` touch loop | the same | `VirtualAlloc` touch loop |
| Wake-up latency under load | `latency` program (idle only); `make stress`'s load exists | a cyclictest-shaped program run beside a load | `cyclictest` from [rt-tests](https://wiki.linuxfoundation.org/realtime/documentation/howto/tools/rt-tests) with `stress-ng` | a port of the same loop | the same loop, and [LatencyMon](https://www.resplendence.com/latencymon) for DPC/ISR time |

**Fairness.** A null syscall and an IPC round trip are where a small kernel
looks best, and they are the least meaningful to a person. Four warnings go
on any published table:

- **Meltdown.** The M700's Skylake and the Mac Pro's Ivy Bridge are
  affected by Meltdown (CVE-2017-5754); the T14's Tiger Lake is reported
  unaffected ([Phoronix](https://www.phoronix.com/review/tiger-lake-mitigations)).
  Linux, Windows and macOS isolate the kernel's page tables on the first
  two and pay for it on every syscall. Nebula maps itself in every address
  space and does nothing about Meltdown or Spectre (no reference in `arch/`
  or `kernel/`). A syscall race on the M700 against a mitigated Linux is
  Kosmos skipping a security cost, and has to be said so, or run against
  Linux booted with `mitigations=off`, or both.
- **An IPC round trip is not the same work everywhere.** Kosmos's carries a
  2048-byte message and a capability lookup; a Linux pipe goes through the
  VFS; a Mach message may carry ports. Name what each one carries.
- **Kosmos needs IPC more.** A file read on Kosmos is a round trip to
  `diskfs`; on Linux it is one syscall. A cheaper round trip can still lose
  the task above it, which is why B and C matter more than A.
- **seL4 is the reference for this table**, and it publishes its numbers
  ([sel4.systems](https://sel4.systems/About/Performance), suite
  [sel4bench](https://github.com/seL4/sel4bench)). If Kosmos publishes IPC
  numbers it should run on hardware seL4 has numbers for, or not compare.

#### B. Responsiveness (the thing Kosmos is for)

| Measure | Kosmos today | Missing | On the others |
|---|---|---|---|
| **Key to pixel** (a key pressed, the character on the screen) | nothing from outside; the window manager's own counters | a photodiode or camera rig, and the same text field on all four | the same rig, the same keyboard, the same monitor, a plain text editor (Notepad, TextEdit, gedit) and a terminal |
| **Pointer to pixel** (the mouse moved, the arrow moved) | the hardware cursor plane on virtio-gpu (`hal_cursor_*`); on the PCs the compositor draws the arrow | the rig | the same rig |
| **Worst frame under load** | `frames` (busy max, per pass), `make stress`'s load; on the M700 a cube turning: composing 0.14-0.16 ms a pass, the worst pass 1.19-1.26 ms (`testing.md` 18.514) | frames timed when the display takes them, beside the compositor's own times; a fixed load defined on every OS | [PresentMon](https://github.com/GameTechDev/PresentMon) on Windows, Instruments on macOS, `MangoHud` or compositor timings on Linux, with `stress-ng` on all cores |
| **Input under load** | the INPUT band; `docs/scheduler.md`'s plan to measure the input band's longest wait | the key-to-pixel rig with every core busy | the same rig with the same load |
| **Application start** | none timed | click to first painted window, by the rig or by the compositor's log | `hyperfine` for a program; the rig for a window |
| **Boot to desktop** | `log_origin` in the loader's log; 19.6 s from the counter's zero to the prompt on the T14 in September (`boot.md`) | power button to a desktop that answers a click, by camera | the same camera, the same disk type, fast boot off for all |

**Key to pixel is the one to build first.** It is the measure that matches
Kosmos's aim most directly, it is end to end so nothing can be hidden from
it, and it has a published method: Dan Luu filmed keypress to screen at up
to 1000 frames a second and found an Apple IIe at 30 ms against modern
machines several times slower ([danluu.com/input-lag](https://danluu.com/input-lag/)).
Cheaper and more precise than a camera is a photodiode on the screen and a
microcontroller that presses the key electrically and times the light
change; open designs exist ([OSLTT](https://github.com/OSRTT/OSLTT),
[OpenLDAT](https://air.unimi.it/retrieve/e489ef62-c97e-4305-8947-f91b727779b8/J%20Soc%20Info%20Display%20-%202022%20-%20Dossena%20-%20OpenLDAT%20A%20system%20for%20the%20measurement%20of%20display%20latency%20metrics.pdf),
[Regensburg's YALMD](https://hci.uni-regensburg.de/projects/end-to-end-latency)).
A USB device that types and a photodiode is perhaps 30 dollars of parts and
an evening's firmware.

**Fairness.** The monitor's own lag and the refresh rate are in every
sample on every system, so the same monitor and the same rate are used
throughout. Kosmos draws the text field with its own kit; the others are
measured with their simplest native text field, and also with a heavy one
(a browser's address bar), and both are published. If Kosmos only wins
against the heavy one, that is the honest result.

#### C. Media (what Kosmos is for)

| Measure | Kosmos today | Missing | On the others |
|---|---|---|---|
| **Audio round-trip latency** (a sound in, through software, a sound out) | the AUDIO band; Groove's sound thread never away longer than 14 ms under load (`testing.md` 18.263, under QEMU); `audioclock` | a loopback cable and an input path through the audio server; Kosmos has an output-first audio stack, and recording is `mediagraph.md` G1-G8, not built | [`jack_iodelay`](https://man.archlinux.org/man/jack_iodelay.1.en) with PipeWire or JACK on Linux; CoreAudio at its smallest buffer on macOS; WASAPI exclusive and ASIO on Windows; one tool run on all, of our own if need be |
| **Key to sound** (a key pressed, a note heard) | Groove launches on the press (18.498) | a microphone and the keyboard's click, or an electrical key press and the line out, on a scope or a second sound card | the same rig, with the same synth patch in each system's lowest-latency host |
| **Dropouts under load** | the band's budget; `x86-film` in the audio band (18.892) | counting underruns over an hour of `make stress`-shaped load on real cores | `xruns` in JACK/PipeWire, LatencyMon on Windows |
| **Video playback** | the Media Kit, FFmpeg's decoders, `framemd5` checks | dropped frames and processor use for a fixed clip at a fixed size | the same clip in each system's own player and in `mpv` |

**Key to sound and audio round trip are the Media OS claim**, and the best
chance of a real, defensible win: an audio band above every program and a
shared ring are what professional audio systems tune for. But the
comparison only counts against the others at their best (Linux with
PipeWire or JACK at a 64-sample period, macOS CoreAudio, Windows ASIO),
because that is what a musician uses.

#### D. Throughput and footprint (where Kosmos should expect to lose some)

| Measure | Kosmos today | Missing | On the others |
|---|---|---|---|
| File I/O | Disk Benchmark (`diskbench`), `testing.md` 18.273 onwards | the same file sizes and patterns on the same disk | [`fio`](https://github.com/axboe/fio) on Linux, macOS and Windows with matching jobs |
| Network throughput | `net.c`, HTTP/2, the I219 on the M700 | an `iperf3`-shaped program | `iperf3` |
| Memory at idle | `/Devices/memory`, Nebula's own pages (`testing.md` 18.555) | the whole system's resident memory at the desktop, same screen size | `free`, Activity Monitor, Task Manager's committed memory |
| Web page load | JetSki, `tools/top20.py`, the five-second standard | the same pages, same network, against Safari/Chrome/Firefox and against Epiphany on the same WebKit | the browsers' own timings |
| Compile, compress, encode | none | the same ported code (zstd, FFmpeg, SQLite's `speedtest1`) on each | the same binaries' sources built natively |

**Fairness.** Memory at idle is the most misleading row here: Kosmos has
less in it, so it uses less. It is worth publishing as a plain fact, with
that said beside it. The compute rows are mostly a test of the compiler and of whether the
vector unit is used, since the code is the same; they matter because they
show whether running on Kosmos costs anything, which is a different and
useful claim.

### 2.4 What the harness needs

1. **A benchmark program for Kosmos that runs on metal.** `bench/bench.c`
   runs inside the kernel under `-icount`; the same measures (null syscall,
   IPC, switch, plus thread create, spawn and first touch) as a C program
   in userland, timed by the TSC and the counter frequency from
   `/Devices/cpu`, reporting nanoseconds with percentiles. Call it
   `osbench`.
2. **The same program for Linux, macOS and Windows**, one source with a
   small file per system for the primitives, so the measuring code is
   shared and only the thing measured differs. lmbench is the reference on
   Linux and is run beside it to check `osbench` agrees with it there.
3. **The external rig**: a microcontroller that presses keys and moves the
   mouse over USB HID, a photodiode on the screen, a line in for sound. It
   is the same on every system, which is the point of it.
4. **A results file format and a page**: every run as a JSON file with the
   machine, BIOS, OS build, settings and every sample, beside
   `bench/top20/`'s, and a page drawing them.

---

## 3. Security

### 3.1 What can be compared

#### Architecture and the size of what is trusted

| | Kosmos | seL4 | Linux | macOS (XNU) | Windows (NT) |
|---|---|---|---|---|---|
| Kernel type | microkernel | microkernel | monolithic | hybrid (Mach + BSD in one address space) | hybrid |
| Kernel size | Nebula, AArch64: **14,233 lines of code**, 33,299 with comments (`tools/kernel_size.py`, 6 December 2026); the x86-64 kernel, with the PC's HAL, is larger | 8,700 lines of C and 600 of assembly ([Trustworthy Systems](https://trustworthy.systems/projects/OLD/l4.verified/numbers)) | past 40 million lines in the tree, most of it drivers ([Tom's Hardware](https://www.tomshardware.com/software/linux/linux-kernel-source-expands-beyond-40-million-lines-it-has-doubled-in-size-in-a-decade)); about 29.9 million lines of code by `cloc` at 7.0 ([Phoronix](https://phoronix.com/news/linux-kernel-nearly-40m)) | not published as one number | not published |
| Drivers | userland processes, C | userland | in the kernel | mostly in the kernel (kexts), some moved to userland (DriverKit) | mostly in the kernel |
| Naming | capabilities by index, no global names | capabilities | global paths, PIDs, UIDs | global paths, Mach ports | global object namespace with ACLs |
| Authority | only what was handed | only what was handed | ambient (a process can name any path its UID allows) | ambient, plus sandbox profiles and TCC prompts | ambient, plus tokens, integrity levels, AppContainer |
| System calls | **85** (`SYS_MAX`, `kernel/syscall.h`) | about a dozen | several hundred; count `syscall_64.tbl` for the version measured | Mach traps plus the BSD table, several hundred | hundreds in `ntoskrnl` and over a thousand more in `win32k` ([j00ru's tables](https://github.com/j00ru/windows-syscalls)) |
| Formally verified | no | yes, functional correctness to C and to binary on several platforms | no | no | no |

**What the small kernel buys, and what it does not.** Fewer lines and fewer
syscalls in the most privileged code is a fair, measurable advantage, and
the comparison with Linux, XNU and NT is real. But **the trusted computing
base is more than Nebula.** Init, which hands out every capability; `diskfs`
and the keyring, which hold everyone's files and secrets; and every
userland driver that does DMA are trusted too. That last one matters most:
**Kosmos has no IOMMU support** (`roadmap.md` says so for the GPU and
`SYS_DEV_MAP`), so a userland driver that programs a device's DMA can write
any physical page, kernel included. A userland driver is isolated from bugs
in its CPU code and not from its device. Until the IOMMU fences DMA, the
honest TCB includes every driver for a bus-mastering device: the network
cards, xHCI, AHCI, NVMe, the GPUs.

#### Memory safety

| Layer | Language | Lines of code (6 December 2026, by `tools/kernel_size.py`'s counting) |
|---|---|---|
| Nebula, AArch64 | C, assembly | 14,233 |
| Servers (`user/servers/`) | C | about 38,800 |
| Drivers (`user/drivers/`) | C | about 34,000 |
| Kits (`user/kits/`) | C | about 66,000 |
| Applications, programs, libraries | Lua | memory-safe, beyond a bug in the interpreter or in a C binding |
| Ported code: WebKit, FFmpeg, Mesa, ICU, SQLite, OpenSSL-class libraries | C and C++ | millions of lines, fetched or vendored |

So the claim "Kosmos's userland is written in a memory-safe language" is
true of what a person writes on it and false of what runs on a person's
behalf: about 150,000 lines of the system's own C sit behind every
boundary, and the browser and the media decoders carry the same C and C++
the other systems carry. This is no worse than the others, and the
capability design limits what a bug in one server can reach. It is also no
claim of memory safety.

#### Mitigations, present and absent

Checked in the tree on 6 December 2026.

| Mitigation | Kosmos | Where | Linux / macOS / Windows |
|---|---|---|---|
| Non-executable data, W^X | **yes**: user data is UXN (AArch64) or NX (x86-64); no page is writable and executable at one address; the JIT maps its pool twice | `arch/*/mmu.h`, `docs/jit.md` | yes on all |
| Kernel cannot execute user pages | **yes**: PXN on AArch64, SMEP on x86-64 where the processor has it | `arch/x86_64/mmu.c` | yes on all |
| Kernel cannot read user pages by accident | **no**: SMAP deliberately off ("a real piece of work rather than a bit to set"); no PAN on AArch64 | `arch/x86_64/mmu.h` | yes on all |
| ASLR (userland) | **no**: processes start at a fixed 256 GB (AArch64) or 1 GB (x86-64) | `USER_VA_BASE` | yes on all |
| KASLR | **no** | | yes on all |
| Stack protector | **no** | `-fno-stack-protector` in the Makefile | yes on all |
| Control-flow integrity (CET, BTI, PAC) | **no** | | partial on all (CET shadow stacks on Windows and Linux; PAC on Apple silicon, not on the Mac Pro) |
| Meltdown, Spectre mitigations | **none** | nothing in `arch/` or `kernel/` | yes on all, on the processors that need them |
| Signed boot | **no**: sticks need Secure Boot off (`tools/mkusb.sh`); the loader checks the image against the build's sums and the kernel re-checks it, which catches corruption; a substituted image with matching sums passes | `docs/boot.md`, image canary | Secure Boot (Windows, Linux shim), Apple's signed boot chain |
| Signed updates | **sums only**: packages carry SHA-256 per file (`docs/packages.md`); whoever can serve the index can serve the sums | | signed on all |
| No bytecode loading | **yes**: Lua source only, the bytecode loader refused | `CLAUDE.md` | n/a |
| Entropy | **yes**: RDRAND or virtio-rng, held to a repetition test | `kernel/entropy.c` | yes on all |
| Cryptography | in C, held to the specifications' vectors | `tools/test_crypto.c` | yes |

**The row that matters most is ASLR with no stack protector.** Together
they mean that a memory bug in any C server is easier to turn into code
execution on Kosmos than the same bug on any of the three. Capabilities
limit what that code can then do, which is a real second line, and is the
argument Kosmos would make; but a reviewer will read this table first.

#### Sandboxing and attack surface

- **Sandboxing is the default** on Kosmos in a way it is not elsewhere:
  every process starts with only what it was handed, and an application
  declares `kosmos: needs`. What is missing is the person's consent: the
  grant is what the program declared, and per-launcher permissions
  (Automations A5, the per-launcher plan) are not built. macOS asks (TCC);
  Android and iOS ask; Kosmos does not yet.
- **Services at boot and open ports.** Counted on each system's default
  install with `nmap` from another machine, and by listing processes.
  Kosmos's should be near zero by default; `telnetd` and `httpd` start when
  `/Home/Preferences/servers` says so. Telnet sends its password in clear,
  and is the first thing a reviewer would point at if it is ever on by
  default.
- **Multi-user** is designed (`docs/multiuser.md`) and not built, so every
  process on a Kosmos machine is the same person's. That is a fair thing to
  state when comparing with systems that separate users.

### 3.2 What cannot be claimed without outside work

1. **Fuzzing.** Linux's syscalls have been fuzzed continuously by syzbot
   since 2017: about 5,570 bugs reported and 4,604 fixed in six years
   ([arXiv 2401.11642](https://arxiv.org/abs/2401.11642v1)). Nebula's 85
   syscalls and every server's declared protocol have never been fuzzed.
   Until they have, "secure" means "untested". The declared shapes
   (`*proto.h`) make this easier than it is for most systems: a fuzzer can
   generate structs of the right size and walk the fields.
2. **Formal verification.** seL4 proved its C implements its specification:
   about 7,500 lines verified with about 200,000 lines of proof, 25
   person-years for design, implementation and proof together
   ([Trustworthy Systems](https://trustworthy.systems/projects/OLD/l4.verified/numbers)).
   Kosmos is not verified and is not going to be in any time that matters.
   **Against seL4, Kosmos cannot claim to be more secure at the kernel**,
   only to be a whole desktop system where seL4 is a kernel.
3. **An audit or a penetration test** by someone who did not write the code.
4. **A vulnerability history.** OpenBSD's "only two remote holes in the
   default install, in a heck of a long time" ([openbsd.org](https://openbsd.org/))
   is a claim with decades of people trying behind it, and even it is
   argued over because the default install runs so little. Kosmos's empty
   record is the record of a system nobody has attacked.
5. **A threat model.** Without one, "secure" has no object: secure against
   a malicious application? a malicious web page? someone with the laptop?
   a malicious USB device? Each has a different answer, and today the last
   two are weak (no disk encryption, no IOMMU, no signed boot).

---

## 4. What it would take

Ordered by what each step unlocks, with a rough size in sessions of the
kind this project works in. Performance first because it is closer.

### Performance

| # | Deliverable | Size | Unlocks |
|---|---|---|---|
| P1 | `osbench` for Kosmos on metal: the kernel primitives in nanoseconds, percentiles, JSON | 1-2 sessions | the first real-core numbers of Nebula's primitives |
| P2 | `osbench` for Linux, macOS, Windows, checked against lmbench on Linux | 2 sessions | table A, honest, on the M700 and the Mac Pro |
| P3 | Linux, Windows and macOS installed beside Kosmos on the Mac Pro; Linux and Windows on the M700; settings recorded | Diego's time, a day | every row that needs the same machine |
| P4 | The latency rig: a USB HID microcontroller, a photodiode, a line in; firmware and a host script | 2-3 sessions plus parts | key to pixel, pointer to pixel, key to sound, boot by light |
| P5 | A fixed background load defined once and run on all four (`stress-ng`-shaped: all cores busy, memory and disk traffic) | 1 session | every "under load" row |
| P6 | Frames measured at presentation in Kosmos (when the scan-out took the buffer), beside `frames` | 1 session | worst-frame row comparable to PresentMon |
| P7 | Audio input and a loopback measure (needs `mediagraph.md` G1's recording side) | with G1-G2 | audio round trip |
| P8 | A results page, raw data in the repository, the harness public | 1 session | anyone can check |

### Security

| # | Deliverable | Size | Unlocks |
|---|---|---|---|
| S1 | `docs/threat.md`: who the attackers are (an app, a page, a device, a thief, the network) and what each must not get | 1 session | every later claim has an object |
| S2 | A syscall fuzzer for Nebula, syzkaller-shaped, run in QEMU under KASAN-like checks (pools poisoned on free) for days | 2-3 sessions, then machine time | the first evidence the kernel survives hostile callers |
| S3 | A protocol fuzzer for each server's declared shape, starting with `diskfs`, `net`, the window server and the keyring | 2 sessions, then per server | the servers' half of S2 |
| S4 | Stack protector on the kernel and the C userland; ASLR for userland (a random base inside the existing range); SMAP with STAC/CLAC on the copy paths; PAN on AArch64 | 3-4 sessions | parity with the table's basic rows |
| S5 | Kernel page-table isolation on processors that report Meltdown, or a documented decision not to | 2 sessions | M700 and Mac Pro comparisons without an asterisk |
| S6 | IOMMU (VT-d) fencing every driver's DMA to what it was granted | 4-6 sessions | userland drivers become an actual isolation boundary |
| S7 | Signed packages and a signed image, a key Diego holds; Secure Boot with a Kosmos key enrolled | 2-3 sessions | integrity against substitution |
| S8 | Consent for what an application asks (per-launcher permissions, A5) | already planned | the sandbox becomes the person's choice |
| S9 | An outside review: ask people who break systems to look, with a page saying what is in scope | Diego's call | the only thing that makes "secure" mean something |

---

## 5. What can honestly be said today

Each with its evidence and its limit. These are structural facts; none is a
benchmark result.

1. **"Nebula is about 14,000 lines of code."** `tools/kernel_size.py`,
   AArch64, 6 December 2026. Linux's tree is past 40 million lines. The
   limit: most of Linux's lines are drivers that Kosmos keeps in C outside
   the kernel, and those drivers are still trusted while there is no IOMMU.
2. **"Nebula has 85 system calls."** `kernel/syscall.h`. Linux and Windows
   have hundreds.
3. **"No program gets anything it was not handed."** Capabilities by index,
   no global names, no ambient authority (`design.md`). This is the
   strongest true statement, and it is about design.
4. **"No page is both writable and executable, even for the JIT."**
   `arch/*/mmu.h`, `docs/jit.md`.
5. **"Applications and most libraries are in Lua, which cannot overflow a
   buffer."** True, with the C servers, kits and drivers named beside it.
6. **"The window manager's composing pass on the M700 takes 0.14-0.16 ms,
   and the worst pass of 3,100 was 1.26 ms"** (`testing.md` 18.514). A real
   number on real hardware, with nothing to compare it to yet.

What **cannot** be said today: fastest, most secure, more secure than Linux,
lower latency than macOS, lighter than Windows, or anything that compares a
number of Kosmos's with one of theirs. None of those has been measured.

---

## 6. For Diego to decide

1. **Which claim to chase first?** The recommendation is **latency**: key to
   pixel and key to sound, under load, on the M700 and the Mac Pro. It is
   what Kosmos is designed for, it is end to end so it cannot be gamed, and
   it is where a small system with priority bands can honestly win.
2. **Is "fastest" the word?** A defensible headline is narrower: "lower
   key-to-pixel latency than Linux, macOS and Windows on the same Mac Pro,
   under load, with the data". Is a claim of that shape what you want?
3. **The Mac Pro as the reference machine?** It is the only one that runs
   all four. That means installing macOS Monterey, Linux and Windows on it
   beside Kosmos, and its network driver (BCM57762) becoming a priority if
   network rows are wanted.
4. **Do we buy or build the latency rig?** Build is about 30 dollars of
   parts and a few sessions; an open design (OSLTT) can be followed.
5. **Linux with mitigations off, on, or both?** The recommendation is both,
   published side by side, with the reason.
6. **Security: a threat model first (S1), then which of S2-S7?** The
   recommendation is S1, S2 and S4 before any security claim at all, and S6
   (IOMMU) before claiming userland drivers isolate anything.
7. **Do we say "secure by design" before S1-S4 are done?** The
   recommendation is no: say what the design is (capabilities, no ambient
   authority, a small kernel) and let readers draw the conclusion.
8. **Where do the results live?** A page on the website with the raw data
   in the repository (`bench/compare/`), or in `docs/` only until there is
   something worth showing?
9. **Does this go before Release 1, after it, or beside it as a lane?**
   `osbench` (P1-P2) and the threat model (S1) do not touch Release 1's
   code and could run as lanes; the rig and the installations need you.
