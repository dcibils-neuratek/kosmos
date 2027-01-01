-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The audio server's graph, used on a note that plays: an equalizer in a
-- program's path, a limiter on the mix, wires made, removed and refused.
--
-- kosmos: needs audio
-- kosmos: folders none
--
-- An instrument for `docs/mediagraph.md` step G3, read by
-- `tools/run_mediagraph.py`. Each node's meter says what came out of it, so
-- the checks are on what the server did with the sound rather than on what
-- it said it would: the note goes through the equalizer and is metered
-- there; a high-pass far above it takes it away; its wire to the mix cut,
-- nothing comes out; a limiter on the mix holds it to its ceiling. And a
-- request in the old 96-byte shape is still answered, which every program
-- built before the graph sends.
--
-- The graph's messages are packed here by hand from `audioproto.h`; when
-- Mixer's Routing page comes (G6) they belong in `audio.lua`, once.
local audio = use("/Kosmos/Libraries/audio.lua")
local synth = use("/Kosmos/Kits/synth")

local OP_STREAMS, OP_NODES, OP_ADD, OP_SET, OP_REMOVE, OP_CONNECT, OP_DISCONNECT =
  4, 10, 11, 12, 14, 15, 16
local MIX, OUTPUT, STREAM = 1, 2, 0x80000000
local EQ, LIMITER = 16, 18

local BASE = "<I4I4i4i4i4i4i4c24c32I4I4I4"          -- the 96 bytes before the graph
local PARAMS_BYTES = 336                            -- struct audio_node_params

local function base(op)
  return string.pack(BASE, op, 0, -1, -101, -1, -1, -1, "", "", 0, 0, 0)
end

-- A graph request: the 96 bytes, then node, to, and the parameters.
local function ask(op, node, to, params)
  params = params or ""
  params = params .. string.rep("\0", PARAMS_BYTES - #params)
  local bytes = base(op) .. string.pack("<I4I4", node or 0, to or 0) .. params
  local reply, why = fs.raw("/Devices/audio", bytes, nil, "audio")
  if not reply then return nil, tostring(why) end
  return string.unpack("<I4", reply), reply
end

-- struct audio_node_params for an equalizer: kind, bypass, the preamp, ten
-- bands.
local function eq_params(bands, bypass)
  local s = string.pack("<I4I4d", EQ, bypass and 1 or 0, 0)
  for b = 1, 10 do
    local band = bands[b] or { 0, 1000, 0, 0.7071 }
    s = s .. string.pack("<I4I4ddd", band[1], 0, band[2], band[3], band[4])
  end
  return s
end

local function limiter_params(ceiling, release, look)
  return string.pack("<I4I4ddd", LIMITER, 0, ceiling, release, look)
end

-- The graph's nodes, each { id, kind, input, output, bypass, latency,
-- peak, rms } with the left side's levels in thousandths of a dB.
local function nodes()
  local all, first, total = {}, 0, 1
  while first < total do
    local err, r = ask(OP_NODES, first)
    if err ~= 0 then return nil, err end
    total = string.unpack("<I4", r, 961)
    local count = string.unpack("<I4", r, 965)
    if count == 0 then break end
    for i = 0, count - 1 do
      local id, kind, input, output, bypass, latency, peak, _, rms =
        string.unpack("<I4I4I4I4I4I4i4i4i4", r, 977 + i * 40)
      all[#all + 1] = { id = id, kind = kind, input = input, output = output,
                        bypass = bypass, latency = latency, peak = peak, rms = rms }
    end
    first = first + count
  end
  return all
end

local function node(id)
  for _, n in ipairs(nodes() or {}) do
    if n.id == id then return n end
  end
end

-- A stream's AUDIO_INEXACT_* bits, from a full-length STREAMS.
local function inexact(id)
  local err, r = ask(OP_STREAMS)
  if err ~= 0 then return -1 end
  local count = string.unpack("<I4", r, 53)
  for i = 0, count - 1 do
    local sid = string.unpack("<I4", r, 57 + i * 64)
    if sid == id then return (string.unpack("<I4", r, 57 + i * 64 + 36)) end
  end
  return -1
