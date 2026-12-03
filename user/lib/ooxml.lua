-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Office Open XML's package, read (`docs/office.md`, *Opening the other
-- side's files*, O7).
--
--   local ooxml = use("/Kosmos/Libraries/ooxml.lua")
--   local pkg, why = ooxml.open("/Home/Letter.docx")
--   local main = pkg:main()                      -- "word/document.xml"
--   local rels = pkg:relationships(main)         -- by id, and in order
--   local bytes = pkg:part("word/styles.xml")
--   ooxml.parse(bytes, { open = ..., text = ..., close = ... })
--
-- **DOCX, XLSX and PPTX are one package**: a zip of XML parts, a list of
-- what type each part is (`[Content_Types].xml`), and relationships - a
-- part's `_rels/<name>.rels` saying which other parts, or which addresses
-- outside, it refers to and as what. This is that package and nothing
-- about Word; `docxread.lua` maps a document's parts to Write's, and
-- Sheets' and Present's readers will map theirs.
--
-- **Names are the XML Kit's, in this file's prefixes** (`ooxml.NS`): `w:p`
-- is WordprocessingML's paragraph whether the file spelled its namespace
-- `w`, something else, or Strict OOXML's other URI. A reader writes `w:p`
-- and never meets a document's own prefix.
--
-- **A relationship is known by the last word of its type** - `styles`,
-- `image`, `hyperlink` - because Transitional and Strict spell the same
-- type under two prefixes, and nothing a reader does depends on which.
--
-- **The zip is `zip.lua`'s**, each part read when it is asked for, and a
-- package can be made from parts in memory (`ooxml.package`), which is how
-- the Mac's test reads what `docxwrite` wrote without a disk.

local ooxml = {}

local xml = use("/Kosmos/Kits/xml")

-- Every vocabulary a reader here names, by its URI: Transitional first,
-- Strict's spelling of the same beside it.
ooxml.NS = {
  ["http://schemas.openxmlformats.org/wordprocessingml/2006/main"] = "w",
  ["http://purl.oclc.org/ooxml/wordprocessingml/main"] = "w",
  ["http://schemas.openxmlformats.org/officeDocument/2006/relationships"] = "r",
  ["http://purl.oclc.org/ooxml/officeDocument/relationships"] = "r",
  ["http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"] = "wp",
  ["http://purl.oclc.org/ooxml/drawingml/wordprocessingDrawing"] = "wp",
  ["http://schemas.openxmlformats.org/drawingml/2006/main"] = "a",
  ["http://purl.oclc.org/ooxml/drawingml/main"] = "a",
  ["http://schemas.openxmlformats.org/drawingml/2006/picture"] = "pic",
  ["http://purl.oclc.org/ooxml/drawingml/picture"] = "pic",
  ["http://schemas.openxmlformats.org/drawingml/2006/chart"] = "c",
  ["http://purl.oclc.org/ooxml/drawingml/chart"] = "c",
  ["http://schemas.openxmlformats.org/officeDocument/2006/math"] = "m",
  ["http://purl.oclc.org/ooxml/officeDocument/math"] = "m",
  ["http://schemas.openxmlformats.org/spreadsheetml/2006/main"] = "x",
  ["http://purl.oclc.org/ooxml/spreadsheetml/main"] = "x",
  ["http://schemas.openxmlformats.org/presentationml/2006/main"] = "p",
  ["http://purl.oclc.org/ooxml/presentationml/main"] = "p",
  ["http://schemas.openxmlformats.org/markup-compatibility/2006"] = "mc",
  ["http://schemas.microsoft.com/office/word/2010/wordprocessingShape"] = "wps",
  ["http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"] = "wpg",
  ["urn:schemas-microsoft-com:vml"] = "v",
  ["urn:schemas-microsoft-com:office:office"] = "o",
  ["http://schemas.openxmlformats.org/package/2006/content-types"] = "ct",
  ["http://schemas.openxmlformats.org/package/2006/relationships"] = "rel",
  ["http://schemas.openxmlformats.org/package/2006/metadata/core-properties"] = "cp",
  ["http://purl.org/dc/elements/1.1/"] = "dc",
}

-- The most one part may be when it is read: a 100-page document's XML is
-- about 2 MB, and a photograph a few.
ooxml.PART_MOST = 64 * 1024 * 1024

-- `bytes` through the XML Kit with this file's names: true, or nil and why.
function ooxml.parse(bytes, handlers)
  handlers.ns = ooxml.NS
  return xml.parse(bytes, handlers)
end

--------------------------------------------------------------------------
-- Names.
--------------------------------------------------------------------------

