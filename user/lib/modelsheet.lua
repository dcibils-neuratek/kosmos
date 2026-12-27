-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Services sheet: which models can be asked, their keys, and the monthly
-- limit (`docs/xavierclient.html`, Services and keys).
--
--   use("/Kosmos/Libraries/modelsheet.lua").open(win, { get_model = fn, on_close = fn })
--
-- `get_model` opens the page that downloads models. The window's program
-- needs `keyring-models`.

local ui = use("/Kosmos/Libraries/ui.lua")
local services = use("/Kosmos/Libraries/modelservices.lua")

local sheet = {}

local LIB = "/Kosmos/Libraries/modelservices.lua"
local W, ROW = 640, 62
local NAME_X, STATE_X, SIDE = 44, 206, 18

local function money(n) return ("$%.2f"):format(n) end

-- What a row says: its state, the line under it, whether it is good, and its
-- button.
local function words(row, st)
  if row.id == "here" then
    return ("%d %s"):format(row.models, row.models == 1 and "model" or "models"),
           "Free. Words never leave.", false, "Get a Model\u{2026}"
  end

  if row.id == "other" then
    if not row.has then return "None", "Ollama, LM Studio or llama.cpp on your network", false, "Add\u{2026}" end
    return row.address, row.ends and "Its key ends in " .. row.ends or "No key", false, "Change\u{2026}"
  end

  if not row.has then
    return "No key", ("Paste one from your %s account"):format(services.name(row.id)), false, "Add Key\u{2026}"
  end

  local under = ("%s%s this month"):format(row.ends and "Ends in " .. row.ends .. " \u{00b7} " or "", money(row.spent))

  if row.id == "openrouter" then
    under = st.anyone and "Any service it chooses" or "Only services that don\u{2019}t keep your words"
  end

  return "Key works", under, true, "Change\u{2026}"
end

-- One sheet at a time: `made` replaces the one on the window.
local function show(win, state, made)
  if state.sheet then state.sheet:close() end
  state.sheet = made
  win:add(made)
  win.dirty = true
end

local list                              -- declared early; each sheet goes back to it

-- A sheet with a line for what went wrong and a button that waits for the
-- worker: `fn` of modelservices, with what `args()` returns.
local function form(win, state, spec)
  local s = ui.sheet{ title = spec.title, w = 470 }
  local wrong = ui.label{ x = SIDE, y = 0, w = 470 - 2 * SIDE, h = gfx.height("ui"), text = "", color = "bad", role = "ui" }
  local busy = false

  local function run(fn, args)
    if busy then return end
    busy = true
    wrong.text = ""
    s.buttons[spec.go].text = spec.going
    win.dirty = true

    win:ask_with(LIB, fn, args, function(st, why)
      busy = false
      if state.sheet ~= s then return end

      if st then
        list(win, state, st)
      else
        s.buttons[spec.go].text = spec.go
        wrong.text = ui.fitted(tostring(why):gsub("^%l", string.upper), wrong.w, "ui")
        print("xavier: services: " .. tostring(why))
        win.dirty = true
      end
    end)
  end

  spec.rows(s)
  s:line(wrong)

  local buttons = { { spec.go, function() run(spec.fn, spec.args()) end, true },
                    { "Cancel", function() list(win, state) end } }

  if spec.remove then
    buttons[3] = { spec.remove, function() run("remove", spec.id) end, left = true, stop = true }
  end

  s:foot(buttons)
  s.submit = buttons[1][2]
  show(win, state, s)
  if spec.focus then win:focus_on(spec.focus()) end
end

local function key_form(win, state, row)
  local name = services.name(row.id)
  local key, address

  form(win, state, {
    id = row.id, title = row.id == "other" and "Another Address" or name .. " Key",
    go = row.id == "other" and "Add" or "Add Key", going = "Checking\u{2026}", fn = "add",
    remove = row.has and (row.id == "other" and "Remove" or "Remove Key") or nil,
    rows = function(s)
      if row.id == "other" then
        s:text("What comes before /chat/completions. An address that begins with http:// is not "
               .. "encrypted, so others on that network can read your words and the key.")
        address = s:line(ui.field{ w = 200, name = "Address", hint = "http://192.168.1.20:11434/v1",
                                   text = row.address or "" })
      else
        s:text(("Make a key in your %s account and paste it here. It is kept in Passwords and sent only to %s. "
                .. "%s bills your account for what you ask."):format(name, name, name))
      end

      key = s:line(ui.field{ w = 200, name = "Key", secret = true, text = "",
                             hint = row.id == "other" and "Key, if it needs one" or "Key" })
    end,
    focus = function() return address or key end,
    args = function() return { service = row.id, key = key.text, address = address and address.text } end,
  })
end

