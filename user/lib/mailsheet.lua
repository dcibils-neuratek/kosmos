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
      note = "Made in your Google account, under Security, App passwords." },
    { id = "icloud", t = "iCloud", icon = "cloud", password = "App password",
      note = "Made at account.apple.com, under Sign-In and Security." },
    { id = "outlook", t = "Outlook", icon = "idcard", provider = "microsoft",
      button = "Sign in with Microsoft\u{2026}", only_provider = true,
      note = "Type your address, then sign in on Microsoft's page." },
    { id = "imap", t = "IMAP", icon = "server", password = "Password",
      note = "The servers are guessed from the address; change them if yours differ." },
    { id = "pop3", t = "POP", icon = "download", password = "Password",
      note = "POP keeps your mail on this computer; the server keeps only what is new." },
  }

  function kind_of(id)
    for _, k in ipairs(KINDS) do if k.id == id then return k end end
    return KINDS[1]
  end

  function open_sheet()
    sheet = { kind = "google", focus = 1, said = nil, waiting = nil,
              name = "", address = "", password = "",
              in_host = "", in_port = "993", smtp_host = "", smtp_port = "587",
              edits = {} }
    print("mail: add account")
  end

  --
  -- **A field of the sheet, to type in** (`pk.textfield`): the caret where
  -- a click puts it, the words chosen by a drag, a double or a triple
  -- click or Control-A, and copied, cut and pasted - none of which the
  -- sheet could do while it typed with a function of Mail's own (Diego, 6
  -- December 2026). The words stay in `sheet[key]`, which signing in
  -- reads; one guessed there - a server from the address - is handed to
  -- the field before it is drawn or typed in.
  --
  function sheet_edit(field)
    local e = sheet.edits[field.key]
    local now = sheet[field.key] or ""

    if not e then
      e = pk.textfield{ text = now }
      sheet.edits[field.key] = e
    elseif e.text ~= now then
      e:set_text(now)
    end

    e.secret = field.secret or false
    return e
  end

  -- The field with the keyboard, or nil.
  function sheet_focused()
    local field = sheet and sheet_fields()[sheet.focus]
    return field and sheet_edit(field), field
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
      list[#list + 1] = { key = "in_port", label = "Port" }
      list[#list + 1] = { key = "smtp_host", label = "Outgoing" }
      list[#list + 1] = { key = "smtp_port", label = "Port" }
    end

    return list
  end

  function guess_servers()
    local domain = sheet.address:match("@([%w%.%-]+)$")
    local kind = INCOMING[sheet.kind]

    if not (domain and kind) then return end

    if sheet.in_host == "" then sheet.in_host = kind.prefix .. domain end
    if sheet.smtp_host == "" then sheet.smtp_host = "smtp." .. domain end
  end

  -- Another kind chosen: what was guessed for the one before, guessed again
  -- for this one - `imap.` becomes `pop.`, 993 becomes 995 - and what was
  -- typed by hand kept.
  function choose_kind(kind)
    local before, after = INCOMING[sheet.kind], INCOMING[kind]

    if before and after then
      local domain = sheet.address:match("@([%w%.%-]+)$")

      if domain and sheet.in_host == before.prefix .. domain then sheet.in_host = "" end
      if sheet.in_port == before.port then sheet.in_port = after.port end
    elseif after then
      sheet.in_port = after.port
    end

    sheet.kind, sheet.focus = kind, 1
    guess_servers()
  end

  function servers_of()
    if sheet.kind == "google" then return GOOGLE.imap, GOOGLE.smtp end
    if sheet.kind == "icloud" then return ICLOUD.imap, ICLOUD.smtp end

    return { host = sheet.in_host, port = tonumber(sheet.in_port) or tonumber(INCOMING[sheet.kind].port) },
           { host = sheet.smtp_host, port = tonumber(sheet.smtp_port) or 587 }
  end

  function sign_in()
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

    if not ok then
      sheet.said = "Could not keep the account: " .. tostring(why)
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

    if not flow then return sheet_says("Could not start the sign-in: " .. tostring(fwhy)) end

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
      sheet_says(("%s gave no refresh token; sign in again"):format(p.name or id))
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
      sheet_says("Could not keep the account: " .. tostring(kwhy))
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

    sheet = nil
  end

  -- What `maild` says of the account being added.
  function sheet_heard()
    if not (sheet and sheet.waiting) then return false end

    for _, a in ipairs(status.accounts or {}) do
      if a.address == sheet.waiting then
        if a.state == "idle" or a.state == "syncing" then
          local address = sheet.waiting

          print("mail: signed in " .. address)
          sheet = nil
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

  sheet_boxes = {}

  -- The sheet's height for the chosen kind: what `draw_sheet` lays out.
  local function sheet_height(k, nfields)
    local h = 52 + 62 + 16

    if k.provider then
      h = h + 36 + (k.only_provider and 16 or (14 + gfx.height() + 14))
    end

    return h + nfields * 38 + 2 + gfx.height() + 16 + 31 + 20
  end

  function draw_sheet(s)
    sheet_boxes = {}

    if not sheet then return end

    -- Over everything, the window seen through it as the page has it: its
    -- text's colour at about a quarter (`fill_round` honours the alpha).
    s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)

    local k = kind_of(sheet.kind)
    local fields = sheet_fields()
    local cw, ch = 560, sheet_height(k, #fields)

    -- The top stays where the tallest kind's would be, so choosing another
    -- kind changes the sheet's height under the tiles and never moves them.
    local tallest = 0

    for _, kind in ipairs(KINDS) do
      local was = sheet.kind

      sheet.kind = kind.id
      tallest = math.max(tallest, sheet_height(kind, #sheet_fields()))
      sheet.kind = was
    end

    local cx, cy = (W - cw) // 2, L.head + math.max(10, (H - L.head - tallest) // 2)
    local inner = cw - 44

    s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
    s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
    s:text(cx + 22, cy + 16, "Add Account", theme.text, nil, "title")

    -- The five kinds, each a tile with its icon over its name; the chosen
    -- one framed in the accent with a soft ring outside it.
    local gap = 8
    local kw = (inner - 4 * gap) // 5

    for i, kind in ipairs(KINDS) do
      local kx, ky = cx + 22 + (i - 1) * (kw + gap), cy + 52
      local on = sheet.kind == kind.id

      if on then
        s:fill_round(kx - 3, ky - 3, kw + 6, 62 + 6, theme.mix(theme.window, theme.accent, 220), theme.radius.card + 3)
      end

      s:fill_round(kx, ky, kw, 62, theme.raised, theme.radius.card)
      s:frame_round(kx, ky, kw, 62, on and theme.accent or theme.line_soft, theme.radius.card)
      pk.icon(s, kind.icon, kx + (kw - 19) // 2, ky + 11, on and theme.accent or theme.text_dim, 19)
      s:text(kx + (kw - gfx.measure(kind.t)) // 2, ky + 36, kind.t, theme.text, nil, "ui")

      sheet_boxes[#sheet_boxes + 1] = { x = kx, y = ky, w = kw, h = 62, kind = kind.id }
    end

    local y = cy + 52 + 62 + 16

    -- The provider's own sign-in, across the sheet, and the way without it.
    if k.provider then
      local busy = sheet.waiting ~= nil or sheet.flow ~= nil or sheet.exchanging ~= nil
      local b = { x = cx + 22, y = y, w = inner, h = 36,
                  action = k.provider == "google" and "withgoogle" or "withmicrosoft" }
      local tw = 16 + 8 + gfx.measure(k.button, "label")
      local tx = b.x + (b.w - tw) // 2

      s:fill_round(b.x, b.y, b.w, b.h, b.pressed and theme.line_soft or theme.raised, theme.radius.control)
      s:frame_round(b.x, b.y, b.w, b.h, theme.line_soft, theme.radius.control)
      -- The provider's mark: a ring in the accent, as the page draws it.
      s:disc(tx + 8, b.y + 18, 8, busy and theme.text_dim or theme.accent)
      s:disc(tx + 8, b.y + 18, 6, theme.raised)
      s:text(tx + 24, b.y + (36 - gfx.height("label")) // 2, k.button,
             busy and theme.text_dim or theme.text, nil, "label")
      sheet_boxes[#sheet_boxes + 1] = b
      y = y + 36

      if k.only_provider then
        y = y + 16
      else
        local words = "or with an app password"
        local ww = gfx.measure(words)
        local my = y + 14 + gfx.height() // 2

        s:fill(cx + 22, my, (inner - ww) // 2 - 10, 1, theme.line_soft)
        s:fill(cx + 22 + (inner + ww) // 2 + 10, my, (inner - ww) // 2 - 10, 1, theme.line_soft)
        s:text(cx + 22 + (inner - ww) // 2, y + 14, words, theme.text_dim, nil, "ui")
        y = y + 14 + gfx.height() + 14
      end
    end

    for i, field in ipairs(fields) do
      local box = { x = cx + 22 + 120, y = y, w = inner - 120, h = 30 }
      local e = sheet_edit(field)

      s:text(cx + 22, y + (30 - gfx.height()) // 2, field.label, theme.text, nil, "ui")
      e.x, e.y, e.w, e.h = box.x, box.y, box.w, box.h
      e:draw(s, sheet.focus == i)

      box.field = i
      sheet_boxes[#sheet_boxes + 1] = box
      y = y + 38
    end

    -- The note, and in its place what signing in says: "Signing in...",
    -- and the server's own words if it refuses.
    s:text(cx + 22, y + 2, ui.fitted(sheet.said or k.note, inner, "ui"), theme.text_dim, nil, "ui")

    local go = { text = "Sign In", go = true }
    local cancel = { text = "Cancel" }

    go.w, cancel.w = pk.button_width(go.text), pk.button_width(cancel.text)
    go.x, go.y = cx + cw - 22 - go.w, cy + ch - 20 - 31
    cancel.x, cancel.y = go.x - 8 - cancel.w, go.y
    go.disabled = sheet.waiting ~= nil and not tostring(sheet.said):find("server said")
    pk.button(s, cancel)
    pk.button(s, go)
    sheet_boxes[#sheet_boxes + 1] = { x = go.x, y = go.y, w = go.w, h = 31, action = "go" }
    sheet_boxes[#sheet_boxes + 1] = { x = cancel.x, y = cancel.y, w = cancel.w, h = 31,
                                      action = "cancel" }

    -- Where each is, once a change, for a harness to aim at.
    local where = {}

    for _, b in ipairs(sheet_boxes) do
      local name = b.kind or b.action or ("field" .. b.field)

      where[#where + 1] = ("%s %d,%d"):format(name, b.x + b.w // 2, b.y + b.h // 2)
    end

    where = table.concat(where, " ")

    if where ~= sheet.said_where then
      sheet.said_where = where
      print("mail: sheet " .. where)
    end
  end

  function sheet_key(k, mods, c)
    local fields = sheet_fields()

    if k == keys.ESCAPE then
      close_sheet()
    elseif k == keys.ENTER or k == 10 then
      if sheet.focus == 2 then guess_servers() end
      sign_in()
    elseif k == 9 then
      if sheet.focus == 2 then guess_servers() end
      sheet.focus = sheet.focus % #fields + 1
    else
      local field = fields[sheet.focus]
      local e = field and sheet_edit(field)

      if not (e and e:key(c)) then return false end

      sheet[field.key] = e.text
    end

    return true
  end

  function press_sheet(x, y, mods)
    for _, b in ipairs(sheet_boxes) do
      if pk.inside(b, x, y) then
        if b.kind then
          choose_kind(b.kind)
        elseif b.field then
          if sheet.focus == 2 and b.field ~= 2 then guess_servers() end
          sheet.focus = b.field

          local e = sheet_focused()

          if e and e:press(x, y, mods) then
            field_held = e
            print(("mail: account field%d caret %d"):format(b.field, e.caret))
          end
        elseif b.action == "go" then
          pk.hold(b, sign_in)
        elseif b.action == "cancel" then
          pk.hold(b, close_sheet)
        elseif b.action == "withgoogle" and not (sheet.waiting or sheet.flow) then
          pk.hold(b, function() sign_in_with("google") end)
        elseif b.action == "withmicrosoft" and not (sheet.waiting or sheet.flow) then
          pk.hold(b, function() sign_in_with("microsoft") end)
        end

        return
      end
    end
  end
end
