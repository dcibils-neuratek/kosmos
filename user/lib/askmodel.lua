-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- One door to every language model, on this computer or at a service
-- (`docs/xavierclient.md`). A service is a file in `askmodel/`.
--
--   local askmodel = use("/Kosmos/Libraries/askmodel.lua")
--   local q = { service = "here", model = "phi-2.Q4_0.gguf", before = "Be brief.",
--               turns = { { who = "you", text = "What is a kernel?" } }, tokens = 400 }
--   askmodel.ask(q, function(event) end [, stopped])   -- waits until it has ended
--   local a = askmodel.start(q)                        -- in a worker; a:take(), a:stop()
--   local a = askmodel.ask_in(win, q, function(event) end)   -- the same, told in a window
--
-- `turns` is the conversation so far, each `who` "you" or "model", the last
-- one the question. The events of an answer, in the same words for every
-- service, and always one `done` or one `failed` at its end:
--
--   { kind = "text", text = }       more of the answer
--   { kind = "thinking", text = }   more of what it thought first
--   { kind = "shortened", turns = } the oldest turns left out, to fit the model
--   { kind = "cost", read =, written =, usd =, about = }   tokens; money where known
--   { kind = "done", why = }        "end", "length" or "stopped"
--   { kind = "failed", why = }      in words for a person
--
-- A service file has `name`, `stays` - true when nothing leaves this computer -
-- `list(q)` and `ask(q, say, stopped)`, which returns why it ended, or nil and
-- why it failed.

local askmodel = {}

local FOLDER = "/Kosmos/Libraries/askmodel/"

function askmodel.service(id)
  if type(id) ~= "string" or not id:match("^%w+$") then return nil, "no such service" end

  local ok, service = pcall(use, FOLDER .. id .. ".lua")

  if not ok then return nil, "Kosmos has no way to ask " .. id end
  return service
end

-- The models a service has: `{ { id =, name = } ... }`, or nil and why.
function askmodel.list(q)
  local service, why = askmodel.service(q.service)

  if not service then return nil, why end
  return service.list(q)
end

function askmodel.ask(q, say, stopped)
  stopped = stopped or function() return false end

  local service, why = askmodel.service(q.service)
  local ended

  if service then
    local ok, a, b = pcall(service.ask, q, say, stopped)

    if ok then ended, why = a, b else why = tostring(a) end
  end

  if ended then
    say{ kind = "done", why = ended }
  else
    say{ kind = "failed", why = why or "the answer stopped" }
  end
end

-- What a service said went wrong, in words: its own, from the JSON errors
-- come in, or what its status means.
local STATUS = {
  [401] = "the key was refused", [402] = "the account has no credit left",
  [403] = "the key may not use this model", [404] = "the service has no such model or address",
  [413] = "the conversation is too long to send", [429] = "too many questions at once; try again soon",
}

function askmodel.refusal(status, body)
  local value = use("/Kosmos/Libraries/json.lua").decode(body or "")
  local e = type(value) == "table" and value.error
  local said = type(e) == "table" and e.message or type(e) == "string" and e or nil

  if type(said) == "string" then said = said:gsub("%c", " "):sub(1, 300) else said = nil end
  if STATUS[status] then return STATUS[status] .. (said and ": " .. said or "") end
  return said or "the service answered " .. tostring(status)
end

--
-- A question posted to a service, its events handed to `on_event(value, name)`
-- as they come, each one's JSON read. `on_event` answers true at the event
-- that ends the answer. Returns true when that came; "stopped"; or nil and why.
--
function askmodel.post(address, headers, body, on_event, stopped)
  local http, json = use("/Kosmos/Libraries/http.lua"), use("/Kosmos/Libraries/json.lua")
  local over, wrong = false, nil

  local stream = use("/Kosmos/Libraries/sse.lua").new(function(data, name)
    if over or wrong then return end
    if data == "[DONE]" then over = true return end

    local value = json.decode(data)

    if type(value) ~= "table" then wrong = "the service sent something that is not an answer" return end
    over = on_event(value, name) == true
  end)

  local reply, why, how = http.post(address, json.encode(body), {
    type = "application/json", headers = headers, quiet = 90,
    on_part = function(text)
      local ok, too_long = stream:feed(text)

      if not ok then wrong = too_long end
    end,
    stopped = function() return over or wrong ~= nil or stopped() end,
  })

  if wrong then return nil, wrong end
  if over then return true end
  if not reply then return nil, why end
  if how.stopped then return "stopped" end

  local status, _, text = http.parse(reply)

  if status ~= 200 then return nil, askmodel.refusal(status, text) end
  return nil, "the connection ended before the answer did"
end

-- The models a service lists at `address`, as decoded JSON, or nil and why.
function askmodel.get(address, headers)
  local http, json = use("/Kosmos/Libraries/http.lua"), use("/Kosmos/Libraries/json.lua")
  local reply, why, how = http.get(address, { headers = headers })

  if not reply then return nil, why end
  if how.short then return nil, "the list of models came cut short" end

  local status, _, text = http.parse(reply)

  if status ~= 200 then return nil, askmodel.refusal(status, text) end

  local value = json.decode(text)

  if type(value) ~= "table" or type(value.data) ~= "table" then return nil, "that is not a list of models" end
  return value.data
end

local WORKER = [[
local channel, q = ...

use(q.by or "/Kosmos/Libraries/askmodel.lua").ask(q, function(event) channel:send(event) end,
                                                 function() return channel:closed() end)
]]

local answer = {}
answer.__index = answer

-- `door` and `code`, from `window:watch_code`, are told when there is news.
function askmodel.start(q, door, code)
  local worker, why = use("/Kosmos/Kits/thread").start(WORKER, { name = "model", args = q,
                                                                 door = door, code = code })

  if not worker then return nil, why end
  return setmetatable({ worker = worker }, answer)
end

-- The next event, or nil: none yet, or none ever once `self.over`.
function answer:take()
  if self.over then return nil end

  local event, why, said = self.worker:receive()

  if event then
    self.over = event.kind == "done" or event.kind == "failed"
  elseif why == "ended" then
    event, self.over = { kind = "failed", why = tostring(said or "the answer stopped") }, true
  end

  if self.over then self.worker:close() end
  return event
end

-- Let go of: the worker sees it and ends the request.
function answer:stop()
  if self.over then return end

  self.over = true
  self.worker:close()
end

function askmodel.ask_in(win, q, say)
  local a
  local code, door = win:watch_code(function()
    while true do
      local event = a and a:take()

      if not event then break end
      say(event)
      win.dirty = true
    end

    if a and a.over then win:drop_code(a.code) end
  end)

  if not code then return nil, door end

  local why

  a, why = askmodel.start(q, door, code)

  if not a then
    win:drop_code(code)
    pcall(sys.release, door)
    return nil, why
  end

  a.code = code

  local stop = a.stop

  function a:stop()
    if not self.over then win:drop_code(code) end
    stop(self)
  end

  return a
end

return askmodel
