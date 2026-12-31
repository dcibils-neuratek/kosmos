-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- formats: which formats Kosmos reads, and what reads each.
--
--   local formats = use("/Kosmos/Libraries/formats.lua")
--   formats.kind("/Home/Harbour.jpg")   -- "picture", or nil when none reads it
--   formats.words("/Home/Harbour.jpg")  -- "JPEG picture", or nil
--   formats.list()                      -- every format, sorted by name
--   formats.reader_for("stl")           -- the translator that reads it, or nil
--   formats.translators()               -- all of them
--
-- A kind is what a file shows as: picture, pdf, word, markdown, text, code,
-- song, film, archive or model. A
-- translator turns a file's bytes into a kind (`docs/preview.md`). It is a
-- Lua file in `/Kosmos/Libraries/translators`, or in `/Home/Translators`
-- for one a person adds.

local pictures = use("/Kosmos/Libraries/pictures.lua")
local types = use("/Kosmos/Libraries/filetypes.lua")

local formats = {}

-- What the kits read, by the ending of a file's name.
local BUILT_IN = {
  { name = "PNG", kind = "picture", reads = { "png" } },
  { name = "JPEG", kind = "picture", reads = { "jpg", "jpeg" } },
  { name = "GIF", kind = "picture", reads = { "gif" } },
  { name = "WebP", kind = "picture", reads = { "webp" } },
  { name = "SVG", kind = "picture", reads = { "svg" } },
  { name = "PDF", kind = "pdf", reads = { "pdf" } },
  { name = "MP3", kind = "song", reads = { "mp3" } },
  { name = "WAV", kind = "song", reads = { "wav" } },
  { name = "MPEG-4", kind = "film", reads = { "mp4", "m4v" } },
  { name = "QuickTime", kind = "film", reads = { "mov" } },
  { name = "glTF", kind = "model", reads = { "gltf", "glb" } },
  { name = "Markdown", kind = "markdown", reads = { "md", "markdown" } },
  { name = "Word", kind = "word", reads = { "docx" } },
  { name = "ZIP", kind = "archive", reads = { "zip" } },
  { name = "Text", kind = "text", reads = { "txt" } },
  { name = "Code", kind = "code",
    reads = { "lua", "c", "h", "cpp", "hpp", "py", "sh", "js", "css", "html", "json", "xml", "yaml",
              "yml", "toml", "ini", "conf", "log", "csv", "tsv" } },
}

local KOSMOS = { dir = "/Kosmos/Libraries/translators", from = "Kosmos" }
local YOURS = { dir = "/Home/Translators", from = "You" }

local WORDS = { picture = "picture", pdf = "document", song = "song", film = "film", model = "model",
                markdown = "document",
                word = "document", archive = "archive" }

local by_ending = {}

for _, f in ipairs(BUILT_IN) do
  for _, ending in ipairs(f.reads) do by_ending[ending] = f end
end

local function ending(path) return tostring(path):lower():match("%.(%w+)$") or "" end

-- The translators in one place, looked for once.
local function translators_in(place)
  if place.found then return place.found end

  place.found = {}

  for _, name in ipairs(fs.list(place.dir) or {}) do
    if name:match("^[%w_%-]+%.lua$") then
      local path = place.dir .. "/" .. name
      local ok, t = pcall(use, path)

      if ok and type(t) == "table" and type(t.name) == "string"
         and (type(t.read) == "function" or type(t.write) == "function") then
        t.reads = type(t.reads) == "table" and t.reads or {}
        t.writes = type(t.writes) == "table" and t.writes or {}
        t.kind, t.from = t.kind or "model", place.from
        place.found[#place.found + 1] = t
        print(("formats: translator %s from %s, reads %s, writes %s"):format(t.name, path,
              table.concat(t.reads, " "), table.concat(t.writes, " ")))
      else
        print(("formats: %s is not a translator: %s"):format(path, tostring(t)))
      end
    end
  end

  return place.found
end

local function reader_in(list, ext)
  for _, t in ipairs(list) do
    for _, e in ipairs(t.reads) do
      if e == ext and type(t.read) == "function" then return t end
    end
  end
end

-- Every translator, Kosmos's first. Each has `name`, `reads` and `writes`,
-- with `read` or `write`, and `from`: "Kosmos" or "You". A person's own are
-- run in the calling program, so only a program that imports files asks.
function formats.translators()
  local out = {}

  for _, place in ipairs({ KOSMOS, YOURS }) do
    for _, t in ipairs(translators_in(place)) do out[#out + 1] = t end
  end

  return out
end

-- The first translator that reads files ending in `ext`, or nil.
function formats.reader_for(ext)
  return reader_in(formats.translators(), ext)
end

-- The endings of every file a translator reads, for the Open panel.
function formats.endings()
  local out = {}

  for _, t in ipairs(formats.translators()) do
    for _, e in ipairs(type(t.read) == "function" and t.reads or {}) do out[#out + 1] = e end
  end

  return out
end

-- What a file shows as, or nil when nothing here reads it. `attrs`, its
-- attributes, saves asking for them. A person's own translators are not run.
function formats.kind(path, attrs)
  if attrs and attrs.kind and attrs.kind ~= "file" then return nil end

  -- A picture inside a ZIP is named by its place in it (`pictures.lua`).
  if pictures.decoder(path) then return "picture" end
  if types.kind_of(path, attrs) == "pdf" then return "pdf" end

  local ext = ending(path)

  if by_ending[ext] then return by_ending[ext].kind end

  local t = reader_in(translators_in(KOSMOS), ext)

  return t and t.kind or nil
end

-- What a file is in words, by its name: "JPEG picture". Nil when
-- `filetypes.describe` says it.
function formats.words(path)
  local f = by_ending[ending(path)]

  return f and WORDS[f.kind] and f.name .. " " .. WORDS[f.kind] or nil
end

-- Every format Kosmos reads: `{ name, kind, reads, from }`, sorted by name.
function formats.list()
  local out = {}

  for _, f in ipairs(BUILT_IN) do
    out[#out + 1] = { name = f.name, kind = f.kind, reads = f.reads, from = "Kosmos" }
  end

  for _, t in ipairs(translators_in(KOSMOS)) do
    if type(t.read) == "function" then
      out[#out + 1] = { name = t.name, kind = t.kind, reads = t.reads, from = t.from }
    end
  end

  table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
  return out
end

return formats
