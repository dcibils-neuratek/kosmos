-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- An Android package's facts from its bytes: the manifest, which is
-- Android's binary XML, and the resource table, which names the label and
-- the icon. Pure Lua over strings, so the host tests it; the archive is
-- `zip.lua`'s, and `android.peek` is the door programs use.
--
--   local m = apk.manifest(bytes)   { package, version, min_sdk, label, icon }
--   local t = apk.table(arsc)
--   apk.string(t, m.label)          the label, if it is a resource
--   apk.files(t, m.icon)            the icon's files, densest first

local apk = {}

local u16 = function(s, at) return (string.unpack("<I2", s, at + 1)) end
local u32 = function(s, at) return (string.unpack("<I4", s, at + 1)) end

local POOL, XML, TABLE, START, MAP = 0x0001, 0x0003, 0x0002, 0x0102, 0x0180
local PACKAGE, TYPE = 0x0200, 0x0201
local STRING, REFERENCE = 0x03, 0x01

-- Attributes by Android's resource id, for a manifest whose names were
-- stripped.
local IDS = { [0x01010001] = "label", [0x01010002] = "icon", [0x0101021c] = "versionName",
              [0x0101020c] = "minSdkVersion" }

-- A string pool at `at`: returns a function giving string `i`, decoded
-- once and kept.
local function pool(s, at)
  local count, flags, start = u32(s, at + 8), u32(s, at + 16), u32(s, at + 20)
  local narrow, offsets, seen = flags & 0x100 ~= 0, at + u16(s, at + 2), {}

  return function(i)
    if i == nil or i < 0 or i >= count then return nil end
    if seen[i] then return seen[i] end

    local p = at + start + u32(s, offsets + i * 4)
    local text

    if narrow then
      p = p + ((s:byte(p + 1) & 0x80 ~= 0) and 2 or 1)
      local n = s:byte(p + 1)

      if n & 0x80 ~= 0 then n, p = ((n & 0x7f) << 8) | s:byte(p + 2), p + 2 else p = p + 1 end
      text = s:sub(p + 1, p + n)
    else
      local n = u16(s, p)

      if n & 0x8000 ~= 0 then n, p = ((n & 0x7fff) << 16) | u16(s, p + 2), p + 4 else p = p + 2 end

      local out = {}

      for k = 0, n - 1 do out[#out + 1] = utf8.char(u16(s, p + k * 2)) end
      text = table.concat(out)
    end

    seen[i] = text
    return text
  end
end

-- A value as the manifest or the table holds it: a string, a reference
-- `{ ref = id }`, or a number.
local function value(s, at, strings)
  local kind, data = s:byte(at + 4), u32(s, at + 4)

  if kind == STRING then return strings(data) end
  if kind == REFERENCE then return { ref = data } end

  return data
end

--
-- The manifest's package, versionName, minSdkVersion and the application's
-- label and icon, each a string, a number or `{ ref = id }`. Nil and why
-- when the bytes are not binary XML.
--
function apk.manifest(s)
  if #s < 8 or u16(s, 0) ~= XML then return nil, "not Android's binary XML" end

  local strings, ids = nil, {}
  local out = {}
  local at = u16(s, 2)

  while at + 8 <= #s do
    local kind, size = u16(s, at), u32(s, at + 4)

    if size < 8 then break end

    if kind == POOL then
      strings = pool(s, at)
    elseif kind == MAP then
      for i = 0, (size - 8) // 4 - 1 do ids[i] = u32(s, at + 8 + i * 4) end
    elseif kind == START and strings then
      local ext = at + u16(s, at + 2)
      local element = strings(u32(s, ext + 4))
      local first, step, count = u16(s, ext + 8), u16(s, ext + 10), u16(s, ext + 12)
      local attrs = {}

      for i = 0, count - 1 do
        local a = ext + first + i * step
        local key = u32(s, a + 4)
        local name = IDS[ids[key]] or strings(key)

        attrs[name] = value(s, a + 12, strings)
      end

      if element == "manifest" then
        out.package, out.version = attrs.package, attrs.versionName
      elseif element == "uses-sdk" then
        out.min_sdk = attrs.minSdkVersion
      elseif element == "application" then
        out.label, out.icon = attrs.label, attrs.icon
      end
    end

    at = at + size
  end

  if not out.package then return nil, "the manifest names no package" end

  return out
end

--
-- The resource table, read enough to find one entry: its global strings
-- and, for each type of the application's package, where its chunks are.
--
function apk.table(s)
  if #s < 12 or u16(s, 0) ~= TABLE then return nil, "not a resource table" end

  local t = { s = s, types = {} }
  local at = u16(s, 2)

  while at + 8 <= #s do
    local kind, size = u16(s, at), u32(s, at + 4)

    if size < 8 then break end

    if kind == POOL then
      t.strings = pool(s, at)
    elseif kind == PACKAGE then
      t.package = u32(s, at + 8)

      local inner, stop = at + u16(s, at + 2), at + size

      while inner + 8 <= stop do
        local k, n = u16(s, inner), u32(s, inner + 4)

        if n < 8 then break end
        if k == TYPE then
          local id = s:byte(inner + 9)

          t.types[id] = t.types[id] or {}
          table.insert(t.types[id], inner)
        end
        inner = inner + n
      end
    end

    at = at + size
  end

  return t
end

-- Entry `e` in the type chunk at `at`: its value, or nil. The language and
-- density of the chunk's configuration come with it.
local function entry(t, at, e)
  local s = t.s
  local head, flags, count, start = u16(s, at + 2), s:byte(at + 10), u32(s, at + 12), u32(s, at + 16)
  local config = at + 20
  local language, density = u16(s, config + 8), u16(s, config + 14)
  local offset

  if flags & 0x01 ~= 0 then
    for i = 0, count - 1 do
      if u16(s, at + head + i * 4) == e then offset = u16(s, at + head + i * 4 + 2) * 4 break end
    end
  elseif e < count then
    if flags & 0x02 ~= 0 then
      local o = u16(s, at + head + e * 2)
      offset = o ~= 0xffff and o * 4 or nil
    else
      local o = u32(s, at + head + e * 4)
      offset = o ~= 0xffffffff and o or nil
    end
  end

  if not offset then return nil end

  local p = at + start + offset

  if u16(s, p + 2) & 0x01 ~= 0 then return nil end

  return value(s, p + u16(s, p), t.strings), language, density
end

-- Every value resource `id` has, followed through references: a list of
-- `{ value, language, density }`.
local function values(t, id, depth)
  local out = {}

  if (depth or 0) > 5 or id >> 24 ~= t.package then return out end

  for _, at in ipairs(t.types[(id >> 16) & 0xff] or {}) do
    local v, language, density = entry(t, at, id & 0xffff)

    if type(v) == "table" then
      for _, x in ipairs(values(t, v.ref, (depth or 0) + 1)) do out[#out + 1] = x end
    elseif v ~= nil then
      out[#out + 1] = { value = v, language = language, density = density }
    end
  end

  return out
end

-- A label as a string: itself, or the resource's value with no language
-- before any other.
function apk.string(t, v)
  if type(v) ~= "table" then return v end
  if not t then return nil end

  local found

  for _, x in ipairs(values(t, v.ref)) do
    if type(x.value) == "string" then
      if x.language == 0 then return x.value end
      found = found or x.value
    end
  end

  return found
end

-- The files a resource is drawn from, the densest first: an icon's PNGs,
-- WebPs and XMLs. A density of 0xffff is "any" and counts as the least.
function apk.files(t, v)
  if type(v) == "string" then return { v } end
  if type(v) ~= "table" or not t then return {} end

  local list = {}

  for _, x in ipairs(values(t, v.ref)) do
    if type(x.value) == "string" then
      list[#list + 1] = { path = x.value, density = x.density == 0xffff and -1 or x.density }
    end
  end

  table.sort(list, function(a, b) return a.density > b.density end)

  local out = {}

  for _, x in ipairs(list) do out[#out + 1] = x.path end

  return out
end

-- The processors an APK has native code for, from its `lib/` folders.
-- Empty means it has none and runs on any.
function apk.abis(names)
  local seen, out = {}, {}

  for _, name in ipairs(names) do
    local abi = name:match("^lib/([^/]+)/")

    if abi and not seen[abi] then seen[abi] = true out[#out + 1] = abi end
  end

  table.sort(out)
  return out
end

-- Whether native code for these ABIs runs on a machine of `arch`
-- (`/Devices/cpu`'s, "aarch64" or "x86-64"): it needs its own 64-bit code,
-- since neither has a 32-bit mode or a translator here.
function apk.runs_on(abis, arch)
  if #abis == 0 then return true end

  local want = (arch == "x86-64" or arch == "x86_64") and "x86_64" or "arm64-v8a"

  for _, abi in ipairs(abis) do
    if abi == want then return true end
  end

  return false
end

return apk
