-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The shell: a line typed at the prompt, carried out (`docs/shell.md`).
--
-- The other files here each do one thing - `lexer`, `parse`, `expand`,
-- `glob`, `history`, `complete`, `prompt`, `lineedit` - and this is where
-- they meet: it decides whether a line is Lua or a command, walks the tree
-- the parser made, holds the variables, the functions, the aliases, the
-- directory stack and the jobs, and answers the builtins.
--
-- **It runs nothing itself.** A program is started by `opts.run`, which the
-- shell's host passes in - init's `shell_main`, a Terminal, the host test -
-- because starting a process is a capability question and this file holds
-- no capabilities: it is handed what to call. The same goes for Lua
-- (`opts.lua`), the namespace (`opts.fs`) and the console (`opts.out`).
-- So everything here runs on the Mac, against a fake namespace and a fake
-- runner (`tools/test_shell.lua`), and the machine's shell and a window's
-- shell are one shell.
--
-- **Pipes and redirections are the shell holding the bytes**, not a
-- descriptor handed between processes - there are none to hand
-- (`docs/design.md` §17). `a | b` runs `a` with what it prints captured,
-- and runs `b` with that as what it reads; `> file` captures and writes the
-- file when the command ends. What `opts.run` has to do for that is say
-- whether it should capture a program's console and what the program reads
-- from it (`docs/shell.md`, *For the main session*).
--
--   local shell = use("/Kosmos/Libraries/shell/shell.lua")
--   local sh = shell.new{ fs = fs, out = write, run = run, ... }
--   sh:start()                    -- the rc file and the history
--   local status, more = sh:line("ls /Home | grep notes")

local lexer = use("/Kosmos/Libraries/shell/lexer.lua")
local parse = use("/Kosmos/Libraries/shell/parse.lua")
local expand = use("/Kosmos/Libraries/shell/expand.lua")
local glob = use("/Kosmos/Libraries/shell/glob.lua")
local history = use("/Kosmos/Libraries/shell/history.lua")
local complete = use("/Kosmos/Libraries/shell/complete.lua")
local prompt = use("/Kosmos/Libraries/shell/prompt.lua")
local lineedit = use("/Kosmos/Libraries/shell/lineedit.lua")
local arith = use("/Kosmos/Libraries/shell/arith.lua")

local M = {}
M.__index = M

-- Where a person's shell keeps what it keeps (`layout.html`: every
-- preference under `/Home/Preferences`, a folder when it is more than one
-- table - as `VPN` is).
-- Kept where every program's settings are, named through the settings
-- kit rather than spelt out (`prefs.lua`, `make host-check`): the rc is a
-- script and the history lines, so they are handed as paths, not read as
-- settings.
local prefs = use("/Kosmos/Libraries/prefs.lua")

M.RC = prefs.path("shell/rc")
M.HISTORY = prefs.path("shell/history")

local LUA_KEYWORDS = {
  ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true,
  ["elseif"] = true, ["end"] = true, ["false"] = true, ["for"] = true,
  ["function"] = true, ["goto"] = true, ["if"] = true, ["in"] = true,
  ["local"] = true, ["nil"] = true, ["not"] = true, ["or"] = true,
  ["repeat"] = true, ["return"] = true, ["then"] = true, ["true"] = true,
  ["until"] = true, ["while"] = true,
}

