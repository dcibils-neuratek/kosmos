-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- cp: copies a file.
--
--   cp notes.txt notes.bak      beside it
--   cp notes.txt /Home/archive  into a directory
--
-- A directory as the destination means "into it", which is the one piece of
-- shell behaviour worth keeping: `cp a /Home/archive` and
-- `cp a /Home/archive/a` name the same result, and not having to type the
-- name twice is most of what a shell is for.
--
-- No `-r`, and the refusal is `files.copy`'s rather than this program's. A
-- recursive copy has to decide what a half-finished one leaves behind, and
-- that is the same question `mkdir -p` is refused for: the honest answers
-- are "keep what was made" or "undo it", and the second is a transaction.

--
-- **The copy job** (`docs/transfer.md`, T5):
--
--   cp --job /Temporary/transfer-1     what Transfer and Tracker start
--
-- The file is a table, written by whoever starts the job:
--
--   { copies = { { from = "/Network/m700/home/diego/Movies",
--                  to = "/Home/Movies" }, ... },
--     answer = "ask",         -- or "replace", "skip" or "both", for every name taken
--     whole = true }          -- optional: Stop finishes the file it is on
--
-- Each copy is a file or a folder; a folder is made on the other side, then
-- each file in it. Each file is written as `name.part` and renamed when
-- whole, so a name that is there is a file that arrived whole. A job
-- started again on the same list finds the `.part`, compares its last 64 KB
-- with the source's at the same place, and goes on from its end when they
-- agree - from nothing when they do not. A name already there is set aside
-- and asked about, and the job goes on with the next file meanwhile.
--
-- Beside the file, as Tracker's zip and unzip jobs have them:
--
--   FILE.state     what a window reads on its own clock - state ("working",
--                  "done", "stopped", "failed"), files and files_done,
--                  bytes and bytes_done, current, rate (bytes a second over
--                  the last few), items { from, to, state, why }, and
--                  asking { to, ... }: the names waiting for an answer
--   FILE.stop      written by the window: the job ends between two pieces,
--                  the `.part` kept to go on from
--   FILE.answers   written by the window: { [to] = "replace", "skip" or
--                  "both", rest = the same } - "the same for the rest";
--                  "both" is Keep Both: the copy arrives under the next
--                  free name, "notes 2.txt", and the one there stays
--
-- **The loop over a file belongs in `files.copy`**, which is the one
-- function that moves a file's bytes - given an offset to start from and a
-- name to write to. It is here until `files.lua` takes it, since the job
-- was built in a lane that could not touch the library.

local files = use("/Kosmos/Libraries/files.lua")

local PIECE = 1024 * 1024            -- a megabyte a call, as `files.copy`
local CHECK = 64 * 1024              -- what a `.part` is held to (decision 7)

