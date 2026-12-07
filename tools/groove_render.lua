-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A Groove demo rendered on this Mac, whole, by the Synth Kit's own engine:
-- what Groove's Export writes, without a machine to run it on.
--
--   build/host/test_synth tools/groove_render.lua chillout build/groove/chillout.f64
--   ffmpeg -f f64le -ar 44100 -ac 2 -i build/groove/chillout.f64 chillout.wav
--
-- Diego, 7 December 2026: "Let's make a nice chillout track in groove and a
-- more techno track in Groove and save them as demo tracks" - and the film's
-- music made in Groove rather than borrowed. Written to listen while the
-- songs were composed: the engine is the one Groove plays with, so what this
-- writes is what Groove sounds like.
--
-- The harness keeps a minute; a song is rendered a minute at a time, the
-- capture emptied between and each minute added to the file.

local name, out = arg and arg[1], arg and arg[2]

assert(name and out, "groove_render.lua DEMO OUT.f64")

local stub = {
  ["/Kosmos/Kits/synth"] = setmetatable({
    song = function(t, held) synth.song(t, held) end,
    state = function(t) return t or {} end,
  }, { __index = function() return function() return 1 end end }),
  ["/Kosmos/Libraries/ui.lua"] = { sized = function(_, px) return px end },
  ["/Kosmos/Libraries/clock.lua"] = { now = function() return nil end },
  ["/Kosmos/Libraries/midi.lua"] = { all = function() return {} end },
}

local loaded = {}

function use(path)
  if stub[path] then return stub[path] end
  if loaded[path] == nil then
    local file = path:match("^/Kosmos/Libraries/groove/([%w_]+%.lua)$")
    assert(file, "groove_render: nothing here answers " .. path)
    loaded[path] = dofile("user/lib/groove/" .. file)
  end
  return loaded[path]
end

local E = use("/Kosmos/Libraries/groove/engine.lua")
local Demos = use("/Kosmos/Libraries/groove/demos.lua")

assert(Demos[name], "no demo called " .. name)

local RATE = 44100
local song = Demos[name]()
E.song = song
local seconds = E.songSeconds()
local frames = math.floor((seconds + 4) * RATE)          -- and the tails

synth.reset()
synth.song(song)
synth.mode(true)
synth.play()

local done, first, loudest = 0, true, 0

while done < frames do
  local n = math.min(RATE * 30, frames - done)
  synth.clear()
  synth.render(n)
  loudest = math.max(loudest, synth.peak(0, n))
  synth.dump(out, not first)
  first, done = false, done + n
end

print(("groove_render: %s, %d bpm, %.1f s, peak %.3f -> %s")
      :format(name, song.bpm, frames / RATE, loudest, out))
