-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **The composer**: a message written, in a window of its own, and handed
-- to `maild` to send (`docs/mail.md` M6, drawn in `docs/mail.html`).
--
--   local compose = use("/Kosmos/Libraries/mailcompose.lua")
--   local c = compose.open{ account = { address =, name = }, to = { ... },
--                           cc =, subject =, body =, in_reply_to =,
--                           references =, title = "Reply", replaces = }
--   c = compose.reopen(id)                        a draft kept in `Drafts here`
--   local spec = compose.answer(path, "reply" | "replyall" | "forward", own)
--   c:tend()                                      its events, its frame;
--                                                 false once it has closed
--
-- Ctrl+Return sends; closing it - its light, or Super+Q - keeps it as a draft.
-- Files are added with the paperclip (the Open window) or by dropping them
-- from Tracker, each a chip with its size that a press on its x takes off;
-- Forward carries the message's own.
--
-- To, Cc and Bcc, each a row of addresses become chips as they are typed
-- and completed from the mail kept (`addresses.lua`); the subject; and the
-- body - Text Editor's page, `docview`, wrapped, with its caret, selection
-- and undo - sent as plain text in UTF-8 (`docs/mail.md`: writing with style
-- waits for Write's typing to be a kit).
--
-- **A library and not Mail's own**: whatever wants a message written - a
-- file sent from Tracker, a page from the browser - opens this, and `maild`
-- sends it, so there is one composer in the system. It runs inside the
-- process that opens it: Mail polls it beside its own window, as Cafesa3D
-- polls its Render window.
--
-- **Kept as it is written**: what is typed is in `Drafts here` within two
-- seconds of the last key, so nothing written is lost to a crash; closed,
-- the draft's copy goes to the account's Drafts on the server, by `maild`.
-- **Sent by `maild`**: the message is written into the Outbox and `maild`
-- asked, so it is sent when this window has gone, and the window closes the
-- moment Send is pressed.

local compose = {}

local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local files = use("/Kosmos/Libraries/files.lua")
local markup = use("/Kosmos/Libraries/markup.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local docview = use("/Kosmos/Libraries/docview.lua")
local richview = use("/Kosmos/Libraries/richview.lua")
local richtext = use("/Kosmos/Libraries/richtext.lua")
local richhtml = use("/Kosmos/Libraries/richhtml.lua")
local mailtext = use("/Kosmos/Libraries/mailtext.lua")
local addresses = use("/Kosmos/Libraries/addresses.lua")
local people = use("/Kosmos/Libraries/people.lua")
local panel = use("/Kosmos/Libraries/panel.lua")
local mailkit = use("/Kosmos/Kits/mail")
local mailout = use("/Kosmos/Libraries/mailout.lua")
local sigs = use("/Kosmos/Libraries/mailsigs.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local spelling = use("/Kosmos/Libraries/spelling.lua")
local pictures = use("/Kosmos/Libraries/pictures.lua")

local theme = ui.theme
local L = ui.layout

local HOME = "/Home/Mail"
local OUTBOX = HOME .. "/Outbox"
local DRAFTS = HOME .. "/Drafts here"

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

-- The drawing's numbers: a label column of 70, rows ruled beneath, chips
-- as pills.
local EDGE, LABEL_W, ROW_H, CHIP_H = 18, 70, 38, 24
local SUGGEST_W, SUGGEST_ROW = 300, 44
local QUIET_SECONDS = 2

-- **Files a message carries** (M7): 25 MB in all, which is Gmail's limit
-- and most servers'. A file is read into a region when the message is
-- built, never into a Lua string. Attaching starts in Documents.
local FILES_MOST = 25 * 1024 * 1024
local FILE_H = 34
local ATTACH_FROM = "/Home/Documents"

-- Styled's tools, as the drawing has them: what each does, its icon, and its
-- name for a script.
local TOOLS = { { "bold", "bold", "Bold" }, { "italic", "italic", "Italic" },
                { "underline", "underline", "Underline" }, { "list", "bullets", "Bulleted List" },
                { "link", "link", "Link" }, { "quote", "quote", "Quote" },
                { "picture", "pictures", "Picture" } }
local MODES_W, TOOLS_H = 176, 36

local ARROW_W = 24               -- Send's arrow, the right end of the button
local FIELDS = { "to", "cc", "bcc", "subject" }
local LABELS = { to = "To", cc = "Cc", bcc = "Bcc", subject = "Subject" }

local C = {}
C.__index = C

-- **The accounts a message can be written from** (M8), as the application
-- that opens composers last said: with more than one, a composer has a From
-- row whose press chooses among them.
local from_accounts = {}

function compose.set_accounts(list)
  from_accounts = list or {}
end

--------------------------------------------------------------------------
-- Addresses, as typed and as kept.
--------------------------------------------------------------------------

-- "Lena Moreau <lena@example.com>", '"Moreau, Lena" <lena@...>' or a bare
-- address; nil when it is none of them.
local function address_of(text)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")

  local name, addr = text:match("^(.-)%s*<([^<>%s]+)>$")

  if not addr then addr, name = text, "" end

  name = name:gsub('^"(.*)"$', "%1")

  if not addr:match("^[^%s@<>,;]+@[^%s@<>,;]+%.[^%s@<>,;]+$") then return nil end

  return { name = name, address = addr }
end

local function written(who)
  return who.name ~= "" and ("%s <%s>"):format(who.name, who.address) or who.address
end

-- A message's own name (`mailout.lua`, which the Outbox's writing is).
local random_id = mailout.new_id

--------------------------------------------------------------------------
-- Making a composer.
--------------------------------------------------------------------------

local function plain_list(list)
  local out = {}

  for _, who in ipairs(list or {}) do
    local a = type(who) == "table" and who.address
              and { name = who.name or "", address = who.address, members = who.members }
              or address_of(who)

    if a then out[#out + 1] = a end
  end

  return out
end

-- The people of a group who have an address, at their first one.
local function members_of(group)
  local out = {}

  for _, p in ipairs(people.in_group(compose.people, group)) do
    if p.email[1] then out[#out + 1] = { name = p.name, address = p.email[1].address } end
  end

  return out
end

-- "ana@example.org · home".
local function dotted_label(address, label)
  return (label or "") ~= "" and address .. " \u{00b7} " .. label or address
end

-- The styles a message is written in, in the look's own colours.
--
-- `spec` = { account = { address, name }, to, cc, bcc (lists of addresses
-- or text), subject, body, in_reply_to, references, title, id, replaces =
-- { mailbox, uid } - a draft from the server this one takes the place of }.
--
function compose.open(spec)
  local sw, sh = ui.screen()

  local W, H = math.min(680, sw - 40), math.min(560, sh - 80)
  local c = setmetatable({
    account = spec.account, id = spec.id or random_id(),
    title = spec.title or "New Message",
    rows = { to = { chips = plain_list(spec.to), text = "" },
             cc = { chips = plain_list(spec.cc), text = "" },
             bcc = { chips = plain_list(spec.bcc), text = "" },
             subject = { text = spec.subject or "" } },
    in_reply_to = spec.in_reply_to, references = spec.references, replaces = spec.replaces,
    reopened = spec.reopened,
    styled = spec.styled,
    focus = #plain_list(spec.to) == 0 and "to" or "body",
    W = W, H = H, decode = keys.decoder(), dirty = true, changed = false,
    choice = 1, suggestions = {}, said = nil, files = {},
    -- The pictures in a styled body, by the name the body has for each:
    -- { path, name, size }, and `surface` once it has been drawn.
    pictures = type(spec.pictures) == "table" and spec.pictures or {},
  }, C)

  for _, path in ipairs(spec.attachments or {}) do c:add_file(path, true) end

  --
  -- **The signature** (D4c): a new message, a reply or a forward starts
  -- with the account's chosen one at the foot of what is written; a draft
  -- opened again has the one it was left with, and keeps it as written.
  --
  local body = spec.body or ""

  if c.styled == nil then c.styled = not spec.reopened and not spec.replaces and prefs.read("mail").styled == true end

  c.signatures = sigs.read(c.account and c.account.address)

  if spec.reopened or spec.replaces then
    c.sig_name, c.sig_text, c.sig_rich = spec.signature, spec.signature_text, spec.signature_rich
  else
    local chosen = c.signatures.chosen and sigs.named(c.signatures, c.signatures.chosen)

    if chosen then
      c.sig_name, c.sig_text, c.sig_rich = chosen.name, chosen.text, chosen.rich
      body = sigs.swap(body, nil, chosen.text) or body
    end
  end

  c.win = ui.window{ title = c.title, w = W, h = H, direct = true, header = true, resizable = true, sharp = true,
                     x = spec.x, y = spec.y, centre = spec.x == nil, drops = true }

  if not c.win or not c.win:surface() then
    print("mail: no window to write in")
    return nil
  end

  -- The composer answers the four edits itself (its `page`, below).
  c.win.takes_edits = { copy = true, cut = true, paste = true, selectall = true }

  c.speller = prefs.read("mail").check_spelling ~= false and spelling.either() or nil
  c.modes = { items = { { text = "Plain Text" }, { text = "Styled" } }, w = MODES_W }
  c.tools = {}
  for i, t in ipairs(TOOLS) do c.tools[i] = { what = t[1], icon = t[2] } end
  c:make_page(body, spec.rich)
  c:gather_book()
  c.send_b = { text = "Send", go = true }
  c.later_b = {}                  -- Send's arrow: Send Later (D4b)
  c.attach_b = { icon = "attachment" }
  c.focused_at = sys.ticks()

  -- Its rows and Send, published by name (`win:publish_controls`, A1b).
  c.win:publish_controls(function() return c:published() end)

  print(("mail: composer %s open, %s"):format(c.id, c.title))
  c:save()
  return c
end

--
-- What the message is written in: `docview` for plain text, `richview` for
-- styled. `rich` is a styled body kept in a draft; without it the text's own
-- paragraphs are the body.
--
function C:make_page(text, rich)
  if self.page and self.page.close then self.page:close() end

  if self.styled then
    local styles, by_name = mailtext.look(theme)
    local body = mailtext.body(rich, by_name)

    if not body then
      body = mailtext.paragraphs(text, by_name, true)
      if self.sig_rich then body = mailtext.swap(body, self.sig_text, self.sig_rich, by_name) or body end
    end

    self.page = richview.new(ui, { body = body, styles = styles, by_name = by_name, speller = self.speller,
                                   spell_skip = function(n, all) return self:not_mine_styled(n, all) end,
                                   ground = theme.window, inset_x = EDGE,
                                   pictures = function(name) return self:picture_surface(name) end,
                                   on_change = function() self:edited() end })
  else
    self.page = docview.new(ui, { speller = self.speller,
                                  spell_skip = function(n, lines) return self:not_mine(n, lines) end,
                                  x = 0, y = 0, w = self.W, h = self.H, text = text, wrap = true,
                                  takes_tab = false,   -- Tab moves between the fields
                                  column = 400, ground = theme.window,
                                  on_change = function() self:edited() end })
  end
end

-- What is written, as plain text.
function C:text()
  if self.styled then return mailtext.text(self.page:body(), self.page.by_name) end
  return self.page:content()
end

-- `text` in place of what is written.
function C:set_text(text)
  if self.styled then
    self.page:set(mailtext.paragraphs(text, self.page.by_name, true))
  else
    self.page:set(text)
  end
end

--
-- Plain Text or Styled, for this message. Styled text made plain loses its
-- styles, and they are kept here until the text changes, so changing back
-- puts them back.
--
function C:set_styled(on)
  if on == self.styled then return end

  local text = self:text()

  -- Plain text has nowhere for a picture, so each goes as a file until the
  -- styles come back.
  if not on then
    self.styles_kept = { text = text, body = self.page:body(), files = {} }

    for _, p in ipairs(self:shown_pictures()) do
      if self:add_file(p.path, true) then self.styles_kept.files[p.path] = true end
    end
  end

  local kept = on and self.styles_kept
  local same = kept and kept.text == text

  if same then
    for i = #self.files, 1, -1 do
      if kept.files[self.files[i].path] then table.remove(self.files, i) end
    end
  end

  self.styled = on
  self:make_page(text, same and kept.body or nil)
  self.focus = "body"
  self:edited()
  print(("mail: composer %s is %s"):format(self.id, on and "styled" or "plain"))
end

-- One of Styled's tools, on the words chosen or on what is typed next.
function C:tool(what)
  self.focus = "body"

  if what == "link" then
    self:open_link()
    return
  elseif what == "picture" then
    self:choose_file("Add a Picture", function(path) self:add_picture(path) end)
    return
  end

  self.page:toggle(what)
  self.dirty = true
  print(("mail: composer %s %s %s"):format(self.id, what, self.page:look()[what] and "on" or "off"))
end

--
-- **The address book, gathered where waiting costs nothing**
-- (`docs/mailrework.md` R2): `addresses.gather` reads every message's
-- attributes, which for a mailbox of 10,000 is seconds, and done here it
-- held the composer's first frame - and Mail's window, whose loop this is -
-- until it was over. So it is asked of the worker of the window
-- `compose.asker` names, Mail's own (`win:ask`), and the composer opens
-- at once with the book the last composer was given, or none; the new one
-- replaces it when it comes, and what is being typed is completed again.
-- With no window to ask, it is gathered here, as before.
--
compose.asker = nil
compose.people = {}          -- the contacts, given by Mail once they are read
local last_books = {}       -- account's address -> the newest book gathered for it

local GATHER = [[
local own = ...
return use("/Kosmos/Libraries/addresses.lua").gather(own).list
]]

function C:gather_book()
  local own = { self.account and self.account.address }
  local w = compose.asker

  if not (w and w.ask and not w.closed) then
    self.book = addresses.gather(own)
    return
  end

  local key = tostring(own[1] or "")

  self.book = last_books[key] or { by = {}, list = {} }

  w:ask(GATHER, own, function(list, why)
    if not list then
      print(("mail: composer %s: the addresses were not gathered: %s"):format(self.id, tostring(why)))
      return
    end

    -- Kept by the account, since `gather` leaves out the account's own
    -- address and another account's composer would complete it.
    last_books[key] = addresses.book(list)

    if self.closed then return end

    self.book = last_books[key]
    if self.rows[self.focus] and self.rows[self.focus].chips then self:suggest() end
    self.dirty = true
    print(("mail: composer %s has %d addresses"):format(self.id, #list))
  end, "addresses")
end

--
-- **The composer, by name** (`docs/automations.md` A1b): `field/To`, `Cc`
-- and `Bcc` - every address written as one line, made chips as typing them
-- would - `field/Subject`, `field/Message`, and `button/Send`. What is
-- written is kept as typing keeps it (`edited`). A Send that cannot go - no
-- address, one that is not - refuses with the sentence the window shows,
-- rather than looking pressed.
--
function C:published()
  local out = {}

  for _, name in ipairs({ "to", "cc", "bcc" }) do
    local row = self.rows[name]

    out[#out + 1] = {
      kind = "field", label = name:sub(1, 1):upper() .. name:sub(2),
      read = function()
        local all = {}

        for _, a in ipairs(row.chips) do all[#all + 1] = a.address end
        if row.text ~= "" then all[#all + 1] = row.text end
        return table.concat(all, ", ")
      end,
      write = function(text)
        row.chips, row.text = {}, tostring(text or "")
        self:settle(name)
        self:edited()
      end,
    }
  end

  out[#out + 1] = { kind = "field", label = "Subject",
                    read = function() return self.rows.subject.text end,
                    write = function(text)
                      self.rows.subject.text = tostring(text or "")
                      self:edited()
                    end }
  out[#out + 1] = { kind = "field", label = "Message",
                    read = function() return self:text() end,
                    write = function(text)
                      self:set_text(tostring(text or ""))
                      self:edited()
                    end }
  for i, label in ipairs({ "Plain Text", "Styled" }) do
    out[#out + 1] = { kind = "button", label = label, press = function() self:set_styled(i == 2) end }
  end

  for _, t in ipairs(self.styled and TOOLS or {}) do
    if t[1] ~= "link" then
      out[#out + 1] = { kind = "button", label = t[3], press = function() self:tool(t[1]) end }
    end
  end

  out[#out + 1] = { kind = "button", label = "Send",
                    press = function()
                      if not self:send() then error(self.said or "not sent", 0) end
                    end }
  return out
end

-- A draft kept here, opened again where it was left.
function compose.reopen(id, place)
  local d = fs.read(DRAFTS .. "/" .. tostring(id) .. ".draft")

  if type(d) ~= "table" then return nil end

  d.id, d.reopened = id, true
  if place then d.x, d.y = place.x, place.y end
  return compose.open(d)
end

--------------------------------------------------------------------------
-- Reply, Reply All, Forward: a composer's beginning from a message.
--------------------------------------------------------------------------

local function plain_text_of(m)
  local plain, html

  for _, p in ipairs(m:parts()) do
    if not p.multipart and p.disposition ~= "attachment" and p.name == "" then
      if p.type == "text/plain" and not plain then plain = p end
      if p.type == "text/html" and not html then html = p end
    end
  end

  local p = plain or html

  if not p then return "" end

  local r = regions.make(math.max(p.bound, 1))

  if not r then return "" end

  local n = m:part_into(p.id, r.at, r.size) or 0
  local text = n > 0 and sys.region_read(r.cap, 0, n) or ""

  regions.free(r)

  if p == html then
    text = markup.text(text)
  end

  return (text:gsub("\r\n", "\n"):gsub("%s+$", ""))
end

local function prefixed(subject, word)
  subject = tostring(subject or "")

  if subject:lower():match("^" .. word:lower() .. ":") then return subject end

  return word .. ": " .. subject
end

local function bracketed(id)
  id = tostring(id or ""):match("^%s*<?([^<>%s]+)>?%s*$")
  return id
end

-- The files message `m` carries, each written into the folder of the draft
-- `id`, which goes when the draft does. The paths they were written to.
local function files_of(m, id)
  local folder, out = DRAFTS .. "/" .. id .. "-files", {}

  for _, p in ipairs(m:parts()) do
    if not p.multipart and (p.disposition == "attachment" or p.name ~= "") then
      local r = regions.make(math.max(p.bound, 1))

      if r then
        files.make_folder(folder)

        local name = files.free_name(folder, ((p.name ~= "" and p.name or "attachment"):gsub("[/\\]", "-")))
        local n = m:part_into(p.id, r.at, r.size) or 0

        if name and regions.write_file(folder .. "/" .. name, r, n) then out[#out + 1] = folder .. "/" .. name end

        regions.free(r)
      end
    end
  end

  return out
end

--
-- **A reply's beginning**: whom it goes to - the sender, or Reply-To when
-- the message has one; with Reply All, everyone else it went to but this
-- person - the subject with its Re:, the message quoted beneath a line
-- saying who wrote it and when, and the headers that keep a conversation
-- together (In-Reply-To and References, RFC 5322 3.6.4). Forward has the
-- message beneath its own header and goes to nobody yet.
--
function compose.answer(path, kind, own)
  local r, size = regions.read_whole(path)

  if not r then return nil end

  local m = mailkit.parse(r.at, size)

  if not m then
    regions.free(r)
    return nil
  end

  local mine = {}

  for _, a in ipairs(own or {}) do mine[tostring(a):lower()] = true end

  local from = m:addresses("from")[1] or { name = "", address = "" }
  local reply_to = m:addresses("reply-to")
  local subject = m:header("subject") or ""
  local id = bracketed(m:header("message-id"))
  local refs = m:header("references") or ""
  local when = m:date()
  local text = plain_text_of(m)
  local spec = { references = nil }

  local who = from.name ~= "" and from.name or from.address
  local day = when and clock.at(when) or nil
  local on = day and ("On %d %s %d, %s wrote:"):format(day.day,
               ({ "January", "February", "March", "April", "May", "June", "July", "August",
                  "September", "October", "November", "December" })[day.month], day.year, who)
             or (who .. " wrote:")

  if kind == "forward" then
    local to = {}

    spec.id = random_id()
    spec.attachments = files_of(m, spec.id)

    for _, a in ipairs(m:addresses("to")) do to[#to + 1] = written(a) end

    spec.title = "Forward"
    spec.subject = prefixed(subject, "Fwd")
    spec.body = "\n\n---------- Forwarded message ----------\n"
                .. "From: " .. written(from) .. "\n"
                .. (m:header("date") and ("Date: " .. m:header("date") .. "\n") or "")
                .. "Subject: " .. subject .. "\n"
                .. (#to > 0 and ("To: " .. table.concat(to, ", ") .. "\n") or "")
                .. "\n" .. text .. "\n"
  else
    local to, cc, seen = {}, {}, {}
    local function take(list, a)
      local k = a.address:lower()

      if not seen[k] and not mine[k] then
        seen[k] = true
        list[#list + 1] = a
      end
    end

    for _, a in ipairs(#reply_to > 0 and reply_to or { from }) do take(to, a) end

    if kind == "replyall" then
      for _, a in ipairs(m:addresses("to")) do take(to, a) end
      for _, a in ipairs(m:addresses("cc")) do take(cc, a) end
    end

    spec.title = kind == "replyall" and "Reply All" or "Reply"
    spec.to, spec.cc = to, cc
    spec.subject = prefixed(subject, "Re")
    spec.in_reply_to = id
    spec.references = id and ((refs ~= "" and (refs .. " ") or "") .. "<" .. id .. ">") or (refs ~= "" and refs or nil)
    local quoted = {}

    for line in (text .. "\n"):gmatch("(.-)\n") do
      quoted[#quoted + 1] = line == "" and ">" or ("> " .. line)
    end

    spec.body = "\n\n" .. on .. "\n" .. table.concat(quoted, "\n") .. "\n"
  end

  regions.free(r)
  return spec
end

--
-- **A draft from the Drafts mailbox, written on**: the one this machine
-- keeps when it is one of its own - its id is the Message-ID's first half -
-- or, from another computer, its fields and text read from the message,
-- the server's copy to be taken away when this one is sent or kept.
--
function compose.continue(path, mailbox, uid, account, place)
  local r, size = regions.read_whole(path)

  if not r then return nil end

  local m = mailkit.parse(r.at, size)
  local id = m and tostring(m:header("message-id") or ""):match("^%s*<?([%w%-]+)@") or nil
  local spec

  if id and fs.getattr(DRAFTS .. "/" .. id .. ".draft") then
    regions.free(r)
    return compose.reopen(id, place)
  end

  if m then
    spec = { account = account, to = m:addresses("to"), cc = m:addresses("cc"),
             subject = m:header("subject") or "", body = plain_text_of(m),
             in_reply_to = bracketed(m:header("in-reply-to")), references = m:header("references"),
             replaces = { mailbox = mailbox, uid = uid }, title = "Draft", id = random_id() }
    spec.attachments = files_of(m, spec.id)
    if place then spec.x, spec.y = place.x, place.y end
  end

  regions.free(r)
  return spec and compose.open(spec) or nil
end

--------------------------------------------------------------------------
-- Keeping it: the draft, and the message.
--------------------------------------------------------------------------

-- The text typed into a row and not yet a chip, made chips; what is not an
-- address is left as text, and its row named.
function C:settle(name)
  local row = self.rows[name]

  if not row.chips or row.text:match("^%s*$") then return true end

  local left = {}

  for piece in (row.text .. ","):gmatch("([^,;]*)[,;]") do
    if not piece:match("^%s*$") then
      local a = address_of(piece)

      if not a then
        local name = piece:gsub("^%s+", ""):gsub("%s+$", "")
        local members = members_of(name)

        if #members > 0 then a = { name = name, address = name, members = members } end
      end

      if a then row.chips[#row.chips + 1] = a else left[#left + 1] = piece end
    end
  end

  row.text = table.concat(left, ", "):gsub("^%s+", "")
  return #left == 0
end

function C:state()
  local out = { account = self.account, title = self.title, subject = self.rows.subject.text,
                body = self:text(), styled = self.styled, rich = self.styled and self.page:body() or nil,
                in_reply_to = self.in_reply_to,
                references = self.references, replaces = self.replaces, attachments = {}, pictures = {},
                signature = self.sig_name, signature_text = self.sig_text,
                signature_rich = self.sig_rich }

  for i, f in ipairs(self.files) do out.attachments[i] = f.path end
  for _, p in ipairs(self:shown_pictures()) do
    out.pictures[p.shown] = { path = p.path, name = p.name, size = p.size }
  end

  for _, name in ipairs({ "to", "cc", "bcc" }) do
    local list = {}

    for _, a in ipairs(self.rows[name].chips) do list[#list + 1] = a end
    if self.rows[name].text ~= "" then list[#list + 1] = self.rows[name].text end
    out[name] = list
  end

  return out
end

function C:empty()
  local s = self:state()

  -- Nothing but its signature is nothing written.
  local body = self.sig_text and sigs.swap(s.body, self.sig_text, nil) or s.body

  return #s.to == 0 and #s.cc == 0 and #s.bcc == 0 and s.subject == ""
         and body:match("^%s*$") ~= nil and #self.files == 0 and #self:shown_pictures() == 0
end

-- Files copied in Tracker, attached. Returns false when the clipboard holds
-- none.
function C:paste_files()
  local text = wmproto.paste_into("files")

  if not text or text == "" then return false end

  for path in text:gmatch("[^\n]+") do self:take_file(path) end

  return true
end

local KEEP_PNG = [[
local a = ...
local ok, why = use("/Kosmos/Libraries/regions.lua").write_string(a.path, a.bytes)
if not ok then return nil, why end
return a.path
]]

-- A copied picture, put in the text when it is styled and attached when it
-- is not, as a PNG that Mail's worker keeps in the draft's own folder. Returns false when the clipboard holds none, or has text too.
function C:paste_picture()
  local w = compose.asker
  local got = w and w.ask and wmproto.only_picture() and wmproto.paste_into("picture")

  if not got then return false end

  local png, why = wmproto.picture_png(got)

  if not png then
    self.said = "The picture could not be attached: " .. why
    return true
  end

  self.pasted = (self.pasted or 0) + 1

  local folder = DRAFTS .. "/" .. self.id .. "-files"

  files.make_folder(folder)

  local name = files.free_name(folder, "Pasted Picture" .. (self.pasted > 1 and " " .. self.pasted or "") .. ".png")

  w:ask(KEEP_PNG, { path = folder .. "/" .. name, bytes = png }, function(path, unkept)
    if self.closed then return end
    if path then self:take_file(path)
    else self.said = "The picture could not be attached: " .. tostring(unkept) end
    self.dirty = true
  end, "paste")

  return true
end

--------------------------------------------------------------------------
-- Pictures in the text (`docs/mail.md` N2).
--------------------------------------------------------------------------

-- What a mail program anywhere can show. Any other picture is attached.
local SHOWN = { png = true, jpg = true, jpeg = true, gif = true }

-- A picture's surface, no larger than the window shows it. False when it
-- would not load, and its place is drawn grey.
function C:picture_surface(name)
  local p = self.pictures[name]

  if not p then return nil end

  if p.surface == nil then
    local whole, why = pictures.from(p.path)

    if whole then
      local w, h = whole:size()
      local scale = math.min(1, 1200 / math.max(w, h))

      p.w, p.h, p.surface = w, h, whole

      if scale < 1 then
        local sw, sh = math.max(1, w * scale // 1 | 0), math.max(1, h * scale // 1 | 0)
        local small = gfx.surface{ w = sw, h = sh }

        if small then
          small:stretch(whole, 0, 0, w, h, 0, 0, sw, sh, 255, true)
          whole:free()
          p.surface = small
        end
      end
    else
      p.surface = false
      print(("mail: composer %s cannot show %s: %s"):format(self.id, p.name, tostring(why)))
    end
  end

  return p.surface or nil
end

-- The pictures in the body, each once, `shown` its name there.
function C:shown_pictures()
  local out, seen = {}, {}

  for _, name in ipairs(self.styled and self.page:shown() or {}) do
    local p = self.pictures[name]

    if p and not seen[name] then
      seen[name], p.shown = true, name
      out[#out + 1] = p
    end
  end

  return out
end

-- What the message carries already, in bytes.
function C:carried()
  local total = 0

  for _, f in ipairs(self.files) do total = total + f.size end
  for _, p in ipairs(self:shown_pictures()) do total = total + p.size end

  return total
end

-- The picture at `path` put in the text at the caret. False, and `said`
-- why, when it cannot be.
function C:add_picture(path)
  local kind = tostring(path):lower():match("%.(%a+)$")
  local at = fs.getattr(path)
  local file = path:match("[^/]+$") or path

  if not (at and kind and SHOWN[kind]) then
    self.said = file .. " is not a PNG, a JPEG or a GIF"
    return false
  end

  if self:carried() + (at.size or 0) > FILES_MOST then
    self.said = ("%s would make it more than 25 MB"):format(file)
    return false
  end

  local n = 1

  while self.pictures[("pictures/%d.%s"):format(n, kind)] do n = n + 1 end

  local name = ("pictures/%d.%s"):format(n, kind)

  self.pictures[name] = { path = path, name = file, size = at.size or 0 }

  if not self:picture_surface(name) then
    self.pictures[name] = nil
    self.said = file .. " could not be read as a picture"
    return false
  end

  self.focus = "body"
  self.page:picture(name, self.pictures[name].w, self.pictures[name].h)
  print(("mail: composer %s shows %s, %dx%d, %d bytes"):format(self.id, file, self.pictures[name].w,
        self.pictures[name].h, at.size or 0))
  return true
end

-- A file dropped or pasted: a picture into styled text, anything else a
-- file beside it.
function C:take_file(path)
  local kind = tostring(path):lower():match("%.(%a+)$")

  if self.styled and kind and SHOWN[kind] then return self:add_picture(path) end
  return self:add_file(path)
end

-- A file added: a whole path, a file and not a folder, within what a
-- message may carry. `quiet` when it comes with a draft or a Forward.
function C:add_file(path, quiet)
  local at = fs.getattr(path)

  if not at then
    self.said = ("%s is not there any more"):format(tostring(path):match("[^/]+$") or path)
    return false
  end

  if at.kind == "directory" then
    self.said = "A folder cannot be attached - compress it first"
    return false
  end

  for _, f in ipairs(self.files) do
    if f.path == path then return true end
  end

  if self:carried() + (at.size or 0) > FILES_MOST then
    self.said = ("%s would make it more than 25 MB"):format(path:match("[^/]+$"))
    return false
  end

  self.files[#self.files + 1] = { path = path, name = path:match("[^/]+$") or path, size = at.size or 0 }
  print(("mail: composer %s attached %s, %d bytes"):format(self.id, self.files[#self.files].name, at.size or 0))

  if not quiet then self:edited() end

  return true
end

-- The paperclip, and Styled's picture: the Open window, in Documents first.
function C:attach()
  self:choose_file("Attach a File", function(path) self:add_file(path) end)
end

function C:choose_file(title, take)
  files.make_folder(ATTACH_FROM)

  local chooser = panel.open{ title = title, start = self.attach_from or ATTACH_FROM,
    on_choose = function(path)
      self.attach_from = path:match("^(.*)/[^/]+$")
      take(path)
    end }

  if chooser then
    print(("mail: composer %s attach panel at %d,%d"):format(self.id, chooser.origin_x or 0,
          (chooser.origin_y or 0) + (chooser.head_h or 0)))
    chooser:run()
  end

  self.dirty = true
end

function C:edited()
  self.changed = true
  self.quiet_from = sys.ticks()
  self.dirty = true
end

-- What is typed, kept in `Drafts here`.
--
-- Another signature, or none: the one in what is written changed for it
-- where it was put. One written over by hand is left as it is, and only
-- the choice changes.
--
function C:choose_signature(one)
  local new = one and one.text or nil
  local body, para

  if self.styled then
    local put = one and one.rich or new

    if self.sig_rich then
      body, para = mailtext.swap(self.page:body(), self.sig_rich, put, self.page.by_name)
    end
    if not body then body, para = mailtext.swap(self.page:body(), self.sig_text, put, self.page.by_name) end
    if body then self.page:put(body, para) end
  else
    body = sigs.swap(self.page:content(), self.sig_text, new)
    if body then self.page:set(body) end
  end

  self.sig_name, self.sig_text, self.sig_rich = one and one.name or nil, new, one and one.rich or nil
  self.dirty = true
  self:edited()
  print(("mail: composer %s signature %s%s"):format(self.id, self.sig_name or "none",
        body and "" or ", the text left as written"))
end

function C:save()
  files.make_folder(DRAFTS)
  fs.write(DRAFTS .. "/" .. self.id .. ".draft", self:state())
  self.changed = false
end

-- The message as it would be sent, into `path`; true, or nil and why.
--
-- Everyone in the rows named, a group as each of its people, and nobody
-- twice. Those in the rows `but` are left out.
--
function C:recipients(rows, but)
  local out, seen = {}, {}

  local function each(names, take)
    for _, name in ipairs(names or {}) do
      for _, chip in ipairs(self.rows[name].chips) do
        for _, a in ipairs(chip.members or { chip }) do
          local key = a.address:lower()

          if not seen[key] then
            seen[key] = true
            if take then out[#out + 1] = { name = a.name or "", address = a.address } end
          end
        end
      end
    end
  end

  each(but, false)
  each(rows, true)
  return out
end

function C:build(path)
  local s = self:state()
  local domain = tostring(self.account and self.account.address or ""):match("@(.+)$") or "kosmos"
  local list, cids = {}, {}

  for i, p in ipairs(self:shown_pictures()) do
    cids[p.shown] = ("%d.%s@%s"):format(i, self.id, domain)
    list[i] = { path = p.path, name = p.name, cid = cids[p.shown] }
  end

  for _, f in ipairs(self.files) do list[#list + 1] = f end

  -- Written by `mailout.lua`, the one door to the Outbox an automation's
  -- mail goes through too: the head and text are this window's, the files
  -- its chips.
  return mailout.write(path, { from = { name = self.account.name or "", address = self.account.address },
                               to = self:recipients({ "to" }), cc = self:recipients({ "cc" }, { "to" }), subject = s.subject,
                               text = s.body,
                               html = self.styled and richhtml.message(s.rich, { by_name = self.page.by_name,
                                 pictures = function(name) return cids[name] and "cid:" .. cids[name] end }) or nil,
                               id = self.id .. "@" .. domain,
                               in_reply_to = self.in_reply_to, references = self.references },
                       list)
end

local function ask(req)
  local ok, reply = pcall(fs.send, "/Running/maild", req)

  return ok and type(reply) == "table" and reply.ok, ok and type(reply) == "table" and reply.why or nil
end

--
-- **Send**: every address made a chip, the message written into the Outbox
-- with its envelope - everyone it goes to, the Bcc among them - and
-- `maild` asked. The draft goes: it is a message now.
--
function C:send(send_at)
  for _, name in ipairs({ "to", "cc", "bcc" }) do
    if not self:settle(name) then
      self.said = ("\u{201c}%s\u{201d} is not an address"):format(self.rows[name].text)
      self.focus = name
      return false
    end
  end

  local rcpt = {}

  for i, a in ipairs(self:recipients({ "to", "cc", "bcc" })) do rcpt[i] = a.address end

  if #rcpt == 0 then
    self.said = "Add a recipient"
    self.focus = "to"
    return false
  end

  files.make_folder(OUTBOX)

  local ok, why = self:build(OUTBOX .. "/" .. self.id .. ".eml")

  if not ok then
    self.said = "Couldn't send: " .. tostring(why)
    return false
  end

  --
  -- **Undo Send** (`docs/mailrework.md` D4): `maild` holds the message for
  -- Mail's `undo` seconds, ten unless a person chose otherwise, and the
  -- draft stays here until it has gone, so Undo opens it again as it was.
  -- With no hold the draft goes now, as it always did.
  --
  -- One sent later is not held as well: it waits for its moment, and is
  -- taken back from Mail's menu while it does (`Waiting to Send`), so its
  -- draft stays too.
  local hold = math.tointeger(prefs.open("mail", { undo = 10 }).undo) or 10

  if hold < 0 or send_at then hold = 0 end
  self:save()

  local asked, no = mailout.post(self.id, { account = self.account.address, rcpt = rcpt,
                                            subject = self.rows.subject.text, draft = self.id,
                                            replaces = self.replaces, hold = hold,
                                            send_at = send_at })

  if hold == 0 and not send_at then
    files.remove(DRAFTS .. "/" .. self.id .. ".draft")
    if fs.getattr(DRAFTS .. "/" .. self.id .. "-files") then files.remove(DRAFTS .. "/" .. self.id .. "-files") end
  end

  self.sent = true
  self.held = asked and hold > 0
  self.later = asked and send_at or nil

  -- Who it went to, as the status bar says it: "Priya Nair and Marta Ruiz".
  local names = {}

  for _, name in ipairs({ "to", "cc" }) do
    for _, a in ipairs(self.rows[name].chips) do
      names[#names + 1] = (a.name or "") ~= "" and a.name or a.address
    end
  end

  self.sent_to = #names <= 2 and table.concat(names, " and ")
                 or ("%s and %d others"):format(names[1], #names - 1)

  print(("mail: composer %s %s to %d, maild %s"):format(self.id,
        send_at and ("to be sent at " .. tostring(send_at)) or "sent", #rcpt,
        asked and "has it" or ("not running: " .. tostring(no))))
  self:close()
  return true
end

--
-- **The moments Send's arrow offers** (`docs/mailrework.html`, R5 and
-- N2): tomorrow at eight, and Monday at eight - the next Monday, a week
-- on when it is Monday already - on the wall clock here, as seconds since
-- 1970 in UTC, which is what `maild` waits for. Nil without a clock.
--
function compose.moments(now)
  now = now or clock.now()

  if not now then return nil end

  local midnight = now.epoch - (now.hour * 3600 + now.min * 60 + now.sec)
  local monday = (1 - now.weekday) % 7

  if monday == 0 then monday = 7 end

  return { tomorrow = midnight + 86400 + 8 * 3600, monday = midnight + monday * 86400 + 8 * 3600 }
end

--
-- **Send, with its arrow**: the accent button the guidelines give the verb
-- that starts something, its words at the left and, behind a fine rule at
-- its right end, the arrow that opens Send Later - a triangle drawn here,
-- since a face may not have one.
--
function C:draw_send(s)
  local b, a = self.send_b, self.later_b
  local fill = b.pressed and theme.lift(theme.accent, -24) or theme.accent
  local words_w = b.w - ARROW_W

  s:fill_round(b.x, b.y, b.w, b.h, fill, 7)
  if a.pressed then s:fill_round(a.x, a.y, a.w, a.h, theme.lift(theme.accent, -24), 7) end
  s:text(b.x + (words_w - gfx.measure("Send")) // 2, b.y + (b.h - gfx.height()) // 2, "Send",
         theme.text_on, nil, "ui")
  s:fill(a.x, b.y + 7, 1, b.h - 14, theme.mix(theme.accent, theme.text_on, 350))

  local cx, cy = a.x + a.w // 2, b.y + b.h // 2 - 1

  for i = 0, 3 do s:fill(cx - 3 + i, cy + i, 7 - 2 * i, 1, theme.text_on) end
end

--
-- **Send's menu**: Send, then the two moments and Send Later, which asks
-- for a day and a time. What it says is "Send Tomorrow at 08:00" whatever
-- the day, as the drawing has it, so the words stay where a hand learns
-- them.
--
function C:send_menu()
  local m = compose.moments()
  local function later(at) return function() self:send(at) end end

  self.win:open_app_menu(self.later_b, {
    { text = "Send", hint = "Ctrl Return", on_choose = function() self:send() end },
    { separator = true },
    { text = "Send Tomorrow at 08:00", disabled = not m or nil, on_choose = m and later(m.tomorrow) },
    { text = "Send Monday at 08:00", disabled = not m or nil, on_choose = m and later(m.monday) },
    { text = "Send Later\u{2026}", disabled = not m or nil, on_choose = function() self:open_later() end },
  })
end

--
-- **Send Later...**: a sheet over the composer, drawn here as Mail draws
-- its own (`mailsheet.lua`), since this window draws its pixels. A day -
-- today and the four weeks after it, stepped with the arrows - and a time
-- in half hours; Send Later goes once the moment is still to come.
--
local SHEET_W, SHEET_H = 380, 214
local DAYS_AHEAD = 28

function C:open_later()
  local now = clock.now()

  if not now then return end

  -- Tomorrow at eight, where the menu's first moment is, to change from.
  self.later_sheet = { day = 1, minutes = 8 * 60, now = now }
  print(("mail: composer %s send later open"):format(self.id))
end

-- The moment the sheet says, in seconds since 1970, UTC.
function C:later_moment()
  local k = self.later_sheet
  local now = k.now
  local midnight = now.epoch - (now.hour * 3600 + now.min * 60 + now.sec)

  return midnight + k.day * 86400 + k.minutes * 60
end

function C:draw_later(s)
  local k = self.later_sheet

  self.later_boxes = nil
  if not k then return end

  s:fill_round(0, L.head, self.W, self.H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)

  local cx = (self.W - SHEET_W) // 2
  local cy = L.head + math.max(10, (self.H - L.head - SHEET_H) // 3)
  local gh, boxes = gfx.height(), {}

  s:fill_round(cx, cy, SHEET_W, SHEET_H, theme.window, theme.radius.window)
  s:frame_round(cx, cy, SHEET_W, SHEET_H, theme.line_soft, theme.radius.window)
  s:text(cx + 22, cy + 16, "Send Later", theme.text, nil, "title")

  local at = self:later_moment()
  local t = clock.at(at, k.now.offset)
  local day = k.day == 0 and "Today" or k.day == 1 and "Tomorrow"
              or ("%s %d %s"):format(clock.DAYS[t.weekday + 1], t.day, clock.MONTHS[t.month])
  local rows = { { "Day", day, "day" }, { "Time", ("%02d:%02d"):format(t.hour, t.min), "time" } }

  for i, row in ipairs(rows) do
    local y = cy + 52 + (i - 1) * 44

    s:fill(cx + 22, y, SHEET_W - 44, 1, theme.line_soft)
    s:text(cx + 22, y + (44 - gh) // 2, row[1], theme.text_dim, nil, "label")

    local fwd = { x = cx + SHEET_W - 22 - 26, y = y + 9, icon = "forward", step = 1, what = row[3] }
    local back = { x = fwd.x - 30 - 110, y = y + 9, icon = "back", step = -1, what = row[3] }

    back.disabled = (row[3] == "day" and k.day <= 0) or (row[3] == "time" and k.minutes <= 0) or nil
    fwd.disabled = (row[3] == "day" and k.day >= DAYS_AHEAD) or (row[3] == "time" and k.minutes >= 23 * 60 + 30) or nil
    pk.iconbutton(s, back)
    pk.iconbutton(s, fwd)
    s:text(back.x + 26 + (110 + 4 - gfx.measure(row[2])) // 2, y + (44 - gh) // 2, row[2], theme.text, nil, "ui")
    boxes[#boxes + 1], boxes[#boxes + 2] = back, fwd
  end

  -- The foot: a rule, why it cannot go yet, and the two buttons.
  local fy = cy + SHEET_H - 56
  local future = at > (clock.now() or k.now).epoch

  s:fill(cx, fy, SHEET_W, 1, theme.line_soft)
  if not future then
    s:text(cx + 22, fy + (56 - gh) // 2, "That time has passed", theme.text_dim, nil, "ui")
  end

  local go = { text = "Send Later", go = true, disabled = not future or nil, act = "go" }
  local cancel = { text = "Cancel", act = "cancel" }

  go.w, cancel.w = pk.button_width(go.text), pk.button_width(cancel.text)
  go.x, go.y = cx + SHEET_W - 18 - go.w, fy + 12
  cancel.x, cancel.y = go.x - 8 - cancel.w, fy + 12
  pk.button(s, cancel)
  pk.button(s, go)
  boxes[#boxes + 1], boxes[#boxes + 2] = cancel, go
  self.later_boxes = boxes

  -- Where its controls are and the moment it says, each time either
  -- changes - an arrow pressed changes only the second.
  local where = ("day %d,%d time %d,%d go %d,%d cancel %d,%d, %s %02d:%02d"):format(
    boxes[2].x + 13, boxes[2].y + 13, boxes[4].x + 13, boxes[4].y + 13,
    go.x + go.w // 2, go.y + 15, cancel.x + cancel.w // 2, cancel.y + 15, day, t.hour, t.min)

  if where ~= self.said_later then
    self.said_later = where
    print(("mail: composer %s send later %s"):format(self.id, where))
  end
end

-- A press while the sheet is up: an arrow steps, the buttons act, and the
-- rest of the window waits.
function C:press_later(x, y)
  local k = self.later_sheet

  for _, b in ipairs(self.later_boxes or {}) do
    if pk.inside(b, x, y) and not b.disabled then
      if b.what == "day" then
        k.day = math.max(0, math.min(DAYS_AHEAD, k.day + b.step))
      elseif b.what == "time" then
        k.minutes = math.max(0, math.min(23 * 60 + 30, k.minutes + 30 * b.step))
      elseif b.act == "cancel" then
        pk.hold(b, function() self.later_sheet = nil end)
      elseif b.act == "go" then
        pk.hold(b, function()
          local at = self:later_moment()

          self.later_sheet = nil
          self:send(at)
        end)
      end
      return
    end
  end
end

function C:key_later(k)
  if k == keys.ESCAPE then
    self.later_sheet = nil
  elseif k == keys.ENTER or k == 10 then
    local at = self:later_moment()

    if at > (clock.now() or self.later_sheet.now).epoch then
      self.later_sheet = nil
      self:send(at)
    end
  end
  return true
end

--
-- **Link** (the tool, and Control-K): a sheet asking for the address of the
-- words chosen or the word the caret is in. With no words there, the
-- address is written as its own.
--
local LINK_W, LINK_H = 400, 160

function C:open_link()
  local a, b, was = self.page:words()
  local field = pk.textfield{ text = was or "", hint = "www.example.org" }

  local boxes = { { text = "Done", go = true, act = "done" }, { text = "Cancel", act = "cancel" } }

  if was then boxes[3] = { text = "Remove Link", act = "remove" } end
  self.link_sheet = { a = a, b = b, was = was, field = field, boxes = boxes }
  self.dirty = true
  print(("mail: composer %s link asked"):format(self.id))
end

function C:draw_link(s)
  local k = self.link_sheet

  if not k then return end

  s:fill_round(0, L.head, self.W, self.H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)

  local cx = (self.W - LINK_W) // 2
  local cy = L.head + math.max(10, (self.H - L.head - LINK_H) // 3)
  local gh, f = gfx.height(), k.field
  local fy = cy + LINK_H - 56

  s:fill_round(cx, cy, LINK_W, LINK_H, theme.window, theme.radius.window)
  s:frame_round(cx, cy, LINK_W, LINK_H, theme.line_soft, theme.radius.window)
  s:text(cx + 22, cy + 16, "Link", theme.text, nil, "title")
  f.x, f.y, f.w = cx + 22, cy + 54, LINK_W - 44
  f:draw(s, true)
  s:fill(cx, fy, LINK_W, 1, theme.line_soft)

  if k.said then s:text(cx + 22, fy + (56 - gh) // 2, ui.fitted(k.said, 180, "ui"), theme.text_dim, nil, "ui") end

  local x = cx + LINK_W - 18

  for _, b in ipairs(k.boxes) do
    b.w = pk.button_width(b.text)
    x = x - b.w
    b.x, b.y = x, fy + 12
    pk.button(s, b)
    x = x - 8
  end
end

-- The sheet answered: "done", "remove" or "cancel".
function C:end_link(act)
  local k = self.link_sheet
  local address = act == "done" and richtext.link_address(k.field.text) or false

  if act == "done" and not address then
    k.said = "Not a web or mail address"
    return
  end

  self.link_sheet = nil

  if act == "cancel" then return end

  if k.a then
    self.page:link(k.a, k.b, address)
  elseif address then
    local at = self.page.ed.caret

    self.page.ed:type(k.field.text)
    self.page:link(at, self.page.ed.caret, address)
  end

  print(("mail: composer %s link to %s"):format(self.id, address or "nothing"))
end

function C:press_link(x, y)
  local k = self.link_sheet

  if k.field:press(x, y) then return end

  for _, b in ipairs(k.boxes) do
    if pk.inside(b, x, y) then
      pk.hold(b, function() self:end_link(b.act) end)
      return
    end
  end
end

function C:key_link(c, k)
  self.link_sheet.said = nil

  if k == keys.ESCAPE then self:end_link("cancel")
  elseif k == keys.ENTER or k == 10 then self:end_link("done")
  else self.link_sheet.field:key(c) end

  return true
end

-- Closed: sent, or kept as a draft - here, and on the server by `maild` -
-- or, when nothing was written, thrown away.
function C:close()
  if self.closed then return end

  self.closed = true

  -- **The window first, then the disk** (the M700, 9 October: Mail was
  -- ended as "New Message stopped answering"). A close button gives a
  -- window a second to go; the draft was written to `/Home` before the
  -- window went, and `/Home` there is a USB stick whose write took longer
  -- than that, so the whole of Mail was ended for a draft. What is kept
  -- below needs only what is typed, which the window does not hold.
  if self.win and self.win.running then self.win:close() end
  if self.styled then self.page:close() end
  for _, p in pairs(self.pictures) do
    if p.surface then p.surface:free() p.surface = nil end
  end

  if not self.sent then
    if self:empty() then
      files.remove(DRAFTS .. "/" .. self.id .. ".draft")
      if fs.getattr(DRAFTS .. "/" .. self.id .. "-files") then files.remove(DRAFTS .. "/" .. self.id .. "-files") end
      -- A draft opened again and emptied: its copy on the server goes too.
      if self.reopened or self.replaces then
        ask{ type = "undraft", account = self.account.address, name = self.id, replaces = self.replaces }
      end
      print(("mail: composer %s closed, nothing kept"):format(self.id))
    else
      self:save()

      local eml = DRAFTS .. "/" .. self.id .. ".eml"

      if self:build(eml) then
        ask{ type = "draft", account = self.account.address, name = self.id }

        -- A draft from another computer, kept now as this one's: its old
        -- copy goes once the new one is there.
        if self.replaces then
          ask{ type = "undraft", account = self.account.address, replaces = self.replaces }
          self.replaces = nil
          self:save()
        end
      end

      print(("mail: composer %s closed, kept as a draft"):format(self.id))
    end
  end
end

--------------------------------------------------------------------------
-- Drawing.
--------------------------------------------------------------------------

-- A row's chips and text laid out in lines across `w`: each chip's place,
-- where the typing goes, and how tall the row is.
local function lay_row(row, x0, w)
  local x, line, placed = x0, 0, {}

  for i, a in ipairs(row.chips) do
    local label = a.members and ("%s \u{00b7} %d %s"):format(a.name, #a.members, #a.members == 1 and "person" or "people")
                  or a.name ~= "" and a.name or a.address
    local cw = math.min(gfx.measure(label) + 20, w)

    if x > x0 and x + cw > x0 + w then x, line = x0, line + 1 end
    placed[i] = { x = x, line = line, w = cw, label = ui.fitted(label, cw - 20, "ui") }
    x = x + cw + 6
  end

  local tw = gfx.measure(row.text) + 4

  if x > x0 and x + math.max(tw, 60) > x0 + w then x, line = x0, line + 1 end

  return placed, x, line, ROW_H + line * (CHIP_H + 6)
end

function C:layout()
  local W = self.W
  local y = L.head
  local x0, fw = EDGE + LABEL_W + 8, W - (EDGE + LABEL_W + 8) - EDGE

  self.places = {}
  self.from_at = nil

  if #from_accounts > 1 then
    self.from_at = { x = 0, y = y, w = W, h = ROW_H, fx = x0 }
    y = y + ROW_H
  end

  for _, name in ipairs(FIELDS) do
    local row = self.rows[name]
    local p = { name = name, x = 0, y = y, w = W, fx = x0, fw = fw }

    if row.chips then
      p.chips, p.tx, p.lines, p.h = lay_row(row, x0, fw)
    else
      p.tx, p.lines, p.h = x0, 0, ROW_H
    end

    self.places[name] = p
    y = y + p.h
  end

  -- Plain Text or Styled at the left of one row, and at its right, while the
  -- account has any, "Signature: Home" with a press for the others.
  self.modes.x, self.modes.y, self.modes.chosen = EDGE, y + (ROW_H - 28) // 2, self.styled and 2 or 1
  self.sig_at = nil

  if #self.signatures.list > 0 then
    self.sig_at = { x = EDGE + MODES_W, y = y, w = W - EDGE - MODES_W, h = ROW_H }
  end

  self.row_ends = y + ROW_H
  y = self.row_ends

  -- Styled's tools, a row of their own.
  if self.styled then
    for i, b in ipairs(self.tools) do
      b.x, b.y, b.w, b.h = EDGE - 6 + (i - 1) * 30, y + (TOOLS_H - 26) // 2, 26, 26
    end

    y = y + TOOLS_H
  end

  -- The files, a row of chips under the subject, as many lines as they need.
  self.file_chips = {}

  if #self.files > 0 then
    local x, line = EDGE, 0

    for i, f in ipairs(self.files) do
      local label = ("%s  %s"):format(f.name, files.size(f.size))
      local cw = math.min(gfx.measure(label) + 58, W - 2 * EDGE)

      if x > EDGE and x + cw > W - EDGE then x, line = EDGE, line + 1 end

      self.file_chips[i] = { x = x, y = y + 6 + line * (FILE_H + 6), w = cw, h = FILE_H,
                             label = label, file = f }
      x = x + cw + 8
    end

    y = y + 12 + (line + 1) * (FILE_H + 6) - 6
  end

  self.body_at = { x = 0, y = y, w = W, h = math.max(40, self.H - y) }
  self.page.x, self.page.y, self.page.w, self.page.h = 0, 0, W, self.body_at.h

  local three = (self.win.lights and self.win.lights.w) or 68

  self.send_b.w = pk.button_width("Send") + ARROW_W
  self.send_b.x = W - L.lights_in - three - L.head_edge - self.send_b.w
  self.send_b.y = pk.centre(31)
  self.send_b.h = 31
  self.later_b.x, self.later_b.y = self.send_b.x + self.send_b.w - ARROW_W, self.send_b.y
  self.later_b.w, self.later_b.h = ARROW_W, 31
  self.attach_b.x, self.attach_b.y = self.send_b.x - 36, pk.centre(26)

  local where = ("to %d,%d cc %d,%d bcc %d,%d subject %d,%d body %d,%d send %d,%d attach %d,%d files %d later %d,%d signature %d,%d plain %d,%d styled %d,%d tools %d,%d")
    :format(self.places.to.fx, self.places.to.y + 19, self.places.cc.fx, self.places.cc.y + 19,
            self.places.bcc.fx, self.places.bcc.y + 19, self.places.subject.fx,
            self.places.subject.y + 19, 40, self.body_at.y + 20,
            self.send_b.x + self.send_b.w // 2, self.send_b.y + 15,
            self.attach_b.x + 13, self.attach_b.y + 13, #self.files,
            self.later_b.x + self.later_b.w // 2, self.later_b.y + 15,
            self.sig_at and (self.W - EDGE - 40) or 0, self.sig_at and (self.sig_at.y + ROW_H // 2) or 0,
            self.modes.x + MODES_W // 4, self.modes.y + 14, self.modes.x + MODES_W * 3 // 4, self.modes.y + 14,
            self.styled and self.tools[1].x + 13 or 0, self.styled and self.tools[1].y + 13 or 0)

  if where ~= self.said_where then
    self.said_where = where
    print(("mail: composer %s places %s"):format(self.id, where))
  end
end

function C:draw()
  local s = self.win:surface() and self.win:canvas()

  if not s then return false end

  -- The ground, for the pixels between what is drawn at a scale.
  s:fill(0, 0, self.W, self.H, theme.window)

  self:layout()
  s:fill(0, 0, self.W, self.H, theme.window)

  local subject = self.rows.subject.text

  pk.header(s, 0, 0, self.W, self.title, subject ~= "" and subject or nil, self.attach_b.x - 12)
  self:draw_send(s)
  pk.iconbutton(s, self.attach_b)

  local gh = gfx.height()

  -- From: the account it is written from, and a press to choose another.
  if self.from_at then
    local p = self.from_at
    local a = self.account or {}
    local words = (a.name or "") ~= "" and ("%s <%s>"):format(a.name, a.address) or tostring(a.address)

    s:text(EDGE, p.y + (ROW_H - gh) // 2, "From", theme.text_dim, nil, "ui")
    s:text(p.fx, p.y + (ROW_H - gh) // 2, ui.fitted(words, self.W - p.fx - EDGE - 20, "ui"),
           theme.text, nil, "ui")
    pk.icon(s, "more", self.W - EDGE - 15, p.y + (ROW_H - 15) // 2, theme.text_dim)
    s:fill(0, p.y + p.h - 1, self.W, 1, theme.line_soft)
  end

  for _, name in ipairs(FIELDS) do
    local p, row = self.places[name], self.rows[name]
    local focused = self.focus == name
    local ty = p.y + (ROW_H - gh) // 2

    s:text(EDGE, ty, LABELS[name], theme.text_dim, nil, "ui")

    for _, chip in ipairs(p.chips or {}) do
      local cy = p.y + (ROW_H - CHIP_H) // 2 + chip.line * (CHIP_H + 6)

      s:fill_round(chip.x, cy, chip.w, CHIP_H, theme.mix(theme.window, theme.accent, 220), CHIP_H // 2)
      s:text(chip.x + 10, cy + (CHIP_H - gh) // 2, chip.label, theme.text, nil, "ui")
    end

    local line_y = ty + (p.lines or 0) * (CHIP_H + 6)
    local text = ui.fitted(row.text, p.fx + p.fw - p.tx, "ui", true)

    s:text(p.tx, line_y, text, theme.text, nil, "ui")

    if focused then
      s:fill(p.tx + gfx.measure(text) + 1, line_y - 1, 2, gh + 2, theme.accent)
    end

    s:fill(0, p.y + p.h - 1, self.W, 1, theme.line_soft)
  end

  if self.sig_at then
    local p = self.sig_at
    local words = "Signature: " .. (self.sig_name or "None")
    local tw = gfx.measure(words)
    local tx = self.W - EDGE - 14 - tw
    local cy = p.y + ROW_H // 2 - 1

    s:text(tx, p.y + (ROW_H - gh) // 2, words, theme.text_dim, nil, "ui")
    for i = 0, 3 do s:fill(self.W - EDGE - 7 + i, cy + i, 7 - 2 * i, 1, theme.text_dim) end
    p.tx = tx
  end

  pk.segments(s, self.modes)
  s:fill(0, self.row_ends - 1, self.W, 1, theme.line_soft)

  if self.styled then
    local look = self.page:look()

    for _, b in ipairs(self.tools) do
      if look[b.what] then s:fill_round(b.x, b.y, b.w, b.h, theme.raised, theme.radius.control) end
      pk.iconbutton(s, b)
    end

    s:fill(0, self.row_ends + TOOLS_H - 1, self.W, 1, theme.line_soft)
  end

  -- The files: each a chip, its name and size, an x to take it off.
  for _, chip in ipairs(self.file_chips or {}) do
    s:fill_round(chip.x, chip.y, chip.w, chip.h, theme.raised, theme.radius.control)
    s:frame_round(chip.x, chip.y, chip.w, chip.h, theme.line_soft, theme.radius.control)
    pk.icon(s, "attachment", chip.x + 10, chip.y + (chip.h - 15) // 2, theme.text_dim)
    s:text(chip.x + 30, chip.y + (chip.h - gh) // 2, ui.fitted(chip.label, chip.w - 58, "ui"),
           theme.text, nil, "ui")
    pk.icon(s, "close", chip.x + chip.w - 24, chip.y + (chip.h - 15) // 2, theme.text_dim)
  end

  if #(self.file_chips or {}) > 0 then
    local last = self.file_chips[#self.file_chips]

    s:fill(0, last.y + last.h + 5, self.W, 1, theme.line_soft)
  end

  self.page.focused = self.focus == "body"

  if self.styled then
    self.page:draw(s, self.body_at.x, self.body_at.y)
  else
    ui.paint_view(self.page, s, self.body_at.x, self.body_at.y)
  end

  self:say_waves()

  if self.said then
    local w = gfx.measure(self.said) + 24
    local x, y = (self.W - w) // 2, self.H - 44

    s:fill_round(x, y, w, 30, theme.mix(theme.window, 0xffd04040, 200), theme.radius.control)
    s:text(x + 12, y + (30 - gh) // 2, self.said, theme.text, nil, "ui")
  end

  self:draw_suggestions(s)
  self:draw_later(s)
  self:draw_link(s)

  self.win:paint_canvas(s)
  return self.win:commit{ x = 0, y = 0, w = self.W, h = self.H }
end

-- The words with a wave under them and where each is, in the log when they change.
function C:say_waves()
  local out = {}

  for _, m in ipairs(self.page.waves) do
    out[#out + 1] = ("%s %d,%d"):format(m.word, self.body_at.x + m.x, self.body_at.y + m.y)
  end

  local now = #out > 0 and table.concat(out, "; ") or "nothing"

  if now ~= (self.waves_said or "nothing") then
    self.waves_said = now
    print(("mail: composer %s misspells %s"):format(self.id, now))
  end
end

-- The addresses the typing could be, under the row being typed in.
function C:draw_suggestions(s)
  local p = self.places[self.focus]
  local list = self.suggestions

  self.suggest_rows = {}

  if not (p and p.chips) or #list == 0 then return end

  local x = math.min(p.tx, self.W - SUGGEST_W - EDGE)
  local y = p.y + p.h - 2
  local h = #list * SUGGEST_ROW + 8
  local gh = gfx.height()

  s:fill_round(x + 2, y + 3, SUGGEST_W, h, theme.mix(theme.window, 0xff000000, 60), theme.radius.window)
  s:fill_round(x, y, SUGGEST_W, h, theme.raised or theme.sunken, theme.radius.window)
  s:frame_round(x, y, SUGGEST_W, h, theme.line_soft, theme.radius.window)

  for i, e in ipairs(list) do
    local ry = y + 4 + (i - 1) * SUGGEST_ROW

    if i == self.choice then
      s:fill_round(x + 4, ry, SUGGEST_W - 8, SUGGEST_ROW, theme.mix(theme.window, theme.accent, 220), 7)
    end

    local name = e.name ~= "" and e.name or e.address
    local sub = e.members and ("Group \u{00b7} %d %s"):format(#e.members, #e.members == 1 and "person" or "people")
                or e.kept and dotted_label(e.address, e.label)
                or ("%s \u{00b7} %d %s"):format(e.address, e.count, e.count == 1 and "message" or "messages")

    s:text(x + 14, ry + 5, ui.fitted(name, SUGGEST_W - 28, "ui"), theme.text, nil, "ui")
    s:text(x + 14, ry + 7 + gh, ui.fitted(sub, SUGGEST_W - 28, "ui"), theme.text_dim, nil, "ui")
    self.suggest_rows[i] = { x = x, y = ry, w = SUGGEST_W, h = SUGGEST_ROW, entry = e }
  end

  local said = {}

  for i, e in ipairs(list) do said[i] = e.address end

  local line = table.concat(said, " ")

  if line ~= self.said_suggest then
    self.said_suggest = line
    print("mail: composer suggests " .. line)
  end
end

--------------------------------------------------------------------------
-- Typing and pressing.
--------------------------------------------------------------------------

function C:suggest()
  local row = self.rows[self.focus]

  self.suggestions = {}
  self.choice = 1

  if not (row and row.chips) or row.text:match("^%s*$") then return end

  local taken = {}

  for _, n in ipairs({ "to", "cc", "bcc" }) do
    for _, a in ipairs(self.rows[n].chips) do taken[a.address:lower()] = true end
  end

  local function offer(e)
    if taken[e.address:lower()] or #self.suggestions >= 5 then return end

    taken[e.address:lower()] = true
    self.suggestions[#self.suggestions + 1] = e
  end

  -- The people kept come first, and their groups; then whom the mail names.
  for _, e in ipairs(people.find(compose.people, row.text, 8)) do
    if e.group then
      local members = members_of(e.name)
      if #members > 0 then offer({ name = e.name, address = e.name, members = members }) end
    else
      offer({ name = e.name, address = e.address, label = e.label, kept = true })
    end
  end

  for _, e in ipairs(addresses.match(self.book, row.text, 8)) do offer(e) end
end

function C:take_suggestion(i)
  local e = self.suggestions[i]
  local row = self.rows[self.focus]

  if not (e and row and row.chips) then return false end

  row.chips[#row.chips + 1] = { name = e.name, address = e.address, members = e.members }
  row.text = ""
  self.suggestions = {}
  self:edited()
  return true
end

local ORDER = { "to", "cc", "bcc", "subject", "body" }

function C:move_focus(by)
  local i = 1

  for k, n in ipairs(ORDER) do
    if n == self.focus then i = k end
  end

  if self.rows[self.focus] then self:settle(self.focus) end

  self.focus = ORDER[(i - 1 + by) % #ORDER + 1]
  self.suggestions = {}
end

function C:key(c)
  local k, mods = keys.parts(c)
  local ctrl = (mods & keys.CTRL) ~= 0
  local shift = (mods & keys.SHIFT) ~= 0

  self.said = nil

  if self.later_sheet then return self:key_later(k) end
  if self.link_sheet then return self:key_link(c, k) end

  if ctrl and (k == keys.ENTER or k == 10) then
    self:send()
    return true
  end


  if self.focus == "body" then
    if k == keys.TAB and shift then self:move_focus(-1) return true end

    if self.styled and (c == 11 or (ctrl and k == 107)) then
      self:open_link()
      return true
    end

    return self.page:key(c)
  end

  local row = self.rows[self.focus]

  if k == keys.TAB then
    if #self.suggestions > 0 and not shift then self:take_suggestion(self.choice) end
    self:move_focus(shift and -1 or 1)
  elseif (k == keys.ENTER or k == 10) and row.chips then
    if #self.suggestions > 0 then
      self:take_suggestion(self.choice)
    else
      self:settle(self.focus)
      if row.text == "" then self:move_focus(1) end
    end
  elseif k == keys.ENTER or k == 10 then
    self:move_focus(1)
  elseif k == keys.ESCAPE then
    self.suggestions = {}
    print(("mail: composer %s suggestions put away"):format(self.id))
  elseif (k == keys.DOWN or k == keys.UP) and #self.suggestions > 0 then
    self.choice = (self.choice - 1 + (k == keys.DOWN and 1 or -1)) % #self.suggestions + 1
  elseif (k == 8 or k == 127) and row.text == "" and row.chips and #row.chips > 0 then
    table.remove(row.chips)
    self:edited()
  elseif k == 8 or k == 127 then
    row.text = row.text:sub(1, (utf8.offset(row.text, -1) or 1) - 1)
    self:edited()
    self:suggest()
  elseif row.chips and (k == 44 or k == 59) then        -- , and ; end an address
    self:settle(self.focus)
    self.suggestions = {}
    self:edited()
  elseif k >= 32 and not ctrl then
    row.text = row.text .. utf8.char(k)
    self:edited()
    self:suggest()
  else
    return false
  end

  return true
end

function C:paste_text(text)
  text = tostring(text or ""):gsub("[\r\n]+", " ")

  local row = self.rows[self.focus]

  if not row then return false end

  row.text = row.text .. text
  if row.chips then self:settle(self.focus) end
  self:edited()
  return true
end

function C:press(x, y)
  self.said = nil

  if self.later_sheet then
    if y >= L.head then self:press_later(x, y) end
    return
  end

  if self.link_sheet then
    if y >= L.head then self:press_link(x, y) end
    return
  end

  -- Send, the paperclip, a file's x and a suggestion: held on the press,
  -- done on the release over them (`pk.hold`).
  -- Send's arrow: its menu, opened on the press as every menu is.
  if pk.inside(self.later_b, x, y) then
    self:send_menu()
    return
  end

  if pk.inside(self.send_b, x, y) then
    pk.hold(self.send_b, function() self:send() end)
    return
  end

  if pk.inside(self.attach_b, x, y) then
    pk.hold(self.attach_b, function() self:attach() end)
    return
  end

  -- A file's x: taken off.
  for _, chip in ipairs(self.file_chips or {}) do
    if pk.inside(chip, x, y) then
      if x >= chip.x + chip.w - 32 then
        local cross = { x = chip.x + chip.w - 32, y = chip.y, w = 32, h = chip.h }

        pk.hold(cross, function()
          for i, f in ipairs(self.files) do
            if f == chip.file then
              print(("mail: composer %s took off %s"):format(self.id, f.name))
              table.remove(self.files, i)
              self:edited()
              break
            end
          end
        end)
      end

      return
    end
  end

  for i, r in ipairs(self.suggest_rows or {}) do
    if pk.inside(r, x, y) then
      pk.hold(r, function() self:take_suggestion(i) end)
      return
    end
  end

  if y < L.head then
    self.win:take_hold(x, y)
    return
  end

  local mode = pk.segment_at(self.modes, x, y)

  if mode then
    self:set_styled(mode == 2)
    return
  end

  for _, b in ipairs(self.styled and self.tools or {}) do
    if pk.inside(b, x, y) then
      pk.hold(b, function() self:tool(b.what) end)
      return
    end
  end

  -- The signature: None and each of the account's, the one in use ticked.
  if self.sig_at and pk.inside(self.sig_at, x, y) then
    local items = { { text = "None", mark = self.sig_name == nil or nil,
                      on_choose = function() self:choose_signature(nil) end } }

    for _, one in ipairs(self.signatures.list) do
      items[#items + 1] = { text = one.name, mark = self.sig_name == one.name or nil,
                            on_choose = function() self:choose_signature(one) end }
    end

    local m = self.win:open_menu((self.win.origin_x or 0) + (self.sig_at.tx or EDGE),
                                 (self.win.origin_y or 0) + self.sig_at.y + self.sig_at.h, items)

    if m then
      print(("mail: composer %s signature menu at %d,%d, rows of %d"):format(self.id, m.x, m.y, m.row))
    end

    return
  end

  -- From: its menu, the accounts, on the press as a menu opens.
  if self.from_at and y >= self.from_at.y and y < self.from_at.y + self.from_at.h then
    local items = {}

    for _, a in ipairs(from_accounts) do
      items[#items + 1] = { text = a.address, on_choose = function()
        self.account = { address = a.address, name = a.name or "" }
        self.signatures = sigs.read(a.address)

        local chosen = self.signatures.chosen and sigs.named(self.signatures, self.signatures.chosen)

        self:choose_signature(chosen)
        self.dirty = true
        self:edited()
        print(("mail: composer %s from %s"):format(self.id, a.address))
      end }
    end

    local m = self.win:open_menu((self.win.origin_x or 0) + self.from_at.fx,
                                 (self.win.origin_y or 0) + self.from_at.y + self.from_at.h, items)

    if m then
      print(("mail: composer %s from menu at %d,%d, rows of %d"):format(self.id, m.x, m.y, m.row))
    end

    return
  end

  for _, name in ipairs(FIELDS) do
    local p = self.places[name]

    if y >= p.y and y < p.y + p.h then
      if self.rows[self.focus] then self:settle(self.focus) end
      self.focus = name
      self.suggestions = {}
      return
    end
  end

  if y >= self.body_at.y then
    if self.rows[self.focus] then self:settle(self.focus) end
    self.focus = "body"
    self.suggestions = {}
    self.holding = true
    self.page:mouse("press", x - self.body_at.x, y - self.body_at.y)
  end
end

--
-- Whether line `n` is somebody else's words: what a reply quotes, a
-- forwarded message, or the signature. Those are not checked for spelling.
--
function C:not_mine(n, lines)
  local line = lines[n]

  if line:find("^>") or line:find("wrote:$") then return true end

  for own in ((self.sig_text or "") .. "\n"):gmatch("([^\n]*)\n") do
    if own ~= "" and own == line then return true end
  end

  if self.forward_seen ~= self.page.version then
    self.forward_seen, self.forward_at = self.page.version, nil

    for i, l in ipairs(lines) do
      if l:find("^%-%-%-%-%-+ Forwarded message") then self.forward_at = i break end
    end
  end

  return self.forward_at ~= nil and n >= self.forward_at
end

-- The same of paragraph `n` of a styled message.
function C:not_mine_styled(n, body)
  if body[n].style == "Quote" then return true end

  if self.others_of ~= body then self.others_of, self.others_at = body, mailtext.others(body) end
  if self.others_at and n >= self.others_at then return true end

  local words = richtext.plain(body[n])

  for _, p in ipairs(self.sig_rich or {}) do
    if richtext.plain(p) == words then return true end
  end

  return ("\n" .. (self.sig_text or "") .. "\n"):find("\n" .. words .. "\n", 1, true) ~= nil
end

--
-- **The right button on a misspelled word**: up to six words it might be,
-- then Ignore, until Mail quits, and Add to Dictionary, for every
-- application. Anywhere else it does nothing.
--
function C:spelling_menu(x, y)
  if not self.speller or self.later_sheet or self.link_sheet or y < self.body_at.y then return end

  local found = self.page:misspelled(x - self.body_at.x, y - self.body_at.y)

  if not found then return end

  local word = found.word

  local items, names = spelling.menu(self.speller, found, {
    asker = compose.asker,
    correct = function(with)
      self.page:correct(found, with)
      self.dirty = true
      print(("mail: composer %s spelling %s is now %s"):format(self.id, word, with))
    end,
    accepted = function(act)
      self.page:respell()
      self.dirty = true
      print(("mail: composer %s spelling %ss %s"):format(self.id, act, word))
    end,
    kept = function(ok, why)
      print(("mail: %s kept in the dictionary: %s"):format(word, ok and "yes" or tostring(why)))
    end,
  })

  local m = self.win:open_menu((self.win.origin_x or 0) + x, (self.win.origin_y or 0) + y, items)

  if m then
    print(("mail: composer %s spelling menu for %s in %s at %d,%d, rows of %d: %s"):format(
          self.id, word, found.language, m.x, m.y, m.row, table.concat(names, ", ")))
  end
end

--
-- **Its turn**: the window's events, a draft kept when the typing has
-- paused, and a frame when something changed. False once it has closed.
--
function C:tend()
  if self.closed then return false end

  local reply = wmproto.poll(self.win.handle, 0)

  if not reply then
    self:close()
    return false
  end

  -- Written or pressed from outside, answered inside the poll: drawn.
  if self.win.served_change then
    self.win.served_change = false
    self.dirty = true
  end

  for _, ev in ipairs(reply.events or {}) do
    if self.win:direct_event(ev) then
      self.dirty = true
    elseif ev.type == "resize" then
      self.W, self.H = ev.w, ev.h
      self.dirty = true
    elseif ev.type == "close" then
      self:close()
      return false
    elseif ev.type == "theme" then
      self.page.ground = theme.window
      if self.styled then self.page:restyle(mailtext.look(theme)) end
      self.dirty = true
    elseif ev.type == "key" then
      local a, b = self.decode(ev.code)

      for _, ch in ipairs({ a, b }) do
        if self:key(ch) then self.dirty = true end
        if self.closed then return false end
      end
    elseif ev.type == "drop" and ev.kind == "files" then
      -- Files dropped from Tracker: a path a line.
      local n = 0

      for path in tostring(ev.payload or ""):gmatch("[^\n]+") do
        if self:take_file(path) then n = n + 1 end
      end

      pcall(ui.dropped, self.win, n > 0, n)
      self.dirty = true
    elseif self.link_sheet and (ev.type == "paste" or ev.type == "selectall" or ev.type == "copy" or ev.type == "cut") then
      self.link_sheet.field:edit(ev.type)
      self.dirty = true
    elseif ev.type == "paste" then
      if self:paste_files() or self:paste_picture() then
        -- Attached, wherever the caret is.
      elseif self.focus == "body" then
        self.page:edit("paste")
      else
        self:paste_text(wmproto.paste())
      end

      self.dirty = true
    elseif ev.type == "selectall" or ev.type == "copy" or ev.type == "cut" then
      if self.focus == "body" and self.page:edit(ev.type) then
        self.dirty = true
        print(("mail: edit %s in the message: done"):format(ev.type))
      else
        print(("mail: edit %s: nothing selected"):format(ev.type))
        self.win:notice(ev.type == "selectall" and "Nothing to select here" or "Nothing selected")
      end
    elseif ev.type == "wheel" then
      if (ev.y or 0) >= self.body_at.y then self.page:wheel(ev.n or 0) end
      self.dirty = true
    elseif ev.type == "mouse" and not ev.menu then
      if ev.action == "press" and ev.button ~= "right" then
        self:press(ev.x or 0, ev.y or 0)
        self.dirty = true
      elseif ev.action == "press" then
        self:spelling_menu(ev.x or 0, ev.y or 0)
      elseif ev.action == "release" and pk.release(ev.x or 0, ev.y or 0) then
        self.dirty = true
      elseif self.link_sheet and ev.action ~= "press" then
        if ev.action == "move" then self.link_sheet.field:drag(ev.x or 0, ev.y or 0) else self.link_sheet.field:release() end
        self.dirty = true
      elseif self.holding and (ev.action == "move" or ev.action == "release") then
        self.page:mouse(ev.action, (ev.x or 0) - self.body_at.x, (ev.y or 0) - self.body_at.y)
        if ev.action == "release" then self.holding = false end
        self.dirty = true
      end
    end

    if self.closed then return false end
  end

  -- The batch has ended: an Escape the decoder still holds is the key itself
  -- (`keys.lua`).
  do
    local held = self.decode(nil)

    if held and self:key(held) then self.dirty = true end
    if self.closed then return false end
  end

  -- What was typed, kept once the typing pauses.
  if self.changed and sys.ticks() - (self.quiet_from or 0) > QUIET_SECONDS * counter_hz then
    self:save()
  end

  if self.dirty then
    self.dirty = false
    if not self:draw() then
      self:close()
      return false
    end
  end

  return not self.closed
end

return compose
