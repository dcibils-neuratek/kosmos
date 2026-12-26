-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Sites' icons: where they are kept, read back as surfaces, and drawn
-- (`docs/webkit.md`, *JetSki's start page*). A site with no icon is drawn
-- as its first letter on a colour. JetSki keeps them as sites are visited,
-- and any application may draw them.
--
-- `fs` is the global every process has; the host test hands it one in
-- memory (`tools/test_siteicons.lua`).

local siteicons = {}

siteicons.DIR = "/Home/Settings/Site Icons"

-- How long an icon is kept before it is fetched again, in seconds.
siteicons.FRESH = 30 * 86400

-- The longest name `/Home` keeps, in bytes.
local NAME_MOST = 64

-- The colours a letter is on, light and dark alike.
local COLOURS = { 0xff3a7be0, 0xff2b9a66, 0xffe0623a, 0xff8a5cd6,
                  0xffd08a1e, 0xff1f8fa6, 0xffc2416b, 0xff5a6b7d }

-- Surfaces by host; false for a host with no icon.
local kept = {}

-- An address's host, without its port or `www.`. Text that is not an
-- address is returned in lower case.
function siteicons.host(address)
  local text = tostring(address or "")
  local h = text:match("^%a[%w+.%-]*://([^/?#]+)") or text

  return (h:gsub("^.*@", ""):gsub(":%d+$", ""):lower():gsub("^www%.", ""))
end

-- The file an address's icon is kept in, or nil when it can have none: an
-- address off the web, or a host that is no file's name.
function siteicons.path(address)
  if not tostring(address or ""):match("^https?://") then return nil end

  local name = siteicons.host(address) .. ".png"

  if #name > NAME_MOST or not name:match("^[%w%-][%w%.%-]*$") then return nil end

  return siteicons.DIR .. "/" .. name
end

-- Whether an address's icon should be fetched: it has none, or one older
-- than `FRESH`. `now` is seconds since 1970, or nil without a clock.
function siteicons.wanted(address, now)
  local path = siteicons.path(address)
  if not path then return false end

  local attrs = fs.getattr(path)
  if not attrs then return true end

  local at = tonumber(attrs.modified)
  return now ~= nil and at ~= nil and now - at > siteicons.FRESH
end

-- Whether a picture fills its square: its four corners are not clear.
local function square(s)
  local w, h = s:size()

  for _, at in ipairs{ { 0, 0 }, { w - 1, 0 }, { 0, h - 1 }, { w - 1, h - 1 } } do
    if (s:get(at[1], at[2]) >> 24) & 255 < 255 then return false end
  end

  return true
end

-- An address's icon as a surface, or nil.
function siteicons.surface(address)
  local path = siteicons.path(address)
  if not path then return nil end

  local host = siteicons.host(address)

  if kept[host] == nil then
    local bytes = fs.getattr(path) and fs.read(path)
    local ok, s = pcall(gfx.png, bytes or "")

    -- Corners as round as a letter's tile has, unless the icon has a shape
    -- of its own on a clear ground.
    if ok and s and square(s) then s:cut_round((s:size()) * 10 // 64) end
    kept[host] = ok and s or false
  end

  return kept[host] or nil
end

-- An address's icon read again the next time it is drawn; every icon's
-- without one.
function siteicons.forget(address)
  if address then kept[siteicons.host(address)] = nil else kept = {} end
end

-- Hosts that had no icon looked for again.
function siteicons.look_again()
  for host, s in pairs(kept) do
    if not s then kept[host] = nil end
  end
end

-- The icons of hosts not in `keep` deleted. Returns how many.
function siteicons.tidy(keep)
  local gone = 0

  for _, name in ipairs(fs.list(siteicons.DIR) or {}) do
    local host = name:match("^(.+)%.png$")

    if host and not keep[host] then
      fs.send(siteicons.DIR .. "/" .. name, { type = "delete" })
      kept[host] = nil
      gone = gone + 1
    end
  end

  return gone
end

-- A host's first letter as a capital, and the colour it is on.
function siteicons.letter(address)
  local h = siteicons.host(address)
  local first = h:match("^[%z\1-\127\194-\244][\128-\191]*") or "?"
  local sum = 0

  for i = 1, #h do sum = sum + h:byte(i) end

  return first:upper(), COLOURS[sum % #COLOURS + 1]
end

-- An address's icon drawn in the middle of a square of `size`, on a
-- square of `ground` when one is given and the icon does not fill it. A
-- small icon is not made larger. Returns false when there is no icon.
function siteicons.draw_icon(g, x, y, size, address, radius, ground)
  local s = siteicons.surface(address)
  if not s then return false end

  local name = "siteicon:" .. siteicons.host(address)
  local sw, sh = s:size()
  local side = math.min(size, sw < 48 and sw or size)
  local w, h = side, side * sh // sw
  if h > side then w, h = side * sw // sh, side end

  if side < size and ground then g:fill_round(x, y, size, size, ground, radius) end
  use("/Kosmos/Libraries/ui.lua").lend_picture(name, s)
  g:lent(x + (size - w) // 2, y + (size - h) // 2, w, h, name, sw, sh, true)
  return true
end

-- A site drawn in a square of `size`: its icon, or its letter in `face` on
-- a square with corners of `radius`.
function siteicons.draw(g, x, y, size, address, radius, face, ground)
  if siteicons.draw_icon(g, x, y, size, address, radius, ground) then return end

  local ch, colour = siteicons.letter(address)

  g:fill_round(x, y, size, size, colour, radius)
  g:text(x + (size - gfx.measure(ch, face)) // 2, y + (size - gfx.height(face)) // 2, ch,
         0xffffffff, nil, face)
end

return siteicons
