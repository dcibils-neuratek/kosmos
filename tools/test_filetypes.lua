-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What a file is, and which program handles it.
--
-- `user/lib/filetypes.lua` was written with a branch nothing used: a file's
-- *type* is an attribute set by whoever wrote it, and the extension is only
-- the fallback for files written before anything set one. The launcher is
-- the first thing to use it, so this is the first test of it.
--
-- Pure Lua over two tables, so it needs no machine.
--
--   build/host/lua tools/test_filetypes.lua user/bin/apps/*.lua \
--       user/bin/apps/*/*.lua user/bin/programs/*.lua

-- The settings kit, as `use` reaches it in a process.
use = use or function(path) return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/"))) end

local types = dofile("user/lib/filetypes.lua")

--
-- **The store, as the machine's serves it**: the applications and programs
-- in this tree, each reporting what its header says it opens - read here
-- the way `binfs.c` reads it, the opening comment block and no further. So
-- what is checked below is what the tree declares, not a table kept beside
-- it (`roadmap.md` 6z). An application in a folder of its own is served by
-- its main file's name, as `progs2c.py` serves it.
--
-- The files, as the Makefile hands them over: the host's Lua has no way
-- to list a directory.
local STORE = { ["/Kosmos/Apps"] = {}, ["/Kosmos/Programs"] = {},
                ["/Home/Apps"] = {} }

-- And the applications Kosmos builds to be installed (`docs/elf.md` step 5),
-- as a stick installs them: `user/installed/Doom/doom.lua` is
-- `/Home/Apps/Doom/doom.lua`, a folder with its program in it.
local INSTALLED = {}

for _, file in ipairs(arg) do
  local folder, main = file:match("^user/installed/([^/]+)/([^/]+)%.lua$")

  -- JetSki and Video are Kosmos's own, on the disk and seen in
  -- /Kosmos/Apps as folders (`installed.py`'s SYSTEM, the namespace's
  -- `SYSTEM_APPS`; Video since `docs/media.md` M6c).
  local where = (folder == "JetSki" or folder == "Video") and "/Kosmos/Apps" or "/Home/Apps"

  if folder and main == folder:lower() then
    STORE[where][folder] = true
    INSTALLED[where .. "/" .. folder .. "/" .. main .. ".lua"] = file
  end
end

for _, file in ipairs(arg) do
  local dir, name = file:match("^user/bin/(%a+)/(.+)%.lua$")
  local store = (dir == "apps") and STORE["/Kosmos/Apps"]
                or (dir == "programs") and STORE["/Kosmos/Programs"]

  -- `doom/doom.lua` is served as `doom.lua`; `doom/doomgame.lua` is not
  -- served at all.
  local folder, main = (name or ""):match("^([^/]+)/([^/]+)$")

  if store and name and (not folder or folder == main) then
    store[(main or name) .. ".lua"] = file
  end
end

local function opens_of(file)
  local words = nil

  for line in io.lines(file) do
    if line ~= "" and line:sub(1, 2) ~= "--" then break end

    local said = line:match("kosmos:%s*opens%s+(.*)$")

    if said then
      for w in said:lower():gmatch("[%w_]+") do
        words = words or {}
        words[#words + 1] = w
      end
    end
  end

  return words
end

-- A home with no choices in it, unless a check below makes one.
local saved = {}

fs = {
  list = function(dir)
    local names = {}

    for name in pairs(STORE[dir] or {}) do names[#names + 1] = name end

    return names
  end,
  getattr = function(path)
    local dir, name = path:match("^(.*)/([^/]+)$")
    local file = STORE[dir] and STORE[dir][name]

    if file == true then return { kind = "directory" } end
    if not file then return nil end

    -- And what binfs says of it besides: an application or a program, its
    -- section and its name, from the same opening comment.
    local f = io.open(file)
    local source = f:read("a")

    f:close()

    local windowed = types.declares(source, "application")

    return { opens = opens_of(file),
             kind = windowed and "application" or "program",
             section = windowed and (types.declared(source, "section")
                                     or "applications") or nil,
             title = types.declared(source, "name") }
  end,
  read = function(path)
    local file = INSTALLED[path]

    if file then
      local f = io.open(file)
      local text = f:read("a")

      f:close()
      return text
    end

    return saved[path]
  end,
  write = function(path, value) saved[path] = value return true end,
  send = function() return true end,           -- the folder, made
}

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

--------------------------------------------------------------------------
-- The extension, for a file with nothing else to say.
--------------------------------------------------------------------------

check(types.kind_of("/Home/notes.txt") == "txt",
      "a .txt is a txt")

check(types.opener("/Home/notes.txt") == "texteditor",
      "and Text Editor opens it")

check(types.kind_of("/Home/nothing") == nil,
      "a file with no extension has no type")

check(types.opener("/Home/nothing") == nil,
      "so nothing claims it")

--
-- A leading dot is not an extension, which was a real bug: `.appearance`
-- read as a file of type "appearance" and put a word in Tracker's Kind
-- column that nothing in the system had heard of.
--
check(types.kind_of("/Home/.appearance") == nil,
      "a name that merely starts with a dot has no extension")

--------------------------------------------------------------------------
-- The attribute wins, and that is the branch that matters.
--------------------------------------------------------------------------

check(types.kind_of("/Home/notes.txt", { type = "book" }) == "book",
      "the type attribute beats the extension")

check(types.kind_of("/Home/no-extension-at-all", { type = "png" }) == "png",
      "and gives a type to a file whose name could not")

check(types.opener("/Home/anything", { type = "pdf" }) == "pdfview",
      "the program follows from the type, not from the name")

--------------------------------------------------------------------------
-- A launcher, which is the first real user of any of this.
--------------------------------------------------------------------------

check(types.kind_of("/Home/Deskbar/Demos/doom",
                    { kind = "launcher", type = "launcher" }) == "launcher",
      "a launcher written today is of type launcher")

--
-- And one written before the type attribute existed. There were
-- thirty-eight of those on the first machine this ran on, and `kind` is
-- what they carry - so reading it here is what saves a migration to teach
-- them a word they already knew.
--
check(types.kind_of("/Home/Desktop/Drive", { kind = "launcher" }) == "launcher",
      "a launcher with only `kind` is still a launcher")

check(types.opener("/Home/Desktop/Drive", { kind = "launcher" })
      == "launcheredit",
      "and the launcher editor is what handles the type")

--
-- The name says nothing, and must not have to. `Drive.launcher` under an
-- icon would be the machinery showing through, so a launcher is never
-- identified by its name.
--
check(types.kind_of("/Home/Desktop/Drive") == nil,
      "a launcher is not recognised by its name, because it has no mark "
      .. "in its name to recognise")

--
-- A directory that happens to be called something.txt is still a directory
-- to whoever asked; `kind_of` answers about the *name* unless told
-- otherwise, and Tracker tests `kind == "directory"` before it ever asks.
-- This pins the order the two are read in.
--
check(types.kind_of("/Home/odd.txt", { kind = "directory" }) == "txt",
      "only a launcher is read out of `kind`; anything else falls through "
      .. "to the extension")

--------------------------------------------------------------------------
-- A program says what it is in its opening comment, and a Lua file opens by
-- running: an application as itself, anything else in a Terminal.
--------------------------------------------------------------------------

local app = "-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.\n"
         .. "-- clock: the time.\n--\n-- kosmos: application\n\nlocal ui = 1\n"
local console = "-- hello: says hello.\nprint(\"hello\")\n"
local late = "-- a program\nlocal s = \"-- kosmos: application\"\n"
local blank = "\n-- kosmos: application\n"

check(types.declares(app, "application"),
      "an application on the fourth line of its opening comment is one")

check(not types.declares(console, "application"),
      "a program that says nothing is not an application")

check(not types.declares(late, "application"),
      "the words in a string after the comment declare nothing")

check(types.declares(blank, "application"),
      "an empty line is still inside the opening comment, as binfs reads it")

check(not types.declares(nil, "application"),
      "no source declares nothing")

local how = types.how_to_open("/Home/clock.lua", nil, app)

check(how and how.program == "/Home/clock.lua" and how.args == "",
      "an application opens as itself")

how = types.how_to_open("/Home/diego.lua", nil, console)

check(how and how.program == "terminal" and how.args == "/Home/diego.lua",
      "a console program opens in a Terminal, which is handed its path")

how = types.how_to_open("/Home/diego.lua", nil, nil)

check(how and how.program == "terminal",
      "a Lua file whose source could not be read still runs in a Terminal")

how = types.how_to_open("/Home/notes.txt")

check(how and how.program == "texteditor" and how.args == "/Home/notes.txt",
      "anything else opens in what handles its type, as before")

check(types.how_to_open("/Home/nothing") == nil,
      "and a file nothing claims still opens in nothing")

-- **A path with a space is one argument** (`testing.md` 18.414): quoted, so
-- the application's `files.words` reads the whole path back - and the same
-- door reads it, so what Tracker opens is what Photo is handed.
do
  local files = use("/Kosmos/Libraries/files.lua")

  for _, path in ipairs({ "/Home/My Pictures/sea photo.png",
                          "/Home/Shares/MACPEER/diego’s Public Folder/a.png" }) do
    local spaced = types.how_to_open(path)
    local back = spaced and files.words(spaced.args) or {}

    check(spaced and spaced.program == "photo" and #back == 1 and back[1] == path,
          "a path with a space opens as one word: " .. tostring(spaced and spaced.args))
  end

  local lua = types.how_to_open("/Home/my programs/hi there.lua", nil, console)
  local first = lua and files.words(lua.args)[1]

  check(lua and lua.program == "terminal" and first == "/Home/my programs/hi there.lua",
        "a console program with a space in its path runs in a Terminal as one word")
end

-- **A browser's favorite** (`roadmap.md` 6zz d3): an empty file with no
-- extension, what it is in its attributes - JetSki opens it, handed its
-- path, and it is called what it is (the old browser did until 17 November
-- 2026).
do
  local kept = { kind = "file", type = "favorite",
                 address = "https://en.wikipedia.org/wiki/Dam" }
  local fav = types.how_to_open("/Home/Favorites/Dam - Wikipedia", kept)

  check(fav and fav.program == "jetski"
        and fav.args == '"/Home/Favorites/Dam - Wikipedia"',
        "a favorite does not open in JetSki, handed its file as one word")
  check(types.how_to_open("/Home/Favorites/Dam - Wikipedia") == nil,
        "the same file without its attributes is claimed by something")
  check(types.describe("/Home/Favorites/Dam - Wikipedia", kept) == "Favorite",
        "a favorite is not called a Favorite")
end

check(types.opener("/Home/diego.lua") == "ide",
      "the IDE is what handles a .lua, for Edit - not Text Editor (6zs)")

check(types.opener("/Home/Documents/notes.md") == "preview",
      "a Markdown document does not open in Preview, where it is read")

local md = types.openers("md")

-- Preview to read it, Text Editor, which writes it as text, and Write, which makes a
-- document of it (`docs/write.md` R3).
check(table.concat(md, " ") == "preview texteditor writer",
      "a .md is offered to " .. table.concat(md, ","))

check(types.opener("/Home/boot.log") == "texteditor",
      "and so does a log")

-- A film and a photograph (`roadmap.md` 6z): Video and Photo, whatever case
-- the extension is written in.
check(types.opener("/Home/magicword-clip.mp4") == "video",
      "an .mp4 is not opened by Video")
check(types.opener("/Home/Movies/trailer.webm") == "video"
      and types.opener("/Home/Movies/concert.mkv") == "video",
      "a WebM and a Matroska film are not opened by Video, which plays them "
      .. "since the Media Kit (M6c)")
check(types.opener("/Home/think.JPG") == "photo" and types.opener("/Home/a.jpeg") == "photo",
      "a .jpg or .jpeg is not opened by Photo")

--------------------------------------------------------------------------
-- What opens what, from the headers (`roadmap.md` 6z).
--------------------------------------------------------------------------

check(types.opener("/Home/hello.wav") == "music"
      and types.opener("/Home/song.mp3") == "music",
      "a .wav and a .mp3 are not the Music's - the table this replaced sent a "
      .. ".wav to Play, which plays films")
-- An APK opens in Android on Kosmos, which asks before installing it.
local apk = types.how_to_open("/Home/Downloads/notes.apk")

check(types.opener("/Home/Downloads/notes.apk") == "android"
      and apk and apk.program == "android" and apk.args:find("notes.apk", 1, true)
      and types.describe("/Home/Downloads/notes.apk") == "Android application"
      and types.mime_type("/x/notes.apk") == "application/vnd.android.package-archive",
      "an APK is not an Android application opened by Android on Kosmos: "
      .. tostring(types.opener("/Home/Downloads/notes.apk")))

check(types.opener("/Home/doom1.wad") == "doom"
      and types.opener("/Home/roms/zelda.sfc") == "snes"
      and types.opener("/Home/roms/mario.SMC") == "snes",
      "a Doom level and a cartridge are not opened by the applications that "
      .. "say they open them")
check(types.opener("/Home/notes.md") == "preview"
      and types.opener("/Home/page.html") == "jetski"
      and types.opener("/Home/Desktop/Drive", { kind = "launcher" })
          == "launcheredit",
      "a note, a page and a launcher are not Preview's, "
      .. "JetSki's and the launcher editor's")

check(types.opener("/Home/renders.zip") == "tracker",
      "a zip is not Tracker's, which opens one by extracting it")

local film = types.openers("mp4")

check(table.concat(film, ",") == "video,preview,play",
      "a film is not opened by Video, then Preview, then Play - an application "
      .. "before a program: " .. table.concat(film, ","))

-- Where the settings kit keeps the choices (`prefs.lua`).
local CHOICES_AT = "/Home/Preferences/" .. types.CHOICES

-- A choice, and it is kept only while it differs from the default.
check(types.choose("mp4", "play") and types.opener("/Home/film.mp4") == "play"
      and saved[CHOICES_AT].mp4 == "play",
      "choosing Play for a film did not make it what opens one")
check(types.choose("mp4", "video") and types.opener("/Home/film.mp4") == "video"
      and saved[CHOICES_AT].mp4 == nil,
      "choosing the default back did not take the choice out of the file")

-- **Any application may be chosen** (Diego, 1 December 2026: "i want to be
-- able to change every one of it"), whether or not it says it opens the
-- type - and a name that is no application here may not.
check(types.choose("mp4", "doom") and types.opener("/Home/film.mp4") == "doom"
      and saved[CHOICES_AT].mp4 == "doom",
      "an application that says nothing of films could not be chosen for one")
check(types.reset("mp4") and types.opener("/Home/film.mp4") == "video"
      and saved[CHOICES_AT].mp4 == nil,
      "Use Default did not bring Video back and take the choice out")
check(not types.choose("mp4", "nosuchthing") and saved[CHOICES_AT].mp4 == nil,
      "a name that is no application was kept for a film")

-- A type only one application opens can be changed too: a .jpg was a
-- name at the right, not a choice, until 1 December 2026.
check(types.choose("jpg", "paint") and types.opener("/Home/a.jpg") == "paint"
      and types.opener("/Home/a.png") == "photo",
      "a picture's one opener could not be changed, or the change spread")
types.reset("jpg")

-- A type nothing opens opens in what is chosen for it, and in nothing
-- again once that is taken out.
check(types.opener("/Home/data.xyz") == nil
      and types.choose("xyz", "texteditor")
      and types.opener("/Home/data.xyz") == "texteditor"
      and types.reset("xyz") and types.opener("/Home/data.xyz") == nil
      and saved[CHOICES_AT].xyz == nil,
      "a type nothing opens did not follow a choice, or kept it after Use Default")

-- And what opens a file follows the file the choice is kept in, read each
-- time: Tracker, opening the next file, sees a choice made a moment ago.
saved[CHOICES_AT] = { mp4 = "play" }
check(types.how_to_open("/Home/film.mp4").program == "play",
      "opening a film did not follow the choice kept for it")

-- A choice for a program that is not here any more is not followed.
saved[CHOICES_AT] = { mp4 = "gone" }
check(types.opener("/Home/film.mp4") == "video",
      "a choice naming a program that is not here was followed")
saved[CHOICES_AT] = nil

-- Every application, by name, each once, with the Deskbar's section.
do
  local apps, seen, twice = types.applications(), {}, nil
  local by = {}

  for _, app in ipairs(apps) do
    if seen[app.program] then twice = app.program end
    seen[app.program] = true
    by[app.program] = app
  end

  check(twice == nil, "an application is offered twice: " .. tostring(twice))
  check(by.paint and by.jetski and by.doom and by.play and by.launcheredit,
        "Paint, JetSki, Doom, Play and the launcher editor are not all offered")
  check(by.deskbar == nil, "the Deskbar is offered as something to open a file in")
  check(by.doom and by.doom.section == "Games",
        "Doom is not offered in the Deskbar's Games")
end

-- The File types page: the drawing's groups, a row a type - two spellings
-- of one sharing it - and every row a choice.
local page = types.page()
local group_names, by = {}, {}

for _, g in ipairs(page) do
  group_names[#group_names + 1] = g.name

  for _, r in ipairs(g.items) do by[r.tag] = r end
end

check(table.concat(group_names, ",") == "Documents,Pictures,Sound and film,Games,Kosmos,Other",
      "the page's groups are not the drawing's, then Other: " .. table.concat(group_names, ","))

local plain = true

for tag, r in pairs(by) do
  if r.kind ~= "choice" or #r.choices < 2 then plain = tag end
end

check(plain == true, "a row is not a choice anybody can change: " .. tostring(plain))
check(by[".jpg"] and by[".jpg"].note == "Also .jpeg" and not by[".jpeg"]
      and by[".jpg"].value == "photo" and by[".jpg"].choices[1][2] == "Photo Viewer"
      and by[".jpg"].choices[2][2] == "Preview" and by[".jpg"].offered == 2,
      "a .jpeg is not in the .jpg's row, whose default is Photo")
check(by[".sfc"] and by[".sfc"].note == "Also .smc"
      and by[".sfc"].default == "snes",
      "a cartridge's two spellings are not one row, the Super Nintendo's")
check(by[".mp4"] and by[".mp4"].offered == 3 and by[".mp4"].note == nil
      and by[".mp4"].choices[1][1] == "video" and by[".mp4"].choices[3][2] == "Play"
      and by[".mp4"].choices[4].section ~= nil,
      "a film's row is not Video, Preview, Play, then every other application")
check(types.opener("/Home/a.mp3") == "music" and types.opener("/Home/a.pdf") == "pdfview"
      and types.opener("/Home/a.mov") == "video",
      "Preview took a song, a PDF or a film from the application it opens in")
check(by[".mp3"] and by[".flac"] and by[".mp3"] ~= by[".flac"],
      "a song's two formats share a row, so they cannot be chosen apart")
check(by[".lua"] and by[".lua"].note == "Opening runs it; Edit uses this",
      "a Lua file's row does not say that opening one runs it")
check(by[".xyz"] == nil and by[".theme"] and by[".theme"].choices[1][2] == "None",
      "a type with a name and nothing opening it is not listed, opening in None")

-- A choice made in the row is kept for both spellings, said under it, and
-- Use Default takes it out of both.
check(by[".jpg"].set("paint") and saved[CHOICES_AT].jpg == "paint"
      and saved[CHOICES_AT].jpeg == "paint" and types.opener("/Home/b.jpeg") == "paint",
      "a choice in the .jpg row was not kept for both spellings")

local again = {}

for _, g in ipairs(types.page()) do
  for _, r in ipairs(g.items) do again[r.tag] = r end
end

check(again[".jpg"].changed and again[".jpg"].value == "paint"
      and again[".jpg"].note == "Also .jpeg · Default: Photo Viewer",
      "a changed row does not say what it would otherwise be: "
      .. tostring(again[".jpg"].note))
check(again[".jpg"].reset() and saved[CHOICES_AT].jpg == nil
      and saved[CHOICES_AT].jpeg == nil and types.opener("/Home/b.jpeg") == "photo",
      "Use Default in the row did not bring Photo back for both spellings")
check(by[".mp4"].set("play") and saved[CHOICES_AT].mp4 == "play"
      and by[".mp4"].get() == "play"
      and by[".mp4"].set("video") and saved[CHOICES_AT].mp4 == nil,
      "a choice made in the row is not the one kept, or the default not "
      .. "taken back out")

local found = types.page(nil, nil, "photo")
local tags = {}

for _, g in ipairs(found) do
  for _, r in ipairs(g.items) do tags[#tags + 1] = r.tag end
end

check(table.concat(tags, ",") == ".png,.jpg,.gif,.webp",
      "finding \"photo\" is not the four rows Photo opens: " .. table.concat(tags, ","))

-- Find reads what a row opens with now, as well as its default.
saved[CHOICES_AT] = { wad = "paint" }
tags = {}
for _, g in ipairs(types.page(nil, nil, "paint")) do
  for _, r in ipairs(g.items) do tags[#tags + 1] = r.tag end
end
check(table.concat(tags, ","):find(".wad", 1, true) ~= nil,
      "finding \"paint\" does not find a row Paint was chosen for: " .. table.concat(tags, ","))
saved[CHOICES_AT] = nil

-- What a kind of file is called, for Info (`roadmap.md` 6za): words, and
-- the extension named by itself where there are none.
check(types.describe("/Home/magicword-clip.mp4") == "Film"
      and types.describe("/Home/roms", { kind = "directory" }) == "Folder"
      and types.describe("/Home/Desktop/Doom", { kind = "launcher" }) == "Launcher"
      and types.describe("/Home/x.SFC") == "Super Nintendo cartridge",
      "a film, a folder, a launcher and a cartridge are not called what they are")
check(types.describe("/Home/Deskbar/Demos/quake", { kind = "hidden", type = "hidden" })
      == "Hidden from the Deskbar's menu"
      and types.opener("/Home/Deskbar/Demos/quake",
                       { kind = "hidden", type = "hidden" }) == nil,
      "a note that hides a shipped item is not called what it is, or opens "
      .. "something (`roadmap.md` 6zd)")
check(types.describe("/Home/data.xyz") == "XYZ file"
      and types.describe("/Home/README") == "File",
      "an extension with no words is not named by itself, or no extension not a File")

-- An opener by its window's name, not its file's.
check(types.app_name("pdfview") == "PDF Viewer" and types.app_name("video") == "Video"
      and types.app_name("newthing") == "Newthing",
      "an opener is not called what its window is called")

-- **A system application on the disk** (`filetypes.SYSTEM`): JetSki, a
-- folder in /Kosmos/Apps, is listed with its program there and first; the
-- image's applications, files in the same folder, are not taken for one.
do
  local list = types.installed()
  local jetski, stray

  for _, app in ipairs(list) do
    if app.name == "jetski" then jetski = app end
    if app.program:match("%.lua/") then stray = app.program end
  end

  check(jetski ~= nil and jetski.program == "/Kosmos/Apps/JetSki/jetski.lua" and jetski.system,
        "JetSki is not listed as Kosmos's own, from /Kosmos/Apps: "
        .. tostring(jetski and jetski.program))
  check(list[1] and list[1].system, "a system application is not listed first")
  check(stray == nil, "a file in /Kosmos/Apps was taken for a folder: " .. tostring(stray))
end

-- **A game is a game by its header** (the app review's R3, 1 December
-- 2026): game mode reads `kind` with this same function (`wm/gamemode.lua`),
-- and Flight said nothing, so it was the one game that never had it. Each
-- installed game's own header, read from the tree.
do
  for _, file in ipairs({ "user/installed/Flight/flight.lua", "user/installed/Doom/doom.lua",
                          "user/installed/Quake/quake.lua", "user/installed/Quake3/quake3.lua" }) do
    local f = io.open(file)
    local source = f and f:read("a") or ""

    if f then f:close() end
    check(types.declared(source, "kind") == "game",
          file .. " does not say it is a game, so game mode passes it by: "
          .. tostring(types.declared(source, "kind")))
  end

end

if failed == 0 then
  print(("PASS: %d checks on what a file is and what opens it, on this "
         .. "machine."):format(checks))
else
  print(("FAIL: %d of %d checks"):format(failed, checks))
  os.exit(1)
end
