-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The themes that ship, read on the host by the parser the desktop uses.
--
-- A theme names its faces since 22 September 2026 (`roadmap.md` 5s,
-- `docs/plex.html`): Diego asked for one called Plex that looks "exactly as
-- the mockup", and then "like a theme is a complete color scheme + font
-- selection?". What this holds, without booting anything:
--
--   every shipped theme reads with no complaint and names all five roles;
--   every face it names is a file in `assets/fonts/`, by the rule `gfx.c`'s
--   `font_asset` resolves names with - so a theme cannot name a face the
--   image does not carry and fall back to the bitmap in silence;
--   every look (`docs/looks.html`) names the faces the kit ships
--   with and paint words that can be read on their windows and Deskbar;
--   Plex was the colours and faces `docs/plex.html` lists, until 1 December 2026;
--   a line that is not a face and a size is told, and a role a file leaves
--   out comes from the defaults - which a theme setting a role never
--   changes, because the tables are copied;
--   and `theme.apply` puts a theme's colours in force and never its faces.
--
-- Run from the top of the tree by `make host-check`, which hands it the
-- font files: `build/host/lua tools/test_theme.lua assets/fonts/*.ttf`.

local theme = dofile("user/lib/theme.lua")
-- The looks are files on the machine, `/Kosmos/Themes/<Name>.theme`, which
-- `themes.lua` reads with `fs.read`; here they are the tree's.
fs = fs or { read = function(path)
  local f = io.open((path:gsub("^/Kosmos/Themes/", "user/themes/")), "rb")

  if not f then return nil end

  local text = f:read("a")
  f:close()
  return text
end }

local themes = dofile("user/lib/themes.lua")

local checks, fails = 0, 0

local function check(ok, what)
  if ok then
    checks = checks + 1
  else
    fails = fails + 1
    print("  " .. what)
  end
end

-- `gfx.c`'s names: the file's stem, lower case, `-regular` dropped. The
-- files are the Makefile's `FONT_FILES`, handed over as arguments - the
-- list the image embeds, rather than a directory read a second way.
local names = {}

