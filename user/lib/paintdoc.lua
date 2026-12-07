-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **A layered picture's document** (`docs/photoedit.md` 4, *The doors*):
-- the layer tree and each layer's properties, the `.paint` folder's
-- `document.json` read and written, and the stack described to the Canvas
-- Kit in `canvas.h`'s fields. No pixels: those are the Canvas Kit's, in its
-- planes and its `Layers/<id>.tiles` files.
--
--   local paintdoc = use("/Kosmos/Libraries/paintdoc.lua")
--   local doc = paintdoc.new{ w = 6000, h = 4000, depth = 16 }
--   local l = doc:add_layer{ kind = "pixels", name = "Spots", above = id }
--   doc:set(l.id, "blend", "multiply")  doc:set(l.id, "opacity", 0.8)
--   doc:move(id, parent_id, index)      doc:group{ a, b }   doc:remove(id)
--   doc:rows()          -- the layers panel's rows, top to bottom, with depth
--   doc:describe()      -- the stack, bottom to top, for canvas:set
--   local text = doc:encode()                 -- document.json
--   local doc, why = paintdoc.decode(text)    -- nil and why if it is not one
--   paintdoc.save(doc, "/Home/Photos/Harbour.paint", canvas)
--   local doc, why = paintdoc.open("/Home/Photos/Harbour.paint")
--
-- Used by Kosmos Paint first; Cut, placing a `.paint` on a track, and Photo
-- Viewer's edits (`docs/photos.md` V4) after it - which is why it is a
-- library and not Paint's own.
--
-- **`document.json` is untrusted** (`photoedit.md` 3): a document can come
-- from another machine. It is parsed by `json.lua`, never run, and read
-- field by field: each field has a type and a range, an unknown kind or
-- blend mode is refused, ids are unique and positive, a group's children
-- are layers and the tree is no deeper than `MAX_DEPTH`, and a mask names
-- no layer. Anything else refuses the whole document, with a sentence that
-- says which field; nothing half-read is handed back.
--
-- **The `.tiles` files are the Canvas Kit's** (`canvas_kosmos.c` says their
-- shape), written only for a layer whose pixels changed since the last save
-- - `doc:touched(id)` says one did - so saving after a stroke on one layer
-- writes one file and `document.json`.

local paintdoc = {}

local json = use("/Kosmos/Libraries/json.lua")

paintdoc.VERSION = 1
paintdoc.MAX_LAYERS = 4096
paintdoc.MAX_DEPTH = 16
paintdoc.MAX_SIDE = 32768
paintdoc.MAX_NAME = 200

-- `blendmode.h`'s order: what `describe` sends is the index, less one.
paintdoc.BLENDS = {
  "normal", "multiply", "screen", "overlay", "darken", "lighten",
  "colour-dodge", "colour-burn", "hard-light", "soft-light",
  "difference", "exclusion", "add", "linear-burn",
}

-- What a person reads, in the same order (`docs/photoedit.html`).
paintdoc.BLEND_NAMES = {
  "Normal", "Multiply", "Screen", "Overlay", "Darken", "Lighten",
  "Colour Dodge", "Colour Burn", "Hard Light", "Soft Light",
  "Difference", "Exclusion", "Add", "Linear Burn",
}

local BLEND_INDEX = {}
for i, n in ipairs(paintdoc.BLENDS) do BLEND_INDEX[n] = i - 1 end

-- `canvas.h`'s numbers, the same as the kit's `canvas.PIXELS` and the rest.
local PIXELS, GROUP = 1, 2
local VISIBLE, CLIP, MASK_ON, PASS_THROUGH = 1, 2, 4, 8

local KINDS = { pixels = true, group = true }

local Doc = {}
Doc.__index = Doc

local function new_doc(w, h, depth, profile)
  return setmetatable({
    w = w, h = h, depth = depth, profile = profile or "sRGB",
    root = {},                -- the top level's layers, bottom to top
    next_id = 1,
    touched_ids = {},         -- layers whose pixels changed since the last save
  }, Doc)
end

