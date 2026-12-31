-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's contacts (`docs/mail.md` N3): the card a sender opens, Add to
-- Contacts, and the sheet a contact is changed in. The people are the People
-- Kit's (`people.lua`); this file draws them and asks for them.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

local people = use("/Kosmos/Libraries/people.lua")

return function(_ENV)

  contacts = {}                     -- everybody kept, by name
  person_card = nil                 -- the card open under a sender
  person_sheet = nil                -- the sheet a contact is changed in

  local by_address = {}

  local CARD_W, SHEET_W = 280, 420
  local AVATAR = 34

  -- The files are read and written by the window's worker.
  local READ = [[ return use("/Kosmos/Libraries/people.lua").all() ]]

  local SAVE = [[
    local people = use("/Kosmos/Libraries/people.lua")
    local path, why = people.save((...))
    return { path = path, why = why, all = people.all() }
  ]]

  local REMOVE = [[
    local ok, why = use("/Kosmos/Libraries/files.lua").to_trash((...))
    return { ok = ok and true or false, why = why, all = use("/Kosmos/Libraries/people.lua").all() }
  ]]

  local SEEN = [[
    local own, address = (...)[1], (...)[2]
    local e = use("/Kosmos/Libraries/addresses.lua").gather(own).by[address]
    return { count = e and e.count or 0, since = e and e.since }
  ]]

  local function took(list)
    contacts, by_address = list or {}, {}

    for _, p in ipairs(contacts) do
      for _, e in ipairs(p.email) do by_address[e.address:lower()] = by_address[e.address:lower()] or p end
    end

    compose.people = contacts
    dirty = true
  end

  function read_people()
    win:ask(READ, nil, function(list, why)
      if list then took(list) else print("mail: couldn't read the contacts: " .. tostring(why)) end
    end, "people")
  end

  function contact_of(address) return by_address[tostring(address or ""):lower()] end

  -- The name to show for an address: the contact's, or the message's own.
  function who_is(name, address)
    local p = contact_of(address)
    return p and p.name or name
  end

  --
  -- The card for `who`, { name, address }. `given` is a person read from a
  -- .vcf file, who may not be kept yet.
  --
  function open_card(who, given)
    local first = given and given.email[1] and given.email[1].address
    local address = tostring(first or who and who.address or ""):lower()

    person_card = { address = address, given = given,
                    name = given and given.name or who.name ~= "" and who.name or address }
    read_people()
    print("mail: card of " .. (address ~= "" and address or person_card.name))

    if address == "" then return end

    local card = person_card

    win:ask(SEEN, { own_addresses(), address }, function(seen)
      card.seen = seen or nil
      if seen and seen.since then seen.year = clock.at(seen.since).year end
      dirty = true
    end, "seen")
  end

  -- What the card shows: the contact as kept, or what the message said.
  local function shown_person()
    local c = person_card
    local kept = contact_of(c.address)

    if kept then return kept, true end

    return c.given or { name = c.name, email = { { label = "", address = c.address } }, phone = {},
                        company = "", birthday = "", groups = {} }, false
  end

  -- Keeps a person, and what follows once it is on the disk.
  local function keep(p, done)
    win:ask(SAVE, p, function(r, why)
      if r and r.path then
        took(r.all)
        print("mail: contact kept in " .. r.path)
        done(nil)
      else
        why = r and r.why or why
        print("mail: contact not kept: " .. tostring(why))
        done(tostring(why))
      end
      dirty = true
    end, "keep")
  end

  local function add_contact()
    local c, p = person_card, shown_person()

    if c.waiting then return end

    c.waiting = true
    keep(p, function(why) c.waiting, c.said = nil, why and "Not added: " .. why or nil end)
  end

  local function copy_address()
    pcall(wmproto.copy, person_card.address)
    said = "Copied " .. person_card.address
    person_card = nil
  end

  -- A new message with the person's card on it, as a .vcf file.
  local function send_card()
    local p = shown_person()
    local a = writing_account()

    if not a then return end

    local folder = "/Temporary/Mail/Cards"
    local path = folder .. "/" .. file_name(p.name) .. ".vcf"

    files.make_folder(folder)

    local ok, why = fs.write(path, people.vcard_write(p))

    if not ok then person_card.said = "Not sent: " .. tostring(why) return end

    local place = next_place()

    person_card = nil
    opened(compose.open{ account = a, subject = p.name, attachments = { path }, x = place.x, y = place.y })
    print("mail: card sent as " .. path)
  end

  -- A .vcf file in a message, opened as its first card.
  function open_vcard(path)
    local given = people.vcard_read(tostring(fs.read(path) or ""))[1]

    if not given then return false end

    open_card(nil, given)
    return true
  end

  local function words_of_list(list, key)
    local out = {}
    for i, e in ipairs(list) do out[i] = e[key] end
    return table.concat(out, ", ")
  end

  local function open_person_sheet()
    local p = shown_person()

    person_sheet = { person = p, focus = 1, fields = {
      { label = "Name", text = p.name },
      { label = "Email", text = words_of_list(p.email, "address"), hint = "ana@example.org" },
      { label = "Phone", text = words_of_list(p.phone, "number") },
      { label = "Company", text = p.company },
      { label = "Birthday", text = p.birthday, hint = "1990-04-02" },
      { label = "Groups", text = table.concat(p.groups, ", "), hint = "Family, Cycling club" },
    } }

    for _, f in ipairs(person_sheet.fields) do
      f.edit = pk.textfield{ hint = f.hint or "", text = f.text }
    end

    person_card = nil
    print("mail: contact sheet of " .. p.name)
  end

  -- "a, b" as a list again, each keeping the label it had.
  local function listed(text, was, key)
    local out = {}

    for piece in text:gmatch("[^,;]+") do
      local value, label = piece:gsub("^%s+", ""):gsub("%s+$", ""), ""

      for _, e in ipairs(was) do
        if e[key]:lower() == value:lower() then label = e.label end
      end
      if value ~= "" then out[#out + 1] = { label = label, [key] = value } end
    end

    return out
  end

  local function save_person()
    local f = person_sheet
    local function text(i) return f.fields[i].edit.text end

    if f.waiting then return end

    local email = listed(text(2), f.person.email, "address")

    for _, e in ipairs(email) do
      if not e.address:match("^[^%s@]+@[^%s@]+$") then
        f.said, f.focus = ("\u{201c}%s\u{201d} is not an address"):format(e.address), 2
        return
      end
    end

    local groups = {}
    for _, g in ipairs(listed(text(6), {}, "name")) do groups[#groups + 1] = g.name end

    f.waiting, f.said = true, nil
    keep({ path = f.person.path, name = text(1), email = email, phone = listed(text(3), f.person.phone, "number"),
           company = text(4), birthday = text(5), groups = groups },
         function(why)
           f.waiting, f.said = nil, why
           if not why and person_sheet == f then person_sheet = nil end
         end)
  end

  local function remove_person()
    local f = person_sheet

    if f.waiting then return end

    f.waiting = true
    win:ask(REMOVE, f.person.path, function(r, why)
      f.waiting = nil

      if r and r.ok then
        took(r.all)
        said = f.person.name .. " is in the Trash"
        print("mail: contact in the Trash: " .. f.person.path)
        if person_sheet == f then person_sheet = nil end
      else
        f.said = tostring(r and r.why or why)
      end
      dirty = true
    end, "keep")
  end

  ------------------------------------------------------------------------
  -- Drawing.
  ------------------------------------------------------------------------

  sender_spots = {}                 -- the senders drawn, each pressed for its card
  local card_box, buttons = nil, {}

  -- A sender drawn at a place, which opens the card when it is pressed.
  function sender_spot(x, y, w, h, name, address)
    if tostring(address or "") == "" then return end

    sender_spots[#sender_spots + 1] = { x = x, y = y, w = w, h = h, who = { name = name or "", address = address } }

    if #sender_spots == 1 then
      local where = ("%d,%d"):format(x + 14, y + h // 2)

      if where ~= said_at.sender then
        said_at.sender = where
        print("mail: sender at " .. where)
      end
    end
  end

  -- The buttons in a row, the last at the right edge.
  local function button_row(s, list, right, y)
    buttons = list

    for i = #list, 1, -1 do
      local b = list[i]

      b.w, b.h = pk.button_width(b.text), 31
      b.x, b.y = b.at or right - b.w, y
      if not b.at then right = b.x - 8 end
      pk.button(s, b)
    end
  end

  local function draw_card(s)
    local p, kept = shown_person()
    local c = person_card
    local gh = gfx.height()
    local rows = {}

    local function row(label, value)
      if value ~= "" then rows[#rows + 1] = { label, value } end
    end

    for _, e in ipairs(p.email) do row(e.label ~= "" and e.label:gsub("^%l", string.upper) or "Email", e.address) end
    for _, e in ipairs(p.phone) do row(e.label ~= "" and e.label:gsub("^%l", string.upper) or "Phone", e.number) end
    row("Company", p.company)
    row("Birthday", p.birthday)
    row("Groups", table.concat(p.groups, ", "))

    if c.seen and c.seen.count > 0 then
      local since = c.seen.count > 1 and c.seen.year
      row("Seen", ("%d %s%s"):format(c.seen.count, c.seen.count == 1 and "message" or "messages",
                                     since and " since " .. since or ""))
    end

    if c.said then row("", c.said) end

    local h = 14 + AVATAR + 12 + #rows * (gh + 8) + 8 + 31 + 14
    local x, y = W - 14 - CARD_W, L.head + 58

    card_box = { x = x, y = y, w = CARD_W, h = h }
    s:fill_round(x + 2, y + 4, CARD_W, h, 0x30000000, theme.radius.window)
    s:fill_round(x, y, CARD_W, h, theme.raised, theme.radius.window)
    s:frame_round(x, y, CARD_W, h, theme.line_soft, theme.radius.window)

    local initial = utf8.char(utf8.codepoint(p.name ~= "" and p.name or "?", 1)):upper()
    local cx, cy = x + 14 + AVATAR // 2, y + 14 + AVATAR // 2
    local tx = x + 14 + AVATAR + 10

    s:disc(cx, cy, AVATAR // 2, disc_of(p.name))
    s:text(cx - gfx.measure(initial, "title") // 2, cy - gfx.height("title") // 2, initial, 0xffffffff, nil, "title")
    s:text(tx, cy - gfx.height("title"), ui.fitted(p.name, x + CARD_W - 14 - tx, "title"), theme.text, nil, "title")
    s:text(tx, cy + 1, kept and "in your contacts" or "not in your contacts", theme.text_dim, nil, "ui")

    local ry = y + 14 + AVATAR + 12

    for _, r in ipairs(rows) do
      s:text(x + 14, ry, r[1], theme.text_dim, nil, "ui")
      s:text(x + 14 + 70, ry, ui.fitted(r[2], CARD_W - 28 - 70, "ui"), theme.text, nil, "ui")
      ry = ry + gh + 8
    end

    local list = {}

    if c.address ~= "" then list[1] = { text = "Copy", run = copy_address } end

    if kept then
      list[#list + 1] = { text = "Send Card", run = send_card }
      list[#list + 1] = { text = "Edit\u{2026}", run = open_person_sheet }
    else
      list[#list + 1] = { text = "Add to Contacts", go = true, disabled = c.waiting, run = add_contact }
    end

    button_row(s, list, x + CARD_W - 14, y + h - 14 - 31)
  end

  local function draw_sheet_(s)
    local f = person_sheet
    local note = f.said or f.waiting and "Saving\u{2026}" or nil
    local h = 20 + gfx.height("title") + 14 + #f.fields * 40 + (note and gfx.height() + 6 or 0) + 10 + 31 + 20
    local x, y = (W - SHEET_W) // 2, L.head + 40

    s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)
    s:fill_round(x, y, SHEET_W, h, theme.window, theme.radius.window)
    s:frame_round(x, y, SHEET_W, h, theme.line_soft, theme.radius.window)

    local ry = y + 20

    s:text(x + 22, ry, "Contact", theme.text, nil, "title")
    ry = ry + gfx.height("title") + 14

    for i, field in ipairs(f.fields) do
      local e = field.edit

      s:text(x + 22, ry + (30 - gfx.height()) // 2, field.label, theme.text_dim, nil, "ui")
      e.x, e.y, e.w, e.h = x + 22 + 80, ry, SHEET_W - 44 - 80, 30
      e:draw(s, i == f.focus)
      ry = ry + 40
    end

    if note then
      s:text(x + 22, ry, ui.fitted(note, SHEET_W - 44, "ui"), f.said and theme.bad or theme.text_dim, nil, "ui")
    end

    button_row(s, {
      { text = "Move to Trash", at = x + 22, disabled = f.waiting, run = remove_person },
      { text = "Cancel", run = function() person_sheet = nil end },
      { text = "Save", go = true, disabled = f.waiting, run = save_person },
    }, x + SHEET_W - 22, y + h - 20 - 31)
  end

  function draw_person(s)
    card_box, buttons = nil, {}

    if person_sheet then draw_sheet_(s) elseif person_card then draw_card(s) end
  end

  ------------------------------------------------------------------------
  -- Keys, presses and names.
  ------------------------------------------------------------------------

  -- The sheet's field with the keyboard.
  function person_field()
    return person_sheet and person_sheet.fields[person_sheet.focus].edit
  end

  function person_key(k, mods, c)
    if k == keys.ESCAPE then
      person_card, person_sheet = nil, nil
    elseif person_card then
      return false
    elseif k == keys.TAB then
      local n = #person_sheet.fields
      local by = mods & keys.SHIFT ~= 0 and -1 or 1

      person_sheet.focus = (person_sheet.focus - 1 + by) % n + 1
      person_field():edit("selectall")
    elseif k == keys.ENTER or k == 10 then
      save_person()
    else
      if person_sheet.waiting or not person_field():key(c) then return false end
      person_sheet.said = nil
    end

    return true
  end

  -- True when the press was the card's or the sheet's. One beside the card
  -- puts it away.
  function press_person(x, y, mods)
    if not (person_card or person_sheet) then return false end

    for _, b in ipairs(buttons) do
      if pk.inside(b, x, y) then
        if not b.disabled then pk.hold(b, b.run) end
        return true
      end
    end

    if person_card then
      if card_box and not pk.inside(card_box, x, y) then person_card = nil end
      return true
    end

    if y < L.head then win:take_hold(x, y) return true end

    for i, f in ipairs(person_sheet.fields) do
      if f.edit:press(x, y, mods) then
        person_sheet.focus, field_held = i, f.edit
        return true
      end
    end

    return true
  end

  function press_sender(x, y)
    for _, p in ipairs(sender_spots) do
      if pk.inside(p, x, y) then
        open_card(p.who)
        return true
      end
    end
  end

  -- What the card and the sheet hold, by name, for Automations and the harness.
  function person_controls(out)
    for _, b in ipairs(buttons) do
      out[#out + 1] = { kind = "button", label = b.text, press = b.run, disabled = b.disabled and true or false }
    end

    if person_sheet then
      for _, f in ipairs(person_sheet.fields) do
        out[#out + 1] = { kind = "field", label = f.label, read = function() return f.edit.text end,
                          write = function(text)
                            f.edit:set_text(text)
                            person_sheet.said = nil
                          end }
      end
    else
      out[#out + 1] = { kind = "display", label = "Contact", read = function()
        if not person_card then return "" end
        local p, kept = shown_person()
        return ("%s, %s"):format(p.name, kept and "in your contacts" or "not in your contacts")
      end }
      out[#out + 1] = { kind = "display", label = "Seen", read = function()
        local seen = person_card and person_card.seen
        return tostring(seen and seen.count or "")
      end }
    end
  end
end
