<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Updating at login

Diego, 6 December 2026: "we dont show anuything to the user when packages
are being installed", "we need a progress bar of the installation progress
because you cant run certain apps until that is done".

The drawing is `docs/updating.html`. This note says what it shows, what it
is made of, and what Diego decided.

**Agreed, every question as recommended** (Diego, 6 December 2026: "system
updates mockup is great"): a banner that stays and fills, with the marks
on the icons; a click on an application still waiting fetches it at once,
beside the update; the update stops at the first package it cannot fetch
when the server goes; a failure under Do Not Disturb shows its alert
anyway; what others depend on first, then the index's order; and a second
action on notifications, so the alert carries Try Again. **Built**, with
`tools/run_updating.py` (`x86-updating`) holding it.

## What happens today

At login the window manager starts `user/bin/programs/systemapps.lua`. It
asks the boot's package server for its index and reinstalls every package
whose copy here is another build's. After a netboot that is all sixteen:
WebKit (78 MB), Quake III Arena (106), Flight (74), LLM on Vulkan (59),
Alpine Linux (38), JSC (37), Quake (21), Media (17), Doom (15), Developer
files, NTFS and Super Nintendo (13-14 each), and JetSki, Music, Kosmos
Paint and Video Player, which are small. About 491 MB in all.

It says nothing until the end, when `packages.announce` posts one
notification, "16 packages updated". `packages.install(p, server,
progress)` already takes a callback that is told the bytes as they come,
and systemapps does not pass one. An application opened in the meantime
fails, because its copy is for other protocols, or runs its old copy.

**Reading the code turned up an ordering fault as well.** systemapps walks
the index in its own order, and the index lists `jetski` before `webkit`
and `music`, `paint` and `video` before `media`. So JetSki's new copy is in
place before the WebKit it needs, and for that stretch JetSki looks current
and fails when opened. `packages.plan` already puts dependencies first; the
update should go through it.

## What a person sees

1. **Under way.** One banner, top right, that stays while updates come in:
   "Updating 16 packages", the package coming in with its bytes ("Doom, 9
   of 15 MB"), how many are done, and a bar for the bytes of the whole
   update. **Details** opens Packages on its Updates. Each application's
   icon - dock, Kosmos menu, launcher pad - wears P6's ring while it comes
   in, a dashed empty ring while it waits its turn, and nothing once it is
   ready.
2. **A click on one that is not ready.** Nothing fails. The icon shows its
   ring, the tip and the banner say "JetSki opens when WebKit is in", and
   the window opens by itself when the bytes are in. A waiting application
   is fetched at once, beside the update.
3. **The server goes away.** The banner becomes an alert: "12 of 16
   packages updated", which ones were not and why in one sentence, **Try
   Again** and **Details**. The ones left keep P6's amber arrow, so a click
   later updates and opens them.
4. **Done.** The banner gives way to the notification `packages.announce`
   posts today.
5. **Do Not Disturb.** No banner. A small ring with the percentage sits in
   the strip by the indicators, and Quick settings carries the banner's row.
   The same ring shows when the banner is closed with its cross mid-way.

## Why this design

The banner is where Kosmos already says "something happened", and it is in
front of every window without taking the keys, so it reaches a person
whatever they opened first. The marks on the icons answer the question
Diego asked - "can I open this yet?" - at the place the person is about to
click. A window opening at login was the other choice; it takes the screen
for something a person mostly wants to ignore.

## What it stands on

- `user/lib/packages.lua`: `install` with its progress callback, `plan`
  for the order, `hold` and the busy notes, `announce` for the end.
- `user/bin/programs/systemapps.lua`: the update itself.
- `user/bin/programs/wm.lua`, `D.install` and `D.follow_installs`: install
  on request, the `starting` list with `installing` as a fraction, and the
  report file followed four times a second. **A click during the update
  already does the right thing for an application whose copy is for other
  protocols**: `D.install` runs `pkg install`, whose `packages.hold` waits
  on systemapps' busy note and passes on its bytes (`held.got`), then
  finds the package current and says `done ok`, and the window manager
  launches it.
- `gc:install_mark` in `user/lib/ui.lua`: the ring and the arrows, drawn
  by the dock, the Deskbar's menu and the launcher pad.
- `user/lib/notify.lua`, `user/servers/notify.c`, `notifyproto.h`, and the
  banners in `user/bin/apps/notifications.lua`, which apply Do Not Disturb.
- `docs/onrequest.html` (the marks), `docs/notifications.html` (the
  banner), `docs/quicksettings.html` (the panel), `docs/packages-redesign.html`
  (what Details opens), `docs/hig.md` (the look).

## What is new

1. **A notification that changes in place.** The server has no such
   operation: post, next, remove, clear and keep, and an entry is fixed
   once posted. What it would need, without changing the sizes in
   `notifyproto.h`: a sixth operation, `NOTIFY_OP_UPDATE`, whose `id` names
   the entry and whose title and body replace its own, with the progress in
   thousandths carried in the request's `count`; and the entry's `reserved`
   word carrying the progress back. The banners program re-reads each
   banner it is showing at its four times a second - `next` from the id
   before it returns the entry itself - and draws the bar when there is a
   progress. At the end systemapps removes its entry and posts the
   announcement as now, so the history keeps the result.
2. **Two actions on a banner.** A banner has one thing to open today
   (`open`). Try Again needs a second. Either a second 128-byte field in
   the request and the entry (464 and 632 bytes become 592 and 760, well
   under a message), or Try Again lives only in Packages and the banner
   offers Details alone.
3. **systemapps reports.** It passes the progress callback, goes through
   `packages.plan`, and writes a report like `pkg`'s - the plan, the
   package coming in with its bytes, each one done or failed - to
   `/Temporary/updating.txt`. It is named "System" in banners
   (`notify.who`'s `SYSTEM` table).
4. **The window manager follows that report** in the loop it already runs
   for `D.follow_installs`, and keeps an `updating` list beside `starting`:
   each program with its fraction, `wait` or `failed`, handed to the dock
   and the Deskbar as `starting` is. While it is running, a click on any
   program on that list goes through `D.install`, including one whose old
   copy is for the same protocols, which today would open the old copy.
5. **The waiting mark**: a dashed, empty ring in `gc:install_mark`.
6. **The strip's ring**, from the same `updating` list, and the row in
   Quick settings, which is not built yet (`astra.md` A6).

## What was built

- `notifyproto.h`: `NOTIFY_OP_UPDATE`, which changes a notification in
  place, by the process that posted it and no other; `NOTIFY_PROGRESS`,
  the progress in thousandths in the request's `count` and the entry's
  `progress` (the word that was `reserved`); `NOTIFY_URGENT`, shown under
  Do Not Disturb; two actions of a label and a program to start, and the
  two words under a bar. The request is 656 bytes, a notification 808, the
  reply 824. A body may have lines.
- `notifications.lua` draws the bar, the words under it and the buttons,
  asks again four times a second for each banner under way and lets it go
  when its poster removes it, and says where each button is.
- `systemapps.lua` gathers what the update brings, orders it through
  `packages.plan`, passes `install`'s progress, writes the report
  (`packages.UPDATING`, read by `packages.read_update`), and ends with
  `packages.announce` or the alert. Each package is asked again just
  before it is fetched, so one a click brought is skipped.
- `wm.lua` follows the report from when `systemapps` says it started
  (`updating` with `changed`), keeps the marks (`packages.update_marks`) -
  on the applications the update brings, and on those that are current but
  depend on something it brings (`packages.standing_on`) -
  hands them on in `windows` and `updating`, and routes a click on any
  application on the list - waiting, coming, or left by a failed update -
  through `D.install`.
- `gc:install_mark` has `waiting`, the dashed empty ring; the dock, the
  Kosmos menu and the launcher pad wear the marks and say "9 of 15 MB" or
  "Waiting"; the strip carries the ring with the percentage when no banner
  shows the update, and Quick settings the banner's row.

## Questions for Diego, as they were asked

1. **Where the progress lives.** A banner that stays and fills, with the
   marks on the icons (recommended); the strip's ring alone; or Packages
   opening at login.
2. **A click on an application still waiting.** Fetch it at once, beside
   the update (recommended: it is how `packages.hold` behaves already), or
   move it to the front of the update's queue.
3. **When the server goes.** Stop at the first package that could not be
   fetched and say the rest were not tried (recommended: each would
   otherwise wait thirty seconds for a server that is gone), or go on to
   the end as `pkg update` does.
4. **A failure under Do Not Disturb.** Show its alert anyway, since an
   application will not open until it is fixed (recommended), or hold it
   in the history with the strip's ring turned amber.
5. **The order.** What others depend on first, then the index's order
   (recommended), or the smallest first, so the most applications are
   ready soonest.
6. **Try Again on the banner.** Add a second action to notifications
   (recommended: Mail and Transfer will want one too), or leave Try Again
   to Packages.
