-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- askmodel/openai: OpenAI's models, for `askmodel.lua`, by its Responses API.
-- `q.key` is an API key; `q.address` replaces the service's own, for a test.

local askmodel = use("/Kosmos/Libraries/askmodel.lua")

local openai = { name = "OpenAI", stays = false }

local HOME = "https://api.openai.com"

local function headers(q) return { Authorization = "Bearer " .. tostring(q.key) } end

-- The service lists names alone, those that draw and speak among them.
function openai.list(q)
  local data, why = askmodel.get((q.address or HOME) .. "/v1/models", headers(q))

  if not data then return nil, why end

  local out = {}

  for _, m in ipairs(data) do out[#out + 1] = { id = m.id, name = m.id } end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

function openai.ask(q, say, stopped)
  local input = {}

  for i, t in ipairs(q.turns) do
    input[i] = { role = t.who == "you" and "user" or "assistant", content = t.text }
  end

  local ended, failed

  local function on_event(e)
    if e.type == "response.output_text.delta" then
      say{ kind = "text", text = e.delta }
    elseif e.type == "response.completed" or e.type == "response.incomplete" then
      local r = e.response or {}
      local usage = type(r.usage) == "table" and r.usage

      if usage then say{ kind = "cost", read = usage.input_tokens, written = usage.output_tokens } end

      ended = "end"

      if e.type == "response.incomplete" then
        local reason = type(r.incomplete_details) == "table" and r.incomplete_details.reason

        ended = "length"
        if reason ~= "max_output_tokens" then failed = "the service stopped the answer: " .. tostring(reason) end
      end

      return true
    elseif e.type == "response.failed" or e.type == "error" then
      local said = e.type == "error" and e or type(e.response) == "table" and e.response.error

      failed = type(said) == "table" and said.message or "the service stopped the answer"
      return true
    end
  end

  -- `store = false`: the service is asked not to keep the conversation.
  local ok, wrong = askmodel.post((q.address or HOME) .. "/v1/responses", headers(q),
                                { model = q.model, instructions = q.before, input = input, stream = true,
                                  store = false, max_output_tokens = q.tokens }, on_event, stopped)

  if failed then return nil, failed end
  if ok ~= true then return ok, wrong end
  return ended or "end"
end

return openai