--
-- A new document: `w`, `h` 1 to 32768, `depth` 8 or 16.
--
function paintdoc.new(spec)
  local w, h, depth = spec.w, spec.h, spec.depth or 8

  if math.type(w) ~= "integer" or math.type(h) ~= "integer"
     or w < 1 or h < 1 or w > paintdoc.MAX_SIDE or h > paintdoc.MAX_SIDE then
    return nil, "a side is 1 to 32768 pixels"
  end

  if depth ~= 8 and depth ~= 16 then return nil, "the depth is 8 or 16" end

  return new_doc(w, h, depth, spec.profile)
end

--------------------------------------------------------------------------
-- The tree.
--------------------------------------------------------------------------

-- The layer `id`, the list it is in, its place there and its group (or nil).
local function find_in(list, id, group)
  for i, l in ipairs(list) do
    if l.id == id then return l, list, i, group end

    if l.children then
      local a, b, c, d = find_in(l.children, id, l)

      if a then return a, b, c, d end
    end
  end
end

function Doc:find(id) return find_in(self.root, id, nil) end

local function each(list, fn, depth, group)
  for _, l in ipairs(list) do
    fn(l, depth, group)

    if l.children then each(l.children, fn, depth + 1, l) end
  end
end

function Doc:each(fn) each(self.root, fn, 0, nil) end

function Doc:count()
  local n = 0

  self:each(function() n = n + 1 end)
  return n
end

local function fresh(self)
  local id = self.next_id

  self.next_id = id + 1
  return id
end

