-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The audio server killed while a kit's thread is playing through it.
--
-- kosmos: needs processes audio
-- kosmos: folders none
--
-- An instrument for `docs/restart.md` step 4: a stream opened and turned
-- down to 77, the Synth Kit playing a held note into it from its own
-- thread, and then the audio server ended as a crash would end it. init
-- starts it again; the stream's ring is opened again by this process's
-- audio client (`audioclient.c`, the tending) under the number it had,
-- with its fader; and the kit's thread, which knows nothing of any of it,
-- is heard again. `tools/run_x86.py`'s `audio_restart` reads the line.
local audio = use("/Kosmos/Libraries/audio.lua")
local synth = use("/Kosmos/Kits/synth")

local song = { bpm = 120, fx = { dRet = 0, rRet = 0 },
  tracks = { { type = "synth", vol = 0.8, params = {
    w1 = 1, w2 = 1, oct2 = 0, mix = 0.5, sub = 0, noise = 0, mono = 1,
    ftype = 0, cut = 4000, res = 0.2, env = 0, aA = 0.001, aD = 0.1, aS = 1, aR = 0.05,
    lfoR = 1, lfoC = 0, lfoP = 0, lvl = 1, uni = 1, det = 0, glide = 0 } } } }

local hz = (sys.info() or {}).tick_hz or 250
local st = {}

local function rendered()
  synth.state(st)
  return st.rendered or 0
end

local function listed(id)
  for _, s in ipairs((audio.streams())) do
    if s.stream == id and s.name == "Survivor" then return s end
  end
end

local out, why = audio.open("Survivor", 8)
if not out then print("audiorestart: no sound: " .. tostring(why)) return end
local was = out.id
audio.set{ stream = was, gain = 77 }

synth.start(out.ring, out.rate)
synth.song(song)
synth.note_on(1, 45, 0.8)

local waited = 0
repeat sys.sleep(2) waited = waited + 2 until rendered() >= 8192 or waited > 2 * hz

local server
for _, p in ipairs(sys.processes() or {}) do
  if p.name == "audio" and not p.exited then server = p.id end
end

if not server then print("audiorestart: no audio server to end") return end

local ok, kwhy = sys.kill(server)
if not ok then print("audiorestart: could not end it: " .. tostring(kwhy)) return end

-- Back: listed again under its number, within five seconds.
local started = sys.ticks()
local counter_hz = math.max(1, (fs.read("/Devices/cpu") or {}).counter_hz or 1)
local back
waited = 0
repeat
  sys.sleep(hz // 10)
  waited = waited + hz // 10
  back = listed(was)
until back or waited > 5 * hz

if not back then
  local names = {}
  for _, s in ipairs((audio.streams())) do names[#names + 1] = s.name .. " " .. s.stream end
  print("audiorestart: lost; listed: " .. table.concat(names, ", "))
  synth.close()
  out:close()
  return
end

local ms = (sys.ticks() - started) * 1000 // counter_hz

-- And heard: the kit's thread renders on, so the ring is being taken.
local before = rendered()
waited = 0
repeat sys.sleep(2) waited = waited + 2 until rendered() >= before + 16384 or waited > 2 * hz
local after = rendered()
local peak = math.max(st.peak_l or 0, st.peak_r or 0)

synth.note_off(1, 45)
synth.close()
out:close()

local closed = listed(was) == nil

print(("audiorestart: back as %d, was %d, gain %d, after %d ms; rendered %d more, peak %.3f; closed %s")
      :format(back.stream, was, back.gain, ms, after - before, peak, tostring(closed)))
