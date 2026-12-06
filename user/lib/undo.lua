-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Undo and history: named steps, grouped and coalesced, inside a budget
-- (`docs/photoedit.md` P0, *Undo by tiles*).
--
--   local undo = use("/Kosmos/Libraries/undo.lua")
--   local h = undo.new{
--     budget = 512 * 1024 * 1024,                -- bytes of history, at most
--     apply = function(step, way) ... end,       -- way: "undo" or "redo"
--     drop = function(step, why) ... end,        -- why: "old" or "redo"; may be nil
--   }
--
--   h:push{ name = "Brush on \"Retouch\"", bytes = n, undo = ..., redo = ... }
--   h:push{ name = "Curves", coalesce = "curves 7", undo = old, redo = new }
--   h:seal()                          -- the button went up: the drag is one step
--   h:begin("Merge down") ... h:finish()        -- several pushes, one step
--   h:undo()  h:redo()                -- the name of what was undone, or nil
--   h:go(n)                           -- to n steps applied (the History panel)
--   h:list()                          -- { { name, bytes, applied }, ... } oldest first
--   h:mark_saved()  h:edited()        -- whether the document differs from its file
--
-- **A step is what its owner says it is.** This keeps the list - order,
-- names, sizes, groups, the budget - and never looks inside a step: `undo`
-- and `redo` are whatever `apply` needs, the Canvas Kit's tile set or a
-- fragment of `document.json`. So Paint's document, Cut's `timeline.lua`
-- and, later, Write and Present stand on one list (`photoedit.md` §4).
-- The Text Editor's `textbuf.lua` and Write's `textedit.lua` keep lists of
-- their own today; moving them onto this one is a roadmap item, not a
-- change made here.
--
-- **Coalescing**: a push whose `coalesce` key is the same as the newest
-- step's, while that step is still open, becomes part of it - the first
-- step's `undo` and the newest's `redo` - so a slider dragged through a
-- hundred values is one step, *Curves*. A step closes when `seal` is called
-- (the button went up), when a push with another key comes, or on any undo.
-- The merged step's size is the larger of the two, since it holds one
-- `undo` and one `redo`.
--
-- **The budget**: when the steps' sizes add up past it, steps that were
-- undone go first (`drop(step, "redo")`), then the oldest, each with
-- `drop(step, "old")`, and `dropped` counts those so the History panel can
-- say from where it begins. The newest step applied always stays, however
-- large. Snapshots, which are never dropped, are Tier 2's
-- (P14), and stand beside the list rather than in it.
--
-- Pure: nothing here touches `sys` or `fs`; `tools/test_undo.lua` holds it
-- on the Mac.

local undo = {}

local History = {}
History.__index = History

-- A new history. `apply` is required; `budget` defaults to no limit.
function undo.new(o)
  assert(type(o) == "table" and type(o.apply) == "function", "undo.new needs apply")
  assert(o.budget == nil or (type(o.budget) == "number" and o.budget >= 0), "a budget is bytes")

  return setmetatable({
    apply = o.apply,
    on_drop = o.drop,
    budget = o.budget or math.huge,
    steps = {},             -- oldest first
    at = 0,                 -- how many are applied
    bytes = 0,
    dropped = 0,            -- steps let go off the old end
    open = nil,             -- the coalesce key of the newest step, while open
    groups = {},            -- groups being built, innermost last
    saved = 0,              -- `at` when the document was saved; -1: never again
  }, History)
end

local function drop(h, step, why)
  if h.on_drop then h.on_drop(step, why) end
end

local function size_of(step)
  local b = step.bytes or 0

  assert(type(b) == "number" and b >= 0, "a step's bytes are a number")
  return b
end

-- Steps past `at` are gone the moment anything new is done.
local function forget_redo(h)
  for i = #h.steps, h.at + 1, -1 do
    local s = table.remove(h.steps)

    h.bytes = h.bytes - size_of(s)
    drop(h, s, "redo")
  end
  if h.saved > h.at then h.saved = -1 end
end

