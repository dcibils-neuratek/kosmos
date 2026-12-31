-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The filter lists Privacy and Ad Blocking uses (`docs/adblock.md` B5, B6):
-- which are on, a person's own filters, and newer copies fetched.
--
--   local lists = use("/Kosmos/Libraries/filterlists.lua")
--   lists.all()              each { id, title, what, on, here, rules, fetched, expires }
--   lists.off()              what `webkit.rule_lists` is told
--   lists.set(id, on)        a list turned on or off
--   lists.blocking()         false when all of it is off
--   lists.set_blocking(on)
--   lists.add(address)       another list, by its address; its id, or nil and why
--   lists.remove(id)         one that was added
--   lists.own()              the person's filters, as text
--   lists.set_own(text)      kept; the lines that do nothing, { line, why }
--   lists.update(id)         fetched: "new", "same", or nil and why
--   lists.due()              the ids whose time to be fetched has come
--   lists.ids_here()         the ids of the lists that are on and on this disk
--   lists.whole_hosts(id)    the hosts that list blocks whole, as a set
--   lists.test(address, page)  each { list, filter, allows } that applies
--
-- A list is fetched as `<id>.txt` and converted to `<id>.json.gz`, which the
-- WebKit Kit reads.

local filters = use("/Kosmos/Libraries/filters.lua")
local files = use("/Kosmos/Libraries/files.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local regions = use("/Kosmos/Libraries/regions.lua")

local M = {}

local DIR = "/Home/Settings/Filters"
local OWN, EXCEPTIONS = DIR .. "/own.txt", DIR .. "/exceptions"

M.DIR = DIR
M.LISTS = {
  { id = "easylist", title = "EasyList", what = "Adverts",
    address = "https://easylist.to/easylist/easylist.txt" },
  { id = "easyprivacy", title = "EasyPrivacy", what = "Trackers and analytics",
    address = "https://easylist.to/easylist/easyprivacy.txt" },
  { id = "easylist-cookie", title = "EasyList Cookie", what = "Cookie banners, hidden",
    address = "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt" },
  { id = "acceptable", title = "Acceptable Ads", what = "Lets through adverts eyeo allows",
    address = "https://easylist-downloads.adblockplus.org/exceptionrules.txt",
    undoes = true },
}

-- Lists for sites in one language, beside EasyList: code, language, address.
local MIRROR = "https://easylist-downloads.adblockplus.org/"
M.LANGUAGES = {
  { "ar", "Arabic", MIRROR .. "liste_ar.txt" },
  { "bg", "Bulgarian", MIRROR .. "bulgarian_list.txt" },
  { "zh", "Chinese", MIRROR .. "easylistchina.txt" },
  { "cs", "Czech and Slovak", MIRROR .. "easylistczechslovak.txt" },
  { "nl", "Dutch", MIRROR .. "easylistdutch.txt" },
  { "fr", "French", MIRROR .. "liste_fr.txt" },
  { "de", "German", "https://easylist.to/easylistgermany/easylistgermany.txt" },
  { "he", "Hebrew", MIRROR .. "israellist.txt" },
  { "hi", "Indian languages", MIRROR .. "indianlist.txt" },
  { "it", "Italian", MIRROR .. "easylistitaly.txt" },
  { "ko", "Korean", MIRROR .. "koreanlist.txt" },
  { "lt", "Lithuanian", MIRROR .. "easylistlithuania.txt" },
  { "pl", "Polish", MIRROR .. "easylistpolish.txt" },
  { "pt", "Portuguese", MIRROR .. "easylistportuguese.txt" },
  { "ro", "Romanian", MIRROR .. "rolist.txt" },
  { "ru", "Russian and Ukrainian", MIRROR .. "ruadlist.txt" },
  { "es", "Spanish", MIRROR .. "easylistspanish.txt" },
  { "vi", "Vietnamese", MIRROR .. "abpvn.txt" },
}

local kept = prefs.open("filterlists", { off = {}, all_off = false, acceptable = false,
                                         added = {}, fetched = {} })

-- A setting as it is now, which another program may have changed. A table
-- is a copy, to be changed and set again.
local function now_kept(key)
  kept:reload()

  local value = kept:get(key)

  if type(value) ~= "table" then return value end

  local out = {}

  for k, v in pairs(value) do out[k] = v end
  return out
end

local function epoch()
  local now = fs.read("/Devices/clock")

  return type(now) == "table" and now.epoch or nil
end

local function each()
  local out = {}

  for _, l in ipairs(M.LISTS) do out[#out + 1] = l end
  for _, l in ipairs(now_kept("added")) do out[#out + 1] = l end

  -- And any a person put in the folder already converted.
  local known = { own = true }

  for _, l in ipairs(out) do known[l.id] = true end
  for _, name in ipairs(fs.list(DIR) or {}) do
    local id = type(name) == "string" and name:match("^(.-)%.json") or nil

    if id and not known[id] then
      known[id] = true
      out[#out + 1] = { id = id, title = id, what = "You put it there" }
    end
  end

  return out
end

local function find(id)
  for _, l in ipairs(each()) do
    if l.id == id then return l end
  end
end

local function is_on(l)
  if l.undoes then return now_kept("acceptable") == true end
  return not now_kept("off")[l.id]
end

local function have(id)
  return fs.getattr(DIR .. "/" .. id .. ".json.gz") ~= nil
         or fs.getattr("/Kosmos/Filters/" .. id .. ".json.gz") ~= nil
end

function M.all()
  local out, fetched = {}, now_kept("fetched")

  for i, l in ipairs(each()) do
    local f = fetched[l.id] or {}

    out[i] = { id = l.id, title = l.title, what = l.what, address = l.address, added = l.added,
               on = is_on(l), here = l.undoes and f.at ~= nil or have(l.id), rules = f.rules,
               fetched = f.at, expires = f.at and f.at + (f.hours or 96) * 3600 }
  end

  return out
end

function M.blocking() return not now_kept("all_off") end
function M.set_blocking(on) kept:set{ all_off = not on } end

function M.off()
  if not M.blocking() then return "*" end

  local out = {}

  for id, off in pairs(now_kept("off")) do
    if off then out[#out + 1] = id end
  end

  return table.concat(out, "\n")
end

local function read(path)
  local text = fs.read(path)

  return type(text) == "string" and text or ""
end

-- The rules that undo what every list blocks: the person's own exceptions,
-- and Acceptable Ads while it is on.
local function write_exceptions()
  local _, _, undo = filters.convert(read(OWN))

  if now_kept("acceptable") then
    local _, _, more = filters.convert(read(DIR .. "/acceptable.txt"))

    table.move(more, 1, #more, #undo + 1, undo)
  end

  if #undo == 0 then return fs.write(EXCEPTIONS, "") end
  return regions.write_string(EXCEPTIONS, filters.encode(undo))
end

function M.set(id, on)
  local l = find(id)

  if not l then return nil, "there is no list called " .. tostring(id) end

  if l.undoes then
    kept:set{ acceptable = on }
    return write_exceptions()
  end

  local off = now_kept("off")

  off[id] = not on or nil
  kept:set{ off = off }
  return true
end

function M.add(address)
  local host, path = address:match("^https://([^/%s]+)(/%S*)$")

  if not host then return nil, "a list's address starts with https://" end

  for _, l in ipairs(each()) do
    if l.address == address then return nil, "you already have that list as " .. l.title end
  end

  local name = path:match("([^/]+)%.[^/.]*$") or path:match("([^/]+)/?$") or host
  local id = "added-" .. name:lower():gsub("[^%w]+", "-"):sub(1, 40)
  local base, n = id, 1

  while find(id) do
    n = n + 1
    id = base .. "-" .. n
  end

  local added = now_kept("added")

  added[#added + 1] = { id = id, title = name, what = host, address = address, added = true }
  kept:set{ added = added }
  return id
end

function M.remove(id)
  local left, fetched = {}, now_kept("fetched")

  for _, l in ipairs(now_kept("added")) do
    if l.id ~= id then left[#left + 1] = l end
  end

  if #left == #now_kept("added") then return nil, "you did not add that list here" end

  fetched[id] = nil
  kept:set{ added = left, fetched = fetched }
  for _, kind in ipairs{ ".txt", ".json.gz" } do files.remove(DIR .. "/" .. id .. kind) end
  return true
end

function M.own() return read(OWN) end

function M.set_own(text)
  local wrong, n = {}, 0

  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    local why = filters.wrong(line)

    n = n + 1
    if why then wrong[#wrong + 1] = { line = n, why = why, length = #line } end
  end

  local rules = filters.convert(text)

  files.make_folder(DIR)
  fs.write(OWN, text)
  if #rules > 0 then
    regions.write_string(DIR .. "/own.json", filters.encode(rules))
  elseif fs.getattr(DIR .. "/own.json") then
    files.remove(DIR .. "/own.json")
  end
  write_exceptions()

  return wrong
end

-- `text` gzipped into `path`, and its size.
local function write_gzip(path, text)
  local kit = use("/Kosmos/Kits/compress")
  local input, why = regions.make(#text)

  if not input then return nil, why end

  local out, oops = regions.make(#text + 4096)

  if not out then
    regions.free(input)
    return nil, oops
  end

  sys.region_write(input.cap, 0, text)

  local size, bad = kit.deflate_into(input.at, #text, out.at + 10, #text + 4000)
  local done = nil

  if size then
    sys.region_write(out.cap, 0, "\x1f\x8b\8\0\0\0\0\0\0\3")
    sys.region_write(out.cap, 10 + size, string.pack("<I4I4", kit.crc32(input.at, #text), #text))
    done, bad = regions.write_file(path, out, size + 18)
  end

  regions.free(input, out)
  return done, bad
end

-- What a list says of its own age, to tell a new copy from the same one.
local function age(text)
  local head = text:sub(1, 4096)

  return head:match("! Version: ([^\r\n]+)") or head:match("! Last modified: ([^\r\n]+)")
end

function M.update(id, get)
  local l = find(id)

  if not l then return nil, "there is no list called " .. tostring(id) end
  if not l.address then return nil, "that list has no address to fetch it from" end

  local http = use("/Kosmos/Libraries/http.lua")
  local reply, why, how = (get or http.get)(l.address, {})

  if not reply then return nil, why end

  local status, _, text = http.parse(reply)

  if status ~= 200 then return nil, ("the server answered %d"):format(status) end
  if how and how.short then return nil, "the list ends too early" end

  local title = text:sub(1, 4096):match("%[Adblock[^%]]*%]") and filters.header(text)

  if not title then return nil, "that is not a filter list" end

  local fetched = now_kept("fetched")
  local was = fetched[id]
  local path = DIR .. "/" .. id
  local same = was and was.age and was.age == age(text) and fs.getattr(path .. ".txt")

  if not same then
    local rules, counts = filters.convert(text)

    if #rules == 0 and not l.undoes then return nil, "it has no filters JetSki can use" end
    if #rules > filters.MAX_RULES then return nil, "it is too long for WebKit" end

    files.make_folder(DIR)
    if not l.undoes then
      local ok, bad = write_gzip(path .. ".json.gz", filters.encode(rules))

      if not ok then return nil, bad end
    end

    local ok, bad = regions.write_string(path .. ".txt", text)

    if not ok then return nil, bad end
    was = { rules = counts.converted }
  end

  fetched[id] = { at = epoch(), hours = title.expires_hours, age = age(text), rules = was.rules }

  local change = { fetched = fetched }

  if l.added and title.title and l.title ~= title.title then
    local added = now_kept("added")

    for _, a in ipairs(added) do
      if a.id == id then a.title = title.title end
    end
    change.added = added
  end

  kept:set(change)
  if l.undoes then write_exceptions() end
  return same and "same" or "new"
end

function M.due()
  local out, now = {}, epoch()

  if not now or not M.blocking() then return out end

  for _, l in ipairs(M.all()) do
    if l.on and l.address and (l.here or l.added) and (not l.expires or l.expires <= now) then out[#out + 1] = l.id end
  end

  return out
end

function M.ids_here()
  local out = {}

  for _, l in ipairs(M.all()) do
    if l.on and l.here and not l.undoes then out[#out + 1] = l.id end
  end

  return out
end

-- Read from the converted list, the one WebKit has: a rule for a whole host
-- is `filters.pattern("||host^")`, blocks, and is for every page.
function M.whole_hosts(id)
  local out = {}
  local packed = fs.read(DIR .. "/" .. id .. ".json.gz") or fs.read("/Kosmos/Filters/" .. id .. ".json.gz")

  if type(packed) ~= "string" then return out end

  local room = ((sys.info() or {}).pages_free or 16384) * 4096 // 4
  local text = use("/Kosmos/Kits/compress").gunzip(packed, room)

  for line in (text or ""):gmatch("[^\n]+") do
    local host = line:match('%(%[%^/%]%+\\\\%.%)%?([%w%-\\%.]+)%[/:%]"')

    if host and line:find('"block"', 1, true) and not line:find('"if-domain"', 1, true) then
      out[host:gsub("\\\\", "")] = true
    end
  end

  return out
end

function M.test(address, page)
  local out = {}

  local function look(title, text)
    for line in text:gmatch("[^\r\n]+") do
      if not line:find("^[!%[]") and not line:find("#[@?$%%]*#") and filters.matches(line, address, page) then
        out[#out + 1] = { list = title, filter = line, allows = line:sub(1, 2) == "@@" }
      end
    end
  end

  for _, l in ipairs(M.all()) do
    if l.on then look(l.title, read(DIR .. "/" .. l.id .. ".txt")) end
  end
  look("Your own filters", M.own())

  return out
end

return M
