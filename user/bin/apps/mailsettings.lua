-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon mail
-- kosmos: name Mail Settings
-- kosmos: section none
-- kosmos: place accounts | Mail accounts | email
-- kosmos: place signatures | Signatures | email
-- kosmos: place composing | Composing | email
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
--   address and servers, and three sheets (D5b): Change Password..., a
--   password `maild` tries before it keeps it; Servers..., the hosts and
--   ports; and Remove Account..., the account and the mail kept here.
-- - **Signatures** (D4c): for each account, the one a new message starts
--   with, and each signature as a name and its text, kept through
--   `mailsigs.lua` as they are typed, with Remove and Add Signature.
-- - **Composing**: Undo Send's seconds, Mail's `undo` setting, which the
--   composer reads at Send, and whether spelling is checked, which it
--   reads when it opens.
--
-- It holds nothing: every page is read from the files when it is shown,
-- and every change is written when it is made. Mail and `maild` read the
-- same files, so there is nothing to tell them.
--

local ui = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local sigs = use("/Kosmos/Libraries/mailsigs.lua")
local docview = use("/Kosmos/Libraries/docview.lua")
local files = use("/Kosmos/Libraries/files.lua")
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

-- What `maild` is asked, on this window's worker (`win:ask`,
-- `docs/nowait.md`): a `maild` busy or slow holds the worker, never a frame.
-- `done(why)` - nil when it was taken.
local TELL = [[
local req = ...
local reply, why = fs.send("/Running/maild", req)

if reply and reply.ok then return "" end
return tostring(reply and reply.why or why or "no answer")
]]

local function tell(req, done)
  if not fs.getattr("/Running/maild") then
    if done then done("Mail is not checking") end
    return
  end

  win:ask(TELL, req, function(answer, why)
    local refused = answer ~= "" and (answer or why) or nil

    if done then done(refused) end
  end, "maild " .. tostring(req.type))
end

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
                        oauth = a.auth == "oauth", folder = name,
                        state = s.state, why = s.why, tried = s.tried }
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

--
-- **The account's sheets** (`docs/mailrework.md` D5b). One at a time, over
-- the window; Cancel puts each away and changes nothing.
--
local sheet = nil
local waiting = nil       -- a new password `maild` is trying: { address, asked }

local function close_sheet()
  local s = sheet

  sheet, waiting = nil, nil
  if s then s:close() end
  win.dirty = true
end

-- What a sheet says under its first row, changed as things happen.
local function sheet_says(label, words)
  if sheet and sheet.notes and sheet.notes[label] then
    sheet.notes[label].text = words
    win.dirty = true
  end
  print(("mailsettings: sheet says %s"):format(words))
end

-- **Change Password...**: the new one goes to `maild` as a candidate, and
-- the old one stays in the keyring until the server has taken it. The sheet
-- says "Signing in..." while it tries, the server's words if it refuses,
-- and goes when it is taken (`win:on_frame`).
local function change_password(a)
  close_sheet()

  local s = ui.sheet{ title = "Change Password", sub = a.address, w = 460 }
  local LABEL = "New password"

  sheet = s
  s:top(64)

  local field = s:row(LABEL, ui.field{ w = 220, name = LABEL, secret = true },
                      "The old one is kept until the server takes this one")

  local function change()
    local p = tostring(field.text or "")

    if p == "" then return sheet_says(LABEL, "The password is empty") end
    if #p > 512 then return sheet_says(LABEL, "That password is too long") end

    -- Let go: `maild` has it now.
    field.text = ""
    waiting = { address = a.address, asked = false }
    sheet_says(LABEL, "Signing in\u{2026}")
    tell({ type = "password", account = a.address, password = p }, function(refused)
      if not (waiting and waiting.address == a.address) then return end

      if refused then
        waiting = nil
        sheet_says(LABEL, "Could not ask Mail: " .. refused)
      else
        waiting.asked = true
      end
    end)
    print(("mailsettings: %s's new password tried"):format(a.address))
  end

  field.on_enter = change
  s:foot{ { "Change", change, true }, { "Cancel", close_sheet } }
  win:add(s)
  win:focus_on(field)
  print(("mailsettings: change password for %s"):format(a.address))
end

