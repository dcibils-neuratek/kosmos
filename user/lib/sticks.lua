-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a window does with a stick: ejects it, deletes files on it, and
-- copies files onto it (`docs/drivewrite.md`). Tracker and Drives share it.
--
-- `eject`, `remove` and `volumes` ask servers that may take seconds. A window
-- calls them on its worker, with `win:ask_with(sticks.PATH, name, args, done)`.

local drivelist = use("/Kosmos/Libraries/drivelist.lua")
local files = use("/Kosmos/Libraries/files.lua")

local sticks = {}

sticks.PATH = "/Kosmos/Libraries/sticks.lua"

-- What a window says when a stick's file is dropped on the Trash.
sticks.NO_TRASH = "A stick has no Trash: delete it in Tracker"

-- The volume a path is on, or nil: "/Drives/TRAVEL/a" is on "TRAVEL".
function sticks.volume_of(path)
  return tostring(path or ""):match("^/Drives/([^/]+)")
end

-- True when a copy from `from` into `into` goes onto a drive, or off one.
function sticks.crosses(from, into)
  return sticks.volume_of(from) ~= sticks.volume_of(into)
end

-- The volumes of `list` on the same stick as `volume`, itself included.
local function on_same_stick(volume, list)
  local out = {}

  for _, v in ipairs(list or { volume }) do
    if v.unit == volume.unit then out[#out + 1] = v end
  end

  return out
end

-- True for a volume on a stick, when nothing Kosmos runs from is on it.
-- `list` is every volume, as `fs.volumes` gives them.
function sticks.can_eject(volume, list)
  if not volume or not drivelist.on_stick(volume) then return false end

  for _, v in ipairs(on_same_stick(volume, list)) do
    if drivelist.held_path(v) then return false end
  end

  return true
end

-- Ejects the stick `a.path` is on and posts what became of it. Returns true,
-- or nil and why.
function sticks.eject(a)
  local ok, why = fs.send(a.path, { type = "eject" })
  local notify = use("/Kosmos/Libraries/notify.lua")

  if ok then
    notify.post{ title = "You can remove " .. a.name,
                 body = "Everything you copied is on it." }
    return true
  end

  notify.post{ title = "Couldn't eject " .. a.name, body = tostring(why) }
  return nil, tostring(why)
end

-- The words for a stick asked to come out while `left` bytes are still being
-- copied, at `rate` bytes a second.
function sticks.finishing(name, left, rate)
  local words = files.size(left) .. " left to write"

  if (rate or 0) > 0 then
    local seconds = math.max(1, (left + rate - 1) // rate)

    if seconds < 90 then
      words = ("%s - about %d second%s"):format(words, seconds, seconds == 1 and "" or "s")
    else
      words = ("%s - about %d minutes"):format(words, (seconds + 30) // 60)
    end
  end

  return "Finishing " .. name .. " first", words .. ". Kosmos tells you when you can remove it."
end

-- Posts those words.
function sticks.say_finishing(a)
  local title, body = sticks.finishing(a.name, a.left, a.rate)

  use("/Kosmos/Libraries/notify.lua").post{ title = title, body = body }
  return true
end

-- The question before a delete: its title and the line under it.
function sticks.question(names, volume)
  local what = #names == 1 and names[1] or (#names .. " items")

  return ("Delete %s from %s?"):format(what, volume),
         "It does not go to the Trash: a stick goes to other computers, "
         .. "and the Trash stays on this one."
end

-- Deletes each path for good and stops at the first that will not go. Returns
-- { done, failed, why }.
function sticks.remove(paths)
  for i, path in ipairs(paths) do
    local ok, why = files.remove(path)

    if not ok then return { done = i - 1, failed = path, why = tostring(why) } end
  end

  return { done = #paths }
end

-- Every volume plugged in, for `win:ask_with`.
function sticks.volumes()
  return fs.volumes("/Drives") or {}
end

-- What changes when a volume comes, goes or fills: two lists with the same
-- key show the same thing.
function sticks.key(list)
  local out = {}

  for _, v in ipairs(list) do
    out[#out + 1] = ("%s/%d/%d"):format(v.name, v.unit or 0, v.free or 0)
  end

  return table.concat(out, "|")
end

-- "57.6 GB free on TRAVEL" for a path on a listed volume, or nil.
function sticks.free_words(path, list)
  local name = sticks.volume_of(path)

  for _, v in ipairs(name and list or {}) do
    if v.name == name and v.free and v.readable then
      return files.size(v.free) .. " free on " .. drivelist.label(v)
    end
  end

  return nil
end

return sticks
