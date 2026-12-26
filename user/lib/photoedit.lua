-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- photoedit: a photograph being edited - its frame (`cropframe.lua`) and how
-- it is developed (`develop.lua`) - and one list of changes over both, which
-- `cropview.lua` and `adjustview.lua` each change through this.
--
--   local e = photoedit.new{ w = 5120, h = 3413, on_change = function() end }
--   e:change("exposure 3", function(e) develop.set(e.recipe, "exposure", 1) end)
--   e:undo() e:redo()
--   e:changed()       whether it differs from how it began
--   e:edited()        whether it changes the photograph at all
--
-- `frame` and `recipe`, in the call, are an edited copy's to begin from.
-- Changes of one name after another are one step. The tables `e.frame` and
-- `e.recipe` stay the same ones.
--
-- Pure: `tools/test_photoedit.lua` holds it on the Mac.

local cropframe = use("/Kosmos/Libraries/cropframe.lua")
local develop = use("/Kosmos/Libraries/develop.lua")

local photoedit = {}
local Edit = {}
Edit.__index = Edit

local MOST_STEPS = 100
local FRAME = { "orientation", "angle", "x", "y", "w", "h" }

local function put(to, from)
  for k in pairs(to) do to[k] = nil end
  for k, v in pairs(from) do to[k] = v end
  return to
end

local function taken(self) return { frame = put({}, self.frame), recipe = put({}, self.recipe) } end

function photoedit.new(spec)
  local self = setmetatable({ frame = cropframe.new(spec.w, spec.h), recipe = develop.new(),
                              undos = {}, redos = {}, on_change = spec.on_change }, Edit)

  if spec.frame then self.frame:load(spec.frame) end
  if spec.recipe then put(self.recipe, spec.recipe) end
  self.began = taken(self)
  return self
end

function Edit:change(name, f)
  if not name or name ~= self.last then
    self.undos[#self.undos + 1] = taken(self)
    if #self.undos > MOST_STEPS then table.remove(self.undos, 1) end
  end

  self.last, self.redos = name, {}
  f(self)
  if self.on_change then self.on_change(self) end
end

-- The next change is a step of its own, whatever its name.
function Edit:seal() self.last = nil end

local function back(self, from, to)
  local was = table.remove(from)

  if not was then return false end

  to[#to + 1] = taken(self)
  put(self.frame, was.frame)
  put(self.recipe, was.recipe)
  self.last = nil
  if self.on_change then self.on_change(self) end
  return true
end

function Edit:undo() return back(self, self.undos, self.redos) end
function Edit:redo() return back(self, self.redos, self.undos) end

function Edit:turn(how) self:change(nil, function(e) e.frame:turn(how) end) end

-- The photograph as it was taken.
function Edit:reset()
  self:change(nil, function(e)
    e.frame:reset()
    put(e.recipe, develop.new())
  end)
end

function Edit:changed()
  for _, k in ipairs(FRAME) do
    if self.frame[k] ~= self.began.frame[k] then return true end
  end

  return not develop.same(self.recipe, self.began.recipe)
end

function Edit:edited() return self.frame:changed() or not develop.plain(self.recipe) end

return photoedit
