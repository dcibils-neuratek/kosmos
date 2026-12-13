-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **A Linux sandbox from its own disk** (`docs/linux.md` L4,
-- `docs/androidapp.md` 2.3): the disk made in a process of its own, Alpine
-- installed onto it, and Linux started from it after - each a stage the
-- caller's window shows with its bars. The Linux window and Android on
-- Kosmos both run their guest with it. Nothing here waits: `tick` does a
-- pass's step and returns.
--
--   local life = sandboxsetup.new{ name = "linux", title = "Linux", disk = DISK,
--                                  screen = screen, on_say = say, ... }
--   life:begin()                 the first start, from the stage it is in
--   life:tick()                  every pass
--   life.stage                   "console", "disk", "setup", "run" or "failed"
--   life.steps                   the setup's steps: name, done, of, said, detail
--   life.id                      the sandbox while it runs, else nil

local sandboxes = use("/Kosmos/Libraries/sandboxes.lua")

local sandboxsetup = {}
local Life = {}
Life.__index = Life

local hz = (sys.info() or {}).counter_hz or 62500000

-- A guest's life. Options:
--   name, title       the sandbox's name, and what a person calls it
--   disk, disk_mb     its disk, and its size in MB
--   image             the folder Alpine's kernel and modloop are in
--   memory, processors, touch
--   repo, packages    what the setup installs, and from where
--   app               what `cage` runs once it is set up
--   folders           more `HOST:GUEST[:ro]` shares, when it runs
--   console           its console on its screen, with no disk
--   installs          the setup's last step's name
--   screen            a `sandboxscreen`, given the sandbox's region
--   most              the largest its screen grows to, "WxH"
--   tell              say what it does, for a test, as `NAME: ...`
--   running           the header's word once it runs from its disk
--   on_say(text)      what it is doing now, for the window's header
--   on_line(line)     each line it says on its serial line
function sandboxsetup.new(o)
  local self = setmetatable({}, Life)

  for k, v in pairs(o) do self[k] = v end
  self.title = o.title or "Linux"
  self.folders = o.folders or {}
  self.ready = o.disk .. ".ready"
  self.report = "/Temporary/" .. o.name .. "-disk.txt"
  self.stage = o.console and "console" or (fs.getattr(self.ready) and "run" or "disk")
  self.made, self.launched, self.looked, self.heard, self.partial = 0, false, 0, 0, ""
  self.steps = {
    { name = "Create disk", done = 0, of = 1, said = "",
      detail = ("Reserving %d MB on %s"):format(o.disk_mb, o.disk:match("^(/[^/]+)") or o.disk) },
    { name = "Format disk", done = 0, of = 1, said = "", detail = "Waiting for the disk" },
    { name = o.installs or ("Install " .. self.title), done = 0, of = 100, said = "",
      detail = "Waiting" },
  }
  return self
end

-- Says `text` as `NAME: text` when it was asked to tell.
function Life:note(text)
  if self.tell then print(self.name .. ": " .. text) end
end

-- What it is doing now: handed to the window, or said with `tell`.
function Life:say(text)
  if self.on_say then self.on_say(text) else self:note(text) end
end

-- Whether it is being set up: its disk made, or Alpine installed.
function Life:setting_up()
  return self.stage == "disk" or self.stage == "setup"
         or (self.stage == "failed" and self.steps[1].done > 0)
end

