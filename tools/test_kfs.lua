-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The filesystem format, tested on this machine instead of the target.
--
--   build/host/lua tools/test_kfs.lua
--   KFS_CACHE=1 build/host/lua tools/test_kfs.lua
--
-- **`kfs.c`, the format and its operations** (`docs/diskfs.md`), as the
-- disk server runs them: the host's `lua` has the C core inside it
-- (`tools/host_lua.c`, `require "kfsc"`). These were written against
-- `kfs.lua`, which the core was held to block for block and which went in
-- step 4 once nothing ran it.
--
-- The core is pure arithmetic over blocks. The only thing it wants from
-- the system is a way to read and write one, so given those as stubs over
-- a string it can be exercised here in a fraction of a second.
--
-- **This is what makes the journal testable at all.** The guarantee it
-- offers is about losing power at an exact instant - after the commit
-- block lands and before the last data block reaches its home. That window
-- is a few milliseconds inside a fifty-millisecond write, and a SIGKILL
-- aimed at a running QEMU hits it by luck or not at all. `run_power.py`
-- kills the machine five times and proves the filesystem is never left
-- inconsistent, which is worth proving and is not the same thing. Here the
-- instant is chosen.
--
-- It does not replace the guest tests. The same source runs here, but not
-- on the same machine, against the same libc, or through the same
-- syscalls. This answers "is the format correct"; `make test` and
-- `make disktest` answer "does it work on the machine".

local SECTORS = 8192          -- 4 MB, enough for a layout with room over

--------------------------------------------------------------------------
-- A disk, as a table of blocks.
--
-- Sparse on purpose: the parts nothing has written read back as zeroes,
-- which is what a freshly zeroed disk does, and it keeps a four-megabyte
-- image to however many blocks the test actually touched.
--------------------------------------------------------------------------

local disk = {}
local writes = 0
local written = {}            -- how many times each block has been written

-- Calls rather than blocks: what batching is about (storage at full speed,
-- step 3). The most one call moves is the kernel's and a stick's, 124 KB.
local reads = 0
local write_calls = 0
local MOST = 31 * 4096

-- Everything the library expects to find in `sys`, and nothing else. If
-- kfs starts using something new, this fails loudly here rather than
-- quietly doing nothing.
sys = {}

