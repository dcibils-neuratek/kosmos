-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- recording.lua: a recording's two memories and its file, for whatever the
-- Record Kit records - a camera (`camera.lua`) or the screen
-- (`record-screen`, `docs/screenrecord.md`). One door: both used to want the
-- same regions sized the same way and the same file written the same way,
-- and the camera had it first.
--
--   local recording = use("/Kosmos/Libraries/recording.lua")
--   local rec, why = recording.open{ width = 1920, height = 1080, fps = 30,
--                                    most_mb = 1024 }
--   rec.r:screen(...) or rec.r:camera(...)   -- the kit's own, each frame
--   rec:progress()          -- bytes, frames, and the room it has
--   rec:stop(path)          -- the file written: its bytes, or nil and why
--
-- **Two regions of this process's own**: the encoder's memory, and the
-- file, put together whole and written with one `write_from` when it stops -
-- which kfs takes at any size since 24 September (`design.md` 8.3b). The
-- file's region is a quarter of the free memory, between 16 MB and
-- `most_mb` (256 unless asked); a recording that fills it stops and is kept.

local regions = use("/Kosmos/Libraries/regions.lua")

local recording = {}
local session = {}
session.__index = session

local MB = 1024 * 1024

-- As much of `want` as the machine will give, halving down to `least`: the
-- region, and how much of it the recording may fill.
local function largest(want, least)
  while want >= least do
    local r = regions.make(want)

    if r then return r, want end

    want = want // 2
  end

  return nil
end

function recording.open(spec)
  local kit = use("/Kosmos/Kits/record")
  local work_bytes, why = kit.work_bytes(spec.width, spec.height)

  if not work_bytes then return nil, why end

  local work, wwhy = regions.make(work_bytes)

  if not work then
    return nil, "no memory for the encoder: " .. tostring(wwhy)
  end

  local mem = fs.read("/Devices/memory")
  local free_mb = type(mem) == "table" and tonumber(mem.free_mb) or 64
  local want = math.max(16, math.min(spec.most_mb or 256, free_mb // 4)) * MB
  local out, out_bytes = largest(want, 8 * MB)

  if not out then
    regions.free(work)
    return nil, "no memory for the recording"
  end

  local r, rwhy = kit.open{ work = work.at, work_bytes = work_bytes,
                            out = out.at, out_bytes = out_bytes,
                            width = spec.width, height = spec.height,
                            fps = spec.fps or 30 }

  if not r then
    regions.free(work, out)
    return nil, rwhy
  end

  return setmetatable({ r = r, work = work, out = out, out_bytes = out_bytes },
                      session)
end

-- How far it has got: bytes, frames, and the room it has.
function session:progress()
  return self.r:bytes(), self.r:frames(), self.out_bytes
end

-- The file finished and written to `path` - its bytes - or, without a path,
-- finished and thrown away; nil and why when it could not be. The regions
-- go either way.
function session:stop(path)
  local bytes, why = self.r:close()
  local wrote, werr = nil, nil

  if bytes and path then
    wrote, werr = fs.write_from(path, self.out.cap, bytes)
  end

  regions.free(self.work, self.out)

  if not bytes then return nil, why end
  if not path then return bytes end
  if wrote ~= bytes then return nil, "the file could not be written: " .. tostring(werr) end

  return bytes
end

return recording
