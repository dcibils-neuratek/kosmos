-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- What there is to configure, in one list.
--
-- **This is the whole design of Preferences**, and it is a list rather than a
-- server for a reason worth knowing. The question when Diego asked for "one
-- place to configure all kosmos" was where the settings should *live*: a
-- window that reads and writes each application's own file is a second copy
-- of every format, and one that owns them all is a settings server and a
-- protocol, which is the shape this system normally reaches for.
--
-- The survey answered it, on 23 September 2026, and the answer is neither.
-- **Every settings file in Kosmos is already the same thing**: a Lua table
-- written with `fs.write` and read back with `fs.read`, through the system's
-- own serialiser. There is no second format to copy because there is only
-- one, and there is nothing for a server to own that a file does not own
-- already.
--
-- So what was missing is not storage. It is a list of *what there is* -
-- which file, which key, what kind of thing it is, and one line saying what
-- it does. Preferences draws itself from this table, and every application
-- goes on reading its own file exactly as it did.
--
-- **A setting that belongs to one window is not here.** A Terminal's text
-- size is a property of that Terminal and lives in its View menu;
-- Preferences sets what a *new* one starts at. The test is: if changing it
-- should change one window, it does not belong in this list.
--
-- `docs/preferences.html` is the page this was drawn from, and
-- `roadmap.md` 5zh the agreement.
--

local settings = {}

