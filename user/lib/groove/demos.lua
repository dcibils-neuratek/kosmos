-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Groove's starter songs: techno and house as PulseMusic ships them
-- (`roadmap.md` 6zh), and Chillout and Warehouse, made for Kosmos (Diego,
-- 7 December 2026: "Let's make a nice chillout track in groove and a more
-- techno track in Groove and save them as demo tracks"), then Progressive and
-- Rock ("i would like to make 2 more / a progressive techno track / and rock
-- track"): eight tracks, eight scenes and a chain of sections,
-- written as patterns - `X` an accent, `x` a hit, `o` a ghost - and notes.
local E = use("/Kosmos/Libraries/groove/engine.lua")
local P = use("/Kosmos/Libraries/groove/presets.lua")
local M = {}

local VEL = { x = 0.8, X = 1.0, o = 0.42 }
local function drum(name, len, rows)
  local c = E.newClip("drum", len, name)
  for r, pat in pairs(rows) do
    for s = 1, len do
      local ch = pat:sub((s - 1) % #pat + 1, (s - 1) % #pat + 1)
      c.steps[r][s] = VEL[ch] or 0
    end
  end
  return c
end

local function synth(name, len, notes)
  local c = E.newClip("synth", len, name)
  for _, n in ipairs(notes) do
    c.notes[#c.notes + 1] = { step = n[1], pitch = n[2], len = n[3] or 1, vel = n[4] or 0.8 }
  end
  return c
end

local function chordNotes(out, step, chord, len, vel)
  for _, p in ipairs(chord) do out[#out + 1] = { step, p, len, vel } end
end

local function place(song, ti, clip, scenes)
  for _, sc in ipairs(scenes) do song.tracks[ti].clips[sc] = E.copy(clip) end
end

-- A lane moving one knob across a section of the chain, from one value to
-- another in the knob's own units, a value every step; `base` is where the
-- knob rests wherever no lane drives it.
local function sweep(song, entry, target, spec, from, to, base)
  song.autoBase = song.autoBase or {}
  song.autoBase[target] = song.autoBase[target] or P.toNorm(spec, base)
  local a, b, n = P.toNorm(spec, from), P.toNorm(spec, to), entry.bars * 16
  entry.auto = entry.auto or {}
  entry.auto[target] = {}
  for st = 1, n do entry.auto[target][st] = a + (b - a) * (st - 1) / math.max(1, n - 1) end
end

local function spec(key)
  for _, sp in ipairs(P.synthParams) do if sp.k == key then return sp end end
end

local function mix(t, vol, sendA, sendB, duck, pan)
  t.vol, t.sendA, t.sendB, t.duck, t.pan = vol, sendA or 0, sendB or 0, duck or 0, pan or 0
end

---------------------------------------------------------------- TECHNO
function M.techno()
  local s = E.newSong()
  s.bpm, s.swing = 132, 0
  local T = s.tracks
  T[1] = E.newTrack("Kick", "drum", 1, 1); T[2] = E.newTrack("Tops", "drum", 2, 1)
  T[3] = E.newTrack("Bass", "synth", 3, 1); T[4] = E.newTrack("Acid", "synth", 4, 3)
  T[5] = E.newTrack("Stab", "synth", 5, 8); T[6] = E.newTrack("Lead", "synth", 6, 10)
  T[7] = E.newTrack("Pad", "synth", 7, 14); T[8] = E.newTrack("Riser", "synth", 8, 16)
  mix(T[1], 0.7); mix(T[2], 0.6, 0, 0.08)
  mix(T[3], 0.72, 0, 0, 0.75); mix(T[4], 0.58, 0.28, 0.05, 0.3, -0.15)
  mix(T[5], 0.6, 0.5, 0.3, 0.4, 0.2); mix(T[6], 0.64, 0.45, 0.25, 0.3, 0.1)
  mix(T[7], 0.55, 0, 0.55, 0.65); mix(T[8], 0.5, 0.2, 0.45)
  s.fx.dTime, s.fx.dFb, s.fx.rSize = 2, 0.5, 0.82
  s.scenes = { "Intro", "Kick in", "Acid", "Break", "Peak", "Peak 2", "Outro", "Scene 8" }

  local kick = drum("4x4", 16, { [1] = "X...X...X...X..." })
  local kickClap = drum("4x4+Clap", 32, { [1] = "X...X...X...X...", [3] = "....x.......x..." })
  kickClap.steps[6][31], kickClap.steps[6][32] = 0.6, 0.8
  local topsLite = drum("Hats Lite", 16, { [4] = "o.o.o.o.o.o.o.oo", [5] = "..x...x...x...x." })
  local tops = drum("Tops", 16, { [4] = "xo.oxo.oxo.oxo.o", [5] = "..x...x...x...x.", [7] = "...x..x.....x...",
    [8] = ".....o.....x..o." })

  local bn = {}
  for bar = 0, 1 do
    for b = 0, 3 do
      local p = 33
      if bar == 1 and b == 3 then p = 36 end
      local o = bar * 16 + b * 4
      bn[#bn + 1] = { o + 1, p, 1, 0.65 }; bn[#bn + 1] = { o + 2, p, 1, 0.9 }; bn[#bn + 1] = { o + 3, p, 1, 0.75 }
    end
  end
  local bass = synth("Rumble", 32, bn)

  local acid = synth("Acid A", 16, { { 0, 45, 1, 1 }, { 2, 45, 1, 0.6 }, { 3, 57, 1, 0.7 }, { 5, 45, 1, 0.6 },
    { 6, 48, 2, 0.8 }, { 7, 50, 1, 0.8 }, { 8, 45, 1, 1 }, { 10, 52, 1, 0.7 }, { 11, 45, 1, 0.6 },
    { 13, 55, 2, 1 }, { 14, 57, 1, 0.9 }, { 15, 43, 1, 0.6 } })

  local sn = {}
  chordNotes(sn, 3, { 57, 60, 64 }, 1, 0.9); chordNotes(sn, 10, { 57, 60, 64 }, 1, 0.75)
  chordNotes(sn, 19, { 57, 60, 64 }, 1, 0.9); chordNotes(sn, 26, { 57, 60, 65 }, 1, 0.8)
  local stab = synth("Stab Am", 32, sn)

  local ln = {}
  local seq = { 69, 76, 72, 76, 69, 79, 76, 72 }
  for i, p in ipairs(seq) do ln[#ln + 1] = { (i - 1) * 2, p, 1, i % 2 == 1 and 0.9 or 0.65 } end
  local lead = synth("Arp", 16, ln)

  local pn = {}
  chordNotes(pn, 0, { 45, 52, 57, 60 }, 32, 0.7); chordNotes(pn, 32, { 41, 48, 53, 57 }, 32, 0.7)
  local pad = synth("Am - F", 64, pn)
  local riser = synth("Riser", 64, { { 0, 60, 64, 0.9 } })

  place(s, 1, kick, { 2, 3 }); place(s, 1, kickClap, { 5, 6, 7 })
  place(s, 2, topsLite, { 1, 2 }); place(s, 2, tops, { 3, 5, 6, 7 })
  place(s, 3, bass, { 2, 3, 5, 6 })
  place(s, 4, acid, { 3, 4, 5, 6 })
  place(s, 5, stab, { 4, 5, 6, 7 })
  place(s, 6, lead, { 5, 6 })
  place(s, 7, pad, { 1, 4, 6 })
  place(s, 8, riser, { 4 })
  s.chain = { { scene = 1, bars = 8 }, { scene = 2, bars = 8 }, { scene = 3, bars = 16 }, { scene = 4, bars = 8 },
    { scene = 5, bars = 16 }, { scene = 6, bars = 16 }, { scene = 7, bars = 8 } }
  return s
end

---------------------------------------------------------------- HOUSE
function M.house()
  local s = E.newSong()
  s.bpm, s.swing = 124, 0.16
  local T = s.tracks
  T[1] = E.newTrack("Kick", "drum", 1, 3); T[2] = E.newTrack("Tops", "drum", 2, 3)
  T[3] = E.newTrack("Bass", "synth", 3, 6); T[4] = E.newTrack("Keys", "synth", 4, 9)
  T[5] = E.newTrack("Pad", "synth", 5, 13); T[6] = E.newTrack("Lead", "synth", 6, 10)
  T[7] = E.newTrack("Arp", "synth", 7, 12); T[8] = E.newTrack("Riser", "synth", 8, 16)
  mix(T[1], 0.7); mix(T[2], 0.6, 0, 0.1)
  mix(T[3], 0.7, 0, 0, 0.7); mix(T[4], 0.62, 0.22, 0.3, 0.35, -0.1)
  mix(T[5], 0.5, 0, 0.5, 0.6); mix(T[6], 0.66, 0.4, 0.3, 0.2, 0.15)
  mix(T[7], 0.55, 0.45, 0.3, 0.3, -0.3); mix(T[8], 0.45, 0.2, 0.45)
  s.fx.dTime, s.fx.dFb, s.fx.rSize = 2, 0.42, 0.7
  s.scenes = { "Intro", "Groove", "Keys", "Break", "Drop", "Full", "Outro", "Scene 8" }

  local kick = drum("4 Floor", 16, { [1] = "X...X...X...X..." })
  local kickClap = drum("Kick+Clap", 16, { [1] = "X...X...X...X...", [3] = "....X.......X..." })
  local tops = drum("Shuffle", 16, { [4] = "x..ox..ox..ox..o", [5] = "..x...x...x...x.", [8] = "...o......o..o.." })
  local topsLite = drum("Offbeat", 16, { [5] = "..x...x...x...x." })

  local chords = { { 57, 60, 64, 67 }, { 57, 60, 64, 67 }, { 53, 57, 60, 64 }, { 55, 59, 62, 64 } }
  local roots = { 45, 45, 41, 43 }
  local kn, bn, pn, an = {}, {}, {}, {}
  for bar = 0, 3 do
    local o = bar * 16
    for _, st in ipairs({ 0, 3, 6, 10, 13 }) do chordNotes(kn, o + st, chords[bar + 1], 2, st == 0 and 0.95 or 0.75) end
    for _, st in ipairs({ 2, 6, 10, 14 }) do bn[#bn + 1] = { o + st, roots[bar + 1], 2, 0.9 } end
    bn[#bn + 1] = { o + 13, roots[bar + 1] + 12, 1, 0.6 }
    chordNotes(pn, o, chords[bar + 1], 16, 0.7)
    for st = 0, 15 do
      local c = chords[bar + 1]
      an[#an + 1] = { o + st, c[(st * 3) % 4 + 1] + 12, 1, st % 4 == 0 and 0.85 or 0.55 }
    end
  end
  local keys, bass, pad, arp = synth("Am7 F G", 64, kn), synth("Organ Bass", 64, bn), synth("Pad", 64, pn), synth("Arp", 64, an)
  local lead = synth("Melody", 64, { { 0, 76, 2 }, { 3, 74, 1 }, { 6, 72, 2 }, { 10, 69, 3 }, { 18, 72, 1 }, { 20, 74, 2 },
    { 24, 76, 4 }, { 32, 77, 2 }, { 35, 76, 1 }, { 38, 72, 2 }, { 42, 69, 3 }, { 50, 71, 1 }, { 52, 74, 2 }, { 56, 79, 2 }, { 60, 76, 4 } })
  local riser = synth("Riser", 64, { { 0, 60, 64, 0.9 } })

  place(s, 1, kick, { 1, 2 }); place(s, 1, kickClap, { 3, 5, 6, 7 })
  place(s, 2, topsLite, { 1 }); place(s, 2, tops, { 2, 3, 5, 6, 7 })
  place(s, 3, bass, { 2, 3, 5, 6, 7 })
  place(s, 4, keys, { 3, 4, 5, 6 })
  place(s, 5, pad, { 4, 6 })
  place(s, 6, lead, { 5, 6 })
  place(s, 7, arp, { 4, 6 })
  place(s, 8, riser, { 4 })
  s.chain = { { scene = 1, bars = 8 }, { scene = 2, bars = 8 }, { scene = 3, bars = 16 }, { scene = 4, bars = 8 },
    { scene = 5, bars = 16 }, { scene = 6, bars = 16 }, { scene = 7, bars = 8 } }
  return s
end


---------------------------------------------------------------- CHILLOUT
-- Slow and warm: 88 beats a minute with a little swing, four chords that
-- never resolve - Fmaj7, Em7, Dm7, Cmaj7 - a sub bass under them, soft keys
-- on the offbeats, a plucked arpeggio through the delay and a melody that
-- comes in late. The film on the website is set to it.
function M.chillout()
  local s = E.newSong()
  s.bpm, s.swing = 88, 0.12
  local T = s.tracks
  T[1] = E.newTrack("Kick", "drum", 1, 2); T[2] = E.newTrack("Tops", "drum", 2, 2)
  T[3] = E.newTrack("Sub", "synth", 3, 2); T[4] = E.newTrack("Keys", "synth", 4, 9)
  T[5] = E.newTrack("Pad", "synth", 5, 13); T[6] = E.newTrack("Melody", "synth", 6, 12)
  T[7] = E.newTrack("Arp", "synth", 7, 10); T[8] = E.newTrack("Strings", "synth", 8, 15)
  mix(T[1], 0.62); mix(T[2], 0.42, 0.1, 0.25, 0, 0.15)
  mix(T[3], 0.7, 0, 0, 0.35); mix(T[4], 0.5, 0.3, 0.45, 0.2, -0.2)
  mix(T[5], 0.55, 0, 0.6, 0.25); mix(T[6], 0.5, 0.45, 0.5, 0.1, 0.1)
  mix(T[7], 0.42, 0.6, 0.4, 0.15, 0.3); mix(T[8], 0.4, 0.1, 0.7, 0.1, -0.1)
  s.fx.dTime, s.fx.dFb, s.fx.dDamp, s.fx.rSize, s.fx.rDamp = 2, 0.55, 0.55, 0.9, 0.5
  s.scenes = { "Intro", "Groove", "Melody", "Break", "Full", "Outro", "Scene 7", "Scene 8" }

  local kick = drum("Laid back", 16, { [1] = "X.......x.X.....", [7] = "....o.......o..." })
  local kickSnare = drum("Laid back+Snare", 32, { [1] = "X.......x.X.....X.......x...x...",
    [2] = "....x.......x.......x.......x..o", [7] = "........o..........o...o........" })
  local tops = drum("Brushes", 16, { [4] = "o.x.o.x.o.x.o.xo", [8] = "..o...o...o..o.o" })
  local topsLite = drum("Shaker", 16, { [8] = "o.o.o.o.o.o.o.oo" })

  local chords = { { 53, 57, 60, 64 }, { 52, 55, 59, 62 }, { 50, 53, 57, 60 }, { 48, 52, 55, 59 } }
  local roots = { 41, 40, 38, 36 }
  local kn, bn, pn, an, stn = {}, {}, {}, {}, {}
  for bar = 0, 3 do
    local o, c, r = bar * 16, chords[bar + 1], roots[bar + 1]
    bn[#bn + 1] = { o, r, 6, 0.9 }; bn[#bn + 1] = { o + 10, r, 4, 0.7 }
    if bar == 3 then bn[#bn + 1] = { o + 14, r + 2, 2, 0.6 } end
    for _, st in ipairs({ 2, 6, 10, 14 }) do chordNotes(kn, o + st, c, 2, st == 2 and 0.6 or 0.45) end
    chordNotes(pn, o, c, 16, 0.6)
    chordNotes(stn, o, { c[2] + 12, c[4] + 12 }, 16, 0.5)
    local up = { c[1] + 12, c[2] + 12, c[3] + 12, c[4] + 12, c[3] + 12, c[2] + 12 }
    for i = 0, 7 do an[#an + 1] = { o + i * 2, up[i % #up + 1], 1, i % 4 == 0 and 0.75 or 0.5 } end
  end
  local sub, keys, pad = synth("Roots", 64, bn), synth("Offbeats", 64, kn), synth("Fmaj7 Em7 Dm7 Cmaj7", 64, pn)
  local arp, strings = synth("Rising", 64, an), synth("High", 64, stn)
  local melody = synth("Theme", 64, { { 0, 76, 3, 0.7 }, { 4, 74, 2, 0.6 }, { 6, 72, 4, 0.65 }, { 12, 69, 4, 0.55 },
    { 16, 71, 3, 0.7 }, { 20, 72, 2, 0.6 }, { 22, 74, 6, 0.65 }, { 32, 74, 3, 0.7 }, { 36, 72, 2, 0.6 },
    { 38, 69, 4, 0.65 }, { 44, 67, 4, 0.55 }, { 48, 64, 3, 0.6 }, { 52, 67, 2, 0.6 }, { 54, 71, 8, 0.65 } })

  place(s, 1, kick, { 2, 3 }); place(s, 1, kickSnare, { 5 })
  place(s, 2, topsLite, { 1, 6 }); place(s, 2, tops, { 2, 3, 5 })
  place(s, 3, sub, { 2, 3, 5 })
  place(s, 4, keys, { 2, 3, 4, 5, 6 })
  place(s, 5, pad, { 1, 2, 3, 4, 5, 6 })
  place(s, 6, melody, { 3, 5 })
  place(s, 7, arp, { 1, 4, 5 })
  place(s, 8, strings, { 4, 5 })
  s.chain = { { scene = 1, bars = 8 }, { scene = 2, bars = 8 }, { scene = 3, bars = 16 }, { scene = 4, bars = 8 },
    { scene = 5, bars = 16 }, { scene = 6, bars = 8 } }
  return s
end

---------------------------------------------------------------- WAREHOUSE
-- Harder than the techno demo: 136 beats a minute in C minor, the
-- industrial kit's kick, sixteenths on the hats and a rim against them, a
-- rolling bass between the kicks, an acid line that climbs, dub stabs in
-- the delay, a Reese under the drop, and a dark pad for the break.
function M.warehouse()
  local s = E.newSong()
  s.bpm, s.swing = 136, 0
  local T = s.tracks
  T[1] = E.newTrack("Kick", "drum", 1, 4); T[2] = E.newTrack("Tops", "drum", 2, 1)
  T[3] = E.newTrack("Bass", "synth", 3, 1); T[4] = E.newTrack("Acid", "synth", 4, 3)
  T[5] = E.newTrack("Stab", "synth", 5, 8); T[6] = E.newTrack("Reese", "synth", 6, 5)
  T[7] = E.newTrack("Pad", "synth", 7, 14); T[8] = E.newTrack("Riser", "synth", 8, 16)
  mix(T[1], 0.75); mix(T[2], 0.58, 0, 0.06)
  mix(T[3], 0.7, 0, 0, 0.8); mix(T[4], 0.56, 0.3, 0.05, 0.35, 0.15)
  mix(T[5], 0.5, 0.65, 0.35, 0.45, -0.2); mix(T[6], 0.5, 0, 0.1, 0.6)
  mix(T[7], 0.5, 0, 0.6, 0.6); mix(T[8], 0.5, 0.2, 0.5)
  s.fx.dTime, s.fx.dFb, s.fx.rSize = 2, 0.58, 0.78
  s.scenes = { "Intro", "Build", "Acid", "Break", "Drop", "Peak", "Outro", "Scene 8" }

  local kick = drum("Pound", 16, { [1] = "X...X...X...X..." })
  local kickClap = drum("Pound+Clap", 16, { [1] = "X...X...X...X...", [3] = "....X.......X..." })
  local topsLite = drum("Hats", 16, { [4] = "x.x.x.x.x.x.x.x.", [5] = "..o...o...o...o." })
  local tops = drum("Machine", 16, { [4] = "xoxoXoxoxoxoXoxo", [5] = "..X...X...X...X.", [7] = "x..x..x...x..x..",
    [8] = ".....x....x..x.." })

  local bn = {}
  for bar = 0, 3 do
    local root = (bar == 3) and 39 or 36
    for b = 0, 3 do
      local o = bar * 16 + b * 4
      bn[#bn + 1] = { o + 1, root, 1, 0.7 }; bn[#bn + 1] = { o + 2, root, 1, 0.95 }; bn[#bn + 1] = { o + 3, root + 12, 1, 0.6 }
    end
  end
  local bass = synth("Rolling", 64, bn)

  local acid = synth("Climb", 32, { { 0, 48, 1, 1 }, { 2, 48, 1, 0.6 }, { 3, 60, 1, 0.8 }, { 4, 51, 2, 0.7 },
    { 6, 48, 1, 0.9 }, { 7, 55, 1, 0.7 }, { 8, 48, 1, 1 }, { 10, 58, 2, 0.8 }, { 11, 60, 1, 0.7 },
    { 13, 51, 1, 0.6 }, { 14, 53, 2, 0.9 }, { 16, 48, 1, 1 }, { 18, 63, 1, 0.8 }, { 19, 60, 1, 0.6 },
    { 20, 55, 2, 0.9 }, { 22, 48, 1, 0.7 }, { 24, 51, 1, 1 }, { 25, 53, 1, 0.7 }, { 26, 55, 2, 0.9 },
    { 28, 58, 1, 0.8 }, { 29, 60, 1, 0.7 }, { 30, 63, 2, 1 } })

  local sn = {}
  for bar = 0, 3 do
    local o = bar * 16
    local chord = (bar == 2) and { 56, 60, 63 } or ((bar == 3) and { 58, 62, 65 } or { 60, 63, 67 })
    chordNotes(sn, o + 3, chord, 1, 0.9); chordNotes(sn, o + 10, chord, 1, 0.7)
  end
  local stab = synth("Dub Cm", 64, sn)

  local reese = synth("Low", 64, { { 0, 36, 14, 0.9 }, { 16, 36, 14, 0.85 }, { 32, 32, 14, 0.9 }, { 48, 34, 14, 0.9 } })
  local pn = {}
  chordNotes(pn, 0, { 48, 51, 55, 60 }, 32, 0.7); chordNotes(pn, 32, { 44, 48, 51, 56 }, 16, 0.7)
  chordNotes(pn, 48, { 46, 50, 53, 58 }, 16, 0.7)
  local pad = synth("Cm Ab Bb", 64, pn)
  local riser = synth("Riser", 64, { { 0, 60, 64, 0.9 } })

  place(s, 1, kick, { 1, 2, 3, 7 }); place(s, 1, kickClap, { 5, 6 })
  place(s, 2, topsLite, { 1, 2, 7 }); place(s, 2, tops, { 3, 5, 6 })
  place(s, 3, bass, { 2, 3, 5, 6 })
  place(s, 4, acid, { 3, 4, 6 })
  place(s, 5, stab, { 4, 5, 6 })
  place(s, 6, reese, { 5, 6 })
  place(s, 7, pad, { 4, 6 })
  place(s, 8, riser, { 4 })
  s.chain = { { scene = 1, bars = 8 }, { scene = 2, bars = 8 }, { scene = 3, bars = 16 }, { scene = 4, bars = 8 },
    { scene = 5, bars = 16 }, { scene = 6, bars = 16 }, { scene = 7, bars = 8 } }
  return s
end


---------------------------------------------------------------- PROGRESSIVE
-- Progressive techno: 124 beats a minute in D minor, Dm - Bb - F - C, a bar
-- each. Nothing arrives all at once: a plucked arpeggio three notes long
-- runs against the four-beat bar, and its filter opens over the Groove and
-- the Build on lanes; the Break drops the kick for the pad, strings and a
-- riser, and the Peak brings a supersaw melody over everything.
function M.progressive()
  local s = E.newSong()
  s.bpm, s.swing = 124, 0.05
  local T = s.tracks
  T[1] = E.newTrack("Kick", "drum", 1, 1); T[2] = E.newTrack("Tops", "drum", 2, 1)
  T[3] = E.newTrack("Bass", "synth", 3, 1); T[4] = E.newTrack("Arp", "synth", 4, 10)
  T[5] = E.newTrack("Pad", "synth", 5, 13); T[6] = E.newTrack("Lead", "synth", 6, 11)
  T[7] = E.newTrack("Strings", "synth", 7, 15); T[8] = E.newTrack("Riser", "synth", 8, 16)
  T[4].params.aR, T[4].params.res, T[4].params.env = 0.25, 0.45, 0.25
  mix(T[1], 0.72); mix(T[2], 0.5, 0, 0.12, 0, 0.1)
  mix(T[3], 0.66, 0, 0, 0.7); mix(T[4], 0.5, 0.55, 0.3, 0.35, -0.25)
  mix(T[5], 0.5, 0, 0.6, 0.55); mix(T[6], 0.5, 0.4, 0.45, 0.3, 0.1)
  mix(T[7], 0.42, 0.1, 0.7, 0.2, 0.2); mix(T[8], 0.5, 0.2, 0.5)
  s.fx.dTime, s.fx.dFb, s.fx.rSize = 2, 0.6, 0.85
  s.scenes = { "Intro", "Groove", "Build", "Break", "Peak", "Outro", "Scene 7", "Scene 8" }

  local kick = drum("4x4", 16, { [1] = "X...X...X...X..." })
  local kickClap = drum("4x4+Clap", 16, { [1] = "X...X...X...X...", [3] = "....x.......x..." })
  local topsLite = drum("Hats", 16, { [4] = "o.o.o.o.o.o.o.o.", [5] = "..x...x...x...x." })
  local tops = drum("Rolling", 16, { [4] = "xoxoxoxoxoxoxoxo", [5] = "..x...x...x...x.", [7] = "...x..x.....x...",
    [8] = ".x....x...x..x.." })

  local chords = { { 50, 53, 57, 62 }, { 50, 53, 58, 62 }, { 48, 53, 57, 60 }, { 48, 52, 55, 60 } }
  local roots = { 38, 34, 41, 36 }
  local bn, an, pn, stn = {}, {}, {}, {}
  for bar = 0, 3 do
    local o, c, r = bar * 16, chords[bar + 1], roots[bar + 1]
    for b = 0, 3 do
      bn[#bn + 1] = { o + b * 4 + 2, r, 1, 0.95 }; bn[#bn + 1] = { o + b * 4 + 3, r, 1, 0.6 }
    end
    local three = { c[1] + 12, c[3] + 12, c[4] + 12 }
    for st = 0, 15 do
      local i = (bar * 16 + st) % 3 + 1
      an[#an + 1] = { o + st, three[i], 1, i == 1 and 0.85 or 0.55 }
    end
    chordNotes(pn, o, c, 16, 0.6)
    chordNotes(stn, o, { c[2] + 12, c[4] + 12 }, 16, 0.5)
  end
  local bass, arp = synth("Offbeat", 64, bn), synth("Three against four", 64, an)
  local pad, strings = synth("Dm Bb F C", 64, pn), synth("High", 64, stn)
  local lead = synth("Theme", 64, { { 0, 69, 6, 0.8 }, { 6, 72, 2, 0.7 }, { 8, 74, 8, 0.85 },
    { 16, 74, 4, 0.8 }, { 20, 72, 4, 0.7 }, { 24, 70, 8, 0.8 }, { 32, 69, 6, 0.8 }, { 38, 72, 2, 0.7 },
    { 40, 77, 8, 0.9 }, { 48, 76, 8, 0.85 }, { 56, 72, 4, 0.7 }, { 60, 74, 4, 0.75 } })
  local riser = synth("Riser", 64, { { 0, 60, 64, 0.9 } })

  place(s, 1, kick, { 1, 2, 6 }); place(s, 1, kickClap, { 3, 5 })
  place(s, 2, topsLite, { 1, 4 }); place(s, 2, tops, { 2, 3, 5, 6 })
  place(s, 3, bass, { 1, 2, 3, 5, 6 })
  place(s, 4, arp, { 2, 3, 4, 5, 6 })
  place(s, 5, pad, { 3, 4, 5 })
  place(s, 6, lead, { 5 })
  place(s, 7, strings, { 4, 5 })
  place(s, 8, riser, { 4 })
  s.chain = { { scene = 1, bars = 16 }, { scene = 2, bars = 16 }, { scene = 3, bars = 16 }, { scene = 4, bars = 16 },
    { scene = 5, bars = 32 }, { scene = 6, bars = 16 } }

  -- The arpeggio's filter: shut at first, open through the Build, wide in
  -- the Peak, and shut again as the Outro ends.
  local cut, ch = spec("cut"), s.chain
  sweep(s, ch[2], "t4.p.cut", cut, 220, 900, 900)
  sweep(s, ch[3], "t4.p.cut", cut, 900, 5500, 900)
  sweep(s, ch[4], "t4.p.cut", cut, 2200, 2200, 900)
  sweep(s, ch[5], "t4.p.cut", cut, 5500, 5500, 900)
  sweep(s, ch[6], "t4.p.cut", cut, 5500, 220, 900)
  sweep(s, ch[3], "t5.p.cut", cut, 350, 1400, 900)
  return s
end

---------------------------------------------------------------- ROCK
-- Rock on a drum machine: 120 beats a minute in E minor, two guitars made
-- of a saw and a square driven hard and panned apart, chugging eighths in
-- the verse and held chords in the chorus, a bass on the roots, an organ
-- under the chorus, a clean arpeggio for the intro and a solo on the
-- pentatonic scale. The 909 kit is tuned down and made longer to sound
-- like a kit in a room.
local function guitar(t, det)
  local p = t.params
  p.w1, p.w2, p.oct2, p.det, p.mix, p.uni, p.sub, p.noise, p.mono = 1, 2, 0, det, 0.45, 1, 0, 0, 1
  p.ftype, p.cut, p.res, p.env, p.fA, p.fD, p.fS = 1, 2600, 0.15, 0.25, 0.001, 0.3, 0.6
  p.drive, p.glide, p.aA, p.aD, p.aS, p.aR = 1, 0, 0.003, 0.5, 0.75, 0.12
  p.lfoC, p.lfoP, p.lvl = 0, 0, 0.26
end

function M.rock()
  local s = E.newSong()
  s.bpm, s.swing = 120, 0
  local T = s.tracks
  T[1] = E.newTrack("Drums", "drum", 1, 1); T[2] = E.newTrack("Cymbals", "drum", 2, 1)
  T[3] = E.newTrack("Bass", "synth", 3, 7); T[4] = E.newTrack("Guitar L", "synth", 4, 17)
  T[5] = E.newTrack("Guitar R", "synth", 5, 17); T[6] = E.newTrack("Solo", "synth", 6, 12)
  T[7] = E.newTrack("Organ", "synth", 7, 6); T[8] = E.newTrack("Clean", "synth", 8, 10)
  guitar(T[4], 8); guitar(T[5], 14)
  local solo = T[6].params
  solo.w1, solo.w2, solo.drive, solo.cut, solo.res, solo.mono, solo.glide = 1, 2, 0.9, 3200, 0.25, 2, 0.04
  solo.aS, solo.lfoR, solo.lfoP, solo.lvl = 0.9, 5.5, 0.06, 0.28
  local organ = T[7].params
  organ.aD, organ.aS, organ.aR, organ.drive, organ.lvl = 1, 0.9, 0.2, 0.5, 0.5
  local d = T[1].rows
  d[1].decay, d[1].tone = 1.6, 0.4
  d[2].decay, d[2].tune, d[2].level, d[2].tone = 1.8, -2, 1.2, 0.4
  d[6].decay, d[6].tune = 1.6, -5
  local c = T[2].rows
  c[5].decay, c[5].tune, c[4].decay = 3, -3, 1.6
  mix(T[1], 0.75, 0, 0.12); mix(T[2], 0.42, 0, 0.2, 0, 0.2)
  mix(T[3], 0.7, 0, 0, 0.2); mix(T[4], 0.5, 0, 0.12, 0, -0.65)
  mix(T[5], 0.5, 0, 0.12, 0, 0.65); mix(T[6], 0.55, 0.35, 0.3, 0, 0.05)
  mix(T[7], 0.4, 0, 0.35, 0, -0.2); mix(T[8], 0.45, 0.4, 0.35, 0, 0.3)
  s.fx.dTime, s.fx.dFb, s.fx.rSize = 2, 0.35, 0.6
  s.scenes = { "Intro", "Verse", "Chorus", "Solo", "Outro", "Scene 6", "Scene 7", "Scene 8" }

  local verseDrums = drum("Verse", 64, {
    [1] = "X.....x.X.....x.X.....x.X.....x.X.....x.X.....x.X.....x.X.......",
    [2] = "....X.......X.......X.......X.......X.......X.......X.....xxXxXX",
    [4] = "x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.........",
    [6] = "........................................................X.x....." })
  local chorusDrums = drum("Chorus", 64, {
    [1] = "X.x...x.X.x...x.X.x...x.X.x...x.X.x...x.X.x...x.X.x...x.X.x.....",
    [2] = "....X.......X.......X.......X.......X.......X.......X.......XxXX",
    [6] = "........................................................X.XxX..." })
  local crash = drum("Crash", 64, { [5] = "X...............................X..............................." })
  local ride = drum("Ride", 64, { [4] = "x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.",
    [5] = "X...............................X..............................." })
  local swell = drum("Swell", 64, { [5] = "X..............................................................." })

  -- Power chords, root, fifth and octave; the bass on the root.
  local P5 = { E = { 52, 59, 64 }, C = { 48, 55, 60 }, G = { 55, 62, 67 }, D = { 50, 57, 62 } }
  local ROOT = { E = 40, C = 36, G = 43, D = 38 }
  local verse, chorus = { "E", "E", "C", "D" }, { "C", "G", "D", "E" }

  local chug, held, vb, cb, org, cl = {}, {}, {}, {}, {}, {}
  for bar = 0, 3 do
    local o, v, ch = bar * 16, verse[bar + 1], chorus[bar + 1]
    for e = 0, 7 do chordNotes(chug, o + e * 2, P5[v], 1, (e % 4 == 0) and 1 or 0.75) end
    chordNotes(held, o, P5[ch], 7, 1); chordNotes(held, o + 8, P5[ch], 3, 0.8); chordNotes(held, o + 11, P5[ch], 5, 0.9)
    for e = 0, 7 do vb[#vb + 1] = { o + e * 2, ROOT[v], 1, (e % 4 == 0) and 1 or 0.8 } end
    for e = 0, 7 do cb[#cb + 1] = { o + e * 2, ROOT[ch], 2, (e % 2 == 0) and 1 or 0.8 } end
    local triad = { C = { 60, 64, 67 }, G = { 59, 62, 67 }, D = { 57, 62, 66 }, E = { 59, 64, 67 } }
    chordNotes(org, o, triad[ch], 16, 0.7)
    local up = { triad[ch][1] + 12, triad[ch][2] + 12, triad[ch][3] + 12, triad[ch][2] + 12 }
    for e = 0, 7 do cl[#cl + 1] = { o + e * 2, up[e % 4 + 1], 2, e == 0 and 0.85 or 0.6 } end
  end
  local chugClip, heldClip = synth("Chug E E C D", 64, chug), synth("Chorus C G D E", 64, held)
  local verseBass, chorusBass = synth("Verse roots", 64, vb), synth("Chorus roots", 64, cb)
  local organClip, clean = synth("Organ", 64, org), synth("Clean C G D E", 64, cl)
  local soloClip = synth("Solo", 64, { { 0, 76, 3, 0.9 }, { 3, 74, 1, 0.7 }, { 4, 71, 2, 0.8 }, { 6, 69, 2, 0.75 },
    { 8, 67, 4, 0.8 }, { 12, 69, 2, 0.75 }, { 14, 71, 2, 0.8 }, { 16, 74, 6, 0.9 }, { 22, 71, 2, 0.75 },
    { 24, 74, 2, 0.8 }, { 26, 76, 2, 0.85 }, { 28, 79, 4, 1 }, { 32, 78, 3, 0.9 }, { 35, 76, 1, 0.7 },
    { 36, 74, 4, 0.85 }, { 40, 71, 2, 0.75 }, { 42, 69, 2, 0.75 }, { 44, 71, 4, 0.8 }, { 48, 64, 2, 0.8 },
    { 50, 67, 2, 0.8 }, { 52, 69, 2, 0.85 }, { 54, 71, 2, 0.85 }, { 56, 74, 2, 0.9 }, { 58, 76, 6, 1 } })

  place(s, 1, verseDrums, { 2 }); place(s, 1, chorusDrums, { 3, 4 })
  place(s, 2, swell, { 1, 5 }); place(s, 2, crash, { 3 }); place(s, 2, ride, { 4 })
  place(s, 3, verseBass, { 2 }); place(s, 3, chorusBass, { 3, 4, 5 })
  place(s, 4, chugClip, { 2 }); place(s, 4, heldClip, { 3, 4, 5 })
  place(s, 5, chugClip, { 2 }); place(s, 5, heldClip, { 3, 4 })
  place(s, 6, soloClip, { 4 })
  place(s, 7, organClip, { 1, 3, 4, 5 })
  place(s, 8, clean, { 1, 5 })
  s.chain = { { scene = 1, bars = 4 }, { scene = 2, bars = 8 }, { scene = 3, bars = 8 }, { scene = 2, bars = 8 },
    { scene = 3, bars = 8 }, { scene = 4, bars = 8 }, { scene = 3, bars = 8 }, { scene = 5, bars = 4 } }
  return s
end

return M
