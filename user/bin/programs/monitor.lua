-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs screen gpu
-- kosmos: folders none
-- A status bar along the bottom of the screen, kept up to date.
--
--   monitor        ten minutes, or until Control-C
--   monitor 30     thirty seconds
--
-- Run it detached and it keeps drawing while you use the shell - which is
-- the whole point, and why this is a program rather than something the
-- shell does between commands. A shell can only redraw when you type; a
-- process can redraw on a clock.
--
-- It draws in the rows the kernel console reserves for its boot progress
-- bar and never scrolls text through. Two writers on one framebuffer with
-- no compositor between them, which is honest here only because those rows
-- are nobody else's by construction - and is exactly the arrangement a
-- compositor exists to stop needing.
--
-- Control-C stops it, and so does running out of seconds. The second one
-- matters because the first is cooperative: Control-C reaches this program
-- because it asks once a second whether it should stop. A program that
-- never asks is ended from outside instead - `kill`, or Processes - which
-- is the kernel ending it rather than it agreeing to stop.

local RESERVED_ROWS = 2       -- matches kernel/console.c

local seconds = tonumber(args) or 600
local screen = gfx.screen()

if not screen then
  -- The desktop's while it runs: a program at a prompt is not handed it.
  if fs.getattr("/Running/wm") then
    print("monitor: the desktop is using the screen; open System Monitor instead")
  else
    print("monitor: this program has no access to the screen")
  end
  return
end

local hz = fs.read("/Devices/cpu").counter_hz

-- A second in the scheduler's ticks, which is what a sleep is measured in:
-- the counter measures how long something took, and these are for waiting.
local tick_hz = fs.read("/Devices/kernel").tick_hz or 250
local w, h = screen:size()
local top = h - RESERVED_ROWS * gfx.font.h

-- A share as a bar of characters, as `htop` draws one (`text.lua`).
local meter = use("/Kosmos/Libraries/text.lua").meter

-- Usage is the difference between two readings, never one: a single
-- reading says what fraction of all time since boot was busy, which after
-- a minute at a prompt is a number that never moves again. The difference
-- is `meters.lua`'s, as the Deskbar's meters take it: nothing on the first
-- pass, which this draws as 0%.
local meters = use("/Kosmos/Libraries/meters.lua")
local busy = meters.busy()

local until_ = sys.ticks() + hz * seconds

while sys.ticks() < until_ do
  local k = fs.read("/Devices/kernel")
  local m = fs.read("/Devices/memory")
  local c = fs.read("/Devices/cpu")

  local pct = busy:take(k) or 0
  local used, total = meters.memory(m)

  local text = (" %s x%d  cpu %s %3d%%   %d/%d thr   %d/%d proc   %d/%d MB   up %ds"):
    format(c.part, c.cores, meter(pct, 10), pct,
           k.threads, k.threads_max, k.processes, k.processes_max,
           used, total, sys.ticks() // hz)

  screen:fill(0, top, w, h - top, 0xff161b22)
  screen:fill(0, top, w, 1, 0xff30363d)
  screen:text(4, top + gfx.font.h // 2, text, 0xff7ee787, 0xff161b22)
  screen:flush(0, top, w, h - top)        -- shown, on a display that copies

  -- The wait is also where the interrupt is noticed. Asking once per pass
  -- rather than once per yield: the question is an IPC round trip to the
  -- console, and a hundred a second to answer "no" would cost more than the
  -- drawing does.
  sys.sleep(tick_hz)

  if interrupted() then
    -- Give the rows back the way they were found, or the bar stays on
    -- screen with numbers that stopped being true.
    screen:fill(0, top, w, h - top, 0xff0d1117)
    screen:flush(0, top, w, h - top)
    return
  end
end