-- **Servers...**: the incoming and outgoing host and port, written to the
-- account's file, and the account started over with them. A password is
-- kept under its incoming server, so when that changes the one kept goes
-- to `maild` as a candidate too: tried at the new server, and kept under
-- it only once taken.
local function change_servers(a)
  close_sheet()

  local path = HOME .. "/" .. a.folder .. "/account"
  local acc = fs.read(path)

  if type(acc) ~= "table" then return end

  local key = acc.pop3 and "pop3" or "imap"
  local s = ui.sheet{ title = "Servers", sub = a.address, w = 500 }
  local f = {}

  sheet = s
  s:top(64)

  local function pair(label, server, default)
    server = type(server) == "table" and server or {}

    local host = ui.field{ w = 220, name = label .. " server", text = tostring(server.host or "") }
    local port = ui.field{ w = 72, name = label .. " port", text = tostring(server.port or default) }

    s:row(label, { host, port })
    return host, port
  end

  f.in_host, f.in_port = pair(key == "pop3" and "Incoming (POP3)" or "Incoming (IMAP)",
                              acc[key], key == "pop3" and 995 or 993)
  f.out_host, f.out_port = pair("Outgoing (SMTP)", acc.smtp, 465)
  s:text("Mail signs in again with these. The password is tried at a new server before it is kept there.")

  local function save()
    local in_host = tostring(f.in_host.text):gsub("^%s+", ""):gsub("%s+$", "")
    local out_host = tostring(f.out_host.text):gsub("^%s+", ""):gsub("%s+$", "")
    local in_port = math.tointeger(tonumber(f.in_port.text))
    local out_port = math.tointeger(tonumber(f.out_port.text))

    if in_host == "" or not (in_port and in_port > 0 and in_port < 65536)
       or (out_host ~= "" and not (out_port and out_port > 0 and out_port < 65536)) then
      print("mailsettings: servers refused: a host is empty or a port is not one")
      return
    end

    local old = ("%s://%s:%d"):format(key, tostring((acc[key] or {}).host),
                                      math.tointeger((acc[key] or {}).port) or 0)
    local was = fs.mail_password(old, a.address)

    acc[key] = acc[key] or {}
    acc[key].host, acc[key].port = in_host, in_port

    if out_host ~= "" then
      acc.smtp = acc.smtp or {}
      acc.smtp.host, acc.smtp.port = out_host, out_port
    end

    local ok, why = fs.write(path, acc)

    if not ok then
      print("mailsettings: servers not written: " .. tostring(why))
      return
    end

    local new = ("%s://%s:%d"):format(key, in_host, in_port)

    if new ~= old and type(was) == "string" and was ~= "" then
      tell{ type = "password", account = a.address, password = was }
    else
      tell{ type = "add", account = a.address }
    end

    print(("mailsettings: %s's servers %s:%d and %s:%s"):format(a.address, in_host, in_port,
                                                                out_host, tostring(out_port)))
    close_sheet()
    rebuild()
  end

  s:foot{ { "Save", save, true }, { "Cancel", close_sheet } }
  win:add(s)
  print(("mailsettings: servers for %s"):format(a.address))
end

-- **Remove Account...**: what goes said first - the account, the mail kept
-- here, and its password - and that the server keeps the mail; then
-- `maild` lets it go, and the folder goes as Add Account's Cancel takes one
-- it made.
local function remove_account(a)
  close_sheet()

  local s = ui.sheet{ title = "Remove " .. a.address .. "?", w = 480, icon = "trash", warn = true }

  sheet = s
  s:top(56)
  s:text("Its mail kept on this computer, its drafts and its password go. "
         .. "The mail on the server stays there.")

  local function remove()
    tell({ type = "remove", account = a.address, forget = true }, function(refused)
      if refused then print("mailsettings: maild did not remove it: " .. refused) end
    end)

    local ok, why = files.remove(HOME .. "/" .. a.folder)

    print(("mailsettings: %s removed%s"):format(a.address, ok and "" or (", its folder not: " .. tostring(why))))
    close_sheet()
    rebuild()
  end

  s:foot{ { "Remove Account", remove, true, stop = true }, { "Cancel", close_sheet } }
  win:add(s)
  print(("mailsettings: remove %s?"):format(a.address))
end

-- The buttons under an account, in one row against the right.
local function buttons(list)
  local row = ui.view{ x = 0, y = 0, w = 1, h = 1 }
  local x = 0

  for _, b in ipairs(list) do
    local button = ui.button{ x = x, y = 0, text = b[1], name = b[2], on_click = b[3] }

    button:fit()
    button.x = x
    row:add(button)
    row.h = button.h
    x = x + button.w + 8
  end

  row.w = math.max(1, x - 8)
  return row
end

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

    local list = {}

    if not a.oauth then
      list[#list + 1] = { "Change Password\u{2026}", "Change Password " .. a.address,
                          function() change_password(a) end }
      list[#list + 1] = { "Servers\u{2026}", "Servers " .. a.address,
                          function() change_servers(a) end }
    end
    list[#list + 1] = { "Remove Account\u{2026}", "Remove Account " .. a.address,
                        function() remove_account(a) end }
    rows[#rows + 1] = { label = "", control = buttons(list) }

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
      control = ui.dropdown{ w = 130, choices = choices, value = seconds_words(now), name = "Undo Send",
        on_change = function(_, value)
          for _, n in ipairs(UNDO) do
            if seconds_words(n) == value then
              mail:set("undo", n)
              print("mailsettings: undo send " .. n)
            end
          end
        end } },
  } }, { name = "Writing", rows = {
    { label = "New messages", note = "each message can be changed as it is written",
      control = ui.dropdown{ w = 130, choices = { "Plain Text", "Styled" },
        value = mail.styled and "Styled" or "Plain Text", name = "New messages",
        on_change = function(_, value)
          mail:set("styled", value == "Styled")
          print("mailsettings: new messages " .. value)
        end } },
    { label = "Check spelling", note = "in English and Spanish",
      control = ui.switch{ on = mail.check_spelling ~= false, name = "Check spelling",
        on_change = function(_, on)
          mail:set("check_spelling", on)
          print("mailsettings: check spelling " .. (on and "on" or "off"))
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

-- And a new password's fate, once `maild` has been asked: `tried` in its
-- status, "taken" or "refused: " and the server's words.
local function settle(list)
  if not (waiting and waiting.asked) then return end

  for _, a in ipairs(list) do
    if a.address == waiting.address then
      if a.tried == "taken" then
        print(("mailsettings: %s's new password taken"):format(a.address))
        close_sheet()
      elseif type(a.tried) == "string" and a.tried:match("^refused") then
        waiting = nil
        sheet_says("New password", (a.tried:gsub("^refused:%s*", "")))
      end
    end
  end
end

function win:on_frame()
  self.poll_wait_ticks = 125
  if page ~= "accounts" then return false end

  local now = sys.ticks()
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  -- A quarter of a second apart while a password is being tried.
  if now - last < (waiting and hz // 4 or hz) then return false end
  last = now

  local list = accounts()

  settle(list)

  local words = {}

  for _, a in ipairs(list) do words[#words + 1] = a.address .. "=" .. state_words(a) end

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
