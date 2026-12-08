# Kosmos

Kosmos is a desktop operating system I am building from scratch. It has its
own kernel, its own desktop and its own applications, and it runs on PCs and
in QEMU on a Mac or Windows.

![The Kosmos desktop](docs/screenshots/2026-12-07-2227-aed3ecdf.png)

It is a personal project. I have wanted to build an operating system since
1990, and this is the one. There are no users to keep happy and no deadline,
so I can try ideas a commercial system can't.

## What it is

Kosmos has three parts, each with its own name:

- **Nebula** is the kernel. It does threads, memory, messages between
  programs and capabilities, and nothing else. Files, networking, sound and
  graphics all live in ordinary programs outside it.
- **Kosmos** is the system on top: the servers, the drivers, the libraries
  (called kits) and the applications.
- **Astra** is the desktop: the window manager, the Deskbar, the dock, the
  launcher and the look every window shares.

There are more than seventy applications, among them Tracker (the file
manager), Mail, Music, Write, a terminal, JetSki (a web browser on WebKit),
Maps, Paint, a 3D modeller and a Linux sandbox. Doom and Quake run too.

## The ideas behind it

Kosmos takes its feel from **BeOS**: a desktop that answers instantly, files
with typed attributes you can search, and kits that make writing an
application easy. Where BeOS had no answer, it borrows from elsewhere:

- The microkernel design comes from **QNX**. Drivers and servers are separate
  programs, and a crash in one doesn't take down the rest.
- Security comes from **capabilities**, as in seL4. A program can only reach
  what it was handed. There are no global names to guess.
- Each program sees its own set of folders, as in **Plan 9**.
- Commands travel as small messages and data travels through shared memory,
  so sound and video never wait behind the system.

The kernel, drivers, servers and kits are written in C. Applications are
written in Lua, which makes them short and quick to change. Anything that
loops over pixels, samples or bytes is done in C.

The goal is a system that feels fast and stays responsive on modest hardware,
with media in mind: low-latency sound, video and 3D.

## Try it

The download page on the website has step-by-step instructions for a Mac,
for Windows, and for a PC booted from a USB stick:

**[dcibils-neuratek.github.io/kosmos](https://dcibils-neuratek.github.io/kosmos/)**

On a Mac or Windows, the [Kosmos Launcher](https://github.com/dcibils-neuratek/kosmos/releases)
downloads the newest release and starts it for you. All you need is QEMU.

Kosmos is an experiment and changes every day. Expect rough edges.

## Build it

Kosmos is built on a Mac with Homebrew:

```sh
brew install x86_64-elf-gcc aarch64-elf-gcc llvm qemu mtools
git clone https://github.com/dcibils-neuratek/kosmos.git
cd kosmos
make x86        # build the x86-64 system and start it in QEMU
make qemu       # the same for AArch64
make test       # run the tests for what changed
```

[docs/setup.md](docs/setup.md) covers the toolchain in more detail.

## Learn more

- [The Kosmos Book](book/) explains the system from the ground up.
- [docs/architecture.md](docs/architecture.md) shows how the layers fit.
- [docs/design.md](docs/design.md) gives the reasons behind each decision.
- [docs/roadmap.md](docs/roadmap.md) lists what is built and what is planned.
- [docs/state.md](docs/state.md) says where the work is now.
- [docs/decisions.md](docs/decisions.md) logs every design decision.

## Licence

Kosmos is MIT licensed; see [LICENSE](LICENSE). Code from other projects keeps
its own licence, and LICENSE lists each one.
