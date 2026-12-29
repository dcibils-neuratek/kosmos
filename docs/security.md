<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Security

Diego, 29 December 2026: "with the current cyberattack threats to everyone
we should position Kosmos as a secure-first OS with all the possible
additions". And yes, the same day, to testing with random input inside
Release 1.

This is the analysis: who attacks, what stops them today, what does not, and
the order of the work. The state of each protection was read from the tree on
that day.

## In short

- The design is the strong part. The kernel is small, most drivers and all
  servers are processes, and a program reaches only what it is handed.
- One hole undoes much of it: every program is handed all of `/Home`, and
  the raw blocks of the SATA disks (`confine.md`).
- Nothing yet attacks Kosmos on purpose. Until something does, "secure" is a
  hope.
- So the order is: close that hole, attack ourselves, sign updates, then make
  each remaining mistake harder to use.

## Who attacks, and how

| Who | How they get in | What stops them today | What does not |
|---|---|---|---|
| A web page | A fault in WebKit | JetSki's pages run in a process of their own | That process's reach is not narrowed to what a page needs; the JIT |
| A file: a picture, a document, a video, an archive | A fault in a format's reader | The reader runs in the application that opened it | That application holds all of `/Home` |
| Somebody on the same network | A fault in the network stack, a driver, a shared folder, the web, SSH, Telnet or VNC server | The firewall for what comes in | One process holds the whole stack; its parsers are not attacked by our tests |
| A bad or changed application | The person installs it | It holds only the services it declares | All of `/Home`; any address on the internet; nobody asks the person |
| A changed update | The packages server, or the way to it | The index is checked against a signature | Nothing is signed until Diego makes the key |
| Somebody holding the computer | The disk in another machine, a stick at start | The login; the keyring is sealed | `/Home` is not encrypted; the start is not verified |
| A device, or a driver taken over | It writes memory by itself (DMA) | A driver is a process | No IOMMU: its device can write any memory |

## What is here

- **Capabilities.** A program cannot name what it was not handed.
- **A small kernel**, with no files, network or graphics in it. Drivers
  still in the kernel: NVMe, PS/2, the first sound driver, the serial line
  and virtio's.
- **Declared messages.** A server takes a struct of fixed fields.
- **Data is not run**: NX and SMEP on x86-64, PXN and UXN on AArch64. The
  exception is JavaScript's compiled code.
- **The login and the keyring**: Argon2id, the keyring sealed.
- **The firewall** for what comes in, and WireGuard.
- **No bytecode loaded**, source only.

## The work

**For Release 1**

| | What | Proved by |
|---|---|---|
| X1 | **Random input against every system call.** A process that calls all of them with wrong numbers, wrong addresses, closed capabilities and lengths at the edges, from several threads, for a fixed seed | The kernel never panics, and the pools come back to where they were |
| X2 | **Random input against every server's protocol.** The same, for each declared struct | The server answers with an error, and still answers a good request |
| X3 | **Broken files and packets on the Mac.** Each C reader that compiles there, changed input by input under the undefined behaviour checks: pictures, archives, fonts, PDF, mail, FAT, exFAT, kfs, TCP/IP, DNS, DHCP, SMB, TLS's records. Vendored readers with the inputs their authors keep | A minute in the gate from a kept set, an hour before a release, every fault found kept as a test |
| X3b | **Kosmos attacked from another computer** (Diego, 29 December: "we should run external self-inflicted attacks to the OS to see if it holds"). From the Mac against a guest and the M700, and no other machine: every open port found, broken and half-finished requests to each server, wrong passwords by the hundred, connections held open and floods, broken packets, a hostile web page, a hostile file, and a hostile program inside | The desktop, `/Home` and every server still answer; nothing is read without the password; the firewall says what it stopped |
| X4 | **Updates signed** | Diego's key; a changed index and a changed package both refused |
| X5 | **How to report a fault** and what is supported, on the website and in the tree | - |

**The biggest hole**, in Release 1 as well

| | What |
|---|---|
| X6 | **Each program in its own folders**: `confine.md` C1 to C8, designed and parked on 14 December. Raw blocks, sandboxes and models only to who declares them (its C7) |
| X8 | **What a program may connect to**: `firewall.md` F4 and F5. With X6, a hacked application cannot send away what it was not given |

**After Release 1, in this order**

