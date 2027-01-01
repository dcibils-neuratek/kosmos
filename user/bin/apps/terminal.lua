-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon terminal
-- kosmos: name Terminal
-- kosmos: section Development
-- kosmos: about The Kosmos prompt, in a window
-- kosmos: needs profile sshclient vpn firewall bluetooth update doors
-- kosmos: folders all
-- A terminal, in a window.
--
--   wm terminal
--
-- Type a program's name and it runs *inside this window*: its output comes
-- here rather than to the machine's console.
--
-- **It holds the keyring's `sshclient` door only to hand it on** (Diego, 3
-- December 2026, "Yes"): `ssh` typed here declares it, and with it signs
-- in with this computer's key and prints it (`ssh --key`), as Remote
-- Terminal does. A program is handed the door only if it declares it and
-- the image serves it (`keyring_grant`), so nothing else run here gets it.
-- `vpn`, `firewall` and `bluetooth` are held the same way, for `vpn`, `fw`
-- and `bt` typed here.
--
--------------------------------------------------------------------------
-- How, and why it is barely any code.
--
-- **The shell is the machine's.** What is typed here goes to the shell
-- library, `/Kosmos/Libraries/shell/`, the one the machine's prompt runs:
-- quoting, variables, pipes, redirection, `case`, here-documents, history
-- with `!!` and Control-R, Tab completion, the rc file. This window hands
-- it a way to print, a way to start a program and the keys typed, and
-- nothing about either shell is a second copy of the other (`docs/shell.md`,
-- *For the main session*, step 6). It had its own `cd`, `pwd`, `tidy` and a
-- thirty-two line history, and they are gone.
--
-- **Each program's console is this window.** The real console - the
-- process that owns the serial port and the keyboard - answers `read`,
-- `write` and a couple of other verbs at `/Devices/console`, and every
-- program prints by sending `write` to whatever is mounted there. None of
-- them knows or can ask what is behind it. So a program started here is
-- handed an endpoint of this window's under that path - one each, so a pipe
-- of three programs is three endpoints, served at once (`pipes.lua`) - and
-- this window answers it: what it writes is drawn, what it reads is what
-- is typed, and Control-C is what its `poll` hears.
--
-- That is the whole trick, and it is the point of the design rather than a
-- clever use of it: a name resolves to a capability, nothing has a global
-- meaning, so "the console" is whatever this process was handed. BeOS could
-- not do this; the Terminal there talked to a device.
--
-- **A line runs in a coroutine**, so the window keeps drawing while a
-- program runs: the shell waits for a program by yielding, and `on_frame`
-- resumes it when the program has ended. That is what lets `a && b` and
-- `$?` mean here what they mean at the machine's prompt.
--
-- `needs profile` is held to be passed on, as the window manager holds what
-- it declares: `profile` is typed here, and the kernel refuses a spawn that
-- hands a child a right its parent does not hold. A program run here gets
-- it only when its own header asks.
--
-- **And a terminal, when a program asks** (`docs/ssh.md` S7): a program
-- that sends `CON_OP_GRID` - `ssh` with `vi` on the other side - has what
-- it writes read by the VT Kit, xterm's escape sequences into a grid of
-- cells, and drawn as that grid until it asks for lines again or ends;
-- its keys go to it as a terminal sends them, arrows in the mode it asked
-- for, and a resize answers its waiting RAW with the new size. Everything
-- else is the line view, which is what Kosmos's own programs print to.
--------------------------------------------------------------------------

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local shell = use("/Kosmos/Libraries/shell/shell.lua")
local pipes = use("/Kosmos/Libraries/shell/pipes.lua")

