#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The IDE's examples, put together for the image (`/Kosmos/Examples`;
`roadmap.md`, the IDE's examples, 7 October).

Nothing here is a second copy kept in the tree. Each GL demo is TinyGL's own
file from `runtime/upstream/tinygl/examples/`, as released, with a window
written for it - `window.c`, the GL Kit's door (`kosmos_gl.h`) - and the line
of Lua that starts it, which says the defines the demo needs: its `main`,
which the runtime has already, and `mech.c`'s `display`, GLUT's name for
`draw`. Cube in Lua is the system's own cube3d; Cube in C is
`user/examples/CubeC/`.

Weather is a whole application, the one in `/Kosmos/Apps`, put in a folder
with the library it stands on: `app.lua` is `user/bin/apps/weather.lua` and
`weather.lua` is `user/lib/weather.lua`, both byte for byte, and the
`README.md` beside them is written here, for somebody learning to build a
Kosmos application (`docs/weather.md`; Diego, 6 December 2026: "Can we do
the weather app a kosmos ide project sample?"). `app.lua` is listed first,
so it is the file the IDE opens and Run runs.

Usage: examples.py OUT_DIR    - and the files written, one a line
"""

import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
UPSTREAM = os.path.join(ROOT, "runtime", "upstream", "tinygl", "examples")

# Folder, demo, title, what it shows - as `user/kits/gl/gl_demos.c` lists them.
GL = [
    ("GLGears",   "gears",   "GL Gears",   "Brian Paul's gears, the oldest OpenGL demo there is"),
    ("GLTeapot",  "teapot",  "GL Teapot",  "the Utah teapot, lit"),
    ("GLSpin",    "spin",    "GL Spin",    "two spinning shapes"),
    ("GLBounce",  "bounce",  "GL Bounce",  "a bouncing ball"),
    ("GLCube",    "cube",    "GL Cube",    "a textured cube"),
    ("GLMorph3D", "morph3d", "GL Morph3D", "morphing platonic solids"),
    ("GLMech",    "mech",    "GL Mech",    "a walking mech, and the largest of them"),
    ("GLTexObj",  "texobj",  "GL Texture Objects", "texture objects"),
]

HEADER = "/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */\n"

WINDOW = HEADER + """/*
 * {title}, in a window of its own. {demo}.c is TinyGL's own demo, unchanged:
 * it is written to TinyGL's `ui.h` - init, draw, idle, reshape and key -
 * and this is all Kosmos asks besides it. The GL Kit's door opens the
 * window, makes the GL context, and calls them (`kosmos_gl.h`).
 */

#include <GL/gl.h>

#include "ui.h"
#include "kosmos_kit.h"
#include "kosmos_gl.h"

static int l_main(lua_State *L)
{{
    const char *why = kosmos_gl_run("{title}", 400, 300, init, draw, idle, reshape, key);

    lua_pushstring(L, why ? why : "{demo}: closed");
    return 1;
}}

KOSMOS_KIT({demo})
{{
    lua_newtable(L);
    lua_pushcfunction(L, l_main);
    lua_setfield(L, -2, "main");
}}
"""

STARTER = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: name {title}
-- kosmos: image build/{demo}.elf
-- kosmos: define {defines}
--
-- {title}: {what}. TinyGL's own demo in C, built by the IDE - F6 builds
-- {demo}.c and window.c into build/{demo}.elf, F5 runs it. Arrows turn it,
-- where the demo answers them; Escape or the close box ends it. The define
-- above renames the demo's `main`, which every program here has already.
print(use("{demo}.elf").main())
"""


# The Weather example: the folder's name, and each file's source in the tree.
WEATHER = [
    ("app.lua", os.path.join("user", "bin", "apps", "weather.lua")),
    ("weather.lua", os.path.join("user", "lib", "weather.lua")),
]

WEATHER_README = """<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Weather

The Weather application, the one in /Kosmos/Apps, as a project to read,
run and change. Run (F5) opens its window on the desktop, as choosing
Weather in the launcher does. Nothing here needs building.

## The files

- **app.lua** is the window: the places in the sidebar, the header with
  its search and Refresh, and the page of cards - now, the next 48 hours,
  the next ten days and the details. It decides what is drawn and where,
  and asks for everything else.
- **weather.lua** is the Weather library: it asks Open-Meteo for a place's
  forecast, checks the answer field by field, keeps it in
  /Home/Cache/Weather, and turns it into what a person reads - the sky in
  words and a picture, the units, the place's own hours, the warnings. The
  bar and Automations read the weather through it too, which is why it is
  a library and not part of the window.

## What it stands on

- **ui.lua**, the UI kit: the window, the header, the sidebar, the search
  field, the dots menu and the sheets are all the kit's. app.lua draws
  only the cards, with the kit's drawing calls (fill_round, line_icon,
  polyline, text).
- **The Network Kit's HTTP** (/Kosmos/Libraries/http.lua): weather.lua
  asks Open-Meteo with one `http.get`, over HTTPS.
- **The tiles server's FIND**, through /Kosmos/Libraries/tiles.lua: the
  place finder Maps uses. Return in the search field asks it, and the
  answer comes back as a list of places with their coordinates. This is
  why app.lua says `kosmos: needs tiles` at its top.
- **prefs.lua** keeps the places and the units in /Home/Preferences.

## Nothing waits

A window that waits on the network freezes. So the forecast is read and
fetched on the window's worker, with `win:ask_with(LIB, "fetch_job", ...)`:
the window goes on drawing what it has, and paints again when the answer
comes. The search is asked once, and the window looks for its answer on
its own clock (`watcher:tick`). Look for both in app.lua.

## Where to start changing it

- **A detail card of your own**: `details()` in app.lua makes the list of
  cards - each a title, an icon, a number, a unit and a line under it. Add
  one there; dew point and the day's highest gust are already in the
  forecast (`f.hours[1].dew`, `f.days[1].gusts`).
- **The colours of the bars**: `cold()`, `hot()` and `warm()` near the top
  of app.lua.
- **A warning rule**: `weather.RULES` in weather.lua, such as the heat
  above which a day warns.
- **The library itself**: app.lua uses the system's copy, by the name in
  `LIB` at its top. Point `LIB` at this folder's weather.lua - its full
  name, such as /Home/Projects/Weather/weather.lua - and your changes to it
  are the ones that run.
"""


def write(path, text, out):
    os.makedirs(os.path.dirname(path), exist_ok=True)

    with open(path, "w") as f:
        f.write(text)

    out.append(path)


def main():
    out_dir = sys.argv[1]
    made = []

    if os.path.isdir(out_dir):
        shutil.rmtree(out_dir)

    for folder, demo, title, what in GL:
        d = os.path.join(out_dir, folder)
        defines = "main=demo_main" + (" display=draw" if demo == "mech" else "")

        os.makedirs(d)

        for name in [demo + ".c"] + (["teapot.h"] if demo == "teapot" else []):
            shutil.copyfile(os.path.join(UPSTREAM, name), os.path.join(d, name))
            made.append(os.path.join(d, name))

        write(os.path.join(d, "window.c"), WINDOW.format(title=title, demo=demo), made)
        write(os.path.join(d, demo + ".lua"),
              STARTER.format(title=title, demo=demo, what=what, defines=defines), made)

    # Cube twice: the system's own in Lua, and the same in C.
    d = os.path.join(out_dir, "CubeLua")
    os.makedirs(d)
    shutil.copyfile(os.path.join(ROOT, "user", "bin", "apps", "cube3d.lua"),
                    os.path.join(d, "cube3d.lua"))
    made.append(os.path.join(d, "cube3d.lua"))

    src = os.path.join(ROOT, "user", "examples", "CubeC")
    d = os.path.join(out_dir, "CubeC")
    os.makedirs(d)

    for name in sorted(os.listdir(src)):
        shutil.copyfile(os.path.join(src, name), os.path.join(d, name))
        made.append(os.path.join(d, name))

    # Weather: the application and its library, as the system has them.
    d = os.path.join(out_dir, "Weather")
    os.makedirs(d)

    for name, source in WEATHER:
        shutil.copyfile(os.path.join(ROOT, source), os.path.join(d, name))
        made.append(os.path.join(d, name))

    write(os.path.join(d, "README.md"), WEATHER_README, made)

    print("\n".join(made))


if __name__ == "__main__":
    main()
