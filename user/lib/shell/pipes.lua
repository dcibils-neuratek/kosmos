-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A pipeline's programs, served side by side (`docs/shell.md`, S7).
--
--   log -f | grep error | head -n 3
--
-- **Every stage runs at once, and the shell is the pipe.** There is no
-- descriptor to hand from one process to another (`design.md` §17), so
-- each program is handed an endpoint of the shell's as its
-- `/Devices/console`, and what one stage writes is kept here until the next
-- one reads it - a line per `read`, as a console gives them. A producer that
-- never ends is no longer a pipe that never shows anything: `grep` sees each
-- line as `log -f` prints it.
--
-- This file is the bookkeeping and nothing else: which stage is waiting to
-- read, what is held between two stages, who has ended, who to stop. The
-- host - `shell_main`, which owns the endpoints and the processes - hands
-- it each request as it arrives and carries out what it answers:
--
--   { "reply", token, reply }   answer that request now; `reply` is a
--                               console reply as a table, `{}`,
--                               `{ line = }`, `{ seen = 1 }`, or
--                               `{ error = "end" | "bad_op" }`
--   { "show", text, colour }    the last stage's output, to the screen
--   { "kill", k }               stage k writes to a stage that has ended:
--                               stop it, as Unix's SIGPIPE does
--   { "console", token, kind }  with `opts.console`: the first stage asks
--                               the keyboard - kind "read" for a line,
--                               "raw" for keys - and the host answers it
--                               when the person has typed
--
-- **A request is held, not refused, when its answer is not here yet.** A
-- READ with no whole line waiting is answered when one arrives or when
-- the stage before ends; a WRITE into a pipe holding more than `limit`
-- bytes is answered when the reader has taken some - which is what keeps
-- a fast producer from filling the shell's memory with what a slow
-- consumer has not read. Holding a caller's reply is how the console
-- itself waits for a line, and costs nothing: the caller is parked in its
-- `call`.
--
-- Pure: requests in, actions out, so `tools/test_shell.lua` plays a
-- pipeline at it on the Mac.

local M = {}
M.__index = M

M.LIMIT = 64 * 1024        -- bytes held between two stages before a writer waits
M.LINE_MAX = 1024          -- the most a console's READ carries (`CON_TEXT_MAX`)

--
-- n         how many stages
-- opts.input       text the first stage reads, or nil for none (END at once)
-- opts.console     with no input, the first stage reads the keyboard: its
--                  READ and RAW are handed to the host to answer
-- opts.capture     true: the last stage's output is kept, for `output()`
-- opts.interrupted function() -> true when Control-C was pressed
-- opts.limit       bytes held before a writer waits (M.LIMIT)
--
function M.new(n, opts)
  opts = opts or {}

  local p = setmetatable({
    n = n,
    opts = opts,
    limit = opts.limit or M.LIMIT,
    held = {},          -- held[k]: text written by stage k-1, for stage k
    reader = {},        -- reader[k]: stage k's READ token, held
    writer = {},        -- writer[k]: stage k's WRITE token, held for room
    ended = {},         -- ended[k]: its exit code
    killed = {},        -- killed[k]: asked to be stopped
    told = {},          -- told[k]: stage k has been told of a Control-C
    interrupt = false,
    kept = {},          -- the captured output
    code = nil,         -- the last stage's code
    left = n,           -- stages not ended yet
  }, M)

  for k = 1, n do p.held[k] = "" end

  -- The first stage reads what it was given, all of it there already, as
  -- if a stage before it had written it and ended.
  p.held[1] = opts.input or ""

  return p
end

-- Whether stage k's input is finished: nothing more will ever come.
function M:source_done(k)
  return k == 1 or self.ended[k - 1] ~= nil
end

--
-- The next line for stage k, or nil and whether it is the end. A line is
-- given without its newline; a last line with none is given as it is; a
-- line longer than a console's READ carries is given in pieces.
--
function M:take_line(k)
  local text = self.held[k]
  local nl = text:find("\n", 1, true)

  if nl and nl - 1 <= M.LINE_MAX then
    self.held[k] = text:sub(nl + 1)
    return text:sub(1, nl - 1)
  end

  if #text > M.LINE_MAX then
    self.held[k] = text:sub(M.LINE_MAX + 1)
    return text:sub(1, M.LINE_MAX)
  end

  if self:source_done(k) then
    if text ~= "" then
      self.held[k] = ""
      return text
    end

    return nil, true
  end

  return nil, false
