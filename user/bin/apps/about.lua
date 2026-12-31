-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon about
-- kosmos: name About Kosmos
-- kosmos: section System
-- kosmos: about What this machine is, which Kosmos it runs, and who made it
-- kosmos: folders none
-- About Kosmos.
--
-- BeOS's About box: the machine down the left, and text down the right. In
-- BeOS the right-hand column was trademark notices, which is what a
-- commercial system has to put there. This one says in a few lines what the
-- system is, with a button to the book for why, and then whose work is in
-- it and under what terms, read from the image's own copy of LICENSE.
--
-- Every number on the left is read from the same nodes every other program
-- here reads - /Devices/cpu, /Devices/kernel, /Devices/memory - and the version comes
-- from `sys.build()`, which the Makefile compiles in from the commit.

local ui = use("/Kosmos/Libraries/ui.lua")
local licences = use("/Kosmos/Libraries/licences.lua")
local hardware = use("/Kosmos/Libraries/hardware.lua")
local pulse = use("/Kosmos/Libraries/pulse.lua")

local W, H = 620, 420

local win, err = ui.window{ title = "About Kosmos", w = W, h = H,
                            x = 120, y = 80 }

if not win then
  print("about: " .. tostring(err))
  return
end

local b = sys.build()
local cpu = fs.read("/Devices/cpu") or {}
local mem = fs.read("/Devices/memory") or {}
local hz = cpu.counter_hz or 62500000

--------------------------------------------------------------------------
-- The name, in the one place this system allows itself a flourish.
--------------------------------------------------------------------------

local banner = ui.view{ x = 16, y = 14, w = 230, h = 54 }

function banner:draw(g)
  g:fill(0, 0, self.w, self.h, "sunken")
  g:frame(0, 0, self.w, self.h, "line")

  --
  -- Two words, two colours, the way the BeOS logo split Be and OS.
  --
  -- Where the second starts is *measured*, because where a string ends is
  -- not four times anything once the face is proportional: this placed
  -- `OS` at `4 * gfx.font.w`, four of the widest glyph in the widget face,
  -- and Plex put a gap in the middle of the word.
  --
  g:text(14, 18, "Kosm", "text", "sunken")

  local after_kosm = 14 + gfx.measure("Kosm")

  g:text(after_kosm, 18, "OS", "tab", "sunken")
  g:text(after_kosm + gfx.measure("OS"), 22, "  " .. b.version,
         "text_dim", "sunken")
end

win:add(banner)

--------------------------------------------------------------------------
-- The machine, down the left.
--------------------------------------------------------------------------

local facts, order = {}, {}

--
-- A value wider than the column goes onto more lines, broken between words.
--
-- Every value here was short until the machine's name arrived: a firmware
-- writes "QEMU Standard PC (Q35 + ICH9, 2009) pc-q35-11.1", and the text
-- on the right begins 270 pixels in. `Uptime:` and `Memory:` are written
-- again every tick.
--
-- Broken where the words are measured to end (`ui.wrapped`), not after a
-- count of characters: a count is a width only in a face whose every
-- glyph is one, and the desktop's is proportional.
--
-- **One view, drawn through the kit's selection** (`docs/clipboard.md`
-- C3), so the version, the machine's name and the rest select by a drag
-- and copy: they were a label each, which nothing could select.
--
local COLUMN_W = 270 - 16 - 12