end

local hz = (sys.info() or {}).tick_hz or 250

local function wait(seconds)
  sys.sleep(math.max(1, math.floor(hz * seconds)))
end

-- A sine through the voice's low-pass (`ftype` 1; 0 is its high-pass,
-- which made the note mostly what lies above 4 kHz and left the two 9 kHz
-- high-passes below little to take away), so the note is 110 Hz.
local song = { bpm = 120, fx = { dRet = 0, rRet = 0 },
  tracks = { { type = "synth", vol = 0.8, params = {
    w1 = 4, w2 = 4, oct2 = 0, mix = 0, sub = 0, noise = 0, mono = 1,
    ftype = 1, cut = 4000, res = 0.2, env = 0, aA = 0.001, aD = 0.1, aS = 1, aR = 0.05,
    lfoR = 1, lfoC = 0, lfoP = 0, lvl = 1, uni = 1, det = 0, glide = 0 } } } }

local out, why = audio.open("Graph", 8)
if not out then print("mediagraph: no sound: " .. tostring(why)) return end
synth.start(out.ring, out.rate)
synth.song(song)
synth.note_on(1, 45, 0.8)
wait(0.5)

-- The old shape, answered: `audio.streams` sends 96 bytes.
local old = false
for _, s in ipairs((audio.streams())) do
  if s.name == "Graph" then old = true end
end

local plain_bits = inexact(out.id)

-- An equalizer, every band off, in the note's path.
local e1, r1 = ask(OP_ADD, 0, 0, eq_params({}))
local eq = e1 == 0 and string.unpack("<I4", r1, 957) or 0
local c1 = ask(OP_CONNECT, STREAM | out.id, eq)
local c2 = ask(OP_CONNECT, eq, MIX)
node(eq)                                        -- its meter started again
wait(0.5)
local through = node(eq) or { rms = -240000 }
local effect_bits = inexact(out.id)

-- Two high-passes far above the note: almost nothing is left.
ask(OP_SET, eq, 0, eq_params({ { 5, 9000, 0, 0.7071 }, { 5, 9000, 0, 0.7071 } }))
node(eq)
wait(0.5)
local cut = node(eq) or { rms = -240000 }

-- Its wire to the mix cut: nothing comes out of it, for nothing runs it.
local d1 = ask(OP_DISCONNECT, eq)
node(eq)
wait(0.5)
local unwired = node(eq) or { rms = 0 }

-- Taken out: the path closes behind it, and the stream is plain again.
ask(OP_CONNECT, eq, MIX)
local rm = ask(OP_REMOVE, eq)
wait(0.2)
local after_bits = inexact(out.id)

-- A limiter on the mix at -20 dB.
local e2, r2 = ask(OP_ADD, 0, 0, limiter_params(-20, 50, 1))
local lim = e2 == 0 and string.unpack("<I4", r2, 957) or 0
local c3 = ask(OP_CONNECT, MIX, lim)
local c4 = ask(OP_CONNECT, lim, OUTPUT)
node(lim)
wait(0.5)
local limited = node(lim) or { peak = 0, latency = 0 }

-- A loop, refused: the limiter's output back into the mix that feeds it.
local loop = ask(OP_CONNECT, lim, MIX)
ask(OP_REMOVE, lim)
local count = 0
for _, n in ipairs(nodes() or {}) do
  if n.kind >= EQ then count = count + 1 end
end

synth.note_off(1, 45)
synth.close()
out:close()

print(("mediagraph: old %s; plain bits %d; wired %d %d %d through rms %d bits %d; "
       .. "cut rms %d; unwired %d rms %d; removed %d bits %d; limiter %d %d %d peak %d "
       .. "latency %d; loop %d; effects left %d")
      :format(tostring(old), plain_bits, e1, c1, c2, through.rms, effect_bits,
              cut.rms, d1, unwired.rms, rm, after_bits, e2, c3, c4, limited.peak,
              limited.latency, loop, count))
