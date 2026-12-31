-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's Add Account sheet (`docs/mailrework.md` R1): Gmail, any IMAP
-- server or POP, each with what it needs; the password checked with the
-- server before the account is kept, and handed to the keyring; and Sign in
-- with Google or with Microsoft by OAuth 2 (R6, `oauth.lua`).
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

return function(_ENV)

  --------------------------------------------------------------------------
  -- Add Account: a sheet over the window (`docs/mail.html`, "Adding an
  -- account"). The password goes to the keyring from here and is let go;
  -- `maild` signs in with it, and the account is kept only once it has.
  --------------------------------------------------------------------------

  sheet = nil

  GOOGLE = { imap = { host = "imap.gmail.com", port = 993 },
                   smtp = { host = "smtp.gmail.com", port = 587 } }

  -- iCloud's servers, which an app-specific password signs in to.
  ICLOUD = { imap = { host = "imap.mail.me.com", port = 993 },
             smtp = { host = "smtp.mail.me.com", port = 587 } }

  -- What each kind's incoming server is called and listens on, for a guess
  -- from the address.
  INCOMING = { imap = { prefix = "imap.", port = "993" },
                     pop3 = { prefix = "pop.", port = "995" } }

  -- **The kinds as a person names them** (`docs/mailrework.html`, "Adding
  -- an account", D3): each with its line icon, the provider's own sign-in
  -- where there is one, and the note under the fields.
  KINDS = {
    { id = "google", t = "Gmail", icon = "mail", provider = "google",
      button = "Sign in with Google\u{2026}", password = "App password",
      note = "Make one in your Google account, under Security, App passwords." },
    { id = "icloud", t = "iCloud", icon = "cloud", password = "App password",
      note = "Make one at account.apple.com, under Sign-In and Security." },
    { id = "outlook", t = "Outlook", icon = "idcard", provider = "microsoft",
      button = "Sign in with Microsoft\u{2026}", only_provider = true,
      note = "Type your address, then sign in on Microsoft's page." },
    { id = "imap", t = "IMAP", icon = "server", password = "Password",
      note = "Kosmos guesses the servers from the address. Change them if yours differ." },
    { id = "pop3", t = "POP", icon = "download", password = "Password",
      note = "POP keeps your mail on this computer; the server keeps only what is new." },
  }

  function kind_of(id)
    for _, k in ipairs(KINDS) do if k.id == id then return k end end
    return KINDS[1]
  end

  function open_sheet()
    sheet = { kind = "google", said = nil, waiting = nil, fields = {},
              name = "", address = "", password = "",
              in_host = "", in_port = "993", smtp_host = "", smtp_port = "587" }
    print("mail: add account")
    show_sheet()
  end

  -- The fields the chosen kind asks for, in the order Tab goes through them.
  function sheet_fields()
    local k = kind_of(sheet.kind)
    local list = {
      { key = "name", label = "Name" },
      { key = "address", label = "Address" },
    }

    if not k.only_provider then
      list[#list + 1] = { key = "password", label = k.password, secret = true }
    end

    if INCOMING[sheet.kind] then
      list[#list + 1] = { key = "in_host", label = "Incoming" }
      list[#list + 1] = { key = "in_port", label = "Port", name = "Incoming port" }
      list[#list + 1] = { key = "smtp_host", label = "Outgoing" }
      list[#list + 1] = { key = "smtp_port", label = "Port", name = "Outgoing port" }
    end

    return list
  end

  -- The servers guessed from the address as it is typed, over an earlier
  -- guess and never over what was typed by hand.
  function guess_servers()
    local domain = sheet.address:match("@([%w%.%-]+)$")
    local kind = INCOMING[sheet.kind]

    if not (domain and kind) then return end

    local guess = { in_host = kind.prefix .. domain, smtp_host = "smtp." .. domain }

    for key, host in pairs(guess) do
      if sheet[key] == "" or sheet[key] == (sheet.guessed or {})[key] then
        sheet[key] = host
        if sheet.fields[key] then sheet.fields[key]:set_text(host) end
      end
    end

    sheet.guessed = guess
  end

  -- Another kind chosen: its own fields under the same tiles, what was typed
  -- kept, and the port and the guesses made again for it.
  function choose_kind(kind)
    local before, after = INCOMING[sheet.kind], INCOMING[kind]

    if after and not (before and sheet.in_port ~= before.port) then
      sheet.in_port = after.port
    end

    sheet.kind = kind
    guess_servers()
    show_sheet()
  end

  function servers_of()
    if sheet.kind == "google" then return GOOGLE.imap, GOOGLE.smtp end
    if sheet.kind == "icloud" then return ICLOUD.imap, ICLOUD.smtp end

    return { host = sheet.in_host, port = tonumber(sheet.in_port) or tonumber(INCOMING[sheet.kind].port) },
           { host = sheet.smtp_host, port = tonumber(sheet.smtp_port) or 587 }
  end

  function sign_in()
    if sheet.waiting and not tostring(sheet.said):find("server said") then return end

    -- Outlook signs in only on Microsoft's page: Sign In is that button.
    if kind_of(sheet.kind).only_provider then return sign_in_with("microsoft") end

    local address = sheet.address:gsub("^%s+", ""):gsub("%s+$", "")

    if not address:match("^[^@/%s]+@[%w%.%-]+%.%a+$") then
      sheet.said = "That is not an email address"
      print(("mail: sheet says %s: %q"):format(sheet.said, address))
      return
    end

    if sheet.password == "" then
      sheet.said = "The password is empty"
      print("mail: sheet says " .. sheet.said)
      return
    end

    local in_s, smtp_s = servers_of()

    if in_s.host == "" then
      sheet.said = "The incoming server is empty"
      print("mail: sheet says " .. sheet.said)
      return
    end

    local dir = HOME .. "/" .. address

    -- Whether this sheet made the account's folder: only then is it this
    -- sheet's to take away on Cancel. An address already kept - typed again
    -- with a new password - is that account, mail and all.
    if sheet.made == nil then sheet.made = fs.getattr(dir) == nil end

    local ok, why = files.make_folder(dir)

    if ok then
      -- POP3's server under its own name, so nothing reads it as IMAP's.
      local pop = sheet.kind == "pop3"

      ok, why = fs.write(dir .. "/account", {
        address = address, name = sheet.name ~= "" and sheet.name or nil,
        kind = sheet.kind, imap = not pop and in_s or nil, pop3 = pop and in_s or nil,
        smtp = smtp_s })
    end

    -- A new account's password goes to the keyring now: there is nothing
    -- there to lose. An account already kept has a password that works, or
    -- worked, and a mistyped one must not replace it: the new one goes to
    -- `maild` as a candidate, kept only once the server takes it
    -- (`docs/mailrework.md` D5b).
    local candidate = nil

    if ok and sheet.made then
      ok, why = fs.mail_password_keep(("%s://%s:%d"):format(sheet.kind == "pop3" and "pop3" or "imap",
                                                            in_s.host, in_s.port),
                                      address, sheet.password, "Mail: " .. address)
    elseif ok then
      candidate = sheet.password
    end

    -- Let go: the keyring or `maild` has it now, and this window never needs
    -- it again.
    sheet.password = ""
    sheet.fields.password:set_text("")

    if not ok then
      sheet.said = "Couldn't save the account: " .. tostring(why)
      print("mail: sheet says " .. sheet.said)
      return
    end

    sheet.address, sheet.waiting, sheet.said = address, address, "Signing in\u{2026}"
    sheet.asked_at = sys.ticks()

    if candidate then
      ask{ type = "password", account = address, password = candidate }
      print(("mail: signing in %s at %s with a new password"):format(address, in_s.host))
    else
      ask{ type = "add", account = address }
      print(("mail: signing in %s at %s, port %s"):format(address, in_s.host, in_s.port))
    end
  end

  --
  -- **Sign in with Google, or with Microsoft** (`docs/mailrework.md` R6):
  -- no password typed here at all. The browser opens the provider's own
  -- page, the person signs in there, and the provider sends the browser back
  -- to a port this window listens on, with a code; the code is exchanged
  -- for tokens, the refresh token goes to the keyring under
  -- `oauth://<provider>`, and the account is written with `auth = "oauth"`,
  -- so `maild` signs in by XOAUTH2 with an access token it refreshes itself.
  --
  -- The port is looked at on the window's own clock (`sheet_tick`), never
  -- waited on; the exchange - an HTTPS request to the provider - and the
  -- keeping of the refresh token are made on the window's worker
  -- (`win:ask`, `docs/mailrework.md` R2), and the sheet says "Signing
  -- in..." until they come back.
  --
  oauth = use("/Kosmos/Libraries/oauth.lua")

  OAUTH_SERVERS = {
    google = { imap = { host = "imap.gmail.com", port = 993 },
               smtp = { host = "smtp.gmail.com", port = 465, tls = true } },
    microsoft = { imap = { host = "outlook.office365.com", port = 993 },
                  smtp = { host = "smtp.office365.com", port = 587, starttls = true } },
  }

  function sheet_says(words)
    sheet.said = words
    print("mail: sheet says " .. words)
  end

  function sign_in_with(id)
    local address = sheet.address:gsub("^%s+", ""):gsub("%s+$", "")

    if not address:match("^[^@/%s]+@[%w%.%-]+%.%a+$") then
      return sheet_says("Type your address first, then Sign in with it")
    end

    local p, why = oauth.provider(id)

    if not p then return sheet_says(why) end

    if sheet.flow then sheet.flow:close() end

    local flow, fwhy = oauth.begin(p, { login_hint = address })

    if not flow then return sheet_says("Couldn't start the sign-in: " .. tostring(fwhy)) end

    sheet.flow, sheet.provider, sheet.provider_id, sheet.address = flow, p, id, address
    oauth.open(flow)
    print(("mail: oauth %s for %s at %s"):format(id, address, flow.url))
    sheet_says(("Sign in with %s in the browser\u{2026}"):format(p.name or id))
  end

  -- On the window's clock: has the browser come back?
  function sheet_tick()
    if not (sheet and sheet.flow) then return false end

    local code, why = sheet.flow:step()

    if not code and not why then return false end

    local flow, p, id, address = sheet.flow, sheet.provider, sheet.provider_id, sheet.address

    flow:close()
    sheet.flow = nil

    if not code then
      sheet_says("Not signed in: " .. tostring(why))
      return true
    end

    sheet_says("Signing in\u{2026}")
    sheet.exchanging = true

    -- What crosses to the worker is plain values: the provider's table, the
    -- flow's redirect and verifier, and the code; the tokens come back, in
    -- this process's memory and nowhere else.
    win:ask(OAUTH_EXCHANGE, { p = p, redirect = flow.redirect, verifier = flow.verifier,
                              code = code },
            function(answer, why)
              if sheet then sheet.exchanging = nil end
              oauth_signed_in(answer, why, p, id, address)
            end, "oauth")
    return true
  end

  OAUTH_EXCHANGE = [[
local a = ...
local oauth = use("/Kosmos/Libraries/oauth.lua")
return oauth.exchange(a.p, { redirect = a.redirect, verifier = a.verifier }, a.code)
]]

  -- The exchange's answer, `t` the tokens: the account written, the
  -- refresh token kept, and `maild` asked to sign in - or why not. A sheet
  -- closed meanwhile wants nothing.
  function oauth_signed_in(t, why, p, id, address)
    if not sheet or sheet.address ~= address then return end

    if not t then
      sheet_says("Not signed in: " .. tostring(why))
      return
    end

    if not t.refresh then
      sheet_says(("%s did not let Mail stay signed in. Sign in again."):format(p.name or id))
      return
    end

    local dir = HOME .. "/" .. address

    if sheet.made == nil then sheet.made = fs.getattr(dir) == nil end

    local servers = OAUTH_SERVERS[id] or { imap = p.imap, smtp = p.smtp }
    local ok, kwhy = files.make_folder(dir)

    if ok then
      ok, kwhy = fs.write(dir .. "/account", {
        address = address, name = sheet.name ~= "" and sheet.name or nil,
        kind = id == "google" and "google" or "imap", auth = "oauth", provider = id,
        imap = p.imap or servers.imap, smtp = p.smtp or servers.smtp })
    end

    if ok then ok, kwhy = oauth.keep(id, address, t.refresh, "Mail: " .. address) end

    if not ok then
      sheet_says("Couldn't save the account: " .. tostring(kwhy))
      return
    end

    sheet.waiting, sheet.asked_at = address, sys.ticks()
    sheet_says("Signing in\u{2026}")
    ask{ type = "add", account = address }
    print(("mail: signed in with %s as %s"):format(id, address))
  end

  -- Cancel: an account that never signed in is not kept - one this sheet
  -- made. One that was here before is left as it is: on 9 October the Gmail
  -- account on the M700 lost its account file, its mailboxes and sixty
  -- messages to a Cancel.
  function close_sheet()
    if sheet and sheet.flow then sheet.flow:close() end

    if sheet and sheet.waiting and sheet.made then
      local a = sheet.waiting

      ask{ type = "remove", account = a }
      files.remove(HOME .. "/" .. a)
      print("mail: not kept " .. a)
    elseif sheet and sheet.waiting then
      print("mail: kept as it was " .. sheet.waiting)
    end

    drop_sheet()
  end

  -- What `maild` says of the account being added.
  function sheet_heard()
    if not (sheet and sheet.waiting) then return false end

    for _, a in ipairs(status.accounts or {}) do
      if a.address == sheet.waiting then
        if a.state == "idle" or a.state == "syncing" then
          local address = sheet.waiting

          print("mail: signed in " .. address)
          drop_sheet()
          read_accounts()

          local acc = account_of(address)
          local inbox = acc and (box_for(acc, "inbox") or acc.boxes[1])

          if inbox then open_box(acc, inbox) end

          return true
        elseif a.state == "error" and a.why then
          sheet.said = "The server said: " .. tostring(a.why):gsub("^the server said: ", "")
          return true
        end
      end
    end

    return false
  end

  -- **The sheet is the kit's** (`docs/mailrework.md` R1): the tiles, the
  -- provider's button, a card of fields, the note and the two buttons.
  local WIDE, INNER = 560, 560 - 36

  -- "or with an app password", with a rule either side.
  local function or_rule(words)
    local v = ui.view{ w = INNER, h = gfx.height("ui") }

    function v:draw(g)
      local ww = gfx.measure(words, "ui")
      local side_w, y = (self.w - ww) // 2 - 10, self.h // 2

      g:fill(0, y, side_w, 1, theme.line_soft)
      g:fill(self.w - side_w, y, side_w, 1, theme.line_soft)
      g:text(side_w + 10, 0, words, theme.text_dim, nil, "ui")
    end

    return v
  end

  -- A sheet's note, `lines` tall, for what changes while it is up: `read`
  -- returns its words and their colour's name. A script reads it as "Says".
  function sheet_note(w, lines, read)
    local LH = gfx.height("ui") + 3
    local v = ui.view{ w = w, h = lines * LH, control = "display", name = "Says", read = read }

    function v:draw(g)
      local words, colour = read()

      for i, line in ipairs(ui.wrapped(words, self.w, "ui", lines)) do
        g:text(0, (i - 1) * LH, line, theme[colour or "text_dim"], nil, "ui")
      end
    end

    return v
  end

  local function build_sheet(tall)
    local k = kind_of(sheet.kind)
    local s = ui.sheet{ title = "Add Account", w = WIDE, tall = tall }
    local items, on = {}, 1

    for i, kind in ipairs(KINDS) do
      items[i] = { text = kind.t, icon = kind.icon }
      if kind == k then on = i end
    end

    s.kinds = s:line(ui.picks{ w = INNER, items = items, on = on, name = "Kind",
                               on_change = function(_, i) choose_kind(KINDS[i].id) end })

    if k.provider then
      s.provider = s:line(ui.button{ w = INNER, h = 36, text = k.button, icon = "globe", centre = true,
                                     on_click = function() sign_in_with(k.provider) end })
      if not k.only_provider then s:line(or_rule("or with an app password")) end
    end

    s:group()
    sheet.fields = {}

    for _, field in ipairs(sheet_fields()) do
      sheet.fields[field.key] = s:row(field.label, ui.field{
        w = 350, text = sheet[field.key], secret = field.secret, name = field.name or field.label,
        on_enter = function() sign_in() end,
        on_change = function(_, text)
          sheet[field.key] = text
          if field.key == "address" then guess_servers() end
        end })
    end

    s:group_end()
    s:line(sheet_note(INNER, 2, function() return sheet and sheet.said or k.note end))
    s:foot{ { "Sign In", sign_in, true }, { "Cancel", close_sheet } }
    return s
  end

  -- The sheet for the kind chosen, in place of the one up. It is placed by
  -- the tallest kind's height, so the tiles never move.
  function show_sheet()
    local by_key = sheet.view and win.keyed

    if not sheet.tall then
      local kind = sheet.kind

      sheet.kind = "imap"
      sheet.tall = build_sheet().panel.h
      sheet.kind = kind
    end

    if sheet.view then sheet.view:close() end

    sheet.view = win:add(build_sheet(sheet.tall))
    win:focus_on(by_key and sheet.view.kinds or sheet.fields.name)
  end

  -- The sheet taken down.
  function drop_sheet()
    if sheet and sheet.view then sheet.view:close() end
    sheet = nil
  end

  function draw_sheet(s)
    if not sheet then return end

    local v = sheet.view

    v.buttons["Sign In"].disabled = sheet.waiting ~= nil and not tostring(sheet.said):find("server said")
    if v.provider then
      v.provider.disabled = sheet.waiting ~= nil or sheet.flow ~= nil or sheet.exchanging ~= nil
    end

    win:paint_sheet(s)

    -- Where each is, once a change, for a harness to aim at.
    local where = {}

    local function at(name, view, mx, my)
      local x, y = view:in_window()

      where[#where + 1] = ("%s %d,%d"):format(name, x + (mx or view.w // 2), y + (my or view.h // 2))
    end

    for i, kind in ipairs(KINDS) do at(kind.id, v.kinds, v.kinds:middle(i)) end
    if v.provider then at("with" .. kind_of(sheet.kind).provider, v.provider) end
    for i, field in ipairs(sheet_fields()) do at("field" .. i, sheet.fields[field.key]) end
    at("go", v.buttons["Sign In"])
    at("cancel", v.buttons["Cancel"])

    where = table.concat(where, " ")

    if where ~= sheet.said_where then
      sheet.said_where = where
      print("mail: sheet " .. where)
    end
  end

  -- A key while a sheet is up: the kit's, and Escape is Cancel.
  function sheet_key(c)
    if win:key_in(c) then return true end
    if c ~= keys.ESCAPE then return false end

    win:sheet().buttons.Cancel:on_click()
    return true
  end
end
