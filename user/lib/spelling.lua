-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- spelling: the Spelling Kit with the person's own words over it
-- (`docs/office.md` O3).
--
--   local spelling = use("/Kosmos/Libraries/spelling.lua")
--   local s = spelling.open("es")     -- or nil, why
--
--   s:check(word)          true when the language, the person's own words
--                          or this session's ignored ones have it
--   s:words(text)          { { at =, len = } ... }: a paragraph's misspelled
--                          words, as the kit finds them, less those
--   s:suggest(word[, n])   the kit's suggestions, nearest first
--   s:add(word)            Add to Dictionary: kept for good, for every
--                          application and every language
--   s:remove(word)         taken out of the person's words
--   s:ignore(word)         Ignore: accepted until this program quits
--   s:own()                the person's words, sorted
--   s:reload()             the person's words read again, after another
--                          application added one
--   spelling.languages()   { "en-US", "es" }
--
-- **The dictionary is the kit's and stays in C**: hundreds of thousands of
-- forms in a word graph the image carries, never a Lua table. What is here
-- is what a person adds, which is tens of words, so a table is the right
-- size for it. They are one list for every language, since a name or a
-- word of one's trade is wanted whatever the document is written in.
--
-- **Kept by the settings kit** (`prefs.lua`) under `spelling`, as
-- `{ words = { ... } }`: read, changed and written on every add, so two
-- applications adding words at once keep each other's.
--
-- **Ignored words are this program's, for this session**, in one table
-- every document it has open shares, and nowhere on the disk.
--
-- A word is the person's in the case it was added, and also with every
-- letter small: "Kosmos" added accepts "Kosmos" and "KOSMOS", and "nebula"
-- added accepts "Nebula" at the start of a sentence. Case is folded by
-- `string.lower`, which knows only ASCII's letters, so "ÁRBOL" does not
-- meet "árbol" here; the kit's own rules of case do.

local spelling = {}

local spell = use("/Kosmos/Kits/spell")
local prefs = use("/Kosmos/Libraries/prefs.lua")

local NAME = "spelling"

-- This session's ignored words, every document's.
local ignored = {}

-- The person's words as a set, each also with its letters made small.
local function read_own()
  local list = prefs.read(NAME).words
  local set, small = {}, {}

  if type(list) == "table" then
    for _, w in ipairs(list) do
      if type(w) == "string" and w ~= "" then
        set[w] = true
        small[w:lower()] = true
      end
    end
  end

  return set, small
end

local methods = {}
methods.__index = methods

local function theirs(self, word)
  return ignored[word] or self._own[word] or self._small[word:lower()] or false
end

function methods:check(word)
  return theirs(self, word) or self._dict:check(word)
end

function methods:words(text)
  local found = self._dict:words(text)

  if next(self._own) == nil and next(ignored) == nil then
    return found
  end

  local kept = {}

  for _, span in ipairs(found) do
    if not theirs(self, text:sub(span.at, span.at + span.len - 1)) then
      kept[#kept + 1] = span
    end
  end

  return kept
end

function methods:suggest(word, n)
  return self._dict:suggest(word, n)
end

-- The list changed by `edit`, read and written in one go. True, or nil
-- and why.
local function change(self, edit)
  local saved = prefs.read(NAME)
  local list = type(saved.words) == "table" and saved.words or {}
  local set = {}

  for _, w in ipairs(list) do
    if type(w) == "string" and w ~= "" then set[w] = true end
  end

  edit(set)

  local words = {}

  for w in pairs(set) do words[#words + 1] = w end
  table.sort(words)
  saved.words = words

  local ok, why = prefs.write(NAME, saved)

  self:reload()
  return ok, why
end

function methods:add(word)
  if type(word) ~= "string" or word == "" then
    return nil, "a word to add is some text"
  end

  return change(self, function(set) set[word] = true end)
end

function methods:remove(word)
  return change(self, function(set) set[word] = nil end)
end

function methods:ignore(word)
  if type(word) == "string" and word ~= "" then
    ignored[word] = true
  end
end

function methods:own()
  local out = {}

  for w in pairs(self._own) do out[#out + 1] = w end
  table.sort(out)
  return out
end

function methods:reload()
  self._own, self._small = read_own()
  return self
end

function methods:language()
  return self._dict:language()
end

function spelling.open(lang)
  local dict, why = spell.open(lang)

  if not dict then return nil, why end

  local self = setmetatable({ _dict = dict }, methods)

  return self:reload()
end

function spelling.languages()
  return spell.languages()
end

return spelling
