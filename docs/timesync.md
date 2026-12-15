# Date and time from the network

*Designed 1 December 2026. **Agreed 14 December 2026, all ten decisions as
recommended** (Diego: "Yes, as recommended"); T2 to T5 being built. Built
before that: `user/lib/sntp.lua`,
the time server's packet and arithmetic, held by `tools/test_sntp.lua` (46
checks). Nothing is wired in: Preferences, `clock.lua`, init and the kernel
are as they were.*

Diego, 1 December 2026: "i want date and time to be able to be set
automatically via a time server based on location".

## In short

Two separate things are being asked for, and they have separate costs.

**The time** comes from a time server over SNTP, a 48-byte question and a
48-byte answer on UDP port 123. A small Lua program, `timed`, asks at boot
once the network is up and every four hours after. What it learns has to
reach every process, and today every process gets the time straight from the
kernel (`sysinfo.epoch`, read from the board's RTC). So the corrected time
has to be kept in the kernel: one small change, a wall clock the kernel holds
as "this many seconds since 1970 at this counter value", seeded from the RTC
at boot and set by one new syscall that only a granted process may call.

**The zone** is what turns that time into the one on the wall. Today it is a
fixed offset chosen in Preferences, `UTC-03:00`, which does not move for
summer time. A location gives a zone *name*, `Europe/Berlin`, and a name is
only useful with the table of rules behind it: the IANA tz database, which
is public domain, about 420 zones, and changes a few times a year. Getting
the zone from a location without asking anybody means choosing a city from
a list. Getting it with no choice at all means asking a web service where
this machine's network address is, which tells that service the address.

## What there is today

- **The RTC, read and never written.** `hal_rtc_seconds()` (`hal/hal.h`)
  reads the PL031 on `qemu-virt` and the MC146818 CMOS clock on a PC. Its
  comment says setting the time "is a different operation with a different
  question behind it ... and nothing has asked it yet". This asks it.
- **The kernel hands the RTC to everyone.** `SYS_SYSINFO` fills
  `info.epoch = hal_rtc_seconds()` (`kernel/syscall.c`). Three readers take
  it from there:
  - `/Devices/clock`, served by `user/servers/devices.c`, which the
    Deskbar, Preferences and `clock.lua` read, and `clock_epoch.c` asks for
    the disk's and the keyring's dates;
  - `time()` in every process (`user/init/clock_user.c`), which reads
    `sysinfo` once a minute and counts on the counter in between;
  - the TLS kit, which reads `sysinfo` itself to check a certificate's
    dates (`user/kits/tls/tls_core.c`, `br_x509_minimal_set_time`).
- **The zone is an offset.** `clock.lua` adds `clock.offset()` minutes, read
  from the settings kit's `clock` file, key `offset`; Preferences' Date &
  Time page steps it through `clock.OFFSETS`. `clock.lua`'s opening comment
  explains why it is not a zone: there is no tzdata.
- **UDP and names from Lua.** `fs.udp("/Network", port)` binds a port and
  gives a handle with `send(address, port, bytes)`, `receive()`, `wait` and
  `close` (`user/kits/network/net_kosmos.c`, `NET_OP_UDP_BIND` in
  `netproto.h`); `fs.resolve(name, ticks)` returns four bytes. `udp.lua`
  at the prompt is the example. `netproto.h` already names NTP as one of the
  things datagrams were added for.
- **No NTP client anywhere.** A grep of `user/`, `kernel/`, `hal/` and
  `tools/` finds none. DHCP in `net.c` does not ask for option 42, the
  network's own time servers.

## Feature set

Preferences, Date & Time. Everything below is on that page; there is no new
application.

- **Set automatically** - a switch, on by default. When on, the time comes
  from the time server at boot and every four hours, and the RTC's reading
  is used only until the first answer.
- **Time server** - a name, `pool.ntp.org` by default. Any name or address
  that answers SNTP.
- **Last set** - a line saying when the time was last set, from which
  server, and how far off the clock was: "Today, 13:58, from pool.ntp.org;
  the clock was 0.4 s slow". Or why it was not: "no answer from
  pool.ntp.org", "the time server refused (RATE)", "no network".
- **Set now** - a button, for when you do not want to wait four hours.
- **Time zone**, one of two ways:
  - **Automatic from location** - a switch. When on, the zone is found from
    this machine's network address by a web service, which the page names,
    with a line saying what it sends (*The zone from a location*, below).
  - **Chosen** - a city from a list, grouped by region, with a search field,
    as the tz database lists them: "Montevideo", "Berlin", "Kathmandu". The
    zone's offset now is shown beside it: "America/Montevideo, UTC-03:00".
- **Summer time handled.** With a zone the offset changes on the dates that
  zone changes it, every year, with nobody touching anything. A file's
  Modified date from July and one from December each show the offset that
  was in force on its own day.
- **Not in this design**: setting the time by hand when Set automatically
  is off (decision 9), and the network's own time servers from DHCP.

How the page reads, roughly (a mockup in `docs/timesync.html` if Diego wants
one before deciding):

```
Date & Time
  Clock
    Now                    Tuesday 1 December 2026, 14:02
    Set automatically      [on]
    Time server            [pool.ntp.org              ]
    Last set               Today, 13:58, from pool.ntp.org; 0.4 s slow
                           [Set now]
  Time zone
    Automatic from location [on]
                           Asks ipapi.co when the network changes.
                           It sees this machine's network address.
    Zone                   Montevideo, UTC-03:00          [Choose...]
```

## Architecture

### Who asks the time server

**`timed`, a Lua program in `/Kosmos/Programs`, started by init once the
network is up**, as the desktop starts `maild` and `autod`. It runs with no
window and nobody calls it.

Its work, each time:

1. read the settings (`clock`: `auto`, `server`);
2. `fs.resolve(server, wait_ticks)` for an address - the pool's DNS gives a
   different one on each ask, which is how the pool spreads its load;
3. `fs.udp("/Network", 0)` for a port of its own;
4. note the counter (`sys.ticks()`), send `sntp.request(stamp)` to port
   123, where `stamp` is eight random bytes from the Crypto Kit;
5. wait for the answer, for at most five seconds (`wait_ticks`, by the
   two-clocks rule), note the counter again;
6. `sntp.decode`, `sntp.check(r, stamp)`;
7. the time now is `r.transmit + delay / 2`, where `delay` is the round
   trip by the counter less the server's own holding time (`r.transmit -
   r.receive`); hand that to the kernel (*Where the time is kept*);
8. write a status line for Preferences to show.

Why Lua: it is one 48-byte exchange every four hours. There is no loop over
bytes and no deadline a collector pause could break, which is what the
language split asks of C. It stands entirely on doors that exist
(`fs.udp`, `fs.resolve`, the settings kit, `sntp.lua`), and nobody asks it
anything, so it is a program shaped like `maild` and `autod`.

The other place it could live is the network stack, beside DHCP, which
already has the timers, knows when an address arrived, and could ask DHCP
for option 42. Against that: the stack would need the right to set the clock
on top of everything it already sees, and the stack is the process facing
the network. Decision 3.

**What "Set now" and a changed server are**: a pulse to `timed`
(`docs/pulses.md`), one-way, so Preferences never waits on it. Its status
goes in a small file, `/Home/Preferences/timesync` through the settings kit,
which Preferences reads on its own clock as it reads the rest.

### When

- **At boot**, as soon as `/Network` says it has an address (asked every
  two seconds until it does, for up to a minute, then left to the schedule).
- **Every four hours** after a success, with up to ten minutes of random
  delay so that many machines started together do not ask together.
- **After a failure**, one minute, then two, four, and so on to an hour.
- **A kiss of death** (stratum 0, RFC 4330 section 8): `RATE` doubles the
  wait at once; `DENY` or `RSTR` stops asking that address until the next
  resolve gives another.
- **Never more often than every 15 seconds**, which RFC 4330 section 10
  forbids under any circumstances; "Set now" pressed twice in a row is
  answered from the last result.
- **A large change is checked with a second server before it is applied**:
  more than an hour from the clock as it stands, after the first success of
  this boot, asks a second address and takes the answer only if the two
  agree within a second. The first sync of a boot is taken from one server,
  because that is when the RTC is most likely to be wrong by a lot.

The pool's own guidance for software that ships to others is a vendor zone,
`kosmos.pool.ntp.org`, applied for on its website. For a personal project
`pool.ntp.org` is fine; this is noted for the day Kosmos is downloaded by
more than a few people.

### Where the time is kept

`timed` knows the right time. Every process has to see it, and every
process reads the time from the kernel: `time()`, the TLS kit, and the
devices server all take `sysinfo.epoch`. So there are three places it could
be kept:

**(a) In the devices server**, as a correction it adds to `/Devices/clock`.
No kernel change. It is also wrong: `time()` and the TLS kit read
`sysinfo` and would never see it, so a machine whose RTC is a year out
would show the right time in the Deskbar and still refuse every HTTPS
certificate. Changing those readers to ask the devices server instead puts
a server in front of every process's `time()`.

**(b) In the kernel, as a correction in seconds** added to the RTC's
reading in the one line that fills `info.epoch`. One signed word, one
syscall to set it, and nothing else changes. The RTC is still read on every
`sysinfo`, and the result is still whole seconds.

**(c) In the kernel, as a wall clock**: the seconds since 1970 at a counter
value, seeded from the RTC once at boot, and `info.epoch` worked out from
the counter on every read. One syscall sets it. This is what `clock_user.c`
already does inside each process, moved to the one place it is true for all
of them.

**Recommended: (c).** It is about the same size as (b) - two words, a
division by `counter_hz` the kernel already knows, and the syscall - and it
gains three things:

- the RTC is read once a boot, where today every `sysinfo` reads it. On a PC that
  read takes a spinlock with interrupts masked and can wait out the CMOS
  chip's update window (`hal/pc/rtc.c`), and the Deskbar's clock causes one
  every second;
- a board with no RTC, or a dead battery, gets a right clock from the
  network instead of 1970;
- the syscall can take nanoseconds, so the kernel's clock is as fine as the
  counter, which is the direction `architecture.md` §5 already points (one
  clock, nanoseconds at the boundary). `sysinfo.epoch` stays whole seconds
  for its readers today.

The counter drifts against true time by tens of parts per million, a few
seconds a day, about as much as an RTC does; four-hourly syncs keep it
within a fraction of a second. If the machine ever sleeps with the counter
stopped, waking reseeds from the RTC, as boot does.

**This is a kernel change and it is named as one.** The kernel already hands
out the wall clock; this keeps it in one place. The kernel learns nothing
about NTP, servers or zones.

The syscall, roughly: `SYS_CLOCK_SET (seconds, nanoseconds) -> 0 or
error`, setting "now" to that moment against the counter read inside the
call. **Gated on a grant of its own**, `owns_clock`, given by init through a
new `SPAWN_CLOCK` to a program in the image that declares `kosmos: needs
clock` - today only `timed`. The clock is worth guarding: whoever sets it
decides which certificates have expired and what date every file is
written with. Decision 4.

**The clock steps.** It jumps to the new time, with no gradual slewing. Kosmos measures with
the counter and waits with scheduler ticks (the two-clocks rule), so no
timeout or measurement moves when the wall clock does. What can be seen is a
file written just before a backward jump looking newer than one written just
after; after the first sync of a boot the corrections are well under a
second, so that is rare and small.

`time()` in a process follows a set within a minute, because
`clock_user.c` reads `sysinfo` again once a minute. The TLS kit and
`/Devices/clock` follow at once.

### Writing the RTC

A machine that boots without a network starts from the RTC, so a right RTC
is worth something. Writing it is a HAL entry, `hal_rtc_set(seconds)`: the
CMOS's registers on a PC (the MC146818 datasheet: set bit 7 of status B,
write, clear it) and the PL031's load register on `qemu-virt` (to be
checked against ARM DDI 0224B before it is written).

**A catch on any PC that also runs Windows.** Windows keeps the RTC in
*local* time unless told otherwise (its `RealTimeIsUniversal` setting).
Kosmos reads the RTC as UTC, so on a machine shared with Windows Kosmos is
already off by Windows' zone until its first sync, and writing UTC to the
RTC would move Windows' clock by the same amount until Windows syncs. The
installer puts Kosmos beside Windows (`docs/installer.md`), so this is real.

**Recommended: not in the first steps.** With (c) the kernel's clock is right
within seconds of the network coming up, which covers almost every boot.
Decision 2.

### Trust

SNTP has no authentication. Anybody on the path between the machine and the
server can answer with any time, and setting the clock changes which TLS
certificates the machine accepts. What the design does against it:

- the question's transmit stamp is eight random bytes, and an answer that
  does not copy them back is refused (`sntp.check`), so somebody who cannot
  see the question has to guess 64 bits;
- an answer is refused from a server that says its own clock is unset
  (leap indicator 3), or whose stratum is 0 or over 15;
- a change of more than an hour after the first sync needs two servers to
  agree.

What it does not do: NTS (RFC 8915), NTP with a TLS key exchange, which
the pool does not offer and few servers do. It would be the answer to an
attacker on the path, and is noted here for later.

### The zone from a location

Two ways, and the page offers both (decision 7).

**Chosen from a list of cities.** The tz database carries `zone1970.tab`:
every zone with its country codes, a coordinate and a comment, which is a
list of cities grouped by region for free. Choosing one sends nothing
anywhere. The Maps kit could later show the same list as points on a map,
and that would need nothing new from it.

**Found from the network address.** A web service is asked over HTTPS
where this machine's public address is and answers with a zone name.
Several free ones exist; the one Kosmos asks would be named on the page.
For example `https://ipapi.co/timezone/` answers with the name alone, as
plain text (its exact form to be checked when this is built).

What is sent, and to whom:

- the machine's public network address, which any server it talks to sees;
- the time of the question, and the request's headers: a `User-Agent`
  naming Kosmos, nothing else;
- to the service named, and to nobody else.

What the service learns is that this address wanted to know its zone, at
that time. It already has its own idea of where the address is; that is
what it sells.

Where it is wrong: with the VPN on, it sees the VPN's exit and answers that
zone (`docs/vpn.md`); behind some mobile and company networks it answers
the zone of the operator's gateway. So the page always shows the zone it
chose, and choosing a city turns the automatic switch off.

When it asks: once when the network comes up with a new address or
gateway, which is when the location may have changed. Asking every few
hours would tell the service much more for nothing.

The order matters on a machine whose RTC is far out: HTTPS checks
certificate dates, so `timed` sets the time first over plain UDP, and only
then is the zone asked for.

### Summer time, and why a zone needs tzdata

A zone name says where; the offset in force at a moment depends on that
place's rules, and the rules are politics: Uruguay kept summer time until
2015, Europe changes on the last Sundays of March and October, some places
are 30 or 45 minutes off. The IANA tz database is where those rules are
kept, released a few times a year (the Mac this was written on has release
2026f).

**Compared with the fixed offset today**:

| | Fixed offset (today) | Zone with tzdata |
|---|---|---|
| Summer time | set by hand, twice a year | follows by itself |
| An old file's date | shown with today's offset | shown with the offset of its day |
| From a location | gives a name it cannot use | gives the zone directly |
| Size in the image | nothing | about 420 small files, tens of KB (to be measured) |
| When a country changes its rules | nothing to update; wrong until set | right after a tzdata update |
| Licence | - | public domain, named in `LICENSE` |

**How it would be carried**, if Diego says yes (decision 6):

- the tz release vendored unmodified in `assets/tzdata/`, its data files
  and `zone1970.tab` as IANA ships them, the release named, the
  public-domain notice beside it;
- `zic`, the database's own compiler, built from the same release's code
  on the Mac at build time (the Mac's `/usr/sbin/zic` would also do, but the
  build should not depend on what macOS ships), run with `-b slim`, which
  writes each zone as a standard `tzfile(5)` file carrying only the
  transitions its closing rule does not already describe;
- those files in the image under `/Kosmos/Data/zoneinfo/`, one per zone,
  `America/Montevideo` and so on, as every Unix keeps them;
- a small TZif reader in Lua, `user/lib/tzif.lua`: find the transition
  before the moment by a binary search, and after the last one evaluate the
  closing rule string (`CET-1CEST,M3.5.0,M10.5.0/3`). It reads one zone's
  file once per process. There is no loop over bytes worth C here: a file
  of a few hundred bytes read once, and a search of a few dozen entries
  once a second.

What was measured for the size, from the Mac's own copy of release 2026f:
`zone.tab` lists 418 zones; their closing rule strings come to 4,916
bytes in all; the full files hold 26,932 transitions, 11,903 of them since
2000, most of which are yearly summer-time changes a slim file leaves to the
rule. The real size of the slim set is measured when it is built.

**Measured, 14 December 2026**, with release 2026f's own `zic` built on the
Mac (`zic -b slim`, every region file and `backward`): 597 files, 346,522
bytes, the links included; `zone1970.tab` lists 312 zones. Montevideo's
is 969 bytes and closes on `<-03>3`, no summer time. And the location
service named above answers `https://ipapi.co/timezone/` with
`America/Montevideo` and nothing else, as plain text.

**Without tzdata**, location can still fill in today's offset: the service
can be asked for the offset now as well as the name, and asked again at
every sync. That is right on the day it is asked, wrong for old files' dates,
and asks the third party every four hours. It is the cheaper first step if
tzdata waits, and it is not the recommendation.

### What is where

| Piece | Language | What supplies it |
|---|---|---|
| SNTP packet and arithmetic | Lua | `user/lib/sntp.lua` (built) |
| asking, scheduling, status | Lua | `timed`, new, on `fs.udp`, `fs.resolve`, the settings kit |
| random stamp | C | the Crypto Kit's generator |
| the kernel's wall clock | C | `kernel/`, a few dozen lines, and one syscall |
| zone rules | data | tzdata, vendored; `zic` at build time |
| zone lookup | Lua | `user/lib/tzif.lua`, new; `clock.lua` calls it |
| zone from location | Lua | `timed`, on the HTTP library and the TLS kit |
| the page | Lua | Preferences' Date & Time items in `settings.lua` |

Nothing here is a stream: one datagram each way every four hours, and one
HTTPS question when the network changes. All of it is messages, on the
datagram ring `fs.udp` already gives.

**The busiest path** is the clock being read: the Deskbar once a second,
`/Devices/clock` through the devices server to `sysinfo`. With (c) that
becomes a counter read and a division, and the CMOS chip is left alone,
so it gets cheaper. With a zone, `clock.lua` adds a binary search
over one zone's table, held in the process after the first read.

## Decisions for Diego

**Agreed 14 December 2026: every one as recommended.**

1. **Where the corrected time is kept.** (a) the devices server, (b) a
   correction in the kernel, (c) a wall clock in the kernel on the counter.
   *Recommended: (c).* (a) leaves `time()` and the TLS kit on the wrong time.
2. **Write the RTC too?** *Recommended: not now.* (c) covers almost every
   boot, and on a machine shared with Windows writing UTC to the RTC moves
   Windows' clock.
3. **Who asks.** A Lua program, `timed`, or the network stack beside DHCP.
   *Recommended: `timed`.* It needs nothing new from the stack and keeps the
   right to set the clock out of the process facing the network.
4. **Who may set the clock.** A new grant, `kosmos: needs clock`, given only
   to programs in the image, or an existing one (`owns_procctl`).
   *Recommended: a new one.* Setting the clock decides which certificates are
   valid; it should not come with the right to kill processes, or the other
   way round.
5. **How often.** *Recommended:* at boot, every four hours with up to ten
   minutes of jitter, backing off from a minute to an hour on failure, and a
   second server's agreement for a jump of over an hour after the first sync.
6. **tzdata.** Carry the tz database and real zones, or keep fixed offsets.
   *Recommended: carry it*, slim TZif files from IANA's own `zic`, read by a
   Lua TZif reader. Without it a location gives a name the clock cannot use,
   and summer time stays a thing to set by hand.
7. **The zone from a location.** A city chosen from a list, found from the
   network address by a web service, or both; which service; on or off by
   default. *Recommended: both, with automatic on by default* - it is what
   was asked for - asked over HTTPS only when the network's address or
   gateway changes, the service named on the page with what it sends, and
   choosing a city turning it off. If Diego would rather nothing leave the
   machine unasked, automatic off by default and the city list first.
8. **The default time server.** *Recommended: `pool.ntp.org`*, and a vendor
   zone if Kosmos is ever distributed widely. DHCP's option 42 later, if a
   network's own server is wanted.
9. **Setting the time by hand** when Set automatically is off. It needs the
   same syscall, so it would go through `timed`. *Recommended: later*; not
   asked for.
10. **A mockup** of the Date & Time page, `docs/timesync.html`, before
    deciding. *Recommended: only if the sketch above is not enough*; it is
    one page of existing kinds of item and one city chooser.

## Steps

- **T1** - `user/lib/sntp.lua` and `tools/test_sntp.lua`. *Built*; in the
  host suite since 0.12.384.
- **T2** - the kernel's wall clock (decision 1), `SYS_CLOCK_SET`, the grant
  (decision 4), and a guest test: a granted process sets a moment and
  `sysinfo.epoch` follows; one without the grant is refused. *Built, 14 December 2026*:
  `kernel/wallclock.c` keeps a moment and the counter's value at it, seeded
  from the RTC once at boot; `SYS_CLOCK_SET` (86) moves it, refusing
  nanoseconds past a second with the new `SYS_ERR_RANGE`; `SPAWN_CLOCK`
  (2048) is held by init and handed to a program in the image that declares
  `needs clock`; Lua calls `sys.clock_set(seconds, ns)`. The kernel suite's
  two tests: the clock runs on the counter and moves when set, and a process
  without the grant is refused while one with it sets a moment `sysinfo`
  then reads.
- **T3** - `timed`: at boot, the schedule, kisses of death, the status
  file, and `timed now` at the prompt. A suite with a fake time server on
  the Mac (QEMU's user network reaches it as 10.0.2.2) that answers a moment
  in 2030; the guest's `/Devices/clock` has to move there, and a refusal,
  a wrong stamp and a silent server each have to leave it alone. *Built,
  14 December 2026*: `user/bin/programs/timed.lua`, started by the shell at
  boot, which holds `SPAWN_CLOCK` to hand on. `timed now [SERVER]` asks
  once and `timed status` says what happened; a server may carry `:PORT`.
  The boot option `opt/kosmos/timeserver` names the server in place of the
  setting, and `off` stops `timed`; every suite's machine boots with `off`,
  as with Chat's network, so no suite asks `pool.ntp.org`. The fifteen
  seconds are per server, and a try that sent nothing does not count.
  `x86-timed` (`tools/run_timed.py`) is the suite, with four servers on
  the Mac.
- **T4** - Preferences: Set automatically, Time server, Last set, Set now.
  *Built, 14 December 2026*: three rows under Clock on the Date & Time
  page. The server is written as it is typed. Set Now and Return in the
  field reach the `timed` the shell started, which registers as
  `/Running/timed` and answers `now` at once, then asks; `timesync.lua`
  is the one door to it and says what it kept as a sentence. Only the
  shell hands `SPAWN_CLOCK` on, so a `timed` started from Telnet or a
  Terminal runs without it: `timed now` there asks the boot's `timed`,
  and `timed status` reads. An ask recorded in the future, which a later
  boot sees when the RTC is behind, no longer holds the next ask back.
- **T5** - tzdata (decision 6): vendored, built by `zic`, `tzif.lua`,
  `clock.lua` by zone, the city list in Preferences. Held to the Mac's own
  zoneinfo on a set of moments across summer-time changes. *Built, 14
  December 2026*: release 2026f in `assets/tzdata/`, `zic` built from it
  on the host, its slim files packed by `tools/tzpack.py` into
  `zoneinfo/zones` in the image, 222 KB for 597 names. `user/lib/tzif.lua`
  reads them and their closing rules; `clock.offset(epoch)` uses the zone
  in the settings file's `zone` when there is one, and `clock.at` the
  offset of the moment's own day. `tools/test_tzif.py`, in the host suite,
  holds the reader to Python's `zoneinfo` reading the same files: 2.2
  million offsets in 312 zones, 1970 to 2060. Date & Time has a Time zone
  group: what is in force, the automatic switch, a city list to search
  when it is off, and the fixed offset.
- **T6** - the zone from location (decision 7). *Built, 14 December 2026*:
  `timed`, after a sync that worked, asks `https://ipapi.co/timezone/` when
  the network's address or router differs from the last ask, and keeps
  the zone when the image carries it. `timed zone` asks at once. The boot
  option `opt/kosmos/zoneservice` names another service, for the suite.
- **T7**, if decision 2 says so - `hal_rtc_set`.

## What wiring it in changes

For the main session, after the decisions:

- `kernel/syscall.h`, `kernel/syscall.c` - the wall clock, `info.epoch`
  from it, `SYS_CLOCK_SET`, `SPAWN_CLOCK`; `kernel/process.h` and
  `kernel/process.c` for `owns_clock`; seeding at boot from
  `hal_rtc_seconds()`;
- the syscall's bindings for Lua (`user/init/sys_user.c` and its `sys`
  table) and `user/include/kosmos.h`;
- `user/init/init.lua` - `kosmos: needs clock` granted to programs in the
  image, and `timed` started once `/Network` is up;
- `user/bin/programs/timed.lua` - new;
- `user/lib/settings.lua` - the Date & Time items (`auto`, `server`, the
  status fact, Set now, the zone chooser), and `user/bin/apps/preferences.lua`
  for any item kind it does not have yet (a text field for the server, a
  city chooser);
- `user/lib/clock.lua` - the zone in place of the offset: `clock.at(epoch)`
  working out the offset for that moment, and `relative`, `day_word` and
  the lists that hand one offset to many moments handing a zone instead;
  its opening comment rewritten; `tools/test_clock.lua` with it;
- with tzdata: `assets/tzdata/`, a build step in the `Makefile`, `LICENSE`,
  `user/lib/tzif.lua`, and the image carrying `/Kosmos/Data/zoneinfo/`;
- `tools/test_sntp.lua` in the host suite (`Makefile`, `tools/gate.py`,
  `tools/suite_subjects.py`);
- `hal/hal.h`'s comment on `hal_rtc_seconds`, which says nothing has asked
  to set the time;
- `docs/roadmap.md`, `docs/decisions.md`, `docs/design.md`,
  `docs/state.md` and `docs/testing.md`.