local function fact(label, value)
  order[#order + 1] = label
  facts[label] = value
end

local machine = ui.view{ x = 16, y = 82, w = COLUMN_W, h = H - 82 - 16 }
local sel = ui.selection()

machine.focusable = true

function machine:draw(g)
  local y = 0

  sel:begin()

  for _, label in ipairs(order) do
    sel:put(g, 0, y, label, "text", "window")

    local lines = ui.wrapped(facts[label], COLUMN_W)

    for i, text in ipairs(lines) do
      sel:put(g, 0, y + 16 * i, text, "text_dim", "window", nil, nil,
              { goes_on = i < #lines })
    end

    y = y + 26 + 16 * math.max(1, #lines)
  end
end

function machine:mouse(action, x, y) return sel:pointer(action, x, y) end
function machine:edit(kind) return sel:edit(kind) end
function machine:can_edit(kind) return sel:can_edit(kind) end

win:add(machine)

--
-- **What the firmware calls this machine**, and the image's platform only
-- when it calls it nothing.
--
-- This was "Platform:" and `b.platform`, which on a ThinkPad T14 said
-- "QEMU q35 x86-64": a string the Makefile compiled into every PC build. That
-- is what the image was built for. This window is about the computer.
--
fact("Machine:", hardware.name(sys.info()) or b.platform)
--
-- Both numbers when they differ, which on this machine they do.
--
-- It said "1 core" on a four-processor machine, because `/Devices/cpu`'s
-- `cores` is what the kernel schedules on. That is a true sentence about
-- Kosmos and a false one about the computer, and `About Kosmos` is a window
-- about the computer.
--
local present = cpu.cores_present or cpu.cores or 1
local using   = cpu.cores or 1

-- Its name for a person when it gives one - "Intel(R) Core(TM) i7-6700 CPU
-- @ 3.40GHz" - and its signature when it does not (Diego, 8 October: "why
-- the app about this machine ... does not show the real name of the cpu").
-- Said as Monitor and neofetch say it (`pulse.name`).
local called = pulse.name()
if called == "" then called = "unknown" end

fact("Processor:", (present == using)
     and ("%s, %d core%s"):format(called, using, (using == 1) and "" or "s")
     or  ("%s, %d cores, %d scheduling"):format(called, present, using))
fact("Kernel:", ("%s %s, %s"):format(b.kernel or "Nebula", b.version,
                                     b.build))
-- The desktop, Astra (7 October): built with the system, so its version.
fact("Desktop:", ("Astra %s"):format(b.version))
fact("Uptime:", "just started")
fact("Memory:", ("%d MB, %d free"):format(mem.total_mb or 0,
                                          mem.free_mb or 0))

--------------------------------------------------------------------------
-- Whose work is in it, after what it is.
--
-- Read out of the image's own copy of LICENSE rather than written here, so
-- this window cannot say something the file does not. `/Kosmos/Libraries/licences.lua`
-- reads the shape LICENSE keeps, and `tools/test_licences.lua` holds the
-- file to the tree, so a library vendored without an entry fails `make test`
-- rather than going missing from this list.
--------------------------------------------------------------------------

local function with_licences(blocks)
  blocks[#blocks + 1] = { style = "title", text = "Licences" }

  local text = sys.asset("LICENSE")

  if not text then
    blocks[#blocks + 1] = { style = "body", text =
      "This image carries no LICENSE to read them from." }
    return blocks
  end

  local found = licences.parse(text)

  -- LICENSE marks names with backticks, which read as code in a file and as
  -- stray punctuation in a window, so the file keeps them and this drops them.
  local function prose(words)
    return (words:gsub("`", ""))
  end

  blocks[#blocks + 1] = { style = "body", text =
    ("Kosmos itself: the %s, %s."):format(found.licence or "MIT License",
                                          found.holder or "") }

  for _, item in ipairs(found.items) do
    if item.title then
      blocks[#blocks + 1] = { style = "head", text = prose(item.title) }
      blocks[#blocks + 1] = { style = "body",
                              text = prose(table.concat(item.details, " ")) }
    else
      blocks[#blocks + 1] = { style = "body",
                              text = prose(table.concat(item.note, " ")) }
    end
  end

  return blocks
end

--------------------------------------------------------------------------
-- What it is, down the right.
--------------------------------------------------------------------------

win:add(ui.text{
  x = 270, y = 14, w = W - 286, h = H - 56,
  blocks = with_licences({
    { style = "title", text = "What Kosmos is" },

    -- The architecture is asked for rather than written down, so the
    -- window cannot disagree with the machine it runs on.
    { style = "body", text =
      ("An operating system on Nebula, a microkernel, with a Lua userland, on %s. "):
        format(cpu.arch or "this machine") ..
      "Everything outside the kernel is a process, and a process reaches " ..
      "only what it was handed." },

    { style = "accent", text = "A personal learning project." },
  }),
})

-- The book says the rest: why it is built the way it is.
win:add(ui.button{ x = 270, y = H - 36, w = gfx.measure("Read the Book") + 28, h = 26,
                   text = "Read the Book",
                   on_click = function()
                     fs.send("/Running/wm", { type = "launch", program = "book" })
                   end })

--------------------------------------------------------------------------
-- Uptime and free memory, the two things on this window that change.
--------------------------------------------------------------------------

local ticker = ui.view{ x = 0, y = 0, w = 0, h = 0 }

function ticker:tick()
  local up = sys.ticks() // hz
  local m = fs.read("/Devices/memory") or {}

  facts["Uptime:"] = ("%d minutes, %d seconds"):format(up // 60, up % 60)
  facts["Memory:"] = ("%d MB, %d free"):format(m.total_mb or 0,
                                               m.free_mb or 0)
end

win:add(ticker)
win:run()