-- Starts a sandbox for stage `how`: `console`, the disk's `setup`, or `run`
-- from it. Returns true if it started.
function Life:start(how)
  local screen = self.screen

  -- The last one's screen given back: a new one is made for this.
  if self.s and self.s.screen_region then screen:release() end

  local s = sandboxes.parse("", self.name)

  s.image, s.memory, s.processors = "alpine", self.memory, self.processors
  s.screen = ("%dx%d"):format(screen.sw, screen.sh)
  s.screen_most = self.most
  s.pointer = self.touch and "touch" or nil
  s.words = {}

  if how == "console" then
    -- A shell on its screen's console - tty1 - for its prompt to be seen.
    s.kind = "shell"
    s.command = "setsid sh -c 'exec sh -l <>/dev/tty1 >&0 2>&0' & "
                .. "echo 'Alpine Linux in a Kosmos window' > /dev/tty1; wait"

    -- With `tell`, the guest says its virtio interrupts on its serial line
    -- once a second (`tools/run_linuxwin.py`).
    if self.tell then
      s.command = "(while sleep 1; do grep -i virtio /proc/interrupts | tr -s ' ' > /dev/console; done) & "
                  .. s.command
    end
  else
    s.kind = "shell"
    s.network = "outgoing"
    s.disk = self.disk
    s.folders = { self.image .. ":/kosmos/image:ro" }

    -- Kosmos's Downloads as Linux's own, read and write: what Linux saves
    -- is where Kosmos keeps what it saves (`docs/linux.md`).
    if how == "run" then
      for _, folder in ipairs(self.folders) do s.folders[#s.folders + 1] = folder end
      if not fs.getattr("/Home/Downloads") then fs.send("/Home/Downloads", { type = "mkdir" }) end
      s.folders[#s.folders + 1] = "/Home/Downloads:/root/Downloads"
    end
    s.words[#s.words + 1] = "kosmos.modloop=" .. sandboxes.hex("/kosmos/image/modloop")

    if how == "setup" then
      s.words[#s.words + 1] = "kosmos.setup=" .. sandboxes.hex(self.repo)
      s.words[#s.words + 1] = "kosmos.packages=" .. sandboxes.hex(self.packages)
    else
      s.words[#s.words + 1] = "kosmos.root=1"
      s.words[#s.words + 1] = "kosmos.app=" .. sandboxes.hex(self.app)
    end
  end

  self.s = s

  local got, why = sandboxes.start(s)

  if not got then
    self:say(self.title .. " didn't start: " .. tostring(why))
    return false
  end

  self.id = got
  screen:attach(s.screen_region)
  return true
end

-- Stops it, and says so.
function Life:stop()
  if self.id then sandboxes.stop(self.s.name) end
  self.id = nil
  self.screen:stopped()
end

-- Starts it run from its disk, if it is set up. Returns true if it started.
function Life:run()
  if self.stage == "disk" or not fs.getattr(self.ready) then return false end
  self.stage = "run"
  return self:start("run")
end

-- The first start: the console, Linux from its disk, or its setup again on
-- a disk a setup left whole. A disk left part made is deleted, to be made
-- again. Returns what it started, or nil.
function Life:begin()
  if self.stage == "console" or self.stage == "run" then
    return self:start(self.stage) and self.stage or nil
  end

  local there = self.stage == "disk" and fs.getattr(self.disk)

  if there and (there.size or 0) >= self.disk_mb * 1024 * 1024 then
    local steps = self.steps

    self.made, self.stage = self.disk_mb, "setup"
    steps[1].done, steps[1].of, steps[1].said = self.disk_mb, self.disk_mb, self.disk_mb .. " MB"
    steps[1].detail = "Done"
    steps[2].detail = "Starting " .. self.title
    return self:start("setup") and "setup" or nil
  elseif there then
    fs.send(self.disk, { type = "delete" })
  end
end

-- **Its disk made by `sandbox disk new`, in a process of its own**: a
-- drive writing zeroes answers nobody else until it is done (the M700, 14
-- October 2026). The program says how far it has got in a file, read four
-- times a second.
function Life:make_disk()
  local steps = self.steps

  if not self.launched then
    self.launched = true
    fs.write(self.report, "")
    steps[1].of = self.disk_mb

    local reply, why = fs.send("/Running/wm", { type = "launch", program = "sandbox",
                                                args = ("disk new %s %d --report %s")
                                                       :format(self.disk, self.disk_mb, self.report),
                                                wait = false })

    if not reply or not reply.ok then
      self.stage = "failed"
      self:say("Couldn't create the disk: " .. tostring(why or (reply and reply.error)))
    else
      self:say("Creating disk")
    end
    return
  end

  if sys.ticks() - (self.made_at or 0) < hz // 4 then return end
  self.made_at = sys.ticks()

  local text = fs.read(self.report) or ""
  local failed = text:match("^failed (.*)")
  local done = math.tointeger(tonumber(text:match("^(%d+) %d+") or ""))

  if failed then
    self.stage = "failed"
    self:say("Couldn't create the disk: " .. failed)
    return
  end

  if not done or done == self.made then return end

  self.made = done
  steps[1].done, steps[1].said = done, ("%d of %d MB"):format(done, self.disk_mb)
  steps[1].detail = "Clearing the disk"
  self:say(("Creating disk, %d of %d MB"):format(done, self.disk_mb))

  if done >= self.disk_mb then
    self.stage = "setup"
    steps[1].detail = "Done"
    steps[2].said, steps[2].detail = "", "Starting " .. self.title
    if self:start("setup") then self:say("Setting up " .. self.title) end
  end
end

-- What the setup says on its serial line, into the steps and the header.
function Life:heard_setup(line)
  local what = line:match("^kosmos%-setup: (.*)$")
  local steps = self.steps

  if not what then return end

  if what == "done" then
    steps[3].done, steps[3].said = 100, "done"
    fs.write(self.ready, "set up from " .. self.repo .. " with " .. self.packages .. "\n")
    self:note("set up")
  elseif what:match("^failed") then
    self.stage = "failed"
    self:say("Setting up " .. self.title .. " " .. what)
  elseif what == "preparing the disk" then
    -- ext4 being made: the filesystem's step, half way while it runs.
    steps[2].done, steps[2].said, steps[2].detail = 0.5, "", "Formatting"
    self:say("Formatting disk")
  elseif what:match("^package ") then
    -- The package apk is on: downloaded, then unpacked onto the disk.
    local name, n, of = what:match("^package (%S+) (%d+) (%d+)")

    if name then
      steps[2].done, steps[2].said, steps[2].detail = 1, "ext4", "Done"
      steps[3].detail = ("Installing %s, %s of %s"):format(name, n, of)
      self:say("Setting up " .. self.title .. ": " .. steps[3].detail)
    end
  else
    local percent = math.tointeger(tonumber(what:match("^(%d+)%%$") or ""))

    -- Installing begins once the filesystem is made.
    if what:match("^installing") or percent then
      steps[2].done, steps[2].said, steps[2].detail = 1, "ext4", "Done"
    end

    if percent then
      steps[3].done, steps[3].said = percent, percent .. "%"
      self:say(("Installing %s, %d%%"):format(self.title, percent))
    else
      self:say("Setting up " .. self.title .. ": " .. what)
    end
  end
end

-- Twice a second: what it said on its serial line, and whether it still
-- runs. A setup that ended is started again from its disk.
function Life:listen()
  if not self.id or sys.ticks() - self.looked < hz // 2 then return end
  self.looked = sys.ticks()

  -- Read until nothing is waiting, so a burst is not left behind.
  local got, r

  for _ = 1, 32 do
    local text, next_at

    text, next_at, r = sandboxes.read(self.s.name, self.heard)
    self.heard = next_at or self.heard
    if not text or #text == 0 then break end
    got = true
    self.partial = self.partial .. text

    for line in self.partial:gmatch("([^\n]*)\n") do
      line = line:gsub("\r", "")
      self:note("serial: " .. line)
      if self.on_line then self.on_line(line) end
      if self.stage == "setup" then self:heard_setup(line) end
    end

    self.partial = self.partial:match("([^\n]*)$") or ""
  end

  -- Ended: stopped only once its last lines have been read.
  if (not r or not r.running) and not got then
    self:stop()

    if self.stage == "setup" and fs.getattr(self.ready) then
      sys.sleep(25)
      if self:run() then self:say(self.running or self.title) end
    elseif self.stage ~= "failed" then
      self:say(self.title .. " stopped")
      self:note("stopped")
    end
  end
end

-- A pass's step: the disk while it is made, then the serial line.
function Life:tick()
  if self.stage == "disk" then self:make_disk() end
  self:listen()
end

return sandboxsetup
