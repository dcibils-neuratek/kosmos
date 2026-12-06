-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Parameters declared once: what an inspector row shows, what a `.look`
-- stores, and what C reads as a struct's fields (`docs/photoedit.md` P0).
--
--   local params = use("/Kosmos/Libraries/params.lua")
--   local GRADE = params.declare{
--     { name = "exposure", label = "Exposure", min = -5, max = 5, default = 0,
--       step = 0.01, decimals = 2, unit = " EV", signed = true },
--     { name = "contrast", label = "Contrast", min = -1, max = 1, default = 0,
--       step = 0.01, scale = 100, decimals = 0, signed = true },
--     { name = "blend", label = "Blend", kind = "choice",
--       options = { "normal", "multiply", "screen" }, default = "normal" },
--     { name = "invert", label = "Invert", kind = "toggle", default = false },
--   }
--
--   local v = GRADE:defaults()                -- { exposure = 0, ... }
--   GRADE:format("exposure", 0.5)             -- "+0.50 EV"
--   GRADE:parse("exposure", "+0.5")           -- 0.5, or nil
--   GRADE:position("contrast", 0.2)           -- 0.6: where the slider's knob is
--   GRADE:value_at("contrast", 0.6)           -- 0.2, snapped to the step
--   local clean, problems = GRADE:valid(t)    -- a `.look`'s table, checked
--   GRADE:struct(v)                           -- { 0, 0, 0, 0 }: field order
--   GRADE:changed(v)                          -- names not at their default
--
-- **One declaration, three readers.** The inspector draws a row from it
-- (`ui.slider`, `ui.dropdown`, a toggle) and Cut adds its keyframe diamond;
-- a Look and an Automations task name parameters by `name`; the C side
-- receives `struct(values)`, the numbers in declared order, so a field's
-- place in `canvas.h`'s or `grade.h`'s struct is its place here. Adding a
-- parameter is a line here and a field there, in the same order.
--
-- **What comes from a file is untrusted** (`photoedit.md` §3, decision 8):
-- `valid` reads only declared names, takes only numbers that are finite
-- (clamped to the range and snapped to the step), booleans for toggles and
-- one of the options for choices, and says what it refused. Nothing in a
-- `.look` is ever run.
--
-- Pure: `tools/test_params.lua` holds it on the Mac.

local params = {}

local Set = {}
Set.__index = Set

local function finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function snap(p, v)
  if p.step and p.step > 0 then
    v = p.min + math.floor((v - p.min) / p.step + 0.5) * p.step
    -- The arithmetic leaves a tail of floating dust; the step's decimals don't.
    local d = p.decimals_of_step
    v = tonumber(string.format("%." .. d .. "f", v))
  end
  if v < p.min then v = p.min elseif v > p.max then v = p.max end
  return v
end

local function decimals_of(step)
  local s = string.format("%.10f", step):gsub("0+$", "")
  local dot = s:find("%.")
  return dot and #s - dot or 0
end