-- Past the budget, steps that were undone go first, then the oldest; the
-- newest step applied always stays.
local function keep_budget(h)
  while h.bytes > h.budget and #h.steps > h.at do
    local s = table.remove(h.steps)

    h.bytes = h.bytes - size_of(s)
    if h.saved > #h.steps then h.saved = -1 end
    drop(h, s, "redo")
  end
  while h.bytes > h.budget and h.at > 1 do
    local s = table.remove(h.steps, 1)

    h.bytes = h.bytes - size_of(s)
    h.at = h.at - 1
    h.dropped = h.dropped + 1
    if h.saved == 0 then h.saved = -1 elseif h.saved > 0 then h.saved = h.saved - 1 end
    drop(h, s, "old")
  end
end

-- A step done: on the list, or into the group being built, or into the
-- newest step when it coalesces.
function History:push(step)
  assert(type(step) == "table" and type(step.name) == "string" and step.name ~= "",
         "a step has a name")
  size_of(step)

  local group = self.groups[#self.groups]

  if group then
    group.children[#group.children + 1] = step
    group.bytes = group.bytes + size_of(step)
    return
  end

  forget_redo(self)

  local top = self.steps[#self.steps]

  if step.coalesce ~= nil and top and self.open ~= nil and self.open == step.coalesce
     and self.at == #self.steps then
    local was = size_of(top)

    top.redo = step.redo
    top.bytes = math.max(was, size_of(step))
    self.bytes = self.bytes - was + top.bytes
    if self.saved == self.at then self.saved = -1 end
    keep_budget(self)
    return
  end

  self.steps[#self.steps + 1] = step
  self.at = #self.steps
  self.bytes = self.bytes + size_of(step)
  self.open = step.coalesce
  keep_budget(self)
end

-- The newest step will not take any more coalescing pushes.
function History:seal()
  self.open = nil
end

-- Several pushes made one step, named `name`; `begin` and `finish` nest.
function History:begin(name)
  assert(type(name) == "string" and name ~= "", "a group has a name")
  self.open = nil
  self.groups[#self.groups + 1] = { name = name, children = {}, bytes = 0, group = true }
end

function History:finish()
  local g = table.remove(self.groups)

  assert(g, "finish without begin")
  if #g.children == 0 then return end
  self:push(g)
  self.open = nil
end

local function run(h, step, way)
  if step.group then
    if way == "undo" then
      for i = #step.children, 1, -1 do run(h, step.children[i], way) end
    else
      for i = 1, #step.children do run(h, step.children[i], way) end
    end
  else
    h.apply(step, way)
  end
end

function History:undo()
  assert(#self.groups == 0, "undo inside a group")
  self.open = nil
  if self.at == 0 then return nil end

  local step = self.steps[self.at]

  run(self, step, "undo")
  self.at = self.at - 1
  return step.name
end

function History:redo()
  assert(#self.groups == 0, "redo inside a group")
  self.open = nil
  if self.at == #self.steps then return nil end

  local step = self.steps[self.at + 1]

  run(self, step, "redo")
  self.at = self.at + 1
  return step.name
end

-- To `n` steps applied, undoing or redoing one at a time.
function History:go(n)
  assert(type(n) == "number" and n == math.floor(n), "go to a whole step")
  n = math.max(0, math.min(n, #self.steps))
  while self.at > n do self:undo() end
  while self.at < n do self:redo() end
end

function History:can_undo() return self.at > 0 end
function History:can_redo() return self.at < #self.steps end
function History:undo_name() local s = self.steps[self.at] return s and s.name end
function History:redo_name() local s = self.steps[self.at + 1] return s and s.name end

-- What the History panel lists, oldest first.
function History:list()
  local out = {}

  for i, s in ipairs(self.steps) do
    out[i] = { name = s.name, bytes = size_of(s), applied = i <= self.at }
  end
  return out
end

function History:mark_saved() self.saved = self.at end
function History:edited() return self.saved ~= self.at end

-- A new budget, for when the Canvas Kit says memory is short.
function History:set_budget(bytes)
  assert(type(bytes) == "number" and bytes >= 0, "a budget is bytes")
  self.budget = bytes
  keep_budget(self)
end

return undo
