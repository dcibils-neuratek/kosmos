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
--   s:accept(word)         the word taken as the person's in this program
--                          at once, and nothing written: Add to Dictionary
--                          in a window, whose writing is `spelling.keep`'s
--   spelling.keep(word)    the word added to the person's words on the disk,
--                          for a window's worker (`win:ask_with`), so a click
--                          never waits on a file (`docs/nowait.md`)
--   spelling.languages()   { "en-US", "es" }
--   spelling.tag(lang)     a document's language as the kit names it:
--                          "en-us" is "en-US"
--
--   local marks = spelling.marks()   what is wrong in a document, kept by
--                                    the table each text is in
--   marks:get(key)                   { text =, spans = } or nil, not checked
--   marks:check(s, key, text)        the text checked whole; its spans
--   marks:typed(s, old, key, text, from, n)
--                                    n bytes typed at `from`: the spans of
--                                    `old`'s text carried to `key`'s, and
--                                    the word a space or a stop ended
--                                    checked; nil when it was not typing
--   marks:forget(s)                  every span `s` now accepts dropped
--   marks:clear()                    everything forgotten: a new language
--
--   local e = spelling.either()      every language there is a dictionary
--                                    for, for text that does not say which:
--                                    `e:words(text)` also returns the
--                                    language it chose, which `e:suggest(
--                                    word, n, language)` takes
--
--   local items, words = spelling.menu(s, found, o)
--                                    the right button's rows for a misspelled
--                                    word, and the words they offer. `found`
--                                    is { word =, language = }. `o.correct(
--                                    with)` puts a word in, `o.accepted(act)`
--                                    follows "ignore" or "accept", `o.asker`
--                                    is the window whose worker keeps the
--                                    word, and `o.kept(ok, why)` its answer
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

-- Taken in this program now; `spelling.keep` writes it, on a worker.
function methods:accept(word)
  if type(word) == "string" and word ~= "" then
    self._own[word] = true
    self._small[word:lower()] = true
  end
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

--------------------------------------------------------------------------
-- Every language at once. A text is checked in the one that finds fewest
-- words wrong; when two find the same, in the one the last text was in.
--------------------------------------------------------------------------

local Either = {}
Either.__index = Either

