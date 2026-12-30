-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- screenthumb: the thumbnail a screenshot shows after it is taken
-- (`docs/screenshot.md` S5, drawn in `docs/screenshot.html`).
--
--   use("/Kosmos/Libraries/screenthumb.lua").show{ picture = surface,
--     path = "/Home/Captures/...", place = "Captures" }
--
-- A banner in the bottom right corner: it takes a press and never the
-- keys. It stays six seconds, and while the pointer is on it, when its
-- buttons show: Copy, Mark Up, Add to Backlog, Show in Tracker and Move to
-- Trash. A press on the picture opens it; a drag carries the file. Writing `close`
-- to /Running/Screenshot Thumbnail puts it away, which the next capture
-- does.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local theme = ui.theme

local M = {}

local PAD, PIC_W, PIC_H, BTN, GAP = 10, 248, 140, 26, 8
local STAY_S = 6
local LENT = "screenshot-thumb"

local function say(text) print("screenshot: " .. text) end

local function launch(program, args)
  fs.send("/Running/wm", { type = "launch", program = program, args = args, wait = false })
end

-- Shows the thumbnail and returns when it has gone.
function M.show(spec)
  local picture, path = spec.picture, spec.path
  local pw, ph = picture:size()
  local small = ui.type("small")
  local name_h = gfx.height(small)
  local W, H = PIC_W + 2 * PAD, PAD + PIC_H + GAP + name_h + GAP + BTN + PAD

  local screen_w, screen_h = ui.screen()
  local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
  local bottom = (tonumber(wa.y) or 0) + (tonumber(wa.h) or screen_h)
  local X = screen_w - (tonumber(wa.right) or 0) - 22 - W
  local Y = bottom - 12 - H

  -- The picture shrunk into the box with its shape kept.
  local thumb = gfx.surface{ w = PIC_W, h = PIC_H }
  local k = math.min(PIC_W / pw, PIC_H / ph)
  local tw, th = math.max(1, math.floor(pw * k)), math.max(1, math.floor(ph * k))

  thumb:fill(0, 0, PIC_W, PIC_H, theme.sunken)
  thumb:stretch(picture, 0, 0, pw, ph, (PIC_W - tw) // 2, (PIC_H - th) // 2, tw, th, nil, true)
  ui.lend_picture(LENT, thumb)

  local win

  win = ui.window{ title = "Screenshot Thumbnail", w = W, h = H, x = X, y = Y, banner = true,
                   properties = { close = { get = function() return "" end,
                                            set = function() win:close() end } } }

  if not win then
    say("no thumbnail window")
    return
  end

  local root = ui.view{ x = 0, y = 0, w = W, h = H }
  local size = ("%d \u{00d7} %d"):format(pw, ph)

  function root:draw(g)
    g:fill(0, 0, self.w, self.h, "window")
    g:lent(PAD, PAD, PIC_W, PIC_H, LENT, PIC_W, PIC_H)
    g:frame_round(PAD, PAD, PIC_W, PIC_H, theme.line_soft, theme.radius.control)

    local y = PAD + PIC_H + GAP

    g:text(PAD, y, spec.place, theme.text, nil, small)
    g:text(W - PAD - gfx.measure(size, small), y, size, theme.text_dim, nil, small)
  end

  -- A press opens the picture; moved four pixels, it is a drag of the file.
  local press

  function root:mouse(action, x, y)
    if action == "press" then
      if x >= PAD and x < PAD + PIC_W and y >= PAD and y < PAD + PIC_H then
        press = { x = x, y = y }
        return true
      end

      return false
    end

    if not press then return false end

    if action == "move" and not press.dragging
       and math.abs(x - press.x) + math.abs(y - press.y) > 4 then
      press.dragging = true
      ui.drag(win, "files", path, path:match("([^/]+)$"))
      say("the file dragged")
    elseif action == "release" then
      if not press.dragging then
        local program = use("/Kosmos/Libraries/filetypes.lua").opener(path, fs.getattr(path))

        if program then launch(program, files.quote(path)) end
        say("the picture opened with " .. tostring(program))
        win:close()
      end

      press = nil
    end

    return true
  end

  local by = H - PAD - BTN
  local copy = ui.button{ text = "Copy", icon = "copy", go = true, x = PAD, y = by, h = BTN }
  local markup = ui.iconbutton{ icon = "markpen", name = "Mark Up" }
  local backlog = ui.iconbutton{ icon = "all", name = "Add to Backlog" }
  local tracker = ui.iconbutton{ icon = "folder", name = "Show in Tracker" }
  local trash = ui.iconbutton{ icon = "trash", name = "Move to Trash" }
  local buttons = { copy, markup, backlog, tracker, trash }

  if copy.fit then copy:fit() end
  copy.h = BTN

  local bx = W - PAD

  for i = #buttons, 2, -1 do
    local b = buttons[i]

    bx = bx - b.w
    b.x, b.y = bx, by
    bx = bx - 4
  end

  win:add(root)

  for _, b in ipairs(buttons) do
    b.hidden = true
    win:add(b)
  end

  -- What the window it was dropped on did with it.
  function win:on_dropped(ok, count, why)
    say(ok and ("the file dropped, %d taken"):format(count or 0) or ("the drop refused: " .. tostring(why)))
    if ok then win:close() end
  end

  copy.on_click = function()
    local ok, why = wmproto.copy_kinds{ picture = picture, files = { path } }

    say(ok and "copied, the picture and the file" or ("not copied: " .. tostring(why)))
    win:close()
  end

  markup.on_click = function()
    launch("photo", "--markup " .. files.quote(path))
    say("marked up in Photo")
    win:close()
  end

  backlog.on_click = function()
    launch("backlog", "new " .. files.quote(path))
    say("added to Backlog")
    win:close()
  end

  tracker.on_click = function()
    launch("tracker", files.quote(path:match("^(.*)/[^/]*$") or "/Home"))
    say("shown in Tracker")
    win:close()
  end

  trash.on_click = function()
    local moved, why = files.to_trash(path)

    say(moved and ("moved to the Trash, " .. moved) or ("not moved to the Trash: " .. tostring(why)))
    win:close()
  end

  -- The buttons while the pointer is on it, and six seconds after it left.
  local over = false
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local since = sys.ticks()

  wmproto.track(win.handle, true)

  win.on_hover = function(_, x, y)
    local now = x >= 0 and y >= 0 and x < W and y < H

    if now ~= over then
      over = now
      for _, b in ipairs(buttons) do b.hidden = not over end
      win.dirty = true
      say(over and "the pointer on the thumbnail" or "the pointer left the thumbnail")
    end

    since = sys.ticks()
    return true
  end

  win.on_frame = function()
    if not over and not press and sys.ticks() - since > STAY_S * hz then
      say("the thumbnail went")
      win:close()
    end
  end

  say(("thumbnail at %d,%d %dx%d, Copy at %d,%d, Mark Up at %d,%d, Add to Backlog at %d,%d, "
       .. "Show in Tracker at %d,%d, Move to Trash at %d,%d"):format(X, Y, W, H,
       X + copy.x + copy.w // 2, Y + by + BTN // 2, X + markup.x + 13, Y + by + 13, X + backlog.x + 13, Y + by + 13,
       X + tracker.x + 13, Y + by + 13, X + trash.x + 13, Y + by + 13))
  win:run()

  ui.lend_picture(LENT, nil)
  thumb:free()
end

return M