--------------------------------------------------------------------------
-- Lua, or a command?
--
-- The prompt has been a Lua REPL with commands in front of it since it was
-- written, and stays one: `2 + 2`, `fs.list("/Home")` and
-- `for i = 1, 3 do print(i) end` are Lua, and `ls /Home | grep x` is not.
-- The rule, in order:
--
--   1. `=expr` is Lua, always - the explicit spelling (Lua 5.1's own REPL).
--   2. `/name ...` is the command `name`, always - the slash this prompt
--      has always had for a word Lua also knows (`/print`).
--   3. A first word ending in `.lua` is a file to run, as it was.
--   4. A line Lua cannot compile is a command line. `for f in *.txt; do`,
--      `ls -l`, `a | b`, `x=1; echo $x` - none of them is Lua.
--   5. A line Lua can compile is Lua when **Lua could do something with
--      it**: its first word is a keyword or names something in Lua
--      (`print`, `fs`, `help`), it starts with something no command does
--      (a digit, `(`, `{`, a quote), or it assigns (`x = 3`, `a, b = 1, 2`).
--      But `x=pear`, with nothing round the `=`, is the shell's assignment,
--      unless its value is Lua's own (`t={1, 2}`, `l=fs.list("/")`).
--   6. Anything else is a command: `ls` compiles - it is `return ls` - and
--      means nothing to Lua, so it means the program.
--
-- Rule 5 is the old rule (`shadows_lua`) with one change, and the change is
-- the reason the line is compiled at all: `if`, `for` and `while` are Lua's
-- keywords *and* the shell's, and which language a line is in is decided
-- by which of the two can read it rather than by its first word.
--------------------------------------------------------------------------

local function compiles(src)
  local chunk, why = load("return " .. src, "=classify", "t", {})

  if chunk then return true end

  chunk, why = load(src, "=classify", "t", {})

  return chunk ~= nil, why
end

--
-- "lua", "shell" or "empty", and the text to give it: the `=` and the `/`
-- of rules 1 and 2 are taken off. A third result, true, says a Lua line is
-- unfinished - `function f()` - so the prompt asks for the next line.
--
function M.classify(line, lua_name)
  lua_name = lua_name or function() return false end

  local text = line:match("^%s*(.-)%s*$")

  if text == "" or text:match("^#") then return "empty", text end

  if text:sub(1, 1) == "=" then return "lua", "return " .. text:sub(2) end

  local slashed = text:match("^/([%a][%w_%-]*)%f[%s%z]")

  if slashed and not slashed:match("%.lua$") then
    return "shell", text:sub(2), false, true
  end

  -- The first word, a quoted one whole: `"/Home/my programs/hi.lua"`.
  local first = text:match('^"([^"]*)"') or text:match("^'([^']*)'")
                or text:match("^[^%s;&|<>()]+") or ""
  local word = text:match("^[%a_][%w_]*") or ""
  local after = text:sub(#word + 1)

  -- 3: a file to run, unless its stem is something Lua has (`t.lua`).
  if first:match("%.lua$") then
    local stem = first:match("^([%a_][%w_]*)%.lua$")

    if not (stem and lua_name(stem)) then return "shell", text end
  end

  local ok, why = compiles(text)

  if not ok then
    -- Lua that is only unfinished: `function f()`, `for i = 1, 3 do`.
    if LUA_KEYWORDS[word] and tostring(why):match("<eof>$") then
      return "lua", text, true
    end

    return "shell", text
  end

  if word == "" then return "lua", text end                     -- 5: 2 + 2

  -- `name=value` with nothing round the `=` is the shell's assignment, as
  -- in every shell: `x=pear` then `echo $x`. It compiles as Lua too, where
  -- it set a global to nil (`pear` is no Lua name). `x = 3`, spaced, stays
  -- Lua, and so does a value only Lua could mean: `t={1, 2}`, `n=(2+3)`,
  -- `l=fs.list("/")`.
  local value = text:match("^[%a_][%w_]*=([^=].*)$")

  if value and not value:match("^[{(]") and not value:find("(", 1, true) then
    return "shell", text
  end
  if LUA_KEYWORDS[word] or lua_name(word) then return "lua", text end
  if after:match("^%s*=[^=]") or after:match("^%s*,") then return "lua", text end

  return "shell", text
end

--------------------------------------------------------------------------
-- What carries a command's output and input.
--
-- `write` is where it prints - the console, or a buffer when something is
-- capturing - and `capture` says which, so a program is told whether to
-- print to the console or hand its output back. `input` is what it reads:
-- nil for the console, or a reader over text a pipe or a `<` gave it,
-- shared, so `cat f | while read line; do ...; done` takes one line per
-- `read`.
--------------------------------------------------------------------------

local function reader(text)
  local r = { text = text or "", at = 1 }

  function r.line()
    if r.at > #r.text then return nil end

    local nl = r.text:find("\n", r.at, true)
    local line

    if nl then
      line, r.at = r.text:sub(r.at, nl - 1), nl + 1
    else
      line, r.at = r.text:sub(r.at), #r.text + 1
    end

    return line
  end

  function r.rest()
    local rest = r.text:sub(r.at)

    r.at = #r.text + 1
    return rest
  end

  return r
end

local function buffer()
  local parts = {}
  local b = {}

  function b.write(text) parts[#parts + 1] = tostring(text) end
  function b.text() return table.concat(parts) end

  return b
end

-- Control flow, carried by `error` so a `return` deep in a loop in a
-- function ends the function.
local CTL = {}

local function ctl(kind, value) error({ [CTL] = kind, value = value }, 0) end

local function is_ctl(e) return type(e) == "table" and e[CTL] ~= nil end

--------------------------------------------------------------------------

--
-- opts:
--   fs          list, getattr, read, write (and canonical, when it has one)
--   files       the files library (`/Kosmos/Libraries/files.lua`)
--   out         function(text, colour): the console
--   run         function(argv, how) -> status, output, id - a program;
--               how = { args, cwd, capture, input, detach }
--   exists      function(name) -> truthy when a program by that name exists
--   programs    function() -> names, for completion
--   commands    { name = function(argv, ctx) -> status }, the host's own
--   raw         { name = true }: commands handed the rest of the line as
--               typed (`def`, whose argument is Lua)
--   lua         function(src) -> status: a line of Lua, run
--   lua_name    function(word) -> bool: whether Lua knows the word
--   lua_var     function(name) -> value: a Lua global, for `$name`
--   read_line   function(prompt) -> text or nil: `read` at the console
--   alive       function(id) -> bool; wait = function(id) -> status
--   host, clock function() -> the machine's name; the time as a table
--   home, cwd   where ~ is, and where the shell starts
--   can_exit    whether `exit` may end this shell; on_exit(status)
--   rc, history_file   paths, or false for none
--
function M.new(opts)
  opts = opts or {}

  local sh = setmetatable({
    opts = opts,
    fs = opts.fs,
    files = opts.files or use("/Kosmos/Libraries/files.lua"),
    vars = { HOME = opts.home or "/Home", PROMPT = prompt.DEFAULT, PS2 = "> " },
    funcs = {},
    aliases = { aliases = "alias" },
    params = {},
    script_name = "kosmos",
    status = 0,
    dirs = {},
    jobs = {},
    next_job = 1,
    set = { errexit = false, xtrace = false, nocaseglob = false, nullglob = false },
    locals = nil,                       -- the innermost function's saved values
    loops = 0,
    pending = nil,                      -- a line not finished yet
    history = history.new(),
  }, M)

  sh.cwd = opts.cwd or "/"
  sh.vars.PWD = sh.cwd

  return sh
end

function M:say(text, colour) self.opts.out(text, colour) end

function M:path(name)
  return self.files.abs(name, self.cwd)
end

--------------------------------------------------------------------------
-- Variables.
--------------------------------------------------------------------------

function M:get(name)
  local v = self.vars[name]

  if v ~= nil then return v end

  -- A Lua global with a plain value is a variable as well, so a number
  -- worked out at the prompt in Lua can be handed to a command:
  -- `n = #fs.list("/Home")` and then `echo $n`.
  if self.opts.lua_var then
    local lv = self.opts.lua_var(name)
    local kind = type(lv)

    if kind == "string" or kind == "number" or kind == "boolean" then
      return tostring(lv)
    end
  end

  return nil
end

-- One table of variables, as in sh: a function's `local` keeps the old
-- value aside and puts it back, rather than there being a scope to look in.
function M:setvar(name, value)
  self.vars[name] = value
end

function M:special(c)
  if c == "?" then return tostring(self.status) end
  if c == "#" then return tostring(#self.params) end
  if c == "0" then return self.script_name end
  if c == "*" or c == "@" then return table.concat(self.params, " ") end
  if c == "@list" then return self.params end
  if c == "!" then return self.vars["!"] or "" end   -- the last job started with &
  if c:match("^%d$") then return self.params[tonumber(c)] or "" end
  return ""
end

--
-- `$((...))`: bash's arithmetic, integers and C's operators
-- (`arith.lua`), on the shell's variables - which it may set, as
-- `$((n += 1))` does. Lua's own is `= expr` at the prompt.
--
function M:arith(expr)
  local sh = self

  return arith.eval(expr,
                    function(name) return sh:get(name) end,
                    function(name, v) sh:setvar(name, v) end)
end

-- What expansion is handed: this shell, seen through the questions
-- `expand.lua` asks.
function M:ctx()
  local sh = self

  return {
    var = function(name) return sh:get(name) end,
    set = function(name, v) sh:setvar(name, v) end,
    special = function(c) return sh:special(c) end,
    subst = function(src) return sh:capture(src) end,
    arith = function(expr) return sh:arith(expr) end,
    home = sh.vars.HOME,
    nullglob = sh.set.nullglob,
    glob = function(pattern)
      return (glob.expand(pattern, sh.fs, sh.cwd,
                          { fold = sh.set.nocaseglob, abs = sh.files.abs }))
    end,
  }
end

--------------------------------------------------------------------------
-- Running the tree.
--------------------------------------------------------------------------

local exec_list, exec_node

-- `$(...)`: a list run with what it prints kept, and handed back.
function M:capture(src)
  local tree, why = parse.text(src, self.aliases)

  if not tree then
    error({ shell_error = "$(" .. src .. "): " .. tostring(why) }, 0)
  end

  local b = buffer()
  local io = { write = b.write, err = b.write, capture = true, input = nil }

  exec_list(self, tree, io)
  return b.text()
end

-- The words of a command, expanded, with errors turned into a failed
-- command rather than a stopped shell.
local function words_of(sh, raws, io)
  local ok, words = pcall(expand.words, raws, sh:ctx())

  if ok then return words end
  if is_ctl(words) then error(words, 0) end

  io.err("kosmos: " .. tostring(type(words) == "table" and words.shell_error or words) .. "\n")
  return nil
end

local function string_of(sh, raw, io)
  local ok, s = pcall(expand.string, raw, sh:ctx())

  if ok then return s end
  if is_ctl(s) then error(s, 0) end

  io.err("kosmos: " .. tostring(type(s) == "table" and s.shell_error or s) .. "\n")
  return nil
end

--
-- A command's redirections, applied: a new `io`, and what to do when the
-- command ends - write the files it was printing to. Nil when a file it
-- was to read is not there.
--
-- `/dev/null` is understood by name, as nowhere: there is no such device
-- here, and every script ever written says it.
--
local function redirect(sh, redirs, io)
  if not redirs or #redirs == 0 then return io, function() return true end end

  local new = { write = io.write, err = io.err, capture = io.capture, input = io.input }
  local outputs = {}

  local function sink(path, append)
    if path == "/dev/null" then
      return function() end, true
    end

    local b = buffer()

    outputs[#outputs + 1] = { path = sh:path(path), append = append, b = b }
    return b.write, true
  end

  for _, r in ipairs(redirs) do
    local target = not r.here and string_of(sh, r.target, io)

    if not (r.here or target) then return nil end

    if r.here then
      -- A here-document: its lines, read by the lexer, are what is read -
      -- expanded unless its delimiter was quoted.
      local text = r.here.body or ""

      if r.here.expand then
        local ok, s = pcall(expand.here, text, sh:ctx())

        if not ok then
          if is_ctl(s) then error(s, 0) end
          io.err("kosmos: " .. tostring(type(s) == "table" and s.shell_error or s) .. "\n")
          return nil
        end

        text = s
      end

      new.input = reader(text)
    elseif r.v == "<<<" then
      -- A here-string, bash's: the word and a newline are what is read.
      new.input = reader(target .. "\n")
    elseif r.v == "<" then
      if target == "/dev/null" then
        new.input = reader("")
      else
        local text = sh.fs.read(sh:path(target))

        if type(text) ~= "string" then
          io.err("kosmos: " .. target .. ": no such file\n")
          return nil
        end

        new.input = reader(text)
      end
    elseif r.v == ">&" then
      -- `2>&1`: what the shell says goes where the output goes; `>&2` the
      -- other way.
      if r.fd == 2 and target == "1" then
        new.err = new.write
      elseif r.fd == 1 and target == "2" then
        new.write = new.err
      else
        io.err("kosmos: " .. r.fd .. ">&" .. target .. ": not a descriptor this shell has\n")
        return nil
      end
    elseif r.v == "&>" then
      local w = sink(target, false)

      new.write, new.err, new.capture = w, w, true
    else
      local w = sink(target, r.v == ">>")

      if r.fd == 2 then
        new.err = w
      else
        new.write, new.capture = w, true
      end
    end
  end

  return new, function()
    for _, o in ipairs(outputs) do
      local text = o.b.text()

      if o.append then
        local before = sh.fs.read(o.path)

        if type(before) == "string" then text = before .. text end
      end

      local ok, why = sh.fs.write(o.path, text)

      if not ok then
        io.err("kosmos: " .. o.path .. ": " .. tostring(why) .. "\n")
        return false
      end
    end

    return true
  end
end

local builtins = {}
M.builtins = builtins

-- What a command can be, in the order a name is looked for.
function M:kind_of(name)
  if self.funcs[name] then return "function" end
  if builtins[name] then return "builtin" end
  if self.opts.commands and self.opts.commands[name] then return "command" end
  if name:find("/", 1, true) or name:match("%.lua$") or name:match("%.sh$") then
    return self.fs.getattr(self:path(name)) and "file" or nil
  end
  if self.opts.exists and self.opts.exists(name) then return "program" end
  return nil
end

-- A function called: its own `$1`... and its own `local`s, put back after.
local function call_function(sh, name, argv, io)
  local saved_params, saved_locals, saved_name = sh.params, sh.locals, sh.script_name
  local frame = {}

  sh.params = { table.unpack(argv, 2) }
  sh.locals = frame
  sh.script_name = saved_name

  local ok, e = pcall(exec_node, sh, sh.funcs[name], io)

  sh.params, sh.locals = saved_params, saved_locals

  for var, old in pairs(frame) do
    if old == false then sh.vars[var] = nil else sh.vars[var] = old end
  end

  if ok then return e end
  if is_ctl(e) and e[CTL] == "return" then return e.value end
  error(e, 0)
end

--
-- A script, `./x.sh` or `source x`: its lines in this shell, with its own
-- `$0` and arguments. `isolated` is a script run by name, which keeps
-- nothing - its `cd` and its variables end with it - as a script run
-- by bash is a process of its own; `source` keeps everything, as `.` does.
--
function M:script(path, args, io, isolated)
  local text = self.fs.read(path)

  if type(text) ~= "string" then
    io.err("kosmos: " .. path .. ": no such file\n")
    return 1
  end

  local tree, why = parse.text(text, self.aliases)

  if not tree then
    io.err("kosmos: " .. path .. ": " .. tostring(why) .. "\n")
    return 2
  end

  local saved = isolated and self:snapshot()
  local saved_params, saved_name = self.params, self.script_name

  self.params, self.script_name = args, path

  local ok, e = pcall(exec_list, self, tree, io)

  self.params, self.script_name = saved_params, saved_name
  if saved then self:restore(saved) end

  if ok then return e end
  if is_ctl(e) and (e[CTL] == "return" or e[CTL] == "exit") then return e.value end
  error(e, 0)
end

-- Everything a subshell must not leak, kept so it can be put back.
function M:snapshot()
  local function copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
  end

  return { vars = copy(self.vars), funcs = copy(self.funcs), aliases = copy(self.aliases),
           cwd = self.cwd, dirs = copy(self.dirs), set = copy(self.set) }
end

function M:restore(s)
  self.vars, self.funcs, self.aliases = s.vars, s.funcs, s.aliases
  self.cwd, self.dirs, self.set = s.cwd, s.dirs, s.set
end

--
-- A program. What `kill %1` means is worked out here: a job's number to
-- its process, as bash does for its own `kill`.
--
local function run_program(sh, argv, io, detach)
  local run = sh.opts.run

  if not run then
    io.err("kosmos: " .. argv[1] .. ": this shell cannot start programs\n")
    return 126
  end

  if argv[1] == "kill" then
    for i = 2, #argv do
      local n = argv[i]:match("^%%(%d+)$")
      local job = n and sh.jobs[tonumber(n)]

      if job then argv[i] = tostring(job.id) end
    end
  end

  local name = argv[1]

  if name:find("/", 1, true) or name:match("%.lua$") then
    name = sh:path(name)
  end

  local how = {
    args = sh.files.line({ table.unpack(argv, 2) }),
    cwd = sh.cwd,
    capture = io.capture,
    input = io.input and io.input.rest() or nil,
    detach = detach,
  }

  local args = { name, table.unpack(argv, 2) }
  local status, output, id = run(args, how)

  if io.capture and output then io.write(output) end

  return tonumber(status) or (status and 0 or 1), id
end

local function exec_simple(sh, node, io)
  local io2, finish = redirect(sh, node.redirs, io)

  if not io2 then return 1 end

  local argv = words_of(sh, node.words, io2)

  if not argv then return 1 end

  -- Assignments alone set variables; before a command they hold for it
  -- and are put back. A program sees none of them - nothing in Kosmos
  -- inherits an environment (`docs/shell.md`, *Not here*).
  local values = {}

  for i, a in ipairs(node.assigns) do
    local v = string_of(sh, a.raw, io2)

    if not v then return 1 end
    values[i] = v
  end

  if #argv == 0 then
    for i, a in ipairs(node.assigns) do sh:setvar(a.name, values[i]) end
    finish()
    return 0
  end

  local saved = {}

  for i, a in ipairs(node.assigns) do
    saved[a.name] = sh.vars[a.name] or false
    sh.vars[a.name] = values[i]
  end

  if sh.set.xtrace then
    sh:say("+ " .. sh.files.line(argv) .. "\n", "dim")
  end

  local name = argv[1]
  local status
  local ok, e = pcall(function()
    local kind = sh:kind_of(name)

    if kind == "function" then
      status = call_function(sh, name, argv, io2)
    elseif kind == "builtin" then
      status = builtins[name](sh, argv, io2)
    elseif kind == "command" then
      status = sh.opts.commands[name](argv, {
        write = io2.write, err = io2.err, capture = io2.capture,
        input = io2.input, cwd = sh.cwd, shell = sh,
        rest = sh.files.line({ table.unpack(argv, 2) }),
      })
    elseif kind == "file" and name:match("%.sh$") then
      status = sh:script(sh:path(name), { table.unpack(argv, 2) }, io2, true)
    elseif kind == "file" or kind == "program" then
      status = run_program(sh, argv, io2, false)
    else
      io2.err("kosmos: " .. name .. ": no such command or program\n")
      status = 127
    end
  end)

  for var, old in pairs(saved) do
    if old == false then sh.vars[var] = nil else sh.vars[var] = old end
  end

  if not ok then error(e, 0) end

  if not finish() then return 1 end
  return tonumber(status) or 0
end

--
-- A pipeline: each command but the last printing into a buffer, and the
-- next reading it. One after the other, not side by side - a command's
-- output is all there before the next starts, the way MS-DOS's pipes were
-- and Unix's are not (`docs/shell.md`, *Pipes*).
--
--
-- **Side by side, when the host can and every stage is a program**
-- (`docs/shell.md`, S7): the stages handed to `opts.run_pipe` together,
-- which starts them all and serves them at once (`pipes.lua`), so a
-- producer that never ends shows its lines as they come. Only a program
-- can run beside another - a builtin or a function is this shell, and it
-- has one thread - so a pipe with one of those in it stays one stage after
-- another. So does a redirection anywhere but on the ends: `<` on the
-- first stage, `>` on the last.
--
-- Decided from the words as typed, before anything is expanded, so a
-- `$(...)` in a stage runs once whichever way the pipe goes.
--
local INPUT_REDIRS = { ["<"] = true, ["<<"] = true, ["<<<"] = true }

local function side_by_side(sh, node, io)
  if not sh.opts.run_pipe or #node.cmds < 2 then return nil end

  for i, cmd in ipairs(node.cmds) do
    if cmd.k ~= "simple" or #cmd.words == 0 then return nil end

    local first = cmd.words[1]

    if not first:match("^[%w_%./%-]+$") then return nil end

    local kind = sh:kind_of(first)

    if not (kind == "program" or (kind == "file" and not first:match("%.sh$"))) then
      return nil
    end

    for _, r in ipairs(cmd.redirs) do
      local input = INPUT_REDIRS[r.v]

      if (input and i ~= 1) or (not input and i ~= #node.cmds) then return nil end
    end
  end

  -- The ends' redirections, applied as a simple command applies them.
  local first_io, finish_first = redirect(sh, node.cmds[1].redirs, io)

  if not first_io then return 1 end

  local last_io, finish_last = redirect(sh, node.cmds[#node.cmds].redirs, io)

  if not last_io then return 1 end

  local stages = {}

  for i, cmd in ipairs(node.cmds) do
    local argv = words_of(sh, cmd.words, (i == #node.cmds) and last_io or io)

    if not argv or #argv == 0 then return 1 end

    if sh.set.xtrace then sh:say("+ " .. sh.files.line(argv) .. "\n", "dim") end

    local name = argv[1]

    if name:find("/", 1, true) or name:match("%.lua$") then name = sh:path(name) end

    stages[i] = { argv = { name, table.unpack(argv, 2) },
                  how = { args = sh.files.line({ table.unpack(argv, 2) }), cwd = sh.cwd } }
  end

  local input = first_io.input and first_io.input.rest() or nil
  local status, output = sh.opts.run_pipe(stages, { input = input, capture = last_io.capture })

  if last_io.capture and output then last_io.write(output) end

  local ok_first, ok_last = finish_first(), finish_last()

  if not (ok_first and ok_last) then return 1 end
  return tonumber(status) or 0
end

local function exec_pipe(sh, node, io)
  local together = side_by_side(sh, node, io)

  if together ~= nil then
    if node.bang then together = (together == 0) and 1 or 0 end
    return together
  end

  local input = io.input
  local status = 0

  for i, cmd in ipairs(node.cmds) do
    local last = i == #node.cmds
    local b = not last and buffer() or nil
    local step = {
      write = b and b.write or io.write,
      err = io.err,
      capture = b and true or io.capture,
      input = input,
    }

    status = exec_node(sh, cmd, step)

    if b then input = reader(b.text()) end
  end

  if node.bang then status = (status == 0) and 1 or 0 end

  return status
end

local function exec_and_or(sh, node, io, condition)
  local status = exec_pipe(sh, node.first, io)

  -- `$?` is each step's as it goes, so `false || echo $?` says 1.
  for _, step in ipairs(node.rest) do
    sh.status = status

    if (step.op == "&&" and status == 0) or (step.op == "||" and status ~= 0) then
      status = exec_pipe(sh, step.node, io)
    end
  end

  sh.status = status

  -- `set -e`: a failure ends the line, except where a failure is the
  -- question being asked - an `if`'s condition, a `while`'s, the left of
  -- `&&` or `||`, and a `!`.
  if sh.set.errexit and status ~= 0 and not condition and #node.rest == 0
     and not node.first.bang then
    ctl("exit", status)
  end

  return status
end

-- A job: only a program, started and not waited for.
local function background(sh, item, io)
  local ao = item.node
  local pipe = ao.first
  local cmd = pipe.cmds[1]

  if #ao.rest > 0 or #pipe.cmds > 1 or cmd.k ~= "simple" or #cmd.redirs > 0 then
    io.err("kosmos: only a program runs in the background here; this shell has no second thread to run the rest\n")
    return 1
  end

  local argv = words_of(sh, cmd.words, io)

  if not argv or #argv == 0 then return 1 end

  -- `run name &`: the old prompt's spelling, in the background as it was -
  -- suites and people both start a spinner or a server this way. `run` is
  -- only a way of naming the program, so the program is what is started.
  if argv[1] == "run" and sh:kind_of("run") == "builtin" and argv[2] then
    table.remove(argv, 1)
  end

  local kind = sh:kind_of(argv[1])

  if kind ~= "program" and kind ~= "file" then
    io.err("kosmos: " .. argv[1] .. ": only a program runs in the background\n")
    return 1
  end

  local status, id = run_program(sh, argv, { write = io.write, err = io.err }, true)

  if status == 0 then
    local n = sh.next_job

    sh.next_job = n + 1
    sh.jobs[n] = { id = id, text = sh.files.line(argv) }
    sh.vars["!"] = id and tostring(id) or nil
    io.write(("[%d] %s\n"):format(n, tostring(id or "?")))
  end

  return status
end

function exec_list(sh, node, io, condition)
  local status = 0

  for _, item in ipairs(node.items) do
    if item.bg then
      status = background(sh, item, io)
      sh.status = status
    else
      status = exec_and_or(sh, item.node, io, condition)
    end
  end

  return status
end

-- A loop's body, with `break` and `continue` caught at their level.
local function loop_body(sh, body, io)
  sh.loops = sh.loops + 1

  local ok, e = pcall(exec_list, sh, body, io)

  sh.loops = sh.loops - 1

  if ok then return "next" end

  if is_ctl(e) and (e[CTL] == "break" or e[CTL] == "continue") then
    if e.value > 1 then
      e.value = e.value - 1
      error(e, 0)
    end

    return e[CTL]
  end

  error(e, 0)
end

function exec_node(sh, node, io)
  local k = node.k

  if k == "simple" then return exec_simple(sh, node, io) end
  if k == "pipe" then return exec_pipe(sh, node, io) end
  if k == "list" then return exec_list(sh, node, io) end

  if k == "func" then
    sh.funcs[node.name] = node.body
    return 0
  end

  local io2, finish = redirect(sh, node.redirs, io)

  if not io2 then return 1 end

  local status = 0

  if k == "group" then
    status = exec_list(sh, node.body, io2)
  elseif k == "sub" then
    local saved = sh:snapshot()
    local ok, e = pcall(exec_list, sh, node.body, io2)

    sh:restore(saved)
    if not ok then
      if is_ctl(e) and e[CTL] == "exit" then status = e.value else error(e, 0) end
    else
      status = e
    end
  elseif k == "if" then
    local done = false

    for _, clause in ipairs(node.clauses) do
      if exec_list(sh, clause.cond, io2, true) == 0 then
        status = exec_list(sh, clause.body, io2)
        done = true
        break
      end
    end

    if not done then status = node.else_ and exec_list(sh, node.else_, io2) or 0 end
  elseif k == "while" then
    while true do
      local c = exec_list(sh, node.cond, io2, true)

      if (c == 0) == node.until_ then break end

      local what = loop_body(sh, node.body, io2)

      if what == "break" then break end
      status = sh.status
    end
  elseif k == "case" then
    -- The first item with a pattern the word matches, and only it.
    local subject = string_of(sh, node.word, io2)

    if not subject then return 1 end

    for _, item in ipairs(node.items) do
      local hit = false

      for _, raw in ipairs(item.patterns) do
        local ok, pat = pcall(expand.pattern, raw, sh:ctx())

        if not ok then
          if is_ctl(pat) then error(pat, 0) end
          io2.err("kosmos: " .. tostring(type(pat) == "table" and pat.shell_error or pat) .. "\n")
          return 1
        end

        if glob.match(pat, subject) then hit = true break end
      end

      if hit then
        status = exec_list(sh, item.body, io2)
        break
      end
    end
  elseif k == "for" then
    local items

    if node.words then
      items = words_of(sh, node.words, io2)
      if not items then return 1 end
    else
      items = sh.params
    end

    for _, item in ipairs(items) do
      sh:setvar(node.var, item)

      local what = loop_body(sh, node.body, io2)

      if what == "break" then break end
      status = sh.status
    end
  end

  if not finish() then return 1 end
  return status
end

--------------------------------------------------------------------------
-- A line, from the person at the prompt.
--------------------------------------------------------------------------

--
-- Run `text`. Returns the status, and `true` when the line is not finished
-- - an open quote, an `if` with no `fi`, a Lua `function` with no `end` -
-- in which case the next call's text is joined to it and the prompt should
-- be `PS2`.
--
-- `interactive` lines are history-expanded and kept in the history; lines
-- from a script or `eval` are not.
--
function M:line(text, interactive)
  if interactive == nil then interactive = true end

  local io = { write = function(s, c) self:say(s, c) end,
               err = function(s) self:say(s, "bad") end,
               capture = false, input = nil }

  if self.pending then
    text = self.pending.text .. "\n" .. text
  elseif interactive then
    local expanded, changed = self.history:expand(text)

    if not expanded then
      io.err("kosmos: " .. tostring(changed) .. "\n")
      self.status = 1
      return 1
    end

    if changed then io.write(expanded .. "\n") end
    text = expanded
  end

  local kind, src, unfinished = M.classify(text, self.opts.lua_name)

  if kind == "empty" then
    self.pending = nil
    return self.status
  end

  if kind == "lua" then
    if unfinished then
      self.pending = { text = text }
      return self.status, true
    end

    self.pending = nil
    if interactive then self.history:add(text) end

    if not self.opts.lua then
      io.err("kosmos: this shell has no Lua\n")
      self.status = 1
      return 1
    end

    local ok, status = pcall(self.opts.lua, src)

    self.status = ok and (tonumber(status) or 0) or 1
    if not ok then io.err("error: " .. tostring(status) .. "\n") end
    return self.status
  end

  -- A command handed the rest of the line as typed: `def`, `lua`.
  local word, rest = src:match("^([%a_][%w_%-]*)%s*(.*)$")

  if word and ((self.opts.raw and self.opts.raw[word] and self.opts.commands
                 and self.opts.commands[word]) or word == "lua")
     and not self.aliases[word] and not self.funcs[word] then
    self.pending = nil
    if interactive then self.history:add(text) end

    if word == "lua" then
      return self:line("=" .. rest, false)
    end

    local ok, status = pcall(self.opts.commands[word], { word }, {
      write = io.write, err = io.err, capture = false, cwd = self.cwd,
      shell = self, rest = rest, raw = true,
    })

    self.status = ok and (tonumber(status) or 0) or 1
    if not ok then io.err("error: " .. tostring(status) .. "\n") end
    return self.status
  end

  local tree, why, incomplete = parse.text(src, self.aliases)

  if not tree then
    if incomplete then
      self.pending = { text = text }
      return self.status, true
    end

    self.pending = nil
    if interactive then self.history:add(text) end
    io.err("kosmos: syntax error: " .. tostring(why) .. "\n")
    self.status = 2
    return 2
  end

  self.pending = nil
  if interactive then self.history:add(text) end

  local ok, e = pcall(exec_list, self, tree, io)

  if ok then
    self.status = e
  elseif is_ctl(e) then
    local kind_of = e[CTL]

    if kind_of == "exit" then
      self.status = e.value or self.status

      if e.requested and self.opts.can_exit then
        if self.opts.on_exit then self.opts.on_exit(self.status) end
      end
    elseif kind_of == "return" then
      io.err("kosmos: return: not in a function\n")
      self.status = 1
    else
      io.err("kosmos: " .. kind_of .. ": not in a loop\n")
      self.status = 1
    end
  else
    io.err("error: " .. tostring(type(e) == "table" and (e.shell_error or e.parse_error) or e) .. "\n")
    self.status = 1
  end

  return self.status
end

-- Whether the next line continues one: the prompt is then `PS2`.
function M:continuing() return self.pending ~= nil end

-- The prompt to show now, as runs and as plain text (`prompt.lua`).
function M:prompt()
  local running = 0

  for _, job in pairs(self.jobs) do
    if not self.opts.alive or self.opts.alive(job.id) then running = running + 1 end
  end

  return prompt.render(self.pending and self.vars.PS2 or self.vars.PROMPT, {
    cwd = self.cwd, home = self.vars.HOME, status = self.status,
    host = self.opts.host and self.opts.host() or nil,
    history = self.history:next_number(), jobs = running,
    time = self.opts.clock and self.opts.clock() or nil,
  })
end

-- Every name a command can have, for Tab.
function M:command_names()
  local names = {}

  for name in pairs(builtins) do names[#names + 1] = name end
  for name in pairs(self.funcs) do names[#names + 1] = name end
  for name in pairs(self.aliases) do names[#names + 1] = name end
  for name in pairs(self.opts.commands or {}) do names[#names + 1] = name end
  for _, name in ipairs(self.opts.programs and self.opts.programs() or {}) do
    names[#names + 1] = name
  end

  return names
end

function M:complete(line, cursor)
  local sh = self

  return complete.complete(line, cursor, {
    fs = sh.fs, cwd = sh.cwd, home = sh.vars.HOME, abs = sh.files.abs,
    commands = function() return sh:command_names() end,
    vars = function()
      local names = {}
      for name in pairs(sh.vars) do names[#names + 1] = name end
      return names
    end,
  })
end

-- A line editor over this shell's history and completion (`lineedit.lua`).
function M:editor()
  local sh = self

  return lineedit.new{
    history = sh.history,
    complete = function(line, cursor) return sh:complete(line, cursor) end,
    columns = function(names) return complete.columns(names, sh.columns or 80) end,
  }
end

--
-- The rc file and the history, when this shell has a home to keep them in.
-- An rc file that fails says so and the shell goes on: a prompt you cannot
-- reach because of a line in a file is a prompt you cannot fix the file
-- from - the same argument `shell_main` makes for the boot command.
--
function M:start()
  local hist = self.opts.history_file

  if hist == nil then hist = M.HISTORY end
  if hist then self.history:load(self.fs, hist) end

  local rc = self.opts.rc

  if rc == nil then rc = M.RC end

  if rc and self.fs.getattr(rc) then
    local io = { write = function(s, c) self:say(s, c) end,
                 err = function(s) self:say(s, "bad") end, capture = false }
    local ok, e = pcall(self.script, self, rc, {}, io, false)

    if not ok then self:say("kosmos: " .. rc .. ": " .. tostring(e) .. "\n", "bad") end
  end
end

-- The history, written back. Called by the host after each line, or when
-- it ends - its choice, since a write is a round trip to the disk.
function M:save_history()
  local hist = self.opts.history_file

  if hist == nil then hist = M.HISTORY end
  if not hist then return false end

  local folder = hist:match("^(.*)/[^/]+$")

  if folder and self.files.make_folder then self.files.make_folder(folder) end

  return self.history:save(self.fs, hist)
end

--------------------------------------------------------------------------
-- Builtins: what has to be the shell, because it changes the shell.
--------------------------------------------------------------------------

local function usage(io, text) io.err("usage: " .. text .. "\n") return 2 end

-- Where you are. Printed after, as this prompt's `cd` always has.
local function go(sh, target, io, quiet)
  local path = sh:path(target)
  local entries, why = sh.fs.list(path)

  if not entries then
    io.err("cd: " .. path .. ": " .. tostring(why) .. "\n")
    return 1
  end

  sh.vars.OLDPWD = sh.cwd
  sh.cwd = sh.fs.canonical and sh.fs.canonical(path) or path
  sh.vars.PWD = sh.cwd
  if not quiet then io.write(sh.cwd .. "\n") end
  return 0
end

builtins.cd = function(sh, argv, io)
  local target = argv[2]

  if target == nil then
    target = sh.vars.HOME or "/"
  elseif target == "-" then
    target = sh.vars.OLDPWD
    if not target then io.err("cd: there is no previous directory\n") return 1 end
  end

  return go(sh, target, io)
end

builtins.pwd = function(sh, _, io)
  io.write(sh.cwd .. "\n")
  return 0
end

local function show_dirs(sh, io)
  local parts = { sh.cwd }

  for i = #sh.dirs, 1, -1 do parts[#parts + 1] = sh.dirs[i] end
  io.write(table.concat(parts, " ") .. "\n")
end

-- csh's directory stack: `pushd` goes and remembers, `popd` comes back.
builtins.pushd = function(sh, argv, io)
  local here = sh.cwd

  if not argv[2] then
    local top = sh.dirs[#sh.dirs]

    if not top then io.err("pushd: the stack is empty\n") return 1 end
    if go(sh, top, io, true) ~= 0 then return 1 end
    sh.dirs[#sh.dirs] = here
  else
    if go(sh, argv[2], io, true) ~= 0 then return 1 end
    sh.dirs[#sh.dirs + 1] = here
  end

  show_dirs(sh, io)
  return 0
end

builtins.popd = function(sh, _, io)
  local top = sh.dirs[#sh.dirs]

  if not top then io.err("popd: the stack is empty\n") return 1 end
  if go(sh, top, io, true) ~= 0 then return 1 end

  sh.dirs[#sh.dirs] = nil
  show_dirs(sh, io)
  return 0
end

builtins.dirs = function(sh, _, io)
  show_dirs(sh, io)
  return 0
end

local function escapes(s)
  return (s:gsub("\\(.)", function(c)
    if c == "n" then return "\n" end
    if c == "t" then return "\t" end
    if c == "\\" then return "\\" end
    if c == "e" then return "\27" end
    if c == "a" then return "\7" end
    return "\\" .. c
  end))
end

builtins.echo = function(_, argv, io)
  local i, newline, interpret = 2, true, false

  while argv[i] and argv[i]:match("^%-[ne]+$") do
    if argv[i]:find("n", 1, true) then newline = false end
    if argv[i]:find("e", 1, true) then interpret = true end
    i = i + 1
  end

  local text = table.concat({ table.unpack(argv, i) }, " ")

  if interpret then text = escapes(text) end
  io.write(text .. (newline and "\n" or ""))
  return 0
end

--
-- `printf format args...`: C's conversions through Lua's `string.format`,
-- the format used again while arguments remain, as bash does.
--
builtins.printf = function(_, argv, io)
  local format = argv[2]

  if not format then return usage(io, "printf format [arguments]") end

  format = escapes(format)

  local args, at = { table.unpack(argv, 3) }, 1
  local out = {}

  repeat
    local used = false
    local piece = format:gsub("%%([%-+ #0]*%d*%.?%d*)([sdioxXeEfgGc%%])", function(flags, conv)
      if conv == "%" then return "%" end

      local a = args[at]

      at, used = at + 1, true

      if conv == "s" then return ("%" .. flags .. "s"):format(a or "") end
      if conv == "c" then return (a or ""):sub(1, 1) end

      local n = tonumber(a or 0) or 0

      if conv:match("[dioxX]") then
        n = math.tointeger(n) or math.floor(n)
        if conv == "i" then conv = "d" end
      end

      return ("%" .. flags .. conv):format(n)
    end)

    out[#out + 1] = piece
  until not used or at > #args

  io.write(table.concat(out))
  return 0
end

builtins["true"] = function() return 0 end
builtins["false"] = function() return 1 end
builtins[":"] = function() return 0 end

-- `set`: the variables, or an option. `-e`/`+e` and the rest, or by name
-- with `-o`, as bash spells it; `setopt` and `unsetopt` as zsh does.
local SHORT = { e = "errexit", x = "xtrace" }

local function set_option(sh, name, on, io)
  if sh.set[name] == nil then
    io.err("set: " .. tostring(name) .. ": no such option\n")
    return 1
  end

  sh.set[name] = on
  return 0
end

builtins.set = function(sh, argv, io)
  if not argv[2] then
    local names = {}

    for name in pairs(sh.vars) do names[#names + 1] = name end
    table.sort(names)

    for _, name in ipairs(names) do
      io.write(name .. "=" .. sh.files.quote(sh.vars[name]) .. "\n")
    end

    return 0
  end

  local i = 2

  while argv[i] do
    local a = argv[i]
    local sign, letters = a:match("^([%-+])(%a+)$")

    if sign == nil and a == "--" then
      sh.params = { table.unpack(argv, i + 1) }
      return 0
    elseif letters == "o" then
      if set_option(sh, argv[i + 1], sign == "-", io) ~= 0 then return 1 end
      i = i + 1
    elseif letters then
      for c in letters:gmatch(".") do
        if not SHORT[c] then io.err("set: -" .. c .. ": no such option\n") return 1 end
        sh.set[SHORT[c]] = (sign == "-")
      end
    else
      -- `set a b c`: the positional parameters.
      sh.params = { table.unpack(argv, i) }
      return 0
    end

    i = i + 1
  end

  return 0
end

builtins.setopt = function(sh, argv, io)
  if not argv[2] then
    for name, on in pairs(sh.set) do if on then io.write(name .. "\n") end end
    return 0
  end

  for i = 2, #argv do
    if set_option(sh, argv[i], true, io) ~= 0 then return 1 end
  end

  return 0
end

builtins.unsetopt = function(sh, argv, io)
  for i = 2, #argv do
    if set_option(sh, argv[i], false, io) ~= 0 then return 1 end
  end

  return 0
end

-- `export` takes `name=value` as an assignment does. Nothing is exported
-- to anything - a program here is born with no environment.
builtins.export = function(sh, argv, io)
  for i = 2, #argv do
    local name, value = argv[i]:match("^([%a_][%w_]*)=(.*)$")

    if name then
      sh:setvar(name, value)
    elseif not lexer.is_name(argv[i]) then
      io.err("export: " .. argv[i] .. ": not a name\n")
      return 1
    end
  end

  return 0
end

-- `unset name`, or `unset -f name` for a function.
builtins.unset = function(sh, argv)
  local funcs = argv[2] == "-f"

  for i = funcs and 3 or 2, #argv do
    if funcs then sh.funcs[argv[i]] = nil else sh.vars[argv[i]] = nil end
  end

  return 0
end

builtins["local"] = function(sh, argv, io)
  if not sh.locals then
    io.err("local: only in a function\n")
    return 1
  end

  for i = 2, #argv do
    local name, value = argv[i]:match("^([%a_][%w_]*)=(.*)$")

    name = name or argv[i]

    if sh.locals[name] == nil then
      local old = sh.vars[name]

      sh.locals[name] = (old == nil) and false or old
    end

    sh.vars[name] = value or ""
  end

  return 0
end

--
-- `alias`: every spelling this prompt has taught. `alias ll='ls -l'` is
-- bash's, `alias m=monitor` and `alias ll devices` are the old prompt's.
--
builtins.alias = function(sh, argv, io)
  if not argv[2] then
    local names = {}

    for name in pairs(sh.aliases) do names[#names + 1] = name end
    table.sort(names)

    if #names == 0 then io.write("No aliases yet. Make one: alias ll='ls /Home'\n") end
    for _, name in ipairs(names) do
      io.write(("alias %s=%s\n"):format(name, sh.files.quote(sh.aliases[name])))
    end

    return 0
  end

  local name, value = argv[2]:match("^([^=]+)=(.*)$")

  if name then
    if #argv > 2 then value = value .. " " .. table.concat({ table.unpack(argv, 3) }, " ") end
  elseif argv[3] then
    name, value = argv[2], table.concat({ table.unpack(argv, 3) }, " ")
  else
    local v = sh.aliases[argv[2]]

    if not v then io.err("alias: " .. argv[2] .. ": not found\n") return 1 end
    io.write(("alias %s=%s\n"):format(argv[2], sh.files.quote(v)))
    return 0
  end

  if not name:match("^[%w_%-%.]+$") then
    io.err("alias: " .. name .. ": not a name an alias can have\n")
    return 1
  end

  sh.aliases[name] = value
  return 0
end

builtins.unalias = function(sh, argv, io)
  for i = 2, #argv do
    if argv[i] == "-a" then
      sh.aliases = {}
    elseif not sh.aliases[argv[i]] then
      io.err("unalias: " .. argv[i] .. ": not found\n")
      return 1
    else
      sh.aliases[argv[i]] = nil
    end
  end

  return 0
end

builtins.history = function(sh, argv, io)
  local h = sh.history

  if argv[2] == "-c" then
    sh.history = history.new(h.limit)
    sh.history.first = h:next_number()
    return 0
  end

  local count = tonumber(argv[2] or "") or #h.lines
  local from = math.max(h.first, h:next_number() - count)

  for n = from, h:next_number() - 1 do
    io.write(("%5d  %s\n"):format(n, h:get(n)))
  end

  return 0
end

builtins.jobs = function(sh, _, io)
  local numbers = {}

  for n in pairs(sh.jobs) do numbers[#numbers + 1] = n end
  table.sort(numbers)

  for _, n in ipairs(numbers) do
    local job = sh.jobs[n]
    local alive = not sh.opts.alive or sh.opts.alive(job.id)

    io.write(("[%d] %-8s %s  %s\n"):format(n, tostring(job.id), alive and "running" or "done",
                                           job.text))
    if not alive then sh.jobs[n] = nil end
  end

  return 0
end

-- The job a `%n` names, or the newest.
local function job_of(sh, spec, io, who)
  local n = spec and tonumber(spec:match("^%%?(%d+)$") or "")

  if not n then
    for k in pairs(sh.jobs) do if not n or k > n then n = k end end
  end

  local job = n and sh.jobs[n]

  if not job then io.err(who .. ": no such job\n") return nil end
  return n, job
end

--
-- `fg`: wait for a job, here. Not bring it to the front - it never left:
-- a program started with `&` already prints to this console, and there is
-- no terminal it could be moved between (`docs/shell.md`, *Jobs*).
--
builtins.fg = function(sh, argv, io)
  local n, job = job_of(sh, argv[2], io, "fg")

  if not n then return 1 end
  if not sh.opts.wait then io.err("fg: this shell cannot wait for a job\n") return 1 end

  io.write(job.text .. "\n")

  local status = sh.opts.wait(job.id)

  sh.jobs[n] = nil
  return tonumber(status) or 0
end

builtins.wait = function(sh, argv, io)
  if argv[2] then return builtins.fg(sh, argv, { write = function() end, err = io.err }) end

  local status = 0

  for n, job in pairs(sh.jobs) do
    if sh.opts.wait then status = tonumber(sh.opts.wait(job.id)) or 0 end
    sh.jobs[n] = nil
  end

  return status
end

builtins.source = function(sh, argv, io)
  if not argv[2] then return usage(io, "source file [arguments]") end

  return sh:script(sh:path(argv[2]), { table.unpack(argv, 3) }, io, false)
end

builtins["."] = builtins.source

builtins.eval = function(sh, argv, io)
  local src = table.concat({ table.unpack(argv, 2) }, " ")
  local tree, why = parse.text(src, sh.aliases)

  if not tree then io.err("eval: " .. tostring(why) .. "\n") return 2 end
  return exec_list(sh, tree, io)
end

builtins.exit = function(sh, argv, io)
  local status = tonumber(argv[2] or "") or sh.status

  if sh.script_name == "kosmos" and not sh.opts.can_exit and sh.loops == 0
     and not sh.locals then
    io.err("exit: this is the machine's shell, and it does not end\n")
    return 1
  end

  error({ [CTL] = "exit", value = status, requested = true }, 0)
end

builtins["return"] = function(sh, argv)
  ctl("return", tonumber(argv[2] or "") or sh.status)
end

builtins["break"] = function(sh, argv, io)
  if sh.loops == 0 then io.err("break: not in a loop\n") return 1 end
  ctl("break", math.max(1, tonumber(argv[2] or "") or 1))
end

builtins.continue = function(sh, argv, io)
  if sh.loops == 0 then io.err("continue: not in a loop\n") return 1 end
  ctl("continue", math.max(1, tonumber(argv[2] or "") or 1))
end

builtins.shift = function(sh, argv)
  local n = tonumber(argv[2] or "") or 1

  for _ = 1, n do table.remove(sh.params, 1) end
  return 0
end

-- `run name args`: the old prompt's spelling of starting a program.
builtins.run = function(sh, argv, io)
  if not argv[2] then
    return usage(io, "run <program or file> [arguments]")
  end

  local rest = { table.unpack(argv, 2) }
  local kind = sh:kind_of(rest[1])

  if kind ~= "program" and kind ~= "file" then
    io.err("run: " .. rest[1] .. ": no such program\n")
    return 127
  end

  return (run_program(sh, rest, io, false))
end

--
-- `read name...`: a line, from what the command reads - a pipe or a `<` -
-- or the console, split among the names, the last taking the rest.
--
builtins.read = function(sh, argv, io)
  local names, i, ask = {}, 2, nil

  while argv[i] do
    if argv[i] == "-p" then
      ask = argv[i + 1]
      i = i + 2
    else
      names[#names + 1] = argv[i]
      i = i + 1
    end
  end

  if #names == 0 then names[1] = "REPLY" end

  local line

  if io.input then
    line = io.input.line()
  elseif sh.opts.read_line then
    line = sh.opts.read_line(ask or "")
  end

  if line == nil then return 1 end

  local words = {}

  for w in line:gmatch("%S+") do words[#words + 1] = w end

  for k, name in ipairs(names) do
    if k == #names then
      -- The last name takes the rest of the line, its spacing kept.
      local skip = 0
      local rest = line

      while skip < k - 1 do
        rest = rest:gsub("^%s*%S+", "", 1)
        skip = skip + 1
      end

      sh:setvar(name, (rest:match("^%s*(.-)%s*$")))
    else
      sh:setvar(name, words[k] or "")
    end
  end

  return 0
end

-- `type name`: what a word would be, and where.
builtins.type = function(sh, argv, io)
  local status = 0

  for i = 2, #argv do
    local name = argv[i]

    if sh.aliases[name] then
      io.write(name .. " is an alias for " .. sh.aliases[name] .. "\n")
    else
      local kind = sh:kind_of(name)

      if kind == "program" then
        io.write(name .. " is a program\n")
      elseif kind then
        io.write(name .. " is a " .. ((kind == "command") and "shell command" or kind) .. "\n")
      else
        io.write(name .. ": not found\n")
        status = 1
      end
    end
  end

  return status
end

--
-- `test` and `[`: the questions an `if` asks. Files through the namespace,
-- strings, and integers; `!`, `-a` and `-o` to join them.
--
local function test(sh, args)
  local function file(path) return sh.fs.getattr(sh:path(path)) end

  local function primary(i)
    local a, b, c = args[i], args[i + 1], args[i + 2]

    if a == "!" then
      local v, n = primary(i + 1)
      return not v, n
    end

    if b and c and (b == "=" or b == "==" or b == "!=" or b:match("^%-[egln][qte]$")) then
      if b == "=" or b == "==" then return a == c, i + 3 end
      if b == "!=" then return a ~= c, i + 3 end

      local x, y = tonumber(a), tonumber(c)

      if not (x and y) then error({ shell_error = "test: integers expected" }, 0) end
      if b == "-eq" then return x == y, i + 3 end
      if b == "-ne" then return x ~= y, i + 3 end
      if b == "-lt" then return x < y, i + 3 end
      if b == "-le" then return x <= y, i + 3 end
      if b == "-gt" then return x > y, i + 3 end
      if b == "-ge" then return x >= y, i + 3 end
    end

    if a and a:match("^%-[efdszn]$") and b then
      if a == "-z" then return b == "", i + 2 end
      if a == "-n" then return b ~= "", i + 2 end

      local attrs = file(b)

      if a == "-e" then return attrs ~= nil, i + 2 end
      if a == "-f" then return attrs ~= nil and attrs.kind ~= "directory", i + 2 end
      if a == "-d" then return attrs ~= nil and attrs.kind == "directory", i + 2 end
      if a == "-s" then return attrs ~= nil and (attrs.size or 0) > 0, i + 2 end
    end

    return a ~= nil and a ~= "", i + 1
  end

  if #args == 0 then return false end

  local value, i = primary(1)

  while args[i] == "-a" or args[i] == "-o" do
    local op = args[i]
    local rhs

    rhs, i = primary(i + 1)
    if op == "-a" then value = value and rhs else value = value or rhs end
  end

  return value
end

builtins.test = function(sh, argv, io)
  local ok, v = pcall(test, sh, { table.unpack(argv, 2) })

  if not ok then
    io.err(tostring(type(v) == "table" and v.shell_error or v) .. "\n")
    return 2
  end

  return v and 0 or 1
end

builtins["["] = function(sh, argv, io)
  if argv[#argv] ~= "]" then io.err("[: missing ]\n") return 2 end

  local args = { table.unpack(argv, 1, #argv - 1) }

  return builtins.test(sh, args, io)
end

M.lexer, M.parse, M.expand, M.glob = lexer, parse, expand, glob
M.history_lib, M.complete_lib, M.prompt_lib, M.lineedit = history, complete, prompt, lineedit

return M
