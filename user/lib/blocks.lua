-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The block protocol from Lua: a USB stick's blocks, through the USB driver
-- at `/Devices/blocks`, and a SATA disk's, through the SATA driver at
-- `/Devices/disks` - one protocol, two servers. Every call takes which, as
-- `where`, and the sticks when it is left out.
--
-- **The layout below is `blockproto.h` written a second time**, as `audio.lua`
-- writes `audioproto.h` a second time and for its reason: the server is C and
-- this is Lua, so one holds the shape as a struct and the other as a format
-- string. The sizes are asserted when this loads, and the driver refuses a
-- request of any other length, so a disagreement is loud.
--
-- **The blocks do not come back in the reply.** `open` creates a region and
-- hands it to the driver once; a read fills it, and this copies out what was
-- read. **Read only**: `/Devices/blocks` refuses a write and a flush, and only the
-- disk server holds the endpoint that takes them (`blockproto.h`).

local blocks = {}

blocks.STICKS = "/Devices/blocks"
blocks.DISKS  = "/Devices/disks"

local OP_INFO, OP_OPEN, OP_READ, OP_CLOSE = 1, 2, 3, 5

-- struct block_request: op, unit, lba, count, handle
local REQUEST  = "<I4I4I8I4I4"
local REQ_SIZE = 24

-- struct block_reply: error, block_size, blocks, count, handle, vendor, product
local REPLY      = "<I4I4I8I4I4c8c16"
local REPLY_SIZE = 48

assert(#string.pack(REQUEST, 0, 0, 0, 0, 0) == REQ_SIZE,
       "blocks: the request layout does not match blockproto.h")
assert(#string.pack(REPLY, 0, 0, 0, 0, 0, "", "") == REPLY_SIZE,
       "blocks: the reply layout does not match blockproto.h")

-- `BLOCK_TRANSFER_MOST`: the most one read moves, and the region's size.
blocks.TRANSFER_MOST = 256 * 4096

--
-- An error is a number on the wire and a sentence here, as in `audio.lua`.
--
local ERRORS = {
  [1] = "the USB driver did not understand that",
  [2] = "no drive at that unit",
  [3] = "that drive is not open",
  [4] = "more blocks than one read can move",
  [5] = "that block is past the drive's end",
  [6] = "the drive failed",
  [7] = "this program may read the drive but not write to it",
  [8] = "there is no room to open another drive",
  [9] = "the stick can't write out its cache",
  [10] = "a disk server uses that drive for /Home, /Sandboxes or /Models, and only it may read the drive",
}

local function trimmed(s)
  return (s:gsub("[%z ]+$", ""))
end

-- One request and its reply, whatever the reply's error: an INFO says how
-- many units have been named even when the unit it asked about is not there.
local function exchange(op, fields, pass, where)
  local bytes = string.pack(REQUEST, op, fields.unit or 0, fields.lba or 0,
                            fields.count or 0, fields.handle or 0)
  local reply, why = fs.raw(where or blocks.STICKS, bytes, pass, "blocks")

  if not reply then return nil, tostring(why) end

  if #reply < REPLY_SIZE then
    return nil, "the driver sent a reply of the wrong size"
  end

  local err, size, count, moved, handle, vendor, product =
      string.unpack(REPLY, reply)

  return { error = err, block_size = size, blocks = count, count = moved,
           handle = handle, vendor = trimmed(vendor),
           product = trimmed(product) }
end

local function request(op, fields, pass, where)
  local r, why = exchange(op, fields, pass, where)

  if not r then return nil, why end

  if r.error ~= 0 then
    return nil, ERRORS[r.error] or ("block error " .. tostring(r.error))
  end

  return r
end

-- What a unit is: how many blocks, how long one is, and what it says it is.
function blocks.info(unit, where)
  return request(OP_INFO, { unit = unit }, nil, where)
end

-- How many unit numbers the driver has given out. Every stick it holds is a
-- unit below this; one that left is a gap, because its number is never given
-- to another stick (`blockproto.h`).
function blocks.units(where)
  local r, why = exchange(OP_INFO, {}, nil, where)

  if not r then return nil, why end

  return r.count
end

local reader = {}
reader.__index = reader

-- A region for reads, created here and handed to the driver once.
function blocks.open(where)
  local cap, why = sys.memory(blocks.TRANSFER_MOST // 4096)

  if not cap then return nil, tostring(why) end

  local r, err = request(OP_OPEN, {}, cap, where)

  if not r then
    sys.release(cap)
    return nil, err
  end

  return setmetatable({ cap = cap, handle = r.handle, where = where }, reader)
end

-- `count` blocks from `lba` of `unit`, as a string of bytes.
function reader:read(unit, lba, count)
  local r, why = request(OP_READ, { unit = unit, lba = lba, count = count,
                                    handle = self.handle }, nil, self.where)

  if not r then return nil, why end

  return sys.region_read(self.cap, 0, r.count * r.block_size)
end

-- `count` blocks from `lba` of `unit`, left in the region: how many bytes
-- arrived. For a caller that measures a read rather than keeps it - Disk
-- Benchmark - since copying the bytes out into a Lua string would time the
-- copy as well as the stick.
function reader:fill(unit, lba, count)
  local r, why = request(OP_READ, { unit = unit, lba = lba, count = count,
                                    handle = self.handle }, nil, self.where)

  if not r then return nil, why end

  return r.count * r.block_size
end

-- The region given back, to the driver and then to the machine.
function reader:close()
  local r, why = request(OP_CLOSE, { handle = self.handle }, nil, self.where)

  sys.release(self.cap)

  if not r then return nil, why end

  return true
end

return blocks
