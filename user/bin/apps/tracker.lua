-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon tracker
-- kosmos: name Tracker
-- kosmos: section Work
-- kosmos: opens zip
-- Tracker: the file manager.
--
--   wm tracker            opens at /Home
--   wm tracker:/bin       or wherever
--
--   click a row       select it
--   click it again    open it: a directory is entered, a file is opened
--                     in the editor
--   drag empty space  a rubber band, which selects what it touches
--   drag a selection  onto a folder here, or into another Tracker window,
--                     to move it there
--   click a heading   sort by that column; again reverses it
--   Backspace         up one level
--
-- The name is BeOS's and so is the job. What used to be called `tracker`
-- here was a replicant host and is now `adopt`.
--
-- It knows nothing about disks. Every question it asks is the ordinary
-- filesystem protocol through its own namespace, so it browses `/Home` on
-- the disk, `/Temporary` in memory and `/bin` in the image with the same code,
-- and would browse a directory served from another machine without
-- noticing which it was.
--
-- **A Modified column for a share's files, and only there** (`docs/
-- sharing.md` N6, Diego's answer 5): a share's server stamps real dates,
-- so a folder under `/Network` shows when each file was last written.
-- What follows is why `/Home` has none yet.
--
-- **There is no Modified column**, and the absence is deliberate rather
-- than unfinished. A file's `mtime` is `sys.ticks()`, the counter since
-- this machine started, so across a reboot it means nothing at all.
-- Printing the number anyway would be a column that looks like a date and
-- is not one.
--
-- **What is in the way is not the clock.** `/Devices/clock` exists and answers
-- with the epoch - it was dropped when `devices` moved from Lua to C and
-- restored when every clock in the system started saying "no clock". What
-- is in the way is that `diskfs` stamps `sys.ticks()` rather than asking
-- it, and a server is spawned with the capabilities it was handed: giving
-- it a wall clock is a mount, and a decision about which servers get one,
-- rather than a line here.

local ui    = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local types = use("/Kosmos/Libraries/filetypes.lua")
local layout = use("/Kosmos/Libraries/iconlayout.lua")
local iconsize = use("/Kosmos/Libraries/iconsize.lua")
local placelib = use("/Kosmos/Libraries/places.lua")
local filemenu = use("/Kosmos/Libraries/filemenu.lua")
local sidebar  = use("/Kosmos/Libraries/sidebar.lua")
local netshares = use("/Kosmos/Libraries/netshares.lua")
local mdns, ipv4 = use("/Kosmos/Libraries/mdns.lua"), use("/Kosmos/Libraries/ipv4.lua")
local clock    = use("/Kosmos/Libraries/clock.lua")
local prefs    = use("/Kosmos/Libraries/prefs.lua")
local theme = ui.theme

-- Wide enough for the list's five columns as `docs/tracker-list.html`
-- draws them - 820 of them beside the sidebar - which 780 was not.
local W, H = 1060, 520

--
-- The bands the window is divided into, measured from the top.
--
-- Named rather than repeated, because five widgets and two resize handlers
-- have to agree about them and the version where they did not is what put
-- the status line through the middle of the places tree.
--
-- **One band, where there were three** (`roadmap.md` 5zg). A menu bar, a
-- row of buttons and a trail of every path segment each took a strip across
-- the top; the header is the one strip that replaced them, and the files
-- start immediately under it.
--
-- **The kit's header since 0.10.149** (`docs/tracker2.html`): 46 with its
-- rule, back and forward and the place as a pill on the left, and search,
-- a new folder, the view and the dots as icons on the right. It was a row
-- 33 tall of words in boxes - "<", ">", Find, New, View, "..." - which the
-- comment below it called a decision rather than a shortfall; the kit has
-- icon buttons now, and the drawing was always icons.
--
local L = ui.layout
local CONTENT_Y = L.head
local FOOT_H    = 26               -- the status line, when there is one

--
-- **The sidebar, as `docs/tracker2.html` draws it** (`roadmap.md` 5zt): 200
-- wide on the sidebar's own colour with a rule down its right edge, a head
-- of its own 46 tall - "Tracker" - and the places under
-- it, 33 apart, grouped by hairlines. The header is the file pane's only,
-- and the files sit on the pane with nothing drawn round them. It was a
-- tree of Places, System and Drives in a framed well 210 wide, with the
-- files in another, both 12 in from the window's edges.
--
local SIDE_W = 200

--
-- `wm tracker:/bin icons` - a path, then the words that change how it opens.
--
-- `icons` is here rather than only in the View menu because the desktop
-- needs it: the desktop is this program with `desktop`, and a desktop that
-- opened as a list of filenames and had to be told to draw icons would be a
-- desktop that flickered through the wrong thing on every boot.
--
local words = {}

for _, w in ipairs(files.words(args)) do words[#words + 1] = w end

local where = "/Home"

for _, w in ipairs(words) do
  if w:sub(1, 1) == "/" then where = w end
end

--
-- **Started on a zip**, which is what opening one from anywhere else does -
-- Tracker is what opens a `.zip` (`-- kosmos: opens zip`): the folder it is
-- in, and the zip extracted there once the window is up.
--
--
-- (`P.zip` rather than a local of its own: this chunk is at Lua's two
-- hundred locals.)
--
local P = { zip = nil }

if where:lower():match("%.zip$") then
  local attrs = fs.getattr(where)

  if attrs and attrs.kind ~= "directory" then
    P.zip, where = where, (where:match("^(.*)/[^/]+$") or "/Home")
    if where == "" then where = "/" end
  end
end

local as_icons  = false
local backdrop  = false

for _, w in ipairs(words) do
  if w == "icons"   then as_icons = true end
  if w == "desktop" then as_icons, backdrop = true, true end
end

--
-- The desktop is this program with the frame taken off.
--
-- BeOS had no desktop program: the desktop *was* a Tracker window, borderless
-- and screen-sized, at the bottom of the stack. That is the right shape here
-- for a stronger reason than lineage. The window manager knows nothing about
-- files and should not learn - drawing icons would mean teaching it what a
-- directory is, what a file type is, and how to start a program, all of which
-- are already in this file. So the compositor gained a *place* to put a
-- window and no new knowledge, and everything else is here.
--
if backdrop then
  local screen = fs.read("/Devices/screen") or {}

  W, H = screen.width or 1024, screen.height or 768

  --
  -- The desktop shows `/Home/Desktop`, and nothing else ever.
  --
  -- Not `/Home`: what is on the desktop should be what you put on the
  -- desktop. A backdrop showing a home directory is showing you every dot
  -- file and every half-finished thing you have, which is not a desktop,
  -- it is a directory that happens to be behind your windows.
  --
  -- Created if it is not there, rather than fallen back from. A desktop
  -- folder that only exists once you think to make one is a folder nobody
  -- makes, and the fallback this replaced put `/Home` on the backdrop on
  -- every machine that had never had one.
  --
  where = "/Home/Desktop"

  local made, why = files.make_folder(where)

  if not made then print("tracker: no desktop folder: " .. tostring(why)) end

  --
  -- Three things the desktop always has, put back whenever they are missing.
  --
  -- **The cheat sheet**, because it is the quickest way into this system
  -- and the desktop is where a person looks first. Written again whenever
  -- it differs from the copy in the image, so it describes the system it
  -- is on rather than whichever one first put it there.
  --
  -- **Drive**, a launcher for Tracker at `/`, the one place every file is
  -- under - BeOS put the boot volume's icon on the desktop for the same
  -- reason. A launcher rather than a special case in this file, so it is
  -- moved, renamed and removed like anything else, and comes back at the
  -- next start if it was removed.
  --
  -- **The Trash**, where a delete puts things - see `files.TRASH`.
  --
  local sheet = sys.asset("cheatsheet.html")
  local sheet_path = files.join(where, "cheatsheet.html")

  if sheet and fs.read(sheet_path) ~= sheet then
    local ok, why = fs.write(sheet_path, sheet)

    if not ok then print("tracker: no cheat sheet: " .. tostring(why)) end
  end

  --
  -- **The launchers on the desktop**, each put back when it is missing:
  -- Drive; the Kosmos Book (`roadmap.md`, agreed 29 November 2026: "the
  -- Kosmos Book shortcut should be always in the destkop to launch it
  -- easily with the browser"), on an image that carries the book - the
  -- lean one does not (`BOOK`); and the applications used most, so they
  -- are there from the first boot (Diego, 1 December 2026: "can we add to
  -- the desltop the most used apps so they are available right away" -
  -- Terminal, the browser, the Trash and System Monitor; the Trash was
  -- already there - and the same day Packages, Xavier and Music). Each is
  -- made only when what it opens is on this
  -- machine: JetSki is installed on the disk, not carried in the image.
  --
  local function launcher(name, attrs, needs)
    local path = files.join(where, name)
    local had = fs.getattr(path)

    --
    -- **One made before 0.12.183 names a Haiku picture** - Drive's
    -- `Device_Harddisk`, the Book's `Misc_Book` - which went with the
    -- Haiku set, so it drew nothing (Diego, 1 December 2026). Kosmos's
    -- names are lower case; one that is not is given this one's.
    --
    if had then
      if had.kind == "launcher" and had.program == attrs.program
         and not tostring(had.icon or ""):match("^[%l%d%-]+$") then
        local ok, why = fs.setattr(path, { icon = attrs.icon })

        print(("tracker: %s's picture %s -> %s%s"):format(name, tostring(had.icon),
              attrs.icon, ok and "" or (": " .. tostring(why))))
      end

      return
    end

    if not fs.getattr(needs or attrs.program) then return end

    attrs.kind, attrs.type = "launcher", "launcher"
    local ok, why = fs.write(path, "")

    if ok then ok, why = fs.setattr(path, attrs) end

    if not ok then print(("tracker: no %s: %s"):format(name, tostring(why))) end
  end

  launcher("Drive", { program = "/Kosmos/Apps/tracker.lua", args = "/", icon = "drive" })
  launcher("The Kosmos Book", { program = "/Kosmos/Apps/book.lua", icon = "book" },
           "/Kosmos/Documentation/book/index.html")
  launcher("Terminal", { program = "/Kosmos/Apps/terminal.lua", icon = "terminal" })
  launcher("JetSki", { program = "/Kosmos/Apps/JetSki/jetski.lua", icon = "jetski" })
  launcher("System Monitor", { program = "/Kosmos/Apps/sysmon.lua", icon = "sysmon" })
  launcher("Packages", { program = "/Kosmos/Apps/packages.lua", icon = "packages" })
  launcher("Xavier", { program = "/Kosmos/Apps/assistant.lua", icon = "xavier" })
  launcher("Music", { program = "/Kosmos/Apps/Music/music.lua", icon = "music" })

  made, why = files.make_folder(files.TRASH)

  if not made then print("tracker: no Trash: " .. tostring(why)) end
end

--
-- **The places a person keeps** - Documents, Downloads, Photos, Wallpapers, Movies,
-- Captures and Music (`places.STANDARD`, `roadmap.md` 6w) - made whenever a Tracker finds
-- one missing, as the desktop makes `Desktop`: a folder that only exists
-- once somebody thinks to make it is a folder nobody makes.
--
for _, p in ipairs(placelib.STANDARD) do
  local made, why = files.make_folder(p.path)

  if not made then print(("tracker: no %s: %s"):format(p.name, tostring(why))) end
end

local win, err = ui.window{
  title = "Tracker", w = W, h = H,
  x = backdrop and 0 or 80,
  y = backdrop and 0 or 60,
  backdrop = backdrop or nil,

  -- Files dragged out of another window land here. The desktop outlines
  -- this window while one is overhead because of this flag, so it is a
  -- promise: `rows:drop` below is what keeps it.
  drops = true,

  -- Its header can be its title bar (`roadmap.md` 6zj): in a look with no
  -- title bars the three are at the header's right end, and the header and
  -- the sidebar's head above the places are what move the window.
  header = true,
}

if not win then
  print("tracker: " .. tostring(err))
  return
end

-- The desktop's real size, which is the screen less the strip across the
-- top. The window manager decides that and says so in its reply.
if backdrop then W, H = win.w, win.h end

--
-- **The face's own height, asked once the window has said what its faces
-- are** - an icon's label is set in it - and the list's rows at the fixed
-- layout's height, as every list is (`docs/tracker2.html`'s list: a row of
-- words with 6 above and below). Both were `gfx.font.h`, the 16-pixel
-- bitmap the kit loads before a window exists, so under the look's faces
-- the rows of the list were 16 apart with 21-pixel words in them.
--
local GH = gfx.height()
local LROW = ui.metrics.row

--
-- How big the icons are here, which is a choice and is kept (`roadmap.md`
-- 5za).
--
-- **The desktop and a window keep different ones**, in the same file under
-- different keys, because they are the same program and not the same place:
-- a desktop of large pictures over a photograph and a window of small ones
-- you can see two hundred of is the pair of things people actually want.
--
-- `resize_cells` is forward-declared below and recomputes the grid, which
-- is the only thing in this program that a size decides.
--
local resize_cells

local icons = iconsize.new("tracker",
                           backdrop and "desktop_icon_px" or "window_icon_px",
                           function() resize_cells() end)

local entries  = {}

--
-- Two things, and they are not the same thing.
--
-- `selected` is the *cursor*: one row, moved by the arrow keys, and what
-- Enter opens. `marked` is the *selection*: a set of names, and what Delete
-- and Copy act on. A plain click sets both to one row, so in the ordinary
-- case they agree and nothing has to think about the difference.
--
-- Kept by name rather than by row, so sorting by size does not select
-- different files than were selected by name a moment earlier.
--
-- **No shift-click and no control-click**, because there are no modifiers to
-- click with: `wm.lua` records that a virtio keyboard gives Control plus a
-- letter and nothing else - no Shift state, no Alt, no Super. So the gesture
-- is the one BeOS's Tracker used anyway, and the one that needs no modifier:
-- drag a rectangle over what you want.
--
local rename_field, rename_of   -- the box a new name is typed in

--
-- The last segment of a path, which is what a header says you are in.
--
-- `files.lua` has `parent` and `label` and no name-of-a-path, because
-- nothing had wanted one: an entry already carries its own name, and a path
-- was only ever shown whole. A header that shows one segment wants this.
--
local function last_part(path)
  return (tostring(path):match("([^/]+)/?$")) or "/"
end

-- The button that says where you are and opens the path as a menu, the one
-- that turns the header into a search field, and the menu of path segments
-- it opens. Declared here because `visit` retitles the first, the header
-- defines them, and the menu is written next to the other menus.
local place_button, search, trail_menu, more_menu, view_menu
local header

-- The place button's picture: the drawing's house for Home, the Trash's
-- bin, a drive for anything under `/Drives`, and a folder for the rest.
local function place_icon(path)
  if path == "/Home" then return "home" end
  if path == files.TRASH or path:sub(1, #files.TRASH + 1) == files.TRASH .. "/"
  then
    return "trash"
  end
  if path == "/Drives" or path:match("^/Drives/") then return "drive" end
  if netshares.under(path) then return "globe" end

  return "folder"
end
local place_pending             -- what a place dropped on Places will be,
                                -- while the same box asks for its name

local selected = 0
local marked   = {}
local band     = nil       -- { x0, y0, x1, y1 } while a rectangle is drawn
local followed = nil       -- the cursor the view last scrolled to

--
-- A press on a row is not acted on until the button comes up.
--
-- Until then it might be the start of a drag, and a click that had already
-- opened a directory cannot be taken back. So the press remembers what it
-- landed on and the release decides what it was - which is also how the
-- second click on the cursor row still opens.
--
-- `DRAG_SLOP` is how far the pointer has to move before it counts as a
-- drag rather than a hand that is not quite steady. Four pixels is the
-- number every desktop has settled on and there is no reason to differ.
--
local pending  = nil       -- { n, x, y, cursor } between press and release

--
-- **The last click on a row, for a double click** (Diego, on the M700, 11
-- October 2026: "if i double click to open a folder, and in the next
-- instant, i single click one of its inner folders or files it counts it
-- as a double click"). A row opened on any click on the row already
-- chosen, however long after - and a folder just opened has a row chosen,
-- so one click opened it. Now it opens when the two clicks are on the same
-- row of the same folder within the double-click span (Preferences'
-- Mouse page, `ui.double_click_ticks`), and entering a folder forgets the
-- last click.
--
local last_click = nil     -- { n, where, at }
local carrying = false     -- a drag of our own is in progress
local dragged  = nil       -- where that drag was pressed, until it lands

local DRAG_SLOP = 4

--
-- Where a row's file actually is.
--
-- Almost always `where` plus the name, and not always: a **query** puts
-- files from all over a volume in one window, and each of those carries its
-- own path. One function, because every operation - open, copy, delete,
-- drag - has to agree, and the one that guessed would act on a file in the
-- current directory that happens to share a name with the one shown.
--
local function path_of(e)
  return e and (e.path or files.join(where, e.name)) or nil
end

local function marked_count()
  local n = 0

  for _ in pairs(marked) do n = n + 1 end

  return n
end

-- Everything marked, in the order the view shows it, which is the order a
-- person expects an operation to happen in.
local function marked_entries(shown)
  local out = {}

  for _, e in ipairs(shown or {}) do
    if marked[e.name] then out[#out + 1] = e end
  end

  return out
end

-- The cursor lands on one row and the selection becomes exactly it.
local function mark_only(n, shown)
  selected = n
  marked = {}

  local e = shown and shown[n]

  if e then marked[e.name] = true end
end

-- Declared here and defined with the toolbar, because the menu bar names
-- the same actions and a menu item and a button doing the same thing should
-- be one function rather than two that drift apart.
local new_folder, delete_selected

-- The same reason, for the ones the key handler names: it is defined above
-- them because it belongs with the view, and they belong with the menu.
local select_all, select_none, do_rename

-- And the one the mouse handler starts, which is written under the view it
-- drags out of rather than in the middle of deciding what a press was.
local start_drag

-- And the one that changes directory, because the places tree calls it and
-- is built above it.
local show, visit
local columns_save, columns_for     -- the list's columns, kept and read back

-- And the network's three (N6): what a folder shown is of it, a server
-- not signed into as a page, and Connect to Server - each called from
-- above where it is written.
local net_view, show_seen, open_connect

-- Compress and Extract, below the foot they draw in (`roadmap.md` 6v).
local compress_paths, zip_folder, extract_zip

-- And the right click's two menus, which the views above open and which are
-- written below the actions they name (`roadmap.md` 6za).
local context_menu, place_menu
local go_back, go_forward, go_up
local sort_by  = "name"
local scroll   = 1        -- the first row shown; the bar moves this

--------------------------------------------------------------------------
-- Where this window has been.
--
-- Two stacks, which is what Back and Forward are - and the reason they are
-- stacks rather than one list with a cursor is Forward: going somewhere new
-- has to *throw away* where you could have gone, or Forward offers a branch
-- nobody took.
--
-- `visit` remembers, `show` does not. That distinction is the whole of it:
-- Refresh, and the redraw after a file is moved or renamed, are the same
-- directory again and must not each be a step you can go Back through.
--------------------------------------------------------------------------
local went      = {}       -- where Back goes
local ahead     = {}       -- where Forward goes

--------------------------------------------------------------------------
-- The search box, which is two different things wearing one hat.
--
-- **A plain word filters what is already on screen**, by name, as you type.
-- It costs nothing - the entries are in hand - so it happens on every
-- keystroke and there is no button to press.
--
-- **`name:value` is a query**, and a query is a message. It asks the
-- filesystem which files carry that attribute and shows the answer as a
-- folder: files from all over the volume, in one window, each with its own
-- path. That is BeOS's live query and it is what M7's index was built for -
-- `qbench` measures that the cost is the size of the answer rather than the
-- size of the disk. It runs on Enter rather than on every keystroke,
-- because the first costs a round trip and the second does not.
--
-- **The result is refreshed rather than pushed**, and the difference is
-- worth naming. A real live query blocks in `fs.watch` until the answer
-- changes, and this window cannot: it is already blocked in the desktop's
-- `poll`, and there is no way to wait on two things at once. So while a
-- query is showing the window wakes twice a second and asks again. What is
-- missing to do it properly is a select - or a second thread - and neither
-- exists yet.
--
-- **A query over names is not available and the reason is interesting.**
-- The index is over attributes, and a file's name is not one of them. BeOS
-- indexed `name` precisely so that `name = "*.jpg"` could be a query rather
-- than a walk, and until this filesystem does the same, a name search is
-- either the local filter above or a directory walk in Lua.
--------------------------------------------------------------------------
local filter    = nil      -- a name substring, while one is typed
local found     = nil      -- the rows a query returned, or nil
local asked     = nil      -- { field, value }, so it can be run again

--
-- "list" or "icons", and the View menu changes it.
--
-- The same entries either way - the mode is a *layout*, not a different
-- reading of the directory. That is what makes the desktop possible later:
-- a desktop is this view in icon mode with no frame around it.
--
local mode = as_icons and "icons" or "list"
local reversed = false

--
-- Which edges each of these is pinned to, and the reason it matters.
--
-- A widget with no `follow` keeps the position it was given, which is right
-- for a button and wrong for everything that is meant to sit against an
-- edge. Without these the status line stayed at the *old* window's bottom -
-- a band of background painted straight across the middle of the places
-- tree - and the path never widened. `view:resize` is what applies them.
--
--
-- **The trail**, as `docs/drives.html` draws it:
-- `Drives > Kingston DataTraveler > KOSMOS HOME`, each part clickable.
--
-- A view rather than a label, because a label has `measure` and `draw` and
-- no `mouse` at all - and this needs to know *which* part was clicked. It
-- keeps the `text` field a label had, so `here.text = path` in `show` and
-- `chrome(here)` below are both unchanged: what differs is that the view
-- splits its own text and remembers where each part landed.
--
-- Laid out with `gfx.measure` rather than a glyph count, for the reason that
-- binding exists: the face is proportional, and a column computed from
-- character widths lands in the wrong place (`testing.md` 18.85).
--
--
-- The trail is the kit's now (`ui.trail`), shared with the Open and Save
-- window; its rules are `ui.md` 16.8d.
--
--
-- **The trail is a menu now, not a band.** `ui.trail` is still what the
-- Open and Save window uses and its rules are still `ui.md` 16.8d; what
-- changed here is that a row of segments across the whole width was most of
-- a line spent on something looked at once a minute. `trail_menu` builds
-- the same segments as menu items and `place_button` opens them.
--

-- The left of the status line carries what just happened; the right carries
-- how many things there are, which is the one number always worth a place
-- of its own. Two labels rather than one string, so a message never pushes
-- the count off the end.
local status = ui.label{ x = SIDE_W + 12, y = H - FOOT_H + 4,
                         w = W - SIDE_W - 200, text = "", color = "text_dim",
                         follow = { "left", "right", "bottom" } }
local count  = ui.label{ x = W - 180, y = H - FOOT_H + 4, w = 168, text = "",
                         color = "text_dim",
                         follow = { "right", "bottom" } }

--
-- Where a new name is typed. Not there until Rename asks for it.
--
-- It used to sit under the list permanently, because the kit had no way to
-- hide a view - which was true and was the wrong thing to work around. It
-- has one now (`view.hidden`), and it is three lines in `ui.lua` that every
-- panel benefits from.
--
rename_field = ui.field{ x = SIDE_W + 12, y = H - FOOT_H - 34, w = 300,
                         text = "",
                         hidden = true, follow = { "left", "bottom" } }

--------------------------------------------------------------------------
-- **Compress and Extract, as work a program does** (`roadmap.md` 6v).
--
-- Tracker is one Lua loop, and a large folder compressed inside it would
-- stop the window answering until it was done. So the work is `zip` and
-- `unzip`, programs of their own (`docs/rightclick.html`, answer 3):
-- Tracker writes what to do into a file, starts the program on it, and
-- watches the state the program keeps beside it (`zip.job`) - in the
-- window's foot, as the drawing has it, the words, a bar and Stop - until
-- it says it has finished. One at a time: a second waits for a first.
--------------------------------------------------------------------------

local job = nil
local job_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local JOB_WAIT = 25                   -- scheduler ticks between looks

-- The bar: the accent over the track, in thousandths of the work.
local job_bar = ui.view{ x = 0, y = H - FOOT_H + (FOOT_H - 6) // 2, w = 160,
                         h = 6, hidden = true, follow = { "left", "bottom" } }

job_bar.done = 0

function job_bar:draw(g)
  g:fill_round(0, 0, self.w, self.h, theme.track, self.h // 2)

  local w = self.w * self.done // 1000

  if w > 0 then
    g:fill_round(0, 0, math.max(w, self.h), self.h, theme.accent, self.h // 2)
  end
end

local job_words = ui.label{ x = 0, y = H - FOOT_H + 4, w = 280, text = "",
                            color = "text_dim", hidden = true,
                            follow = { "left", "bottom" } }

local stop_button = ui.button{ text = "Stop", h = FOOT_H - 4, hidden = true,
                               follow = { "right", "bottom" } }

-- A count as the drawing writes one: 1,204 (`text.lua`).
local grouped = use("/Kosmos/Libraries/text.lua").grouped

-- The foot's parts after the words that say what is happening.
local function place_job()
  job_bar.x = status.x + gfx.measure(status.text) + 12
  job_words.x = job_bar.x + job_bar.w + 12
  stop_button.x = win.w - 12 - stop_button.w
  stop_button.y = win.h - FOOT_H + (FOOT_H - stop_button.h) // 2
end

local function job_ends(state)
  local j = job

  job = nil
  job_bar.hidden, job_words.hidden, stop_button.hidden = true, true, true
  count.hidden = false

  -- The job's three files are this window's and go with it.
  for _, suffix in ipairs({ "", ".state", ".stop" }) do
    if fs.getattr(j.file .. suffix) then
      fs.send(j.file .. suffix, { type = "delete" })
    end
  end

  if state.state == "done" then
    status.text = j.done_words

    if j.open and not backdrop then
      visit(j.target)
    elseif j.open then
      fs.send("/Running/wm", { type = "launch", program = "tracker",
                               args = files.quote(j.target) })
    else
      show(where)
    end
  elseif state.state == "stopped" then
    status.text = j.label .. " - stopped"
    show(where)
  else
    status.text = j.label .. " - " .. tostring(state.why or "failed")
  end

  -- What the display harness waits for.
  print(("tracker: %s %s"):format(j.verb, tostring(state.state)))
  win.dirty = true
end

--
-- Looked at a few times a second while there is one, from `on_frame`: true
-- when the foot changed and wants painting.
--
local function watch_job()
  if not job then return false end

  local now = sys.ticks()

  if now - job.asked < job_hz // 5 then return false end

  job.asked = now

  local state = fs.read(job.file .. ".state")

  if type(state) ~= "table" then
    -- A program that never started says nothing at all, so ten seconds of
    -- that is an answer.
    if now - job.started > job_hz * 10 then
      job_ends({ state = "failed", why = "the program never started" })
      return true
    end

    return false
  end

  if state.state ~= "working" then
    job_ends(state)
    return true
  end

  local bytes, files_n = state.bytes or 0, state.files or 0

  job_bar.done = (bytes > 0) and ((state.bytes_done or 0) * 1000 // bytes)
                 or (files_n > 0) and ((state.files_done or 0) * 1000 // files_n)
                 or 0
  job_words.text = ("%s of %s files · %s of %s"):format(
    grouped(state.files_done), grouped(files_n),
    files.size(state.bytes_done or 0), files.size(bytes))

  return true
end

local function start_job(program, spec, t)
  if job then
    status.text = "one at a time - " .. job.label:lower() .. " first"
    return
  end

  local file = ("/Temporary/tracker-%s-%d"):format(program, sys.ticks())
  local ok, why = fs.write(file, spec)

  if ok then
    ok, why = fs.send("/Running/wm", { type = "launch", program = program,
                                       args = "--job " .. files.quote(file) })
  end

  if not ok then
    status.text = ("could not start %s: %s"):format(program, tostring(why))
    return
  end

  job = { file = file, label = t.label, verb = t.verb, target = t.target,
          open = t.open, done_words = t.done_words, started = sys.ticks(),
          asked = 0 }

  status.text = t.label
  job_bar.done, job_words.text = 0, ""
  job_bar.hidden, job_words.hidden, stop_button.hidden = false, false, false
  count.hidden = true
  place_job()

  print(("tracker: %s into %s"):format(t.verb, t.target))
  win.dirty = true
end

-- Stop: a file the program notices between two files, and ends on.
stop_button.on_click = function()
  if not job then return end

  fs.write(job.file .. ".stop", true)
  status.text = job.label .. " - stopping"
  win.dirty = true
end

--
-- **Compress**: a zip beside what is compressed, named after it - or
-- `Archive.zip` for several - numbered when the name is taken, as New folder
-- numbers one.
--
function compress_paths(paths)
  if #paths == 0 then return end

  local dir = files.parent(paths[1])
  local one = (#paths == 1) and (paths[1]:match("([^/]+)$") or "archive")
  local name = files.free_name(dir, one and (one .. ".zip") or "Archive.zip")

  if not name then status.text = "no free name for the zip" return end

  start_job("zip", { paths = paths, to = files.join(dir, name) },
            { label = "Compressing " .. (one or (#paths .. " items")),
              verb = "compress", target = files.join(dir, name),
              done_words = "compressed into " .. name })
end

--
-- **Extract**: beside the zip, into a new folder named after it - and then
-- that folder, which is what opening a zip means (answer 1).
--
function zip_folder(path)
  local dir = files.parent(path)
  local stem = (path:match("([^/]+)$") or "archive"):gsub("%.[Zz][Ii][Pp]$", "")

  return dir, files.free_name(dir, stem)
end

function extract_zip(path)
  local dir, name = zip_folder(path)

  if not name then status.text = "no free name for the folder" return end

  start_job("unzip", { from = path, into = files.join(dir, name) },
            { label = "Extracting " .. (path:match("([^/]+)$") or path),
              verb = "extract", target = files.join(dir, name), open = true,
              done_words = "extracted into " .. name })
end

--
-- The search box, top right, which is where every file manager puts it.
--
-- `follow` pins it to the right edge rather than the left, so widening the
-- window widens the gap between the buttons and the box instead of leaving
-- it stranded in the middle.
--
--
-- **The search box is a press away rather than always on screen.**
--
-- It was a field in the toolbar, which is where every file manager puts
-- one - and a field that is always there is a field that is always taking
-- room from the thing being searched. The magnifier swaps it for the place
-- button, which is the one control it can take the room from without
-- costing anything: you are either looking at where you are or typing what
-- you want.
--
-- **The queries are untouched.** `kind:note` is Tracker's own idea and the
-- thing it has that a file manager usually does not; simplifying a window
-- is not a reason to lose a feature (`roadmap.md` 5zg).
--
--
-- **Always there, at the header's right, with the magnifier inside it** -
-- Finder's (`roadmap.md` 5zy). Diego, 24 September: "lets add search
-- textbox as the screenshot to make search widely and easy in files". It
-- was a magnifier that turned the sidebar's head into a field, which is a
-- press before every search and a field nobody sees until they know to
-- ask for it.
--
search = ui.field{ w = 200, text = "", hint = "Search", icon = "search" }

--------------------------------------------------------------------------
-- The columns.
--
-- A view that draws rows itself rather than an `ui.list` of strings,
-- because a file manager's list has *fields* - and a list that formats them
-- into one string cannot sort by one of them or line them up when a name is
-- long. Every fill and every glyph here is still a C primitive; what Lua
-- decides is which row goes where, which is a few dozen decisions a
-- repaint.
--------------------------------------------------------------------------

--
-- **The kit's columns** (`ui.columns`, `docs/tracker-list.html`): Name,
-- Size, Kind, Modified and Created, each cut with an ellipsis at its own
-- edge, dragged wider by its heading's edge, fitted by a double-click
-- there, shown or hidden from the headings' menu. They were three fixed
-- columns at 10, 226 and 322, and a long name ran under the size - Diego,
-- on the M700, 10 October 2026: "for big files the name overlaps the size".
--
-- **The dates** are each file's, said once a listing in `show` (`e.when`,
-- `e.made`) and only drawn here. Created is an attribute where the disk
-- keeps one; a file without one shows its Modified, in grey
-- (`e.made_guessed`), and one with neither a dash.
--
local NAME_INDENT = 24      -- the icon, at 16, and the gap after it

-- A cell's options, made once and set each row rather than a table a cell
-- a paint: this view is the desktop too, and a paint should make nothing.
local NAME_CELL = { right = 0, indent = NAME_INDENT }
local CELL = { right = 0 }
local COL_LEFT = 10         -- where the first column starts
local cols                  -- made below, once `widest` can see the rows

local columns_from = nil    -- the folder whose own columns are in force

--
-- What the view shows, which is not always what the directory holds.
--
-- Three sources, in order of how much they cost: a query's answer if one
-- has been run, the directory filtered by a typed name, or the directory.
-- One function, so sorting, drawing, hit-testing and every operation see
-- the same list - the version where the drawing filtered and the hit test
-- did not is a file manager that deletes the wrong file.
--
local function visible()
  if found then return found end

  if not filter or filter == "" then return entries end

  local out = {}
  local want = filter:lower()

  for _, e in ipairs(entries) do
    if e.name:lower():find(want, 1, true) then out[#out + 1] = e end
  end

  return out
end

local function sorted()
  local out = {}

  for i, e in ipairs(visible()) do out[i] = e end

  table.sort(out, function(a, b)
    -- Directories stay together whatever the sort, because a directory is a
    -- place and a file is a thing, and interleaving them means reading the
    -- whole list to find where you can go next.
    local a_dir = (a.kind == "directory")
    local b_dir = (b.kind == "directory")

    if a_dir ~= b_dir then return a_dir end

    local x, y

    if sort_by == "size" then
      x, y = a.size, b.size
      if x == y then x, y = a.name, b.name end
    elseif sort_by == "kind" then
      x, y = a.kind_words or a.kind, b.kind_words or b.kind
      if x == y then x, y = a.name, b.name end
    elseif sort_by == "modified" then
      x = a.attrs and a.attrs.modified or 0
      y = b.attrs and b.attrs.modified or 0
      if x == y then x, y = a.name, b.name end
    elseif sort_by == "created" then
      x, y = a.made_at or 0, b.made_at or 0
      if x == y then x, y = a.name, b.name end
    else
      x, y = a.name, b.name
    end

    if reversed then return x > y end

    return x < y
  end)

  return out
end

--
-- The places on the left, the listing on the right.
--
-- **Home and Desktop, the places a person keeps, what they pinned and the
-- Trash; then the drives** - the drawing's groups, less its Recent, which
-- would be a row that leads nowhere: nothing here keeps a list of recent
-- files yet. The system's
-- mounts are one press away through the place button's menu, which starts
-- at `/`.
--
-- `/Kosmos/Libraries/sidebar.lua` still answers for the drives and is what the Open and
-- Save window draws; Tracker lists them itself because its sidebar is the
-- drawing's list and not a tree.
--
local side = sidebar.new()
local place_by_id = {}

--------------------------------------------------------------------------
-- **Shares over the network** (`docs/sharing.md` step N6,
-- `docs/sharing.html`): the Network group in the sidebar, a share's trail,
-- status line and Modified column, a server seen and not signed into, and
-- one gone away.
--
-- **All of it drawn from what smbfs has already said**, asked for on this
-- window's own clock (`net_frame`, below) - once a second while anything
-- of the network is in view, every five seconds otherwise - and never in a
-- paint or a press (`CLAUDE.md`, *nothing on the desktop waits on a
-- server*). A press on Try now or Disconnect says at once what it began,
-- and the clock sends it. smbfs answers every one of these at once from
-- its own records, so the clock never waits on a server either.
--
-- `on` is whether this machine has an SMB client at all - a namespace
-- without one answers `fs.share_status` from itself, with no message - and
-- the desktop, which is this program too, never asks.
--------------------------------------------------------------------------

local net = {
  on = (not backdrop) and fs.share_status ~= nil
       and fs.share_status() ~= nil,
  servers = {},             -- netshares.servers' answer, last heard
  status = {},              -- fs.share_status's, last heard
  key = nil,                -- what the sidebar was built from
  shares = {},              -- every share's path, to see a new one arrive
  asked_at = 0,
  awaiting = false,         -- this window opened Connect to Server
  pending = nil,            -- a press's action, for the clock to send
  away = nil,               -- the server of the folder shown, when away
  here = nil,               -- the server of the folder shown
  seen = nil,               -- a server not signed into, shown as a page
  rate = 0,                 -- bytes a second arriving, from `.device`
  read_bytes = nil, read_at = nil,
  paints = 0, asks = 0, told_at = 0,
}

local stale = false         -- the folder shown is as last heard

-- The Network group's rows: the group's name and Connect, each server and
-- its shares, and All of the network (`netshares.rows`).
local function network_items()
  if not net.on then return {} end

  return netshares.rows(net.servers)
end

local function place_items()
  local items, by = {}, {}

  local function add(name, path, icon, extra)
    local it = { id = path or ("#" .. name), name = name, path = path,
                 icon = icon }

    for k, v in pairs(extra or {}) do it[k] = v end

    items[#items + 1] = it
    by[it.id] = it
  end

  --
  -- **As the drawings order them** (`docs/rightclick.html`, `roadmap.md`
  -- 6w): Home and Desktop, the six places a person keeps, what they
  -- pinned, and the Trash last - the place things go out of.
  --
  add("Home", "/Home", "home")
  add("Desktop", "/Home/Desktop", "folder")

  local mine = {}

  for _, p in ipairs(placelib.STANDARD) do
    if fs.getattr(p.path) then mine[#mine + 1] = { p.name, p.path, p.icon } end
  end

  --
  -- The places a person made, the drawing's `MyPhotos on PHOTOS 2024`: a
  -- place whose drive is away stays, dim and going nowhere (`quiet`), which
  -- is `drives.html`'s "Unplug the drive and MyPhotos stays in Places,
  -- greyed out".
  --
  for _, p in ipairs(placelib.read(fs)) do
    local volumes = p.attrs.volume and side.volumes() or {}
    local path = placelib.resolve(p.attrs, volumes)

    mine[#mine + 1] = { p.name, path, "folder", { place = p,
                                                  quiet = (path == nil) } }
  end

  for _, m in ipairs(mine) do add(m[1], m[2], m[3], m[4]) end

  add("Trash", files.TRASH, "trash")

  local drives = side.volumes() or {}

  if #drives > 0 then items[#items + 1] = { gap = true, rule = true } end

  for _, v in ipairs(drives) do
    add(sidebar.volume_label(v), sidebar.volume_path(v), "drive")
  end

  --
  -- **The Network group, under the drives** (`docs/sharing.html`): its name
  -- with Connect..., the servers connected or remembered with their shares
  -- under them, and All of the network.
  --
  local network = network_items()

  if #network > 0 then items[#items + 1] = { gap = true, rule = true } end

  for _, it in ipairs(network) do
    items[#items + 1] = it
    by[it.id] = it
  end

  return items, by
end

local places = ui.sidebar{
  x = 0, y = L.head + 2, w = SIDE_W - 1, h = H - L.head - 2, pitch = 33,
  follow = { "left", "top", "bottom" },
  on_select = function(_, id)
    local it = place_by_id[id]

    if not it then return end

    -- A server not signed into is a page of what is known of it.
    if it.server and it.server.lock then
      show_seen(it.server)
    elseif it.path then
      visit(it.path)
    end
  end,

  -- The Network group's Connect...: the window that signs into a server.
  on_action = function(_, id)
    if id == "#network" then open_connect() end
  end,
}

--
-- **Where the sidebar is, and how far it has scrolled**, for the display
-- harness (`tools/run_tracker.py`), which turns the wheel over it in a
-- window too short for its rows: its place and height on the screen, how
-- far down its rows it is and of how much, and the middle of the Trash's
-- row - the last of the places - so the harness can see that the row came
-- into view and press it - and which row is chosen, which says the press
-- landed on the row under the pointer. Said when it scrolls, and when its
-- height changed (a resize, which also holds the scroll inside the new
-- height).
--
-- (Methods on `places` rather than locals: this chunk is at Lua's two
-- hundred.)
--
function places:tell()
  if backdrop then return end

  local vx, vy = self:in_window()
  local sx, sy = (win.origin_x or 0) + vx, (win.origin_y or 0) + vy
  local s, total = 0, -1
  local ty, th = self:row_of(files.TRASH)

  if self.scrolled then s, total = self:scrolled() end

  print(("tracker: sidebar at %d,%d, %dx%d, scrolled %d of %d, Trash at %d, chosen %s"):format(
        sx, sy, self.w, self.h, s, total, ty and (sy + ty + th // 2) or -1,
        tostring(self.selected)))
end

places.on_scroll = function(self) self:tell() end
places.plain_draw = places.draw

function places:draw(g)
  self:plain_draw(g)

  if self.told_h ~= self.h then
    self.told_h = self.h
    self:tell()
  end
end

-- The chosen row is the place you are in, when you are in one - and a
-- server's row for the server itself, whose id is not its path.
local function mark_place(path)
  if place_by_id[path] then
    places.selected = path
    return
  end

  places.selected = nil

  for id, it in pairs(place_by_id) do
    if it.server and it.path == path and not it.indent then places.selected = id end
  end
end

--
-- **Places and Drives read again**: after a place is made or removed, and on
-- Refresh. Only those two groups, so a folder somebody opened in System is
-- still open afterwards.
--
local function refresh_places()
  side.refresh()
  places.items, place_by_id = place_items()
  mark_place(where)
end

--
-- **A drive or a folder dropped on the sidebar becomes a place**, once it
-- has a name. Anywhere on the sidebar rather than only on the Places
-- heading: the trail taught that the pixels between targets should not be
-- dead, and there is nothing else a drop here could mean.
--
-- The name is asked in the same box Rename uses, offered as the folder's
-- own and there to be typed over.
--
function places:drop(kind, payload, _, _)
  if kind ~= "files" then return false end

  local first = tostring(payload or ""):match("[^\n]+")

  if not first then return true end

  if tostring(payload):find("\n.") then
    ui.dropped(win, false, 0, "one place at a time")
    status.text = "one place at a time"
    return true
  end

  local attrs, why = placelib.from_path(first, side.volumes(true))

  if not attrs then
    ui.dropped(win, false, 0, why)
    status.text = why
    return true
  end

  place_pending = attrs
  rename_of = nil
  rename_field.text = placelib.suggest(first)
  rename_field.caret = #rename_field.text + 1
  rename_field.hidden = false
  win:focus_on(rename_field)

  ui.dropped(win, true, 0, nil)
  status.text = "a name for this place, then Enter"
  return true
end

--
-- **A right click on the sidebar opens a menu** (`roadmap.md` 6za): Open and
-- Info on Home, Desktop and the folders every home has; Empty Trash on the
-- Trash; Unpin on a place a person made, which used to be taken out of
-- Places at once by the click itself; Pin on a drive. `place_menu` is with
-- the other menus, below the actions it names.
--
function places:on_context(x, y)
  local it = self:item_at(y)

  if not it then return true end

  place_menu(it, win.origin_x + self.x + x, win.origin_y + self.y + y)
  return true
end

local rows = ui.view{ x = SIDE_W, y = CONTENT_Y, w = W - SIDE_W,
                      h = H - CONTENT_Y - FOOT_H,
                      follow = { "left", "right", "top", "bottom" } }

--
-- **The columns, made** now that `rows` can be measured: `widest` is what
-- a double-click on an edge fits a column to - its widest entry among the
-- rows shown, or its title.
--
cols = ui.columns{
  columns = {
    { key = "name",     title = "Name",     w = 330, always = true },
    { key = "size",     title = "Size",     w = 80,  align = "right" },
    { key = "kind",     title = "Kind",     w = 110 },
    { key = "modified", title = "Modified", w = 150 },
    { key = "created",  title = "Created",  w = 150 },
  },
  widest = function(col)
    local most = gfx.measure(col.title) + 17     -- and the sort's arrow

    for _, e in ipairs(rows.shown or {}) do
      local text

      if col.key == "name" then
        text = files.label(e)
      elseif col.key == "size" then
        text = (e.kind == "directory") and "" or files.size(e.size)
      elseif col.key == "kind" then
        text = e.kind_words or types.describe(e.name, e.attrs)
      elseif col.key == "modified" then
        text = e.when or "\u{2013}"
      else
        text = e.made or "\u{2013}"
      end

      most = math.max(most, gfx.measure(text) + (col.key == "name" and NAME_INDENT or 0))
    end

    return most
  end,
  on_change = function(c) columns_save(c) end,
}

--
-- **Where the widths are kept**: the same for every folder, in Tracker's
-- settings (the default and the drawing's recommendation) - or, for a
-- folder that keeps its own, as an attribute on the folder, beside its
-- icons' places, so it travels with it.
--
local COLUMNS_START = cols:text()

function columns_save(c)
  local line = c:text()

  if columns_from and columns_from == where then
    local ok, why = fs.setattr(where, { columns = line })

    if not ok then status.text = "Could not keep this folder's columns: " .. tostring(why) end
  else
    local kept = prefs.read("tracker") or {}

    kept.columns = line
    prefs.write("tracker", kept)
  end

  print("tracker: columns " .. line)
end

function columns_for(path)
  local own = (fs.getattr(path) or {}).columns

  if type(own) == "string" and own ~= "" then
    columns_from = path
    cols:set_text(own)
  else
    columns_from = nil
    cols:set_text((prefs.read("tracker") or {}).columns or COLUMNS_START)
  end

  if not backdrop then
    print(("tracker: columns for %s%s: %s"):format(path, columns_from and " (its own)" or "", cols:text()))
  end
end

-- The headings' menu: the kit's, and where the widths are kept.
local function columns_menu(sx, sy)
  local own = columns_from == where

  win:open_menu(sx, sy, cols:menu({
    { text = "Use for All Folders", mark = not own, on_choose = function()
        if own then
          fs.setattr(where, { columns = "" })
          columns_from = nil
          columns_save(cols)
        end
      end },
    { text = "Only This Folder", mark = own, on_choose = function()
        if not own then
          columns_from = where
          columns_save(cols)
        end
      end },
  }))
  print("tracker: the headings' menu")
end


--
-- The pane's ground to the window's bottom, under the foot line as well,
-- so the files and what is said about them are one white page.
--
local pane_ground = ui.view{ x = SIDE_W, y = CONTENT_Y, w = W - SIDE_W,
                             h = H - CONTENT_Y,
                             follow = { "left", "right", "top", "bottom" } }

function pane_ground:draw(g)
  g:fill(0, 0, self.w, self.h, theme.sunken)
end

rows.focusable = true

--
-- **Gone away** (`docs/sharing.html`'s fourth state): a band across the top
-- of the files, in the amber of something wrong and not over - the warning
-- triangle, "MACPEER is not answering - retrying", since when and when the
-- next try is, and Try now and Disconnect. The folder under it stays as it
-- was last listed, greyed. Nothing spins: the words change when smbfs's
-- answer does, on this window's clock.
--
local BANNER_H = 64

local banner = ui.view{ x = SIDE_W, y = CONTENT_Y, w = W - SIDE_W, h = BANNER_H,
                        hidden = true, follow = { "left", "right", "top" } }

local try_now = ui.button{ text = "Try Now" }
local let_go = ui.button{ text = "Disconnect" }

banner.title, banner.words = "", ""

function banner:draw(g)
  local warn, ground = ui.warning_colours()
  local x, y, w, h = 12, 8, self.w - 24, self.h - 12

  g:fill(0, 0, self.w, self.h, theme.sunken)
  g:fill_round(x, y, w, h, ground, 12)
  g:frame_round(x, y, w, h, theme.mix(ground, warn, 350), 12)
  g:line_icon(x + 14, y + (h - 15) // 2, "warning", warn)

  local room = try_now.x - x - 44 - 12

  g:text(x + 40, y + 8, ui.fitted(self.title, room, "label"), warn, ground, "label")
  g:text(x + 40, y + 8 + gfx.height("label") + 2, ui.fitted(self.words, room),
         theme.text_dim, ground)
end

-- The two buttons at the band's right, against its edge whatever its width.
local function banner_layout()
  let_go.x = banner.w - 12 - 14 - let_go.w
  try_now.x = let_go.x - 8 - try_now.w
  try_now.y = (banner.h + 4 - try_now.h) // 2
  let_go.y = try_now.y
end

banner:add(try_now)
banner:add(let_go)

local banner_resize = banner.resize

function banner:resize(w, h)
  banner_resize(self, w, h)
  banner_layout()
end

banner_layout()

-- The files start under the band while it is there.
local function pane_top()
  local top = CONTENT_Y + (banner.hidden and 0 or BANNER_H)
  local bottom = pane_ground.y + pane_ground.h - FOOT_H

  rows.y = top
  rows.h = math.max(0, bottom - top)

  if rows._insets then rows._insets.top = top end
end

--
-- **Try now and Disconnect**: said at once - the band reads "trying again
-- now" from the press - and sent by the clock (`net_frame`).
--
try_now.on_click = function()
  if not net.away then return end

  net.pending = { op = "retry", address = net.away.address }
  net.away.trying = true
  banner.title = netshares.away_words(net.away, nil)
  status.text = "trying " .. (net.away.name ~= "" and net.away.name or net.away.address)
                .. " now"
  win.poll_wait_ticks = 1
  win.dirty = true
end

let_go.on_click = function()
  local s = net.away or net.here

  if not s then return end

  net.pending = { op = "disconnect", address = s.address }
  status.text = "Disconnecting from " .. ((s.name ~= "" and s.name) or s.address) .. "\u{2026}"
  win.poll_wait_ticks = 1
  win.dirty = true
end

--
-- **"over the network"**, with the globe, at the header's right while a
-- folder under `/Network` is shown (`docs/sharing.html`): the second of the
-- three things that say a folder is somewhere else, beside the globe on
-- the place button and the status line.
--
local OVER = "over the network"

local over = ui.view{ w = 15 + 6 + gfx.measure(OVER) + 8, h = 24, hidden = true }

function over:draw(g)
  g:line_icon(0, (self.h - 15) // 2, "globe", theme.accent)
  g:text(21, (self.h - gfx.height()) // 2, OVER, theme.text_dim)
end

--
-- **A server seen and not signed into** (`docs/sharing.html`'s third
-- state): one remembered from Connect to Server, or one that refused, as
-- a card of what is known of it - asking it nothing - with Sign in... and
-- Forget - or one heard of on the network (`docs/sharing.md` N11d), with
-- what it calls itself and Sign in, and no Forget, since it would only be
-- heard of again.
--
local seen_card = ui.view{ x = SIDE_W, y = CONTENT_Y, w = W - SIDE_W,
                           h = H - CONTENT_Y - FOOT_H, hidden = true,
                           follow = { "left", "right", "top", "bottom" } }
local sign_in = ui.button{ text = "Sign In\u{2026}", go = true }
local forget = ui.button{ text = "Forget" }

seen_card:add(sign_in)
seen_card:add(forget)

local CARD_W, CARD_H = 420, 300

local function seen_facts(s)
  local host, port = tostring(s.address):match("^(.-):(%d+)$")
  local out = {
    { "Address", (host and port ~= "445") and s.address or host or s.address },
  }

  if s.discovered and s.discovered.host then
    table.insert(out, 1, { "Name", s.discovered.host })
  end

  if s.rec and s.rec.why and s.rec.why ~= "" then
    out[#out + 1] = { "Error", s.rec.why }
  end

  return out
end

function seen_card:draw(g)
  local s = net.seen

  g:fill(0, 0, self.w, self.h, theme.sunken)

  if not s then return end

  -- As tall as what it says: the facts, and the buttons under them.
  local card_h = math.max(CARD_H, 108 + #seen_facts(s) * 28 + 8 + 16 + sign_in.h + 20)
  local cx = (self.w - CARD_W) // 2
  local cy = math.max(16, (self.h - card_h) // 2)

  g:fill_round(cx, cy, CARD_W, card_h, theme.raised, 18)
  g:line_icon(cx + (CARD_W - 30) // 2, cy + 20, "server", theme.text_dim, 30)

  local title = s.name or s.address

  g:text(cx + (CARD_W - gfx.measure(title, "heading")) // 2, cy + 58, title,
         theme.text, theme.raised, "heading")

  local sub = s.screen_only and "Screen sharing only"
              or s.remembered and "Remembered \u{b7} not signed in"
              or s.discovered and "Seen on the network \u{b7} not signed in"
              or "Not signed in"

  g:text(cx + (CARD_W - gfx.measure(sub)) // 2, cy + 58 + gfx.height("heading") + 2,
         sub, theme.text_dim, theme.raised)

  local fy = cy + 108
  local facts = seen_facts(s)
  local fh = #facts * 28 + 8
  local ground = theme.mix(theme.raised, theme.sunken, 500)

  g:fill_round(cx + 20, fy, CARD_W - 40, fh, ground, 12)

  for i, f in ipairs(facts) do
    local ry = fy + 4 + (i - 1) * 28

    if i > 1 then g:fill(cx + 32, ry, CARD_W - 64, 1, theme.line_soft) end

    g:text(cx + 34, ry + (28 - gfx.height()) // 2, f[1], theme.text_dim, ground)

    local v = ui.fitted(f[2], CARD_W - 40 - 140)

    g:text(cx + CARD_W - 34 - gfx.measure(v), ry + (28 - gfx.height()) // 2, v,
           theme.text, ground)
  end

  local by = fy + fh + 16

  sign_in.y, forget.y = by, by
  forget.hidden = s.discovered ~= nil
  sign_in.hidden = s.screen_only == true

  if forget.hidden then
    sign_in.x = cx + (CARD_W - sign_in.w) // 2
  else
    sign_in.x = cx + (CARD_W - sign_in.w - 10 - forget.w) // 2
  end

  forget.x = sign_in.x + sign_in.w + 10
end

--
-- **All of the network, as computers** (`docs/network.html`, agreed 14
-- October 2026 - Diego: "Every machine", "Cards", "All"): every machine
-- that offers files or its screen, a card each - its name, what kind of
-- machine, what it offers, signed in or not - those the network announces
-- first and those reached by an address after. A double-click opens its
-- shares, or its sign-in card; a machine that offers only its screen is
-- Remote Screen's to open. Drawn from `net.servers`, what the clock last
-- heard, and asks nothing.
--
local machines = ui.view{ x = SIDE_W, y = CONTENT_Y, w = W - SIDE_W,
                          h = H - CONTENT_Y - FOOT_H, hidden = true,
                          follow = { "left", "right", "top", "bottom" } }

machines.CARD_W, machines.CARD_H, machines.GAP = 200, 150, 14
machines.places = {}            -- each card drawn: { x, y, s }
machines.chosen = nil           -- the address of the card chosen
machines.said = nil
machines.last = nil             -- the last press: { address, at }

local connect_button = ui.button{ text = "Connect to Server\u{2026}", hidden = true,
                                  on_click = function() open_connect() end }

machines:add(connect_button)

function machines.groups()
  local net_here, by_address = {}, {}

  for _, s in ipairs(net.servers) do
    local c = netshares.card(s)

    c.s = s
    if c.group == "network" then net_here[#net_here + 1] = c else by_address[#by_address + 1] = c end
  end

  return net_here, by_address
end

function machines:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)

  local here, by_address = machines.groups()
  local MCARD_W, MCARD_H, MGAP = machines.CARD_W, machines.CARD_H, machines.GAP
  local cols = math.max(1, (self.w - 2 * 24 + MGAP) // (MCARD_W + MGAP))
  local y = 20

  self.places = {}

  local function group(title, list)
    if #list == 0 then return end

    g:text(24, y, title, theme.text, nil, "label")
    y = y + gfx.height("label") + 12

    for i, c in ipairs(list) do
      local col, row = (i - 1) % cols, (i - 1) // cols
      local cx, cy = 24 + col * (MCARD_W + MGAP), y + row * (MCARD_H + MGAP)
      local chosen = machines.chosen == c.s.address

      g:fill_round(cx, cy, MCARD_W, MCARD_H, chosen and theme.raised or theme.window, 10)
      g:frame_round(cx, cy, MCARD_W, MCARD_H, chosen and theme.accent or theme.line_soft, 10)
      g:line_icon(cx + (MCARD_W - 30) // 2, cy + 16,
                  c.kind == "Server" and "server" or "display",
                  c.signed_in and theme.accent or theme.text_dim, 30)

      local title = ui.fitted(c.title, MCARD_W - 20)

      g:text(cx + (MCARD_W - gfx.measure(title)) // 2, cy + 60, title, theme.text)

      local what = ui.fitted(c.what, MCARD_W - 20)

      g:text(cx + (MCARD_W - gfx.measure(what)) // 2, cy + 60 + gfx.height() + 4, what,
             theme.text_dim)

      local st = ui.fitted(c.state, MCARD_W - 40)
      local sw = gfx.measure(st) + 13
      local sx = cx + (MCARD_W - sw) // 2
      local sy = cy + MCARD_H - 30

      g:fill_round(sx, sy + (gfx.height() - 7) // 2, 7, 7,
                   c.signed_in and theme.good or theme.line, 3)
      g:text(sx + 13, sy, st, theme.text_dim)

      self.places[#self.places + 1] = { x = cx, y = cy, s = c.s, card = c }
    end

    y = y + ((#list + cols - 1) // cols) * (MCARD_H + MGAP) + 18
  end

  group("Nearby", here)
  group("Added by Address", by_address)

  connect_button.hidden = #here + #by_address > 0

  if not connect_button.hidden then
    local a = "No computers found"

    g:text((self.w - gfx.measure(a, "label")) // 2, self.h // 2 - 20, a, theme.text, nil, "label")
    connect_button.x = (self.w - connect_button.w) // 2
    connect_button.y = self.h // 2 + 6
  end

  -- What it shows, said once a change - for whoever reads the log, and the
  -- harness that presses a card.
  local words = {}

  for _, p in ipairs(self.places) do
    words[#words + 1] = ("%s (%s; %s) at %d,%d"):format(p.card.title, p.card.what, p.card.state,
                                                       self.x + p.x + machines.CARD_W // 2,
                                                       self.y + p.y + machines.CARD_H // 2)
  end

  local said = table.concat(words, "; ")

  if said ~= self.said then
    self.said = said
    print(("tracker: network view, %d computer%s: %s"):format(#self.places,
          #self.places == 1 and "" or "s", said))
  end
end

-- A computer opened: its shares when signed in, its sign-in card when not;
-- one that offers only its screen is said to be Remote Screen's.
function machines.open(s)
  print("tracker: network view, opened " .. tostring(s.name or s.address))

  if s.path then
    visit(s.path)
  elseif s.screen_only then
    status.text = (s.name or s.address) .. " offers its screen \u{b7} Remote Screen will open it"
    win.dirty = true
  else
    show_seen(s)
  end
end

function machines:mouse(action, x, y)
  if action ~= "press" then return true end

  for _, p in ipairs(self.places) do
    if x >= p.x and x < p.x + machines.CARD_W and y >= p.y and y < p.y + machines.CARD_H then
      local now = sys.ticks()
      local again = self.last and self.last.address == p.s.address
                    and now - self.last.at <= ui.double_click_ticks()

      self.chosen = p.s.address
      self.last = { address = p.s.address, at = now }
      win.dirty = true

      if again then
        self.last = nil
        machines.open(p.s)
      end

      return true
    end
  end

  self.chosen = nil
  win.dirty = true
  return true
end

-- Published by name (`window:controls`): each computer shown a button,
-- `computer/<name>`, pressed as the double-click opens it.
win:publish_controls(function()
  local out = {}

  if machines.hidden then return out end

  for _, p in ipairs(machines.places) do
    out[#out + 1] = { kind = "computer", label = p.card.title,
                      press = function() machines.open(p.s) end }
  end

  return out
end)

sign_in.on_click = function()
  local s = net.seen

  if not s then return end

  local r = s.remembered or {}

  open_connect(netshares.url(s.address, r.share))
end

-- Forget: out of the remembered ones, said at once, written by the clock.
forget.on_click = function()
  local s = net.seen

  if not s then return end

  net.pending = { op = "forget", address = s.address, was_asked = s.rec ~= nil }
  status.text = (s.name or s.address) .. " is forgotten"
  win.poll_wait_ticks = 1
  win.dirty = true
end

--
-- **The wheel** (`roadmap.md` 5zv): a row of icons a notch, or three rows
-- of the list, the way the kit's list turns; `draw` keeps it inside what
-- there is, and the selection is left where it is. The desktop, which is
-- this view and has nothing to scroll, lets it pass.
--
function rows:wheel(n)
  if backdrop then return false end

  scroll = scroll - n * ((mode == "icons") and 1 or ui.WHEEL_ROWS)
  if scroll < 1 then scroll = 1 end
  followed = selected

  return true
end

--
-- How many columns of icons fit, and where one goes.
--
-- Worked out in one place because the drawing and the hit test both need it
-- and disagreeing about it is the bug where you click one icon and open
-- another - the same reason `boxes_x` exists in the window manager.
--
--
-- The cell the icons in force want - `iconsize.cell`, which is where that
-- arithmetic lives and where it is tested.
--
-- Held in two locals rather than asked for at each call site, because the
-- drawing, the hit test, the free-cell layout and a drop all read them and
-- four copies of one sum is four chances for one to be off.
--
local CELL_W, CELL_H = 0, 0

function resize_cells()
  CELL_W, CELL_H = iconsize.cell(icons:size(), GH)
end

resize_cells()

local function cell_of(self, i)
  local across = math.max(1, (self.w - 4) // CELL_W)
  local col = (i - 1) % across
  local row = (i - 1) // across

  return 2 + col * CELL_W, 2 + row * CELL_H, across
end

--
-- Where row `n` is on screen, or nil if it is not.
--
-- One function for both layouts, and it exists so the rubber band and the
-- drawing agree about where a thing is. Working it out twice is how a file
-- ends up highlighted in one place and hit in another.
--
local function box_of(self, n)
  local first = self.first or 1
  local i = n - first

  if i < 0 or i >= (self.per or 0) then return nil end

  if mode == "icons" then
    if backdrop then
      local r = self.rects and self.rects[n]

      if not r then return nil end

      return r.x, r.y, CELL_W - 4, CELL_H - 2
    end

    local x, y = cell_of(self, i + 1)

    return x, y, CELL_W - 4, CELL_H - 2
  end

  local w = self.w - 2 - (self.bar and ui.SCROLL_W + 2 or 0)

  return 1, (self.top_row or 0) + i * LROW, w, LROW
end

--
-- Which row is at a point, or nil for none.
--
-- The same reason `box_of` exists: a press, a drop and the drawing all have
-- to agree about where a thing is, and three copies of this arithmetic is
-- three chances for one of them to be off by a row.
--
local function at_point(self, x, y)
  if mode == "icons" then
    -- On the desktop an icon is wherever it was put, so the point is tested
    -- against each one, the last drawn first because that one is on top.
    if backdrop then
      local rects = self.rects or {}

      for n = #rects, 1, -1 do
        local r = rects[n]

        if x >= r.x and x < r.x + CELL_W - 4
           and y >= r.y and y < r.y + CELL_H - 2 then
          return n
        end
      end

      return nil
    end

    local across = math.max(1, (self.w - 4) // CELL_W)
    local col = (x - 2) // CELL_W
    local row = (y - 2) // CELL_H

    if col < 0 or col >= across or row < 0 then return nil end

    return (self.first or 1) + row * across + col
  end

  if y < (self.top_row or 0) then return nil end

  return (self.first or 1) + (y - self.top_row) // LROW
end

local function draw_icons(self, g, list)
  if backdrop then
    --
    -- The desktop has no grid and no scrolling: an icon is where it was
    -- dragged, from its `desktop_x` and `desktop_y`, and one never dragged
    -- takes the next free cell - `iconlayout.place` says which.
    --
    local items = {}

    for i, e in ipairs(list) do
      local a = e.attrs or {}

      items[i] = { x = a.desktop_x, y = a.desktop_y }
    end

    self.rects = layout.place(items, CELL_W, CELL_H, self.w, self.h, 2)

    -- Where the Trash and the Drive landed, once a size, for the suites.
    local said = {}

    for i, e in ipairs(list) do
      if (e.name == "Trash" or e.name == "Drive") and self.rects[i] then
        said[#said + 1] = ("%s at %d,%d"):format(e.name, self.rects[i].x, self.rects[i].y)
      end
    end

    said = table.concat(said, ", ")

    if said ~= self.said_places then
      self.said_places = said
      print(("tracker: the desktop %dx%d, %s"):format(self.w, self.h, said))
    end
    self.per, self.first, self.bar = #list, 1, nil
  else
    local per_row = math.max(1, (self.w - 4) // CELL_W)
    local rows_fit = math.max(1, self.h // CELL_H)
    local total = math.ceil(#list / per_row)

    if scroll > total - rows_fit + 1 then scroll = total - rows_fit + 1 end
    if scroll < 1 then scroll = 1 end

    self.per = rows_fit * per_row
    self.first = (scroll - 1) * per_row + 1
    self.bar = ui.scrollbar(g, self.w, self.h, total * per_row,
                            rows_fit * per_row, self.first)
  end

  for i = 0, self.per - 1 do
    local n = self.first + i
    local e = list[n]

    if not e then break end

    local x, y

    if backdrop then
      x, y = self.rects[n].x, self.rects[n].y
    else
      x, y = cell_of(self, i + 1)
    end
    local on = marked[e.name] or false

    if on then g:fill(x, y, CELL_W - 4, CELL_H - 2, theme.accent) end

    --
    -- The label's background - and on the desktop there is none.
    --
    -- `g:text` fills behind the glyphs rather than drawing them onto what is
    -- already there, so in a window this has to be the actual colour
    -- underneath or every name sits in a rectangle of the wrong grey. On the
    -- desktop what is underneath is somebody's picture, so the name is drawn
    -- with no box at all and a shadow under it instead, which is what reads
    -- on a dark photograph and on a light one.
    --
    local plain = backdrop and not on
    local bg = on and theme.accent or (not backdrop and theme.sunken or nil)

    local ink = on and theme.text_on
                or (backdrop and theme.desktop_text or theme.text)

    local px = icons:size()

    files.icon(g, x + (CELL_W - 4 - px) // 2, y + 2, e, path_of(e), px)

    -- Two lines of the cell's width, measured in the face's own pixels
    -- rather than counted in its widest glyph (`iconlayout.lua`).
    local first, second = layout.label(files.label(e), CELL_W - 8,
                                       gfx.measure)

    local function label(text, ly)
      local lx = x + (CELL_W - 4 - gfx.measure(text)) // 2

      -- The shadow first, a pixel down and across, then the name over it.
      if plain then g:text(lx + 1, ly + 1, text, 0xff000000) end

      g:text(lx, ly, text, ink, bg)
    end

    label(first, y + px + 6)

    if second then label(second, y + px + 6 + GH) end
  end
end

function rows:draw(g)
  --
  -- On the desktop this view *is* the desktop, and it draws nothing behind
  -- the icons: cleared to transparent so that whatever the compositor paints
  -- under it shows through, and no frame, because a one-pixel line around
  -- the edge of the screen is a line around the edge of the screen.
  --
  -- It filled with the desktop colour before. That is the same colour the
  -- compositor paints when nobody has chosen a picture, so it looked right
  -- and a wallpaper was never visible - see `compose_rect` in `wm.lua` for
  -- the half of that which is not about colour.
  --
  g:fill(0, 0, self.w, self.h, backdrop and 0x00000000 or theme.sunken)

  net.paints = net.paints + 1

  local shown = sorted()
  self.shown = shown

  --
  -- The rectangle being dragged, drawn last of all - see the end of this
  -- function - so it sits over the rows it is selecting.
  --
  local function draw_band()
    if not band then return end

    local x0 = math.min(band.x0, band.x1)
    local y0 = math.min(band.y0, band.y1)
    local x1 = math.max(band.x0, band.x1)
    local y1 = math.max(band.y0, band.y1)

    -- An outline and not a wash: a filled rectangle over the names would
    -- hide what is being selected, which is the one thing it is for. Four
    -- fills, which is four C spans.
    g:frame(x0, y0, math.max(1, x1 - x0), math.max(1, y1 - y0), theme.ring)
  end

  if mode == "icons" then
    -- No heading: there are no columns to sort by when there are no
    -- columns. The View menu still sorts, and the order shows.
    self.top_row = 0
    draw_icons(self, g, shown)
    draw_band()
    return
  end

  --
  -- The heading, which is also what you click to sort: a row of the list's
  -- height with the columns' names dim in it and a hairline under it, on
  -- the list's own ground in a flat look and the raised face in the others.
  --
  local flat = theme.flat
  local ground = flat and theme.sunken or theme.raised
  local wy = (LROW - gfx.height()) // 2

  g:fill(1, 1, self.w - 2, LROW - 1, ground)
  g:fill(1, LROW, self.w - 2, 1, theme.line_soft)

  local top = LROW + 1
  local right = self.w - 2 - ui.SCROLL_W - 2

  cols:headings(g, COL_LEFT, 0, LROW, right, ground, sort_by, reversed)

  local per = math.max(1, (self.h - top - 2) // LROW)

  self.per_page = per
  self.top_row  = top

  -- Where the first row's middle is on the screen, and how far apart they
  -- are, said once a folder: what `tools/run_tracker.py` clicks.
  if not backdrop and self.said_rows ~= where then
    local vx, vy = self:in_window()

    self.said_rows = where
    print(("tracker: rows of %s at %d,%d, %d apart"):format(where,
          (win.origin_x or 0) + vx + 60, (win.origin_y or 0) + vy + top + LROW // 2, LROW))

    -- And each heading's right edge, where a drag begins.
    local edges = {}

    for _, c in ipairs(cols:shown(COL_LEFT)) do
      edges[#edges + 1] = ("%s@%d"):format(c.key, (win.origin_x or 0) + vx + c.x + c.w - 4)
    end

    print(("tracker: headings at %d: %s"):format((win.origin_y or 0) + vy + LROW // 2,
                                                 table.concat(edges, " ")))
  end

  local list = shown

  --
  -- The scroll position is remembered rather than worked out from the
  -- selection every time.
  --
  -- It used to be `selected - per + 1`, which means the list can only be
  -- moved by moving the selection - and a scrollbar moves the list without
  -- touching it. So: keep `scroll`, and only push it far enough that the
  -- selection stays visible.
  --
  -- Follow the cursor when it *moves*, not on every pass: unconditionally
  -- the scrollbar is useless in one direction, because the next repaint
  -- drags the view back to wherever the cursor is. Same bug `ui.list` and
  -- `procs` had.
  if selected > 0 and selected ~= followed then
    if selected < scroll then scroll = selected end
    if selected > scroll + per - 1 then scroll = selected - per + 1 end

    followed = selected
  end

  if scroll > #list - per + 1 then scroll = #list - per + 1 end
  if scroll < 1 then scroll = 1 end

  local first = scroll
  self.first = first
  self.per = per

  -- The bar covers the rows and the heading alike, so it starts below the
  -- heading rather than at the top of the well.
  self.bar = ui.scrollbar(g, self.w, self.h, #list, per, first)

  for i = 0, per - 1 do
    local n = first + i
    local e = list[n]

    if not e then break end

    local ry = top + i * LROW
    local y  = ry + wy
    local on = marked[e.name] or false

    -- Chosen: a pale band with the words as they were in a flat look (the
    -- drawing's `.row.on`), the accent with white words in the others.
    local bg = on and (flat and theme.line_soft or theme.accent)
               or theme.sunken
    local fg = (on and not flat) and theme.text_on or theme.text

    -- A folder as last heard, its server away: greyed under the band.
    if stale and not on then fg = theme.text_dim end

    local wide = self.w - 2 - (self.bar and ui.SCROLL_W + 2 or 0)

    if on then
      g:fill(1, ry, wide, LROW, bg)
    elseif flat and n % 2 == 0 then
      -- Every other row a shade off the page, as the drawing's list is.
      bg = theme.mix(theme.sunken, theme.window, 300)
      g:fill(1, ry, wide, LROW, bg)
    end

    --
    -- **Its icon, at 16**, the one the icon view draws larger (`files.icon`):
    -- a folder's, a document's by its kind, a launcher's own. It was a
    -- small block, the accent's for a folder and grey for anything else -
    -- the first drawing's mark - until Diego, 7 October: "why does the
    -- tracker wont show folder icons in list view? it just shows a blue
    -- square beside folders", "we do have small icon set right?".
    --
    NAME_CELL.right, CELL.right = wide, wide

    local name_x = cols:cell(g, "name", y, files.label(e), fg, bg, NAME_CELL)

    if name_x then files.icon(g, name_x, ry + (LROW - 16) // 2, e, path_of(e), 16) end

    cols:cell(g, "size", y, (e.kind == "directory") and "" or files.size(e.size), fg, bg, CELL)
    --
    -- The attributes go with the name, or the Kind column can only ever
    -- read an extension.
    --
    -- `kind_of` takes them and prefers them - it always has - and this call
    -- left them out, so a launcher read as `file` and every typed attribute
    -- the disk grows would have been invisible here. Launchers were the
    -- first thing to notice: thirty-eight of them in the Deskbar's folder,
    -- all saying "file", all 0 B, with nothing on screen to say what they
    -- were.
    --
    cols:cell(g, "kind", y, e.kind_words or types.describe(e.name, e.attrs), fg, bg, CELL)
    cols:cell(g, "modified", y, e.when or "\u{2013}", fg, bg, CELL)
    cols:cell(g, "created", y, e.made or "\u{2013}",
              (e.made_guessed and not on) and theme.text_dim or fg, bg, CELL)
  end

  -- An edge being dragged: its guide down the list, and its width.
  cols:guide(g, 1, self.h - 1)

  draw_band()
end

--
-- A launcher opened: what its attributes say to start, started.
--
-- The window manager is asked exactly as the Deskbar asks it, so a launcher
-- starts nothing the Deskbar could not, and the window manager's check on
-- the program's name is the only check there is. Read when it is opened
-- rather than when it was listed, so a launcher changed with `attr` does
-- the new thing without a refresh.
--
local function start_launcher(path, name)
  local a = fs.getattr(path) or {}
  local program = tostring(a.program or "")

  if program == "" then
    status.text = name .. ": a launcher that names no program"
    return
  end

  local args = tostring(a.args or "")

  local ok, why = fs.send("/Running/wm", { type = "launch", program = program,
                                       args = args })

  status.text = ok and ("started " .. program)
                or ("could not start " .. program .. ": " .. tostring(why))
end

local function open_selected()
  local e = rows.shown and rows.shown[selected]

  if not e then return end

  if e.kind == "launcher" then
    start_launcher(path_of(e), e.name)
  elseif e.kind == "directory" and backdrop then
    -- The desktop does not wander off into a folder, because it is the
    -- desktop. A folder opened from it opens in a Tracker window of its
    -- own, which is what BeOS did and what a person reaching for one means.
    local ok, why = fs.send("/Running/wm", { type = "launch", program = "tracker",
                                         args = files.quote(path_of(e)) })

    status.text = ok and ("opened " .. e.name)
                  or ("could not open it: " .. tostring(why))
  elseif e.kind == "directory" then
    visit(path_of(e))
  elseif types.kind_of(path_of(e), e.attrs) == "zip" then
    -- A zip opens by being extracted, here (`roadmap.md` 6v, answer 1).
    extract_zip(path_of(e))
  else
    -- How it opens is `/Kosmos/Libraries/filetypes.lua`'s answer, not Tracker's.
    -- Tracker does not need to know what an editor is - only that opening
    -- a file is somebody else's job and that something knows whose. A Lua
    -- file is a program and runs, which needs its opening comment to say
    -- whether it is an application; nothing else is read.
    --
    -- **With its attributes**, which say what it is when its name does not:
    -- a browser's favorite is an empty file with no extension and
    -- `type = "favorite"`. They were left out, so a file's type decided its
    -- Kind column and Open with and never what opening it did - and a
    -- favorite was "nothing claims" it (`roadmap.md` 6zz d3).
    --
    local full = path_of(e)
    local source = types.kind_of(full, e.attrs) == "lua" and fs.read(full) or nil
    local how = types.how_to_open(full, e.attrs,
                                  type(source) == "string" and source or nil)

    if not how then
      status.text = "No app opens ."
                    .. tostring(types.kind_of(full, e.attrs) or "?") .. " files"
      return
    end

    local ok, why = fs.send("/Running/wm", { type = "launch",
                                         program = how.program,
                                         args = how.args })

    if not ok then
      status.text = "could not open it: " .. tostring(why)
    elseif how.program == full then
      status.text = "started " .. e.name
    elseif how.program == "terminal" then
      status.text = "running " .. e.name .. " in a Terminal"
    else
      status.text = "opened " .. e.name .. " in " .. how.program
    end
  end
end

--
-- **A right click offers what applies to what it was pressed on**
-- (`roadmap.md` 6za, `docs/rightclick.html`): a folder, a file, a Lua file,
-- a launcher, several things, the Trash, or the window itself. It used to
-- do one thing where it did anything - the launcher editor on a launcher,
-- the icon sizes on the empty space - and on a folder it said "roms is not
-- a launcher".
--
-- **What was pressed on becomes the selection** first, unless it is one of
-- several already selected: the menu then acts on all of them, and says how
-- many. `dispatch_context` in `ui.lua` hit-tests to this view and hands
-- local coordinates, so `at_point` is the same function a left press uses.
--
function rows:on_context(x, y)
  -- The headings: which columns, and where their widths are kept.
  if mode ~= "icons" and y < (self.top_row or 0) then
    columns_menu(win.origin_x + self.x + x, win.origin_y + self.y + y)
    return true
  end

  local n = at_point(self, x, y)
  local e = n and self.shown and self.shown[n]

  if e and not marked[e.name] then mark_only(n, self.shown) end

  context_menu(e, win.origin_x + self.x + x, win.origin_y + self.y + y)
  return true
end

function rows:mouse(action, x, y)
  --
  -- **An edge of the headings, held** (`ui.columns`): it follows the
  -- pointer, and is kept where it is let go.
  --
  if cols.drag then
    if action == "move" then
      cols:move(x)
      return true
    end

    if action == "release" then
      local c = cols.drag.col

      cols:release()
      print(("tracker: column %s now %d"):format(c.key, c.w))
      return true
    end
  end

  --
  -- The bar first, and it takes moves and releases as well as presses -
  -- everything else in this view only cares about a press, which is why the
  -- early return below has to come after this rather than before it.
  --
  do
    local per = self.per or 1
    local total = self.shown and #self.shown or 0
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h,
                                  total, per, scroll)

    if to then
      scroll = to

      return true
    end
  end

  --
  -- The rubber band, while one is being drawn.
  --
  -- Before the press-only guard below, because a band is the one thing here
  -- that cares about `move` and `release`. Everything the rectangle touches
  -- is marked, recomputed each time rather than accumulated: dragging back
  -- over something should unmark it, which is what a rectangle means.
  --
  if band then
    if action == "move" then
      self.box_of = self.box_of or box_of
      band.x1, band.y1 = x, y

      local x0 = math.min(band.x0, band.x1)
      local y0 = math.min(band.y0, band.y1)
      local x1 = math.max(band.x0, band.x1)
      local y1 = math.max(band.y0, band.y1)

      marked = {}

      for n, e in ipairs(self.shown or {}) do
        local ex, ey, ew, eh = self:box_of(n)

        if ex and ex < x1 and ex + ew > x0 and ey < y1 and ey + eh > y0 then
          marked[e.name] = true
        end
      end

      return true
    end

    if action == "release" then
      band = nil
      return true
    end
  end

  --
  -- A press that landed on a row, still undecided.
  --
  -- Far enough and it was a drag; the button coming up first and it was a
  -- click. Both branches are here rather than in the press, because the
  -- press cannot tell which it is yet - and opening a directory on the way
  -- to dragging a file out of it is not a thing that can be undone.
  --
  if pending then
    if action == "move" then
      if carrying then return true end

      if math.abs(x - pending.x) < DRAG_SLOP
         and math.abs(y - pending.y) < DRAG_SLOP then
        return false
      end

      start_drag(self)

      return true
    end

    if action == "release" then
      if not carrying then
        --
        -- A click after all: the row chosen, and opened when it is the
        -- second click of a double one (`last_click`). Enter opens the row
        -- chosen too, without a second click.
        --
        local now = sys.ticks()
        local again = last_click and last_click.n == pending.n
                      and last_click.where == where
                      and now - last_click.at <= ui.double_click_ticks()

        if again then
          last_click = nil
          print(("tracker: double click on row %d, opened"):format(pending.n))
          open_selected()
        else
          if not pending.cursor then mark_only(pending.n, self.shown) end

          last_click = { n = pending.n, where = where, at = now }
          print(("tracker: click on row %d"):format(pending.n))
        end
      end

      pending, carrying = nil, false

      return true
    end
  end

  if action ~= "press" then return false end

  --
  -- The heading, which is also what you click to sort. Above the rows and
  -- only in the list layout - there are no columns to sort by when there
  -- are no columns.
  --
  if mode ~= "icons" and y < (self.top_row or 0) then
    if cols:arrows_press(x) then
      print(("tracker: columns from %d"):format(cols.first))
      return true
    end

    local what, c = cols:press(x)

    if what == "edge" then
      if not cols.drag then
        print(("tracker: column %s fitted to %d"):format(c.key, c.w))
      end
    elseif c then
      if sort_by == c.key then reversed = not reversed
      else sort_by, reversed = c.key, false end
    end

    return true
  end

  local n = at_point(self, x, y)
  local e = n and self.shown and self.shown[n]

  if not e then
    -- Empty space: start a rectangle rather than doing nothing.
    band = { x0 = x, y0 = y, x1 = x, y1 = y }
    marked = {}
    selected = 0
    return true
  end

  --
  -- Pressing something already in the selection leaves the selection alone,
  -- so a drag takes all of it. Pressing something outside the selection
  -- takes it over at once, so what is about to be dragged is visible before
  -- the pointer moves.
  --
  pending = { n = n, x = x, y = y, cursor = (n == selected) }

  if not marked[e.name] then mark_only(n, self.shown) end

  return true
end

--------------------------------------------------------------------------
-- Dragging what is selected out of this window.
--
-- The paths go to the desktop as one string and come back out at whichever
-- window the pointer was over - see `wm.lua`. Nothing in between reads
-- them: this window and whatever catches them are the two that share the
-- format, and one path per line is the whole of it.
--
-- A name with a newline in it would break that, and nothing in this system
-- makes one. Worth saying rather than defending against, because the
-- defence - a length-prefixed frame - would be a format two programs have
-- to agree about where a line does the job today.
--------------------------------------------------------------------------

function start_drag(self)
  local list = marked_entries(self.shown)

  if #list == 0 then return end

  local paths = {}

  for i, e in ipairs(list) do paths[i] = path_of(e) end

  --
  -- What the pointer carries. Long names are cut, because the badge is
  -- drawn beside the cursor and a forty-character one would be a bar across
  -- the screen.
  --
  local label

  if #list == 1 then
    label = list[1].name

    if #label > 24 then label = label:sub(1, 23) .. "~" end
  else
    label = #list .. " items"
  end

  local ok, why = ui.drag(win, "files", table.concat(paths, "\n"), label)

  if not ok then
    -- Almost always the message being full, which is a real limit and is
    -- said rather than silently dropping the tail of the selection.
    status.text = "cannot drag that many at once: " .. tostring(why)
    pending = nil
    return
  end

  -- Where the press was, kept past the release: a drop back onto the
  -- desktop moves its icons by how far the pointer went, and the release
  -- reaches this window before the drop does - see `rows:drop`.
  dragged = { x = pending and pending.x or 0, y = pending and pending.y or 0 }

  carrying = true
  status.text = "dragging " .. label
end

--
-- And catching one, which is the other half.
--
-- Where it landed decides where it goes: a directory row takes them into
-- itself, and anything else - a file, the space below the last row, the
-- heading - means this directory. That is BeOS's rule and every file
-- manager's since, and it is the one that makes a drop into a window you
-- are already looking at mean something.
--
function rows:drop(kind, payload, x, y)
  if kind ~= "files" then return false end

  --
  -- A query result is a view of files that are elsewhere, so there is no
  -- "here" to put something in. Refused with a sentence rather than
  -- silently moving them into whichever directory the query was run from,
  -- which is a place the person is not looking at.
  --
  if found then
    ui.dropped(win, false, 0, "Can't move items into search results")
    status.text = "Can't move items into search results"
    return true
  end

  --
  -- On the desktop, icons dragged from the desktop and let go on it are
  -- *moved*, and the files stay where they are. Dropping a file into the
  -- directory it is already in does nothing anywhere else; on a desktop
  -- what a person means by it is "put it here". Only onto another
  -- directory's icon is it a move of the file, by the rule below.
  --
  local from = dragged

  dragged = nil

  if backdrop and from then
    local at = at_point(self, x, y)
    local onto = at and self.shown and self.shown[at]

    if not (onto and onto.kind == "directory" and not marked[onto.name]) then
      local dx, dy = x - from.x, y - from.y

      for i, it in ipairs(self.shown or {}) do
        local r = self.rects and self.rects[i]

        if marked[it.name] and r then
          local nx, ny = r.x + dx, r.y + dy

          it.attrs = it.attrs or {}
          it.attrs.desktop_x, it.attrs.desktop_y = nx, ny

          fs.setattr(path_of(it), { desktop_x = nx, desktop_y = ny })
        end
      end

      ui.dropped(win, true, 0, nil)
      return true
    end
  end

  local into = where
  local n = at_point(self, x, y)
  local e = n and self.shown and self.shown[n]

  if e and e.kind == "directory" then into = path_of(e) end

  local moved, skipped, failed, why = 0, 0, 0, nil

  for path in payload:gmatch("[^\n]+") do
    local name = path:match("([^/]+)$")

    if name and files.parent(path) == into then
      -- Already where it was dropped. Not an error and not a copy: dropping
      -- a file back into its own directory should do nothing at all.
      skipped = skipped + 1
    elseif name then
      -- Into the Trash under a name it does not hold yet: a second
      -- `notes.txt` thrown away is `notes 2.txt`, not a refusal.
      local target = (into == files.TRASH) and files.free_name(into, name)
                     or name
      local ok, err = files.move(path, files.join(into, target or name))

      if ok then
        moved = moved + 1

        -- Onto the desktop, a file lands where it was let go and the next
        -- one under it, rather than in whichever cell happened to be free.
        if backdrop and into == where then
          fs.setattr(files.join(into, name), {
            desktop_x = x - CELL_W // 2,
            desktop_y = y - icons:size() // 2 + (moved - 1) * CELL_H,
          })
        end
      else
        failed, why = failed + 1, err
      end
    end
  end

  show(where)

  if moved > 0 then
    marked = {}

    -- Selected where they landed, if that is here. Somewhere else and there
    -- is nothing in this window to select.
    if into == where then
      for path in payload:gmatch("[^\n]+") do
        local name = path:match("([^/]+)$")

        if name then marked[name] = true end
      end
    end
  end

  --
  -- The window they came from is told, and only this window may say so -
  -- the desktop handed it that right with the drop and takes it back now.
  -- Without this the source goes on showing files it no longer holds.
  --
  ui.dropped(win, failed == 0, moved, why)

  if failed > 0 then
    status.text = ("moved %d, then: %s"):format(moved, tostring(why))
  elseif moved > 0 then
    status.text = ("moved %d item%s into %s"):format(
                    moved, moved == 1 and "" or "s", into)
  elseif skipped > 0 then
    status.text = "already there"
  end

  return true
end

--------------------------------------------------------------------------
-- **Quick Look** (`docs/quicklook.html`, agreed 11 October 2026): Space on
-- a file shows it in a panel over the window, without opening anything.
-- Space or Escape closes it; the arrows move through the folder with it
-- open, Tracker's selection following, so closing leaves the last file
-- looked at selected; Return opens it, as the panel's button does.
--
-- **A sheet over Tracker's own window**, not a window of its own: a
-- window's loop serves that window alone (`window:run`), so a second one
-- would leave Tracker unpainted while it was open - and the point of the
-- arrows is to watch the selection move behind it.
--
-- What it shows is `preview.lua`'s - the library the Open window and Mail's
-- attachments will use next - and it decodes nothing itself.
--------------------------------------------------------------------------

local preview = use("/Kosmos/Libraries/preview.lua")
local looking = nil             -- the open panel: its sheet and what is in it

local function look_at()
  local e = rows.shown and rows.shown[selected]

  if not (looking and e) then return end

  local attrs = {}

  for k, v in pairs(e.attrs or {}) do attrs[k] = v end
  attrs.kind, attrs.size = e.kind, e.size

  local shown = looking.view:show(path_of(e), attrs)

  looking.sheet.title = e.name
  looking.open.text = "Open"
  looking.foot.text = ("%s     %d of %d"):format(looking.view.facts, selected, #rows.shown)

  -- For the display harness: what is shown, and where the button is.
  print(("tracker: quick look %s - %s, %s; open at %d,%d; middle at %d,%d"):format(
        e.name, shown and looking.view.kind or "facts", looking.view.facts,
        looking.sheet.panel.x + looking.open.x + looking.open.w // 2,
        looking.sheet.panel.y + looking.open.y + looking.open.h // 2,
        looking.sheet.panel.x + looking.view.x + looking.view.w // 2,
        looking.sheet.panel.y + looking.view.y + looking.view.h // 2))
end

local function close_look()
  if looking then looking.sheet:close() end
end

local function quick_look()
  if looking then
    close_look()
    return
  end

  local e = rows.shown and rows.shown[selected]

  if not e then
    status.text = "nothing is selected"
    return
  end

  local W = math.max(360, win.w - 80)
  local H = math.max(280, win.h - 90)
  local view = preview.new{ x = 14, y = 50, w = W - 28, h = H - 50 - 38 }
  local sheet = ui.sheet{ title = e.name, w = W, h = H,
                          on_close = function()
                            view:release()
                            looking = nil
                            print("tracker: quick look closed")
                          end }

  -- A PDF's page in view, as the wheel turns it - for the display harness.
  view.on_page = function(at, of)
    print(("tracker: quick look page %d of %d"):format(at, of))
  end
  local open = ui.button{ x = W - 14 - 170, y = 10, w = 170, h = 26, text = "Open",
                          on_click = function()
                            close_look()
                            open_selected()
                          end }
  local foot = ui.label{ x = 16, y = H - 30, w = W - 32, text = "",
                         color = "text_dim", role = "ui" }

  --
  -- **A song needs feeding** (Q3), and the view sits inside the sheet where
  -- the window's ticks do not reach. So a ticker of the window's own while
  -- the panel is open, the window's clock quickened only while a song
  -- sounds - as Music paces itself - and given back after.
  --
  local ticker = ui.view{ x = 0, y = 0, w = 0, h = 0 }
  local slow, said_at = win.tick_every, -1

  function ticker:tick()
    if not looking or looking.view ~= view then return end

    view:tick()

    -- Where the song has got to, once a second, for the display harness.
    if view.kind == "song" and view:sounding() then
      local s = math.floor(view.song_position and view:song_position() or 0)

      if s ~= said_at then
        said_at = s
        print(("tracker: quick look sounding %s at %d s"):format(
              tostring(view.path):match("([^/]+)$") or "", s))
      end
    end
  end

  view.on_sound = function(on)
    win.poll_wait_ticks = on and 1 or nil
    win.tick_every = on and (job_hz // 250) or slow
  end

  local closing = sheet.on_close

  sheet.on_close = function(...)
    view.on_sound(false)
    win:remove(ticker)
    return closing(...)
  end

  sheet:put(view)
  sheet:put(open)
  sheet:put(foot)
  win:add(sheet)
  win:add(ticker)
  looking = { sheet = sheet, view = view, open = open, foot = foot }
  look_at()
end

function rows:key(c)
  --
  -- With Quick Look open, the keys are its: Space and Escape close it, the
  -- arrows move through the folder with it, Return opens the file.
  --
  if looking then
    if c == 32 or c == 27 then
      close_look()
    elseif c == -2 or c == -1 then
      mark_only(c == -2 and math.min(selected + 1, #(self.shown or {}))
                or math.max(selected - 1, 1), self.shown)
      look_at()
    elseif c == 13 or c == 10 then
      close_look()
      open_selected()
    end

    return true
  end

  if c == 32 then                      -- Space: Quick Look
    quick_look()
    return true
  end

  --
  -- Control plus a letter is the only modifier this hardware gives - see
  -- `wm.lua` - so the shortcuts are the ones that fit in it. Control-W is
  -- the window manager's and is not available.
  --
  if c == 1 then                       -- Control-A
    select_all()
    return true
  elseif c == 27 then                  -- Escape
    select_none()
    return true
  elseif c == 18 then                  -- Control-R
    do_rename()
    return true
  end

  if c == -2 then
    mark_only(math.min(selected + 1, #(self.shown or {})), self.shown)
  elseif c == -1 then
    mark_only(math.max(selected - 1, 1), self.shown)
  elseif c == 13 or c == 10 then open_selected()
  elseif c == 8 or c == 127 then
    go_up()
  else
    return false
  end

  return true
end

--------------------------------------------------------------------------

--
-- How many things are on screen, and how many there are to be on screen.
--
-- Both, when they differ, because "3 items" in a directory of ninety is a
-- window that looks empty for a reason the person typed a moment ago and
-- may have forgotten.
--
local function recount()
  local shown = #visible()

  if found then
    count.text = ("%d found"):format(shown)
  elseif filter and filter ~= "" then
    count.text = ("%d of %d"):format(shown, #entries)
  elseif shown == 0 then
    count.text = "empty"
  else
    count.text = ("%d item%s"):format(shown, shown == 1 and "" or "s")
  end
end

--
-- **The folder shown tells when it changes** (`docs/pulses.md` P4; Diego,
-- 14 October 2026: "Will this allow then tracker so see filesystem changes
-- in real time? Right now you need to refresh the app to see new files").
-- Its server pulses when a name in it is added, removed, renamed or
-- written - by any program - and it is listed again at once, the file that
-- was chosen still chosen. Nothing is looked at on a clock. A place whose
-- server cannot tell (a share, a drive) is shown as before.
--
local watched = nil

local function folder_changed(path)
  if path ~= where then return end

  local keep = entries[selected] and entries[selected].name

  show(path, function()
    for i, e in ipairs(entries) do
      if e.name == keep then selected = i break end
    end

    print(("tracker: %s changed, listed again"):format(path))
  end)
end

local SYSTEM_IN_HOME = { Cache = true, Deskbar = true, Preferences = true }

--
-- **The listing is asked on the window's worker** (`win:ask`,
-- `docs/nowait.md` N3), so a server that takes twenty seconds to answer -
-- a share whose computer is away, a stick waking up - takes them there,
-- and this window goes on drawing and taking clicks. `files.entries` asks
-- each name for its attributes, one call after another, and any one of
-- them can be the slow one: it runs on the worker as it ran here, over a
-- copy of this program's namespace, and the listing crosses back as one
-- table.
--
-- Any one call over a second said, with what it asked, and the whole
-- listing's time when that is over a second too (the M700, 2 December
-- 2026: twenty seconds opening `/`, once, and nothing said on what).
--
do

local listing = { seq = 0, OPENING = "Opening…" }

listing.SOURCE = [[
local path = ...
local files = use("/Kosmos/Libraries/files.lua")
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local t0 = sys.ticks()
local listed, why = files.entries(path, function(what, ms)
  print(("tracker: slow - %s took %d ms"):format(what, ms))
end)
local took = (sys.ticks() - t0) * 1000 // hz

if took >= 1000 then
  print(("tracker: listing %s took %d ms"):format(path, took))
end

return listed, why
]]

-- `listing.seq` says which `show` is the latest: an answer for one that a
-- later one replaced - a click on A and then on B before A's server
-- answered - is dropped. `OPENING` is what the window says before the
-- first answer. One table, in a block of its own with `show`, since this
-- chunk is at Lua's 200 locals.

--
-- `after(reached)`, when given, is called once the folder's listing is in
-- and drawn, `reached` true when the window is now showing `path`: what
-- has to happen after a listing - Back's history, the file that was chosen
-- chosen again - happens then, and not when `show` returns.
--
function show(path, after)
  listing.seq = listing.seq + 1

  local seq = listing.seq

  -- What was said about the folder before is not about this one. A caller
  -- that says something of its own after `show` - "moved 3 items" - says
  -- it over this, as it always did.
  status.text = ""

  win:ask(listing.SOURCE, path, function(listed, why)
    if seq ~= listing.seq then return end

    listing.shown(path, listed, why)

    -- Drawn by the window's loop, which `win:ask` marks dirty.
    if after then after(where == path) end
  end, "listing " .. tostring(path))
end

function listing.shown(path, listed, why)
  if not listed then
    status.text = tostring(why)
    return
  end

  -- Tracker is for files: at the root, the names that hold none are not
  -- shown (`places.holds_files`).
  listed = placelib.files_only(path, listed)

  -- Home shows a person's folders: the ones the system keeps there are
  -- left out of the view, and only of the view.
  if path == "/Home" then
    local kept = {}

    for k, v in pairs(listed) do
      if type(k) ~= "number" then kept[k] = v end
    end

    for _, e in ipairs(listed) do
      if not SYSTEM_IN_HOME[e.name] then kept[#kept + 1] = e end
    end

    listed = kept
  end

  --
  -- **Every file's dates, in words**, once a listing here rather than in
  -- every paint: Modified from the disk or the server, Created where it is
  -- kept - and a file without a Created shows its Modified in grey, one
  -- with neither a dash (`docs/tracker-list.html`). And whether a share's
  -- folder is as last heard - its server away - which greys it under the
  -- band.
  --
  local _, share_name = netshares.under(path)

  stale = listed.last_heard_ms ~= nil

  do
    local now = (fs.read("/Devices/clock") or {}).epoch or 0
    local offset = clock.offset()

    for _, e in ipairs(listed) do
      local a = e.attrs or {}
      local m, c = a.modified, a.created

      -- What it is, in Info's words - "Photograph", "PDF document" - not
      -- its extension read aloud (`filetypes.describe`).
      e.kind_words = types.describe(e.name, a)

      e.when = math.type(m) == "integer" and clock.relative(m, now, offset) or nil

      if math.type(c) == "integer" then
        e.made_at, e.made, e.made_guessed = c, clock.relative(c, now, offset), false
      else
        e.made_at, e.made, e.made_guessed = e.when and m or nil, e.when, e.when ~= nil
      end
    end
  end

  -- The first file's dates, for the harnesses: a share's held to the
  -- server's own date for that file, the disk's to today.
  for _, e in ipairs(listed) do
    if e.kind ~= "directory" and not backdrop then
      if share_name ~= nil and share_name ~= "" then
        print(("tracker: modified %s %s"):format(e.name, e.when or ""))
      else
        print(("tracker: dates of %s: modified %s, created %s%s"):format(e.name, e.when or "-",
              e.made or "-", e.made_guessed and " (its modified)" or ""))
        print(("tracker: kind of %s: %s"):format(e.name, e.kind_words))
      end

      break
    end
  end

  columns_for(path)

  net.seen = nil
  seen_card.hidden = true
  rows.hidden = false

  -- What it opened, once a folder is shown, for the harnesses: a share is
  -- held to opening as a folder by it (`docs/sharing.md` N3), where a
  -- picture of the window is N6's.
  if not backdrop then
    print(("tracker: showing %s, %d item%s%s"):format(path, #listed,
                                                    #listed == 1 and "" or "s",
                                                    listed.last_heard_ms
                                                    and ", as last heard" or ""))
  end

  -- A directory listing replaces a query's answer: the two are different
  -- windows onto the filesystem and showing one over the other would be a
  -- list nobody could account for.
  where, entries, found, asked = path, listed, nil, nil
  selected = (#listed > 0) and 1 or 0

  -- Told when it changes, from now on (`folder_changed`, above).
  if watched ~= path then
    watched = path

    local told, no = win:watch_folder(path, folder_changed)

    if not backdrop then
      print(("tracker: %s %s"):format(path, told and "tells when it changes"
                                           or ("is looked at as before - " .. tostring(no))))
    end
  end

  -- The header says where you are, which is the innermost segment and not
  -- the whole path: the whole path is what pressing it opens.
  if place_button then
    -- A place's own name where it is one - "Home", as the sidebar and the
    -- drawing say it - and the folder's name everywhere else.
    local known = place_by_id[path]

    -- Under `/Network`, the whole trail with the globe, as the drawing's
    -- `Network > diego-mac > Projects` (N6): a share's place is its server
    -- as much as its folder.
    place_button.text = netshares.trail(path)
                        or (known and known.name)
                        or ((path == "/") and "/" or last_part(path))
    place_button.icon = place_icon(path)
    place_button:fit()

    -- The header places its controls from their widths, and this one's
    -- just changed.
    if header then header:measure() end
  end

  -- And the sidebar marks the place you are in, when you are in one.
  mark_place(path)

  recount()

  -- "Opening…" was the listing's own; a caller's words stay.
  if status.text == listing.OPENING then status.text = "" end

  net_view()
end

end   -- the block `listing` is in

--
-- The same, and remembered. See the two stacks above: `visit` is a step you
-- can go Back through and `show` is not.
--
function visit(path)
  -- The same folder again is nothing to do - unless a page stands in its
  -- place (a server not signed into), which going there puts away.
  if path == where and not net.seen then return end

  -- A click in the folder left behind is not half of one here.
  last_click = nil

  local from = where

  --
  -- A move clears the search; a refresh does not. Somewhere new is a new
  -- question, and carrying a filter into a directory you have just opened
  -- is a window that looks empty for a reason two directories ago.
  --
  search.text, search.caret = "", 1
  filter = nil

  -- Only if it worked. A path that could not be listed leaves `where` alone,
  -- and pushing it would put a place you never reached into the history.
  -- Once the listing is in, which is on the worker's time (`show`).
  show(path, function(reached)
    if reached then
      went[#went + 1] = from
      ahead = {}
    end
  end)
end

function go_back()
  local to = table.remove(went)

  if not to then return end

  local from = where

  show(to)
  ahead[#ahead + 1] = from
end

function go_forward()
  local to = table.remove(ahead)

  if not to then return end

  local from = where

  show(to)
  went[#went + 1] = from
end

--------------------------------------------------------------------------
-- The network, as this window last heard it (N6).
--------------------------------------------------------------------------

--
-- **What the folder shown is, of the network**, from what was last heard:
-- its server's record; the band when that server is away, in words from
-- its record; "over the network" in the header; the status line naming
-- the server, the dialect, signed or sealed, the account and what is
-- arriving. Asks nothing - `net_frame` has asked.
--
function net_view()
  -- All of the network: the computers, as cards, in place of the folder
  -- `/Network` is - unless a page stands there (a server not signed into).
  local all = net.on and where == netshares.ROOT and net.seen == nil

  if machines.hidden == all then
    machines.hidden = not all
    if all then rows.hidden = true elseif net.seen == nil then rows.hidden = false end
    win.dirty = true
  end

  -- Its foot counts the computers, not `/Network`'s folders.
  if all then
    local n = #net.servers
    local words = n == 0 and "no computers seen" or (n == 1 and "1 computer" or (n .. " computers"))

    if count.text ~= words then
      count.text = words
      win.dirty = true
    end
  end

  local label, share = netshares.under(where)
  local s = (label and label ~= "") and netshares.find(net.servers, label) or nil
  local was_hidden = banner.hidden

  net.here = s and s.rec or nil
  net.away = (net.here and net.here.state == "away") and net.here or nil

  banner.hidden = net.away == nil or net.seen ~= nil

  if net.away then
    local since = nil
    local now = (fs.read("/Devices/clock") or {}).epoch

    if now and net.away.in_state_ms then
      local t = clock.at(now - net.away.in_state_ms // 1000)

      since = ("%02d:%02d:%02d"):format(t.hour, t.min, t.sec)
    end

    local title, words = netshares.away_words(net.away, since)

    if title ~= banner.title then
      print("tracker: gone away: " .. title)
    end

    banner.title, banner.words = title, words
    stale = true
  end

  if banner.hidden ~= was_hidden then
    pane_top()

    if not banner.hidden then
      banner_layout()
      print(("tracker: try now at %d,%d, disconnect at %d,%d"):format(
            banner.x + try_now.x + try_now.w // 2, banner.y + try_now.y + try_now.h // 2,
            banner.x + let_go.x + let_go.w // 2, banner.y + let_go.y + let_go.h // 2))
    end
  end

  over.hidden = (label == nil) and net.seen == nil

  if header then header:measure() end

  -- The status line, and the count with the size of what is shown.
  local line = (net.here and net.here.state == "connected" and share and share ~= "")
               and netshares.status_line(net.here, net.rate) or nil
  local bare = line and netshares.status_line(net.here, 0) or nil

  if bare and bare ~= net.told_line then
    net.told_line = bare
    print("tracker: status " .. bare)
  end

  if line and (status.text == "" or status.text == net.line) then
    status.text = line
  elseif not line and status.text ~= "" and status.text == net.line then
    status.text = ""
  end

  net.line = line

  if share and share ~= "" and not found then
    local total = 0

    for _, e in ipairs(entries or {}) do total = total + (e.size or 0) end

    recount()
    count.text = count.text .. " \u{b7} " .. files.size(total)
  end

  -- Painted again only when what it says changed.
  local said = table.concat({ tostring(banner.hidden), banner.title, banner.words,
                              status.text, count.text, tostring(over.hidden) }, "|")

  if said ~= net.view_said then
    net.view_said = said
    win.dirty = true
    return true
  end

  return false
end

--
-- **A server seen and not signed into**, as a page in place of the files.
--
function show_seen(s)
  net.seen = s
  seen_card.hidden = false
  rows.hidden = true
  banner.hidden = true
  pane_top()

  place_button.text = "Network \u{203a} " .. (s.name or s.address)
  place_button.icon = "globe"
  place_button:fit()
  over.hidden = false
  header:measure()

  count.text = ""
  status.text = (s.name or s.address) .. " \u{b7} not signed in \u{b7} "
                .. "nothing asked of it"
  places.selected = "#server:" .. s.address
  print("tracker: seen " .. s.address .. ", not signed in")
  win.dirty = true
end

--
-- **Connect to Server**, a window of its own (`connect.lua`): opened from
-- the Network group's Connect... and the ... menu, with an address when a
-- remembered server's Sign in... opens it. This window goes to the share
-- once one appears (`net_frame`).
--
function open_connect(address)
  net.awaiting = true

  local ok, why = fs.send("/Running/wm", { type = "launch", program = "connect",
                                           args = address and files.quote(address) or "" })

  status.text = ok and "connect to a server in the window that opened"
                or ("could not open Connect to Server: " .. tostring(why))
end

--
-- The chrome, and the one thing that decides whether there is any.
--
-- A desktop has no menu bar, no toolbar, no places pane and no status line -
-- it is the icons and nothing else. Rather than a `backdrop` test at eight
-- call sites, the widgets that make up the frame go through here and the
-- test is in one place.
--
local function chrome(widget)
  if not backdrop then win:add(widget) end
end


--
-- Back and Forward first, where every browser and every file manager has
-- put them since 1995 - as the drawing's arrows, the kit's icon buttons.
--
local back_button = ui.iconbutton{ icon = "back", on_click = go_back }
local forward_button = ui.iconbutton{ icon = "forward", on_click = go_forward }

-- Dimmed when there is nowhere to go, asked as they are drawn.
for _, b in ipairs{ { back_button, function() return went end },
                    { forward_button, function() return ahead end } } do
  local draw = b[1].draw

  b[1].draw = function(self, g)
    self.disabled = #b[2]() == 0
    return draw(self, g)
  end
end

function go_up()
  if where ~= "/" then visit(files.parent(where)) end
end

--
-- **Where you are, as one button.** It opens the whole path as a menu, so
-- Up and Home are in it - the innermost segment is what it says and every
-- one above is a row. Up was a button of its own and Home another, and both
-- are one press from here rather than nought, which is the trade the whole
-- header is: three bands of chrome for one.
--
-- A pill with the place's picture and a chevron (`ui.button`'s `icon` and
-- `chevron`), in the label face, as `docs/tracker2.html` draws it.
--
place_button = ui.button{ text = "Home", icon = "home", chevron = true,
                          role = "label", space = 6 }

place_button.on_click = function()
  -- On the screen: `open_menu` opens a window of its own and the window
  -- manager places windows on the screen - and the button is in the
  -- header, which starts at the sidebar's edge.
  win:open_menu(win.origin_x + SIDE_W + place_button.x, win.origin_y + L.head,
                trail_menu())
end

--
-- The right of the header: what makes something, what changes how it is
-- shown, and everything else - three icons, as drawn. The drawing's fourth,
-- a close, is the title bar's.
--
-- **View opens its own menu rather than toggling.** The drawing has an icon
-- for the layout; one button that opens the six rows - as icons, as list,
-- and the sort and sizes under them - is the same thing with every mark in
-- one place.
--
local new_button = ui.iconbutton{ icon = "newfolder",
                                  on_click = function() new_folder() end }
local view_button = ui.iconbutton{ icon = "menu" }
local more_button = ui.iconbutton{ icon = "more" }

view_button.on_click = function()
  -- `view_menu` is the function the menu bar used to hand `ui.menu_items`,
  -- which resolves a menu's `items` when it is one. Called directly here,
  -- because what `open_menu` wants is the items and not the menu.
  win:open_menu(win.origin_x + SIDE_W + view_button.x, win.origin_y + L.head,
                view_menu())
end

more_button.on_click = function()
  win:open_menu(win.origin_x + SIDE_W + more_button.x, win.origin_y + L.head,
                more_menu())
end

header = ui.header{
  x = SIDE_W, y = 0, w = W - SIDE_W, title = "", edge = { 6, 8 },
  left = { back_button, forward_button, place_button },
  right = { over, new_button, view_button, more_button, search },

  -- The title bar, when the look has none; its window from the start, so
  -- the place it says for View below already leaves room for the three.
  title_bar = true, window = win,
}

--
-- **The sidebar's head**: "Tracker" in the title face at the left, 18 in as
-- every header's title is. Its menu went into the header's `...` one. The
-- drawing centred the word; Diego, of Preferences' the same: "it should be
-- aligned to the left to the content as the rest of the apps".
--

local side_ground = ui.view{ x = 0, y = 0, w = SIDE_W, h = H,
                             follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
end

-- Taken hold of like the header beside it: one band across the window's
-- top, as `docs/nochrome.html` draws it.
local side_head = ui.view{ x = 0, y = 0, w = SIDE_W, h = L.head,
                           moves_window = true }

function side_head:draw(g)
  local word = "Tracker"

  g:text(L.head_in, (self.h - 1 - gfx.height("title")) // 2, word,
         theme.text, nil, "title")
end

--
-- Where the header's controls and the files are, in points inside the
-- window - for the display harness, which drops on a place row and opens
-- View by its position, and held a copy of this layout that went stale
-- every time the header moved.
--
if not backdrop then
  header:measure()
  print(("tracker: content at %d, view at %d,%d"):format(
        CONTENT_Y, SIDE_W + view_button.x + view_button.w // 2,
        view_button.y + view_button.h // 2))

  -- And the middle of the header's empty band, between the trail and the
  -- controls at the right: what a press moves the window by, when the
  -- header is the title bar.
  local band_l = place_button.x + place_button.w
  local band_r = new_button.x

  print(("tracker: band at %d,%d"):format(SIDE_W + (band_l + band_r) // 2,
                                          L.head // 2))
end

--
-- Named, because the menu and the toolbar do the same things and the same
-- thing should be one function rather than two that drift apart.
--
function new_folder()
  -- Named by counting rather than by asking. A dialog for a name needs a
  -- panel of its own, and the thing that makes a folder useful is that it
  -- exists.
  local n = 1
  local name

  repeat
    name = (n == 1) and "new folder" or ("new folder " .. n)
    n = n + 1
  until not fs.getattr(files.join(where, name))

  local ok, why = fs.send(files.join(where, name), { type = "mkdir" })

  if ok then show(where) else status.text = tostring(why) end
end

function delete_selected()
  local list = marked_entries(rows.shown)

  if #list == 0 then
    status.text = "nothing is selected"
    return
  end

  --
  -- Every marked file, and the first failure stops it.
  --
  -- Stopping rather than carrying on, because the reason one fails - a
  -- read-only store, a name the Trash has run out of - is usually the reason
  -- the next one will, and a list of twelve identical complaints is not more
  -- informative than one.
  --
  -- **Into the Trash, unless it is already there.** A delete anywhere else
  -- is a move, and taking it back is dragging it out again. Only inside the
  -- Trash is it for good, which is where there being no undo stops being
  -- the whole story. The Trash itself goes nowhere.
  --
  local done, trashed = 0, 0

  for _, e in ipairs(list) do
    local from = path_of(e)
    local ok, why

    if from == files.TRASH then
      ok, why = nil, "the Trash does not go in the Trash"
    elseif files.in_trash(from) then
      ok, why = files.remove(from)
    else
      local name

      name, why = files.free_name(files.TRASH, e.name)

      if name then
        ok, why = files.move(from, files.join(files.TRASH, name))
      end

      if ok then trashed = trashed + 1 end
    end

    if not ok then
      show(where)
      status.text = ("%d done, then %s: %s"):format(done, e.name,
                                                    tostring(why))
      return
    end

    done = done + 1
  end

  show(where)

  if trashed == 0 then
    status.text = (done == 1) and ("deleted " .. list[1].name)
                  or ("deleted " .. done .. " items")
  else
    status.text = (done == 1) and (list[1].name .. " is in the Trash")
                  or (done .. " items are in the Trash")
  end
end

--
-- Everything in the Trash, gone for good.
--
-- No confirmation, for the reason there is no dialog anywhere in this
-- window - see `new_folder`. What makes that bearable is that this is now
-- the only delete that cannot be taken back, and it is asked for by name.
--
local function empty_trash()
  local names = fs.list(files.TRASH) or {}

  for i, name in ipairs(names) do
    local ok, why = files.remove(files.join(files.TRASH, name))

    if not ok then
      show(where)
      status.text = ("emptied %d, then %s: %s"):format(i - 1, name,
                                                       tostring(why))
      return
    end
  end

  show(where)
  status.text = (#names == 0) and "the Trash was already empty"
                or ("emptied the Trash of %d item%s"):format(
                     #names, (#names == 1) and "" or "s")
end

--
-- New folder and Delete were buttons here, beside the place. New folder is
-- the `+` in the header - it is the one action that *makes* something and
-- worth a press of its own - and Delete is in the `...` menu with the rest
-- of File, where it already was and where the right button has always had
-- it. A button that removes things is not one to leave under a hand that is
-- aiming at a path.
--

--------------------------------------------------------------------------
-- Copying, which is the thing a file manager is for and this one could not
-- do.
--
-- One path, held until it is pasted. Not a copy of the *bytes*: a file that
-- was copied and then changed before pasting should paste what it is now,
-- and holding the contents would paste what it was. That is also why there
-- is no size limit on copying and only on pasting - copying here costs a
-- string.
--------------------------------------------------------------------------

local clipboard = nil       -- a list of paths, held until it is pasted
local cut_from  = false     -- whether pasting them should remove the originals

local function chosen()
  return rows.shown and rows.shown[selected]
end

local function do_copy()
  local list = marked_entries(rows.shown)

  if #list == 0 then status.text = "nothing is selected" return end

  -- A list of paths now, not one. `do_paste` walks it, so copying three
  -- files and pasting them elsewhere is one gesture rather than three.
  clipboard = {}

  for i, e in ipairs(list) do clipboard[i] = path_of(e) end

  status.text = (#list == 1) and ("copied " .. list[1].name)
                or ("copied " .. #list .. " items")
end

local function do_paste()
  if not clipboard or #clipboard == 0 then
    status.text = "nothing has been copied"
    return
  end

  local done, bytes, moving = 0, 0, cut_from

  for _, from in ipairs(clipboard) do
    local name = from:match("([^/]+)$") or "copy"

    if moving and files.parent(from) == where then
      -- Cut and pasted where it already is: nothing to do.
      goto next
    end

    do
      -- **A name not taken here** - `notes 2.txt`, the extension kept at
      -- the end (`files.free_name`), as a drop and New folder name things -
      -- so pasting into the folder a file came from never copies a file
      -- onto itself.
      local to = files.join(where, files.free_name(where, name))
      local put, why

      if moving then
        -- **A cut is a move** (`files.move`): a rename where both ends are
        -- one filesystem, and a copy and then a delete only across two -
        -- the delete only once the copy has landed. It was always a copy
        -- and a delete here, which failed for a file over a megabyte that
        -- a drag moved.
        put, why = files.move(from, to)
        if put then put = (fs.getattr(to) or {}).size or 0 end
      else
        put, why = files.copy(from, to)
      end

      if not put then
        show(where)
        status.text = ("pasted %d, then %s: %s"):format(done, name, tostring(why))
        return
      end

      done = done + 1
      bytes = bytes + put
    end

    ::next::
  end

  local only = (done == 1)
               and (clipboard[1]:match("([^/]+)$") or "it") or nil

  -- A cut is spent once it is pasted. A copy is not: pasting the same
  -- things into three directories is a thing people do.
  if moving then clipboard, cut_from = nil, false end

  show(where)
  status.text = only and ("%s %s, %d bytes"):format(
                           moving and "moved" or "pasted", only, bytes)
                or ("%s %d items, %d bytes"):format(moving and "moved" or "pasted",
                                                    done, bytes)
end

--
-- Cut is copy with a flag. The originals go when the paste lands, and not
-- before: a move that removes the source first and then fails to write the
-- destination has destroyed the file, which is the one thing a file manager
-- must never do.
--
local function do_cut()
  do_copy()

  if clipboard and #clipboard > 0 then
    cut_from = true
    status.text = (#clipboard == 1)
                  and ("cut " .. (clipboard[1]:match("([^/]+)$") or "it"))
                  or ("cut " .. #clipboard .. " items")
  end
end

function select_all()
  marked = {}

  for _, e in ipairs(rows.shown or {}) do marked[e.name] = true end

  status.text = marked_count() .. " selected"
end

function select_none()
  marked, selected = {}, 0
  status.text = ""
end

--
-- Renaming, in a field that appears under the list.
--
-- Not a dialog: `new_folder` above explains why there is none - a panel of
-- its own is a lot of machinery for one question - and that argument holds
-- here too. What it does instead is show the name where it can be edited,
-- take Enter as yes and Escape as no, and go away again.
--
-- One at a time, deliberately. Renaming several things at once means a
-- pattern, and a pattern is a different feature with different mistakes in
-- it.
--
function do_rename()
  local list = marked_entries(rows.shown)

  if #list == 0 then status.text = "nothing is selected" return end

  if #list > 1 then
    status.text = "Select one item to rename"
    return
  end

  rename_of = list[1].name
  rename_field.text = rename_of
  rename_field.caret = #rename_of + 1
  rename_field.hidden = false

  win:focus_on(rename_field)
  status.text = "new name for " .. rename_of .. ", then Enter"
end

--------------------------------------------------------------------------
-- Searching, which is the two things the box at the top does.
--------------------------------------------------------------------------

--
-- `name:value` and nothing else. A single word is a filter; anything with a
-- colon in it is a question for the filesystem.
--
-- Deliberately not an expression language. BeOS's query grammar had `and`,
-- `or`, comparisons and wildcards, and every one of those is a thing the
-- server would have to be taught - `fs.query` matches a value exactly,
-- which is what the index can answer without walking. A grammar in front of
-- an engine that cannot honour it would be a search box that silently
-- returns the wrong answer.
--
local function run_query(text)
  local field, value = text:match("^%s*([%w_]+)%s*:%s*(.-)%s*$")

  if not field or value == "" then
    status.text = "a query looks like kind:note"
    return
  end

  local paths, why = fs.query(where, { [field] = value })

  if not paths then
    status.text = "query: " .. tostring(why)
    return
  end

  --
  -- Paths, turned into rows.
  --
  -- Each carries its own `path`, which is what makes a query result a real
  -- folder rather than a list of strings: `path_of` hands it back, so Open,
  -- Copy, Delete and a drag all act on the file where it actually is.
  --
  local rows_out = {}

  for _, path in ipairs(paths) do
    local attrs = fs.getattr(path)

    if attrs then
      rows_out[#rows_out + 1] = {
        name = path:match("([^/]+)$") or path,
        path = path,
        kind = attrs.kind,
        size = attrs.size or 0,
      }
    end
  end

  found, asked = rows_out, { field = field, value = value }
  marked, selected = {}, (#rows_out > 0) and 1 or 0
  scroll = 1

  recount()

  --
  -- Nothing found is the ordinary answer today, and saying why is better
  -- than an empty window.
  --
  -- The index is over attributes, and few files carry one: launchers and
  -- favorites write `type`, which `filetypes.kind_of` prefers over the
  -- extension, and `attr` at the prompt sets any. A panel here that shows
  -- and edits them is what would make queries mean more, and it is the next
  -- thing this window wants.
  --
  if #rows_out == 0 then
    status.text = ("nothing here carries %s = %s"):format(field, value)
  else
    status.text = ("%s is %s, anywhere under %s"):format(field, value, where)
  end
end

function search:on_change(text)
  --
  -- Typing is free while the answer is in hand. A colon means a question
  -- for somebody else, and that waits for Enter.
  --
  -- The filter is dropped as soon as one appears, so the window shows the
  -- directory while a query is being typed rather than the four files whose
  -- names happen to contain "kind".
  --
  if text:find(":") then
    filter, found, asked = nil, nil, nil
    recount()
    status.text = "press Enter to ask"
    return
  end

  filter = (text ~= "") and text or nil
  found, asked = nil, nil
  selected = (#visible() > 0) and 1 or 0
  scroll = 1

  recount()
end

function search:on_enter(text)
  if text:find(":") then run_query(text) else self:on_change(text) end
end

--
-- A query's answer, asked for again.
--
-- Twice a second while one is showing, because a window cannot block on the
-- filesystem and on the desktop at the same time - see the note on the
-- search box above. `poll_wait_ticks` is what makes this a wake rather than a
-- spin: the desktop holds the reply until something happens or the wait
-- runs out, so between asks this process is not running at all.
--
local QUERY_WAIT = 125            -- scheduler ticks; TICK_HZ is 250

--
-- And a clock, because `poll_wait_ticks` is a *ceiling* rather than a period.
--
-- The desktop answers the poll the moment anything happens, so a pointer
-- moving across this window returns from it many times a second - and
-- without this, each of those would be a query. That is a message per
-- pointer movement, which is precisely what `wm.lua` refuses to do for
-- window drags and for the same reason.
--
-- The frequency is read rather than assumed: `sys.ticks` is CNTFRQ_EL0,
-- 62.5 MHz under QEMU's TCG and 24 MHz when the same machine runs on this
-- Mac's own cores under `hvf`. A constant here would ask twice a second in
-- one case and once every five in the other.
--
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local ask_every  = counter_hz // 2
local asked_at   = 0

--
-- **The network, on this window's clock** (N6): once a second while any of
-- it is in view - a server in the sidebar, a folder under `/Network`, a
-- server's page - and every five seconds otherwise, so a share connected
-- from somewhere else still arrives in the sidebar. What smbfs said
-- (`fs.share_status`), what `/Network` and each server lists - every one
-- answered at once from smbfs's memory - and, while a share is shown, how
-- many bytes it has read (`.device`), for the status line's rate.
--
-- **Then only what changed is drawn again**: the sidebar when its rows
-- would differ, the band's words when a server is away, and the folder
-- itself when its server comes back, so it is fresh rather than greyed.
--
-- And what a press began, sent: Try now, Disconnect, Forget.
--
local NET_FAST, NET_SLOW = 1, 5

local function net_key(servers)
  local parts = {}

  for _, sv in ipairs(servers) do
    local names = {}

    for _, sh in ipairs(sv.shares) do names[#names + 1] = sh.name end

    parts[#parts + 1] = table.concat({ sv.address, tostring(sv.label),
                                       tostring(sv.dot), tostring(sv.lock),
                                       tostring(sv.note), table.concat(names, ","),
                                       tostring(sv.model),
                                       tostring(sv.offers and sv.offers.screen),
                                       tostring(sv.announced) }, "|")
  end

  return table.concat(parts, ";")
end

-- The rows the network gave, said for the display harness: each server
-- with its state and shares, and where Connect... is in the window.
local function net_told()
  local said = {}

  for _, sv in ipairs(net.servers) do
    local names = {}

    for _, sh in ipairs(sv.shares) do names[#names + 1] = sh.name end

    said[#said + 1] = ("%s %s: %s"):format(sv.name, sv.dot or (sv.state == "seen" and "seen")
                                          or (sv.lock and "locked") or "-",
                                          table.concat(names, ", "))
  end

  print("tracker: network " .. (#said > 0 and table.concat(said, "; ") or "none"))

  local cx, cy = places:action_at("#network")

  if cx then
    print(("tracker: connect at %d,%d"):format(places.x + cx, places.y + cy))
  end

  for id, it in pairs(place_by_id) do
    if it.server or it.accent then
      local y, h = places:row_of(id)

      if y then
        print(("tracker: row %s at %d"):format(id, places.y + y + h // 2))
      end
    end
  end
end

local function net_pending()
  local p = net.pending

  net.pending = nil

  if p.op == "retry" then
    local ok, why = fs.share_retry(p.address)

    print(("tracker: sent Try now to %s: %s"):format(p.address,
          ok and "begun" or tostring(why)))

    if not ok then status.text = tostring(why) end
  elseif p.op == "disconnect" then
    local ok, why = fs.share_disconnect(p.address)

    status.text = ok and ("Disconnected from " .. p.address) or tostring(why)

    if ok and netshares.under(where) then
      net.servers = {}
      visit(netshares.ROOT)
    end
  elseif p.op == "forget" then
    local kept = prefs.read(netshares.PREFS) or {}

    kept.recent = netshares.forget(kept.recent or {}, p.address)
    prefs.write(netshares.PREFS, kept)

    if p.was_asked then fs.share_disconnect(p.address) end

    net.recent = nil
    net.seen = nil
    show(where)
  end

  net.asked_at = 0                    -- and looked at again now
end

local function net_frame()
  if not net.on then return false end

  local changed = false

  if net.pending then
    net_pending()
    changed = true
  end

  local now = sys.ticks()
  local in_view = netshares.under(where) ~= nil or net.seen ~= nil
                  or #net.servers > 0
  local every = (in_view and NET_FAST or NET_SLOW) * counter_hz

  if now - net.asked_at < every then return changed end

  net.asked_at = now
  net.asks = net.asks + 1

  local list = fs.share_status()

  if not list then return changed end

  net.status = list
  net.served = list.served

  local listing = fs.list(netshares.ROOT) or {}

  --
  -- What was remembered, read again only when something about the
  -- servers changed - a connect, a forget - rather than every second.
  --
  local quick = net_key(netshares.servers(list, listing, nil, {}))

  if net.recent == nil or quick ~= net.quick then
    net.recent = (prefs.read(netshares.PREFS) or {}).recent or {}
    net.quick = quick
  end

  --
  -- **What is on the network** (`docs/sharing.md` N11d): the SMB servers
  -- `/Discovery` has heard of, asked with this pass - answered at once from
  -- what `mdnsd` keeps, and keeping it asking - never in a paint.
  --
  local discovered, screens = {}, {}

  local function heard(kind, into)
    if not mdns.browse(kind) then return end

    for _, d in ipairs(mdns.instances(kind)) do
      if d.address then
        into[#into + 1] = { name = d.name, host = d.host, port = d.port, model = d.model,
                            address = ipv4.text(d.address) }
      end
    end
  end

  -- Files, and - for the Network view's cards - screens (`docs/network.html`).
  heard("_smb._tcp", discovered)
  heard("_rfb._tcp", screens)

  local was_here = net.here and net.here.state
  local servers = netshares.servers(list, listing, function(label)
    return fs.list(netshares.ROOT .. "/" .. label) or {}
  end, net.recent, discovered, screens)
  local key = net_key(servers)

  net.servers = servers

  if key ~= net.key then
    local before = net.shares

    net.key = key
    net.shares = {}

    for _, sv in ipairs(servers) do
      for _, sh in ipairs(sv.shares) do net.shares[sh.path] = true end
    end

    places.items, place_by_id = place_items()
    mark_place(where)
    net_told()
    changed = true

    -- Opened Connect to Server from here: the share that has just appeared
    -- is gone to, as the drawing's Connect opens it.
    if net.awaiting then
      for path in pairs(net.shares) do
        if not before[path] then
          net.awaiting = false
          visit(path)
          break
        end
      end
    end
  end

  -- The folder's server back: the folder read again, fresh.
  local label = netshares.under(where)
  local s = (label and label ~= "") and netshares.find(servers, label) or nil
  local state = s and s.rec and s.rec.state

  if was_here == "away" and state == "connected" then
    print("tracker: back: " .. tostring(s.name))
    show(where)
    changed = true
  end

  -- What a share shown has read, a second at a time.
  local _, share = netshares.under(where)

  if share and share ~= "" and state == "connected" then
    local dev = fs.read(netshares.ROOT .. "/" .. label .. "/" .. share .. "/.device")
    local bytes = type(dev) == "table" and dev.read_bytes or nil

    if bytes and net.read_bytes and now > net.read_at then
      net.rate = (bytes - net.read_bytes) * counter_hz // (now - net.read_at)
    else
      net.rate = 0
    end

    net.read_bytes, net.read_at = bytes, now
  else
    net.rate, net.read_bytes = 0, nil
  end

  if net_view() then changed = true end

  --
  -- **What this clock costs, said**: how many times smbfs answered STATUS -
  -- counted by smbfs, where the asking arrives, whoever in this window
  -- asked - against how many times the window was painted, every five
  -- seconds while a share is in view. The display harness holds them
  -- apart, so asking from a paint would be seen (`testing.md` 18.412).
  --
  if netshares.under(where) and now - net.told_at >= 5 * counter_hz then
    if net.told_at > 0 and net.served and net.served_then then
      print(("tracker: smbfs answered %d status asks in %d paints over %d s"):format(
            net.served - net.served_then, net.paints,
            (now - net.told_at) // counter_hz))
    end

    net.told_at, net.asks, net.paints = now, 0, 0
    net.served_then = net.served
  end

  return changed
end

--
-- **A job under way, and then a query** (`watch_job`, above): a pass looks at
-- the one, then asks the other - and while a job runs, the window comes
-- round often enough to move its bar. And the network, on its own clock.
--
local query_frame

function win:on_frame()
  local moved = watch_job()
  local asked_moved = query_frame()
  local net_moved = net_frame()

  if job then
    win.poll_wait_ticks = math.min(win.poll_wait_ticks or JOB_WAIT, JOB_WAIT)
  end

  return moved or asked_moved or net_moved
end

function query_frame()
  if not asked then
    win.poll_wait_ticks = nil
    return false
  end

  win.poll_wait_ticks = QUERY_WAIT

  local now = sys.ticks()

  if now - asked_at < ask_every then return false end

  asked_at = now

  local paths = fs.query(where, { [asked.field] = asked.value })

  if not paths then return false end

  -- Rebuilt only when the *set* changed, so a query that is answering the
  -- same thing costs a message and no repaint.
  if #paths == #found then
    local same = true

    for i, path in ipairs(paths) do
      if found[i] == nil or found[i].path ~= path then same = false break end
    end

    if same then return false end
  end

  local keep = asked

  run_query(keep.field .. ":" .. keep.value)

  return true
end

local function do_open()
  if not chosen() then status.text = "nothing is selected" return end

  open_selected()
end

-- Edit, beside Open: a Lua file opens by running now, and this is the way to
-- change one. Whatever handles the file's type - the IDE, for a `.lua` - and
-- Text Editor for anything nothing claims.
local function do_edit()
  local e = chosen()

  if not e then status.text = "nothing is selected" return end

  if e.kind == "directory" or e.kind == "launcher" then
    status.text = e.name .. ": not a file to edit"
    return
  end

  local program = types.opener(path_of(e)) or "texteditor"
  local ok, why = fs.send("/Running/wm", { type = "launch", program = program,
                                       args = files.quote(path_of(e)) })

  status.text = ok and ("editing " .. e.name .. " in " .. program)
                or ("could not edit it: " .. tostring(why))
end

local function sort_on(key)
  if sort_by == key then reversed = not reversed else sort_by, reversed = key, false end
end

--
-- The View menu, worked out when it opens rather than when the window is
-- made, because every row of it says what is in force: which layout, which
-- column the listing is sorted on, and how big the icons are. A list built
-- once would show how things were the moment Tracker started.
--
-- The sizes are only offered in icon view, since a list has no icons in it
-- and a menu that offers a choice which changes nothing is worse than one
-- that does not offer it.
--
function view_menu()
  local sorts = {}

  for _, s in ipairs{ { "Name", "name" }, { "Size", "size" },
                      { "Kind", "kind" }, { "Date Modified", "modified" } } do
    sorts[#sorts + 1] = { text = s[1], mark = (sort_by == s[2]),
                          on_choose = function() sort_on(s[2]) end }
  end

  local items = {
    { text = "Icons", mark = (mode == "icons"),
      on_choose = function() mode, scroll = "icons", 1 end },
    { text = "List", mark = (mode == "list"),
      on_choose = function() mode, scroll = "list", 1 end },
    { separator = true },
    { text = "Sort By", submenu = sorts },
  }

  if mode == "icons" then
    items[#items + 1] = { separator = true }

    for _, it in ipairs(icons:items()) do items[#items + 1] = it end
  end

  return items
end

--------------------------------------------------------------------------
-- The menu bar.
--
-- Added after the actions it names, because a menu is a list of functions
-- and the functions have to exist. Its position is the top of the window;
-- where it sits in the view tree does not decide where it is drawn.
--------------------------------------------------------------------------

--
-- **One header instead of a menu bar, a toolbar and a trail.**
--
-- Diego, 23 September 2026, with GNOME's Files beside it: "right now is too
-- complicated. i want to simplify it like the one in the image."
-- `docs/tracker2.html` is what was drawn and `roadmap.md` 5zg the
-- agreement.
--
-- **Nothing was deleted.** Three menus of twenty items became one `...`
-- menu of the same twenty, in the same order, with the same marks - and
-- every one of them was already on the right button too. What changed is
-- how much of the window is spent saying so: a menu bar, a row of buttons
-- and a trail of every path segment were three bands of chrome above the
-- files, and they are one band now.
--
-- The trail is the part worth arguing about and it is the part that gains
-- most. It was a row of clickable segments across the whole width, which on
-- `Drives > Kingston DataTraveler > KOSMOS HOME > photos` is most of a line
-- for something looked at once a minute. It is a button saying where you
-- are, and pressing it opens the same segments as a menu.
--
local more_items = {
  { text = "New Window",  on_choose = function()
      fs.send("/Running/wm", { type = "launch", program = "tracker",
                               args = files.quote(where) })
    end },
  { text = "New Folder",  on_choose = function() new_folder() end },
  { separator = true },
  { text = "Open",        on_choose = do_open },
  { text = "Rename",      on_choose = function() do_rename() end },
  { separator = true },
  { text = "Cut",         on_choose = do_cut },
  { text = "Copy",        on_choose = do_copy },
  { text = "Paste",       on_choose = do_paste },
  { text = "Select All",  on_choose = select_all },
  { separator = true },
  { text = "Move to Trash", on_choose = function() delete_selected() end },
  { text = "Empty Trash", on_choose = function() empty_trash() end },
  { separator = true },
  { text = "Refresh",     on_choose = function() refresh_places() show(where) end },
}

-- **Connect to Server...**, when this machine has an SMB client - where the
-- drawing puts it beside the Network group's link.
if net.on then
  table.insert(more_items, #more_items,
               { text = "Connect to Server\u{2026}",
                 on_choose = function() open_connect() end })
  table.insert(more_items, #more_items, { separator = true })
end

--
-- The `...` menu: everything File and Go held, in the order they held it.
-- View is a button of its own beside it, because its rows carry marks and
-- are asked for far more often than Empty Trash.
--
function more_menu()
  local out = {}

  for _, it in ipairs(more_items) do out[#out + 1] = it end

  return out
end

--
-- Where a place went, in the window, for the display harness - which clicks
-- it and right-clicks it, and would otherwise count rows it cannot see: a
-- new place comes after a hairline, not at a fixed row. A drop and a Pin
-- both say it.
--
local function announce_place(text)
  for id, it in pairs(place_by_id) do
    if it.place and it.name == text then
      local y, pitch = places:row_of(id)

      if y then
        print(("tracker: place %s at %d"):format(text,
                                                 places.y + y + pitch // 2))
      end
    end
  end
end

--
-- **Write a place**: the file in `/Home/Places`, given the next `order` so
-- places are listed as they were pinned. What a drop and a Pin share.
--
local function write_place(name, attrs)
  files.make_folder(placelib.DIR)

  attrs.order = placelib.next_order(placelib.read(fs))

  local file = files.join(placelib.DIR, name)
  local ok, why = fs.write(file, "")

  if ok then ok, why = fs.setattr(file, attrs) end

  refresh_places()

  if ok then announce_place(name) end

  return ok, why
end

--------------------------------------------------------------------------
-- The right click (`roadmap.md` 6za, `docs/rightclick.html`).
--
-- `/Kosmos/Libraries/filemenu.lua` decides what is offered on what; this
-- says what each item does, because the doing is Tracker's - the selection,
-- the clipboard and the window are here.
--------------------------------------------------------------------------

--
-- **Pin to sidebar**: a place, as a drop on the sidebar makes one, named
-- after the folder - a second `roms` is `roms 2` - and listed after the
-- others, in the order pinned. **Unpin** takes the place and never the
-- folder, into the Trash like every other removal here, so the wrong one is
-- one drag back.
--
local function pin(path)
  local attrs, why = placelib.from_path(path, side.volumes(true))

  if not attrs then
    status.text = tostring(why)
    return
  end

  local list = placelib.read(fs)

  if placelib.find(list, path, side.volumes()) then
    status.text = path .. " is in the sidebar already"
    return
  end

  local name, taken = files.free_name(placelib.DIR, placelib.suggest(path))

  if not name then
    status.text = tostring(taken)
    return
  end

  local ok, err = write_place(name, attrs)

  status.text = ok and (name .. " is in the sidebar")
                or ("could not pin it: " .. tostring(err))
end

local function unpin_place(p)
  local name, why = files.free_name(files.TRASH, p.name)
  local ok = false

  if name then
    ok, why = files.move(p.file, files.join(files.TRASH, name))
  end

  status.text = ok and (p.name .. " is out of the sidebar, and in the Trash")
                or ("could not unpin it: " .. tostring(why))

  refresh_places()
end

local function unpin(path)
  local p = placelib.find(placelib.read(fs), path, side.volumes())

  if p then unpin_place(p) else status.text = path .. " is not pinned" end
end

--
-- **Info**, a window of its own for each time it is asked: one path, or
-- several one a line.
--
local function open_info(paths)
  local ok, why = fs.send("/Running/wm", { type = "launch", program = "info",
                                       args = files.line(paths) })

  if not ok then status.text = "could not open Info: " .. tostring(why) end
end

--
-- The kit's menu items from the decisions: each id to what it does here,
-- the icon sizes put where the decisions left room for them, and anything
-- with nothing to do drawn dim rather than left to do nothing.
--
local function menu_of(items, act)
  local out = {}

  for _, it in ipairs(items or {}) do
    if it.separator then
      out[#out + 1] = { separator = true }
    elseif it.id == "icon_sizes" then
      for _, size in ipairs(icons:items()) do out[#out + 1] = size end
    elseif it.submenu then
      -- Open with: each row opens the file in its program, this once.
      local sub = {}

      for _, one in ipairs(it.submenu) do
        local fn = act[one.id]

        sub[#sub + 1] = { text = one.text, hint = one.hint,
                          disabled = (not fn) or nil,
                          on_choose = fn and function() fn(one.program) end }
      end

      out[#out + 1] = { text = it.text, submenu = sub }
    else
      local fn = act[it.id]

      out[#out + 1] = { text = it.text, hint = it.hint,
                        disabled = (it.off or not fn) or nil,
                        on_choose = fn }
    end
  end

  return out
end

--
-- The window's right click: on `e`, which is selected by now, or on nothing
-- at all. At the screen position `sx`, `sy`.
--
function context_menu(e, sx, sy)
  local chosen_now = e and marked_entries(rows.shown) or {}
  local t

  if not e then
    t = { what = "space", here = where:match("([^/]+)$"),
          root = (where == "/"),
          paste = (clipboard ~= nil and #clipboard > 0),
          icons = (mode == "icons") }
  elseif #chosen_now > 1 then
    t = { what = "several", count = #chosen_now,
          in_trash = files.in_trash(path_of(e)) }
  else
    local path = path_of(e)

    t = { what = filemenu.what_of(e, path, files.TRASH), name = e.name,
          in_trash = files.in_trash(path) and path ~= files.TRASH }

    if t.what == "folder" then
      t.pinned = placelib.find(placelib.read(fs), path, side.volumes()) ~= nil
    elseif t.what == "zip" then
      local _, name = zip_folder(path)

      t.stem = name
    elseif t.what == "file" or t.what == "lua" then
      local program = types.opener(path, e.attrs)

      t.opener = program and types.app_name(program)

      -- Every application that opens it, the default first (`roadmap.md`
      -- 6z) - the one a person chose for the type, when they have.
      local kind = types.kind_of(path, e.attrs)
      local list = kind and types.openers(kind) or {}

      t.with = {}

      if program then t.with[1] = { program = program, name = t.opener } end

      for _, one in ipairs(list) do
        if one ~= program then
          t.with[#t.with + 1] = { program = one, name = types.app_name(one) }
        end
      end
    end
  end

  local function selected_paths()
    local out = {}

    for _, one in ipairs(marked_entries(rows.shown)) do
      out[#out + 1] = path_of(one)
    end

    return out
  end

  local act = {
    open = function() open_selected() end,
    edit = function()
      if e and e.kind == "launcher" then
        local ok, why = fs.send("/Running/wm", {
          type = "launch", program = "/Kosmos/Apps/launcheredit.lua",
          args = files.quote(path_of(e)) })

        status.text = ok and ("editing " .. e.name)
                      or ("could not open it: " .. tostring(why))
      else
        do_edit()
      end
    end,
    rename = function() do_rename() end,
    cut = function() do_cut() end,
    copy = function() do_copy() end,
    paste = function() do_paste() end,
    delete = function() delete_selected() end,
    empty_trash = function() empty_trash() end,
    new_folder = function() new_folder() end,
    select_all = function() select_all() end,
    refresh = function() refresh_places() show(where) end,
    pin = e and function() pin(path_of(e)) end,
    unpin = e and function() unpin(path_of(e)) end,
    info = function()
      open_info(e and selected_paths() or { where })
    end,
    compress = function() compress_paths(selected_paths()) end,
    extract = e and function() extract_zip(path_of(e)) end,
    -- In the program chosen from Open with, this once.
    open_with = e and function(program)
      local ok, why = fs.send("/Running/wm", { type = "launch",
                                               program = program,
                                               args = files.quote(path_of(e)) })

      status.text = ok and ("opened " .. e.name .. " in "
                            .. types.app_name(program))
                    or ("could not open it: " .. tostring(why))
      win.dirty = true
    end,
  }

  win:open_menu(sx, sy, menu_of(filemenu.items(t), act))
end

--
-- The sidebar's right click, on the row `it` - a place, the Trash, a drive,
-- or one of the folders every home has.
--
function place_menu(it, sx, sy)
  local t

  if it.place then
    t = { what = "place" }
  elseif it.path == files.TRASH then
    t = { what = "trash" }
  elseif it.icon == "drive" then
    t = { what = "drive", pinned = it.path ~= nil and placelib.find(
            placelib.read(fs), it.path, side.volumes()) ~= nil }
  else
    t = { what = "builtin" }
  end

  local act = {
    open = it.path and function() visit(it.path) end,
    info = it.path and function() open_info({ it.path }) end,
    empty_trash = function() empty_trash() end,
    unpin = function()
      if it.place then unpin_place(it.place) else unpin(it.path) end
    end,
    pin = it.path and function() pin(it.path) end,
  }

  win:open_menu(sx, sy, menu_of(filemenu.items(t), act))
end

--
-- Where you are, as a menu: every segment of the path, innermost last, each
-- one a place to go back to. The same list the trail drew across the window.
--
function trail_menu()
  local out, at = {}, where

  while true do
    -- A copy per item: `at` is reassigned every turn of the loop, so a
    -- closure over it would send every segment to the last one.
    local step = at

    table.insert(out, 1, { text = (step == "/") and "/" or last_part(step),
                           mark = (step == where),
                           on_choose = function() visit(step) end })

    if at == "/" then break end

    local up = files.parent(at)

    if up == at then break end

    at = up
  end

  return out
end


-- The one widget the desktop is made of, and on the desktop it is the whole
-- window: no insets, because there is no frame to be inset from.
if backdrop then
  rows.x, rows.y, rows.w, rows.h = 0, 0, W, H

  -- And again whenever the window manager changes it, which it does when
  -- the strip across the top starts after the desktop, or goes away.
  function win:on_resize(w, h)
    rows.x, rows.y, rows.w, rows.h = 0, 0, w, h
  end
end

--
-- Enter commits the rename; an empty name or the same name is a no.
--
-- `fs.send` with a `rename` type, and if the filesystem has no such
-- operation the message says so rather than this pretending it worked.
--
--
-- **A place being named**, when a drop on the sidebar asked. Refused with a
-- sentence for the same reasons a rename is, and for one of its own: a name
-- already in Places.
--
local function name_place(field, text)
  local attrs = place_pending

  place_pending = nil
  field.text = ""
  field.hidden = true

  text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")

  if text == "" then
    status.text = "no place made"
    return
  end

  if text:find("/") then
    status.text = "A name can't contain /"
    return
  end

  local file = files.join(placelib.DIR, text)

  if fs.getattr(file) then
    status.text = text .. " is already in Places"
    return
  end

  local ok, why = write_place(text, attrs)

  status.text = ok and (text .. " is in Places")
                or ("could not make it: " .. tostring(why))
end

function rename_field:on_enter(text)
  if place_pending then return name_place(self, text) end

  local from = rename_of

  rename_of = nil
  self.text = ""
  self.hidden = true

  if not from then return end

  text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")

  if text == "" or text == from then
    status.text = "not renamed"
    return
  end

  if text:find("/") then
    status.text = "A name can't contain /"
    return
  end

  -- Its own name in another case is not another file: names are found
  -- whatever their case, so `notes.txt` to `Notes.txt` is a respelling.
  if text:lower() ~= from:lower() and fs.getattr(files.join(where, text)) then
    status.text = text .. " already exists"
    return
  end

  local ok, why = fs.send(files.join(where, from),
                          { type = "rename", to = text })

  if ok then
    show(where)
    marked = { [text] = true }
    status.text = from .. " is now " .. text
  else
    status.text = "rename: " .. tostring(why)
  end
end

--
-- What became of a drag that left this window.
--
-- The destination did the moving and this is the only way to hear about
-- it: the files are gone from here and nothing else would say so. A window
-- that showed a file it no longer has is a file manager that lies, and it
-- lies until you happen to press Refresh.
--
function win:on_dropped(ok, count, err)
  dragged = nil

  --
  -- **A drop on this window's own Places is not a move**, and the answer it
  -- sends back says nothing moved - which is true, and arrived after the
  -- drop handler asked for the place's name, so the prompt was replaced by
  -- "nothing moved" at the moment somebody was reading it. Photographed on
  -- 18 September. While a place is being named, the prompt stands.
  --
  if place_pending then return end

  if ok and count > 0 then
    show(where)
    status.text = ("moved %d item%s"):format(count, count == 1 and "" or "s")
  elseif ok then
    status.text = "nothing moved"
  else
    -- Refreshed even so. A drop that moved four of six and then failed has
    -- still changed this directory.
    show(where)
    status.text = tostring(err or "the drop was refused")
  end
end

--
-- **Added in the order the keyboard should meet them**: the files first,
-- so arrows move among them from the start; then the places, the
-- sidebar's head and the header. And in the order they are drawn: the
-- grounds under everything, the status line over the pane's foot.
--
chrome(side_ground)
chrome(pane_ground)
win:add(rows)
chrome(banner)
chrome(seen_card)
chrome(machines)
chrome(places)
chrome(side_head)
chrome(header)
chrome(rename_field)
chrome(status)
chrome(count)
chrome(job_bar)
chrome(job_words)
chrome(stop_button)

refresh_places()

-- The sidebar's rows, once, for the display harness, which holds them to
-- the drawing's order (`roadmap.md` 6w).
if not backdrop then
  local names = {}

  for _, it in ipairs(places.items or {}) do
    if it.name and not it.heading and not it.server and not it.accent then
      names[#names + 1] = it.name
    end
  end

  print("tracker: sidebar " .. table.concat(names, ", "))
end

-- **The window first, then the folder.** The first listing waits for its
-- servers, and done here it held the window blank until they answered -
-- twenty seconds once on the M700 (2 December 2026), a frame with nothing
-- in it. Asked on the window's worker now (`show`), so the window draws -
-- the sidebar, the trail, "Opening..." - and takes clicks while the
-- servers answer, however long they take (`docs/nowait.md` N3).
show(where, function()
  if P.zip then extract_zip(P.zip) end
end)

if not backdrop then status.text = "Opening…" end   -- `listing.OPENING`

win:run()