function sys.disk_read(sector, bytes)
  assert(bytes <= MOST, "a disk read of more than one call moves")
  reads = reads + 1

  local out = {}
  local block = sector // 8

  for i = 0, (bytes // 4096) - 1 do
    out[#out + 1] = disk[block + i] or string.rep("\0", 4096)
  end

  return table.concat(out)
end

function sys.disk_write(sector, data)
  assert(#data <= MOST, "a disk write of more than one call moves")
  write_calls = write_calls + 1

  local block = sector // 8

  for i = 0, (#data // 4096) - 1 do
    disk[block + i] = data:sub(i * 4096 + 1, (i + 1) * 4096)
    writes = writes + 1
    written[block + i] = (written[block + i] or 0) + 1
  end

  return true
end

-- Regions, as the disk server is handed them: a capability's bytes, here a
-- string per number. The disk's two region calls move whole blocks between
-- one and the disk and never hand kfs a string, which is what they are for.
local regions = {}
local into_calls, from_calls = 0, 0

function sys.region_write(cap, at, data)
  local r = assert(regions[cap], "no such region")

  if at < 0 or at + #data > #r then return nil, "past the end of the region" end

  regions[cap] = r:sub(1, at) .. data .. r:sub(at + #data + 1)
  return #data
end

function sys.region_read(cap, at, bytes)
  local r = assert(regions[cap], "no such region")

  if at < 0 or at + bytes > #r then return nil, "past the end of the region" end

  return r:sub(at + 1, at + bytes)
end

-- The disk itself, not whatever `sys.disk_read` has been wrapped in: a read
-- into a region goes past the block cache in the disk server too.
local disk_read = sys.disk_read

function sys.disk_read_into(sector, bytes, cap, at)
  local data = disk_read(sector, bytes)

  into_calls = into_calls + 1
  reads = reads - 1                       -- one call, counted as one
  return sys.region_write(cap, at, data)
end

function sys.disk_write_from(sector, cap, at, bytes)
  local data, why = sys.region_read(cap, at, bytes)

  if not data then return nil, why end

  from_calls = from_calls + 1
  write_calls = write_calls - 1
  return sys.disk_write(sector, data)
end

function sys.disk()
  return { sectors = SECTORS, sector_size = 512, bytes = SECTORS * 512,
           most = MOST }
end

--
-- **Through the disk server's cache, when asked** (`KFS_CACHE=1`). kfs runs
-- through the cache in C on the machine (`user/servers/diskcache.c`), so
-- this whole suite runs through it a second time: the journal, recovery and
-- the power losses below are
-- the cases a cache that answered with something the disk no longer holds
-- would get wrong. It is told when this test changes the disk behind kfs's
-- back - four places, each marked - which nothing on the machine does.
--
local cache = nil

if os.getenv("KFS_CACHE") then
  local kfsc = require("kfsc")

  kfsc.use_cache(64, 4)
  cache = { clear = kfsc.cache_clear }
end

local function disk_changed()
  require("kfsc").cache_clear()
end

-- Attributes are serialised with the C serialiser, which is not here. A
-- stand-in that handles the flat tables of strings and numbers the tests
-- use, and refuses anything else rather than pretending.
function sys.pack(value)
  assert(type(value) == "table", "the stand-in packs tables only")

  local parts = {}

  for k, v in pairs(value) do
    assert(type(k) == "string", "the stand-in wants string keys")
    assert(type(v) == "string" or type(v) == "number",
           "the stand-in wants string or number values")
    parts[#parts + 1] = ("%s=%s:%s"):format(k, type(v), tostring(v))
  end

  table.sort(parts)
  return table.concat(parts, "\n")
end

function sys.unpack(text)
  local out = {}

  for line in tostring(text):gmatch("[^\n]+") do
    local k, kind, v = line:match("^([^=]+)=([^:]+):(.*)$")

    if k then out[k] = (kind == "number") and tonumber(v) or v end
  end

  return out
end

function sys.ticks() return 12345 end

-- The checksum lives in C on the target. The same arithmetic, here, so the
-- format tested is the format that ships.
function sys.fnv1a(bytes, seed)
  local h = seed or 0x811c9dc5

  for i = 1, #bytes do
    h = (h ~ bytes:byte(i)) & 0xffffffff
    h = (h * 16777619) & 0xffffffff
  end

  return h
end

--------------------------------------------------------------------------

local kfs = require("kfsc")

local passed, failed = 0, 0

local function check(condition, what)
  if condition then
    passed = passed + 1
  else
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

local function fresh()
  disk = {}
  disk_changed()                          -- behind kfs's back
  local sb = assert(kfs.mkfs(SECTORS, 1))
  return assert(kfs.mount())
end

--------------------------------------------------------------------------
-- The format itself.
--------------------------------------------------------------------------

local sb = fresh()

check(sb.magic == kfs.MAGIC, "a fresh disk mounts")
check(sb.journal_at > sb.inodes_at, "the journal sits after the inodes")
check(sb.data_at == sb.journal_at + kfs.JOURNAL_BLOCKS,
      "the data starts after the journal's reserved space")

assert(kfs.store(sb, "/hello", "world", 1))
check(kfs.read_file(sb, select(2, kfs.find(sb, "/hello"))) == "world",
      "a file reads back")

--------------------------------------------------------------------------
-- Reading a window of a file, which is how anything large is read.
--------------------------------------------------------------------------

sb = fresh()

-- Big enough to span several blocks and to have a remainder, so the
-- arithmetic at both ends is exercised rather than only the middle.
local body = {}
for i = 1, 3000 do body[i] = string.format("%04d", i % 10000) end
body = table.concat(body)                      -- 12000 bytes, ~3 blocks

assert(kfs.store(sb, "/long", body, 1))

local _, node = kfs.find(sb, "/long")

check(kfs.read_range(sb, node, 0, 10) == body:sub(1, 10),
      "a window at the start")
check(kfs.read_range(sb, node, 4096, 10) == body:sub(4097, 4106),
      "a window at a block boundary")
check(kfs.read_range(sb, node, 100, 8000) == body:sub(101, 8100),
      "a window spanning three blocks")
check(kfs.read_range(sb, node, 11990, 100) == body:sub(11991),
      "a window running past the end is clipped to it")
check(kfs.read_range(sb, node, 12000, 10) == "",
      "a window starting past the end is empty")
check(kfs.read_range(sb, node, 0, #body) == body,
      "and the whole file, a window at a time, is the file")

--------------------------------------------------------------------------
-- In runs, not a call a block (storage at full speed, step 3).
--
-- kfs asked the disk for one 4 KB block at a time and the journal wrote one
-- at a time, and Disk Benchmark measured those calls as most of every run.
-- A file's blocks sit next to each other, so they come back in as few calls
-- as the disk allows, and a commit writes its neighbours together.
--------------------------------------------------------------------------

sb = fresh()

local forty = {}

for i = 1, 40 do
  forty[i] = string.rep(string.char(64 + i), 4096)
end

local big = table.concat(forty)

assert(kfs.store(sb, "/forty", big, 1))

local _, forty_node = kfs.find(sb, "/forty")

reads = 0
check(kfs.read_file(sb, forty_node) == big, "a 40-block file reads back whole")
check(reads <= 2,
      ("a 40-block file is read in at most 2 disk calls, 31 blocks a call, "
       .. "not %d"):format(reads))

-- The core reads whole blocks straight to where they are going and a block
-- entered or left part way through a block of its own - on the machine the
-- whole blocks land in the caller's region with no copy - so the window is
-- its run and its two ends: three calls at most.
local window_calls = 3

reads = 0
check(kfs.read_range(sb, forty_node, 4000, 100000) == big:sub(4001, 104000),
      "a window across 26 blocks reads back")
check(reads <= window_calls,
      ("a window across 26 blocks is %d disk calls at most, not %d"):format(
        window_calls, reads))

writes, write_calls, written = 0, 0, {}
assert(kfs.begin())
assert(kfs.store(sb, "/forty-again", big, 2))
assert(kfs.commit(sb))

check(write_calls * 4 <= writes,
      ("a write goes to the disk in runs: %d calls for %d blocks"):format(
        write_calls, writes))
check(kfs.read_file(sb, select(2, kfs.find(sb, "/forty-again"))) == big,
      "and what it wrote in runs reads back")

--------------------------------------------------------------------------
-- A file's bytes are written once, and not through the journal
-- (`design.md` 8.3b). They went through it with everything else, so each
-- block went to the disk twice and no file could be bigger than a megabyte.
--------------------------------------------------------------------------

local _, again = kfs.find(sb, "/forty-again")
local once, in_journal = true, 0

for _, e in ipairs(again.extents) do
  for b = e.start, e.start + e.count - 1 do
    once = once and written[b] == 1
  end
end

for b = sb.journal_at, sb.journal_at + kfs.JOURNAL_BLOCKS - 1 do
  in_journal = in_journal + (written[b] or 0)
end

check(once, "each of a file's blocks is written once")
check(in_journal <= 12,
      ("and the journal holds its structure, not its forty blocks: %d "
       .. "journal writes"):format(in_journal))

-- Larger than the journal, in one transaction.
sb = fresh()

local big_one = string.rep("0123456789abcdef", 1536 * 64 // 16 * 16)

check(#big_one // kfs.BLOCK > kfs.JOURNAL_BLOCKS,
      "the file below is bigger than the journal")
assert(kfs.begin())

local stored, why = kfs.store(sb, "/recording.mp4", big_one, 1)

check(stored ~= nil, "a file larger than the journal is stored: "
                     .. tostring(why))
check(kfs.commit(sb) == true, "and its transaction commits")
check(kfs.read_file(sb, select(2, kfs.find(sb, "/recording.mp4")))
      == big_one, "and it reads back whole")

--------------------------------------------------------------------------
-- The new window: the bytes have landed and the commit has not.
--
-- A file is rewritten and the machine stops before the commit. The old file
-- must be whole - which it is only if the new bytes went somewhere else. The
-- rewrite frees the old blocks first, and the allocator scans from the
-- start, so without `txn.freed` the new bytes land exactly on the old ones.
--------------------------------------------------------------------------

sb = fresh()

local old_bytes = string.rep("o", 5 * kfs.BLOCK)
local new_bytes = string.rep("n", 5 * kfs.BLOCK)

assert(kfs.store(sb, "/kept", old_bytes, 1))

local free_before_crash = kfs.free_blocks(sb)

assert(kfs.begin())
assert(kfs.store(sb, "/kept", new_bytes, 2))
kfs.rollback()                           -- the power, before the commit

local after = assert(kfs.mount())

check(kfs.recover(after) == 0, "nothing was committed, so nothing replays")
check(kfs.read_file(after, select(2, kfs.find(after, "/kept"))) == old_bytes,
      "the old file is whole: the new bytes went to other blocks")
check(kfs.free_blocks(after) == free_before_crash,
      "and those blocks are still free on the disk")

--------------------------------------------------------------------------
-- A file read from somebody else's buffer, a piece at a time, as the disk
-- server reads a caller's region: never all of it at once.
--------------------------------------------------------------------------

sb = fresh()

local source = string.rep("r", 300 * 1024 + 123)
local largest, asked = 0, 0

local reader = {
  size = #source,
  read = function(offset, length)
    asked = asked + 1
    largest = math.max(largest, length)
    return source:sub(offset + 1, offset + length)
  end,
}

assert(kfs.begin())
check(kfs.store(sb, "/from-a-region", reader, 1) ~= nil,
      "a file is stored from a reader")
assert(kfs.commit(sb))
check(kfs.read_file(sb, select(2, kfs.find(sb, "/from-a-region")))
      == source, "and reads back whole")
check(largest <= 64 * 1024 and asked >= 5,
      ("a piece at a time: %d reads, the largest %d bytes"):format(asked,
                                                                   largest))

--------------------------------------------------------------------------
-- **A file's bytes between a region and the disk, never as a string**
-- (storage at full speed, step 3). Written from a region and read into one,
-- at an offset in it, and the same bytes `read_file` and `read_range` give:
-- windows that start and end part way through a block, cross from one
-- extent to the next, and run past the end of the file. The whole blocks go
-- in the disk's own calls, as many as a string's path would make and no
-- more.
--------------------------------------------------------------------------

sb = fresh()

local odd = {}

for i = 1, 70000 do
  odd[i] = string.char(32 + (i * 7 + i // 4096) % 95)
end

odd = table.concat(odd, "", 1, 70000) .. string.rep("z", 131 * 1024 + 17)
regions[1] = odd
regions[2] = string.rep("\0", 16) .. odd
into_calls, from_calls, reads, write_calls = 0, 0, 0, 0

assert(kfs.begin())
check(kfs.store(sb, "/regioned", { size = #odd, region = 1, at = 0 }, 1) ~= nil,
      "a file is stored from a region")
assert(kfs.commit(sb))
check(from_calls >= 2 and write_calls >= 1,
      ("its whole blocks went from the region to the disk (%d calls), only "
       .. "the last part-block through a string"):format(from_calls))

assert(kfs.begin())
check(kfs.store(sb, "/regioned-at", { size = #odd, region = 2, at = 16 }, 2) ~= nil,
      "and from a region at an offset in it")
assert(kfs.commit(sb))

local _, reg = kfs.find(sb, "/regioned")
local _, reg_at = kfs.find(sb, "/regioned-at")

check(kfs.read_file(sb, reg) == odd and kfs.read_file(sb, reg_at) == odd,
      "and both read back as the bytes the region held")

-- Two extents: a file removed leaves a hole smaller than the next, which
-- kfs fills first - it takes the first free run - and continues past. The
-- hole has to be committed free: a block freed in a transaction is not
-- handed out again inside it.
assert(kfs.begin())
assert(kfs.store(sb, "/hole", string.rep("h", 3 * kfs.BLOCK), 3))
assert(kfs.store(sb, "/between", string.rep("b", kfs.BLOCK), 3))
assert(kfs.commit(sb))
assert(kfs.begin())
assert(kfs.unlink(sb, "/hole"))
assert(kfs.commit(sb))
assert(kfs.begin())
assert(kfs.store(sb, "/split-a", string.rep("a", 3 * kfs.BLOCK + 100)
                                 .. string.rep("c", 5 * kfs.BLOCK), 3))
assert(kfs.commit(sb))

local _, split = kfs.find(sb, "/split-a")
local split_bytes = kfs.read_file(sb, split)

local windows = {
  { reg, 0, #odd }, { reg, 1, 4095 }, { reg, 4095, 2 }, { reg, 100, 70000 },
  { reg, 4096, 8192 }, { reg, 5000, 150000 }, { reg, #odd - 5, 100 },
  { reg, #odd + 1, 10 }, { split, 0, #split_bytes },
  { split, 3 * kfs.BLOCK - 10, 300 }, { split, 1, #split_bytes },
}
local same_bytes, same_calls = true, true

for _, w in ipairs(windows) do
  local node, offset, want = w[1], w[2], w[3]
  local expect = kfs.read_range(sb, node, offset, want)

  -- Both counted cold: a cache answers the string path's small reads and
  -- never a region's, and what this compares is kfs's batching.
  disk_changed()
  reads = 0
  kfs.read_range(sb, node, offset, want)

  local string_calls = reads

  regions[3] = string.rep("\1", 7 + #expect + 9)
  disk_changed()
  reads, into_calls = 0, 0

  local placed = kfs.read_range_into(sb, node, offset, want, 3, 7)

  same_bytes = same_bytes and placed == #expect
               and regions[3]:sub(8, 7 + #expect) == expect
               and regions[3]:sub(1, 7) == string.rep("\1", 7)
               and regions[3]:sub(8 + #expect) == string.rep("\1", 9)
  same_calls = same_calls and reads + into_calls <= string_calls + 2
end

check(#split.extents >= 2, "the file for the windows has two extents")
check(same_bytes, "a window read into a region, at an offset in it, holds "
                  .. "what read_range gives and nothing either side of it")
check(same_calls, "and takes no more disk calls than read_range, but the "
                  .. "part-blocks at its two ends")

regions[4] = string.rep("\1", 3 * kfs.BLOCK)
into_calls = 0
kfs.read_range_into(sb, reg, 0, 3 * kfs.BLOCK, 4, 0)
check(into_calls == 1, ("three whole blocks are one call into the region, "
                        .. "not %d"):format(into_calls))

--------------------------------------------------------------------------
-- Blocks taken a run at a time. A file of 513 blocks took 513 scans of the
-- bitmap and 513 rewrites of it, each a whole block for one bit.
--------------------------------------------------------------------------

sb = fresh()

local bitmap_writes = 0

writes, write_calls, written = 0, 0, {}
assert(kfs.store(sb, "/run", string.rep("w", 2 * 1024 * 1024 + 1), 1))

for b = sb.bitmap_at, sb.bitmap_at + sb.bitmap_blocks - 1 do
  bitmap_writes = bitmap_writes + (written[b] or 0)
end

-- Three: the file's run, and the directory it is named in - rewritten, so
-- its old block freed and a new one taken.
check(bitmap_writes <= 3,
      ("a 513-block file writes the bitmap %d times, not a time a block")
      :format(bitmap_writes))

--------------------------------------------------------------------------
-- A transaction is invisible until it commits.
--------------------------------------------------------------------------

sb = fresh()
assert(kfs.store(sb, "/before", "old", 1))

assert(kfs.begin())
assert(kfs.store(sb, "/during", "new", 2))

-- Read through the library: it must see its own uncommitted writes, or the
-- code doing the work cannot allocate a block and then read the bitmap.
check(kfs.find(sb, "/during") ~= nil,
      "an open transaction sees its own writes")

local before_commit = writes
kfs.rollback()

check(kfs.find(sb, "/during") == nil,
      "a rolled-back transaction left nothing behind")
check(kfs.find(sb, "/before") ~= nil,
      "and did not disturb what was already there")

--------------------------------------------------------------------------
-- Recovery: the instant a power cut cannot be aimed at.
--
-- The transaction is committed to the journal and then the machine
-- "stops" - the blocks are never copied to where they belong. That is the
-- state the journal exists for, and the next mount has to finish the job.
--------------------------------------------------------------------------

sb = fresh()
assert(kfs.store(sb, "/keep", "kept", 1))

assert(kfs.begin())
assert(kfs.store(sb, "/crashed", "survived", 2))
assert(kfs.commit(sb, "after-commit"))

-- The image tool reads that file from a copy of this disk, and leaves the
-- copy as it was.
do
  local path = os.tmpname()
  local out = assert(io.open(path, "wb"))

  for block, data in pairs(disk) do
    out:seek("set", block * kfs.BLOCK)
    out:write(data)
  end

  out:close()

  local function bytes(name)
    local f = io.open(name, "rb")
    local all = f and f:read("a")

    if f then f:close() end
    return all
  end

  local before = bytes(path)
  local got = os.execute(("%s tools/kfs.lua get %s /crashed %s.out >/dev/null 2>&1")
                         :format(arg[-1], path, path))

  check(got and bytes(path .. ".out") == "survived",
        "the image tool reads a disk whose last write was cut short")
  check(bytes(path) == before, "and does not change it")
  os.remove(path)
  os.remove(path .. ".out")
end

-- Before recovery, the file is not there: only the journal knows about it.
local remounted = assert(kfs.mount())
check(kfs.find(remounted, "/crashed") == nil,
      "a committed transaction is not visible before it is replayed")

local replayed = kfs.recover(remounted)

check(replayed > 0, "recovery replayed the transaction")
check(kfs.find(remounted, "/crashed") ~= nil,
      "and the file is there afterwards")
check(kfs.read_file(remounted, select(2, kfs.find(remounted, "/crashed")))
      == "survived", "with the right contents")
check(kfs.find(remounted, "/keep") ~= nil,
      "and what was there before is still there")

-- Twice, because a crash between applying the blocks and clearing the
-- header replays a transaction that has already been applied. Writing the
-- same bytes to the same places has to be the same as doing it once.
check(kfs.recover(remounted) == 0,
      "a replayed journal is not replayed again")

--------------------------------------------------------------------------
-- An uncommitted journal is ignored.
--------------------------------------------------------------------------

sb = fresh()
assert(kfs.store(sb, "/only", "one", 1))

local clean = {}
for k, v in pairs(disk) do clean[k] = v end

assert(kfs.begin())
assert(kfs.store(sb, "/never", "should not appear", 2))
assert(kfs.commit(sb, "after-commit"))

-- The transaction is in the journal, and the header says the journal is
-- empty - the machine died one step earlier, after the blocks were written
-- and before the commit landed.
--
-- A *valid* header saying empty, not a blank block. Blanking it was the
-- first version and it tested nothing: with no magic, recovery refuses it
-- whether or not it checks the state at all. Removing the state check from
-- `recover` left this passing, which is how the hole was found - a test
-- that cannot fail when the thing it names is deleted is not testing that
-- thing.
--
-- Everything about the header stays valid except the one field being
-- tested. Magic, count and checksum are the real ones from the commit
-- that just happened; only the state says empty.
--
-- Getting this right took three attempts, and each wrong one passed.
-- Blanking the block was refused for having no magic. A hand-built header
-- with count zero was refused for the count. Both would have passed with
-- the state check deleted from `recover`, which is the definition of a
-- test that is not testing what its name says. **The way to find that out
-- is to delete the thing and watch, and it is worth doing for every check
-- that guards a rule rather than a value.**
--
local head = disk[sb.journal_at]
local magic, _, count, sum, seq = string.unpack(kfs.J_HEADER, head)

disk[sb.journal_at] = string.pack(kfs.J_HEADER, magic, kfs.J_EMPTY,
                                  count, sum, seq)
                      .. head:sub(25)
disk_changed()                            -- behind kfs's back

remounted = assert(kfs.mount())

check(kfs.recover(remounted) == 0,
      "an uncommitted journal replays nothing")
check(kfs.find(remounted, "/never") == nil,
      "and the operation simply did not happen")

--------------------------------------------------------------------------
-- A torn commit is refused.
--
-- The header says committed and the data behind it is not what was
-- written - a drive that lost power in the middle of a block. The
-- checksum has to catch it, and the safe answer is that the transaction
-- never happened rather than half of it did.
--------------------------------------------------------------------------

sb = fresh()
assert(kfs.store(sb, "/anchor", "anchored", 1))

assert(kfs.begin())
assert(kfs.store(sb, "/torn", "this should not survive", 2))
assert(kfs.commit(sb, "after-commit"))

-- Corrupt one byte of the first data block in the journal.
local victim = sb.journal_at + 2
local bytes = disk[victim]
disk[victim] = string.char((bytes:byte(1) + 1) % 256) .. bytes:sub(2)
disk_changed()                            -- behind kfs's back

remounted = assert(kfs.mount())

check(kfs.recover(remounted) == 0, "a torn transaction is not replayed")
check(kfs.find(remounted, "/torn") == nil,
      "and none of it reached the filesystem")
check(kfs.find(remounted, "/anchor") ~= nil,
      "while what was already committed is untouched")

--------------------------------------------------------------------------
-- Renaming, in one directory and across two.
--
-- The claim being tested is not "the name changed" - it is **that nothing
-- was copied**. A move that reads and writes the file is indistinguishable
-- from one that does not by looking at the result, so the check is on the
-- inode number and on the blocks: the same inode, at the same start block,
-- under a different name in a different directory.
--
-- That is the whole reason a filesystem has this operation instead of
-- leaving it to the file manager. Without it a drag of a four-megabyte song
-- into another folder is four megabytes read and four written, and is not
-- atomic - a failure halfway leaves two files or none.
--------------------------------------------------------------------------

sb = fresh()

assert(kfs.mkdir(sb, "/from", 1))
assert(kfs.mkdir(sb, "/to", 1))
assert(kfs.store(sb, "/from/song", string.rep("x", 9000), 1))

local before_number, before_node = kfs.find(sb, "/from/song")
local before_start = before_node.extents[1].start
local free_before = kfs.free_blocks(sb)

check(kfs.rename(sb, "/from/song", "tune"),
      "a name changes inside one directory")
check(kfs.find(sb, "/from/song") == nil, "and the old name is gone")

local same_number, same_node = kfs.find(sb, "/from/tune")

check(same_number == before_number, "the same inode, renamed in place")
check(same_node.extents[1].start == before_start,
      "and its blocks did not move")

check(kfs.rename(sb, "/from/tune", "/to/tune"),
      "and a path moves it to another directory")

check(kfs.find(sb, "/from/tune") == nil, "gone from where it was")

local moved_number, moved_node = kfs.find(sb, "/to/tune")

check(moved_number == before_number, "the same inode again, after the move")
check(moved_node.extents[1].start == before_start,
      "still on the same blocks - nothing was copied")
check(moved_node.size == 9000, "and still the same size")

--
-- Nothing was allocated. A copy would have taken three more blocks for the
-- data and would show here as a smaller free count, which is the check that
-- would fail first if this ever quietly became a copy.
--
--
-- **This compared `sb.free` with itself for as long as it existed**, and kfs
-- has no such field: nil against nil, a check that could not fail. The free
-- count is counted now, so the check can.
--
check(free_before ~= nil and kfs.free_blocks(sb) == free_before,
      "and no blocks were allocated to do it")

check(kfs.read_file(sb, moved_node) == string.rep("x", 9000),
      "the contents are what they were")

--
-- The refusals. Each of these is a way to lose a subtree or a file.
--
assert(kfs.store(sb, "/to/taken", "in the way", 1))

check(kfs.rename(sb, "/to/tune", "/to/taken") == nil,
      "a name already in the destination is refused")
check(kfs.rename(sb, "/to", "/to/inside") == nil,
      "a directory cannot be moved into itself")
check(kfs.rename(sb, "/to/tune", "/nowhere/tune") == nil,
      "and neither can anything go to a directory that is not there")
check(kfs.find(sb, "/to/tune") ~= nil,
      "after all of which it is still where it was")

--------------------------------------------------------------------------
-- How much room is left.
--
-- `.super` answered `free_blocks` with `blocks - data_at` - every block past
-- the metadata, whatever was on the disk - so a disk made on the host with
-- fourteen megabytes in it said thirty of thirty-two were free, on the
-- ThinkPad and in `df`. It is counted out of the bitmap now, and these hold
-- the count to two things that share none of its code: arithmetic about
-- what was stored, and every bit of the bitmap read one at a time.
--------------------------------------------------------------------------

-- The slow way, and deliberately so: a block read per bit, no byte tricks.
local function free_by_bits(sb)
  local free = 0

  for block = 0, sb.blocks - 1 do
    local byte_index = block // 8
    local bytes = kfs.read_block(sb.bitmap_at + byte_index // kfs.BLOCK)
    local v = bytes:byte(byte_index % kfs.BLOCK + 1)

    if (v & (1 << (block % 8))) == 0 then free = free + 1 end
  end

  return free
end

sb = fresh()

local empty = kfs.free_blocks(sb)

check(empty == free_by_bits(sb), "a fresh disk's free count is its bitmap's")
check(empty < sb.blocks - sb.data_at,
      "and the directories mkfs made are not counted as free")

-- Nine thousand bytes is three blocks, and nothing else: the entry goes into
-- the root's directory block, which has room.
assert(kfs.store(sb, "/nine", string.rep("n", 9000), 1))
check(kfs.free_blocks(sb) == empty - 3, "a file of three blocks takes three")

assert(kfs.unlink(sb, "/nine"))
check(kfs.free_blocks(sb) == empty, "and gives them back when it goes")

-- The ThinkPad's disk in miniature: most of it filled from outside.
assert(kfs.store(sb, "/wad", string.rep("w", 2 * 1024 * 1024 + 1), 1))
check(kfs.free_blocks(sb) == empty - 513,
      "two megabytes and a byte is 513 blocks gone")
check(kfs.free_blocks(sb) == free_by_bits(sb),
      "and the count agrees with every bit of the bitmap")

--
-- A disk that ends partway through a bitmap byte, and a bitmap that says a
-- block past the end is free. `mkfs` never writes that; a damaged disk could,
-- and the count must not believe it.
--
-- 1021 blocks: byte 127 holds blocks 1016 to 1023, so bits 0-4 are the disk
-- and bits 5-7 are not. Byte 200 is wholly past the end.
--
disk = {}
disk_changed()                            -- behind kfs's back

local odd = assert(kfs.mkfs(8 * 1021, 1))

odd = assert(kfs.mount())

local counted = kfs.free_blocks(odd)

check(odd.blocks == 1021 and counted == free_by_bits(odd),
      "a disk of 1021 blocks counts to its last block")

local map = kfs.read_block(odd.bitmap_at)

map = map:sub(1, 127) .. string.char(map:byte(128) & 0x1f)
      .. map:sub(129, 200) .. "\0" .. map:sub(202)
assert(#map == kfs.BLOCK and kfs.write_block(odd.bitmap_at, map))

check(kfs.free_blocks(odd) == counted,
      "a block past the end of the disk is never free, whatever the bitmap says")

--------------------------------------------------------------------------
-- A name is found whatever its case, and keeps the case it was given
-- (`roadmap.md` 6s, Diego: "it doesnet make sense to have case
-- sensitiveness in this day and age").
--------------------------------------------------------------------------

sb = fresh()

-- Not `/Home`: a fresh disk has `/Home`, and so, now, has that too.

kfs.mkdir(sb, "/Work", 1)
kfs.store(sb, "/Work/Notes.txt", "first", 1)

local function names(path)
  return table.concat(kfs.list(sb, path) or {}, ",")
end

-- What is in the file at `path`, or nil where there is none - so a check
-- that finds nothing fails with its sentence rather than stopping the run.
local function contents(path)
  local _, node = kfs.find(sb, path)

  return type(node) == "table" and kfs.read_file(sb, node) or nil
end

check(contents("/work/notes.TXT") == "first",
      "a file is found whatever the case of its path")
check(names("/WORK") == "Notes.txt", "a listing gives the name as it was made")

kfs.store(sb, "/work/NOTES.TXT", "second", 2)
check(names("/Work") == "Notes.txt"
      and contents("/Work/Notes.txt") == "second",
      "writing it in another case replaces the file and keeps its name")

check(kfs.mkdir(sb, "/WORK", 3) == nil, "a directory in another case is taken")

kfs.store(sb, "/Work/Other.txt", "other", 3)
check(kfs.rename(sb, "/work/other.txt", "NOTES.txt") == nil,
      "a rename onto another file's name in another case is refused")
check(kfs.rename(sb, "/work/other.txt", "OTHER.txt") == true
      and names("/Work") == "Notes.txt,OTHER.txt",
      "a rename to its own name in another case changes its spelling")

kfs.mkdir(sb, "/Work/Docs", 4)
check(kfs.rename(sb, "/WORK/OTHER.TXT", "/work/docs/Moved.txt") == true
      and names("/Work/Docs") == "Moved.txt",
      "a rename across directories finds both whatever their case")

check(kfs.spelled(sb, "/WORK/docs/moved.TXT") == "/Work/Docs/Moved.txt"
      and kfs.spelled(sb, "/work/DOCS/New.txt") == "/Work/Docs/New.txt"
      and kfs.spelled(sb, "/work/docs/MOVED.txt", true) == "/Work/Docs/MOVED.txt",
      "a path spelled as the disk has it, a new last name kept as given")

check(kfs.unlink(sb, "/WORK/NOTES.TXT") == true and names("/Work") == "Docs",
      "a file is removed whatever the case it is named in")

--------------------------------------------------------------------------
-- **Names with spaces in them** (`testing.md` 18.414): a folder and a file
-- each with one, and a name with a curly apostrophe in UTF-8 as macOS names
-- a share - made, listed, read, renamed and deleted, whole. Nothing in the
-- format splits or trims a name; this is what says so.
--------------------------------------------------------------------------

do
  local folder = "/My Pictures"
  local own = "/diego’s Public Folder"

  check(kfs.mkdir(sb, folder, 5) == true and kfs.mkdir(sb, own, 5) == true,
        "a folder with a space in its name is made")
  kfs.store(sb, folder .. "/sea photo.png", "sea", 5)
  kfs.store(sb, own .. "/ a b  .txt", "spaced", 5)

  check(names(folder) == "sea photo.png" and names(own) == " a b  .txt",
        "a listing gives each name whole, spaces at its ends included: "
        .. names(folder) .. " | [" .. names(own) .. "]")
  check(contents("/my pictures/SEA PHOTO.png") == "sea"
        and contents(own .. "/ a b  .txt") == "spaced",
        "a file with spaces in its path is read, whatever the case")
  check(kfs.rename(sb, folder .. "/sea photo.png", "the sea, at noon.png") == true
        and names(folder) == "the sea, at noon.png",
        "a rename to a name with spaces and a comma keeps it whole")
  check(kfs.rename(sb, folder .. "/the sea, at noon.png", own .. "/sea again.png") == true
        and contents(own .. "/sea again.png") == "sea",
        "a rename across folders with spaces in their names")
  check(kfs.rename(sb, own, "/Shared Folder") == true
        and names("/Shared Folder") == " a b  .txt,sea again.png",
        "a folder with a space in its name is renamed")
  check(kfs.unlink(sb, "/Shared Folder/sea again.png") == true
        and kfs.unlink(sb, "/Shared Folder/ a b  .txt") == true
        and kfs.unlink(sb, "/Shared Folder") == true
        and kfs.unlink(sb, folder) == true
        and kfs.find(sb, "/Shared Folder") == nil,
        "files and folders with spaces in their names are deleted")
end

--------------------------------------------------------------------------
-- A file's time: a date, when there was a clock (`roadmap.md` 6za step b).
--------------------------------------------------------------------------

do
  local sept27 = 1790532000                  -- 27 September 2026, 18:00 UTC

  check(kfs.modified({ mtime = kfs.stamp(sept27) }) == sept27,
        "a dated stamp gives its second back")

  check(kfs.modified({ mtime = kfs.stamp(sept27, 3) }) == sept27
        and kfs.stamp(sept27, 3) > kfs.stamp(sept27, 2)
        and kfs.stamp(sept27 + 1, 0) > kfs.stamp(sept27, 65535),
        "the writes of one second stay in order and apart, and the next "
        .. "second comes after all of them")

  -- A count from some boot is no date, however date-like its size: on the
  -- ARM board 29 seconds of uptime is 1.8 billion, which as seconds is 2027.
  check(kfs.modified({ mtime = 1812500000 }) == nil
        and kfs.modified({ mtime = 0 }) == nil
        and kfs.modified({}) == nil,
        "a count since boot, a zero and nothing are no date")

  local _, err = kfs.store(sb, "/dated.txt", "when", kfs.stamp(sept27, 7))
  local _, node = kfs.find(sb, "/dated.txt")

  check(err == nil and node and kfs.modified(node) == sept27,
        "a file stored with a dated stamp reads its date back off the disk")
end

--------------------------------------------------------------------------
-- **A file in more pieces than an inode holds** (`docs/diskfs.md`, *No
-- limit*, G1). The M700's /Home, 8 October, refused a 23 MB image as "too
-- fragmented for 12 extents" with 261 MB free. Here a disk is cut into a
-- thousand one-block holes, and a file of 1300 blocks goes into them: some
-- six hundred pieces - eleven in its inode and the rest in a chain of two
-- extent blocks - read back whole, and every block given back when it goes.
--------------------------------------------------------------------------

do
  disk = {}
  disk_changed()
  assert(kfs.mkfs(32768 * 8, 1))           -- 128 MB, 2048 inodes
  local big_sb = assert(kfs.mount())

  for i = 1, 1200 do
    assert(kfs.store(big_sb, "/f" .. i, string.rep("x", 100), 1))
  end

  for i = 1, 1200, 2 do assert(kfs.unlink(big_sb, "/f" .. i)) end

  local before = kfs.free_blocks(big_sb)
  local body = {}

  for i = 1, 1300 do body[i] = string.char(i % 251) .. string.rep(string.char(i % 7 + 65), kfs.BLOCK - 1) end

  body = table.concat(body)

  local ok, why = kfs.store(big_sb, "/big", body, 1)
  check(ok, "a file into six hundred holes was refused: " .. tostring(why))

  local _, node = kfs.find(big_sb, "/big")

  check(node and node.extent_count and node.extent_count > 2 * 511 // 2 and #node.extents == 12
        and node.extents[12].count == 0 and node.extents[12].start > 0,
        ("its extents are not eleven in the inode and a chain after: %s in all, %s slots")
        :format(tostring(node and node.extent_count), tostring(node and #node.extents)))
  check(node and node.extent_count > 11 + 511,
        "the file did not need a second extent block, so the chain was not tested past one")
  check(node and kfs.read_file(big_sb, node) == body, "the file in pieces did not read back whole")
  check(node and kfs.read_range(big_sb, node, 700 * kfs.BLOCK + 5, 10)
          == body:sub(700 * kfs.BLOCK + 6, 700 * kfs.BLOCK + 15),
        "a window in the middle of the chain read wrong")

  -- Mounted again from the disk alone: the chain is on it, not in memory.
  local again = assert(kfs.mount())
  local _, node2 = kfs.find(again, "/big")
  check(node2 and kfs.read_file(again, node2) == body, "after a mount, the file in pieces read wrong")

  assert(kfs.unlink(again, "/big"))
  check(kfs.free_blocks(again) == before,
        ("deleting it gave back %d blocks of %d - the chain's too?")
        :format(kfs.free_blocks(again) - (before - 1300), 1300))
end

--------------------------------------------------------------------------
-- **Version 2: when a node was made** (13 October 2026; Diego: "Do the
-- created_at, modified_at change to the file system"). The inode's word at
-- offset 4 - a link count in version 1, written and never read - is the
-- second it was made, from the stamp it was made at; a version 1 disk is
-- read as it is and becomes version 2 by its superblock's word alone.
--------------------------------------------------------------------------

do
  local sb = fresh()
  local made = 1791900000                       -- 13 October 2026, in seconds

  check(sb.version == 2, "a disk made now is not kfs version 2: " .. tostring(sb.version))

  assert(kfs.store(sb, "/dated", "made then", kfs.stamp(made, 3)))
  local _, dated = kfs.find(sb, "/dated")
  check(dated and dated.created == made,
        "a file stored at a dated stamp did not keep that second as when it was made: "
        .. tostring(dated and dated.created))

  assert(kfs.store(sb, "/undated", "no clock", 1))
  local _, undated = kfs.find(sb, "/undated")
  check(undated and undated.created == 0, "a file stored with no date said when it was made")

  assert(kfs.mkdir(sb, "/folder", kfs.stamp(made + 60, 0)))
  local _, folder = kfs.find(sb, "/folder")
  check(folder and folder.created == made + 60, "a folder did not keep when it was made")

  -- Replaced later: still when it was first made, with a newer mtime.
  assert(kfs.store(sb, "/dated", "made again", kfs.stamp(made + 3600, 0)))
  local _, again = kfs.find(sb, "/dated")
  check(again and again.created == made and kfs.modified(again) == made + 3600,
        ("a file written over kept neither its making and its new change: made %s, modified %s")
        :format(tostring(again and again.created), tostring(again and kfs.modified(again))))
end

do
  -- A version 1 disk: the superblock's word 1, and an inode's link count 1
  -- where version 2 keeps its making.
  local sb = fresh()

  assert(kfs.store(sb, "/old", "from before", kfs.stamp(1791900000, 0)))
  local number, old = kfs.find(sb, "/old")

  old.created = 1
  assert(kfs.begin())
  assert(kfs.write_inode(sb, number, old))
  assert(kfs.commit(sb))
  disk[0] = disk[0]:sub(1, 4) .. string.pack("<I4", 1) .. disk[0]:sub(9)
  disk_changed()

  local v1 = kfs.mount()
  check(v1 and v1.version == 1, "a version 1 disk did not mount as one")

  local up = kfs.upgrade()
  check(up and up.version == 2 and string.unpack("<I4", disk[0], 5) == 2,
        "a version 1 disk was not made version 2 by its superblock")

  local _, still = kfs.find(up, "/old")
  check(still and still.created == 1 and kfs.read_file(up, still) == "from before",
        "upgrading rewrote an inode or lost a file's bytes")

  local again = kfs.upgrade()
  check(again and again.version == 2, "upgrading a version 2 disk did not leave it as it was")

  -- Version 3, from a format this does not know: refused.
  disk[0] = disk[0]:sub(1, 4) .. string.pack("<I4", 3) .. disk[0]:sub(9)
  disk_changed()
  check(not kfs.mount(), "a version 3 disk was mounted")
end


--------------------------------------------------------------------------
-- **A range of a file written** (`docs/diskfs.md`, *Writing at an offset*;
-- `docs/sharing.md` N14): the bytes at an offset, as a copy from another
-- computer sends them, a piece a transaction - held to the same bytes
-- written whole, and to the bitmap, so no piece leaks a block.
--------------------------------------------------------------------------

do
  local function body(n, seed)
    local t = {}
    for i = 1, n do t[i] = string.char((i * 31 + seed * 7) % 251) end
    return table.concat(t)
  end

  local function piece(sb, path, offset, bytes, create)
    assert(kfs.begin())
    local n, why = kfs.store_at(sb, path, offset, bytes, create ~= false, 1)
    if n then assert(kfs.commit(sb)) else kfs.rollback() end
    return n, why
  end

  local function read(sb, path)
    local _, node = kfs.find(sb, path)
    return node and kfs.read_file(sb, node)
  end

  -- In order: six pieces, none on a block's edge.
  sb = fresh()
  local whole = body(6 * 9973 + 17, 1)
  local before = kfs.free_blocks(sb)
  local at, ok = 0, true

  while at < #whole do
    local take = math.min(9973, #whole - at)
    ok = piece(sb, "/copied.bin", at, whole:sub(at + 1, at + take)) and ok
    at = at + take
  end

  check(ok and read(sb, "/copied.bin") == whole,
        "a file sent in six pieces reads back as the whole")
  local used = before - kfs.free_blocks(sb)
  check(used == (#whole + kfs.BLOCK - 1) // kfs.BLOCK,
        ("and holds its blocks and no more: %d for %d"):format(used, (#whole + kfs.BLOCK - 1) // kfs.BLOCK))
  check(kfs.free_blocks(sb) == free_by_bits(sb), "and the bitmap agrees with the count")

  -- Out of order: the last piece first, a gap of zeroes until it is filled.
  sb = fresh()
  local third = body(5000, 2)
  check(piece(sb, "/late.bin", 10000, third:sub(1, 2000)) ~= nil,
        "a piece past the end of a new file is written")
  local gap = read(sb, "/late.bin")
  check(gap and #gap == 12000 and gap:sub(1, 10000) == string.rep("\0", 10000),
        "and the gap before it reads as zeroes")
  piece(sb, "/late.bin", 0, third:sub(1, 5000))
  piece(sb, "/late.bin", 5000, third:sub(1, 5000))
  local filled = read(sb, "/late.bin")
  check(filled == third:sub(1, 5000) .. third:sub(1, 5000) .. third:sub(1, 2000),
        "and filled in, in any order, reads as the pieces laid down")

  -- The middle overwritten; the rest as it was.
  sb = fresh()
  local base = body(50000, 3)
  assert(kfs.begin()) assert(kfs.store(sb, "/doc", base, 1)) assert(kfs.commit(sb))
  local patch = string.rep("X", 9000)
  piece(sb, "/doc", 20001, patch)
  check(read(sb, "/doc") == base:sub(1, 20001) .. patch .. base:sub(29002),
        "the middle of a file written over, its ends untouched")
  check(kfs.free_blocks(sb) == free_by_bits(sb), "with the blocks replaced given back")

  -- The power, before a piece commits: the file as it was.
  local kept_free = kfs.free_blocks(sb)
  assert(kfs.begin())
  assert(kfs.store_at(sb, "/doc", 100, string.rep("Z", 30000), true, 2))
  kfs.rollback()
  local after = assert(kfs.mount())
  check(read(after, "/doc") == base:sub(1, 20001) .. patch .. base:sub(29002),
        "a piece cut off before its commit leaves the file as it was")
  check(kfs.free_blocks(after) == kept_free, "and every block it took still free")

  -- Two files a piece each in turn: many runs, a chain of them, rewritten.
  sb = fresh()
  local a, b = body(40 * 2 * kfs.BLOCK, 4), body(40 * 2 * kfs.BLOCK, 5)
  for i = 0, 39 do
    local off = i * 2 * kfs.BLOCK
    piece(sb, "/a.bin", off, a:sub(off + 1, off + 2 * kfs.BLOCK))
    piece(sb, "/b.bin", off, b:sub(off + 1, off + 2 * kfs.BLOCK))
  end
  local _, an = kfs.find(sb, "/a.bin")
  check(an and an.extent_count > kfs.EXTENTS,
        ("written in turn, a file has more runs than its inode holds: %d"):format(an and an.extent_count or -1))
  check(read(sb, "/a.bin") == a and read(sb, "/b.bin") == b, "and both read back whole")
  piece(sb, "/a.bin", 13 * kfs.BLOCK + 5, string.rep("M", 7 * kfs.BLOCK))
  check(read(sb, "/a.bin") == a:sub(1, 13 * kfs.BLOCK + 5) .. string.rep("M", 7 * kfs.BLOCK)
                                .. a:sub(20 * kfs.BLOCK + 6),
        "a range across its chained runs written over")
  check(read(sb, "/b.bin") == b, "and the other file untouched")
  check(kfs.free_blocks(sb) == free_by_bits(sb), "and no block lost or held twice")

  -- Cut: a size set, shorter and longer, the blocks past it given back.
  sb = fresh()
  local long = body(10 * kfs.BLOCK + 300, 6)
  assert(kfs.begin()) assert(kfs.store(sb, "/cut.bin", long, 1)) assert(kfs.commit(sb))
  local function cut(size)
    assert(kfs.begin())
    local n = kfs.store_at(sb, "/cut.bin", size, "", false, 1, true)
    if n then assert(kfs.commit(sb)) else kfs.rollback() end
    return n
  end
  cut(3 * kfs.BLOCK + 10)
  check(read(sb, "/cut.bin") == long:sub(1, 3 * kfs.BLOCK + 10), "a file cut shorter keeps its start")
  cut(5 * kfs.BLOCK)
  check(read(sb, "/cut.bin") == long:sub(1, 3 * kfs.BLOCK + 10) .. string.rep("\0", 2 * kfs.BLOCK - 10),
        "made longer again, what was cut away reads as zeroes, not the old bytes")
  cut(2 * kfs.BLOCK)
  local _, cn = kfs.find(sb, "/cut.bin")
  check(cn and cn.size == 2 * kfs.BLOCK and read(sb, "/cut.bin") == long:sub(1, 2 * kfs.BLOCK),
        "cut on a block's edge")
  cut(0)
  check(read(sb, "/cut.bin") == "", "cut to nothing")
  check(kfs.free_blocks(sb) == free_by_bits(sb), "and every block cut away given back")
  local kept = kfs.free_blocks(sb)
  assert(kfs.begin()) assert(kfs.store(sb, "/probe", "x", 1)) assert(kfs.commit(sb))
  check(kfs.free_blocks(sb) == kept - 1, "and the disk's count still true after")

  -- Refused: outside a transaction, and a file not there when not made.
  check(kfs.store_at(sb, "/a.bin", 0, "x", true, 3) == nil,
        "a range written outside a transaction is refused")
  check(piece(sb, "/nowhere.bin", 0, "x", false) == nil,
        "a range of a file that is not there, not to be made, is refused")
end

--------------------------------------------------------------------------
-- **A range written in place** (`docs/linux.md` L1b): a sandbox's disk, a
-- file whose blocks a guest writes over again and again. Laid over the
-- blocks the file has - only those written, none taken, its extents, size
-- and time as they were - and refused past its end, with nothing written.
-- And a gap written with a buffer of zeroes many blocks a call, which is
-- how a guest's disk of gigabytes is made.
--------------------------------------------------------------------------

do
  local function body(n, seed)
    local t = {}
    for i = 1, n do t[i] = string.char((i * 37 + seed * 11) % 251) end
    return table.concat(t)
  end

  sb = fresh()
  local image = body(400000, 5)
  assert(kfs.begin()) assert(kfs.store(sb, "/disk.img", image, 1)) assert(kfs.commit(sb))
  local _, before = kfs.find(sb, "/disk.img")
  local free = kfs.free_blocks(sb)
  local mine = {}

  for _, e in ipairs(before.extents) do
    for b = e.start, e.start + e.count - 1 do mine[b] = true end
  end

  written = {}
  local patch = body(20000, 9)
  check(kfs.place_at(sb, "/disk.img", 5000, patch) ~= nil,
        "a range written in place, across blocks and off their edges")

  local _, after = kfs.find(sb, "/disk.img")
  check(kfs.read_file(sb, after) == image:sub(1, 5000) .. patch .. image:sub(25001),
        "and the file reads back with the range laid over it")

  local others, count = 0, 0
  for b in pairs(written) do
    count = count + 1
    if not mine[b] then others = others + 1 end
  end
  check(others == 0 and count == 6,
        ("and only its own six blocks were written: %d, %d of them not its"):format(count, others))

  local same = #after.extents == #before.extents and after.size == before.size
               and after.mtime == before.mtime
  for i, e in ipairs(before.extents) do
    same = same and after.extents[i].start == e.start and after.extents[i].count == e.count
  end
  check(same and kfs.free_blocks(sb) == free,
        "and its extents, size and time are as they were, no block taken")

  written = {}
  check(kfs.place_at(sb, "/disk.img", 399999, "ab") == nil and next(written) == nil,
        "a range reaching past the end is refused, and nothing written")
  check(kfs.place_at(sb, "/nowhere.img", 0, "x") == nil,
        "a range of a file that is not there is refused")

  -- The gap, with zeroes many blocks a call and without.
  local function grow(n)
    sb = fresh()
    kfs.zeros(n)
    write_calls = 0
    assert(kfs.begin())
    assert(kfs.store_at(sb, "/grown.img", 2 * 1024 * 1024, "", true, 1, true))
    assert(kfs.commit(sb))
    local calls = write_calls
    local _, node = kfs.find(sb, "/grown.img")
    local bytes = node and kfs.read_file(sb, node)
    kfs.zeros(0)
    return calls, bytes
  end

  local with, zeroed = grow(16)
  local without, plain = grow(0)
  check(zeroed == string.rep("\0", 2 * 1024 * 1024) and plain == zeroed,
        "a file grown to 2 MB reads as zeroes, with the buffer and without")
  check(with * 8 < without,
        ("and the buffer writes the gap in far fewer calls: %d against %d"):format(with, without))
end

--------------------------------------------------------------------------
-- **Grouped commits** (`docs/diskfs.md`, *Grouped commits*; Diego, 15
-- November 2026): many operations in one transaction, a step each, and one
-- commit for them all - the journal written once rather than once an
-- operation. A step that fails is taken back alone: the steps before it
-- stay, the blocks it changed are as they were, the runs it freed are not.
--------------------------------------------------------------------------

do
  sb = fresh()

  -- What the journal's header is written for: twice a commit.
  local function header_writes(f)
    written = {}
    f()
    return written[sb.journal_at] or 0
  end

  local alone = header_writes(function()
    for i = 1, 6 do
      assert(kfs.begin())
      assert(kfs.store(sb, "/alone-" .. i, "a" .. i, 1))
      assert(kfs.commit(sb))
    end
  end)

  local grouped = header_writes(function()
    for i = 1, 6 do
      assert(kfs.step(sb))
      assert(kfs.store(sb, "/grouped-" .. i, "g" .. i, 1))
    end
    assert(kfs.commit(sb))
  end)

  check(alone == 12 and grouped == 2,
        ("six operations in one group write the journal's header twice, "
         .. "as one does (%d), not twelve times (%d)"):format(grouped, alone))

  local whole = true
  for i = 1, 6 do
    whole = whole and contents("/grouped-" .. i) == "g" .. i
  end
  check(whole, "and every one of the six is there after the commit")

  local again = assert(kfs.mount())
  sb = again
  whole = true
  for i = 1, 6 do
    whole = whole and contents("/grouped-" .. i) == "g" .. i
  end
  check(whole, "and after a mount: the group reached the disk")

  -- A step taken back, when it rewrote a block a step before it held: the
  -- root's directory, held by the first and changed again by the second.
  sb = fresh()
  local free_before = kfs.free_blocks(sb)
  assert(kfs.step(sb))
  assert(kfs.store(sb, "/kept-step", string.rep("k", 2 * kfs.BLOCK), 1))
  local free_after_first = kfs.free_blocks(sb)
  assert(kfs.step(sb))
  assert(kfs.store(sb, "/undone-step", string.rep("u", 3 * kfs.BLOCK), 1))
  assert(kfs.mkdir(sb, "/undone-dir", 1))
  kfs.step_undo()
  check(contents("/kept-step") == string.rep("k", 2 * kfs.BLOCK)
        and contents("/undone-step") == nil and not kfs.find(sb, "/undone-dir"),
        "a step undone takes back its file and folder, and the step before it stays")
  check(kfs.free_blocks(sb) == free_after_first,
        "and gives back the blocks it took, in the group's bitmap")
  assert(kfs.commit(sb))
  sb = assert(kfs.mount())
  check(contents("/kept-step") == string.rep("k", 2 * kfs.BLOCK)
        and not kfs.find(sb, "/undone-step") and not kfs.find(sb, "/undone-dir"),
        "and on the disk after the commit: the first step and nothing of the second")
  check(kfs.free_blocks(sb) == free_before - 2,
        "with the first step's two blocks used and no more")

  -- A step that freed, undone: what it freed is still the file's.
  assert(kfs.begin())
  assert(kfs.store(sb, "/goes", string.rep("g", 4 * kfs.BLOCK), 1))
  assert(kfs.store(sb, "/stays", string.rep("s", 4 * kfs.BLOCK), 1))
  assert(kfs.commit(sb))
  local free_both = kfs.free_blocks(sb)
  assert(kfs.step(sb))
  assert(kfs.unlink(sb, "/goes"))
  assert(kfs.step(sb))
  assert(kfs.unlink(sb, "/stays"))
  kfs.step_undo()
  assert(kfs.commit(sb))
  sb = assert(kfs.mount())
  check(not kfs.find(sb, "/goes") and contents("/stays") == string.rep("s", 4 * kfs.BLOCK),
        "a removal undone leaves the file, and the one before it is gone")
  check(kfs.free_blocks(sb) == free_both + 4,
        "and only the removed file's four blocks are free")

  -- The power, in the middle of a group: nothing of it, and nothing lost.
  local free_steady = kfs.free_blocks(sb)
  assert(kfs.step(sb))
  assert(kfs.store(sb, "/stays", string.rep("n", 5 * kfs.BLOCK), 2))
  assert(kfs.step(sb))
  assert(kfs.store(sb, "/never", "x", 2))
  kfs.rollback()
  sb = assert(kfs.mount())
  check(kfs.recover(sb) == 0 and contents("/stays") == string.rep("s", 4 * kfs.BLOCK)
        and not kfs.find(sb, "/never") and kfs.free_blocks(sb) == free_steady,
        "a power cut before a group's commit leaves the disk as the last commit made it")

  -- A step that does not fit beside the others: refused, taken back, the
  -- rest committed, and the step again alone. A hundred blocks a step,
  -- written straight, so the group's room - the journal's, 254 blocks -
  -- runs out on the third.
  sb = fresh()
  local function fill(step, from)
    for b = 0, 99 do
      local ok, why = kfs.write_block(from + b, string.rep(string.char(64 + step), 64))
      if not ok then return nil, why end
    end
    return true
  end
  local base = sb.data_at + 200
  assert(kfs.step(sb)); assert(fill(1, base))
  assert(kfs.step(sb)); assert(fill(2, base + 100))
  assert(kfs.step(sb))
  local ok, why = fill(3, base + 200)
  local refused = not ok and why == "more blocks changed than the journal can hold"
  kfs.step_undo()
  local held_then = kfs.held()
  assert(kfs.commit(sb))
  assert(kfs.step(sb))
  local retried = fill(3, base + 200)
  assert(kfs.commit(sb))
  local function first(b)
    local block = kfs.read_block(b)
    return block and block:sub(1, 1)
  end
  check(refused and held_then == 200 and retried
        and first(base) == "A" and first(base + 199) == "B" and first(base + 299) == "C",
        ("a step too big for the group's room is refused (%s), taken back to the "
         .. "200 blocks before it (%s), the group committed, and it fits alone")
        :format(tostring(why), tostring(held_then)))
end

--------------------------------------------------------------------------
-- **SQLite's shape, in long groups** (`testing.md` 18.836): a database
-- written a page at a time where it already is, and a journal made, written
-- and removed for every transaction - every operation a step, committed
-- when the group holds half the journal, as `diskfs` does. Freed blocks are
-- not handed out again until their group commits; what is read after a
-- mount has to be what was written. And a step refused because the disk
-- is full is tried again after a commit, which gives back what the group
-- freed - as one refused for the journal's room is.
--------------------------------------------------------------------------

do
  sb = fresh()
  local PAGE = 1024
  local model = {}                  -- the database, as it should read
  local seed = 7

  local function rand(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed % n
  end

  local function step(f)
    assert(kfs.step(sb))
    local ok, why = f()
    if not ok then
      kfs.step_undo()
      if why == "more blocks changed than the journal can hold" or why == "the disk is full" then
        assert(kfs.commit(sb)); assert(kfs.step(sb))
        assert(f())
      else
        error(why)
      end
    end
    if kfs.held() >= 127 then assert(kfs.commit(sb)) end
  end

  for txn = 1, 120 do
    if txn % 10 == 0 then assert(kfs.commit(sb)) end      -- the group's second
    local journal = "/db-journal"
    step(function() return kfs.store_at(sb, journal, 0, string.rep("j", 512 + rand(6000)), true, 1) end)
    for _ = 1, 1 + rand(6) do
      local page = rand(48)
      local bytes = string.char(65 + rand(26)):rep(PAGE)
      step(function() return kfs.store_at(sb, "/db", page * PAGE, bytes, true, 1) end)
      model[page] = bytes
    end
    step(function() return kfs.unlink(sb, journal) end)
  end
  assert(kfs.commit(sb))

  sb = assert(kfs.mount())
  local whole = contents("/db") or ""
  local same = true
  for page, bytes in pairs(model) do
    same = same and whole:sub(page * PAGE + 1, (page + 1) * PAGE) == bytes
  end
  check(same and not kfs.find(sb, "/db-journal"),
        "a database rewritten in place and a journal made and removed 120 times, "
        .. "in groups, reads back as written after a mount")
end

--------------------------------------------------------------------------
-- A file rewritten and appended to over many steps of one group stays in
-- few pieces. Each rewrite is copy-on-write: new blocks, the old freed.
-- When nothing a step freed could be handed out before the commit, a
-- page rewritten in the group the page was made in left a hole the next
-- allocation stepped over, and SQLite's database on a disk ended in 1317
-- pieces where it had 26 - every read of it a walk of a chain, speedtest1
-- five times slower (`testing.md` 18.836). A block the group itself made,
-- freed by an earlier step, is given back at the next step: the last
-- commit never held it.
--------------------------------------------------------------------------

do
  local PAGE = 4096

  -- The same writes either way: committed one at a time, or in one group.
  local function grow(grouped)
    sb = fresh()
    local model, made = {}, 1

    assert(kfs.step(sb))
    assert(kfs.store_at(sb, "/grown", 0, ("a"):rep(PAGE), true, 1))
    model[0] = ("a"):rep(PAGE)

    for round = 1, 200 do
      if not grouped then assert(kfs.commit(sb)) end
      assert(kfs.step(sb))
      local page
      if round % 3 == 0 then
        page, made = made, made + 1
      else
        page = (round * 7) % made
      end
      local bytes = string.char(65 + round % 26):rep(PAGE)
      local ok, why = kfs.store_at(sb, "/grown", page * PAGE, bytes, true, 1)
      if not ok then
        kfs.step_undo()
        assert(kfs.commit(sb)); assert(kfs.step(sb))
        assert(kfs.store_at(sb, "/grown", page * PAGE, bytes, true, 1), why)
      end
      model[page] = bytes
    end
    assert(kfs.commit(sb))

    sb = assert(kfs.mount())
    local _, node = kfs.find(sb, "/grown")
    local whole = contents("/grown") or ""
    local same = #whole == made * PAGE
    for page, bytes in pairs(model) do
      same = same and whole:sub(page * PAGE + 1, (page + 1) * PAGE) == bytes
    end
    return same, type(node) == "table" and node.extent_count or -1
  end

  local alone_same, alone = grow(false)
  local group_same, grouped = grow(true)
  check(alone_same and group_same, "a file rewritten and appended to over 200 "
        .. "steps reads back as written, committed one by one and in one group")
  check(grouped >= 1 and grouped <= alone,
        ("a file rewritten and appended to over 200 steps of one group is in %d "
         .. "pieces, and in %d committed one by one: what the group made and an "
         .. "earlier step freed is not being handed out again"):format(grouped, alone))
end

--------------------------------------------------------------------------
-- A ported program's write over a file, inside it, goes where the file's
-- blocks already are (`kfs_overwrite`, `DISK_OVER`; Diego, 15 November
-- 2026): no block taken, no piece added, the bytes there, the file's time
-- set. Past the end it is refused, and written anew by its caller. SQLite
-- rewrites 1 KB pages inside 4 KB blocks, and written anew inside a group
-- each block ended somewhere of its own (`testing.md` 18.836).
--------------------------------------------------------------------------

do
  sb = fresh()
  local PAGE, BLOCKS = 1024, 64
  local model = {}
  assert(kfs.step(sb))
  assert(kfs.store_at(sb, "/over.db", 0, ("z"):rep(BLOCKS * 4096), true, 1))
  assert(kfs.commit(sb))
  local free = kfs.free_blocks(sb)
  local seed = 5

  for round = 1, 600 do
    seed = (seed * 1103515245 + 12345) % 2147483648
    local page = seed % (BLOCKS * 4)
    local bytes = string.char(65 + round % 26):rep(PAGE)
    assert(kfs.step(sb))
    assert(kfs.overwrite(sb, "/over.db", page * PAGE, bytes, kfs.stamp(1763200000 + round)))
    model[page] = bytes
    if round % 50 == 0 then assert(kfs.commit(sb)) end
  end

  assert(kfs.step(sb))
  local past, why = kfs.overwrite(sb, "/over.db", BLOCKS * 4096 - 10, ("p"):rep(20))
  local none = kfs.overwrite(sb, "/not-there.db", 0, "x")
  kfs.step_undo()
  kfs.commit(sb)

  sb = assert(kfs.mount())
  local _, node = kfs.find(sb, "/over.db")
  local whole = contents("/over.db") or ""
  local same = #whole == BLOCKS * 4096
  for page, bytes in pairs(model) do
    same = same and whole:sub(page * PAGE + 1, (page + 1) * PAGE) == bytes
  end
  check(same, "600 pages written over a file, in groups, read back as written after a mount")
  check(node.extent_count == 1 and kfs.free_blocks(sb) == free,
        ("a file written over 600 times is in %d pieces, and %d blocks were taken: "
         .. "an overwrite inside a file goes where its blocks are")
          :format(node.extent_count, free - kfs.free_blocks(sb)))
  check(kfs.modified(node) == 1763200600, "an overwrite sets the file's time")
  check(past == nil and why ~= nil and none == nil
          and #whole == BLOCKS * 4096 and whole:sub(-10) ~= ("p"):rep(10),
        "an overwrite reaching past the file's end, or of no file, is refused and writes nothing")
end

--
-- A block a group held a write for, given back and used again in the same
-- group: the held write must not cover what is there now.
--
do
  local function attrs(path, bytes)
    local number, node = kfs.find(sb, path)
    assert(kfs.write_attrs(sb, number, node, bytes))
  end
  local function step(work)
    assert(kfs.step(sb))
    work()
  end

  sb = fresh()
  step(function() assert(kfs.store(sb, "/a", "a", 1)) end)
  step(function() attrs("/a", { old = ("old"):rep(100) }) end)
  step(function() attrs("/a", {}) end)
  step(function() assert(kfs.store(sb, "/b", ("b"):rep(3 * kfs.BLOCK), 1)) end)
  local before = contents("/b") == ("b"):rep(3 * kfs.BLOCK)
  assert(kfs.commit(sb))
  sb = assert(kfs.mount())
  check(before and contents("/b") == ("b"):rep(3 * kfs.BLOCK),
        "a file written where a cleared attribute was reads back, before the commit and after")

  sb = fresh()
  assert(kfs.mkdir(sb, "/d", 1))
  for n = 1, 60 do
    step(function() assert(kfs.store(sb, ("/d/a file with a rather long name %02d"):format(n), "x", 1)) end)
    step(function() attrs(("/d/a file with a rather long name %02d"):format(n), { kind = "page" }) end)
  end
  step(function() attrs("/d/a file with a rather long name 60", {}) end)
  step(function() assert(kfs.unlink(sb, "/d/a file with a rather long name 01")) end)
  assert(kfs.commit(sb))
  sb = assert(kfs.mount())
  check(#(kfs.list(sb, "/d") or {}) == 59, "a folder a file was deleted from lists the other 59")

  -- Two thousand steps drawn at random, in groups of up to forty, against
  -- what each file should hold.
  local seed = 7
  local function draw(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed // 65536 % n
  end

  sb = fresh()
  local model, wrong, free = {}, 0, kfs.free_blocks(sb)

  local miscounted, misplaced = 0, 0

  for n = 1, 2000 do
    local path = "/r" .. draw(30)
    local what = model[path] and draw(4) or 0

    step(function()
      if what == 0 then
        local bytes = string.char(97 + draw(26)):rep(1 + draw(3 * kfs.BLOCK))
        assert(kfs.store(sb, path, bytes, n))
        model[path] = { bytes = bytes, attrs = model[path] and model[path].attrs or "" }
      elseif what == 3 then
        assert(kfs.unlink(sb, path))
        model[path] = nil
      else
        model[path].attrs = what == 1 and ("k"):rep(1 + draw(200)) or ""
        attrs(path, model[path].attrs ~= "" and { k = model[path].attrs } or {})
      end
    end)

    if n % 40 == 0 then
      assert(kfs.commit(sb))
      sb = assert(kfs.mount())
      for at, one in pairs(model) do
        local number, node = kfs.find(sb, at)
        if not number or contents(at) ~= one.bytes
           or ((kfs.read_attrs(sb, node) or {}).k or "") ~= one.attrs then
          wrong = wrong + 1
        end
      end
    end

    -- The free blocks as counted along the way, and out of the bitmap again.
    if n % 7 == 0 then
      local counted = kfs.free_blocks(sb)

      disk_changed()
      if kfs.free_blocks(sb) ~= counted then miscounted = miscounted + 1 end

      -- Asked in a step undone, so neither look takes anything.
      kfs.step(sb)
      local kept = kfs.alloc_inode(sb)
      kfs.step_undo()
      disk_changed()
      kfs.step(sb)
      if kfs.alloc_inode(sb) ~= kept then misplaced = misplaced + 1 end
      kfs.step_undo()
    end
  end

  check(miscounted == 0, ("the free blocks counted as they change are the bitmap's: %d times "
                          .. "they were not"):format(miscounted))
  check(misplaced == 0, ("the first free inode kept is the table's: %d times it was not"):format(misplaced))

  check(wrong == 0, ("2000 steps at random, in groups, leave every file and its attributes "
                     .. "as written: %d were wrong"):format(wrong))
  for path in pairs(model) do step(function() assert(kfs.unlink(sb, path)) end) end
  assert(kfs.commit(sb))
  check(kfs.free_blocks(sb) == free, "and with all of them removed every block is free again")
end

--
-- **The full parts of a large disk are not read for each small file.** A
-- bitmap block describes 128 MB, and a new file's place is looked for from
-- the first: on a disk half used that was a read for each full one.
--
do
  disk = {}
  disk_changed()
  SECTORS = 2 * 1024 * 1024 * 2          -- 2 GB, 16 bitmap blocks

  local sb = assert(kfs.mkfs(SECTORS, 1))
  local full = 14 * 32768

  while full > 0 do
    local _, got = assert(kfs.alloc_run(sb, full))
    full = full - got
  end

  disk_changed()

  local function cost(name)
    local before = reads
    assert(kfs.store(sb, name, "small", 1))
    return reads - before
  end

  local first, second = cost("/one"), cost("/two")

  check(first - second >= 13, ("the full parts are read once: %d reads, then %d"):format(first, second))
  local before = reads
  local free = kfs.free_blocks(sb)
  check(reads - before <= 2, ("the room left is known without the bitmap: %d reads"):format(reads - before))
  disk_changed()
  check(kfs.free_blocks(sb) == free, "and is what the bitmap says")

  -- The same for the inode table, which was read from its start for each
  -- new file: here two thousand files are in it.
  for n = 1, 2000 do
    if n % 100 == 1 then assert(kfs.mkdir(sb, ("/d%d"):format(n // 100), 1)) end
    assert(kfs.store(sb, ("/d%d/%d"):format((n - 1) // 100, n), "x", 1))
  end

  disk_changed()
  first, second = cost("/three"), cost("/four")
  check(first - second >= 60, ("the inodes in use are read once: %d reads, then %d"):format(first, second))

  -- The lowest free one is still what a new file takes.
  local taken = kfs.find(sb, "/d3/305")
  assert(kfs.unlink(sb, "/d3/305"))
  assert(kfs.store(sb, "/five", "x", 1))
  check(kfs.find(sb, "/five") == taken, "an inode given back below the others is the next one taken")

  -- Three taken in one step and the step undone: the first is free again.
  assert(kfs.step(sb))
  for n = 1, 3 do assert(kfs.store(sb, "/undone" .. n, "x", 1)) end
  taken = kfs.find(sb, "/undone1")
  kfs.step_undo()
  assert(kfs.store(sb, "/six", "x", 1))
  check(kfs.find(sb, "/six") == taken, "inodes taken in a step undone are the next ones taken")
end

--------------------------------------------------------------------------

if failed > 0 then
  print(("\nFAIL: %d of %d checks on the format failed (kfs.c%s).")
        :format(failed, passed + failed,
                cache and ", through the block cache" or ""))
  os.exit(1)
end

print(("PASS: %d checks on the filesystem format, on this machine (kfs.c%s).")
      :format(passed, cache and ", through the block cache" or ""))
