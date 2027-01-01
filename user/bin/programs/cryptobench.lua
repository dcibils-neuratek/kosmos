-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: folders none
-- cryptobench - how fast this computer encrypts a disk's blocks
--
-- AES-256-XTS over 4 KB blocks (`docs/encryption.md`), on one processor, with
-- its own AES instructions and without them.

local crypto = use("/Kosmos/Kits/crypto")
local hz = fs.read("/Devices/cpu").counter_hz

-- Megabytes a second, over about a quarter of a second.
local function speed(open, instructions)
  local pages, ticks, used = 256, 0, false

  repeat
    pages = pages * 2
    ticks, used = crypto.xts_run(pages, open, instructions)
  until ticks > hz // 4 or pages >= 1 << 19

  return pages * 4096 * hz / ticks / 1000000, used
end

local function row(name, instructions)
  local write, used = speed(false, instructions)

  if instructions and not used then
    print("  this processor has no AES instructions")
    return
  end

  print(("  %-26s %7.0f MB/s writing %7.0f MB/s reading"):format(name, write, (speed(true, instructions))))
end

print("AES-256-XTS, one processor")
row("the processor's own AES", true)
row("plain C", false)