--
-- A layer: `kind` "pixels" or "group", a `name`, and where - `above` a
-- layer (in that layer's list), or at the top of `parent`'s, or at the top
-- of the document. Returns the layer.
--
function Doc:add_layer(spec)
  spec = spec or {}

  local kind = spec.kind or "pixels"

  if not KINDS[kind] then return nil, "no such kind of layer: " .. tostring(kind) end
  if self:count() >= paintdoc.MAX_LAYERS then return nil, "a document has at most 4096 layers" end

  local l = {
    id = fresh(self), kind = kind,
    name = spec.name or (kind == "group" and "Group" or "Layer"),
    opacity = 1, blend = "normal", visible = true, locked = false, clip = false,
  }

  if kind == "group" then
    l.children, l.pass_through = {}, true
  end

  if spec.source then l.source = spec.source end

  local list, at = self.root, #self.root + 1

  if spec.above then
    local _, in_list, i = self:find(spec.above)

    if not in_list then return nil, "no such layer to add above" end

    list, at = in_list, i + 1
  elseif spec.parent then
    local g = self:find(spec.parent)

    if not g or not g.children then return nil, "no such group" end

    list, at = g.children, #g.children + 1
  end

  table.insert(list, at, l)
  self.touched_ids[l.id] = kind == "pixels" or nil
  return l
end

local SETTERS = {
  name = function(v)
    return type(v) == "string" and #v > 0 and #v <= paintdoc.MAX_NAME and v or nil
  end,
  opacity = function(v)
    return type(v) == "number" and v >= 0 and v <= 1 and v or nil
  end,
  blend = function(v) return BLEND_INDEX[v] and v or nil end,
  visible = function(v) if type(v) == "boolean" then return v end end,
  locked = function(v) if type(v) == "boolean" then return v end end,
  clip = function(v) if type(v) == "boolean" then return v end end,
  pass_through = function(v) if type(v) == "boolean" then return v end end,
}

--
-- One property of a layer, checked: name, opacity (0 to 1), blend (a name
-- in `BLENDS`), visible, locked, clip, pass_through (a group's).
--
function Doc:set(id, key, value)
  local l = self:find(id)

  if not l then return nil, "no such layer" end

  local check = SETTERS[key]

  if not check then return nil, "no such property: " .. tostring(key) end
  if key == "pass_through" and l.kind ~= "group" then return nil, "only a group passes through" end

  local v = check(value)

  if v == nil then return nil, ("%s cannot be %s"):format(key, tostring(value)) end

  l[key] = v
  return true
end

function Doc:remove(id)
  local _, list, i = self:find(id)

  if not list then return nil, "no such layer" end

  local gone = table.remove(list, i)

  each({ gone }, function(l) self.touched_ids[l.id] = nil end, 0)
  return gone
end

local function contains(l, id)
  if l.id == id then return true end

  for _, c in ipairs(l.children or {}) do
    if contains(c, id) then return true end
  end

  return false
end

--
-- A layer moved to place `index` (1 is the bottom) of `parent`'s list - a
-- group's id, or nil for the document's top level.
--
function Doc:move(id, parent, index)
  local l, list, i = self:find(id)

  if not l then return nil, "no such layer" end

  local to = self.root

  if parent then
    local g = self:find(parent)

    if not g or not g.children then return nil, "no such group" end
    if contains(l, parent) then return nil, "a group cannot go inside itself" end

    to = g.children
  end

  table.remove(list, i)
  index = math.max(1, math.min(#to + 1, math.tointeger(index) or (#to + 1)))
  table.insert(to, index, l)
  return true
end

--
-- The layers `ids`, all in one list, put into a new group where the
-- highest of them was. Returns the group.
--
function Doc:group(ids)
  if #ids == 0 then return nil, "nothing to group" end

  local list, places = nil, {}

  for _, id in ipairs(ids) do
    local _, in_list, i = self:find(id)

    if not in_list then return nil, "no such layer" end
    if list and in_list ~= list then return nil, "the layers are in different groups" end

    list = in_list
    places[#places + 1] = i
  end

  table.sort(places)

  local g = { id = fresh(self), kind = "group", name = "Group", children = {},
              opacity = 1, blend = "normal", visible = true, locked = false,
              clip = false, pass_through = true }

  for k = #places, 1, -1 do
    table.insert(g.children, 1, table.remove(list, places[k]))
  end

  table.insert(list, places[1], g)
  return g
end

-- A layer's pixels changed (a place, a stroke): saved next time.
function Doc:touched(id) self.touched_ids[id] = true end

--
-- **The layers panel's rows**, top to bottom as the panel shows them: each
-- `{ layer = l, depth = d, group = g }`, a group before its children.
--
function Doc:rows()
  local out = {}

  local function walk(list, depth, group)
    for i = #list, 1, -1 do
      local l = list[i]

      out[#out + 1] = { layer = l, depth = depth, group = group }

      if l.children then walk(l.children, depth + 1, l) end
    end
  end

  walk(self.root, 0, nil)
  return out
end

--
-- **The stack as the Canvas Kit takes it** (`canvas.h`): one entry a
-- layer, bottom to top within its parent, a group before its children. A
-- pixel layer's plane is its id, and so is a mask's.
--
function Doc:describe()
  local out = {}

  local function walk(list, parent)
    for _, l in ipairs(list) do
      local flags = 0

      if l.visible then flags = flags | VISIBLE end
      if l.clip then flags = flags | CLIP end
      if l.mask then flags = flags | MASK_ON end
      if l.kind == "group" and l.pass_through then flags = flags | PASS_THROUGH end

      out[#out + 1] = {
        id = l.id, parent = parent, kind = l.kind == "group" and GROUP or PIXELS,
        flags = flags, blend = BLEND_INDEX[l.blend] or 0,
        opacity = math.floor(l.opacity * 65535 + 0.5),
        plane = l.kind == "pixels" and l.id or 0, mask = l.mask or 0,
      }

      if l.children then walk(l.children, l.id) end
    end
  end

  walk(self.root, 0)
  return out
end

--------------------------------------------------------------------------
-- document.json.
--------------------------------------------------------------------------

local function layer_out(l)
  local t = {
    id = l.id, kind = l.kind, name = l.name, opacity = l.opacity, blend = l.blend,
    visible = l.visible, locked = l.locked, clip = l.clip,
  }

  if l.mask then t.mask = l.mask end
  if l.source then t.source = l.source end

  if l.children then
    t.pass_through = l.pass_through
    t.children = {}

    for i, c in ipairs(l.children) do t.children[i] = layer_out(c) end
  end

  return t
end

function Doc:encode()
  local layers = {}

  for i, l in ipairs(self.root) do layers[i] = layer_out(l) end

  return json.encode({
    kosmos = "paint", version = paintdoc.VERSION,
    width = self.w, height = self.h, depth = self.depth, profile = self.profile,
    next_id = self.next_id,
    layers = layers,
  }, "  ") .. "\n"
end

-- Field by field. `why` is a sentence naming the field.
local function want(t, key, kind, where)
  local v = t[key]

  if kind == "integer" then
    if math.type(v) ~= "integer" then return nil, ("%s: %s is not a whole number"):format(where, key) end
  elseif kind == "number" then
    if type(v) ~= "number" or v ~= v then return nil, ("%s: %s is not a number"):format(where, key) end
  elseif type(v) ~= kind then
    return nil, ("%s: %s is not a %s"):format(where, key, kind)
  end

  return v
end

local KNOWN = {
  id = true, kind = true, name = true, opacity = true, blend = true, visible = true,
  locked = true, clip = true, mask = true, source = true, pass_through = true, children = true,
}

local function layer_in(t, depth, seen, count)
  if type(t) ~= "table" then return nil, "a layer is not an object" end
  if depth > paintdoc.MAX_DEPTH then return nil, "groups are nested too deep" end

  count[1] = count[1] + 1
  if count[1] > paintdoc.MAX_LAYERS then return nil, "more than 4096 layers" end

  for k in pairs(t) do
    if not KNOWN[k] then return nil, ("a layer has a field this does not know: %s"):format(tostring(k)) end
  end

  local id, why = want(t, "id", "integer", "a layer")
  if not id then return nil, why end
  if id < 1 or id > 0x7fffffff then return nil, "a layer's id is out of range" end
  if seen[id] then return nil, ("two layers have the id %d"):format(id) end
  seen[id] = true

  local where = "layer " .. id
  local l = { id = id }

  l.kind, why = want(t, "kind", "string", where)
  if not l.kind then return nil, why end
  if not KINDS[l.kind] then return nil, where .. ": no such kind: " .. l.kind end

  l.name, why = want(t, "name", "string", where)
  if not l.name then return nil, why end
  if #l.name == 0 or #l.name > paintdoc.MAX_NAME then return nil, where .. ": its name's length" end

  l.opacity, why = want(t, "opacity", "number", where)
  if not l.opacity then return nil, why end
  if l.opacity < 0 or l.opacity > 1 then return nil, where .. ": opacity is 0 to 1" end

  l.blend, why = want(t, "blend", "string", where)
  if not l.blend then return nil, why end
  if not BLEND_INDEX[l.blend] then return nil, where .. ": no such blend mode: " .. l.blend end

  for _, key in ipairs({ "visible", "locked", "clip" }) do
    local v = t[key]

    if type(v) ~= "boolean" then return nil, ("%s: %s is not true or false"):format(where, key) end
    l[key] = v
  end

  if t.mask ~= nil then
    local m

    m, why = want(t, "mask", "integer", where)
    if not m then return nil, why end
    if m < 1 or m > 0x7fffffff then return nil, where .. ": its mask's id is out of range" end
    l.mask = m
  end

  if t.source ~= nil then
    if type(t.source) ~= "string" or #t.source > 1024 then return nil, where .. ": its source" end
    l.source = t.source
  end

  if l.kind == "group" then
    if type(t.pass_through) ~= "boolean" then return nil, where .. ": pass_through is not true or false" end
    l.pass_through = t.pass_through

    local kids = t.children

    if kids == json.null or kids == nil then kids = {} end
    if type(kids) ~= "table" then return nil, where .. ": its children are not a list" end

    l.children = {}

    for i = 1, #kids do
      local c

      c, why = layer_in(kids[i], depth + 1, seen, count)
      if not c then return nil, why end
      l.children[i] = c
    end

    for k in pairs(kids) do
      if math.type(k) ~= "integer" or k < 1 or k > #kids then
        return nil, where .. ": its children are not a list"
      end
    end
  elseif t.children ~= nil or t.pass_through ~= nil then
    return nil, where .. ": only a group has children"
  end

  return l
end

--
-- **A `document.json` read back**: a document, or nil and a sentence. The
-- text is parsed and never run, and every field is checked (above).
--
function paintdoc.decode(text)
  if type(text) ~= "string" then return nil, "no document" end
  if #text > 16 * 1024 * 1024 then return nil, "the document is larger than one can be" end

  local t, why = json.decode(text)

  if not t then return nil, "not JSON: " .. tostring(why) end
  if type(t) ~= "table" then return nil, "not a document" end
  if t.kosmos ~= "paint" then return nil, "not a Kosmos Paint document" end
  if t.version ~= paintdoc.VERSION then return nil, "a version of the document this does not read" end

  local w, h, depth = t.width, t.height, t.depth

  if math.type(w) ~= "integer" or math.type(h) ~= "integer"
     or w < 1 or h < 1 or w > paintdoc.MAX_SIDE or h > paintdoc.MAX_SIDE then
    return nil, "its size is not one a document can be"
  end

  if depth ~= 8 and depth ~= 16 then return nil, "its depth is not 8 or 16" end
  if type(t.profile) ~= "string" or #t.profile > 64 then return nil, "its colour profile" end

  local next_id = t.next_id

  if math.type(next_id) ~= "integer" or next_id < 1 or next_id > 0x7fffffff then
    return nil, "its next_id"
  end

  local doc = new_doc(w, h, depth, t.profile)
  local layers = t.layers

  if layers == json.null or layers == nil then layers = {} end
  if type(layers) ~= "table" then return nil, "its layers are not a list" end

  local seen, count = {}, { 0 }

  for i = 1, #layers do
    local l

    l, why = layer_in(layers[i], 1, seen, count)
    if not l then return nil, why end
    doc.root[i] = l
  end

  for k in pairs(layers) do
    if math.type(k) ~= "integer" or k < 1 or k > #layers then return nil, "its layers are not a list" end
  end

  local highest = 0

  for id in pairs(seen) do
    if id > highest then highest = id end
  end

  -- A mask is a plane of its own, and never names a layer.
  local bad = nil

  doc:each(function(l)
    if l.mask and seen[l.mask] then bad = ("layer %d: its mask names a layer"):format(l.id) end
    if l.mask and l.mask > highest then highest = l.mask end
  end)

  if bad then return nil, bad end
  if next_id <= highest then return nil, "its next_id is not past every id" end

  doc.next_id = next_id
  return doc
end

--------------------------------------------------------------------------
-- The folder.
--------------------------------------------------------------------------

-- The system's files, unless a test hands its own: read, write, mkdir.
local function system_store()
  return {
    read = function(path) return fs.read(path) end,
    write = function(path, text) return fs.write(path, text) end,
    mkdir = function(path)
      if fs.getattr(path) then return true end
      return fs.send(path, { type = "mkdir" })
    end,
  }
end

paintdoc.LAYERS = "Layers"

function paintdoc.layer_path(folder, id)
  return ("%s/%s/%d.tiles"):format(folder, paintdoc.LAYERS, id)
end

--
-- **Saved**: `Layers/<id>.tiles` for each pixel layer whose pixels changed
-- (the Canvas Kit's `write_layer`), then `document.json` - last, so a
-- document whose layers are not all written is never named by one. `canvas`
-- may be nil, for a document with nothing touched.
--
function paintdoc.save(doc, folder, canvas, store)
  store = store or system_store()

  local ok, why = store.mkdir(folder)

  if not ok then return nil, "the folder could not be made: " .. tostring(why) end

  ok, why = store.mkdir(folder .. "/" .. paintdoc.LAYERS)
  if not ok then return nil, "the layers' folder could not be made: " .. tostring(why) end

  local written = 0
  local failed = nil

  doc:each(function(l)
    if failed or l.kind ~= "pixels" or not doc.touched_ids[l.id] then return end

    if not canvas then
      failed = "no canvas to write the layers from"
      return
    end

    local put, err = canvas:write_layer(l.id, paintdoc.layer_path(folder, l.id))

    if not put then failed = ("layer %d: %s"):format(l.id, tostring(err)) return end

    written = written + 1
  end)

  if failed then return nil, failed end

  ok, why = store.write(folder .. "/document.json", doc:encode())
  if not ok then return nil, "document.json could not be written: " .. tostring(why) end

  doc.touched_ids = {}
  return written
end

--
-- **Opened**: `document.json` read and checked. The layers' pixels are read
-- by the caller into its canvas, `paintdoc.layer_path` naming each file.
--
function paintdoc.open(folder, store)
  store = store or system_store()

  local text, why = store.read(folder .. "/document.json")

  if type(text) ~= "string" then
    return nil, "no document.json: " .. tostring(why or "it is not there")
  end

  return paintdoc.decode(text)
end

return paintdoc
