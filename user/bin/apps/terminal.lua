-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon terminal
-- kosmos: name Terminal
-- kosmos: section Development
-- kosmos: needs profile
-- A terminal, in a window.
--
--   wm terminal
--
-- Type a program's name and it runs *inside this window*: its output comes
-- here rather than to the machine's console.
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

local function emit(text, colour)
  colour = THEME_NAME[colour] or colour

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
    end
  end

  while #lines > SCROLLBACK do
    table.remove(lines, 1)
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

  emit((row.text:gsub("%s+$", "")) .. "\n")
  row.prompt, row.text, row.col = nil, "", 0
end

local function row_write(text)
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
local size = textsize.new(ui, "terminal")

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

local more_items                -- New Window, Paste, Clear, Text Size, Colours; below

more.on_click = function()
  win:open_menu(win.origin_x + more.x, win.origin_y + L.head, more_items())
end

--
-- **The console is the window**, from the header's rule to the window's
-- edges, with the drawings' 9 above the text and 12 either side of it. It
-- was a framed box 8 in from the window's edges with the window's colour
-- around it, which made the terminal a picture of a terminal.
--
local PAD_X, PAD_Y = 12, 9

local running_label = nil       -- what is running in the foreground, for the corner

-- **The grid, drawn** (S7): a row at a time from the VT Kit's runs, each
-- run one fill where it has a colour of its own and one text call, at its
-- column in the monospace face's cells. Reverse video swaps the two
-- colours, the terminal's own included.
local function draw_grid(g)
  local face, px = size:face(), size:size()
  local MH = gfx.height(face)
  local MW = math.max(1, gfx.measure("0", face))
  local rows = grid.t:size()
  local ground = paint("console")

  for r = 0, rows - 1 do
    local y = PAD_Y + r * MH

    for _, run in ipairs(grid.t:runs(r)) do
      local fg = run.fg ~= 0 and termschemes.cell(scheme, run.fg) or paint("console_text")
      local bg = run.bg ~= 0 and termschemes.cell(scheme, run.bg) or ground

      if run.reverse then fg, bg = bg, fg end

      local x = PAD_X + run.col * MW
      local w = (utf8.len(run.text) or #run.text) * MW

      if bg ~= ground then g:fill(x, y, w, MH, bg) end
      if run.text:find("[^ ]") then g:text(x, y, run.text, fg, bg, "mono", px) end
      if run.underline then g:fill(x, y + MH - 1, w, 1, fg) end
    end
  end

  local row, col, shown = grid.t:cursor()

  if shown and view.focused then
    g:fill(PAD_X + col * MW, PAD_Y + row * MH, MW, MH, cursor_colour())
  end
end

function view:draw(g)
  g:fill(0, 0, self.w, self.h, paint("console"))

  if grid then
    draw_grid(g)
    return
  end

  --
  -- Measured in the *monospace* font, which is the one this window draws
  -- in. `gfx.font` is the interface font and answers for that one only, so
  -- a terminal that sized its grid with it laid out rows and columns for a
  -- face it was not using.
  --
  local face, px = size:face(), size:size()
  local MH = gfx.height(face)
  local MW = math.max(1, gfx.measure("0", face))

  local rows = (self.h - 2 * PAD_Y) // MH

  -- The line being typed is the last row, so the visible history is one short.
  local shown = {}

  for i = math.max(1, #lines - rows + 2), #lines do
    shown[#shown + 1] = lines[i]
  end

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
  for i, line in ipairs(shown) do
    local y = PAD_Y + (i - 1) * MH
    local x = PAD_X

    for _, run in ipairs(line) do
      if x >= self.w then break end

      -- `console_text`, not `text`: `text` is chosen to read against the
      -- window colour, and in a light theme that is black - which on a
      -- black console is nothing at all. A run with a colour of its own
      -- overrides it, and that is the only reason this is not a constant.
      g:text(x, y, run.text, paint(run.colour or "console_text"), paint("console"),
             "mono", px)
      x = x + gfx.measure(run.text, face)
    end
  end

  -- The line being typed: the prompt, in its colours, then the text.
  local y = PAD_Y + #shown * MH
  local x = PAD_X

  for _, run in ipairs(row.prompt or {}) do
    local colour = paint(THEME_NAME[run.colour] or run.colour or "good")

    g:text(x, y, run.text, colour, paint("console"), "mono", px)
    x = x + gfx.measure(run.text, face)
  end

  g:text(x, y, row.text, paint("good"), paint("console"), "mono", px)

  if running_label then
    g:text(self.w - PAD_X - 12 * MW, PAD_Y, "running " .. running_label,
           paint("text_dim"), paint("console"), "mono", px)
  end

  if self.focused then
    local cx = x + gfx.measure(row.text:sub(1, row.col), face)
    g:fill(cx, y, MW, MH, cursor_colour())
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
local interrupt = false         -- Control-C, for the next `poll`

--
-- **The grid** (`docs/ssh.md` S7): `nil`, or the group that asked for it,
-- its terminal from the VT Kit, the keys typed and the terminal's own
-- answers waiting for the program's next RAW, and whether the window
-- changed size since it last heard.
--
local vtkit = use("/Kosmos/Kits/vt")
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
  local face = size:face()
  local MH = math.max(1, gfx.height(face))
  local MW = math.max(1, gfx.measure("0", face))

  return math.max(1, (view.h - 2 * PAD_Y) // MH), math.max(1, (view.w - 2 * PAD_X) // MW)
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
  local face = size:face()
  local sw, sh = gfx.screen():size()
  local most_rows = math.max(rows, math.min(400, sh // math.max(1, gfx.height(face))))
  local most_cols = math.max(cols, math.min(1000, sw // math.max(1, gfx.measure("0", face))))

  if grid and grid.group == group then return end

  local t, why = vtkit.new(rows, cols, most_rows, most_cols)

  if not t then
    print("terminal: no grid: " .. tostring(why))
    return
  end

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
      else
        console_reader = { token = act[2], group = group }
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
      lines = { {} }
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

  read_line = function() return wait_for({ line = true }) end,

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
end

local function after_job()
  sh:save_history()
  header.sub = sh.cwd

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
  if c >= 0 and c <= 255 then return string.char(c) end

  local key, mods = keys.parts(c)

  if key >= 0 and key <= 255 then
    -- Alt with a character is ESC and the character, as readline reads it.
    if mods & keys.ALT ~= 0 then return "\27" .. string.char(key) end
    return string.char(key)
  end

  if key == keys.DELETE then return "\27[3~" end

  local final = SEQUENCE[key]

  if not final then return nil end

  if mods & keys.CTRL ~= 0 then return "\27[1;5" .. final end
  return "\27[" .. final
end

-- A line the editor finished: to the program waiting for one, to the
-- shell's `read`, or run.
local function line_typed(text)
  if console_reader then
    reply_to(console_reader.token, { line = text })
    console_reader = nil
    return
  end

  if job and job_wait and job_wait.line then
    resume(text)
    return
  end

  if job then
    queued[#queued + 1] = text
    return
  end

  start_job(function() sh:line(text, true) end)
end

-- The VT Kit's names for the keys the kit numbers -1 to -22, in order.
local VT_KEYS = { "up", "down", "right", "left", "home", "end", "pageup", "pagedown",
                  "insert", "delete", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8",
                  "f9", "f10", "f11", "f12" }

local feed

local function key(c)
  awake_until = sys.ticks() + AWAKE_SPAN

  -- **A grid's program has every key**, as a terminal sends it - the arrows
  -- in the mode it asked for, Control-C as a byte - held until its RAW.
  if grid then
    local b
    local k, mods = keys.parts(c)
    local name = VT_KEYS[-k]

    if name then
      b = grid.t:key(name, mods & (keys.SHIFT | keys.ALT | keys.CTRL))
    else
      b = bytes_of(c)
    end

    if b then
      grid.pending = grid.pending .. b
      offer_keys()
    end

    return true
  end

  -- A program reading keys has them, as they are.
  if console_raw then
    local b = bytes_of(c)

    if b then
      local list = {}

      for i = 1, #b do list[i] = b:byte(i) end
      reply_to(console_raw.token, { keys = list })
      console_raw = nil
    end

    return true
  end

  -- Control-C with something running is for it: its next `poll` hears it,
  -- and a line it is waiting for comes back empty, as the console's does.
  if c == 3 and job then
    interrupt = true
    emit("^C\n")

    if console_reader then
      reply_to(console_reader.token, { line = "" })
      console_reader = nil
    elseif job_wait and job_wait.line then
      resume(nil)                 -- the shell's `read`: the end of input
    end

    return true
  end

  -- Control-L: the window cleared, the line kept.
  if c == 12 then
    lines = { {} }
    return true
  end

  local b = bytes_of(c)

  if not b then return false end

  return feed(b)
end

-- Bytes to the line editor, as typed: a key's, or a paste's.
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
      if done.line ~= nil and not done.eof then line_typed(done.line) end
    end

    -- A paste of two lines left the second in the editor.
    if not editor:has_pending() then break end
    acts, done = editor:feed("")
  end

  return true
end

function view:key(c) return key(c) end

function win:on_key(c) return key(c) end

-- Paste: to a grid's program as its keys, or to the line being typed.
local function paste()
  local text = wmproto.paste()

  if not text or text == "" or console_raw then return false end

  awake_until = sys.ticks() + AWAKE_SPAN

  if grid then
    grid.pending = grid.pending .. text
    offer_keys()
    return true
  end

  return feed(text)
end

function win:on_edit(kind)
  if kind == "paste" then return paste() end
  return false
end

more_items = function()
  return {
    { text = "New Window", on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "terminal" })
      end },
    { separator = true },
    { text = "Paste", hint = "Ctrl V", on_choose = function() paste() end },
    { text = "Clear", hint = "Ctrl L", on_choose = function() key(12) end },
    { separator = true },
    { text = "Text Size", submenu = size:items() },
    { text = "Colours", submenu = colour_items() },
  }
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