local function job(file)
  local spec = fs.read(file)

  if type(spec) ~= "table" or type(spec.copies) ~= "table" then
    print(("cp: %s has no job in it"):format(file))
    return
  end

  local regions = use("/Kosmos/Libraries/regions.lua")
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000   -- the counter's
  local tick_hz = (sys.info() or {}).tick_hz or 250                    -- the scheduler's
  local state = { state = "working", files = 0, files_done = 0, bytes = 0,
                  bytes_done = 0, rate = 0, items = {}, asking = {} }
  local said_at, rate_at, rate_bytes = 0, sys.ticks(), 0

  local function tell(final)
    local now = sys.ticks()

    if now - rate_at >= hz * 2 then
      state.rate = (state.bytes_done - rate_bytes) * hz // (now - rate_at)
      rate_at, rate_bytes = now, state.bytes_done
    end

    if final or now - said_at >= hz // 5 then
      said_at = now
      fs.write(file .. ".state", state)
    end
  end

  local function stopped()
    return fs.getattr(file .. ".stop") ~= nil
  end

  local buf, why = regions.unmapped(PIECE)
  local a = buf and regions.unmapped(CHECK)
  local b = a and regions.unmapped(CHECK)

  if not b then
    state.state, state.why = "failed", "no memory for the copy: " .. tostring(why)
    tell(true)
    regions.free(buf, a)
    return
  end

  -- What there is to do: folders first, each before what is in it, then
  -- the files - every one with its size, so the bar knows the whole.
  local folders, items = {}, {}

  local function plan(from, to)
    local at = fs.getattr(from)

    if not at then
      items[#items + 1] = { from = from, to = to, state = "failed",
                            why = "no such file" }
      return
    end

    if at.kind == "directory" then
      folders[#folders + 1] = to

      for _, name in ipairs(fs.list(from) or {}) do
        plan(files.join(from, name), files.join(to, name))
      end

      return
    end

    items[#items + 1] = { from = from, to = to, size = at.size or 0, state = "waiting" }
    state.files = state.files + 1
    state.bytes = state.bytes + (at.size or 0)
  end

  for _, c in ipairs(spec.copies) do
    if type(c) == "table" and c.from and c.to then
      plan(tostring(c.from), tostring(c.to))
    end
  end

  state.items = items
  tell(true)

  for _, dir in ipairs(folders) do
    local there = fs.getattr(dir)

    if not there then
      local ok, oops = fs.send(dir, { type = "mkdir" })

      if not ok then
        state.state, state.why = "failed", ("couldn't make %s: %s")
                                           :format(dir, tostring(oops))
        tell(true)
        regions.free(buf, a, b)
        return
      end
    elseif there.kind ~= "directory" then
      state.state, state.why = "failed", dir .. " is a file, so a folder can't go there"
      tell(true)
      regions.free(buf, a, b)
      return
    end
  end

  -- Whether a `.part`'s last bytes are the source's at the same place.
  local function agrees(from, part, size)
    local k = math.min(CHECK, size)
    local at = size - k

    if k == 0 then return true end

    local got1 = fs.read_into(from, a.cap, at, k)
    local got2 = fs.read_into(part, b.cap, at, k)

    return got1 == k and got2 == k
           and sys.region_read(a.cap, 0, k) == sys.region_read(b.cap, 0, k)
  end

  -- One file, into `.part` from where it can go on, then renamed: true,
  -- "stopped", or nil and why.
  local function one(item)
    local from, to, size = item.from, item.to, item.size
    local part = to .. ".part"
    local at = 0
    local was = fs.getattr(part)

    state.current = from

    if was and was.kind ~= "directory" and (was.size or 0) <= size
       and (was.size or 0) > 0 and agrees(from, part, was.size) then
      at = was.size
      item.resumed = at
    else
      -- Made empty - or cut, when a `.part` that does not agree is there.
      local made, oops = fs.size(part, 0, true)

      if not made then
        if was then fs.send(part, { type = "delete" }) end
        made, oops = fs.write_from_at(part, buf.cap, 0, 0, true)

        -- A Home held in memory takes no file in pieces: copied in one.
        if tostring(oops):find("no such operation", 1, true) then
          local ok, bad = files.copy(from, to)

          if not ok then return nil, tostring(bad) end

          state.bytes_done = state.bytes_done + size
          return true
        end

        if not made then return nil, part .. ": " .. tostring(oops) end
      end
    end

    state.bytes_done = state.bytes_done + at

    while at < size do
      if not spec.whole and stopped() then return "stopped" end

      local want = math.min(PIECE, size - at)
      local got, oops = fs.read_into(from, buf.cap, at, want)

      if got ~= want then
        return nil, ("couldn't read %s at %d: %s"):format(from, at, tostring(oops))
      end

      local put, bad = fs.write_from_at(part, buf.cap, at, want, true)

      if put ~= want then
        return nil, ("couldn't write %s at %d: %s"):format(part, at, tostring(bad))
      end

      at = at + want
      state.bytes_done = state.bytes_done + want
      tell(false)
    end

    -- Whole: a name that is there was answered "replace" to get here.
    if fs.getattr(to) then
      local gone, oops = fs.send(to, { type = "delete" })

      if not gone then return nil, "couldn't replace " .. to .. ": " .. tostring(oops) end
    end

    local ok, oops = fs.send(part, { type = "rename", to = to })

    if not ok then return nil, "couldn't rename " .. part .. ": " .. tostring(oops) end

    return true
  end

  local function answer_for(item)
    local answers = fs.read(file .. ".answers")
    local given = type(answers) == "table" and (answers[item.to] or answers.rest) or nil

    if given == nil and spec.answer and spec.answer ~= "ask" then given = spec.answer end

    return given
  end

  -- A pass over what is waiting. False once stopped.
  local function pass()
    for _, item in ipairs(items) do
      if item.state == "waiting" or item.state == "asking" then
        if spec.whole and stopped() then return false end

        local go = true

        if fs.getattr(item.to) then
          local given = answer_for(item)

          if given == "skip" then
            item.state, item.why, go = "skipped", "it was already there, so it stays as it was", false
            state.files_done = state.files_done + 1
            state.bytes_done = state.bytes_done + item.size
          elseif given == "both" then
            -- Keep Both (T6): the next free name, said in the item.
            local dir, name = item.to:match("^(.*)/([^/]+)$")
            local free = dir and files.free_name(dir ~= "" and dir or "/", name)

            if free then
              item.to = files.join(dir ~= "" and dir or "/", free)
            else
              item.state, item.why, go = "failed", "no free name beside " .. item.to, false
              state.files_done = state.files_done + 1
            end
          elseif given ~= "replace" then
            item.state, item.why, go = "asking", item.to .. " is there already", false
          end
        end

        if go then
          local ok, oops = one(item)

          if ok == "stopped" then return false end

          if ok then
            item.state, item.why = "done", nil
          else
            item.state, item.why = "failed", oops
          end

          state.files_done = state.files_done + 1
        end

        state.asking = {}

        for _, x in ipairs(items) do
          if x.state == "asking" then state.asking[#state.asking + 1] = x.to end
        end

        tell(true)
      end
    end

    return true
  end

  local going = pass()

  -- The names asked about, gone over again as answers arrive.
  while going and #state.asking > 0 do
    if stopped() then going = false break end
    sys.sleep(math.max(1, tick_hz // 5))       -- scheduler ticks: a fifth of a second
    going = pass()
  end

  state.current = nil

  if not going then
    state.state = "stopped"
  else
    local failed = 0

    for _, item in ipairs(items) do
      if item.state == "failed" then failed = failed + 1 end
    end

    state.state = failed == 0 and "done" or "failed"
    state.why = failed > 0 and ("couldn't copy %d of %d"):format(failed, #items) or nil
  end

  tell(true)
  regions.free(buf, a, b)
  print(("cp: %s - %d of %d files, %s"):format(state.state, state.files_done, state.files,
                                               files.size(state.bytes_done)))
end

local words = files.words(args)

if words[1] == "--job" and words[2] then
  job(words[2])
  return
end

local a, b = table.unpack(words, 1, 2)

if not a or not b then
  print("cp: cp <from> <to>")
  return
end

local from = files.abs(a, cwd)
local to   = files.abs(b, cwd)

local there = fs.getattr(to)

if there and there.kind == "directory" then
  to = files.join(to, from:match("([^/]+)$") or from)
end

local ok, err = files.copy(from, to)

if not ok then
  print("cp: " .. tostring(err))
  return
end

print("copied to " .. to)
