-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- askmodel/other: any address that answers `/chat/completions`, for
-- `askmodel.lua`: a model server on another computer at home, or a service
-- Kosmos has no file for. `q.address` is what comes before that path, and
-- `q.key` may be nil.

local askmodel = use("/Kosmos/Libraries/askmodel.lua")

local other = { name = "Another address", stays = false }

local function headers(q) return q.key and { Authorization = "Bearer " .. q.key } or {} end

function other.list(q)
  local data, why = askmodel.get(q.address .. "/models", headers(q))

  if not data then return nil, why end

  local out = {}

  for _, m in ipairs(data) do out[#out + 1] = { id = m.id, name = m.name or m.id } end
  return out
end

local function words(v) return type(v) == "string" and v ~= "" and v or nil end

function other.ask(q, say, stopped)
  local messages = {}

  if words(q.before) then messages[1] = { role = "system", content = q.before } end

  for _, t in ipairs(q.turns) do
    messages[#messages + 1] = { role = t.who == "you" and "user" or "assistant", content = t.text }
  end

  local why, failed, usage

  local function on_event(e)
    -- A failure after the answer began comes as an event like the others.
    if type(e.error) == "table" then
      failed = words(e.error.message) or "the service stopped the answer"
      return true
    end

    local choice = type(e.choices) == "table" and e.choices[1]
    local delta = choice and type(choice.delta) == "table" and choice.delta or {}

    if words(delta.reasoning) then say{ kind = "thinking", text = delta.reasoning } end
    if words(delta.content) then say{ kind = "text", text = delta.content } end
    if choice and words(choice.finish_reason) then why = choice.finish_reason end
    if type(e.usage) == "table" then usage = e.usage end
  end

  local body = { model = q.model, messages = messages, stream = true, max_tokens = q.tokens }

  for k, v in pairs(q.extra or {}) do body[k] = v end

  local ok, wrong = askmodel.post(q.address .. "/chat/completions", headers(q), body, on_event, stopped)

  if usage then
    say{ kind = "cost", read = usage.prompt_tokens, written = usage.completion_tokens, usd = tonumber(usage.cost) }
  end

  if failed then return nil, failed end
  -- Some servers close after the last word without saying `[DONE]`.
  if ok ~= true and not (ok == nil and why) then return ok, wrong end
  return why == "length" and "length" or "end"
end

return other
