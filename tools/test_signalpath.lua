-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- signalpath.lua's stages and verdict, for each thing that changes a sound.
--
--   build/host/lua tools/test_signalpath.lua

local signalpath = dofile("user/lib/signalpath.lua")
local passed, failed = 0, 0

local function check(ok, what)
  if ok then passed = passed + 1 else failed = failed + 1 print("  " .. what) end
end

local FLAC = { format = "FLAC", lossless = true, rate = 96000, bits = 24 }
local MP3 = { format = "MP3", rate = 44100, bitrate = 320000 }
local M60 = { name = "M60", kind = "usb", rate = 96000, bits = 24, offers = { rates = { 48000, 96000 } } }

-- A song's path with `change` laid over one that nothing changes.
local function path(change, stream)
  local o = { path = "/Home/Music/Night Ferry.flac", source = FLAC, device = M60, master = 256,
              stream = { gain = 256, balance = 0, muted = false, bits = 24, exact = true, why = "" } }

  for k, v in pairs(change or {}) do o[k] = v end
  for k, v in pairs(stream or {}) do o.stream[k] = v end

  local stages, verdict, exact = signalpath.of(o)
  local by_title, changed = {}, {}

  for _, s in ipairs(stages) do
    by_title[s.title] = s
    if s.changed then changed[#changed + 1] = s.title end
  end

  return by_title, table.concat(changed, ","), verdict, exact, #stages
end

local s, changed, verdict, exact, count = path()
check(exact and changed == "" and count == 4, "an untouched FLAC is not exact")
check(verdict:find("^Bit%-perfect"), "an untouched FLAC: " .. verdict)
check(s["The file"].detail == "Night Ferry.flac in /Home/Music", "the file: " .. s["The file"].detail)
check(s["The file"].format == "FLAC 96 kHz / 24-bit", "its format: " .. s["The file"].format)
check(s["The speaker"].detail == "M60 over USB", "the speaker: " .. s["The speaker"].detail)

s, changed, verdict, exact = path({ source = MP3 })
check(exact and changed == "" and not verdict:find("perfect"), "an MP3 was called perfect: " .. verdict)
check(s["The file"].format == "MP3 320 kbps", "an MP3's format: " .. s["The file"].format)

s, changed, verdict, exact = path({}, { gain = 128, exact = false, why = "volume" })
check(not exact and changed == "Volume" and s.Volume.detail == "Music at 50%", "the volume: " .. s.Volume.detail)
check(verdict:find("What changes it: the volume. Set the volume to full", 1, true), "its verdict: " .. verdict)

s, changed = path({ master = 64 }, { exact = false, why = "volume" })
check(s.Volume.detail == "the system at 25%", "the system's volume: " .. s.Volume.detail)

s, changed = path({ master_muted = true }, { exact = false, why = "volume" })
check(s.Volume.detail == "muted", "muted: " .. s.Volume.detail)

s, changed, verdict = path({ others = { "beep" }, equaliser = "Bass" },
                           { exact = false, why = "rate, mixed, narrowed, effects" })
check(changed == "Equaliser,Mixed,Converted,Shortened", "four changes: " .. changed)
check(s.Converted.detail == "the speaker takes 48 and 96 kHz", "the rate: " .. s.Converted.detail)
check(s.Mixed.detail == "with beep" and s.Equaliser.detail == "Bass", "who changed it")
check(verdict:find("the equaliser, another sound, the speaker's rate and the speaker's bits", 1, true),
      "the list: " .. verdict)
check(not verdict:find("Turn"), "advice that is not enough: " .. verdict)

s, changed, verdict, exact = path({ source = { format = "FLAC", lossless = true, rate = 48000, bits = 16,
                                               gain = -7.2 }, fading = true })
check(not exact and changed == "Even Volume,Crossfade", "the queue's own changes: " .. changed)

s, changed, verdict, exact = path({}, { exact = false, why = "something" })
check(not exact and verdict == "Something changes it on the way to the speaker.", "an unknown reason: " .. verdict)

for _, missing in ipairs({ "source", "stream", "device" }) do
  local o = { source = FLAC, stream = {}, device = M60 }

  o[missing] = nil
  check(#signalpath.of(o) == 0, "a path with no " .. missing)
end

print(("%s: %d checks on the signal path"):format(failed == 0 and "PASS" or "FAIL", passed + failed))
os.exit(failed == 0 and 0 or 1)