-- A set from a list of declarations, checked: a bad declaration is the
-- programmer's error and is said at once.
function params.declare(list)
  assert(type(list) == "table", "params.declare takes a list")
  local set = setmetatable({ list = {}, by_name = {} }, Set)

  for i, d in ipairs(list) do
    assert(type(d.name) == "string" and d.name:match("^[%a_][%w_]*$"), "parameter " .. i .. ": a name")
    assert(not set.by_name[d.name], "parameter " .. d.name .. " declared twice")
    local p = {}
    for k, v in pairs(d) do p[k] = v end
    p.kind = p.kind or "number"
    p.label = p.label or p.name
    p.field = i

    if p.kind == "number" then
      assert(finite(p.min) and finite(p.max) and p.min < p.max, p.name .. ": min below max")
      assert(finite(p.default) and p.default >= p.min and p.default <= p.max, p.name .. ": default in range")
      assert(p.step == nil or (finite(p.step) and p.step > 0), p.name .. ": a step above 0")
      p.scale = p.scale or 1
      p.decimals = p.decimals or (p.step and decimals_of(p.step * p.scale) or 2)
      p.decimals_of_step = p.step and decimals_of(p.step) or 10
      p.unit = p.unit or ""
    elseif p.kind == "choice" then
      assert(type(p.options) == "table" and #p.options > 0, p.name .. ": options")
      p.index = {}
      for k, o in ipairs(p.options) do
        assert(type(o) == "string" and not p.index[o], p.name .. ": options are names, once each")
        p.index[o] = k
      end
      p.default = p.default or p.options[1]
      assert(p.index[p.default], p.name .. ": the default is an option")
    elseif p.kind == "toggle" then
      p.default = p.default == true
    else
      error(p.name .. ": a kind is number, choice or toggle, not " .. tostring(p.kind))
    end

    set.list[i] = p
    set.by_name[p.name] = p
  end

  return set
end

local function get(set, name)
  local p = set.by_name[name]
  assert(p, "no parameter " .. tostring(name))
  return p
end

function Set:defaults()
  local v = {}
  for _, p in ipairs(self.list) do v[p.name] = p.default end
  return v
end

-- A number held to its range and step; a choice or toggle as it is if it is one.
function Set:clamp(name, v)
  local p = get(self, name)
  if p.kind == "number" then return finite(v) and snap(p, v) or p.default end
  if p.kind == "choice" then return p.index[v] and v or p.default end
  return v == true
end

-- The text an inspector row shows.
function Set:format(name, v)
  local p = get(self, name)
  if p.kind == "choice" then return tostring(p.labels and p.labels[p.index[v]] or v) end
  if p.kind == "toggle" then return v and "On" or "Off" end
  local shown = v * p.scale
  local text = string.format("%." .. p.decimals .. "f", shown)
  if text:match("^%-0%.?0*$") then text = text:sub(2) end      -- no "-0.00"
  if p.signed and shown > 0 and tonumber(text) ~= 0 then text = "+" .. text end
  return text .. p.unit
end

-- What a person typed into a row, as a value, or nil if it is not one.
function Set:parse(name, text)
  local p = get(self, name)
  if type(text) ~= "string" then return nil end
  text = text:gsub("^%s+", ""):gsub("%s+$", "")
  if p.kind == "choice" then return p.index[text] and text or nil end
  if p.kind == "toggle" then
    if text == "On" then return true elseif text == "Off" then return false end
    return nil
  end
  local unit = p.unit:gsub("^%s+", "")
  if unit ~= "" and text:sub(-#unit) == unit then text = text:sub(1, -#unit - 1):gsub("%s+$", "") end
  local n = tonumber((text:gsub("^%+", "")))
  if not finite(n) then return nil end
  return snap(p, n / p.scale)
end

-- Where a value puts a slider's knob, 0 to 1.
function Set:position(name, v)
  local p = get(self, name)
  assert(p.kind == "number", name .. " is not a slider")
  return (snap(p, finite(v) and v or p.default) - p.min) / (p.max - p.min)
end

-- The value at a knob's place, snapped to the step.
function Set:value_at(name, pos)
  local p = get(self, name)
  assert(p.kind == "number", name .. " is not a slider")
  pos = finite(pos) and math.max(0, math.min(1, pos)) or 0
  return snap(p, p.min + pos * (p.max - p.min))
end

-- A table from outside - a `.look`, an Automations task - as values this
-- set takes, with every parameter present, and the list of what was refused.
function Set:valid(t)
  local out, problems = self:defaults(), {}
  if type(t) ~= "table" then return out, { "not a table" } end

  for k, v in pairs(t) do
    local p = type(k) == "string" and self.by_name[k]
    if not p then
      problems[#problems + 1] = "unknown " .. tostring(k)
    elseif p.kind == "number" then
      if finite(v) then out[k] = snap(p, v) else problems[#problems + 1] = k .. " is not a number" end
    elseif p.kind == "choice" then
      if type(v) == "string" and p.index[v] then out[k] = v else problems[#problems + 1] = k .. " is not an option" end
    else
      if type(v) == "boolean" then out[k] = v else problems[#problems + 1] = k .. " is not on or off" end
    end
  end

  table.sort(problems)
  return out, problems
end

-- The numbers C reads, in declared order: a choice as its option's place
-- counting from 0, a toggle as 0 or 1, a missing value as its default.
function Set:struct(v)
  local out = {}
  for i, p in ipairs(self.list) do
    local x = v[p.name]
    if p.kind == "number" then
      out[i] = finite(x) and snap(p, x) or p.default
    elseif p.kind == "choice" then
      out[i] = (p.index[x] or p.index[p.default]) - 1
    else
      out[i] = x == true and 1 or 0
    end
  end
  return out
end

-- The names whose values are not their defaults, in declared order: what
-- a Look stores, and what the inspector marks as changed.
function Set:changed(v)
  local out = {}
  for _, p in ipairs(self.list) do
    if v[p.name] ~= nil and v[p.name] ~= p.default then out[#out + 1] = p.name end
  end
  return out
end

return params
