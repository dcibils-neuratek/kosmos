-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon mail
-- kosmos: name Mail Settings
-- kosmos: section none
-- Mail's settings, a window of Mail's own (`docs/mailrework.md` D5).
--
--   wm mailsettings                   open on Accounts
--   wm mailsettings:signatures        open on one page
--
-- Opened from Mail's dots, Settings..., or Control-Comma. Built as
-- Preferences is, as `mailrework.html` draws it: the pages down a
-- `ui.sidebar`, each a page of `ui.cards`.
--
-- - **Accounts**: each account's state as `maild` says it, its name,
--   address and servers. Change Password..., Servers... and Remove
--   Account... are D5b.
-- - **Signatures** (D4c): for each account, the one a new message starts
--   with, and each signature as a name and its text, kept through
--   `mailsigs.lua` as they are typed, with Remove and Add Signature.
-- - **Composing**: Undo Send's seconds, Mail's `undo` setting, which the
--   composer reads at Send.
--
-- It holds nothing: every page is read from the files when it is shown,
-- and every change is written when it is made. Mail and `maild` read the
-- same files, so there is nothing to tell them.
--

local ui = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local sigs = use("/Kosmos/Libraries/mailsigs.lua")
local docview = use("/Kosmos/Libraries/docview.lua")
local theme = ui.theme
local L = ui.layout

local HOME = "/Home/Mail"
local STATUS = "/Temporary/maild/status"
local W, H = 760, 560
local SIDE = 190
local UNDO = { 0, 5, 10, 20, 30 }

local PAGES = { { id = "accounts", name = "Accounts", icon = "people" },
                { id = "signatures", name = "Signatures", icon = "textbox" },
                { id = "composing", name = "Composing", icon = "compose" } }

local page = "accounts"

for _, p in ipairs(PAGES) do
  if tostring(args or ""):match("^%s*" .. p.id) then page = p.id end
end

local win, err = ui.window{ title = "Mail Settings", w = W, h = H, header = true }

if not win then
  print("mailsettings: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- What there is: the accounts, and what `maild` says of each.
--------------------------------------------------------------------------

local function accounts()
  local states, out = {}, {}
  local st = fs.read(STATUS)

  for _, a in ipairs(type(st) == "table" and st.accounts or {}) do states[a.address] = a end

  for _, name in ipairs(fs.list(HOME) or {}) do
    local a = fs.read(HOME .. "/" .. name .. "/account")

    if type(a) == "table" and (a.imap or a.pop3) then
      local s = states[a.address or name] or {}

      out[#out + 1] = { address = a.address or name, name = a.name, kind = a.kind,
                        incoming = a.imap or a.pop3, pop = a.pop3 ~= nil, smtp = a.smtp,
                        state = s.state, why = s.why }
    end
  end

  table.sort(out, function(x, y) return x.address < y.address end)
  return out
end

-- An account's state as a person says it, and whether it is well.
local function state_words(a)
  if a.state == "error" then return tostring(a.why or "Not working"), false end
  if a.state == "signing in" then return "Signing in\u{2026}", true end
  if a.state == "syncing" then return "Checking for mail", true end
  if a.state then return "Connected", true end
  if not fs.getattr("/Running/maild") then return "Mail is not checking", true end
  return "Waiting", true
end

local function server_words(s)
  if type(s) ~= "table" or not s.host then return "none" end
  return ("%s \u{00b7} %s"):format(tostring(s.host), tostring(s.port or ""))
end

--------------------------------------------------------------------------
-- The window: the pages down the side, the page's cards beside them.
--------------------------------------------------------------------------

local cards = ui.cards{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head, width = 500 }
local rebuild

local side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2,
                         items = PAGES, selected = page, name = "Pages",
                         on_select = function(_, id)
                           page = id
                           rebuild()
                           print("mailsettings: page " .. id)
                         end }

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Mail", theme.text, nil, "title")
end

local head = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "", title_bar = true }

local note = ui.label{ x = SIDE + L.page_side + 3, y = H - 40, w = W - SIDE - 2 * L.page_side - 3,
                       text = "", color = "text_dim", role = "ui" }

win:add(side_ground)
win:add(side)
win:add(head)
win:add(cards)
win:add(note)

--------------------------------------------------------------------------
-- Accounts
--------------------------------------------------------------------------

