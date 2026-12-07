-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **A layered picture's document on the host** (`user/lib/paintdoc.lua`,
-- `docs/photoedit.md` P3): a document built, changed, described to the
-- Canvas Kit, written to `document.json` and read back the same, saved and
-- opened through a store in memory - and a corrupt or hostile
-- `document.json` refused, each for its own reason.
--
--     build/host/lua tools/test_paintdoc.lua [trusting]
--
-- `trusting` is the control: a document is taken as `json.lua` parsed it,
-- with none of `paintdoc.decode`'s checks, and the checks that every
-- hostile document is refused must fail.
local control = arg[1]

local function use(path)
  local name = path:match("([^/]+)$")

  return assert(loadfile("user/lib/" .. name, "t", setmetatable({ use = use }, { __index = _G })))()
end

local paintdoc = use("/Kosmos/Libraries/paintdoc.lua")
local json = use("/Kosmos/Libraries/json.lua")

local fails, checks = 0, 0
local function check(ok, what)
  if ok then checks = checks + 1 else fails = fails + 1 print("  " .. what) end
end

-- The control: no checks, only the parse.
local decode = paintdoc.decode

if control == "trusting" then
  decode = function(text)
    local t = json.decode(text)

    if type(t) ~= "table" then return nil, "not JSON" end
    return t
  end
end

-- 1: a document built as Paint builds one: a photograph, layers over it, a
-- group, a mask, a clipped layer.
local doc = assert(paintdoc.new{ w = 6000, h = 4000, depth = 16 })
local photo = assert(doc:add_layer{ kind = "pixels", name = "Harbour at dusk.jpg",
                                    source = "/Home/Photos/Harbour at dusk.jpg" })
local glow = assert(doc:add_layer{ name = "Lamp glow", above = photo.id })
local spots = assert(doc:add_layer{ name = "Spots" })
local wires = assert(doc:add_layer{ name = "Wires removed" })

assert(doc:set(glow.id, "blend", "screen"))
assert(doc:set(glow.id, "opacity", 0.8))
assert(doc:set(photo.id, "locked", true))

local g = assert(doc:group{ spots.id, wires.id })
assert(doc:set(g.id, "name", "Retouch"))

local clipped = assert(doc:add_layer{ name = "Toned", above = glow.id })
assert(doc:set(clipped.id, "clip", true))
glow.mask = doc.next_id
doc.next_id = doc.next_id + 1

check(doc:count() == 6, "six layers, the group among them")
check(not doc:set(glow.id, "blend", "dissolve"), "a blend mode that is not one is refused")
check(not doc:set(glow.id, "opacity", 1.5), "an opacity past 1 is refused")
check(not doc:set(glow.id, "pass_through", false), "only a group passes through")
check(not doc:move(g.id, g.id, 1), "a group cannot go inside itself")

-- The panel's rows: top to bottom, a group before its children.
local rows = doc:rows()
local names = {}
for i, r in ipairs(rows) do names[i] = r.layer.name .. "/" .. r.depth end
check(table.concat(names, ",") == "Retouch/0,Wires removed/1,Spots/1,Toned/0,Lamp glow/0,Harbour at dusk.jpg/0",
      "the rows, top to bottom: " .. table.concat(names, ","))

