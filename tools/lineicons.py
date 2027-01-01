#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The line icons, written from Lucide's vectors.

    python3 tools/lineicons.py            # writes assets/icons/line/

Every small grey icon in Kosmos - a category in Preferences' sidebar, the
search and the menu in a header, a place in Tracker, and the button bars -
is one of these. Diego, 26 September 2026, choosing Lucide from three sets
laid side by side in the IDE's bar (`docs/icon-sets.html`, `roadmap.md` 6o):
"Lucide it is". Until then they were 26 drawn by hand from the mockups.

**Each is one small SVG file**, Lucide's drawing with Kosmos's name and line
width, and the desktop draws it at the size it needs (`user/lib/pictures.lua`).
Lucide's own SVGs are vendored unmodified in `assets/icons/lucide/`, with
their licence. The colour is `currentColor`: the kit paints a look's colour
through the icon's coverage (`gfx.c`'s `tint`).

An icon more is a line below and a run of this. What it writes is committed.
"""

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "icons", "line")

LUCIDE = os.path.join(ROOT, "assets", "icons", "lucide")

#
# Kosmos's name -> Lucide's, and the width of its line in Lucide's 24-unit
# box when it is not Lucide's own 2. The names on the left are what callers
# of `gc:line_icon` and `ui.iconbutton` say, and they were the hand-drawn
# icons' names first, so none of those calls changed when the drawings did.
#
ICONS = {
    # Preferences' categories.
    "appearance": ("palette", None),
    "display":    ("monitor", None),
    "sound":      ("volume-2", None),
    "power":      ("power", None),
    "network":    ("wifi", None),
    "keyboard":   ("keyboard", None),
    "startup":    ("rocket", None),
    "datetime":   ("clock", None),
    "system":     ("cpu", None),

    # Headers: search, the menu, close, the arrows, the dots, reload.
    "search":     ("search", None),
    "menu":       ("menu", None),
    "close":      ("x", None),
    "back":       ("chevron-left", None),
    # Android's own marks for Home and Recent Applications (`androidapp.md`).
    "navhome":    ("circle", None),
    "navrecent":  ("square", None),
    "forward":    ("chevron-right", None),
    "more":       ("ellipsis-vertical", None),
    "reload":     ("rotate-cw", None),

    # A table's heading, beside the column it is sorted by (Processes).
    "ascending":  ("chevron-up", None),
    "descending": ("chevron-down", None),

    # Tracker's places.
    "home":       ("house", None),
    "folder":     ("folder", None),
    "newfolder":  ("folder-plus", None),
    "recent":     ("rotate-ccw-clock", None),
    "trash":      ("trash", None),
    "document":   ("file", None),
    "music":      ("music", None),
    "pictures":   ("image", None),
    "drive":      ("hard-drive", None),
    "eject":      ("eject", None),        # beside a stick (drivewrite.html)
    # The places a person keeps (`roadmap.md` 6w): Movies and Captures,
    # beside Documents, Photos (`pictures`) and Music above.
    "movies":     ("film", None),
    "captures":   ("video", None),
    # And Downloads (9 October, Diego: "Create a downloads folder", "as we
    # have a browser now") - what the browser fetches, what Mail saves.
    "downloads":  ("download", None),
    # Transfer's Upload and Download, and its copies' arrows
    # (`docs/transfer.html`, 3 December 2026).
    "upload":     ("arrow-up", None),
    "download":   ("arrow-down", None),

    # Preferences' Mouse page (9 October, roadmap 6zi): pointer speed and
    # double-click speed.
    "mouse":      ("mouse", None),

    # The kit's checkbox, ticked: white on the accent, so heavier than the
    # rest - at 15 pixels Lucide's own 2 on a filled box reads as a scratch.
    "check":      ("check", "3"),

    # Button bars: the Kosmos IDE's first (`docs/kosmos-ide.html`), and any
    # application's that wants the same words.
    "new":        ("file-plus", None),
    "open":       ("folder-open", None),
    "save":       ("save", None),
    "saveall":    ("save-all", None),
    "undo":       ("undo-2", None),
    "redo":       ("redo-2", None),
    "run":        ("play", None),
    "stop":       ("square", None),
    "debug":      ("bug", None),
    "copy":       ("copy", None),
    "paste":      ("clipboard-paste", None),
    "cut":        ("scissors", None),
    "settings":   ("settings", None),

    # The Deskbar's indicators (`roadmap.md` 6zl, `docs/statusicons.html`):
    # sound on is `sound` above, the same speaker Preferences shows. A run
    # renders every icon again, and on 27 September eighteen of the ones
    # already committed came back a shade different - the browser's, not the
    # vectors' - so only these new names were kept and the rest restored.
    "muted":      ("volume-x", None),
    "wired":      ("ethernet-port", None),
    "wifi":       ("wifi", None),
    "offline":    ("wifi-off", None),
    "usb":        ("usb", None),          # the devices on the ports (5q)
    "battery-full":     ("battery-full", None),
    "battery-medium":   ("battery-medium", None),
    "battery-low":      ("battery-low", None),
    "battery-charging": ("battery-charging", None),

    # The browser's header (`docs/browser.html`, `roadmap.md` 6zz d): how a
    # page came - checked, plain, refused - a favorite, the sidebar of
    # favorites and history, and a new tab.
    "secure":     ("lock", None),
    "plain":      ("lock-open", None),
    "refused":    ("shield-x", None),
    "shield":     ("shield", None),       # JetSki's blocking (adblock.md B4)
    "unshielded": ("shield-off", None),   # and off for a site
    "vpn":        ("shield-check", None), # a VPN connected (vpn.md V5)
    "private":    ("venetian-mask", None), # a private window (private.md P1)
    "star":       ("star", None),
    "sidebar":    ("panel-left", None),
    "plus":       ("plus", None),

    # Chat's header (`docs/irc.html`, `hig.md` 17): who is in the
    # conversation, the button that shows them or not.
    "people":     ("users", None),

    # The Super Nintendo's header (`docs/snes.html`): the game paused, and
    # running again.
    "pause":      ("pause", None),
    "play":       ("play", None),
    # And Video's (`docs/video.html`): the film filling the screen.
    "fullscreen": ("maximize", None),
    # Tracker's preview panel, shown and hidden.
    "panelright": ("panel-right", None),

    # A page that is a favorite (6zz d3): the same star, filled.
    "starred":    ("star", None),

    # Passwords (`docs/keyring.md`, K6): a kept password, in its list and
    # its sidebar.
    "key":        ("key", None),

    # Do Not Disturb, in the notifications' history (`docs/notifications.html`),
    # and Preferences' Notifications.
    "moon":       ("moon", None),
    "bell":       ("bell", None),

    # Who is reaching this machine, beside the bell on the Deskbar's strip
    # (`roadmap.md`, the status icons; Diego, 8 October: "a screen sharing
    # status symbol near the notifications bell"): the screen shared by VNC
    # and a command line by Telnet.
    "screenshare": ("screen-share", None),
    "terminal":   ("terminal", None),

    # Sharing files over the network (`docs/sharing.html`, step N6): the
    # globe on Tracker's trail and beside "over the network", the amber
    # triangle of a server gone away, and a server in the Network group.
    "globe":      ("globe", None),
    "warning":    ("triangle-alert", None),
    "server":     ("server", None),

    # Kosmos Write's toolbar and its Format panel (`docs/write.html`), and
    # Present's and Sheets' after it. View is `sidebar`, Add Page `new`,
    # Media `pictures` and a chooser's arrow `descending`, as they are.
    "zoom":       ("zoom-in", None),
    "minus":      ("minus", None),
    "insert":     ("list-plus", None),
    "link":       ("link", None),
    "outline":    ("list-tree", None),
    "table":      ("table", None),
    "apps":       ("layout-grid", None),      # App Access's pages
    "useapps":    ("square-mouse-pointer", None),
    "chart":      ("chart-column", None),
    "textbox":    ("type", None),
    "shape":      ("shapes", None),
    "comment":    ("message-square", None),
    "export":     ("share", None),
    "format":     ("paintbrush", None),
    "page":       ("file-text", None),
    "bold":       ("bold", None),
    "italic":     ("italic", None),
    "underline":  ("underline", None),
    "strike":     ("strikethrough", None),
    "bullets":    ("list", None),
    "quote":      ("text-quote", None),
    "align-left":    ("text-align-start", None),
    "align-center":  ("text-align-center", None),
    "align-right":   ("text-align-end", None),
    "align-justify": ("text-align-justify", None),

    # Kosmos Mail (`docs/mail.html`): the mailboxes by their use, and the
    # header's buttons - write, reply, reply to all, forward, archive, flag,
    # read or not - and an attachment's clip. Drafts is `page`, Trash
    # `trash`, Get Mail `reload`, as they are.
    "inbox":      ("inbox", None),
    "sent":       ("send", None),
    "archive":    ("archive", None),
    "junk":       ("ban", None),
    "flag":       ("flag", None),
    "flagged":    ("flag", None),
    "compose":    ("square-pen", None),
    "fix":        ("wrench", None),
    "feature":    ("sparkles", None),
    "idea":       ("lightbulb", None),
    "done":       ("circle-check", None),
    "all":        ("list-todo", None),
    # Screenshot's capture bar (`docs/screenshot.html`).
    "capregion":  ("square-dashed", None),
    "capwindow":  ("app-window", None),
    "capscreen":  ("monitor", None),
    "record":     ("circle-dot", None),
    "timer":      ("timer", None),
    "options":    ("settings-2", None),
    # Marking a picture (`docs/backlog.html`, annotate.lua).
    "markbox":    ("square", None),
    "markarrow":  ("move-up-right", None),
    "markpen":    ("pen-line", None),
    "markhide":   ("eye-off", None),
    "reply":      ("reply", None),
    "replyall":   ("reply-all", None),
    "forwardmail": ("forward", None),
    "mail":       ("mail", None),
    "mailopen":   ("mail-open", None),
    "attachment": ("paperclip", None),
    # The rework (`docs/mailrework.html`): Move To in the header, and Add
    # Account's iCloud and Outlook beside Gmail's `mail`, IMAP's `server`
    # and POP's `download`.
    "moveto":     ("folder-input", None),
    "cloud":      ("cloud", None),
    "idcard":     ("id-card", None),

    # Quick settings (`docs/quicksettings.html`): Bluetooth's tile, the
    # brightness slider's sun, the screenshot's camera, and Restart beside
    # Lock (`secure`) and Shut Down (`power`).
    "bluetooth":  ("bluetooth", None),
    "brightness": ("sun", None),
    "camera":     ("camera", None),
    "restart":    ("rotate-ccw", None),

    # Photo Viewer (`docs/photos.html`): Info, Zoom to Fit and Actual Size,
    # the filmstrip, Sort By, the slideshow, Set as Wallpaper, Open With,
    # Show in Maps and leaving full screen. Previous and next are `back` and
    # `forward`, Full Screen `fullscreen`, the filmstrip's film `movies`.
    "info":       ("info", None),
    "fit":        ("shrink", None),
    "actual":     ("scan", None),
    "sort":       ("arrow-down-wide-narrow", None),
    "slides":     ("presentation", None),
    "crop":       ("crop", None),
    "savecopy":   ("files", None),
    "saveas":     ("save-pen", None),
    "revert":     ("rotate-ccw-clock", None),
    "adjust":     ("sliders-horizontal", None),
    "wand":       ("wand-sparkles", None),
    "compare":    ("square-split-horizontal", None),
    "swap":       ("replace", None),
    "wallpaper":  ("wallpaper", None),
    "openwith":   ("app-window", None),
    "pin":        ("map-pin", None),
    "exitfull":   ("minimize", None),
    "rotateleft":  ("rotate-ccw", None),
    "rotateright": ("rotate-cw", None),
    "fliph":      ("triangles-centerline-dashed-vertical", None),
    "flipv":      ("triangles-centerline-dashed-horizontal", None),

    # Kosmos Paint's tool bar (`docs/photoedit.html`, P7b): Move, Brush and
    # Eraser.
    "hand":       ("hand", None),
    "brush":      ("paintbrush", None),
    "eraser":     ("eraser", None),

    # Weather (`docs/weather.html`, `weather.md` 3.3): the sky by WMO's
    # codes, day and night - clear is `brightness`'s sun and `moon` above,
    # overcast `cloudy` - and the details' cards: wind and its arrow,
    # humidity, pressure, sunrise and sunset, visibility, rain, the feel of
    # it, air quality; Show in Maps, Units, and Refresh's two arrows.
    "sun":            ("sun", None),
    "cloud-sun":      ("cloud-sun", None),
    "cloud-moon":     ("cloud-moon", None),
    "cloudy":         ("cloudy", None),
    "cloud-drizzle":  ("cloud-drizzle", None),
    "cloud-rain":     ("cloud-rain", None),
    "cloud-snow":     ("cloud-snow", None),
    "cloud-lightning": ("cloud-lightning", None),
    "cloud-fog":      ("cloud-fog", None),
    "cloud-hail":     ("cloud-hail", None),
    "cloud-sun-rain": ("cloud-sun-rain", None),
    "cloud-moon-rain": ("cloud-moon-rain", None),
    "wind":           ("wind", None),
    "droplet":        ("droplet", None),
    "gauge":          ("gauge", None),
    "dashboard":      ("layout-dashboard", None),
    "memory":         ("memory-stick", None),
    "lan":            ("network", None),
    "activity":       ("activity", None),
    "sunrise":        ("sunrise", None),
    "sunset":         ("sunset", None),
    "eye":            ("eye", None),
    "thermometer":    ("thermometer", None),
    "umbrella":       ("umbrella", None),
    "leaf":           ("leaf", None),
    "map":            ("map", None),
    "ruler":          ("ruler", None),
    "refresh":        ("refresh-cw", None),
    "moveup":         ("arrow-up", None),
    "movedown":       ("arrow-down", None),
}

# The sky for Weather's Now card, drawn at 64 and more with a finer line:
# Lucide's 2 would be a heavy stroke there, and the drawing's is 1.6.
BIG = ("sun", "moon", "cloud", "cloud-sun", "cloud-moon", "cloudy", "cloud-drizzle",
       "cloud-rain", "cloud-snow", "cloud-lightning", "cloud-fog", "cloud-hail",
       "cloud-sun-rain", "cloud-moon-rain")
BIG_WIDTH = "1.6"

# The ones drawn filled as well as stroked - Lucide's shapes are outlines,
# and a star that says yes is a solid one.
FILLED = {"starred", "flagged"}


def body(lucide):
    """What is inside Lucide's `<svg>`, as its file has it."""
    path = os.path.join(LUCIDE, lucide + ".svg")

    if not os.path.exists(path):
        sys.exit("lineicons: Lucide has no %s - `assets/icons/lucide/` is "
                 "release %s's" % (lucide, "1.48.0"))

    text = open(path).read()
    return text[text.index(">", text.index("<svg")) + 1:text.rindex("</svg>")]


def drawing(name, line=None):
    """The icon `name` as an SVG file: Lucide's own attributes - a 24 box,
    lines of 2 with round ends and joins - in the colour it is drawn with."""
    lucide, width = ICONS[name]

    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" '
            'fill="%s" stroke="currentColor" stroke-width="%s" stroke-linecap="round" '
            'stroke-linejoin="round">%s</svg>\n'
            % ("currentColor" if name in FILLED else "none", line or width or "2",
               " ".join(body(lucide).split())))


def files():
    """Every file this writes, by name: `NAME.svg`, and `NAME-large.svg` for
    the icons drawn with a finer line from 64 pixels up."""
    out = {name + ".svg": drawing(name) for name in ICONS}
    out.update({name + "-large.svg": drawing(name, BIG_WIDTH) for name in BIG})
    return out


def main():
    os.makedirs(OUT, exist_ok=True)

    for name, text in files().items():
        with open(os.path.join(OUT, name), "w") as f:
            f.write(text)

    print("lineicons: %d icons into %s" % (len(ICONS), os.path.relpath(OUT, ROOT)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
