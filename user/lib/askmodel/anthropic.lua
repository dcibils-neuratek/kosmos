-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- askmodel/anthropic: Claude, for `askmodel.lua`, by Anthropic's Messages API.
-- `q.key` is an API key; `q.address` replaces the service's own, for a test.

local askmodel = use("/Kosmos/Libraries/askmodel.lua")

local anthropic = { name = "Anthropic", stays = false }

local HOME = "https://api.anthropic.com"

local function headers(q)
  return { ["x-api-key"] = q.key, ["anthropic-version"] = "2026-10-21" }
end

function anthropic.list(q)
  local data, why = askmodel.get((q.address or HOME) .. "/v1/models?limit=1000", headers(q))

  if not data then return nil, why end

  local out = {}

  for _, m in ipairs(data) do out[#out + 1] = { id = m.id, name = m.display_name or m.id } end
  return out
end

local ENDS = { end_turn = "end", stop_sequence = "end", max_tokens = "length",
               model_context_window_exceeded = "length" }

function anthropic.ask(q, say, stopped)
  local messages = {}

  for i, t in ipairs(q.turns) do
    messages[i] = { role = t.who == "you" and "user" or "assistant", content = t.text }
  end

  local usage, why = {}, nil
  local failed

  local function on_event(e)
    if e.type == "content_block_delta" and e.delta then
      if e.delta.type == "text_delta" then say{ kind = "text", text = e.delta.text } end
      if e.delta.type == "thinking_delta" then say{ kind = "thinking", text = e.delta.thinking } end
    elseif e.type == "message_start" or e.type == "message_delta" then
      -- The counts are of all so far, so the last ones stand.
      for k, v in pairs(e.usage or (e.message and e.message.usage) or {}) do usage[k] = v end
      if e.delta and type(e.delta.stop_reason) == "string" then why = e.delta.stop_reason end
    elseif e.type == "error" then
      failed = e.error and e.error.message or "the service stopped the answer"
      return true
    end

    return e.type == "message_stop"
  end

  local ok, wrong = askmodel.post((q.address or HOME) .. "/v1/messages", headers(q),
                                { model = q.model, max_tokens = q.tokens or 4096, stream = true,
                                  system = q.before, messages = messages }, on_event, stopped)

  if usage.output_tokens then
    say{ kind = "cost", written = usage.output_tokens,
         read = (usage.input_tokens or 0) + (tonumber(usage.cache_read_input_tokens) or 0)
                + (tonumber(usage.cache_creation_input_tokens) or 0) }
  end

  if failed then return nil, failed end
  if ok ~= true then return ok, wrong end
  if why == "refusal" then return nil, "the model declined to answer" end
  return ENDS[why] or "end"
end

return anthropic