for _, file in ipairs(arg) do
  local stem = file:match("([^/]+)%.[ot]tf$")

  if stem then
    stem = stem:lower():gsub("%-regular$", "")
    names[#names + 1] = stem
  end
end

check(#names >= 10, "the image embeds " .. #names .. " faces; were "
      .. "FONT_FILES handed over?")

-- An exact name first, then a prefix - `font_asset`'s order.
local function resolves(want)
  for _, n in ipairs(names) do
    if n == want then return n end
  end

  for _, n in ipairs(names) do
    if n:sub(1, #want) == want and #want > 0 then return n end
  end

  return nil
end

-- 1. Every theme that ships: no complaint, five faces, each one carried.
for _, name in ipairs(themes.order) do
  local p, said = theme.read(themes[name], "dark")

  check(p and #said == 0,
        name .. " was not read cleanly: " .. table.concat(said or {}, "; "))
  check(p and p.name == name, name .. " calls itself " .. tostring(p and p.name))

  for _, role in ipairs(theme.roles) do
    local f = p and p.fonts and p.fonts[role]

    check(f and type(f.font) == "string" and math.type(f.px) == "integer",
          name .. " names no face for " .. role)

    if f then
      check(resolves(f.font) ~= nil,
            name .. "'s " .. role .. " is " .. tostring(f.font)
            .. ", which is no face in assets/fonts")
    end
  end
end

-- 2. The looks (`docs/looks.html`, roadmap 5y): each names the faces
-- the kit ships with, so a look changes colour and never the words' size -
-- and each paints a Deskbar whose words can be read on it.
local function luminance(c)
  return 0.2126 * ((c >> 16) & 0xff) + 0.7152 * ((c >> 8) & 0xff)
         + 0.0722 * (c & 0xff)
end

--
-- **Five, and the number is a decision rather than a count.**
--
-- This asked for four, and it was right to: Diego on 22 September 2026,
-- "Too many config options make the system vulnerable to changes and
-- complicated", and "Let's just make 3 or 4 good design options in colors
-- and fonts and stick to those". A check on the number is how that decision
-- stays true when somebody adds a look without thinking about it.
--
-- Endeavour is the fifth and he asked for it by name on 23 September, with
-- two screenshots of a GNOME desktop: "can we make a new theme called
-- endeavor and has the same colors and asthetics as the screenshots i
-- uploaded from linux". So the number moves because he moved it, which is
-- the only reason it may move - and it is still a number, so the next one
-- is a conversation rather than a commit.
--
-- **Six since 3 October**: Night, which he asked for by name with
-- photographs of Googlebook and agreed in `docs/dock.html` - "4. night".
--
--
-- **Eleven since 8 October**: Aurora, Amethyst, Ember, Sakura and Meadow,
-- which Diego asked for - "3 dark ones and 2 light ones".
--
--
-- **Twelve since 17 November**: Starlight, worn by the Starlight desktop and
-- offered among the looks - Diego, "yes to starlight but dont replace the
-- current astra one" (`docs/astra.md`, *Identity*) - and since that desktop
-- was removed on 29 November, one of Astra's looks for its colours.
--
--
-- **Fourteen since 18 November**: Liquid Glass and Liquid Glass Night -
-- Diego, "Let's call it Liquid Glass", "Love the Liquid Glass!"
-- (`docs/astra.md`, *Liquid Glass*, L1).
--
--
-- **Six since 1 December 2026**: Starlight, Endeavour, Aurora, Studio,
-- Night and Meadow. Diego: "we will leave just 6 theme looks to select",
-- with Liquid Glass Night renamed Night. Amethyst, Classic, Ember, Liquid
-- Glass, the old Night, Plex, Plex Night and Sakura went.
--
-- **Five since the same evening**: "i think we should just stick with 5
-- themes", "remove night theme".
--
check(#themes.order == 5, "there are " .. #themes.order .. " looks, not five")

for _, name in ipairs(themes.order) do
  local p = theme.read(themes[name], "dark")

  check(type(themes.titles[name]) == "string",
        name .. " has no title to be shown by")

  for _, role in ipairs(theme.roles) do
    local want, got = theme.default_fonts[role], p.fonts[role]

    check(got.font == want.font and got.px == want.px,
          name .. "'s " .. role .. " is " .. got.font .. " " .. got.px
          .. ", not the " .. want.font .. " " .. want.px .. " every look has")
  end

  check(math.abs(luminance(p.window) - luminance(p.text)) >= 100,
        name .. "'s words are too close to its windows to read")
  check(luminance(p.stamp) >= 160,
        name .. "'s version text is too dark to read over the wallpaper and its black shadow")
  -- A title's words are drawn in one colour on a focused tab and an idle
  -- one, so both have to hold them: the dark looks' first idle tabs were
  -- the slate of their windows, and every unfocused title vanished. The
  -- focused pair is the Deskbar's too (`roadmap.md` 5y).
  check(math.abs(luminance(p.tab) - luminance(p.tab_text)) >= 100,
        name .. "'s title words are too close to its focused tab to read")
end

-- 2b. The glass (`docs/astra.md`, *Liquid Glass*, LG1). No look that ships
-- has glass windows since Night went on 1 December 2026; Starlight's floating
-- surfaces are glass, and every other look is not, and says so with noughts
-- rather than by leaving the keys out. The glass windows and the rim stay a
-- thing a look may ask for - a person's own - and `GLASS` below is one,
-- Night's glass as it was, which the checks after it apply.
local GLASS = [[
glass = frosted
glass_tint = #6616182c
glass_blur = 24
bevel = 12
refraction = 60
split = 20
specular = 60
rim_front = #ffc878
]]

do
  local glassy = {}
  -- Starlight's nebula glass (S3): its floating surfaces glass, its
  -- windows not, no rim, and the gradient, the dust and the horizon.
  local nebula = { starlight = true }

  for _, name in ipairs(themes.order) do
    local p, said = theme.read(themes[name], "dark")

    check(#said == 0, name .. " has lines its reader refused: "
          .. table.concat(said, "; "))

    if glassy[name] then
      check(p.glass == "frosted", name .. "'s glass is " .. tostring(p.glass)
            .. ", not frosted")
      check(p.glass_tint >> 24 > 0 and p.glass_tint >> 24 < 0xff,
            name .. "'s tint is not translucent: " .. ("%08x"):format(p.glass_tint))
      check(p.glass_blur > 0 and p.bevel > 0, name .. " has no frost or no rim")
      for _, k in ipairs({ "refraction", "split", "specular" }) do
        check(p[k] > 0 and p[k] <= 100, name .. "'s " .. k .. " is " .. p[k])
      end
      check(p.rim_front >> 24 == 0xff, name .. " has no warm rim")
      check(p.glass_windows == true, name .. "'s windows are not glass")
      check(p.glass_top == 0 and p.glass_bottom == 0 and p.grain == 0 and p.horizon == 0,
            name .. " says Starlight's nebula")
    elseif nebula[name] then
      check(p.glass == "frosted" and p.glass_blur > 0, name .. " is not frosted glass")
      check(p.glass_tint >> 24 > 0 and p.glass_tint >> 24 < 0x80,
            name .. "'s tint is not light: " .. ("%08x"):format(p.glass_tint))
      check(p.glass_windows == false, name .. "'s windows are glass")
      check(p.bevel == 0 and p.refraction == 0 and p.specular == 0,
            name .. " has a rim; its edges are not bent")
      check(p.glass_top >> 24 > 0 and p.glass_bottom >> 24 > p.glass_top >> 24,
            ("%s's nebula is %08x to %08x, not darkening down the screen")
              :format(name, p.glass_top, p.glass_bottom))
      check(p.grain > 0 and p.grain <= theme.GRAIN_MOST, name .. "'s grain is " .. p.grain)
      check(p.horizon == p.tab, ("%s's horizon is %08x, not its amber %08x")
                                  :format(name, p.horizon, p.tab))
    else
      for k, v in pairs(theme.GLASS_NONE) do
        check(p[k] == v, name .. "'s " .. k .. " is " .. tostring(p[k])
              .. ", not " .. tostring(v) .. " - it is not glass")
      end
    end
  end

  -- What a file can get wrong about glass, each told.
  local _, said = theme.read([[
glass = liquid
bevel = 65
refraction = 101
split = -1
glass_tint = #12345
grain = 33
glass_windows = maybe
]], "dark")

  check(#said == 7, "seven bad glass lines gave " .. #said .. " complaints: "
        .. table.concat(said, "; "))
  check((said[1] or ""):find("none, frosted or clear", 1, true),
        "a glass that is not one was told as: " .. tostring(said[1]))
  check((said[2] or ""):find("points from 0 to 64", 1, true),
        "a bevel of 65 was told as: " .. tostring(said[2]))
  check((said[3] or ""):find("percent from 0 to 100", 1, true),
        "a refraction of 101 was told as: " .. tostring(said[3]))
  check((said[6] or ""):find("levels from 0 to 32", 1, true),
        "a grain of 33 was told as: " .. tostring(said[6]))
  check((said[7] or ""):find("yes or no", 1, true),
        "glass_windows = maybe was told as: " .. tostring(said[7]))

  -- Applied after a glass look, a look without glass is not glass.
  theme.apply(theme.read(GLASS, "dark"))
  check(theme.glass == "frosted" and theme.bevel > 0, "a glass look applied is not glass")
  check(theme.glassy(), "a glass look applied is not glassy")
  check(theme.glass_window(), "a glass look's windows are not glass")
  theme.apply(theme.read(themes.starlight, "dark"))
  check(theme.glassy() and not theme.glass_window(),
        "Starlight applied is not glass, or its windows are")
  theme.apply(theme.read(GLASS, "dark"))
  check(theme.glass_window() and theme.horizon == 0 and theme.grain == 0,
        "a glass look after Starlight kept its windows solid or its nebula")

  -- A window's glass: the tint's colour, its alpha halfway to opaque.
  local ground = theme.glass_ground()
  local a, ta = ground >> 24, theme.glass_tint >> 24
  check(ground & 0xffffff == theme.glass_tint & 0xffffff and a > ta and a < 0xff
        and math.abs(a - (ta + 255) / 2) <= 1,
        ("a window's glass is %08x over a tint of %08x"):format(ground, theme.glass_tint))
  theme.apply(theme.read(themes.endeavour, "dark"))
  check(not theme.glassy(), "Endeavour after a glass look is glassy")
  check(theme.glass == "none" and theme.bevel == 0 and theme.glass_tint == 0,
        "Endeavour after a glass look kept its glass: " .. tostring(theme.glass))
  -- The plate, the star and the cut went with the Starlight desktop on 29
  -- November 2026: a look that still says one is told it has no such token.
  theme.style = nil
  local _, told = theme.read("star = yes\nplate = yes\ncut = no\n", "dark")
  check(#told == 3 and (told[1] or ""):find("no token called", 1, true),
        "a look saying star, plate and cut was told as: " .. table.concat(told, "; "))
  theme.apply(theme.read(GLASS, "dark"))

  -- A panel - a sidebar, a foot - is derived for every look, the same
  -- thousandths from its window to its soft line that the panels each
  -- worked out for themselves before it had a name.
  for _, name in ipairs(themes.order) do
    theme.apply(theme.read(themes[name], "dark"))
    check(theme.panel == theme.mix(theme.window, theme.line_soft, 330),
          name .. "'s panel is " .. ("%08x"):format(theme.panel or 0))
  end
  theme.apply(theme.read(GLASS, "dark"))

  -- A built-in palette is not glass because the look before it was.
  theme.apply("dark")
  check(theme.glass == "none", "a built-in palette after a glass look kept the glass")
end

-- 2c. Appearance's Transparency (`docs/astra.md` A4): a look with no glass
-- of its own given the wallpaper's under `wallpaper` and `glass`, its own
-- colour, its windows keeping their ground; `tinted` and `off` no glass at
-- all, a glass look's included; a look applied after the
-- choice worked out at it; a palette that carries the choice worn as it
-- came; and a file from before A4 read as one of the four.
do
  local endeavour = theme.read(themes.endeavour, "dark")
  local starlight = theme.read(themes.starlight, "dark")

  theme.transparency = nil
  theme.apply(endeavour)
  check(not theme.glassy(), "Endeavour is glass with no Transparency said")

  check(theme.transparent("wallpaper") == "wallpaper" and theme.glassy()
        and theme.glass == "frosted" and theme.glass_windows == false
        and theme.glass_blur == theme.GLASS_ANY_BLUR
        and theme.glass_tint == (theme.GLASS_ANY_ALPHA << 24) | (endeavour.window & 0xffffff),
        "wallpaper glass did not give Endeavour the wallpaper's glass in its window colour")
  check(not theme.glass_window(), "wallpaper glass made Endeavour's windows glass")

  theme.transparent("tinted")
  check(not theme.glassy(), "tinted left Endeavour glass")

  theme.transparent("off")
  theme.apply(starlight)
  check(not theme.glassy() and theme.transparency == "off",
        "Starlight applied with Transparency off is still glass")

  theme.transparent("tinted")
  check(not theme.glassy(), "tinted left Starlight glass")

  theme.transparent("wallpaper")
  check(theme.glassy() and theme.glass_tint == starlight.glass_tint,
        "wallpaper glass did not give Starlight its own glass back")

  theme.transparent("glass")
  check(theme.glass_tint == starlight.glass_tint and theme.glass_top == starlight.glass_top,
        "glass did not keep Starlight's own glass")

  local sent = theme.current()
  check(sent.transparency == "glass", "the palette a window is handed does not carry the choice")

  theme.transparent("off")
  theme.apply(sent)
  check(theme.glassy() and theme.transparency == "glass",
        "a palette carrying the choice was worked out again rather than worn")

  check(theme.transparency_of({}) == "wallpaper", "the default is not wallpaper glass")
  check(theme.transparency_of({ live_glass = true }) == "glass", "live glass is not glass")
  check(theme.transparency_of({ transparency = "tinted", live_glass = true }) == "tinted",
        "the choice did not win over the switch it replaced")
  check(theme.transparent("smoke") == "wallpaper", "an unknown choice is not the default")

  theme.transparency = nil
  theme.apply("dark")
end

-- 3. A face chosen for its weight is an exact face the image carries, not
-- a prefix standing in for one. Plex, which this held value for value to
-- `docs/plex.html`, went with the looks on 1 December 2026.
check(resolves("ibmplexsans-semibold") == "ibmplexsans-semibold",
      "Plex Sans SemiBold is not a face the image carries")

-- 4. What a file somebody writes can get wrong, and what it leaves out.
do
  local p, said = theme.read([[
name = mine
font.ui = ibmplexmono 11
font.nope = ibmplexsans 14
font.text = ibmplexsans
font.mono = ibmplexmono 400
]], "dark")

  check(p.fonts.ui.font == "ibmplexmono" and p.fonts.ui.px == 11,
        "a face and a size were not read")
  check(#said == 3, "three bad lines gave " .. #said .. " complaints: "
        .. table.concat(said, "; "))
  check((said[1] or ""):find("no role called `nope`", 1, true),
        "an unknown role was told as: " .. tostring(said[1]))
  check((said[2] or ""):find("not a face and a size", 1, true),
        "a face with no size was told as: " .. tostring(said[2]))
  check((said[3] or ""):find("400 pixels", 1, true),
        "a size of 400 was told as: " .. tostring(said[3]))

  local d = theme.default_fonts
  check(p.fonts.text.font == d.text.font and p.fonts.heading.px == d.heading.px,
        "a role the file left out did not come from the defaults")
  check(d.ui.font == "ibmplexsans" and d.ui.px == 18,
        "setting a theme's role changed the defaults to "
        .. d.ui.font .. " " .. d.ui.px)
end

-- 4b. The fixed layout (`theme.metrics`, roadmap 5x): the same in every
-- look, and a look's faces fit it. `gfx.c` sizes a face so its ascent and
-- descent come to its pixel size, and rounding can add one: so a face of
-- `px` fits a box of `px + 2` with a pixel above and below it.
do
  local m = theme.metrics

  --
  -- The drawings' numbers since 0.10.149 (`roadmap.md` 5zp): a row 32, a
  -- button and a field the dropdown's 31. They were 24, 28 and 26, and a
  -- row of 24 put a 16-pixel face in four pixels of air either side - the
  -- "too close to other elements" Diego saw.
  --
  check(m.row == 32 and m.button == 31 and m.field == 31 and m.tab == 26
        and m.deskbar == 32,
        "the fixed layout is not rows 32, buttons 31, fields 31, tabs 26 "
        .. "and a Deskbar of 32")

  -- The Deskbar's words are the `ui` face, and its box is the bar.
  local box = { ui = math.min(m.row, m.deskbar), text = m.row,
                heading = m.row, mono = m.row, title = m.tab,
                label = m.row }

  for _, name in ipairs(themes.order) do
    local p = theme.read(themes[name], "dark")

    for role, h in pairs(box) do
      local f = p.fonts[role]

      check(f.px + 2 <= h, ("%s's %s face is %d pixels, which does not fit "
                            .. "its %d-pixel box"):format(name, role, f.px, h))
    end
  end

  -- And a theme cannot carry geometry: a padding is a word it does not know.
  local _, said = theme.read("row_pad = 7\nbar_h = 44\n", "dark")

  check(#said == 2 and (said[1] or ""):find("no token called `row_pad`", 1, true)
        and (said[2] or ""):find("no token called `bar_h`", 1, true),
        "a theme that named a row padding and a bar height was told: "
        .. table.concat(said, "; "))
end

-- 5. Applying a theme puts its colours in force and never its faces.
do
  local before = theme.fonts
  local ui_before = theme.fonts.ui.font .. " " .. theme.fonts.ui.px
  local p = theme.read(themes.studio, "dark")

  theme.apply(p)

  check(theme.desktop == p.desktop, "applying Studio did not paint its desktop")
  check(theme.current().bar_h == nil,
        "current() still carries a Deskbar height to other windows, which "
        .. "is the fixed layout's since roadmap 5v")
  check(theme.fonts == before
        and theme.fonts.ui.font .. " " .. theme.fonts.ui.px == ui_before,
        "applying Studio replaced the faces in force with its own, without "
        .. "loading one")
end

-- 5b. The Deskbar is the tab's colour in every look (roadmap 5y): `bar`
-- and `bar_text` are not tokens, so no look can give it colours of its own.
do
  local _, said = theme.read("bar = #e7e7e3\nbar_text = #1e1e1e\n", "dark")

  check(#said == 2 and (said[1] or ""):find("no token called `bar`", 1, true),
        "a theme naming a Deskbar colour was told: " .. table.concat(said, "; "))
end

-- 6. A window's corner, every look's the same since 8 October (Diego:
-- "rounded corners should always stay the same regardless of the color
-- theme") - 18 that morning, 10 by the afternoon ("i want to rever to how
-- it was before, smaller radius", "to all themes the same") - and its
-- shadow, with `flat` and `title_bars`, a desktop's since 0.11.506 (Diego,
-- 18 November: "yes move all three to the desktop"): no look says one, a
-- look that does is told, and the desktop's is worn over every look.
do
  for _, name in ipairs(themes.order) do
    local p = theme.read(themes[name], "dark")

    check(p.corner == theme.CORNER, name .. " has a corner of " .. tostring(p.corner)
          .. ", not every look's " .. theme.CORNER)
    check(p.flat == nil and p.title_bars == nil and p.shadow == nil,
          name .. " says a desktop's style - flat, title_bars or shadow")
  end

  local _, said = theme.read("corner = 6\nshadow = 24\nflat = yes\ntitle_bars = no\n", "dark")

  check(#said == 4 and (said[1] or ""):find("no token called `corner`", 1, true)
        and (said[2] or ""):find("a desktop's style", 1, true)
        and (said[3] or ""):find("a desktop's style", 1, true)
        and (said[4] or ""):find("a desktop's style", 1, true),
        "a look naming its corner, shadow, flat or title_bars was told as: "
        .. table.concat(said, "; "))

  -- No style worn - a window manager started with no desktop, or any
  -- other process given a look's palette: `STYLE_NONE`, whatever came
  -- before.
  theme.style = nil
  theme.apply(theme.read(themes.starlight, "dark"))
  check(theme.metrics.corner == 10 and theme.metrics.shadow == theme.SHADOW
        and theme.flat == true and theme.title_bars == true,
        ("Starlight with no desktop: corner %s, shadow %s, flat %s, title bars %s"):format(
          tostring(theme.metrics.corner), tostring(theme.metrics.shadow),
          tostring(theme.flat), tostring(theme.title_bars)))

  -- The desktop that ships says all three, and wears them over any look.
  local was_use, was_fs = use, fs
  use = function(path)
    assert(path == "/Kosmos/Libraries/theme.lua", path)
    return theme
  end
  local desktops = dofile("user/lib/desktops.lua")
  local want = {
    Astra     = { flat = true, title_bars = false, shadow = 40 },
  }

  for name, w in pairs(want) do
    local f = assert(io.open("user/desktops/" .. name .. ".desktop", "rb"))
    local text = f:read("a")
    f:close()
    local d, why, told = desktops.parse(text, name)

    check(d ~= nil and #told == 0, name .. ".desktop: " .. tostring(why) .. " "
          .. table.concat(told or {}, "; "))
    for _, k in ipairs(theme.STYLE) do
      check(text:find("\n" .. k .. " +="), name .. ".desktop does not say " .. k)
    end
    if d then
      theme.wear(d)
      for _, look in ipairs({ "starlight", "studio", "endeavour", "meadow" }) do
        theme.apply(theme.read(themes[look], "dark"))
        for k, v in pairs(w) do
          check(theme[k] == v, ("%s in %s: %s is %s, not %s"):format(
                look, name, k, tostring(theme[k]), tostring(v)))
        end
        check(theme.metrics.shadow == w.shadow, ("%s in %s: a shadow of %s in force"):format(
              look, name, tostring(theme.metrics.shadow)))
        -- A palette that carries a style of its own - an older
        -- Preferences', or the last desktop's - does not beat it either.
        local carried = theme.read(themes[look], "dark")
        carried.flat, carried.title_bars, carried.shadow = not w.flat, not w.title_bars, 14
        theme.apply(carried)
        check(theme.flat == w.flat and theme.title_bars == w.title_bars
              and theme.metrics.shadow == w.shadow,
              ("%s in %s: a palette's own flat, title bars or shadow won"):format(look, name))
        theme.apply(theme.read(themes[look], "dark"))
        -- And it travels: every other window takes it from the palette.
        local sent = theme.current()
        check(sent.flat == w.flat and sent.title_bars == w.title_bars and sent.shadow == w.shadow,
              ("%s in %s: the palette sent does not carry the style"):format(look, name))
      end
    end
  end

  local d, _, told = desktops.parse("shell = deskbar\nshadow = 99\nflat = maybe\n", "Bad")
  check(d and #told == 2 and d.shadow == theme.SHADOW and d.flat == true,
        "a desktop's bad shadow and flat were told as: " .. table.concat(told or {}, "; "))
  local d2 = desktops.parse("shell = deskbar\n", "Bare")
  for k, v in pairs(theme.STYLE_NONE) do
    check(d2[k] == v, "a desktop saying nothing has " .. k .. " " .. tostring(d2[k]))
  end

  theme.style = nil
  use, fs = was_use, was_fs
end

--
-- **A person's own looks, in their preferences' Themes folder**
-- (`themes.lua`): a file named like one that ships is that look, in its
-- place and under its name, however its name is spaced; any other name is
-- one more look after them; anything not a `.theme` is not a look. Read
-- here through a `use` that names the settings folder and an `fs` that
-- holds four files there.
--
do
  local was_use, was_fs = use, fs
  local folder = "/Home/Preferences/Themes"
  local files = {
    ["Aurora.theme"] = "desktop = #123456\n",
    ["Studio.theme"] = "desktop = #654321\n",
    ["My Night.theme"] = "desktop = #abcdef\n",
    ["notes.txt"] = "not a look",
  }

  use = function(path)
    if path == "/Kosmos/Libraries/prefs.lua" then return { DIR = "/Home/Preferences" } end
    error("no " .. path)
  end
  fs = {
    list = function(dir)
      if dir ~= folder then return nil end
      local out = {}
      for name in pairs(files) do out[#out + 1] = name end
      table.sort(out)
      return out
    end,
    read = function(path)
      local name = path:match("^" .. folder:gsub("%p", "%%%0") .. "/(.+)$")
      if name then return files[name] end
      return was_fs.read(path)
    end,
  }

  local own = dofile("user/lib/themes.lua")
  local shipped = #themes.order

  check(own.HOME == folder, "a person's looks are not in " .. folder .. ": " .. tostring(own.HOME))
  check(#own.order == shipped + 1 and own.order[#own.order] == "mynight"
        and own.titles.mynight == "My Night",
        "My Night.theme is not one more look, last, called My Night: "
        .. table.concat(own.order, " "))
  check(own.file("aurora") == folder .. "/Aurora.theme" and own.aurora == files["Aurora.theme"]
        and own.titles.aurora == "Aurora" and own.own("aurora"),
        "Aurora.theme in the folder is not Aurora: " .. tostring(own.file("aurora")))
  check(own.file("studio") == folder .. "/Studio.theme"
        and own.studio == files["Studio.theme"],
        "Studio.theme in the folder is not Studio: " .. tostring(own.file("studio")))
  check(own.file("meadow") == "/Kosmos/Themes/Meadow.theme" and not own.own("meadow"),
        "Meadow, which nobody copied, is not the system's: " .. tostring(own.file("meadow")))
  check(own.order[1] == themes.order[1], "the default moved: " .. tostring(own.order[1]))

  local p = theme.read(own.mynight, "dark")
  check(p ~= nil and p.desktop == 0xffabcdef, "My Night did not read as a look")

  use, fs = was_use, was_fs
end

if fails == 0 then
  print(("PASS: %d checks on the themes that ship (every face carried, the "
         .. "the looks sharing their faces, legible and fitting the fixed layout, a bad "
         .. "line told, a palette applied without its faces, and one corner for every look, and flat, title bars and the shadow a desktop's)."):format(checks))
  os.exit(0)
end

print(("FAIL: %d of %d checks on the themes."):format(fails, checks + fails))
os.exit(1)