-- 2: the stack as the Canvas Kit takes it: bottom to top, a group before
-- its children, `canvas.h`'s numbers.
local d = doc:describe()
check(#d == 6, "six entries")
check(d[1].id == photo.id and d[1].kind == 1 and d[1].plane == photo.id and d[1].flags == 1,
      "the photograph first: a visible pixel layer on its own plane")
check(d[2].id == glow.id and d[2].blend == 2 and d[2].opacity == 52428 and d[2].mask == glow.mask
      and d[2].flags == 1 | 4, "the glow: screen, 80%, masked")
check(d[3].id == clipped.id and d[3].flags == 1 | 2, "the toned layer clipped")
check(d[4].id == g.id and d[4].kind == 2 and d[4].plane == 0 and d[4].flags == 1 | 8,
      "the group, passing through, before its children")
check(d[5].parent == g.id and d[6].parent == g.id and d[5].id == spots.id,
      "the group's children name it, bottom to top")

assert(doc:set(spots.id, "visible", false))
check(doc:describe()[5].flags == 0, "a hidden layer is not visible to the canvas")

-- 3: document.json, and back.
local text = doc:encode()
local back, why = paintdoc.decode(text)
check(back ~= nil, "the document reads back: " .. tostring(why))

if back then
  check(back:encode() == text, "and writes the same bytes again")
  check(back.w == 6000 and back.h == 4000 and back.depth == 16, "its size and depth")
  check(json.encode(back:describe()) == json.encode(doc:describe()), "it describes the same stack")
  check(back:find(photo.id).source == photo.source, "a layer's source kept")
  check(back.next_id == doc.next_id, "the next id kept, past the mask's")
end

-- 4: saved and opened, through a store in memory; only the touched layers
-- written, document.json last.
do
  local files, order = {}, {}
  local store = {
    read = function(p) return files[p] end,
    write = function(p, t) files[p] = t order[#order + 1] = p return true end,
    mkdir = function() return true end,
  }
  local wrote = {}
  local canvas = {
    write_layer = function(_, id, path)
      wrote[#wrote + 1] = id
      order[#order + 1] = path
      return 100
    end,
  }

  local n = assert(paintdoc.save(doc, "/Home/Photos/Harbour.paint", canvas, store))
  check(n == 5, "five pixel layers written the first time, not " .. tostring(n))
  check(order[#order] == "/Home/Photos/Harbour.paint/document.json", "document.json written last")
  check(paintdoc.layer_path("/F.paint", 7) == "/F.paint/Layers/7.tiles", "a layer's file")

  wrote = {}
  doc:touched(glow.id)
  n = assert(paintdoc.save(doc, "/Home/Photos/Harbour.paint", canvas, store))
  check(n == 1 and wrote[1] == glow.id, "after one layer changed, one file")

  local opened = paintdoc.open("/Home/Photos/Harbour.paint", store)
  check(opened and opened:encode() == doc:encode(), "the saved document opens the same")
  check(paintdoc.open("/Nowhere.paint", store) == nil, "a folder with no document.json is refused")
end

-- 5: corrupt and hostile documents, each refused.
local function edited(fn)
  local t = json.decode(text)
  fn(t)
  return json.encode(t)
end

local deep = '{"kosmos":"paint","version":1,"width":10,"height":10,"depth":8,"profile":"sRGB","next_id":99,"layers":['
local function group(n, id)
  if n == 0 then
    return ('{"id":%d,"kind":"pixels","name":"x","opacity":1,"blend":"normal","visible":true,"locked":false,"clip":false}'):format(id)
  end
  return ('{"id":%d,"kind":"group","name":"g","opacity":1,"blend":"normal","visible":true,"locked":false,"clip":false,"pass_through":true,"children":[%s]}')
         :format(id, group(n - 1, id + 1))
end
deep = deep .. group(20, 1) .. "]}"

local many = { '{"kosmos":"paint","version":1,"width":10,"height":10,"depth":8,"profile":"sRGB","next_id":5000,"layers":[' }
for i = 1, 4100 do
  many[#many + 1] = ('%s{"id":%d,"kind":"pixels","name":"x","opacity":1,"blend":"normal","visible":true,"locked":false,"clip":false}')
                    :format(i > 1 and "," or "", i)
end
many[#many + 1] = "]}"

local hostile = {
  { "not JSON", text:sub(1, 200) },
  { "a Lua chunk", "return { kosmos = 'paint' }" },
  { "another program's JSON", '{"kosmos":"cut","version":1}' },
  { "a version from the future", edited(function(t) t.version = 2 end) },
  { "a side of nought", edited(function(t) t.width = 0 end) },
  { "a side too large", edited(function(t) t.height = 100000 end) },
  { "a side that is not whole", edited(function(t) t.width = 10.5 end) },
  { "a depth of 12", edited(function(t) t.depth = 12 end) },
  { "two layers with one id", edited(function(t) t.layers[2].id = t.layers[1].id end) },
  { "an id of nought", edited(function(t) t.layers[1].id = 0 end) },
  { "a kind nobody knows", edited(function(t) t.layers[1].kind = "script" end) },
  { "a blend mode nobody knows", edited(function(t) t.layers[2].blend = "dissolve" end) },
  { "an opacity past 1", edited(function(t) t.layers[2].opacity = 7 end) },
  { "an opacity that is text", edited(function(t) t.layers[2].opacity = "1" end) },
  { "visible as a number", edited(function(t) t.layers[1].visible = 1 end) },
  { "a name of a megabyte", edited(function(t) t.layers[1].name = ("x"):rep(1 << 20) end) },
  { "an empty name", edited(function(t) t.layers[1].name = "" end) },
  { "a field nobody knows", edited(function(t) t.layers[1].run = "os.exit()" end) },
  { "a pixel layer with children", edited(function(t) t.layers[1].children = {} end) },
  { "children that are not a list", edited(function(t) t.layers[4].children = { a = 1 } end) },
  { "a layer that is a number", edited(function(t) t.layers[1] = 5 end) },
  { "a mask naming a layer", edited(function(t) t.layers[2].mask = t.layers[1].id end) },
  { "a next_id that is not past every id", edited(function(t) t.next_id = 2 end) },
  { "layers that are an object", edited(function(t) t.layers = { first = t.layers[1] } end) },
  { "groups twenty deep", deep },
  { "4100 layers", table.concat(many) },
}

for _, h in ipairs(hostile) do
  local got = decode(h[2])

  check(got == nil, "refused: " .. h[1])
end

-- And a new document's own checks.
check(paintdoc.new{ w = 0, h = 10 } == nil, "a new document of no width is refused")
check(paintdoc.new{ w = 10, h = 10, depth = 32 } == nil, "a new document of 32 bits is refused")

print(("test_paintdoc: %d checks, %d failed"):format(checks, fails))
os.exit(fails == 0 and 0 or 1)