-- A part's name as the zip holds it: no leading slash, `.` and `..`
-- walked, `%20` and the like undone (a package names parts as URIs).
local function normal(name)
  name = name:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  name = name:gsub("\\", "/")

  local out = {}

  for piece in name:gmatch("[^/]+") do
    if piece == ".." then
      if #out == 0 then return nil end
      out[#out] = nil
    elseif piece ~= "." then
      out[#out + 1] = piece
    end
  end

  return table.concat(out, "/")
end

ooxml.normal = normal

-- Where a part's relationships are: `word/document.xml` has them in
-- `word/_rels/document.xml.rels`, and the package's own in `_rels/.rels`.
local function rels_of(source)
  if source == "" then return "_rels/.rels" end

  local dir, file = source:match("^(.*/)([^/]*)$")

  return (dir or "") .. "_rels/" .. (file or source) .. ".rels"
end

-- A relationship's target, from the part that names it, as a part's name.
local function target_of(source, target)
  if target:sub(1, 1) == "/" then return normal(target) end

  local dir = source:match("^(.*/)") or ""

  return normal(dir .. target)
end

--------------------------------------------------------------------------
-- A package.
--------------------------------------------------------------------------

local Package = {}
Package.__index = Package

-- A part's bytes, or nil and why. `most` bytes at most, `PART_MOST` if not
-- said.
function Package:part(name, most)
  local real = self.names[name] or self.lower[name:lower()]

  if not real then return nil, "the package holds no " .. name end

  local got = self.cache[real]

  if got then return got end

  local bytes, why = self.reader(real, most or ooxml.PART_MOST)

  if not bytes then return nil, why end

  -- The small parts are read more than once - the relationships, the
  -- styles - and the large ones, the pictures, once.
  if #bytes <= 256 * 1024 then self.cache[real] = bytes end

  return bytes
end

function Package:has(name)
  return (self.names[name] or self.lower[name:lower()]) ~= nil
end

-- Every part's name, in the order the package lists them.
function Package:list()
  return self.order
end

-- The content types: `{ defaults = { png = "image/png" }, overrides = {
-- ["word/document.xml"] = "..." } }`, read once.
function Package:types()
  if self.content then return self.content end

  local out = { defaults = {}, overrides = {} }
  local bytes = self:part("[Content_Types].xml", 1024 * 1024)

  if bytes then
    ooxml.parse(bytes, { open = function(name, a)
      if name == "ct:Default" and a.Extension and a.ContentType then
        out.defaults[a.Extension:lower()] = a.ContentType
      elseif name == "ct:Override" and a.PartName and a.ContentType then
        local part = normal(a.PartName)
        if part then out.overrides[part] = a.ContentType end
      end
    end })
  end

  self.content = out

  return out
end

-- A part's content type: its own, or its extension's; nil when neither.
function Package:type(name)
  local t = self:types()

  return t.overrides[name] or t.overrides[name:lower()]
         or t.defaults[(name:match("%.([^./]+)$") or ""):lower()]
end

--
-- **A part's relationships**: by id, and as a list in the order written -
-- each `{ id, type, kind, target, external }`, `kind` the last word of the
-- type and `target` a part's name, or an address as written when the
-- relationship points outside the package. `source` is the part's name,
-- `""` for the package's own. A part with none has an empty list.
--
function Package:relationships(source)
  local done = self.rels[source]

  if done then return done end

  local out = { by_id = {}, list = {} }
  local bytes = self:part(rels_of(source), 4 * 1024 * 1024)

  if bytes then
    ooxml.parse(bytes, { open = function(name, a)
      if name ~= "rel:Relationship" or not a.Id or not a.Type or not a.Target then
        return
      end

      local external = a.TargetMode == "External"
      local r = { id = a.Id, type = a.Type, kind = a.Type:match("([^/]+)$"),
                  external = external,
                  target = external and a.Target or target_of(source, a.Target) }

      if r.target and not out.by_id[r.id] then
        out.by_id[r.id] = r
        out.list[#out.list + 1] = r
      end
    end })
  end

  self.rels[source] = out

  return out
end

-- The first relationship of `source` of this kind, or nil.
function Package:related(source, kind)
  for _, r in ipairs(self:relationships(source).list) do
    if r.kind == kind and not r.external then return r end
  end
end

-- The package's main part: what its own relationships call the office
-- document, or nil and why.
function Package:main()
  local r = self:related("", "officeDocument")

  if not r or not self:has(r.target) then
    return nil, "it is not an Office document - it names no main part"
  end

  return r.target
end

local function make(names_in_order, reader)
  local pkg = setmetatable({ names = {}, lower = {}, order = {}, cache = {}, rels = {},
                             reader = reader }, Package)

  for _, n in ipairs(names_in_order) do
    if not pkg.names[n] then
      pkg.names[n] = n
      pkg.lower[n:lower()] = pkg.lower[n:lower()] or n
      pkg.order[#pkg.order + 1] = n
    end
  end

  return pkg
end

--
-- **A package from parts in memory**: `{ ["word/document.xml"] = bytes,
-- ... }`, or a list of `{ name =, text = }` as `zip.write` takes them.
--
function ooxml.package(parts)
  local bytes, order = {}, {}

  for k, v in pairs(parts) do
    if type(k) == "string" and type(v) == "string" then
      bytes[k] = v
      order[#order + 1] = k
    end
  end

  table.sort(order)

  for _, e in ipairs(parts) do
    if type(e) == "table" and type(e.name) == "string" and type(e.text) == "string" then
      if not bytes[e.name] then order[#order + 1] = e.name end
      bytes[e.name] = e.text
    end
  end

  return make(order, function(name, most)
    local b = bytes[name]
    if #b > most then return nil, name .. " is larger than it may be" end
    return b
  end)
end

-- **A package from a file**: a `.docx`, `.xlsx` or `.pptx`. Nil and why
-- when it is not a zip, with the file's name in the why.
function ooxml.open(path)
  local zip = use("/Kosmos/Libraries/zip.lua")
  local list, why = zip.entries(path)

  if not list then return nil, why end

  local names = {}

  for _, e in ipairs(list) do
    if not e.dir then names[#names + 1] = e.name end
  end

  local pkg = make(names, function(name, most) return zip.read(path, name, most) end)

  if not pkg:has("[Content_Types].xml") then
    return nil, path .. " is a zip, but not an Office document"
  end

  return pkg
end

return ooxml
