-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- words: what Kosmos says, in the person's language (`docs/languages.md`).
--
--   local words = use("/Kosmos/Libraries/words.lua")
--   local tr = words.of("network")
--
--   tr("Join")                                  "Unirse", or "Join"
--   tr("Couldn't read {file}: {why}", { file = name, why = reason })
--   tr.count(3, "{n} network", "{n} networks")  "3 redes"
--
-- The English sentence is the key. A sentence with no translation comes
-- back in English. `/Kosmos/Documentation/languages/<language>/<name>.txt` holds the
-- translations, and `system.txt` the ones every application shares.

local words = {}

words.DIR = "/Kosmos/Documentation/languages"

-- A language that accents and lengthens every sentence another one has, for
-- tests. A window prints each text it draws that has no translation.
words.PRETEND, words.PRETEND_FROM = "xx", "es"

-- Which form of a sentence a number takes, by the rule a file names.
words.FORMS = {
  ["one-other"] = function(n) return n == 1 and 1 or 2 end,
  ["french"] = function(n) return (n == 0 or n == 1) and 1 or 2 end,
  ["russian"] = function(n)
    local tens, last = n % 100, n % 10

    if last == 1 and tens ~= 11 then return 1 end
    if last >= 2 and last <= 4 and (tens < 12 or tens > 14) then return 2 end
    return 3
  end,
  ["polish"] = function(n)
    local tens, last = n % 100, n % 10

    if n == 1 then return 1 end
    if last >= 2 and last <= 4 and (tens < 12 or tens > 14) then return 2 end
    return 3
  end,
  ["single"] = function() return 1 end,
}

-- The forms of a counted sentence, which a file writes with " | " between.
local function forms_of(text)
  local out = {}

  for form in (text .. " | "):gmatch("(.-) | ") do out[#out + 1] = form end
  return out
end

-- Reads a language file. Returns its sentences by their English, and the
-- name of its rule for counts. Or nil and the first line it can't read.
function words.parse(text, language)
  local map, rule, english = {}, "one-other", nil
  local n = 0

  for line in (text:gsub("\r", "") .. "\n"):gmatch("(.-)\n") do
    n = n + 1

    local tag, rest = line:match("^(%S+)%s+(.-)%s*$")

    if line:match("^%s*$") then
      english = nil
    elseif line:match("^#") then
      -- A note for the translator.
    elseif tag == "counts" then
      if not words.FORMS[rest] then return nil, ("line %d: no rule %s"):format(n, rest) end
      rule = rest
    elseif tag == "en" and rest ~= "" and not english then
      english = rest
    elseif tag == language and english then
      if rest ~= "" then map[english] = rest end
      english = nil
    elseif line == language and english then
      english = nil             -- not translated yet
    else
      return nil, ("line %d: %s"):format(n, line)
    end
  end

  return map, rule
end

-- Puts the values into a sentence. A name with no value stays as it is.
function words.fill(text, values)
  if not values then return text end

  return (text:gsub("{([%w_]+)}", function(name)
    local v = values[name]

    return v ~= nil and tostring(v) or nil
  end))
end

-- The pretend translation: accents, and a third longer. A name in braces
-- stays as it is.
local ACCENTS = { a = "á", e = "é", i = "í", o = "ó", u = "ú" }

local function pretend(text)
  local out = (text .. "{}"):gsub("([^{]*)(%b{})", function(said, name)
    return said:gsub("[aeiou]", ACCENTS) .. name
  end)

  return "[" .. out:sub(1, -3) .. ("~"):rep(math.max(1, (utf8.len(text) or 3) // 3)) .. "]"
end

-- Prints a text with no translation, once each.
local printed = {}

local function print_missing(text, own)
  if printed[text] or not text:find("%a%a") or text:find("~]", 1, true) then return end
  for _, accent in pairs(ACCENTS) do
    if text:find(accent, 1, true) then return end
  end

  printed[text] = true
  print(("words: %s %s"):format(own and "own" or "no translation for", text))
end

-- Makes `tr` from the sentences it looks in, first to last.
function words.make(language, maps, rule)
  local form = words.FORMS[rule or "one-other"]
  local tr = { language = language }
  local own = {}

  local function look(english)
    if own[english] then
      if language == words.PRETEND then print_missing(english, true) end
      return nil
    end

    for _, map in ipairs(maps) do
      if map[english] then
        return language == words.PRETEND and pretend(english) or map[english]
      end
    end

    if language == words.PRETEND then print_missing(english) end
  end

  -- Marks a person's own words, such as a network's name, which never change.
  function tr.own(text)
    if text ~= nil then own[text] = true end
    return text
  end

  function tr.count(n, one, many, values)
    local v = { n = n }

    for k, x in pairs(values or {}) do v[k] = x end

    local said = look(one .. " | " .. many)
    local text = said and language ~= words.PRETEND and forms_of(said)[form(n)]

    if text then return words.fill(text, v) end

    text = n == 1 and one or many
    return words.fill(said and pretend(text) or text, v)
  end

  return setmetatable(tr, { __call = function(_, english, values)
    if type(english) ~= "string" or english == "" then return english end
    return words.fill(look(english) or english, values)
  end })
end

-- The person's language, "en" until they choose one.
local chosen

function words.language()
  if chosen == nil then
    local ok, prefs = pcall(function() return use("/Kosmos/Libraries/prefs.lua").read("language") end)

    chosen = ok and type(prefs) == "table" and prefs.language or "en"
    if not chosen:match("^%a[%w%-]*$") then chosen = "en" end
  end

  return chosen
end

local read = {}

-- One file's sentences, read once.
local function file_of(language, name)
  local path = ("%s/%s/%s.txt"):format(words.DIR, language, name)

  if read[path] == nil then
    local text = fs.read(path)
    local map, rule = {}, nil

    if type(text) == "string" then
      map, rule = words.parse(text, language)

      if not map then
        print(("words: can't read %s, %s"):format(path, rule))
        map, rule = {}, nil
      end
    end

    read[path] = { map = map, rule = rule }
  end

  return read[path]
end

-- `tr` for one application, by its file's name.
function words.of(name)
  local language = words.language()

  if language == "en" then return words.make(language, {}) end

  local from = language == words.PRETEND and words.PRETEND_FROM or language
  local own, system = file_of(from, name), file_of(from, "system")

  return words.make(language, { own.map, system.map }, system.rule or own.rule)
end

return words