| | What | Why there |
|---|---|---|
| X7 | **The disk encrypted**, AES-256-XTS, with the installer | Agreed 27 December |
| X9 | **A person asked** what an installed application may use | Stands on X6 |
| X10 | **A stack check** in the kernel, servers and kits, and **addresses chosen at random** at each start | A fault becomes a crash instead of a break-in |
| X11 | **SMAP**: the kernel reads a program's memory only where it means to | Every such access goes through one pair of functions first |
| X12 | **JetSki's page process narrowed** to what a page needs, and the JIT off as a choice | The door most attacks come through |
| X13 | **The IOMMU**: a device writes only its driver's memory | Closes DMA, for a bad device and a bad driver |
| X14 | **ML-KEM** beside X25519 on connections | Agreed 27 December |
| X15 | **A verified start**: the loader signed, the image checked by it | Needs a key Microsoft's firmware trusts, or the person's own |
| X16 | **Spectre and its kind**: what each processor needs | Matters once hostile code runs beside secrets, so with X12 |
| X17 | **Vendored code followed**: each library's version and its known faults, looked up before every release | WebKit, FFmpeg, mbedTLS, OpenSSL and SQLite first |
| X18 | **Somebody outside** reads it and attacks it | Our own eyes are not enough |

Each one lands with a suite that tries to get past it, as `confine.md`'s C8
does. A protection nobody attacks is not counted.

## What may be said in public

Kosmos may be called **designed for security** now, with the reasons above.
It is not called secure, and the known limits page says what is missing:
all of `/Home` reachable by every program, no disk encryption, no verified
start, nobody outside having read it. Each line goes when its step lands.

## If an application is hacked

Diego, 29 December: "what if apps are in fact sandboxed within Kosmos OS in
some way so they can't really affect the entire OS", "if they are hacked".
So the question asked of every step is this: the attacker already runs code
inside an application. What can that code do next?

An application is a process with memory of its own, so the walls exist. These
are the doors left in them, each to be shut in Release 1 beside X6:

| | Door | Shut by |
|---|---|---|
| D1 | All of `/Home` | X6: its own folder, the declared ones, what a person hands it |
| D2 | Raw blocks, sandboxes, models, USB and the GPU, given to every program | `confine.md` C7: only to who declares them |
| D3 | The screen's memory, given to every application: it could read the other windows, or draw a false password box | Handed to the desktop alone. It was tried, and a program that spins on `sys.yield` starved; the scheduler answers for that first |
| D4 | Any program may press another's buttons and read its text (`automations.md`). A confined application could ask Tracker or the Terminal to do what it may not | Only a program a person started for it may, by declaration; and never the lock, a password field or a question asked by the system |
| D5 | Any address on the internet, for a program with the network | X8, `firewall.md` F4 and F5 |
| D6 | All the memory and the processors | Shares each application is held to, so the desktop always answers |

What stays true after it: a fault in Nebula itself gets past every wall. That
is why X1 comes first.

**Which wall, and who chooses** (Diego, 29 December: "how will we choose
whether an app runs in a sandbox or container or in a virtualized
environment?") - proposed, for him to agree:

| What it is | Where it runs | Who chooses |
|---|---|---|
| Any Kosmos application | Its own container, always | Nobody: there is no way out of it |
| A signed one from Packages | The same; what it declares is shown before it is installed | The person, once |
| One from anywhere else | The same, with nothing declared granted until it is asked for | The person, each thing once |
| Linux and Android programs | A virtual machine, always: they need a kernel of their own | Nobody |
| A Kosmos application a person doubts | "Open in a Sandbox" on a right click: a virtual machine with Kosmos in it | The person |

The last row is not built: a sandbox runs Linux today, and Kosmos inside one
needs `vmm` to start it. It also needs a processor with virtualization. On
one without, the choice is not offered.

## Decided

29 December 2026, Diego: X6 is in Release 1 ("yes"), with `confine.md`'s
decisions as recommended there, and X1 to X3b begin now. X8 is in Release 1
as well ("yes to your recommendation"), with D1 to D6. A page in Preferences
that lists each application and what it reaches, with a switch for each, is
drawn for him to agree before it is built.

Measured that day on the M700, with a program that declares nothing: it
listed `/Home/Preferences`, `/Home/Mail`, `/Home/Chat` and `/Home/System`,
made and removed a file in each and in `/Home/Apps`, and reached
`/Devices/disks` and `/Devices/blocks`. `/Keyring` was not there for it, and
`/Kosmos` took no write. That program becomes `x86-confine`'s first check.
