-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What opens what.
--
-- One table, in one place, so that Tracker, the file panel and anything
-- else that opens a file agree - the alternative is each of them holding an
-- opinion and a `.md` opening in the editor from one and the reader from
-- another.
--
-- **By the type attribute first, and by extension after.** BeOS did this
-- properly: a file's *type* was an attribute of the file, set when it was
-- written and travelling with it, and a separate table mapped a type to its
-- preferred application. A name is a much weaker thing to ask - renaming a
-- file changes what opens it, and a file with no extension has no type at
-- all.
--
-- The disk and the ramfs both keep attributes, and `kind_of` reads `type`
-- before it looks at a name. Some files are written with one: a launcher
-- says `launcher` (`launcher` at the prompt, the launcher editor, Tracker's
-- drives) and a favorite says `favorite` (`favorites.lua`). A picture, a
-- document or a film is still written without one, and the extension is
-- what answers for those.

local filetypes = {}

--
-- **What opens what, from the applications themselves** (`roadmap.md` 6z,
-- `docs/rightclick.html`). Each says it in its header - `-- kosmos: opens
-- png jpg jpeg` - as it says its icon; the store serving it reports the
-- words (`opens`), and this gathers them from where applications live. The
-- table this used to be, written by hand, is gone: it said `.wav` opened in
-- Play, which plays films, and nothing at all for a Doom level or a
-- cartridge that Doom and the Super Nintendo open.
--
-- `/Kosmos/Programs` as well as `/Kosmos/Apps`: Play is a program and opens
-- a film in a window of its own. And `/Home/Apps`, where an application is
-- installed - Doom, which opens a WAD (`docs/elf.md` step 5).
--
-- **A launcher** is a type too - `kind_of` says so from its attributes - and
-- the launcher editor opens it for editing; *starting* one is what Tracker
-- and the Deskbar do before they ever ask here.
--
filetypes.STORES = { "/Kosmos/Apps", "/Kosmos/Programs" }   -- then /Home/Apps

--
-- **A person's choice for a type**, where more than one application opens it
-- - written only when it differs from the default, so a home carried to
-- another machine takes its choices and nothing else. One setting, shown in
-- Preferences' File types and in Info; Open with in a right click is for
-- that once and changes nothing.
--
filetypes.CHOICES = "filetypes"           -- as the settings kit names it

-- The settings kit's whole-file read and write: what the choices are kept
-- with unless a test hands its own.
local function kit_read(name)
  return (use("/Kosmos/Libraries/prefs.lua").read(name))
end

local function kit_write(name, t)
  return use("/Kosmos/Libraries/prefs.lua").write(name, t)
end

--
-- **Which comes first, where two of the applications Kosmos ships open one
-- type** - said here, once, rather than left to the order of their names,
-- which put Reader before Text Editor for `.md`. A Markdown document opens
-- where it is written, and Reader, which shows the guides, is in Open with
-- (`roadmap.md` 6zs, agreed on 28 September). A person's own choice still
-- comes before this. Songs and films open in their players before Preview.
--
filetypes.PREFERRED = { md = "preview", docx = "preview", zip = "tracker", txt = "texteditor", conf = "texteditor",
                        mp3 = "music", wav = "music", mp4 = "video", m4v = "video", mov = "video" }

--
-- Type -> the programs that open it, the default first: the ones in
-- `/Kosmos/Apps` before the ones in `/Kosmos/Programs`, and in each by name,
-- so the answer never depends on the order anything was found in.
--
-- `store` answers `list` and `getattr`: `fs`, or a table in a test. Made once
-- a process for `fs` - the applications in the image do not change while it
-- runs - and each time for anything else.
--
local gathered = nil