--
-- Tall enough for the banner it opens with, and no taller.
--
-- 420 was the right height when the first thing in the window was one line
-- of greeting. `neofetch` runs here now, so a window that could not hold its
-- art would scroll the banner off while it was still being drawn - which
-- looks like a fault rather than a picture.
--
-- **Measured rather than counted.** 700 was arithmetic on a twenty-two-row
-- banner; the art is fourteen rows now, and a freshly opened window draws
-- its last row - the prompt - at y=578 against a console that ran to y=726.
-- A hundred and forty-eight pixels of black under the cursor is not a
-- margin, it is a window that was sized for a different picture.
--
-- 580 leaves the prompt with a row and a half beneath it, which is the same
-- slack the old number had. The banner is the only reason this is not the
-- 420 it was, so it moves whenever the banner does - it is a constant
-- precisely so that it can.
--
-- And a header on top, since the View menu arrived (below): the console is
-- the size it was, and the window one header taller. It was a menu bar,
-- then a row of its own 33 tall, and is the kit's header now - `docs/
-- apps.html`, 46 with the working directory beside the title and the dots
-- at its end: the chrome a terminal should have, which is as little as will
-- still say where you are.
local L = ui.layout
local W, H = 640, L.head + 572
local SCROLLBACK = 400          -- lines kept

local win, err = ui.window{ title = "Terminal", w = W, h = H, x = 90, y = 40,
                            header = true }

if not win then
  print("terminal: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- What is on screen, now that a write carries a colour.
--
-- **A line is a list of runs, not a string.** `con_request` has a colour on
-- it, so two writes to the same line can want two colours, and a string has
-- nowhere to keep the second one. A run is `{ text, colour }`, and a line
-- with one colour in it - which is almost every line - is one run, so the
-- ordinary case costs one table more than it did.
--
-- The colour is whatever the writer sent: a number, or nil for the console's
-- own. Nothing here maps names for a program; `ns.write` did that before
-- the message left it, because a name means nothing to the kernel's console
-- and this window has to behave like that one. The shell's own words come
-- with the console's names (`good`, `bad`, `dim`), which are the theme's
-- but for `dim`.
--
-- A trailing empty line, because `emit` appends to the last one. Without it
-- the first thing typed lands on the end of the banner.
--------------------------------------------------------------------------
local lines = {
  { { text = "Type help for a list of programs." } },
  {},
}

local THEME_NAME = { dim = "text_dim", text = "console_text" }

--------------------------------------------------------------------------
-- **A drag selects the scrollback, and Copy copies it** (`docs/clipboard.md`
-- C4): the kit's selection, `ui.selection`, over the lines as they read -
-- the scrollback first, then the line being typed with its prompt, so a
-- command typed a moment ago can be copied too. The wheel and Shift-Page
-- Up scroll back (`back`, lines up from the bottom), and while something
-- is selected or the view is scrolled back it holds still as output
-- arrives, as the Log Viewer does, or the words under the highlight would
-- move away. A key typed brings it back to the bottom.
--
-- The lines the selection is over are made only when something asks - a
-- press, a copy, a pass that paints a highlight - and only when they
-- changed (`version`), so a terminal with nothing selected pays nothing
-- for it while a program prints.
--------------------------------------------------------------------------
local sel = ui.selection()
local pressing = false          -- the button is down over the lines
local back = 0                  -- lines scrolled back from the bottom
local version = 0               -- bumped whenever a line or the typed row changes

local function touch() version = version + 1 end

--
-- **A paste of several lines waits for Return** (decision 4, bracketed
-- paste): every line of it but the last is held here, drawn as lines of
-- the typed command - the first after the prompt - and the last is in the
-- line editor, where typing goes on. Return sends them all as one text;
-- Control-C at the prompt throws them away with the line. A newline in
-- what was pasted never runs anything by itself.
--
local held = {}

-- The selection's places, kept on the same words when old lines leave the
-- top of the scrollback.
local function shift_selection(n)
  local b = sel.buf

  if not b.anchor or n <= 0 then return end

  b.anchor[1] = b.anchor[1] - n
  b.cy = b.cy - n

  if b.anchor[1] < 1 then b.anchor = { 1, 1 } end
  if b.cy < 1 then b.cy, b.cx = 1, 1 end
end

local function emit(text, colour)
  colour = THEME_NAME[colour] or colour
  touch()

  local added, trimmed = 0, 0

  -- Whatever arrives, split on newlines and appended to the last line if it
  -- did not start with one. A `write` is a stream, not a line: `print` sends
  -- one ending in a newline and `write_text` splits long output into pieces
  -- that can end anywhere.
  for piece, newline in tostring(text):gmatch("([^\n]*)(\n?)") do
    if piece ~= "" then
      if #lines == 0 then lines[1] = {} end

      local line = lines[#lines]
      local last = line[#line]

      --
      -- Joined onto the run before it when the colour is the same, which is
      -- what keeps this from growing a run per message. `write_text` splits
      -- anything over 1400 bytes, and a program printing a screenful in one
      -- colour would otherwise arrive as a run for every piece of it.
      --
      if last and last.colour == colour then
        last.text = last.text .. piece
      else
        line[#line + 1] = { text = piece, colour = colour }
      end
    end

    if newline == "\n" then
      lines[#lines + 1] = {}
      added = added + 1
    end
  end

  while #lines > SCROLLBACK do
    table.remove(lines, 1)
    trimmed = trimmed + 1
  end

  shift_selection(trimmed)

  -- Held still while scrolled back or while something is selected.
  if added > 0 and (back > 0 or pressing or sel:range() ~= nil) then
    back = back + added
  end
end

--------------------------------------------------------------------------
-- The line being typed.
--
-- `lineedit.lua` is the editor - the machine's prompt uses the same one -
-- and it says what to draw as a terminal would be told: text, with `\b` to
-- step back. So the bottom row is kept as a terminal keeps it, a string and
-- a column the editor writes into, after the prompt; a newline in what it
-- writes moves the row up into the scrollback, prompt and all.
--------------------------------------------------------------------------
local row = { prompt = nil, text = "", col = 0 }

-- **The grid**, when a program asked for one (`docs/ssh.md` S7, below at
-- `enter_grid`): its group, its terminal from the VT Kit, the keys and
-- answers waiting for its RAW, and whether the window changed size.
local grid = nil                -- { t =, group =, pending =, resized =, raw = }

local function commit_row()
  if row.prompt then
    for _, run in ipairs(row.prompt) do emit(run.text, run.colour or "good") end
  end

  -- A paste's held lines go up with it: they are the same command.
  for _, h in ipairs(held) do emit(h .. "\n") end

  emit((row.text:gsub("%s+$", "")) .. "\n")
  row.prompt, row.text, row.col = nil, "", 0
end

local function row_write(text)
  touch()

  for i = 1, #text do
    local c = text:sub(i, i)

    if c == "\b" then
      if row.col > 0 then row.col = row.col - 1 end
    elseif c == "\n" then
      commit_row()
    else
      local t = row.text .. string.rep(" ", math.max(0, row.col - #row.text))

      row.text = t:sub(1, row.col) .. c .. t:sub(row.col + 2)
      row.col = row.col + 1
    end
  end
end

--
-- **Sized by the window, not by the window it was opened at.**
--
-- `w` and `h` here are only where it starts. `follow` is what keeps it
-- right: the kit records a child's distance to each of its parent's edges
-- when it is added and reapplies them on a resize, so a view pinned to all
-- four grows with the window. The default is left and top - "something that
-- sits where it was put" - which is why a resized Terminal kept the grid of
-- the window it opened at, with the window's own colour around it.
--
-- Nothing else changes: `draw` already divides `self.w` and `self.h` by the
-- monospace cell every pass, so the rows and the columns follow from the
-- view being the right size. The bug was never in the arithmetic.
--
local view = ui.view{ x = 0, y = L.head, w = W, h = H - L.head,
                      follow = { left = true, right = true,
                                 top = true, bottom = true } }

--
-- **Its own text size**, from the View menu (`/Kosmos/Libraries/textsize.lua`): Diego,
-- 22 September, "a way to increase font size in the menu of the log viewer
-- and terminal". Kept in `/Home/Preferences/terminal`. Everything below measures and
-- draws in `size:face()` at `size:size()`, which is the desktop's `mono`
-- until somebody chooses otherwise.
--
local textsize = use("/Kosmos/Libraries/textsize.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
-- Stepped from ⋮'s Text Size row, the menu stays open and nothing else
-- tells the window, so a step marks it to be drawn again at once.
local size = textsize.new(ui, "terminal", function() win.dirty = true end)

--
-- **Its colours**, from the same menu: the desktop's look ("System"), or
-- one of the schemes in `/Kosmos/Libraries/termschemes.lua` - Dracula,
-- Nord and the rest. Kept beside the text size, in `/Home/Preferences/
-- terminal` as `colours`, by the scheme's name; "System" is kept as no
-- setting at all, so the file says nothing until somebody chooses.
--
-- **Every colour this window draws goes through `paint`**, at draw time,
-- so a choice repaints what is already on screen - the scrollback, the
-- prompt and a program's grid - the moment it is made.
--
local termschemes = use("/Kosmos/Libraries/termschemes.lua")
local colour_store = use("/Kosmos/Libraries/prefs.lua").open("terminal")
local scheme = termschemes.find(colour_store:get("colours")) or termschemes.list[1]

local function paint(colour) return termschemes.paint(scheme, colour) end

local function cursor_colour()
  return scheme.system and "ring" or scheme.cursor
end

local function choose_scheme(s)
  if s == scheme then return end

  scheme = s

  local ok, why

  if s.system then
    ok, why = colour_store:reset("colours")
  else
    ok, why = colour_store:set("colours", s.name)
  end

  if not ok then
    print("terminal: colours not saved to " .. colour_store:path() .. ": " .. tostring(why))
  end
end

local function colour_items()
  local items = {}

  for i, s in ipairs(termschemes.list) do
    items[#items + 1] = { text = s.name, mark = (s == scheme),
                          on_choose = function() choose_scheme(s) end }

    -- The look's own, apart from the schemes.
    if i == 1 then items[#items + 1] = { separator = true } end
  end

  return items
end

--
-- The header: where you are, and everything else behind the dots.
--
-- The path is words rather than a control. A terminal already has a way to
-- change directory and it is the one a person came here to use; a clickable
-- trail would be a second answer to a question this window answers better
-- than any window in the system.
--
local more = ui.iconbutton{ icon = "more" }
local header = ui.header{ x = 0, y = 0, w = W, title = "Terminal", sub = "/Home",
                          right = { more },
                          title_bar = true }

local more_items                -- New Window, Clear, Edit, View, Help; below

--
-- **The console is the window**, from the header's rule to the window's
-- edges, with the drawings' 9 above the text and 12 either side of it. It
-- was a framed box 8 in from the window's edges with the window's colour
-- around it, which made the terminal a picture of a terminal.
--
local PAD_X, PAD_Y = 12, 9

local running_label = nil       -- what is running in the foreground, for the corner

-- **The grid, drawn, scrolled back and selected** (S7): `termview.lua`,
-- which Remote Terminal draws its sessions with too - a row at a time from
-- the VT Kit's runs, in this window's scheme and text size. The grid keeps
-- 2000 rows of scrollback, read with the wheel or Shift-Page Up, and a
-- selection with the pointer is what Copy copies.
local termview = use("/Kosmos/Libraries/termview.lua")
local tv = termview.new{ size = size, scheme = function() return scheme end,
                         pad_x = PAD_X, pad_y = PAD_Y }

-- A tab drawn as one space, so a column is a cell wherever it is.
local function cells_of(t)
  if t:find("\t", 1, true) then return (t:gsub("\t", " ")) end
  return t
end

local function runs_text(runs)
  local parts = {}

  for k, run in ipairs(runs or {}) do parts[k] = run.text end
  return table.concat(parts)
end

--
-- The lines the selection is over, as they read: the scrollback's, then
-- the typed command's - its prompt and first line, a paste's held lines,
-- and the line in the editor. Remade only when something changed.
--
local texts, texts_version = {}, -1

local function sync_texts()
  if texts_version == version then return texts end

  local t = {}

  for n, line in ipairs(lines) do t[n] = cells_of(runs_text(line)) end

  local prompt = runs_text(row.prompt)

  if #held > 0 then
    t[#t + 1] = cells_of(prompt .. held[1])
    for k = 2, #held do t[#t + 1] = cells_of(held[k]) end
    t[#t + 1] = cells_of(row.text)
  else
    t[#t + 1] = cells_of(prompt .. row.text)
  end

  texts, texts_version = t, version
  sel:set(t)
  return t
end

--
-- Where the lines are: their height, how many rows show, and the first and
-- last line shown of `total` - the scrollback, then the typed command.
-- `back` is kept inside what there is to scroll.
--
local function geometry(self)
  local MH = gfx.height(size:face())
  local rows = math.max(1, (self.h - 2 * PAD_Y) // MH)
  local total = #lines + 1 + #held
  local most = math.max(0, total - rows)

  if back > most then back = most end
  if back < 0 then back = 0 end

  local last = total - back

  return MH, rows, math.max(1, last - rows + 1), last, total
end

function view:draw(g)
  g:fill(0, 0, self.w, self.h, paint("console"))

  if grid then
    tv:draw(g, self.w, self.h, self.focused)
    return
  end

  --
  -- Measured in the *monospace* font, which is the one this window draws
  -- in. `gfx.font` is the interface font and answers for that one only, so
  -- a terminal that sized its grid with it laid out rows and columns for a
  -- face it was not using.
  --
  local face, px = size:face(), size:size()
  local MW = math.max(1, gfx.measure("0", face))
  local MH, _, first, last = geometry(self)

  -- The highlight needs the lines' words; nothing else here does.
  local selecting = pressing or sel:range() ~= nil

  if selecting then sync_texts() end

  local prompt_at = #lines + 1             -- the prompt's row
  local editor_at = #lines + 1 + #held     -- the line editor's row
  local cursor_x, cursor_y

  --
  -- Laid out in *pixels* and not in columns, and that is the change UTF-8
  -- forces.
  --
  -- This drew `line:sub(1, columns)`, and `#text` in Lua is bytes: one block
  -- character is three of them, so a run holding any would be cut a third of
  -- the way along and every run after it would start in the wrong place.
  -- `gfx.measure` decodes UTF-8 and answers in pixels, which is the ruler
  -- that was always meant here.
  --
  -- Nothing is truncated any more either. A view is clipped to itself, so a
  -- line running past the right edge stops at the edge - which is what the
  -- `sub` was for and what the view was already doing underneath it.
  --
  for i = first, last do
    local y = PAD_Y + (i - first) * MH
    local x = PAD_X

    if i <= #lines then
      for _, run in ipairs(lines[i]) do
        if x >= self.w then break end

        local text = cells_of(run.text)

        -- `console_text`, not `text`: `text` is chosen to read against the
        -- window colour, and in a light theme that is black - which on a
        -- black console is nothing at all. A run with a colour of its own
        -- overrides it, and that is the only reason this is not a constant.
        g:text(x, y, text, paint(run.colour or "console_text"), paint("console"),
               "mono", px)
        x = x + gfx.measure(text, face)
      end
    else
      -- The command being typed: the prompt in its colours on its first
      -- row, then the text.
      if i == prompt_at then
        for _, run in ipairs(row.prompt or {}) do
          local colour = paint(THEME_NAME[run.colour] or run.colour or "good")
          local text = cells_of(run.text)

          g:text(x, y, text, colour, paint("console"), "mono", px)
          x = x + gfx.measure(text, face)
        end
      end

      local text = cells_of((i == editor_at) and row.text or held[i - #lines] or "")

      g:text(x, y, text, paint("good"), paint("console"), "mono", px)

      if i == editor_at then
        cursor_x = x + gfx.measure(cells_of(row.text:sub(1, row.col)), face)
        cursor_y = y
      end
    end

    if selecting then
      sel:paint(g, i, PAD_X, y, texts[i], MH, face, "mono", px)
    end
  end

  if running_label then
    g:text(self.w - PAD_X - 12 * MW, PAD_Y, "running " .. running_label,
           paint("text_dim"), paint("console"), "mono", px)
  end

  if self.focused and cursor_y then
    g:fill(cursor_x, cursor_y, MW, MH, cursor_colour())
  end
end

view.focusable = true

-- Tab is the shell's, for completion; Control-Tab still moves the focus.
view.takes_tab = true

--------------------------------------------------------------------------
-- Programs, and the consoles this window serves them.
--
-- A *group* is what one command line started that runs as one: a program,
-- or every program of a pipe. Each stage has an endpoint of its own as its
-- `/Devices/console`, and `pipes.lua` keeps the books - who is waiting to
-- read, what is held between two stages, who to stop.
--------------------------------------------------------------------------
local con = use("/Kosmos/Kits/console")

local groups = {}               -- the groups still running
local ended_ids = {}            -- a process's exit code, once it has ended
local console_reader = nil      -- { token = } - a program waiting for a line
local console_raw = nil         -- { token = } - a program waiting for keys
-- A program part of the way through a line it reads key by key: its group,
-- and the keys typed since its last read. They wait for its next one.
local key_reader = nil          -- { group =, keys = }
local feed                      -- bytes to the line editor, below
local interrupt = false         -- Control-C, for the next `poll`

--
-- **The rest of a pasted text, for the reads after the first** (decision
-- 4): a paste of several lines given to a program reading a line is one
-- line a read, as typed - and what the program does not read is thrown
-- away when it ends, never run as commands. `{ group =, lines = }`, and
-- the shell's own `read`'s in `shell_input`.
--
local pasted_input = nil
local shell_input = {}

local function split_lines(text)
  local out = {}

  for piece in (text .. "\n"):gmatch("([^\n]*)\n") do out[#out + 1] = piece end
  return out
end

--
-- **The grid** (`docs/ssh.md` S7): `nil`, or the group that asked for it,
-- its terminal from the VT Kit, the keys typed and the terminal's own
-- answers waiting for the program's next RAW, and whether the window
-- changed size since it last heard.
--
local offer_keys, enter_grid, leave_grid

-- Scheduler ticks into counter units, for a RAW's deadline: the two clocks
-- have no ratio to remember (`CLAUDE.md`), so it is read.
local COUNTER_HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local TICK_HZ = (sys.info() or {}).tick_hz or 100

local ERRORS = { ["end"] = con.ERR_END or con.ERR_NO_READER,
                 busy = con.ERR_BUSY, bad_op = con.ERR_BAD_OP }

local function reply_to(token, reply)
  if reply.error then reply = { error = ERRORS[reply.error] or con.ERR_BAD_OP } end
  pcall(sys.reply_raw, token, con.encode_reply(reply))
end

-- The grid's rows and columns: as many cells of the monospace face as the
-- console holds, inside its padding.
local function grid_size()
  return tv:grid_size(view.w, view.h)
end

-- The keys and answers waiting, to the program's RAW, at most what a reply
-- holds; or the news that the window changed size.
offer_keys = function()
  local raw = grid and grid.raw

  if not raw then return end

  local rows, cols = grid.t:size()

  if grid.pending ~= "" then
    local take = grid.pending:sub(1, 64)
    local list = {}

    for i = 1, #take do list[i] = take:byte(i) end
    grid.pending = grid.pending:sub(65)
    grid.raw = nil
    reply_to(raw.token, { keys = list, rows = rows, cols = cols })
  elseif grid.resized then
    grid.resized = false
    grid.raw = nil
    reply_to(raw.token, { keys = {}, resized = 1, rows = rows, cols = cols })
  end
end

enter_grid = function(group)
  local rows, cols = grid_size()

  if grid and grid.group == group then return end

  local t, why = tv:make(view.w, view.h)

  if not t then
    print("terminal: no grid: " .. tostring(why))
    return
  end

  tv.t = t
  grid = { t = t, group = group, pending = "", resized = false }
  print(("terminal: a grid, %d by %d, for %s"):format(rows, cols, tostring(group.label)))
end

-- Back to lines, with what the grid last showed said in the log - its
-- rows that are not blank - for whoever reads it after: a suite, or a
-- person wondering what a program drew.
leave_grid = function(group)
  if not (grid and grid.group == group) then return end

  local rows, cols = grid.t:size()
  local r0, c0 = grid.t:cursor()

  print(("terminal: lines again, after a grid of %d by %d, the cursor at %d,%d")
        :format(rows, cols, r0, c0))

  for r = 0, rows - 1 do
    local text = grid.t:text(r)

    if text ~= "" then print(("terminal grid %d: %s"):format(r, text)) end
  end

  if grid.raw then reply_to(grid.raw.token, { keys = {} }) end
  grid = nil
  tv.t = nil
end

-- Answers the program waiting for keys. Until it has been given Return,
-- what is typed before its next read is still its own.
local function give_keys(b)
  local reader = console_raw

  console_raw = nil
  key_reader = not b:find("[\r\n]$") and { group = reader.group, keys = "" } or nil
  reply_to(reader.token, { keys = { b:byte(1, -1) } })
end

local function carry(group, acts)
  for _, act in ipairs(acts) do
    if act[1] == "reply" then
      reply_to(act[2], act[3])
    elseif act[1] == "show" then
      emit(act[2], act[3])
    elseif act[1] == "kill" then
      pcall(sys.kill, group.stages[act[2]].id)
    elseif act[1] == "console" then
      if act[3] == "raw" then
        console_raw = { token = act[2], group = group, deadline = group.raw_deadline }

        if key_reader and key_reader.group == group and key_reader.keys ~= "" then
          give_keys(key_reader.keys)
        end
      else
        console_reader = { token = act[2], group = group }

        -- A pasted line waiting for this group's next read: answered now.
        if pasted_input and pasted_input.group == group then
          local line = table.remove(pasted_input.lines, 1)

          if #pasted_input.lines == 0 then pasted_input = nil end

          if line then
            reply_to(act[2], { line = line })
            console_reader = nil
          end
        end

        -- It reads lines from here on, so what waited is the line's start.
        if key_reader and key_reader.group == group then
          local typed = key_reader.keys

          key_reader = nil
          if typed ~= "" then feed(typed) end
        end
      end
    end
  end
end

local function handle(group, k, bytes, who)
  local req = con.decode_request(bytes)
  local op

  if not req then
    reply_to(who, { error = "bad_op" })
    return
  end

  -- What a grid's program writes is the terminal's to read, and what the
  -- terminal answers - where the cursor is, what it is - goes back to the
  -- program as keys would.
  if req.op == con.WRITE and grid and grid.group == group and k == #group.stages then
    grid.t:feed(req.text)
    grid.fed = (grid.fed or 0) + 1
    grid.pending = grid.pending .. grid.t:reply()
    reply_to(who, {})
    offer_keys()
    return
  end

  if req.op == con.WRITE then
    carry(group, group.p:request(k, "write", who, req.text,
                                 (req.colour ~= 0) and req.colour or nil))
    return
  end

  if (req.op == con.SIZE or req.op == con.GRID) and k == #group.stages then
    if req.op == con.GRID then
      if req.ticks ~= 0 then enter_grid(group) else leave_grid(group) end
    end

    local rows, cols = grid_size()

    reply_to(who, { rows = rows, cols = cols })
    return
  end

  if req.op == con.RAW and grid and grid.group == group then
    grid.raw = { token = who, deadline = (req.ticks > 0)
                 and (sys.ticks() + req.ticks * COUNTER_HZ // TICK_HZ) or nil }
    offer_keys()
    return
  end

  group.raw_deadline = (req.op == con.RAW and req.ticks > 0)
                       and (sys.ticks() + req.ticks * COUNTER_HZ // TICK_HZ) or nil

  if req.op == con.READ then op = "read"
  elseif con.RAW and req.op == con.RAW then op = "raw"
  elseif req.op == con.POLL then op = "poll"
  elseif req.op == con.KEYS then op = "keys"
  else op = "other" end

  carry(group, group.p:request(k, op, who))
end

--
-- Start every stage of `stages` (`{ argv =, how = { args, cwd } }`), each
-- on an endpoint of its own. `opts` are `pipes.new`'s. The group, or nil
-- and why - with whatever had started stopped again.
--
local function start_group(stages, opts, label)
  local group = { stages = {}, label = label, foreground = opts.console }

  for k, stage in ipairs(stages) do
    local name = stage.argv[1]
    local path, rest = name, stage.how.args

    if not (name:match("%.lua$") or name:find("/", 1, true)) then
      local page

      path, page = fs.program(name)

      -- A retired window's name: System Monitor on its page (`ns.program`).
      if page then rest = page .. ((rest and rest ~= "") and (" " .. rest) or "") end
    end

    local cons = sys.endpoint()
    local ok, why, id

    if cons then
      --
      -- Handed an endpoint of this window's as its console. `run` does not
      -- return until the child is finished, which would freeze this window
      -- - so it is started detached, and its output arrives as `write`
      -- messages while it runs.
      --
      -- The endpoint *and* what it speaks. This window is a console, and
      -- the child has to mount it as one: a bare capability would be
      -- mounted speaking Lua tables, and every `write` would arrive here as
      -- a serialised table where a `con_request` was expected.
      --
      -- `piped` (the seventh) says a stage reads what the one before it
      -- wrote, as `files.input` asks: `grep x` with no file reads it then.
      ok, why, id = run(path, rest, true,
                        { ["/Devices/console"] = { cap = cons, proto = "console" } },
                        stage.how.cwd, nil,
                        { piped = (k > 1 or opts.input ~= nil) or nil })
    else
      why = "no endpoint for it"
    end

    if not (ok and id) then
      if cons then sys.destroy(cons) end

      for _, st in ipairs(group.stages) do
        pcall(sys.kill, st.id)
        sys.destroy(st.cons)
      end

      return nil, name .. ": " .. tostring(why)
    end

    group.stages[k] = { id = id, cons = cons }
  end

  group.p = pipes.new(#group.stages, {
    input = opts.input, capture = opts.capture, console = opts.console,
    interrupted = function()
      local was = interrupt

      interrupt = false
      return was
    end,
  })

  groups[#groups + 1] = group
  return group
end

local function finish_group(group)
  for i, g in ipairs(groups) do
    if g == group then table.remove(groups, i) break end
  end

  for _, st in ipairs(group.stages) do sys.destroy(st.cons) end

  if console_reader and console_reader.group == group then console_reader = nil end
  if console_raw and console_raw.group == group then console_raw = nil end
  if key_reader and key_reader.group == group then key_reader = nil end
  if pasted_input and pasted_input.group == group then pasted_input = nil end
  leave_grid(group)

  group.done = true
end

--------------------------------------------------------------------------
-- A line, run as a coroutine.
--------------------------------------------------------------------------

local job = nil                 -- the coroutine running a line, or nil
local job_wait = nil            -- what it waits for: { group = }, { id = }, { line = true }
local queued = {}               -- lines typed while one was running

-- Inside a job: wait for `what`, and come back with what it gave.
local function wait_for(what)
  job_wait = what
  return coroutine.yield()
end

-- Lua at this prompt, as at the machine's: in an environment of its own
-- whose `print` is this window.
local lua_env = setmetatable({
  print = function(...)
    local parts = table.pack(...)

    for i = 1, parts.n do parts[i] = tostring(parts[i]) end
    emit(table.concat(parts, "\t", 1, parts.n) .. "\n")
  end,
}, { __index = _ENV })

local function program_names()
  local out = {}

  for _, dir in ipairs({ "/Kosmos/Programs", "/Kosmos/Apps" }) do
    for _, f in ipairs(fs.list(dir) or {}) do
      local stem = tostring(f):match("^(.-)%.lua$")

      if stem then out[#out + 1] = stem end
    end
  end

  return out
end

local clear                     -- the lines gone, the typed line kept; below

local sh = shell.new{
  fs = fs,
  files = files,
  out = emit,

  run = function(argv, how)
    local group, why = start_group({ { argv = argv, how = how } },
                                   { input = how.input, capture = how.capture,
                                     console = not how.detach }, argv[1])

    if not group then
      emit(why .. "\n", "bad")
      return 127
    end

    -- `&`: started, and served while it runs; `jobs` and `fg` ask after it.
    if how.detach then return 0, nil, group.stages[1].id end

    wait_for({ group = group })
    return group.p:status(), group.p:output()
  end,

  run_pipe = function(stages, how)
    local group, why = start_group(stages, { input = how.input, capture = how.capture,
                                             console = true }, stages[1].argv[1])

    if not group then
      emit(why .. "\n", "bad")
      return 127
    end

    wait_for({ group = group })
    return group.p:status(), group.p:output()
  end,

  exists = function(name)
    local path = fs.program(name)

    return path ~= nil and fs.getattr(path) ~= nil
  end,

  programs = program_names,

  commands = {
    clear = function()
      clear()
      return 0
    end,
    help = function(_, ctx)
      ctx.write(table.concat(program_names(), "  ") .. "\n")
      return 0
    end,
  },

  lua = function(src)
    -- `2+2` is not a chunk, it is an expression: tried with `return` first.
    local chunk, why = load("return " .. src, "=terminal", "t", lua_env)

    if not chunk then chunk, why = load(src, "=terminal", "t", lua_env) end

    if not chunk then
      emit("error: " .. tostring(why) .. "\n", "bad")
      return 1
    end

    local results = table.pack(pcall(chunk))

    if not results[1] then
      emit("error: " .. tostring(results[2]) .. "\n", "bad")
      return 1
    end

    for i = 2, results.n do
      emit(tostring(results[i]) .. (i < results.n and "\t" or "\n"))
    end

    return 0
  end,
  lua_name = function(word) return lua_env[word] ~= nil end,
  lua_var = function(name) return lua_env[name] end,

  read_line = function()
    if #shell_input > 0 then return table.remove(shell_input, 1) end
    return wait_for({ line = true })
  end,

  alive = function(id) return ended_ids[id] == nil end,
  wait = function(id)
    if ended_ids[id] ~= nil then return ended_ids[id] end
    return wait_for({ id = id })
  end,

  can_exit = true,
  on_exit = function() win:close() end,

  home = "/Home",
  cwd = "/Home",
}

local editor = sh:editor()

local function show_prompt()
  row.prompt = (sh:prompt())
  touch()
end

local function after_job()
  sh:save_history()
  header.sub = sh.cwd
  shell_input = {}              -- a paste's lines its `read` did not take

  local nexts = table.remove(queued, 1)

  if nexts then
    -- What was typed ahead: run now, as it would have been.
    job = coroutine.create(function() sh:line(nexts, true) end)
    job_wait = nil
    return true
  end

  show_prompt()
  return false
end

local function resume(...)
  local ok, why = coroutine.resume(job, ...)

  if not ok then emit("terminal: " .. tostring(why) .. "\n", "bad") end

  if coroutine.status(job) == "dead" then
    job, job_wait = nil, nil

    -- A queued line starts a job of its own straight away.
    while after_job() do
      ok, why = coroutine.resume(job)

      if not ok then emit("terminal: " .. tostring(why) .. "\n", "bad") end
      if coroutine.status(job) ~= "dead" then break end

      job, job_wait = nil, nil
    end
  end
end

local function start_job(fn)
  job = coroutine.create(fn)
  job_wait = nil
  row.prompt = nil
  touch()
  resume()
end

--------------------------------------------------------------------------
-- The console protocol, as far as a program can tell.
--------------------------------------------------------------------------

--
-- This window is a console, and says so in the console's own words.
--
-- A terminal mounts itself as its child's `/Devices/console`, so a program
-- running in one prints to an application and cannot tell - which is the
-- namespace working as intended, and which means this window implements a
-- system ABI. It used to answer with Lua tables while the real console
-- server answered with Lua tables, and the two agreed by both being written
-- in the same language rather than by agreeing about anything.
--
-- The server is C now and the protocol is `conproto.h`. Rather than copy a
-- format string in here, both sides go through the Console Kit, which
-- compiles that header once. `use("/Kosmos/Kits/console")` is the same line
-- `use("/Kosmos/Libraries/ui.lua")` is; that the layout is defined in C is not something
-- this file has to know.
--

--------------------------------------------------------------------------
-- A burst of writes is one repaint, not one repaint each.
--
-- **This loop served exactly one message per pass, and that made a
-- screenful quadratic.** The drain was non-blocking, so after answering a
-- write it asked again immediately - before the child it had just woken
-- could possibly have been scheduled and sent its next one. Nothing was
-- there, the loop returned, the window repainted, and `poll` waited a tick.
-- One write, one full repaint, every time.
--
-- A repaint sends the *whole* window as drawing commands, in 1200-byte
-- batches at `96 + #text` bytes an op, so a window holding `n` runs costs
-- about `n / 11` round trips to draw. Answering `n` writes with `n`
-- repaints is therefore `n^2 / 11` of them: `neofetch` is 165 writes -
-- eight runs a line, because a line in several colours is several writes -
-- which measured **24.0 seconds** to put twenty-three lines on a screen,
-- with the processor idle throughout. None of that is work; it is waiting.
--
-- So: **wait briefly for the next message once one has arrived.** A child
-- mid-burst is a few microseconds from sending again, and `receive_raw`
-- takes a timeout. The banner is then absorbed in a pass or two and painted
-- once or twice, which is all a screen could have shown anyway. Measured
-- the same way afterwards: complete before the window is first visible.
--
-- The first receive of a pass stays non-blocking, so an idle terminal costs
-- exactly what it did. And the burst is bounded in *time* rather than in
-- messages: a window is also a window, and one that stopped answering the
-- desktop while a chatty program ran would have traded one complaint for a
-- worse one. One frame is the bound, because one frame is all it could have
-- displayed. With several programs running, the wait is on the newest's
-- last stage - the one whose output a person is watching - and the others
-- are looked at, without waiting, every round.
--------------------------------------------------------------------------
local BURST_WAIT = 1        -- scheduler ticks: how long to wait mid-burst

-- Counter units, and read rather than assumed: `sys.ticks()` is the counter
-- and the two clocks differ by a quarter of a million on this board. The
-- same read `tile` does, with the same fallback.
local BURST_SPAN = ((fs.read("/Devices/cpu") or {}).counter_hz or 62500000) // 60

--------------------------------------------------------------------------
-- How long this window keeps waking quickly after somebody wrote to it.
--
-- `poll_wait_ticks` used to be 1 from open to close, so a Terminal sitting
-- at its prompt woke sixty times a second to serve children it did not have.
-- The reason it exists is real - a program's `write` blocks in `sys.call`
-- until this loop answers it, and `ls` came out one line a second before it
-- was added - but that reason only holds while something is running in here.
--
-- **Typing never depended on it.** A held poll is answered the moment the
-- window manager has an event for the window, so this bounds how long a
-- *program* waits to be answered and nothing else. An idle window falls back
-- to the kit's quarter of a second and a keystroke still arrives at once.
--------------------------------------------------------------------------
local AWAKE_SPAN = BURST_SPAN * 30      -- half a second, in counter units
local awake_until = 0

local function serve_once()
  local got = false

  for _, group in ipairs(groups) do
    for k, st in ipairs(group.stages) do
      local bytes, who = sys.receive_raw(st.cons, true)

      while bytes do
        got = true
        handle(group, k, bytes, who)
        bytes, who = sys.receive_raw(st.cons, true)
      end
    end
  end

  return got
end

-- Whoever ended: told to its group, and the group finished when all have.
local function reap()
  local changed = false
  local id, code = sys.wait(true)

  while id do
    ended_ids[id] = code or 0
    changed = true

    for _, group in ipairs(groups) do
      for k, st in ipairs(group.stages) do
        if st.id == id then carry(group, group.p:ended_with(k, code)) end
      end
    end

    id, code = sys.wait(true)
  end

  for i = #groups, 1, -1 do
    if groups[i].p:finished() then finish_group(groups[i]) end
  end

  return changed
end

local function serve_consoles()
  local changed = false
  local until_ = nil

  while true do
    local got = serve_once()

    if got then
      changed = true
      awake_until = sys.ticks() + AWAKE_SPAN
      until_ = until_ or (sys.ticks() + BURST_SPAN)
    end

    if reap() then changed = true end

    if not got or #groups == 0 or sys.ticks() >= until_ then return changed end

    -- Mid-burst: a tick for the next message, on the stage being watched.
    local group = groups[#groups]
    local last = #group.stages
    local bytes, who = sys.receive_raw(group.stages[last].cons, false, BURST_WAIT)

    if bytes then handle(group, last, bytes, who) end
  end
end

--------------------------------------------------------------------------

--
-- Asleep until something needs answering; `on_frame` raises it. The ceiling
-- this sets is on how long a *program* waits to be answered, and never on
-- how long a keystroke takes to arrive.
--
win.poll_wait_ticks = nil

win:add(view)
-- After the console, so the focus starts in it and Tab reaches the dots
-- second.
win:add(header)

--------------------------------------------------------------------------
-- Keys.
--
-- What the kit hands a window is one number a key (`keys.lua`); the editor
-- reads bytes, as the machine's prompt's reads them from the console. So a
-- key is put back into the bytes a terminal would have sent - which is
-- what it was before the kit decoded it.
--------------------------------------------------------------------------
local SEQUENCE = {
  [keys.UP] = "A", [keys.DOWN] = "B", [keys.RIGHT] = "C", [keys.LEFT] = "D",
  [keys.HOME] = "H", [keys.END] = "F",
}

local function bytes_of(c)
  -- A character past ASCII as its UTF-8 (`docs/keys.md` K3).
  if c >= 0 and c <= 127 then return string.char(c) end
  if keys.printable(c) then return keys.text(c) end

  local key, mods = keys.parts(c)

  if key >= 0 and key <= keys.LAST then
    local ch = key <= 127 and string.char(key) or keys.text(key)

    -- A terminal has no other byte for Control-I than Tab.
    if c == keys.with(105, keys.CTRL) then return "\t" end

    -- Alt with a character is ESC and the character, as readline reads it.
    if mods & keys.ALT ~= 0 then return "\27" .. ch end
    return ch
  end

  if key == keys.DELETE then return "\27[3~" end

  local final = SEQUENCE[key]

  if not final then return nil end

  if mods & keys.CTRL ~= 0 then return "\27[1;5" .. final end
  return "\27[" .. final
end

-- A line the editor finished: to the program waiting for one, to the
-- shell's `read`, or run. A paste of several lines finished with Return
-- arrives here whole: a reader takes it a line a read, and the shell runs
-- it as the list it is.
local function line_typed(text)
  local first, rest = text, nil

  if text:find("\n", 1, true) then
    first, rest = text:match("^([^\n]*)\n(.*)$")
  end

  if console_reader then
    local group = console_reader.group

    reply_to(console_reader.token, { line = first })
    console_reader = nil
    if rest then pasted_input = { group = group, lines = split_lines(rest) } end
    return
  end

  if job and job_wait and job_wait.line then
    if rest then shell_input = split_lines(rest) end
    resume(first)
    return
  end

  if job then
    queued[#queued + 1] = text
    return
  end

  start_job(function() sh:line(text, true) end)
end

--
-- Bytes to whoever reads keys rather than lines - a grid's program, or a
-- program waiting in RAW - as a terminal sends them. False when nobody
-- does, and the line editor has them.
--
local function send_keys(b)
  if grid then
    grid.pending = grid.pending .. b
    offer_keys()
    return true
  end

  if console_raw then
    give_keys(b)
    return true
  end

  if key_reader then
    key_reader.keys = key_reader.keys .. b
    return true
  end

  return false
end

--------------------------------------------------------------------------
-- Copy, Select All, and Control-C (`docs/clipboard.md` C4, decision 3).
--
-- **Control-C copies when something is selected and interrupts when
-- nothing is** - Windows Terminal's answer - and the copy clears the
-- selection, so the next Control-C interrupts. Control-Shift-C and
-- Control-Shift-V copy and paste always, and Control-Shift-A selects
-- everything: the Terminal's own keys are Control-Shift (`shortcuts.md`).
-- Control-A is the line editor's start of line, as readline's is.
--
-- The kit offers Control-C, X, V and A to `on_edit` before `on_key`, so
-- they arrive here as edits.
--------------------------------------------------------------------------

-- The selection to the clipboard, and cleared: whether there was one.
local function copy_selection()
  if grid then
    if not tv:copy() then return false end

    tv.sel = nil
    print("terminal: copied the grid's selection")
    return true
  end

  if not sel:range() then return false end

  sync_texts()

  local text = sel:text() or ""

  if text == "" or not wmproto.copy(text) then return false end

  sel:clear()
  print(("terminal: copied %d bytes, %d lines"):format(#text, #split_lines(text)))
  return true
end

local function select_all()
  if grid then return tv:select_all() end

  sync_texts()
  sel:all()
  return true
end

--
-- **Control-C with nothing selected.** With something running it is for
-- that: its next `poll` hears it (`pipes.lua` tells every stage once), and
-- a line it is waiting for comes back empty, as the console's does. A
-- program that never asks cannot hear it, so **a second Control-C stops
-- it**, as the second press does in a shell that waits for the first to
-- be heard. At the prompt it abandons the typed line, a paste's held
-- lines with it.
--
local function interrupt_foreground()
  if not job then return feed("\3") end

  interrupt = true
  emit("^C\n")

  for _, group in ipairs(groups) do
    if group.foreground then
      group.interrupts = (group.interrupts or 0) + 1
      print(("terminal: Control-C %d for %s"):format(group.interrupts, tostring(group.label)))

      if group.interrupts >= 2 then
        for _, st in ipairs(group.stages) do pcall(sys.kill, st.id) end
      end
    end
  end

  if console_reader then
    reply_to(console_reader.token, { line = "" })
    console_reader = nil
  elseif job_wait and job_wait.line then
    resume(nil)                 -- the shell's `read`: the end of input
  end

  return true
end

--
-- **Pasting into the typed line** (decision 4, bracketed paste). The text
-- goes in at the cursor whole: line endings made newlines, every other
-- control byte taken out - an Escape in a pasted text is not a key, and
-- neither is a Tab's completion - and one newline at the end dropped, so
-- a copied command sits on the line ready for Return. Every line but the
-- last is held (`held`); nothing runs until Return.
--
local function put_text(text)
  text = text:gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("[\0-\8\11-\31\127]", "")
  text = text:gsub("\n$", "")

  if text == "" then return true end

  local acts = {}

  -- Whatever the editor was in the middle of - a search, half an escape
  -- sequence, a walk through the history - ends here, as a key would end it.
  if editor.search then editor:search_accept(acts) end
  editor.esc, editor.browse, editor.u8 = nil, nil, nil

  local parts = split_lines(text)

  if #parts == 1 then
    editor:insert(acts, parts[1])
  else
    local left, right = editor.buf:sub(1, editor.pos), editor.buf:sub(editor.pos + 1)
    local last = parts[#parts]

    held[#held + 1] = left .. parts[1]
    for k = 2, #parts - 1 do held[#held + 1] = parts[k] end
    editor:set(acts, last .. right, #last)
  end

  for _, act in ipairs(acts) do
    if act[1] == "text" then row_write(act[2]) end
  end

  touch()
  print(("terminal: pasted %d bytes, %d lines held"):format(#text, #held))
  return true
end

-- Backspace at the start of a line a paste made: back onto the line above.
local function join_back()
  local last = table.remove(held)
  local buf = editor.buf
  local acts = {}

  editor:reset()
  row.text, row.col = "", 0
  editor:set(acts, last .. buf, #last)

  for _, act in ipairs(acts) do
    if act[1] == "text" then row_write(act[2]) end
  end

  touch()
  return true
end

-- Paste: to a grid's program as its keys, or to the line being typed. A
-- program reading raw keys in the line view is not given a paste: its
-- newlines would be Returns.
local function paste()
  local text = wmproto.paste()

  if not text or text == "" or console_raw or key_reader then return false end

  awake_until = sys.ticks() + AWAKE_SPAN

  if grid then
    grid.pending = grid.pending .. text
    offer_keys()
    return true
  end

  back = 0
  return put_text(text)
end

--
-- **Clear**, from Control-L and from ⋮'s tile: the lines above the prompt
-- gone and the line being typed kept. In a grid it is the grid's
-- scrollback, as Remote Terminal's Clear Scrollback is: the screen belongs
-- to the program drawing it, and a Control-L sent as its key is how a
-- person asks that program to draw it again.
--
clear = function()
  if grid then
    grid.t:clear_scrollback()
    tv.offset, tv.sel = 0, nil
    tv:settle()
  else
    lines = { {} }
    back = 0
    sel:clear()
  end

  touch()
  win.dirty = true
  print("terminal: cleared")
  return true
end

local CTRL_SHIFT = keys.CTRL | keys.SHIFT

local function key(c)
  awake_until = sys.ticks() + AWAKE_SPAN

  local k, mods = keys.parts(c)

  -- The Terminal's own keys, before anything else has them.
  if mods == CTRL_SHIFT then
    if k == 99 or k == 67 then                -- C
      if not copy_selection() then win:notice("Nothing selected") end
      return true
    elseif k == 118 or k == 86 then           -- V
      if not paste() then win:notice("Nothing to paste") end
      return true
    elseif k == 97 or k == 65 then            -- A
      return select_all()
    end
  end

  -- **A grid's program has every key**, as a terminal sends it - the arrows
  -- in the mode it asked for, Control-C as a byte - held until its RAW.
  if grid then
    local b = tv:key(c)

    if b and b ~= "" then
      grid.pending = grid.pending .. b
      offer_keys()
    end

    return true
  end

  -- Shift-Page Up and Page Down: the scrollback, a screen less a line.
  if (k == keys.PAGEUP or k == keys.PAGEDOWN) and mods & keys.SHIFT ~= 0 then
    local _, rows = geometry(view)

    back = back + (k == keys.PAGEUP and 1 or -1) * math.max(1, rows - 1)
    return true
  end

  -- Anything typed brings the view back to the bottom and ends a
  -- selection, so the next Control-C means what it says.
  back = 0
  sel:clear()

  -- A program reading keys has them, as they are.
  if console_raw or (key_reader and c ~= 3) then
    local b = bytes_of(c)

    if b then send_keys(b) end
    return true
  end

  -- Control-C reaching the keys: the interrupt, never a copy.
  if c == 3 then return interrupt_foreground() end

  -- Control-L: the window cleared, the line kept.
  if c == 12 then return clear() end

  if (c == 8 or c == 127) and #held > 0 and editor.pos == 0 and not editor.search then
    return join_back()
  end

  local b = bytes_of(c)

  if not b then return false end

  return feed(b)
end

-- Bytes to the line editor, as typed.
feed = function(b)
  local acts, done = editor:feed(b)

  while true do
    for _, act in ipairs(acts) do
      if act[1] == "text" then
        row_write(act[2])
      elseif act[1] == "prompt" then
        if not job then show_prompt() end
      end
    end

    if done then
      -- A paste's held lines and the editor's line are one command.
      local text = done.line

      if done.cancel then
        text = ""
      elseif text ~= nil and #held > 0 then
        text = table.concat(held, "\n") .. "\n" .. text
      end

      held = {}
      touch()

      if text ~= nil and not done.eof then line_typed(text) end
    end

    -- Bytes left after a line ended, for the next one.
    if not editor:has_pending() then break end
    acts, done = editor:feed("")
  end

  return true
end

function view:key(c) return key(c) end

-- The wheel: the grid's scrollback, or the lines'.
function view:wheel(n)
  if grid then return tv:wheel(n) end

  back = back + n * (ui.WHEEL_ROWS or 3)
  return true
end

--
-- The pointer: the grid's selection (`termview.lua`), or the lines' - a
-- press is the anchor, a drag the other end, a second press a word, and a
-- drag past the top or the bottom scrolls a line on the way, so a
-- selection can be longer than the window. A click that drags nowhere
-- leaves no selection.
--
function view:mouse(action, x, y)
  if grid then return tv:mouse(action, x, y) end

  if action == "release" then
    pressing = false
    return true
  end

  if action ~= "press" and action ~= "move" then return true end
  if action == "move" and not pressing then return true end

  if action == "move" then
    if y < 0 then back = back + 1 elseif y > self.h then back = back - 1 end
  end

  local t = sync_texts()
  local MH, _, first, last = geometry(self)
  local n = first + (y - PAD_Y) // MH
  local col

  if n < 1 then
    n, col = 1, 1
  elseif n > last then
    n = last
    col = #(t[n] or "") + 1
  else
    col = ui.column_at(t[n] or "", x - PAD_X, size:face())
  end

  if action == "press" then
    pressing = true
    sel:press(n, col)
  else
    sel:drag(n, col)
  end

  return true
end

function win:on_key(c) return key(c) end

function win:on_edit(kind)
  awake_until = sys.ticks() + AWAKE_SPAN

  if kind == "copy" then
    if copy_selection() then return true end
    if send_keys("\3") then return true end
    return interrupt_foreground()
  elseif kind == "selectall" then
    if send_keys("\1") then return true end
    return feed("\1")
  elseif kind == "cut" then
    return send_keys("\24")
  elseif kind == "paste" then
    return paste()
  end

  return false
end

-- What the kit's Edit rows may offer: Copy only with a selection, so a
-- menu's Copy never interrupts anything; Cut never, the scrollback being
-- read only.
win.edit_can = function(_, kind)
  if kind == "copy" then
    if grid then return tv:selected() ~= nil end
    return sel:range() ~= nil
  end

  if kind == "paste" then return not (console_raw or key_reader) end
  return kind == "selectall"
end

--
-- **The kit's Edit rows, meaning what their words say.** They act through
-- `on_edit` as the keys do, and here the keys mean more than the words -
-- Control-A is the start of the line, Control-C with nothing selected an
-- interrupt - so a row chosen from a menu does exactly what it is called.
--
--
-- Their keys are the Terminal's own, Control-Shift, as `docs/hig.html`
-- draws them: Control-C alone copies only while something is selected, and
-- a row's key is the one that always does what the row says. There is no
-- Cut: nothing in the scrollback can be taken out of it.
--
local EDIT_KEYS = { copy = "Ctrl Shift C", paste = "Ctrl Shift V", selectall = "Ctrl Shift A" }

local function edit_rows()
  local out = {}

  for _, it in ipairs(win:edit_items()) do
    local kind = it.edit

    if kind ~= "cut" then
      it.hint = EDIT_KEYS[kind] or it.hint

      if kind == "copy" then
        it.on_choose = function() copy_selection() end
      elseif kind == "selectall" then
        it.on_choose = function() select_all() end
      elseif kind == "paste" then
        it.on_choose = function() paste() end
      end

      out[#out + 1] = it
    end
  end

  return out
end

--
-- **Help** types `help` at the prompt, which lists the programs - what the
-- first line of the window says to type. Only at a prompt with nothing on
-- it: with a program running, or a line half typed, the line would be a
-- command somebody else was writing, so the row is dimmed (`hig.md` 4.3).
--
local function can_help()
  return not job and not grid and not console_raw and #held == 0 and editor.buf == ""
end

local function help()
  if not can_help() then return false end

  back = 0
  sel:clear()
  print("terminal: help")
  return feed("help\r")
end

--
-- **⋮, as `docs/hig.html` draws the Terminal's** (`hig.md` 4.2): New
-- Window and Clear as the two tiles, Copy and Paste under Edit with Select
-- All, Text Size stepped in place under View with the colour schemes
-- beside it, and Help and Shortcuts in the footer.
--
more_items = function()
  local items = {
    { tile = true, text = "New Window", line = "terminal", on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "terminal" })
      end },
    { tile = true, text = "Clear", line = "close", on_choose = function() clear() end },

    { heading = true, text = "Edit" },
  }

  for _, it in ipairs(edit_rows()) do items[#items + 1] = it end

  items[#items + 1] = { heading = true, text = "View" }
  items[#items + 1] = size:row()
  items[#items + 1] = { text = "Colours", line = "appearance", submenu = colour_items() }

  items[#items + 1] = { foot = "left", text = "Help", line = "document",
                        disabled = (not can_help()) or nil, on_choose = help }
  items[#items + 1] = ui.shortcuts_foot()

  -- The kit's Edit rows are in already, under their heading.
  items.edit_merged = true
  return items
end

more.on_click = function()
  win:open_app_menu(more, more_items())
end

-- A right click on the lines: the Edit rows, at the pointer, and Clear.
function view:on_context(x, y)
  local items = edit_rows()

  items[#items + 1] = { separator = true }
  items[#items + 1] = { text = "Clear", hint = "Ctrl L", on_choose = function() clear() end }

  win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, items)
  return true
end

--------------------------------------------------------------------------
-- There is no ticking widget in this window, and that is deliberate.
--
-- There was one: `pump`, a 0x0 view that drew nothing, whose `tick` had been
-- emptied when the work moved into `on_frame` - "every pass rather than on
-- the tick", which was the right move. The empty function was left behind.
--
-- **An empty function is not nothing to the kit.** `window:add` tests
-- whether a child *has* a `tick` at all, and one that does means "this
-- changes on its own, like a clock" - so the window was given a `tick_every`
-- of one second and the run loop marked it dirty on that clock whether or
-- not anything had happened. This window therefore re-sent its whole
-- contents - the banner, every run of every line - to the compositor once a
-- second, for ever, with nothing to say.
--
-- That is also the largest frame any window here sends, so it is the widest
-- window for the compositor to scan out a surface that has been cleared and
-- not yet re-texted. Which is what it looked like from the outside: a
-- terminal that flickered while sitting perfectly still.
--
-- The lesson belongs to the kit rather than to this file: a hook that is
-- emptied should be deleted, because having the hook is the signal.
--------------------------------------------------------------------------

-- Serving the consoles cannot wait for the tick: a program that prints a
-- screenful would arrive one line a second. It happens every pass, which is
-- what `on_frame` is for - and so does waking the line that waits for them.
function win:on_frame()
  local changed = serve_consoles()
  local now = sys.ticks()

  -- A RAW that asked to wait no longer than it has: answered with nothing.
  if console_raw and console_raw.deadline and now >= console_raw.deadline then
    reply_to(console_raw.token, { keys = {} })
    console_raw = nil
  end

  if grid and grid.raw and grid.raw.deadline and now >= grid.raw.deadline then
    local rows, cols = grid.t:size()

    reply_to(grid.raw.token, { keys = {}, rows = rows, cols = cols })
    grid.raw = nil
  end

  -- The window, or its text size, changed: the grid follows, and its
  -- program hears at its next RAW - or now, if it is waiting in one.
  if grid then
    local rows, cols = grid_size()
    local r0, c0 = grid.t:size()

    if rows ~= r0 or cols ~= c0 then
      grid.t:resize(rows, cols)
      grid.resized = true
      changed = true
      print(("terminal: the grid resized to %d by %d"):format(grid.t:size()))
      offer_keys()
    end
  end

  if job and job_wait then
    if job_wait.group and job_wait.group.done then
      changed = true
      resume()
    elseif job_wait.id and ended_ids[job_wait.id] ~= nil then
      changed = true
      resume(ended_ids[job_wait.id])
    end
  end

  -- What is running in the foreground, for the corner.
  local label = nil

  for _, group in ipairs(groups) do
    if group.foreground then label = group.label end
  end

  if label ~= running_label then
    running_label = label
    changed = true
  end

  if header.sub ~= sh.cwd then
    header.sub = sh.cwd
    changed = true
  end

  -- Awake while somebody might be blocked on an answer, asleep otherwise.
  win.poll_wait_ticks = (#groups > 0 or sys.ticks() < awake_until) and 1 or nil

  -- A grid's program wrote: drawn.
  if grid and grid.drawn ~= grid.fed then grid.drawn, changed = grid.fed, true end

  return changed
end

--------------------------------------------------------------------------
-- What machine this is, before the first prompt.
--
-- The same program the boot shell runs, started the same way anything
-- typed into this window is started - so a window opened here and the
-- console the machine came up on say the same thing, and neither of them
-- has a copy of how to say it.
--
-- It goes to the shell as a line that is not kept in the history: this
-- window did not type it, and printing it above the output would be the
-- window claiming somebody did. The corner shows "running neofetch" while
-- it runs, which is true.
--
-- Nothing waits for it. It runs in a job like any line, the output arrives
-- as `write` messages that `on_frame` is already serving, and a Terminal
-- whose banner failed is a Terminal with a prompt in it. The rc file runs
-- first, as it does at the machine's prompt.
--------------------------------------------------------------------------
--
-- **Or what it was opened to run.** Tracker opens a program that is not an
-- application in a Terminal of its own, by starting this with the program's
-- path as its argument - so that runs in place of the banner, from its own
-- folder, and its output has a window to go to.
--
local asked = tostring(args or ""):match("^%s*(.-)%s*$")
local first = asked ~= "" and asked or "neofetch"

if asked ~= "" then
  local folder = tostring(files.words(asked)[1]):match("^(.*)/[^/]+$")

  if folder then
    sh.cwd = (folder == "" and "/" or folder)
    sh.vars.PWD = sh.cwd
  end
end

start_job(function()
  sh:start()
  sh:line(first, false)
end)

win:run()