local function page_accounts()
  local groups = {}

  for _, a in ipairs(accounts()) do
    local words, well = state_words(a)
    local rows = {
      { label = "State", value = (well and "\u{25cf} " or "\u{25cf} ") .. words },
      { label = "Name", value = (a.name or "") ~= "" and a.name or "none" },
      { label = "Address", value = a.address },
    }

    if a.kind == "google" or a.kind == "microsoft" then
      rows[#rows + 1] = { label = "Signed in with", value = a.kind == "google" and "Google" or "Microsoft" }
    else
      rows[#rows + 1] = { label = "Incoming", value = server_words(a.incoming) }
      rows[#rows + 1] = { label = "Outgoing", value = server_words(a.smtp) }
    end

    groups[#groups + 1] = { name = (a.name or "") ~= "" and a.name or a.address, rows = rows }
  end

  if #groups == 0 then
    note.text = "No accounts yet. Add one in Mail, from its menu."
  end

  return groups
end

--------------------------------------------------------------------------
-- Signatures
--------------------------------------------------------------------------

local chosen_account = nil

local function page_signatures()
  local list = accounts()
  local groups = {}

  if #list == 0 then
    note.text = "No accounts yet. Add one in Mail, from its menu."
    return groups
  end

  local a = list[1]

  for _, each in ipairs(list) do
    if each.address == chosen_account then a = each end
  end

  chosen_account = a.address

  local t = sigs.read(a.address)
  local function keep()
    sigs.write(a.address, t)
  end

  -- Which account, when there are several; and the one a new message
  -- starts with.
  local choices = { "None" }

  for _, s in ipairs(t.list) do choices[#choices + 1] = s.name end

  local top = {}

  if #list > 1 then
    local names = {}

    for _, each in ipairs(list) do names[#names + 1] = each.address end
    top[#top + 1] = { label = "Account", control = ui.dropdown{
      choices = names, value = a.address, name = "Account",
      on_change = function(_, value)
        chosen_account = value
        rebuild()
      end } }
  end

  top[#top + 1] = { label = "For a new message", control = ui.dropdown{
    choices = choices, value = t.chosen or "None", name = "For a new message",
    on_change = function(_, value)
      t.chosen = value ~= "None" and value or nil
      keep()
      print(("mailsettings: %s starts with %s"):format(a.address, t.chosen or "none"))
    end } }

  groups[#groups + 1] = { name = a.address, rows = top }

  for i, s in ipairs(t.list) do
    local name = ui.field{ w = 220, text = s.name, name = "Name " .. i }
    local text = docview.new(ui, { x = 0, y = 0, w = 220, h = 64, text = s.text, wrap = true,
                                   takes_tab = false, ground = theme.sunken })

    -- Published by name as a field is (`window:controls`), so an
    -- automation reads and writes a signature's text as it does its name.
    text.control, text.name = "text", "Text " .. i
    function text:read() return self:content() end
    function text:write(value)
      self:set(tostring(value or ""))
      self.on_change(self)
    end

    name.on_change = function(_, value)
      value = tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")

      -- A name has to be one, and its own: the composer chooses by it.
      if value == "" or (value ~= s.name and sigs.named(t, value)) then return end
      if t.chosen == s.name then t.chosen = value end
      s.name = value
      keep()
    end

    text.on_change = function(view)
      s.text = view:content()
      keep()
    end

    groups[#groups + 1] = { name = s.name, rows = {
      { label = "Name", control = name },
      { label = "Text", control = text },
      { label = "", control = ui.button{ text = "Remove", name = "Remove " .. s.name, on_click = function()
        table.remove(t.list, i)
        if t.chosen == s.name then t.chosen = nil end
        keep()
        print(("mailsettings: %s's signature %s removed"):format(a.address, s.name))
        rebuild()
      end } },
    } }
  end

  groups[#groups + 1] = { rows = { { label = "", control = ui.button{
    text = "Add Signature", name = "Add Signature", on_click = function()
      local n, name = 1, "Signature"

      while sigs.named(t, name) do
        n = n + 1
        name = "Signature " .. n
      end

      t.list[#t.list + 1] = { name = name, text = "" }
      if #t.list == 1 then t.chosen = name end
      keep()
      print(("mailsettings: %s's signature %s added"):format(a.address, name))
      rebuild()
    end } } } }

  return groups
end

--------------------------------------------------------------------------
-- Composing
--------------------------------------------------------------------------

local function seconds_words(n) return n == 0 and "Off" or (n .. " seconds") end

local function page_composing()
  local mail = prefs.open("mail", { undo = 10 })
  local now = math.tointeger(mail.undo) or 10
  local choices = {}

  for _, n in ipairs(UNDO) do choices[#choices + 1] = seconds_words(n) end

  return { { name = "Sending", rows = {
    { label = "Undo Send", note = "how long Send waits, so a message can be taken back",
      control = ui.dropdown{ choices = choices, value = seconds_words(now), name = "Undo Send",
        on_change = function(_, value)
          for _, n in ipairs(UNDO) do
            if seconds_words(n) == value then
              mail:set("undo", n)
              print("mailsettings: undo send " .. n)
            end
          end
        end } },
  } } }
end

local SHOW = { accounts = page_accounts, signatures = page_signatures, composing = page_composing }

rebuild = function()
  for _, p in ipairs(PAGES) do
    if p.id == page then head.title = p.name end
  end

  note.text = ""
  cards:set(SHOW[page]())
  note.y = math.min(H - 30, L.head + (cards.content_h or 0) + 10)
  win.dirty = true
end

-- The accounts' states, as `maild` changes them: read on this window's own
-- clock, a second apart, and the page made again only when one changed.
local last, said = 0, nil

function win:on_frame()
  self.poll_wait_ticks = 125
  if page ~= "accounts" then return false end

  local now = sys.ticks()
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  if now - last < hz then return false end
  last = now

  local words = {}

  for _, a in ipairs(accounts()) do words[#words + 1] = a.address .. "=" .. state_words(a) end

  local key = table.concat(words, "|")

  if key ~= said then
    said = key
    rebuild()
    return true
  end

  return false
end

rebuild()
print(("mailsettings: open on %s"):format(page))
win:run()