local function limit_form(win, state, st)
  local dollars, on

  form(win, state, {
    title = "Monthly limit", go = "Save", going = "Saving\u{2026}", fn = "change",
    rows = function(s)
      on = s:row("Stop at a limit", ui.switch{ on = st.limited, name = "Stop at a limit" })
      dollars = s:row("Dollars a month", ui.field{ w = 90, name = "Dollars a month", text = ("%.2f"):format(st.limit) })
      s:text("Xavier stops and asks before it goes past this. Some prices are worked out from a public list, "
             .. "so the service\u{2019}s own bill may differ a little.")
    end,
    focus = function() return dollars end,
    args = function()
      local n = tonumber(dollars.text:match("^%s*%$?([%d%.]+)%s*$") or "")

      return { limited = on.on, limit = n and n >= 0 and n or st.limit }
    end,
  })
end

local function dot(y, colour)
  local v = ui.view{ x = SIDE, y = y, w = 9, h = 9 }

  function v:draw(g) g:fill_round(0, 0, 9, 9, colour, 4) end
  return v
end

local function rule(y)
  local v = ui.view{ x = 1, y = y, w = W - 2, h = 1 }

  function v:draw(g) g:fill(0, 0, self.w, 1, ui.theme.line_soft) end
  return v
end

function list(win, state, st)
  st = st or state.last
  state.last = st

  local s = ui.sheet{ title = "Services", w = W }
  local top = 48
  local label_h, ui_h = gfx.height("label"), gfx.height("ui")

  local function row(name, colour, says, under, good, controls)
    local mid = top + ROW // 2
    local x = W - SIDE

    s:put(rule(top))
    if colour then s:put(dot(mid - 4, colour)) end

    for i = #controls, 1, -1 do
      local c = controls[i]

      if c.fit then c:fit() end
      x = x - c.w
      c.x, c.y = x, mid - c.h // 2
      s:put(c)
      x = x - 10
    end

    s:put(ui.label{ x = NAME_X, y = mid - label_h // 2, w = STATE_X - NAME_X - 8, h = label_h, text = name, role = "label" })
    s:put(ui.label{ x = STATE_X, y = mid - ui_h - 1, w = x - STATE_X, h = ui_h, role = "ui",
                    text = ui.fitted(says, x - STATE_X, "ui"), color = good and "good" or "text" })
    s:put(ui.label{ x = STATE_X, y = mid + 2, w = x - STATE_X, h = ui_h, role = "ui",
                    text = ui.fitted(under, x - STATE_X, "ui"), color = "text_dim" })
    top = top + ROW
  end

  local first                             -- the first row's button

  for i, service in ipairs(services.ALL) do
    local r = st and st.rows[i]
    local says, under, good, button = "", "", false, nil
    local controls = {}

    if r then
      says, under, good, button = words(r, st)
      controls[1] = ui.button{ text = button, name = service.name .. " " .. button, on_click = function()
        if r.id == "here" then
          s:close()
          state.sheet = nil
          if state.get_model then state.get_model() end
        else
          key_form(win, state, r)
        end
      end }

      first = first or controls[1]

      if r.id == "openrouter" and r.has then
        controls[2] = ui.switch{ on = not st.anyone, name = "Only services that don\u{2019}t keep your words",
          on_change = function(_, on)
            win:ask_with(LIB, "change", { anyone = not on }, function(now, why)
              if now and state.sheet == s then list(win, state, now) end
              if not now then print("xavier: services: " .. tostring(why)) end
            end)
          end }
      end
    end

    row(service.name, service.colour, says, under, good, controls)
  end

  row("Monthly limit", nil, st and (st.limited and money(st.limit) or "No limit") or "",
      st and (st.limited and "Xavier stops and asks at this amount"
              or money(st.spent) .. " spent this month") or "", false,
      st and { ui.button{ text = "Change\u{2026}", name = "Monthly limit Change\u{2026}",
                          on_click = function() limit_form(win, state, st) end } } or {})

  s:top(top)
  s:foot{ { "Done", function()
    s:close()
    state.sheet = nil
    if state.on_close then state.on_close() end
  end, true } }
  s:put(ui.label{ x = SIDE, y = top + (56 - ui_h) // 2, w = 300, h = ui_h, text = "Keys are kept in Passwords",
                  color = "text_dim", role = "ui" })
  s.submit = s.buttons.Done.on_click
  show(win, state, s)
  if st then
    print("xavier: services shown")

    -- Where the first row's button is in the window, for a test's pointer.
    local x, y, v = first.w // 2, first.h // 2, first

    while v do x, y, v = x + (v.x or 0), y + (v.y or 0), v.parent end
    print(("xavier: Get a Model at %d,%d"):format(x, y))
  end
end

-- Returns what is on the window: `it.sheet` is nil once it is put away, and
-- `it:cancel()` is what Escape does.
function sheet.open(win, how)
  local state = { get_model = how.get_model, on_close = how.on_close }

  function state:cancel()
    if not self.sheet then return end
    if self.sheet.title == "Services" then self.sheet.submit() else list(win, self) end
  end

  list(win, state)
  win:ask_with(LIB, "state", {}, function(st, why)
    if st and state.sheet then list(win, state, st) end
    if not st then print("xavier: services: " .. tostring(why)) end
  end)
  return state
end

return sheet
