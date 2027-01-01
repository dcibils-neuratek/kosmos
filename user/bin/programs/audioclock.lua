-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The media clock, read while nothing plays, while something does, and
-- across a restart of the audio server.
--
-- kosmos: needs processes audio
-- kosmos: folders none
--
-- An instrument for `docs/mediagraph.md` step G1. Media time is read with
-- no message (`audio.clock`, a page read by sequence), and is held to the
-- machine's counter: it has to go on at its rate while the output is
-- silent, follow the output while a note plays, never go back, and carry
-- on - neither reset nor jumped - when the server is ended and init starts
-- it again. `tools/run_x86.py`'s `audio_clock` reads the line.
local audio = use("/Kosmos/Libraries/audio.lua")
local synth = use("/Kosmos/Kits/synth")

local song = { bpm = 120, fx = { dRet = 0, rRet = 0 },
  tracks = { { type = "synth", vol = 0.8, params = {
    w1 = 1, w2 = 1, oct2 = 0, mix = 0.5, sub = 0, noise = 0, mono = 1,
    ftype = 0, cut = 4000, res = 0.2, env = 0, aA = 0.001, aD = 0.1, aS = 1, aR = 0.05,
    lfoR = 1, lfoC = 0, lfoP = 0, lvl = 1, uni = 1, det = 0, glide = 0 } } } }

local hz = (sys.info() or {}).tick_hz or 250
local counter_hz = math.max(1, (fs.read("/Devices/cpu") or {}).counter_hz or 1)

local clock, why = audio.clock()
if not clock then print("audioclock: no clock: " .. tostring(why)) return end

local back_steps = 0
local last = clock:frames()

-- Media time and the counter, together, with every reading held to the
-- one before: a step back is counted, whatever else is going on.
local function sample()
  local f, rate, playing = clock:read()
  if f < last then back_steps = back_steps + 1 end
  last = f
  return f, rate, playing, sys.ticks()
end

-- Over about `seconds`, sampled every tenth: media seconds per counter
-- second, and whether the output was being fed at any point.
local function measure(seconds)
  local f0, rate, _, t0 = sample()
  local fed = false
  for _ = 1, math.floor(seconds * 10) do
    sys.sleep(math.max(1, hz // 10))
    local _, _, playing = sample()
    fed = fed or playing
  end
  local f1, rate1, _, t1 = sample()
  local media = (f1 - f0) / rate1
  local real = (t1 - t0) / counter_hz
  return media / real, fed, rate, rate1
end

local idle_ratio, idle_fed, rate = measure(0.6)

local out, owhy = audio.open("Clock", 8)
if not out then print("audioclock: no sound: " .. tostring(owhy)) return end
synth.start(out.ring, out.rate)
synth.song(song)
synth.note_on(1, 45, 0.8)

local play_ratio, play_fed = measure(1.5)

-- The server ended as a crash ends it, while the note plays.
local server
for _, p in ipairs(sys.processes() or {}) do
  if p.name == "audio" and not p.exited then server = p.id end
end
if not server then print("audioclock: no audio server to end") return end

local before_f, before_rate, _, before_t = sample()
local ok, kwhy = sys.kill(server)
if not ok then print("audioclock: could not end it: " .. tostring(kwhy)) return end

-- Back when the stream is listed again.
local waited, back = 0, false
repeat
  sys.sleep(hz // 10)
  waited = waited + hz // 10
  for _, s in ipairs((audio.streams())) do
    if s.name == "Clock" then back = true end
  end
until back or waited > 5 * hz

-- Where it should be by the counter, against where it is.
local after_f, after_rate, _, after_t = sample()
local expected = before_f + (after_t - before_t) / counter_hz * before_rate
local off_ms = (after_f - expected) / after_rate * 1000

local after_ratio = measure(0.8)

-- And written by the server that came back, not a page left behind and
-- read on by the counter: the pair is fresh while the note plays.
local _, _, _, _, _, age = clock:read()
local age_ms = age * 1000 // counter_hz

synth.note_off(1, 45)
synth.close()
out:close()

print(("audioclock: rate %d; idle %.3f fed %s; playing %.3f fed %s; restart back %s off %.0f ms, after %.3f written %d ms ago; back steps %d")
      :format(rate, idle_ratio, tostring(idle_fed), play_ratio, tostring(play_fed),
              tostring(back), off_ms, after_ratio, age_ms, back_steps))