end

-- Answer stage k's held READ if it can be answered now, and let its writer
-- go on if there is room again.
function M:settle(k, acts)
  if self.reader[k] then
    local line, finished = self:take_line(k)

    if line then
      acts[#acts + 1] = { "reply", self.reader[k], { line = line } }
      self.reader[k] = nil
    elseif finished then
      acts[#acts + 1] = { "reply", self.reader[k], { error = "end" } }
      self.reader[k] = nil
    end
  end

  local w = k - 1

  if w >= 1 and self.writer[w] and #self.held[k] <= self.limit then
    acts[#acts + 1] = { "reply", self.writer[w], {} }
    self.writer[w] = nil
  end
end

function M:kill(k, acts)
  if not self.killed[k] and self.ended[k] == nil then
    self.killed[k] = true
    acts[#acts + 1] = { "kill", k }
  end
end

--
-- A request from stage k. `op` is "write", "read", "poll", "keys" or
-- anything else; `text` and `colour` are a write's.
--
function M:request(k, op, token, text, colour)
  local acts = {}

  if op == "write" then
    if k == self.n then
      if self.opts.capture then
        self.kept[#self.kept + 1] = text
      else
        acts[#acts + 1] = { "show", text, colour }
      end

      acts[#acts + 1] = { "reply", token, {} }
      return acts
    end

    -- Into a stage that has ended: nobody will read it. Answered, so the
    -- program is not left in its call, and stopped.
    if self.ended[k + 1] ~= nil then
      acts[#acts + 1] = { "reply", token, {} }
      self:kill(k, acts)
      return acts
    end

    self.held[k + 1] = self.held[k + 1] .. tostring(text or "")

    if #self.held[k + 1] > self.limit then
      self.writer[k] = token            -- answered when the reader catches up
    else
      acts[#acts + 1] = { "reply", token, {} }
    end

    self:settle(k + 1, acts)
    return acts
  end

  if (op == "read" or op == "raw") and k == 1 and self.opts.console
     and self.opts.input == nil then
    acts[#acts + 1] = { "console", token, op }
    return acts
  end

  if op == "read" then
    if self.reader[k] then
      acts[#acts + 1] = { "reply", token, { error = "busy" } }
      return acts
    end

    self.reader[k] = token
    self:settle(k, acts)
    return acts
  end

  if op == "poll" then
    -- One Control-C is every stage's: whichever stage's poll saw it, each
    -- of them is told once.
    if not self.interrupt and self.opts.interrupted and self.opts.interrupted() then
      self.interrupt = true
    end

    local seen = self.interrupt and not self.told[k]

    if seen then self.told[k] = true end

    acts[#acts + 1] = { "reply", token, { seen = seen and 1 or 0 } }
    return acts
  end

  if op == "keys" then
    acts[#acts + 1] = { "reply", token, {} }
    return acts
  end

  -- RAW, WAIT, POINTER: a program in a pipe has no keyboard.
  acts[#acts + 1] = { "reply", token, { error = "end" } }
  return acts
end

--
-- Stage k has ended with `code`. The one after it can now be told its
-- input has ended; the one before it, if it is waiting for room to write
-- into it, is stopped.
--
function M:ended_with(k, code)
  local acts = {}

  if self.ended[k] ~= nil then return acts end

  self.ended[k] = code or 0
  self.left = self.left - 1
  self.reader[k], self.writer[k] = nil, nil

  if k == self.n then self.code = code or 0 end

  if k < self.n then self:settle(k + 1, acts) end

  if k > 1 and self.writer[k - 1] then
    acts[#acts + 1] = { "reply", self.writer[k - 1], {} }
    self.writer[k - 1] = nil
    self:kill(k - 1, acts)
  end

  return acts
end

-- Whether every stage has ended.
function M:finished() return self.left <= 0 end

-- The last stage's code, as a pipeline's status is.
function M:status() return self.code or 0 end

-- What the last stage printed, when it was captured.
function M:output() return table.concat(self.kept) end

return M
