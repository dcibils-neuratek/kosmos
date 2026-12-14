-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a Windows executable says about itself (`docs/windows.md` 2.4): its
-- processor, whether it is a program or a library, and the name, company
-- and version in its version resource. Pure Lua over a function that
-- gives bytes at an offset, so the host tests it; `pe.read` is the door
-- programs use, over the file read into a region.
--
--   local p = pe.read(path)
--   p.arch      "x86", "x86-64", "ARM64" or "ARM"
--   p.dll, p.gui, p.dotnet
--   p.name      the version resource's FileDescription, else ProductName
--   p.product, p.company, p.version
--   pe.runs_on(p.arch, cpu)   whether this machine's Wine can run it

local pe = {}

local MACHINES = { [0x014c] = "x86", [0x8664] = "x86-64", [0xaa64] = "ARM64",
                   [0x01c4] = "ARM", [0xa641] = "ARM64" }

local RT_VERSION = 16

-- Little-endian integers and UTF-16 text through `get(at, n)`, which
-- returns `n` bytes from offset `at`, or fewer at the end.
local function reader(get)
  local r = {}

  function r.u16(at) local s = get(at, 2) return #s == 2 and (string.unpack("<I2", s)) or nil end
  function r.u32(at) local s = get(at, 4) return #s == 4 and (string.unpack("<I4", s)) or nil end

  -- UTF-16LE text from `at`, `units` long or to its nul, as UTF-8.
  function r.text(at, units)
    local s = get(at, (units or 260) * 2)
    local out = {}

    for i = 1, #s - 1, 2 do
      local c = string.unpack("<I2", s, i)
      if c == 0 then break end
      out[#out + 1] = utf8.char(c)
    end

    return table.concat(out)
  end

  return r
end

local function align4(n) return (n + 3) & ~3 end

-- The version resource's strings and fixed version, from the block at
-- `at`, `len` bytes long: { FileDescription = ..., version = "1.2.3.4" }.
local function version_info(r, at, len, out)
  local stop = at + len

  while at + 6 <= stop do
    local length, vlen, kind = r.u16(at), r.u16(at + 2), r.u16(at + 4)

    if not length or length < 6 then break end

    local key = r.text(at + 6, 64)
    local value = align4(at + 6 + (#key + 1) * 2)
    local children = value

    if key == "VS_VERSION_INFO" then
      if r.u32(value) == 0xfeef04bd then
        local ms, ls = r.u32(value + 8), r.u32(value + 12)
        out.version = ("%d.%d.%d.%d"):format(ms >> 16, ms & 0xffff, ls >> 16, ls & 0xffff)
      end
      children = align4(value + vlen)
    elseif kind == 1 and vlen > 0 then
      out[key] = r.text(value, vlen)
      children = stop
    end

    if children < at + length then version_info(r, children, at + length - children, out) end
    at = align4(at + length)
  end

  return out
end

-- The facts of the executable whose bytes `get(at, n)` gives, or nil and
-- why.
function pe.parse(get)
  local r = reader(get)

  if get(0, 2) ~= "MZ" then return nil, "not a Windows program" end

  local nt = r.u32(0x3c)

  if not nt or get(nt, 4) ~= "PE\0\0" then return nil, "not a Windows program" end

  local machine, sections, opt_size, flags = r.u16(nt + 4), r.u16(nt + 6), r.u16(nt + 20), r.u16(nt + 22)
  local opt = nt + 24
  local magic = r.u16(opt)

  if not machine or (magic ~= 0x10b and magic ~= 0x20b) then return nil, "a damaged Windows program" end

  local dirs = opt + (magic == 0x20b and 112 or 96)
  local count = r.u32(dirs - 4) or 0
  local out = { arch = MACHINES[machine] or ("machine %04x"):format(machine),
                bits = magic == 0x20b and 64 or 32,
                dll = flags & 0x2000 ~= 0,
                gui = r.u16(opt + 68) == 2,
                dotnet = count > 14 and (r.u32(dirs + 14 * 8) or 0) ~= 0 }

  -- A relative address made an offset in the file, through the sections.
  local table_at = opt + opt_size

  local function offset(rva)
    for i = 0, sections - 1 do
      local s = table_at + i * 40
      local va, vsize, raw = r.u32(s + 12), r.u32(s + 8), r.u32(s + 20)

      if va and rva >= va and rva < va + math.max(vsize, r.u32(s + 16)) then return rva - va + raw end
    end
  end

  local root = count > 2 and offset(r.u32(dirs + 2 * 8) or 0)

  -- The first data entry under `dir`, following the first entry of each
  -- level, or the entry whose id is `id` at the top.
  local function first(dir, id, depth)
    local named, ids = r.u16(dir + 12) or 0, r.u16(dir + 14) or 0

    for i = 0, named + ids - 1 do
      local e = dir + 16 + i * 8
      local name, to = r.u32(e), r.u32(e + 4)

      if not id or name == id then
        if to & 0x80000000 ~= 0 then
          if depth < 3 then return first(root + (to & 0x7fffffff), nil, depth + 1) end
        else
          return root + to
        end
      end
    end
  end

  local entry = root and first(root, RT_VERSION, 1)
  local at = entry and offset(r.u32(entry))

  if at then
    local info = version_info(r, at, r.u32(entry + 4) or 0, {})

    out.product, out.company = info.ProductName, info.CompanyName
    out.version = info.ProductVersion or info.FileVersion or info.version
    out.name = info.FileDescription ~= "" and info.FileDescription or info.ProductName
  end

  return out
end

-- Whether Wine on a machine of processor `cpu` (`/Devices/cpu`'s arch,
-- "x86-64" or "aarch64") runs a program built for `arch`.
function pe.runs_on(arch, cpu)
  if cpu == "x86-64" or cpu == "x86_64" then return arch == "x86" or arch == "x86-64" end
  return false
end

-- The facts of the program at `path`, read into a region, or nil and why.
function pe.read(path)
  local regions = use("/Kosmos/Libraries/regions.lua")
  local r, size = regions.read_whole(path)

  if not r then return nil, size end

  local p, why = pe.parse(function(at, n)
    if at < 0 or at >= size then return "" end
    return sys.region_read(r.cap, at, math.min(n, size - at))
  end)

  regions.free(r)
  if p then p.size = size end
  return p, why
end

return pe
