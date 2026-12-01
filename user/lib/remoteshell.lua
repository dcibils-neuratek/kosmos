-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- remoteshell: a command line served to somebody at the other end of a
-- connection - `telnetd`'s sessions and `sshd`'s, one copy (`docs/ssh.md`,
-- *sshd*: "a second copy of that code would be exactly what the premise
-- calls a defect").
--
--   local sh = remoteshell.new{
--     send   = function(text) ... end,  -- output for the connection, "\n" lines
--     prompt = "kosmos> ",              -- or false: a command, no prompt
--     words  = { get = function(sh, rest) ... end },  -- the server's own
--     ran    = function(name, line) ... end,          -- noted, for the log
--     ended  = function(code) ... end,  -- a command's program ended (no prompt)
--   }
--   sh:typed(line)          -- a line from the other end
--   sh:interrupt()          -- Control-C
--   sh:step()               -- its programs answered, the next line taken
--   sh:finished(id, code)   -- from `sys.wait`: true when it was this one's
--   sh:close()
--
-- **A session is a console.** A program run here is handed the session's
-- endpoint as its `/Devices/console`, as the Terminal hands itself: what it
-- writes goes to `send`, and a line typed at the other end is what its
-- `read` gets. No program can tell it is not at the machine, which is the
-- design rather than a trick - a name resolves to a capability, and "the
-- console" is whatever it was handed.
--
-- `cd`, `pwd`, `help` and `exit` are the session's own, with whatever the
-- server adds in `words`; anything else is a program, found as the shell
-- finds one, run in the session's folder, and its exit code said when it
-- is not 0.

local con = use("/Kosmos/Kits/console")
local files = use("/Kosmos/Libraries/files.lua")

local M = {}
local Shell = {}
Shell.__index = Shell

function M.new(o)
  local ep = sys.endpoint()

  if not ep then return nil, "no endpoint for a console" end

  return setmetatable({
    ep = ep, send = o.send, words = o.words or {}, ran = o.ran, ended = o.ended,
    prompt_text = o.prompt, cwd = o.cwd or "/Home",
    lines = {}, interrupts = 0, child = nil, running_name = nil,
    reader = nil, leaving = false,
  }, Shell)
end

function Shell:prompt()
  if self.prompt_text then self.send(self.prompt_text) end
end

function Shell:typed(line)
  self.lines[#self.lines + 1] = line
end

function Shell:interrupt()
  self.interrupts = self.interrupts + 1
end

-- A line, run: a word the session answers, or a program.
function Shell:run(text)
  -- The first word, quoted when it has a space, and the rest exactly as
  -- typed for the program to read the same way (`files.words`).
  local first, rest = files.words(text, 1)
  local name = first[1]

  if not name then return self:finish_line(0) end

  if name == "exit" or name == "logout" then
    self.send("bye\n")
    self.leaving = true
    if not self.prompt_text and self.ended then self.ended(0) end
    return
  end

  if name == "cd" then
    local target = files.abs(files.words(rest)[1], self.cwd)

    if fs.list(target) then
      self.cwd = target
    else
      self.send("cd: " .. target .. ": not a folder\n")
      return self:finish_line(1)
    end

    return self:finish_line(0)
  end

  if name == "pwd" then
    self.send(self.cwd .. "\n")
    return self:finish_line(0)
  end

  if name == "help" then
    local out = {}

    for _, dir in ipairs({ "/Kosmos/Programs", "/Kosmos/Apps" }) do
      for _, f in ipairs(fs.list(dir) or {}) do
        out[#out + 1] = f:gsub("%.lua$", "")
      end
    end

    local own = { "cd", "pwd", "help", "exit" }

    for word in pairs(self.words) do own[#own + 1] = word end
    table.sort(own)

    self.send("this session's own: " .. table.concat(own, " ") .. "\n"
              .. "programs, and applications to `open`:\n  "
              .. table.concat(out, "  ") .. "\n")
    return self:finish_line(0)
  end

  -- The server's own: it says whether a prompt follows.
  if self.words[name] then
    return self.words[name](self, rest)
  end

  local path

  if name:match("%.lua$") or name:find("/", 1, true) then
    path = files.abs(name, self.cwd)
  else
    local page

    path, page = fs.program(name)

    -- A retired window's name: System Monitor on its page (`ns.program`).
    if page then rest = page .. ((rest and rest ~= "") and (" " .. rest) or "") end
  end

  if not path or not fs.getattr(path) then
    self.send(name .. ": no such program\n")
    return self:finish_line(127)
  end

  -- Handed this session as its console, detached, as the Terminal does;
  -- its output arrives as `write`s, and its end through `sys.wait`.
  local ok, err, id = run(path, rest, true,
                          { ["/Devices/console"] = { cap = self.ep, proto = "console" } },
                          self.cwd)

  if ok then
    self.child = id
    self.running_name = name
    if self.ran then self.ran(name, text:match("^%s*(.-)%s*$")) end
  else
    self.send(name .. ": " .. tostring(err) .. "\n")
    self:finish_line(126)
  end
end

-- A line that ran nothing: the prompt again, or - a command - its end.
function Shell:finish_line(code)
  if self.prompt_text then
    self:prompt()
  elseif self.ended then
    self.ended(code)
  end
end

-- The console protocol, answered for the session's programs.
function Shell:serve()
  while true do
    local bytes, who = sys.receive_raw(self.ep, true)

    if not bytes then return end

    local req = con.decode_request(bytes)
    local reply

    if not req then
      reply = { error = con.ERR_BAD_OP }
    elseif req.op == con.WRITE then
      self.send(req.text)
      reply = {}
    elseif req.op == con.READ then
      -- A line typed while the program runs is its; none yet, and the reply
      -- waits for one rather than saying there is nothing.
      if #self.lines > 0 then
        reply = { line = table.remove(self.lines, 1) }
      else
        self.reader = who
      end
    elseif req.op == con.POLL then
      reply = { seen = self.interrupts > 0 and 1 or 0 }
      self.interrupts = 0
    elseif req.op == con.KEYS then
      reply = {}
    else
      reply = { error = con.ERR_BAD_OP }
    end

    if reply then
      pcall(sys.reply_raw, who, con.encode_reply(reply))
    end
  end
end

-- Its programs answered, and a line handed to the one waiting for it or,
-- when nothing runs, run.
function Shell:step()
  self:serve()

  if self.reader and #self.lines > 0 then
    pcall(sys.reply_raw, self.reader,
          con.encode_reply({ line = table.remove(self.lines, 1) }))
    self.reader = nil
  elseif not self.child and not self.leaving and #self.lines > 0 then
    self:run(table.remove(self.lines, 1))
  end
end

-- A program that ended: true when it was this session's, whose prompt
-- comes back - or, for a command, whose end is said.
function Shell:finished(id, code)
  if self.child ~= id then return false end

  self:serve()
  self.child = nil
  self.running_name = nil

  if self.reader then
    pcall(sys.reply_raw, self.reader, con.encode_reply({ error = con.ERR_BAD_OP }))
    self.reader = nil
  end

  if self.prompt_text then
    if code and code ~= 0 then self.send(("(exit code %d)\n"):format(code)) end
    self:prompt()
  elseif self.ended then
    self.ended(code or 0)
  end

  return true
end

function Shell:close()
  if self.ep then sys.destroy(self.ep) end
  self.ep = nil
end

return M