-- The speller for them all, or nil and why when there is no dictionary.
function spelling.either()
  local self = setmetatable({ all = {} }, Either)
  local why = "there are no dictionaries"

  for _, lang in ipairs(spell.languages()) do
    local s, no = spelling.open(lang)

    if s then self.all[#self.all + 1] = s else why = no end
  end

  if #self.all == 0 then return nil, why end

  self.last = self.all[1]
  return self
end

function Either:words(text)
  local best, found = self.last, self.last:words(text)

  for _, s in ipairs(self.all) do
    if #found == 0 then break end

    local spans = s ~= self.last and s:words(text)

    if spans and #spans < #found then best, found = s, spans end
  end

  self.last = best
  return found, best:language()
end

function Either:suggest(word, n, lang)
  for _, s in ipairs(self.all) do
    if s:language() == lang then return s:suggest(word, n) end
  end

  return self.last:suggest(word, n)
end

function Either:ignore(word) self.last:ignore(word) end

function Either:accept(word)
  for _, s in ipairs(self.all) do s:accept(word) end
end

-- "en-us", as `writedoc` keeps a document's language, is "en-US" to the kit.
function spelling.tag(lang)
  return (tostring(lang or "en-US"):gsub("%-(%a+)$", function(r) return "-" .. r:upper() end))
end

function spelling.menu(s, found, o)
  local word, items, words = found.word, {}, {}

  local function accept(act)
    s[act](s, word)
    o.accepted(act)
  end

  for _, with in ipairs(s:suggest(word, 6, found.language) or {}) do
    words[#words + 1] = with
    items[#items + 1] = { text = with, on_choose = function() o.correct(with) end }
  end

  if #items == 0 then items[1] = { text = "No Suggestions", disabled = true } end

  items[#items + 1] = { separator = true }
  items[#items + 1] = { text = "Ignore", on_choose = function() accept("ignore") end }
  items[#items + 1] = { text = "Add to Dictionary", on_choose = function()
    accept("accept")
    if o.asker then o.asker:ask_with("/Kosmos/Libraries/spelling.lua", "keep", word, o.kept) end
  end }

  return items, words
end

-- The word added to the person's list on the disk, read and written in one
-- go: what Add to Dictionary asks a worker to do. True, or nil and why.
function spelling.keep(word)
  if type(word) ~= "string" or word == "" then
    return nil, "a word to add is some text"
  end

  local saved = prefs.read(NAME)
  local list = type(saved.words) == "table" and saved.words or {}

  for _, w in ipairs(list) do
    if w == word then return true end
  end

  local words = {}
  for _, w in ipairs(list) do
    if type(w) == "string" and w ~= "" then words[#words + 1] = w end
  end
  words[#words + 1] = word
  table.sort(words)
  saved.words = words

  return prefs.write(NAME, saved)
end

--------------------------------------------------------------------------
-- **What is wrong in a document, kept by text** (`docs/office.md`, *The
-- busiest path: typing*).
--
-- Each paragraph's spans are kept under the table its text is in - a
-- paragraph, or a table's cell - and an edit makes a new table for what it
-- touched and leaves the rest (`richtext`), so what an edit did not touch
-- keeps its answer and only the new table is checked. The keys are weak:
-- a paragraph no body or undo step holds any more takes its answer with
-- it. Mail's composer and Present's text boxes stand on the same
-- `richtext`, so this is theirs too.
--
-- **Typing checks the word typing ended**, and nothing else: `typed`
-- carries the paragraph's spans across the bytes typed - shifted after
-- them, dropped where they touch them, since that word is changing - and
-- when what was typed holds a space or a stop, checks the run of text from
-- the space before it, which is the word just finished with its
-- apostrophes and hyphens, as the kit splits it.
--------------------------------------------------------------------------

-- A byte of a word, for where typing ends one: letters, digits, `_`, any
-- byte past ASCII, and the apostrophe and hyphen a word may hold.
local WORDISH = "[%w_\128-\255'%-]"

local Marks = {}
Marks.__index = Marks

function spelling.marks()
  return setmetatable({ by = setmetatable({}, { __mode = "k" }) }, Marks)
end

function Marks:get(key)
  return self.by[key]
end

function Marks:check(s, key, text)
  local spans = s:words(text)

  self.by[key] = { text = text, spans = spans }
  return spans
end

--
-- `n` bytes typed at byte `from` of what `old` held, making `text`, now
-- under `key`. What comes back: the spans, the words checked (each
-- `{ word =, wrong = }`, none when typing ended no word), and whether a word is left
-- unchecked by the caret - the one being typed, or the rest of one typed
-- into - which the window checks when the caret leaves it. Nil when `old`
-- was not checked or `text` is not its text with those bytes put in: the
-- caller checks the text whole.
--
function Marks:typed(s, old, key, text, from, n)
  local before = old and self.by[old]

  if not before or n <= 0 then return nil end

  local was = before.text

  if #text ~= #was + n or text:sub(1, from - 1) ~= was:sub(1, from - 1)
     or text:sub(from + n) ~= was:sub(from) then
    return nil
  end

  local spans = {}

  for _, sp in ipairs(before.spans) do
    if sp.at + sp.len < from then
      spans[#spans + 1] = sp
    elseif sp.at > from then
      spans[#spans + 1] = { at = sp.at + n, len = sp.len }
    end
    -- Touching what was typed: that word is changing, and is not marked.
  end

  local typed_text = text:sub(from, from + n - 1)
  local ends = typed_text:find("[^%w_\128-\255'%-]") ~= nil
  local checked = {}
  local caret = from + n

  if ends then
    -- From the space before what was typed to the caret: the word ended.
    local start = (text:sub(1, from - 1):match(".*()%s") or 0) + 1
    local run = text:sub(start, caret - 1)
    local kept = {}

    for _, sp in ipairs(spans) do
      if sp.at + sp.len <= start or sp.at >= caret then kept[#kept + 1] = sp end
    end

    spans = kept

    local wrong = {}

    for _, sp in ipairs(s:words(run)) do
      spans[#spans + 1] = { at = sp.at + start - 1, len = sp.len }
      wrong[run:sub(sp.at, sp.at + sp.len - 1)] = true
    end

    table.sort(spans, function(a, b) return a.at < b.at end)

    -- Each word of the run, and whether it was wrong: for the log.
    for w in run:gmatch("[%w_\128-\255']+") do
      checked[#checked + 1] = { word = w, wrong = wrong[w] or false }
    end
  end

  local open = typed_text:sub(-1):find(WORDISH) ~= nil
               or (caret <= #text and text:sub(caret, caret):find(WORDISH) ~= nil)

  self.by[key] = { text = text, spans = spans }
  return spans, checked, open
end

-- Every span `s` now accepts dropped: after Add to Dictionary or Ignore.
function Marks:forget(s)
  for _, e in pairs(self.by) do
    local kept = {}

    for _, sp in ipairs(e.spans) do
      if not s:check(e.text:sub(sp.at, sp.at + sp.len - 1)) then kept[#kept + 1] = sp end
    end

    e.spans = kept
  end
end

function Marks:clear()
  self.by = setmetatable({}, { __mode = "k" })
end

return spelling