--
-- The categories, in the order the sidebar shows them.
--
-- Nine, after Diego folded the desktop's icons and the Deskbar into
-- Appearance: "they are what the machine looks like". `after` marks where a
-- gap goes, which is how the sidebar groups them without a second list.
--
--
-- `words` are other words the launcher pad finds the page by
-- (`launchplaces.lua`).
--
-- `icon` names a line icon the mockup draws beside the category
-- (`assets/icons/line/`, `tools/lineicons.py`).
--
settings.CATEGORIES = {
  { id = "appearance", name = "Appearance",  icon = "appearance",
    words = "look colours dark theme" },
  --
  -- **Wallpaper & Screensaver** (Diego, 1 December 2026: "lets remove the
  -- wallpaper carrousel from the appearance panel and create a new one for
  -- wallpaper and screensaver setetings. right now is too crowed the
  -- appearance panel"). The wallpaper's two rows moved here; the
  -- screensaver's group joins them when it is built (`docs/screensaver.md`).
  --
  -- Named **Wallpaper** until then (4 December 2026): "Wallpaper &
  -- Screensaver" was cut to "Screensa..." in the sidebar, and it named a
  -- page nothing on it does yet - `hig.md` 11, rules 6 and 8. It takes the
  -- screensaver's name back with its group.
  --
  { id = "wallpaper",  name = "Wallpaper", icon = "pictures",
    words = "background screen desktop picture" },
  --
  -- **Magnet** (`docs/magnet.html`): windows snapped to halves, quarters
  -- and the whole room - beside Appearance, as the drawing has it.
  --
  { id = "magnet",     name = "Magnet",      icon = "sidebar",
    words = "snap windows halves tile" },
  { id = "displays",   name = "Displays",    icon = "display",
    words = "screen monitor" },
  --
  -- **Notifications** (`roadmap.md`, *Notifications*, step 3): Do Not
  -- Disturb and how long and how many, from `ITEMS`; and a switch for
  -- every application that has said something, which are not here - they
  -- are whoever posted (`settings.notifiers`), so a new one brings its own.
  --
  { id = "notifications", name = "Notifications", icon = "bell",
    words = "banners alerts",
    from_notifications = true },
  { id = "sound",      name = "Sound",       icon = "sound",
    words = "audio speaker volume" },
  --
  -- **Lock** (`docs/login.md` L4, `docs/login.html`): the machine's one
  -- password, set, changed and removed through the window manager's own
  -- sheets; signing in at boot (D18); *Lock after*; and what a check costs.
  --
  { id = "lock",       name = "Lock",        icon = "secure",
    words = "password screen security" },
  { id = "power",      name = "Power",       icon = "power",
    words = "button off", gap_after = true },
  --
  -- **Network** is the Network application, opened from here: it is the one
  -- place a network is changed (`roadmap.md`, *one place for networks*).
  --
  { id = "network",    name = "Network",     icon = "network", program = "network" },
  { id = "firewall",   name = "Firewall",    icon = "shield", program = "firewall",
    words = "security protect block ports" },
  { id = "appaccess",  name = "App Access",  icon = "private", program = "appaccess",
    words = "security privacy permissions folders camera allow" },
  { id = "keyboard",   name = "Keyboard",    icon = "keyboard",
    words = "keys layout language typing" },
  { id = "mouse",      name = "Mouse",       icon = "mouse",
    words = "pointer touchpad trackpad" },
  { id = "startup",    name = "Startup",     icon = "startup",
    words = "login open" },
  -- What automations and other programs may use, a switch each, once one
  -- has asked (`docs/automations.md` A5).
  { id = "automation", name = "Automation",  icon = "wand", from_consent = true,
    words = "automations allow consent script control permission" },
  --
  -- **File types** (`roadmap.md` 6z): what opens what, whose rows are not
  -- here - every type the system knows, each with what opens it and a
  -- choice of every application (`filetypes.page`), so a new one brings
  -- its own.
  --
  { id = "filetypes",  name = "File types",  icon = "document",
    words = "extensions default opens",
    from_applications = true },
  { id = "datetime",   name = "Date & Time", icon = "datetime",
    words = "clock time zone",
    gap_after = true },
  { id = "system",     name = "System",      icon = "system",
    words = "about version memory processor" },
}

--
-- The settings the rows live in, named once so a typo is a missing value
-- rather than a second file nobody reads - as the settings kit names them
-- (`prefs.lua`: "appearance" is `/Home/Preferences/appearance`), which is
-- what reads and writes them for this list as for every application.
--
settings.APPEARANCE = "appearance"
settings.TRACKER    = "tracker"
settings.CLOCK      = "clock"
settings.STARTUP    = "startup"
settings.POWER      = "power"
settings.KEYBOARD   = "keyboard"
settings.MAGNET     = "magnet"
settings.MOUSE      = "mouse"
settings.LOCK       = "lock"
settings.WELCOME    = "welcome"   -- Welcome's own: `startup`, `seen`

--
-- **The Mouse page's two scales** (`roadmap.md` 6zi, `docs/preferences.html`):
-- each a slider of steps, the value kept being the step's own number - the
-- board's units per count, a span in milliseconds - so the file says what it
-- does without the slider beside it. The pointer's middle is today's 32; the
-- double click's slow end is the second it has always been, because under
-- QEMU a quick double click arrives three quarters of a second apart by the
-- machine's clock (`ui.md` 16.8c), and its middle half a second, as macOS and
-- Windows have it.
--
settings.POINTER_SPEEDS = { 8, 12, 16, 20, 26, 32, 40, 48, 60, 72, 90 }
settings.DOUBLE_CLICK_MS = { 1000, 800, 650, 500, 400, 300, 200 }
settings.NOTIFICATIONS = "notifications"
settings.AUTOMATION = "automation"

-- The settings kit's whole-file read and write, by name: what `get` and
-- `set` use unless a test hands them its own.
local function kit_read(name)
  return (use("/Kosmos/Libraries/prefs.lua").read(name))
end

local function kit_write(name, t)
  return use("/Kosmos/Libraries/prefs.lua").write(name, t)
end

--
-- One setting.
--
--   category  which page it appears on
--   group     the heading above it, and the card it shares
--   label     what it is called
--   note      one line under the label, or nil for none
--   kind      "choice" | "switch" | "stepper" | "fact" | "open" | and the
--             ones only one row has, each named for what it is: "volume",
--             "mute", "brightness", "startup"
--   fact      for a fact: which one, as Preferences reads it
--   program   for an `open`: what the button starts
--   file/key  where it lives; nil for something read from elsewhere
--   keep_default  written even when it equals the default
--   clears    other keys in the same file that this choice makes stale
--   choices   for a choice: { { value, name }, ... }
--   default   what it is when the file does not say
--   only_when { key = ..., is = ... }: offered only while the setting with
--             that key, in the same file, is that - the dock's Alignment,
--             which only a dock the whole width has (`settings.groups`) -
--             or `is_not` that; or a list of those, offered while any one
--             of them holds - the Alignment again, which the one bar has
--             whatever the dock's Style. `file` names the setting's file
--             when the row itself stores nothing
--
-- **Every row does something or says something true** (24 September,
-- Diego: "go thrpugh all the settings options and make sure they do
-- something useful, look good, stick to the design guidelines of kosmos").
-- Until then five rows were placeholders - a volume and a mute wired to
-- nothing, a power button and a Super key whose choice nothing read, an
-- address that said "Not yet", a startup list printed as `table:`, a time
-- zone printed as a number of minutes - and three said "Needs a restart"
-- about options set on a boot line. What a boot line sets is shown now as
-- what the machine *is* running, a `fact`.
--
local function item(t) return t end

settings.ITEMS = {
  --------------------------------------------------------------- appearance
  item{ category = "appearance", group = "Look",
        label = "Theme",
        kind = "choice", file = settings.APPEARANCE, key = "palette",
        -- `themes.order[1]`, which `test_settings.lua` holds this to.
        -- Endeavour since 6 December 2026 (Diego: "From now on the default
        -- theme for kosmos is the endeavor one which is a light theme and
        -- drop shadows on"); Starlight from 29 November until then.
        default = "endeavour",
        --
        -- **Every look there is, from the one list of them** (`themes.lua`):
        -- the ones that ship and a person's own in Preferences' Themes
        -- folder. This was the shipped ones written out again here, which
        -- `tools/test_settings.lua` held to `themes.order` because a list of
        -- the same thing in two files drifts - Endeavour once arrived in
        -- `themes.lua` and not here and showed as the raw word - and a list
        -- written out could never hold a look a person adds.
        --
        choices = (function()
          local ok, looks = pcall(use, "/Kosmos/Libraries/themes.lua")
          local out = {}

          for _, key in ipairs(ok and type(looks) == "table" and looks.order or {}) do
            out[#out + 1] = { key, looks.titles[key] or key }
          end

          return out
        end)(),
        --
        -- **Written by name even when it is the default**, which no other
        -- row is: the file is what a desktop starting up reads, and a
        -- machine on Plex should say so rather than be on Plex because
        -- nothing was said. And choosing a look forgets the faces an older
        -- panel may have written beside it, because the look brings its own.
        --
        keep_default = true, clears = { "fonts" } },

  -- The page's one group, so no heading over it: the header already says
  -- Wallpaper (`hig.md` 11, rule 5). The screensaver's group brings it back.
  item{ category = "wallpaper", group = "Wallpaper", heading = false,
        label = "Wallpaper",
        kind = "choice", file = settings.APPEARANCE, key = "wallpaper",
        default = "", choices = nil },   -- filled at run time from the image

  item{ category = "wallpaper", group = "Wallpaper",
        label = "Wallpaper size",
        kind = "choice", file = settings.APPEARANCE, key = "wallpaper_fit",
        default = "fill",
        choices = { { "fill", "Fill the screen" }, { "centre", "Centred" } } },

  --
  -- **Where the bar is** (`roadmap.md`, a dock at the bottom; Diego, 3
  -- October: "1. two" - the bar's place and the look are two settings - and
  -- "make it an option but defaults to floating"). Told to the Deskbar as it
  -- changes, which starts itself again in its new place (`preferences.lua`).
  --
  --
  -- **The bar's place, the dock's edge and how it lines up** (Diego, 6
  -- December 2026: "like macos, we could have the dock position on to the
  -- side of the screen?", and the whole width "alighed to the left of the
  -- screen like windows does"; `docs/dockposition.html`). *Bar* was
  -- *Position*, Top or Bottom, until the dock could stand on a side: then
  -- "Bottom" beside an Edge of Left said two things at once, so the row
  -- says which bar and *Edge* says where the dock is.
  --
  item{ category = "appearance", group = "Dock",
        label = "Bar",
        kind = "choice", file = settings.APPEARANCE, key = "bar",
        default = "dock",           -- Diego, 12 October: the bottom by default
        choices = { { "top", "Across the top" }, { "dock", "Dock" }, { "one", "One bar" } } },

  item{ category = "appearance", group = "Dock",
        label = "Edge",
        kind = "choice", file = settings.APPEARANCE, key = "dock_edge",
        default = "bottom",
        choices = { { "bottom", "Bottom" }, { "left", "Left" }, { "right", "Right" } } },

  -- "Whole width" reads "Whole height" while the dock is on a side, which
  -- Preferences says at each build of the page (`dock_words`). Not offered
  -- for the one bar, which is always the whole length (Diego, 6 December
  -- 2026, "all as recommended": `docs/dockposition.html`, *What it costs*).
  item{ category = "appearance", group = "Dock",
        label = "Style",
        kind = "choice", file = settings.APPEARANCE, key = "dock",
        default = "floating",       -- Diego, 29 November: "floating dock"
        only_when = { key = "bar", is_not = "one" },
        choices = { { "floating", "Floating" }, { "whole", "Whole width" } } },

  --
  -- **A shadow under the dock** (Diego, 6 December 2026: "does the dock has
  -- drop shadow like the rest of the windows?", "yes but as an option").
  -- The window manager's drop shadow, under a floating dock; off by default,
  -- and nothing without Windows' Drop shadows, whose size it takes.
  --
  item{ category = "appearance", group = "Dock",
        label = "Shadow",
        kind = "switch", file = settings.APPEARANCE, key = "dock_shadow",
        default = false,
        only_when = { key = "dock", is = "floating" } },

  --
  -- Only the whole width has room to line up in: a floating dock is as long
  -- as its icons and always in the middle ("when is floating is always
  -- centered"). "Left" is "Top" on a side (`dock_words`); stored as `start`
  -- either way, since it means the dock's start whichever edge it is on.
  -- The one bar is always the whole length, so it is offered there too, as
  -- its Icons - From the left or Centred (`dock_words`).
  --
  item{ category = "appearance", group = "Dock",
        label = "Alignment",
        kind = "choice", file = settings.APPEARANCE, key = "dock_align",
        default = "centre",
        only_when = { { key = "dock", is = "whole" }, { key = "bar", is = "one" } },
        choices = { { "centre", "Centre" }, { "start", "Left" } } },

  --
  -- **How much the dock's icons grow under the pointer** (Diego, 8
  -- November: "a setting in preferences that allow to magnify between off
  -- and large (a slider)"): 0 not at all, 100 twice their size. Told to the
  -- Deskbar as it moves (`preferences.lua`).
  --
  -- The one bar's icons do not grow, as a taskbar's do not, and its size
  -- is its own (`dock.ONE`): neither row is offered for it.
  --
  item{ category = "appearance", group = "Dock",
        label = "Magnification",
        kind = "percent", file = settings.APPEARANCE, key = "dock_magnify",
        default = 50,
        only_when = { key = "bar", is_not = "one" } },

  --
  -- **The dock's size** (Diego, 7 October: "can we add a preferences setting
  -- for it?", "so we can resize as needed"): its height and its icons
  -- together (`dock.SIZES`). Told to the Deskbar, which starts itself again
  -- at it, as it does for where the bar is.
  --
  item{ category = "appearance", group = "Dock",
        label = "Size",
        kind = "choice", file = settings.APPEARANCE, key = "dock_size",
        default = "medium",
        only_when = { key = "bar", is_not = "one" },
        choices = { { "small", "Small" }, { "medium", "Medium" },
                    { "large", "Large" }, { "larger", "Larger" } } },

  item{ category = "appearance", group = "Size",
        label = "Scale",
        kind = "choice", file = settings.APPEARANCE, key = "scale",
        default = 100,
        choices = { { 100, "100%" }, { 125, "125%" }, { 150, "150%" }, { 175, "175%" },
                    { 200, "200%" } } },

  --
  -- **Two the window manager draws rather than any window.** They live in
  -- `/Home/Preferences/appearance` like the look, and like the look, the scale and the
  -- wallpaper they have to reach the manager the moment they change - a
  -- setting that took effect at the next restart is one nobody believes in.
  --
  -- **How that happens is not declared here.** It was, for a version, as
  -- `live = "corner"`, and that shape could only ever send one field - so
  -- the look, which is a resolved colour table and a set of faces, could
  -- not use it and quietly did nothing. `preferences.lua` keys its applies
  -- by a setting's own `key`, so there is no second list in this file to
  -- fall out of step with that one.
  --
  item{ category = "appearance", group = "Windows",
        label = "Rounded corners",
        kind = "switch", file = settings.APPEARANCE, key = "corner",
        default = true },

  item{ category = "appearance", group = "Windows",
        label = "Drop shadows",
        note = "Slower on old machines",
        kind = "switch", file = settings.APPEARANCE, key = "shadow",
        -- On since 6 December 2026, with Endeavour (`wm.lua`, `want_shadow`).
        default = true },

  --
  -- **Transparency, four choices** (`docs/astra.md` A4, section 4.3): the
  -- strip, the dock, menus and banners opaque, tinted, over the
  -- wallpaper's blur - the default, in every look - or over what is
  -- really behind them, blurred. It replaced the dock's own slider (Diego,
  -- 4 October) and glass switch (1 December) and *Blur behind menus and
  -- dock* (LG6), which said three parts of it. Told to the window manager
  -- at once, which hands it to every window with the look.
  --
  item{ category = "appearance", group = "Windows",
        label = "Transparency",
        note = "Glass is slower on old machines",
        kind = "choice", file = settings.APPEARANCE, key = "transparency",
        default = "wallpaper",
        choices = { { "off", "Off" }, { "tinted", "Tinted" },
                    { "wallpaper", "Wallpaper glass" }, { "glass", "Glass" } } },

  --
  -- **Reduce motion** (`docs/astra.md` 4.4, A5): every animation the
  -- window manager makes - the minimise outline first - a cut. What
  -- accessibility asks for, and what a slow machine may want.
  --
  item{ category = "appearance", group = "Windows",
        label = "Reduce motion",
        kind = "switch", file = settings.APPEARANCE, key = "reduce_motion",
        default = false },

  --
  -- **Focus follows the pointer** (`roadmap.md`, agreed 7 October; Diego:
  -- "once you hover an app with the mouse for 1 second (configurable in
  -- preferences) the window becomes active (as if you clicked it)"). Off
  -- until it is turned on, and the delay from a quarter of a second to
  -- three, a second by default. Told to the window manager at once
  -- (`handlers.keys`), which acts on it in its pointer pass.
  --
  item{ category = "appearance", group = "Windows",
        label = "Focus follows the pointer",
        kind = "switch", file = settings.APPEARANCE, key = "focus_follows",
        default = false },

  item{ category = "appearance", group = "Windows",
        label = "Focus delay",
        kind = "choice", file = settings.APPEARANCE, key = "focus_delay_ms",
        default = 1000,
        -- Diego, 8 October: "use these options: 0ms, 100ms, 250ms, 500ms,
        -- 1 sec, 1.5 seconds, 2 seconds".
        choices = { { 0, "0 ms" }, { 100, "100 ms" }, { 250, "250 ms" }, { 500, "500 ms" },
                    { 1000, "1 second" }, { 1500, "1.5 seconds" },
                    { 2000, "2 seconds" } } },

  item{ category = "appearance", group = "Icons",
        label = "Desktop",
        kind = "choice", file = settings.TRACKER, key = "desktop_icon_px",
        default = 32,
        choices = { { 16, "Small" }, { 32, "Normal" }, { 64, "Large" } } },

  item{ category = "appearance", group = "Icons",
        label = "Tracker windows",
        kind = "choice", file = settings.TRACKER, key = "window_icon_px",
        default = 32,
        choices = { { 16, "Small" }, { 32, "Normal" }, { 64, "Large" } } },

  ----------------------------------------------------------------- displays
  item{ category = "displays", group = "Screen",
        label = "Resolution", words = "size", row = "resolution",
        kind = "fact", fact = "resolution" },

  item{ category = "displays", group = "Screen",
        label = "Scale", words = "size bigger text zoom",
        kind = "choice", file = settings.APPEARANCE, key = "scale",
        default = 100,
        choices = { { 100, "100%" }, { 125, "125%" }, { 150, "150%" }, { 175, "175%" },
                    { 200, "200%" } } },

  item{ category = "displays", group = "Screen",
        label = "Exact size", note = "Any size from 100% to 200%",
        words = "scale bigger text zoom percent",
        kind = "percent_step", file = settings.APPEARANCE, key = "scale",
        default = 100, least = 100, most = 200 },

  item{ category = "displays", group = "Screen",
        label = "Brightness", words = "dim light", row = "brightness", kind = "brightness" },

  --
  -- **How the desktop is drawn** (`docs/rendering.md`, `docs/rendering.html`):
  -- every step measured on the M700 a mode, chosen here and tried at once,
  -- kept only when it is confirmed. The list is drawn by Preferences from
  -- `rendering.lua`; the numbers under it are the mode in use, measured.
  --
  item{ category = "displays", group = "Rendering",
        label = "Mode", note = "You see it at once, then choose to keep it",
        kind = "rendering", file = settings.APPEARANCE, key = "rendering",
        default = 2 },

  item{ category = "displays", group = "Rendering",
        label = "Now",
        kind = "rendering_now" },

  ------------------------------------------------------------ notifications
  --
  -- What `notifications` reads when something arrives (`docs/
  -- notifications.html`, agreed 3 October): the switch, five seconds,
  -- two hundred kept. How many are kept is told to the server as it
  -- changes (`preferences.lua`); the rest are read where they are used.
  --
  item{ category = "notifications", group = "Notifications",
        label = "Do Not Disturb",
        note = "Hides banners; history keeps them",
        kind = "switch", file = settings.NOTIFICATIONS, key = "dnd",
        default = false },

  item{ category = "notifications", group = "Notifications",
        label = "Show banners for",
        kind = "choice", file = settings.NOTIFICATIONS, key = "seconds",
        default = 5,
        choices = { { 3, "3 seconds" }, { 5, "5 seconds" }, { 10, "10 seconds" } } },

  item{ category = "notifications", group = "Notifications",
        label = "Keep in history",
        kind = "choice", file = settings.NOTIFICATIONS, key = "keep",
        default = 200,
        choices = { { 50, "50" }, { 200, "200" }, { 0, "All" } } },

  -------------------------------------------------------------------- sound
  item{ category = "sound", group = "Output",
        label = "Device", kind = "fact", fact = "sound" },
  item{ category = "sound", group = "Output",
        label = "Volume", words = "loud", row = "volume", kind = "volume" },
  item{ category = "sound", group = "Output",
        label = "Mute", row = "mute",
        kind = "mute" },

  -------------------------------------------------------------------- power
  item{ category = "power", group = "Power button",
        label = "When you press it", kind = "choice",
        file = settings.POWER, key = "button", default = "off",
        choices = { { "off", "Shut down" }, { "menu", "Open the menu" },
                    { "nothing", "Do nothing" } } },

  --------------------------------------------------------------------- lock
  -- The rows whose words depend on how the machine stands are filled in by
  -- Preferences from the window manager's `lock_state`; nothing here is a
  -- password, and nothing typed passes through this page.
  item{ category = "lock", group = "Password",
        label = "Password", kind = "lock_password" },
  item{ category = "lock", group = "Password",
        label = "Sign in automatically", kind = "lock_at_boot" },
  item{ category = "lock", group = "Password",
        label = "Lock when idle for",
        kind = "choice", file = settings.LOCK, key = "idle_minutes",
        live = "lock_idle", default = 0,
        choices = { { 0, "Never" }, { 1, "1 minute" }, { 5, "5 minutes" },
                    { 10, "10 minutes" }, { 30, "30 minutes" }, { 60, "1 hour" } } },
  item{ category = "lock", group = "Password",
        label = "Show notifications on the lock",
        note = "Only how many arrived, never what they say",
        kind = "choice", file = settings.LOCK, key = "notifications", default = "count",
        choices = { { "count", "Count only" }, { "none", "Nothing" } } },
  item{ category = "lock", group = "Checking a password",
        label = "Checking a password", kind = "lock_cost" },
  item{ category = "lock", group = "Checking a password",
        label = "If you forget it",
        note = "Saved passwords stay locked; you keep your files",
        kind = "value", value = "" },

  ----------------------------------------------------------------- keyboard
  item{ category = "keyboard", group = "Layout", label = "Layout",
        kind = "keyboard_layout", row = "layout" },
  item{ category = "keyboard", group = "Try it", label = "Type here",
        note = "With the layout chosen above", kind = "keyboard_try" },
  item{ category = "keyboard", group = "Dead keys in this layout",
        label = "Dead keys", kind = "keyboard_dead" },
  item{ category = "keyboard", group = "Repeat", label = "Delay",
        note = "How long to hold a key before it repeats",
        kind = "key_repeat", file = settings.KEYBOARD, key = "repeat_delay_ms",
        default = 500 },
  item{ category = "keyboard", group = "Repeat", label = "Rate",
        note = "How fast a held key repeats, on every keyboard",
        kind = "key_repeat", file = settings.KEYBOARD, key = "repeat_interval_ms",
        default = 33 },
  item{ category = "keyboard", group = "Super key",
        label = "Pressed alone", kind = "choice",
        file = settings.KEYBOARD, key = "super", default = "menu",
        choices = { { "menu", "Opens the menu" },
                    { "nothing", "Does nothing" } } },
  item{ category = "keyboard", group = "Shortcuts",
        label = "All shortcuts",
        kind = "open", program = "shortcuts" },

  ------------------------------------------------------------------- mouse
  item{ category = "mouse", group = "Pointer", label = "Speed",
        kind = "pointer_speed", file = settings.MOUSE, key = "speed", default = 32 },
  item{ category = "mouse", group = "Double-click", label = "Speed",
        kind = "double_click", file = settings.MOUSE, key = "double_click_ms",
        default = 1000 },
  item{ category = "mouse", group = "Double-click", label = "Try it",
        note = "Double-click the folder to test",
        kind = "try_double_click" },

  ------------------------------------------------------------------ startup
  item{ category = "startup", group = "Open when the desktop starts",
        label = "", kind = "startup", file = settings.STARTUP, key = "items" },
  -- Welcome's Show at Startup (`docs/welcome.md` W4), the same setting as
  -- the tick in Welcome's own ⋮: on a new /Home, and after an update.
  item{ category = "startup", group = "Welcome",
        label = "Show Welcome at startup",
        note = "On a new Home, and after an update",
        kind = "switch", file = settings.WELCOME, key = "startup", default = true },

  ---------------------------------------------------------------- date/time
  item{ category = "datetime", group = "Clock",
        label = "Now", kind = "fact", fact = "now" },
  -- The time from a time server (`docs/timesync.md` T4): `timed` reads
  -- `auto` and `server`, and keeps what happened for Last set.
  item{ category = "datetime", group = "Clock",
        label = "Set automatically",
        note = "From a time server, at start and every four hours",
        kind = "switch", file = settings.CLOCK, key = "auto", default = true },
  item{ category = "datetime", group = "Clock",
        label = "Time server", kind = "time_server",
        file = settings.CLOCK, key = "server", default = "pool.ntp.org",
        only_when = { key = "auto", is = true } },
  item{ category = "datetime", group = "Clock",
        label = "Last set", kind = "time_last",
        only_when = { key = "auto", is = true, file = settings.CLOCK } },
  -- The zone (`docs/timesync.md` T5, T6): found from the network by
  -- `timed` while `auto_zone` is on, else a city chosen from the list, or
  -- a fixed offset. A zone in the file wins over the offset.
  item{ category = "datetime", group = "Time zone",
        label = "Time zone", kind = "fact", fact = "zone" },
  item{ category = "datetime", group = "Time zone",
        label = "Set time zone automatically",
        note = "Asks ipapi.co where this network is, when the network changes",
        kind = "switch", file = settings.CLOCK, key = "auto_zone", default = true },
  item{ category = "datetime", group = "Time zone",
        label = "City", kind = "zone_city",
        only_when = { key = "auto_zone", is = false, file = settings.CLOCK } },
  item{ category = "datetime", group = "Time zone",
        label = "Or a fixed offset", note = "Never changes for summer time",
        kind = "stepper", file = settings.CLOCK, key = "offset", default = 0,
        only_when = { key = "auto_zone", is = false } },

  ------------------------------------------------------------------- system
  --
  -- **The System page: what this machine is** (`docs/prefsystem.md`, drawn
  -- in `docs/prefsystem.html`; Diego, 2 December 2026: "I want to show the
  -- entire system specs, devices, etc", after macOS's General > About). The
  -- machine at the top, then what it is made of, Kosmos, its displays, its
  -- storage, its network and its devices, each card with a button to where
  -- that thing is set or seen in full. It sets nothing.
  --
  -- The facts are Preferences' to read (`preferences.lua`, `machine_facts`),
  -- from the doors This Machine reads - `devices.lua`, `hardware.lua` - so
  -- the two windows cannot name a thing differently. A row of `kind =
  -- "rows"` is a place holder for one row per thing the machine has:
  -- every screen, every drive, every network adapter. `heading = false` on
  -- a group's first row leaves its name off the page; the name stays here,
  -- for whoever reads this list.
  --
  -- The Name row is the one thing the page sets (`machinename.lua`).
  --
  item{ category = "system", group = "This machine", heading = false,
        label = "", kind = "machine" },

  item{ category = "system", group = "Parts", heading = false,
        label = "Name", note = "How other computers see this one", kind = "machine_name" },
  item{ category = "system", group = "Parts",
        label = "Processor", kind = "fact", fact = "processor" },
  item{ category = "system", group = "Parts",
        label = "Memory", kind = "fact", fact = "memory" },
  item{ category = "system", group = "Parts",
        label = "Graphics", kind = "fact", fact = "graphics" },
  item{ category = "system", group = "Parts",
        label = "Battery", kind = "rows", rows = "battery" },
  item{ category = "system", group = "Parts",
        label = "Up for", kind = "fact", fact = "uptime" },

  item{ category = "system", group = "Kosmos",
        label = "Kosmos", kind = "rows", rows = "kosmos" },
  item{ category = "system", group = "Kosmos",
        label = "", kind = "buttons",
        buttons = { { "Licences…", program = "about" },
                    { "About Kosmos…", program = "about" } } },

  -- Only a release looks for updates (`packages.automatic`).
  item{ category = "system", group = "Kosmos", release_only = true,
        label = "Update automatically",
        note = "Kosmos and its apps, at the start and once a day",
        kind = "switch", file = "updates", key = "automatic", default = true },

  item{ category = "system", group = "Displays",
        label = "Displays", kind = "rows", rows = "displays" },
  item{ category = "system", group = "Displays",
        label = "", kind = "buttons",
        buttons = { { "Display Settings…", page = "displays" } } },

  item{ category = "system", group = "Storage",
        label = "Storage", kind = "rows", rows = "storage" },
  item{ category = "system", group = "Storage",
        label = "", kind = "buttons",
        buttons = { { "Drives…", program = "drives" } } },

  item{ category = "system", group = "Network",
        label = "Network", kind = "rows", rows = "network" },
  item{ category = "system", group = "Network",
        label = "", kind = "buttons",
        buttons = { { "Network…", program = "network" } } },

  item{ category = "system", group = "Devices",
        label = "Devices", kind = "rows", rows = "devices" },

  item{ category = "system", group = "The full report", heading = false,
        label = "", kind = "foot", button = "This Machine…", program = "machine",
        row = "full_report" },
  ------------------------------------------------------------------ magnet
  --
  -- **Magnet** (`docs/magnet.html`, `ui.md` 16.31): kept in
  -- `/Home/Preferences/magnet`, which the window manager reads at its start,
  -- and each told to it the moment it changes (`live = "magnet"`). The
  -- keys' group came with the keys (13 October), once the keyboard sent
  -- Super with an arrow at all.
  --
  item{ category = "magnet", group = "Magnet",
        label = "Magnet", note = "Snap windows to halves, quarters or full screen",
        kind = "switch", file = settings.MAGNET, key = "on", default = true, live = "magnet" },
  item{ category = "magnet", group = "Magnet",
        label = "Snap when dragged",
        kind = "switch", file = settings.MAGNET, key = "drag", default = true, live = "magnet" },
  item{ category = "magnet", group = "Magnet",
        label = "Show an outline",
        kind = "switch", file = settings.MAGNET, key = "outline", default = true, live = "magnet" },
  item{ category = "magnet", group = "Magnet",
        label = "Restore size when dragged out",
        kind = "switch", file = settings.MAGNET, key = "back", default = true, live = "magnet" },
  item{ category = "magnet", group = "Magnet",
        label = "Gap",
        kind = "choice", file = settings.MAGNET, key = "gap", default = 6, live = "magnet",
        choices = { { 0, "None" }, { 4, "4 points" }, { 6, "6 points" }, { 10, "10 points" } } },
  item{ category = "magnet", group = "Keys",
        label = "Keyboard", note = "Super and the arrow keys",
        kind = "switch", file = settings.MAGNET, key = "keys", default = true, live = "magnet" },
  item{ category = "magnet", group = "Keys",
        label = "All shortcuts",
        kind = "open", program = "shortcuts" },
}

if not (sys and sys.boot and sys.boot("opt/kosmos/release") == "1") then
  for i = #settings.ITEMS, 1, -1 do
    if settings.ITEMS[i].release_only then table.remove(settings.ITEMS, i) end
  end
end

--
-- The items of one category, in order, already divided into their groups.
--
-- Returns `{ { name = "Look", items = { ... } }, ... }`. The order is the
-- order of `ITEMS`, so a group is wherever its first item is and the table
-- above reads top to bottom exactly as the window does.
--
--
-- **Only what is offered now**, when `read` is given - `true` for the
-- settings kit's own read, or a function as `get` takes: a row with
-- `only_when` is left out while the row it names is not set so. With no
-- `read`, every row, which is what the host's checks of the list want.
--
-- `only_when` as a list of conditions, whichever way it was written.
local function conditions(w)
  if not w then return {} end
  if w.key then return { w } end

  return w
end

local function holds(c, it, read)
  for _, other in ipairs(settings.ITEMS) do
    if other.key == c.key and other.file == (c.file or it.file) then
      local v = settings.get(other, read)

      if c.is_not ~= nil then return v ~= c.is_not end

      return v == c.is
    end
  end

  return true
end

local function offered(it, read)
  local list = conditions(it.only_when)

  if #list == 0 or not read then return true end

  for _, c in ipairs(list) do
    if holds(c, it, read) then return true end
  end

  return false
end

-- Whether changing `it` can bring a row in or take one away: the page is
-- built again then, at the click, rather than at the next visit.
function settings.governs(it)
  for _, other in ipairs(settings.ITEMS) do
    for _, c in ipairs(conditions(other.only_when)) do
      if it and c.key == it.key and (c.file or other.file) == it.file then return true end
    end
  end

  return false
end

function settings.groups(category, read)
  local out, seen = {}, {}

  if read == true then read = kit_read end

  for _, it in ipairs(settings.ITEMS) do
    if it.category == category and offered(it, read) then
      local g = seen[it.group]

      if not g then
        g = { name = it.group, items = {} }
        seen[it.group] = g
        out[#out + 1] = g
      end

      g.items[#g.items + 1] = it
    end
  end

  return out
end

--
-- What a setting is set to, or its default.
--
-- `read` is the namespace read, passed in so the host can test this without
-- a filesystem; applications call `settings.get(item)` and get `fs.read`.
--
function settings.get(it, read)
  read = read or kit_read

  -- A row that knows where it is kept - an application's notifications,
  -- which are a key inside a table (`settings.notifiers`).
  if it and it.get then return it.get(read) end

  if not it or not it.file or not it.key then return it and it.default end

  local saved = read(it.file)

  if type(saved) ~= "table" then return it.default end

  local v = saved[it.key]

  if v == nil then return it.default end

  return v
end

--
-- Set one, by reading the file, changing one key and writing it back.
--
-- **Read, change, write, and never a whole file composed from what this
-- process happens to know.** Two places share `/Home/Preferences/appearance` and two
-- share `/Home/Preferences/tracker`, so a write that rebuilt the table would drop
-- whatever the other one had put there - which is the mistake `iconsize.lua`
-- documents having avoided for the same reason.
--
-- **The default is stored as nothing.** A setting nobody chose follows a
-- default that may change rather than freezing the one that was in force the
-- day somebody opened the window, which is `textsize.lua`'s rule and worth
-- keeping the same everywhere.
--
function settings.set(it, value, read, write)
  read = read or kit_read
  write = write or kit_write

  -- A row that knows how it is kept - a file type's choice, made for every
  -- spelling of the type (`filetypes.page`).
  if it and it.set then return it.set(value) end

  if not it or not it.file or not it.key then return false, "not stored" end

  local saved = read(it.file)

  if type(saved) ~= "table" then saved = {} end

  if value == it.default and not it.keep_default then value = nil end

  --
  -- **`clears`: keys this choice makes stale.** A look is a whole - its
  -- colours and its faces - so choosing one has to forget any faces an
  -- older panel wrote into the same file, or a restart brings them back
  -- over the look. The Appearance panel did this by writing a fresh table;
  -- a read-modify-write keeps everything, so the row says what it replaces.
  --
  local stale = false

  for _, k in ipairs(it.clears or {}) do
    if saved[k] ~= nil then saved[k] = nil stale = true end
  end

  if saved[it.key] == value and not stale then return true end

  saved[it.key] = value

  return write(it.file, saved)
end

--
-- **The wallpapers there are to choose from**, as `{ value, name }` pairs
-- for the Wallpaper row: none, then the pictures in `/Home/Wallpapers`,
-- newest first, then the pictures the image carries, then the twenty solid
-- colours (`COLOURS`, above; `docs/wallpapers.html`;
-- Diego, 10 October 2026: "yes to /home/wallpapers"). It read the top of
-- `/Home`; a picture chosen from there before is still a path, and still
-- the desktop's, though the row no longer lists it.
--
-- The value is what `/Home/Preferences/appearance` keeps and what the window manager
-- is sent - a path in `/Home`, `wallpaper/<file>` in the image, or
-- `colour:RRGGBB` - and ""
-- for the look's own desk. The name is what a person reads.
--
-- **A carried picture is named from its file**: `wallpaper/kosmos-orbit.svg`
-- is Kosmos Orbit - the words between the hyphens, each capitalised. The
-- pictures are Kosmos's own since 1 December 2026, named for what they show.
--
function settings.wallpaper_name(name)
  local stem = tostring(name or ""):match("^wallpaper/(.+)%.svg$")

  if not stem then return nil end

  local words = {}

  for word in stem:gmatch("[^%-_]+") do
    words[#words + 1] = word:sub(1, 1):upper() .. word:sub(2)
  end

  return table.concat(words, " ")
end

settings.WALLPAPERS = "/Home/Wallpapers"

--
-- **The solid colours** a desktop can be instead of a picture (Diego, 1
-- December 2026: "lets add 20 solid colors to choose from like mac os"),
-- each `colour:RRGGBB` as the wallpaper's value, which the window manager
-- draws the desk in. Darks and greys first, then round the wheel, then two
-- pale ones; each deep enough for the desktop's white labels to read on.
--
settings.COLOURS = {
  { "1c1c1e", "Black" },     { "3a3a3c", "Graphite" },  { "636366", "Space Grey" },
  { "8e8e93", "Silver" },    { "2c3e50", "Slate" },     { "1f3a5f", "Navy" },
  { "0a5fb4", "Blue" },      { "3a86c8", "Sky" },       { "1b8a8f", "Teal" },
  { "2e7d4f", "Green" },     { "6b8e23", "Moss" },      { "b8860b", "Gold" },
  { "c8681e", "Orange" },    { "a0442c", "Rust" },      { "b3261e", "Red" },
  { "c2416f", "Pink" },      { "7b2d5e", "Plum" },      { "5e3a8c", "Purple" },
  { "8a7fb8", "Lavender" },  { "7a6a58", "Stone" },
}

-- The colour a `colour:RRGGBB` wallpaper names, as 0xffRRGGBB, or nil.
function settings.wallpaper_colour(value)
  local hex = tostring(value or ""):match("^colour:(%x%x%x%x%x%x)$")

  return hex and (0xff000000 | tonumber(hex, 16)) or nil
end

function settings.wallpapers()
  local out, seen, mine = { { "", "None" } }, {}, {}

  for _, name in ipairs(fs.list(settings.WALLPAPERS) or {}) do
    local suffix = name:lower():match("%.([%a]+)$")

    if suffix == "png" or suffix == "jpg" or suffix == "jpeg" or suffix == "svg" then
      local path = settings.WALLPAPERS .. "/" .. name
      local a = fs.getattr(path) or {}

      mine[#mine + 1] = { path, name, when = a.modified or a.mtime or 0 }
    end
  end

  -- Newest first: the one just added is the one looked for.
  table.sort(mine, function(a, b)
    if a.when ~= b.when then return a.when > b.when end

    return a[2] < b[2]
  end)

  for _, it in ipairs(mine) do
    out[#out + 1] = { it[1], it[2], mine = true }
    seen[it[2]] = true
  end

  for _, name in ipairs(sys.asset() or {}) do
    local called = settings.wallpaper_name(name)

    if called and not seen[called] then
      out[#out + 1] = { name, called }
      seen[called] = true
    end
  end

  for _, c in ipairs(settings.COLOURS) do
    out[#out + 1] = { "colour:" .. c[1], c[2], colour = true }
  end

  return out
end

--
-- **Each application that has said something**, as a group of switches for
-- Preferences' Notifications page: newest first, each named as the history
-- names it and noted with the last thing it said, on until it is turned off.
-- `entries` are the server's (`notify.all`), `who` and `key` notify.lua's
-- own; kept as `off[key] = true` in `/Home/Preferences/notifications`, which
-- is what `notifications` reads.
--
-- `read` and `write` are passed in so the host can hold this without a
-- filesystem, as `settings.set` is.
--
function settings.notifiers(entries, who, key, read, write)
  read = read or kit_read
  write = write or kit_write

  local items, seen = {}, {}

  local function file()
    local saved = read(settings.NOTIFICATIONS)

    return type(saved) == "table" and saved or {}
  end

  for i = #(entries or {}), 1, -1 do
    local e = entries[i]
    local k = key(e)

    if not seen[k] then
      seen[k] = true

      items[#items + 1] = {
        category = "notifications", group = "Applications",
        label = who(e), note = "Last: " .. tostring(e.title),
        kind = "switch", sender = k,
        get = function()
          local off = file().off
          return not (type(off) == "table" and off[k] == true)
        end,
        set = function(on)
          local saved = file()

          if type(saved.off) ~= "table" then saved.off = {} end

          saved.off[k] = (not on) and true or nil
          if next(saved.off) == nil then saved.off = nil end

          return write(settings.NOTIFICATIONS, saved)
        end,
      }
    end
  end

  return { name = "Applications", items = items }
end

-- **What may use what**: a group for each program that has asked to use an
-- application's window, with a switch for each application, as the person
-- answered (`wm/consent.lua` keeps and reads the same list).
function settings.drivers(read, write)
  read = read or function() return fs.read("/Answers/automation") end
  write = write or function(_, t) return fs.write("/Answers/automation", t) end

  local function list()
    local allowed = (read(settings.AUTOMATION) or {}).allowed

    return type(allowed) == "table" and allowed or {}
  end

  local groups, by_driver = {}, {}

  for _, a in ipairs(list()) do
    local g = by_driver[a.driver]

    if not g then
      g = { name = ("%s may use"):format(a.driver_name or a.driver), items = {} }
      by_driver[a.driver] = g
      groups[#groups + 1] = g
    end

    g.items[#g.items + 1] = {
      category = "automation", group = g.name, label = a.app_name or a.app,
      note = a.on and "Presses its buttons, chooses its menu items and types into it" or "Not allowed",
      kind = "switch", driver = a.driver, app = a.app,
      get = function()
        for _, b in ipairs(list()) do
          if b.driver == a.driver and b.app == a.app then return b.on == true end
        end
        return false
      end,
      set = function(on)
        local saved = list()

        for _, b in ipairs(saved) do
          if b.driver == a.driver and b.app == a.app then b.on = on == true end
        end

        return write(settings.AUTOMATION, { allowed = saved })
      end,
    }
  end

  if #groups == 0 then
    groups[1] = { name = "Automation", items = {
      { category = "automation", group = "Automation", kind = "value", value = "",
        label = "Nothing has asked yet",
        note = "Kosmos asks the first time an automation uses an application" } } }
  end

  return groups
end

return settings
