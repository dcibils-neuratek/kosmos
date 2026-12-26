-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's folder sheet (`docs/mailrework.md` R3): New Folder, Rename, and Move
-- to Trash asked first. `maild` does each at the server, and the sheet stays,
-- with the server's own words when it refuses, until it is done.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

local names = use("/Kosmos/Libraries/mailnames.lua")

return function(_ENV)

  folder_sheet = nil

  local ACTS = { new = "Create", rename = "Rename", trash = "Move to Trash" }
  local asked = 0
  local heard = {}                  -- by account, the last answer taken

  -- `act` on `b`: "new" makes a folder inside it, or at the top when it is a
  -- mailbox with a use of its own, or nil.
  function open_folder_sheet(act, a, b)
    if act == "new" and b and b.use then b = nil end

    folder_sheet = { act = act, account = a.address, box = b }

    if act ~= "trash" then
      folder_sheet.edit = pk.textfield{ hint = "Name", icon = "folder",
                                        text = act == "rename" and names.leaf(a.boxes, b) or nil }
      folder_sheet.edit:edit("selectall")
    end

    print(("mail: folder sheet %s %s"):format(act, b and b.title or a.address))
  end

  local function heading(a, b)
    if folder_sheet.act == "rename" then return ("Rename %s"):format(b.label) end
    if folder_sheet.act == "trash" then return ("Move %s to the Trash?"):format(b.label) end

    return b and ("New Folder in %s"):format(b.label) or "New Folder"
  end

  -- What goes with a folder, said before it goes.
  local function going(a, b)
    local inside = #names.below(a.boxes, b) - 1
    local with = inside > 0 and (" and the %s in it"):format(inside == 1 and "folder" or inside .. " folders") or ""

    if a.gmail then return ("This folder%s will go. The messages stay in All Mail."):format(with) end

    return ("The messages in this folder%s go to the Trash."):format(with)
  end

  -- `words`, without the code a server puts before its own.
  local function says(words)
    words = words:gsub("%[[%u%d%-]+%]%s*", ""):gsub("^%l", string.upper)
    folder_sheet.said, folder_sheet.waiting = words, nil
    print("mail: folder sheet says " .. words)
  end

  function folder_go()
    local f = folder_sheet

    if not f or f.waiting then return end

    local a = account_of(f.account)

    if not a then folder_sheet = nil return end

    if f.edit then
      local _, why = names[f.act == "new" and "inside" or "beside"](a.boxes, f.box, f.edit.text)

      if why then return says(why) end
    end

    asked = asked + 1
    f.waiting, f.said = ("%d-%d"):format(sys.ticks(), asked), nil

    win:ask(ASK_MAILD, { { type = "folder", act = f.act, account = f.account, id = f.waiting,
                           mailbox = f.box and f.box.name, name = f.edit and f.edit.text } },
            function(refused, why)
              if folder_sheet == f and (not refused or refused[1]) then
                says(refused and refused[1]:gsub("^folder: ", "") or tostring(why))
              end
            end, "folder")
  end

  -- What `maild` says of a folder asked for: the sheet put away, or why it was
  -- refused. The mailbox shown is followed to its new name.
  function folder_heard()
    for _, a in ipairs(accounts) do
      local f = a.folder

      if f and heard[a.address] ~= f.id then
        heard[a.address] = f.id

        if folder_sheet and folder_sheet.waiting == f.id then
          if f.ok then folder_sheet = nil else says(f.why or "The server refused.") end
        end

        if f.ok and f.was and current and current.account and current.account.address == a.address
           and current.box.name == f.was then
          local b = f.name and box_of(a, f.name) or not box_of(a, f.was) and box_for(a, "inbox")

          if b then open_box(a, b) end
        end
      end
    end
  end

  local buttons = {}

  function draw_folder_sheet(s)
    buttons = {}

    if not folder_sheet then return end

    local f = folder_sheet
    local a = account_of(f.account)

    if not a then folder_sheet = nil return end

    s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)

    local cw, line = 400, gfx.height()
    local note = f.said or f.waiting and "Asking the server\u{2026}" or f.act == "trash" and going(a, f.box)
                 or tostring(a.name or a.address)
    local lines = ui.wrapped(note, cw - 44, "ui", 4)
    local ch = 20 + gfx.height("title") + 14 + (f.edit and 30 + 10 or 0) + #lines * line + 20 + 31 + 20
    local cx, cy = (W - cw) // 2, L.head + 60
    local y = cy + 20

    s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
    s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
    s:text(cx + 22, y, ui.fitted(heading(a, f.box), cw - 44, "title"), theme.text, nil, "title")
    y = y + gfx.height("title") + 14

    if f.edit then
      local e = f.edit

      e.x, e.y, e.w, e.h = cx + 22, y, cw - 44, 30
      e:draw(s, true)
      y = y + 40
    end

    for i, words in ipairs(lines) do
      s:text(cx + 22, y + (i - 1) * line, words, f.said and theme.bad or theme.text_dim, nil, "ui")
    end

    local go = { text = ACTS[f.act], go = true, disabled = f.waiting ~= nil, run = folder_go }
    local cancel = { text = "Cancel", run = function() folder_sheet = nil end }

    go.w, cancel.w = pk.button_width(go.text), pk.button_width(cancel.text)
    go.h, cancel.h = 31, 31
    go.x, go.y = cx + cw - 22 - go.w, cy + ch - 20 - 31
    cancel.x, cancel.y = go.x - 8 - cancel.w, go.y
    pk.button(s, cancel)
    pk.button(s, go)
    buttons = { go, cancel }
  end

  function folder_key(k, _, c)
    if k == keys.ESCAPE then
      folder_sheet = nil
    elseif k == keys.ENTER or k == 10 then
      folder_go()
    else
      return folder_sheet.edit ~= nil and not folder_sheet.waiting and folder_sheet.edit:key(c)
    end

    return true
  end

  function press_folder_sheet(x, y, mods)
    for _, b in ipairs(buttons) do
      if pk.inside(b, x, y) then
        if not b.disabled then pk.hold(b, b.run) end
        return
      end
    end

    local e = folder_sheet.edit

    if e and e:press(x, y, mods) then field_held = e end
  end

  -- The sheet's controls by name, for Automations and the harness.
  function folder_controls(out)
    local f = folder_sheet

    if f.edit then
      out[#out + 1] = { kind = "field", label = "Name", read = function() return f.edit.text end,
                        write = function(text) f.edit:set_text(text) end }
    end

    out[#out + 1] = { kind = "display", label = "Says", read = function() return f.said or "" end }
    out[#out + 1] = { kind = "button", label = ACTS[f.act], press = folder_go, disabled = f.waiting ~= nil }
    out[#out + 1] = { kind = "button", label = "Cancel", press = function() folder_sheet = nil end }
  end
end