function filetypes.table(store)
  if not store and gathered then return gathered end

  local from = store or fs
  local out = {}
  local apps = filetypes.installed(from)

  local function declared_by(system)
    for _, app in ipairs(apps) do
      if (app.system and true or false) == system then
        for ext in tostring(filetypes.declared(app.source, "opens") or "")
                     :lower():gmatch("[%w_]+") do
          out[ext] = out[ext] or {}
          out[ext][#out[ext] + 1] = app.name
        end
      end
    end
  end

  for _, dir in ipairs(filetypes.STORES) do
    local names = from.list(dir) or {}

    table.sort(names)

    for _, file in ipairs(names) do
      -- A folder here is a system application on the disk, and is read
      -- with the installed ones below (`filetypes.SYSTEM`).
      if not tostring(file):lower():match("%.lua$") then goto next_file end

      local attrs = from.getattr(dir .. "/" .. file) or {}
      local short = tostring(file):gsub("%.lua$", "")

      for _, ext in ipairs(attrs.opens or {}) do
        ext = tostring(ext):lower()
        out[ext] = out[ext] or {}
        out[ext][#out[ext] + 1] = short
      end

      ::next_file::
    end

    -- **Kosmos's own applications on the disk** (`filetypes.SYSTEM`) are
    -- the image's applications' peers - Video moved there from the image at
    -- M6 (`docs/media.md`) and is still what opens a film before Play - so
    -- they come with `/Kosmos/Apps`, before the programs.
    if dir == filetypes.SYSTEM then declared_by(true) end
  end

  -- And what the installed applications open, after the shipped ones:
  -- read from each one's header, since a disk keeps no `opens` of its own.
  declared_by(false)

  for ext, program in pairs(filetypes.PREFERRED) do
    for i, one in ipairs(out[ext] or {}) do
      if one == program and i > 1 then
        table.remove(out[ext], i)
        table.insert(out[ext], 1, program)
        break
      end
    end
  end

  if not store then gathered = out end

  return out
end

-- The programs that open a type, the default first; empty when none does.
function filetypes.openers(ext, store)
  return filetypes.table(store)[tostring(ext or ""):lower()] or {}
end

-- The choices a person has made, `{ mp4 = "play" }`; `read` is the
-- settings kit's.
function filetypes.choices(read)
  local saved = (read or kit_read)(filetypes.CHOICES)

  return type(saved) == "table" and saved or {}
end

--
-- **Every application a person can choose for a type** (Diego, 1 December
-- 2026: "i need to be able to select each extension with what program to
-- be opened", "i want to be able to change every one of it"), as `{
-- program, name, section }`, by name: what the Deskbar can start from
-- `/Kosmos/Apps` (`deskbarmenu.programs`, one answer for both), the
-- applications on the disk (`installed`), and every program that says it
-- opens something - Play, which is a program. `section` is the Deskbar's,
-- so a list of fifty can be offered in its groups.
--
local everyone = nil

function filetypes.applications(store)
  if not store and everyone then return everyone end

  local from = store or fs
  local out, seen = {}, {}

  local function add(program, title, section)
    if not program or program == "" or seen[program] then return end

    seen[program] = true
    out[#out + 1] = { program = program,
                      name = filetypes.app_name(program, title),
                      section = section and section ~= "" and section or "applications" }
  end

  local programs = use("/Kosmos/Libraries/deskbarmenu.lua").programs(from)

  for short, attrs in pairs(programs) do
    add(short, attrs.title, attrs.section)
  end

  for _, app in ipairs(filetypes.installed(from)) do
    local section = filetypes.declared(app.source, "section")

    if section ~= "none" then
      add(app.name, filetypes.declared(app.source, "name"), section)
    end
  end

  -- What opens something is offered whatever its section says - the
  -- launcher editor, Info's peers - since it is already somebody's opener.
  for _, list in pairs(filetypes.table(store)) do
    for _, program in ipairs(list) do add(program, nil, "programs") end
  end

  table.sort(out, function(a, b)
    local x, y = a.name:lower(), b.name:lower()

    if x ~= y then return x < y end

    return a.program < b.program
  end)

  if not store then everyone = out end

  return out
end

-- Whether a program may be chosen for a type: one that says it opens it,
-- or any application at all.
local function choosable(ext, program, store)
  for _, one in ipairs(filetypes.openers(ext, store)) do
    if one == program then return true end
  end

  for _, app in ipairs(filetypes.applications(store)) do
    if app.program == program then return true end
  end

  return false
end

--
-- **Choose what opens a type**: written when it is not the default and
-- taken out when it is, as every setting here is kept. Any application
-- may be chosen, whether or not it says it opens the type - the person
-- knows what they want a file opened in. Nil, or the default, takes the
-- choice out (`reset`). False and why for a program that is not an
-- application here.
--
function filetypes.choose(ext, program, store, read, write)
  read, write = read or kit_read, write or kit_write
  ext = tostring(ext or ""):lower()

  local list = filetypes.openers(ext, store)

  if program == "" then program = nil end

  if program ~= nil and not choosable(ext, program, store) then
    return nil, ("%s is not an application"):format(tostring(program))
  end

  local saved = filetypes.choices(read)

  saved[ext] = (program ~= list[1]) and program or nil

  return write(filetypes.CHOICES, saved)
end

-- Back to what opens a type by default.
function filetypes.reset(ext, store, read, write)
  return filetypes.choose(ext, nil, store, read, write)
end

-- What opens a type now: the person's choice while it can still be made,
-- else the default; nil when nothing does.
function filetypes.current(ext, store, read)
  ext = tostring(ext or ""):lower()

  local chosen = filetypes.choices(read)[ext]

  if chosen and choosable(ext, chosen, store) then return chosen end

  return filetypes.openers(ext, store)[1]
end

-- What a path is, as a type name rather than a program.
function filetypes.kind_of(path, attrs)
  -- The attribute wins when there is one, because it was set by whoever
  -- wrote the file and a name is only a guess about it. Launchers and
  -- favorites are written with one; most files are not yet, and fall
  -- through to their extension below.
  if attrs and attrs.type then return attrs.type end

  --
  -- And a launcher is one, whoever wrote it.
  --
  -- `kind` is what the node *is* - file, directory, launcher - and for a
  -- launcher that is also the whole of what it is worth saying. Reading it
  -- here as well as `type` means every launcher already on a disk is a
  -- launcher to this function without anybody rewriting its attributes:
  -- there were thirty-eight of them on the first machine this ran on, and a
  -- migration to teach them a word they already knew would have been work
  -- for nothing.
  --
  -- New ones set `type` too, so the general branch above stays the one that
  -- matters and this is only the floor under it.
  --
  if attrs and attrs.kind == "launcher" then return "launcher" end

  local name = tostring(path):match("([^/]+)$") or ""

  -- A leading dot is not an extension. `.appearance` is a settings file
  -- whose whole name happens to start with one, and reading it as a file
  -- of type "appearance" put a type in Tracker's Kind column that nothing
  -- in the system has ever heard of.
  local ext = name:sub(2):match("%.([%w]+)$")

  return ext and ext:lower() or nil
end

--
-- Which program opens a path, or nil if nothing claims it.
--
-- Tracker has always called this and this file has never had it, so opening
-- a file from the file manager failed on the call rather than on the answer:
-- `types.opener(full)` on a nil field, every time, for every file. Nothing
-- caught it because nothing tests opening a file from Tracker - the display
-- harness starts applications from the Deskbar, which goes a different way.
--
-- Thin on purpose. `kind_of` already decides what a file *is*, attribute
-- first and extension second, and this is only the lookup from that to a
-- program name. Keeping them apart is what lets the type come from an
-- attribute later without this function changing at all.
--
--
-- **What a kind of file is called**, for Info's line under the name and the
-- File types page that 6z draws: the words a person would use, not the
-- extension read aloud. An extension with no words here is named by itself
-- - "SFC file" - which is honest and never wrong.
--
filetypes.names = {
  lua = "Lua source", txt = "Text", md = "Note", conf = "Settings", log = "Log",
  pdf = "PDF document", html = "Web page", write = "Kosmos Write document",
  mhtml = "Web page, complete", mht = "Web page, complete",
  png = "Picture", jpg = "Photograph", jpeg = "Photograph",
  gif = "GIF picture", webp = "WebP picture", svg = "SVG drawing",
  mp3 = "Song", wav = "Sound", mp4 = "Film",
  wad = "Doom level", sfc = "Super Nintendo cartridge",
  smc = "Super Nintendo cartridge", zip = "Archive", theme = "Look",
  scene = "Cafesa3D scene", gltf = "3D scene", glb = "3D scene",
  favorite = "Favorite", htm = "Web page", automation = "Automation",
  package = "Package", apk = "Android application",
  exe = "Windows program", msi = "Windows installer",
  flac = "Song", m4a = "Song", ogg = "Song", oga = "Song", opus = "Song",
  aif = "Sound", aiff = "Sound",
  m4v = "Film", mov = "Film", webm = "Film", mkv = "Film",
}

function filetypes.describe(path, attrs)
  attrs = attrs or {}

  if attrs.kind == "directory" then return "Folder" end
  if attrs.kind == "launcher" then return "Launcher" end
  if attrs.kind == "service" then return "Service" end

  -- A person's note in `/Home/Deskbar` that takes a shipped item out of the
  -- menu (`roadmap.md` 6zd), said as what it is: deleting it brings the
  -- item back, and Tracker is where somebody would look for why it went.
  if attrs.kind == "hidden" then return "Hidden from the Deskbar's menu" end
  if attrs.kind == "kit" then return "Kit, part of the system" end
  if attrs.kind == "application" then return "Application" end
  if attrs.kind == "program" then return "Program" end

  local ext = filetypes.kind_of(path, attrs)

  if not ext then return "File" end

  return filetypes.names[ext] or (ext:upper() .. " file")
end

--
-- **The File types page** (`roadmap.md` 6z, `docs/rightclick.html`): every
-- type the system knows, as Preferences' rows, in the drawing's groups -
-- each type's name, its extension in a column of its own, and at the right
-- what opens it, which the person can change for every one of them (Diego,
-- 1 December 2026: "some are already set by default but i want to be able
-- to change every one of it"). A type nothing opens is listed too, opening
-- in nothing until somebody chooses.
--
-- A row's choices are the applications that say they open the type, the
-- default first, and then every other application (`offered` says where
-- the first part ends); Preferences shows the second part under Other, in
-- the Deskbar's sections. A row whose choice differs from the default
-- names the default under it, and takes the choice out with `reset`.
--
-- Two spellings of one type - `.jpg` and `.jpeg`, a cartridge's two - share
-- a row (`SPELLINGS`), and a choice in it is made for both.
--
-- `filter` keeps the rows whose type, name, or what opens them has it in
-- them, for the page's Find field. The rows are Preferences' own shape,
-- with a `tag` and a `get` and `set` that read and make the choice through
-- `current` and `choose` rather than a key written by hand.
--
filetypes.GROUPS = {
  { "Documents", { "txt", "md", "write", "pdf", "html", "htm", "mhtml", "mht", "lua", "conf", "log" } },
  { "Pictures", { "png", "jpg", "jpeg", "gif", "webp", "svg" } },
  { "Sound and film", { "mp3", "flac", "m4a", "wav", "aif", "aiff", "ogg", "oga", "opus",
                       "mp4", "m4v", "mov", "webm", "mkv" } },
  { "Games", { "wad", "sfc", "smc" } },
  { "Kosmos", { "zip", "launcher", "favorite", "automation", "package", "apk", "exe", "msi" } },
}

-- The second spelling of a type, and the first it shares a row with.
filetypes.SPELLINGS = { jpeg = "jpg", htm = "html", mht = "mhtml", smc = "sfc",
                        aif = "aiff", oga = "ogg" }

-- What only a sentence says about a type: opening a Lua file runs it.
local TOLD = {
  lua = "Opening runs it; Edit uses this",
  launcher = "Opening starts it; Edit uses this",
  zip = "Opening extracts it",
  automation = "Opening runs it",
  package = "Opening shows it in Packages",
  apk = "Opening asks to install it in Android",
  exe = "Opening asks to run it in Windows",
  msi = "Opening asks to install it in Windows",
}

-- Every type the page lists: what something opens, what a group names and
-- what has a name of its own.
local function known_types(all)
  local out, seen = {}, {}

  local function add(ext)
    if not seen[ext] then seen[ext] = true out[#out + 1] = ext end
  end

  for ext in pairs(all) do add(ext) end
  for _, g in ipairs(filetypes.GROUPS) do
    for _, ext in ipairs(g[2]) do add(ext) end
  end
  for ext in pairs(filetypes.names) do add(ext) end

  return seen
end

function filetypes.page(store, read, filter)
  local all = filetypes.table(store)
  local apps = filetypes.applications(store)
  local known = known_types(all)
  local placed, out = {}, {}
  local want = filter and tostring(filter):lower():gsub("^%s*%.?", "")
                                            :gsub("%s+$", "") or ""

  local name_of = {}

  for _, app in ipairs(apps) do name_of[app.program] = app.name end

  local function called(program)
    return name_of[program] or filetypes.app_name(program)
  end

  local function row(ext)
    local list = all[ext] or {}
    local default = list[1] or ""
    local keys = { ext }
    local choices, mine = {}, {}

    if #list == 0 then choices[1] = { "", "None" } end

    for _, program in ipairs(list) do
      choices[#choices + 1] = { program, called(program) }
      mine[program] = true
    end

    local offered = #choices

    for _, app in ipairs(apps) do
      if not mine[app.program] then
        choices[#choices + 1] = { app.program, app.name, section = app.section }
      end
    end

    local r = {
      category = "filetypes", tag = "." .. ext, keys = keys,
      label = filetypes.names[ext] or (ext:upper() .. " file"),
      kind = "choice", file = filetypes.CHOICES, key = ext,
      default = default, default_name = list[1] and called(list[1]) or "None",
      choices = choices, offered = offered, openers = list,
    }

    r.current = filetypes.current(ext, store, read) or ""
    r.value = r.current
    r.changed = r.current ~= default

    r.get = function(rd) return filetypes.current(ext, store, rd) or "" end

    r.set = function(program)
      for _, k in ipairs(keys) do
        local ok, why = filetypes.choose(k, program, store, read)

        if not ok then return nil, why end
      end

      return true
    end

    r.reset = function() return r.set(nil) end

    return r
  end

  local function wanted(r)
    if want == "" then return true end

    local words = { r.label:lower() }

    for _, k in ipairs(r.keys) do words[#words + 1] = k end
    for _, p in ipairs(r.openers) do words[#words + 1] = called(p):lower() end
    if r.current ~= "" then words[#words + 1] = called(r.current):lower() end

    for _, w in ipairs(words) do
      if w:find(want, 1, true) then return true end
    end

    return false
  end

  local function finish(r)
    local lines = {}

    if #r.keys > 1 then
      local also = {}

      for i = 2, #r.keys do also[#also + 1] = "." .. r.keys[i] end

      lines[#lines + 1] = "Also " .. table.concat(also, ", ")
    end

    lines[#lines + 1] = TOLD[r.key]

    -- A changed row says so, by naming what it would otherwise be.
    if r.changed then lines[#lines + 1] = "Default: " .. r.default_name end

    r.note = (#lines > 0) and table.concat(lines, " · ") or nil

    return r
  end

  local rows_of = {}

  local function group(name, exts)
    local rows = {}

    for _, ext in ipairs(exts) do
      local first = filetypes.SPELLINGS[ext]

      if known[ext] and not placed[ext] then
        placed[ext] = true

        if first and rows_of[first] then
          local keys = rows_of[first].keys

          keys[#keys + 1] = ext
        else
          local r = row(ext)

          rows_of[ext] = r
          rows[#rows + 1] = r
        end
      end
    end

    local kept = {}

    for _, r in ipairs(rows) do
      if wanted(r) then kept[#kept + 1] = finish(r) end
    end

    for _, r in ipairs(kept) do r.group = name end

    if #kept > 0 then out[#out + 1] = { name = name, items = kept } end
  end

  for _, g in ipairs(filetypes.GROUPS) do group(g[1], g[2]) end

  -- Whatever else is known that no group names, last.
  local rest = {}

  for ext in pairs(known) do
    if not placed[ext] then rest[#rest + 1] = ext end
  end

  table.sort(rest)
  group("Other", rest)

  return out
end

--
-- **An opener by the name its window has**, for the right click's "Open -
-- Video" and Info's "Opens with". A program's name is a file's, and `pdfview`
-- is not what anybody calls it. 6z replaces this with what each
-- application says of itself in its header.
--
local APP_NAMES = {
  texteditor = "Text Editor", ide = "Kosmos IDE",
  photo = "Photo Viewer", pdfview = "PDF Viewer",
  video = "Video", writer = "Kosmos Write", browser = "Browser", music = "Music", play = "Play",
  launcheredit = "Launcher editor", terminal = "Terminal",
  snes = "Super Nintendo", doom = "Doom",
}

-- `title`, when the caller has it, is what the application's header says
-- it is called (`kosmos: name`), and wins over a name made from its file.
function filetypes.app_name(program, title)
  program = tostring(program or "")

  return APP_NAMES[program]
         or (title and title ~= "" and tostring(title))
         or (program:sub(1, 1):upper() .. program:sub(2))
end

-- The person's choice first, while it is still an application here - read
-- from the file each time, so a choice made in Preferences is what the
-- next file opened opens in - and the default after.
function filetypes.opener(path, attrs, store, read)
  local kind = filetypes.kind_of(path, attrs)

  return kind and filetypes.current(kind, store, read) or nil
end

--
-- **What a program declares about itself**, in its opening comment block:
-- `kosmos: application`, for one, means it draws a window.
--
-- The rule `/bin`'s server reads, and it has to be the same rule or a program
-- would be an application in the Deskbar and a console program in Tracker
-- (`user/servers/binfs.c`): the block is every line from the top that is
-- empty or begins with `--`, and it ends at the first that is neither - so
-- the same words in a string further down declare nothing.
--
function filetypes.declares(source, word)
  for line in (tostring(source or "") .. "\n"):gmatch("(.-)\n") do
    if line ~= "" and line:sub(1, 2) ~= "--" then
      return false
    end

    if line:match("kosmos:%s*(%a+)") == word then
      return true
    end
  end

  return false
end

--
-- **What a program's header says after a word**: `declared(source,
-- "section")` is `demos` for Doom, or nil - the rest of that `kosmos:` line,
-- by the rule above, for a program no store has read for us: one installed
-- in `/Home/Apps`, which a disk holds as a plain file.
--
function filetypes.declared(source, word)
  for line in (tostring(source or "") .. "\n"):gmatch("(.-)\n") do
    if line ~= "" and line:sub(1, 2) ~= "--" then return nil end

    local said, rest = line:match("kosmos:%s*(%a+)%s*(.-)%s*$")

    if said == word then return rest end
  end

  return nil
end

--
-- **The applications installed in `/Home/Apps`** (`docs/elf.md` step 5):
-- each folder whose program - the Lua file named after it - says it is an
-- application, as `{ name, folder, program, header }`. What the Deskbar lists
-- and what opens what gathers, beside the ones Kosmos ships.
--
filetypes.INSTALLED = "/Home/Apps"

--
-- **And the applications Kosmos carries on the disk** (`ns.SYSTEM_APPS`):
-- JetSki, a folder seen at `/Kosmos/Apps/JetSki`. Everything else in
-- `/Kosmos/Apps` is a file - the image's applications, one Lua file each -
-- so a folder there is one of these, and they come first.
--
filetypes.SYSTEM = "/Kosmos/Apps"

local function folders_in(from, where, only_folders)
  local names = from.list(where) or {}
  local out = {}

  for _, n in ipairs(names) do
    n = tostring(n)
    if not (only_folders and n:lower():match("%.lua$")) then out[#out + 1] = n end
  end

  table.sort(out)
  return out
end

-- A program's opening comments, read a piece at a time and no further.
local function header(from, path)
  if not from.chunks then return from.read(path) end

  local text = ""

  for piece in from.chunks(path) do
    text = text .. piece

    local at = 1

    while true do
      local stop = text:find("\n", at, true)

      if not stop then break end
      if stop > at and text:sub(at, at + 1) ~= "--" then return text:sub(1, at - 1) end

      at = stop + 1
    end
  end

  return text ~= "" and text or nil
end

function filetypes.installed(store)
  local from = store or fs
  local out = {}

  for _, place in ipairs({ { filetypes.SYSTEM, true }, { filetypes.INSTALLED, false } }) do
    for _, folder in ipairs(folders_in(from, place[1], place[2])) do
      local name = folder:lower()
      local program = place[1] .. "/" .. folder .. "/" .. name .. ".lua"
      local source = header(from, program)

      if type(source) == "string" and filetypes.declares(source, "application") then
        out[#out + 1] = { name = name, folder = folder, program = program,
                          source = source, system = place[2] or nil }
      end
    end
  end

  return out
end

-- **The path as one argument**, quoted when it has a space in it: what it is
-- handed is an argument string, and `/Home/My Pictures/sea photo.png` was
-- two words to every application that read one (`files.quote`, 18.414).
local function quoted(path)
  return use("/Kosmos/Libraries/files.lua").quote(path)
end

--
-- **How to open a path**: the program to start, and what to hand it - or nil
-- when nothing claims it.
--
-- A Lua file is a program, so opening one runs it. An application - its
-- opening comment says `kosmos: application` - starts as itself and opens its
-- own window. Anything else is a console program, and runs in a Terminal of
-- its own, which is where its output has somewhere to go. `source` is the
-- file's beginning, and only a Lua file needs it.
--
-- Editing one is still `opener`'s answer - the editor - which is what
-- Tracker's File menu asks when you choose Edit.
--
function filetypes.how_to_open(path, attrs, source)
  local kind = filetypes.kind_of(path, attrs)

  if kind == "lua" then
    if filetypes.declares(source, "application") then
      return { program = path, args = "" }
    end

    return { program = "terminal", args = quoted(path) }
  end

  local program = kind and filetypes.opener(path, attrs)

  return program and { program = program, args = quoted(path) } or nil
end

--
-- **What a file is called on the network**: its MIME type from its name,
-- `application/octet-stream` when the name says nothing this knows - which
-- is the honest answer. One table, for whatever hands a file to another
-- machine: the web server serving one, Mail attaching one (M7). It lived in
-- `httpd.lua` until Mail needed the same answer.
--
local MIME = {
  html = "text/html", htm = "text/html", css = "text/css", js = "text/javascript",
  mhtml = "multipart/related", mht = "multipart/related",
  txt = "text/plain", md = "text/plain", lua = "text/plain", c = "text/plain",
  h = "text/plain", csv = "text/csv", json = "application/json", xml = "application/xml",
  png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", gif = "image/gif",
  ico = "image/x-icon", svg = "image/svg+xml", webp = "image/webp", bmp = "image/bmp",
  pdf = "application/pdf", zip = "application/zip", gz = "application/gzip",
  apk = "application/vnd.android.package-archive",
  exe = "application/vnd.microsoft.portable-executable", msi = "application/x-msi",
  wav = "audio/wav", mp3 = "audio/mpeg", flac = "audio/flac", ogg = "audio/ogg",
  mp4 = "video/mp4", mov = "video/quicktime", webm = "video/webm",
  docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  pptx = "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  odt = "application/vnd.oasis.opendocument.text", eml = "message/rfc822",
  ics = "text/calendar", vcf = "text/vcard",
}

function filetypes.mime_type(path)
  local ext = tostring(path or ""):match("%.([%w]+)$")

  return (ext and MIME[ext:lower()]) or "application/octet-stream"
end

return filetypes
