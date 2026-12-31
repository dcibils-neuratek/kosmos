-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Listing a directory, in the one place that has to know how.
--
-- Every path question a file manager and a file panel both ask: what is in
-- here, what is above here, and what is this. Shared because the two would
-- otherwise disagree about the answers, and the way that shows up is a
-- panel that will not open a directory the browser lists.
--
-- Nothing here caches. A directory read twice is asked twice, because
-- something else may have written a file in between and a file manager that
-- shows a stale directory is worse than a slow one.

local files = {}

-- "/Home/a/b" -> "/Home/a", and "/Home" -> "/". The root's parent is the
-- root, so walking up from it stops rather than producing "".
function files.parent(path)
  local up = tostring(path):match("^(.*)/[^/]+/?$")

  if not up or up == "" then return "/" end

  return up
end

--
-- A path as typed, made absolute against where the caller is.
--
-- Every command that takes a path needs this, and each one was writing the
-- same three lines out again - `ls`, `cat`, `open` and telnet's sessions
-- each had their own. A name is relative unless it starts with a slash, and
-- `cwd` is the shell's idea of where you are: servers know nothing about
-- it, which is why it travels with the request rather than being asked for.
--
-- **`.` and `..` are walked here**, as the prompt walks them, because
-- neither the namespace nor a server does: `cat ../notes` went out as
-- `/Home/x/../notes`, which the disk refuses - "a path may not contain .
-- or ..". A `..` at the root stays at the root.
--
-- In its mounts' own spelling, when the namespace can say it (`roadmap.md`
-- 6s): `/home/x` typed is `/Home/x`, so a path somebody typed compares
-- equal to one the system made. A restricted `fs` - a replicant's - has no
-- `canonical`, and gets the path as typed.
--
function files.abs(name, where)
  local path

  if not name or name == "" then
    path = where or "/"
  elseif name:sub(1, 1) == "/" then
    path = name
  else
    where = where or "/"
    path = (where == "/" and "/" or where .. "/") .. name
  end

  local parts = {}

  for part in path:gmatch("[^/]+") do
    if part == ".." then
      parts[#parts] = nil
    elseif part ~= "." then
      parts[#parts + 1] = part
    end
  end

  path = "/" .. table.concat(parts, "/")

  return fs.canonical and fs.canonical(path) or path
end

function files.join(dir, name)
  if dir == "/" then return "/" .. name end

  return (dir:gsub("/$", "")) .. "/" .. name
end

--
-- **Arguments, written and read: one door each way** (6 October 2026).
--
-- A program is started with its arguments as one string - `args` - and
-- every program used to read it by splitting on spaces, so a path with a
-- space in it arrived as two words and the program opened the first:
-- `/Home/My Pictures/sea photo.png` was `/Home/My`. Diego found it opening
-- a picture from a share in Photo; it was true of every file anywhere.
--
-- The syntax, and it is the whole of it:
--
--   * words are separated by spaces and tabs;
--   * a word may be put in double quotes, and then a space is part of it:
--     `"/Home/My Pictures/sea photo.png"`;
--   * inside the quotes `\"` is a quote and `\\` a backslash, and any other
--     backslash is itself;
--   * outside quotes nothing is special but the space and the quote, so a
--     word without either is typed exactly as it always was.
--
-- `files.quote` is what builds one - Tracker's open, a launcher, a window
-- starting itself again - and it quotes a word only when it has to, so
-- `/Home/notes.txt` and `--size 2` are what they were. `files.words` is
-- what reads one, in every program that takes a path. Nothing else in the
-- tree writes or splits an argument string by hand.
--
function files.quote(word)
  word = tostring(word or "")

  if word ~= "" and not word:find('[%s"]') then return word end

  return '"' .. (word:gsub('[\\"]', "\\%0")) .. '"'
end

-- Several words as one argument string, each quoted when it has to be.
function files.line(words)
  local out = {}

  for i, word in ipairs(words) do out[i] = files.quote(word) end

  return table.concat(out, " ")
end

--
-- The words of an argument string, quotes taken off: a list. With `most`,
-- no more than that many, and what follows them as a second result exactly
-- as it was written - which is how the Terminal takes a program's name off
-- a line and hands that program the rest, quotes and all.
--
-- A quote left open runs to the end, rather than losing what was typed.
--
function files.words(text, most)
  text = tostring(text or "")

  local out, i, len = {}, 1, #text

  while true do
    i = text:find("%S", i)

    if not i then return out, "" end

    if most and #out >= most then
      return out, (text:sub(i):match("^(.-)%s*$"))
    end

    local word = {}

    while i <= len do
      local c = text:sub(i, i)

      if c == '"' then
        i = i + 1

        while i <= len do
          local d = text:sub(i, i)
          local after = text:sub(i + 1, i + 1)

          if d == "\\" and (after == '"' or after == "\\") then
            word[#word + 1], i = after, i + 2
          elseif d == '"' then
            break
          else
            -- A run of ordinary characters at once, not one at a time.
            local stop = text:find('[\\"]', i) or (len + 1)

            word[#word + 1] = text:sub(i, stop - 1)

            -- A backslash before anything else is itself.
            if stop <= len and text:sub(stop, stop) == "\\"
               and not text:sub(stop + 1, stop + 1):match('["\\]') then
              word[#word + 1], stop = "\\", stop + 1
            end

            i = stop
          end
        end

        i = i + 1                         -- past the closing quote
      elseif c:match("%s") then
        break
      else
        local stop = text:find('[%s"]', i) or (len + 1)

        word[#word + 1] = text:sub(i, stop - 1)
        i = stop
      end
    end

    out[#out + 1] = table.concat(word)
  end
end

--
-- **A folder, and every folder above it that is missing**: true, or nil
-- and why. A filesystem's `mkdir` makes one folder in one that exists, so
-- a first history, a first favorite, a cache, a zip's tree and a launcher
-- under `/Home/Deskbar/Demos/GLDemos` each walked up for itself - six
-- copies, here now. One that is there already, a file or a folder, is left
-- as it is; what is written into it next says whether it could be.
--
--
-- **What the shell fed this program**, as one string: every line a pipe or
-- a `<` gave it, read from `/Devices/console` until the input ends
-- (`CON_ERR_END`, `docs/shell.md`). Nil when nothing was fed - the runner
-- says so in `piped` - so a program asks this only where it would have
-- read a file:
--
--   local body = name and fs.read(files.abs(name, cwd)) or files.input()
--
function files.input()
  if not piped then return nil end

  local lines = {}

  while true do
    local line = fs.read("/Devices/console")

    if type(line) ~= "string" then break end

    lines[#lines + 1] = line
  end

  return #lines > 0 and (table.concat(lines, "\n") .. "\n") or ""
end

--
-- **The same, a line at a time**: an iterator over what the shell feeds
-- this program, each line as the stage before it prints it. A program
-- that answers line by line - `grep`, `head` - uses this, so `log -f |
-- grep error` shows each match as it comes and `head -n 3` ends after its
-- third line even when what feeds it never ends (`docs/shell.md`, S7).
-- Nil when nothing was fed.
--
--   for line in files.input_lines() do ... end
--
function files.input_lines()
  if not piped then return nil end

  return function()
    local line = fs.read("/Devices/console")

    if type(line) == "string" then return line end
  end
end

function files.make_folder(path)
  if fs.getattr(path) then return true end

  local up = files.parent(path)

  if up ~= path then
    local ok, why = files.make_folder(up)

    if not ok then return nil, why end
  end

  local ok, why = fs.send(path, { type = "mkdir" })

  -- Somebody else's mkdir between the look and this one is a folder too.
  if not ok and not fs.getattr(path) then return nil, path .. ": " .. tostring(why) end

  return true
end

-- What is in a directory: name, kind and size, directories first and each
-- group in name order.
--
-- Directories first because that is what every file manager since the
-- eighties has done and because a directory is a place rather than a thing
-- - a list that interleaves them makes you read the whole list to find
-- where you can go next.
--
-- **A listing that tells which call was slow** (the M700, 2 December 2026:
-- Tracker opening `/` sat twenty seconds in here once, and nothing in the
-- log said on what). `slow`, when given, is called with what was asked -
-- `list /` or `getattr /Network` - and how long it took, for any one call
-- over a second. The calls are timed on the counter either way; only a
-- caller that asks hears about it.
--
local SLOW_MS = 1000
local counter_hz

local function timed(slow, what, fn, ...)
  if not slow then return fn(...) end

  counter_hz = counter_hz or ((fs.read("/Devices/cpu") or {}).counter_hz or 62500000)

  local t0 = sys.ticks()
  local a, b = fn(...)
  local ms = (sys.ticks() - t0) * 1000 // counter_hz

  if ms >= SLOW_MS then slow(what, ms) end

  return a, b
end

function files.entries(path, slow)
  local names, err = timed(slow, "list " .. tostring(path), fs.list, path)

  if not names then return nil, err end

  local out = {}
  local sites = false

  for _, name in ipairs(names) do
    local full = files.join(path, name)
    local attrs = timed(slow, "getattr " .. full, fs.getattr, full)

    out[#out + 1] = {
      name = name,
      kind = attrs and attrs.kind or "file",
      size = attrs and attrs.size or 0,
      extents = attrs and attrs.extents,
      -- All of them, for whoever draws the entry: a launcher's icon and a
      -- desktop icon's place are attributes, and asking again per entry
      -- would be the same round trip twice.
      attrs = attrs,
    }

    sites = sites or (attrs and attrs.type == "favorite")

    -- The Trash is drawn full or empty, and one look inside says which.
    if files.join(path, name) == files.TRASH then
      out[#out].full = #(fs.list(files.TRASH) or {}) > 0
    end
  end

  -- A site visited since the last time may have its icon now.
  if sites then use("/Kosmos/Libraries/siteicons.lua").look_again() end

  table.sort(out, function(a, b)
    local a_dir = (a.kind == "directory")
    local b_dir = (b.kind == "directory")

    if a_dir ~= b_dir then return a_dir end

    return a.name < b.name
  end)

  -- A listing from a server that is not answering is as it was last heard,
  -- and says so (`docs/sharing.md` N3): kept, so a window can grey it.
  out.last_heard_ms = names.last_heard_ms

  return out
end

--
-- The name, and nothing added to it.
--
-- A directory used to get a trailing slash here. That is a *path*
-- convention - it says "you can go into this" in a line of text where
-- nothing else could - and both places this is drawn already say so better:
-- an icon on the desktop is a picture of a folder, and a row in Tracker has
-- a Kind column that reads `folder`.
--
-- So it said the same thing twice, and the second time looked like part of
-- the name: `Trash/` is not what that folder is called.
--
function files.label(entry)
  return entry.name
end


--------------------------------------------------------------------------
-- A size a person reads, rather than a number a filesystem counts in.
--
-- 4510970 is a true answer to how big that song is and a useless one: the
-- question anybody actually asks of a size column is "big or small", and
-- eight digits answer it more slowly than "4.3 MB" does.
--
-- Binary units, because that is what the filesystem allocates in - blocks
-- are 4096 bytes and a "1 KB" that meant 1000 would put a one-block file at
-- 4.1 KB. Written KB and MB rather than KiB and MiB, which is what every
-- desktop shows and what the person reading it expects.
--
-- One decimal under 10 and none above, so the column is at most five
-- characters wide and the numbers line up: 9.4 KB, 66 KB, 4.3 MB. Bytes
-- stay exact below a kilobyte, where the digits are short enough to read
-- and rounding "999 B" to "1.0 KB" would be a lie about a small file.
--------------------------------------------------------------------------

local function said(n, step, units)
  n = tonumber(n) or 0

  if n < step then return ("%d %s"):format(math.floor(n), units[1]) end

  local scaled = n / step

  for i = 2, #units do
    if scaled < step or i == #units then
      return ((scaled < 10) and "%.1f %s" or "%.0f %s"):format(scaled, units[i])
    end

    scaled = scaled / step
  end
end

local BYTES = { "B", "KB", "MB", "GB", "TB" }
local BYTES_A_SECOND = { "B/s", "KB/s", "MB/s", "GB/s", "TB/s" }
local BITS_A_SECOND = { "b/s", "Kb/s", "Mb/s", "Gb/s", "Tb/s" }

function files.size(n) return said(n, 1024, BYTES) end

--
-- **A rate, said the same way**: bytes a second in the units a size is, or
-- - a link is sold that way - bits a second, in thousands. The monitors and
-- JetSki's downloads each had their own, and said a rate three ways
-- (`cleanup.md` finding 45).
--
function files.rate(bytes_a_second, bits)
  if bits then return said((tonumber(bytes_a_second) or 0) * 8, 1000, BITS_A_SECOND) end

  return said(bytes_a_second, 1024, BYTES_A_SECOND)
end

--------------------------------------------------------------------------
-- Copying a file, which is the one thing a file manager must be able to do
-- and this system could not.
--
-- Through a shared region rather than through Lua. `fs.read` hands back a
-- string and a process has a 2 MB heap, so a copy that went that way would
-- hold the whole file twice - once as the string and once inside the write
-- - and fall over on anything real. `read_into` puts the bytes in pages
-- this process owns and `write_from` sends the same pages out; the content
-- never enters the interpreter at all.
--
-- **One region, one read, one write** for a file that fits the window,
-- and **a piece at a time** for one that does not (8 November 2026): read
-- at an offset into the region, written at that offset with `write_at`,
-- each piece one transaction on the disk. It refused a file past the
-- window until then, since `write_from` takes no offset - a 1.5 GB model
-- could not go from `/Home/Models` to `/Models`. Pieces need both ends to
-- be disks; anything else is refused as before, with its size. A copy in
-- pieces that fails part way says so, and what it made is removed rather
-- than left looking whole.
--------------------------------------------------------------------------

-- Asked for at the first copy rather than when this is loaded, so the
-- shell - which has no `use` - can load this library for its words
-- (`files.words`, 18.414) without the regions it never copies through.
local regions

local COPY_MAX = 1024 * 1024

local buffer                              -- allocated on the first copy

function files.copy(from, to)
  local attrs = fs.getattr(from)

  if not attrs then return nil, from .. ": no such file" end

  if attrs.kind == "directory" then
    return nil, "Kosmos can't copy a folder this way yet"
  end

  local size = attrs.size or 0

  -- Allocated once and kept: a file manager copies more than one thing, and
  -- one region serves every copy. Not mapped, since no byte of it is
  -- touched here - only the servers' and `regions.lua`'s.
  regions = regions or use("/Kosmos/Libraries/regions.lua")

  if not buffer then
    buffer = regions.unmapped(COPY_MAX)

    if not buffer then return nil, "no memory for a copy buffer" end
  end

  if size > COPY_MAX then
    -- Made empty first - or cut, when it is there - and then filled.
    local made, cannot = fs.size(to, 0, true)

    if not made then
      return nil, ("%s is %d KB, over the copy limit of %d KB, and Kosmos can't write "
                   .. "%s in pieces: %s"):format(from, size // 1024, COPY_MAX // 1024,
                                                      to, tostring(cannot))
    end

    local at = 0

    while at < size do
      local want = math.min(COPY_MAX, size - at)
      local got, why = fs.read_into(from, buffer.cap, at, want)

      if got ~= want then
        fs.send(to, { type = "delete" })
        return nil, ("couldn't read %s at %d: %s"):format(from, at, tostring(why))
      end

      local put, oops = fs.write_from_at(to, buffer.cap, at, want)

      if put ~= want then
        fs.send(to, { type = "delete" })
        return nil, ("couldn't write %s at %d: %s"):format(to, at, tostring(oops))
      end

      at = at + want
    end

    return size
  end

  --
  -- The region first, and a plain read if the server does not do regions.
  --
  -- Not every filesystem implements `read_into`. The program store serves
  -- `/bin` out of the image and answers `read` with the source as a value;
  -- it has no pages to hand over, so a copy from `/bin` failed outright -
  -- which is exactly what the first copy attempted here did, and the status
  -- bar said "could not be read" without saying that the *path* was the
  -- reason.
  --
  -- So: the efficient way when it is available, and the ordinary way when
  -- it is not. The ordinary way puts the file through this process's heap,
  -- which is what the region exists to avoid - hence the same size limit
  -- applying to both. Both halves are `regions.lua`'s, which began as this
  -- function's and is now every library's: a file into a region and a
  -- region into a file, each the efficient way first.
  --
  local got = regions.read_file(from, buffer, size)

  if not got then return nil, "couldn't read " .. from end

  local put, why = regions.write_file(to, buffer, got)

  if not put then return nil, to .. ": " .. tostring(why) end

  return put
end

--------------------------------------------------------------------------
-- Moving one, which is not copying it and then deleting it if it can be
-- helped.
--
-- **The cheap path first.** A move inside one filesystem is two directory
-- entries being edited - the name leaves one directory and joins another -
-- and the blocks holding the file never move at all. `rename` is that
-- edit, it happens inside one journal transaction, and it costs the same
-- for a four-megabyte song as for an empty file.
--
-- **The dear path when it has to be.** A filesystem that has no `rename`,
-- or a destination on a *different* filesystem, cannot do that edit: the
-- namespace sends this message to whoever owns `from`, and that server
-- has no way to write into somebody else's tree. So the fallback copies
-- the bytes and then removes the original - and only ever in that order,
-- because a move that removes the source and then fails to write the
-- destination has destroyed the file, which is the one failure a file
-- manager must not have.
--
-- Which one happened is returned, because the caller usually wants to say.
--------------------------------------------------------------------------

function files.move(from, to)
  if from == to then return nil, "it is already there" end

  -- The same path in another case is the same file (`roadmap.md` 6s), so
  -- a move to it is a change of spelling, and the file being there is not
  -- a reason to refuse: `notes.txt` to `Notes.txt`.
  local respelled = from:lower() == to:lower()

  --
  -- Refused here rather than by the filesystem, because only one of the
  -- two answers is right and the filesystem does not know which. A move of
  -- `/Home/a` to `/Home/a/b` would either loop or orphan a subtree, and the
  -- string test is exact: both are absolute paths through the same tree.
  --
  if to:lower():sub(1, #from + 1) == from:lower() .. "/" then
    return nil, "you can't move a folder into itself"
  end

  if not respelled and fs.getattr(to) then return nil, to .. " already exists" end

  local ok = fs.send(from, { type = "rename", to = to })

  if ok then return true, "moved" end

  local put, why = files.copy(from, to)

  if not put then return nil, why end

  local gone, gwhy = fs.send(from, { type = "delete" })

  if not gone then
    return nil, ("copied it, but the original is still there: %s")
                :format(tostring(gwhy))
  end

  return true, "copied"
end

--------------------------------------------------------------------------
-- The Trash.
--
-- A folder on the desktop that a delete moves things into, and the one
-- place a delete is for good. A folder rather than a flag on each file,
-- because a folder is already something every window can open, list, drop
-- onto and take things back out of - the Trash needs nothing else.
--------------------------------------------------------------------------

files.TRASH = "/Home/Desktop/Trash"

-- Whether a path is the Trash or something inside it.
function files.in_trash(path)
  return path == files.TRASH
         or path:sub(1, #files.TRASH + 1) == files.TRASH .. "/"
end

--
-- A name not already taken in `dir`: `name`, then `name 2`, `name 3` and on,
-- with the extension kept at the end, so two `notes.txt` thrown away are
-- still both text files.
--
function files.free_name(dir, name)
  if not fs.getattr(files.join(dir, name)) then return name end

  local stem, ext = name:match("^(.+)(%.[^.]+)$")

  if not stem then stem, ext = name, "" end

  for n = 2, 999 do
    local candidate = ("%s %d%s"):format(stem, n, ext)

    if not fs.getattr(files.join(dir, candidate)) then return candidate end
  end

  return nil, "no free name for " .. name .. " in " .. dir
end

-- A name for a file written on the way to `path`: beside it with `ending` on,
-- or in the program's own library when it may not write beside it. Nil and
-- why when a file has that name.
function files.spare(path, ending)
  local spare = path .. ending

  if fs.confined and spare:lower():match("^/home/") and fs.reaches(fs.confined, spare) ~= "w" then
    for _, p in ipairs(fs.confined) do
      local own = p:match("^w(/Home/Library/[^/]+)$")

      if own then spare = files.join(own, spare:match("([^/]+)$")) end
    end
  end

  if fs.getattr(spare) then return nil, "there is a " .. spare:match("([^/]+)$") .. " in the way" end
  return spare
end

--
-- **Into the Trash**, under a name free there: the one door to it. The
-- Trash is made if it is not there yet - it is Tracker's to make, and a
-- home Tracker has not yet opened has none. Returns the new path, or nil
-- and why.
--
function files.to_trash(path)
  local ok, why = files.make_folder(files.TRASH)

  if not ok then return nil, why end

  local name, said = files.free_name(files.TRASH, path:match("([^/]+)$"))

  if not name then return nil, said end

  local to = files.join(files.TRASH, name)
  local moved, failed = files.move(path, to)

  if not moved then return nil, failed end

  return to
end

--
-- A path and everything under it, which is what emptying the Trash is.
--
-- The walk is here because a filesystem's `delete` takes one node and
-- refuses a directory with anything in it, which is right for a server and
-- is why `rm -r` asks this to walk for it.
--
-- True and how many things went, or nil, why, and how many went before it
-- stopped - which `rm` says, since a walk that stops halfway has still
-- removed what it removed. Depth first, and the first refusal ends it: the
-- reason one delete failed is almost always the reason the next would.
--
function files.remove(path)
  local attrs = fs.getattr(path)
  local gone = 0

  if attrs and attrs.kind == "directory" then
    for _, name in ipairs(fs.list(path) or {}) do
      local ok, said, before = files.remove(files.join(path, name))

      -- `said` is how many went, or why not.
      if not ok then return nil, said, gone + before end

      gone = gone + said
    end
  end

  local ok, why = fs.send(path, { type = "delete" })

  if not ok then return nil, tostring(why), gone end

  return true, gone + 1
end

--------------------------------------------------------------------------
-- The icons.
--
-- Vendored pictures, not shapes drawn from `g:fill`. What was here first
-- was the latter - a folder built from a tab and five bevel edges, a
-- document from a sheet, a three-step fold and three grey lines - and it
-- had two problems. It looked hand-drawn, because it was. And it could
-- only ever say "directory" or "not a directory": drawing a *script*
-- distinctly would have meant drawing a script, and then an image, and
-- then a font, each in eleven rectangles, by hand.
--
-- So: `assets/icons/`, Kosmos's own icons, drawn in `tools/icons.py` and
-- rendered at 16, 32 and 64 (they were Haiku's until 1 December 2026).
-- Nothing converts them at run time. `gfx.png` decodes PNG already and
-- `surface:blend` composites source-over already, both in C because both
-- are pixel loops, so the rendered bytes are what the system carries.
--
-- `ICONS` below maps what Kosmos knows about a file onto one of them, and a program names its own in its header, so this
-- table is the one place a different set of pictures would have to change.
--------------------------------------------------------------------------

-- What Kosmos can actually tell apart, and nothing else. An entry here for
-- a distinction the system cannot make would be a picture that lies about
-- what it knows - which is the same rule `kosmos: opens` in a header follows
-- and for the same reason.
local ICONS = {
  directory = "folder",

  lua  = "source",
  txt  = "text",
  conf = "text",
  md   = "text",

  png  = "image",
  jpg  = "image",
  jpeg = "image",
  gif  = "image",
  webp = "image",
  svg  = "image",
  bmp  = "image",
  pdf  = "pdf",
  html = "html",
  srt  = "text",

  mp3  = "audio",
  wav  = "audio",
  flac = "audio",
  ogg  = "audio",
  m4a  = "audio",
  aac  = "audio",

  -- A film, as Transfer's drawing shows one (3 December 2026), and Tracker
  -- with it: they were a plain page.
  mp4  = "video",
  mov  = "video",
  mkv  = "video",
  webm = "video",
  avi  = "video",

  ttf  = "font",
  otf  = "font",
  bdf  = "font",

  -- A type a file's attributes give rather than its name: a browser's
  -- favorite is an empty file with no extension (`favorites.lua`).
  favorite = "html",
  package = "packages",
  apk = "packages",
}

-- Two directories that are not just directories. Every desktop since the
-- Macintosh has drawn home and a volume differently from a folder, because
-- they are places rather than containers, and Haiku draws both.
local BY_PATH = {
  ["/Home"] = "home",
  ["/Temporary"] = "ramdisk",
}

--
-- `path` is optional and only decides between a folder and a place.
--
-- **`size` is the caller's**, in points, and there is no default here on
-- purpose: this used to hold a `files.ICON = 32` that every caller drew at
-- and nobody chose, and a place that draws a grid of icons has to know how
-- big they are before it can lay the grid out (`iconsize.lua`). What the
-- kit does with a size it is not given is `gc:icon`'s business.
--
-- Nothing is decoded here. `gc:icon` sends the *name* and the compositor
-- loads and caches the picture, which is the same division the rest of this
-- kit follows: an application says what it wants drawn and never holds what
-- is drawn. It also means an icon is decoded once for the whole desktop
-- rather than once per application that shows it.
--
--
-- **The picture a program says it has**, by its path: the attribute the
-- image's own programs carry, or the `kosmos: icon` line of one on a disk.
-- Remembered, since a header does not change while the machine runs and
-- this is asked whenever an icon is drawn. "app" when it says none.
--
local program_icons = {}

function files.program_icon(program)
  if type(program) ~= "string" or program == "" then return "app" end

  local known = program_icons[program]

  if known then return known end

  local attrs = fs.getattr(program)
  local icon = attrs and attrs.icon

  if attrs and (icon == nil or icon == "") then
    icon = use("/Kosmos/Libraries/filetypes.lua").declared(fs.read(program), "icon")
  end

  icon = tostring(icon or "")
  known = icon:match("^[%l%d%-]+$") and icon or "app"
  program_icons[program] = known
  return known
end

function files.icon(g, x, y, entry, path, size)
  local name

  if path == files.TRASH then
    name = entry.full and "trash-full" or "trash"
  elseif path and BY_PATH[path] then
    name = BY_PATH[path]
  elseif entry.kind == "directory" then
    name = ICONS.directory
  elseif entry.kind == "launcher" then
    -- A launcher says what it looks like, because what it starts is not a
    -- file this can look at. Only the shape of an asset's name is taken;
    -- anything else gets the generic application rather than a request for
    -- a picture that is not there.
    --
    -- **A launcher made before 0.12.183 names a Haiku picture** -
    -- `Device_Harddisk`, `Misc_Book` - and those went with the Haiku set,
    -- so it drew nothing (Diego, 1 December 2026: "why does some apps in
    -- the desktop on m700 dont have an icon?"). Every Kosmos picture's name
    -- is lower case, and one that is not is taken from the program the
    -- launcher starts instead: its header, as the dock and the menu read it.
    --
    local said = tostring(entry.attrs and entry.attrs.icon or "")

    if said:match("^[%l%d%-]+$") then
      name = said
    else
      name = files.program_icon(entry.attrs and entry.attrs.program)
    end
  else
    -- The type its attributes give first, as `filetypes.kind_of` reads
    -- it, and then its name's extension.
    local said = entry.attrs and entry.attrs.type
    local ext = tostring(entry.name):sub(2):match("%.([%w]+)$")

    -- A favorite has its site's icon, when one is kept.
    if said == "favorite" and use("/Kosmos/Libraries/siteicons.lua")
         .draw_icon(g, x, y, size or 16, entry.attrs.address) then
      return
    end

    name = (said and ICONS[tostring(said)])
           or (ext and ICONS[ext:lower()]) or "file"
  end

  g:icon(x, y, name .. ".png", size)
end

return files
