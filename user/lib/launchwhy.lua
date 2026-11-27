-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Why an application did not start, in a person's words
-- (`docs/launchfail.html`, agreed 22 November 2026; Diego, after Quake III
-- and Flight would not open on the M700: "and also it does not say why",
-- "we should show a window with the error message for me to understand why
-- is not working").
--
--   local why = use("/Kosmos/Libraries/launchwhy.lua")
--   why.write(path, facts)      what the window manager knows, kept in a file
--   why.read(path)              the same, read back by the window
--   why.explain(facts)          { title, why, said, buttons }
--
-- **The facts**, one line each, `key value`:
--
--   program   the file that was asked for
--   title     the application's name, as its header gives it
--   icon      its picture
--   kind      `start` - the launch was refused; `stopped` - it ran and
--             ended before it opened a window; `install` - it was being
--             brought from the package server, and was not
--   said      the system's own sentence, kept for a report
--   package   the package that brings it, when the server's index has one
--   server    the package server, when the boot named one
--   bytes     what an update would download
--   code      the exit code of one that stopped
--
-- One door for the sentence: the window manager writes the facts and the
-- window, `launchfail`, explains them - and `tools/test_launchwhy.lua`
-- holds every case of the table in `launchfail.html` to its words.

local why = {}

local KEYS = { "program", "title", "icon", "kind", "said", "package", "server", "bytes", "code" }

-- A value is one line: a newline in what the system said would start a key.
local function one_line(v)
  return tostring(v):gsub("[\r\n]+", " ")
end

function why.text(facts)
  local out = {}

  for _, k in ipairs(KEYS) do
    local v = facts[k]

    if v ~= nil and v ~= "" then out[#out + 1] = k .. " " .. one_line(v) end
  end

  return table.concat(out, "\n") .. "\n"
end

function why.parse(text)
  local facts = {}

  for line in tostring(text or ""):gmatch("[^\n]+") do
    local k, v = line:match("^(%w+) (.*)$")

    if k then facts[k] = v end
  end

  facts.bytes = tonumber(facts.bytes)
  facts.code = tonumber(facts.code)
  return facts
end

function why.write(path, facts)
  return fs.write(path, why.text(facts))
end

function why.read(path)
  local text = fs.read(path)

  return type(text) == "string" and why.parse(text) or nil
end

-- "75 MB", "1.5 MB", "3 KB" - as the menus say a size (`deskbarmenu.size_of`).
local function size(bytes)
  bytes = tonumber(bytes) or 0

  if bytes >= 10 * 1048576 then return ("%d MB"):format(bytes // 1048576) end
  if bytes >= 1048576 then return ("%.1f MB"):format(bytes / 1048576) end

  return ("%d KB"):format(math.max(1, bytes // 1024))
end

why.size = size

--
-- **What the window says.** `buttons` in the order they stand, left to
-- right; `left` is one that stands apart at the left, `go` the default -
-- what Return does. An `action` is the window's to carry out: `update`,
-- `retry`, `tracker`, `log`, `close`.
--
function why.explain(f)
  local name = (f.title and f.title ~= "") and f.title
               or tostring(f.program or "It"):match("([^/]+)%.lua$") or "It"
  local said = tostring(f.said or "")
  local out = { title = name .. " did not start", said = said }
  local ok = { text = "OK", action = "close", go = true }

  if f.kind == "install" then
    out.title = name .. " could not be installed"

    if said:find("did not answer", 1, true) or said:find("no package server", 1, true) then
      out.why = "The package server did not answer, so it could not be brought. "
                .. "When the server is running again, try once more."
    else
      out.why = "It could not be brought from the package server"
                .. (f.server and (" at " .. f.server) or "") .. "."
    end

    out.buttons = { { text = "Cancel", action = "close" },
                    { text = "Try again", action = "retry", go = true } }
  elseif said:find("built for another Kosmos", 1, true) then
    if f.package and f.server then
      out.why = ("It was made for another version of Kosmos, and has to be updated to "
                 .. "run on this one. The package server has a copy for this one, %s.")
                :format(size(f.bytes))
      out.buttons = { { text = "Cancel", action = "close" },
                      { text = "Update and open", action = "update", go = true } }
    else
      out.why = "It was made for another version of Kosmos, and this machine has no "
                .. "package server to update it from. Write the stick again from this "
                .. "build, or boot the machine from the Mac."
      out.buttons = { ok }
    end
  elseif f.kind == "stopped" then
    out.title = name .. " stopped while starting"
    out.why = "It stopped before it opened a window. The log has what it said last."
    out.buttons = { { text = "Show the log", action = "log", left = true }, ok }
  elseif said:find("no such program", 1, true) or said:find("no such file", 1, true) then
    out.why = "Its program is not on this machine any more."
    out.buttons = { { text = "Show in Tracker", action = "tracker", left = true }, ok }
  else
    out.why = said ~= "" and said or "The system did not say why."
    out.buttons = { ok }
  end

  return out
end

return why
