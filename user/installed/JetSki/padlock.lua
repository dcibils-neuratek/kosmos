-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What the padlock opens, one of JetSki's files (`jetski.lua`, *JetSki's
-- files*): how the page came, what its certificate says, the connection and
-- the cookies kept, and a sheet with the whole certificate
-- (`docs/padlock.html`).

return function(J)
  local ui, theme = J.ui, J.theme
  local clock = use("/Kosmos/Libraries/clock.lua")

  local ROW, LABEL_W = 22, 178
  local LOCK = { sheet = nil }
  local panel = ui.view{ w = 480, h = 10, hidden = true }

  LOCK.panel = panel

  local function when(epoch)
    if not epoch or epoch <= 0 then return "not said" end
    local t = clock.at(epoch, 0)
    return ("%d %s %d"):format(t.day, clock.FULL_MONTHS[t.month], t.year)
  end

  -- The panel's heading, its line under it, and its rows.
  local function words()
    local kind = J.how_came()
    local host = J.host_of(J.page.address or "")
    local c = J.page.came or {}
    local refusal = J.refusal()
    local head, under

    if kind == "secure" then
      head = ("The connection to %s is secure"):format(host)
      under = "The connection encrypts what you send and receive"
    elseif c.came == "anyway" then
      head = ("The connection to %s is not secure"):format(host)
      under = "You opened it anyway: its certificate failed the check, so this may not be " .. host
    elseif c.came == "mixed" then
      head = ("The connection to %s is not secure"):format(host)
      under = "Part of this page came over plain HTTP, so someone could have changed it"
    elseif kind == "plain" then
      head = ("The connection to %s is not encrypted"):format(host)
      under = "Others on the way can read and change what you send"
    elseif kind == "drive" then
      head, under = "File on this computer", ""
    elseif refusal then
      head, under = ("JetSki did not open %s"):format(J.host_of(refusal.address)), refusal.why
    else
      head, under = "JetSki page", ""
    end

    local rows = {}

    if c.chain and c.chain > 0 then
      rows[1] = { "Certificate for", c.names ~= "" and c.names or c.subject }
      rows[2] = { "Issued by", c.issuer ~= "" and c.issuer or "not said" }
      rows[3] = { "Valid until", when(c.valid_until) }
      rows[4] = { "Connection", c.connection ~= "" and c.connection:gsub("^TLSv", "TLS ") or "Kept from an earlier visit" }
    end

    if not refusal and (c.came == "plain" or c.chain and c.chain > 0) then
      local n = J.web.cookies()

      rows[#rows + 1] = { "Cookies kept from this site", n and tostring(n) or "\u{2026}" }
    end

    return head, under, rows
  end

  local certificate = ui.button{ text = "Show the whole certificate\u{2026}",
                                 on_click = function() LOCK.show_certificate() end }
  local settings = ui.button{ text = "Settings\u{2026}", on_click = function()
    LOCK.close()
    J.open_settings()
  end }

  for _, b in ipairs{ certificate, settings } do
    b:fit()
    panel:add(b)
  end

  -- The panel is as tall as its rows, with its buttons at the foot.
  local function lay(rows)
    local y = 64 + #rows * ROW + (#rows > 0 and 8 or 0)

    certificate.hidden = not (J.page.came and (J.page.came.chain or 0) > 0)
    certificate.x, certificate.y = 14, y + 8
    settings.x, settings.y = panel.w - 14 - settings.w, y + 8
    panel.h = y + 8 + settings.h + 12
    return y
  end

  function panel:draw(g)
    local head, under, rows = words()
    local kind = J.how_came()
    local foot = lay(rows)

    g:fill_round(0, 0, self.w, self.h, theme.line, theme.radius.window)
    g:fill_round(1, 1, self.w - 2, self.h - 2, theme.window, theme.radius.window - 1)
    if kind then g:line_icon(14, 16, kind, J.came_ink(kind)) end
    g:text(38, 14, ui.fitted(head, self.w - 52, "ui"), theme.text, nil, "ui")
    g:text(38, 36, ui.fitted(under, self.w - 52), theme.text_dim)

    if #rows > 0 then g:fill(1, 58, self.w - 2, 1, theme.line_soft) end

    for i, r in ipairs(rows) do
      local y = 66 + (i - 1) * ROW

      g:text(14, y, r[1], theme.text_dim)
      g:text(14 + LABEL_W, y, ui.fitted(r[2], self.w - LABEL_W - 28), theme.text)
    end

    g:fill(1, foot, self.w - 2, 1, theme.line_soft)

    -- Said for `x86-padlock`: what the rows say, and where the buttons are.
    local said = {}

    for _, r in ipairs(rows) do said[#said + 1] = r[1] .. ": " .. r[2] end
    said = table.concat(said, "; ")

    if said ~= self.said then
      self.said = said
      print("jetski: the padlock's rows: " .. said)

      for _, b in ipairs{ certificate, settings } do
        if not b.hidden then
          local x, y = b:in_window()

          print(("jetski: the padlock's button %s at %d,%d"):format(b.text, x + b.w // 2, y + b.h // 2))
        end
      end
    end
  end

  function panel:mouse() return true end

  function LOCK.close()
    if panel.hidden then return false end
    panel.hidden = true
    return true
  end

  function LOCK.open()
    J.web.ask_cookies()

    local head, under, rows = words()

    lay(rows)
    panel.said = nil
    panel.x, panel.y = J.field.x, J.HEAD + 2
    panel.hidden = false
    print(("jetski: the padlock pressed: %s, %s"):format(head, under))
  end

  local function close_sheet()
    if LOCK.sheet then LOCK.sheet:close() end
    LOCK.sheet = nil
    print("jetski: the certificate closed")
    J.win:focus_on(J.view)
    J.web.focus(true)
    J.frame()
  end

  -- A SHA-256 as it is read out: pairs, 16 to a line.
  local function fingerprint(hex)
    local pairs_of = hex:upper():gsub("..", "%0 "):gsub(" $", "")

    return pairs_of:sub(1, 47), pairs_of:sub(49)
  end

  --
  -- Every certificate the server sent, its own first: to whom, by whom, its
  -- dates and its fingerprint.
  --
  function LOCK.show_certificate()
    local s = ui.sheet{ title = "Certificate", sub = J.host_of(J.page.address or ""), w = 480 }
    local chain = {}

    for i = 1, J.page.came.chain do chain[i] = J.web.certificate(i) end

    s:top(62)

    for i, c in ipairs(chain) do
      local one, two = fingerprint(c.sha256)
      local rows = { { "Issued by", c.issuer }, { "Valid", when(c.valid_from) .. " to " .. when(c.valid_until) },
                     { "SHA-256", one }, { "", two } }
      local card = ui.view{ x = 0, y = 0, w = 480 - 36, h = 34 + #rows * 20 + 10 }

      function card:draw(g)
        g:fill_round(0, 0, self.w, self.h, "line_soft", theme.radius.control)
        g:fill_round(1, 1, self.w - 2, self.h - 2, "raised", theme.radius.control - 1)
        g:text(12, 10, ui.fitted(c.subject ~= "" and c.subject or "No name", self.w - 24, "label"),
               "text", nil, "label")

        for n, r in ipairs(rows) do
          g:text(12, 14 + n * 20, r[1], "text_dim")
          g:text(92, 14 + n * 20, ui.fitted(r[2], self.w - 104), "text")
        end
      end

      s:line(card)
      print(("jetski: certificate %d of %d: %s, by %s, %s"):format(i, #chain, c.subject, c.issuer, c.sha256))
    end

    s:foot{ { "Done", close_sheet, true } }
    LOCK.close()
    LOCK.sheet = s
    J.win:add(s)

    -- The keys are the sheet's while it is open.
    J.web.focus(false)
    for _, v in ipairs(s.panel.children) do
      if v.on_click then J.win:focus_on(v) end
    end

    J.frame()
  end

  function LOCK.key(c)
    if not LOCK.sheet then return false end
    if c == 27 or c == 13 or c == 10 then close_sheet() end
    return true
  end

  return LOCK
end
