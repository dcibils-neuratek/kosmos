-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The People Kit (`docs/office.md`): the people somebody keeps, each a file
-- with attributes in `/Home/People`, and vCard in and out.
--
--   local people = use("/Kosmos/Libraries/people.lua")
--   local list = people.all()                 every person, by name
--   people.of_address(list, "ana@example.org") -> the person, or nil
--   people.find(list, "ana", 6)               for completing what is typed
--   people.groups(list)                       -> { { name =, people = n }, ... }
--   people.in_group(list, "Family")           -> the people in it
--   people.save(person)                       -> its path, or nil and why
--   people.vcard_read(text)                   -> the people a .vcf holds
--   people.vcard_write(person)                -> one card's text
--
-- A person is { name, email = { { label, address } }, phone = { { label,
-- number } }, company, birthday, groups = { name }, path }. Only the name or
-- one address has to be there.

local people = { HOME = "/Home/People" }

local NAME_MOST = 48                    -- bytes of a name its file keeps

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function plain(s) return (trim(s):gsub("[%c]+", " ")) end

-- Lines of "label<TAB>value", which is how a list is kept in an attribute.
local function pack(list, key)
  local out = {}

  for _, e in ipairs(list or {}) do
    local value = plain(e[key])
    if value ~= "" then out[#out + 1] = plain(e.label) .. "\t" .. value end
  end

  return table.concat(out, "\n")
end

local function unpack_lines(text, key)
  local out = {}

  for line in tostring(text or ""):gmatch("[^\n]+") do
    local label, value = line:match("^(.-)\t(.+)$")
    out[#out + 1] = { label = label or "", [key] = value or line }
  end

  return out
end

local function person_of(path, a)
  local groups = {}

  for g in tostring(a.groups or ""):gmatch("[^\n]+") do groups[#groups + 1] = g end

  return { path = path, name = a.name or "", email = unpack_lines(a.email, "address"),
           phone = unpack_lines(a.phone, "number"), company = a.company or "",
           birthday = a.birthday or "", groups = groups }
end

-- One person's file, or nil when it is not one.
function people.read(path)
  local a = fs.getattr(path)

  if type(a) ~= "table" or a.type ~= "person" then return nil end
  return person_of(path, a)
end

function people.all()
  local out = {}

  for _, name in ipairs(fs.list(people.HOME) or {}) do
    local p = name:match("%.person$") and people.read(people.HOME .. "/" .. name)
    if p then out[#out + 1] = p end
  end

  table.sort(out, function(x, y)
    local a, b = x.name:lower(), y.name:lower()
    if a ~= b then return a < b end
    return x.path:sub(1, -8) < y.path:sub(1, -8)     -- without ".person": "Ana" before "Ana 2"
  end)

  return out
end

-- A name a file can have, whole characters only.
local function file_name(name)
  name = plain(name):gsub("/", "-"):gsub("^%.+", "")

  if #name > NAME_MOST then
    local cut = NAME_MOST
    while cut > 0 and (name:byte(cut + 1) or 0) & 0xc0 == 0x80 do cut = cut - 1 end
    name = trim(name:sub(1, cut))
  end

  return name ~= "" and name or "Person"
end

--
-- Keeps a person: in the file they came from, or in a new one named after
-- them. Returns the path, or nil and why.
--
function people.save(p)
  local first = p.email and p.email[1] and p.email[1].address or ""
  local name = plain(p.name) ~= "" and plain(p.name) or plain(first)

  if name == "" then return nil, "a person needs a name or an address" end

  local groups = {}
  for _, g in ipairs(p.groups or {}) do
    if plain(g) ~= "" then groups[#groups + 1] = plain(g) end
  end

  local path = p.path

  if not path then
    use("/Kosmos/Libraries/files.lua").make_folder(people.HOME)

    local base = people.HOME .. "/" .. file_name(name)
    local n = 1

    path = base .. ".person"
    while fs.getattr(path) do
      n = n + 1
      path = ("%s %d.person"):format(base, n)
    end

    local ok, why = fs.write(path, "")
    if not ok then return nil, why end
  end

  -- "" takes an attribute away, so a number removed is gone from the file.
  local ok, why = fs.setattr(path, { type = "person", name = name, email = pack(p.email, "address"),
                                     phone = pack(p.phone, "number"), company = plain(p.company),
                                     birthday = plain(p.birthday), groups = table.concat(groups, "\n") })

  if not ok then
    if not p.path then fs.send(path, { type = "delete" }) end
    return nil, why
  end

  return path
end

function people.of_address(list, address)
  address = trim(address):lower()

  if address == "" then return nil end

  for _, p in ipairs(list) do
    for _, e in ipairs(p.email) do
      if e.address:lower() == address then return p end
    end
  end
end

function people.in_group(list, name)
  local out = {}

  name = trim(name):lower()

  for _, p in ipairs(list) do
    for _, g in ipairs(p.groups) do
      if g:lower() == name then
        out[#out + 1] = p
        break
      end
    end
  end

  return out
end

-- Every group, by name, with how many people it has.
function people.groups(list)
  local by, out = {}, {}

  for _, p in ipairs(list) do
    local seen = {}

    for _, g in ipairs(p.groups) do
      local key = g:lower()

      if not seen[key] then
        seen[key] = true
        if not by[key] then
          by[key] = { name = g, people = 0 }
          out[#out + 1] = by[key]
        end
        by[key].people = by[key].people + 1
      end
    end
  end

  table.sort(out, function(x, y) return x.name:lower() < y.name:lower() end)
  return out
end

-- Whether what is typed begins the name or one of its words.
local function begins(name, typed)
  name = name:lower()

  if name:sub(1, #typed) == typed then return true end

  for word in name:gmatch("[^%s,\"']+") do
    if word:sub(1, #typed) == typed then return true end
  end

  return false
end

--
-- What the typing could be: groups first, then people. A person with two
-- addresses is two answers. Each is { name, address, label } or { name,
-- group = true, people = n }.
--
function people.find(list, typed, most)
  local out = {}

  typed = trim(typed):lower()
  if typed == "" then return out end

  for _, g in ipairs(people.groups(list)) do
    if begins(g.name, typed) then out[#out + 1] = { name = g.name, group = true, people = g.people } end
  end

  for _, p in ipairs(list) do
    local named = begins(p.name, typed)

    for _, e in ipairs(p.email) do
      if named or e.address:lower():sub(1, #typed) == typed then
        out[#out + 1] = { name = p.name, address = e.address:lower(), label = e.label }
      end
    end
  end

  for i = #out, (most or 6) + 1, -1 do out[i] = nil end
  return out
end

-- ---- vCard: 2.1, 3.0 and 4.0 read, 3.0 written ------------------------------

local function unescape(s)
  return (s:gsub("\\(.)", function(c) return (c == "n" or c == "N") and "\n" or c end))
end

local function escape(s)
  return (plain(s):gsub("[\\,;]", "\\%0"))
end

-- A value's parts at `mark`, where the mark is not escaped.
local function split(s, mark)
  local out, part, i = {}, {}, 1

  while i <= #s do
    local c = s:sub(i, i)

    if c == "\\" then
      part[#part + 1] = s:sub(i, i + 1)
      i = i + 1
    elseif c == mark then
      out[#out + 1] = table.concat(part)
      part = {}
    else
      part[#part + 1] = c
    end
    i = i + 1
  end

  out[#out + 1] = table.concat(part)
  return out
end

-- The card's lines, folded ones joined: a line that starts with a space goes
-- on from the one before, and so does one after a quoted-printable "=".
local function lines_of(text)
  local out = {}

  for line in (text:gsub("\r\n?", "\n") .. "\n"):gmatch("(.-)\n") do
    local last = out[#out]

    if last and line:match("^[ \t]") then
      out[#out] = last .. line:sub(2)
    elseif last and last:sub(-1) == "=" and last:upper():find("QUOTED-PRINTABLE", 1, true) then
      out[#out] = last:sub(1, -2) .. line
    else
      out[#out + 1] = line
    end
  end

  return out
end

-- "item1.EMAIL;TYPE=work,pref:a@b" as its name, its kinds and its value.
local function property(line)
  local quoted, colon = false, nil

  for i = 1, #line do
    local c = line:byte(i)
    if c == 34 then quoted = not quoted elseif c == 58 and not quoted then colon = i break end
  end

  if not colon then return nil end

  local head, value = line:sub(1, colon - 1), line:sub(colon + 1)
  local parts = split(head, ";")
  local name = parts[1]:upper():gsub("^.*%.", "")
  local kinds = {}

  for i = 2, #parts do
    local key, v = parts[i]:match("^([^=]+)=(.*)$")

    key = key and key:upper()
    if not key or key == "TYPE" then
      for kind in (v or parts[i]):gsub('"', ""):gmatch("[^,]+") do kinds[kind:lower()] = true end
    elseif key == "ENCODING" and v:upper() == "QUOTED-PRINTABLE" then
      kinds["quoted-printable"] = true
    end
  end

  if kinds["quoted-printable"] then
    value = value:gsub("=(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  end

  return name, kinds, value
end

local function label_of(kinds)
  for _, l in ipairs({ "home", "work", "cell", "mobile" }) do
    if kinds[l] then return l == "cell" and "mobile" or l end
  end
  return ""
end

-- A web address or "tel:" in front of a value, which 4.0 allows.
local function bare(value) return (trim(unescape(value)):gsub("^[Tt][Ee][Ll]:", ""):gsub("^[Mm][Aa][Ii][Ll][Tt][Oo]:", "")) end

function people.vcard_read(text)
  local out, p = {}, nil

  for _, line in ipairs(lines_of(tostring(text or ""))) do
    local name, kinds, value = property(line)

    if name == "BEGIN" and trim(value):upper() == "VCARD" then
      p = { name = "", email = {}, phone = {}, company = "", birthday = "", groups = {} }
    elseif p and name == "END" then
      if p.name == "" then p.name = p.said or (p.email[1] and p.email[1].address) or "" end
      p.said = nil
      if p.name ~= "" then out[#out + 1] = p end
      p = nil
    elseif p and name then
      if name == "FN" then
        p.name = plain(unescape(value))
      elseif name == "N" then
        local n = split(value, ";")           -- family; given; middle; before; after
        local words = {}

        for _, i in ipairs({ 4, 2, 3, 1, 5 }) do
          local w = plain(unescape(n[i] or ""))
          if w ~= "" then words[#words + 1] = w end
        end
        if #words > 0 then p.said = table.concat(words, " ") end
      elseif name == "EMAIL" then
        local a = bare(value)
        if a ~= "" then p.email[#p.email + 1] = { label = label_of(kinds), address = a } end
      elseif name == "TEL" then
        local n = bare(value)
        if n ~= "" then p.phone[#p.phone + 1] = { label = label_of(kinds), number = n } end
      elseif name == "ORG" then
        p.company = plain(unescape(split(value, ";")[1]))
      elseif name == "BDAY" then
        p.birthday = plain(unescape(value))
      elseif name == "CATEGORIES" then
        for _, g in ipairs(split(value, ",")) do
          g = plain(unescape(g))
          if g ~= "" then p.groups[#p.groups + 1] = g end
        end
      end
    end
  end

  return out
end

-- A line of at most 75 bytes, folded between characters.
local function fold(line)
  local out = {}

  while #line > 75 do
    local cut = 75
    while (line:byte(cut + 1) or 0) & 0xc0 == 0x80 do cut = cut - 1 end
    out[#out + 1] = line:sub(1, cut)
    line = " " .. line:sub(cut + 1)
  end

  out[#out + 1] = line
  return table.concat(out, "\r\n")
end

--
-- One card. It is 3.0, which every program that reads cards takes. The name
-- goes whole into N's given name: which word is the family's is not known.
--
function people.vcard_write(p)
  local name = plain(p.name) ~= "" and p.name or (p.email[1] and p.email[1].address) or ""
  local out = { "BEGIN:VCARD", "VERSION:3.0", "N:;" .. escape(name) .. ";;;", "FN:" .. escape(name) }

  local function each(list, prop, key)
    for _, e in ipairs(list or {}) do
      local label = plain(e.label):lower()
      local kind = label == "mobile" and "cell" or label:match("^%a+$")
      out[#out + 1] = prop .. (kind and ";TYPE=" .. kind or "") .. ":" .. escape(e[key])
    end
  end

  each(p.email, "EMAIL", "address")
  each(p.phone, "TEL", "number")
  if plain(p.company) ~= "" then out[#out + 1] = "ORG:" .. escape(p.company) end
  if plain(p.birthday) ~= "" then out[#out + 1] = "BDAY:" .. escape(p.birthday) end

  if p.groups and #p.groups > 0 then
    local g = {}
    for i, one in ipairs(p.groups) do g[i] = escape(one) end
    out[#out + 1] = "CATEGORIES:" .. table.concat(g, ",")
  end

  out[#out + 1] = "END:VCARD"

  for i, line in ipairs(out) do out[i] = fold(line) end
  return table.concat(out, "\r\n") .. "\r\n"
end

return people
